import 'dart:io';

/// Hapus berkas sementara (selfie kamera, hasil pilih galeri) begitu tidak
/// diperlukan lagi supaya foto polos tidak tertinggal di cache. Best-effort:
/// tidak pernah melempar, dan path kosong/tidak ada diabaikan.
class TempFiles {
  const TempFiles._();

  static Future<void> delete(String? path) async {
    if (path == null || path.isEmpty) return;
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  static void deleteSync(String? path) {
    if (path == null || path.isEmpty) return;
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  static Future<void> deleteAll(Iterable<File> files) async {
    for (final f in files) {
      await delete(f.path);
    }
  }
}
