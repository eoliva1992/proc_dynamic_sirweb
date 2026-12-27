import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

typedef WindowsNotificationRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

/// Servicio liviano para enviar notificaciones Toast nativas de Windows
/// mediante PowerShell (`Windows.UI.Notifications.ToastNotificationManager`
/// con fallback a `System.Windows.Forms.NotifyIcon.ShowBalloonTip`).
///
/// No requiere dependencias nativas extra en `pubspec.yaml` ni recompilación
/// C++/CMake. En entornos no-Windows o en pruebas sin [runnerOverride] retorna
/// `false` de forma silenciosa y sin lanzar subprocesos.
class WindowsNotificationService {
  WindowsNotificationService._();

  static final WindowsNotificationService instance =
      WindowsNotificationService._();

  /// Permite interceptar la ejecución de PowerShell en pruebas unitarias.
  @visibleForTesting
  WindowsNotificationRunner? runnerOverride;

  /// Deshabilita el envío real si se detecta entorno `flutter test` y no se
  /// configuró [runnerOverride], evitando subprocesos PowerShell colgados.
  static bool get _isFlutterTestEnvironment =>
      Platform.environment.containsKey('FLUTTER_TEST');

  /// Escapa caracteres especiales para incrustarlos en XML de Toast WinRT.
  @visibleForTesting
  static String escapeXml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  /// Escapa comillas simples para cadenas literales en PowerShell (`'...'`).
  @visibleForTesting
  static String escapePowerShellSingleQuoted(String input) {
    return input.replaceAll("'", "''");
  }

  /// Codifica un script PowerShell en UTF-16LE Base64 para `-EncodedCommand`.
  @visibleForTesting
  static String encodePowerShellCommand(String script) {
    final units = script.codeUnits;
    final bytes = Uint8List(units.length * 2);
    for (var i = 0; i < units.length; i++) {
      bytes[i * 2] = units[i] & 0xFF;
      bytes[i * 2 + 1] = (units[i] >> 8) & 0xFF;
    }
    return base64Encode(bytes);
  }

  /// Limpia Markdown / bloques de código y genera un resumen corto apto para
  /// el cuerpo de una notificación de Windows.
  static String buildSummaryBody(String markdown, {int maxChars = 160}) {
    var text = markdown;
    // Quitar bloques de código fenced
    text = text.replaceAll(RegExp(r'```[\s\S]*?```'), ' [código] ');
    // Quitar enlaces Markdown [label](url) -> label
    text = text.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\([^\)]+\)'),
      (m) => m.group(1) ?? '',
    );
    // Quitar encabezados Markdown al inicio de línea (conservando #123 en texto)
    text = text.replaceAll(RegExp(r'^\s*#{1,6}\s+', multiLine: true), '');
    // Quitar citas Markdown al inicio de línea
    text = text.replaceAll(RegExp(r'^\s*>\s?', multiLine: true), '');
    // Quitar backticks, asteriscos y virgulillas (conservando guiones bajos de
    // identificadores como PKG_PRIMA)
    text = text.replaceAll(RegExp(r'[`*~]'), '');
    // Compactar espacios y saltos de línea
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty) {
      return 'Respuesta lista en SirWeb Copilot.';
    }
    if (text.length <= maxChars) return text;
    return '${text.substring(0, maxChars - 1).trimRight()}…';
  }

  /// Construye el script PowerShell que muestra el Toast nativo de Windows
  /// (WinRT `ToastNotificationManager`) con fallback a `NotifyIcon`.
  @visibleForTesting
  static String buildPowerShellScript({
    required String title,
    required String body,
    String appId = 'SirWeb.Copilot',
  }) {
    final safeTitleXml = escapePowerShellSingleQuoted(escapeXml(title));
    final safeBodyXml = escapePowerShellSingleQuoted(escapeXml(body));
    final safeTitlePlain = escapePowerShellSingleQuoted(title);
    final safeBodyPlain = escapePowerShellSingleQuoted(body);
    final safeAppId = escapePowerShellSingleQuoted(appId);

    return '''
\$ErrorActionPreference = 'Stop'
try {
  [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
  [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
  \$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
  \$xml.LoadXml('<toast><visual><binding template="ToastText02"><text id="1">$safeTitleXml</text><text id="2">$safeBodyXml</text></binding></visual></toast>')
  \$toast = New-Object Windows.UI.Notifications.ToastNotification \$xml
  [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('$safeAppId').Show(\$toast)
} catch {
  try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    \$notify = New-Object System.Windows.Forms.NotifyIcon
    \$notify.Icon = [System.Drawing.SystemIcons]::Information
    \$notify.Visible = \$true
    \$notify.ShowBalloonTip(5000, '$safeTitlePlain', '$safeBodyPlain', [System.Windows.Forms.ToolTipIcon]::Info)
    Start-Sleep -Milliseconds 1200
    \$notify.Dispose()
  } catch {
    exit 1
  }
}
''';
  }

  /// Muestra una notificación nativa en Windows. Nunca lanza excepciones.
  Future<bool> show({
    required String title,
    required String body,
    String appId = 'SirWeb.Copilot',
  }) async {
    final runner = runnerOverride;
    if (runner == null && (!Platform.isWindows || _isFlutterTestEnvironment)) {
      return false;
    }

    final cleanTitle = title.trim().isEmpty ? 'SirWeb Copilot' : title.trim();
    final cleanBody = body.trim().isEmpty
        ? 'La respuesta ha finalizado.'
        : body.trim();

    final script = buildPowerShellScript(
      title: cleanTitle,
      body: cleanBody,
      appId: appId,
    );
    final encoded = encodePowerShellCommand(script);
    final args = <String>[
      '-NoProfile',
      '-NonInteractive',
      '-WindowStyle',
      'Hidden',
      '-EncodedCommand',
      encoded,
    ];

    try {
      final result = runner != null
          ? await runner('powershell', args)
          : await Process.run('powershell', args);
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
}
