import 'package:flutter/material.dart';
import 'package:showcaseview/showcaseview.dart';

import '../../services/tour_service.dart';
import 'tour_catalog.dart';
import 'tour_overlay_scope.dart';

/// Envoltorio reutilizable para marcar widgets objetivo de la guía interactiva.
///
/// Cuando existe un [TourOverlayScope] ancestro (modo principal), registra el
/// objetivo para animar la traslación continua del spotlight y de la tarjeta
/// sin desaparecer entre pasos. Si no existe (p. ej. pruebas heredadas con
/// `ShowCaseWidget`), cae automáticamente en [Showcase.withWidget].
class GuidedShowcase extends StatefulWidget {
  final GlobalKey showcaseKey;
  final TourStepContent step;
  final Widget child;
  final EdgeInsets targetPadding;
  final BorderRadius? targetBorderRadius;
  final double tooltipWidth;
  final double tooltipHeight;
  final TourService? service;

  const GuidedShowcase({
    super.key,
    required this.showcaseKey,
    required this.step,
    required this.child,
    this.targetPadding = const EdgeInsets.all(4),
    this.targetBorderRadius,
    this.tooltipWidth = 360,
    this.tooltipHeight = 220,
    this.service,
  });

  @override
  State<GuidedShowcase> createState() => _GuidedShowcaseState();
}

class _GuidedShowcaseState extends State<GuidedShowcase> {
  TourOverlayScopeState? _registeredScope;
  TourTargetSpec? _registeredSpec;

  void _registerIfNeeded(TourOverlayScopeState? scope) {
    if (scope == null) return;
    if (_registeredScope != null && !identical(_registeredScope, scope)) {
      if (identical(
        _registeredScope!.specFor(widget.showcaseKey),
        _registeredSpec,
      )) {
        _registeredScope!.unregisterTarget(widget.showcaseKey);
      }
    }
    _registeredScope = scope;
    final spec = TourTargetSpec(
      showcaseKey: widget.showcaseKey,
      step: widget.step,
      targetPadding: widget.step.isWelcome
          ? EdgeInsets.zero
          : widget.targetPadding,
      targetBorderRadius: widget.targetBorderRadius ?? BorderRadius.circular(8),
      tooltipWidth: widget.step.isWelcome ? 420.0 : widget.tooltipWidth,
      tooltipHeight: widget.step.isWelcome ? 292.0 : widget.tooltipHeight,
      service: widget.service ?? TourService.instance,
    );
    _registeredSpec = spec;
    scope.registerTarget(spec);
  }

  @override
  void didUpdateWidget(covariant GuidedShowcase oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showcaseKey != widget.showcaseKey) {
      if (identical(
        _registeredScope?.specFor(oldWidget.showcaseKey),
        _registeredSpec,
      )) {
        _registeredScope?.unregisterTarget(oldWidget.showcaseKey);
      }
    }
    _registerIfNeeded(_registeredScope);
  }

  @override
  void dispose() {
    if (_registeredScope != null &&
        identical(
          _registeredScope!.specFor(widget.showcaseKey),
          _registeredSpec,
        )) {
      _registeredScope!.unregisterTarget(widget.showcaseKey);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final overlayScope = TourOverlayScope.maybeOf(context);
    if (overlayScope != null) {
      _registerIfNeeded(overlayScope);
      return KeyedSubtree(key: widget.showcaseKey, child: widget.child);
    }

    final tourService = widget.service ?? TourService.instance;
    final effectiveWidth = widget.step.isWelcome ? 420.0 : widget.tooltipWidth;
    final effectiveHeight = widget.step.isWelcome
        ? 292.0
        : widget.tooltipHeight;
    return Showcase.withWidget(
      key: widget.showcaseKey,
      width: effectiveWidth,
      height: effectiveHeight,
      targetPadding: widget.step.isWelcome
          ? EdgeInsets.zero
          : widget.targetPadding,
      targetBorderRadius: widget.targetBorderRadius ?? BorderRadius.circular(8),
      overlayColor: Colors.black,
      overlayOpacity: widget.step.isWelcome ? 0.72 : 0.62,
      disableMovingAnimation: true,
      tooltipPosition: widget.step.position,
      disableBarrierInteraction: false,
      onBarrierClick: () => tourService.dismissTour(context),
      container: TourTooltipCard(
        step: widget.step,
        service: tourService,
        width: effectiveWidth,
      ),
      child: widget.child,
    );
  }
}

/// Tarjeta personalizada mostrada dentro del spotlight de `showcaseview`, con
/// entrada animada (fade + scale + slide), barra de progreso interpolada y
/// animación escalonada para los puntos clave de la bienvenida.
class TourTooltipCard extends StatefulWidget {
  final TourStepContent step;
  final TourService service;
  final double width;

  const TourTooltipCard({
    super.key,
    required this.step,
    required this.service,
    this.width = 360,
  });

  @override
  State<TourTooltipCard> createState() => _TourTooltipCardState();
}

class _TourTooltipCardState extends State<TourTooltipCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entryController;
  late final Animation<double> _fadeAnim;
  late final Animation<double> _scaleAnim;
  late final Animation<Offset> _slideAnim;

  @override
  void initState() {
    super.initState();
    _entryController = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: widget.step.isWelcome ? 360 : 240),
    );
    _fadeAnim = CurvedAnimation(
      parent: _entryController,
      curve: const Interval(0.0, 0.75, curve: Curves.easeOut),
    );
    _scaleAnim = Tween<double>(begin: 0.94, end: 1.0).animate(
      CurvedAnimation(parent: _entryController, curve: Curves.easeOutCubic),
    );
    _slideAnim = Tween<Offset>(begin: const Offset(0, 0.04), end: Offset.zero)
        .animate(
          CurvedAnimation(parent: _entryController, curve: Curves.easeOutCubic),
        );
    _entryController.forward();
  }

  @override
  void didUpdateWidget(covariant TourTooltipCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Solo reinicia la animación de entrada completa si cambia a bienvenida;
    // en pasos consecutivos la tarjeta permanece visible y se traslada sin
    // desaparecer, mientras el contenido interno hace una transición suave.
    if (oldWidget.step != widget.step && widget.step.isWelcome) {
      _entryController.duration = const Duration(milliseconds: 360);
      _entryController.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _entryController.dispose();
    super.dispose();
  }

  Widget _buildAnimatedHighlight(
    int index,
    int totalCount,
    String item,
    ColorScheme cs,
  ) {
    final start = (0.18 + index * 0.12).clamp(0.0, 0.68);
    final end = (start + 0.32).clamp(start + 0.1, 1.0);
    final curve = CurvedAnimation(
      parent: _entryController,
      curve: Interval(start, end, curve: Curves.easeOutCubic),
    );
    return FadeTransition(
      opacity: curve,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(-0.04, 0),
          end: Offset.zero,
        ).animate(curve),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Icon(
                  Icons.check_circle_outline_rounded,
                  size: 13,
                  color: cs.primary,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  item,
                  style: TextStyle(
                    fontSize: 11.6,
                    height: 1.32,
                    color: cs.onSurface,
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
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final step = widget.step;
    final service = widget.service;

    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final total = service.activeTotalSteps > 0
            ? service.activeTotalSteps
            : 1;
        final current = (service.activeStepIndex + 1).clamp(1, total);
        final progress = (current / total).clamp(0.0, 1.0);
        final isFirst = current <= 1;
        final isLast = current >= total;
        final isWelcome = step.isWelcome;
        final primaryLabel = isLast
            ? 'Finalizar'
            : (isWelcome ? 'Comenzar' : 'Siguiente');

        return FadeTransition(
          opacity: _fadeAnim,
          child: SlideTransition(
            position: _slideAnim,
            child: ScaleTransition(
              scale: _scaleAnim,
              child: Material(
                color: Colors.transparent,
                child: Container(
                  width: widget.width,
                  padding: EdgeInsets.all(isWelcome ? 18 : 14),
                  decoration: BoxDecoration(
                    color: isDark ? cs.surfaceContainerHigh : cs.surface,
                    borderRadius: BorderRadius.circular(isWelcome ? 14 : 12),
                    border: Border.all(
                      color: cs.primary.withValues(
                        alpha: isWelcome
                            ? (isDark ? 0.75 : 0.55)
                            : (isDark ? 0.55 : 0.35),
                      ),
                      width: isWelcome ? 1.5 : 1.2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.55 : 0.24,
                        ),
                        blurRadius: isWelcome ? 24 : 18,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Cabecera: ícono + título + indicador de paso
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Container(
                            width: isWelcome ? 36 : 28,
                            height: isWelcome ? 36 : 28,
                            decoration: BoxDecoration(
                              color: cs.primary.withValues(
                                alpha: isWelcome ? 0.18 : 0.14,
                              ),
                              borderRadius: BorderRadius.circular(
                                isWelcome ? 10 : 7,
                              ),
                            ),
                            child: Icon(
                              step.icon,
                              size: isWelcome ? 20 : 16,
                              color: cs.primary,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (isWelcome)
                                  Text(
                                    'BIENVENIDA',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 1.1,
                                      color: cs.primary,
                                    ),
                                  ),
                                Text(
                                  step.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style:
                                      (isWelcome
                                              ? theme.textTheme.titleMedium
                                              : theme.textTheme.titleSmall)
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                            color: cs.onSurface,
                                            height: 1.2,
                                          ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: cs.primaryContainer.withValues(
                                alpha: 0.65,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '$current / $total',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: cs.onPrimaryContainer,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      // Descripción funcional
                      Text(
                        step.description,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          height: 1.42,
                          fontSize: isWelcome ? 12.6 : 12.2,
                        ),
                      ),
                      if (step.highlights.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHighest.withValues(
                              alpha: isDark ? 0.5 : 0.65,
                            ),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < step.highlights.length; i++)
                                _buildAnimatedHighlight(
                                  i,
                                  step.highlights.length,
                                  step.highlights[i],
                                  cs,
                                ),
                            ],
                          ),
                        ),
                      ],
                      if (step.shortcut != null &&
                          step.shortcut!.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.keyboard_outlined,
                              size: 13,
                              color: cs.onSurfaceVariant,
                            ),
                            const SizedBox(width: 5),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: cs.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(
                                  color: cs.outlineVariant.withValues(
                                    alpha: 0.8,
                                  ),
                                ),
                              ),
                              child: Text(
                                step.shortcut!,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  fontFamily: 'Consolas',
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 10),
                      // Barra de progreso animada
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: SizedBox(
                          height: 3.5,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Container(
                                color: cs.primary.withValues(
                                  alpha: isDark ? 0.18 : 0.14,
                                ),
                              ),
                              TweenAnimationBuilder<double>(
                                tween: Tween<double>(end: progress),
                                duration: const Duration(milliseconds: 280),
                                curve: Curves.easeOutCubic,
                                builder: (context, value, _) {
                                  return FractionallySizedBox(
                                    alignment: Alignment.centerLeft,
                                    widthFactor: value,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: cs.primary,
                                        borderRadius: BorderRadius.circular(
                                          999,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      // Barra de acciones
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          TextButton(
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 4,
                              ),
                              minimumSize: const Size(0, 28),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              foregroundColor: cs.onSurfaceVariant,
                            ),
                            onPressed: () => service.dismissTour(context),
                            child: const Text(
                              'Omitir',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                          Flexible(
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              alignment: WrapAlignment.end,
                              children: [
                                if (!isFirst)
                                  OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      minimumSize: const Size(0, 28),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      side: BorderSide(
                                        color: cs.outlineVariant,
                                      ),
                                    ),
                                    onPressed: () =>
                                        service.previousStep(context),
                                    child: const Text(
                                      'Anterior',
                                      style: TextStyle(fontSize: 12),
                                    ),
                                  ),
                                FilledButton(
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 4,
                                    ),
                                    minimumSize: const Size(0, 28),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  onPressed: () => service.nextStep(context),
                                  child: Text(
                                    primaryLabel,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
