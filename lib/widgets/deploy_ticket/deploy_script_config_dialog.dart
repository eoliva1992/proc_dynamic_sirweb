import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/deploy_script_config.dart';
import '../../services/deploy_script_config_service.dart';
import '../app_toast.dart';
import '../constellation_background.dart';
import '../floating_window.dart' show showFloatingDialog;

/// Diálogo modal para configurar los comandos de comportamiento SQL*Plus/SQLcl
/// y el Header / Footer personalizados por cada tipo de script generado en un pase.
class DeployScriptConfigDialog extends StatefulWidget {
  final void Function([bool? saved])? onClose;
  final DeployScriptArtifactType initialType;

  const DeployScriptConfigDialog({
    super.key,
    this.onClose,
    this.initialType = DeployScriptArtifactType.sql,
  });

  static Future<bool?> show(
    BuildContext context, {
    DeployScriptArtifactType initialType = DeployScriptArtifactType.sql,
  }) {
    return showFloatingDialog<bool>(
      context,
      (ctx, close) =>
          DeployScriptConfigDialog(onClose: close, initialType: initialType),
    );
  }

  @override
  State<DeployScriptConfigDialog> createState() =>
      _DeployScriptConfigDialogState();
}

class _DeployScriptConfigDialogState extends State<DeployScriptConfigDialog>
    with SingleTickerProviderStateMixin {
  final _service = DeployScriptConfigService.instance;

  late final AnimationController _entryController;
  late final Animation<double> _scaleAnim;
  late final Animation<double> _fadeAnim;

  late DeployScriptConfig _draft;
  late DeployScriptArtifactType _selectedType;
  bool _loading = true;
  bool _saving = false;

  late TextEditingController _headerCtrl;
  late TextEditingController _footerCtrl;
  final Map<String, TextEditingController> _customCharCtrls = {};

  @override
  void initState() {
    super.initState();
    _entryController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    );
    _scaleAnim = CurvedAnimation(
      parent: _entryController,
      curve: Curves.easeOutBack,
    );
    _fadeAnim = CurvedAnimation(
      parent: _entryController,
      curve: Curves.easeOut,
    );
    _entryController.forward();

    _selectedType = widget.initialType;
    _draft = _service.config;
    _headerCtrl = TextEditingController();
    _footerCtrl = TextEditingController();
    _load();
  }

  @override
  void dispose() {
    _entryController.dispose();
    _headerCtrl.dispose();
    _footerCtrl.dispose();
    for (final ctrl in _customCharCtrls.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final loaded = await _service.ensureLoaded();
    if (!mounted) return;
    setState(() {
      _draft = loaded;
      _loading = false;
      _syncControllersForSelectedType();
    });
  }

  void _syncControllersForSelectedType() {
    final cfg = _draft.configFor(_selectedType);
    _headerCtrl.text = cfg.customHeader;
    _footerCtrl.text = cfg.customFooter;

    for (final def in SqlScriptDirectivesCatalog.all) {
      if (def.controlKind == DirectiveControlKind.offOnCustomChar) {
        final setting = cfg.settingFor(def.id);
        final ctrl = _customCharCtrls.putIfAbsent(
          def.id,
          () => TextEditingController(),
        );
        ctrl.text = setting.customChar;
      }
    }
  }

  DeployScriptTypeConfig get _currentTypeConfig =>
      _draft.configFor(_selectedType);

  void _updateCurrentTypeConfig(DeployScriptTypeConfig next) {
    setState(() {
      _draft = _draft.copyWithType(_selectedType, next);
    });
  }

  void _selectType(DeployScriptArtifactType type) {
    if (type == _selectedType) return;
    setState(() {
      _selectedType = type;
      _syncControllersForSelectedType();
    });
  }

  void _close([bool? result]) {
    if (widget.onClose != null) {
      widget.onClose!(result);
    } else {
      Navigator.of(context).maybePop(result);
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    await _service.save(_draft);
    if (!mounted) return;
    setState(() => _saving = false);
    AppToast.success('Configuración de scripts guardada');
    _close(true);
  }

  Color _colorForType(DeployScriptArtifactType type) {
    switch (type) {
      case DeployScriptArtifactType.rn:
        return Colors.indigo.shade400;
      case DeployScriptArtifactType.proc:
        return Colors.red.shade400;
      case DeployScriptArtifactType.sql:
        return Colors.blue.shade400;
      case DeployScriptArtifactType.rsql:
        return Colors.teal.shade400;
      case DeployScriptArtifactType.obj:
        return Colors.deepPurple.shade400;
      case DeployScriptArtifactType.trg:
        return Colors.orange.shade400;
      case DeployScriptArtifactType.fun:
        return Colors.cyan.shade500;
      case DeployScriptArtifactType.pck:
        return Colors.amber.shade600;
      case DeployScriptArtifactType.blk:
        return Colors.pink.shade400;
      case DeployScriptArtifactType.audit:
        return Colors.blueGrey.shade400;
    }
  }

  int _configuredTypesCount() {
    var count = 0;
    for (final t in DeployScriptArtifactType.values) {
      if (_draft.configFor(t).hasAnyActiveRule) count++;
    }
    return count;
  }

  String _sampleFilenameForType(DeployScriptArtifactType type) {
    switch (type) {
      case DeployScriptArtifactType.rn:
        return 'block-usuario-ReglaNegocio-20261126-V1.sql';
      case DeployScriptArtifactType.proc:
        return 'SIR.PR_EJEMPLO.sql';
      case DeployScriptArtifactType.sql:
        return '02-usuario-ScriptSql-26112026-V1.sql';
      case DeployScriptArtifactType.rsql:
        return '03-usuario-Reverse26112026-20261126-V1.sql';
      case DeployScriptArtifactType.obj:
        return 'SIR.TP_EJEMPLO.sql';
      case DeployScriptArtifactType.trg:
        return 'SIR.TR_EJEMPLO.sql';
      case DeployScriptArtifactType.fun:
        return 'SIR.FN_EJEMPLO.sql';
      case DeployScriptArtifactType.pck:
        return 'PK_EJEMPLO.sql';
      case DeployScriptArtifactType.blk:
        return 'block-usuario-Bloque26112026-20261126-V1.sql';
      case DeployScriptArtifactType.audit:
        return 'pase_script_20261126120000.sql';
    }
  }

  Future<void> _openCopyToOthersDialog() async {
    final selectedTargets = <DeployScriptArtifactType>{
      for (final t in DeployScriptArtifactType.values)
        if (t != _selectedType) t,
    };

    final confirmed = await showFloatingDialog<bool>(context, (ctx, close) {
      return StatefulBuilder(
        builder: (context, setModalState) {
          final theme = Theme.of(context);
          final cs = theme.colorScheme;
          final isDark = theme.brightness == Brightness.dark;
          return TweenAnimationBuilder<double>(
            tween: Tween(begin: 0.92, end: 1.0),
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutBack,
            builder: (context, scale, child) =>
                Transform.scale(scale: scale, child: child),
            child: Dialog(
              backgroundColor: Colors.transparent,
              child: Container(
                width: 450,
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF1E1E22) : cs.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(
                      alpha: isDark ? 0.35 : 0.6,
                    ),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark ? 0.48 : 0.14,
                      ),
                      blurRadius: 28,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ConstellationHeader(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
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
                            )!,
                          ],
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.copy_all_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Copiar configuración de ${_selectedType.shortLabel}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: Colors.white70,
                            ),
                            onPressed: () => close(false),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'SELECCIONA LOS TIPOS DESTINO',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.6,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              setModalState(() {
                                if (selectedTargets.length ==
                                    DeployScriptArtifactType.values.length -
                                        1) {
                                  selectedTargets.clear();
                                } else {
                                  selectedTargets.addAll(
                                    DeployScriptArtifactType.values.where(
                                      (t) => t != _selectedType,
                                    ),
                                  );
                                }
                              });
                            },
                            child: Text(
                              selectedTargets.length ==
                                      DeployScriptArtifactType.values.length - 1
                                  ? 'Deseleccionar todos'
                                  : 'Seleccionar todos',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 290),
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        children: [
                          for (final t in DeployScriptArtifactType.values)
                            if (t != _selectedType)
                              CheckboxListTile(
                                dense: true,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                value: selectedTargets.contains(t),
                                secondary: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _colorForType(
                                      t,
                                    ).withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: Text(
                                    t.shortLabel,
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: _colorForType(t),
                                    ),
                                  ),
                                ),
                                title: Text(
                                  t.label.replaceAll(
                                    RegExp(r'\s*\([^)]*\)$'),
                                    '',
                                  ),
                                  style: const TextStyle(fontSize: 12.5),
                                ),
                                onChanged: (val) {
                                  setModalState(() {
                                    if (val == true) {
                                      selectedTargets.add(t);
                                    } else {
                                      selectedTargets.remove(t);
                                    }
                                  });
                                },
                              ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
                      child: Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () => close(false),
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 11,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              child: const Text('Cancelar'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: selectedTargets.isEmpty
                                  ? null
                                  : () => close(true),
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 11,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              icon: const Icon(Icons.check_rounded, size: 16),
                              label: Text(
                                'Aplicar (${selectedTargets.length})',
                              ),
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
        },
      );
    });

    if (confirmed == true && mounted) {
      setState(() {
        _draft = _draft.copyTypeSettingsTo(
          source: _selectedType,
          targets: selectedTargets,
        );
      });
      AppToast.info(
        'Configuración copiada a ${selectedTargets.length} tipo(s)',
      );
    }
  }

  String _sampleBodyForType(DeployScriptArtifactType type) {
    switch (type) {
      case DeployScriptArtifactType.rn:
        return '''DECLARE
  v_texto CLOB;
BEGIN
  v_texto := q'[RETURN 1;]';
  MERGE INTO SIR.PROCEDIMIENTODINAMICO T
  USING DUAL ON (T.CD_PROCEDIMIENTO = 'PR_EJEMPLO')
  WHEN MATCHED THEN UPDATE SET T.DE_TEXTO = v_texto;
END;
/''';
      case DeployScriptArtifactType.proc:
        return '''CREATE OR REPLACE PROCEDURE SIR.PR_EJEMPLO IS
BEGIN
  NULL;
END PR_EJEMPLO;
/''';
      case DeployScriptArtifactType.fun:
        return '''CREATE OR REPLACE FUNCTION SIR.FN_EJEMPLO RETURN NUMBER IS
BEGIN
  RETURN 1;
END FN_EJEMPLO;
/''';
      case DeployScriptArtifactType.trg:
        return '''CREATE OR REPLACE TRIGGER SIR.TR_EJEMPLO
BEFORE INSERT ON SIR.TABLA
FOR EACH ROW
BEGIN
  NULL;
END;
/''';
      case DeployScriptArtifactType.obj:
        return '''CREATE OR REPLACE TYPE SIR.TP_EJEMPLO AS OBJECT (
  ID NUMBER
);
/''';
      case DeployScriptArtifactType.pck:
        return '''CREATE OR REPLACE PACKAGE SIR.PK_EJEMPLO AS
  PROCEDURE RUN;
END PK_EJEMPLO;
/
CREATE OR REPLACE PACKAGE BODY SIR.PK_EJEMPLO AS
  PROCEDURE RUN IS BEGIN NULL; END;
END PK_EJEMPLO;
/''';
      case DeployScriptArtifactType.blk:
        return '''BEGIN
  SIR.PR_EJEMPLO;
END;
/''';
      case DeployScriptArtifactType.audit:
        return '''INSERT INTO PASEAMBIENTESCRIPT (Version, NM_SCRIPT, ST_PASE)
VALUES (1, '01-usuario-Script-20261126-V1.sql', '1');''';
      case DeployScriptArtifactType.rsql:
      case DeployScriptArtifactType.sql:
        return '''INSERT INTO SIR.PARAMETRO (CD_PARAM, VALOR)
VALUES ('URL', 'https://ejemplo?a=1&b=2');
UPDATE SIR.PARAMETRO SET VALOR = 'OK' WHERE CD_PARAM = 'ESTADO';''';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final previewText = _currentTypeConfig.applyToScript(
      _sampleBodyForType(_selectedType),
      _selectedType,
    );
    final typeColor = _colorForType(_selectedType);
    final configuredCount = _configuredTypesCount();

    return FadeTransition(
      opacity: _fadeAnim,
      child: ScaleTransition(
        scale: _scaleAnim,
        child: Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 24,
            vertical: 20,
          ),
          child: Container(
            width: 1020,
            height: 720,
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1E1E22) : cs.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.5 : 0.14),
                  blurRadius: 28,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Cabecera ConstellationHeader
                ConstellationHeader(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(18, 12, 12, 12),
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
                        )!,
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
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
                          size: 21,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Configuración de Generación de Scripts',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.2,
                              ),
                            ),
                            Text(
                              'Personaliza comandos SQL*Plus/SQLcl (Inicio o Final), Header y Footer por cada tipo de script (.sql)',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.85),
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (configuredCount > 0)
                        Container(
                          margin: const EdgeInsets.only(right: 8),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.3),
                            ),
                          ),
                          child: Text(
                            '$configuredCount/${DeployScriptArtifactType.values.length} activos',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        color: Colors.white70,
                        tooltip: 'Cerrar',
                        onPressed: () => _close(false),
                      ),
                    ],
                  ),
                ),

                // Contenido principal
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildSidebar(cs, isDark),
                            Expanded(
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 210),
                                switchInCurve: Curves.easeOutCubic,
                                switchOutCurve: Curves.easeInCubic,
                                transitionBuilder: (child, anim) {
                                  final slide = Tween<Offset>(
                                    begin: const Offset(0.018, 0),
                                    end: Offset.zero,
                                  ).animate(anim);
                                  return FadeTransition(
                                    opacity: anim,
                                    child: SlideTransition(
                                      position: slide,
                                      child: child,
                                    ),
                                  );
                                },
                                child: ListView(
                                  key: ValueKey(_selectedType),
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    16,
                                    20,
                                    18,
                                  ),
                                  children: [
                                    _buildTypeBanner(cs, isDark, typeColor),
                                    const SizedBox(height: 16),
                                    _buildSectionHeader(
                                      icon: Icons.terminal_rounded,
                                      title:
                                          '1. Comandos de Comportamiento (SQL*Plus / SQLcl)',
                                      subtitle:
                                          'Activa cada comando, ajusta su valor y elige si se inserta al Inicio o al Final.',
                                      badgeText:
                                          '${_currentTypeConfig.activeDirectivesCount} activos',
                                      badgeActive:
                                          _currentTypeConfig
                                              .activeDirectivesCount >
                                          0,
                                      cs: cs,
                                    ),
                                    const SizedBox(height: 10),
                                    for (final def
                                        in SqlScriptDirectivesCatalog.all)
                                      _buildDirectiveTile(def, cs, isDark),
                                    const SizedBox(height: 20),
                                    _buildSectionHeader(
                                      icon: Icons.article_outlined,
                                      title:
                                          '2. Header y Footer Personalizados (Libres)',
                                      subtitle:
                                          'Escribe cualquier comentario, PROMPT o sentencia al principio (tras comandos de Inicio) o al final (antes de comandos de Final).',
                                      badgeText:
                                          (_currentTypeConfig.customHeader
                                                  .trim()
                                                  .isNotEmpty ||
                                              _currentTypeConfig.customFooter
                                                  .trim()
                                                  .isNotEmpty)
                                          ? 'Configurado'
                                          : 'Vacío',
                                      badgeActive:
                                          _currentTypeConfig.customHeader
                                              .trim()
                                              .isNotEmpty ||
                                          _currentTypeConfig.customFooter
                                              .trim()
                                              .isNotEmpty,
                                      cs: cs,
                                    ),
                                    const SizedBox(height: 10),
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Expanded(
                                          child: _buildFreeTextBox(
                                            label: 'HEADER (AL PRINCIPIO)',
                                            icon: Icons
                                                .vertical_align_top_rounded,
                                            hint:
                                                'Ej:\n-- Ticket de pase\nPROMPT Ejecutando script...',
                                            controller: _headerCtrl,
                                            onChanged: (val) =>
                                                _updateCurrentTypeConfig(
                                                  _currentTypeConfig.copyWith(
                                                    customHeader: val,
                                                  ),
                                                ),
                                            onClear: () {
                                              _headerCtrl.clear();
                                              _updateCurrentTypeConfig(
                                                _currentTypeConfig.copyWith(
                                                  customHeader: '',
                                                ),
                                              );
                                            },
                                            cs: cs,
                                            isDark: isDark,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: _buildFreeTextBox(
                                            label: 'FOOTER (AL FINAL)',
                                            icon: Icons
                                                .vertical_align_bottom_rounded,
                                            hint:
                                                'Ej:\nPROMPT Script finalizado.\n-- Fin del bloque',
                                            controller: _footerCtrl,
                                            onChanged: (val) =>
                                                _updateCurrentTypeConfig(
                                                  _currentTypeConfig.copyWith(
                                                    customFooter: val,
                                                  ),
                                                ),
                                            onClear: () {
                                              _footerCtrl.clear();
                                              _updateCurrentTypeConfig(
                                                _currentTypeConfig.copyWith(
                                                  customFooter: '',
                                                ),
                                              );
                                            },
                                            cs: cs,
                                            isDark: isDark,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 20),
                                    _buildSectionHeader(
                                      icon: Icons.preview_rounded,
                                      title: 'Vista Previa del Script Generado',
                                      subtitle:
                                          'Resultado simulado en tiempo real para ${_selectedType.shortLabel}.',
                                      cs: cs,
                                    ),
                                    const SizedBox(height: 10),
                                    _buildPreviewPanel(
                                      previewText,
                                      cs,
                                      isDark,
                                      typeColor,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                ),

                // Footer del diálogo
                Container(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF232329)
                        : const Color(0xFFF6F8FA),
                    borderRadius: const BorderRadius.only(
                      bottomLeft: Radius.circular(16),
                      bottomRight: Radius.circular(16),
                    ),
                    border: Border(
                      top: BorderSide(
                        color: cs.outlineVariant.withValues(alpha: 0.4),
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      TextButton.icon(
                        onPressed: _saving
                            ? null
                            : () {
                                setState(() {
                                  _draft = DeployScriptConfig.defaults();
                                  _syncControllersForSelectedType();
                                });
                              },
                        icon: const Icon(Icons.restart_alt_rounded, size: 16),
                        label: const Text('Restablecer todo'),
                      ),
                      const Spacer(),
                      OutlinedButton(
                        onPressed: _saving ? null : () => _close(false),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 11,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        child: const Text('Cancelar'),
                      ),
                      const SizedBox(width: 10),
                      FilledButton.icon(
                        onPressed: _saving ? null : _save,
                        icon: _saving
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.check_rounded, size: 16),
                        label: const Text('Guardar configuración'),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 11,
                          ),
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebar(ColorScheme cs, bool isDark) {
    return Container(
      width: 235,
      decoration: BoxDecoration(
        color: isDark
            ? Colors.black.withValues(alpha: 0.22)
            : const Color(0xFFF8FAFC),
        border: Border(
          right: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.4)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
            child: Text(
              'TIPOS DE SCRIPT (.SQL)',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.7,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              itemCount: DeployScriptArtifactType.values.length,
              itemBuilder: (context, index) {
                final type = DeployScriptArtifactType.values[index];
                final isSelected = type == _selectedType;
                final typeCfg = _draft.configFor(type);
                final color = _colorForType(type);
                final ruleCount =
                    typeCfg.activeDirectivesCount +
                    (typeCfg.customHeader.trim().isNotEmpty ? 1 : 0) +
                    (typeCfg.customFooter.trim().isNotEmpty ? 1 : 0);

                return Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(9),
                      onTap: () => _selectType(type),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? color.withValues(alpha: isDark ? 0.18 : 0.12)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: isSelected
                                ? color.withValues(alpha: 0.55)
                                : Colors.transparent,
                          ),
                        ),
                        child: Row(
                          children: [
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? color
                                    : color.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                type.shortLabel,
                                style: TextStyle(
                                  fontSize: 9.8,
                                  fontWeight: FontWeight.w700,
                                  color: isSelected ? Colors.white : color,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                type.label.replaceAll(
                                  RegExp(r'\s*\([^)]*\)$'),
                                  '',
                                ),
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: isSelected
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                            if (ruleCount > 0)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.green.withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: Colors.green.withValues(alpha: 0.4),
                                    width: 0.8,
                                  ),
                                ),
                                child: Text(
                                  '$ruleCount',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: isDark
                                        ? Colors.green.shade300
                                        : Colors.green.shade800,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTypeBanner(ColorScheme cs, bool isDark, Color typeColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: typeColor.withValues(alpha: isDark ? 0.10 : 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: typeColor.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: typeColor,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              _selectedType.shortLabel,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _selectedType.label,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                Text(
                  _selectedType.supportsSqlTerminatorTransform
                      ? 'Soporta transformación automática de terminadores ";" con SET SQLTERMINATOR.'
                      : 'Script DDL/PL·SQL: inserta comandos y Header/Footer sin alterar ";" internos.',
                  style: TextStyle(fontSize: 11.2, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
          OutlinedButton.icon(
            onPressed: _openCopyToOthersDialog,
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            icon: const Icon(Icons.copy_all_rounded, size: 15),
            label: const Text(
              'Copiar a otros...',
              style: TextStyle(fontSize: 12),
            ),
          ),
          const SizedBox(width: 6),
          TextButton(
            onPressed: _currentTypeConfig.hasAnyActiveRule
                ? () {
                    _updateCurrentTypeConfig(DeployScriptTypeConfig.empty());
                    _syncControllersForSelectedType();
                  }
                : null,
            child: const Text('Limpiar tipo', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader({
    required IconData icon,
    required String title,
    required String subtitle,
    required ColorScheme cs,
    String? badgeText,
    bool badgeActive = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 17, color: cs.primary),
            const SizedBox(width: 7),
            Text(
              title,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: cs.primary,
              ),
            ),
            if (badgeText != null) ...[
              const SizedBox(width: 8),
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeActive
                      ? cs.primary.withValues(alpha: 0.14)
                      : cs.surfaceContainerHighest.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  badgeText,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: badgeActive ? cs.primary : cs.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _buildDirectiveTile(
    SqlScriptDirectiveDefinition def,
    ColorScheme cs,
    bool isDark,
  ) {
    final setting = _currentTypeConfig.settingFor(def.id);
    final resolvedCmd = setting.resolveCommandText(def.id);

    void updateSetting(ScriptDirectiveSetting next) {
      _updateCurrentTypeConfig(_currentTypeConfig.withDirective(def.id, next));
    }

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: setting.enabled
            ? cs.primary.withValues(alpha: isDark ? 0.11 : 0.05)
            : (isDark
                  ? cs.surfaceContainerHighest.withValues(alpha: 0.22)
                  : cs.surfaceContainerLowest),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: setting.enabled
              ? cs.primary.withValues(alpha: 0.5)
              : cs.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 38,
                height: 22,
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: Switch.adaptive(
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    value: setting.enabled,
                    onChanged: (val) =>
                        updateSetting(setting.copyWith(enabled: val)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          def.title,
                          style: TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                        if (resolvedCmd != null &&
                            resolvedCmd != def.title) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: cs.primary.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              resolvedCmd,
                              style: TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: cs.primary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      def.description,
                      style: TextStyle(
                        fontSize: 11.2,
                        color: cs.onSurfaceVariant,
                        height: 1.28,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              SegmentedButton<ScriptCommandPlacement>(
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  textStyle: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                segments: const [
                  ButtonSegment(
                    value: ScriptCommandPlacement.start,
                    icon: Icon(Icons.vertical_align_top_rounded, size: 12),
                    label: Text('Inicio'),
                  ),
                  ButtonSegment(
                    value: ScriptCommandPlacement.end,
                    icon: Icon(Icons.vertical_align_bottom_rounded, size: 12),
                    label: Text('Final'),
                  ),
                ],
                selected: {setting.placement},
                onSelectionChanged: setting.enabled
                    ? (set) {
                        if (set.isNotEmpty) {
                          updateSetting(setting.copyWith(placement: set.first));
                        }
                      }
                    : null,
              ),
            ],
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 160),
              opacity: setting.enabled ? 1.0 : 0.0,
              child: !setting.enabled
                  ? const SizedBox.shrink()
                  : _buildDirectiveSubControls(def, setting, updateSetting, cs),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDirectiveSubControls(
    SqlScriptDirectiveDefinition def,
    ScriptDirectiveSetting setting,
    ValueChanged<ScriptDirectiveSetting> updateSetting,
    ColorScheme cs,
  ) {
    final compactSegmentStyle = SegmentedButton.styleFrom(
      visualDensity: VisualDensity.compact,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      minimumSize: const Size(0, 28),
      padding: const EdgeInsets.symmetric(horizontal: 9),
      textStyle: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600),
    );

    if (def.controlKind == DirectiveControlKind.checkboxOnOff) {
      return Padding(
        padding: const EdgeInsets.only(left: 46, top: 7),
        child: Row(
          children: [
            Text(
              'Estado:',
              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
            ),
            const SizedBox(width: 8),
            SegmentedButton<DirectiveValueMode>(
              showSelectedIcon: false,
              style: compactSegmentStyle,
              segments: const [
                ButtonSegment(value: DirectiveValueMode.on, label: Text('ON')),
                ButtonSegment(
                  value: DirectiveValueMode.off,
                  label: Text('OFF'),
                ),
              ],
              selected: {
                setting.mode == DirectiveValueMode.off
                    ? DirectiveValueMode.off
                    : DirectiveValueMode.on,
              },
              onSelectionChanged: (set) {
                if (set.isNotEmpty) {
                  updateSetting(setting.copyWith(mode: set.first));
                }
              },
            ),
          ],
        ),
      );
    }

    if (def.controlKind == DirectiveControlKind.offOnCustomChar) {
      return Padding(
        padding: const EdgeInsets.only(left: 46, top: 7),
        child: Row(
          children: [
            Text(
              'Valor:',
              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
            ),
            const SizedBox(width: 8),
            SegmentedButton<DirectiveValueMode>(
              showSelectedIcon: false,
              style: compactSegmentStyle,
              segments: const [
                ButtonSegment(
                  value: DirectiveValueMode.off,
                  label: Text('OFF'),
                ),
                ButtonSegment(value: DirectiveValueMode.on, label: Text('ON')),
                ButtonSegment(
                  value: DirectiveValueMode.custom,
                  label: Text('Carácter'),
                ),
              ],
              selected: {setting.mode},
              onSelectionChanged: (set) {
                if (set.isNotEmpty) {
                  updateSetting(setting.copyWith(mode: set.first));
                }
              },
            ),
            if (setting.mode == DirectiveValueMode.custom) ...[
              const SizedBox(width: 8),
              SizedBox(
                width: 52,
                height: 28,
                child: TextField(
                  controller: _customCharCtrls[def.id],
                  maxLength: 1,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                  decoration: InputDecoration(
                    counterText: '',
                    isDense: true,
                    hintText: def.defaultCustomChar,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 5,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(7),
                    ),
                  ),
                  onChanged: (val) {
                    updateSetting(setting.copyWith(customChar: val));
                  },
                ),
              ),
            ],
          ],
        ),
      );
    }

    return const SizedBox.shrink();
  }

  Widget _buildFreeTextBox({
    required String label,
    required IconData icon,
    required String hint,
    required TextEditingController controller,
    required ValueChanged<String> onChanged,
    required VoidCallback onClear,
    required ColorScheme cs,
    required bool isDark,
  }) {
    final hasText = controller.text.trim().isNotEmpty;
    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerHighest.withValues(alpha: 0.25)
            : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: hasText
              ? cs.primary.withValues(alpha: 0.45)
              : cs.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.04)
                  : Colors.black.withValues(alpha: 0.03),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(10),
                topRight: Radius.circular(10),
              ),
              border: Border(
                bottom: BorderSide(
                  color: cs.outlineVariant.withValues(alpha: 0.35),
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(icon, size: 14, color: cs.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.6,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
                if (hasText)
                  InkWell(
                    borderRadius: BorderRadius.circular(4),
                    onTap: onClear,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 2,
                      ),
                      child: Text(
                        'Limpiar',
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
          ),
          TextField(
            controller: controller,
            maxLines: 5,
            minLines: 4,
            onChanged: onChanged,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 12,
              height: 1.35,
              color: cs.onSurface,
            ),
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 11.5,
                color: cs.onSurfaceVariant.withValues(alpha: 0.45),
              ),
              border: InputBorder.none,
              contentPadding: const EdgeInsets.all(10),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreviewPanel(
    String previewText,
    ColorScheme cs,
    bool isDark,
    Color typeColor,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF131418) : const Color(0xFFF6F8FA),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.04)
                  : Colors.black.withValues(alpha: 0.03),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(10),
                topRight: Radius.circular(10),
              ),
              border: Border(
                bottom: BorderSide(
                  color: cs.outlineVariant.withValues(alpha: 0.35),
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.description_outlined, size: 14, color: typeColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _sampleFilenameForType(_selectedType),
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: previewText));
                    AppToast.info('Vista previa copiada al portapapeles');
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.copy_rounded, size: 13, color: cs.primary),
                        const SizedBox(width: 4),
                        Text(
                          'Copiar',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: cs.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: SelectableText(
              previewText,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 12,
                height: 1.4,
                color: cs.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
