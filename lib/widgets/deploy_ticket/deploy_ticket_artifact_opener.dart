import 'package:flutter/material.dart';

import '../../models/deploy_ticket_transfer_models.dart';
import '../../providers/procedimientos_provider.dart';
import '../../services/schema_navigation_helper.dart';
import '../app_toast.dart';
import '../schema_object_details_sheet.dart';
import '../source_tab_controller.dart';

/// Categorías de artefactos de un Ticket de Pase que representan objetos
/// Oracle o procedimientos dinámicos abribles directamente desde la app.
const Set<String> kOpenableDeployTicketArtifactCategories = {
  'RN',
  'PROC',
  'FUN',
  'PCK',
  'OBJ',
  'TRG',
};

/// Resuelve el ambiente Oracle contra el que se abrirá un artefacto de un
/// ticket de pase.
///
/// Usa la BD origen configurada en el ticket (`DB`). Si está vacía o nula,
/// hace fallback al ambiente actualmente activo en [procedimientosProvider]
/// (o al parámetro [fallbackAmbiente] en pruebas).
String resolveDeployTicketArtifactAmbiente(
  String? ticketDatabase, {
  String? fallbackAmbiente,
}) {
  final raw = ticketDatabase?.trim() ?? '';
  if (raw.isNotEmpty) {
    return normalizeDeployTicketAmbiente(raw);
  }
  final fallback = (fallbackAmbiente ?? procedimientosProvider.ambiente).trim();
  if (fallback.isNotEmpty) {
    return normalizeDeployTicketAmbiente(fallback);
  }
  return 'Desa';
}

/// Normaliza el nombre de un artefacto registrado en un ticket de pase para
/// consultarlo en Oracle o en el editor de procedimientos dinámicos.
///
/// - Recorta espacios y comillas dobles.
/// - Elimina la extensión `.sql` si fue ingresada por error o al importar.
/// - Si viene cualificado (`OWNER.OBJETO`), extrae el nombre del objeto.
/// - Convierte a mayúsculas.
String normalizeDeployTicketArtifactName(String rawName) {
  var clean = rawName.trim().replaceAll('"', '');
  if (clean.isEmpty) return '';

  if (clean.toLowerCase().endsWith('.sql')) {
    clean = clean.substring(0, clean.length - 4).trim();
  }

  final dotIdx = clean.lastIndexOf('.');
  if (dotIdx >= 0 && dotIdx < clean.length - 1) {
    clean = clean.substring(dotIdx + 1).trim();
  }

  return clean.toUpperCase();
}

/// Indica si [categoria] corresponde a un artefacto de código/esquema que
/// puede abrirse con [openDeployTicketArtifact].
bool canOpenDeployTicketArtifact(String categoria) {
  return kOpenableDeployTicketArtifactCategories.contains(
    categoria.trim().toUpperCase(),
  );
}

/// Mapea una categoría de ticket de pase al tipo de objeto Oracle por defecto
/// para [showObjectDetails]. Devuelve `null` para categorías que no son objetos
/// de esquema (`RN`, `SQL`, `RSQL`, `BLK`).
String? defaultOracleObjectTypeForDeployCategory(String categoria) {
  return switch (categoria.trim().toUpperCase()) {
    'PROC' => 'PROCEDURE',
    'FUN' => 'FUNCTION',
    'PCK' => 'PACKAGE',
    'OBJ' => 'TYPE',
    'TRG' => 'TRIGGER',
    _ => null,
  };
}

/// Abre un artefacto de un ticket de pase desde cualquier vista (browser,
/// editor de ficha, orden de ejecución o diálogo de transferencia):
///
/// - `RN` → abre el procedimiento dinámico en una pestaña del editor principal
///   mediante [DynamicProcedureTabController].
/// - `PROC`, `FUN`, `PCK`, `TRG` → abre el modal de detalles [showObjectDetails]
///   por encima de las ventanas flotantes.
/// - `OBJ` → intenta resolver el tipo real en metadata (`TYPE`, `TABLE`, `VIEW`)
///   con fallback a `TYPE`, y abre [showObjectDetails].
Future<void> openDeployTicketArtifact(
  BuildContext context, {
  required String categoria,
  required String nombre,
  String? ticketDatabase,
}) async {
  final cat = categoria.trim().toUpperCase();
  final cleanName = normalizeDeployTicketArtifactName(nombre);
  if (cleanName.isEmpty) return;

  final ambiente = resolveDeployTicketArtifactAmbiente(ticketDatabase);

  if (cat == 'RN') {
    final openTab = DynamicProcedureTabController.openTabOf(context);
    if (openTab == null) {
      AppToast.info('No se pudo abrir la regla de negocio "$cleanName".');
      return;
    }
    openTab(cdProcedimiento: cleanName, ambiente: ambiente);
    AppToast.info('Abriendo $cleanName en pestaña ($ambiente)');
    return;
  }

  var objectType = defaultOracleObjectTypeForDeployCategory(cat);
  if (objectType == null) return;

  var resolvedName = cleanName;
  if (cat == 'OBJ') {
    final match = await resolveSchemaDefinition(cleanName, ambiente: ambiente);
    if (!context.mounted) return;
    if (match != null) {
      resolvedName = match.name;
      objectType = match.objectType;
    }
  }

  if (!context.mounted) return;
  await showObjectDetails(
    context,
    name: resolvedName,
    type: objectType,
    ambiente: ambiente,
  );
}
