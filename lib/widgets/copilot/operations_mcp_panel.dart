import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/operations_project_models.dart';
import '../app_toast.dart';
import '../deploy_ticket/devops_markdown_view.dart';
import '../floating_window.dart' show showFloatingDialog;

/// Pills compactos con el estado de los 3 servidores MCP requeridos
/// (Azure DevOps, Sirweb-MCP-Server y Oracle SQLcl).
class McpStatusIndicatorsRow extends StatelessWidget {
  final McpDiagnosticsSnapshot? snapshot;
  final bool loading;
  final VoidCallback? onTapConfigure;

  const McpStatusIndicatorsRow({
    super.key,
    required this.snapshot,
    this.loading = false,
    this.onTapConfigure,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (loading && snapshot == null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 11,
            height: 11,
            child: CircularProgressIndicator(
              strokeWidth: 1.6,
              color: cs.primary,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            'Validando MCPs…',
            style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
          ),
        ],
      );
    }

    final requiredServers =
        snapshot?.requiredServers ??
        RequiredMcpId.values
            .map(
              (id) => McpServerStatus(
                requiredId: id,
                serverKey: id.canonicalKey,
                displayName: id.displayName,
                shortLabel: id.shortLabel,
                installed: false,
              ),
            )
            .toList(growable: false);

    return Wrap(
      spacing: 5,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final srv in requiredServers)
          _McpPill(server: srv, isDark: isDark, onTap: onTapConfigure),
      ],
    );
  }
}

class _McpPill extends StatelessWidget {
  final McpServerStatus server;
  final bool isDark;
  final VoidCallback? onTap;

  const _McpPill({required this.server, required this.isDark, this.onTap});

  @override
  Widget build(BuildContext context) {
    final Color color;
    final String statusText;
    if (!server.installed) {
      color = Theme.of(context).colorScheme.error;
      statusText = 'No instalado — clic para ver guía de instalación';
    } else if (!server.enabled) {
      color = const Color(0xFFD97706);
      statusText = 'Instalado pero deshabilitado (${server.sourceFile ?? ''})';
    } else {
      color = const Color(0xFF16A34A);
      final toolsNote = server.hasDisabledTools
          ? ' · ${server.enabledToolsCount}/${server.availableTools.length} herramientas activas'
          : ' · ${server.availableTools.length} herramientas';
      statusText =
          'Disponible (${server.sourceFile ?? 'configurado'})$toolsNote';
    }

    final pill = Container(
      key: ValueKey(
        'mcp_indicator_${server.requiredId?.name ?? server.serverKey}',
      ),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.18 : 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: color.withValues(alpha: isDark ? 0.5 : 0.35),
          width: 0.9,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6.5,
            height: 6.5,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4.5),
          Text(
            server.shortLabel,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          if (!server.installed) ...[
            const SizedBox(width: 3),
            Icon(Icons.warning_amber_rounded, size: 11, color: color),
          ] else if (server.hasDisabledTools && server.enabled) ...[
            const SizedBox(width: 3),
            Text(
              '${server.enabledToolsCount}/${server.availableTools.length}',
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w600,
                color: color.withValues(alpha: 0.85),
              ),
            ),
          ],
        ],
      ),
    );

    return Tooltip(
      message: '${server.displayName}: $statusText',
      child: onTap != null
          ? InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(10),
              child: pill,
            )
          : pill,
    );
  }
}

/// Panel completo de Proyecto de Operaciones (orquestador, agentes e instrucciones)
/// y Diagnóstico + Control de herramientas de servidores MCP para `CopilotConfigDialog`.
class OperationsProjectAndMcpPanel extends StatefulWidget {
  final TextEditingController projectPathCtrl;
  final OperationsProjectSnapshot? projectSnapshot;
  final bool loadingProject;
  final String selectedAgentId;
  final ValueChanged<String> onSelectedAgentChanged;
  final VoidCallback onPickProjectFolder;
  final VoidCallback onReloadProject;

  final bool enableMcpServers;
  final ValueChanged<bool> onEnableMcpServersChanged;
  final McpDiagnosticsSnapshot? mcpSnapshot;
  final bool loadingMcp;
  final VoidCallback onRevalidateMcps;
  final void Function(String serverKey, bool enabled) onToggleMcpServer;
  final void Function(String serverKey, String toolName, bool enabled)
  onToggleMcpTool;
  final void Function(String serverKey, List<String> allTools, bool enableAll)
  onToggleAllMcpTools;
  final void Function(McpServerStatus server)? onApplyRecommendedMcpTools;

  final bool generatingGuide;
  final String? installGuideMarkdown;
  final String? installGuideError;
  final VoidCallback onGenerateAiInstallGuide;
  final VoidCallback onShowQuickInstallGuide;
  final VoidCallback onDismissInstallGuide;

  const OperationsProjectAndMcpPanel({
    super.key,
    required this.projectPathCtrl,
    required this.projectSnapshot,
    required this.loadingProject,
    required this.selectedAgentId,
    required this.onSelectedAgentChanged,
    required this.onPickProjectFolder,
    required this.onReloadProject,
    required this.enableMcpServers,
    required this.onEnableMcpServersChanged,
    required this.mcpSnapshot,
    required this.loadingMcp,
    required this.onRevalidateMcps,
    required this.onToggleMcpServer,
    required this.onToggleMcpTool,
    required this.onToggleAllMcpTools,
    this.onApplyRecommendedMcpTools,
    required this.generatingGuide,
    required this.installGuideMarkdown,
    required this.installGuideError,
    required this.onGenerateAiInstallGuide,
    required this.onShowQuickInstallGuide,
    required this.onDismissInstallGuide,
  });

  @override
  State<OperationsProjectAndMcpPanel> createState() =>
      _OperationsProjectAndMcpPanelState();
}

enum _McpToolViewFilter { all, enabled, disabled, recommended }

class _OperationsProjectAndMcpPanelState
    extends State<OperationsProjectAndMcpPanel> {
  final Set<String> _expandedServers = <String>{};
  final Map<String, String> _toolFilterByServer = <String, String>{};
  final Map<String, TextEditingController> _toolFilterCtrls =
      <String, TextEditingController>{};
  final Map<String, ScrollController> _toolScrollCtrls =
      <String, ScrollController>{};
  final Map<String, _McpToolViewFilter> _toolViewFilterByServer =
      <String, _McpToolViewFilter>{};

  @override
  void dispose() {
    for (final ctrl in _toolFilterCtrls.values) {
      ctrl.dispose();
    }
    for (final ctrl in _toolScrollCtrls.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  TextEditingController _filterCtrlFor(String serverKey) {
    return _toolFilterCtrls.putIfAbsent(serverKey, TextEditingController.new);
  }

  ScrollController _toolScrollCtrlFor(String serverKey) {
    return _toolScrollCtrls.putIfAbsent(serverKey, ScrollController.new);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildProjectSection(cs, isDark),
        const SizedBox(height: 18),
        _buildMcpSection(cs, isDark),
      ],
    );
  }

  Widget _buildSectionHeader(
    ColorScheme cs,
    IconData icon,
    String title, {
    Widget? trailing,
  }) {
    return Row(
      children: [
        Icon(icon, size: 15, color: cs.primary),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            title,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: cs.onSurface,
            ),
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 8), trailing],
      ],
    );
  }

  Widget _buildProjectSection(ColorScheme cs, bool isDark) {
    final snap = widget.projectSnapshot;
    final allAgents = snap?.allAgents ?? const <OperationsAsset>[];
    final validAgentId = allAgents.any((a) => a.id == widget.selectedAgentId)
        ? widget.selectedAgentId
        : '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionHeader(
          cs,
          Icons.folder_special_rounded,
          'Proyecto de Operaciones (.github/)',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (snap != null && snap.rootPath.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Text(
                    'Actualizado ${_formatTime(snap.loadedAt)}',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: cs.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              TextButton.icon(
                key: const ValueKey('operations_project_reload_btn'),
                onPressed: widget.loadingProject
                    ? null
                    : widget.onReloadProject,
                icon: widget.loadingProject
                    ? SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: cs.primary,
                        ),
                      )
                    : const Icon(Icons.refresh_rounded, size: 14),
                label: const Text('Recargar', style: TextStyle(fontSize: 11.5)),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Indica la carpeta local donde viven tu orquestador, agentes (.github/agents/*.agent.md), instrucciones (.github/copilot-instructions.md y .github/instructions/*.instructions.md) y skills (.github/skills/ y .agents/skills/).',
          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('operations_project_path_field'),
                controller: widget.projectPathCtrl,
                style: const TextStyle(fontSize: 12.5),
                decoration: InputDecoration(
                  labelText: 'Carpeta del proyecto de operaciones',
                  hintText: r'C:\Proyectos\operaciones-sirweb',
                  isDense: true,
                  prefixIcon: const Icon(Icons.folder_outlined, size: 16),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
                onSubmitted: (_) => widget.onReloadProject(),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              key: const ValueKey('operations_project_browse_btn'),
              onPressed: widget.onPickProjectFolder,
              icon: const Icon(Icons.folder_open_rounded, size: 15),
              label: const Text('Examinar', style: TextStyle(fontSize: 12)),
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (snap != null && snap.rootPath.isNotEmpty) ...[
          Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: isDark
                  ? cs.surfaceContainerHighest.withValues(alpha: 0.28)
                  : cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: snap.exists
                    ? cs.outlineVariant.withValues(alpha: 0.5)
                    : cs.error.withValues(alpha: 0.5),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _AssetCountBadge(
                      icon: Icons.hub_rounded,
                      label: snap.orchestrator != null
                          ? 'Orquestador: ${snap.orchestrator!.name}'
                          : 'Sin orquestador',
                      color: snap.orchestrator != null
                          ? const Color(0xFF16A34A)
                          : const Color(0xFFD97706),
                      isDark: isDark,
                    ),
                    _AssetCountBadge(
                      icon: Icons.smart_toy_outlined,
                      label: '${snap.agents.length} agente(s)',
                      color: cs.primary,
                      isDark: isDark,
                    ),
                    _AssetCountBadge(
                      icon: Icons.menu_book_rounded,
                      label: '${snap.instructions.length} instrucción(es)',
                      color: const Color(0xFF0284C7),
                      isDark: isDark,
                    ),
                    _AssetCountBadge(
                      icon: Icons.auto_fix_high_rounded,
                      label: '${snap.skills.length} skill(s)',
                      color: const Color(0xFF7C3AED),
                      isDark: isDark,
                    ),
                  ],
                ),
                if (snap.warnings.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  for (final w in snap.warnings)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 13.5,
                            color: snap.exists
                                ? const Color(0xFFD97706)
                                : cs.error,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              w,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: snap.exists
                                    ? cs.onSurfaceVariant
                                    : cs.error,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                if (snap.orchestrator != null ||
                    snap.agents.isNotEmpty ||
                    snap.instructions.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (snap.orchestrator != null)
                        _buildAssetChip(cs, snap.orchestrator!),
                      for (final ag in snap.agents) _buildAssetChip(cs, ag),
                      for (final inst in snap.instructions)
                        _buildAssetChip(cs, inst),
                    ],
                  ),
                ],
                if (snap.skills.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      const Icon(
                        Icons.auto_fix_high_rounded,
                        size: 13.5,
                        color: Color(0xFF7C3AED),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Skills detectados (${snap.skills.length})',
                        style: TextStyle(
                          fontSize: 11.2,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    key: const ValueKey('operations_skills_wrap'),
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final sk in snap.skills) _buildAssetChip(cs, sk),
                    ],
                  ),
                ],
                if (allAgents.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _buildDefaultAgentPicker(cs, snap, allAgents, validAgentId),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildDefaultAgentPicker(
    ColorScheme cs,
    OperationsProjectSnapshot snap,
    List<OperationsAsset> allAgents,
    String validAgentId,
  ) {
    final currentLabel = validAgentId.isEmpty
        ? (snap.orchestrator != null
              ? 'Automático (${snap.orchestrator!.name})'
              : 'Automático (sin agente específico)')
        : (() {
            final found = allAgents.where((a) => a.id == validAgentId);
            if (found.isEmpty) return 'Automático';
            final a = found.first;
            return '${a.kind.label}: ${a.name}';
          })();

    return MenuAnchor(
      key: const ValueKey('operations_default_agent_dropdown'),
      menuChildren: [
        MenuItemButton(
          leadingIcon: Icon(
            validAgentId.isEmpty
                ? Icons.radio_button_checked_rounded
                : Icons.radio_button_unchecked_rounded,
            size: 16,
            color: validAgentId.isEmpty ? cs.primary : cs.onSurfaceVariant,
          ),
          onPressed: () => widget.onSelectedAgentChanged(''),
          child: Text(
            snap.orchestrator != null
                ? 'Automático (${snap.orchestrator!.name})'
                : 'Automático (sin agente específico)',
            style: const TextStyle(fontSize: 12),
          ),
        ),
        for (final a in allAgents)
          MenuItemButton(
            leadingIcon: Icon(
              validAgentId == a.id
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 16,
              color: validAgentId == a.id ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: () => widget.onSelectedAgentChanged(a.id),
            child: Text(
              '${a.kind.label}: ${a.name}',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
          ),
      ],
      builder: (context, controller, child) {
        return InkWell(
          onTap: () {
            if (controller.isOpen) {
              controller.close();
            } else {
              controller.open();
            }
          },
          borderRadius: BorderRadius.circular(8),
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: 'Orquestador / Agente predeterminado',
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
              suffixIcon: Icon(
                controller.isOpen
                    ? Icons.arrow_drop_up_rounded
                    : Icons.arrow_drop_down_rounded,
                size: 20,
              ),
            ),
            child: Text(
              currentLabel,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
          ),
        );
      },
    );
  }

  Widget _buildAssetChip(ColorScheme cs, OperationsAsset asset) {
    final icon = switch (asset.kind) {
      OperationsAssetKind.orchestrator => Icons.hub_rounded,
      OperationsAssetKind.agent => Icons.smart_toy_outlined,
      OperationsAssetKind.instruction => Icons.description_outlined,
      OperationsAssetKind.skill => Icons.auto_fix_high_rounded,
    };
    final iconColor = asset.kind == OperationsAssetKind.skill
        ? const Color(0xFF7C3AED)
        : cs.primary;
    return ActionChip(
      avatar: Icon(icon, size: 13.5, color: iconColor),
      label: Text(asset.name, style: const TextStyle(fontSize: 11)),
      tooltip:
          '${asset.relativePath}${asset.description.isNotEmpty ? '\n${asset.description}' : ''}\nClic para ver contenido',
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onPressed: () => _showAssetPreview(asset),
    );
  }

  static String _formatTime(DateTime dt) {
    final local = dt.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final ss = local.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }

  static String _formatDateTime(DateTime dt) {
    final local = dt.toLocal();
    final dd = local.day.toString().padLeft(2, '0');
    final mo = local.month.toString().padLeft(2, '0');
    return '$dd/$mo/${local.year} ${_formatTime(local)}';
  }

  void _showAssetPreview(OperationsAsset asset) {
    showFloatingDialog<void>(context, (ctx, close) {
      final cs = Theme.of(ctx).colorScheme;
      final subtitle = asset.lastModified != null
          ? '${asset.relativePath} · Modificado: ${_formatDateTime(asset.lastModified!)}'
          : asset.relativePath;
      return AlertDialog(
        title: Row(
          children: [
            Icon(
              asset.kind == OperationsAssetKind.skill
                  ? Icons.auto_fix_high_rounded
                  : Icons.article_outlined,
              size: 18,
              color: asset.kind == OperationsAssetKind.skill
                  ? const Color(0xFF7C3AED)
                  : cs.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${asset.kind.label}: ${asset.name}',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 620,
          height: 400,
          child: SingleChildScrollView(
            child: DevOpsMarkdownView(
              data: asset.content.isEmpty ? '_Archivo vacío_' : asset.content,
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => close(), child: const Text('Cerrar')),
        ],
      );
    });
  }

  Widget _buildMcpSection(ColorScheme cs, bool isDark) {
    final snap = widget.mcpSnapshot;
    final installedCount = snap?.installedRequiredCount ?? 0;
    final totalRequired = RequiredMcpId.values.length;
    final missing = snap?.missingRequired ?? const <McpServerStatus>[];
    final allOk = snap?.allRequiredInstalled ?? false;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionHeader(
          cs,
          Icons.extension_rounded,
          'Servidores MCP y Herramientas ($installedCount/$totalRequired requeridos)',
          trailing: TextButton.icon(
            key: const ValueKey('copilot_mcp_revalidate_btn'),
            onPressed: widget.loadingMcp ? null : widget.onRevalidateMcps,
            icon: widget.loadingMcp
                ? SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: cs.primary,
                    ),
                  )
                : const Icon(Icons.refresh_rounded, size: 14),
            label: const Text(
              'Re-validar MCPs',
              style: TextStyle(fontSize: 11.5),
            ),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Material(
          color: isDark
              ? cs.surfaceContainerHighest.withValues(alpha: 0.25)
              : cs.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.45)),
          ),
          clipBehavior: Clip.antiAlias,
          child: SwitchListTile(
            key: const ValueKey('copilot_enable_mcp_servers_switch'),
            dense: true,
            title: const Text(
              'Habilitar servidores MCP en las consultas de Copilot',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
            subtitle: const Text(
              'Permite que Copilot CLI utilice los MCPs activos y las instrucciones del proyecto de operaciones.',
              style: TextStyle(fontSize: 11),
            ),
            value: widget.enableMcpServers,
            onChanged: widget.onEnableMcpServersChanged,
          ),
        ),
        const SizedBox(height: 10),
        if (snap != null) ...[
          for (final srv in snap.servers) ...[
            _buildMcpServerCard(cs, isDark, srv),
            const SizedBox(height: 8),
          ],
          if (!allOk) _buildMissingMcpBanner(cs, isDark, missing),
          if (widget.installGuideMarkdown != null ||
              widget.installGuideError != null ||
              widget.generatingGuide) ...[
            const SizedBox(height: 10),
            _buildInstallGuidePanel(cs, isDark),
          ],
        ],
      ],
    );
  }

  Widget _buildMcpServerCard(ColorScheme cs, bool isDark, McpServerStatus srv) {
    final isExpanded = _expandedServers.contains(srv.serverKey);
    final Color statusColor;
    final String statusLabel;
    if (!srv.installed) {
      statusColor = cs.error;
      statusLabel = 'No instalado';
    } else if (!srv.enabled || !widget.enableMcpServers) {
      statusColor = const Color(0xFFD97706);
      statusLabel = 'Deshabilitado';
    } else {
      statusColor = const Color(0xFF16A34A);
      statusLabel = 'Disponible';
    }

    return Container(
      key: ValueKey('mcp_server_card_${srv.requiredId?.name ?? srv.serverKey}'),
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerHighest.withValues(alpha: 0.22)
            : cs.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: srv.installed
              ? statusColor.withValues(alpha: isDark ? 0.4 : 0.3)
              : cs.error.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 9, 8, 9),
            child: Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: statusColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              srv.displayName,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: statusColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              statusLabel,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: statusColor,
                              ),
                            ),
                          ),
                          if (!srv.isRequired) ...[
                            const SizedBox(width: 4),
                            Text(
                              'Adicional',
                              style: TextStyle(
                                fontSize: 10,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ] else if (srv.isUsingRecommendedPreset) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: cs.primary.withValues(
                                  alpha: isDark ? 0.22 : 0.12,
                                ),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 10,
                                    color: cs.primary,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    'Solo recomendadas',
                                    style: TextStyle(
                                      fontSize: 9.8,
                                      fontWeight: FontWeight.w700,
                                      color: cs.primary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        srv.installed
                            ? '${srv.transportType ?? 'mcp'} · ${srv.commandOrUrl ?? srv.serverKey}'
                            : (srv.requiredId?.description ??
                                  'No detectado en mcp-config.json ni .vscode/mcp.json.'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      if (srv.sourceFile != null)
                        Text(
                          'Origen: ${srv.sourceFile}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.75),
                          ),
                        ),
                      if (srv.installed && srv.availableTools.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: srv.enabled
                                ? (srv.enabledToolsCount /
                                      srv.availableTools.length)
                                : 0,
                            minHeight: 3,
                            backgroundColor: cs.outlineVariant.withValues(
                              alpha: isDark ? 0.35 : 0.45,
                            ),
                            valueColor: AlwaysStoppedAnimation<Color>(
                              srv.isUsingRecommendedPreset
                                  ? cs.primary
                                  : statusColor,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (srv.availableTools.isNotEmpty)
                  TextButton.icon(
                    key: ValueKey('mcp_tools_expand_${srv.serverKey}'),
                    onPressed: () {
                      setState(() {
                        if (isExpanded) {
                          _expandedServers.remove(srv.serverKey);
                        } else {
                          _expandedServers.add(srv.serverKey);
                        }
                      });
                    },
                    icon: Icon(
                      isExpanded
                          ? Icons.expand_less_rounded
                          : Icons.tune_rounded,
                      size: 14,
                    ),
                    label: Text(
                      '${srv.enabledToolsCount}/${srv.availableTools.length}',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                    ),
                  ),
                Switch(
                  key: ValueKey('mcp_server_switch_${srv.serverKey}'),
                  value: srv.enabled,
                  onChanged: widget.enableMcpServers
                      ? (v) => widget.onToggleMcpServer(srv.serverKey, v)
                      : null,
                ),
              ],
            ),
          ),
          if (isExpanded && srv.availableTools.isNotEmpty) ...[
            Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.4)),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Builder(
                builder: (context) {
                  final controlsEnabled =
                      widget.enableMcpServers && srv.enabled;
                  final filterText = (_toolFilterByServer[srv.serverKey] ?? '')
                      .trim()
                      .toLowerCase();
                  final viewFilter =
                      _toolViewFilterByServer[srv.serverKey] ??
                      _McpToolViewFilter.all;
                  final recommendedCount = srv.recommendedTools.length;
                  final enabledCount = srv.enabledToolsCount;
                  final disabledCount =
                      srv.availableTools.length - enabledCount;
                  final usingPreset = srv.isUsingRecommendedPreset;

                  final visibleTools = srv.availableTools
                      .where((t) {
                        if (filterText.isNotEmpty &&
                            !t.toLowerCase().contains(filterText)) {
                          return false;
                        }
                        return switch (viewFilter) {
                          _McpToolViewFilter.all => true,
                          _McpToolViewFilter.enabled => srv.isToolEnabled(t),
                          _McpToolViewFilter.disabled => !srv.isToolEnabled(t),
                          _McpToolViewFilter.recommended =>
                            srv.isToolRecommended(t),
                        };
                      })
                      .toList(growable: false);

                  final filterCtrl = _filterCtrlFor(srv.serverKey);

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        alignment: WrapAlignment.spaceBetween,
                        children: [
                          Text(
                            'Herramientas de ${srv.shortLabel} '
                            '($enabledCount/${srv.availableTools.length} activas)',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurface,
                            ),
                          ),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (recommendedCount > 0 &&
                                  widget.onApplyRecommendedMcpTools != null)
                                Tooltip(
                                  message:
                                      'Deja activas solo las $recommendedCount herramientas primordiales de solo lectura y deshabilita el resto para ahorrar contexto y tokens.',
                                  child: FilledButton.tonalIcon(
                                    key: ValueKey(
                                      'mcp_tools_recommended_${srv.serverKey}',
                                    ),
                                    onPressed: controlsEnabled
                                        ? () => widget
                                              .onApplyRecommendedMcpTools!(srv)
                                        : null,
                                    icon: Icon(
                                      usingPreset
                                          ? Icons.check_circle_rounded
                                          : Icons.auto_awesome_rounded,
                                      size: 13.5,
                                    ),
                                    label: Text(
                                      usingPreset
                                          ? 'Recomendadas ($recommendedCount)'
                                          : 'Solo recomendadas ($recommendedCount)',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    style: FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 9,
                                        vertical: 4,
                                      ),
                                      backgroundColor: usingPreset
                                          ? cs.primary.withValues(
                                              alpha: isDark ? 0.3 : 0.16,
                                            )
                                          : null,
                                      foregroundColor: usingPreset
                                          ? cs.primary
                                          : null,
                                    ),
                                  ),
                                ),
                              OutlinedButton(
                                key: ValueKey('mcp_tools_all_${srv.serverKey}'),
                                onPressed: controlsEnabled
                                    ? () => widget.onToggleAllMcpTools(
                                        srv.serverKey,
                                        srv.availableTools,
                                        true,
                                      )
                                    : null,
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  minimumSize: Size.zero,
                                  side: BorderSide(
                                    color: cs.outlineVariant.withValues(
                                      alpha: 0.65,
                                    ),
                                  ),
                                ),
                                child: const Text(
                                  'Todas',
                                  style: TextStyle(fontSize: 11),
                                ),
                              ),
                              OutlinedButton(
                                key: ValueKey(
                                  'mcp_tools_none_${srv.serverKey}',
                                ),
                                onPressed: controlsEnabled
                                    ? () => widget.onToggleAllMcpTools(
                                        srv.serverKey,
                                        srv.availableTools,
                                        false,
                                      )
                                    : null,
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  minimumSize: Size.zero,
                                  side: BorderSide(
                                    color: cs.outlineVariant.withValues(
                                      alpha: 0.65,
                                    ),
                                  ),
                                ),
                                child: const Text(
                                  'Ninguna',
                                  style: TextStyle(fontSize: 11),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _buildViewFilterPill(
                            cs: cs,
                            isDark: isDark,
                            key: ValueKey('mcp_filter_all_${srv.serverKey}'),
                            label: 'Todas (${srv.availableTools.length})',
                            selected: viewFilter == _McpToolViewFilter.all,
                            onTap: () => setState(
                              () => _toolViewFilterByServer[srv.serverKey] =
                                  _McpToolViewFilter.all,
                            ),
                          ),
                          _buildViewFilterPill(
                            cs: cs,
                            isDark: isDark,
                            key: ValueKey(
                              'mcp_filter_enabled_${srv.serverKey}',
                            ),
                            label: 'Activas ($enabledCount)',
                            selected: viewFilter == _McpToolViewFilter.enabled,
                            accentColor: const Color(0xFF16A34A),
                            onTap: () => setState(
                              () => _toolViewFilterByServer[srv.serverKey] =
                                  _McpToolViewFilter.enabled,
                            ),
                          ),
                          _buildViewFilterPill(
                            cs: cs,
                            isDark: isDark,
                            key: ValueKey(
                              'mcp_filter_disabled_${srv.serverKey}',
                            ),
                            label: 'Inactivas ($disabledCount)',
                            selected: viewFilter == _McpToolViewFilter.disabled,
                            accentColor: const Color(0xFFD97706),
                            onTap: () => setState(
                              () => _toolViewFilterByServer[srv.serverKey] =
                                  _McpToolViewFilter.disabled,
                            ),
                          ),
                          if (recommendedCount > 0)
                            _buildViewFilterPill(
                              cs: cs,
                              isDark: isDark,
                              key: ValueKey(
                                'mcp_filter_recommended_${srv.serverKey}',
                              ),
                              label: 'Recomendadas ($recommendedCount)',
                              icon: Icons.star_rounded,
                              selected:
                                  viewFilter == _McpToolViewFilter.recommended,
                              accentColor: cs.primary,
                              onTap: () => setState(
                                () => _toolViewFilterByServer[srv.serverKey] =
                                    _McpToolViewFilter.recommended,
                              ),
                            ),
                        ],
                      ),
                      if (srv.availableTools.length > 8) ...[
                        const SizedBox(height: 8),
                        TextField(
                          key: ValueKey('mcp_tools_filter_${srv.serverKey}'),
                          controller: filterCtrl,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText:
                                'Buscar entre ${srv.availableTools.length} herramientas…',
                            hintStyle: const TextStyle(fontSize: 11.5),
                            prefixIcon: const Icon(
                              Icons.search_rounded,
                              size: 15,
                            ),
                            prefixIconConstraints: const BoxConstraints(
                              minWidth: 30,
                              minHeight: 28,
                            ),
                            suffixIcon: filterText.isNotEmpty
                                ? IconButton(
                                    key: ValueKey(
                                      'mcp_tools_filter_clear_${srv.serverKey}',
                                    ),
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 14,
                                    ),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    onPressed: () {
                                      filterCtrl.clear();
                                      setState(() {
                                        _toolFilterByServer.remove(
                                          srv.serverKey,
                                        );
                                      });
                                    },
                                  )
                                : null,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 7,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          style: const TextStyle(fontSize: 11.5),
                          onChanged: (value) {
                            setState(() {
                              _toolFilterByServer[srv.serverKey] = value;
                            });
                          },
                        ),
                      ],
                      if (filterText.isNotEmpty ||
                          viewFilter != _McpToolViewFilter.all) ...[
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Text(
                              'Mostrando ${visibleTools.length} de ${srv.availableTools.length} herramientas',
                              style: TextStyle(
                                fontSize: 10.6,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            const Spacer(),
                            InkWell(
                              onTap: () {
                                filterCtrl.clear();
                                setState(() {
                                  _toolFilterByServer.remove(srv.serverKey);
                                  _toolViewFilterByServer[srv.serverKey] =
                                      _McpToolViewFilter.all;
                                });
                              },
                              borderRadius: BorderRadius.circular(5),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                child: Text(
                                  'Limpiar filtros',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: cs.primary,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 8),
                      if (visibleTools.isEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHighest.withValues(
                              alpha: isDark ? 0.25 : 0.45,
                            ),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            filterText.isNotEmpty
                                ? 'No hay herramientas que coincidan con "$filterText".'
                                : 'No hay herramientas en esta vista.',
                            style: TextStyle(
                              fontSize: 11.2,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        )
                      else
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: isDark
                                ? cs.surfaceContainerLowest.withValues(
                                    alpha: 0.45,
                                  )
                                : cs.surfaceContainerLow.withValues(alpha: 0.7),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: cs.outlineVariant.withValues(alpha: 0.35),
                            ),
                          ),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 240),
                            child: Scrollbar(
                              controller: _toolScrollCtrlFor(srv.serverKey),
                              thumbVisibility: visibleTools.length > 12,
                              child: SingleChildScrollView(
                                controller: _toolScrollCtrlFor(srv.serverKey),
                                padding: const EdgeInsets.only(right: 6),
                                child: Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final tool in visibleTools)
                                      _buildToolChip(
                                        cs: cs,
                                        isDark: isDark,
                                        srv: srv,
                                        tool: tool,
                                        controlsEnabled: controlsEnabled,
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (srv.hasDisabledTools) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(
                              alpha: isDark ? 0.12 : 0.06,
                            ),
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(
                              color: cs.primary.withValues(
                                alpha: isDark ? 0.28 : 0.18,
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.bolt_rounded,
                                size: 13.5,
                                color: cs.primary,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Si Copilot necesita una herramienta inactiva durante un análisis, el chat te ofrecerá activarla temporalmente con un clic.',
                                  style: TextStyle(
                                    fontSize: 10.6,
                                    color: cs.onSurfaceVariant,
                                    height: 1.3,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildViewFilterPill({
    required ColorScheme cs,
    required bool isDark,
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    IconData? icon,
    Color? accentColor,
  }) {
    final color = accentColor ?? cs.primary;
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
        decoration: BoxDecoration(
          color: selected
              ? color.withValues(alpha: isDark ? 0.26 : 0.14)
              : cs.surfaceContainerHighest.withValues(
                  alpha: isDark ? 0.35 : 0.55,
                ),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected
                ? color.withValues(alpha: isDark ? 0.65 : 0.5)
                : cs.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(
                icon,
                size: 11.5,
                color: selected ? color : cs.onSurfaceVariant,
              ),
              const SizedBox(width: 3),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? color : cs.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildToolChip({
    required ColorScheme cs,
    required bool isDark,
    required McpServerStatus srv,
    required String tool,
    required bool controlsEnabled,
  }) {
    final isEnabled = srv.isToolEnabled(tool);
    final isRec = srv.isToolRecommended(tool);

    return FilterChip(
      key: ValueKey('mcp_tool_${srv.serverKey}_$tool'),
      avatar: isRec
          ? Icon(
              Icons.star_rounded,
              size: 13,
              color: isEnabled
                  ? cs.primary
                  : cs.onSurfaceVariant.withValues(alpha: 0.6),
            )
          : null,
      label: Text(
        tool,
        style: TextStyle(
          fontSize: 11,
          fontFamily: 'Consolas',
          fontWeight: isEnabled ? FontWeight.w600 : FontWeight.w400,
          color: isEnabled
              ? cs.onSurface
              : cs.onSurfaceVariant.withValues(alpha: 0.72),
        ),
      ),
      selected: isEnabled,
      showCheckmark: !isRec,
      selectedColor: cs.primary.withValues(alpha: isDark ? 0.24 : 0.13),
      backgroundColor: isDark
          ? cs.surfaceContainerHighest.withValues(alpha: 0.28)
          : cs.surface,
      side: BorderSide(
        color: isEnabled
            ? cs.primary.withValues(alpha: isDark ? 0.55 : 0.4)
            : cs.outlineVariant.withValues(alpha: 0.45),
      ),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onSelected: controlsEnabled
          ? (selected) => widget.onToggleMcpTool(srv.serverKey, tool, selected)
          : null,
    );
  }

  Widget _buildMissingMcpBanner(
    ColorScheme cs,
    bool isDark,
    List<McpServerStatus> missing,
  ) {
    final names = missing.map((m) => m.displayName).join(', ');
    return Container(
      key: const ValueKey('copilot_mcp_missing_banner'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.errorContainer.withValues(alpha: isDark ? 0.28 : 0.45),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.error.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.warning_amber_rounded, size: 17, color: cs.error),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  'Faltan ${missing.length} servidor(es) MCP requeridos: $names',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            'Para operar sin interrupciones necesitas instalarlos en tu configuración MCP. Puedes pedirle a la misma IA una guía paso a paso personalizada para Windows.',
            style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.icon(
                key: const ValueKey('copilot_mcp_ai_guide_btn'),
                onPressed: widget.generatingGuide
                    ? null
                    : widget.onGenerateAiInstallGuide,
                icon: widget.generatingGuide
                    ? SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: cs.onPrimary,
                        ),
                      )
                    : const Icon(Icons.auto_awesome_rounded, size: 15),
                label: Text(
                  widget.generatingGuide
                      ? 'Generando guía con IA…'
                      : 'Generar guía de instalación con IA',
                  style: const TextStyle(fontSize: 12),
                ),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
              OutlinedButton.icon(
                key: const ValueKey('copilot_mcp_quick_guide_btn'),
                onPressed: widget.onShowQuickInstallGuide,
                icon: const Icon(Icons.menu_book_rounded, size: 14),
                label: const Text(
                  'Ver guía rápida',
                  style: TextStyle(fontSize: 12),
                ),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildInstallGuidePanel(ColorScheme cs, bool isDark) {
    return Container(
      key: const ValueKey('copilot_mcp_install_guide_panel'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerHighest.withValues(alpha: 0.3)
            : cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.primary.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome_rounded, size: 15, color: cs.primary),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Guía de instalación de servidores MCP',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
              if (widget.installGuideMarkdown != null)
                IconButton(
                  tooltip: 'Copiar guía en Markdown',
                  icon: const Icon(Icons.copy_rounded, size: 15),
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    Clipboard.setData(
                      ClipboardData(text: widget.installGuideMarkdown!),
                    );
                    AppToast.success('Guía copiada al portapapeles.');
                  },
                ),
              IconButton(
                tooltip: 'Ocultar guía',
                icon: const Icon(Icons.close_rounded, size: 15),
                visualDensity: VisualDensity.compact,
                onPressed: widget.onDismissInstallGuide,
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (widget.generatingGuide)
            Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: cs.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'Consultando a GitHub Copilot para generar la guía…',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                ),
              ],
            )
          else if (widget.installGuideError != null)
            Text(
              widget.installGuideError!,
              style: TextStyle(fontSize: 11.5, color: cs.error),
            )
          else if (widget.installGuideMarkdown != null)
            DevOpsMarkdownView(data: widget.installGuideMarkdown!),
        ],
      ),
    );
  }
}

class _AssetCountBadge extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final bool isDark;

  const _AssetCountBadge({
    required this.icon,
    required this.label,
    required this.color,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.18 : 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
