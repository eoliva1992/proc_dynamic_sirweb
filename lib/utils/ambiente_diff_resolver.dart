/// Resuelve el ambiente de lectura utilizado en comparaciones (diff) cuando
/// el ambiente objetivo apunta a Producción.
///
/// En Producción el usuario no dispone de permisos de lectura para paquetes y
/// otros objetos de BD; en su lugar se consulta `Replica` (actualizada desde
/// Producción dos veces al día). Esta redirección aplica **únicamente a
/// consultas de lectura de diff** y nunca a operaciones de escritura o
/// compilación.
class AmbienteDiffResolver {
  AmbienteDiffResolver._();

  /// Nombre canónico del ambiente de réplica de Producción.
  static const String replicaAmbiente = 'Replica';

  /// Indica si [ambiente] corresponde a Producción (`Prod`, `PROD`,
  /// `Produccion`, `Producción`, ignorando mayúsculas y espacios).
  static bool isProdAmbiente(String? ambiente) {
    final normalized = (ambiente ?? '').trim().toLowerCase().replaceAll(
      'ó',
      'o',
    );
    return normalized == 'prod' || normalized == 'produccion';
  }

  /// Devuelve `'Replica'` cuando [ambiente] apunta a Producción; en cualquier
  /// otro caso devuelve [ambiente] sin espacios laterales.
  static String resolveReadAmbienteForDiff(String ambiente) {
    final trimmed = ambiente.trim();
    if (isProdAmbiente(trimmed)) return replicaAmbiente;
    return trimmed;
  }

  /// Etiqueta corta para botones / pestañas de diff (ej. `vs Replica (Prod)` o
  /// `vs QA`).
  static String formatDiffTargetShortLabel(String? requestedAmbiente) {
    final trimmed = (requestedAmbiente ?? '').trim();
    if (trimmed.isEmpty) return '';
    if (isProdAmbiente(trimmed)) {
      return 'vs $replicaAmbiente (Prod)';
    }
    return 'vs $trimmed';
  }

  /// Etiqueta de columna de diff para el ambiente de referencia.
  static String formatDiffColumnLabel(
    String requestedAmbiente, {
    String suffix = 'actual',
  }) {
    final trimmed = requestedAmbiente.trim();
    if (isProdAmbiente(trimmed)) {
      return '$replicaAmbiente (ref. $trimmed)';
    }
    return '$trimmed ($suffix)';
  }

  /// Nota informativa que se muestra en la UI cuando una lectura de diff para
  /// Producción se redirigió a `Replica`. Devuelve `null` si no aplica.
  static String? replicaFallbackInfoNote(String? requestedAmbiente) {
    if (!isProdAmbiente(requestedAmbiente)) return null;
    return 'Lectura vía $replicaAmbiente (act. 2x/día desde Prod)';
  }
}
