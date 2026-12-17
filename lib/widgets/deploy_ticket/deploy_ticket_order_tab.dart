import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/deploy_script_config.dart';
import '../../models/deploy_ticket.dart';
import '../../models/reverse_sql_config.dart';
import '../../services/deploy_script_config_service.dart';
import '../../services/deploy_ticket_exporter_service.dart';
import '../app_toast.dart';

/// Pestaña de orden general de ejecución para todos los artefactos del ticket.
/// Permite arrastrar y soltar (drag-and-drop) o usar las flechas para definir
/// el valor de `NU_ORDEN` (#1, #2, #3...) en el `.xlsx` y en el script de auditoría,
/// además de mostrar una visualización previa en tiempo real.
class DeployTicketOrderTab extends StatefulWidget {
  final List<DeployTicketOrderItem> items;
  final ValueChanged<List<DeployTicketOrderItem>> onChanged;
  final VoidCallback onResetDefaultOrder;
  final bool isDark;
  final DeployTicket? ticket;
  final ValueChanged<DeployTicketOrderItem>? onOpenItem;

  const DeployTicketOrderTab({
    super.key,
    required this.items,
    required this.onChanged,
    required this.onResetDefaultOrder,
    required this.isDark,
    this.ticket,
    this.onOpenItem,
  });

  @override
  State<DeployTicketOrderTab> createState() => _DeployTicketOrderTabState();
}

class _DeployTicketOrderTabState extends State<DeployTicketOrderTab> {
  bool _showPreview = false;
  int _previewTab =
      0; // 0: Excel (.xlsx), 1: Auditoría (SQL), 2: ORDEN index.txt
  DeployExportColumnsConfig _columnsConfig =
      DeployExportColumnsConfig.defaults();

  final ScrollController _excelVertCtrl = ScrollController();
  final ScrollController _excelHorizCtrl = ScrollController();
  final ScrollController _textVertCtrl = ScrollController();
  final ScrollController _textHorizCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _loadColumnsConfig();
  }

  @override
  void dispose() {
    _excelVertCtrl.dispose();
    _excelHorizCtrl.dispose();
    _textVertCtrl.dispose();
    _textHorizCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadColumnsConfig() async {
    await DeployScriptConfigService.instance.ensureLoaded();
    if (!mounted) return;
    setState(() {
      _columnsConfig = DeployScriptConfigService.instance.config.columnsConfig;
    });
  }

  static Color _colorForCategory(String cat) {
    switch (cat.toUpperCase()) {
      case 'RN':
        return Colors.indigo.shade500;
      case 'PROC':
        return Colors.red.shade600;
      case 'PCK':
        return Colors.deepPurple.shade500;
      case 'FUN':
        return Colors.orange.shade700;
      case 'SQL':
        return Colors.blue.shade600;
      case 'RSQL':
        return Colors.teal.shade600;
      case 'BLK':
        return Colors.pink.shade600;
      case 'OBJ':
        return Colors.amber.shade800;
      case 'TRG':
        return Colors.cyan.shade700;
      default:
        return Colors.blueGrey;
    }
  }

  static String _labelForCategory(String cat) {
    switch (cat.toUpperCase()) {
      case 'RN':
        return 'Regla de negocio';
      case 'PROC':
        return 'Procedimiento';
      case 'PCK':
        return 'Paquete PL/SQL';
      case 'FUN':
        return 'Función PL/SQL';
      case 'SQL':
        return 'Script SQL';
      case 'RSQL':
        return 'Ingeniería inversa';
      case 'BLK':
        return 'Bloque lógico';
      case 'OBJ':
        return 'Objeto / Tipo';
      case 'TRG':
        return 'Trigger';
      default:
        return cat;
    }
  }

  void _onReorder(int oldIndex, int newIndex) {
    final next = List<DeployTicketOrderItem>.from(widget.items);
    var target = newIndex;
    if (oldIndex < target) target -= 1;
    final moved = next.removeAt(oldIndex);
    next.insert(target, moved);
    widget.onChanged(_renumber(next));
  }

  void _moveItem(int from, int to) {
    if (to < 0 || to >= widget.items.length) return;
    final next = List<DeployTicketOrderItem>.from(widget.items);
    final moved = next.removeAt(from);
    next.insert(to, moved);
    widget.onChanged(_renumber(next));
  }

  void _toggleExcluded(int index, bool included) {
    if (index < 0 || index >= widget.items.length) return;
    final next = List<DeployTicketOrderItem>.from(widget.items);
    next[index] = next[index].copyWith(excluido: !included);
    widget.onChanged(_renumber(next));
  }

  void _setAllExcluded(bool excluded) {
    if (widget.items.isEmpty) return;
    final next = widget.items
        .map((item) => item.copyWith(excluido: excluded))
        .toList();
    widget.onChanged(_renumber(next));
  }

  static List<DeployTicketOrderItem> _renumber(
    List<DeployTicketOrderItem> list,
  ) {
    var nextActiveOrder = 1;
    return [
      for (final item in list)
        item.copyWith(nuOrden: item.excluido ? 0 : nextActiveOrder++),
    ];
  }

  static DeployTicketScript? _findRsqlScript(
    List<DeployTicketScript> scripts,
    String nombre,
  ) {
    final targetNorm = DeployTicketOrderItem.normalizeNameForIdentity(
      'RSQL',
      nombre,
    );
    for (final s in scripts) {
      if (DeployTicketOrderItem.normalizeNameForIdentity('RSQL', s.nombre) ==
          targetNorm) {
        return s;
      }
    }
    return null;
  }

  static ReverseSqlConfig _parseRsqlConfig(String yamlContent) {
    if (yamlContent.trim().isEmpty) return const ReverseSqlConfig();
    try {
      return ReverseSqlConfig.parseYaml(yamlContent);
    } catch (_) {
      return const ReverseSqlConfig();
    }
  }

  List<
    ({
      int nuOrden,
      int? splitPart,
      int totalParts,
      bool isSplitTable,
      List<ReverseSqlTableConfig> groupTables,
    })
  >
  _computeRowMetas() {
    final rsqlScripts =
        widget.ticket?.reverseSql ?? const <DeployTicketScript>[];
    final configCache = <String, ReverseSqlConfig>{};

    ReverseSqlConfig getConfigFor(String nombre) {
      final norm = DeployTicketOrderItem.normalizeNameForIdentity(
        'RSQL',
        nombre,
      );
      return configCache.putIfAbsent(norm, () {
        final script = _findRsqlScript(rsqlScripts, nombre);
        return _parseRsqlConfig(script?.contenido ?? '');
      });
    }

    final metas =
        <
          ({
            int nuOrden,
            int? splitPart,
            int totalParts,
            bool isSplitTable,
            List<ReverseSqlTableConfig> groupTables,
          })
        >[];

    var nextActiveOrder = 1;
    for (var i = 0; i < widget.items.length; i++) {
      final item = widget.items[i];
      final effectiveOrder = item.excluido ? 0 : nextActiveOrder++;
      final cat = item.categoria.trim().toUpperCase();
      if (cat == 'RSQL' && item.splitPart != null) {
        final config = getConfigFor(item.nombre);
        final groups = config.fileGroups;
        final partIdx = item.splitPart! - 1;
        final groupTables = (partIdx >= 0 && partIdx < groups.length)
            ? groups[partIdx]
            : const <ReverseSqlTableConfig>[];
        final isSplitTable =
            groupTables.length == 1 && groupTables.first.splitFile == true;
        metas.add((
          nuOrden: effectiveOrder,
          splitPart: item.splitPart,
          totalParts: groups.isEmpty ? 1 : groups.length,
          isSplitTable: isSplitTable,
          groupTables: groupTables,
        ));
      } else {
        metas.add((
          nuOrden: effectiveOrder,
          splitPart: null,
          totalParts: 1,
          isSplitTable: false,
          groupTables: const [],
        ));
      }
    }
    return metas;
  }

  String _rsqlTooltip(
    ({
      int nuOrden,
      int? splitPart,
      int totalParts,
      bool isSplitTable,
      List<ReverseSqlTableConfig> groupTables,
    })
    meta,
  ) {
    if (meta.splitPart == null) {
      return 'Este .yaml genera 1 archivo SQL. El orden interno de sus tablas se edita en Scripts & Datos.';
    }
    final partLabel = 'P${meta.splitPart}';
    final kind = meta.isSplitTable ? 'split_file' : 'lote';
    final tablesDesc = meta.groupTables.isEmpty
        ? '(sin tablas detectadas)'
        : meta.groupTables.map((t) => t.name.toUpperCase()).join(', ');
    return 'Archivo independiente $partLabel de ${meta.totalParts} [$kind]\n'
        'NU_ORDEN: #${meta.nuOrden}\n'
        'Tablas: $tablesDesc\n'
        'Puedes arrastrar esta parte de forma independiente respecto a otros scripts.';
  }

  List<({int nuOrden, String categoria, String fileName})> _previewEntries() {
    final t = widget.ticket ?? const DeployTicket();
    final now = DateTime.now();
    final fechaYmd = DeployTicketExporterService.formatDateYmd(now);
    final fechaDdmmyyyy = DeployTicketExporterService.formatDateDdmmyyyy(now);
    final rawUser = (t.usuarioActualiza?.trim().isNotEmpty == true)
        ? t.usuarioActualiza!.trim().toLowerCase()
        : (t.usuarioCrea.trim().isNotEmpty
              ? t.usuarioCrea.trim().toLowerCase()
              : 'usuario');
    final version = t.version;
    var posicion = 1;
    final rsqlScripts = t.reverseSql;

    final entries = <({int nuOrden, String categoria, String fileName})>[];
    for (var i = 0; i < widget.items.length; i++) {
      final item = widget.items[i];
      if (item.excluido) continue;
      final cat = item.categoria.trim().toUpperCase();
      final name = item.nombre.trim();
      switch (cat) {
        case 'RN':
          final clean = DeployTicketExporterService.sanitizeRuleName(name);
          entries.add((
            nuOrden: entries.length + 1,
            categoria: cat,
            fileName: 'block-$rawUser-$clean-$fechaYmd-V$version.sql',
          ));
          break;
        case 'SQL':
          final posStr = posicion.toString().padLeft(2, '0');
          posicion++;
          final base = DeployTicketExporterService.cleanSqlScriptBaseName(name);
          entries.add((
            nuOrden: entries.length + 1,
            categoria: cat,
            fileName: '$posStr-$rawUser-$base-$fechaDdmmyyyy-V$version.sql',
          ));
          break;
        case 'RSQL':
          final base = DeployTicketExporterService.cleanReverseSqlBaseName(
            name,
          );
          if (item.splitPart != null) {
            final posStr = posicion.toString().padLeft(2, '0');
            posicion++;
            final suffix = item.splitPart == 1 ? '' : 'P${item.splitPart}';
            entries.add((
              nuOrden: entries.length + 1,
              categoria: cat,
              fileName:
                  '$posStr-$rawUser-${base}Reverse$fechaDdmmyyyy$suffix-$fechaYmd-V$version.sql',
            ));
          } else {
            final script = _findRsqlScript(rsqlScripts, name);
            final config = _parseRsqlConfig(script?.contenido ?? '');
            final groups = config.fileGroups;
            if (groups.length <= 1) {
              final posStr = posicion.toString().padLeft(2, '0');
              posicion++;
              entries.add((
                nuOrden: entries.length + 1,
                categoria: cat,
                fileName:
                    '$posStr-$rawUser-${base}Reverse$fechaDdmmyyyy-$fechaYmd-V$version.sql',
              ));
            } else {
              for (var groupIdx = 0; groupIdx < groups.length; groupIdx++) {
                final posStr = posicion.toString().padLeft(2, '0');
                posicion++;
                final suffix = groupIdx == 0 ? '' : 'P${groupIdx + 1}';
                entries.add((
                  nuOrden: entries.length + 1,
                  categoria: cat,
                  fileName:
                      '$posStr-$rawUser-${base}Reverse$fechaDdmmyyyy$suffix-$fechaYmd-V$version.sql',
                ));
              }
            }
          }
          break;
        case 'BLK':
          final base = DeployTicketExporterService.cleanSqlScriptBaseName(name);
          entries.add((
            nuOrden: entries.length + 1,
            categoria: cat,
            fileName:
                'block-$rawUser-$base$fechaDdmmyyyy-$fechaYmd-V$version.sql',
          ));
          break;
        case 'PCK':
          entries.add((
            nuOrden: entries.length + 1,
            categoria: cat,
            fileName: '${name.toUpperCase()}.sql',
          ));
          break;
        default:
          entries.add((
            nuOrden: entries.length + 1,
            categoria: cat,
            fileName: 'SIR.${name.toUpperCase()}.sql',
          ));
          break;
      }
    }
    return entries;
  }

  String _excelCellPreview(
    String colName,
    ({int nuOrden, String categoria, String fileName}) entry,
    DateTime now,
  ) {
    final t = widget.ticket ?? const DeployTicket();
    final usuario = (t.usuarioActualiza?.trim().isNotEmpty == true)
        ? t.usuarioActualiza!.trim().toUpperCase()
        : (t.usuarioCrea.trim().isNotEmpty
              ? t.usuarioCrea.trim().toUpperCase()
              : 'USUARIO');
    final autoriza = t.autoriza.trim().toUpperCase();
    final hr = t.hrEjecucion?.trim();
    final azureId = DeployTicket.extractAzureTicketIdFromUrl(t.url) ?? '';
    switch (colName) {
      case 'NM_SCRIPT':
        return entry.fileName;
      case 'FE_ACTU':
      case 'FE_PASE':
        return DeployTicketExporterService.formatDateDdMmYyyy(now);
      case 'CD_USUARIO_AUTORIZADOR':
        return autoriza.isEmpty ? '-' : autoriza;
      case 'CD_USUARIO_PASE':
        return usuario;
      case 'VERSION':
        return 'V${t.version}';
      case 'Tipo Solicitud':
        return t.tipoSolicitud.isEmpty ? '-' : t.tipoSolicitud;
      case 'Solicitud':
        return t.numeroSolicitud.isEmpty ? '-' : t.numeroSolicitud;
      case 'HR_EJECUCION':
        return (hr != null && hr.isNotEmpty) ? hr : '(sin hora)';
      case 'NU_APROBACION_AZURE_DEVOP':
        return azureId.isEmpty ? '-' : azureId;
      case DeployExportColumnsConfig.colNuOrden:
        return '${entry.nuOrden}';
      default:
        return '';
    }
  }

  String _buildAuditPreviewSql(
    List<({int nuOrden, String categoria, String fileName})> entries,
  ) {
    final cols = _columnsConfig.activeAuditColumnNames;
    if (cols.isEmpty) {
      return '-- Ninguna columna activa para PASEAMBIENTESCRIPT.';
    }
    if (entries.isEmpty) {
      return '-- Sin artefactos en el ticket.';
    }
    final t = widget.ticket ?? const DeployTicket();
    final usuario = (t.usuarioActualiza?.trim().isNotEmpty == true)
        ? t.usuarioActualiza!.trim().toUpperCase()
        : (t.usuarioCrea.trim().isNotEmpty
              ? t.usuarioCrea.trim().toUpperCase()
              : 'USUARIO');
    final autoriza = t.autoriza.trim().toUpperCase();
    final hr = t.hrEjecucion?.trim();
    final azureId = DeployTicket.extractAzureTicketIdFromUrl(t.url) ?? '';
    final sb = StringBuffer();
    for (final e in entries) {
      final vals = cols
          .map((col) {
            switch (col) {
              case 'Version':
                return '${t.version}';
              case 'NM_SCRIPT':
                return "'${e.fileName}'";
              case 'FE_ACTU':
              case 'FE_PASE':
                return 'SYSDATE';
              case 'CD_USUARIO_AUTORIZADOR':
                return "'$autoriza'";
              case 'CD_USUARIO_PASE':
                return "'$usuario'";
              case 'ST_PASE':
                return 'NULL';
              case 'TP_SOLICITUD':
                return "'${t.tipoSolicitud}'";
              case 'NU_SOLICITUD':
                return "'${t.numeroSolicitud}'";
              case 'TX_ERROR':
              case 'ID_PROCESO':
                return 'NULL';
              case 'HR_EJECUCION':
                return (hr != null && hr.isNotEmpty) ? "'$hr'" : 'NULL';
              case 'NU_APROBACION_AZURE_DEVOP':
                return azureId.isEmpty ? 'NULL' : "'$azureId'";
              case DeployExportColumnsConfig.colNuOrden:
                return '${e.nuOrden}';
              default:
                return 'NULL';
            }
          })
          .join(', ');
      sb.writeln('INSERT INTO PASEAMBIENTESCRIPT(${cols.join(', ')})');
      sb.writeln('Values($vals);');
      sb.writeln();
    }
    return sb.toString().trimRight();
  }

  String _buildOrderLinePreview() {
    if (widget.items.isEmpty) return 'ORDEN:';
    final formatted = widget.items
        .map((item) {
          final cat = item.categoria.trim().toUpperCase();
          final name = (cat == 'SQL' || cat == 'BLK')
              ? item.nombre.trim().replaceAll(
                  RegExp(r'\.(sql|pls)$', caseSensitive: false),
                  '',
                )
              : item.nombre.trim();
          final splitSuffix = (cat == 'RSQL' && item.splitPart != null)
              ? '#P${item.splitPart}'
              : '';
          final excludedPrefix = item.excluido ? '!' : '';
          return '$excludedPrefix$cat|$name$splitSuffix';
        })
        .join(',');
    return 'ORDEN:$formatted';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = widget.isDark;
    final cardBg = isDark ? const Color(0xFF1E2028) : Colors.white;
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.08);
    final rowMetas = _computeRowMetas();
    final hasAnySplit = rowMetas.any((m) => m.splitPart != null);
    final activeCount = widget.items.where((e) => !e.excluido).length;
    final excludedCount = widget.items.length - activeCount;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: cs.primary.withValues(alpha: isDark ? 0.12 : 0.06),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: cs.primary.withValues(alpha: 0.25)),
          ),
          child: Row(
            children: [
              Icon(Icons.low_priority_rounded, size: 20, color: cs.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            'Orden General de Ejecución (NU_ORDEN)',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurface,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (widget.items.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: excludedCount > 0
                                  ? Colors.orange.withValues(
                                      alpha: isDark ? 0.2 : 0.12,
                                    )
                                  : cs.primary.withValues(
                                      alpha: isDark ? 0.22 : 0.12,
                                    ),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: excludedCount > 0
                                    ? Colors.orange.withValues(alpha: 0.45)
                                    : cs.primary.withValues(alpha: 0.35),
                                width: 0.7,
                              ),
                            ),
                            child: Text(
                              excludedCount > 0
                                  ? '$activeCount activos · $excludedCount excluidos'
                                  : '$activeCount activos',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: excludedCount > 0
                                    ? (isDark
                                          ? Colors.orange.shade200
                                          : Colors.orange.shade900)
                                    : cs.primary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    Text(
                      'Arrastra los scripts para definir su secuencia y desmarca los que desees excluir del pase, .xlsx y preselección de Push.',
                      style: TextStyle(
                        fontSize: 11.2,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (widget.items.isNotEmpty) ...[
                Tooltip(
                  message: excludedCount > 0
                      ? 'Incluir todos los scripts en el pase'
                      : 'Excluir todos los scripts del pase',
                  child: OutlinedButton.icon(
                    key: const ValueKey('order_tab_toggle_all_excluded_btn'),
                    onPressed: () => _setAllExcluded(excludedCount == 0),
                    icon: Icon(
                      excludedCount > 0
                          ? Icons.done_all_rounded
                          : Icons.remove_done_rounded,
                      size: 15,
                    ),
                    label: Text(
                      excludedCount > 0 ? 'Incluir todos' : 'Excluir todos',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              OutlinedButton.icon(
                onPressed: widget.items.isEmpty
                    ? null
                    : () async {
                        if (!_showPreview) {
                          await _loadColumnsConfig();
                        }
                        if (!mounted) return;
                        setState(() => _showPreview = !_showPreview);
                      },
                icon: Icon(
                  _showPreview
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 15,
                ),
                label: Text(
                  _showPreview
                      ? 'Ocultar vista previa'
                      : (hasAnySplit
                            ? 'Vista previa ($activeCount SQL)'
                            : 'Vista previa'),
                  style: const TextStyle(fontSize: 11.5),
                ),
                style: OutlinedButton.styleFrom(
                  backgroundColor: _showPreview
                      ? cs.primary.withValues(alpha: isDark ? 0.2 : 0.1)
                      : null,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                onPressed: widget.items.isEmpty
                    ? null
                    : widget.onResetDefaultOrder,
                icon: const Icon(Icons.restart_alt_rounded, size: 15),
                label: const Text(
                  'Orden por defecto',
                  style: TextStyle(fontSize: 11.5),
                ),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (widget.items.isEmpty)
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.playlist_add_rounded,
                    size: 42,
                    color: cs.onSurfaceVariant.withValues(alpha: 0.4),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Aún no hay scripts o artefactos en el ticket.',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Agrega elementos en Código, Scripts o Esquema para ordenarlos aquí.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          Expanded(
            child: Builder(
              builder: (context) {
                // Calcular ocurrencia estable por identityKey (sin depender de `index`)
                // para que ReorderableListView rastree cada tarjeta al arrastrar.
                final seenCounts = <String, int>{};
                final stableKeys = <String>[
                  for (final item in widget.items)
                    () {
                      final occ = (seenCounts[item.identityKey] ?? 0) + 1;
                      seenCounts[item.identityKey] = occ;
                      return 'order_${item.identityKey}_#$occ';
                    }(),
                ];

                return ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  itemCount: widget.items.length,
                  // ignore: deprecated_member_use
                  onReorder: _onReorder,
                  proxyDecorator: (child, index, animation) {
                    return AnimatedBuilder(
                      animation: animation,
                      builder: (context, child) {
                        final elevation = Tween<double>(
                          begin: 0,
                          end: 8,
                        ).evaluate(animation);
                        return Material(
                          elevation: elevation,
                          color: Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          child: child,
                        );
                      },
                      child: child,
                    );
                  },
                  itemBuilder: (context, index) {
                    final item = widget.items[index];
                    final meta = rowMetas[index];
                    final isExcluded = item.excluido;
                    final catUpper = item.categoria.trim().toUpperCase();
                    final catColor = _colorForCategory(catUpper);
                    final isRsql = catUpper == 'RSQL';
                    final isSplitPart = isRsql && meta.splitPart != null;
                    final orderLabel = isExcluded
                        ? 'Excluido'
                        : '#${meta.nuOrden}';
                    final displayName =
                        isRsql &&
                            !item.nombre.toLowerCase().endsWith('.yaml') &&
                            !item.nombre.toLowerCase().endsWith('.yml')
                        ? '${item.nombre}.yaml'
                        : item.nombre;
                    final tablesSummary = meta.groupTables
                        .map((t) => t.name.toUpperCase())
                        .join(', ');

                    return Padding(
                      key: ValueKey(stableKeys[index]),
                      padding: const EdgeInsets.only(bottom: 7),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: isExcluded
                              ? (isDark
                                    ? const Color(0xFF181A20)
                                    : Colors.grey.shade100)
                              : cardBg,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isExcluded
                                ? Colors.orange.withValues(
                                    alpha: isDark ? 0.28 : 0.35,
                                  )
                                : (isSplitPart
                                      ? Colors.amber.withValues(
                                          alpha: isDark ? 0.35 : 0.45,
                                        )
                                      : borderColor),
                            width: 0.9,
                          ),
                        ),
                        child: Row(
                          children: [
                            Tooltip(
                              message: isExcluded
                                  ? 'Script excluido del pase (clic para incluir)'
                                  : 'Script incluido en el pase (clic para excluir)',
                              child: SizedBox(
                                width: 28,
                                height: 28,
                                child: Checkbox(
                                  key: ValueKey(
                                    'order_item_checkbox_${item.identityKey}',
                                  ),
                                  value: !isExcluded,
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  onChanged: (val) =>
                                      _toggleExcluded(index, val ?? true),
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: ReorderableDragStartListener(
                                index: index,
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.grab,
                                  child: ColoredBox(
                                    color: Colors.transparent,
                                    child: Row(
                                      children: [
                                        Tooltip(
                                          message:
                                              'Arrastrar para mover posición en el pase',
                                          child: Padding(
                                            padding: const EdgeInsets.all(4),
                                            child: Icon(
                                              Icons.drag_indicator_rounded,
                                              size: 18,
                                              color: isDark
                                                  ? Colors.white54
                                                  : Colors.black45,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Tooltip(
                                          message: isExcluded
                                              ? 'Excluido: no se exporta ni consume NU_ORDEN'
                                              : (isSplitPart
                                                    ? 'NU_ORDEN ${meta.nuOrden} (parte P${meta.splitPart} de ${meta.totalParts})'
                                                    : 'NU_ORDEN ${meta.nuOrden}'),
                                          child: Container(
                                            constraints: BoxConstraints(
                                              minWidth: isExcluded ? 58 : 32,
                                            ),
                                            alignment: Alignment.center,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: isExcluded
                                                  ? Colors.orange.withValues(
                                                      alpha: isDark
                                                          ? 0.18
                                                          : 0.12,
                                                    )
                                                  : (isDark
                                                        ? const Color(
                                                            0xFF16181D,
                                                          )
                                                        : Colors.grey.shade200),
                                              borderRadius:
                                                  BorderRadius.circular(5),
                                              border: Border.all(
                                                color: isExcluded
                                                    ? Colors.orange.withValues(
                                                        alpha: 0.5,
                                                      )
                                                    : (isSplitPart
                                                          ? Colors.amber
                                                                .withValues(
                                                                  alpha: 0.55,
                                                                )
                                                          : (isDark
                                                                ? Colors.white12
                                                                : Colors
                                                                      .grey
                                                                      .shade300)),
                                              ),
                                            ),
                                            child: Text(
                                              orderLabel,
                                              style: TextStyle(
                                                fontSize: isExcluded ? 10 : 11,
                                                fontWeight: FontWeight.w700,
                                                color: isExcluded
                                                    ? (isDark
                                                          ? Colors
                                                                .orange
                                                                .shade200
                                                          : Colors
                                                                .orange
                                                                .shade900)
                                                    : (isSplitPart
                                                          ? (isDark
                                                                ? Colors
                                                                      .amberAccent
                                                                      .shade100
                                                                : Colors
                                                                      .amber
                                                                      .shade900)
                                                          : cs.onSurface),
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Tooltip(
                                          message: _labelForCategory(catUpper),
                                          child: Opacity(
                                            opacity: isExcluded ? 0.5 : 1.0,
                                            child: Container(
                                              width: 52,
                                              alignment: Alignment.center,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 6,
                                                    vertical: 3,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: catColor.withValues(
                                                  alpha: 0.14,
                                                ),
                                                borderRadius:
                                                    BorderRadius.circular(5),
                                                border: Border.all(
                                                  color: catColor.withValues(
                                                    alpha: 0.35,
                                                  ),
                                                  width: 0.7,
                                                ),
                                              ),
                                              child: Text(
                                                catUpper,
                                                style: TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w700,
                                                  color: catColor,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  displayName,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 12.5,
                                                    fontWeight: FontWeight.w600,
                                                    color: isExcluded
                                                        ? cs.onSurfaceVariant
                                                              .withValues(
                                                                alpha: 0.65,
                                                              )
                                                        : cs.onSurface,
                                                    decoration: isExcluded
                                                        ? TextDecoration
                                                              .lineThrough
                                                        : null,
                                                  ),
                                                ),
                                              ),
                                              if (isRsql) ...[
                                                const SizedBox(width: 8),
                                                Tooltip(
                                                  message: _rsqlTooltip(meta),
                                                  child: Container(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 7,
                                                          vertical: 2,
                                                        ),
                                                    decoration: BoxDecoration(
                                                      color:
                                                          (isSplitPart
                                                                  ? Colors.amber
                                                                  : Colors.teal)
                                                              .withValues(
                                                                alpha: isDark
                                                                    ? 0.22
                                                                    : 0.12,
                                                              ),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            6,
                                                          ),
                                                      border: Border.all(
                                                        color:
                                                            (isSplitPart
                                                                    ? Colors
                                                                          .amber
                                                                    : Colors
                                                                          .teal)
                                                                .withValues(
                                                                  alpha: 0.48,
                                                                ),
                                                        width: 0.7,
                                                      ),
                                                    ),
                                                    child: Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        if (isSplitPart) ...[
                                                          Icon(
                                                            Icons
                                                                .call_split_rounded,
                                                            size: 11,
                                                            color: isDark
                                                                ? Colors
                                                                      .amberAccent
                                                                      .shade100
                                                                : Colors
                                                                      .amber
                                                                      .shade900,
                                                          ),
                                                          const SizedBox(
                                                            width: 4,
                                                          ),
                                                        ],
                                                        Text(
                                                          isSplitPart
                                                              ? 'P${meta.splitPart} · ${meta.isSplitTable ? 'split_file' : 'lote'}'
                                                              : '.yaml cambia orden internamente',
                                                          style: TextStyle(
                                                            fontSize: 10,
                                                            fontWeight:
                                                                FontWeight.w600,
                                                            color: isSplitPart
                                                                ? (isDark
                                                                      ? Colors
                                                                            .amberAccent
                                                                            .shade100
                                                                      : Colors
                                                                            .amber
                                                                            .shade900)
                                                                : (isDark
                                                                      ? Colors
                                                                            .tealAccent
                                                                            .shade100
                                                                      : Colors
                                                                            .teal
                                                                            .shade800),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                                if (isSplitPart &&
                                                    tablesSummary
                                                        .isNotEmpty) ...[
                                                  const SizedBox(width: 8),
                                                  Flexible(
                                                    child: Text(
                                                      tablesSummary,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        color:
                                                            cs.onSurfaceVariant,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            if (widget.onOpenItem != null)
                              IconButton(
                                icon: Icon(
                                  Icons.open_in_new_rounded,
                                  size: 15,
                                  color: catColor,
                                ),
                                tooltip: 'Abrir "$displayName"',
                                visualDensity: VisualDensity.compact,
                                onPressed: () => widget.onOpenItem!(item),
                              ),
                            IconButton(
                              icon: const Icon(
                                Icons.arrow_upward_rounded,
                                size: 16,
                              ),
                              tooltip: 'Mover hacia arriba (ejecutar antes)',
                              visualDensity: VisualDensity.compact,
                              onPressed: index > 0
                                  ? () => _moveItem(index, index - 1)
                                  : null,
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.arrow_downward_rounded,
                                size: 16,
                              ),
                              tooltip: 'Mover hacia abajo (ejecutar después)',
                              visualDensity: VisualDensity.compact,
                              onPressed: index < widget.items.length - 1
                                  ? () => _moveItem(index, index + 1)
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        if (_showPreview && widget.items.isNotEmpty) ...[
          const SizedBox(height: 10),
          _buildPreviewPanel(cs, isDark, borderColor),
        ],
      ],
    );
  }

  Widget _buildPreviewPanel(ColorScheme cs, bool isDark, Color borderColor) {
    final entries = _previewEntries();
    final excelCols = _columnsConfig.activeExcelColumnNames;
    final now = DateTime.now();
    final panelBg = isDark ? const Color(0xFF14161B) : const Color(0xFFF8FAFC);

    return Container(
      height: 210,
      decoration: BoxDecoration(
        color: panelBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.primary.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1B1E25) : Colors.grey.shade100,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(9),
              ),
              border: Border(bottom: BorderSide(color: borderColor)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        Icon(
                          Icons.preview_rounded,
                          size: 15,
                          color: cs.primary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Vista previa en tiempo real',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(width: 12),
                        _buildPreviewChip(0, 'Excel (.xlsx)', cs, isDark),
                        const SizedBox(width: 6),
                        _buildPreviewChip(1, 'Auditoría (SQL)', cs, isDark),
                        const SizedBox(width: 6),
                        _buildPreviewChip(2, 'index.txt (ORDEN)', cs, isDark),
                      ],
                    ),
                  ),
                ),
                if (_previewTab == 1 || _previewTab == 2) ...[
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: 'Copiar vista previa',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.copy_rounded, size: 15),
                    onPressed: () {
                      final text = _previewTab == 1
                          ? _buildAuditPreviewSql(entries)
                          : _buildOrderLinePreview();
                      Clipboard.setData(ClipboardData(text: text));
                      AppToast.success('Vista previa copiada al portapapeles');
                    },
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: _previewTab == 0
                ? (excelCols.isEmpty
                      ? Center(
                          child: Text(
                            'No hay columnas activas para Excel (.xlsx).',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        )
                      : _buildBidirectionalScroll(
                          vertCtrl: _excelVertCtrl,
                          horizCtrl: _excelHorizCtrl,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(8, 6, 14, 14),
                            child: DataTable(
                              headingRowHeight: 28,
                              dataRowMinHeight: 26,
                              dataRowMaxHeight: 28,
                              columnSpacing: 18,
                              horizontalMargin: 10,
                              headingTextStyle: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                fontFamily: 'Consolas',
                                color: cs.primary,
                              ),
                              dataTextStyle: TextStyle(
                                fontSize: 11,
                                fontFamily: 'Consolas',
                                color: cs.onSurface,
                              ),
                              columns: [
                                for (final col in excelCols)
                                  DataColumn(label: Text(col)),
                              ],
                              rows: [
                                for (final e in entries)
                                  DataRow(
                                    cells: [
                                      for (final col in excelCols)
                                        DataCell(
                                          Text(_excelCellPreview(col, e, now)),
                                        ),
                                    ],
                                  ),
                              ],
                            ),
                          ),
                        ))
                : _buildBidirectionalScroll(
                    vertCtrl: _textVertCtrl,
                    horizCtrl: _textHorizCtrl,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 8, 16, 16),
                      child: SelectableText(
                        _previewTab == 1
                            ? _buildAuditPreviewSql(entries)
                            : _buildOrderLinePreview(),
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 11.2,
                          height: 1.45,
                          color: isDark
                              ? const Color(0xFFDCDCAA)
                              : Colors.blueGrey.shade900,
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildBidirectionalScroll({
    required ScrollController vertCtrl,
    required ScrollController horizCtrl,
    required Widget child,
  }) {
    return Listener(
      onPointerSignal: (event) {
        if (event is! PointerScrollEvent) return;
        final isShift = HardwareKeyboard.instance.isShiftPressed;
        // Soporte para Shift + rueda de ratón o rueda horizontal (tilt wheel / touchpad)
        final dx = event.scrollDelta.dx != 0
            ? event.scrollDelta.dx
            : (isShift ? event.scrollDelta.dy : 0.0);
        if (dx != 0 && horizCtrl.hasClients) {
          final target = (horizCtrl.offset + dx).clamp(
            0.0,
            horizCtrl.position.maxScrollExtent,
          );
          horizCtrl.jumpTo(target);
        }
      },
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(
          dragDevices: {
            PointerDeviceKind.touch,
            PointerDeviceKind.mouse,
            PointerDeviceKind.trackpad,
            PointerDeviceKind.stylus,
          },
        ),
        child: Scrollbar(
          controller: vertCtrl,
          thumbVisibility: true,
          trackVisibility: true,
          child: Scrollbar(
            controller: horizCtrl,
            thumbVisibility: true,
            trackVisibility: true,
            notificationPredicate: (notif) =>
                notif.depth == 1 || notif.metrics.axis == Axis.horizontal,
            child: SingleChildScrollView(
              controller: vertCtrl,
              scrollDirection: Axis.vertical,
              child: SingleChildScrollView(
                controller: horizCtrl,
                scrollDirection: Axis.horizontal,
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewChip(int idx, String label, ColorScheme cs, bool isDark) {
    final selected = _previewTab == idx;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => setState(() => _previewTab = idx),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: selected
              ? cs.primary.withValues(alpha: isDark ? 0.28 : 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected
                ? cs.primary.withValues(alpha: 0.6)
                : cs.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? cs.primary : cs.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
