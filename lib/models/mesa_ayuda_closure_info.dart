import 'package:markdown/markdown.dart' as md;

import 'azure_devops_models.dart';

/// ReferenceName estándar de Azure DevOps para el campo System Info.
const String kDefaultSystemInfoFieldRef = 'Microsoft.VSTS.TCM.SystemInfo';

/// Normaliza un texto para comparaciones flexibles (minúsculas, sin tildes,
/// espacios colapsados).
String _normalizeForMatch(String? raw) {
  if (raw == null) return '';
  return raw
      .toLowerCase()
      .replaceAll('á', 'a')
      .replaceAll('é', 'e')
      .replaceAll('í', 'i')
      .replaceAll('ó', 'o')
      .replaceAll('ú', 'u')
      .replaceAll('ü', 'u')
      .replaceAll('ñ', 'n')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Detecta de forma flexible si el tipo de Work Item corresponde a
/// "Mesa de Ayuda" (soporta variaciones de mayúsculas, tildes y "Help Desk").
bool isMesaDeAyudaWorkItemType(String? workItemType) {
  final norm = _normalizeForMatch(workItemType);
  if (norm.isEmpty) return false;
  return norm.contains('mesa de ayuda') ||
      norm.contains('mesa ayuda') ||
      norm.contains('mesadeayuda') ||
      norm.contains('help desk') ||
      norm.contains('helpdesk');
}

/// Detecta si el estado de un Work Item corresponde a Cerrado / Hecho / Done.
bool isClosedOrDoneState(String? state) {
  final norm = _normalizeForMatch(state);
  if (norm.isEmpty) return false;
  return norm == 'cerrado' ||
      norm == 'cerrada' ||
      norm == 'hecho' ||
      norm == 'done' ||
      norm == 'closed' ||
      norm.startsWith('cerrad') ||
      norm.startsWith('hecho') ||
      norm.startsWith('done') ||
      norm.startsWith('closed');
}

/// Quita etiquetas HTML básicas y decodifica entidades comunes para analizar el
/// texto plano de `System Info`.
String _stripHtmlForInspection(String raw) {
  return raw
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(
        RegExp(r'</(p|div|li|tr|h[1-6])>', caseSensitive: false),
        '\n',
      )
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&aacute;', 'á')
      .replaceAll('&eacute;', 'é')
      .replaceAll('&iacute;', 'í')
      .replaceAll('&oacute;', 'ó')
      .replaceAll('&uacute;', 'ú')
      .replaceAll('&ntilde;', 'ñ');
}

/// Determina si el contenido de `System Info` (HTML o texto/Markdown) ya incluye
/// la plantilla de cierre técnico de Mesa de Ayuda.
bool hasMesaAyudaClosureText(String? systemInfoRaw) {
  if (systemInfoRaw == null || systemInfoRaw.trim().isEmpty) return false;
  final plain = _normalizeForMatch(_stripHtmlForInspection(systemInfoRaw));
  if (plain.isEmpty) return false;

  int matchedMarkers = 0;
  const markers = <String>[
    'causa tecnica:',
    'solucion tecnica:',
    'si es temporal o definitivo:',
    'temporal o definitivo:',
    'se tocaron algunos objetos',
    'algun cambio en bd:',
    'cambio en bd:',
  ];
  for (final marker in markers) {
    if (plain.contains(marker)) {
      matchedMarkers++;
    }
  }
  // Con al menos 2 marcadores clave presentes (p. ej. Causa técnica + Solución
  // técnica, o cualquier combinación de la plantilla) se considera completado.
  return matchedMarkers >= 2;
}

/// Resuelve el `referenceName` efectivo del campo System Info usando primero la
/// metadata del tipo de WI, luego `extraFields` del detalle y finalmente el
/// estándar `Microsoft.VSTS.TCM.SystemInfo`.
String resolveSystemInfoFieldReferenceName({
  AzureDevOpsWorkItemTypeMetadata? metadata,
  AzureDevOpsWorkItemDetail? detail,
}) {
  final fromMeta = metadata?.systemInfoField;
  if (fromMeta != null && fromMeta.referenceName.trim().isNotEmpty) {
    return fromMeta.referenceName;
  }
  if (detail != null) {
    if (detail.readExtraField(kDefaultSystemInfoFieldRef) != null) {
      return kDefaultSystemInfoFieldRef;
    }
    for (final entry in detail.extraFields.entries) {
      final normKey = _normalizeForMatch(entry.key);
      if (normKey.contains('systeminfo') || normKey.contains('system info')) {
        return entry.key;
      }
    }
  }
  return kDefaultSystemInfoFieldRef;
}

/// Indica si el campo System Info debería escribirse como HTML.
bool isSystemInfoHtmlField({
  AzureDevOpsWorkItemTypeMetadata? metadata,
  String? existingRaw,
}) {
  final metaField = metadata?.systemInfoField;
  if (metaField != null && metaField.type != null) {
    final t = metaField.type!.toLowerCase();
    if (t == 'html') return true;
    if (t == 'plaintext' || t == 'string') {
      // Si el tipo declara texto plano, solo usar HTML si el contenido ya trae HTML.
      return existingRaw != null &&
          RegExp(r'<[a-zA-Z][^>]*>').hasMatch(existingRaw);
    }
  }
  // En Azure DevOps `Microsoft.VSTS.TCM.SystemInfo` es HTML por defecto.
  return true;
}

/// Datos opcionales del cierre técnico para Work Items de tipo Mesa de Ayuda.
class MesaAyudaClosureData {
  final String causaTecnica;
  final String solucionTecnica;

  /// `'Temporal'` o `'Definitivo'` (null si no se seleccionó).
  final String? tipoSolucion;

  /// `'Si'` o `'No'` (null si no se seleccionó).
  final String? seTocaronObjetos;

  /// `'Si'` o `'No'` (null si no se seleccionó).
  final String? cambioEnBd;

  const MesaAyudaClosureData({
    this.causaTecnica = '',
    this.solucionTecnica = '',
    this.tipoSolucion,
    this.seTocaronObjetos,
    this.cambioEnBd,
  });

  /// Retorna `true` si el usuario completó al menos uno de los 5 campos.
  bool get hasAnyValue =>
      causaTecnica.trim().isNotEmpty ||
      solucionTecnica.trim().isNotEmpty ||
      (tipoSolucion != null && tipoSolucion!.trim().isNotEmpty) ||
      (seTocaronObjetos != null && seTocaronObjetos!.trim().isNotEmpty) ||
      (cambioEnBd != null && cambioEnBd!.trim().isNotEmpty);
}

/// Construye el bloque en Markdown con los 5 campos técnicos de Mesa de Ayuda.
String buildMesaAyudaClosureMarkdown(MesaAyudaClosureData data) {
  final causa = data.causaTecnica.trim();
  final solucion = data.solucionTecnica.trim();
  final tipo = (data.tipoSolucion ?? '').trim();
  final objetos = (data.seTocaronObjetos ?? '').trim();
  final cambioBd = (data.cambioEnBd ?? '').trim();

  final lines = <String>[
    '**Causa técnica:** ${causa.isEmpty ? '-' : causa}',
    '**Solución técnica:** ${solucion.isEmpty ? '-' : solucion}',
    '**Si es temporal o definitivo:** ${tipo.isEmpty ? '-' : tipo}',
    '**¿Se tocaron algunos objetos?** ${objetos.isEmpty ? '-' : objetos}',
    '**Algún cambio en BD:** ${cambioBd.isEmpty ? '-' : cambioBd}',
  ];
  return lines.join('\n\n');
}

String _escapeHtmlText(String input) {
  return input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll('\r\n', '\n')
      .replaceAll('\n', '<br/>');
}

String _formatClosureFieldHtml(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '-';
  final hasMarkdownOrImage =
      trimmed.contains('![') ||
      trimmed.contains('**') ||
      trimmed.contains('`') ||
      RegExp(r'^\s*[-*#>]|\n\s*[-*#>]').hasMatch(trimmed);
  if (!hasMarkdownOrImage) {
    return _escapeHtmlText(trimmed);
  }
  final rendered = md
      .markdownToHtml(trimmed, extensionSet: md.ExtensionSet.gitHubWeb)
      .trim();
  // Si es un solo párrafo <p>...</p>, quitar el envoltorio para incrustarlo limpio
  final singleP = RegExp(r'^<p>([\s\S]*)</p>$').firstMatch(rendered);
  if (singleP != null && !singleP.group(1)!.contains('<p>')) {
    return singleP.group(1)!;
  }
  return rendered;
}

/// Construye el bloque en HTML limpio compatible con Azure DevOps `SystemInfo`.
String buildMesaAyudaClosureHtml(MesaAyudaClosureData data) {
  final causa = data.causaTecnica.trim();
  final solucion = data.solucionTecnica.trim();
  final tipo = (data.tipoSolucion ?? '').trim();
  final objetos = (data.seTocaronObjetos ?? '').trim();
  final cambioBd = (data.cambioEnBd ?? '').trim();

  return '<div>'
      '<p><strong>Causa técnica:</strong> ${_formatClosureFieldHtml(causa)}</p>'
      '<p><strong>Solución técnica:</strong> ${_formatClosureFieldHtml(solucion)}</p>'
      '<p><strong>Si es temporal o definitivo:</strong> ${_escapeHtmlText(tipo.isEmpty ? '-' : tipo)}</p>'
      '<p><strong>¿Se tocaron algunos objetos?</strong> ${_escapeHtmlText(objetos.isEmpty ? '-' : objetos)}</p>'
      '<p><strong>Algún cambio en BD:</strong> ${_escapeHtmlText(cambioBd.isEmpty ? '-' : cambioBd)}</p>'
      '</div>';
}

/// Anexa el bloque de cierre técnico debajo del contenido previo de `System Info`
/// sin borrar texto existente.
String appendMesaAyudaClosureToSystemInfo({
  required String? existingRaw,
  required MesaAyudaClosureData data,
  required bool asHtml,
}) {
  final prev = (existingRaw ?? '').trim();

  if (asHtml) {
    final blockHtml = buildMesaAyudaClosureHtml(data);
    if (prev.isEmpty) return blockHtml;
    final hasHtmlTags = RegExp(r'<[a-zA-Z][^>]*>').hasMatch(prev);
    final prevHtml = hasHtmlTags ? prev : '<p>${_escapeHtmlText(prev)}</p>';
    return '$prevHtml<hr/>$blockHtml';
  }

  final blockMd = buildMesaAyudaClosureMarkdown(data);
  if (prev.isEmpty) return blockMd;
  return '$prev\n\n---\n\n$blockMd';
}
