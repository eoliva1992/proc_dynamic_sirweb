import 'package:flutter/material.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';

/// Parsea un color hexadecimal devuelto por Azure DevOps (`#RRGGBB`, `RRGGBB`,
/// `#AARRGGBB` o `AARRGGBB`) a [Color].
Color? parseDevOpsHexColor(String? rawHex) {
  if (rawHex == null || rawHex.trim().isEmpty) return null;
  var clean = rawHex.trim().replaceFirst('#', '');
  if (clean.length == 6) {
    clean = 'FF$clean';
  }
  if (clean.length != 8) return null;
  final value = int.tryParse(clean, radix: 16);
  if (value == null) return null;
  return Color(value);
}

/// Ajusta suavemente la luminancia de un color de estado para mantener
/// contraste legible sobre fondos claros u oscuros sin alterar su tono.
Color adjustDevOpsStateColorForBrightness(Color color, Brightness? brightness) {
  if (brightness == null) return color;
  final hsl = HSLColor.fromColor(color);
  if (brightness == Brightness.light && hsl.lightness > 0.58) {
    return hsl.withLightness(0.46).toColor();
  }
  if (brightness == Brightness.dark && hsl.lightness < 0.42) {
    return hsl.withLightness(0.58).toColor();
  }
  return color;
}

/// Resuelve el color e ícono visual para un estado de Work Item de Azure DevOps.
///
/// Prioridad:
/// 1. [colorOverride] si se provee explícitamente.
/// 2. Color hexadecimal real de [AzureDevOpsWorkItemStateOption.color] buscando
///    primero en [stateOptions] y luego en la caché en memoria de
///    [AzureDevOpsService].
/// 3. Categoría estándar de Azure DevOps (`Completed`, `Resolved`, `InProgress`,
///    `Removed`, `Proposed`).
/// 4. Fallback semántico unificado por palabras clave del nombre del estado.
({Color color, IconData icon}) resolveDevOpsStateStyle(
  String state, {
  List<AzureDevOpsWorkItemStateOption>? stateOptions,
  String? project,
  String? workItemType,
  Brightness? brightness,
  Color? colorOverride,
}) {
  final cleanState = state.trim();
  final lower = cleanState.toLowerCase();

  AzureDevOpsWorkItemStateOption? matchedOption;
  if (cleanState.isNotEmpty &&
      stateOptions != null &&
      stateOptions.isNotEmpty) {
    for (final opt in stateOptions) {
      if (opt.name.trim().toLowerCase() == lower) {
        matchedOption = opt;
        if (parseDevOpsHexColor(opt.color) != null) break;
      }
    }
  }

  if (cleanState.isNotEmpty &&
      (matchedOption == null ||
          parseDevOpsHexColor(matchedOption.color) == null)) {
    final cached = AzureDevOpsService.instance.resolveCachedStateOption(
      cleanState,
      project: project,
      workItemType: workItemType,
    );
    if (cached != null) {
      if (matchedOption == null || parseDevOpsHexColor(cached.color) != null) {
        matchedOption = cached;
      } else if ((matchedOption.category ?? '').trim().isEmpty &&
          (cached.category ?? '').trim().isNotEmpty) {
        matchedOption = cached;
      }
    }
  }

  final icon = _resolveStateIcon(lower, matchedOption?.category);

  if (colorOverride != null) {
    return (color: colorOverride, icon: icon);
  }

  final metadataColor = parseDevOpsHexColor(matchedOption?.color);
  if (metadataColor != null) {
    return (
      color: adjustDevOpsStateColorForBrightness(metadataColor, brightness),
      icon: icon,
    );
  }

  final categoryColor = _colorFromCategory(matchedOption?.category);
  if (categoryColor != null) {
    return (
      color: adjustDevOpsStateColorForBrightness(categoryColor, brightness),
      icon: icon,
    );
  }

  final fallbackColor = _fallbackColorFromName(lower);
  return (
    color: adjustDevOpsStateColorForBrightness(fallbackColor, brightness),
    icon: icon,
  );
}

IconData _resolveStateIcon(String lowerState, String? rawCategory) {
  final cat = (rawCategory ?? '').trim().toLowerCase();
  if (cat == 'completed' || cat == 'resolved') {
    return Icons.check_circle_rounded;
  }
  if (cat == 'inprogress') {
    return Icons.play_circle_filled_rounded;
  }
  if (cat == 'removed') {
    return Icons.block_rounded;
  }
  if (cat == 'proposed') {
    return Icons.radio_button_checked_rounded;
  }

  if (_isCompletedOrResolvedKeyword(lowerState)) {
    return Icons.check_circle_rounded;
  }
  if (_isInProgressKeyword(lowerState)) {
    return Icons.play_circle_filled_rounded;
  }
  if (_isBlockedOrRemovedKeyword(lowerState)) {
    return Icons.block_rounded;
  }
  return Icons.radio_button_checked_rounded;
}

Color? _colorFromCategory(String? rawCategory) {
  switch ((rawCategory ?? '').trim().toLowerCase()) {
    case 'completed':
      return Colors.green;
    case 'resolved':
      return const Color(0xFF2E9E5B);
    case 'inprogress':
      return const Color(0xFF0078D4);
    case 'removed':
      return Colors.redAccent;
    case 'proposed':
      return Colors.blueGrey;
    default:
      return null;
  }
}

Color _fallbackColorFromName(String lower) {
  if (_isCompletedOrResolvedKeyword(lower)) {
    return Colors.green;
  }
  if (_isInProgressKeyword(lower)) {
    return const Color(0xFF0078D4);
  }
  if (_isBlockedOrRemovedKeyword(lower)) {
    return Colors.redAccent;
  }
  if (lower.contains('nuevo') ||
      lower == 'new' ||
      lower.contains('propuest') ||
      lower.contains('proposed')) {
    return Colors.blueGrey;
  }
  return Colors.amber.shade700;
}

bool _isCompletedOrResolvedKeyword(String lower) {
  return lower.contains('hecho') ||
      lower.contains('cerrad') ||
      lower.contains('complet') ||
      lower.contains('done') ||
      lower.contains('closed') ||
      lower.contains('resuelt') ||
      lower.contains('certific') ||
      lower.contains('aprobad');
}

bool _isInProgressKeyword(String lower) {
  return lower.contains('curso') ||
      lower.contains('progres') ||
      lower.contains('activ') ||
      lower.contains('doing') ||
      lower.contains('prueba') ||
      lower.contains('qa') ||
      lower.contains('testing') ||
      lower.contains('desarroll');
}

bool _isBlockedOrRemovedKeyword(String lower) {
  return lower.contains('bloque') ||
      lower.contains('bloq') ||
      lower.contains('rechaz') ||
      lower.contains('reject') ||
      lower.contains('removed') ||
      lower.contains('cancel');
}
