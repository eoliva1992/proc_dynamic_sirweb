import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:proc_dynamic_sirweb/models/deploy_script_config.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/models/reverse_sql_config.dart';
import 'package:proc_dynamic_sirweb/models/sql_execution.dart';
import 'package:proc_dynamic_sirweb/models/sql_http_trace.dart';
import 'package:proc_dynamic_sirweb/services/deploy_script_config_service.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_exporter_service.dart';
import 'package:proc_dynamic_sirweb/services/excel_exporter_service.dart';
import 'package:proc_dynamic_sirweb/services/schema_service.dart';
import 'package:proc_dynamic_sirweb/services/sql_executor_service.dart';

class _FakeSchemaService implements SchemaService {
  final Map<String, ({String spec, String? body})> sources;
  final Map<String, List<({String name, String value})>> infos;

  _FakeSchemaService({this.sources = const {}, this.infos = const {}});

  @override
  Future<({String spec, String? body})> getObjectSource(
    String objectName,
    String objectType, {
    String? ambiente,
  }) async {
    final key = '$ambiente|$objectType|$objectName'.toUpperCase();
    if (sources.containsKey(key)) {
      return sources[key]!;
    }
    // Si no está registrado para ese ambiente, simular que no se encontró
    throw Exception('No se encontro codigo fuente para $objectName');
  }

  @override
  Future<List<({String name, String value})>> getObjectInfo(
    String objectName,
    String objectType, {
    String? ambiente,
  }) async {
    final key = '$ambiente|$objectType|$objectName'.toUpperCase();
    return infos[key] ?? [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSqlExecutorService implements SqlExecutorService {
  @override
  void Function(SqlHttpTraceEntry)? onHttpTrace;

  _FakeSqlExecutorService();

  @override
  Future<SqlQueryResult> executeSelect(
    String sql, {
    required String ambiente,
    required String owner,
    String? sessionId,
    int maxRows = 1000,
    int timeoutSegundos = 30,
    Map<String, dynamic>? binds,
    http.Client? client,
    bool Function()? cancelado,
    void Function(SqlHttpTraceEntry)? onTrace,
  }) async {
    return const SqlQueryResult(
      columns: [
        SqlColumn(name: 'CD_PRODUCTO', dataType: 'NUMBER'),
        SqlColumn(name: 'DE_PRODUCTO', dataType: 'VARCHAR2'),
      ],
      rows: [
        [10, 'SEGURO MEDICO'],
      ],
      returnedRows: 1,
      truncated: false,
      durationMs: 5,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ExcelExporterService', () {
    test('genera archivo XLSX estándar OpenXML con sharedStrings y metadatos', () {
      final headers = ['NM_SCRIPT', 'FE_PASE', 'VERSION'];
      final rows = [
        ['01-eoliva-Calculo-20261026-V1.sql', '26/10/2026', 1],
        ['02-eoliva-ConfigReverse-20261026-V1.sql', '26/10/2026', 1],
      ];

      final bytes = ExcelExporterService.instance.generateXlsx(
        sheetName: 'Pase Git',
        headers: headers,
        rows: rows,
      );

      expect(bytes, isA<Uint8List>());
      expect(bytes.isNotEmpty, isTrue);
      // Verificar cabecera ZIP estándar sin Data Descriptor (bit 3 = 0x08 en byte 6)
      expect(bytes[0], equals(0x50)); // 'P'
      expect(bytes[1], equals(0x4B)); // 'K'
      expect(bytes[6] & 0x08, equals(0));

      // Descomprimir el archivo ZIP para verificar los archivos OpenXML generados
      final archive = ZipDecoder().decodeBytes(bytes);
      final fileNames = archive.files.map((f) => f.name).toList();

      expect(fileNames.contains('[Content_Types].xml'), isTrue);
      expect(fileNames.contains('_rels/.rels'), isTrue);
      expect(fileNames.contains('docProps/core.xml'), isTrue);
      expect(fileNames.contains('docProps/app.xml'), isTrue);
      expect(fileNames.contains('xl/workbook.xml'), isTrue);
      expect(fileNames.contains('xl/_rels/workbook.xml.rels'), isTrue);
      expect(fileNames.contains('xl/worksheets/sheet1.xml'), isTrue);
      expect(fileNames.contains('xl/styles.xml'), isTrue);
      expect(fileNames.contains('xl/sharedStrings.xml'), isTrue);

      String readXml(String name) =>
          utf8.decode(archive.findFile(name)!.content as List<int>);

      final sheetXml = readXml('xl/worksheets/sheet1.xml');
      expect(sheetXml.contains('<dimension ref="A1:C3"/>'), isTrue);
      expect(sheetXml.contains('<sheetViews>'), isTrue);
      expect(sheetXml.contains('t="s"'), isTrue);
      expect(sheetXml.contains('inlineStr'), isFalse);
      expect(
        sheetXml.contains('Pase Git'),
        isFalse,
      ); // el nombre está en workbook.xml

      final sharedStringsXml = readXml('xl/sharedStrings.xml');
      // 3 headers + 4 celdas de texto (2 fechas repetidas) => count=7, uniqueCount=6
      expect(sharedStringsXml.contains('count="7"'), isTrue);
      expect(sharedStringsXml.contains('uniqueCount="6"'), isTrue);
      expect(sharedStringsXml.contains('<t>NM_SCRIPT</t>'), isTrue);
      expect(
        sharedStringsXml.contains('<t>01-eoliva-Calculo-20261026-V1.sql</t>'),
        isTrue,
      );
      expect(sharedStringsXml.contains('<t>26/10/2026</t>'), isTrue);

      final workbookXml = readXml('xl/workbook.xml');
      expect(workbookXml.contains('name="Pase Git"'), isTrue);

      final contentTypesXml = readXml('[Content_Types].xml');
      expect(
        contentTypesXml.contains('PartName="/xl/sharedStrings.xml"'),
        isTrue,
      );
      expect(contentTypesXml.contains('PartName="/docProps/core.xml"'), isTrue);
      expect(contentTypesXml.contains('PartName="/docProps/app.xml"'), isTrue);
    });

    test('maneja caracteres especiales XML, espacios y hojas sin filas', () {
      final bytes = ExcelExporterService.instance.generateXlsx(
        sheetName: 'Hoja & <1>',
        headers: ['COL A', 'COL B'],
        rows: [
          [' texto con espacios ', 'a & b < c > d'],
        ],
      );

      final archive = ZipDecoder().decodeBytes(bytes);
      final sharedStringsXml = utf8.decode(
        archive.findFile('xl/sharedStrings.xml')!.content as List<int>,
      );
      expect(
        sharedStringsXml.contains(
          '<t xml:space="preserve"> texto con espacios </t>',
        ),
        isTrue,
      );
      expect(
        sharedStringsXml.contains('<t>a &amp; b &lt; c &gt; d</t>'),
        isTrue,
      );

      final emptyBytes = ExcelExporterService.instance.generateXlsx(
        sheetName: 'Vacia',
        headers: const ['A', 'B'],
        rows: const [],
      );
      final emptyArchive = ZipDecoder().decodeBytes(emptyBytes);
      final emptySheetXml = utf8.decode(
        emptyArchive.findFile('xl/worksheets/sheet1.xml')!.content as List<int>,
      );
      expect(emptySheetXml.contains('<dimension ref="A1:B1"/>'), isTrue);
    });
  });

  group('DeployTicketExporterService - Nombres y Utilidades', () {
    test(
      'sanitizeRuleName limpia guiones, números y caracteres especiales',
      () {
        expect(
          DeployTicketExporterService.sanitizeRuleName('PR_REGLA_CALCULO_1'),
          equals('PRREGLACALCULO'),
        );
        expect(
          DeployTicketExporterService.sanitizeRuleName('RN-EMISION_V2'),
          equals('RNEMISIONV'),
        );
        expect(
          DeployTicketExporterService.sanitizeRuleName('CotizaSugerida'),
          equals('CotizaSugerida'),
        );
      },
    );

    test(
      'formatDateYmd y formatTimestamp devuelven formatos esperados sin caracteres especiales',
      () {
        final date = DateTime(2026, 10, 22, 8, 58, 35);
        expect(
          DeployTicketExporterService.formatDateYmd(date),
          equals('20261022'),
        );
        expect(
          DeployTicketExporterService.formatTimestamp(date),
          equals('20261022085835'),
        );
        expect(
          DeployTicketExporterService.formatDateDdMmYyyy(date),
          equals('22/10/2026'),
        );
      },
    );

    test('capitalize transforma texto adecuadamente', () {
      expect(
        DeployTicketExporterService.capitalize('matriz'),
        equals('Matriz'),
      );
      expect(
        DeployTicketExporterService.capitalize('FRESHSERVER'),
        equals('Freshserver'),
      );
    });

    test('exportarTicket genera estructura completa de archivos y auditoría', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'deploy_export_test_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final ticket = DeployTicket(
        version: 1,
        autoriza: 'ARTORRES',
        url: '//dev.azure.com/humanoseguros/SirWeb/_workitems/edit/330701',
        tipoSolicitud: 'Matriz',
        numeroSolicitud: '1366',
        usuarioCrea: 'EOLIVA',
        database: 'DESA',
        databaseDestino: 'PROD',
        reglasNegocio: ['PR_REGLA_1'],
        procedimientos: ['PR_ACTUALIZA'],
        paquetes: ['PKG_TEST'],
        funciones: ['FN_CALC'],
        triggers: ['TRG_AUDIT'],
        objetos: ['TP_ITEM'],
        sql: [
          DeployTicketScript(
            nombre: 'migracion.sql',
            contenido: 'SELECT 1 FROM DUAL;',
          ),
        ],
        reverseSql: [
          DeployTicketScript(
            nombre: 'rev_config.yaml',
            contenido:
                'dbconfig:\n  tables:\n    - name: test_tbl\n      dml: merge',
          ),
        ],
        bloqueLogico: [DeployTicketScript(nombre: 'BLK_1', contenido: 'NULL;')],
      );

      final exporter = DeployTicketExporterService();
      final files = await exporter.exportarTicket(
        ticket: ticket,
        targetDirectoryPath: tempDir.path,
      );

      expect(files.isNotEmpty, isTrue);

      final fileNames = files.map((f) => f.nombreArchivo).toList();

      // Debe incluir script RN con nomenclatura de bloque lógico (sin guiones/underscores en nombre de regla, con fecha yyyymmdd)
      final rnFile = fileNames.firstWhere((n) => n.contains('PRREGLA'));
      expect(rnFile, matches(r'^block-eoliva-PRREGLA-\d{8}-V1\.sql$'));

      // Debe incluir script SQL iniciando en 01- (RN no consume posición)
      final sqlFile = fileNames.firstWhere((n) => n.contains('migracion'));
      expect(sqlFile, matches(r'^01-eoliva-migracion-\d{8}-V1\.sql$'));

      // Debe incluir script RSQL continuando la secuencia en 02-
      final rsqlFile = fileNames.firstWhere(
        (n) => n.contains('rev_configReverse'),
      );
      expect(
        rsqlFile,
        matches(r'^02-eoliva-rev_configReverse\d{8}-\d{8}-V1\.sql$'),
      );

      // Debe incluir Paquete PAQUETE.sql
      expect(fileNames.contains('PKG_TEST.sql'), isTrue);

      // Debe incluir Procedimientos, Funciones, Triggers y Objetos con DUENO.NOMBRE.sql
      expect(fileNames.any((n) => n.endsWith('.PR_ACTUALIZA.sql')), isTrue);
      expect(fileNames.any((n) => n.endsWith('.FN_CALC.sql')), isTrue);
      expect(fileNames.any((n) => n.endsWith('.TRG_AUDIT.sql')), isTrue);
      expect(fileNames.any((n) => n.endsWith('.TP_ITEM.sql')), isTrue);

      // Debe incluir BLK envuelto en block-usuario-nombre-ddmmyyyy-yyyymmdd-Vversion.sql
      final blkFile = fileNames.firstWhere(
        (n) => n.startsWith('block-eoliva-BLK_1'),
      );
      expect(blkFile, matches(r'^block-eoliva-BLK_1\d{8}-\d{8}-V1\.sql$'));

      // La carpeta final debe llamarse PaseScriptAmbiente+fecha(yyyymmdd)+_+numeroSolicitud
      final todayYmd = DeployTicketExporterService.formatDateYmd(
        DateTime.now(),
      );
      final targetFolder = Directory(
        '${tempDir.path}/PaseScriptAmbiente${todayYmd}_1366',
      );
      expect(await targetFolder.exists(), isTrue);

      // Todos los archivos generados deben residir directamente dentro de PaseScriptAmbiente+fecha(yyyymmdd)+_+numeroSolicitud
      expect(await File('${targetFolder.path}/$rnFile').exists(), isTrue);
      expect(await File('${targetFolder.path}/$sqlFile').exists(), isTrue);

      // Debe incluir el Excel pase_archivo_timestamp.xlsx directamente en esa carpeta
      final excelFile = fileNames.firstWhere(
        (n) => n.startsWith('pase_archivo_') && n.endsWith('.xlsx'),
      );
      expect(excelFile, isNotNull);
      expect(await File('${targetFolder.path}/$excelFile').exists(), isTrue);

      // Debe incluir el script de auditoría pase_script_timestamp.sql directamente en esa carpeta
      final auditFile = fileNames.firstWhere(
        (n) => n.startsWith('pase_script_') && n.endsWith('.sql'),
      );
      expect(auditFile, isNotNull);
      expect(await File('${targetFolder.path}/$auditFile').exists(), isTrue);

      final auditContent = await File(
        '${targetFolder.path}/$auditFile',
      ).readAsString();
      expect(auditContent.contains('INSERT INTO PASEAMBIENTESCRIPT'), isTrue);
      expect(auditContent.contains('ARTORRES'), isTrue);
      expect(auditContent.contains('EOLIVA'), isTrue);
      expect(auditContent.contains('Matriz'), isTrue);
      expect(auditContent.contains('1366'), isTrue);
      expect(auditContent.contains('330701'), isTrue);
      // Por defecto includeHrEjecucion es false: HR_EJECUCION debe quedar NULL en SQL y vacío en Excel
      expect(auditContent.contains(",NULL,NULL,NULL,'"), isTrue);

      final excelBytes = await File(
        '${targetFolder.path}/$excelFile',
      ).readAsBytes();
      final excelArchive = ZipDecoder().decodeBytes(excelBytes);
      final sheetXml = utf8.decode(
        excelArchive.findFile('xl/worksheets/sheet1.xml')!.content as List<int>,
      );
      final sharedStringsXml = utf8.decode(
        excelArchive.findFile('xl/sharedStrings.xml')!.content as List<int>,
      );
      expect(sheetXml.contains('<c r="I1"'), isTrue);
      expect(sharedStringsXml.contains('<t>HR_EJECUCION</t>'), isTrue);
      expect(sheetXml.contains('<c r="I2"'), isFalse);
    });

    test(
      'exportarTicket llena HR_EJECUCION en Excel y SQL solo cuando ticket.hrEjecucion tiene valor',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_export_hr_ejecucion_test_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final ticket = DeployTicket(
          version: 1,
          autoriza: 'ARTORRES',
          url: 'https://dev.azure.com/humanoseguros/App/_workitems/edit/1',
          tipoSolicitud: 'Matriz',
          numeroSolicitud: '555',
          usuarioCrea: 'EOLIVA',
          database: 'DESA',
          databaseDestino: 'PROD',
          hrEjecucion: '14:30',
          sql: const [
            DeployTicketScript(
              nombre: 'script_hr.sql',
              contenido: 'SELECT 1 FROM DUAL;',
            ),
          ],
        );

        final exporter = DeployTicketExporterService(
          configService: DeployScriptConfigService.forTesting(
            initialConfig: DeployScriptConfig.empty(),
          ),
        );

        final files = await exporter.exportarTicket(
          ticket: ticket,
          targetDirectoryPath: tempDir.path,
        );

        final excelFile = files.firstWhere((f) => f.categoria == 'EXCEL');
        final excelBytes = await File(excelFile.rutaCompleta).readAsBytes();
        final excelArchive = ZipDecoder().decodeBytes(excelBytes);
        final sheetXml = utf8.decode(
          excelArchive.findFile('xl/worksheets/sheet1.xml')!.content
              as List<int>,
        );
        final sharedStringsXml = utf8.decode(
          excelArchive.findFile('xl/sharedStrings.xml')!.content as List<int>,
        );
        expect(sheetXml.contains('<c r="I1"'), isTrue);
        expect(sheetXml.contains('<c r="I2"'), isTrue);
        expect(sharedStringsXml.contains('<t>14:30</t>'), isTrue);

        final auditFile = files.firstWhere(
          (f) => f.categoria == 'SCRIPT_AUDITORIA',
        );
        final auditContent = await File(auditFile.rutaCompleta).readAsString();
        expect(auditContent.contains(",NULL,NULL,'14:30','https://"), isTrue);
      },
    );

    test(
      'exportarTicket reemplaza el contenido previo si la carpeta PaseScriptAmbiente ya existe',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_export_replace_test_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final todayYmd = DeployTicketExporterService.formatDateYmd(
          DateTime.now(),
        );
        final targetFolder = Directory(
          '${tempDir.path}/PaseScriptAmbiente${todayYmd}_999',
        );
        await targetFolder.create(recursive: true);

        // Crear un archivo obsoleto en la carpeta
        final oldFile = File('${targetFolder.path}/archivo_obsoleto.txt');
        await oldFile.writeAsString('contenido antiguo');
        expect(await oldFile.exists(), isTrue);

        final ticket = DeployTicket(
          version: 1,
          autoriza: 'USER',
          tipoSolicitud: 'Sysid',
          numeroSolicitud: '999',
          usuarioCrea: 'DEV',
          database: 'DESA',
          databaseDestino: 'PROD',
          reglasNegocio: ['RN_TEST'],
        );

        final exporter = DeployTicketExporterService();
        final files = await exporter.exportarTicket(
          ticket: ticket,
          targetDirectoryPath: tempDir.path,
        );

        // La carpeta debe existir y el archivo antiguo debe haber sido eliminado/reemplazado
        expect(await targetFolder.exists(), isTrue);
        expect(await oldFile.exists(), isFalse);
        expect(files.isNotEmpty, isTrue);
      },
    );

    test(
      'exportarTicket genera PaseScriptAmbiente sin guion bajo cuando no hay numeroSolicitud',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_export_no_num_test_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final todayYmd = DeployTicketExporterService.formatDateYmd(
          DateTime.now(),
        );
        final targetFolder = Directory(
          '${tempDir.path}/PaseScriptAmbiente$todayYmd',
        );

        final ticket = DeployTicket(
          version: 1,
          autoriza: 'USER',
          tipoSolicitud: 'Sysid',
          numeroSolicitud: '',
          usuarioCrea: 'DEV',
          database: 'DESA',
          databaseDestino: 'PROD',
          reglasNegocio: ['RN_TEST'],
        );

        final exporter = DeployTicketExporterService();
        final files = await exporter.exportarTicket(
          ticket: ticket,
          targetDirectoryPath: tempDir.path,
        );

        expect(await targetFolder.exists(), isTrue);
        expect(files.isNotEmpty, isTrue);
      },
    );

    test(
      'exportarTicket genera UPDATE en vez de MERGE cuando dml es update',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_export_update_test_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final ticket = DeployTicket(
          version: 1,
          autoriza: 'USER',
          tipoSolicitud: 'Sysid',
          numeroSolicitud: '999',
          usuarioCrea: 'DEV',
          database: 'DESA',
          databaseDestino: 'PROD',
          reverseSql: [
            DeployTicketScript(
              nombre: 'config_reverse.yaml',
              contenido: '''dbconfig:
  tables:
    - name: PRODUCTO
      dml: update
      columns: DE_PRODUCTO
      filters:
        CD_PRODUCTO: "= 10"
''',
            ),
          ],
        );

        final exporter = DeployTicketExporterService(
          sqlExecutorService: _FakeSqlExecutorService(),
        );
        final files = await exporter.exportarTicket(
          ticket: ticket,
          targetDirectoryPath: tempDir.path,
        );

        final rsqlExported = files.firstWhere((f) => f.categoria == 'RSQL');
        final rsqlContent = await File(
          rsqlExported.rutaCompleta,
        ).readAsString();

        // Debe generar UPDATE con WHERE según la condición especificada y no MERGE
        expect(rsqlContent.contains('UPDATE PRODUCTO SET'), isTrue);
        expect(rsqlContent.contains('WHERE CD_PRODUCTO = 10'), isTrue);
        expect(rsqlContent.contains('MERGE INTO PRODUCTO'), isFalse);
      },
    );

    test('MERGE no debe actualizar Primary Keys en UPDATE SET', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'deploy_export_merge_pk_test_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final ticket = DeployTicket(
        version: 1,
        autoriza: 'USER',
        tipoSolicitud: 'Sysid',
        numeroSolicitud: '999',
        usuarioCrea: 'DEV',
        database: 'DESA',
        databaseDestino: 'PROD',
        reverseSql: [
          DeployTicketScript(
            nombre: 'config_reverse_merge.yaml',
            contenido: '''dbconfig:
  tables:
    - name: PRODUCTO
      dml: merge
      filters:
        CD_PRODUCTO: "= 10"
''',
          ),
        ],
      );

      final exporter = DeployTicketExporterService(
        sqlExecutorService: _FakeSqlExecutorService(),
      );
      final files = await exporter.exportarTicket(
        ticket: ticket,
        targetDirectoryPath: tempDir.path,
      );

      final rsqlExported = files.firstWhere((f) => f.categoria == 'RSQL');
      final rsqlContent = await File(rsqlExported.rutaCompleta).readAsString();

      expect(rsqlContent.contains('MERGE INTO PRODUCTO'), isTrue);
      expect(
        rsqlContent.contains('ON (T.CD_PRODUCTO = S.CD_PRODUCTO)'),
        isTrue,
      );
      // En UPDATE SET NO debe aparecer la PK ni la clave de ON
      expect(
        rsqlContent.contains('UPDATE SET T.DE_PRODUCTO = S.DE_PRODUCTO'),
        isTrue,
      );
      expect(
        rsqlContent.contains('UPDATE SET T.CD_PRODUCTO = S.CD_PRODUCTO'),
        isFalse,
      );
    });

    test('INSERT, MERGE y UPDATE respetan set_columns modificando columnas', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'deploy_export_set_columns_test_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final ticket = DeployTicket(
        version: 1,
        autoriza: 'USER',
        tipoSolicitud: 'Sysid',
        numeroSolicitud: '999',
        usuarioCrea: 'DEV',
        database: 'DESA',
        databaseDestino: 'PROD',
        reverseSql: [
          DeployTicketScript(
            nombre: 'config_reverse_set_cols.yaml',
            contenido: '''dbconfig:
  tables:
    - name: PRODUCTO
      dml: insert
      filters:
        CD_PRODUCTO: "= 10"
      set_columns:
        DE_PRODUCTO: "'PRODUCTO OVERRIDDEN'"
    - name: PRODUCTO
      dml: merge
      filters:
        CD_PRODUCTO: "= 10"
      set_columns:
        DE_PRODUCTO: "'PRODUCTO MERGE OVERRIDDEN'"
    - name: PRODUCTO
      dml: update
      filters:
        CD_PRODUCTO: "= 10"
      set_columns:
        DE_PRODUCTO: "'PRODUCTO UPD OVERRIDDEN'"
''',
          ),
        ],
      );

      final exporter = DeployTicketExporterService(
        sqlExecutorService: _FakeSqlExecutorService(),
        configService: DeployScriptConfigService.forTesting(
          initialConfig: DeployScriptConfig.empty(),
        ),
      );
      final files = await exporter.exportarTicket(
        ticket: ticket,
        targetDirectoryPath: tempDir.path,
      );

      final rsqlExported = files.firstWhere((f) => f.categoria == 'RSQL');
      final rsqlContent = await File(rsqlExported.rutaCompleta).readAsString();

      // 1. En INSERT debe haber reemplazado el valor de DE_PRODUCTO
      expect(
        rsqlContent.contains(
          "INSERT INTO PRODUCTO (CD_PRODUCTO, DE_PRODUCTO) VALUES (10, 'PRODUCTO OVERRIDDEN');",
        ),
        isTrue,
      );

      // 2. En MERGE debe usar el valor modificado en la proyección SELECT de DUAL
      expect(
        rsqlContent.contains(
          "SELECT 10 AS CD_PRODUCTO, 'PRODUCTO MERGE OVERRIDDEN' AS DE_PRODUCTO FROM DUAL",
        ),
        isTrue,
      );

      // 3. En UPDATE debe usar el valor modificado en el SET
      expect(
        rsqlContent.contains(
          "UPDATE PRODUCTO SET DE_PRODUCTO = 'PRODUCTO UPD OVERRIDDEN' WHERE CD_PRODUCTO = 10;",
        ),
        isTrue,
      );
    });

    test('UPDATE no debe actualizar Primary Keys en SET', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'deploy_export_update_pk_test_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final ticket = DeployTicket(
        version: 1,
        autoriza: 'USER',
        tipoSolicitud: 'Sysid',
        numeroSolicitud: '999',
        usuarioCrea: 'DEV',
        database: 'DESA',
        databaseDestino: 'PROD',
        reverseSql: [
          DeployTicketScript(
            nombre: 'config_reverse_upd.yaml',
            contenido: '''dbconfig:
  tables:
    - name: PRODUCTO
      dml: update
      filters:
        CD_PRODUCTO: "= 10"
''',
          ),
        ],
      );

      final exporter = DeployTicketExporterService(
        sqlExecutorService: _FakeSqlExecutorService(),
        configService: DeployScriptConfigService.forTesting(
          initialConfig: DeployScriptConfig.empty(),
        ),
      );
      final files = await exporter.exportarTicket(
        ticket: ticket,
        targetDirectoryPath: tempDir.path,
      );

      final rsqlExported = files.firstWhere((f) => f.categoria == 'RSQL');
      final rsqlContent = await File(rsqlExported.rutaCompleta).readAsString();

      // Debe actualizar solo DE_PRODUCTO, y CD_PRODUCTO debe estar solo en el WHERE
      expect(
        rsqlContent.contains(
          "UPDATE PRODUCTO SET DE_PRODUCTO = 'SEGURO MEDICO' WHERE CD_PRODUCTO = 10;",
        ),
        isTrue,
      );
      expect(rsqlContent.contains('CD_PRODUCTO = 10,'), isFalse);
    });

    test(
      'formatSqlStringOrClob fragmenta cadenas mayores a 3000 caracteres en bloques TO_CLOB',
      () {
        final hugeText = 'X' * 6500;
        final formatted = DeployTicketExporterService.formatSqlStringOrClob(
          hugeText,
          isClob: true,
        );
        expect(
          formatted,
          contains(
            "TO_CLOB('${'X' * 3000}') || TO_CLOB('${'X' * 3000}') || TO_CLOB('${'X' * 500}')",
          ),
        );
      },
    );

    test(
      'formatSqlStringOrClob envuelve CLOB <= 3000 en TO_CLOB y string normal en comillas simples',
      () {
        expect(
          DeployTicketExporterService.formatSqlStringOrClob(
            'HOLA',
            isClob: false,
          ),
          "'HOLA'",
        );
        expect(
          DeployTicketExporterService.formatSqlStringOrClob(
            'HOLA',
            isClob: true,
          ),
          "TO_CLOB('HOLA')",
        );
      },
    );

    test(
      'crearDirectorioYArchivos genera carpeta, index.txt y archivos SQL de scripts',
      () async {
        final tempBase = await Directory.systemTemp.createTemp(
          'deploy_create_files_test_',
        );
        addTearDown(() => tempBase.delete(recursive: true));

        const ticket = DeployTicket(
          id: 'ticket-test-local',
          version: 2,
          autoriza: 'TESTUSER',
          url:
              'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/44219',
          tipoSolicitud: 'Matriz',
          numeroSolicitud: '1234',
          sql: [
            DeployTicketScript(
              id: 'sql-1',
              nombre: 'alter_table_clientes.sql',
              contenido: 'ALTER TABLE CLIENTES ADD (ACTIVO NUMBER(1));',
            ),
          ],
          reverseSql: [
            DeployTicketScript(
              id: 'rsql-1',
              nombre: 'reversa_clientes.sql',
              contenido: 'ALTER TABLE CLIENTES DROP COLUMN ACTIVO;',
            ),
          ],
          bloqueLogico: [
            DeployTicketScript(
              id: 'blk-1',
              nombre: 'bloque_inicial',
              contenido: 'DBMS_OUTPUT.PUT_LINE(1);',
            ),
          ],
          reglasNegocio: ['PR_TEST_REG'],
        );

        final exporter = DeployTicketExporterService(
          configService: DeployScriptConfigService.forTesting(
            initialConfig: DeployScriptConfig.empty(),
          ),
        );
        final files = await exporter.crearDirectorioYArchivos(
          ticket: ticket,
          rootDirectoryPath: tempBase.path,
          folderName: ticket.suggestedFolderName,
        );

        expect(ticket.suggestedFolderName, '44219_1234');

        final targetFolder = Directory(
          '${tempBase.path}${Platform.pathSeparator}44219_1234',
        );
        expect(await targetFolder.exists(), isTrue);

        final indexFile = File(
          '${targetFolder.path}${Platform.pathSeparator}index.txt',
        );
        expect(await indexFile.exists(), isTrue);
        final indexText = await indexFile.readAsString();
        expect(indexText.contains('V:2'), isTrue);
        expect(indexText.contains('AUT:TESTUSER'), isTrue);
        expect(indexText.contains('NUSOL:1234'), isTrue);

        final sqlFile = File(
          '${targetFolder.path}${Platform.pathSeparator}alter_table_clientes.sql',
        );
        expect(await sqlFile.exists(), isTrue);
        expect(
          await sqlFile.readAsString(),
          'ALTER TABLE CLIENTES ADD (ACTIVO NUMBER(1));',
        );

        final rsqlFile = File(
          '${targetFolder.path}${Platform.pathSeparator}reversa_clientes.sql',
        );
        expect(await rsqlFile.exists(), isTrue);
        expect(
          await rsqlFile.readAsString(),
          'ALTER TABLE CLIENTES DROP COLUMN ACTIVO;',
        );

        final blkFile = File(
          '${targetFolder.path}${Platform.pathSeparator}bloque_inicial.sql',
        );
        expect(await blkFile.exists(), isTrue);

        final rnFile = File(
          '${targetFolder.path}${Platform.pathSeparator}PR_TEST_REG.sql',
        );
        expect(await rnFile.exists(), isTrue);

        expect(files.length, greaterThanOrEqualTo(5));
      },
    );

    test(
      'crearDirectorioYArchivos preserva extensiones originales (.yaml, .yml) y no duplica .sql',
      () async {
        final tempBase = await Directory.systemTemp.createTemp(
          'deploy_preserve_ext_test_',
        );
        addTearDown(() => tempBase.delete(recursive: true));

        const ticket = DeployTicket(
          id: 'ticket-test-yaml-ext',
          version: 1,
          autoriza: 'TESTUSER',
          tipoSolicitud: 'Matriz',
          numeroSolicitud: '9999',
          sql: [
            DeployTicketScript(
              id: 'sql-1',
              nombre: 'script_con_extension.sql',
              contenido: 'SELECT 1 FROM DUAL;',
            ),
            DeployTicketScript(
              id: 'sql-2',
              nombre: 'script_sin_extension',
              contenido: 'SELECT 2 FROM DUAL;',
            ),
          ],
          reverseSql: [
            DeployTicketScript(
              id: 'rsql-yaml',
              nombre: 'config.yaml',
              contenido: 'version: 1\ntables: []',
            ),
            DeployTicketScript(
              id: 'rsql-yml',
              nombre: 'filtros.yml',
              contenido: 'version: 1\ntables: []',
            ),
            DeployTicketScript(
              id: 'rsql-raw',
              nombre: 'reversa_datos',
              contenido: 'version: 1\ntables: []',
            ),
          ],
          reglasNegocio: ['RN_PRECIO.sql', 'RN_DESCUENTO'],
        );

        final exporter = DeployTicketExporterService.instance;
        final files = await exporter.crearDirectorioYArchivos(
          ticket: ticket,
          rootDirectoryPath: tempBase.path,
          folderName: 'ticket_ext_test',
        );

        final targetFolder = Directory(
          '${tempBase.path}${Platform.pathSeparator}ticket_ext_test',
        );
        expect(await targetFolder.exists(), isTrue);

        // Archivos esperados
        final yamlFile = File(
          '${targetFolder.path}${Platform.pathSeparator}config.yaml',
        );
        expect(
          await yamlFile.exists(),
          isTrue,
          reason: 'config.yaml debe mantenerse con su extensión original',
        );

        // Asegurar que no se creó config.yaml.sql
        final badYamlSql = File(
          '${targetFolder.path}${Platform.pathSeparator}config.yaml.sql',
        );
        expect(
          await badYamlSql.exists(),
          isFalse,
          reason: 'NO debe crear config.yaml.sql',
        );

        final ymlFile = File(
          '${targetFolder.path}${Platform.pathSeparator}filtros.yml',
        );
        expect(await ymlFile.exists(), isTrue);

        final badYmlSql = File(
          '${targetFolder.path}${Platform.pathSeparator}filtros.yml.sql',
        );
        expect(await badYmlSql.exists(), isFalse);

        final rawRsqlFile = File(
          '${targetFolder.path}${Platform.pathSeparator}reversa_datos.yaml',
        );
        expect(
          await rawRsqlFile.exists(),
          isTrue,
          reason: 'RSQL sin extensión debe adoptar .yaml por defecto',
        );

        final sqlWithExt = File(
          '${targetFolder.path}${Platform.pathSeparator}script_con_extension.sql',
        );
        expect(await sqlWithExt.exists(), isTrue);

        final sqlWithoutExt = File(
          '${targetFolder.path}${Platform.pathSeparator}script_sin_extension.sql',
        );
        expect(await sqlWithoutExt.exists(), isTrue);

        final rnWithExt = File(
          '${targetFolder.path}${Platform.pathSeparator}RN_PRECIO.sql',
        );
        expect(await rnWithExt.exists(), isTrue);

        final rnWithoutExt = File(
          '${targetFolder.path}${Platform.pathSeparator}RN_DESCUENTO.sql',
        );
        expect(await rnWithoutExt.exists(), isTrue);

        expect(files.any((f) => f.nombreArchivo == 'config.yaml'), isTrue);
        expect(files.any((f) => f.nombreArchivo == 'config.yaml.sql'), isFalse);
      },
    );

    test(
      'crearDirectorioYArchivos genera archivos de procedimientos con fallback de comentario si no hay conexion',
      () async {
        final tempBase = await Directory.systemTemp.createTemp(
          'deploy_proc_folder_test_',
        );
        addTearDown(() => tempBase.delete(recursive: true));

        const ticket = DeployTicket(
          id: 'ticket-test-proc-folder',
          version: 1,
          autoriza: 'TESTUSER',
          tipoSolicitud: 'Matriz',
          numeroSolicitud: '1206',
          procedimientos: ['PROC_VALOR_MT_MAX_ACTIVIDAD'],
        );

        final exporter = DeployTicketExporterService.instance;
        final files = await exporter.crearDirectorioYArchivos(
          ticket: ticket,
          rootDirectoryPath: tempBase.path,
          folderName: 'ticket_proc_test',
        );

        final targetFolder = Directory(
          '${tempBase.path}${Platform.pathSeparator}ticket_proc_test',
        );
        expect(await targetFolder.exists(), isTrue);

        final procFile = files.firstWhere((f) => f.categoria == 'PROC');
        expect(
          procFile.nombreArchivo.contains('PROC_VALOR_MT_MAX_ACTIVIDAD'),
          isTrue,
        );
        final fileOnDisk = File(procFile.rutaCompleta);
        expect(await fileOnDisk.exists(), isTrue);
        final content = await fileOnDisk.readAsString();
        expect(content.contains('PROC_VALOR_MT_MAX_ACTIVIDAD'), isTrue);
      },
    );

    test(
      'exportarTicket separa tablas con split_file: true en archivos P2, P3 e incrementa posicion',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_export_split_test_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final now = DateTime.now();
        final fechaDdmmyyyy = DeployTicketExporterService.formatDateDdmmyyyy(
          now,
        );
        final fechaYmd = DeployTicketExporterService.formatDateYmd(now);

        const yamlContent = '''
dbconfig:
  tables:
    - dml: merge
      name: TABLA_UNO
      pk_add: true
      filters:
        id: "= 1"
    - dml: insert
      name: TABLA_DOS
      split_file: true
      filters:
        id: "= 2"
    - dml: update
      name: TABLA_TRES
      split_file: true
      filters:
        id: "= 3"
''';

        final ticket = DeployTicket(
          id: 'ticket-split-rsql',
          version: 1,
          autoriza: 'TESTUSER',
          tipoSolicitud: 'Normal',
          numeroSolicitud: '1234',
          usuarioCrea: 'EOLIVA',
          reverseSql: [
            const DeployTicketScript(
              nombre: 'configReverse.yaml',
              contenido: yamlContent,
            ),
          ],
        );

        final exporter = DeployTicketExporterService();
        final files = await exporter.exportarTicket(
          ticket: ticket,
          targetDirectoryPath: tempDir.path,
        );

        final fileNames = files.map((f) => f.nombreArchivo).toList();

        // 1. Archivo base con TABLA_UNO (sin split_file): posición 01
        final baseFile = fileNames.firstWhere(
          (n) => n.contains('configReverseReverse$fechaDdmmyyyy-'),
        );
        expect(
          baseFile,
          '01-eoliva-configReverseReverse$fechaDdmmyyyy-$fechaYmd-V1.sql',
        );

        // 2. Archivo para TABLA_DOS (split_file P2): posición 02
        final p2File = fileNames.firstWhere(
          (n) => n.contains('configReverseReverse${fechaDdmmyyyy}P2-'),
        );
        expect(
          p2File,
          '02-eoliva-configReverseReverse${fechaDdmmyyyy}P2-$fechaYmd-V1.sql',
        );

        // 3. Archivo para TABLA_TRES (split_file P3): posición 03
        final p3File = fileNames.firstWhere(
          (n) => n.contains('configReverseReverse${fechaDdmmyyyy}P3-'),
        );
        expect(
          p3File,
          '03-eoliva-configReverseReverse${fechaDdmmyyyy}P3-$fechaYmd-V1.sql',
        );

        // Comprobar contenido generado en cada uno desde disco
        final baseObj = files.firstWhere((f) => f.nombreArchivo == baseFile);
        final baseContent = await File(baseObj.rutaCompleta).readAsString();
        expect(baseContent.contains('TABLA_UNO'), isTrue);
        expect(baseContent.contains('TABLA_DOS'), isFalse);
        expect(baseContent.contains('TABLA_TRES'), isFalse);

        final p2Obj = files.firstWhere((f) => f.nombreArchivo == p2File);
        final p2Content = await File(p2Obj.rutaCompleta).readAsString();
        expect(p2Content.contains('TABLA_DOS'), isTrue);
        expect(p2Content.contains('TABLA_UNO'), isFalse);

        final p3Obj = files.firstWhere((f) => f.nombreArchivo == p3File);
        final p3Content = await File(p3Obj.rutaCompleta).readAsString();
        expect(p3Content.contains('TABLA_TRES'), isTrue);
        expect(p3Content.contains('TABLA_UNO'), isFalse);
      },
    );

    test(
      'exportarTicket respeta el orden estricto de YAML cuando split_file esta en primer lugar y tablas agrupadas despues',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_export_split_order_test_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final now = DateTime.now();
        final fechaDdmmyyyy = DeployTicketExporterService.formatDateDdmmyyyy(
          now,
        );
        final fechaYmd = DeployTicketExporterService.formatDateYmd(now);

        // PROCEDIMIENTODINAMICO con split_file en posición 1, luego tablas sin split agrupadas
        const yamlContent = '''
dbconfig:
  tables:
    - dml: merge
      name: PROCEDIMIENTODINAMICO
      split_file: true
      filters:
        cd_procedimiento: "= 'PR_TEST'"
    - dml: insert
      name: TABLA_AGRUPADA_A
      filters:
        id: "= 1"
    - dml: insert
      name: TABLA_AGRUPADA_B
      filters:
        id: "= 2"
''';

        final ticket = DeployTicket(
          id: 'ticket-split-first-rsql',
          version: 1,
          autoriza: 'TESTUSER',
          tipoSolicitud: 'Normal',
          numeroSolicitud: '9999',
          usuarioCrea: 'EOLIVA',
          reverseSql: [
            const DeployTicketScript(
              nombre: 'configReverse.yaml',
              contenido: yamlContent,
            ),
          ],
        );

        final exporter = DeployTicketExporterService();
        final files = await exporter.exportarTicket(
          ticket: ticket,
          targetDirectoryPath: tempDir.path,
        );

        final fileNames = files.map((f) => f.nombreArchivo).toList();

        // 1. Archivo para PROCEDIMIENTODINAMICO (split_file en primera posición): debe tener posición 01
        final p1File = fileNames.firstWhere(
          (n) => n.contains('configReverseReverse$fechaDdmmyyyy-'),
        );
        expect(
          p1File,
          '01-eoliva-configReverseReverse$fechaDdmmyyyy-$fechaYmd-V1.sql',
        );

        // 2. Archivo para las tablas agrupadas contiguas (A y B): debe tener posición 02 y sufijo P2
        final p2File = fileNames.firstWhere(
          (n) => n.contains('configReverseReverse${fechaDdmmyyyy}P2-'),
        );
        expect(
          p2File,
          '02-eoliva-configReverseReverse${fechaDdmmyyyy}P2-$fechaYmd-V1.sql',
        );

        // Validar que PROCEDIMIENTODINAMICO esté en el primer archivo y NO las tablas agrupadas
        final p1Obj = files.firstWhere((f) => f.nombreArchivo == p1File);
        final p1Content = await File(p1Obj.rutaCompleta).readAsString();
        expect(p1Content.contains('PROCEDIMIENTODINAMICO'), isTrue);
        expect(p1Content.contains('TABLA_AGRUPADA_A'), isFalse);
        expect(p1Content.contains('TABLA_AGRUPADA_B'), isFalse);

        // Validar que el archivo P2 contenga AMBAS tablas agrupadas juntas
        final p2Obj = files.firstWhere((f) => f.nombreArchivo == p2File);
        final p2Content = await File(p2Obj.rutaCompleta).readAsString();
        expect(p2Content.contains('TABLA_AGRUPADA_A'), isTrue);
        expect(p2Content.contains('TABLA_AGRUPADA_B'), isTrue);
        expect(p2Content.contains('PROCEDIMIENTODINAMICO'), isFalse);
      },
    );

    test(
      'exportarTicket respeta orden personalizado cuando una parte split_file se intercala con SQL manteniendo su sufijo P2/P3',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_export_split_interleaved_test_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final now = DateTime.now();
        final fechaDdmmyyyy = DeployTicketExporterService.formatDateDdmmyyyy(
          now,
        );
        final fechaYmd = DeployTicketExporterService.formatDateYmd(now);

        const yamlContent = '''
dbconfig:
  tables:
    - dml: merge
      name: TABLA_LOTE
      filters:
        id: "= 1"
    - dml: insert
      name: TABLA_SPLIT_P2
      split_file: true
      filters:
        id: "= 2"
''';

        final ticket = DeployTicket(
          id: 'ticket-split-interleaved',
          version: 1,
          autoriza: 'TESTUSER',
          tipoSolicitud: 'Normal',
          numeroSolicitud: '9998',
          usuarioCrea: 'EOLIVA',
          sql: const [
            DeployTicketScript(
              nombre: 'medio.sql',
              contenido: 'SELECT 1 FROM DUAL;',
            ),
          ],
          reverseSql: const [
            DeployTicketScript(nombre: 'datos.yaml', contenido: yamlContent),
          ],
          ordenEjecucion: const [
            DeployTicketOrderItem(
              categoria: 'RSQL',
              nombre: 'datos.yaml',
              nuOrden: 1,
              splitPart: 2,
            ),
            DeployTicketOrderItem(
              categoria: 'SQL',
              nombre: 'medio.sql',
              nuOrden: 2,
            ),
            DeployTicketOrderItem(
              categoria: 'RSQL',
              nombre: 'datos.yaml',
              nuOrden: 3,
              splitPart: 1,
            ),
          ],
        );

        final exporter = DeployTicketExporterService();
        final files = await exporter.exportarTicket(
          ticket: ticket,
          targetDirectoryPath: tempDir.path,
        );

        final scriptFiles = files
            .where((f) => f.categoria == 'RSQL' || f.categoria == 'SQL')
            .toList();

        expect(scriptFiles.length, 3);
        expect(
          scriptFiles[0].nombreArchivo,
          '01-eoliva-datosReverse${fechaDdmmyyyy}P2-$fechaYmd-V1.sql',
        );
        expect(
          scriptFiles[1].nombreArchivo,
          '02-eoliva-medio-$fechaDdmmyyyy-V1.sql',
        );
        expect(
          scriptFiles[2].nombreArchivo,
          '03-eoliva-datosReverse$fechaDdmmyyyy-$fechaYmd-V1.sql',
        );

        final firstContent = await File(
          scriptFiles[0].rutaCompleta,
        ).readAsString();
        expect(firstContent.contains('TABLA_SPLIT_P2'), isTrue);
        expect(firstContent.contains('TABLA_LOTE'), isFalse);

        final thirdContent = await File(
          scriptFiles[2].rutaCompleta,
        ).readAsString();
        expect(thirdContent.contains('TABLA_LOTE'), isTrue);
        expect(thirdContent.contains('TABLA_SPLIT_P2'), isFalse);
      },
    );

    test(
      'exportarTicket limpia extensiones en mayusculas (.YML, .YAML, .SQL) en RSQL, SQL y BLK',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_export_case_ext_test_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final now = DateTime.now();
        final fechaDdmmyyyy = DeployTicketExporterService.formatDateDdmmyyyy(
          now,
        );
        final fechaYmd = DeployTicketExporterService.formatDateYmd(now);

        final ticket = DeployTicket(
          id: 'ticket-case-ext',
          version: 1,
          autoriza: 'TESTUSER',
          tipoSolicitud: 'Normal',
          numeroSolicitud: '7777',
          usuarioCrea: 'EOLIVA',
          sql: const [
            DeployTicketScript(
              nombre: 'parche.SQL',
              contenido: 'SELECT 1 FROM DUAL;',
            ),
          ],
          reverseSql: const [
            DeployTicketScript(nombre: 'config.YML', contenido: ''),
            DeployTicketScript(nombre: 'catalogo.YAML', contenido: ''),
          ],
          bloqueLogico: const [
            DeployTicketScript(nombre: 'bloque.PLS', contenido: 'NULL;'),
          ],
        );

        final exporter = DeployTicketExporterService();
        final files = await exporter.exportarTicket(
          ticket: ticket,
          targetDirectoryPath: tempDir.path,
        );

        final fileNames = files.map((f) => f.nombreArchivo).toList();

        expect(fileNames, contains('01-eoliva-parche-$fechaDdmmyyyy-V1.sql'));
        expect(
          fileNames,
          contains('02-eoliva-configReverse$fechaDdmmyyyy-$fechaYmd-V1.sql'),
        );
        expect(
          fileNames,
          contains('03-eoliva-catalogoReverse$fechaDdmmyyyy-$fechaYmd-V1.sql'),
        );
        expect(
          fileNames,
          contains('block-eoliva-bloque$fechaDdmmyyyy-$fechaYmd-V1.sql'),
        );
      },
    );

    test(
      'exportarTicket anexa GRANT y PUBLIC SYNONYM si el procedimiento NO existe en destino',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_proc_grant_test_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final fakeSchema = _FakeSchemaService(
          sources: {
            'DESA|PROCEDURE|PR_NUEVO': (
              spec: 'CREATE OR REPLACE PROCEDURE PR_NUEVO AS BEGIN NULL; END;',
              body: null,
            ),
          },
          infos: {
            // En destino PROD no tiene info
            'DESA|PROCEDURE|PR_NUEVO': [
              (name: 'OWNER', value: 'SIR'),
              (name: 'STATUS', value: 'VALID'),
            ],
          },
        );

        final ticket = DeployTicket(
          version: 1,
          autoriza: 'USER',
          tipoSolicitud: 'Sysid',
          numeroSolicitud: '1001',
          usuarioCrea: 'DEV',
          database: 'DESA',
          databaseDestino: 'PROD',
          procedimientos: ['PR_NUEVO'],
        );

        final exporter = DeployTicketExporterService(schemaService: fakeSchema);
        final files = await exporter.exportarTicket(
          ticket: ticket,
          targetDirectoryPath: tempDir.path,
        );

        final procFile = files.firstWhere((f) => f.categoria == 'PROC');
        final content = await File(procFile.rutaCompleta).readAsString();

        expect(
          content.contains('CREATE OR REPLACE PROCEDURE PR_NUEVO'),
          isTrue,
        );
        expect(
          content.contains('GRANT EXECUTE ON SIR.PR_NUEVO TO PUBLIC;'),
          isTrue,
        );
        expect(
          content.contains(
            'CREATE OR REPLACE PUBLIC SYNONYM PR_NUEVO FOR SIR.PR_NUEVO;',
          ),
          isTrue,
        );
      },
    );

    test(
      'exportarTicket NO anexa GRANT ni PUBLIC SYNONYM si el procedimiento ya existe en destino',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_proc_exists_test_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final fakeSchema = _FakeSchemaService(
          sources: {
            'DESA|PROCEDURE|PR_EXISTENTE': (
              spec:
                  'CREATE OR REPLACE PROCEDURE PR_EXISTENTE AS BEGIN NULL; END;',
              body: null,
            ),
            // Existe en PROD
            'PROD|PROCEDURE|PR_EXISTENTE': (
              spec:
                  'CREATE OR REPLACE PROCEDURE PR_EXISTENTE AS BEGIN NULL; END;',
              body: null,
            ),
          },
          infos: {
            'DESA|PROCEDURE|PR_EXISTENTE': [
              (name: 'OWNER', value: 'SIR'),
              (name: 'STATUS', value: 'VALID'),
            ],
            'PROD|PROCEDURE|PR_EXISTENTE': [
              (name: 'OWNER', value: 'SIR'),
              (name: 'STATUS', value: 'VALID'),
            ],
          },
        );

        final ticket = DeployTicket(
          version: 1,
          autoriza: 'USER',
          tipoSolicitud: 'Sysid',
          numeroSolicitud: '1002',
          usuarioCrea: 'DEV',
          database: 'DESA',
          databaseDestino: 'PROD',
          procedimientos: ['PR_EXISTENTE'],
        );

        final exporter = DeployTicketExporterService(schemaService: fakeSchema);
        final files = await exporter.exportarTicket(
          ticket: ticket,
          targetDirectoryPath: tempDir.path,
        );

        final procFile = files.firstWhere((f) => f.categoria == 'PROC');
        final content = await File(procFile.rutaCompleta).readAsString();

        expect(
          content.contains('CREATE OR REPLACE PROCEDURE PR_EXISTENTE'),
          isTrue,
        );
        expect(content.contains('GRANT EXECUTE'), isFalse);
        expect(content.contains('PUBLIC SYNONYM'), isFalse);
      },
    );

    test(
      'exportarTicket aplica Header, Footer y comandos SQL*Plus por tipo sin afectar otros tipos ni Excel',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_script_cfg_export_test_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final cfg = DeployScriptConfig.empty()
            .copyWithType(
              DeployScriptArtifactType.sql,
              DeployScriptTypeConfig.empty()
                  .withDirective(
                    SqlScriptDirectivesCatalog.idDefine,
                    const ScriptDirectiveSetting(
                      enabled: true,
                      placement: ScriptCommandPlacement.start,
                      mode: DirectiveValueMode.off,
                    ),
                  )
                  .withDirective(
                    SqlScriptDirectivesCatalog.idSqlTerminator,
                    const ScriptDirectiveSetting(
                      enabled: true,
                      placement: ScriptCommandPlacement.start,
                      mode: DirectiveValueMode.custom,
                      customChar: '~',
                    ),
                  )
                  .withDirective(
                    SqlScriptDirectivesCatalog.idExit,
                    const ScriptDirectiveSetting(
                      enabled: true,
                      placement: ScriptCommandPlacement.end,
                    ),
                  )
                  .copyWith(
                    customHeader: '-- SQL HEADER',
                    customFooter: '-- SQL FOOTER',
                  ),
            )
            .copyWithType(
              DeployScriptArtifactType.blk,
              DeployScriptTypeConfig.empty().copyWith(
                customHeader: '-- BLK HEADER',
              ),
            );

        final exporter = DeployTicketExporterService(
          configService: DeployScriptConfigService.forTesting(
            initialConfig: cfg,
          ),
        );

        const ticket = DeployTicket(
          version: 1,
          autoriza: 'USER',
          tipoSolicitud: 'Matriz',
          numeroSolicitud: '2026',
          usuarioCrea: 'EOLIVA',
          sql: [
            DeployTicketScript(
              id: 's1',
              nombre: 'datos',
              contenido: "INSERT INTO T VALUES ('a&b');",
            ),
          ],
          bloqueLogico: [
            DeployTicketScript(id: 'b1', nombre: 'bloque', contenido: 'NULL;'),
          ],
        );

        final files = await exporter.exportarTicket(
          ticket: ticket,
          targetDirectoryPath: tempDir.path,
        );

        final sqlFile = files.firstWhere((f) => f.categoria == 'SQL');
        final sqlContent = await File(sqlFile.rutaCompleta).readAsString();
        expect(
          sqlContent,
          'SET DEFINE OFF\n'
          'SET SQLTERMINATOR ~\n'
          '-- SQL HEADER\n'
          "INSERT INTO T VALUES ('a&b')~\n"
          '-- SQL FOOTER\n'
          'EXIT;\n',
        );

        final blkFile = files.firstWhere((f) => f.categoria == 'BLK');
        final blkContent = await File(blkFile.rutaCompleta).readAsString();
        expect(blkContent, startsWith('-- BLK HEADER\nBEGIN\n'));
        expect(blkContent.contains('SET DEFINE OFF'), isFalse);

        final auditFile = files.firstWhere(
          (f) => f.categoria == 'SCRIPT_AUDITORIA',
        );
        final auditContent = await File(auditFile.rutaCompleta).readAsString();
        expect(auditContent.contains('-- SQL HEADER'), isFalse);
      },
    );

    test(
      'crearDirectorioYArchivos aplica configuracion a .sql pero mantiene intactos index.txt y .yaml',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_script_cfg_folder_test_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final cfg = DeployScriptConfig.empty()
            .copyWithType(
              DeployScriptArtifactType.sql,
              DeployScriptTypeConfig.empty().copyWith(
                customHeader: '-- HEADER SQL',
                customFooter: '-- FOOTER SQL',
              ),
            )
            .copyWithType(
              DeployScriptArtifactType.rsql,
              DeployScriptTypeConfig.empty().copyWith(
                customHeader: '-- HEADER RSQL',
              ),
            );

        final exporter = DeployTicketExporterService(
          configService: DeployScriptConfigService.forTesting(
            initialConfig: cfg,
          ),
        );

        const ticket = DeployTicket(
          version: 1,
          autoriza: 'USER',
          tipoSolicitud: 'Matriz',
          numeroSolicitud: '3030',
          sql: [
            DeployTicketScript(
              id: 's1',
              nombre: 'script.sql',
              contenido: 'SELECT 1 FROM DUAL;',
            ),
          ],
          reverseSql: [
            DeployTicketScript(
              id: 'r1',
              nombre: 'config.yaml',
              contenido: 'version: 1',
            ),
          ],
        );

        final files = await exporter.crearDirectorioYArchivos(
          ticket: ticket,
          rootDirectoryPath: tempDir.path,
          folderName: 'carpeta_cfg',
        );

        final sqlFile = files.firstWhere(
          (f) => f.nombreArchivo == 'script.sql',
        );
        expect(
          await File(sqlFile.rutaCompleta).readAsString(),
          '-- HEADER SQL\nSELECT 1 FROM DUAL;\n-- FOOTER SQL\n',
        );

        final yamlFile = files.firstWhere(
          (f) => f.nombreArchivo == 'config.yaml',
        );
        expect(await File(yamlFile.rutaCompleta).readAsString(), 'version: 1');

        final indexFile = files.firstWhere(
          (f) => f.nombreArchivo == 'index.txt',
        );
        final indexContent = await File(indexFile.rutaCompleta).readAsString();
        expect(indexContent.contains('-- HEADER SQL'), isFalse);
      },
    );

    test(
      'generarPublishHotfix crea carpeta publish, genera .xlsx y pase_script_*.sql con seleccionados y acumula ejecuciones',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_publish_hotfix_test_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final publishDir = Directory(
          '${tempDir.path}${Platform.pathSeparator}publish',
        );
        await publishDir.create(recursive: true);
        final previousFile = File(
          '${publishDir.path}${Platform.pathSeparator}pase_archivo_20260101000000.xlsx',
        );
        await previousFile.writeAsBytes([1, 2, 3]);

        const ticket = DeployTicket(
          id: 't-pub-1',
          version: 1,
          autoriza: 'ARTORRES',
          tipoSolicitud: 'Satelite',
          numeroSolicitud: 'CHN-2884',
          usuarioCrea: 'EOLIVA',
          hrEjecucion: '15:30',
        );

        final exporter = DeployTicketExporterService(
          configService: DeployScriptConfigService.forTesting(
            initialConfig: DeployScriptConfig.empty(),
          ),
        );

        final exportedScripts = [
          const ExportedDeployFile(
            nombreArchivo: '01-eoliva-script_a.sql',
            rutaCompleta: 'C:/fake/01-eoliva-script_a.sql',
            categoria: 'SQL',
            byteSize: 20,
          ),
        ];

        final generated = await exporter.generarPublishHotfix(
          ticket: ticket,
          exportedScripts: exportedScripts,
          publishDirectoryPath: publishDir.path,
        );

        expect(generated, hasLength(2));
        expect(await previousFile.exists(), isTrue);

        final excelFile = generated.firstWhere((f) => f.categoria == 'EXCEL');
        expect(await File(excelFile.rutaCompleta).exists(), isTrue);
        final archive = ZipDecoder().decodeBytes(
          await File(excelFile.rutaCompleta).readAsBytes(),
        );
        final sharedStringsXml = utf8.decode(
          archive.firstWhere((f) => f.name == 'xl/sharedStrings.xml').content
              as List<int>,
        );
        expect(sharedStringsXml, contains('01-eoliva-script_a.sql'));
        expect(sharedStringsXml, contains('15:30'));

        final auditFile = generated.firstWhere(
          (f) => f.categoria == 'SCRIPT_AUDITORIA',
        );
        final auditContent = await File(auditFile.rutaCompleta).readAsString();
        expect(auditContent, contains('01-eoliva-script_a.sql'));
        expect(auditContent, contains("'15:30'"));
      },
    );

    test(
      'exportarTicket respeta ordenEjecucion, columna NU_ORDEN y reordenamiento/visibilidad de columnas en Excel y Auditoría',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'deploy_export_custom_cols_order_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        // Configurar columnas personalizadas:
        // Excel: mover NU_ORDEN al inicio y desactivar FE_ACTU
        // Auditoría: activar NU_ORDEN al inicio y desactivar NU_SOLICITUD
        var colsCfg = DeployExportColumnsConfig.defaults();
        colsCfg = colsCfg
            .reorderExcel(10, 0) // NU_ORDEN -> posición 0
            .toggleExcel('FE_ACTU', false);
        colsCfg = colsCfg
            .toggleAudit('NU_ORDEN', true)
            .reorderAudit(13, 0) // NU_ORDEN -> posición 0
            .toggleAudit('NU_SOLICITUD', false);

        final config = DeployScriptConfig.empty().copyWithColumns(colsCfg);

        final ticket = DeployTicket(
          version: 2,
          autoriza: 'ARTORRES',
          tipoSolicitud: 'Matriz',
          numeroSolicitud: '777',
          usuarioCrea: 'EOLIVA',
          database: 'DESA',
          databaseDestino: 'PROD',
          reglasNegocio: ['RN_SEGUNDA'],
          sql: const [
            DeployTicketScript(
              nombre: 'primero.sql',
              contenido: 'SELECT 1 FROM DUAL;',
            ),
          ],
          ordenEjecucion: const [
            DeployTicketOrderItem(
              categoria: 'SQL',
              nombre: 'primero.sql',
              nuOrden: 1,
            ),
            DeployTicketOrderItem(
              categoria: 'RN',
              nombre: 'RN_SEGUNDA',
              nuOrden: 2,
            ),
          ],
        );

        final exporter = DeployTicketExporterService(
          configService: DeployScriptConfigService.forTesting(
            initialConfig: config,
          ),
        );

        final files = await exporter.exportarTicket(
          ticket: ticket,
          targetDirectoryPath: tempDir.path,
        );

        // Validar Excel: A1 debe ser NU_ORDEN, B1 NM_SCRIPT, no debe contener FE_ACTU
        final excelFile = files.firstWhere((f) => f.categoria == 'EXCEL');
        final excelBytes = await File(excelFile.rutaCompleta).readAsBytes();
        final excelArchive = ZipDecoder().decodeBytes(excelBytes);
        final sheetXml = utf8.decode(
          excelArchive.findFile('xl/worksheets/sheet1.xml')!.content
              as List<int>,
        );
        final sharedStringsXml = utf8.decode(
          excelArchive.findFile('xl/sharedStrings.xml')!.content as List<int>,
        );
        expect(sheetXml.contains('<c r="A1"'), isTrue);
        expect(sharedStringsXml.contains('<t>NU_ORDEN</t>'), isTrue);
        expect(sharedStringsXml.contains('<t>FE_ACTU</t>'), isFalse);
        // Fila 2 (primer script: SQL primero.sql) debe tener NU_ORDEN = 1 en A2
        expect(sheetXml.contains('<c r="A2" s="0"><v>1</v></c>'), isTrue);
        // Fila 3 (segundo script: RN RN_SEGUNDA) debe tener NU_ORDEN = 2 en A3
        expect(sheetXml.contains('<c r="A3" s="0"><v>2</v></c>'), isTrue);

        // Validar Script de Auditoría: NU_ORDEN al inicio, sin NU_SOLICITUD
        final auditFile = files.firstWhere(
          (f) => f.categoria == 'SCRIPT_AUDITORIA',
        );
        final auditContent = await File(auditFile.rutaCompleta).readAsString();
        expect(
          auditContent.contains(
            'INSERT INTO PASEAMBIENTESCRIPT (NU_ORDEN,Version,NM_SCRIPT,',
          ),
          isTrue,
        );
        expect(auditContent.contains('NU_SOLICITUD'), isFalse);
        expect(
          auditContent.contains('VALUES (1,2,\'01-eoliva-primero'),
          isTrue,
        );
        expect(
          auditContent.contains('VALUES (2,2,\'block-eoliva-RNSEGUNDA'),
          isTrue,
        );
      },
    );

    test(
      'generarDmlDesdeTablas genera DML real para una tabla y valida entradas vacías',
      () async {
        final exporter = DeployTicketExporterService(
          schemaService: _FakeSchemaService(),
          sqlExecutorService: _FakeSqlExecutorService(),
        );

        final dml = await exporter.generarDmlDesdeTablas(
          ambiente: 'DESA',
          usuario: 'EOLIVA',
          tables: const [
            ReverseSqlTableConfig(
              dml: ReverseSqlDml.insert,
              name: 'PRODUCTO',
              filters: {'CD_PRODUCTO': '= 10'},
            ),
          ],
        );

        expect(dml, contains('-- Tabla: PRODUCTO (DML: INSERT)'));
        expect(
          dml,
          contains(
            "INSERT INTO PRODUCTO (CD_PRODUCTO, DE_PRODUCTO) VALUES (10, 'SEGURO MEDICO');",
          ),
        );

        await expectLater(
          () => exporter.generarDmlDesdeTablas(
            ambiente: 'DESA',
            tables: const [
              ReverseSqlTableConfig(dml: ReverseSqlDml.merge, name: '   '),
            ],
          ),
          throwsArgumentError,
        );
      },
    );

    test(
      'generarSelectsVerificacion genera SELECT de verificación para UPDATE, DELETE, SQL custom y múltiples tablas',
      () {
        final updateSelect =
            DeployTicketExporterService.generarSelectVerificacionTabla(
              const ReverseSqlTableConfig(
                dml: ReverseSqlDml.update,
                name: 'PRODUCTO',
                columns: 'CD_PRODUCTO, DE_PRODUCTO',
                filters: {'CD_PRODUCTO': '= 10', 'ST_ACTIVO': 'S'},
                ins: {'CD_RAMO': '1, 2'},
                orderBy: 'CD_PRODUCTO ASC',
                limit: 50,
              ),
            );

        expect(updateSelect, contains('-- Verificación UPDATE: PRODUCTO'));
        expect(
          updateSelect,
          contains('SELECT CD_PRODUCTO, DE_PRODUCTO\n  FROM PRODUCTO'),
        );
        expect(updateSelect, contains('WHERE CD_PRODUCTO = 10'));
        expect(updateSelect, contains("AND ST_ACTIVO = 'S'"));
        expect(updateSelect, contains('AND CD_RAMO IN (1, 2)'));
        expect(updateSelect, contains('ORDER BY CD_PRODUCTO ASC'));
        expect(updateSelect, contains('FETCH FIRST 50 ROWS ONLY;'));

        final deleteSelect =
            DeployTicketExporterService.generarSelectVerificacionTabla(
              const ReverseSqlTableConfig(
                dml: ReverseSqlDml.delete,
                name: 'TARIFA',
                filters: {'ID_TARIFA': '= 99'},
              ),
            );
        expect(deleteSelect, contains('-- Verificación DELETE: TARIFA'));
        expect(deleteSelect, contains('Esperado tras DELETE: 0 registros'));
        expect(deleteSelect, contains('SELECT *\n  FROM TARIFA'));

        final customSqlSelect =
            DeployTicketExporterService.generarSelectVerificacionTabla(
              const ReverseSqlTableConfig(
                dml: ReverseSqlDml.merge,
                name: 'PRODUCTO',
                sql: 'SELECT * FROM PRODUCTO WHERE CD_PRODUCTO = 5',
              ),
            );
        expect(
          customSqlSelect,
          contains('SELECT * FROM PRODUCTO WHERE CD_PRODUCTO = 5;'),
        );

        final multi = DeployTicketExporterService.generarSelectsVerificacion(
          tables: const [
            ReverseSqlTableConfig(
              dml: ReverseSqlDml.update,
              name: 'PRODUCTO',
              filters: {'CD_PRODUCTO': '= 10'},
            ),
            ReverseSqlTableConfig(
              dml: ReverseSqlDml.insert,
              name: 'COTIZACION',
              filters: {'ID_COTIZACION': '= 20'},
            ),
          ],
        );
        expect(multi, contains('Script de verificación SELECT'));
        expect(multi, contains('-- Verificación UPDATE: PRODUCTO'));
        expect(multi, contains('-- Verificación INSERT: COTIZACION'));

        expect(
          () => DeployTicketExporterService.generarSelectsVerificacion(
            tables: const [
              ReverseSqlTableConfig(dml: ReverseSqlDml.merge, name: ''),
            ],
          ),
          throwsArgumentError,
        );
      },
    );
  });
}
