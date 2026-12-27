import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/copilot_usage.dart';

/// Salida mínima de un comando externo ejecutado por [CopilotQuotaService].
class QuotaCommandOutput {
  final int exitCode;
  final String stdout;
  final String stderr;

  const QuotaCommandOutput({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });
}

typedef QuotaProcessRunner =
    Future<QuotaCommandOutput> Function(
      String executable,
      List<String> arguments, {
      required Duration timeout,
    });

/// Consulta la cuota mensual de GitHub Copilot de la cuenta autenticada
/// utilizando GitHub CLI (`gh api /copilot_internal/user`), con caché en memoria.
class CopilotQuotaService {
  CopilotQuotaService._();

  static final CopilotQuotaService instance = CopilotQuotaService._();

  static const Duration defaultCacheTtl = Duration(seconds: 60);
  static const Duration defaultTimeout = Duration(seconds: 8);

  CopilotAccountQuota? _cachedQuota;
  DateTime? _cachedAt;
  Future<CopilotAccountQuota>? _inFlight;

  QuotaProcessRunner? _processRunnerForTesting;

  @visibleForTesting
  void setProcessRunnerForTesting(QuotaProcessRunner? runner) {
    _processRunnerForTesting = runner;
    clearCache();
  }

  @visibleForTesting
  void clearCache() {
    _cachedQuota = null;
    _cachedAt = null;
    _inFlight = null;
  }

  CopilotAccountQuota? get lastKnownQuota => _cachedQuota;

  /// Obtiene la cuota de la cuenta. Reutiliza el resultado cacheado durante
  /// [cacheTtl] salvo que [forceRefresh] sea `true`.
  Future<CopilotAccountQuota> fetchQuota({
    bool forceRefresh = false,
    Duration cacheTtl = defaultCacheTtl,
    Duration timeout = defaultTimeout,
  }) {
    final now = DateTime.now();
    if (!forceRefresh &&
        _cachedQuota != null &&
        _cachedAt != null &&
        now.difference(_cachedAt!) < cacheTtl) {
      return Future<CopilotAccountQuota>.value(_cachedQuota!);
    }

    if (_inFlight != null && !forceRefresh) {
      return _inFlight!;
    }

    final future = _fetchQuotaInternal(timeout: timeout);
    _inFlight = future;
    future.whenComplete(() {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    });
    return future;
  }

  Future<CopilotAccountQuota> _fetchQuotaInternal({
    required Duration timeout,
  }) async {
    final runner = _processRunnerForTesting ?? _defaultProcessRunner;
    try {
      final out = await runner('gh', const <String>[
        'api',
        '/copilot_internal/user',
      ], timeout: timeout);

      final combined = '${out.stderr}\n${out.stdout}'.trim();
      if (out.exitCode != 0) {
        final quota = CopilotAccountQuota.unavailable(
          reason: _classifyError(combined, out.exitCode),
          errorMessage: _shortError(combined, out.exitCode),
        );
        _storeCache(quota);
        return quota;
      }

      final trimmed = out.stdout.trim();
      if (trimmed.isEmpty) {
        final quota = CopilotAccountQuota.unavailable(
          reason: CopilotQuotaUnavailableReason.apiError,
          errorMessage: 'Respuesta vacía de GitHub API.',
        );
        _storeCache(quota);
        return quota;
      }

      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) {
        final quota = CopilotAccountQuota.unavailable(
          reason: CopilotQuotaUnavailableReason.apiError,
          errorMessage: 'Formato de cuota inesperado.',
        );
        _storeCache(quota);
        return quota;
      }

      final quota = CopilotAccountQuota.fromCopilotInternalUserJson(
        Map<String, dynamic>.from(decoded),
      );
      _storeCache(quota);
      return quota;
    } on ProcessException catch (e) {
      final quota = CopilotAccountQuota.unavailable(
        reason: CopilotQuotaUnavailableReason.ghNotInstalled,
        errorMessage: 'No se encontró GitHub CLI (gh): ${e.message}',
      );
      _storeCache(quota);
      return quota;
    } on TimeoutException {
      final quota = CopilotAccountQuota.unavailable(
        reason: CopilotQuotaUnavailableReason.apiError,
        errorMessage: 'Tiempo de espera agotado al consultar la cuota.',
      );
      _storeCache(quota);
      return quota;
    } catch (e) {
      final quota = CopilotAccountQuota.unavailable(
        reason: CopilotQuotaUnavailableReason.apiError,
        errorMessage: 'Error al leer cuota de Copilot: $e',
      );
      _storeCache(quota);
      return quota;
    }
  }

  void _storeCache(CopilotAccountQuota quota) {
    _cachedQuota = quota;
    _cachedAt = DateTime.now();
  }

  static CopilotQuotaUnavailableReason _classifyError(
    String combined,
    int exitCode,
  ) {
    final lower = combined.toLowerCase();
    if (exitCode == 127 ||
        exitCode == 9009 ||
        lower.contains('not recognized as an internal or external command') ||
        lower.contains('no se reconoce como un comando') ||
        lower.contains('command not found') ||
        lower.contains('cannot find the file')) {
      return CopilotQuotaUnavailableReason.ghNotInstalled;
    }
    if (lower.contains('not logged into') ||
        lower.contains('gh auth login') ||
        lower.contains('authentication') ||
        lower.contains('unauthorized') ||
        lower.contains('http 401') ||
        lower.contains('http 403') ||
        lower.contains('bad credentials')) {
      return CopilotQuotaUnavailableReason.ghNotAuthenticated;
    }
    return CopilotQuotaUnavailableReason.apiError;
  }

  static String _shortError(String combined, int exitCode) {
    if (combined.isEmpty) {
      return 'gh devolvió código $exitCode.';
    }
    final firstLine = combined
        .split(RegExp(r'\r?\n'))
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => '');
    if (firstLine.length > 160) {
      return '${firstLine.substring(0, 160)}…';
    }
    return firstLine;
  }

  static Future<QuotaCommandOutput> _defaultProcessRunner(
    String executable,
    List<String> arguments, {
    required Duration timeout,
  }) async {
    // Ejecutamos el timeout en Zone.root para evitar crear FakeTimers pendientes
    // cuando un widget test no inyecta un runner simulado.
    final result = await Zone.root.run(
      () => Process.run(
        executable,
        arguments,
        runInShell: Platform.isWindows,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(timeout),
    );

    return QuotaCommandOutput(
      exitCode: result.exitCode,
      stdout: result.stdout?.toString() ?? '',
      stderr: result.stderr?.toString() ?? '',
    );
  }
}
