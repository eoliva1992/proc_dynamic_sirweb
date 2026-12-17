import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/tour_service.dart';
import 'tour_catalog.dart';
import 'tour_overlay_scope.dart';
import 'tour_tooltip_card.dart';

/// Ancla invisible centrada de 1×1 píxeles usada para mostrar el Paso 1 de
/// bienvenida de un recorrido guiado sin alterar el layout ni interceptar clics.
class TourWelcomeAnchor extends StatelessWidget {
  final GlobalKey showcaseKey;
  final TourStepContent step;
  final TourService? service;

  const TourWelcomeAnchor({
    super.key,
    required this.showcaseKey,
    required this.step,
    this.service,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        child: Align(
          alignment: const Alignment(0, -0.35),
          child: SizedBox(
            width: 1,
            height: 1,
            child: GuidedShowcase(
              showcaseKey: showcaseKey,
              step: step,
              targetPadding: EdgeInsets.zero,
              service: service,
              child: const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }
}

/// Contenedor reutilizable de `ShowCaseWidget` para ventanas flotantes y
/// modales que se montan en el `Overlay` raíz (fuera del `ShowCaseWidget`
/// principal de `MainScreen`).
///
/// Gestiona automáticamente:
/// - Registro y limpieza del contexto en [TourService].
/// - Disparo automático del recorrido la primera vez que se abre el [scope].
/// - Paso 1 de bienvenida opcional mediante [welcomeStep] (ancla centrada).
/// - Entrega de un callback `startTour` al [builder] para conectarlo al
///   [TourHelpButton] propio de la ventana o modal.
class TourHost extends StatefulWidget {
  final TourScope scope;
  final List<GlobalKey> Function() keysProvider;
  final Widget Function(BuildContext showcaseContext, VoidCallback startTour)
  builder;
  final TourStepContent? welcomeStep;
  final Duration autoStartDelay;
  final bool autoStart;
  final TourService? service;

  /// Hook opcional ejecutado antes de recolectar las claves (p. ej. para
  /// montar pestañas diferidas en un `IndexedStack` y guardar el estado inicial).
  final FutureOr<void> Function()? onBeforeStart;

  /// Notifica cada cambio de paso (avance o retroceso) con su índice y clave,
  /// permitiendo cambiar automáticamente de pestaña durante el recorrido.
  final void Function(int index, GlobalKey key)? onStepChanged;

  /// Notifica cuando el usuario finaliza el recorrido en el último paso.
  final VoidCallback? onTourFinished;

  /// Notifica cuando el usuario omite/cierra el recorrido antes de terminar.
  final VoidCallback? onTourDismissed;

  const TourHost({
    super.key,
    required this.scope,
    required this.keysProvider,
    required this.builder,
    this.welcomeStep,
    this.autoStartDelay = const Duration(milliseconds: 420),
    this.autoStart = true,
    this.service,
    this.onBeforeStart,
    this.onStepChanged,
    this.onTourFinished,
    this.onTourDismissed,
  });

  @override
  State<TourHost> createState() => _TourHostState();
}

class _TourHostState extends State<TourHost> {
  BuildContext? _showcaseContext;
  bool _autoScheduled = false;
  Timer? _autoStartTimer;
  final GlobalKey _welcomeKey = GlobalKey();

  TourService get _service => widget.service ?? TourService.instance;

  @override
  void dispose() {
    _autoStartTimer?.cancel();
    _autoStartTimer = null;
    final ctx = _showcaseContext;
    if (ctx != null) {
      _service.detachShowcaseContext(ctx);
    }
    super.dispose();
  }

  Future<void> _startTour({bool isAuto = false}) async {
    if (!mounted) return;
    if (widget.onBeforeStart != null) {
      await widget.onBeforeStart!();
      if (!mounted) return;
      // Esperar al siguiente frame para que widgets recién montados registren
      // sus GlobalKey en TourOverlayScope.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    final ctx = _showcaseContext;
    if (ctx == null || !ctx.mounted) return;
    final keys = <GlobalKey>[
      if (widget.welcomeStep != null) _welcomeKey,
      ...widget.keysProvider(),
    ];
    _service.startTour(
      scope: widget.scope,
      keys: keys,
      context: ctx,
      isAuto: isAuto,
    );
  }

  void _scheduleAutoStartIfNeeded() {
    if (_autoScheduled || !widget.autoStart) return;
    _autoScheduled = true;
    _autoStartTimer = Timer(widget.autoStartDelay, () async {
      _autoStartTimer = null;
      if (!mounted) return;
      if (!_service.isLoaded) {
        await _service.load();
      }
      if (!mounted) return;
      if (!_service.shouldAutoStart(widget.scope)) return;
      await _startTour(isAuto: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return TourOverlayScope(
      onStart: (index, key) {
        _service.handleStepStart(index, key);
        if (index != null) {
          widget.onStepChanged?.call(index, key);
        }
      },
      onFinish: () {
        _service.handleTourFinished();
        widget.onTourFinished?.call();
      },
      onDismiss: () {
        widget.onTourDismissed?.call();
      },
      builder: (showcaseCtx) {
        if (!identical(_showcaseContext, showcaseCtx)) {
          final prev = _showcaseContext;
          if (prev != null) {
            _service.detachShowcaseContext(prev);
          }
          _showcaseContext = showcaseCtx;
          _service.attachShowcaseContext(showcaseCtx);
        }
        _scheduleAutoStartIfNeeded();
        final content = widget.builder(
          showcaseCtx,
          () => _startTour(isAuto: false),
        );
        final welcome = widget.welcomeStep;
        if (welcome == null) return content;
        return Stack(
          fit: StackFit.passthrough,
          children: [
            content,
            TourWelcomeAnchor(
              showcaseKey: _welcomeKey,
              step: welcome,
              service: widget.service,
            ),
          ],
        );
      },
    );
  }
}

/// Variantes visuales para el botón `?` de ayuda guiada según el contenedor.
enum TourHelpButtonStyle {
  /// Botón compacto para toolbars de editores y barras de búsqueda.
  toolbar,

  /// Botón para cabeceras `ConstellationHeader` o barras de título oscuras.
  headerDark,

  /// Botón para encabezados claros/adaptativos de modales.
  headerAdaptive,
}

/// Botón `?` consistente para lanzar la ayuda guiada propia de cada pantalla,
/// editor, ventana flotante o modal.
class TourHelpButton extends StatelessWidget {
  final VoidCallback onPressed;
  final String tooltip;
  final TourHelpButtonStyle style;
  final Color? color;
  final double size;

  const TourHelpButton({
    super.key,
    required this.onPressed,
    this.tooltip = 'Ver guía interactiva de esta ventana',
    this.style = TourHelpButtonStyle.toolbar,
    this.color,
    this.size = 28,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final Color iconColor;
    final Color hoverColor;

    switch (style) {
      case TourHelpButtonStyle.headerDark:
        iconColor = color ?? Colors.white.withValues(alpha: 0.88);
        hoverColor = Colors.white.withValues(alpha: 0.14);
        break;
      case TourHelpButtonStyle.headerAdaptive:
        iconColor = color ?? cs.onSurfaceVariant;
        hoverColor = cs.primary.withValues(alpha: 0.12);
        break;
      case TourHelpButtonStyle.toolbar:
        iconColor = color ?? cs.onSurfaceVariant;
        hoverColor = cs.primary.withValues(alpha: 0.12);
        break;
    }

    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 350),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(6),
          hoverColor: hoverColor,
          child: SizedBox(
            width: size,
            height: size,
            child: Center(
              child: Icon(
                Icons.help_outline_rounded,
                size: style == TourHelpButtonStyle.headerDark ? 17 : 16,
                color: iconColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
