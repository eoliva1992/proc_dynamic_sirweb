import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter_monaco/flutter_monaco.dart' as fm;

import '_editor_themes.dart';
import 'plsql_symbols.dart';

/// Límite máximo de decoraciones inline por documento para mantener fluidez en
/// paquetes PL/SQL muy extensos.
const int kMaxPlSqlVariableHighlights = 2500;

/// Rango 1-based (estilo Monaco) de una variable detectada en el código PL/SQL.
@immutable
class PlSqlVariableRange {
  const PlSqlVariableRange({
    required this.line,
    required this.startCol,
    required this.endCol,
    required this.isDynamic,
    this.token = '',
    this.hoverMarkdown,
  });

  final int line;
  final int startCol;
  final int endCol;
  final bool isDynamic;

  /// Token esperado en mayúsculas (p. ej. `W_STAT` o `:MI_VAR`) para validar
  /// en Monaco que la decoración coincide exactamente con el texto del modelo.
  final String token;

  /// Contenido Markdown que Monaco muestra en el hover al pasar sobre el rango.
  final String? hoverMarkdown;

  @override
  bool operator ==(Object other) =>
      other is PlSqlVariableRange &&
      other.line == line &&
      other.startCol == startCol &&
      other.endCol == endCol &&
      other.isDynamic == isDynamic &&
      other.token == token &&
      other.hoverMarkdown == hoverMarkdown;

  @override
  int get hashCode =>
      Object.hash(line, startCol, endCol, isDynamic, token, hoverMarkdown);

  @override
  String toString() =>
      'PlSqlVariableRange(L$line:$startCol-$endCol, $token, dynamic=$isDynamic)';
}

/// Par de colores adaptados al tema activo para distinguir variables locales y
/// variables dinámicas/bind (`:variable`) en el editor Monaco.
typedef PlSqlVariableColors = ({Color localVar, Color dynamicVar});

final _reDynamicVar = RegExp(r':([A-Za-z_][\w$#]*)(?:\.[A-Za-z_][\w$#]*)*');
final _reIdentifier = RegExp(r'[A-Za-z_][\w$#]*');
const _kTriggerPseudoRecords = {'NEW', 'OLD', 'PARENT'};

String _buildLocalHoverMarkdown(PlSqlSymbol s) {
  final kindLabel = switch (s.kind) {
    PlSqlSymbolKind.parameter => 'Parámetro',
    PlSqlSymbolKind.constant => 'Constante',
    _ => 'Variable',
  };
  final rawType = s.dataType;
  final type = rawType == null ? null : normalizePlSqlDataType(rawType);
  final buf = StringBuffer('**$kindLabel** `${s.name}`');
  if (type != null && type.isNotEmpty) {
    buf.write(' : `$type`');
  }
  final meta = <String>[];
  if (s.line > 0) meta.add('línea ${s.line}');
  if (s.scope != null && s.scope!.isNotEmpty) meta.add(s.scope!);
  if (meta.isNotEmpty) {
    buf.write('\n\n_${meta.join(' · ')}_');
  }
  return buf.toString();
}

String _buildDynamicHoverMarkdown(
  String token,
  Map<String, String> dynamicDescriptions,
) {
  final withoutColon = token.startsWith(':') ? token.substring(1) : token;
  final desc = dynamicDescriptions[withoutColon.toUpperCase()];
  if (desc != null && desc.isNotEmpty) {
    return '**Variable dinámica** `$token`\n\n$desc';
  }
  return '**Variable dinámica / bind** `$token`';
}

/// Calcula los rangos de todas las variables locales declaradas (`DECLARE`,
/// parámetros y constantes) y variables dinámicas (`:var`, `:pkg.var`), junto
/// con el texto Markdown del hover con su tipo de dato.
///
/// Es una función top-level pura pensada para ejecutarse en `compute()`.
List<PlSqlVariableRange> computePlSqlVariableHighlights(
  String code, {
  Map<String, String> dynamicDescriptions = const {},
}) {
  if (code.trim().isEmpty) return const [];

  final clean = stripPlSqlNoise(code);
  final symbols = parsePlSqlSymbols(code);

  final localHoverByName = <String, String>{};
  for (final s in symbols) {
    if (s.kind == PlSqlSymbolKind.variable ||
        s.kind == PlSqlSymbolKind.constant ||
        s.kind == PlSqlSymbolKind.parameter) {
      localHoverByName.putIfAbsent(
        s.name.toUpperCase(),
        () => _buildLocalHoverMarkdown(s),
      );
    }
  }

  final out = <PlSqlVariableRange>[];
  final lines = clean.split('\n');

  for (var i = 0; i < lines.length; i++) {
    if (out.length >= kMaxPlSqlVariableHighlights) break;
    final line = lines[i];
    if (line.trim().isEmpty) continue;
    final lineNum = i + 1;

    // 1. Variables dinámicas / bind (:variable, :gen.variable)
    final dynamicSpans = <(int, int)>[];
    for (final m in _reDynamicVar.allMatches(line)) {
      if (out.length >= kMaxPlSqlVariableHighlights) break;
      // Ignorar '::'
      if (m.start > 0 && line[m.start - 1] == ':') continue;
      final root = m.group(1)!.toUpperCase();
      if (_kTriggerPseudoRecords.contains(root)) continue;
      dynamicSpans.add((m.start, m.end));
      final token = m.group(0)!;
      out.add(
        PlSqlVariableRange(
          line: lineNum,
          startCol: m.start + 1,
          endCol: m.end + 1,
          isDynamic: true,
          token: token.toUpperCase(),
          hoverMarkdown: _buildDynamicHoverMarkdown(token, dynamicDescriptions),
        ),
      );
    }

    if (localHoverByName.isEmpty || out.length >= kMaxPlSqlVariableHighlights) {
      continue;
    }

    // 2. Variables, constantes y parámetros locales declarados
    for (final m in _reIdentifier.allMatches(line)) {
      if (out.length >= kMaxPlSqlVariableHighlights) break;
      // Ignorar accesos calificados (tabla.v_col) y partes de :var
      if (m.start > 0) {
        final prev = line[m.start - 1];
        if (prev == '.' || prev == ':') continue;
      }
      var insideDynamic = false;
      for (final span in dynamicSpans) {
        if (m.start >= span.$1 && m.end <= span.$2) {
          insideDynamic = true;
          break;
        }
      }
      if (insideDynamic) continue;

      final word = m.group(0)!;
      final upper = word.toUpperCase();
      final hover = localHoverByName[upper];
      if (hover != null) {
        out.add(
          PlSqlVariableRange(
            line: lineNum,
            startCol: m.start + 1,
            endCol: m.end + 1,
            isDynamic: false,
            token: upper,
            hoverMarkdown: hover,
          ),
        );
      }
    }
  }

  return out;
}

List<PlSqlVariableRange> _computeHighlightsIsolate(
  ({String code, Map<String, String> dynamicDescriptions}) args,
) => computePlSqlVariableHighlights(
  args.code,
  dynamicDescriptions: args.dynamicDescriptions,
);

/// Resuelve colores contrastados y claramente distintos de los demás tokens de
/// sintaxis (`keyword`, `string`, `comment`, `number`, `identifier`) para
/// variables locales y dinámicas según el tema activo.
PlSqlVariableColors resolvePlSqlVariableColors(EditorThemeMeta meta) {
  final bg = _editorBackgroundColor(meta);
  final syntaxColors = _editorSyntaxColors(meta);
  final toward = meta.isDark ? Colors.white : Colors.black;

  const darkLocalCandidates = [
    Color(0xFF4EC9B0), // teal / menta
    Color(0xFF80CBC4), // aqua suave
    Color(0xFFE5C07B), // dorado suave
    Color(0xFF7EE787), // verde brillante
    Color(0xFF56D4DD), // cian claro
    Color(0xFFD2A8FF), // lavanda
    Color(0xFFFFB86C), // ámbar
  ];
  const lightLocalCandidates = [
    Color(0xFF007A78), // teal oscuro
    Color(0xFF0E7490), // cian petróleo
    Color(0xFF6D28D9), // violeta
    Color(0xFF9A5B00), // ámbar oscuro
    Color(0xFF1A7F37), // verde bosque
    Color(0xFF9D174D), // magenta oscuro
  ];

  const darkDynamicCandidates = [
    Color(0xFFFFB86C), // naranja / ámbar
    Color(0xFFF97583), // coral
    Color(0xFFFFD166), // amarillo oro
    Color(0xFFFF79C6), // rosa brillante
    Color(0xFF56D4DD), // cian
    Color(0xFFD2A8FF), // púrpura claro
  ];
  const lightDynamicCandidates = [
    Color(0xFFC2410C), // naranja quemado
    Color(0xFF9D174D), // magenta / vino
    Color(0xFF6D28D9), // índigo / violeta
    Color(0xFFB45309), // ocre oscuro
    Color(0xFF0F766E), // verde azulado oscuro
  ];

  Color ensureContrast(Color c) => AppPalette.ensureMinContrast(
    c,
    against: [bg],
    toward: toward,
    minRatio: 4.5,
  );

  double minDistTo(Color c, List<Color> others) {
    if (others.isEmpty) return 999.0;
    var best = double.infinity;
    for (final o in others) {
      final d = _colorDistance(c, o);
      if (d < best) best = d;
    }
    return best;
  }

  Color pickDistinct(List<Color> pool, List<Color> avoid) {
    Color bestColor = ensureContrast(pool.first);
    var bestScore = -1.0;
    for (final raw in pool) {
      final c = ensureContrast(raw);
      final score = minDistTo(c, avoid);
      if (score > bestScore) {
        bestScore = score;
        bestColor = c;
      }
    }
    return bestColor;
  }

  // 1. Variable local: prioriza palette.tertiary si se distingue bien de todos
  //    los tokens de sintaxis existentes; si colisiona con strings/identifiers/
  //    keywords/comments, escoge el candidato armónico con mayor separación.
  final tertiary = ensureContrast(meta.palette.tertiary);
  final localVar = minDistTo(tertiary, syntaxColors) >= 80
      ? tertiary
      : pickDistinct([
          tertiary,
          ...(meta.isDark ? darkLocalCandidates : lightLocalCandidates),
        ], syntaxColors);

  // 2. Variable dinámica (:var): prioriza palette.secondary si se distingue
  //    claramente tanto de localVar como de los demás tokens de sintaxis.
  final secondary = ensureContrast(meta.palette.secondary);
  final avoidForDynamic = [...syntaxColors, localVar];
  final dynamicVar =
      _colorDistance(secondary, localVar) >= 95 &&
          minDistTo(secondary, syntaxColors) >= 70
      ? secondary
      : pickDistinct([
          ...(meta.isDark ? darkDynamicCandidates : lightDynamicCandidates),
          secondary,
        ], avoidForDynamic);

  return (localVar: localVar, dynamicVar: dynamicVar);
}

Color _editorBackgroundColor(EditorThemeMeta meta) {
  final raw = meta.definition?.colors['editor.background'];
  return _parseHexColor(raw) ?? meta.swatch;
}

List<Color> _editorSyntaxColors(EditorThemeMeta meta) {
  final rules = meta.definition?.rules;
  if (rules != null && rules.isNotEmpty) {
    final colors = <Color>[];
    for (final r in rules) {
      if (r.foreground == null) continue;
      if (r.token == 'identifier' ||
          r.token == 'keyword' ||
          r.token == 'string' ||
          r.token == 'comment' ||
          r.token == 'number') {
        final parsed = _parseHexColor(r.foreground);
        if (parsed != null) colors.add(parsed);
      }
    }
    if (colors.isNotEmpty) return colors;
  }
  // Colores de referencia de los temas integrados de Monaco (vs-dark / vs).
  return meta.isDark
      ? const [
          Color(0xFF9CDCFE), // identifier
          Color(0xFF569CD6), // keyword
          Color(0xFFCE9178), // string
          Color(0xFF6A9955), // comment
          Color(0xFFB5CEA8), // number
        ]
      : const [
          Color(0xFF001080), // identifier
          Color(0xFF0000FF), // keyword
          Color(0xFFA31515), // string
          Color(0xFF008000), // comment
          Color(0xFF098658), // number
        ];
}

Color? _parseHexColor(String? hex) {
  if (hex == null || hex.isEmpty) return null;
  var clean = hex.trim();
  if (clean.startsWith('#')) clean = clean.substring(1);
  if (clean.length == 6) {
    final v = int.tryParse('FF$clean', radix: 16);
    return v == null ? null : Color(v);
  }
  if (clean.length == 8) {
    // Monaco usa RRGGBBAA; Flutter usa AARRGGBB.
    final rgb = clean.substring(0, 6);
    final v = int.tryParse('FF$rgb', radix: 16);
    return v == null ? null : Color(v);
  }
  return null;
}

double _colorDistance(Color a, Color b) {
  final dr = (a.r - b.r) * 255.0;
  final dg = (a.g - b.g) * 255.0;
  final db = (a.b - b.b) * 255.0;
  return math.sqrt(dr * dr + dg * dg + db * db);
}

String _toHexRgb(Color c) {
  final r = (c.r * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
  final g = (c.g * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
  final b = (c.b * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
  return '#$r$g$b';
}

/// Inyecta o actualiza el `<style>` de colores de variables en el WebView de
/// Monaco para el tema [meta]. Cambiar de tema recolorea todas las variables
/// existentes al instante sin recalcular decoraciones.
Future<void> applyPlSqlVariableThemeCss(
  fm.MonacoController ctrl,
  EditorThemeMeta meta,
) async {
  final colors = resolvePlSqlVariableColors(meta);
  final localHex = _toHexRgb(colors.localVar);
  final dynamicHex = _toHexRgb(colors.dynamicVar);
  final css =
      '.monaco-editor .plsql-local-var { color: $localHex !important; }\n'
      '.monaco-editor .plsql-dynamic-var { color: $dynamicHex !important; font-weight: 500; }';
  final encodedCss = jsonEncode(css);
  await ctrl.runJavaScript(
    '(function(){'
    'try {'
    '  var id = "plsql-var-highlight-style";'
    '  var el = document.getElementById(id);'
    '  if (!el) {'
    '    el = document.createElement("style");'
    '    el.id = id;'
    '    document.head.appendChild(el);'
    '  }'
    '  el.textContent = $encodedCss;'
    '} catch(e) {}'
    '})();',
  );
}

final _highlightGenByCtrl = Expando<Map<String, int>>('plsqlVarHighlightGen');

int _nextHighlightGen(fm.MonacoController ctrl, String targetKey) {
  final map = _highlightGenByCtrl[ctrl] ??= <String, int>{};
  final next = (map[targetKey] ?? 0) + 1;
  map[targetKey] = next;
  return next;
}

bool _isLatestHighlightGen(
  fm.MonacoController ctrl,
  String targetKey,
  int gen,
) => _highlightGenByCtrl[ctrl]?[targetKey] == gen;

/// Calcula los rangos de variables en un isolate y aplica las decoraciones
/// inline (con hover de tipo de dato) en Monaco. Si [modelUri] se indica,
/// aplica las decoraciones sobre ese documento específico (útil en editores
/// multi-documento como Spec/Body).
Future<void> applyPlSqlVariableHighlights(
  fm.MonacoController ctrl,
  String code, {
  String? modelUri,
  Map<String, String> dynamicVarDescriptions = const {},
}) async {
  final targetKey = modelUri ?? '__active__';
  final gen = _nextHighlightGen(ctrl, targetKey);

  final List<PlSqlVariableRange> ranges;
  if (code.trim().isEmpty) {
    ranges = const [];
  } else {
    try {
      ranges = await compute(_computeHighlightsIsolate, (
        code: code,
        dynamicDescriptions: dynamicVarDescriptions,
      ));
    } catch (_) {
      return;
    }
  }

  // Descartar resultados atrasados si llegó una edición/cambio más reciente
  if (!_isLatestHighlightGen(ctrl, targetKey, gen)) return;

  // Deduplicar (token esperado, hover Markdown) para mantener compacto el JS
  // y verificar en Monaco que cada rango coincide con la variable esperada.
  final metaIndex = <String, int>{};
  final tokenTable = <String>[];
  final hoverTable = <String>[];
  final compact = <List<int>>[];
  for (final r in ranges) {
    final h = r.hoverMarkdown ?? '';
    final key = '${r.token}\u0000$h';
    final idx = metaIndex.putIfAbsent(key, () {
      tokenTable.add(r.token);
      hoverTable.add(h);
      return tokenTable.length - 1;
    });
    compact.add([r.line, r.startCol, r.endCol, r.isDynamic ? 1 : 0, idx]);
  }

  final encodedUri = modelUri == null ? 'null' : jsonEncode(modelUri);
  final encodedRanges = jsonEncode(compact);
  final encodedTokens = jsonEncode(tokenTable);
  final encodedHovers = jsonEncode(hoverTable);

  await ctrl.runJavaScript(
    '(function(){'
    'try {'
    '  var ed = window.editor;'
    '  if (!ed || !window.monaco) return;'
    '  var uriStr = $encodedUri;'
    '  var model = uriStr'
    '    ? monaco.editor.getModel(monaco.Uri.parse(uriStr))'
    '    : ed.getModel();'
    '  if (!model) return;'
    '  var key = model.uri ? model.uri.toString() : "__active__";'
    '  window.__plsqlVarDecosByUri = window.__plsqlVarDecosByUri || {};'
    '  var prev = window.__plsqlVarDecosByUri[key] || [];'
    '  var raw = $encodedRanges;'
    '  var tokens = $encodedTokens;'
    '  var hovers = $encodedHovers;'
    '  var lineCount = model.getLineCount();'
    '  var next = [];'
    '  for (var i = 0; i < raw.length; i++) {'
    '    var r = raw[i];'
    '    if (r[0] < 1 || r[0] > lineCount) continue;'
    '    var range = new monaco.Range(r[0], r[1], r[0], r[2]);'
    '    var expected = tokens[r[4]];'
    '    if (expected && model.getValueInRange(range).toUpperCase() !== expected) {'
    '      continue;'
    '    }'
    '    var opts = {'
    '      inlineClassName: r[3] ? "plsql-dynamic-var" : "plsql-local-var",'
    '      stickiness: 1'
    '    };'
    '    if (hovers[r[4]]) {'
    '      opts.hoverMessage = { value: hovers[r[4]] };'
    '    }'
    '    next.push({ range: range, options: opts });'
    '  }'
    '  window.__plsqlVarDecosByUri[key] = model.deltaDecorations(prev, next);'
    '} catch(e) {}'
    '})();',
  );
}

/// Elimina las decoraciones de variables del modelo activo o del [modelUri].
Future<void> clearPlSqlVariableHighlights(
  fm.MonacoController ctrl, {
  String? modelUri,
}) async {
  final encodedUri = modelUri == null ? 'null' : jsonEncode(modelUri);
  await ctrl.runJavaScript(
    '(function(){'
    'try {'
    '  var ed = window.editor;'
    '  if (!ed || !window.monaco) return;'
    '  var uriStr = $encodedUri;'
    '  var model = uriStr'
    '    ? monaco.editor.getModel(monaco.Uri.parse(uriStr))'
    '    : ed.getModel();'
    '  if (!model) return;'
    '  var key = model.uri ? model.uri.toString() : "__active__";'
    '  window.__plsqlVarDecosByUri = window.__plsqlVarDecosByUri || {};'
    '  var prev = window.__plsqlVarDecosByUri[key] || [];'
    '  if (prev.length) {'
    '    window.__plsqlVarDecosByUri[key] = model.deltaDecorations(prev, []);'
    '  }'
    '} catch(e) {}'
    '})();',
  );
}
