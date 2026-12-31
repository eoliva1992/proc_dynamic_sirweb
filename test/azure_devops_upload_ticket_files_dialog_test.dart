import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_auth_service.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/services/connection_status_service.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_exporter_service.dart';
import 'package:proc_dynamic_sirweb/services/note_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_attachment_preview_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_upload_ticket_files_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/native_diff_viewer.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    NoteService.setHttpClientForTesting(
      MockClient((_) async => http.Response('{"success":true,"data":{}}', 200)),
    );
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    await AzureDevOpsAuthService.instance.saveCredentials(
      mode: AzureDevOpsAuthMode.pat,
      token: 'pat-upload-files-test',
    );
  });

  tearDown(() {
    AzureDevOpsService.setHttpClientForTesting(null);
    NoteService.setHttpClientForTesting(null);
    ConnectionStatusService.instance.stopHeartbeatForTesting();
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
  });

  DeployTicket buildSampleTicket() {
    return DeployTicket(
      id: 'tk-upload-1',
      version: 1,
      tipoSolicitud: 'Azure DevOps',
      numeroSolicitud: '339737',
      url: 'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/339737',
      database: 'Desa',
      databaseDestino: 'QA',
    );
  }

  Future<TempDeployExportResult> createTempExportFixture() async {
    final tempDir = await Directory.systemTemp.createTemp(
      'sirweb_pase_azdo_test_',
    );
    final f1 = File('${tempDir.path}${Platform.pathSeparator}01-script.sql');
    final f2 = File(
      '${tempDir.path}${Platform.pathSeparator}pase_archivo_20261207.xlsx',
    );
    final f3 = File(
      '${tempDir.path}${Platform.pathSeparator}pase_script_20261207.sql',
    );
    await f1.writeAsString('SELECT 1 FROM DUAL;\n');
    await f2.writeAsBytes([1, 2, 3, 4, 5]);
    await f3.writeAsString('INSERT INTO PASEAMBIENTESCRIPT VALUES (1);\n');

    return TempDeployExportResult(
      tempDirectory: tempDir,
      files: [
        ExportedDeployFile(
          nombreArchivo: '01-script.sql',
          rutaCompleta: f1.path,
          categoria: 'SQL',
          byteSize: await f1.length(),
        ),
        ExportedDeployFile(
          nombreArchivo: 'pase_archivo_20261207.xlsx',
          rutaCompleta: f2.path,
          categoria: 'EXCEL',
          byteSize: await f2.length(),
        ),
        ExportedDeployFile(
          nombreArchivo: 'pase_script_20261207.sql',
          rutaCompleta: f3.path,
          categoria: 'SCRIPT_AUDITORIA',
          byteSize: await f3.length(),
        ),
      ],
    );
  }

  http.Response buildDetailResponse({
    int rev = 5,
    List<Map<String, dynamic>> attachments = const [],
  }) {
    return http.Response(
      jsonEncode({
        'success': true,
        'data': {
          'summary': {
            'id': 339737,
            'rev': rev,
            'workItemType': 'Task',
            'title': 'Pase SirWeb Test',
            'state': 'En Curso',
          },
          'attachments': attachments,
          'relations': const [],
          'comments': const [],
        },
      }),
      200,
    );
  }

  test('TempDeployExportResult.cleanup elimina la carpeta temporal', () async {
    final fixture = await createTempExportFixture();
    expect(fixture.tempDirectory.existsSync(), isTrue);
    expect(fixture.isCleanedUp, isFalse);

    await fixture.cleanup();
    expect(fixture.tempDirectory.existsSync(), isFalse);
    expect(fixture.isCleanedUp, isTrue);

    // Idempotente
    await fixture.cleanup();
    expect(fixture.isCleanedUp, isTrue);
  });

  testWidgets(
    'selecciona todos por defecto, sube solo los seleccionados y elimina carpeta temporal',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final uploadedFileNames = <String>[];
      final uploadedAttachments = <Map<String, dynamic>>[];

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path.endsWith('/workitems/339737')) {
            return buildDetailResponse(
              rev: 5 + uploadedAttachments.length,
              attachments: uploadedAttachments,
            );
          }
          if (request.method == 'POST' &&
              request.url.path.endsWith('/workitems/339737/adjuntos')) {
            final body = request.body;
            final match = RegExp(
              r'name="fileName"\r?\n\r?\n([^\r\n]+)',
            ).firstMatch(body);
            final fileName = match?.group(1) ?? 'unknown';
            uploadedFileNames.add(fileName);
            uploadedAttachments.add({
              'id': 'att-${uploadedAttachments.length + 1}',
              'fileName': fileName,
              'url': 'https://dev.azure.com/att/${uploadedAttachments.length}',
              'size': 20,
            });
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 'att-${uploadedAttachments.length}',
                  'fileName': fileName,
                  'url': 'https://dev.azure.com/att',
                  'size': 20,
                },
              }),
              200,
            );
          }
          return http.Response('{"success":false,"message":"Not found"}', 404);
        }),
      );

      // Crear fixture antes del FakeAsync del test
      final createdTemp = await tester.runAsync(createTempExportFixture);
      expect(createdTemp, isNotNull);
      addTearDown(() async {
        await createdTemp!.cleanup();
      });
      var mutatedCalled = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showAzureDevOpsUploadTicketFilesDialog(
                    context,
                    ticket: buildSampleTicket(),
                    workItemId: 339737,
                    tempExporter: ({required ticket, onProgress}) async =>
                        createdTemp!,
                    onMutated: () => mutatedCalled = true,
                  );
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Por defecto deben estar seleccionados los 3 archivos
      expect(find.textContaining('3 de 3 seleccionados'), findsOneWidget);
      expect(find.text('Subir 3 archivos'), findsOneWidget);
      expect(createdTemp!.tempDirectory.existsSync(), isTrue);

      // Desmarcar el segundo archivo (Excel)
      await tester.tap(find.text('pase_archivo_20261207.xlsx'));
      await tester.pump();

      expect(find.textContaining('2 de 3 seleccionados'), findsOneWidget);
      expect(find.text('Subir 2 archivos'), findsOneWidget);

      // Subir los 2 seleccionados (usa File.readAsBytes real en disco)
      await tester.runAsync(() async {
        await tester.tap(find.text('Subir 2 archivos'));
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(uploadedFileNames, ['01-script.sql', 'pase_script_20261207.sql']);
      expect(mutatedCalled, isTrue);

      // La carpeta temporal debe haber sido eliminada automáticamente tras subir
      expect(createdTemp.tempDirectory.existsSync(), isFalse);
      expect(createdTemp.isCleanedUp, isTrue);
      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'al cancelar en modo temporal elimina la carpeta temporal sin subir',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var uploadCalls = 0;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path.endsWith('/workitems/339737')) {
            return buildDetailResponse();
          }
          if (request.method == 'POST') {
            uploadCalls++;
          }
          return http.Response('{"success":true,"data":{}}', 200);
        }),
      );

      final createdTemp = await tester.runAsync(createTempExportFixture);
      expect(createdTemp, isNotNull);
      addTearDown(() async {
        await createdTemp!.cleanup();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showAzureDevOpsUploadTicketFilesDialog(
                    context,
                    ticket: buildSampleTicket(),
                    workItemId: 339737,
                    tempExporter: ({required ticket, onProgress}) async =>
                        createdTemp!,
                  );
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(createdTemp!.tempDirectory.existsSync(), isTrue);

      await tester.runAsync(() async {
        await tester.tap(find.text('Cancelar'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();

      expect(uploadCalls, 0);
      expect(createdTemp.tempDirectory.existsSync(), isFalse);
      ConnectionStatusService.instance.stopHeartbeatForTesting();
      expect(createdTemp.isCleanedUp, isTrue);
    },
  );

  testWidgets(
    'en modo preGeneratedFiles (desde Exportar Pase) no borra los archivos en disco',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final userExportFixture = await tester.runAsync(createTempExportFixture);
      expect(userExportFixture, isNotNull);
      addTearDown(() async {
        await userExportFixture!.cleanup();
      });

      final uploadedFileNames = <String>[];
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path.endsWith('/workitems/339737')) {
            return buildDetailResponse();
          }
          if (request.method == 'POST' &&
              request.url.path.endsWith('/workitems/339737/adjuntos')) {
            final match = RegExp(
              r'name="fileName"\r?\n\r?\n([^\r\n]+)',
            ).firstMatch(request.body);
            uploadedFileNames.add(match?.group(1) ?? 'unknown');
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 'att-1',
                  'fileName': match?.group(1) ?? 'unknown',
                  'url': 'https://dev.azure.com/att/1',
                  'size': 20,
                },
              }),
              200,
            );
          }
          return http.Response('{"success":false,"message":"Not found"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showAzureDevOpsUploadTicketFilesDialog(
                    context,
                    ticket: buildSampleTicket(),
                    workItemId: 339737,
                    preGeneratedFiles: userExportFixture!.files,
                  );
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Subir 3 archivos'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text('Subir 3 archivos'));
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(uploadedFileNames.length, 3);
      // Los archivos de la exportación del usuario deben permanecer intactos
      expect(userExportFixture!.tempDirectory.existsSync(), isTrue);
      for (final f in userExportFixture.files) {
        expect(File(f.rutaCompleta).existsSync(), isTrue);
      }
      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'al reabrir la ventana o pulsar Regenerar genera archivos frescos y limpia la versión anterior',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var version = 1;
      final createdTemps = <TempDeployExportResult>[];
      final exportedTicketNumbers = <String>[];

      addTearDown(() async {
        for (final t in createdTemps) {
          await t.cleanup();
        }
      });

      Future<TempDeployExportResult> buildVersionedTemp(
        DeployTicket ticket,
      ) async {
        final dir = Directory.systemTemp.createTempSync(
          'sirweb_pase_fresh_v${version}_',
        );
        final fileName = '01_RN_${ticket.numeroSolicitud}.sql';
        final file = File('${dir.path}${Platform.pathSeparator}$fileName');
        file.writeAsStringSync(
          '-- version $version\nSELECT $version FROM DUAL;',
        );
        final res = TempDeployExportResult(
          tempDirectory: dir,
          files: [
            ExportedDeployFile(
              nombreArchivo: fileName,
              rutaCompleta: file.path,
              categoria: 'RN',
              byteSize: file.lengthSync(),
            ),
          ],
        );
        createdTemps.add(res);
        return res;
      }

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path.endsWith('/workitems/339737')) {
            return buildDetailResponse();
          }
          return http.Response('{"success":false,"message":"Not found"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showAzureDevOpsUploadTicketFilesDialog(
                    context,
                    ticket: buildSampleTicket(),
                    workItemId: 339737,
                    ticketLoader: () async => DeployTicket(
                      id: 't-1',
                      version: version,
                      tipoSolicitud: 'Azure DevOps',
                      numeroSolicitud: 'V$version',
                      url:
                          'https://dev.azure.com/org/proj/_workitems/edit/339737',
                      database: 'Desa',
                      databaseDestino: 'QA',
                    ),
                    tempExporter: ({required ticket, onProgress}) async {
                      exportedTicketNumbers.add(ticket.numeroSolicitud);
                      return buildVersionedTemp(ticket);
                    },
                  );
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      );

      // 1ra apertura -> V1
      await tester.tap(find.text('Abrir'));
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(exportedTicketNumbers, ['V1']);
      expect(find.text('01_RN_V1.sql'), findsOneWidget);
      expect(createdTemps.length, 1);
      expect(createdTemps[0].tempDirectory.existsSync(), isTrue);

      // Simulamos cambios en el ticket/BD y pulsamos Regenerar
      version = 2;
      await tester.runAsync(() async {
        await tester.tap(find.byIcon(Icons.autorenew_rounded));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(exportedTicketNumbers, ['V1', 'V2']);
      expect(find.text('01_RN_V1.sql'), findsNothing);
      expect(find.text('01_RN_V2.sql'), findsOneWidget);
      // La carpeta temporal V1 debió eliminarse antes de generar V2
      expect(createdTemps[0].tempDirectory.existsSync(), isFalse);
      expect(createdTemps[0].isCleanedUp, isTrue);
      expect(createdTemps[1].tempDirectory.existsSync(), isTrue);

      // Cerrar ventana -> limpia V2
      await tester.runAsync(() async {
        await tester.tap(find.text('Cancelar'));
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(createdTemps[1].tempDirectory.existsSync(), isFalse);
      expect(createdTemps[1].isCleanedUp, isTrue);

      // 2da apertura -> V3 fresco
      version = 3;
      await tester.tap(find.text('Abrir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(exportedTicketNumbers, ['V1', 'V2', 'V3']);
      expect(find.text('01_RN_V3.sql'), findsOneWidget);
      expect(createdTemps.length, 3);
      expect(createdTemps[2].tempDirectory.existsSync(), isTrue);

      // Cerrar finalmente -> limpia V3
      await tester.runAsync(() async {
        await tester.tap(find.text('Cancelar').last);
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(createdTemps[2].tempDirectory.existsSync(), isFalse);
      expect(createdTemps[2].isCleanedUp, isTrue);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'permite previsualizar el contenido de un archivo generado sin alterar la selección',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final createdTemp = await tester.runAsync(createTempExportFixture);
      expect(createdTemp, isNotNull);
      addTearDown(() async {
        await createdTemp!.cleanup();
      });

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path.endsWith('/workitems/339737')) {
            return buildDetailResponse();
          }
          return http.Response('{"success":false,"message":"Not found"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showAzureDevOpsUploadTicketFilesDialog(
                    context,
                    ticket: buildSampleTicket(),
                    workItemId: 339737,
                    tempExporter: ({required ticket, onProgress}) async =>
                        createdTemp!,
                  );
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Subir 3 archivos'), findsOneWidget);
      final filePreviewIcons = find.descendant(
        of: find.byType(ListView),
        matching: find.byIcon(Icons.visibility_outlined),
      );
      expect(filePreviewIcons, findsNWidgets(3));

      // Pulsar el botón de vista previa del primer archivo (01-script.sql)
      await tester.tap(filePreviewIcons.first);
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Debe mostrarse el visor con el contenido del script SQL y botón copiar
      expect(
        find.textContaining('SELECT 1 FROM DUAL;', findRichText: true),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.copy_rounded), findsOneWidget);

      // Cerrar visor y verificar que siguen los 3 archivos seleccionados
      await tester.tap(find.byTooltip('Cerrar').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Subir 3 archivos'), findsOneWidget);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'muestra diff estilo Git lado a lado por defecto con opción a unificado y archivo completo',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final dir = Directory.systemTemp.createTempSync('sirweb_pase_diff_');
      final file = File(
        '${dir.path}${Platform.pathSeparator}SIR.PR_CALCULO.sql',
      );
      file.writeAsStringSync(
        'CREATE OR REPLACE PROCEDURE SIR.PR_CALCULO AS\n'
        'BEGIN\n'
        '  v_total := 200;\n'
        'END;\n/\n',
      );
      final tempRes = TempDeployExportResult(
        tempDirectory: dir,
        files: [
          ExportedDeployFile(
            nombreArchivo: 'SIR.PR_CALCULO.sql',
            rutaCompleta: file.path,
            categoria: 'PROC',
            byteSize: file.lengthSync(),
            objectName: 'PR_CALCULO',
            objectType: 'PROCEDURE',
            sourceAmbiente: 'Desa',
            targetAmbiente: 'QA',
            diffSourceText: file.readAsStringSync(),
          ),
        ],
      );
      addTearDown(() async {
        await tempRes.cleanup();
      });

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path.endsWith('/workitems/339737')) {
            return buildDetailResponse();
          }
          return http.Response('{"success":false,"message":"Not found"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showAzureDevOpsUploadTicketFilesDialog(
                    context,
                    ticket: buildSampleTicket(),
                    workItemId: 339737,
                    tempExporter: ({required ticket, onProgress}) async =>
                        tempRes,
                    diffLoader: (f) async => LocalFileDiffData(
                      origText:
                          'CREATE OR REPLACE PROCEDURE SIR.PR_CALCULO AS\n'
                          'BEGIN\n'
                          '  v_total := 100;\n'
                          'END;\n/\n',
                      modText: f.diffSourceText ?? '',
                      origLabel: 'QA (actual)',
                      modLabel: 'Desa (pase)',
                    ),
                  );
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Al ser un objeto de BD con ambiente destino, muestra el ícono de diff
      expect(find.byIcon(Icons.difference_outlined), findsOneWidget);
      await tester.tap(find.byIcon(Icons.difference_outlined));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Debe abrir por defecto en modo Cambios + Lado a lado
      final diffViewerSbs = tester.widget<NativeDiffViewer>(
        find.byType(NativeDiffViewer),
      );
      expect(diffViewerSbs.sideBySide, isTrue);
      expect(find.text('QA (actual)'), findsOneWidget);
      expect(find.text('Desa (pase)'), findsOneWidget);
      expect(find.text('+1'), findsOneWidget);
      expect(find.text('-1'), findsOneWidget);

      // Cambiar a vista Unificado
      await tester.tap(find.text('Unificado'));
      await tester.pump();
      final diffViewerUnified = tester.widget<NativeDiffViewer>(
        find.byType(NativeDiffViewer),
      );
      expect(diffViewerUnified.sideBySide, isFalse);

      // Cambiar a vista Archivo completo
      await tester.tap(find.text('Archivo'));
      await tester.pump();
      expect(find.byType(NativeDiffViewer), findsNothing);
      expect(
        find.textContaining('v_total := 200;', findRichText: true),
        findsOneWidget,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'cuando el destino es PROD muestra etiqueta vs Replica (Prod) y nota de Replica en el diff',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final dir = Directory.systemTemp.createTempSync('sirweb_pase_prod_');
      final file = File('${dir.path}${Platform.pathSeparator}PK_COBRANZAS.sql');
      file.writeAsStringSync(
        'CREATE OR REPLACE PACKAGE PK_COBRANZAS AS\n'
        '  v_new NUMBER;\n'
        'END;\n/\n',
      );
      final tempRes = TempDeployExportResult(
        tempDirectory: dir,
        files: [
          ExportedDeployFile(
            nombreArchivo: 'PK_COBRANZAS.sql',
            rutaCompleta: file.path,
            categoria: 'PCK',
            byteSize: file.lengthSync(),
            objectName: 'PK_COBRANZAS',
            objectType: 'PACKAGE',
            sourceAmbiente: 'DESA',
            targetAmbiente: 'PROD',
            diffSourceText: file.readAsStringSync(),
          ),
        ],
      );
      addTearDown(() async {
        await tempRes.cleanup();
      });

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path.endsWith('/workitems/339737')) {
            return buildDetailResponse();
          }
          return http.Response('{"success":false,"message":"Not found"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showAzureDevOpsUploadTicketFilesDialog(
                    context,
                    ticket: buildSampleTicket(),
                    workItemId: 339737,
                    tempExporter: ({required ticket, onProgress}) async =>
                        tempRes,
                    diffLoader: (f) async => LocalFileDiffData(
                      origText:
                          'CREATE OR REPLACE PACKAGE PK_COBRANZAS AS\n'
                          '  v_old NUMBER;\n'
                          'END;\n/\n',
                      modText: f.diffSourceText ?? '',
                      origLabel: 'Replica (ref. PROD)',
                      modLabel: 'DESA (pase)',
                      infoNote: 'Lectura vía Replica (act. 2x/día desde Prod)',
                    ),
                  );
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(
        find.byTooltip('Ver cambios vs Replica (Prod) / contenido'),
        findsOneWidget,
      );
      await tester.tap(find.byIcon(Icons.difference_outlined));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Cambios (vs Replica (Prod))'), findsOneWidget);
      expect(find.text('Replica (ref. PROD)'), findsOneWidget);
      expect(
        find.text('Lectura vía Replica (act. 2x/día desde Prod)'),
        findsOneWidget,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'recuerda la última configuración del visor diff (Unificado y Todo) al volver a abrir',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final dir = Directory.systemTemp.createTempSync('sirweb_pase_prefs_');
      final file = File('${dir.path}${Platform.pathSeparator}SIR.PR_PREFS.sql');
      file.writeAsStringSync(
        'CREATE OR REPLACE PROCEDURE SIR.PR_PREFS AS\n'
        'BEGIN\n'
        '  v_total := 200;\n'
        'END;\n/\n',
      );
      final tempRes = TempDeployExportResult(
        tempDirectory: dir,
        files: [
          ExportedDeployFile(
            nombreArchivo: 'SIR.PR_PREFS.sql',
            rutaCompleta: file.path,
            categoria: 'PROC',
            byteSize: file.lengthSync(),
            objectName: 'PR_PREFS',
            objectType: 'PROCEDURE',
            sourceAmbiente: 'Desa',
            targetAmbiente: 'QA',
            diffSourceText: file.readAsStringSync(),
          ),
        ],
      );
      addTearDown(() async {
        await tempRes.cleanup();
      });

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path.endsWith('/workitems/339737')) {
            return buildDetailResponse();
          }
          return http.Response('{"success":false,"message":"Not found"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showAzureDevOpsUploadTicketFilesDialog(
                    context,
                    ticket: buildSampleTicket(),
                    workItemId: 339737,
                    tempExporter: ({required ticket, onProgress}) async =>
                        tempRes,
                    diffLoader: (f) async => LocalFileDiffData(
                      origText:
                          'CREATE OR REPLACE PROCEDURE SIR.PR_PREFS AS\n'
                          'BEGIN\n'
                          '  v_total := 100;\n'
                          'END;\n/\n',
                      modText: f.diffSourceText ?? '',
                      origLabel: 'QA (actual)',
                      modLabel: 'Desa (pase)',
                    ),
                  );
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Primera apertura: valores por defecto (Lado a lado + Solo cambios)
      await tester.tap(find.byIcon(Icons.difference_outlined));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      var viewer = tester.widget<NativeDiffViewer>(
        find.byType(NativeDiffViewer),
      );
      expect(viewer.sideBySide, isTrue);
      expect(viewer.showAllLines, isFalse);

      // Cambiar a Unificado y a Todo
      await tester.tap(find.text('Unificado'));
      await tester.pump();
      await tester.tap(find.text('Solo cambios'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      viewer = tester.widget<NativeDiffViewer>(find.byType(NativeDiffViewer));
      expect(viewer.sideBySide, isFalse);
      expect(viewer.showAllLines, isTrue);

      // Cerrar visor y volver a abrir: debe recordar Unificado + Todo
      await tester.tap(find.byTooltip('Cerrar').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.byIcon(Icons.difference_outlined));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      viewer = tester.widget<NativeDiffViewer>(find.byType(NativeDiffViewer));
      expect(viewer.sideBySide, isFalse);
      expect(viewer.showAllLines, isTrue);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'con selectBeforeGenerate=true permite elegir artefactos y complementos antes de generar y cambiar selección',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final ticketWithArtifacts = DeployTicket(
        id: 't-sel-1',
        version: 1,
        tipoSolicitud: 'Azure DevOps',
        numeroSolicitud: '339737',
        url: 'https://dev.azure.com/org/proj/_workitems/edit/339737',
        database: 'Desa',
        databaseDestino: 'Prod',
        reglasNegocio: const ['RN_A', 'RN_B'],
      );

      final capturedCalls =
          <({List<String> rnCodes, bool includeExcel, bool includeAudit})>[];
      final createdTemps = <TempDeployExportResult>[];
      addTearDown(() async {
        for (final t in createdTemps) {
          await t.cleanup();
        }
      });

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path.endsWith('/workitems/339737')) {
            return buildDetailResponse();
          }
          return http.Response('{"success":false,"message":"Not found"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showAzureDevOpsUploadTicketFilesDialog(
                    context,
                    ticket: ticketWithArtifacts,
                    workItemId: 339737,
                    selectBeforeGenerate: true,
                    selectiveTempExporter:
                        ({
                          required ticket,
                          includeExcel = true,
                          includeAuditScript = true,
                          onProgress,
                        }) async {
                          capturedCalls.add((
                            rnCodes: List<String>.from(ticket.reglasNegocio),
                            includeExcel: includeExcel,
                            includeAudit: includeAuditScript,
                          ));
                          final dir = Directory.systemTemp.createTempSync(
                            'sirweb_pase_sel_',
                          );
                          final files = <ExportedDeployFile>[];
                          for (final r in ticket.reglasNegocio) {
                            final f = File(
                              '${dir.path}${Platform.pathSeparator}$r.sql',
                            );
                            f.writeAsStringSync('-- $r');
                            files.add(
                              ExportedDeployFile(
                                nombreArchivo: '$r.sql',
                                rutaCompleta: f.path,
                                categoria: 'RN',
                                byteSize: f.lengthSync(),
                              ),
                            );
                          }
                          final res = TempDeployExportResult(
                            tempDirectory: dir,
                            files: files,
                          );
                          createdTemps.add(res);
                          return res;
                        },
                  );
                },
                child: const Text('Abrir'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // No debe generar todavía; muestra el paso previo de selección
      expect(capturedCalls, isEmpty);
      expect(find.text('Generar y continuar'), findsOneWidget);
      expect(find.text('RN_A'), findsOneWidget);
      expect(find.text('RN_B'), findsOneWidget);

      // Desmarcar RN_B, Excel y Auditoría
      await tester.tap(find.text('RN_B'));
      await tester.pump();
      await tester.tap(find.text('Incluir Excel del pase'));
      await tester.pump();
      await tester.tap(find.text('Incluir script de auditoría'));
      await tester.pump();

      // Si desmarcamos también RN_A, el botón debe deshabilitarse
      await tester.tap(find.text('RN_A'));
      await tester.pump();
      final genBtnDisabled = tester.widget<FilledButton>(
        find.byKey(const ValueKey('azure_upload_generate_continue_btn')),
      );
      expect(genBtnDisabled.onPressed, isNull);

      // Volver a marcar RN_A y generar
      await tester.tap(find.text('RN_A'));
      await tester.pump();

      await tester.runAsync(() async {
        await tester.tap(
          find.byKey(const ValueKey('azure_upload_generate_continue_btn')),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(capturedCalls.length, 1);
      expect(capturedCalls.first.rnCodes, ['RN_A']);
      expect(capturedCalls.first.includeExcel, isFalse);
      expect(capturedCalls.first.includeAudit, isFalse);
      expect(find.text('RN_A.sql'), findsOneWidget);
      expect(find.text('RN_B.sql'), findsNothing);
      expect(createdTemps.first.tempDirectory.existsSync(), isTrue);

      // Pulsar "Cambiar selección" debe limpiar la carpeta temporal anterior y volver al selector
      await tester.runAsync(() async {
        await tester.tap(find.text('Cambiar selección'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();

      expect(createdTemps.first.isCleanedUp, isTrue);
      expect(createdTemps.first.tempDirectory.existsSync(), isFalse);
      expect(find.text('Generar y continuar'), findsOneWidget);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );
}
