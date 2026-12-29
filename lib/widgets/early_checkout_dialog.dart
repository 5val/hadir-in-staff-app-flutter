import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/early_checkout.dart';
import '../theme/app_theme.dart';

/// Dialog "Belum Jam Pulang!", tampil SEBELUM kamera dibuka supaya staff tidak
/// mengambil foto untuk absen pulang yang akan ditolak server.
///
/// Mengembalikan `true` hanya bila staff memilih tetap mencoba; pilihan itu
/// tidak ada bila server pasti menolak ([EarlyCheckout.pastiDitolak]).
Future<bool> showEarlyCheckoutDialog(
    BuildContext context, EarlyCheckout info) async {
  final String pesan;
  if (info.pastiDitolak) {
    pesan = 'Absen pulang baru bisa dilakukan mulai pukul ${info.palingAwal}. '
        'Jam pulang shift Anda pukul ${info.jamPulang}.';
  } else if (info.palingAwal != null) {
    pesan = 'Absen pulang baru diterima mulai pukul ${info.palingAwal}. '
        'Jika dikirim sebelum itu, absen Anda akan ditolak.';
  } else {
    pesan = 'Jam shift Anda belum termuat. Jika belum waktunya pulang, '
        'absen Anda akan ditolak.';
  }

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(children: [
        const Text('⚠️', style: TextStyle(fontSize: 22)),
        const SizedBox(width: 10),
        Expanded(
          child: Text('Belum Jam Pulang!',
              style: GoogleFonts.inter(
                  fontSize: 16, fontWeight: FontWeight.w800)),
        ),
      ]),
      content: Text(pesan,
          style: GoogleFonts.inter(fontSize: 13, color: AppColors.slate600)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(info.pastiDitolak ? 'Mengerti' : 'Batal',
              style: GoogleFonts.inter(color: AppColors.slate700)),
        ),
        if (!info.pastiDitolak)
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFB01E1E),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Tetap coba',
                style: GoogleFonts.inter(
                    fontWeight: FontWeight.w700, color: Colors.white)),
          ),
      ],
    ),
  );

  return ok ?? false;
}
