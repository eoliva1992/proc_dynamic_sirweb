import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/copilot_models.dart';
import 'package:proc_dynamic_sirweb/services/copilot_cli_service.dart';
import 'package:proc_dynamic_sirweb/services/work_item_copilot_context_builder.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/copilot_ask_question_card.dart';

void main() {
  group('CopilotAskQuestionParser', () {
    test('extrae bloque copilot-ask-question y limpia el Markdown', () {
      const raw = '''
Necesito confirmar el ambiente destino antes de generar el plan.

```copilot-ask-question
{
  "questions": [
    {
      "header": "Ambiente",
      "question": "¿A qué ambiente deseas desplegar primero?",
      "message": "Esto define las validaciones de pase.",
      "multiSelect": false,
      "allowFreeformInput": true,
      "options": [
        {"label": "QA", "description": "Validación previa", "recommended": true},
        {"label": "Producción", "description": "Pase directo"}
      ]
    }
  ]
}
```
''';

      final result = CopilotAskQuestionParser.parse(raw);
      expect(
        result.cleanMarkdown,
        'Necesito confirmar el ambiente destino antes de generar el plan.',
      );
      expect(result.bundle, isNotNull);
      expect(result.bundle!.questions, hasLength(1));

      final q = result.bundle!.questions.first;
      expect(q.header, 'Ambiente');
      expect(q.question, '¿A qué ambiente deseas desplegar primero?');
      expect(q.message, 'Esto define las validaciones de pase.');
      expect(q.multiSelect, isFalse);
      expect(q.allowFreeformInput, isTrue);
      expect(q.options, hasLength(2));
      expect(q.options.first.label, 'QA');
      expect(q.options.first.recommended, isTrue);
    });

    test('conserva el texto intacto cuando el JSON es inválido', () {
      const raw = '''
Texto normal.

```copilot-ask-question
{ json roto sin cerrar
```
''';
      final result = CopilotAskQuestionParser.parse(raw);
      expect(result.bundle, isNull);
      expect(result.cleanMarkdown, raw);
    });

    test(
      'stripForStreamingPreview oculta bloques abiertos durante streaming',
      () {
        const live =
            'Analizando el Work Item...\n\n```copilot-ask-question\n{"questions": [{"header": "Alc';
        expect(CopilotAskQuestionParser.hasAskQuestionFence(live), isTrue);
        expect(
          CopilotAskQuestionParser.stripForStreamingPreview(live),
          'Analizando el Work Item...',
        );
      },
    );

    test(
      'CopilotChatMessage serializa y deserializa askQuestion con respuestas',
      () {
        final original = CopilotChatMessage(
          id: 'm1',
          role: CopilotChatRole.assistant,
          content: 'Confirma antes de seguir.',
          timestamp: DateTime.utc(2026, 12, 24, 10, 30),
          askQuestion: CopilotAskQuestionBundle(
            questions: const [
              CopilotAskQuestion(
                id: 'q_1',
                header: 'Ambiente',
                question: '¿Qué ambiente?',
                options: [
                  CopilotAskQuestionOption(label: 'QA', recommended: true),
                  CopilotAskQuestionOption(label: 'Prod'),
                ],
              ),
            ],
            answers: const {
              'q_1': CopilotAskQuestionAnswer(
                selectedOptions: ['QA'],
                freeText: 'Con backup previo',
              ),
            },
            isAnswered: true,
            answeredAt: DateTime.utc(2026, 12, 24, 10, 31),
          ),
        );

        final roundTrip = CopilotChatMessage.fromJson(original.toJson());
        expect(roundTrip.askQuestion, isNotNull);
        expect(roundTrip.askQuestion!.isAnswered, isTrue);
        expect(roundTrip.askQuestion!.questions.first.header, 'Ambiente');
        expect(
          roundTrip.askQuestion!.answers['q_1']?.toReadableSummary(),
          'QA — Con backup previo',
        );
      },
    );
  });

  group('CopilotAskQuestionCard widget', () {
    testWidgets(
      'permite selección única, múltiple, texto libre y envía respuestas',
      (tester) async {
        Map<String, CopilotAskQuestionAnswer>? submitted;

        const bundle = CopilotAskQuestionBundle(
          questions: [
            CopilotAskQuestion(
              id: 'q_env',
              header: 'Ambiente',
              question: '¿Qué ambiente validar?',
              options: [
                CopilotAskQuestionOption(
                  label: 'QA',
                  description: 'Ambiente de pruebas',
                  recommended: true,
                ),
                CopilotAskQuestionOption(label: 'Prod'),
              ],
            ),
            CopilotAskQuestion(
              id: 'q_checks',
              header: 'Validaciones',
              question: '¿Qué revisiones incluir?',
              multiSelect: true,
              options: [
                CopilotAskQuestionOption(label: 'Pipelines'),
                CopilotAskQuestionOption(label: 'Comentarios'),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: CopilotAskQuestionCard(
                  bundle: bundle,
                  onSubmit: (answers) => submitted = answers,
                ),
              ),
            ),
          ),
        );

        final submitBtn = find.byKey(
          const ValueKey('copilot_ask_question_submit_btn'),
        );
        expect(
          tester.widget<FilledButton>(submitBtn).onPressed,
          isNull,
          reason: 'No debe habilitarse hasta responder todas las preguntas',
        );

        // Seleccionar QA en pregunta 1
        await tester.tap(
          find.byKey(const ValueKey('copilot_ask_q_q_env_opt_0')),
        );
        await tester.pump();
        expect(tester.widget<FilledButton>(submitBtn).onPressed, isNull);

        // Seleccionar ambas opciones en pregunta 2 (multiSelect) + texto libre
        await tester.tap(
          find.byKey(const ValueKey('copilot_ask_q_q_checks_opt_0')),
        );
        await tester.tap(
          find.byKey(const ValueKey('copilot_ask_q_q_checks_opt_1')),
        );
        await tester.enterText(
          find.byKey(const ValueKey('copilot_ask_q_q_checks_freetext')),
          'Revisar ticket local',
        );
        await tester.pump();

        expect(tester.widget<FilledButton>(submitBtn).onPressed, isNotNull);
        await tester.tap(submitBtn);
        await tester.pump();

        expect(submitted, isNotNull);
        expect(submitted!['q_env']!.selectedOptions, ['QA']);
        expect(submitted!['q_checks']!.selectedOptions, [
          'Pipelines',
          'Comentarios',
        ]);
        expect(submitted!['q_checks']!.freeText, 'Revisar ticket local');
      },
    );

    testWidgets(
      'muestra resumen de solo lectura cuando bundle está respondido',
      (tester) async {
        const resolvedBundle = CopilotAskQuestionBundle(
          questions: [
            CopilotAskQuestion(
              id: 'q_1',
              header: 'Ambiente',
              question: '¿Qué ambiente?',
              options: [CopilotAskQuestionOption(label: 'QA')],
            ),
          ],
          answers: {
            'q_1': CopilotAskQuestionAnswer(selectedOptions: ['QA']),
          },
          isAnswered: true,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CopilotAskQuestionCard(
                bundle: resolvedBundle,
                onSubmit: (_) {},
              ),
            ),
          ),
        );

        expect(
          find.byKey(const ValueKey('copilot_ask_question_resolved')),
          findsOneWidget,
        );
        expect(find.text('Respuesta enviada'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('copilot_ask_question_submit_btn')),
          findsNothing,
        );
      },
    );
  });

  group('Detección askQuestion en skills (/find) y llamadas ask_user', () {
    test('parseFromToolArguments soporta formato ask_user con choices', () {
      final questions = CopilotAskQuestionParser.parseFromToolArguments({
        'question': '¿Qué Work Item deseas analizar?',
        'choices': ['WI #101', 'WI #102'],
        'allow_freeform': false,
      });

      expect(questions, hasLength(1));
      expect(questions.first.question, '¿Qué Work Item deseas analizar?');
      expect(questions.first.options.map((o) => o.label), [
        'WI #101',
        'WI #102',
      ]);
      expect(questions.first.allowFreeformInput, isFalse);
    });

    test(
      'parseFromToolArguments soporta formato vscode_askQuestions (JSON string)',
      () {
        final rawArgs = jsonEncode({
          'questions': [
            {
              'header': 'Filtro',
              'question': '¿Qué tipo de búsqueda ejecuto?',
              'multiSelect': true,
              'options': [
                {'label': 'Work Items', 'recommended': true},
                {'label': 'Pull Requests'},
              ],
            },
          ],
        });

        final questions = CopilotAskQuestionParser.parseFromToolArguments(
          rawArgs,
        );

        expect(questions, hasLength(1));
        expect(questions.first.header, 'Filtro');
        expect(questions.first.multiSelect, isTrue);
        expect(questions.first.options.first.recommended, isTrue);
      },
    );

    test(
      'CopilotCliEventParser intercepta tool.execution_start de ask_user',
      () {
        final parser = CopilotCliEventParser();
        parser.processStdoutLine(
          jsonEncode({
            'type': 'tool.execution_start',
            'data': {
              'toolCallId': 'call_1',
              'toolName': 'ask_user',
              'arguments': {
                'question': '¿Confirmas buscar en QA?',
                'choices': ['Sí, QA', 'No, Desa'],
                'allow_freeform': true,
              },
            },
          }),
        );

        final captured = parser.capturedAskQuestion;
        expect(captured, isNotNull);
        expect(captured!.questions, hasLength(1));
        expect(captured.questions.first.question, '¿Confirmas buscar en QA?');
        expect(captured.questions.first.options.map((o) => o.label), [
          'Sí, QA',
          'No, Desa',
        ]);
      },
    );

    test(
      'buildSlashCommandPrompt conserva /find en la primera línea e inyecta protocolo de 2 campos sin suprimir Campo 2',
      () {
        final prompt = WorkItemCopilotContextBuilder.buildSlashCommandPrompt(
          '  /find -az:wi 456  ',
          databaseEnv: 'QA',
        );

        expect(prompt.startsWith('/find -az:wi 456\n'), isTrue);
        expect(prompt, contains('copilot-ask-question'));
        expect(prompt, contains('ask_user'));
        expect(prompt, contains('Campo 1'));
        expect(prompt, contains('Campo 2'));
        expect(prompt, contains('Base de datos del analisis'));
        expect(prompt, contains('"QA"'));
        expect(
          prompt,
          isNot(contains('sin volver a preguntar el ambiente de BD')),
        );
      },
    );

    test(
      'buildSlashCommandPrompt mantiene inyección directa de BD para otros comandos slash',
      () {
        final prompt = WorkItemCopilotContextBuilder.buildSlashCommandPrompt(
          '/analizar -az:wi 456',
          databaseEnv: 'DESA',
        );

        expect(prompt, contains('Ambiente BD preseleccionado: DESA'));
        expect(prompt, contains('sin volver a preguntar el ambiente de BD'));
      },
    );

    testWidgets(
      'CopilotAskQuestionCard renderiza ambos campos de /find (Confirmación + Base de datos) en una sola tarjeta',
      (tester) async {
        const raw = '''
Resumen técnico del ticket.

```copilot-ask-question
{
  "questions": [
    {
      "header": "Confirmación de análisis",
      "question": "¿Deseas que proceda a buscar la causa raíz y la solución de este ticket?",
      "multiSelect": false,
      "allowFreeformInput": false,
      "options": [
        {"label": "Sí, buscar causa raíz y solución", "recommended": true},
        {"label": "No, solo el resumen"}
      ]
    },
    {
      "header": "Base de datos del análisis",
      "question": "¿En qué base de datos deseas realizar el análisis?",
      "multiSelect": false,
      "allowFreeformInput": false,
      "options": [
        {"label": "QA", "recommended": true},
        {"label": "DESA"},
        {"label": "Replica"}
      ]
    }
  ]
}
```
''';
        final parsed = CopilotAskQuestionParser.parse(raw);
        expect(parsed.bundle, isNotNull);
        expect(parsed.bundle!.questions, hasLength(2));

        Map<String, CopilotAskQuestionAnswer>? submitted;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: CopilotAskQuestionCard(
                  bundle: parsed.bundle!,
                  onSubmit: (answers) => submitted = answers,
                ),
              ),
            ),
          ),
        );

        expect(find.text('Confirmación de análisis'), findsOneWidget);
        expect(find.text('Base de datos del análisis'), findsOneWidget);
        expect(find.text('QA'), findsOneWidget);
        expect(find.text('DESA'), findsOneWidget);
        expect(find.text('Replica'), findsOneWidget);

        await tester.tap(find.text('Sí, buscar causa raíz y solución'));
        await tester.pump();
        await tester.tap(find.text('DESA'));
        await tester.pump();
        final submitBtn = find.byKey(
          const ValueKey('copilot_ask_question_submit_btn'),
        );
        await tester.ensureVisible(submitBtn);
        await tester.pump();
        await tester.tap(submitBtn);
        await tester.pump();

        expect(submitted, isNotNull);
        final formatted = parsed.bundle!.formatUserReply(submitted!);
        expect(formatted, contains('Sí, buscar causa raíz y solución'));
        expect(formatted, contains('DESA'));
      },
    );

    test(
      'runPrompt persiste prompts multilínea en archivo temporal y pasa -p apuntando al archivo (y lo limpia al terminar)',
      () async {
        List<String>? capturedArgs;
        String? capturedFileContent;
        File? capturedFile;

        final tempDir = await Directory.systemTemp.createTemp(
          'copilot_prompt_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final service = CopilotCliService.forTesting((
          executable,
          arguments, {
          stdinText,
          workingDirectory,
          required timeout,
          cancelToken,
        }) async {
          capturedArgs = arguments;
          final files = tempDir
              .listSync()
              .whereType<File>()
              .where((f) => f.path.contains('.copilot_prompt_'))
              .toList();
          if (files.isNotEmpty) {
            capturedFile = files.first;
            capturedFileContent = await files.first.readAsString();
          }
          return const CopilotProcessOutput(
            exitCode: 0,
            stdout: 'Respuesta leyendo el archivo temporal',
            stderr: '',
          );
        });

        final result = await service.runPrompt(
          prompt: '# Contexto del Work Item\nLinea 2 con detalles',
          config: const CopilotConfig(cliPath: 'copilot'),
          workingDirectory: tempDir.path,
          useOperationsContext: false,
        );

        expect(result.text, 'Respuesta leyendo el archivo temporal');
        expect(capturedArgs, isNotNull);
        final pIdx = capturedArgs!.indexOf('-p');
        expect(pIdx, greaterThanOrEqualTo(0));
        expect(capturedArgs![pIdx + 1], contains('.copilot_prompt_'));
        expect(
          capturedFileContent,
          '# Contexto del Work Item\nLinea 2 con detalles',
        );
        expect(capturedFile, isNotNull);
        expect(await capturedFile!.exists(), isFalse);
      },
    );
  });
}
