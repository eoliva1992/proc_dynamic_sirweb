import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

import '../../models/azure_devops_models.dart';
import '../../models/code_highlight.dart';
import '../../services/azure_devops_auth_service.dart';
import '../../services/devops_user_mention_service.dart';
import '../app_toast.dart';
import '../floating_window.dart';

final RegExp _devOpsHtmlTagRegex = RegExp(
  r'<\s*/?\s*(p|div|br|strong|b|em|i|u|s|del|strike|code|pre|a|ul|ol|li|h[1-6]|blockquote|table|thead|tbody|tr|th|td|hr|span|img)\b[^>]*>',
  caseSensitive: false,
);

final RegExp _markdownImageRegex = RegExp(r'!\[[^\]]*\]\([^)\s]+[^)]*\)');
final RegExp _trailingLineSpacesRegex = RegExp(r'[ \t]+\n');
final RegExp _excessiveNewlinesRegex = RegExp(r'\n{3,}');

/// Devuelve `true` si [raw] contiene etiquetas HTML reales de Azure DevOps.
bool containsDevOpsHtml(String raw) => _devOpsHtmlTagRegex.hasMatch(raw);

/// Determina si un campo de texto largo/enriquecido de Azure DevOps (p. ej.
/// `Custom.Certification`, `Custom.Resolution`) debe serializarse como HTML
/// antes de enviarlo en el `PATCH`.
///
/// Devuelve `true` cuando:
/// - La metadata declara `type == 'html'`, o
/// - `fieldType` es `null` (metadata parcial) y el campo no es una lista fija
///   de `allowedValues`, o
/// - El contenido previo ya contenía etiquetas HTML (`originalWasHtml`), o
/// - El usuario insertó una imagen Markdown (`![alt](url)`) en un campo sin
///   lista cerrada de valores permitidos, para que Azure DevOps renderice
///   `<img src="...">` en vez de mostrar el texto Markdown crudo.
bool shouldSaveDevOpsFieldAsHtml({
  required String? fieldType,
  required bool originalWasHtml,
  required String currentMarkdown,
  bool hasAllowedValues = false,
}) {
  final normalizedType = fieldType?.trim().toLowerCase();
  if (normalizedType == 'html') return true;
  if (originalWasHtml) return true;
  if (!hasAllowedValues && (normalizedType == null || normalizedType.isEmpty)) {
    return true;
  }
  if (!hasAllowedValues && _markdownImageRegex.hasMatch(currentMarkdown)) {
    return true;
  }
  return false;
}

/// Convierte Markdown (GFM) a HTML limpio para guardarlo en campos HTML y
/// comentarios de Azure DevOps (`System.Description`, `System.History`,
/// `Comments`, `AcceptanceCriteria`, etc.).
///
/// Además transforma menciones `@usuario` fuera de `<code>`, `<pre>` y `<a>`
/// en etiquetas nativas de Azure DevOps:
/// - `<a href="#" data-vss-mention="version:2.0,{identityId}">@Nombre</a>`
///   cuando se conoce el GUID de identidad en Azure DevOps.
/// - `<strong>@Nombre</strong>` como respaldo visual si no hay GUID disponible.
String markdownToDevOpsHtml(
  String markdown, {
  List<DevOpsUserMention> mentionUsers = const <DevOpsUserMention>[],
}) {
  final trimmed = markdown.trim();
  if (trimmed.isEmpty) return '';
  final html = md
      .markdownToHtml(trimmed, extensionSet: md.ExtensionSet.gitHubFlavored)
      .trim();
  if (!html.contains('@')) return html;
  return _injectDevOpsMentionsIntoHtml(html, mentionUsers: mentionUsers);
}

/// Resuelve los GUIDs (`identityId`) de cualquier `@usuario` presente en
/// [markdown] mediante `GET /tools/azure-devops/identidades` (si están
/// disponibles) y devuelve el HTML listo para enviar a Azure DevOps con
/// Markdown renderizado y menciones nativas `data-vss-mention`.
Future<String> formatDevOpsCommentToHtml(
  String markdown, {
  String? project,
  List<DevOpsUserMention> mentionUsers = const <DevOpsUserMention>[],
}) async {
  final trimmed = markdown.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.contains('@')) {
    await DevOpsUserMentionService.instance.ensureIdentitiesForMentions(
      trimmed,
      project: project,
      priorityUsers: mentionUsers,
    );
  }
  return markdownToDevOpsHtml(trimmed, mentionUsers: mentionUsers);
}

String _injectDevOpsMentionsIntoHtml(
  String html, {
  List<DevOpsUserMention> mentionUsers = const <DevOpsUserMention>[],
}) {
  final tokens = DevOpsUserMentionService.instance.knownMentionTokens(
    extraUsers: mentionUsers,
  );
  final regex = DevOpsUserMentionService.buildMentionHighlightRegex(tokens);
  final fragment = html_parser.parseFragment(html);
  var changed = false;

  void walk(dom.Node parent) {
    final children = List<dom.Node>.from(parent.nodes);
    for (final child in children) {
      if (child is dom.Element) {
        final tag = child.localName?.toLowerCase() ?? '';
        if (tag == 'code' || tag == 'pre' || tag == 'a') {
          continue;
        }
        walk(child);
      } else if (child is dom.Text && child.text.contains('@')) {
        final raw = child.text;
        final matches = regex.allMatches(raw).toList();
        if (matches.isEmpty) continue;

        final replacementNodes = <dom.Node>[];
        var last = 0;
        for (final m in matches) {
          if (m.start > last) {
            replacementNodes.add(dom.Text(raw.substring(last, m.start)));
          }
          final matchedText = raw.substring(m.start, m.end);
          final resolved = DevOpsUserMentionService.instance.resolveMention(
            matchedText,
            priorityUsers: mentionUsers,
          );
          final identityId = resolved?.identityId?.trim() ?? '';
          final label = resolved != null ? resolved.insertText : matchedText;

          if (identityId.isNotEmpty) {
            final anchor = dom.Element.tag('a')
              ..attributes['href'] = '#'
              ..attributes['data-vss-mention'] = 'version:2.0,$identityId'
              ..text = label;
            replacementNodes.add(anchor);
          } else {
            final strong = dom.Element.tag('strong')..text = label;
            replacementNodes.add(strong);
          }
          last = m.end;
        }
        if (last < raw.length) {
          replacementNodes.add(dom.Text(raw.substring(last)));
        }

        final idx = parent.nodes.indexOf(child);
        if (idx >= 0) {
          parent.nodes.removeAt(idx);
          for (var i = 0; i < replacementNodes.length; i++) {
            parent.nodes.insert(idx + i, replacementNodes[i]);
          }
          changed = true;
        }
      }
    }
  }

  walk(fragment);
  return changed ? fragment.outerHtml.trim() : html;
}

/// Detecta si [raw] contiene marcado HTML típico de Azure DevOps y lo convierte
/// a Markdown limpio para que pueda renderizarse de forma uniforme junto con
/// comentarios ya escritos en Markdown.
String normalizeDevOpsRichTextToMarkdown(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';

  // Detectar si hay etiquetas HTML reales (ignorando menciones/placeholders
  // como `<user>` o comparadores matemáticos `a < b`).
  if (!containsDevOpsHtml(trimmed)) {
    return _decodeBasicEntities(trimmed);
  }

  final fragment = html_parser.parseFragment(trimmed);
  final buffer = StringBuffer();
  for (final node in fragment.nodes) {
    _convertHtmlNode(node, buffer, listDepth: 0);
  }

  return buffer
      .toString()
      .replaceAll('\r\n', '\n')
      .replaceAll(_trailingLineSpacesRegex, '\n')
      .replaceAll(_excessiveNewlinesRegex, '\n\n')
      .trim();
}

String _decodeBasicEntities(String input) {
  return input
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'");
}

void _convertHtmlNode(
  dom.Node node,
  StringBuffer out, {
  required int listDepth,
  bool inPre = false,
}) {
  if (node is dom.Text) {
    if (inPre) {
      out.write(node.text);
    } else {
      final normalized = node.text
          .replaceAll('\u00A0', ' ')
          .replaceAll(RegExp(r'[ \t\r\n]+'), ' ');
      if (normalized == ' ' && (out.isEmpty || out.toString().endsWith('\n'))) {
        return;
      }
      out.write(normalized);
    }
    return;
  }

  if (node is! dom.Element) return;
  final tag = node.localName?.toLowerCase() ?? '';

  switch (tag) {
    case 'br':
      out.write('  \n');
      return;
    case 'hr':
      _ensureBlankLine(out);
      out.write('---\n\n');
      return;
    case 'h1':
    case 'h2':
    case 'h3':
    case 'h4':
    case 'h5':
    case 'h6':
      final level = int.tryParse(tag.substring(1)) ?? 2;
      _ensureBlankLine(out);
      out.write('${'#' * level} ');
      _writeChildren(node, out, listDepth: listDepth);
      out.write('\n\n');
      return;
    case 'p':
      _ensureBlankLine(out);
      _writeChildren(node, out, listDepth: listDepth);
      out.write('\n\n');
      return;
    case 'div':
      if (listDepth == 0) {
        _ensureBlankLine(out);
      } else if (out.isNotEmpty && !out.toString().endsWith('\n')) {
        out.write('\n');
      }
      _writeChildren(node, out, listDepth: listDepth);
      if (listDepth == 0) {
        _ensureBlankLine(out);
      } else if (!out.toString().endsWith('\n')) {
        out.write('\n');
      }
      return;
    case 'strong':
    case 'b':
      _writeInlineEmphasis(
        _collectChildren(node, listDepth: listDepth).trim(),
        '**',
        out,
      );
      return;
    case 'em':
    case 'i':
      _writeInlineEmphasis(
        _collectChildren(node, listDepth: listDepth).trim(),
        '*',
        out,
      );
      return;
    case 'del':
    case 's':
    case 'strike':
      _writeInlineEmphasis(
        _collectChildren(node, listDepth: listDepth).trim(),
        '~~',
        out,
      );
      return;
    case 'code':
      if (inPre) {
        out.write(node.text);
      } else {
        final txt = node.text.trim();
        if (txt.isNotEmpty) {
          out.write('`$txt`');
        }
      }
      return;
    case 'pre':
      _ensureBlankLine(out);
      final codeChild = node.querySelector('code');
      String lang = '';
      final cls =
          codeChild?.attributes['class'] ?? node.attributes['class'] ?? '';
      final langMatch = RegExp(r'language-([\w+-]+)').firstMatch(cls);
      if (langMatch != null) lang = langMatch.group(1) ?? '';
      final codeText = (codeChild?.text ?? node.text).replaceAll('\r\n', '\n');
      out.write('```$lang\n${codeText.trimRight()}\n```\n\n');
      return;
    case 'a':
      final href = node.attributes['href']?.trim() ?? '';
      final label = _collectChildren(node, listDepth: listDepth).trim();
      final isMention = node.attributes.containsKey('data-vss-mention');
      if (isMention && label.isNotEmpty) {
        out.write('**$label**');
      } else if (href.isNotEmpty &&
          !href.startsWith('javascript:') &&
          !href.startsWith('#')) {
        out.write('[${label.isEmpty ? href : label}]($href)');
      } else if (label.isNotEmpty) {
        out.write(label);
      }
      return;
    case 'img':
      final alt = node.attributes['alt']?.trim() ?? 'imagen';
      final src = node.attributes['src']?.trim() ?? '';
      if (src.isNotEmpty) {
        out.write('![$alt]($src)');
      }
      return;
    case 'blockquote':
      _ensureBlankLine(out);
      final inner = _collectChildren(node, listDepth: listDepth).trim();
      if (inner.isNotEmpty) {
        for (final line in inner.split('\n')) {
          out.write('> $line\n');
        }
        out.write('\n');
      }
      return;
    case 'ul':
      if (listDepth == 0) _ensureBlankLine(out);
      for (final child in node.nodes) {
        if (child is dom.Element && child.localName?.toLowerCase() == 'li') {
          final indent = '  ' * listDepth;
          out.write('$indent- ');
          final itemText = _collectChildren(
            child,
            listDepth: listDepth + 1,
          ).trim();
          out.write('$itemText\n');
        } else if (child is dom.Element) {
          // Procesar sub-listas <ul>/<ol>, <div>, <p> u otros nodos anidados
          // directamente dentro de <ul> sin descartarlos.
          final childTag = child.localName?.toLowerCase() ?? '';
          final nextDepth = (childTag == 'ul' || childTag == 'ol')
              ? listDepth + 1
              : listDepth;
          _convertHtmlNode(child, out, listDepth: nextDepth);
          if (!out.toString().endsWith('\n')) out.write('\n');
        } else if (child is dom.Text && child.text.trim().isNotEmpty) {
          final indent = '  ' * listDepth;
          out.write('$indent${child.text.trim()}\n');
        }
      }
      if (listDepth == 0) out.write('\n');
      return;
    case 'ol':
      if (listDepth == 0) _ensureBlankLine(out);
      var idx = 1;
      for (final child in node.nodes) {
        if (child is dom.Element && child.localName?.toLowerCase() == 'li') {
          final indent = '  ' * listDepth;
          out.write('$indent$idx. ');
          final itemText = _collectChildren(
            child,
            listDepth: listDepth + 1,
          ).trim();
          out.write('$itemText\n');
          idx++;
        } else if (child is dom.Element) {
          final childTag = child.localName?.toLowerCase() ?? '';
          final nextDepth = (childTag == 'ul' || childTag == 'ol')
              ? listDepth + 1
              : listDepth;
          _convertHtmlNode(child, out, listDepth: nextDepth);
          if (!out.toString().endsWith('\n')) out.write('\n');
        } else if (child is dom.Text && child.text.trim().isNotEmpty) {
          final indent = '  ' * listDepth;
          out.write('$indent${child.text.trim()}\n');
        }
      }
      if (listDepth == 0) out.write('\n');
      return;
    case 'table':
      _ensureBlankLine(out);
      _convertHtmlTable(node, out);
      out.write('\n');
      return;
    default:
      _writeChildren(node, out, listDepth: listDepth, inPre: inPre);
      return;
  }
}

void _convertHtmlTable(dom.Element table, StringBuffer out) {
  final rows = table.querySelectorAll('tr');
  if (rows.isEmpty) return;

  final matrix = <List<String>>[];
  for (final tr in rows) {
    final cells = tr.children
        .where((c) {
          final n = c.localName?.toLowerCase();
          return n == 'th' || n == 'td';
        })
        .map(
          (c) => _collectChildren(
            c,
            listDepth: 0,
          ).trim().replaceAll('\n', ' ').replaceAll('|', r'\|'),
        )
        .toList();
    if (cells.isNotEmpty) matrix.add(cells);
  }
  if (matrix.isEmpty) return;

  final colCount = matrix.fold<int>(
    0,
    (prev, r) => r.length > prev ? r.length : prev,
  );
  if (colCount == 0) return;

  List<String> padRow(List<String> r) => [
    ...r,
    for (var i = r.length; i < colCount; i++) '',
  ];

  final header = padRow(matrix.first);
  out.writeln('| ${header.join(' | ')} |');
  out.writeln('| ${List.filled(colCount, '---').join(' | ')} |');
  for (var i = 1; i < matrix.length; i++) {
    final row = padRow(matrix[i]);
    out.writeln('| ${row.join(' | ')} |');
  }
}

void _writeChildren(
  dom.Element el,
  StringBuffer out, {
  required int listDepth,
  bool inPre = false,
}) {
  for (final child in el.nodes) {
    _convertHtmlNode(child, out, listDepth: listDepth, inPre: inPre);
  }
}

String _collectChildren(dom.Element el, {required int listDepth}) {
  final buf = StringBuffer();
  _writeChildren(el, buf, listDepth: listDepth);
  return buf.toString();
}

void _writeInlineEmphasis(String inner, String marker, StringBuffer out) {
  if (inner.isEmpty) return;
  if (!inner.contains('\n')) {
    out.write('$marker$inner$marker');
    return;
  }
  final lines = inner.split('\n');
  for (var i = 0; i < lines.length; i++) {
    if (i > 0) out.write('\n');
    final line = lines[i].trim();
    if (line.isEmpty) continue;
    // Evitar romper encabezados, listas o citas con marcadores alrededor.
    if (RegExp(r'^(#{1,6}\s|[-*+]\s|\d+\.\s|>\s|```)').hasMatch(line)) {
      out.write(line);
    } else {
      out.write('$marker$line$marker');
    }
  }
}

void _ensureBlankLine(StringBuffer out) {
  if (out.isEmpty) return;
  final str = out.toString();
  if (str.endsWith('\n\n')) return;
  if (str.endsWith('\n')) {
    out.write('\n');
  } else {
    out.write('\n\n');
  }
}

/// Resolver opcional para previsualizar imágenes locales/en borrador (por
/// ejemplo `draft-image://...`) a partir de bytes en memoria sin tener que
/// incrustar cadenas base64 largas en el Markdown.
typedef DevOpsLocalImageResolver = Uint8List? Function(String src);

/// Renderizador de Markdown GFM (con normalización automática de HTML de
/// Azure DevOps) con texto seleccionable, bloques de código estilizados,
/// listas, citas, tablas y enlaces clicables.
class DevOpsMarkdownView extends StatefulWidget {
  final String data;
  final double fontSize;
  final double lineHeight;
  final bool selectable;
  final Color? textColor;
  final bool shrinkWrapWidth;
  final bool normalizeHtml;
  final void Function(String url)? onTapLink;
  final DevOpsLocalImageResolver? localImageResolver;

  const DevOpsMarkdownView({
    super.key,
    required this.data,
    this.fontSize = 12.5,
    this.lineHeight = 1.48,
    this.selectable = true,
    this.textColor,
    this.shrinkWrapWidth = false,
    this.normalizeHtml = true,
    this.onTapLink,
    this.localImageResolver,
  });

  @override
  State<DevOpsMarkdownView> createState() => _DevOpsMarkdownViewState();
}

class _DevOpsMarkdownViewState extends State<DevOpsMarkdownView> {
  final List<TapGestureRecognizer> _recognizers = [];
  String? _cachedRawData;
  bool? _cachedNormalizeHtml;
  String _cachedNormalized = '';
  List<md.Node> _cachedNodes = const [];

  @override
  void initState() {
    super.initState();
    _ensureParsed(widget.data);
  }

  @override
  void didUpdateWidget(covariant DevOpsMarkdownView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data ||
        oldWidget.normalizeHtml != widget.normalizeHtml) {
      _ensureParsed(widget.data);
    }
  }

  void _ensureParsed(String raw) {
    if (_cachedRawData == raw && _cachedNormalizeHtml == widget.normalizeHtml) {
      return;
    }
    _cachedRawData = raw;
    _cachedNormalizeHtml = widget.normalizeHtml;
    _cachedNormalized = widget.normalizeHtml
        ? normalizeDevOpsRichTextToMarkdown(raw)
        : raw.replaceAll('\r\n', '\n').trim();
    if (_cachedNormalized.isEmpty) {
      _cachedNodes = const [];
      return;
    }
    final doc = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    );
    _cachedNodes = doc.parse(_cachedNormalized);
  }

  @override
  void dispose() {
    _clearRecognizers();
    super.dispose();
  }

  void _clearRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  Future<void> _openUrl(String rawUrl) async {
    if (widget.onTapLink != null) {
      widget.onTapLink!(rawUrl);
      return;
    }
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    _clearRecognizers();

    _ensureParsed(widget.data);
    if (_cachedNormalized.isEmpty) {
      return const SizedBox.shrink();
    }

    final nodes = _cachedNodes;

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final baseStyle = TextStyle(
      fontSize: widget.fontSize,
      height: widget.lineHeight,
      color: widget.textColor ?? cs.onSurface,
    );

    final widgets = _buildBlockWidgets(
      nodes,
      baseStyle: baseStyle,
      cs: cs,
      isDark: isDark,
    );

    final content = Column(
      crossAxisAlignment: widget.shrinkWrapWidth
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: widgets,
    );

    if (widget.selectable) {
      return SelectionArea(child: content);
    }
    return content;
  }

  List<Widget> _buildBlockWidgets(
    List<md.Node> nodes, {
    required TextStyle baseStyle,
    required ColorScheme cs,
    required bool isDark,
  }) {
    final result = <Widget>[];
    for (var i = 0; i < nodes.length; i++) {
      final w = _buildBlockNode(
        nodes[i],
        baseStyle: baseStyle,
        cs: cs,
        isDark: isDark,
      );
      if (w == null) continue;
      if (result.isNotEmpty) {
        result.add(const SizedBox(height: 6));
      }
      result.add(w);
    }
    return result;
  }

  Widget? _buildBlockNode(
    md.Node node, {
    required TextStyle baseStyle,
    required ColorScheme cs,
    required bool isDark,
  }) {
    if (node is md.Text) {
      final txt = node.text.trim();
      if (txt.isEmpty) return null;
      return Text(txt, style: baseStyle);
    }
    if (node is! md.Element) return null;

    switch (node.tag) {
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        final level = int.tryParse(node.tag.substring(1)) ?? 3;
        final scale = switch (level) {
          1 => 1.38,
          2 => 1.24,
          3 => 1.12,
          _ => 1.04,
        };
        final style = baseStyle.copyWith(
          fontSize: widget.fontSize * scale,
          fontWeight: FontWeight.w700,
          height: 1.3,
        );
        return Padding(
          padding: EdgeInsets.only(top: level <= 2 ? 4 : 2, bottom: 2),
          child: Text.rich(
            TextSpan(
              children: _buildInlineSpans(
                node.children ?? const [],
                style: style,
                cs: cs,
                isDark: isDark,
              ),
            ),
          ),
        );

      case 'p':
        final children = node.children ?? const <md.Node>[];
        // Si el párrafo contiene una o más imágenes, renderizar bloques de
        // imagen limpios con texto alrededor para evitar desbordes inline.
        final hasImage = children.any((n) => n is md.Element && n.tag == 'img');
        if (hasImage) {
          final parts = <Widget>[];
          final inlineBuf = <md.Node>[];
          void flushInline() {
            if (inlineBuf.isEmpty) return;
            final spans = _buildInlineSpans(
              inlineBuf,
              style: baseStyle,
              cs: cs,
              isDark: isDark,
            );
            inlineBuf.clear();
            if (spans.isNotEmpty) {
              parts.add(Text.rich(TextSpan(children: spans)));
            }
          }

          for (final child in children) {
            if (child is md.Element && child.tag == 'img') {
              flushInline();
              final src = child.attributes['src']?.trim() ?? '';
              final alt = child.attributes['alt']?.trim() ?? '';
              if (src.isNotEmpty) {
                parts.add(
                  _DevOpsInlineImage(
                    src: src,
                    alt: alt,
                    isDark: isDark,
                    cs: cs,
                    localImageResolver: widget.localImageResolver,
                    onOpenExternal: () => _openUrl(src),
                  ),
                );
              }
            } else {
              inlineBuf.add(child);
            }
          }
          flushInline();
          if (parts.isEmpty) return null;
          if (parts.length == 1) return parts.first;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < parts.length; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                parts[i],
              ],
            ],
          );
        }

        final spans = _buildInlineSpans(
          children,
          style: baseStyle,
          cs: cs,
          isDark: isDark,
        );
        if (spans.isEmpty) return null;
        return Text.rich(TextSpan(children: spans));

      case 'pre':
        final codeEl = (node.children ?? const [])
            .whereType<md.Element>()
            .firstWhere((e) => e.tag == 'code', orElse: () => node);
        final rawCode = codeEl.textContent.trimRight();
        final cls = codeEl.attributes['class'] ?? '';
        final lang = cls.startsWith('language-')
            ? cls.substring('language-'.length)
            : '';
        return _CodeBlockCard(
          code: rawCode,
          language: lang,
          isDark: isDark,
          cs: cs,
        );

      case 'blockquote':
        final inner = _buildBlockWidgets(
          node.children ?? const [],
          baseStyle: baseStyle.copyWith(
            color: cs.onSurfaceVariant,
            fontStyle: FontStyle.italic,
          ),
          cs: cs,
          isDark: isDark,
        );
        return Container(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
          decoration: BoxDecoration(
            color: cs.primary.withValues(alpha: isDark ? 0.08 : 0.05),
            borderRadius: const BorderRadius.only(
              topRight: Radius.circular(6),
              bottomRight: Radius.circular(6),
            ),
            border: Border(
              left: BorderSide(
                color: cs.primary.withValues(alpha: 0.75),
                width: 3,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: inner,
          ),
        );

      case 'ul':
      case 'ol':
        return _buildList(
          node,
          ordered: node.tag == 'ol',
          baseStyle: baseStyle,
          cs: cs,
          isDark: isDark,
        );

      case 'hr':
        return Divider(
          height: 12,
          thickness: 1,
          color: cs.outlineVariant.withValues(alpha: 0.55),
        );

      case 'table':
        return _buildTable(node, baseStyle: baseStyle, cs: cs, isDark: isDark);

      default:
        final spans = _buildInlineSpans(
          node.children ?? const [],
          style: baseStyle,
          cs: cs,
          isDark: isDark,
        );
        if (spans.isEmpty) return null;
        return Text.rich(TextSpan(children: spans));
    }
  }

  Widget _buildList(
    md.Element listElement, {
    required bool ordered,
    required TextStyle baseStyle,
    required ColorScheme cs,
    required bool isDark,
  }) {
    final items = (listElement.children ?? const [])
        .whereType<md.Element>()
        .where((e) => e.tag == 'li')
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();

    final startAttr = int.tryParse(listElement.attributes['start'] ?? '') ?? 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < items.length; i++)
          Padding(
            padding: EdgeInsets.only(bottom: i == items.length - 1 ? 0 : 4),
            child: _buildListItem(
              items[i],
              ordered: ordered,
              index: startAttr + i,
              baseStyle: baseStyle,
              cs: cs,
              isDark: isDark,
            ),
          ),
      ],
    );
  }

  Widget _buildListItem(
    md.Element li, {
    required bool ordered,
    required int index,
    required TextStyle baseStyle,
    required ColorScheme cs,
    required bool isDark,
  }) {
    final children = li.children ?? const <md.Node>[];
    bool? taskChecked;
    final filteredChildren = <md.Node>[];

    for (final child in children) {
      if (child is md.Element &&
          child.tag == 'input' &&
          child.attributes['type'] == 'checkbox') {
        taskChecked = child.attributes.containsKey('checked');
        continue;
      }
      filteredChildren.add(child);
    }

    // Separar inline nodes de bloques anidados (p.ej. sub-listas, encabezados, tablas).
    final inlineNodes = <md.Node>[];
    final nestedBlocks = <md.Node>[];
    const blockTags = {
      'ul',
      'ol',
      'pre',
      'blockquote',
      'table',
      'hr',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
    };
    for (final c in filteredChildren) {
      if (c is md.Element && blockTags.contains(c.tag)) {
        nestedBlocks.add(c);
      } else if (c is md.Element && c.tag == 'p') {
        inlineNodes.addAll(c.children ?? const []);
      } else {
        inlineNodes.add(c);
      }
    }

    final itemTextStyle = taskChecked == true
        ? baseStyle.copyWith(
            decoration: TextDecoration.lineThrough,
            color: cs.onSurfaceVariant,
          )
        : baseStyle;

    final inlineWidgets = _buildInlineOrImageWidgets(
      inlineNodes,
      style: itemTextStyle,
      cs: cs,
      isDark: isDark,
    );

    final Widget bullet;
    if (taskChecked != null) {
      bullet = Padding(
        padding: const EdgeInsets.only(top: 2, right: 6),
        child: Icon(
          taskChecked
              ? Icons.check_box_rounded
              : Icons.check_box_outline_blank_rounded,
          size: 14,
          color: taskChecked ? Colors.green : cs.onSurfaceVariant,
        ),
      );
    } else if (ordered) {
      bullet = Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Text(
          '$index.',
          style: baseStyle.copyWith(
            fontWeight: FontWeight.w700,
            color: cs.primary,
          ),
        ),
      );
    } else {
      bullet = Padding(
        padding: const EdgeInsets.only(top: 7, right: 7, left: 2),
        child: Container(
          width: 4.5,
          height: 4.5,
          decoration: BoxDecoration(
            color: cs.primary.withValues(alpha: 0.8),
            shape: BoxShape.circle,
          ),
        ),
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        bullet,
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < inlineWidgets.length; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                inlineWidgets[i],
              ],
              if (nestedBlocks.isNotEmpty) ...[
                const SizedBox(height: 4),
                ..._buildBlockWidgets(
                  nestedBlocks,
                  baseStyle: baseStyle,
                  cs: cs,
                  isDark: isDark,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// Renderiza una lista de nodos inline separando imágenes (`<img>`) en bloques
  /// [_DevOpsInlineImage] para que nunca se pierdan dentro de párrafos o listas.
  List<Widget> _buildInlineOrImageWidgets(
    List<md.Node> nodes, {
    required TextStyle style,
    required ColorScheme cs,
    required bool isDark,
  }) {
    if (nodes.isEmpty) return const [];
    final hasImage = nodes.any((n) => n is md.Element && n.tag == 'img');
    if (!hasImage) {
      final spans = _buildInlineSpans(
        nodes,
        style: style,
        cs: cs,
        isDark: isDark,
      );
      if (spans.isEmpty) return const [];
      return [Text.rich(TextSpan(children: spans))];
    }

    final parts = <Widget>[];
    final inlineBuf = <md.Node>[];
    void flushInline() {
      if (inlineBuf.isEmpty) return;
      final spans = _buildInlineSpans(
        inlineBuf,
        style: style,
        cs: cs,
        isDark: isDark,
      );
      inlineBuf.clear();
      if (spans.isNotEmpty) {
        parts.add(Text.rich(TextSpan(children: spans)));
      }
    }

    for (final child in nodes) {
      if (child is md.Element && child.tag == 'img') {
        flushInline();
        final src = child.attributes['src']?.trim() ?? '';
        final alt = child.attributes['alt']?.trim() ?? '';
        if (src.isNotEmpty) {
          parts.add(
            _DevOpsInlineImage(
              src: src,
              alt: alt,
              isDark: isDark,
              cs: cs,
              localImageResolver: widget.localImageResolver,
              onOpenExternal: () => _openUrl(src),
            ),
          );
        }
      } else {
        inlineBuf.add(child);
      }
    }
    flushInline();
    return parts;
  }

  Widget _buildTable(
    md.Element table, {
    required TextStyle baseStyle,
    required ColorScheme cs,
    required bool isDark,
  }) {
    final headerRows = <List<md.Element>>[];
    final bodyRows = <List<md.Element>>[];

    for (final section
        in (table.children ?? const []).whereType<md.Element>()) {
      if (section.tag == 'thead') {
        for (final tr
            in (section.children ?? const []).whereType<md.Element>()) {
          if (tr.tag == 'tr') {
            headerRows.add(
              (tr.children ?? const []).whereType<md.Element>().toList(),
            );
          }
        }
      } else if (section.tag == 'tbody') {
        for (final tr
            in (section.children ?? const []).whereType<md.Element>()) {
          if (tr.tag == 'tr') {
            bodyRows.add(
              (tr.children ?? const []).whereType<md.Element>().toList(),
            );
          }
        }
      }
    }

    if (headerRows.isEmpty && bodyRows.isEmpty) return const SizedBox.shrink();

    final rawHeaders = headerRows.isNotEmpty
        ? headerRows.first
              .map((c) => _extractPlainText(c.children ?? const []).trim())
              .toList(growable: false)
        : const <String>[];
    final rawBody = bodyRows
        .map(
          (r) => r
              .map((c) => _extractPlainText(c.children ?? const []).trim())
              .toList(growable: false),
        )
        .toList(growable: false);

    final borderColor = cs.outlineVariant.withValues(alpha: 0.55);
    final tableWidget = Table(
      defaultColumnWidth: const IntrinsicColumnWidth(),
      border: TableBorder.symmetric(
        inside: BorderSide(color: borderColor, width: 0.8),
      ),
      children: [
        for (final row in headerRows)
          TableRow(
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withValues(
                alpha: isDark ? 0.55 : 0.72,
              ),
            ),
            children: [
              for (final cell in row)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Text.rich(
                    TextSpan(
                      children: _buildInlineSpans(
                        cell.children ?? const [],
                        style: baseStyle.copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: widget.fontSize - 0.5,
                        ),
                        cs: cs,
                        isDark: isDark,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        for (var i = 0; i < bodyRows.length; i++)
          TableRow(
            decoration: i.isOdd
                ? BoxDecoration(
                    color: cs.surfaceContainerHighest.withValues(
                      alpha: isDark ? 0.20 : 0.32,
                    ),
                  )
                : null,
            children: [
              for (final cell in bodyRows[i])
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Text.rich(
                    TextSpan(
                      children: _buildInlineSpans(
                        cell.children ?? const [],
                        style: baseStyle.copyWith(
                          fontSize: widget.fontSize - 0.5,
                        ),
                        cs: cs,
                        isDark: isDark,
                      ),
                    ),
                  ),
                ),
            ],
          ),
      ],
    );

    return _MarkdownTableCard(
      headers: rawHeaders,
      rows: rawBody,
      isDark: isDark,
      cs: cs,
      tableChild: tableWidget,
    );
  }

  static String _extractPlainText(List<md.Node> nodes) {
    final buf = StringBuffer();
    for (final node in nodes) {
      if (node is md.Text) {
        buf.write(node.text);
      } else if (node is md.Element) {
        if (node.tag == 'br') {
          buf.write(' ');
        } else {
          buf.write(_extractPlainText(node.children ?? const []));
        }
      }
    }
    return buf.toString();
  }

  List<InlineSpan> _buildTextWithMentions(
    String rawText, {
    required TextStyle style,
    required ColorScheme cs,
    required bool isDark,
    GestureRecognizer? recognizer,
  }) {
    if (!rawText.contains('@')) {
      return [TextSpan(text: rawText, style: style, recognizer: recognizer)];
    }
    final tokens = DevOpsUserMentionService.instance.knownMentionTokens();
    final regex = DevOpsUserMentionService.buildMentionHighlightRegex(tokens);
    final matches = regex.allMatches(rawText).toList();
    if (matches.isEmpty) {
      return [TextSpan(text: rawText, style: style, recognizer: recognizer)];
    }

    final result = <InlineSpan>[];
    var last = 0;
    for (final m in matches) {
      if (m.start > last) {
        result.add(
          TextSpan(
            text: rawText.substring(last, m.start),
            style: style,
            recognizer: recognizer,
          ),
        );
      }
      final label = rawText.substring(m.start, m.end);
      result.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: _DevOpsMentionBadge(
            label: label,
            fontSize: (style.fontSize ?? widget.fontSize) - 0.3,
            isDark: isDark,
          ),
        ),
      );
      last = m.end;
    }
    if (last < rawText.length) {
      result.add(
        TextSpan(
          text: rawText.substring(last),
          style: style,
          recognizer: recognizer,
        ),
      );
    }
    return result;
  }

  List<InlineSpan> _buildInlineSpans(
    List<md.Node> nodes, {
    required TextStyle style,
    required ColorScheme cs,
    required bool isDark,
    GestureRecognizer? recognizer,
  }) {
    final spans = <InlineSpan>[];
    for (final node in nodes) {
      if (node is md.Text) {
        final decoded = _decodeBasicEntities(node.text);
        if (recognizer != null) {
          spans.add(
            TextSpan(text: decoded, style: style, recognizer: recognizer),
          );
        } else {
          spans.addAll(
            _buildTextWithMentions(
              decoded,
              style: style,
              cs: cs,
              isDark: isDark,
            ),
          );
        }
        continue;
      }
      if (node is! md.Element) continue;

      switch (node.tag) {
        case 'strong':
        case 'b':
          final strongText = _decodeBasicEntities(node.textContent).trim();
          final onlyTextChildren = (node.children ?? const []).every(
            (c) => c is md.Text,
          );
          if (onlyTextChildren &&
              strongText.startsWith('@') &&
              strongText.length > 1 &&
              !strongText.contains('\n')) {
            spans.add(
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: _DevOpsMentionBadge(
                  label: strongText,
                  fontSize: (style.fontSize ?? widget.fontSize) - 0.3,
                  isDark: isDark,
                ),
              ),
            );
            break;
          }
          spans.addAll(
            _buildInlineSpans(
              node.children ?? const [],
              style: style.copyWith(fontWeight: FontWeight.w700),
              cs: cs,
              isDark: isDark,
              recognizer: recognizer,
            ),
          );
          break;
        case 'em':
        case 'i':
          spans.addAll(
            _buildInlineSpans(
              node.children ?? const [],
              style: style.copyWith(fontStyle: FontStyle.italic),
              cs: cs,
              isDark: isDark,
              recognizer: recognizer,
            ),
          );
          break;
        case 'del':
        case 's':
          spans.addAll(
            _buildInlineSpans(
              node.children ?? const [],
              style: style.copyWith(decoration: TextDecoration.lineThrough),
              cs: cs,
              isDark: isDark,
              recognizer: recognizer,
            ),
          );
          break;
        case 'code':
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                margin: const EdgeInsets.symmetric(horizontal: 1),
                decoration: BoxDecoration(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.09)
                      : cs.surfaceContainerHighest.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: 0.4),
                    width: 0.7,
                  ),
                ),
                child: Text(
                  node.textContent,
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: (style.fontSize ?? widget.fontSize) - 0.8,
                    color: isDark ? const Color(0xFF9CDCFE) : cs.primary,
                    height: 1.25,
                  ),
                ),
              ),
            ),
          );
          break;
        case 'a':
          final href = node.attributes['href']?.trim() ?? '';
          TapGestureRecognizer? linkTap;
          if (href.isNotEmpty) {
            linkTap = TapGestureRecognizer()..onTap = () => _openUrl(href);
            _recognizers.add(linkTap);
          }
          spans.addAll(
            _buildInlineSpans(
              node.children ?? const [],
              style: style.copyWith(
                color: isDark ? const Color(0xFF64B5F6) : cs.primary,
                decoration: TextDecoration.underline,
                decorationColor: (isDark ? const Color(0xFF64B5F6) : cs.primary)
                    .withValues(alpha: 0.65),
              ),
              cs: cs,
              isDark: isDark,
              recognizer: linkTap,
            ),
          );
          break;
        case 'img':
          final alt = node.attributes['alt']?.trim() ?? '';
          final src = node.attributes['src']?.trim() ?? '';
          if (src.isNotEmpty) {
            spans.add(
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: _DevOpsInlineImage(
                    src: src,
                    alt: alt,
                    isDark: isDark,
                    cs: cs,
                    maxHeight: 220,
                    localImageResolver: widget.localImageResolver,
                    onOpenExternal: () => _openUrl(src),
                  ),
                ),
              ),
            );
          }
          break;
        case 'br':
          spans.add(const TextSpan(text: '\n'));
          break;
        default:
          spans.addAll(
            _buildInlineSpans(
              node.children ?? const [],
              style: style,
              cs: cs,
              isDark: isDark,
              recognizer: recognizer,
            ),
          );
          break;
      }
    }
    return spans;
  }
}

class _MarkdownTableCard extends StatefulWidget {
  final List<String> headers;
  final List<List<String>> rows;
  final bool isDark;
  final ColorScheme cs;
  final Widget tableChild;

  const _MarkdownTableCard({
    required this.headers,
    required this.rows,
    required this.isDark,
    required this.cs,
    required this.tableChild,
  });

  @override
  State<_MarkdownTableCard> createState() => _MarkdownTableCardState();
}

class _MarkdownTableCardState extends State<_MarkdownTableCard> {
  String? _copiedFormat;
  Timer? _copiedTimer;

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  String _toTsv() {
    String cleanCell(String v) => v.replaceAll(RegExp(r'[\t\r\n]+'), ' ');
    final lines = <String>[];
    if (widget.headers.isNotEmpty) {
      lines.add(widget.headers.map(cleanCell).join('\t'));
    }
    for (final row in widget.rows) {
      lines.add(row.map(cleanCell).join('\t'));
    }
    return lines.join('\n');
  }

  String _toMarkdown() {
    String esc(String v) =>
        v.replaceAll('|', r'\|').replaceAll(RegExp(r'[\r\n]+'), ' ');
    final colCount = widget.headers.isNotEmpty
        ? widget.headers.length
        : (widget.rows.isNotEmpty ? widget.rows.first.length : 0);
    if (colCount == 0) return '';
    final lines = <String>[];
    final headerCells = widget.headers.isNotEmpty
        ? widget.headers
        : List<String>.filled(colCount, '');
    lines.add('| ${headerCells.map(esc).join(' | ')} |');
    lines.add('| ${List<String>.filled(colCount, '---').join(' | ')} |');
    for (final row in widget.rows) {
      final padded = List<String>.generate(
        colCount,
        (i) => i < row.length ? esc(row[i]) : '',
      );
      lines.add('| ${padded.join(' | ')} |');
    }
    return lines.join('\n');
  }

  void _copy(String format) {
    final text = format == 'tsv' ? _toTsv() : _toMarkdown();
    Clipboard.setData(ClipboardData(text: text));
    AppToast.info(
      format == 'tsv'
          ? 'Tabla copiada (formato Excel/TSV).'
          : 'Tabla copiada en Markdown.',
    );
    _copiedTimer?.cancel();
    setState(() => _copiedFormat = format);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() => _copiedFormat = null);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = widget.cs;
    final isDark = widget.isDark;
    final borderColor = cs.outlineVariant.withValues(alpha: 0.55);
    final rowCount = widget.rows.length;

    return Container(
      key: const ValueKey('devops_markdown_table_card'),
      decoration: BoxDecoration(
        border: Border.all(color: borderColor),
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.035)
                  : Colors.black.withValues(alpha: 0.035),
              border: Border(
                bottom: BorderSide(
                  color: cs.outlineVariant.withValues(alpha: 0.35),
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.table_chart_outlined,
                  size: 13,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  rowCount == 1 ? 'TABLA · 1 fila' : 'TABLA · $rowCount filas',
                  style: TextStyle(
                    fontSize: 9.8,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                _buildCopyAction(
                  key: const ValueKey('devops_table_copy_tsv_btn'),
                  label: _copiedFormat == 'tsv' ? 'Copiado' : 'Excel',
                  icon: _copiedFormat == 'tsv'
                      ? Icons.check_rounded
                      : Icons.grid_on_rounded,
                  copied: _copiedFormat == 'tsv',
                  tooltip: 'Copiar tabla para pegar en Excel (TSV)',
                  onTap: () => _copy('tsv'),
                  cs: cs,
                ),
                const SizedBox(width: 6),
                _buildCopyAction(
                  key: const ValueKey('devops_table_copy_md_btn'),
                  label: _copiedFormat == 'md' ? 'Copiado' : 'Markdown',
                  icon: _copiedFormat == 'md'
                      ? Icons.check_rounded
                      : Icons.copy_rounded,
                  copied: _copiedFormat == 'md',
                  tooltip: 'Copiar tabla en formato Markdown',
                  onTap: () => _copy('md'),
                  cs: cs,
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: widget.tableChild,
          ),
        ],
      ),
    );
  }

  Widget _buildCopyAction({
    required Key key,
    required String label,
    required IconData icon,
    required bool copied,
    required String tooltip,
    required VoidCallback onTap,
    required ColorScheme cs,
  }) {
    final color = copied ? const Color(0xFF16A34A) : cs.onSurfaceVariant;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(4),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12, color: color),
              const SizedBox(width: 3),
              Text(
                label,
                style: TextStyle(
                  fontSize: 10.2,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CodeBlockCard extends StatefulWidget {
  final String code;
  final String language;
  final bool isDark;
  final ColorScheme cs;

  const _CodeBlockCard({
    required this.code,
    required this.language,
    required this.isDark,
    required this.cs,
  });

  @override
  State<_CodeBlockCard> createState() => _CodeBlockCardState();
}

class _CodeBlockCardState extends State<_CodeBlockCard> {
  static const int _collapseLineThreshold = 22;
  static const double _collapsedMaxHeight = 340;

  bool _expanded = false;
  bool _copied = false;
  Timer? _copiedTimer;
  List<TextSpan>? _cachedSpans;

  @override
  void initState() {
    super.initState();
    _rebuildSpans();
  }

  @override
  void didUpdateWidget(covariant _CodeBlockCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code ||
        oldWidget.language != widget.language ||
        oldWidget.isDark != widget.isDark) {
      _rebuildSpans();
    }
  }

  void _rebuildSpans() {
    _cachedSpans = highlightCode(
      widget.code,
      widget.language,
      isDark: widget.isDark,
    );
  }

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  void _handleCopy() {
    Clipboard.setData(ClipboardData(text: widget.code));
    AppToast.info('Código copiado al portapapeles.');
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() => _copied = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDark;
    final cs = widget.cs;
    final bg = isDark
        ? const Color(0xFF141519)
        : cs.surfaceContainerHighest.withValues(alpha: 0.6);

    final lineCount = '\n'.allMatches(widget.code).length + 1;
    final isLong = lineCount > _collapseLineThreshold;
    final isCollapsed = isLong && !_expanded;
    final showLineNumbers = lineCount > 1;

    final codeTextStyle = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 11.5,
      height: 1.45,
      color: isDark ? const Color(0xFFD4D4D4) : cs.onSurface,
    );

    final scrollableCode = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.all(10),
      child: Text.rich(TextSpan(style: codeTextStyle, children: _cachedSpans)),
    );

    final Widget codeWidget;
    if (showLineNumbers) {
      final lineNumbersText = List<String>.generate(
        lineCount,
        (i) => '${i + 1}',
      ).join('\n');
      codeWidget = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectionContainer.disabled(
            child: Container(
              key: const ValueKey('devops_code_block_line_numbers'),
              padding: const EdgeInsets.fromLTRB(9, 10, 8, 10),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.025)
                    : Colors.black.withValues(alpha: 0.025),
                border: Border(
                  right: BorderSide(
                    color: cs.outlineVariant.withValues(alpha: 0.28),
                  ),
                ),
              ),
              child: Text(
                lineNumbersText,
                textAlign: TextAlign.right,
                style: codeTextStyle.copyWith(
                  color: cs.onSurfaceVariant.withValues(
                    alpha: isDark ? 0.52 : 0.62,
                  ),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          Expanded(child: scrollableCode),
        ],
      );
    } else {
      codeWidget = scrollableCode;
    }

    return Container(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.04)
                  : Colors.black.withValues(alpha: 0.04),
              border: Border(
                bottom: BorderSide(
                  color: cs.outlineVariant.withValues(alpha: 0.35),
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.code_rounded, size: 13, color: cs.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(
                  widget.language.isNotEmpty
                      ? widget.language.toUpperCase()
                      : 'CÓDIGO',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                if (isLong) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest.withValues(
                        alpha: isDark ? 0.55 : 0.85,
                      ),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      '$lineCount líneas',
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                if (isLong) ...[
                  InkWell(
                    borderRadius: BorderRadius.circular(4),
                    onTap: () => setState(() => _expanded = !_expanded),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _expanded
                                ? Icons.unfold_less_rounded
                                : Icons.unfold_more_rounded,
                            size: 13,
                            color: cs.primary,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            _expanded ? 'Contraer' : 'Expandir',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: cs.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: _handleCopy,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _copied ? Icons.check_rounded : Icons.copy_rounded,
                          size: 12,
                          color: _copied
                              ? const Color(0xFF16A34A)
                              : cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _copied ? 'Copiado' : 'Copiar',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: _copied
                                ? const Color(0xFF16A34A)
                                : cs.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (isCollapsed)
            Stack(
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxHeight: _collapsedMaxHeight,
                  ),
                  child: ClipRect(
                    child: SingleChildScrollView(
                      physics: const NeverScrollableScrollPhysics(),
                      child: codeWidget,
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 54,
                  child: IgnorePointer(
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [bg.withValues(alpha: 0.0), bg],
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 6,
                  child: Center(
                    child: Material(
                      color: cs.surfaceContainerHigh.withValues(
                        alpha: isDark ? 0.92 : 0.96,
                      ),
                      borderRadius: BorderRadius.circular(999),
                      elevation: 1,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: () => setState(() => _expanded = true),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: cs.primary.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.expand_more_rounded,
                                size: 14,
                                color: cs.primary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'Mostrar todo ($lineCount líneas)',
                                style: TextStyle(
                                  fontSize: 10.6,
                                  fontWeight: FontWeight.w600,
                                  color: cs.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            )
          else
            codeWidget,
        ],
      ),
    );
  }
}

/// Visualizador inline de imágenes para comentarios y descripciones de
/// Azure DevOps. Soporta `data:image/...;base64,...`, imágenes públicas HTTP(S)
/// y adjuntos autenticados de `dev.azure.com` / `visualstudio.com` usando la
/// credencial local (`PAT` o `Bearer`) de [AzureDevOpsAuthService].
class _DevOpsInlineImage extends StatefulWidget {
  final String src;
  final String alt;
  final bool isDark;
  final ColorScheme cs;
  final double maxHeight;
  final DevOpsLocalImageResolver? localImageResolver;
  final VoidCallback onOpenExternal;

  const _DevOpsInlineImage({
    required this.src,
    required this.alt,
    required this.isDark,
    required this.cs,
    required this.onOpenExternal,
    this.localImageResolver,
    this.maxHeight = 280,
  });

  @override
  State<_DevOpsInlineImage> createState() => _DevOpsInlineImageState();
}

class _DevOpsInlineImageState extends State<_DevOpsInlineImage> {
  Future<Map<String, String>>? _headersFuture;
  Uint8List? _dataUriBytes;
  bool _dataUriError = false;
  bool _hovering = false;

  @override
  void initState() {
    super.initState();
    _prepareSource();
  }

  @override
  void didUpdateWidget(covariant _DevOpsInlineImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.src != widget.src ||
        oldWidget.localImageResolver != widget.localImageResolver) {
      _prepareSource();
    }
  }

  void _prepareSource() {
    _dataUriBytes = null;
    _dataUriError = false;
    _headersFuture = null;

    final src = widget.src.trim();
    final localBytes = widget.localImageResolver?.call(src);
    if (localBytes != null && localBytes.isNotEmpty) {
      _dataUriBytes = localBytes;
      return;
    }

    if (src.startsWith('data:image/')) {
      final commaIdx = src.indexOf(',');
      if (commaIdx > 0) {
        try {
          _dataUriBytes = base64Decode(
            src.substring(commaIdx + 1).replaceAll(RegExp(r'\s+'), ''),
          );
        } catch (_) {
          _dataUriError = true;
        }
      } else {
        _dataUriError = true;
      }
      return;
    }

    if (_isAzureDevOpsHost(src)) {
      _headersFuture = _resolveAzureDevOpsImageHeaders();
    }
  }

  static bool _isAzureDevOpsHost(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host == 'dev.azure.com' ||
        host.endsWith('.dev.azure.com') ||
        host.endsWith('.visualstudio.com');
  }

  static Future<Map<String, String>> _resolveAzureDevOpsImageHeaders() async {
    final creds = await AzureDevOpsAuthService.instance.loadCredentials();
    if (creds == null || !creds.isConfigured) {
      return const {};
    }
    if (creds.mode == AzureDevOpsAuthMode.bearer) {
      return {'Authorization': 'Bearer ${creds.token.trim()}'};
    }
    final basic = base64Encode(utf8.encode(':${creds.token.trim()}'));
    return {'Authorization': 'Basic $basic'};
  }

  void _openLightbox(BuildContext context, Map<String, String>? headers) {
    showFloatingDialog<void>(context, (dialogCtx, close) {
      final cs = Theme.of(dialogCtx).colorScheme;
      return Dialog(
        backgroundColor: const Color(0xFF14151A),
        insetPadding: const EdgeInsets.all(28),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.35)),
        ),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080, maxHeight: 760),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.04),
                  border: Border(
                    bottom: BorderSide(
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.image_outlined,
                      size: 16,
                      color: Colors.white70,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.alt.isNotEmpty
                            ? widget.alt
                            : 'Vista previa de imagen',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (!widget.src.startsWith('data:'))
                      IconButton(
                        tooltip: 'Abrir en navegador',
                        iconSize: 17,
                        visualDensity: VisualDensity.compact,
                        color: Colors.white70,
                        onPressed: widget.onOpenExternal,
                        icon: const Icon(Icons.open_in_new_rounded),
                      ),
                    IconButton(
                      tooltip: 'Cerrar',
                      iconSize: 18,
                      visualDensity: VisualDensity.compact,
                      color: Colors.white70,
                      onPressed: () => close(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: InteractiveViewer(
                  minScale: 0.5,
                  maxScale: 5.0,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: _dataUriBytes != null
                        ? Image.memory(
                            _dataUriBytes!,
                            fit: BoxFit.contain,
                            cacheWidth: 1600,
                          )
                        : Image.network(
                            widget.src,
                            headers: (headers != null && headers.isNotEmpty)
                                ? headers
                                : null,
                            fit: BoxFit.contain,
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }, barrierDismissible: true);
  }

  Widget _buildFallbackCard(BuildContext context, {String? reason}) {
    final cs = widget.cs;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: widget.src.startsWith('data:') ? null : widget.onOpenExternal,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: widget.isDark
              ? Colors.white.withValues(alpha: 0.04)
              : cs.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.broken_image_outlined,
              size: 16,
              color: cs.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.alt.isNotEmpty
                        ? widget.alt
                        : 'Imagen adjunta (no se pudo cargar)',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    reason ?? 'Clic para abrir en el navegador',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (!widget.src.startsWith('data:')) ...[
              const SizedBox(width: 8),
              Icon(Icons.open_in_new_rounded, size: 14, color: cs.primary),
            ],
          ],
        ),
      ),
    );
  }

  Widget _wrapImageFrame(
    BuildContext context,
    Widget imageWidget,
    Map<String, String>? headers,
  ) {
    final cs = widget.cs;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        onTap: () => _openLightbox(context, headers),
        child: Container(
          constraints: BoxConstraints(maxHeight: widget.maxHeight),
          decoration: BoxDecoration(
            color: widget.isDark
                ? const Color(0xFF14151A)
                : cs.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: _hovering
                  ? cs.primary.withValues(alpha: 0.65)
                  : cs.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            alignment: Alignment.center,
            children: [
              imageWidget,
              Positioned(
                right: 6,
                top: 6,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 140),
                  opacity: _hovering ? 1.0 : 0.72,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.zoom_in_rounded,
                          size: 13,
                          color: Colors.white,
                        ),
                        SizedBox(width: 3),
                        Text(
                          'Ampliar',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_dataUriError) {
      return _buildFallbackCard(context, reason: 'Imagen embebida inválida');
    }

    if (_dataUriBytes != null) {
      return _wrapImageFrame(
        context,
        Image.memory(
          _dataUriBytes!,
          fit: BoxFit.contain,
          cacheWidth: 1200,
          errorBuilder: (_, _, _) =>
              _buildFallbackCard(context, reason: 'No se pudo decodificar'),
        ),
        null,
      );
    }

    Widget buildNetworkImage(Map<String, String>? headers) {
      return _wrapImageFrame(
        context,
        Image.network(
          widget.src,
          headers: (headers != null && headers.isNotEmpty) ? headers : null,
          fit: BoxFit.contain,
          loadingBuilder: (ctx, child, progress) {
            if (progress == null) return child;
            return SizedBox(
              height: 92,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        value: progress.expectedTotalBytes != null
                            ? progress.cumulativeBytesLoaded /
                                  progress.expectedTotalBytes!
                            : null,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Cargando imagen...',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: widget.cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
          errorBuilder: (_, _, _) => _buildFallbackCard(context),
        ),
        headers,
      );
    }

    if (_headersFuture != null) {
      return FutureBuilder<Map<String, String>>(
        future: _headersFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return Container(
              height: 76,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: widget.isDark
                    ? Colors.white.withValues(alpha: 0.03)
                    : widget.cs.surfaceContainerHighest.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: widget.cs.outlineVariant.withValues(alpha: 0.35),
                ),
              ),
              child: const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          }
          return buildNetworkImage(snapshot.data);
        },
      );
    }

    return buildNetworkImage(null);
  }
}

/// Pill visual de referencia `@usuario` al estilo nativo de Azure DevOps.
class _DevOpsMentionBadge extends StatelessWidget {
  final String label;
  final double fontSize;
  final bool isDark;

  const _DevOpsMentionBadge({
    required this.label,
    required this.fontSize,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final fg = isDark ? const Color(0xFF6CB8F6) : const Color(0xFF005A9E);
    final bg = isDark
        ? const Color(0xFF0078D4).withValues(alpha: 0.24)
        : const Color(0xFFE5F1FB);
    final border = isDark
        ? const Color(0xFF6CB8F6).withValues(alpha: 0.35)
        : const Color(0xFF0078D4).withValues(alpha: 0.28);

    return Container(
      key: ValueKey('devops_mention_badge_${label.toLowerCase()}'),
      margin: const EdgeInsets.symmetric(horizontal: 1.5),
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: border, width: 0.7),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
          color: fg,
          height: 1.2,
        ),
      ),
    );
  }
}
