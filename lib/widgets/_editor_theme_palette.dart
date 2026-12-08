import 'package:flutter/material.dart';

/// Paleta Material de un tema de la aplicación.
///
/// Es la fuente de verdad para construir el [ThemeData] de Flutter: cada tema
/// del editor (Monaco) lleva asociada una de estas paletas para que el color
/// llegue a TODA la UI, no solo al área de código.
@immutable
class AppPalette {
  // Acentos
  final Color primary;
  final Color onPrimary;
  final Color secondary;
  final Color tertiary;

  // Superficies
  final Color scaffoldBg;
  final Color surface;
  final Color surfaceContainer;
  final Color surfaceContainerLow;
  final Color surfaceContainerHigh;
  final Color surfaceContainerHighest;

  // Texto y bordes
  final Color onSurface;
  final Color onSurfaceVariant;
  final Color outline;
  final Color outlineVariant;

  // AppBar
  final Color appBarBg;
  final Color onAppBar;

  const AppPalette({
    required this.primary,
    required this.onPrimary,
    required this.secondary,
    required this.tertiary,
    required this.scaffoldBg,
    required this.surface,
    required this.surfaceContainer,
    required this.surfaceContainerLow,
    required this.surfaceContainerHigh,
    required this.surfaceContainerHighest,
    required this.onSurface,
    required this.onSurfaceVariant,
    required this.outline,
    required this.outlineVariant,
    required this.appBarBg,
    required this.onAppBar,
  });

  /// Construye una paleta completa a partir de un puñado de colores base.
  ///
  /// Los tonos intermedios (`surfaceContainerHigh/Highest`, `outlineVariant`,
  /// `onPrimary`, `onAppBar`) se derivan automáticamente salvo que se indiquen.
  factory AppPalette.from({
    required Color primary,
    required Color background,
    required Color surface,
    required Color elevated,
    required Color onSurface,
    required Color onSurfaceVariant,
    required Color outline,
    required bool isDark,
    Color? onPrimary,
    Color? secondary,
    Color? tertiary,
    Color? outlineVariant,
    Color? appBarBg,
    Color? onAppBar,
  }) {
    final bar =
        appBarBg ??
        (isDark
            ? Color.lerp(background, Colors.black, 0.35)!
            : Color.lerp(background, Colors.black, 0.07)!);
    final effectiveSurfaceContainerHigh = Color.lerp(
      elevated,
      onSurface,
      0.07,
    )!;
    final effectiveSurfaceContainerHighest = Color.lerp(
      elevated,
      onSurface,
      0.14,
    )!;
    final effectiveOnSurfaceVariant = ensureMinContrast(
      onSurfaceVariant,
      against: [surface, background, elevated],
      toward: onSurface,
      minRatio: 4.5,
    );
    return AppPalette(
      primary: primary,
      onPrimary: onPrimary ?? contrastOn(primary),
      secondary: secondary ?? primary,
      tertiary: tertiary ?? secondary ?? primary,
      scaffoldBg: background,
      surface: surface,
      surfaceContainer: elevated,
      surfaceContainerLow: background,
      surfaceContainerHigh: effectiveSurfaceContainerHigh,
      surfaceContainerHighest: effectiveSurfaceContainerHighest,
      onSurface: onSurface,
      onSurfaceVariant: effectiveOnSurfaceVariant,
      outline: outline,
      outlineVariant: outlineVariant ?? Color.lerp(outline, background, 0.55)!,
      onAppBar: onAppBar ?? contrastOn(bar),
      appBarBg: bar,
    );
  }

  /// Ratio de contraste WCAG 2.1 entre dos colores opacos (1.0 .. 21.0).
  static double contrastRatio(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    final lighter = la > lb ? la : lb;
    final darker = la > lb ? lb : la;
    return (lighter + 0.05) / (darker + 0.05);
  }

  /// Ajusta [foreground] mezclándolo gradualmente hacia [toward] hasta alcanzar
  /// [minRatio] contra todos los colores de fondo en [against].
  static Color ensureMinContrast(
    Color foreground, {
    required List<Color> against,
    required Color toward,
    double minRatio = 4.5,
  }) {
    bool passes(Color c) =>
        against.every((bg) => contrastRatio(c, bg) >= minRatio);
    if (passes(foreground)) return foreground;
    var candidate = foreground;
    for (var step = 1; step <= 20; step++) {
      candidate = Color.lerp(foreground, toward, step / 20.0)!;
      if (passes(candidate)) return candidate;
    }
    return candidate;
  }

  /// Blanco o negro oscuro según cuál ofrece mayor ratio de contraste WCAG
  /// sobre [c].
  ///
  /// Compara directamente `contrastRatio(Colors.white, c)` contra
  /// `contrastRatio(Color(0xFF1A1A1A), c)` en lugar de usar un umbral fijo
  /// contra negro puro (`#000000`), evitando elegir texto oscuro sobre azules
  /// medios como `#0078D4` donde blanco logra 4.53:1 vs 3.84:1 del oscuro.
  static Color contrastOn(Color c) {
    const dark = Color(0xFF1A1A1A);
    return contrastRatio(Colors.white, c) >= contrastRatio(dark, c)
        ? Colors.white
        : dark;
  }
}
