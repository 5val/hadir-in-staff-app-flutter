import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../services/file_access.dart';
import '../services/session_service.dart';
import '../theme/app_theme.dart';

/// Gambar milik server (selfie absensi, dokumen onboarding) dari salah satu
/// dari dua sumber.
///
/// Kenapa perlu dua sumber: tepat setelah mengunggah, gambar yang paling cepat
/// dan paling tajam adalah file yang masih ada di HP ([localPath]). Tapi file
/// itu hanya hidup selama sesi — begitu HP terkunci lalu staff membuka app
/// lagi lewat passcode, layar dibangun dari nol dan satu-satunya yang tersisa
/// adalah nilai kolom dari server ([remoteUrl]). Sebelum widget ini ada, kartu
/// detail kehadiran ikut hilang di titik itu.
///
/// Dipakai dua tempat: kartu detail kehadiran (home_tab) dan pratinjau dokumen
/// onboarding (pas foto/KTP/BPJS/NPWP).
///
/// [remoteUrl] bisa berbentuk tiga hal yang semuanya harus tetap jalan:
///   1. URL Google Drive — file PRIVAT, tidak bisa dipakai `Image.network`
///      langsung. Harus lewat proxy terautentikasi
///      `GET /api/mobile/files/:fileId` dengan token staff.
///   2. `/uploads/...` — disk lokal server. Sejak sprint 7 PRIVAT: tanpa
///      `Authorization: Bearer` server menjawab 404.
///   3. URL absolut lain (mis. data contoh) — dipakai apa adanya.
class UploadedFileImage extends StatefulWidget {
  /// Path file di HP untuk unggahan yang baru saja dilakukan. Null bila widget
  /// ini dibangun ulang dari data server.
  final String? localPath;

  /// Nilai kolom URL dari server — `fotoMasuk`/`fotoKeluar` untuk absensi,
  /// `fileUrl` untuk dokumen onboarding (boleh kosong).
  final String remoteUrl;

  /// `cover` untuk thumbnail/kartu (mengisi bingkai), `contain` untuk penampil
  /// layar penuh — memotong dokumen identitas saat diperbesar justru
  /// menghilangkan bagian yang ingin diperiksa.
  final BoxFit fit;

  /// Radius sudut. 0 untuk penampil layar penuh.
  final double borderRadius;

  /// Berkas yang dilihat adalah dokumen (bukan foto): memengaruhi teks saat
  /// file tidak bisa dimuat.
  final bool isDocument;

  const UploadedFileImage({
    super.key,
    required this.localPath,
    required this.remoteUrl,
    this.fit = BoxFit.cover,
    this.borderRadius = 10,
    this.isDocument = false,
  });

  @override
  State<UploadedFileImage> createState() => _UploadedFileImageState();
}

class _UploadedFileImageState extends State<UploadedFileImage> {
  /// Token staff untuk header Authorization. Null selama belum terbaca dari
  /// secure storage.
  String? _token;

  bool get _needsToken {
    final r = FileAccess.resolve(widget.remoteUrl, 'x');
    return r != null && r.headers.isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    if (_needsToken) _loadToken();
  }

  @override
  void didUpdateWidget(covariant UploadedFileImage old) {
    super.didUpdateWidget(old);
    if (old.remoteUrl != widget.remoteUrl && _token == null && _needsToken) {
      _loadToken();
    }
  }

  Future<void> _loadToken() async {
    final token = await SessionService.getToken();
    if (!mounted || token == null || token.isEmpty) return;
    setState(() => _token = token);
  }

  Widget get _placeholder =>
      const Icon(Icons.person_rounded, color: AppColors.slate400, size: 32);

  /// File ada di server tetapi tidak bisa dimuat (404 / tidak berwenang /
  /// jaringan): tampilkan teks, jangan crash.
  Widget get _unavailable => Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.broken_image_outlined,
                    color: AppColors.slate400, size: 28),
                const SizedBox(height: 4),
                Text(
                  widget.isDocument
                      ? FileAccess.dokumenTidakTersedia
                      : FileAccess.fotoTidakTersedia,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: AppColors.slate400, fontSize: 11),
                ),
              ],
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final local = widget.localPath;

    // File kamera sesi ini selalu didahulukan: tidak perlu jaringan sama
    // sekali, jadi tampil seketika setelah absen.
    if (local != null && local.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: kIsWeb
            ? Image.network(local,
                fit: widget.fit,
                errorBuilder: (_, __, ___) => _placeholder)
            : Image.file(File(local),
                fit: widget.fit,
                errorBuilder: (_, __, ___) => _placeholder),
      );
    }

    final url = widget.remoteUrl;
    if (url.isEmpty) return _placeholder;

    // Tanpa token request ke server pasti 404/401 — tampilkan placeholder
    // sampai token terbaca daripada memicu error jaringan yang sia-sia.
    if (_needsToken && _token == null) return _placeholder;
    final ref = FileAccess.resolve(url, _token);
    if (ref == null) return _placeholder;

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: Image.network(
        ref.url,
        fit: widget.fit,
        headers: ref.headers.isEmpty ? null : ref.headers,
        errorBuilder: (_, __, ___) => _unavailable,
        loadingBuilder: (context, child, progress) {
          if (progress == null) return child;
          return const Center(
            child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        },
      ),
    );
  }
}
