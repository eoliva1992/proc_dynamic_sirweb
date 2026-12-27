import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/copilot_models.dart';
import 'package:proc_dynamic_sirweb/services/copilot_config_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_speech_text_sanitizer.dart';
import 'package:proc_dynamic_sirweb/services/copilot_tts_service.dart';
import 'package:proc_dynamic_sirweb/services/edge_tts_drm.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('CopilotSpeechTextSanitizer', () {
    test(
      'limpia Markdown, omite bloques SQL y quita bloques internos de protocolo',
      () {
        const markdown = '''
## Causa raíz

El procedimiento **`PR_CALCULAR`** falla por un valor nulo en [documentación](https://example.com/doc).

```sql
SELECT *
FROM PRODUCTO
WHERE CD_PRODUCTO = 10;
```

```copilot-ask-question
{"questions":[{"header":"H","question":"Q"}]}
```

```copilot-enable-tools
{"server":"Sirweb","tools":["a"]}
```

- **Acción recomendada**: validar `NVL`.
''';

        final clean = CopilotSpeechTextSanitizer.sanitize(markdown);
        expect(clean, contains('Causa raíz'));
        expect(clean, contains('El procedimiento PR_CALCULAR falla'));
        expect(clean, contains('documentación'));
        expect(clean, isNot(contains('https://example.com/doc')));
        expect(clean, contains('Bloque de código SQL omitido.'));
        expect(clean, isNot(contains('SELECT *')));
        expect(clean, isNot(contains('copilot-ask-question')));
        expect(clean, isNot(contains('copilot-enable-tools')));
        expect(clean, contains('Acción recomendada: validar NVL.'));
      },
    );

    test('resume tablas extensas y lee tablas pequeñas naturalmente', () {
      const bigTable = '''
| Campo | Estado |
| --- | --- |
| A | OK |
| B | ERROR |
| C | PENDIENTE |
''';
      expect(
        CopilotSpeechTextSanitizer.sanitize(bigTable),
        equals('Tabla con 3 filas omitida.'),
      );

      const smallTable = '''
| Campo | Estado |
| --- | --- |
| CD_DATO | OK |
''';
      expect(
        CopilotSpeechTextSanitizer.sanitize(smallTable),
        equals('Campo: CD_DATO, Estado: OK.'),
      );
    });

    test('splitIntoChunks divide textos largos respetando oraciones', () {
      final text =
          'Primera oración de diagnóstico del caso. '
          'Segunda oración con el detalle de la tabla afectada. '
          'Tercera oración proponiendo la solución recomendada para QA.';
      final chunks = CopilotSpeechTextSanitizer.splitIntoChunks(
        text,
        maxChunkChars: 75,
      );
      expect(chunks.length, greaterThanOrEqualTo(2));
      for (final c in chunks) {
        expect(c.length, lessThanOrEqualTo(75));
      }
      expect(chunks.join(' '), equals(text));
    });
  });

  group('CopilotTtsService', () {
    setUp(() {
      CopilotTtsService.instance.resetOverridesForTesting();
      EdgeTtsDrm.resetClockSkew();
    });

    tearDown(() async {
      await CopilotTtsService.instance.stop();
      CopilotTtsService.instance.resetOverridesForTesting();
      EdgeTtsDrm.resetClockSkew();
    });

    test(
      'buildSsml escapa caracteres XML, usa xml:lang de la voz y formatea velocidad',
      () {
        expect(CopilotTtsService.formatRatePercent(1.0), '+0%');
        expect(CopilotTtsService.formatRatePercent(1.25), '+25%');
        expect(CopilotTtsService.formatRatePercent(0.8), '-20%');

        final ssml = CopilotTtsService.buildSsml(
          text: 'Valor < 10 & "ok" \'si\'',
          voice: 'es-DO-RamonaNeural',
          rate: 1.15,
        );
        expect(ssml, contains("xml:lang='es-DO'"));
        expect(
          ssml,
          contains(
            "voice name='Microsoft Server Speech Text to Speech Voice (es-DO, RamonaNeural)'",
          ),
        );
        expect(ssml, contains("rate='+15%'"));
        expect(
          ssml,
          contains('Valor &lt; 10 &amp; &quot;ok&quot; &apos;si&apos;'),
        );
      },
    );

    test(
      'generateSecMsGec v2, clock skew, generateMuid y formatEdgeTimestamp cumplen el protocolo Edge',
      () {
        final gec = CopilotTtsService.generateSecMsGec(
          nowUtc: DateTime.utc(2026, 12, 26, 12, 3, 45),
        );
        expect(gec, matches(RegExp(r'^[0-9A-F]{16}-[0-9A-F]{64}$')));
        final gecSameWindow = CopilotTtsService.generateSecMsGec(
          nowUtc: DateTime.utc(2026, 12, 26, 12, 4, 59),
        );
        expect(gecSameWindow, equals(gec));
        final gecNextWindow = CopilotTtsService.generateSecMsGec(
          nowUtc: DateTime.utc(2026, 12, 26, 12, 5, 0),
        );
        expect(gecNextWindow, isNot(equals(gec)));

        final adjusted = EdgeTtsDrm.adjustClockSkewFromServerDate(
          'Tue, 14 Nov 2023 22:13:20 GMT',
          localNowUtc: DateTime.utc(2023, 11, 14, 22, 13, 0),
        );
        expect(adjusted, isTrue);
        expect(EdgeTtsDrm.clockSkewSeconds, closeTo(20.0, 0.01));

        final muid = CopilotTtsService.generateMuid();
        expect(muid, matches(RegExp(r'^[0-9A-F]{32}$')));

        final ts = CopilotTtsService.formatEdgeTimestamp(
          DateTime.utc(2026, 12, 26, 9, 5, 4),
        );
        expect(
          ts,
          equals(
            'Sat Dec 26 2026 09:05:04 GMT+0000 (Coordinated Universal Time)',
          ),
        );
      },
    );

    test(
      'transiciona idle -> loading -> speaking -> idle y soporta stop()',
      () async {
        final playbackGate = Completer<void>();
        final observedStatuses = <CopilotTtsStatus>[];
        void listener() {
          observedStatuses.add(CopilotTtsService.instance.state.value.status);
        }

        CopilotTtsService.instance.state.addListener(listener);
        addTearDown(
          () => CopilotTtsService.instance.state.removeListener(listener),
        );

        CopilotTtsService.instance.setOverridesForTesting(
          edgeSynthesizer:
              ({
                required text,
                required voice,
                required rate,
                required isCancelled,
              }) async {
                return Uint8List.fromList(<int>[1, 2, 3, 4]);
              },
          mp3Player:
              ({
                required mp3Bytes,
                required isCancelled,
                required onProcessStarted,
              }) async {
                await playbackGate.future;
              },
        );

        final speakFuture = CopilotTtsService.instance.speak(
          messageId: 'msg_1',
          markdown: 'Hola mundo desde Copilot.',
          voice: 'es-MX-DaliaNeural',
          rate: 1.0,
        );

        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          CopilotTtsService.instance.state.value.status,
          CopilotTtsStatus.speaking,
        );
        expect(
          CopilotTtsService.instance.state.value.isActiveFor('msg_1'),
          isTrue,
        );

        playbackGate.complete();
        await speakFuture;

        expect(
          CopilotTtsService.instance.state.value.status,
          CopilotTtsStatus.idle,
        );
        expect(observedStatuses, contains(CopilotTtsStatus.loading));
        expect(observedStatuses, contains(CopilotTtsStatus.speaking));
        expect(observedStatuses.last, CopilotTtsStatus.idle);
      },
    );

    test(
      'si Edge TTS falla reporta error claro en español sin caer a voz robótica',
      () async {
        CopilotTtsService.instance.setOverridesForTesting(
          edgeSynthesizer:
              ({
                required text,
                required voice,
                required rate,
                required isCancelled,
              }) async {
                throw Exception('HTTP 403 Forbidden');
              },
        );

        await CopilotTtsService.instance.speak(
          messageId: 'msg_2',
          markdown: '**Resumen**: todo validado correctamente.',
          voice: 'es-DO-RamonaNeural',
          rate: 1.1,
        );

        expect(
          CopilotTtsService.instance.state.value.status,
          CopilotTtsStatus.idle,
        );
        expect(
          CopilotTtsService.instance.state.value.error,
          contains('Microsoft Edge TTS rechazó la conexión'),
        );
      },
    );

    test(
      'useAiSummary reescribe en español con Copilot y cachea por mensaje',
      () async {
        var summaryCalls = 0;
        final synthesizedTexts = <String>[];
        final observedStatuses = <CopilotTtsStatus>[];
        void listener() {
          observedStatuses.add(CopilotTtsService.instance.state.value.status);
        }

        CopilotTtsService.instance.state.addListener(listener);
        addTearDown(
          () => CopilotTtsService.instance.state.removeListener(listener),
        );

        CopilotTtsService.instance.setOverridesForTesting(
          aiSummarizer:
              ({
                required markdown,
                required config,
                required cancelToken,
              }) async {
                summaryCalls++;
                return 'El procedimiento falló por un valor nulo y se arregla agregando NVL.';
              },
          edgeSynthesizer:
              ({
                required text,
                required voice,
                required rate,
                required isCancelled,
              }) async {
                synthesizedTexts.add(text);
                return Uint8List.fromList(<int>[9, 8, 7]);
              },
          mp3Player:
              ({
                required mp3Bytes,
                required isCancelled,
                required onProcessStarted,
              }) async {},
        );

        await CopilotTtsService.instance.speak(
          messageId: 'msg_ai',
          markdown: '## Detalle técnico\n```sql\nSELECT 1 FROM DUAL;\n```',
          voice: 'es-DO-EmilioNeural',
          rate: 1.0,
          useAiSummary: true,
        );
        // Segunda llamada al mismo mensaje debe reutilizar la caché.
        await CopilotTtsService.instance.speak(
          messageId: 'msg_ai',
          markdown: '## Detalle técnico\n```sql\nSELECT 1 FROM DUAL;\n```',
          voice: 'es-DO-EmilioNeural',
          rate: 1.0,
          useAiSummary: true,
        );

        expect(summaryCalls, equals(1));
        expect(
          synthesizedTexts,
          equals(<String>[
            'El procedimiento falló por un valor nulo y se arregla agregando NVL.',
            'El procedimiento falló por un valor nulo y se arregla agregando NVL.',
          ]),
        );
        expect(observedStatuses, contains(CopilotTtsStatus.summarizing));
        expect(observedStatuses, contains(CopilotTtsStatus.loading));
        expect(observedStatuses, contains(CopilotTtsStatus.speaking));
      },
    );
  });

  group('Persistencia de configuración TTS en CopilotConfigService', () {
    test('expone exactamente 3 voces neuronales en español configurables', () {
      expect(CopilotConfig.ttsVoiceOptions.length, equals(3));
      expect(
        CopilotConfig.ttsVoiceOptions.map((v) => v.id).toList(),
        equals(<String>[
          'es-DO-RamonaNeural',
          'es-DO-EmilioNeural',
          'es-MX-DaliaNeural',
        ]),
      );
      expect(
        const CopilotConfig(ttsVoice: 'voz-invalida').effectiveTtsVoice,
        equals('es-DO-RamonaNeural'),
      );
    });

    test(
      'guarda, recarga y restablece ttsAutoRead, ttsVoice, ttsRate y ttsAiSpokenSummary',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final svc = CopilotConfigService.instance;

        final initial = await svc.loadConfig(
          user: 'test_tts_user',
          forceReload: true,
        );
        expect(initial.ttsAutoRead, isTrue);
        expect(initial.ttsAiSpokenSummary, isTrue);

        await svc.saveConfig(
          const CopilotConfig(
            ttsAutoRead: false,
            ttsVoice: 'es-DO-EmilioNeural',
            ttsRate: 1.25,
            ttsAiSpokenSummary: true,
          ),
          user: 'test_tts_user',
        );

        final reloaded = await svc.loadConfig(
          user: 'test_tts_user',
          forceReload: true,
        );
        expect(reloaded.ttsAutoRead, isFalse);
        expect(reloaded.ttsVoice, 'es-DO-EmilioNeural');
        expect(reloaded.ttsRate, 1.25);
        expect(reloaded.ttsAiSpokenSummary, isTrue);

        final reset = await svc.resetConfig(user: 'test_tts_user');
        expect(reset.ttsAutoRead, isTrue);
        expect(reset.ttsVoice, CopilotConfig.defaultTtsVoice);
        expect(reset.ttsRate, 1.0);
        expect(reset.ttsAiSpokenSummary, isTrue);
      },
    );
  });
}
