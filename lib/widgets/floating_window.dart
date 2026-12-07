import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;

import '../app_navigator.dart';

// ── Infraestructura de ventanas flotantes ────────────────────────────────────
//
// Versión pública (reutilizable fuera del editor) de la infraestructura que
// usan los modales de consulta del editor (`_editor_float_window.dart`).
//
// Las ventanas se insertan en el overlay raíz en vez de usar `showDialog`, por
// lo que NO hay barrera modal: se pueden mover con el cursor, redimensionar y
// minimizar dejando el resto de la app utilizable.

/// Resuelve el [OverlayState] donde insertar la ventana.
///
/// `Overlay.of()` busca un Overlay **ancestro**, por lo que falla si [context]
/// es el contexto del propio Overlay (p.ej. `rootDialogContext`). En ese caso
/// se recurre al overlay del Navigator raíz.
OverlayState? _resolveOverlay(BuildContext context) {
  // 1. El propio context puede ser el del Overlay (rootDialogContext).
  if (context is StatefulElement && context.state is OverlayState) {
    return context.state as OverlayState;
  }
  // 2. Overlay ancestro (raíz).
  final ancestor = Overlay.maybeOf(context, rootOverlay: true);
  if (ancestor != null) return ancestor;
  // 3. Último recurso: overlay del Navigator raíz de la app.
  return rootNavigatorKey.currentState?.overlay;
}

/// Inserta una ventana flotante en el overlay raíz.
///
/// [builder] recibe el callback para cerrarla. Devuelve ese mismo callback por
/// si el llamador necesita cerrarla programáticamente.
///
/// La ventana aparece y desaparece con la misma animación que el resto de los
/// modales de la app (fundido + escala, `easeOutCubic`); el cierre espera a que
/// termine la transición antes de quitarla del overlay.
VoidCallback showFloatingWindow(
  BuildContext context,
  Widget Function(VoidCallback close) builder, {
  bool animated = true,
  Color? barrierColor,
  bool barrierDismissible = false,
}) {
  final overlay = _resolveOverlay(context);
  if (overlay == null) {
    throw FlutterError(
      'No se encontró un Overlay para montar la ventana flotante. '
      'Verificá que la app tenga un MaterialApp/Navigator activo.',
    );
  }

  late OverlayEntry entry;
  late final OverlayEntry innerEntry;
  var removed = false;
  final animKey = GlobalKey<_FloatingWindowAnimatorState>();

  void remove() {
    if (removed) return;
    removed = true;
    try {
      innerEntry.remove();
      innerEntry.dispose();
    } catch (_) {}
    entry.remove();
  }

  void close() {
    if (removed) return;
    final anim = animKey.currentState;
    if (!animated || anim == null) {
      remove();
      return;
    }
    // Deja correr la animación de salida antes de quitar la entry.
    anim.reverse().whenComplete(remove);
  }

  // Sin `Material` envolvente de pantalla completa: cada ventana pone el suyo
  // sobre su propio rectángulo. Así el resto de la pantalla queda libre y los
  // clics llegan a la app y a las demás ventanas.
  // Se envuelve la ventana en un `Overlay` local:
  // Así los menús contextuales, popups y dropdowns abiertos desde ella
  // se dibujan en este Overlay interno y quedan GARANTIZADAMENTE por delante
  // del marco y contenido de la ventana flotante.
  // La entry interna se crea UNA sola vez (no dentro del builder de `entry`):
  // si se reconstruyera en cada rebuild (p.ej. por cambios de MediaQuery al
  // redimensionar), el Overlay local ignora la nueva lista `initialEntries`
  // tras su primer build, pero la entry vieja podía quedar referenciada en
  // dos lugares a la vez y disparar el error "Duplicate GlobalKeys" sobre
  // `_OverlayEntryWidgetState` al cerrar la ventana.
  innerEntry = OverlayEntry(
    builder: (_) => animated
        ? _FloatingWindowAnimator(
            key: animKey,
            barrierColor: barrierColor,
            onBarrierTap: barrierDismissible ? close : null,
            child: builder(close),
          )
        : builder(close),
  );
  entry = OverlayEntry(builder: (_) => Overlay(initialEntries: [innerEntry]));
  overlay.insert(entry);
  return close;
}

/// Aplica la transición de entrada/salida de las ventanas flotantes.
///
/// Replica la del resto de los modales de la app (ver `showObjectDetails`):
/// fundido + escala de 0.94 a 1 con `easeOutCubic`.
///
/// La barrera opcional sólo se funde (no escala) para que nunca deje bordes
/// sin cubrir durante la animación.
class _FloatingWindowAnimator extends StatefulWidget {
  const _FloatingWindowAnimator({
    super.key,
    required this.child,
    this.barrierColor,
    this.onBarrierTap,
  });

  final Widget child;
  final Color? barrierColor;
  final VoidCallback? onBarrierTap;

  @override
  State<_FloatingWindowAnimator> createState() =>
      _FloatingWindowAnimatorState();
}

class _FloatingWindowAnimatorState extends State<_FloatingWindowAnimator>
    with SingleTickerProviderStateMixin {
  static const _kDuration = Duration(milliseconds: 250);

  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: _kDuration,
    reverseDuration: const Duration(milliseconds: 160),
  );
  late final Animation<double> _opacity = CurvedAnimation(
    parent: _ctrl,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final Animation<double> _scale = Tween<double>(begin: 0.94, end: 1.0)
      .animate(
        CurvedAnimation(
          parent: _ctrl,
          curve: Curves.easeOutBack,
          reverseCurve: Curves.easeInCubic,
        ),
      );
  late final Animation<Offset> _slide =
      Tween<Offset>(begin: const Offset(0, 0.022), end: Offset.zero).animate(
        CurvedAnimation(
          parent: _ctrl,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        ),
      );

  @override
  void initState() {
    super.initState();
    _ctrl.forward();
  }

  /// Corre la animación de salida. El futuro completa al terminar.
  Future<void> reverse() => _ctrl.reverse();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = FadeTransition(
      opacity: _opacity,
      child: SlideTransition(
        position: _slide,
        child: ScaleTransition(scale: _scale, child: widget.child),
      ),
    );
    final barrier = widget.barrierColor;
    if (barrier == null) return content;
    return Stack(
      children: [
        Positioned.fill(
          child: FadeTransition(
            opacity: _opacity,
            child: GestureDetector(
              onTap: widget.onBarrierTap,
              behavior: HitTestBehavior.opaque,
              child: ColoredBox(color: barrier),
            ),
          ),
        ),
        content,
      ],
    );
  }
}

// ── Diálogos sobre ventanas flotantes ────────────────────────────────────────
//
// `showDialog` monta una ruta en el Navigator, que queda POR DEBAJO de las
// entries del overlay raíz donde viven las ventanas flotantes: el diálogo
// quedaría tapado por la ventana que lo abrió. `showFloatingDialog` lo monta
// como una entry más del overlay, por lo que siempre queda por encima.

/// Muestra [builder] como diálogo modal por encima de las ventanas flotantes.
///
/// [builder] recibe el `close` con el que resolver el futuro:
/// `close(true)` / `close()`. Si se descarta con la barrera o con `Esc`, el
/// futuro completa con `null`.
Future<T?> showFloatingDialog<T>(
  BuildContext context,
  Widget Function(BuildContext context, void Function([T? result]) close)
  builder, {
  Color barrierColor = const Color(0x8A000000),
  bool barrierDismissible = true,
  bool animated = true,
}) {
  final overlay = _resolveOverlay(context);
  if (overlay == null) {
    throw FlutterError(
      'No se encontró un Overlay para montar el diálogo flotante. '
      'Verificá que la app tenga un MaterialApp/Navigator activo.',
    );
  }

  final completer = Completer<T?>();
  late final OverlayEntry entry;
  var closed = false;
  var closing = false;
  final animKey = GlobalKey<_FloatingDialogLayerState<T>>();

  void removeEntry([T? result]) {
    if (closed) return;
    closed = true;
    try {
      entry.remove();
      entry.dispose();
    } catch (_) {}
    if (!completer.isCompleted) completer.complete(result);
  }

  void finish([T? result]) {
    if (closed || closing) return;
    final anim = animKey.currentState;
    if (!animated || anim == null) {
      removeEntry(result);
      return;
    }
    closing = true;
    anim.reverse().whenComplete(() => removeEntry(result));
  }

  entry = OverlayEntry(
    builder: (_) => _FloatingDialogLayer<T>(
      key: animKey,
      animated: animated,
      barrierColor: barrierColor,
      barrierDismissible: barrierDismissible,
      onDisposed: () {
        if (!completer.isCompleted) completer.complete(null);
      },
      onEscape: barrierDismissible ? () => finish(null) : null,
      builder: builder,
      close: finish,
    ),
  );

  overlay.insert(entry);
  return completer.future;
}

/// Abre una ventana flotante interactiva (mover, redimensionar, minimizar al
/// dock y maximizar) que además devuelve un `Future<T?>` al cerrarse.
///
/// A diferencia de [showFloatingDialog], NO impone barrera modal para que
/// el usuario pueda minimizarla o moverla libremente y seguir trabajando en
/// otras ventanas.
Future<T?> showFloatingWindowResult<T>(
  BuildContext context,
  Widget Function(BuildContext context, void Function([T? result]) close)
  builder, {
  bool animated = true,
}) {
  final completer = Completer<T?>();
  var resolved = false;
  late final VoidCallback closeWindow;

  void finish([T? result]) {
    if (resolved) return;
    resolved = true;
    closeWindow();
    if (!completer.isCompleted) completer.complete(result);
  }

  closeWindow = showFloatingWindow(
    context,
    (close) => _FloatingWindowResultScope<T>(
      onDisposed: () {
        if (!completer.isCompleted) completer.complete(null);
      },
      builder: (ctx) => builder(ctx, finish),
    ),
    animated: animated,
  );

  return completer.future;
}

class _FloatingWindowResultScope<T> extends StatefulWidget {
  const _FloatingWindowResultScope({
    required this.builder,
    required this.onDisposed,
  });

  final WidgetBuilder builder;
  final VoidCallback onDisposed;

  @override
  State<_FloatingWindowResultScope<T>> createState() =>
      _FloatingWindowResultScopeState<T>();
}

class _FloatingWindowResultScopeState<T>
    extends State<_FloatingWindowResultScope<T>> {
  @override
  void dispose() {
    widget.onDisposed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

class _FloatingDialogLayer<T> extends StatefulWidget {
  const _FloatingDialogLayer({
    super.key,
    required this.builder,
    required this.close,
    required this.onDisposed,
    required this.barrierColor,
    required this.barrierDismissible,
    this.animated = true,
    this.onEscape,
  });

  final Widget Function(BuildContext context, void Function([T? result]) close)
  builder;
  final void Function([T? result]) close;
  final VoidCallback onDisposed;
  final Color barrierColor;
  final bool barrierDismissible;
  final bool animated;
  final VoidCallback? onEscape;

  @override
  State<_FloatingDialogLayer<T>> createState() =>
      _FloatingDialogLayerState<T>();
}

class _FloatingDialogLayerState<T> extends State<_FloatingDialogLayer<T>>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    reverseDuration: const Duration(milliseconds: 150),
    value: widget.animated ? 0.0 : 1.0,
  );
  late final Animation<double> _barrierOpacity = CurvedAnimation(
    parent: _ctrl,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final Animation<double> _contentOpacity = CurvedAnimation(
    parent: _ctrl,
    curve: const Interval(0.05, 1.0, curve: Curves.easeOutCubic),
    reverseCurve: Curves.easeInCubic,
  );
  late final Animation<double> _scale = Tween<double>(begin: 0.94, end: 1.0)
      .animate(
        CurvedAnimation(
          parent: _ctrl,
          curve: Curves.easeOutBack,
          reverseCurve: Curves.easeInCubic,
        ),
      );
  late final Animation<Offset> _slide =
      Tween<Offset>(begin: const Offset(0, 0.025), end: Offset.zero).animate(
        CurvedAnimation(
          parent: _ctrl,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        ),
      );

  @override
  void initState() {
    super.initState();
    if (widget.animated) {
      _ctrl.forward();
    }
  }

  Future<void> reverse() {
    if (!widget.animated || !mounted) return Future<void>.value();
    return _ctrl.reverse();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    widget.onDisposed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onEscape = widget.onEscape;
    return Stack(
      children: [
        Positioned.fill(
          child: FadeTransition(
            opacity: _barrierOpacity,
            child: GestureDetector(
              onTap: widget.barrierDismissible
                  ? () => widget.close(null)
                  : null,
              behavior: HitTestBehavior.opaque,
              child: ColoredBox(color: widget.barrierColor),
            ),
          ),
        ),
        Navigator(
          onGenerateRoute: (_) => PageRouteBuilder(
            opaque: false,
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
            pageBuilder: (innerContext, _, _) {
              Widget child = Center(
                child: FadeTransition(
                  opacity: _contentOpacity,
                  child: SlideTransition(
                    position: _slide,
                    child: ScaleTransition(
                      scale: _scale,
                      child: Builder(
                        builder: (ctx) => widget.builder(ctx, widget.close),
                      ),
                    ),
                  ),
                ),
              );
              if (onEscape != null) {
                child = CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape): onEscape,
                  },
                  child: Focus(autofocus: true, child: child),
                );
              }
              return child;
            },
          ),
        ),
      ],
    );
  }
}

/// Reparte posiciones para las ventanas minimizadas, de modo que no se
/// superpongan entre sí. Se ubican en la esquina inferior DERECHA en forma de dock/cards
/// apiladas ordenadamente de derecha a izquierda, evitando colisionar con
/// [SchemaStatusOverlay] u otros elementos anclados abajo a la izquierda.
class FloatingWindowSlots {
  static final Set<int> _used = <int>{};

  /// Ancho y alto de una ventana minimizada.
  static const double barW = 280;
  static const double barH = 40;
  static const double _gap = 10;
  static const double _margin = 16;

  static int take() {
    var i = 0;
    while (_used.contains(i)) {
      i++;
    }
    _used.add(i);
    return i;
  }

  static void release(int? slot) {
    if (slot != null) _used.remove(slot);
  }

  /// Posición (left, top) de la ventana minimizada [slot] en pantalla.
  /// Se calcula de DERECHA a IZQUIERDA para formar un Dock natural en la esquina inferior derecha.
  static (double, double) offsetFor(int slot, Size screen) {
    final perRow = ((screen.width - _margin * 2) / (barW + _gap)).floor().clamp(
      1,
      12,
    );
    final col = slot % perRow;
    final row = slot ~/ perRow;
    final left = screen.width - _margin - barW - col * (barW + _gap);
    final top = screen.height - _margin - barH - row * (barH + _gap);
    return (
      left.clamp(0.0, (screen.width - barW).clamp(0.0, double.infinity)),
      top.clamp(0.0, (screen.height - barH).clamp(0.0, double.infinity)),
    );
  }
}

/// Dibuja el clásico grip de 3 puntos en la esquina inferior derecha.
class WindowGripPainter extends CustomPainter {
  final Color color;
  const WindowGripPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    const r = 2.0;
    const gap = 5.0;
    for (var i = 0; i < 3; i++) {
      final offset = Offset(
        size.width - gap * i - r,
        size.height - gap * i - r,
      );
      canvas.drawCircle(offset, r, paint);
    }
  }

  @override
  bool shouldRepaint(WindowGripPainter old) => old.color != color;
}

/// Botón de control de ventana (cerrar / minimizar / maximizar) con el mismo
/// look de los headers de la app.
///
/// Por defecto es un botón compacto con esquinas redondeadas. Para una barra de
/// título "nativa" (botones pegados al borde y ocupando todo el alto) usar
/// [WindowButton.titleBar].
class WindowButton extends StatefulWidget {
  const WindowButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.isClose = false,
    this.size = 14,
    this.width = 26,
    this.height = 26,
    this.radius = 5,
  });

  /// Variante para barra de título: ocupa todo el alto disponible y no tiene
  /// esquinas redondeadas, de modo que se pega al borde de la ventana.
  const WindowButton.titleBar({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.isClose = false,
    this.size = 15,
    this.width = 44,
  }) : height = double.infinity,
       radius = 0;

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool isClose;
  final double size;
  final double width;
  final double height;
  final double radius;

  @override
  State<WindowButton> createState() => _WindowButtonState();
}

class _WindowButtonState extends State<WindowButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hoverColor = widget.isClose
        ? const Color(0xFFE81123)
        : (isDark ? const Color(0xFF3A3A3A) : const Color(0xFFE0E0E0));
    final button = AnimatedContainer(
      duration: const Duration(milliseconds: 100),
      width: widget.width,
      height: widget.height.isFinite ? widget.height : null,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _hovered ? hoverColor : Colors.transparent,
        borderRadius: BorderRadius.circular(widget.radius),
      ),
      child: Icon(
        widget.icon,
        size: widget.size,
        color: _hovered && widget.isClose
            ? Colors.white
            : (isDark ? Colors.white70 : Colors.black54),
      ),
    );
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          // En la variante de barra de título el botón se estira al alto del
          // header para que el hover llegue hasta el borde superior.
          child: widget.height.isFinite
              ? button
              : SizedBox(
                  width: widget.width,
                  height: double.infinity,
                  child: button,
                ),
        ),
      ),
    );
  }
}

/// Barra o tarjeta visualmente estilizada y uniforme para representar
/// una ventana minimizada en el dock inferior derecho.
class MinimizedWindowCard extends StatefulWidget {
  const MinimizedWindowCard({
    super.key,
    required this.title,
    required this.icon,
    this.accentColor,
    this.badge,
    this.badgeColor,
    required this.onRestore,
    required this.onClose,
  });

  final String title;
  final IconData icon;
  final Color? accentColor;
  final String? badge;
  final Color? badgeColor;
  final VoidCallback onRestore;
  final VoidCallback onClose;

  @override
  State<MinimizedWindowCard> createState() => _MinimizedWindowCardState();
}

class _MinimizedWindowCardState extends State<MinimizedWindowCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent =
        widget.accentColor ??
        (isDark ? Colors.blue.shade400 : Colors.blue.shade600);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onRestore,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          height: FloatingWindowSlots.barH,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: isDark
                ? (_hovered ? const Color(0xFF2D2D2D) : const Color(0xFF222224))
                : (_hovered ? const Color(0xFFF3F6FA) : Colors.white),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: _hovered
                  ? accent.withValues(alpha: 0.7)
                  : (isDark
                        ? const Color(0xFF38383A)
                        : const Color(0xFFD6DCE5)),
              width: _hovered ? 1.2 : 0.9,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.12),
                blurRadius: _hovered ? 14 : 8,
                offset: Offset(0, _hovered ? 3 : 2),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Icon(widget.icon, size: 14, color: accent),
              ),
              const SizedBox(width: 8),
              if (widget.badge != null && widget.badge!.isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: (widget.badgeColor ?? accent).withValues(
                      alpha: 0.14,
                    ),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    widget.badge!,
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.bold,
                      color: widget.badgeColor ?? accent,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: isDark
                        ? const Color(0xFFE0E0E0)
                        : const Color(0xFF222222),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Tooltip(
                message: 'Restaurar',
                waitDuration: const Duration(milliseconds: 300),
                child: InkWell(
                  onTap: widget.onRestore,
                  borderRadius: BorderRadius.circular(4),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.open_in_new_rounded,
                      size: 14,
                      color: isDark ? Colors.white70 : Colors.black54,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Tooltip(
                message: 'Cerrar',
                waitDuration: const Duration(milliseconds: 300),
                child: InkWell(
                  onTap: widget.onClose,
                  borderRadius: BorderRadius.circular(4),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: isDark ? Colors.white60 : Colors.black45,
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
}
