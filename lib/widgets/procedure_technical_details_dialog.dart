import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/procedimiento.dart';
import '../models/uso_procedimiento.dart';
import '../models/variable_dinamica.dart';
import '../providers/procedimientos_provider.dart';
import '../services/sirweb_service.dart';
import '../utils/procedure_technical_analyzer.dart';
import 'app_toast.dart';
import 'code_editor_panel.dart' show showUsosProcedimientoWindow;
import 'config_badge.dart';
import 'constellation_background.dart';
import 'dynamic_backup_dialog.dart';
import 'floating_window.dart' show showFloatingDialog;
import 'plsql_symbols.dart';
import 'procedure_env_status_dialog.dart';
import 'usuario_dialog.dart';

typedef FetchUsosProcedimientoFn =
    Future<UsosProcedimiento> Function(
      String cdProcedimiento, {
      String? ambiente,
    });

/// Abre el modal de detalles técnicos de [procedimiento].
Future<void> showProcedureTechnicalDetailsDialog(
  BuildContext context, {
  required Procedimiento procedimiento,
  required String ambiente,
  bool hasUnsavedChanges = false,
  VoidCallback? onOpenInEditor,
  EnvStatusChangedCallback? onStatusChanged,
  FetchUsosProcedimientoFn? fetchUsos,
  List<VariableDinamica>? knownVariables,
}) {
  return showFloatingDialog<void>(
    context,
    (ctx, close) => ProcedureTechnicalDetailsDialog(
      procedimiento: procedimiento,
      ambiente: ambiente,
      hasUnsavedChanges: hasUnsavedChanges,
      onOpenInEditor: onOpenInEditor == null
          ? null
          : () {
              close();
              onOpenInEditor();
            },
      onStatusChanged: onStatusChanged,
      onClose: () => close(),
      fetchUsos: fetchUsos,
      knownVariables: knownVariables,
    ),
  );
}

class ProcedureTechnicalDetailsDialog extends StatefulWidget {
  final Procedimiento procedimiento;
  final String ambiente;
  final bool hasUnsavedChanges;
  final VoidCallback? onOpenInEditor;
  final EnvStatusChangedCallback? onStatusChanged;
  final VoidCallback onClose;
  final FetchUsosProcedimientoFn? fetchUsos;
  final List<VariableDinamica>? knownVariables;

  const ProcedureTechnicalDetailsDialog({
    super.key,
    required this.procedimiento,
    required this.ambiente,
    this.hasUnsavedChanges = false,
    this.onOpenInEditor,
    this.onStatusChanged,
    required this.onClose,
    this.fetchUsos,
    this.knownVariables,
  });

  @override
  State<ProcedureTechnicalDetailsDialog> createState() =>
      _ProcedureTechnicalDetailsDialogState();
}

enum _UsosLoadState { loading, loaded, error }

class _ProcedureTechnicalDetailsDialogState
    extends State<ProcedureTechnicalDetailsDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  late final ProcedureTechnicalSummary _summary;
  late final String _configDesc;

  _UsosLoadState _usosState = _UsosLoadState.loading;
  UsosProcedimiento? _usos;
  String? _usosError;

  FetchUsosProcedimientoFn get _fetchUsos =>
      widget.fetchUsos ??
      (cd, {String? ambiente}) =>
          SirwebService().usosProcedimiento(cd, ambiente: ambiente);

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    final vars =
        widget.knownVariables ?? procedimientosProvider.variablesDinamicas;
    _summary = analyzeProcedureTechnicalDetails(
      widget.procedimiento,
      knownVariables: vars,
    );
    _configDesc = procedimientosProvider.descriptionForConfig(
      widget.procedimiento.inConfiguracion,
    );
    unawaited(_loadUsos());
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadUsos() async {
    if (!mounted) return;
    setState(() {
      _usosState = _UsosLoadState.loading;
      _usosError = null;
    });
    try {
      final result = await _fetchUsos(
        widget.procedimiento.cdProcedimiento,
        ambiente: widget.ambiente,
      );
      if (!mounted) return;
      setState(() {
        _usos = result;
        _usosState = _UsosLoadState.loaded;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _usosError = e.toString().replaceFirst('Exception: ', '');
        _usosState = _UsosLoadState.error;
      });
    }
  }

  Future<void> _copySummary() async {
    final text = _summary.toClipboardSummary(
      procedimiento: widget.procedimiento,
      ambiente: widget.ambiente,
      configDescription: _configDesc,
      hasUnsavedChanges: widget.hasUnsavedChanges,
    );
    await Clipboard.setData(ClipboardData(text: text));
    AppToast.success('Resumen técnico copiado al portapapeles');
  }

  Future<void> _openEnvStatus() async {
    await showProcedureEnvStatusDialog(
      context,
      cdProcedimiento: widget.procedimiento.cdProcedimiento,
      initialAmbiente: widget.ambiente,
      onStatusChanged: widget.onStatusChanged,
    );
  }

  Future<void> _openBackup() async {
    if (procedimientosProvider.cdUsuario.trim().isEmpty) {
      await showUsuarioDialog(context);
      if (!mounted || procedimientosProvider.cdUsuario.trim().isEmpty) return;
    }
    await showDynamicBackupDialog(
      context,
      procedimiento: widget.procedimiento,
      ambiente: widget.ambiente,
      cdUsuario: procedimientosProvider.cdUsuario,
    );
  }

  void _openUsosWindow() {
    showUsosProcedimientoWindow(
      context,
      widget.procedimiento.cdProcedimiento,
      widget.ambiente,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final proc = widget.procedimiento;
    final size = MediaQuery.sizeOf(context);
    final dialogW = (size.width - 48).clamp(480.0, 700.0);
    final dialogH = (size.height - 64).clamp(440.0, 620.0);

    final usosCountLabel = switch (_usosState) {
      _UsosLoadState.loading => '…',
      _UsosLoadState.error => '!',
      _UsosLoadState.loaded => '${_usos?.usos.length ?? 0}',
    };

    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: dialogW,
          height: dialogH,
          decoration: BoxDecoration(
            color: isDark ? cs.surfaceContainerHigh : cs.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
              width: 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.14),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(cs, isDark, proc),
              _buildTabBar(cs, isDark, usosCountLabel),
              Expanded(
                child: TabBarView(
                  controller: _tabCtrl,
                  children: [
                    _buildResumenTab(cs, isDark, proc),
                    _buildAnalisisTab(cs, isDark),
                    _buildUsosTab(cs, isDark),
                  ],
                ),
              ),
              Divider(
                height: 1,
                color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.5),
              ),
              _buildFooter(cs, isDark),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(ColorScheme cs, bool isDark, Procedimiento proc) {
    final activeColor = proc.activo
        ? const Color(0xFF4ADE80)
        : const Color(0xFFF87171);

    return ConstellationHeader(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 12, 12, 14),
      onDark: true,
      borderRadius: const BorderRadius.only(
        topLeft: Radius.circular(16),
        topRight: Radius.circular(16),
      ),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            cs.primary,
            Color.lerp(
                  cs.primary,
                  isDark ? Colors.black : const Color(0xFF003D73),
                  0.38,
                ) ??
                cs.primary,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.18),
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.35),
                width: 1.5,
              ),
            ),
            child: const Icon(
              Icons.tune_rounded,
              size: 22,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Detalles técnicos de regla',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.82),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0.2,
                  ),
                ),
                const SizedBox(height: 2),
                SelectableText(
                  proc.cdProcedimiento,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    fontFamily: 'Consolas',
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _HeaderChip(
                      icon: Icons.dns_outlined,
                      label: widget.ambiente,
                    ),
                    _HeaderChip(label: 'v${proc.version}'),
                    _HeaderChip(
                      label: proc.activo ? 'Activo' : 'Inactivo',
                      dotColor: activeColor,
                    ),
                    ConfigBadge(config: proc.inConfiguracion, small: true),
                    if (widget.hasUnsavedChanges)
                      const _HeaderChip(
                        icon: Icons.edit_note_rounded,
                        label: 'Borrador sin guardar',
                        dotColor: Color(0xFFFBBF24),
                      ),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close_rounded, size: 18),
            color: Colors.white70,
            tooltip: 'Cerrar',
            splashRadius: 18,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: widget.onClose,
          ),
        ],
      ),
    );
  }

  Widget _buildTabBar(ColorScheme cs, bool isDark, String usosCountLabel) {
    final analysisTotal =
        _summary.referencedTables.length +
        _summary.dynamicVariables.length +
        _summary.qualifiedCalls.length;

    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
            : cs.surfaceContainerLowest,
        border: Border(
          bottom: BorderSide(
            color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.5),
          ),
        ),
      ),
      child: TabBar(
        controller: _tabCtrl,
        labelColor: cs.primary,
        unselectedLabelColor: cs.onSurfaceVariant,
        indicatorColor: cs.primary,
        indicatorWeight: 2.5,
        labelStyle: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
        tabs: [
          const Tab(
            height: 38,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.info_outline_rounded, size: 15),
                SizedBox(width: 6),
                Text('Resumen'),
              ],
            ),
          ),
          Tab(
            height: 38,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.analytics_outlined, size: 15),
                const SizedBox(width: 6),
                Text('Análisis ($analysisTotal)'),
              ],
            ),
          ),
          Tab(
            height: 38,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.travel_explore_rounded, size: 15),
                const SizedBox(width: 6),
                Text('Usos en BD ($usosCountLabel)'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResumenTab(ColorScheme cs, bool isDark, Procedimiento proc) {
    final ultimoUsuario = (proc.cdUsuario?.trim().isNotEmpty ?? false)
        ? proc.cdUsuario!.trim()
        : '-';
    final fechaModif = (proc.feModificacion?.trim().isNotEmpty ?? false)
        ? proc.feModificacion!.trim()
        : '-';

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSectionTitle('METADATOS GENERALES', Icons.badge_outlined, cs),
          Container(
            decoration: BoxDecoration(
              color: isDark
                  ? cs.surfaceContainerHighest.withValues(alpha: 0.3)
                  : cs.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
              ),
            ),
            child: Column(
              children: [
                _MetadataRow(
                  label: 'Código',
                  value: proc.cdProcedimiento,
                  monospace: true,
                  copyable: true,
                ),
                _MetadataRow(label: 'Ambiente', value: widget.ambiente),
                _MetadataRow(
                  label: 'Configuración',
                  value: '${proc.inConfiguracion} — $_configDesc',
                ),
                _MetadataRow(label: 'Lenguaje', value: _summary.languageLabel),
                _MetadataRow(label: 'Versión', value: 'v${proc.version}'),
                _MetadataRow(
                  label: 'Estado',
                  value: proc.activo ? 'Activo (1)' : 'Inactivo (0)',
                ),
                _MetadataRow(
                  label: 'Último usuario',
                  value: ultimoUsuario,
                  monospace: true,
                ),
                _MetadataRow(
                  label: 'Última modificación',
                  value: fechaModif,
                  monospace: true,
                ),
                const _MetadataRow(
                  label: 'Tabla Oracle',
                  value: 'SIR.PROCEDIMIENTODINAMICO',
                  monospace: true,
                  isLast: true,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _buildSectionTitle('MÉTRICAS DEL CÓDIGO', Icons.speed_rounded, cs),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _MetricCard(
                label: 'Líneas totales',
                value: '${_summary.totalLines}',
                subtitle:
                    '${_summary.effectiveLines} ef. · ${_summary.commentLines} com. · ${_summary.blankLines} vac.',
                icon: Icons.format_list_numbered_rounded,
              ),
              _MetricCard(
                label: 'Caracteres',
                value: '${_summary.charCount}',
                subtitle: '${_summary.formattedSize} (${_summary.utf8Bytes} B)',
                icon: Icons.text_fields_rounded,
              ),
              _MetricCard(
                label: 'Huella (FNV-1a)',
                value: _summary.fingerprint,
                subtitle: 'Hash determinista UTF-8',
                icon: Icons.fingerprint_rounded,
                monospaceValue: true,
                copyValue: _summary.fingerprint,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAnalisisTab(ColorScheme cs, bool isDark) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildAnalysisSection(
            cs: cs,
            isDark: isDark,
            title:
                'TABLAS SQL REFERENCIADAS (${_summary.referencedTables.length})',
            icon: Icons.table_chart_outlined,
            emptyText: 'No se detectaron tablas SQL en el fuente.',
            copyAllText: _summary.referencedTables.isEmpty
                ? null
                : _summary.referencedTables.join('\n'),
            child: _summary.referencedTables.isEmpty
                ? null
                : Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: _summary.referencedTables
                        .map(
                          (t) => _CodeTagChip(
                            text: t,
                            color: cs.primary,
                            onTap: () {
                              Clipboard.setData(ClipboardData(text: t));
                              AppToast.info('Tabla $t copiada');
                            },
                          ),
                        )
                        .toList(),
                  ),
          ),
          const SizedBox(height: 14),
          _buildAnalysisSection(
            cs: cs,
            isDark: isDark,
            title: 'VARIABLES DINÁMICAS (${_summary.dynamicVariables.length})',
            icon: Icons.data_object_rounded,
            emptyText:
                'No se detectaron variables dinámicas conocidas en el código.',
            copyAllText: _summary.dynamicVariables.isEmpty
                ? null
                : _summary.dynamicVariables.map((v) => v.name).join('\n'),
            child: _summary.dynamicVariables.isEmpty
                ? null
                : Column(
                    children: _summary.dynamicVariables.map((v) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          children: [
                            _CodeTagChip(
                              text: v.name,
                              color: Colors.teal.shade600,
                              onTap: () {
                                Clipboard.setData(ClipboardData(text: v.name));
                                AppToast.info('Variable ${v.name} copiada');
                              },
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                v.description ?? 'Variable dinámica',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'x${v.occurrences}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                fontFamily: 'Consolas',
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                  ),
          ),
          const SizedBox(height: 14),
          _buildAnalysisSection(
            cs: cs,
            isDark: isDark,
            title:
                'LLAMADAS A PAQUETES / RUTINAS (${_summary.qualifiedCalls.length})',
            icon: Icons.call_made_rounded,
            emptyText:
                'No se detectaron llamadas calificadas (PAQUETE.RUTINA).',
            copyAllText: _summary.qualifiedCalls.isEmpty
                ? null
                : _summary.qualifiedCalls.join('\n'),
            child: _summary.qualifiedCalls.isEmpty
                ? null
                : Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: _summary.qualifiedCalls
                        .map(
                          (c) => _CodeTagChip(
                            text: c,
                            color: Colors.deepPurple.shade400,
                            onTap: () {
                              Clipboard.setData(ClipboardData(text: c));
                              AppToast.info('Llamada $c copiada');
                            },
                          ),
                        )
                        .toList(),
                  ),
          ),
          const SizedBox(height: 14),
          _buildAnalysisSection(
            cs: cs,
            isDark: isDark,
            title:
                'SÍMBOLOS LOCALES DECLARADOS (${_summary.localSymbols.length})',
            icon: Icons.code_rounded,
            emptyText: 'No se detectaron declaraciones locales en el fuente.',
            child: _summary.localSymbols.isEmpty
                ? null
                : Column(
                    children: _summary.localSymbols.take(40).map((
                      PlSqlSymbol s,
                    ) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2.5),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: Text(
                                s.name,
                                style: TextStyle(
                                  fontFamily: 'Consolas',
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 3,
                              child: Text(
                                s.detail,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: cs.onSurfaceVariant,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (s.line > 0)
                              Text(
                                'L${s.line}',
                                style: TextStyle(
                                  fontFamily: 'Consolas',
                                  fontSize: 10.5,
                                  color: cs.onSurfaceVariant.withValues(
                                    alpha: 0.75,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    }).toList(),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildUsosTab(ColorScheme cs, bool isDark) {
    if (_usosState == _UsosLoadState.loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 26,
              height: 26,
              child: CircularProgressIndicator(strokeWidth: 2.4),
            ),
            const SizedBox(height: 12),
            Text(
              'Buscando usos en ${widget.ambiente}…',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    if (_usosState == _UsosLoadState.error) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded, size: 32, color: cs.error),
              const SizedBox(height: 8),
              Text(
                'No se pudieron consultar los usos en BD',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                ),
              ),
              if (_usosError != null && _usosError!.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  _usosError!,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => unawaited(_loadUsos()),
                icon: const Icon(Icons.refresh_rounded, size: 15),
                label: const Text('Reintentar'),
              ),
            ],
          ),
        ),
      );
    }

    final usos = _usos?.usos ?? const <UsoProcedimiento>[];
    final otras = _usos?.sqlOtrasTablas ?? const <SqlOtraTabla>[];

    if (usos.isEmpty && otras.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.search_off_rounded,
                size: 34,
                color: cs.onSurfaceVariant.withValues(alpha: 0.6),
              ),
              const SizedBox(height: 8),
              Text(
                'No se encontraron referencias en las tablas principales de ${widget.ambiente}.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${usos.length} coincidencia(s) en tablas principales'
                  '${otras.isNotEmpty ? ' · ${otras.length} otras tablas' : ''}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _openUsosWindow,
                icon: const Icon(Icons.open_in_new_rounded, size: 14),
                label: const Text(
                  'Ventana completa',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
            itemCount: usos.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (_, index) {
              final uso = usos[index];
              return Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isDark
                      ? cs.surfaceContainerHighest.withValues(alpha: 0.3)
                      : cs.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(
                      alpha: isDark ? 0.35 : 0.6,
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.table_rows_outlined,
                          size: 14,
                          color: cs.primary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '${uso.tabla}.${uso.columna}',
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                        if (uso.sql != null && uso.sql!.trim().isNotEmpty)
                          Tooltip(
                            message: 'Copiar SELECT',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(4),
                              onTap: () {
                                Clipboard.setData(
                                  ClipboardData(text: uso.sql!.trim()),
                                );
                                AppToast.info('SELECT copiado al portapapeles');
                              },
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(
                                  Icons.content_copy_rounded,
                                  size: 14,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (uso.entidades.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: uso.entidades
                            .map(
                              (e) => Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: cs.primary.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  e.label,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: cs.onSurface,
                                  ),
                                ),
                              ),
                            )
                            .toList(),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildFooter(ColorScheme cs, bool isDark) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: () => unawaited(_copySummary()),
                icon: const Icon(Icons.content_copy_rounded, size: 15),
                label: const Text(
                  'Copiar resumen',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () => unawaited(_openEnvStatus()),
                icon: const Icon(Icons.dns_outlined, size: 15),
                label: const Text('Ambientes', style: TextStyle(fontSize: 12)),
              ),
              OutlinedButton.icon(
                onPressed: () => unawaited(_openBackup()),
                icon: const Icon(Icons.backup_outlined, size: 15),
                label: const Text(
                  'Backup .sql',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.onOpenInEditor != null) ...[
                FilledButton.icon(
                  onPressed: widget.onOpenInEditor,
                  icon: const Icon(Icons.edit_rounded, size: 15),
                  label: const Text(
                    'Abrir en editor',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              OutlinedButton(
                onPressed: widget.onClose,
                child: const Text('Cerrar', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(String title, IconData icon, ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Icon(icon, size: 15, color: cs.primary),
          const SizedBox(width: 6),
          Text(
            title,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAnalysisSection({
    required ColorScheme cs,
    required bool isDark,
    required String title,
    required IconData icon,
    required String emptyText,
    String? copyAllText,
    Widget? child,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: _buildSectionTitle(title, icon, cs)),
            if (copyAllText != null)
              Tooltip(
                message: 'Copiar lista',
                child: InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: copyAllText));
                    AppToast.info('Lista copiada al portapapeles');
                  },
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                    child: Icon(
                      Icons.content_copy_rounded,
                      size: 13.5,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
          ],
        ),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isDark
                ? cs.surfaceContainerHighest.withValues(alpha: 0.3)
                : cs.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
            ),
          ),
          child:
              child ??
              Text(
                emptyText,
                style: TextStyle(
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.75),
                ),
              ),
        ),
      ],
    );
  }
}

class _HeaderChip extends StatelessWidget {
  final String label;
  final IconData? icon;
  final Color? dotColor;

  const _HeaderChip({required this.label, this.icon, this.dotColor});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.28),
          width: 0.8,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dotColor != null) ...[
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: dotColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
          ],
          if (icon != null) ...[
            Icon(icon, size: 12, color: Colors.white),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetadataRow extends StatelessWidget {
  final String label;
  final String value;
  final bool monospace;
  final bool copyable;
  final bool isLast;

  const _MetadataRow({
    required this.label,
    required this.value,
    this.monospace = false,
    this.copyable = false,
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: isLast
          ? null
          : BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: cs.outlineVariant.withValues(
                    alpha: isDark ? 0.25 : 0.45,
                  ),
                ),
              ),
            ),
      child: Row(
        children: [
          SizedBox(
            width: 155,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontFamily: monospace ? 'Consolas' : null,
                fontWeight: monospace ? FontWeight.w600 : FontWeight.w500,
                color: cs.onSurface,
              ),
            ),
          ),
          if (copyable)
            Tooltip(
              message: 'Copiar',
              child: InkWell(
                borderRadius: BorderRadius.circular(4),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: value));
                  AppToast.info('$label copiado');
                },
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    Icons.content_copy_rounded,
                    size: 13.5,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  final String label;
  final String value;
  final String subtitle;
  final IconData icon;
  final bool monospaceValue;
  final String? copyValue;

  const _MetricCard({
    required this.label,
    required this.value,
    required this.subtitle,
    required this.icon,
    this.monospaceValue = false,
    this.copyValue,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: 200,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerHighest.withValues(alpha: 0.3)
            : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: cs.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (copyValue != null)
                Tooltip(
                  message: 'Copiar huella',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(4),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: copyValue!));
                      AppToast.info('Huella copiada al portapapeles');
                    },
                    child: Icon(
                      Icons.content_copy_rounded,
                      size: 13,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          SelectableText(
            value,
            style: TextStyle(
              fontSize: monospaceValue ? 13 : 17,
              fontWeight: FontWeight.w700,
              fontFamily: monospaceValue ? 'Consolas' : null,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 11,
              color: cs.onSurfaceVariant.withValues(alpha: 0.85),
            ),
          ),
        ],
      ),
    );
  }
}

class _CodeTagChip extends StatelessWidget {
  final String text;
  final Color color;
  final VoidCallback onTap;

  const _CodeTagChip({
    required this.text,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: color.withValues(alpha: 0.35), width: 0.8),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ),
    );
  }
}
