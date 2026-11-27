import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/location_service.dart';
import '../theme/app_theme.dart';

/// Dialog peringatan "layanan lokasi (GPS) HP mati" (B6 + B6b).
///
/// Tombol OK memanggil [LocationService.requestEnableService]: di Android
/// (dengan Google Play Services) memunculkan dialog sistem "Aktifkan lokasi"
/// sekali ketuk; selain itu membuka Pengaturan Lokasi.
///
/// Satu dialog saja pada satu waktu ([_showing]) supaya resume berulang atau
/// polling kamera tidak menumpuk dialog.
class LocationOffDialog {
  const LocationOffDialog._();

  static bool _showing = false;
  static bool get isShowing => _showing;

  /// Hanya untuk test.
  @visibleForTesting
  static void resetForTest() => _showing = false;

  /// Mengembalikan true bila lokasi sudah menyala setelah user menekan OK
  /// (dialog sistem Play Services disetujui). null/false = tidak.
  static Future<bool> show(
    BuildContext context, {
    String title = 'Lokasi (GPS) mati',
    String message =
        'Layanan lokasi HP Anda mati. Nyalakan agar absensi bisa berjalan.',
    String okLabel = 'OK',
    String cancelLabel = 'Nanti',
  }) async {
    if (_showing) return false;
    _showing = true;
    try {
      final tapped = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          key: const Key('location-off-dialog'),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Row(children: [
            const Icon(Icons.location_off_rounded, color: AppColors.danger),
            const SizedBox(width: 10),
            Expanded(
              child: Text(title,
                  style: GoogleFonts.inter(
                      fontSize: 16, fontWeight: FontWeight.w800)),
            ),
          ]),
          content: Text(message,
              style:
                  GoogleFonts.inter(fontSize: 13, color: AppColors.slate600)),
          actions: [
            TextButton(
              key: const Key('location-off-cancel'),
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(cancelLabel,
                  style: GoogleFonts.inter(color: AppColors.slate700)),
            ),
            ElevatedButton(
              key: const Key('location-off-ok'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.brandNavy,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(okLabel,
                  style: GoogleFonts.inter(
                      fontWeight: FontWeight.w700, color: Colors.white)),
            ),
          ],
        ),
      );
      if (tapped != true) return false;
      // _showing tetap true selama dialog sistem terbuka, supaya resume yang
      // dipicu dialog itu tidak memunculkan dialog baru.
      return await LocationService.requestEnableService();
    } finally {
      _showing = false;
    }
  }
}
