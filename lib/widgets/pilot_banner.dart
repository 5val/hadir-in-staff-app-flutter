import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/session_service.dart';
import '../theme/app_theme.dart';

/// Training/pilot Fase 4b: banner akun uji coba bersama. Data akun pilot
/// dibangun ulang tiap malam (01:00 WIB); ganti passcode / nomor HP ditolak
/// server (403 PILOT_TERKUNCI). Tidak tampil untuk akun biasa.
class PilotBanner extends StatelessWidget {
  final EdgeInsetsGeometry margin;

  const PilotBanner({super.key, this.margin = const EdgeInsets.only(bottom: 8)});

  static const teks =
      'Akun uji coba. Data dihapus tiap malam. Jangan memasukkan data asli.';

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: SessionService.isPilot(),
      builder: (context, snap) {
        if (snap.data != true) return const SizedBox.shrink();
        return Padding(
          padding: margin,
          child: Container(
            key: const Key('pilot-banner'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.warning.withOpacity(0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.warning.withOpacity(0.5)),
            ),
            child: Row(
              children: [
                const Icon(Icons.science_outlined,
                    color: AppColors.warning, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(teks,
                      style: GoogleFonts.inter(
                          fontSize: 12.5,
                          height: 1.35,
                          fontWeight: FontWeight.w600,
                          color: AppColors.slate900)),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
