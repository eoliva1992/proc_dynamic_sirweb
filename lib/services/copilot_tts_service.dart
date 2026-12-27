import 'dart:async';
import 'dart:convert';
import 'dart:io' hide BytesBuilder;
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../models/copilot_models.dart';
import 'copilot_cli_service.dart';
import 'copilot_speech_text_sanitizer.dart';
import 'edge_tts_drm.dart';

enum CopilotTtsStatus { idle, summarizing, loading, speaking }

@immutable
class CopilotTtsState {
  final CopilotTtsStatus status;
  final String? activeMessageId;
  final String? error;

  const CopilotTtsState({
    this.status = CopilotTtsStatus.idle,
    this.activeMessageId,
    this.error,
  });

  static const CopilotTtsState idle = CopilotTtsState();

  bool get isBusy =>
      status == CopilotTtsStatus.summarizing ||
      status == CopilotTtsStatus.loading ||
      status == CopilotTtsStatus.speaking;

  bool isActiveFor(String messageId) => isBusy && activeMessageId == messageId;
}

typedef CopilotEdgeSynthesizer =
    Future<Uint8List> Function({
      required String text,
      required String voice,
      required double rate,
      required bool Function() isCancelled,
    });

typedef CopilotMp3Player =
    Future<void> Function({
      required Uint8List mp3Bytes,
      required bool Function() isCancelled,
      required void Function(Process process) onProcessStarted,
    });

typedef CopilotAiSpokenSummarizer =
    Future<String> Function({
      required String markdown,
      required CopilotConfig? config,
      required CopilotCancelToken cancelToken,
    });

/// Servicio de síntesis de voz neuronal en español para respuestas de la IA
/// usando Microsoft Edge Read Aloud (WebSocket) con reproducción MP3 nativa en
/// Windows y opción de resumen hablado natural mediante GitHub Copilot.
class CopilotTtsService {
  CopilotTtsService._();

  static final CopilotTtsService instance = CopilotTtsService._();

  static const String _trustedClientToken = EdgeTtsDrm.trustedClientToken;
  static const String _secMsGecVersion = EdgeTtsDrm.secMsGecVersion;
  static const String _edgeUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/${EdgeTtsDrm.chromiumMajorVersion}.0.0.0 '
      'Safari/537.36 Edg/${EdgeTtsDrm.chromiumMajorVersion}.0.0.0';
  static const String _edgeOrigin =
      'chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold';

  static final Random _random = Random();

  final ValueNotifier<CopilotTtsState> state = ValueNotifier<CopilotTtsState>(
    CopilotTtsState.idle,
  );

  int _runSeq = 0;
  Process? _activeProcess;
  WebSocket? _activeSocket;
  CopilotCancelToken? _activeSummaryCancelToken;
  final Map<String, String> _spokenSummaryCache = <String, String>{};

  CopilotEdgeSynthesizer? _edgeSynthesizerOverride;
  CopilotMp3Player? _mp3PlayerOverride;
  CopilotAiSpokenSummarizer? _aiSummarizerOverride;

  @visibleForTesting
  void setOverridesForTesting({
    CopilotEdgeSynthesizer? edgeSynthesizer,
    CopilotMp3Player? mp3Player,
    CopilotAiSpokenSummarizer? aiSummarizer,
  }) {
    _edgeSynthesizerOverride = edgeSynthesizer;
    _mp3PlayerOverride = mp3Player;
    _aiSummarizerOverride = aiSummarizer;
  }

  @visibleForTesting
  void resetOverridesForTesting() {
    _edgeSynthesizerOverride = null;
    _mp3PlayerOverride = null;
    _aiSummarizerOverride = null;
    _spokenSummaryCache.clear();
  }

  /// Alterna la lectura para [messageId]: si ya se está leyendo ese mensaje,
  /// lo detiene; si no, inicia su lectura (deteniendo cualquier otra previa).
  Future<void> toggleMessage({
    required String messageId,
    required String markdown,
    required String voice,
    required double rate,
    bool useAiSummary = false,
    CopilotConfig? copilotConfig,
  }) async {
    if (state.value.isActiveFor(messageId)) {
      await stop();
      return;
    }
    await speak(
      messageId: messageId,
      markdown: markdown,
      voice: voice,
      rate: rate,
      useAiSummary: useAiSummary,
      copilotConfig: copilotConfig,
    );
  }

  /// Reproduce una frase corta de prueba en español con [voice] y [rate].
  Future<void> previewVoice({required String voice, required double rate}) {
    return speak(
      messageId: '__tts_preview__',
      markdown:
          'Hola, así suena la voz neuronal en español configurada para leer las respuestas de Copilot.',
      voice: voice,
      rate: rate,
    );
  }

  /// Limpia [markdown] (o lo reescribe con Copilot si [useAiSummary] es `true`),
  /// lo segmenta en fragmentos y lo lee con voz neuronal en español vía
  /// Microsoft Edge Read Aloud (sin fallback a voces robóticas del sistema).
  Future<void> speak({
    required String messageId,
    required String markdown,
    required String voice,
    required double rate,
    bool useAiSummary = false,
    CopilotConfig? copilotConfig,
  }) async {
    if (markdown.trim().isEmpty) {
      await stop();
      return;
    }

    await _cancelActiveOnly();
    final runId = ++_runSeq;
    bool isCancelled() => _runSeq != runId;

    final clampedRate = rate.clamp(0.75, 1.5).toDouble();
    final effectiveVoice = _normalizeVoice(voice);

    var textForSpeech = markdown;
    if (useAiSummary) {
      final cacheKey = '$messageId:${markdown.hashCode}';
      final cached = _spokenSummaryCache[cacheKey];
      if (cached != null && cached.trim().isNotEmpty) {
        textForSpeech = cached;
      } else {
        state.value = CopilotTtsState(
          status: CopilotTtsStatus.summarizing,
          activeMessageId: messageId,
        );
        final cancelToken = CopilotCancelToken();
        _activeSummaryCancelToken = cancelToken;
        try {
          final summarizer =
              _aiSummarizerOverride ?? _summarizeForNaturalSpeech;
          final summary = await summarizer(
            markdown: markdown,
            config: copilotConfig,
            cancelToken: cancelToken,
          );
          if (isCancelled()) return;
          if (summary.trim().isNotEmpty) {
            textForSpeech = summary.trim();
            _spokenSummaryCache[cacheKey] = textForSpeech;
            if (_spokenSummaryCache.length > 40) {
              _spokenSummaryCache.remove(_spokenSummaryCache.keys.first);
            }
          }
        } catch (_) {
          if (isCancelled()) return;
          // Si falla el resumen IA, continuamos con la versión sanitizada en
          // español para no impedir la lectura neuronal.
        } finally {
          if (_activeSummaryCancelToken == cancelToken) {
            _activeSummaryCancelToken = null;
          }
        }
      }
    }

    final sanitized = CopilotSpeechTextSanitizer.sanitize(textForSpeech);
    if (sanitized.isEmpty) {
      if (!isCancelled()) {
        state.value = CopilotTtsState.idle;
      }
      return;
    }

    final chunks = CopilotSpeechTextSanitizer.splitIntoChunks(
      sanitized,
      maxChunkChars: 480,
    );
    if (chunks.isEmpty) {
      if (!isCancelled()) {
        state.value = CopilotTtsState.idle;
      }
      return;
    }

    state.value = CopilotTtsState(
      status: CopilotTtsStatus.loading,
      activeMessageId: messageId,
    );

    final synthesizer = _edgeSynthesizerOverride ?? _synthesizeEdgeMp3;
    final mp3Player = _mp3PlayerOverride ?? _playMp3OnWindows;

    try {
      Future<Uint8List>? pendingNextAudio;

      for (var i = 0; i < chunks.length; i++) {
        if (isCancelled()) return;

        final Uint8List mp3Bytes;
        if (pendingNextAudio != null) {
          mp3Bytes = await pendingNextAudio;
          pendingNextAudio = null;
        } else {
          if (i == 0) {
            state.value = CopilotTtsState(
              status: CopilotTtsStatus.loading,
              activeMessageId: messageId,
            );
          }
          mp3Bytes = await synthesizer(
            text: chunks[i],
            voice: effectiveVoice,
            rate: clampedRate,
            isCancelled: isCancelled,
          );
        }

        if (isCancelled()) return;
        if (mp3Bytes.isEmpty) {
          throw const HttpException(
            'El servicio de voz neuronal devolvió audio vacío.',
          );
        }

        // Pre-sintetizar el siguiente fragmento mientras se reproduce el actual
        // para eliminar silencios entre párrafos.
        if (i + 1 < chunks.length) {
          pendingNextAudio = synthesizer(
            text: chunks[i + 1],
            voice: effectiveVoice,
            rate: clampedRate,
            isCancelled: isCancelled,
          );
        }

        state.value = CopilotTtsState(
          status: CopilotTtsStatus.speaking,
          activeMessageId: messageId,
        );
        await mp3Player(
          mp3Bytes: mp3Bytes,
          isCancelled: isCancelled,
          onProcessStarted: (proc) => _activeProcess = proc,
        );
      }

      if (!isCancelled()) {
        state.value = CopilotTtsState.idle;
      }
    } catch (e) {
      if (!isCancelled()) {
        state.value = CopilotTtsState(
          status: CopilotTtsStatus.idle,
          error: _friendlyErrorMessage(e),
        );
      }
    } finally {
      if (!isCancelled()) {
        _activeProcess = null;
      }
    }
  }

  /// Detiene inmediatamente cualquier resumen, síntesis o reproducción en curso.
  Future<void> stop() async {
    _runSeq++;
    await _cancelActiveOnly();
    state.value = CopilotTtsState.idle;
  }

  Future<void> _cancelActiveOnly() async {
    final summaryToken = _activeSummaryCancelToken;
    _activeSummaryCancelToken = null;
    summaryToken?.cancel();

    final sock = _activeSocket;
    _activeSocket = null;
    if (sock != null) {
      try {
        await sock.close();
      } catch (_) {}
    }

    final proc = _activeProcess;
    _activeProcess = null;
    if (proc != null) {
      try {
        proc.kill(ProcessSignal.sigkill);
      } catch (_) {
        try {
          proc.kill();
        } catch (_) {}
      }
    }
  }

  static String _normalizeVoice(String voice) {
    final trimmed = voice.trim();
    for (final opt in CopilotConfig.ttsVoiceOptions) {
      if (opt.id == trimmed) return opt.id;
    }
    return CopilotConfig.defaultTtsVoice;
  }

  static String _friendlyErrorMessage(Object error) {
    final raw = error.toString();
    if (raw.contains('403') || raw.contains('401')) {
      return 'Microsoft Edge TTS rechazó la conexión ($raw). Verifica acceso a speech.platform.bing.com o inténtalo de nuevo.';
    }
    if (raw.contains('SocketException') ||
        raw.contains('Failed host lookup') ||
        raw.contains('TimeoutException')) {
      return 'No se pudo conectar con el servicio de voz neuronal en español. Verifica tu conexión a internet.';
    }
    return 'No se pudo reproducir la voz neuronal en español: $raw';
  }

  /// Construye el payload SSML para Edge Neural TTS en español con el formato
  /// exacto de voz (`Microsoft Server Speech Text to Speech Voice (...)`),
  /// velocidad en `%` y caracteres XML escapados.
  @visibleForTesting
  static String buildSsml({
    required String text,
    required String voice,
    required double rate,
  }) {
    final ratePercent = formatRatePercent(rate);
    final escapedText = _escapeXml(text);
    final fullVoice = _formatFullVoiceName(voice);
    final escapedVoice = _escapeXml(fullVoice);
    final locale = _extractLocale(voice);
    return "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='$locale'>"
        "<voice name='$escapedVoice'>"
        "<prosody pitch='+0Hz' rate='$ratePercent' volume='+0%'>$escapedText</prosody>"
        '</voice></speak>';
  }

  static String _formatFullVoiceName(String voice) {
    final trimmed = voice.trim();
    if (trimmed.startsWith('Microsoft Server Speech Text to Speech Voice (')) {
      return trimmed;
    }
    final match = RegExp(
      r'^([a-z]{2,}(?:-[A-Z][a-z]{3})?)-([A-Z]{2,})-(.+Neural)$',
    ).firstMatch(trimmed);
    if (match != null) {
      final lang = match.group(1)!;
      final region = match.group(2)!;
      final name = match.group(3)!;
      return 'Microsoft Server Speech Text to Speech Voice ($lang-$region, $name)';
    }
    return trimmed;
  }

  static String _extractLocale(String voice) {
    final parts = voice.split('-');
    if (parts.length >= 2 && parts[0].isNotEmpty && parts[1].isNotEmpty) {
      return '${parts[0]}-${parts[1]}';
    }
    return 'es-DO';
  }

  /// Formatea un multiplicador de velocidad (`0.75` – `1.50`) al formato
  /// esperado por SSML (`-25%`, `+0%`, `+25%`, `+50%`).
  @visibleForTesting
  static String formatRatePercent(double rate) {
    final clamped = rate.clamp(0.75, 1.5).toDouble();
    final delta = ((clamped - 1.0) * 100).round();
    return delta >= 0 ? '+$delta%' : '$delta%';
  }

  /// Genera el token `Sec-MS-GEC` v2 (`<16 hex CS64>-<64 hex SHA256>`)
  /// requerido por el endpoint de Edge Read Aloud.
  @visibleForTesting
  static String generateSecMsGec({DateTime? nowUtc}) =>
      EdgeTtsDrm.generateSecMsGec(nowUtc: nowUtc);

  /// Genera el valor `MUID` (32 dígitos hexadecimales en mayúscula) requerido
  /// en el header `Cookie: muid=...` de Edge Read Aloud.
  @visibleForTesting
  static String generateMuid() => EdgeTtsDrm.generateMuid();

  /// Formatea la fecha UTC al formato esperado por el protocolo de Edge TTS:
  /// `Sat Dec 26 2026 12:34:56 GMT+0000 (Coordinated Universal Time)`.
  @visibleForTesting
  static String formatEdgeTimestamp(DateTime utc) {
    const days = <String>['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = <String>[
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final d = utc.toUtc();
    final dayName = days[d.weekday - 1];
    final monthName = months[d.month - 1];
    final dd = d.day.toString().padLeft(2, '0');
    final hh = d.hour.toString().padLeft(2, '0');
    final mm = d.minute.toString().padLeft(2, '0');
    final ss = d.second.toString().padLeft(2, '0');
    return '$dayName $monthName $dd ${d.year} $hh:$mm:$ss GMT+0000 (Coordinated Universal Time)';
  }

  static String _escapeXml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  static String _generateUuidHex() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  Future<String> _summarizeForNaturalSpeech({
    required String markdown,
    required CopilotConfig? config,
    required CopilotCancelToken cancelToken,
  }) async {
    final sanitizedInput = CopilotSpeechTextSanitizer.sanitize(markdown);
    if (sanitizedInput.isEmpty) return '';

    final trimmedInput = sanitizedInput.length > 5000
        ? sanitizedInput.substring(0, 5000)
        : sanitizedInput;

    final prompt =
        'Reescribe el siguiente texto técnico como un breve resumen hablado en español natural, '
        'cálido y conversacional, pensado para escucharse en voz alta por un desarrollador. '
        'Reglas estrictas:\n'
        '1. Responde SOLO en español, con frases claras, humanas y fluidas (3 a 6 oraciones máximo).\n'
        '2. NO uses Markdown, listas con guiones, asteriscos, código, rutas largas ni símbolos.\n'
        '3. Explica únicamente la idea principal, la causa o resultado y los pasos clave.\n'
        '4. Entrega únicamente el texto listo para leer en voz alta, sin saludos ni preámbulos.\n\n'
        'TEXTO ORIGINAL:\n$trimmedInput';

    final result = await CopilotCliService.instance.runPrompt(
      prompt: prompt,
      config: config,
      cancelToken: cancelToken,
      useOperationsContext: false,
    );
    return result.text.trim();
  }

  Future<WebSocket> _connectEdgeWebSocket() async {
    Future<WebSocket> openOnce() async {
      final connectionId = _generateUuidHex();
      final secMsGec = generateSecMsGec();
      final muid = generateMuid();
      final uri = Uri.parse(
        'https://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1'
        '?TrustedClientToken=$_trustedClientToken'
        '&ConnectionId=$connectionId'
        '&Sec-MS-GEC=$secMsGec'
        '&Sec-MS-GEC-Version=$_secMsGecVersion',
      );

      final keyBytes = List<int>.generate(16, (_) => _random.nextInt(256));
      final wsKey = base64.encode(keyBytes);

      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 12);
      try {
        final req = await client.openUrl('GET', uri);
        // Microsoft Edge WAF exige nombres de headers en Title-Case;
        // `WebSocket.connect` de dart:io los envía en minúscula y recibe 403.
        req.headers.set(
          'Host',
          'speech.platform.bing.com',
          preserveHeaderCase: true,
        );
        req.headers.set('Upgrade', 'websocket', preserveHeaderCase: true);
        req.headers.set('Connection', 'Upgrade', preserveHeaderCase: true);
        req.headers.set('Sec-WebSocket-Key', wsKey, preserveHeaderCase: true);
        req.headers.set(
          'Sec-WebSocket-Version',
          '13',
          preserveHeaderCase: true,
        );
        req.headers.set('Pragma', 'no-cache', preserveHeaderCase: true);
        req.headers.set('Cache-Control', 'no-cache', preserveHeaderCase: true);
        req.headers.set('Origin', _edgeOrigin, preserveHeaderCase: true);
        req.headers.set('User-Agent', _edgeUserAgent, preserveHeaderCase: true);
        req.headers.set(
          'Accept-Encoding',
          'gzip, deflate, br, zstd',
          preserveHeaderCase: true,
        );
        req.headers.set(
          'Accept-Language',
          'en-US,en;q=0.9',
          preserveHeaderCase: true,
        );
        req.headers.set('Cookie', 'muid=$muid;', preserveHeaderCase: true);

        final res = await req.close().timeout(const Duration(seconds: 12));
        if (res.statusCode != HttpStatus.switchingProtocols) {
          final serverDate = res.headers.value(HttpHeaders.dateHeader);
          await res.drain<void>();
          if (res.statusCode == HttpStatus.forbidden && serverDate != null) {
            EdgeTtsDrm.adjustClockSkewFromServerDate(serverDate);
          }
          throw WebSocketException(
            'Connection to \'$uri\' was not upgraded to websocket, '
            'HTTP status code: ${res.statusCode}',
          );
        }

        final socket = await res.detachSocket();
        return WebSocket.fromUpgradedSocket(
          socket,
          serverSide: false,
          compression: CompressionOptions.compressionOff,
        );
      } catch (_) {
        client.close(force: true);
        rethrow;
      }
    }

    try {
      return await openOnce();
    } catch (e) {
      final msg = e.toString();
      if (!msg.contains('403')) rethrow;
      // Si el reloj local tenía desfase respecto al servidor de Microsoft,
      // `openOnce` ya ajustó `clockSkewSeconds` desde el header `Date` del 403
      // (o sincronizamos explícitamente si faltó) y reintentamos una vez.
      if (EdgeTtsDrm.clockSkewSeconds == 0.0) {
        final synced = await _syncClockSkewWithEdgeServer();
        if (!synced) rethrow;
      }
      return await openOnce();
    }
  }

  Future<bool> _syncClockSkewWithEdgeServer() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final uri = Uri.parse(
        'https://speech.platform.bing.com/consumer/speech/synthesize/readaloud/voices/list'
        '?trustedclienttoken=$_trustedClientToken',
      );
      final req = await client.getUrl(uri);
      req.headers.set('User-Agent', _edgeUserAgent);
      final res = await req.close().timeout(const Duration(seconds: 8));
      final dateHeader = res.headers.value(HttpHeaders.dateHeader);
      await res.drain<void>();
      return EdgeTtsDrm.adjustClockSkewFromServerDate(dateHeader);
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<Uint8List> _synthesizeEdgeMp3({
    required String text,
    required String voice,
    required double rate,
    required bool Function() isCancelled,
  }) async {
    final ws = await _connectEdgeWebSocket();
    _activeSocket = ws;

    final audioBuilder = BytesBuilder(copy: false);
    final completer = Completer<Uint8List>();
    StreamSubscription<dynamic>? sub;

    try {
      final timestamp = formatEdgeTimestamp(DateTime.now().toUtc());
      final requestId = _generateUuidHex();
      final ssml = buildSsml(text: text, voice: voice, rate: rate);

      sub = ws.listen(
        (dynamic data) {
          if (isCancelled()) {
            if (!completer.isCompleted) {
              completer.complete(Uint8List(0));
            }
            return;
          }
          if (data is String) {
            if (data.contains('Path:turn.end')) {
              if (!completer.isCompleted) {
                completer.complete(audioBuilder.toBytes());
              }
            }
          } else if (data is List<int>) {
            final bytes = data is Uint8List ? data : Uint8List.fromList(data);
            if (bytes.length < 2) return;
            final headerLen = (bytes[0] << 8) | bytes[1];
            final headerEnd = 2 + headerLen;
            if (headerEnd > bytes.length) return;
            final headerStr = utf8.decode(
              bytes.sublist(2, headerEnd),
              allowMalformed: true,
            );
            if (headerStr.contains('Path:audio') && headerEnd < bytes.length) {
              audioBuilder.add(bytes.sublist(headerEnd));
            }
          }
        },
        onError: (Object error) {
          if (!completer.isCompleted) {
            completer.completeError(error);
          }
        },
        onDone: () {
          if (!completer.isCompleted) {
            completer.complete(audioBuilder.toBytes());
          }
        },
        cancelOnError: true,
      );

      final configMessage =
          'X-Timestamp:$timestamp\r\n'
          'Content-Type:application/json; charset=utf-8\r\n'
          'Path:speech.config\r\n\r\n'
          '{"context":{"synthesis":{"audio":{"metadataoptions":{'
          '"sentenceBoundaryEnabled":"false","wordBoundaryEnabled":"false"},'
          '"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}\r\n';
      ws.add(configMessage);

      final ssmlMessage =
          'X-RequestId:$requestId\r\n'
          'Content-Type:application/ssml+xml\r\n'
          'X-Timestamp:${timestamp}Z\r\n'
          'Path:ssml\r\n\r\n'
          '$ssml';
      ws.add(ssmlMessage);

      return await completer.future.timeout(const Duration(seconds: 20));
    } finally {
      await sub?.cancel();
      if (_activeSocket == ws) {
        _activeSocket = null;
      }
      try {
        await ws.close();
      } catch (_) {}
    }
  }

  Future<void> _playMp3OnWindows({
    required Uint8List mp3Bytes,
    required bool Function() isCancelled,
    required void Function(Process process) onProcessStarted,
  }) async {
    if (!Platform.isWindows || isCancelled()) return;

    final tempFile = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}'
      'copilot_tts_${DateTime.now().microsecondsSinceEpoch}.mp3',
    );

    try {
      await tempFile.writeAsBytes(mp3Bytes, flush: true);
      if (isCancelled()) return;

      final escapedPath = tempFile.path.replaceAll("'", "''");
      final script =
          "Add-Type -AssemblyName PresentationCore; "
          "\$player = New-Object System.Windows.Media.MediaPlayer; "
          "\$player.Open([Uri]'$escapedPath'); "
          "\$waited = 0; "
          "while (-not \$player.NaturalDuration.HasTimeSpan -and \$waited -lt 6000) { "
          "  Start-Sleep -Milliseconds 40; \$waited += 40; "
          "} "
          "\$player.Play(); "
          "if (\$player.NaturalDuration.HasTimeSpan) { "
          "  \$ms = [int][Math]::Ceiling(\$player.NaturalDuration.TimeSpan.TotalMilliseconds) + 250; "
          "  Start-Sleep -Milliseconds \$ms; "
          "} else { "
          "  Start-Sleep -Seconds 3; "
          "} "
          "\$player.Stop(); \$player.Close();";

      final proc = await Process.start('powershell', <String>[
        '-NoProfile',
        '-NonInteractive',
        '-STA',
        '-WindowStyle',
        'Hidden',
        '-Command',
        script,
      ]);
      onProcessStarted(proc);
      if (isCancelled()) {
        try {
          proc.kill();
        } catch (_) {}
        return;
      }
      await proc.exitCode;
    } finally {
      try {
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
      } catch (_) {}
    }
  }
}
