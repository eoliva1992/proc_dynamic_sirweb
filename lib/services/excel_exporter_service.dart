import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';

/// Servicio generador de hojas de cálculo Microsoft Excel (.xlsx) nativas
/// utilizando la especificación OpenXML empaquetada en un contenedor ZIP con [Archive].
/// No requiere dependencias de terceros conflictivas ni componentes pesados.
class ExcelExporterService {
  const ExcelExporterService();

  static const ExcelExporterService instance = ExcelExporterService();

  /// Genera los bytes crudos (.xlsx) a partir de una lista de encabezados y filas.
  /// [sheetName]: Nombre de la pestaña de la hoja (por defecto 'Pase Git').
  /// [headers]: Nombres de las columnas.
  /// [rows]: Matriz de celdas por fila (valores string o numéricos).
  Uint8List generateXlsx({
    String sheetName = 'Pase Git',
    required List<String> headers,
    required List<List<dynamic>> rows,
  }) {
    final archive = Archive();
    final safeSheetName = _escapeXml(sheetName);
    final sharedStrings = _SharedStringTable();
    final nowUtc = DateTime.now().toUtc();

    // Construimos primero la hoja para poblar la tabla de sharedStrings.
    final worksheetXml = _buildWorksheetXml(headers, rows, sharedStrings);
    final sharedStringsXml = sharedStrings.buildXml();

    // 1. [Content_Types].xml
    _addUtf8File(archive, '[Content_Types].xml', _buildContentTypesXml());

    // 2. _rels/.rels
    _addUtf8File(archive, '_rels/.rels', _buildRootRelsXml());

    // 3. docProps/app.xml y docProps/core.xml
    _addUtf8File(archive, 'docProps/app.xml', _buildAppPropsXml(safeSheetName));
    _addUtf8File(archive, 'docProps/core.xml', _buildCorePropsXml(nowUtc));

    // 4. xl/workbook.xml
    _addUtf8File(archive, 'xl/workbook.xml', _buildWorkbookXml(safeSheetName));

    // 5. xl/_rels/workbook.xml.rels
    _addUtf8File(
      archive,
      'xl/_rels/workbook.xml.rels',
      _buildWorkbookRelsXml(),
    );

    // 6. xl/styles.xml (estilos compatibles con Excel estándar)
    _addUtf8File(archive, 'xl/styles.xml', _buildStylesXml());

    // 7. xl/sharedStrings.xml (tabla de cadenas compartidas estándar)
    _addUtf8File(archive, 'xl/sharedStrings.xml', sharedStringsXml);

    // 8. xl/worksheets/sheet1.xml
    _addUtf8File(archive, 'xl/worksheets/sheet1.xml', worksheetXml);

    // Comprimir en formato ZIP estándar (.xlsx)
    final encoder = ZipEncoder();
    final bytes = encoder.encode(archive);
    return Uint8List.fromList(bytes);
  }

  static void _addUtf8File(Archive archive, String path, String content) {
    final encoded = utf8.encode(content);
    archive.addFile(ArchiveFile(path, encoded.length, encoded));
  }

  static String _buildContentTypesXml() {
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
        '<Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>'
        '<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>'
        '<Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>'
        '</Types>';
  }

  static String _buildRootRelsXml() {
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>'
        '<Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>'
        '</Relationships>';
  }

  static String _buildCorePropsXml(DateTime utcNow) {
    final isoUtc = _formatW3cDtf(utcNow);
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<cp:coreProperties '
        'xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:dcterms="http://purl.org/dc/terms/" '
        'xmlns:dcmitype="http://purl.org/dc/dcmitype/" '
        'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
        '<dc:creator>Sirweb</dc:creator>'
        '<cp:lastModifiedBy>Sirweb</cp:lastModifiedBy>'
        '<dcterms:created xsi:type="dcterms:W3CDTF">$isoUtc</dcterms:created>'
        '<dcterms:modified xsi:type="dcterms:W3CDTF">$isoUtc</dcterms:modified>'
        '</cp:coreProperties>';
  }

  static String _buildAppPropsXml(String safeSheetName) {
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Properties '
        'xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties" '
        'xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes">'
        '<Application>Microsoft Excel</Application>'
        '<DocSecurity>0</DocSecurity>'
        '<ScaleCrop>false</ScaleCrop>'
        '<HeadingPairs>'
        '<vt:vector size="2" baseType="variant">'
        '<vt:variant><vt:lpstr>Worksheets</vt:lpstr></vt:variant>'
        '<vt:variant><vt:i4>1</vt:i4></vt:variant>'
        '</vt:vector>'
        '</HeadingPairs>'
        '<TitlesOfParts>'
        '<vt:vector size="1" baseType="lpstr">'
        '<vt:lpstr>$safeSheetName</vt:lpstr>'
        '</vt:vector>'
        '</TitlesOfParts>'
        '<LinksUpToDate>false</LinksUpToDate>'
        '<SharedDoc>false</SharedDoc>'
        '<HyperlinksChanged>false</HyperlinksChanged>'
        '<AppVersion>16.0300</AppVersion>'
        '</Properties>';
  }

  static String _buildWorkbookXml(String sheetName) {
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<bookViews><workbookView xWindow="0" yWindow="0" windowWidth="20480" windowHeight="10240"/></bookViews>'
        '<sheets>'
        '<sheet name="$sheetName" sheetId="1" r:id="rId1"/>'
        '</sheets>'
        '<calcPr calcId="191029"/>'
        '</workbook>';
  }

  static String _buildWorkbookRelsXml() {
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '<Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/>'
        '</Relationships>';
  }

  static String _buildStylesXml() {
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<fonts count="2">'
        '<font><sz val="11"/><name val="Calibri"/><family val="2"/></font>'
        '<font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/><family val="2"/></font>'
        '</fonts>'
        '<fills count="3">'
        '<fill><patternFill patternType="none"/></fill>'
        '<fill><patternFill patternType="gray125"/></fill>'
        '<fill><patternFill patternType="solid"><fgColor rgb="FF0D6EFD"/></patternFill></fill>'
        '</fills>'
        '<borders count="1">'
        '<border><left/><right/><top/><bottom/><diagonal/></border>'
        '</borders>'
        '<cellStyleXfs count="1">'
        '<xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>'
        '</cellStyleXfs>'
        '<cellXfs count="2">'
        '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
        '<xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/>'
        '</cellXfs>'
        '<cellStyles count="1">'
        '<cellStyle name="Normal" xfId="0" builtinId="0"/>'
        '</cellStyles>'
        '<dxfs count="0"/>'
        '<tableStyles count="0" defaultTableStyle="TableStyleMedium2" defaultPivotStyle="PivotStyleLight16"/>'
        '</styleSheet>';
  }

  static String _buildWorksheetXml(
    List<String> headers,
    List<List<dynamic>> rows,
    _SharedStringTable sharedStrings,
  ) {
    final buffer = StringBuffer();
    buffer.write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>');
    buffer.write(
      '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">',
    );

    final colCount = headers.length;
    final totalRows = colCount == 0 ? 0 : rows.length + 1;
    final dimensionRef = colCount == 0
        ? 'A1'
        : 'A1:${_colLetter(colCount - 1)}$totalRows';

    buffer.write('<dimension ref="$dimensionRef"/>');
    buffer.write(
      '<sheetViews><sheetView tabSelected="1" workbookViewId="0"/></sheetViews>',
    );
    buffer.write('<sheetFormatPr defaultRowHeight="15"/>');

    // Auto-fit columnas estimado
    if (headers.isNotEmpty) {
      buffer.write('<cols>');
      for (var colIdx = 0; colIdx < headers.length; colIdx++) {
        var maxLen = headers[colIdx].length;
        for (final row in rows) {
          if (colIdx < row.length && row[colIdx] != null) {
            final valStr = row[colIdx].toString();
            if (valStr.length > maxLen) {
              maxLen = valStr.length;
            }
          }
        }
        final colWidth = (maxLen + 5).clamp(12, 60);
        buffer.write(
          '<col min="${colIdx + 1}" max="${colIdx + 1}" width="$colWidth" customWidth="1"/>',
        );
      }
      buffer.write('</cols>');
    }

    buffer.write('<sheetData>');

    if (colCount > 0) {
      final spansAttr = '1:$colCount';

      // Fila 1: Encabezados (con estilo de celda 1)
      buffer.write('<row r="1" spans="$spansAttr">');
      for (var colIdx = 0; colIdx < headers.length; colIdx++) {
        final cellRef = '${_colLetter(colIdx)}1';
        final strIdx = sharedStrings.add(headers[colIdx]);
        buffer.write('<c r="$cellRef" s="1" t="s"><v>$strIdx</v></c>');
      }
      buffer.write('</row>');

      // Filas 2..N: Datos
      for (var rowIdx = 0; rowIdx < rows.length; rowIdx++) {
        final actualRowNum = rowIdx + 2;
        final row = rows[rowIdx];
        buffer.write('<row r="$actualRowNum" spans="$spansAttr">');

        for (var colIdx = 0; colIdx < headers.length; colIdx++) {
          final cellRef = '${_colLetter(colIdx)}$actualRowNum';
          if (colIdx >= row.length || row[colIdx] == null) {
            continue;
          }

          final value = row[colIdx];
          if (value is num && value.isFinite) {
            buffer.write('<c r="$cellRef" s="0"><v>$value</v></c>');
          } else if (value is bool) {
            buffer.write(
              '<c r="$cellRef" s="0" t="b"><v>${value ? 1 : 0}</v></c>',
            );
          } else {
            final strIdx = sharedStrings.add(value.toString());
            buffer.write('<c r="$cellRef" s="0" t="s"><v>$strIdx</v></c>');
          }
        }

        buffer.write('</row>');
      }
    }

    buffer.write('</sheetData>');
    buffer.write(
      '<pageMargins left="0.7" right="0.7" top="0.75" bottom="0.75" header="0.3" footer="0.3"/>',
    );
    buffer.write('</worksheet>');
    return buffer.toString();
  }

  static String _formatW3cDtf(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)}T'
        '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}Z';
  }

  static String _colLetter(int colIndex) {
    var result = '';
    var n = colIndex;
    while (n >= 0) {
      result = String.fromCharCode(65 + (n % 26)) + result;
      n = (n ~/ 26) - 1;
    }
    return result;
  }

  static String _escapeXml(String input) {
    final buffer = StringBuffer();
    for (final codeUnit in input.codeUnits) {
      // Omitir caracteres de control inválidos en XML 1.0 (0x00-0x08, 0x0B, 0x0C, 0x0E-0x1F)
      if ((codeUnit >= 0x00 && codeUnit <= 0x08) ||
          codeUnit == 0x0B ||
          codeUnit == 0x0C ||
          (codeUnit >= 0x0E && codeUnit <= 0x1F)) {
        continue;
      }
      switch (codeUnit) {
        case 0x26: // &
          buffer.write('&amp;');
        case 0x3C: // <
          buffer.write('&lt;');
        case 0x3E: // >
          buffer.write('&gt;');
        case 0x22: // "
          buffer.write('&quot;');
        case 0x27: // '
          buffer.write('&apos;');
        default:
          buffer.writeCharCode(codeUnit);
      }
    }
    return buffer.toString();
  }
}

class _SharedStringTable {
  final List<String> _strings = [];
  final Map<String, int> _indexByValue = {};
  int _totalCount = 0;

  int add(String value) {
    _totalCount++;
    final existing = _indexByValue[value];
    if (existing != null) {
      return existing;
    }
    final index = _strings.length;
    _strings.add(value);
    _indexByValue[value] = index;
    return index;
  }

  String buildXml() {
    final buffer = StringBuffer();
    buffer.write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>');
    buffer.write(
      '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
      'count="$_totalCount" uniqueCount="${_strings.length}">',
    );
    for (final text in _strings) {
      final escaped = ExcelExporterService._escapeXml(text);
      final needsPreserve =
          text.isNotEmpty &&
          (text.startsWith(' ') ||
              text.endsWith(' ') ||
              text.contains('\n') ||
              text.contains('\r') ||
              text.contains('\t'));
      if (needsPreserve) {
        buffer.write('<si><t xml:space="preserve">$escaped</t></si>');
      } else {
        buffer.write('<si><t>$escaped</t></si>');
      }
    }
    buffer.write('</sst>');
    return buffer.toString();
  }
}
