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
  ///
  /// Soporta en orden de prioridad:
  /// 1. Stream `'PNG'` (`Clipboard.ContainsData('PNG')` — usado por Snipping
  ///    Tool, navegadores y Teams; conserva transparencia y evita fallos de DIB).
  /// 2. Imagen bitmap/DIB estándar (`Clipboard.ContainsImage()`).
  /// 3. Archivo de imagen copiado desde el Explorador (`CF_HDROP` /
  ///    `ContainsFileDropList()`).
  ///
  /// Reintenta hasta 3 veces si otra aplicación mantiene momentáneamente
  /// bloqueado el portapapeles de Windows.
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
        "\$ErrorActionPreference = 'Stop'; "
        "Add-Type -AssemblyName System.Windows.Forms; "
        "Add-Type -AssemblyName System.Drawing; "
        "\$saved = \$false; "
        "\$origName = ''; "
        "for (\$attempt = 0; \$attempt -lt 3 -and -not \$saved; \$attempt++) { "
        "  try { "
        "    if ([System.Windows.Forms.Clipboard]::ContainsData('PNG')) { "
        "      \$data = [System.Windows.Forms.Clipboard]::GetData('PNG'); "
        "      if (\$data -is [System.IO.MemoryStream]) { "
        "        [System.IO.File]::WriteAllBytes('$escapedPath', \$data.ToArray()); "
        "        \$data.Dispose(); "
        "        \$saved = \$true; "
        "      } elseif (\$data -is [byte[]]) { "
        "        [System.IO.File]::WriteAllBytes('$escapedPath', \$data); "
        "        \$saved = \$true; "
        "      } "
        "    } "
        "    if (-not \$saved -and [System.Windows.Forms.Clipboard]::ContainsImage()) { "
        "      \$img = [System.Windows.Forms.Clipboard]::GetImage(); "
        "      if (\$img -ne \$null) { "
        "        try { "
        "          \$img.Save('$escapedPath', [System.Drawing.Imaging.ImageFormat]::Png); "
        "          \$saved = \$true; "
        "        } finally { \$img.Dispose(); } "
        "      } "
        "    } "
        "    if (-not \$saved -and [System.Windows.Forms.Clipboard]::ContainsFileDropList()) { "
        "      \$files = [System.Windows.Forms.Clipboard]::GetFileDropList(); "
        "      foreach (\$f in \$files) { "
        "        \$ext = [System.IO.Path]::GetExtension(\$f).ToLowerInvariant(); "
        "        if (@('.png','.jpg','.jpeg','.gif','.webp','.bmp') -contains \$ext -and [System.IO.File]::Exists(\$f)) { "
        "          [System.IO.File]::Copy(\$f, '$escapedPath', \$true); "
        "          \$origName = [System.IO.Path]::GetFileName(\$f); "
        "          \$saved = \$true; "
        "          break; "
        "        } "
        "      } "
        "    } "
        "    if (-not \$saved) { break; } "
        "  } catch { "
        "    Start-Sleep -Milliseconds 80; "
        "  } "
        "} "
        "if (\$saved) { Write-Output ('OK:' + \$origName); }";

    try {
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-STA',
        '-WindowStyle',
        'Hidden',
        '-Command',
        script,
      ]).timeout(const Duration(seconds: 10));

      if (result.exitCode != 0) return null;
      if (!await tempFile.exists()) return null;
      final bytes = await tempFile.readAsBytes();
      if (bytes.isEmpty) return null;

      String fileName = defaultFileName();
      final stdoutStr = (result.stdout ?? '').toString().trim();
      for (final line in stdoutStr.split(RegExp(r'[\r\n]+'))) {
        if (line.startsWith('OK:')) {
          final parsedName = line.substring(3).trim();
          if (parsedName.isNotEmpty) {
            fileName = parsedName;
          }
          break;
        }
      }

      return ClipboardImagePayload(fileName: fileName, bytes: bytes);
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
