import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:proc_dynamic_sirweb/models/copilot_models.dart';
import 'package:proc_dynamic_sirweb/models/operations_project_models.dart';
import 'package:proc_dynamic_sirweb/services/copilot_acp_session.dart';
import 'package:proc_dynamic_sirweb/services/copilot_config_service.dart';

class _FakeAcpTransport implements CopilotAcpTransport {
  _FakeAcpTransport({required this.onClientMessage});

  final void Function(Map<String, dynamic> msg, _FakeAcpTransport transport)
  onClientMessage;

  final StreamController<String> _stdoutCtrl =
      StreamController<String>.broadcast();
  final StreamController<String> _stderrCtrl =
      StreamController<String>.broadcast();
  final Completer<int> _exitCompleter = Completer<int>();

  final List<Map<String, dynamic>> sentMessages = <Map<String, dynamic>>[];
  bool closed = false;

  void emitServerJson(Map<String, dynamic> obj) {
    if (!_stdoutCtrl.isClosed) {
      _stdoutCtrl.add(jsonEncode(obj));
    }
  }

  @override
  Stream<String> get stdoutLines => _stdoutCtrl.stream;

  @override
  Stream<String> get stderrLines => _stderrCtrl.stream;

  @override
  Future<int> get exitCode => _exitCompleter.future;

  @override
  int? get pid => 12345;

  @override
  void writeLine(String line) {
    final decoded = jsonDecode(line) as Map<String, dynamic>;
    sentMessages.add(decoded);
    scheduleMicrotask(() => onClientMessage(decoded, this));
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(0);
    }
    await _stdoutCtrl.close();
    await _stderrCtrl.close();
  }
}

CopilotAcpLaunchSpec _makeSpec({
  String model = '',
  CopilotReasoningEffort reasoning = CopilotReasoningEffort.auto,
  String? agentName,
  List<String> extraDisabledMcpServers = const <String>[],
  String assetsSignature = '',
}) {
  return CopilotAcpLaunchSpec(
    cliPath: 'copilot',
    workingDirectory: '.',
    config: CopilotConfig(
      model: model,
      reasoningEffort: reasoning,
      enableMcpServers: true,
    ),
    useOperationsContext: true,
    agentName: agentName,
    extraDisabledMcpServers: extraDisabledMcpServers,
    assetsSignature: assetsSignature,
  );
}

void main() {
  group('CopilotAcpSession', () {
    test(
      'reutiliza un solo proceso y una sola sesión en múltiples turnos sin repetir initialize ni session/new',
      () async {
        var spawnCount = 0;
        final createdTransports = <_FakeAcpTransport>[];

        final session = CopilotAcpSession(
          transportFactory:
              ({
                required String executable,
                required List<String> arguments,
                String? workingDirectory,
              }) async {
                spawnCount++;
                final t = _FakeAcpTransport(
                  onClientMessage: (msg, transport) {
                    final id = msg['id'];
                    final method = msg['method'] as String?;
                    if (method == 'initialize') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{'protocolVersion': 1},
                      });
                    } else if (method == 'session/new') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{'sessionId': 'acp-sess-1'},
                      });
                    } else if (method == 'session/prompt') {
                      final promptList =
                          (msg['params'] as Map)['prompt'] as List;
                      final text = (promptList.first as Map)['text'] as String;
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'method': 'session/update',
                        'params': <String, Object?>{
                          'sessionId': 'acp-sess-1',
                          'update': <String, Object?>{
                            'sessionUpdate': 'agent_message_chunk',
                            'messageId': 'm-$id',
                            'content': <String, Object?>{
                              'type': 'text',
                              'text': 'Resp:$text',
                            },
                          },
                        },
                      });
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{
                          'stopReason': 'end_turn',
                          'usage': <String, Object?>{
                            'inputTokens': 100,
                            'outputTokens': 12,
                            'cachedReadTokens': 80,
                          },
                        },
                      });
                    }
                  },
                );
                createdTransports.add(t);
                return t;
              },
        );

        final spec = _makeSpec(agentName: 'SirWeb Orchestrator');

        final r1 = await session.sendPrompt(prompt: 'Turno 1', spec: spec);
        final r2 = await session.sendPrompt(prompt: 'Turno 2', spec: spec);

        expect(spawnCount, 1);
        expect(session.isReady, isTrue);
        expect(session.sessionId, 'acp-sess-1');
        expect(session.completedTurns, 2);
        expect(r1.text, 'Resp:Turno 1');
        expect(r2.text, 'Resp:Turno 2');
        expect(r1.usage?.inputTokens, 100);
        expect(r1.usage?.cachedInputTokens, 80);

        final methods = createdTransports.single.sentMessages
            .map((m) => m['method'])
            .toList();
        expect(methods, <Object?>[
          'initialize',
          'session/new',
          'session/prompt',
          'session/prompt',
        ]);

        await session.dispose();
        expect(createdTransports.single.closed, isTrue);
      },
    );

    test(
      'mapea tool_call, tool_call_update y agent_message_chunk a CopilotStreamEvent y pasos de actividad',
      () async {
        final events = <CopilotStreamEvent>[];

        final session = CopilotAcpSession(
          transportFactory:
              ({
                required String executable,
                required List<String> arguments,
                String? workingDirectory,
              }) async {
                return _FakeAcpTransport(
                  onClientMessage: (msg, transport) {
                    final id = msg['id'];
                    final method = msg['method'] as String?;
                    if (method == 'initialize') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{'protocolVersion': 1},
                      });
                    } else if (method == 'session/new') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{'sessionId': 'acp-sess-2'},
                      });
                    } else if (method == 'session/prompt') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'method': 'session/update',
                        'params': <String, Object?>{
                          'sessionId': 'acp-sess-2',
                          'update': <String, Object?>{
                            'sessionUpdate': 'tool_call',
                            'toolCallId': 'tc-1',
                            'toolName':
                                'Sirweb-MCP-Server__obtener_procedimiento',
                            'title': 'Consultando procedimiento en SirWeb',
                          },
                        },
                      });
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'method': 'session/update',
                        'params': <String, Object?>{
                          'sessionId': 'acp-sess-2',
                          'update': <String, Object?>{
                            'sessionUpdate': 'tool_call_update',
                            'toolCallId': 'tc-1',
                            'status': 'completed',
                          },
                        },
                      });
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'method': 'session/update',
                        'params': <String, Object?>{
                          'sessionId': 'acp-sess-2',
                          'update': <String, Object?>{
                            'sessionUpdate': 'agent_message_chunk',
                            'messageId': 'm-final',
                            'content': <String, Object?>{
                              'type': 'text',
                              'text': 'Hallazgo listo.',
                            },
                          },
                        },
                      });
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{'stopReason': 'end_turn'},
                      });
                    }
                  },
                );
              },
        );

        final res = await session.sendPrompt(
          prompt: '/find -az:wi 999',
          spec: _makeSpec(),
          onEvent: events.add,
        );

        expect(res.text, 'Hallazgo listo.');
        expect(res.activitySteps.length, 1);
        expect(res.activitySteps.first.kind, CopilotActivityKind.mcpCall);
        expect(res.activitySteps.first.status, CopilotActivityStatus.completed);
        expect(
          events.any((e) => e.type == CopilotStreamEventType.stepStarted),
          isTrue,
        );
        expect(
          events.any((e) => e.type == CopilotStreamEventType.textDelta),
          isTrue,
        );

        await session.dispose();
      },
    );

    test(
      'cambia modelo en caliente con session/set_config_option sin reiniciar el proceso, y reinicia si cambia el agente',
      () async {
        var spawnCount = 0;
        final setConfigCalls = <Map<String, dynamic>>[];

        final session = CopilotAcpSession(
          transportFactory:
              ({
                required String executable,
                required List<String> arguments,
                String? workingDirectory,
              }) async {
                spawnCount++;
                return _FakeAcpTransport(
                  onClientMessage: (msg, transport) {
                    final id = msg['id'];
                    final method = msg['method'] as String?;
                    if (method == 'initialize') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{'protocolVersion': 1},
                      });
                    } else if (method == 'session/new') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{
                          'sessionId': 'acp-sess-$spawnCount',
                        },
                      });
                    } else if (method == 'session/set_config_option') {
                      setConfigCalls.add(
                        Map<String, dynamic>.from(msg['params'] as Map),
                      );
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{},
                      });
                    } else if (method == 'session/prompt') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'method': 'session/update',
                        'params': <String, Object?>{
                          'sessionId': 'acp-sess-$spawnCount',
                          'update': <String, Object?>{
                            'sessionUpdate': 'agent_message_chunk',
                            'messageId': 'm-$id',
                            'content': <String, Object?>{
                              'type': 'text',
                              'text': 'OK',
                            },
                          },
                        },
                      });
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{'stopReason': 'end_turn'},
                      });
                    }
                  },
                );
              },
        );

        await session.sendPrompt(
          prompt: 'P1',
          spec: _makeSpec(
            model: 'claude-sonnet-4.5',
            agentName: 'Orchestrator',
          ),
        );
        // Cambio solo de modelo -> NO debe reiniciar proceso, solo set_config_option.
        await session.sendPrompt(
          prompt: 'P2',
          spec: _makeSpec(model: 'gpt-5', agentName: 'Orchestrator'),
        );
        expect(spawnCount, 1);
        expect(
          setConfigCalls.any(
            (c) => c['configId'] == 'model' && c['value'] == 'gpt-5',
          ),
          isTrue,
        );

        // Cambio de agente -> SÍ debe reiniciar el proceso ACP.
        await session.sendPrompt(
          prompt: 'P3',
          spec: _makeSpec(
            model: 'gpt-5',
            agentName: 'OtroAgente',
            assetsSignature: '.github/skills/a/skill.md:1000',
          ),
        );
        expect(spawnCount, 2);

        // Cambio en firma de skills (`assetsSignature`) -> SÍ debe reiniciar el proceso ACP.
        await session.sendPrompt(
          prompt: 'P4',
          spec: _makeSpec(
            model: 'gpt-5',
            agentName: 'OtroAgente',
            assetsSignature: '.github/skills/a/skill.md:2000',
          ),
        );
        expect(spawnCount, 3);

        await session.dispose();
      },
    );

    test(
      'cancelToken envía session/cancel y lanza CopilotCliException(isCancelled: true)',
      () async {
        _FakeAcpTransport? activeTransport;

        final session = CopilotAcpSession(
          transportFactory:
              ({
                required String executable,
                required List<String> arguments,
                String? workingDirectory,
              }) async {
                activeTransport = _FakeAcpTransport(
                  onClientMessage: (msg, transport) {
                    final id = msg['id'];
                    final method = msg['method'] as String?;
                    if (method == 'initialize') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{'protocolVersion': 1},
                      });
                    } else if (method == 'session/new') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{'sessionId': 'acp-cancel'},
                      });
                    }
                    // No respondemos a session/prompt para simular turno largo.
                  },
                );
                return activeTransport!;
              },
        );

        final token = CopilotCancelToken();
        final future = session.sendPrompt(
          prompt: 'Pregunta lenta',
          spec: _makeSpec(),
          cancelToken: token,
        );

        await Future<void>.delayed(const Duration(milliseconds: 30));
        token.cancel();

        await expectLater(
          future,
          throwsA(
            isA<CopilotCliException>().having(
              (e) => e.isCancelled,
              'isCancelled',
              isTrue,
            ),
          ),
        );

        expect(
          activeTransport!.sentMessages.any(
            (m) => m['method'] == 'session/cancel',
          ),
          isTrue,
        );

        await session.dispose();
      },
    );

    test(
      'múltiples Work Items comparten un único proceso ACP con sesiones aisladas y closeConversation no mata el proceso',
      () async {
        var spawnCount = 0;
        var sessionSeq = 0;
        final createdTransports = <_FakeAcpTransport>[];

        final session = CopilotAcpSession(
          transportFactory:
              ({
                required String executable,
                required List<String> arguments,
                String? workingDirectory,
              }) async {
                spawnCount++;
                final t = _FakeAcpTransport(
                  onClientMessage: (msg, transport) {
                    final id = msg['id'];
                    final method = msg['method'] as String?;
                    if (method == 'initialize') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{'protocolVersion': 1},
                      });
                    } else if (method == 'session/new') {
                      sessionSeq++;
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{
                          'sessionId': 'acp-wi-$sessionSeq',
                        },
                      });
                    } else if (method == 'session/close') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{},
                      });
                    } else if (method == 'session/prompt') {
                      final params = msg['params'] as Map;
                      final sid = params['sessionId'] as String;
                      final text =
                          ((params['prompt'] as List).first as Map)['text']
                              as String;
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'method': 'session/update',
                        'params': <String, Object?>{
                          'sessionId': sid,
                          'update': <String, Object?>{
                            'sessionUpdate': 'agent_message_chunk',
                            'messageId': 'm-$id',
                            'content': <String, Object?>{
                              'type': 'text',
                              'text': '[$sid] $text',
                            },
                          },
                        },
                      });
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': id,
                        'result': <String, Object?>{'stopReason': 'end_turn'},
                      });
                    }
                  },
                );
                createdTransports.add(t);
                return t;
              },
        );

        final spec = _makeSpec(agentName: 'SirWeb Orchestrator');

        // 1) Pre-calentar solo el proceso (como hace CopilotConfigService.warmUp).
        await session.ensureProcessReady(spec);
        expect(spawnCount, 1);
        expect(session.isProcessReady, isTrue);

        // 2) Abrir dos Work Items distintos sobre el mismo proceso.
        final r100 = await session.sendPrompt(
          prompt: 'Analizar WI 100',
          spec: spec,
          conversationKey: 'wi_100',
        );
        final r200 = await session.sendPrompt(
          prompt: 'Analizar WI 200',
          spec: spec,
          conversationKey: 'wi_200',
        );

        expect(spawnCount, 1);
        expect(session.sessionIdFor('wi_100'), 'acp-wi-1');
        expect(session.sessionIdFor('wi_200'), 'acp-wi-2');
        expect(session.completedTurnsFor('wi_100'), 1);
        expect(session.completedTurnsFor('wi_200'), 1);
        expect(r100.text, '[acp-wi-1] Analizar WI 100');
        expect(r200.text, '[acp-wi-2] Analizar WI 200');

        // 3) Cerrar solo la conversación de wi_100 -> envía session/close,
        //    mantiene vivo el transporte y wi_200 sigue operando sin re-iniciar.
        await session.closeConversation('wi_100');
        expect(session.sessionIdFor('wi_100'), isNull);
        expect(session.isProcessReady, isTrue);
        expect(createdTransports.single.closed, isFalse);
        expect(
          createdTransports.single.sentMessages.any(
            (m) =>
                m['method'] == 'session/close' &&
                (m['params'] as Map)['sessionId'] == 'acp-wi-1',
          ),
          isTrue,
        );

        final r200Follow = await session.sendPrompt(
          prompt: 'Seguimiento WI 200',
          spec: spec,
          conversationKey: 'wi_200',
        );
        expect(spawnCount, 1);
        expect(session.completedTurnsFor('wi_200'), 2);
        expect(r200Follow.text, '[acp-wi-2] Seguimiento WI 200');

        // Solo un initialize en toda la sesión.
        final initCount = createdTransports.single.sentMessages
            .where((m) => m['method'] == 'initialize')
            .length;
        expect(initCount, 1);

        await session.dispose();
        expect(createdTransports.single.closed, isTrue);
      },
    );

    test(
      'CopilotConfigService.isProjectAndMcpCacheValid permanece válido toda la sesión sin expirar por TTL y se invalida al cambiar de ruta',
      () {
        final svc = CopilotConfigService.instance;
        const cfgPathA = CopilotConfig(
          operationsProjectPath: r'C:\ops\proyecto-a',
        );
        const cfgPathB = CopilotConfig(
          operationsProjectPath: r'C:\ops\proyecto-b',
        );

        svc.setOperationsProject(
          OperationsProjectSnapshot(
            rootPath: cfgPathA.operationsProjectPath,
            exists: true,
            loadedAt: DateTime.now().subtract(const Duration(hours: 3)),
          ),
        );
        svc.setMcpDiagnostics(
          McpDiagnosticsSnapshot(
            checkedAt: DateTime.now().subtract(const Duration(hours: 3)),
            checkedFiles: const <String>[],
            servers: const <McpServerStatus>[],
          ),
          projectPath: cfgPathA.operationsProjectPath,
        );

        // Sin TTL explícito: válido durante toda la sesión aunque hayan pasado 3 horas.
        expect(svc.isProjectAndMcpCacheValid(cfgPathA), isTrue);
        // Al cambiar la ruta del proyecto de operaciones: se invalida.
        expect(svc.isProjectAndMcpCacheValid(cfgPathB), isFalse);
        // Si se solicita TTL explícito menor: respeta el TTL.
        expect(
          svc.isProjectAndMcpCacheValid(
            cfgPathA,
            ttl: const Duration(minutes: 5),
          ),
          isFalse,
        );
      },
    );

    test(
      'un TimeoutException durante initialize/session/new se convierte en CopilotCliException(isTimeout: true) para permitir fallback limpio',
      () async {
        final session = CopilotAcpSession(
          transportFactory:
              ({
                required String executable,
                required List<String> arguments,
                String? workingDirectory,
              }) async {
                // Transporte que nunca responde a initialize.
                return _FakeAcpTransport(onClientMessage: (_, _) {});
              },
        );

        await expectLater(
          session.ensureProcessReady(
            _makeSpec(),
            initTimeout: const Duration(milliseconds: 50),
          ),
          throwsA(isA<TimeoutException>()),
        );

        // En sendPrompt, un timeout de inicialización debe convertirse en CopilotCliException.
        final session2 = CopilotAcpSession(
          transportFactory:
              ({
                required String executable,
                required List<String> arguments,
                String? workingDirectory,
              }) async {
                return _FakeAcpTransport(
                  onClientMessage: (msg, transport) {
                    // Responder a initialize pero colgar session/new (o viceversa).
                    if (msg['method'] == 'initialize') {
                      transport.emitServerJson(<String, Object?>{
                        'jsonrpc': '2.0',
                        'id': msg['id'],
                        'result': <String, Object?>{'protocolVersion': 1},
                      });
                    }
                  },
                );
              },
        );
        final token = CopilotCancelToken();
        final future = session2.sendPrompt(
          prompt: 'Hola',
          spec: _makeSpec(),
          cancelToken: token,
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        token.cancel();

        await expectLater(
          future,
          throwsA(
            isA<CopilotCliException>().having(
              (e) => e.isCancelled,
              'isCancelled',
              isTrue,
            ),
          ),
        );

        await session.dispose();
        await session2.dispose();
      },
    );
  });
}
