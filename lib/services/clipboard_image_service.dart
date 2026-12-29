import 'dart:io';

import 'package:flutter/services.dart';

/// Imagen leída desde el portapapeles del sistema operativo.
class ClipboardImagePayload {
  final String fileName;
  final Uint8List bytes;

  const ClipboardImagePayload({required this.fileName, required this.bytes});
}

/// Error controlado al leer una imagen desde el portapapeles (por ejemplo,
/// cuando la imagen supera el tamaño máximo permitido).
class ClipboardImageException implements Exception {
  final String code;
  final String message;

  const ClipboardImageException({required this.code, required this.message});

  @override
  String toString() => message;
}

/// Servicio para detectar y leer imágenes del portapapeles en Windows
/// (capturas de pantalla, imágenes copiadas de navegadores/Teams o archivos de
/// imagen copiados desde el Explorador) usando el canal nativo Win32
/// `sirweb/clipboard_image` sin lanzar PowerShell ni crear archivos temporales.
class ClipboardImageService {
  ClipboardImageService._();

  static const MethodChannel _channel = MethodChannel('sirweb/clipboard_image');

  static Future<ClipboardImagePayload?> Function()? _testReader;
  static Future<bool> Function()? _testHasImageReader;

  /// Permite inyectar un lector determinístico de imágenes en pruebas.
  static void setImageReaderForTesting(
    Future<ClipboardImagePayload?> Function()? reader,
  ) {
    _testReader = reader;
  }

  /// Permite inyectar una detección determinística de `hasImage()` en pruebas.
  static void setHasImageReaderForTesting(Future<bool> Function()? reader) {
    _testHasImageReader = reader;
  }

  /// Genera un nombre único sugerido para una imagen pegada.
  static String defaultFileName([DateTime? now]) {
    final dt = now ?? DateTime.now();
    String p2(int n) => n.toString().padLeft(2, '0');
    return 'captura_${dt.year}${p2(dt.month)}${p2(dt.day)}_${p2(dt.hour)}${p2(dt.minute)}${p2(dt.second)}.png';
  }

  /// Verifica de forma instantánea (sin extraer bytes ni codificar PNG) si el
  /// portapapeles contiene una imagen real (stream PNG/JPEG, DIB/Bitmap o
  /// archivo de imagen en `CF_HDROP`).
  ///
  /// Lanza [ClipboardImageException] con código `CHANNEL_UNAVAILABLE` si el
  /// canal nativo Win32 no está registrado (p. ej. falta recompilar/reiniciar
  /// el binario Windows). En plataformas no Windows retorna `false`.
  static Future<bool> hasImage() async {
    if (_testHasImageReader != null) {
      return _testHasImageReader!();
    }
    if (_testReader != null) {
      // Compatibilidad con pruebas existentes que solo inyectan `_testReader`.
      return true;
    }
    if (!Platform.isWindows) return false;

    try {
      final result = await _channel
          .invokeMethod<bool>('hasImage')
          .timeout(const Duration(seconds: 2));
      return result ?? false;
    } on MissingPluginException {
      throw const ClipboardImageException(
        code: 'CHANNEL_UNAVAILABLE',
        message:
            'El módulo nativo de portapapeles no está disponible en esta sesión. Reinicia/recompila la aplicación Windows.',
      );
    } on PlatformException catch (e) {
      if (e.code == 'CLIPBOARD_BUSY') {
        throw ClipboardImageException(
          code: e.code,
          message:
              e.message ??
              'El portapapeles está ocupado por otra aplicación. Intenta pegar de nuevo.',
        );
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Intenta leer una imagen del portapapeles. Retorna `null` si el
  /// portapapeles no contiene una imagen o si la operación falla de forma
  /// genérica. Lanza [ClipboardImageException] si el canal nativo reporta un
  /// error controlado (`IMAGE_TOO_LARGE`, `CLIPBOARD_BUSY`,
  /// `CHANNEL_UNAVAILABLE`).
  ///
  /// Soporta en orden de prioridad:
  /// 1. Stream `'PNG'` / `'image/png'` (usado por Snipping Tool, navegadores y
  ///    Teams; conserva transparencia y evita pérdidas de conversión).
  /// 2. Imagen bitmap/DIB estándar (`CF_DIBV5`, `CF_DIB`, `CF_BITMAP`)
  ///    codificada en memoria a PNG mediante GDI+.
  /// 3. Stream `'JFIF'` / `'image/jpeg'` como respaldo.
  /// 4. Archivo de imagen copiado desde el Explorador (`CF_HDROP`).
  static Future<ClipboardImagePayload?> readImage() async {
    if (_testReader != null) {
      return _testReader!();
    }
    if (!Platform.isWindows) return null;

    try {
      final raw = await _channel
          .invokeMethod<Map<Object?, Object?>>('readImage')
          .timeout(const Duration(seconds: 5));
      if (raw == null) return null;

      final bytesObj = raw['bytes'];
      final Uint8List? bytes = bytesObj is Uint8List
          ? bytesObj
          : bytesObj is List<int>
          ? Uint8List.fromList(bytesObj)
          : null;
      if (bytes == null || bytes.isEmpty) return null;

      final rawName = (raw['fileName'] as String?)?.trim() ?? '';
      final fileName = rawName.isNotEmpty ? rawName : defaultFileName();
      return ClipboardImagePayload(fileName: fileName, bytes: bytes);
    } on MissingPluginException {
      throw const ClipboardImageException(
        code: 'CHANNEL_UNAVAILABLE',
        message:
            'El módulo nativo de portapapeles no está disponible en esta sesión. Reinicia/recompila la aplicación Windows.',
      );
    } on PlatformException catch (e) {
      if (e.code == 'IMAGE_TOO_LARGE' || e.code == 'CLIPBOARD_BUSY') {
        throw ClipboardImageException(
          code: e.code,
          message:
              e.message ??
              (e.code == 'CLIPBOARD_BUSY'
                  ? 'El portapapeles está ocupado por otra aplicación. Intenta pegar de nuevo.'
                  : 'La imagen del portapapeles supera el límite máximo permitido.'),
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
