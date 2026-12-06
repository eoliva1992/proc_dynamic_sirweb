import 'dart:io';
import 'dart:typed_data';

/// Imagen leída desde el portapapeles del sistema operativo.
class ClipboardImagePayload {
  final String fileName;
  final Uint8List bytes;

  const ClipboardImagePayload({required this.fileName, required this.bytes});
}

/// Servicio ligero para leer imágenes del portapapeles en Windows (capturas de
/// pantalla o imágenes copiadas) sin agregar plugins nativos adicionales.
///
/// Usa PowerShell con `System.Windows.Forms.Clipboard.GetImage()` exportando a
/// un archivo PNG temporal en [Directory.systemTemp]. En plataformas no Windows
/// o cuando el portapapeles no contiene una imagen retorna `null`.
class ClipboardImageService {
  ClipboardImageService._();

  static Future<ClipboardImagePayload?> Function()? _testReader;

  /// Permite inyectar un lector determinístico en pruebas unitarias / widget.
  static void setImageReaderForTesting(
    Future<ClipboardImagePayload?> Function()? reader,
  ) {
    _testReader = reader;
  }

  /// Genera un nombre único sugerido para una imagen pegada.
  static String defaultFileName([DateTime? now]) {
    final dt = now ?? DateTime.now();
    String p2(int n) => n.toString().padLeft(2, '0');
    return 'captura_${dt.year}${p2(dt.month)}${p2(dt.day)}_${p2(dt.hour)}${p2(dt.minute)}${p2(dt.second)}.png';
  }

  /// Intenta leer una imagen del portapapeles. Retorna `null` si el
  /// portapapeles no contiene una imagen o si la operación falla.
  static Future<ClipboardImagePayload?> readImage() async {
    if (_testReader != null) {
      return _testReader!();
    }
    if (!Platform.isWindows) return null;

    final stamp = DateTime.now().microsecondsSinceEpoch;
    final tempFile = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}sirweb_clip_$stamp.png',
    );
    final escapedPath = tempFile.path.replaceAll("'", "''");
    final script =
        "Add-Type -AssemblyName System.Windows.Forms; "
        "Add-Type -AssemblyName System.Drawing; "
        "if ([System.Windows.Forms.Clipboard]::ContainsImage()) { "
        "\$img = [System.Windows.Forms.Clipboard]::GetImage(); "
        "if (\$img -ne \$null) { "
        "\$img.Save('$escapedPath', [System.Drawing.Imaging.ImageFormat]::Png); "
        "\$img.Dispose(); "
        "Write-Output 'OK'; "
        "} "
        "}";

    try {
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-STA',
        '-WindowStyle',
        'Hidden',
        '-Command',
        script,
      ]).timeout(const Duration(seconds: 4));

      if (result.exitCode != 0) return null;
      if (!await tempFile.exists()) return null;
      final bytes = await tempFile.readAsBytes();
      if (bytes.isEmpty) return null;
      return ClipboardImagePayload(fileName: defaultFileName(), bytes: bytes);
    } catch (_) {
      return null;
    } finally {
      try {
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
      } catch (_) {}
    }
  }
}
