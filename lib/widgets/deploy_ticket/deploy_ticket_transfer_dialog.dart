import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/deploy_ticket.dart';
import '../../models/deploy_ticket_transfer_models.dart';
import '../../services/deploy_ticket_transfer_service.dart';
import '../ambiente_selector.dart';
import '../app_toast.dart';
import '../constellation_background.dart';
import '../floating_window.dart';
import 'deploy_ticket_artifact_opener.dart';

/// Abre el diálogo modal para transferir los artefactos de una [DeployTicket]
/// (`RN`, `PROC`, `FUN`, `PCK`, `OBJ`, `TRG`, `SQL`, `RSQL`, `BLK`) hacia una
/// o más bases de datos no productivas (`Desa`, `Demo`, `QA`, `Replica`).
///
/// Usa `showFloatingDialog` para montarse siempre por encima de las ventanas
/// flotantes (`DeployTicketsBrowserDialog`, `DeployTicketEditorDialog`).
Future<void> showDeployTicketTransferDialog(
  BuildContext context, {
  required DeployTicket ticket,
  DeployTicketTransferService? service,
}) {
  return showFloatingDialog<void>(
    context,
    (ctx, close) => DeployTicketTransferDialog(
      ticket: ticket,
      service: service,
      onClose: () => close(),
    ),
    barrierDismissible: false,
  );
}

class DeployTicketTransferDialog extends StatefulWidget {
  final DeployTicket ticket;
  final DeployTicketTransferService? service;
  final VoidCallback? onClose;

  const DeployTicketTransferDialog({
    super.key,
    required this.ticket,
    this.service,
    this.onClose,
  });

  @override
  State<DeployTicketTransferDialog> createState() =>
      _DeployTicketTransferDialogState();
}

class _DeployTicketTransferDialogState
    extends State<DeployTicketTransferDialog> {
  late final DeployTicketTransferService _service;
  late final List<DeployTicketTransferArtifact> _allArtifacts;

  late String _sourceAmbiente;
  final Set<String> _selectedTargets = {};
  final Set<String> _selectedArtifactIds = {};
  String? _categoryFilter; // null = Todas

  bool _transferGrants = true;
  bool _transferSynonyms = true;

  bool _running = false;
  bool _hasExecuted = false;
  int _completedCount = 0;
  int _totalCount = 0;
  final Map<String, DeployTicketTransferResult> _resultsByKey = {};
  List<String> _executedTargets = const [];

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? DeployTicketTransferService();
    _allArtifacts = buildTransferArtifactsFromTicket(widget.ticket);

    final normalizedSource = normalizeDeployTicketAmbiente(
      widget.ticket.database,
    );
    _sourceAmbiente = isProdAmbiente(normalizedSource)
        ? 'Desa'
        : normalizedSource;

    for (final a in _allArtifacts) {
      _selectedArtifactIds.add(a.id);
    }
  }

  List<String> get _availableTargets => kNonProdTransferAmbientes;

  List<DeployTicketTransferArtifact> get _filteredArtifacts {
    if (_categoryFilter == null) return _allArtifacts;
    return _allArtifacts.where((a) => a.categoria == _categoryFilter).toList();
  }

  List<DeployTicketTransferArtifact> get _selectedArtifacts =>
      _allArtifacts.where((a) => _selectedArtifactIds.contains(a.id)).toList();

  bool get _hasSchemaObjectsSelected =>
      _selectedArtifacts.any((a) => a.isSchemaObject);

  bool get _hasScriptsSelected =>
      _selectedArtifacts.any((a) => a.isInlineScript);

  bool get _canStart =>
      !_running && _selectedTargets.isNotEmpty && _selectedArtifacts.isNotEmpty;

  List<DeployTicketTransferResult> get _failedResults => _resultsByKey.values
      .where((r) => r.status == DeployTicketTransferStatus.error)
      .toList();

  List<DeployTicketTransferResult> get _successResults => _resultsByKey.values
      .where((r) => r.status == DeployTicketTransferStatus.success)
      .toList();

  List<DeployTicketTransferResult> get _skippedResults => _resultsByKey.values
      .where((r) => r.status == DeployTicketTransferStatus.skipped)
      .toList();

  void _onSourceChanged(String newSource) {
    if (_running) return;
    setState(() {
      _sourceAmbiente = newSource;
      // Si el destino coincide con el nuevo origen, lo desmarcamos por defecto.
      _selectedTargets.remove(newSource);
    });
  }

  void _toggleTarget(String env) {
    if (_running) return;
    if (env == _sourceAmbiente && !_hasScriptsSelected) return;
    setState(() {
      if (_selectedTargets.contains(env)) {
        _selectedTargets.remove(env);
      } else {
        _selectedTargets.add(env);
      }
    });
  }

  void _selectAllTargets() {
    if (_running) return;
    setState(() {
      _selectedTargets
        ..clear()
        ..addAll(_availableTargets.where((e) => e != _sourceAmbiente));
    });
  }

  void _clearTargets() {
    if (_running) return;
    setState(() => _selectedTargets.clear());
  }

  void _toggleArtifact(DeployTicketTransferArtifact artifact) {
    if (_running) return;
    setState(() {
      if (_selectedArtifactIds.contains(artifact.id)) {
        _selectedArtifactIds.remove(artifact.id);
      } else {
        _selectedArtifactIds.add(artifact.id);
      }
    });
  }

  void _selectAllVisible() {
    if (_running) return;
    setState(() {
      for (final a in _filteredArtifacts) {
        _selectedArtifactIds.add(a.id);
      }
    });
  }

  void _clearVisible() {
    if (_running) return;
    setState(() {
      for (final a in _filteredArtifacts) {
        _selectedArtifactIds.remove(a.id);
      }
    });
  }

  Future<void> _startTransfer() async {
    if (!_canStart) return;

    final targets = _availableTargets
        .where((t) => _selectedTargets.contains(t))
        .toList();
    final artifacts = _selectedArtifacts;

    setState(() {
      _running = true;
      _hasExecuted = true;
      _completedCount = 0;
      _totalCount = targets.length * artifacts.length;
      _executedTargets = targets;
      _resultsByKey.clear();
      for (final t in targets) {
        for (final a in artifacts) {
          final r = DeployTicketTransferResult(
            artifact: a,
            targetAmbiente: t,
            status: DeployTicketTransferStatus.pending,
          );
          _resultsByKey[r.key] = r;
        }
      }
    });

    await _service.run(
      artifacts: artifacts,
      sourceAmbiente: _sourceAmbiente,
      targetAmbientes: targets,
      transferGrants: _transferGrants,
      transferSynonyms: _transferSynonyms,
      onProgress: _handleProgress,
    );

    if (!mounted) return;
    setState(() => _running = false);
    _notifySummary();
  }

  Future<void> _retryFailed() async {
    if (_running) return;
    final failed = _failedResults;
    if (failed.isEmpty) return;

    final pairs = failed
        .map(
          (r) => DeployTicketTransferPair(
            artifact: r.artifact,
            targetAmbiente: r.targetAmbiente,
          ),
        )
        .toList();

    setState(() {
      _running = true;
      _completedCount = _totalCount - pairs.length;
      for (final p in pairs) {
        final pending = DeployTicketTransferResult(
          artifact: p.artifact,
          targetAmbiente: p.targetAmbiente,
          status: DeployTicketTransferStatus.pending,
        );
        _resultsByKey[pending.key] = pending;
      }
    });

    await _service.runPairs(
      pairs: pairs,
      sourceAmbiente: _sourceAmbiente,
      transferGrants: _transferGrants,
      transferSynonyms: _transferSynonyms,
      onProgress: _handleProgress,
    );

    if (!mounted) return;
    setState(() => _running = false);
    _notifySummary();
  }

  void _handleProgress(DeployTicketTransferResult update) {
    if (!mounted) return;
    setState(() {
      final prev = _resultsByKey[update.key];
      final wasFinished =
          prev != null &&
          (prev.status == DeployTicketTransferStatus.success ||
              prev.status == DeployTicketTransferStatus.error ||
              prev.status == DeployTicketTransferStatus.skipped);
      final isNowFinished =
          update.status == DeployTicketTransferStatus.success ||
          update.status == DeployTicketTransferStatus.error ||
          update.status == DeployTicketTransferStatus.skipped;
      if (!wasFinished && isNowFinished) {
        _completedCount++;
      }
      _resultsByKey[update.key] = update;
    });
  }

  void _notifySummary() {
    final errs = _failedResults.length;
    final ok = _successResults.length;
    if (errs == 0) {
      AppToast.success(
        'Transferencia completada: $ok artefacto(s) aplicado(s)',
      );
    } else {
      AppToast.warning(
        'Transferencia finalizada con $errs error(es) y $ok éxito(s)',
      );
    }
  }

  void _copyErrors() {
    final failed = _failedResults;
    if (failed.isEmpty) return;
    final buf = StringBuffer();
    for (final r in failed) {
      buf.writeln(
        '[${r.targetAmbiente}] [${r.artifact.categoria}] ${r.artifact.nombre}: ${r.message ?? 'Error desconocido'}',
      );
    }
    Clipboard.setData(ClipboardData(text: buf.toString()));
    AppToast.info('Errores copiados al portapapeles (${failed.length})');
  }

  void _showArtifactPreview(DeployTicketTransferArtifact artifact) {
    _showConsolidatedPreview([artifact], initialArtifactId: artifact.id);
  }

  void _showSelectedPreview() {
    final selected = _selectedArtifacts;
    if (selected.isEmpty) return;
    _showConsolidatedPreview(selected);
  }

  void _showConsolidatedPreview(
    List<DeployTicketTransferArtifact> artifacts, {
    String? initialArtifactId,
  }) {
    showFloatingDialog<void>(
      context,
      (ctx, close) => _TransferPreviewModal(
        artifacts: artifacts,
        initialArtifactId: initialArtifactId,
        sourceAmbiente: _sourceAmbiente,
        service: _service,
        onClose: () => close(),
      ),
    );
  }

  void _closeDialog() {
    if (_running) return;
    if (widget.onClose != null) {
      widget.onClose!();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final surface = isDark ? const Color(0xFF1A1E27) : const Color(0xFFF9FAFC);
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.1)
        : Colors.black.withValues(alpha: 0.1);

    final screenSize = MediaQuery.sizeOf(context);
    final dialogWidth = (screenSize.width * 0.78).clamp(640.0, 980.0);
    final dialogHeight = (screenSize.height * 0.84).clamp(520.0, 760.0);

    final ticketTitle = widget.ticket.numeroSolicitud.trim().isNotEmpty
        ? 'Ficha #${widget.ticket.numeroSolicitud}'
        : (widget.ticket.tipoSolicitud.trim().isNotEmpty
              ? widget.ticket.tipoSolicitud.trim()
              : 'Ficha de Pase');

    return Center(
      child: Material(
        color: surface,
        elevation: 22,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: Container(
          width: dialogWidth,
          height: dialogHeight,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: borderColor),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ── Header ─────────────────────────────────────────────────
              ConstellationHeader(
                padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: cs.primary.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.swap_horiz_rounded,
                        size: 20,
                        color: cs.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Transferir Ficha a otras Bases de Datos',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurface,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '$ticketTitle · ${_allArtifacts.length} artefacto(s) configurados · Producción excluida',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: isDark ? Colors.white60 : Colors.black54,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: _running
                          ? 'Espera o cancela la ejecución antes de cerrar'
                          : 'Cerrar',
                      icon: const Icon(Icons.close_rounded, size: 19),
                      onPressed: _running ? null : _closeDialog,
                    ),
                  ],
                ),
              ),

              // ── Body ───────────────────────────────────────────────────
              Expanded(
                child: _hasExecuted
                    ? _buildExecutionView(cs, isDark, borderColor)
                    : _buildConfigView(cs, isDark, borderColor),
              ),

              // ── Footer ─────────────────────────────────────────────────
              _buildFooter(cs, isDark, borderColor),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConfigView(ColorScheme cs, bool isDark, Color borderColor) {
    final cardBg = isDark ? const Color(0xFF212633) : Colors.white;
    final availableCategories = kDeployTicketTransferCategories
        .where((c) => _allArtifacts.any((a) => a.categoria == c))
        .toList();

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Selección de BD Origen y BD Destino ────────────────────────
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: borderColor),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    // Origen
                    Text(
                      'BD Origen:',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(width: 8),
                    MenuAnchor(
                      style: MenuStyle(
                        shape: WidgetStatePropertyAll(
                          RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                      menuChildren: kNonProdTransferAmbientes.map((env) {
                        final envColor = AmbienteSelector.colorForAmbiente(env);
                        final isSel = env == _sourceAmbiente;
                        return MenuItemButton(
                          onPressed: () => _onSourceChanged(env),
                          leadingIcon: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: envColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          trailingIcon: isSel
                              ? Icon(
                                  Icons.check_rounded,
                                  size: 14,
                                  color: cs.primary,
                                )
                              : null,
                          child: Text(
                            env,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: isSel
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        );
                      }).toList(),
                      builder: (context, controller, child) {
                        final envColor = AmbienteSelector.colorForAmbiente(
                          _sourceAmbiente,
                        );
                        return InkWell(
                          key: const ValueKey('transfer_source_ambiente_btn'),
                          borderRadius: BorderRadius.circular(6),
                          onTap: () {
                            if (controller.isOpen) {
                              controller.close();
                            } else {
                              controller.open();
                            }
                          },
                          child: Container(
                            height: 30,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: envColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: envColor.withValues(alpha: 0.45),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: envColor,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  _sourceAmbiente,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: cs.onSurface,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.arrow_drop_down_rounded,
                                  size: 18,
                                  color: cs.onSurfaceVariant,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                    const SizedBox(width: 14),
                    Icon(
                      Icons.arrow_forward_rounded,
                      size: 16,
                      color: isDark ? Colors.white38 : Colors.black38,
                    ),
                    const SizedBox(width: 12),
                    Text(
                      'BD Destino:',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: _availableTargets.map((env) {
                          final isSource = env == _sourceAmbiente;
                          final selected = _selectedTargets.contains(env);
                          final color = AmbienteSelector.colorForAmbiente(env);
                          return Tooltip(
                            message: isSource
                                ? 'Mismo ambiente que el origen'
                                : 'Transferir a $env',
                            child: FilterChip(
                              selected: selected,
                              label: Text(
                                isSource ? '$env (origen)' : env,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              selectedColor: color.withValues(alpha: 0.22),
                              checkmarkColor: color,
                              side: BorderSide(
                                color: selected
                                    ? color.withValues(alpha: 0.7)
                                    : borderColor,
                              ),
                              visualDensity: VisualDensity.compact,
                              onSelected: isSource
                                  ? null
                                  : (_) => _toggleTarget(env),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                    TextButton(
                      onPressed: _selectAllTargets,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      child: const Text(
                        'Todas',
                        style: TextStyle(fontSize: 11.5),
                      ),
                    ),
                    TextButton(
                      onPressed: _clearTargets,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      child: const Text(
                        'Ninguna',
                        style: TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 16,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (_hasSchemaObjectsSelected) ...[
                      _CompactCheckbox(
                        value: _transferGrants,
                        label: 'Transferir GRANTs',
                        onChanged: (v) =>
                            setState(() => _transferGrants = v ?? true),
                      ),
                      _CompactCheckbox(
                        value: _transferSynonyms,
                        label: 'Transferir sinónimos',
                        onChanged: (v) =>
                            setState(() => _transferSynonyms = v ?? true),
                      ),
                    ],
                    if (_hasScriptsSelected)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.verified_user_outlined,
                            size: 14,
                            color: Colors.teal.shade400,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            'SQL / BLK / .yaml: auto-COMMIT por script (ROLLBACK si falla)',
                            style: TextStyle(
                              fontSize: 11,
                              color: isDark ? Colors.white60 : Colors.black54,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // ── Barra de filtros de categoría y acciones masivas ───────────
          Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      ChoiceChip(
                        label: Text(
                          'Todos (${_allArtifacts.length})',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                        selected: _categoryFilter == null,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) =>
                            setState(() => _categoryFilter = null),
                      ),
                      for (final cat in availableCategories) ...[
                        const SizedBox(width: 6),
                        ChoiceChip(
                          label: Text(
                            '$cat (${_allArtifacts.where((a) => a.categoria == cat).length})',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          selected: _categoryFilter == cat,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) =>
                              setState(() => _categoryFilter = cat),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: _selectedArtifacts.isEmpty
                    ? null
                    : _showSelectedPreview,
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                ),
                icon: const Icon(Icons.visibility_outlined, size: 14),
                label: Text(
                  'Previsualizar (${_selectedArtifacts.length})',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
              const SizedBox(width: 4),
              TextButton(
                onPressed: _selectAllVisible,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: const Text('Todos', style: TextStyle(fontSize: 11.5)),
              ),
              TextButton(
                onPressed: _clearVisible,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: const Text('Ninguno', style: TextStyle(fontSize: 11.5)),
              ),
            ],
          ),

          const SizedBox(height: 8),

          // ── Lista seleccionable de artefactos / scripts ────────────────
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: borderColor),
              ),
              child: _allArtifacts.isEmpty
                  ? Center(
                      child: Text(
                        'Esta ficha no tiene artefactos ni scripts configurados.',
                        style: TextStyle(
                          fontSize: 13,
                          color: isDark ? Colors.white54 : Colors.black54,
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: _filteredArtifacts.length,
                      separatorBuilder: (_, _) => Divider(
                        height: 1,
                        thickness: 0.6,
                        color: borderColor,
                      ),
                      itemBuilder: (context, index) {
                        final artifact = _filteredArtifacts[index];
                        final checked = _selectedArtifactIds.contains(
                          artifact.id,
                        );
                        return InkWell(
                          onTap: () => _toggleArtifact(artifact),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            child: Row(
                              children: [
                                Checkbox(
                                  value: checked,
                                  visualDensity: VisualDensity.compact,
                                  onChanged: (_) => _toggleArtifact(artifact),
                                ),
                                SizedBox(
                                  width: 28,
                                  child: Text(
                                    '#${artifact.nuOrden}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontFamily: 'Consolas',
                                      color: isDark
                                          ? Colors.white38
                                          : Colors.black38,
                                    ),
                                  ),
                                ),
                                _CategoryBadge(categoria: artifact.categoria),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        artifact.nombre,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          color: cs.onSurface,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      Text(
                                        _artifactSubtitle(artifact),
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: isDark
                                              ? Colors.white54
                                              : Colors.black54,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ),
                                ),
                                if (canOpenDeployTicketArtifact(
                                  artifact.categoria,
                                ))
                                  IconButton(
                                    tooltip:
                                        'Abrir "${artifact.nombre}" en $_sourceAmbiente',
                                    icon: const Icon(
                                      Icons.open_in_new_rounded,
                                      size: 16,
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () => openDeployTicketArtifact(
                                      context,
                                      categoria: artifact.categoria,
                                      nombre: artifact.nombre,
                                      ticketDatabase: _sourceAmbiente,
                                    ),
                                  ),
                                IconButton(
                                  tooltip: 'Previsualizar extracción',
                                  icon: const Icon(
                                    Icons.visibility_outlined,
                                    size: 16,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () =>
                                      _showArtifactPreview(artifact),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }

  String _artifactSubtitle(DeployTicketTransferArtifact a) {
    if (a.categoria == 'RSQL') {
      return 'Genera DML desde $_sourceAmbiente y ejecuta en cada BD destino';
    }
    if (a.categoria == 'SQL' || a.categoria == 'BLK') {
      final lines = (a.scriptContent ?? '').trim().isEmpty
          ? 0
          : (a.scriptContent ?? '').trim().split('\n').length;
      return '${deployTicketCategoryLabel(a.categoria)} · $lines línea(s)';
    }
    return '${deployTicketCategoryLabel(a.categoria)} · desde $_sourceAmbiente';
  }

  Widget _buildExecutionView(ColorScheme cs, bool isDark, Color borderColor) {
    final progress = _totalCount > 0 ? _completedCount / _totalCount : 0.0;
    final okCount = _successResults.length;
    final errCount = _failedResults.length;
    final skipCount = _skippedResults.length;

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Progreso general ───────────────────────────────────────────
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _running
                          ? 'Transfiriendo ($_completedCount / $_totalCount)...'
                          : 'Completado: $okCount éxito(s) · $errCount error(es)${skipCount > 0 ? ' · $skipCount omitido(s)' : ''}',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: progress.clamp(0.0, 1.0),
                        minHeight: 6,
                      ),
                    ),
                  ],
                ),
              ),
              if (!_running && errCount > 0) ...[
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  onPressed: _copyErrors,
                  icon: const Icon(Icons.copy_rounded, size: 15),
                  label: const Text(
                    'Copiar errores',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ],
          ),

          const SizedBox(height: 14),

          // ── Resultados agrupados por BD destino ────────────────────────
          Expanded(
            child: ListView.separated(
              itemCount: _executedTargets.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, idx) {
                final env = _executedTargets[idx];
                final envResults = _resultsByKey.values
                    .where((r) => r.targetAmbiente == env)
                    .toList();
                final envColor = AmbienteSelector.colorForAmbiente(env);
                final envErrs = envResults
                    .where((r) => r.status == DeployTicketTransferStatus.error)
                    .length;
                final envOk = envResults
                    .where(
                      (r) => r.status == DeployTicketTransferStatus.success,
                    )
                    .length;

                return Container(
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF212633) : Colors.white,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: borderColor),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: envColor.withValues(alpha: 0.12),
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(9),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.storage_rounded,
                              size: 15,
                              color: envColor,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              env,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: cs.onSurface,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              '$envOk OK${envErrs > 0 ? ' · $envErrs error(es)' : ''}',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: envErrs > 0
                                    ? Colors.redAccent
                                    : Colors.green.shade400,
                              ),
                            ),
                          ],
                        ),
                      ),
                      for (final r in envResults)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: _StatusIcon(status: r.status),
                              ),
                              const SizedBox(width: 8),
                              _CategoryBadge(categoria: r.artifact.categoria),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      r.artifact.nombre,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: cs.onSurface,
                                      ),
                                    ),
                                    if (r.message != null &&
                                        r.message!.trim().isNotEmpty)
                                      SelectableText(
                                        r.message!,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color:
                                              r.status ==
                                                  DeployTicketTransferStatus
                                                      .error
                                              ? Colors.redAccent
                                              : (isDark
                                                    ? Colors.white60
                                                    : Colors.black54),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              if (canOpenDeployTicketArtifact(
                                r.artifact.categoria,
                              ))
                                IconButton(
                                  tooltip:
                                      'Abrir "${r.artifact.nombre}" en $_sourceAmbiente',
                                  icon: const Icon(
                                    Icons.open_in_new_rounded,
                                    size: 15,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 28,
                                    minHeight: 28,
                                  ),
                                  onPressed: () => openDeployTicketArtifact(
                                    context,
                                    categoria: r.artifact.categoria,
                                    nombre: r.artifact.nombre,
                                    ticketDatabase: _sourceAmbiente,
                                  ),
                                ),
                              if (r.duration != null)
                                Text(
                                  '${r.duration!.inMilliseconds} ms',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontFamily: 'Consolas',
                                    color: isDark
                                        ? Colors.white38
                                        : Colors.black38,
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(ColorScheme cs, bool isDark, Color borderColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: borderColor)),
      ),
      child: Row(
        children: [
          if (!_hasExecuted)
            Text(
              '${_selectedArtifacts.length} artefacto(s) · ${_selectedTargets.length} BD destino',
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.white60 : Colors.black54,
              ),
            )
          else if (!_running)
            TextButton.icon(
              onPressed: () => setState(() => _hasExecuted = false),
              icon: const Icon(Icons.arrow_back_rounded, size: 15),
              label: const Text(
                'Volver a selección',
                style: TextStyle(fontSize: 12),
              ),
            ),
          const Spacer(),
          if (_running)
            FilledButton.tonalIcon(
              onPressed: () => _service.cancel(),
              style: FilledButton.styleFrom(foregroundColor: Colors.redAccent),
              icon: const Icon(Icons.stop_circle_outlined, size: 16),
              label: const Text('Cancelar'),
            )
          else if (!_hasExecuted) ...[
            TextButton(onPressed: _closeDialog, child: const Text('Cancelar')),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _canStart ? _startTransfer : null,
              icon: const Icon(Icons.play_arrow_rounded, size: 17),
              label: Text(
                _canStart
                    ? 'Transferir (${_selectedArtifacts.length} × ${_selectedTargets.length})'
                    : 'Transferir',
              ),
            ),
          ] else ...[
            if (_failedResults.isNotEmpty) ...[
              FilledButton.tonalIcon(
                onPressed: _retryFailed,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: Text('Reintentar fallidos (${_failedResults.length})'),
              ),
              const SizedBox(width: 8),
            ],
            FilledButton(onPressed: _closeDialog, child: const Text('Cerrar')),
          ],
        ],
      ),
    );
  }
}

class _CompactCheckbox extends StatelessWidget {
  final bool value;
  final String label;
  final ValueChanged<bool?> onChanged;

  const _CompactCheckbox({
    required this.value,
    required this.label,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => onChanged(!value),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Checkbox(
            value: value,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onChanged: onChanged,
          ),
          Text(label, style: const TextStyle(fontSize: 11.5)),
        ],
      ),
    );
  }
}

class _CategoryBadge extends StatelessWidget {
  final String categoria;

  const _CategoryBadge({required this.categoria});

  Color get _color => switch (categoria) {
    'RN' => Colors.indigoAccent,
    'PROC' => Colors.blueAccent,
    'FUN' => Colors.cyan,
    'PCK' => Colors.deepPurpleAccent,
    'OBJ' => Colors.purpleAccent,
    'TRG' => Colors.orangeAccent,
    'SQL' => Colors.teal,
    'RSQL' => Colors.amber.shade700,
    'BLK' => Colors.pinkAccent,
    _ => Colors.grey,
  };

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: _color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: _color.withValues(alpha: 0.5), width: 0.7),
      ),
      child: Text(
        categoria,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w800,
          color: _color,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

class _StatusIcon extends StatelessWidget {
  final DeployTicketTransferStatus status;

  const _StatusIcon({required this.status});

  @override
  Widget build(BuildContext context) {
    return switch (status) {
      DeployTicketTransferStatus.pending => const Icon(
        Icons.schedule_rounded,
        size: 15,
        color: Colors.grey,
      ),
      DeployTicketTransferStatus.running => const SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      DeployTicketTransferStatus.success => Icon(
        Icons.check_circle_rounded,
        size: 15,
        color: Colors.green.shade400,
      ),
      DeployTicketTransferStatus.error => const Icon(
        Icons.error_rounded,
        size: 15,
        color: Colors.redAccent,
      ),
      DeployTicketTransferStatus.skipped => const Icon(
        Icons.remove_circle_outline_rounded,
        size: 15,
        color: Colors.amber,
      ),
    };
  }
}

/// Modal de vista previa universal que extrae (desde la BD origen o desde el
/// contenido inline de la ficha) exactamente lo que se transferirá/ejecutará
/// para uno o todos los artefactos seleccionados.
class _TransferPreviewModal extends StatefulWidget {
  final List<DeployTicketTransferArtifact> artifacts;
  final String? initialArtifactId;
  final String sourceAmbiente;
  final DeployTicketTransferService service;
  final VoidCallback onClose;

  const _TransferPreviewModal({
    required this.artifacts,
    this.initialArtifactId,
    required this.sourceAmbiente,
    required this.service,
    required this.onClose,
  });

  @override
  State<_TransferPreviewModal> createState() => _TransferPreviewModalState();
}

class _TransferPreviewModalState extends State<_TransferPreviewModal> {
  final Map<String, DeployTicketArtifactPreview> _previews = {};
  final Set<String> _loadingIds = {};
  late String _selectedId;
  int _selectedSectionIndex = 0;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _selectedId = widget.initialArtifactId ?? widget.artifacts.first.id;
    _loadAll();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> _loadAll() async {
    for (final artifact in widget.artifacts) {
      if (_disposed) return;
      await _loadOne(artifact);
    }
  }

  Future<void> _loadOne(DeployTicketTransferArtifact artifact) async {
    if (_disposed) return;
    setState(() {
      _loadingIds.add(artifact.id);
    });
    final preview = await widget.service.previewArtifact(
      artifact: artifact,
      sourceAmbiente: widget.sourceAmbiente,
    );
    if (_disposed || !mounted) return;
    setState(() {
      _loadingIds.remove(artifact.id);
      _previews[artifact.id] = preview;
      if (_selectedId == artifact.id) {
        _selectedSectionIndex = 0;
      }
    });
  }

  DeployTicketTransferArtifact get _currentArtifact =>
      widget.artifacts.firstWhere(
        (a) => a.id == _selectedId,
        orElse: () => widget.artifacts.first,
      );

  void _copyCurrent() {
    final preview = _previews[_selectedId];
    if (preview == null || preview.sections.isEmpty) return;
    final idx = _selectedSectionIndex.clamp(0, preview.sections.length - 1);
    final text = preview.sections[idx].content;
    Clipboard.setData(ClipboardData(text: text));
    AppToast.info('Contenido copiado (${preview.sections[idx].title})');
  }

  void _copyAll() {
    final buf = StringBuffer();
    for (final a in widget.artifacts) {
      final p = _previews[a.id];
      buf.writeln(
        '-- =========================================================================',
      );
      buf.writeln(
        '-- [${a.categoria}] ${a.nombre} (desde ${widget.sourceAmbiente})',
      );
      buf.writeln(
        '-- =========================================================================',
      );
      if (p == null) {
        buf.writeln('-- (Pendiente de cargar)');
      } else if (p.hasError && p.sections.isEmpty) {
        buf.writeln('-- ERROR: ${p.error}');
      } else {
        if (p.hasError) {
          buf.writeln('-- ERROR: ${p.error}');
        }
        for (final sec in p.sections) {
          if (p.sections.length > 1) {
            buf.writeln('-- --- ${sec.title} ---');
          }
          buf.writeln(sec.content);
        }
      }
      buf.writeln();
    }
    Clipboard.setData(ClipboardData(text: buf.toString()));
    AppToast.info('Vista previa completa copiada (${widget.artifacts.length})');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final borderColor = isDark ? Colors.white12 : Colors.black12;
    final isMulti = widget.artifacts.length > 1;
    final screenSize = MediaQuery.sizeOf(context);
    final width = (screenSize.width * (isMulti ? 0.84 : 0.68)).clamp(
      isMulti ? 760.0 : 620.0,
      1120.0,
    );
    final height = (screenSize.height * 0.82).clamp(480.0, 760.0);

    final current = _currentArtifact;
    final preview = _previews[current.id];
    final isLoadingCurrent =
        _loadingIds.contains(current.id) && preview == null;
    final loadedCount = _previews.length;
    final errorCount = _previews.values.where((p) => p.hasError).length;

    return Center(
      child: Material(
        color: isDark ? const Color(0xFF1A1E27) : Colors.white,
        elevation: 22,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: borderColor),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ── Header ─────────────────────────────────────────────────
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: borderColor)),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.visibility_outlined,
                      size: 18,
                      color: cs.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isMulti
                                ? 'Vista previa de extracción (${widget.artifacts.length} artefactos)'
                                : 'Vista previa: ${current.nombre}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            isMulti
                                ? 'BD Origen: ${widget.sourceAmbiente} · Cargados $loadedCount/${widget.artifacts.length}'
                                      '${errorCount > 0 ? ' · $errorCount con error' : ''}'
                                : 'BD Origen: ${widget.sourceAmbiente} · ${deployTicketCategoryLabel(current.categoria)}',
                            style: TextStyle(
                              fontSize: 11,
                              color: errorCount > 0
                                  ? Colors.redAccent
                                  : (isDark ? Colors.white60 : Colors.black54),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (isMulti)
                      TextButton.icon(
                        onPressed: _previews.isEmpty ? null : _copyAll,
                        icon: const Icon(Icons.copy_all_rounded, size: 15),
                        label: const Text(
                          'Copiar todo',
                          style: TextStyle(fontSize: 11.5),
                        ),
                      ),
                    IconButton(
                      tooltip: 'Recargar artefacto actual',
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      onPressed: isLoadingCurrent
                          ? null
                          : () => _loadOne(current),
                    ),
                    IconButton(
                      tooltip: 'Cerrar',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: widget.onClose,
                    ),
                  ],
                ),
              ),

              // ── Cuerpo: lista lateral (si multi) + visor de código ─────
              Expanded(
                child: Row(
                  children: [
                    if (isMulti)
                      Container(
                        width: 265,
                        decoration: BoxDecoration(
                          border: Border(right: BorderSide(color: borderColor)),
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.02)
                              : Colors.black.withValues(alpha: 0.02),
                        ),
                        child: ListView.separated(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          itemCount: widget.artifacts.length,
                          separatorBuilder: (_, _) => Divider(
                            height: 1,
                            thickness: 0.5,
                            color: borderColor,
                          ),
                          itemBuilder: (ctx, i) {
                            final a = widget.artifacts[i];
                            final selected = a.id == _selectedId;
                            final p = _previews[a.id];
                            final loading = _loadingIds.contains(a.id);
                            return InkWell(
                              onTap: () => setState(() {
                                _selectedId = a.id;
                                _selectedSectionIndex = 0;
                              }),
                              child: Container(
                                color: selected
                                    ? cs.primary.withValues(alpha: 0.14)
                                    : Colors.transparent,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                child: Row(
                                  children: [
                                    if (loading)
                                      const SizedBox(
                                        width: 13,
                                        height: 13,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.8,
                                        ),
                                      )
                                    else if (p == null)
                                      const Icon(
                                        Icons.schedule_rounded,
                                        size: 14,
                                        color: Colors.grey,
                                      )
                                    else if (p.hasError)
                                      const Icon(
                                        Icons.error_rounded,
                                        size: 14,
                                        color: Colors.redAccent,
                                      )
                                    else
                                      Icon(
                                        Icons.check_circle_rounded,
                                        size: 14,
                                        color: Colors.green.shade400,
                                      ),
                                    const SizedBox(width: 7),
                                    _CategoryBadge(categoria: a.categoria),
                                    const SizedBox(width: 7),
                                    Expanded(
                                      child: Text(
                                        a.nombre,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: selected
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: cs.onSurface,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    Expanded(
                      child: _buildArtifactDetail(
                        current,
                        preview,
                        isLoadingCurrent,
                        cs,
                        isDark,
                        borderColor,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildArtifactDetail(
    DeployTicketTransferArtifact artifact,
    DeployTicketArtifactPreview? preview,
    bool isLoading,
    ColorScheme cs,
    bool isDark,
    Color borderColor,
  ) {
    if (isLoading || preview == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(strokeWidth: 2.5),
            const SizedBox(height: 12),
            Text(
              'Extrayendo ${artifact.nombre} desde ${widget.sourceAmbiente}...',
              style: TextStyle(
                fontSize: 12.5,
                color: isDark ? Colors.white60 : Colors.black54,
              ),
            ),
          ],
        ),
      );
    }

    final sections = preview.sections;
    final safeIdx = sections.isEmpty
        ? 0
        : _selectedSectionIndex.clamp(0, sections.length - 1);
    final activeSection = sections.isEmpty ? null : sections[safeIdx];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Barra superior del artefacto actual (tabs de secciones + copiar)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: borderColor)),
          ),
          child: Row(
            children: [
              _CategoryBadge(categoria: artifact.categoria),
              const SizedBox(width: 8),
              Expanded(
                child: sections.length > 1
                    ? SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (var i = 0; i < sections.length; i++) ...[
                              if (i > 0) const SizedBox(width: 6),
                              ChoiceChip(
                                label: Text(
                                  sections[i].title,
                                  style: const TextStyle(fontSize: 11),
                                ),
                                selected: i == safeIdx,
                                visualDensity: VisualDensity.compact,
                                onSelected: (_) =>
                                    setState(() => _selectedSectionIndex = i),
                              ),
                            ],
                          ],
                        ),
                      )
                    : Text(
                        preview.subtitle ?? artifact.nombre,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: isDark ? Colors.white70 : Colors.black87,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
              ),
              if (activeSection != null)
                IconButton(
                  tooltip: 'Copiar pestaña actual',
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  visualDensity: VisualDensity.compact,
                  onPressed: _copyCurrent,
                ),
            ],
          ),
        ),
        if (preview.hasError)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: Colors.redAccent.withValues(alpha: 0.12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  size: 16,
                  color: Colors.redAccent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SelectableText(
                    preview.error!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.redAccent,
                    ),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: activeSection == null
              ? Center(
                  child: Text(
                    preview.hasError
                        ? 'No se pudo extraer contenido para previsualizar.'
                        : '(Sin contenido)',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: isDark ? Colors.white54 : Colors.black54,
                    ),
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(14),
                  child: SelectableText(
                    activeSection.content.trim().isEmpty
                        ? '(Sin contenido)'
                        : activeSection.content,
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 12,
                      color: isDark ? Colors.white70 : Colors.black87,
                      height: 1.45,
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}
