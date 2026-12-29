import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/work_clock.dart';
import '../theme/app_theme.dart';

/// Peringatan di Beranda: jam HP berbeda dari jam server. Tampilkan hanya bila
/// [WorkClock.jamHpSalah].
class PhoneClockWarning extends StatelessWidget {
  const PhoneClockWarning({super.key});

  @override
  Widget build(BuildContext context) {
    final t = WorkClock.now();
    final jam = '${t.hour.toString().padLeft(2, '0')}.'
        '${t.minute.toString().padLeft(2, '0')}';
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7E6),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFF2C46D)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.schedule_rounded,
              color: Color(0xFF9A6200), size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Jam HP Anda berbeda dari jam server. Absen memakai jam server '
              '($jam WIB). Aktifkan jam otomatis di Pengaturan HP.',
              style: GoogleFonts.inter(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.slate700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
