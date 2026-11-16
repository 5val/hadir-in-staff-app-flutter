import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/subscription_gate.dart';
import '../theme/app_theme.dart';

/// Banner "mode baca saja" (langganan perusahaan read_only). Menghilang
/// sendiri begitu [SubscriptionGate.readOnly] kembali false.
///
/// [onRefresh] (opsional): ketuk banner = periksa ulang status langganan
/// (mis. setelah perusahaan memperpanjang).
class ReadOnlyBanner extends StatelessWidget {
  final VoidCallback? onRefresh;

  /// Margin bawah saat banner tampil (agar tidak menempel ke konten).
  final EdgeInsetsGeometry margin;

  const ReadOnlyBanner({
    super.key,
    this.onRefresh,
    this.margin = const EdgeInsets.only(bottom: 8),
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: SubscriptionGate.readOnly,
      builder: (context, readOnly, _) {
        if (!readOnly) return const SizedBox.shrink();
        return Padding(
          padding: margin,
          child: Material(
            color: AppColors.warning.withOpacity(0.12),
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              key: const Key('read-only-banner'),
              borderRadius: BorderRadius.circular(12),
              onTap: onRefresh,
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.warning.withOpacity(0.5)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.lock_outline_rounded,
                        color: AppColors.warning, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(SubscriptionGate.readOnlyTitle,
                              style: GoogleFonts.inter(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.slate900)),
                          const SizedBox(height: 2),
                          Text(SubscriptionGate.readOnlyDetail,
                              style: GoogleFonts.inter(
                                  fontSize: 12,
                                  height: 1.35,
                                  color: AppColors.slate700)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Snackbar penjelasan saat staff mengetuk aksi tulis yang dinonaktifkan.
void showReadOnlyActionNotice(BuildContext context) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(const SnackBar(
        content: Text(SubscriptionGate.readOnlyMessage),
        duration: Duration(seconds: 4)));
}
