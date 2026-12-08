import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/main.dart';
import 'package:proc_dynamic_sirweb/widgets/_editor_themes.dart';

void main() {
  group('Contraste WCAG AA en todos los temas de kEditorThemes', () {
    for (final meta in kEditorThemes) {
      test(
        '${meta.id} (${meta.isDark ? "dark" : "light"}) cumple ratios de contraste',
        () {
          final theme = ProcDynamicApp.buildThemeFor(meta.id);
          final cs = theme.colorScheme;

          void checkRatio(
            String label,
            Color fg,
            Color bg, {
            double min = 4.5,
          }) {
            final ratio = AppPalette.contrastRatio(fg, bg);
            expect(
              ratio,
              greaterThanOrEqualTo(min),
              reason:
                  '[${meta.id}] $label tiene ratio ${ratio.toStringAsFixed(2)} (< $min): '
                  'fg=${fg.toARGB32().toRadixString(16)} bg=${bg.toARGB32().toRadixString(16)}',
            );
          }

          // Roles principales de botones y contenedores
          checkRatio('onPrimary / primary', cs.onPrimary, cs.primary, min: 3.0);
          checkRatio(
            'onPrimaryContainer / primaryContainer',
            cs.onPrimaryContainer,
            cs.primaryContainer,
          );
          checkRatio(
            'onSecondary / secondary',
            cs.onSecondary,
            cs.secondary,
            min: 3.0,
          );
          checkRatio(
            'onSecondaryContainer / secondaryContainer',
            cs.onSecondaryContainer,
            cs.secondaryContainer,
          );
          checkRatio(
            'onTertiary / tertiary',
            cs.onTertiary,
            cs.tertiary,
            min: 3.0,
          );
          checkRatio(
            'onTertiaryContainer / tertiaryContainer',
            cs.onTertiaryContainer,
            cs.tertiaryContainer,
          );

          // Errores
          checkRatio('onError / error', cs.onError, cs.error);
          checkRatio(
            'onErrorContainer / errorContainer',
            cs.onErrorContainer,
            cs.errorContainer,
          );

          // Superficies y texto secundario
          checkRatio('onSurface / surface', cs.onSurface, cs.surface);
          checkRatio(
            'onSurface / scaffoldBg',
            cs.onSurface,
            theme.scaffoldBackgroundColor,
          );
          checkRatio(
            'onSurface / surfaceContainerHigh',
            cs.onSurface,
            cs.surfaceContainerHigh,
          );
          checkRatio(
            'onSurfaceVariant / surface',
            cs.onSurfaceVariant,
            cs.surface,
          );
          checkRatio(
            'onSurfaceVariant / scaffoldBg',
            cs.onSurfaceVariant,
            theme.scaffoldBackgroundColor,
          );

          // Temas de botones globales
          final outlinedFg = theme.outlinedButtonTheme.style?.foregroundColor
              ?.resolve(const <WidgetState>{});
          expect(
            outlinedFg,
            isNotNull,
            reason: '[${meta.id}] outlinedButtonTheme fg',
          );
          checkRatio('OutlinedButton fg / surface', outlinedFg!, cs.surface);

          final textBtnFg = theme.textButtonTheme.style?.foregroundColor
              ?.resolve(const <WidgetState>{});
          expect(
            textBtnFg,
            isNotNull,
            reason: '[${meta.id}] textButtonTheme fg',
          );
          checkRatio('TextButton fg / surface', textBtnFg!, cs.surface);

          final elevatedBg = theme.elevatedButtonTheme.style?.backgroundColor
              ?.resolve(const <WidgetState>{});
          final elevatedFg = theme.elevatedButtonTheme.style?.foregroundColor
              ?.resolve(const <WidgetState>{});
          expect(elevatedBg, isNotNull);
          expect(elevatedFg, isNotNull);
          checkRatio('ElevatedButton fg / bg', elevatedFg!, elevatedBg!);

          // Chips
          final chipLabel = theme.chipTheme.labelStyle?.color;
          final chipBg = theme.chipTheme.backgroundColor;
          expect(chipLabel, isNotNull);
          expect(chipBg, isNotNull);
          checkRatio('Chip label / bg', chipLabel!, chipBg!);
        },
      );
    }
  });

  testWidgets(
    'Botones y chips renderizan con foreground de alto contraste en temas oscuros clave',
    (tester) async {
      for (final themeId in ['oracle-dark', 'monokai', 'dracula', 'hc-black']) {
        final theme = ProcDynamicApp.buildThemeFor(themeId);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Wrap(
                spacing: 8,
                children: [
                  FilledButton(onPressed: () {}, child: const Text('Filled')),
                  FilledButton.tonal(
                    onPressed: () {},
                    child: const Text('Tonal'),
                  ),
                  OutlinedButton(
                    onPressed: () {},
                    child: const Text('Outlined'),
                  ),
                  TextButton(onPressed: () {}, child: const Text('Text')),
                  ElevatedButton(
                    onPressed: () {},
                    child: const Text('Elevated'),
                  ),
                  FilterChip(
                    label: const Text('ChipOff'),
                    selected: false,
                    onSelected: (_) {},
                  ),
                  FilterChip(
                    label: const Text('ChipOn'),
                    selected: true,
                    onSelected: (_) {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Filled'), findsOneWidget);
        expect(find.text('Tonal'), findsOneWidget);
        expect(find.text('Outlined'), findsOneWidget);
        expect(find.text('Text'), findsOneWidget);
        expect(find.text('Elevated'), findsOneWidget);
        expect(find.text('ChipOff'), findsOneWidget);
        expect(find.text('ChipOn'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Verificar que FilledButton.tonal usa onSecondaryContainer (texto claro
        // sobre secondaryContainer oscuro) y NO cs.onPrimary (que puede ser negro).
        final tonalText = tester.element(find.text('Tonal'));
        final tonalFg = DefaultTextStyle.of(tonalText).style.color!;
        final tonalRatio = AppPalette.contrastRatio(
          tonalFg,
          theme.colorScheme.secondaryContainer,
        );
        expect(
          tonalRatio,
          greaterThanOrEqualTo(4.5),
          reason:
              '[$themeId] FilledButton.tonal fg=${tonalFg.toARGB32().toRadixString(16)} '
              'sobre secondaryContainer=${theme.colorScheme.secondaryContainer.toARGB32().toRadixString(16)} '
              'tiene ratio ${tonalRatio.toStringAsFixed(2)} (< 4.5)',
        );

        // Verificar que FilledButton normal usa texto con contraste sobre cs.primary
        final filledText = tester.element(find.text('Filled'));
        final filledFg = DefaultTextStyle.of(filledText).style.color!;
        final filledRatio = AppPalette.contrastRatio(
          filledFg,
          theme.colorScheme.primary,
        );
        expect(
          filledRatio,
          greaterThanOrEqualTo(4.5),
          reason:
              '[$themeId] FilledButton fg=${filledFg.toARGB32().toRadixString(16)} '
              'sobre primary=${theme.colorScheme.primary.toARGB32().toRadixString(16)} '
              'tiene ratio ${filledRatio.toStringAsFixed(2)} (< 4.5)',
        );
      }
    },
  );
}
