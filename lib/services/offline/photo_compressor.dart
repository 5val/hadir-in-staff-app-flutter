import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'device_clock.dart';

/// Perkecil foto absen sebelum dikirim (HP murah, 3G): sisi terpanjang ~720 px,
/// JPEG kualitas ~75 (target ~50-80 KB; kamera `high` menghasilkan ~300 KB).
/// Android: dikerjakan native (`MainActivity.kt`, tanpa paket tambahan,
/// memperhatikan EXIF). Platform lain / gagal: foto asli dipakai apa adanya.
class PhotoCompressor {
  const PhotoCompressor._();

  static const int maxSide = 720;
  static const int quality = 75;

  /// Salin terkompresi ke [destPath]. Bila kompresi tidak tersedia/gagal,
  /// berkas asli disalin apa adanya. Mengembalikan [destPath].
  static Future<String> compressTo(String srcPath, String destPath) async {
    final ok = await NativeImage.compressJpeg(srcPath, destPath,
        maxSide: maxSide, quality: quality);
    if (ok && await File(destPath).exists() && await File(destPath).length() > 0) {
      return destPath;
    }
    await File(srcPath).copy(destPath);
    return destPath;
  }

  /// Untuk jalur online: path berkas yang akan dikirim (terkompresi di folder
  /// sementara bila bisa, kalau tidak [srcPath] sendiri).
  static Future<String> forUpload(String srcPath) async {
    try {
      if (!NativeDeviceClock().supported) return srcPath;
      final dir = await getTemporaryDirectory();
      final out =
          '${dir.path}/absen_${DateTime.now().microsecondsSinceEpoch}.jpg';
      final ok = await NativeImage.compressJpeg(srcPath, out,
          maxSide: maxSide, quality: quality);
      if (ok && await File(out).exists() && await File(out).length() > 0) {
        return out;
      }
    } catch (_) {}
    return srcPath;
  }
}
