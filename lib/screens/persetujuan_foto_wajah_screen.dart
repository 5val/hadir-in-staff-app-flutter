import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/api_client.dart';
import '../services/persetujuan_service.dart';
import '../theme/app_theme.dart';

/// Layar persetujuan foto wajah (11 Des 2026, RENCANA-KERJA-PERSETUJUAN-WAJAH
/// Fase 2). Ditampilkan `MainScreen` sebagai LAYAR (bukan route, tidak bisa
/// di-back) sebelum gerbang dokumen onboarding.
///
/// Aturan dari keputusan user:
///  - centang TIDAK tercentang dari awal; tombol Lanjut mati sampai dicentang;
///  - tidak ada tombol Tolak, hanya "Keluar" (staf yang tidak setuju diurus
///    perusahaannya, mis. absen diinput admin);
///  - teks dari server apa adanya.
class PersetujuanFotoWajahScreen extends StatefulWidget {
  final PersetujuanFotoWajah data;

  /// Dipanggil setelah server mencatat persetujuan; `MainScreen` lalu
  /// melanjutkan pemeriksaan berikutnya (dokumen onboarding).
  final Future<void> Function() onSetuju;
  final Future<void> Function() onKeluar;

  const PersetujuanFotoWajahScreen({
    super.key,
    required this.data,
    required this.onSetuju,
    required this.onKeluar,
  });

  @override
  State<PersetujuanFotoWajahScreen> createState() =>
      _PersetujuanFotoWajahScreenState();
}

class _PersetujuanFotoWajahScreenState
    extends State<PersetujuanFotoWajahScreen> {
  late PersetujuanFotoWajah _data = widget.data;
  bool _dicentang = false;
  bool _mengirim = false;

  @override
  void didUpdateWidget(covariant PersetujuanFotoWajahScreen old) {
    super.didUpdateWidget(old);
    if (old.data.versi != widget.data.versi) {
      _data = widget.data;
      _dicentang = false;
    }
  }

  Future<void> _kirim() async {
    if (!_dicentang || _mengirim) return;
    setState(() => _mengirim = true);
    try {
      await PersetujuanService.setujuiFotoWajah(_data.versi);
      await widget.onSetuju();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 409) {
        // Teks berganti selagi layar terbuka: muat yang baru, minta centang lagi.
        try {
          final baru = await PersetujuanService.fotoWajah();
          if (!mounted) return;
          setState(() {
            _data = baru;
            _dicentang = false;
          });
        } on ApiException {
          // Biarkan pesan di bawah yang tampil.
        }
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message), backgroundColor: AppColors.danger),
      );
    } finally {
      if (mounted) setState(() => _mengirim = false);
    }
  }

  Future<void> _bukaKebijakan() async {
    final uri = Uri.tryParse(_data.tautanKebijakan);
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tidak bisa membuka halaman kebijakan privasi.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: AppColors.slate50,
        appBar: AppBar(
          backgroundColor: AppColors.brandNavy,
          elevation: 0,
          automaticallyImplyLeading: false,
          title: Text('Persetujuan Data',
              style: AppText.headline3.copyWith(color: AppColors.white)),
          actions: [
            TextButton(
              key: const Key('persetujuan-keluar'),
              onPressed: _mengirim ? null : widget.onKeluar,
              child: Text('Keluar',
                  style: GoogleFonts.inter(
                      color: AppColors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600)),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                  children: [
                    Text(_data.judul,
                        style: AppText.headline2
                            .copyWith(color: AppColors.slate900)),
                    const SizedBox(height: 8),
                    Text(_data.pengantar,
                        style: AppText.body1.copyWith(color: AppColors.slate600)),
                    const SizedBox(height: 20),
                    ..._data.poin.map(_buildPoin),
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        key: const Key('persetujuan-kebijakan'),
                        style: TextButton.styleFrom(padding: EdgeInsets.zero),
                        onPressed: _bukaKebijakan,
                        child: Text('Baca kebijakan privasi lengkap',
                            style: GoogleFonts.inter(
                                color: AppColors.brandNavy,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                decoration: TextDecoration.underline)),
                      ),
                    ),
                  ],
                ),
              ),
              _buildBawah(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPoin(PersetujuanPoin p) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.only(left: 12),
      decoration: const BoxDecoration(
        border: Border(left: BorderSide(color: AppColors.brandCyan, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(p.judul,
              style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.slate900)),
          const SizedBox(height: 4),
          Text(p.isi,
              style: GoogleFonts.inter(
                  fontSize: 13, height: 1.5, color: AppColors.slate700)),
        ],
      ),
    );
  }

  Widget _buildBawah() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      decoration: const BoxDecoration(
        color: AppColors.white,
        border: Border(top: BorderSide(color: AppColors.slate200)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            key: const Key('persetujuan-centang'),
            onTap: _mengirim ? null : () => setState(() => _dicentang = !_dicentang),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Checkbox(
                  value: _dicentang,
                  activeColor: AppColors.brandNavy,
                  onChanged: _mengirim
                      ? null
                      : (v) => setState(() => _dicentang = v ?? false),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_data.centang,
                        style: GoogleFonts.inter(
                            fontSize: 13, height: 1.4, color: AppColors.slate800)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: ElevatedButton(
              key: const Key('persetujuan-lanjut'),
              onPressed: _dicentang && !_mengirim ? _kirim : null,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.brandNavy,
                disabledBackgroundColor: AppColors.slate300,
                foregroundColor: AppColors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              child: _mengirim
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: AppColors.white))
                  : Text('Setuju dan lanjut', style: AppText.button.copyWith(color: AppColors.white)),
            ),
          ),
        ],
      ),
    );
  }
}
