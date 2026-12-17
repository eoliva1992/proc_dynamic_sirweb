import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:showcaseview/showcaseview.dart' show TooltipPosition;

import '../../services/tour_service.dart';
import 'tour_catalog.dart';
import 'tour_tooltip_card.dart';

/// Metadata de un widget registrado con [GuidedShowcase] para poder ser
/// localizado y animado por [TourOverlayScope].
class TourTargetSpec {
  final GlobalKey showcaseKey;
  final TourStepContent step;
  final EdgeInsets targetPadding;
  final BorderRadius targetBorderRadius;
  final double tooltipWidth;
  final double tooltipHeight;
  final TourService service;

  const TourTargetSpec({
    required this.showcaseKey,
    required this.step,
    required this.targetPadding,
    required this.targetBorderRadius,
    required this.tooltipWidth,
    required this.tooltipHeight,
    required this.service,
  });
}

/// Contenedor raíz que sustituye a `ShowCaseWidget` con un overlay continuo:
/// - El fondo oscuro nunca desaparece ni parpadea entre pasos.
/// - El recorte iluminado (spotlight) se traslada y redimensiona suavemente
///   con [RectTween] desde el elemento anterior hasta el siguiente.
/// - La tarjeta de explicación ([TourTooltipCard]) se desliza suavemente hacia
///   la nueva posición junto al objetivo mientras su contenido realiza un
///   cruce suave.
/// - Soporta navegación por teclado: `→` / `Enter` (siguiente), `←` (anterior)
///   y `Esc` (omitir).
class TourOverlayScope extends StatefulWidget {
  final Widget Function(BuildContext context) builder;
  final void Function(int? index, GlobalKey key)? onStart;
  final VoidCallback? onFinish;
  final VoidCallback? onDismiss;
  final Duration transitionDuration;
  final Curve transitionCurve;

  const TourOverlayScope({
    super.key,
    required this.builder,
    this.onStart,
    this.onFinish,
    this.onDismiss,
    this.transitionDuration = const Duration(milliseconds: 360),
    this.transitionCurve = Curves.easeInOutCubic,
  });

  static TourOverlayScopeState? maybeOf(BuildContext context) {
    return context.findAncestorStateOfType<TourOverlayScopeState>();
  }

  @override
  State<TourOverlayScope> createState() => TourOverlayScopeState();
}

class TourOverlayScopeState extends State<TourOverlayScope> {
  final Map<GlobalKey, TourTargetSpec> _targets = <GlobalKey, TourTargetSpec>{};
  OverlayEntry? _overlayEntry;
  final GlobalKey<_TourSpotlightOverlayState> _overlayKey =
      GlobalKey<_TourSpotlightOverlayState>();

  List<GlobalKey> _activeKeys = const [];
  int _activeIndex = 0;

  bool get isActive => _overlayEntry != null && _activeKeys.isNotEmpty;

  void registerTarget(TourTargetSpec spec) {
    _targets[spec.showcaseKey] = spec;
  }

  void unregisterTarget(GlobalKey key) {
    _targets.remove(key);
  }

  TourTargetSpec? specFor(GlobalKey key) => _targets[key];

  /// Inicia un recorrido con [keys] en un único overlay continuo.
  void startTour(List<GlobalKey> keys) {
    final validKeys = keys.where((k) {
      final ctx = k.currentContext;
      return ctx != null && ctx.mounted && _targets.containsKey(k);
    }).toList();
    if (validKeys.isEmpty) return;

    _activeKeys = validKeys;
    _activeIndex = 0;

    if (_overlayEntry == null) {
      final overlay =
          Overlay.maybeOf(context, rootOverlay: false) ??
          Overlay.maybeOf(context, rootOverlay: true);
      if (overlay == null) return;
      _overlayEntry = OverlayEntry(
        builder: (overlayCtx) => _TourSpotlightOverlay(
          key: _overlayKey,
          scopeState: this,
          transitionDuration: widget.transitionDuration,
          transitionCurve: widget.transitionCurve,
        ),
      );
      overlay.insert(_overlayEntry!);
      // Si la inserción ocurrió fuera de un frame activo (p. ej. tras
      // `await WidgetsBinding.instance.endOfFrame`), forzamos la reconstrucción
      // del overlay en el siguiente frame.
      _overlayEntry!.markNeedsBuild();
    }

    widget.onStart?.call(_activeIndex, _activeKeys[_activeIndex]);
    _overlayKey.currentState?.animateToCurrentStep();
  }

  void next() {
    if (!isActive) return;
    if (_activeIndex + 1 >= _activeKeys.length) {
      _removeOverlay();
      widget.onFinish?.call();
      return;
    }
    _activeIndex++;
    widget.onStart?.call(_activeIndex, _activeKeys[_activeIndex]);
    _overlayKey.currentState?.animateToCurrentStep();
  }

  void previous() {
    if (!isActive) return;
    if (_activeIndex <= 0) return;
    _activeIndex--;
    widget.onStart?.call(_activeIndex, _activeKeys[_activeIndex]);
    _overlayKey.currentState?.animateToCurrentStep();
  }

  void dismiss() {
    if (!isActive) return;
    _removeOverlay();
    widget.onDismiss?.call();
  }

  void _removeOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
    _activeKeys = const [];
    _activeIndex = 0;
  }

  @override
  void dispose() {
    _removeOverlay();
    _targets.clear();
    super.dispose();
  }

  GlobalKey? get currentKey =>
      isActive && _activeIndex >= 0 && _activeIndex < _activeKeys.length
      ? _activeKeys[_activeIndex]
      : null;

  TourTargetSpec? get currentSpec {
    final key = currentKey;
    return key != null ? _targets[key] : null;
  }

  @override
  Widget build(BuildContext context) {
    return Builder(builder: widget.builder);
  }
}

class _TourSpotlightOverlay extends StatefulWidget {
  final TourOverlayScopeState scopeState;
  final Duration transitionDuration;
  final Curve transitionCurve;

  const _TourSpotlightOverlay({
    super.key,
    required this.scopeState,
    required this.transitionDuration,
    required this.transitionCurve,
  });

  @override
  State<_TourSpotlightOverlay> createState() => _TourSpotlightOverlayState();
}

class _TourSpotlightOverlayState extends State<_TourSpotlightOverlay>
    with TickerProviderStateMixin {
  late final AnimationController _moveController;
  late final AnimationController _appearController;
  final FocusNode _keyboardFocusNode = FocusNode(debugLabel: 'TourOverlay');

  Rect _fromRect = Rect.zero;
  Rect _toRect = Rect.zero;
  double _fromRadius = 8;
  double _toRadius = 8;
  double _fromOpacity = 0.62;
  double _toOpacity = 0.62;
  Offset _fromCardOffset = Offset.zero;
  Offset _toCardOffset = Offset.zero;
  double _fromCardWidth = 360;
  double _toCardWidth = 360;
  bool _hasInitialGeometry = false;
  Size _lastViewportSize = Size.zero;

  @override
  void initState() {
    super.initState();
    _moveController = AnimationController(
      vsync: this,
      duration: widget.transitionDuration,
    );
    _appearController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..forward();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _keyboardFocusNode.requestFocus();
      _syncGeometry(animate: false);
    });
  }

  @override
  void dispose() {
    _moveController.dispose();
    _appearController.dispose();
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  void animateToCurrentStep() {
    if (!mounted) return;
    // Se ejecuta en el siguiente frame para garantizar que cualquier cambio de
    // pestaña (por ejemplo, IndexedStack disparado desde `onStart`) ya haya
    // reconstruido y posicionado el widget objetivo antes de medir su rect.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncGeometry(animate: _hasInitialGeometry);
    });
  }

  void _syncGeometry({required bool animate}) {
    final spec = widget.scopeState.currentSpec;
    if (spec == null) return;

    final mediaSize = MediaQuery.sizeOf(context);
    _lastViewportSize = mediaSize;

    final targetRect = _measureTargetRect(spec, mediaSize);
    final cardWidth = (spec.step.isWelcome ? 420.0 : spec.tooltipWidth).clamp(
      260.0,
      (mediaSize.width - 24).clamp(260.0, 520.0),
    );
    final estimatedHeight = _estimateCardHeight(spec);
    final cardOffset = _computeCardOffset(
      targetRect: targetRect,
      viewport: mediaSize,
      cardWidth: cardWidth,
      estimatedCardHeight: estimatedHeight,
      step: spec.step,
    );
    final targetRadius = spec.step.isWelcome
        ? 0.0
        : spec.targetBorderRadius.topLeft.x;
    final targetOpacity = spec.step.isWelcome ? 0.72 : 0.62;

    if (!animate || !_hasInitialGeometry) {
      setState(() {
        _fromRect = targetRect;
        _toRect = targetRect;
        _fromRadius = targetRadius;
        _toRadius = targetRadius;
        _fromOpacity = targetOpacity;
        _toOpacity = targetOpacity;
        _fromCardOffset = cardOffset;
        _toCardOffset = cardOffset;
        _fromCardWidth = cardWidth;
        _toCardWidth = cardWidth;
        _hasInitialGeometry = true;
      });
      _moveController.value = 1.0;
      return;
    }

    // Captura la posición interpolada actual para permitir transiciones
    // interrumpibles (si el usuario hace clic rápido varias veces).
    final t = widget.transitionCurve.transform(_moveController.value);
    final currentRect = Rect.lerp(_fromRect, _toRect, t) ?? _toRect;
    final currentRadius = lerpDouble(_fromRadius, _toRadius, t) ?? _toRadius;
    final currentOpacity =
        lerpDouble(_fromOpacity, _toOpacity, t) ?? _toOpacity;
    final currentCardOffset =
        Offset.lerp(_fromCardOffset, _toCardOffset, t) ?? _toCardOffset;
    final currentCardWidth =
        lerpDouble(_fromCardWidth, _toCardWidth, t) ?? _toCardWidth;

    setState(() {
      _fromRect = currentRect;
      _toRect = targetRect;
      _fromRadius = currentRadius;
      _toRadius = targetRadius;
      _fromOpacity = currentOpacity;
      _toOpacity = targetOpacity;
      _fromCardOffset = currentCardOffset;
      _toCardOffset = cardOffset;
      _fromCardWidth = currentCardWidth;
      _toCardWidth = cardWidth;
    });
    _moveController.forward(from: 0.0);
  }

  Rect _measureTargetRect(TourTargetSpec spec, Size viewport) {
    if (spec.step.isWelcome) {
      // En bienvenida no se recorta un botón concreto; colapsamos el foco al
      // centro superior para que, al avanzar al Paso 2, el spotlight nazca
      // suavemente desde el centro hacia el primer botón real.
      final cx = viewport.width / 2;
      final cy = viewport.height * 0.38;
      return Rect.fromCenter(center: Offset(cx, cy), width: 2, height: 2);
    }

    final targetCtx = spec.showcaseKey.currentContext;
    if (targetCtx == null || !targetCtx.mounted) {
      return Rect.fromCenter(
        center: Offset(viewport.width / 2, viewport.height / 2),
        width: 48,
        height: 32,
      );
    }

    final renderObject = targetCtx.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      return Rect.fromCenter(
        center: Offset(viewport.width / 2, viewport.height / 2),
        width: 48,
        height: 32,
      );
    }

    final overlayRenderObject = context.findRenderObject();
    final Offset topLeft;
    if (overlayRenderObject is RenderBox) {
      topLeft = renderObject.localToGlobal(
        Offset.zero,
        ancestor: overlayRenderObject,
      );
    } else {
      topLeft = renderObject.localToGlobal(Offset.zero);
    }
    final size = renderObject.size;
    final pad = spec.targetPadding;
    return Rect.fromLTRB(
      (topLeft.dx - pad.left).clamp(0.0, viewport.width),
      (topLeft.dy - pad.top).clamp(0.0, viewport.height),
      (topLeft.dx + size.width + pad.right).clamp(0.0, viewport.width),
      (topLeft.dy + size.height + pad.bottom).clamp(0.0, viewport.height),
    );
  }

  double _estimateCardHeight(TourTargetSpec spec) {
    final step = spec.step;
    if (step.isWelcome) {
      return 210.0 + step.highlights.length * 24.0;
    }
    var h = 152.0;
    if (step.description.length > 140) h += 28;
    if (step.description.length > 220) h += 24;
    if (step.shortcut != null && step.shortcut!.isNotEmpty) h += 26;
    if (step.highlights.isNotEmpty) h += 28 + step.highlights.length * 22;
    return h;
  }

  Offset _computeCardOffset({
    required Rect targetRect,
    required Size viewport,
    required double cardWidth,
    required double estimatedCardHeight,
    required TourStepContent step,
  }) {
    const margin = 14.0;
    const gap = 12.0;

    if (step.isWelcome) {
      final dx = ((viewport.width - cardWidth) / 2).clamp(
        margin,
        (viewport.width - cardWidth - margin).clamp(margin, double.infinity),
      );
      final dy = ((viewport.height - estimatedCardHeight) * 0.42).clamp(
        margin,
        (viewport.height - estimatedCardHeight - margin).clamp(
          margin,
          double.infinity,
        ),
      );
      return Offset(dx, dy);
    }

    final preferred = step.position ?? TooltipPosition.bottom;
    final spaceBelow = viewport.height - targetRect.bottom - margin;
    final spaceAbove = targetRect.top - margin;

    bool placeBelow;
    if (preferred == TooltipPosition.top) {
      placeBelow =
          spaceAbove < estimatedCardHeight + gap && spaceBelow > spaceAbove;
    } else {
      placeBelow =
          spaceBelow >= estimatedCardHeight + gap || spaceBelow >= spaceAbove;
    }

    final rawDx = targetRect.center.dx - cardWidth / 2;
    final maxDx = (viewport.width - cardWidth - margin).clamp(
      margin,
      double.infinity,
    );
    final dx = rawDx.clamp(margin, maxDx);

    final rawDy = placeBelow
        ? targetRect.bottom + gap
        : targetRect.top - estimatedCardHeight - gap;
    final maxDy = (viewport.height - estimatedCardHeight - margin).clamp(
      margin,
      double.infinity,
    );
    final dy = rawDy.clamp(margin, maxDy);

    return Offset(dx, dy);
  }

  @override
  Widget build(BuildContext context) {
    final spec = widget.scopeState.currentSpec;
    if (spec == null) return const SizedBox.shrink();

    final viewport = MediaQuery.sizeOf(context);
    if (_hasInitialGeometry && viewport != _lastViewportSize) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncGeometry(animate: false);
      });
    }

    final cs = Theme.of(context).colorScheme;
    final borderColor = cs.primary;

    return Focus(
      focusNode: _keyboardFocusNode,
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          spec.service.dismissTour(context);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
            event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) {
          spec.service.nextStep(context);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          spec.service.previousStep(context);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: AnimatedBuilder(
        animation: Listenable.merge([_moveController, _appearController]),
        builder: (context, _) {
          final appear = Curves.easeOut.transform(_appearController.value);
          final t = widget.transitionCurve.transform(_moveController.value);

          final rect = Rect.lerp(_fromRect, _toRect, t) ?? _toRect;
          final radius = lerpDouble(_fromRadius, _toRadius, t) ?? _toRadius;
          final opacity =
              (lerpDouble(_fromOpacity, _toOpacity, t) ?? _toOpacity) * appear;
          final cardOffset =
              Offset.lerp(_fromCardOffset, _toCardOffset, t) ?? _toCardOffset;
          final cardWidth =
              lerpDouble(_fromCardWidth, _toCardWidth, t) ?? _toCardWidth;
          final showRing =
              !spec.step.isWelcome && rect.width > 6 && rect.height > 6;

          return Stack(
            children: [
              // Fondo oscuro continuo con recorte animado (spotlight)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => spec.service.dismissTour(context),
                  child: CustomPaint(
                    painter: _SpotlightPainter(
                      holeRect: rect,
                      holeRadius: radius,
                      overlayColor: Colors.black.withValues(alpha: opacity),
                      ringColor: showRing
                          ? borderColor.withValues(alpha: 0.85 * appear)
                          : Colors.transparent,
                    ),
                  ),
                ),
              ),
              // Tarjeta que se traslada suavemente sin desaparecer
              Positioned(
                left: cardOffset.dx,
                top: cardOffset.dy,
                child: Opacity(
                  opacity: appear,
                  child: TourTooltipCard(
                    step: spec.step,
                    service: spec.service,
                    width: cardWidth,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SpotlightPainter extends CustomPainter {
  final Rect holeRect;
  final double holeRadius;
  final Color overlayColor;
  final Color ringColor;

  const _SpotlightPainter({
    required this.holeRect,
    required this.holeRadius,
    required this.overlayColor,
    required this.ringColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final fullPath = Path()..addRect(Offset.zero & size);
    final hasHole = holeRect.width > 4 && holeRect.height > 4;

    if (hasHole) {
      final rrect = RRect.fromRectAndRadius(
        holeRect,
        Radius.circular(holeRadius),
      );
      final holePath = Path()..addRRect(rrect);
      final combined = Path.combine(
        PathOperation.difference,
        fullPath,
        holePath,
      );
      canvas.drawPath(combined, Paint()..color = overlayColor);

      if (ringColor.a > 0) {
        final ringPaint = Paint()
          ..color = ringColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0;
        canvas.drawRRect(rrect.inflate(1.0), ringPaint);
      }
    } else {
      canvas.drawPath(fullPath, Paint()..color = overlayColor);
    }
  }

  @override
  bool shouldRepaint(covariant _SpotlightPainter oldDelegate) {
    return oldDelegate.holeRect != holeRect ||
        oldDelegate.holeRadius != holeRadius ||
        oldDelegate.overlayColor != overlayColor ||
        oldDelegate.ringColor != ringColor;
  }
}
