import 'deploy_ticket.dart';

/// Ambientes no productivos permitidos como destino de transferencia desde
/// una Ficha de Pase. `Prod` queda explícitamente excluido por seguridad.
const List<String> kNonProdTransferAmbientes = [
  'Desa',
  'Demo',
  'QA',
  'Replica',
];

/// Normaliza el nombre de ambiente almacenado en una Ficha de Pase (p. ej.
/// `DESA`, `qa`, `DEMO`, `REPLICA`, `PROD`) al nombre canónico usado por
/// `AmbienteSelector` y los servicios del backend.
String normalizeDeployTicketAmbiente(String? raw) {
  final clean = (raw ?? '').trim().toLowerCase();
  return switch (clean) {
    'desa' || 'dev' || 'desarrollo' => 'Desa',
    'demo' => 'Demo',
    'qa' => 'QA',
    'replica' || 'réplica' => 'Replica',
    'prod' || 'produccion' || 'producción' => 'Prod',
    _ => 'Desa',
  };
}

/// Devuelve `true` si [ambiente] corresponde a Producción.
bool isProductionAmbiente(String? ambiente) {
  final clean = (ambiente ?? '').trim().toLowerCase();
  return clean == 'prod' || clean == 'produccion' || clean == 'producción';
}

/// Alias conveniente usado por el servicio y pruebas.
bool isProdAmbiente(String? ambiente) => isProductionAmbiente(ambiente);

/// Categorías de artefactos soportadas en una Ficha de Pase para transferir
/// hacia otras bases de datos.
const List<String> kDeployTicketTransferCategories = [
  'RN',
  'PROC',
  'FUN',
  'PCK',
  'OBJ',
  'TRG',
  'SQL',
  'RSQL',
  'BLK',
];

/// Etiqueta legible para mostrar cada categoría en la UI.
String deployTicketCategoryLabel(String categoria) {
  return switch (categoria.toUpperCase()) {
    'RN' => 'Regla de Negocio',
    'PROC' => 'Procedimiento',
    'FUN' => 'Función',
    'PCK' => 'Paquete',
    'OBJ' => 'Objeto / Type',
    'TRG' => 'Trigger',
    'SQL' => 'Script SQL',
    'RSQL' => 'Reverse SQL (.yaml)',
    'BLK' => 'Bloque Lógico',
    _ => categoria,
  };
}

/// Artefacto seleccionable extraído de una [DeployTicket] para ser transferido
/// hacia una o más bases de datos destino.
class DeployTicketTransferArtifact {
  final String id;
  final String categoria;
  final String nombre;
  final int nuOrden;

  /// Contenido inline del script para `SQL`, `RSQL` (`.yaml`) y `BLK`.
  final String? scriptContent;

  const DeployTicketTransferArtifact({
    required this.id,
    required this.categoria,
    required this.nombre,
    required this.nuOrden,
    this.scriptContent,
  });

  /// Indica si el artefacto es un script/bloque almacenado en la ficha
  /// (`SQL`, `RSQL`, `BLK`) en lugar de un objeto leído desde la BD origen.
  bool get isInlineScript =>
      categoria == 'SQL' || categoria == 'RSQL' || categoria == 'BLK';

  /// Alias conveniente de [isInlineScript].
  bool get isScript => isInlineScript;

  /// Indica si el artefacto es un objeto de esquema Oracle (`PROC`, `FUN`,
  /// `PCK`, `OBJ`, `TRG`).
  bool get isSchemaObject =>
      categoria == 'PROC' ||
      categoria == 'FUN' ||
      categoria == 'PCK' ||
      categoria == 'OBJ' ||
      categoria == 'TRG';

  /// Tipo de objeto Oracle (`PROCEDURE`, `FUNCTION`, `PACKAGE`, `TYPE`,
  /// `TRIGGER`) si [isSchemaObject] es `true`.
  String? get oracleObjectType => switch (categoria) {
    'PROC' => 'PROCEDURE',
    'FUN' => 'FUNCTION',
    'PCK' => 'PACKAGE',
    'OBJ' => 'TYPE',
    'TRG' => 'TRIGGER',
    _ => null,
  };

  @override
  bool operator ==(Object other) =>
      other is DeployTicketTransferArtifact && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// Construye la lista ordenada de artefactos transferibles de una
/// [DeployTicket], respetando `ticket.resolvedExecutionOrder()` y deduplicando
/// archivos `RSQL` (`.yaml`) que estuvieran divididos en varias partes
/// (`splitPart`).
List<DeployTicketTransferArtifact> buildTransferArtifactsFromTicket(
  DeployTicket ticket,
) {
  final sqlByNorm = <String, DeployTicketScript>{
    for (final s in ticket.sql)
      DeployTicketOrderItem.normalizeNameForIdentity('SQL', s.nombre): s,
  };
  final rsqlByNorm = <String, DeployTicketScript>{
    for (final s in ticket.reverseSql)
      DeployTicketOrderItem.normalizeNameForIdentity('RSQL', s.nombre): s,
  };
  final blkByNorm = <String, DeployTicketScript>{
    for (final s in ticket.bloqueLogico)
      DeployTicketOrderItem.normalizeNameForIdentity('BLK', s.nombre): s,
  };

  final seenBaseKeys = <String>{};
  final artifacts = <DeployTicketTransferArtifact>[];

  for (final orderItem in ticket.resolvedExecutionOrder()) {
    final cat = orderItem.categoria.trim().toUpperCase();
    final name = orderItem.nombre.trim();
    if (cat.isEmpty || name.isEmpty) continue;
    if (!kDeployTicketTransferCategories.contains(cat)) continue;

    final baseKey = orderItem.baseIdentityKey;
    if (!seenBaseKeys.add(baseKey)) continue;

    String? content;
    final normName = DeployTicketOrderItem.normalizeNameForIdentity(cat, name);
    if (cat == 'SQL') {
      content = sqlByNorm[normName]?.contenido;
    } else if (cat == 'RSQL') {
      content = rsqlByNorm[normName]?.contenido;
    } else if (cat == 'BLK') {
      content = blkByNorm[normName]?.contenido;
    }

    artifacts.add(
      DeployTicketTransferArtifact(
        id: baseKey,
        categoria: cat,
        nombre: name,
        nuOrden: artifacts.length + 1,
        scriptContent: content,
      ),
    );
  }

  return artifacts;
}

/// Estado de transferencia de un par `(artefacto, ambiente destino)`.
enum DeployTicketTransferStatus { pending, running, success, error, skipped }

/// Resultado individual de transferir un [DeployTicketTransferArtifact] a un
/// [targetAmbiente].
class DeployTicketTransferResult {
  final DeployTicketTransferArtifact artifact;
  final String targetAmbiente;
  final DeployTicketTransferStatus status;
  final String? message;
  final int statementsExecuted;
  final Duration? duration;

  const DeployTicketTransferResult({
    required this.artifact,
    required this.targetAmbiente,
    required this.status,
    this.message,
    this.statementsExecuted = 0,
    this.duration,
  });

  String get key => '${artifact.id}|$targetAmbiente';

  DeployTicketTransferResult copyWith({
    DeployTicketTransferStatus? status,
    String? message,
    int? statementsExecuted,
    Duration? duration,
  }) => DeployTicketTransferResult(
    artifact: artifact,
    targetAmbiente: targetAmbiente,
    status: status ?? this.status,
    message: message ?? this.message,
    statementsExecuted: statementsExecuted ?? this.statementsExecuted,
    duration: duration ?? this.duration,
  );
}
