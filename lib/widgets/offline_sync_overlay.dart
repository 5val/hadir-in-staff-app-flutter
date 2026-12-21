import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';

import '../services/attendance_provider.dart';
import '../services/offline/offline_queue.dart';
import '../services/offline/offline_sync.dart';
import '../services/session_service.dart';
import '../theme/app_theme.dart';

/// Layar "Menyinkronkan…" (Sprint 7): saat app dibuka dengan antrean absen
/// offline yang tidak kosong, menutup app selagi absen dikirim, dengan progres.
///
/// - Tanpa sinyal (galat jaringan): ditutup sendiri, absen tetap tersimpan.
/// - Gagal selain jaringan: tampil pesan + "Coba lagi" dan "Lanjut tanpa sinkron".
/// - Bila terasa lama (>12 dtk) "Lanjut tanpa sinkron" juga muncul.
/// Hasil ditolak / perlu tindakan admin ditampilkan sebagai dialog.
class OfflineSyncGate extends StatefulWidget {
  final Widget child;

  /// Test: layanan & antrean pengganti.
  final OfflineSyncService? service;
  final OfflineQueue? queue;
  final Future<String?> Function()? staffIdReader;

  const OfflineSyncGate({
    super.key,
    required this.child,
    this.service,
    this.queue,
    this.staffIdReader,
  });

  @override
  State<OfflineSyncGate> createState() => _OfflineSyncGateState();
}

class _OfflineSyncGateState extends State<OfflineSyncGate> {
  bool _visible = false;
  bool _failed = false;
  bool _canSkip = false;
  bool _showingNotices = false;
  Timer? _skipTimer;

  OfflineSyncService get _svc => widget.service ?? OfflineSyncService.instance;
  OfflineQueue get _queue => widget.queue ?? OfflineQueue.instance;

  @override
  void initState() {
    super.initState();
    _svc.addListener(_onSvc);
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    _svc.removeListener(_onSvc);
    _skipTimer?.cancel();
    super.dispose();
  }

  void _onSvc() {
    if (!mounted) return;
    setState(() {});
    _maybeShowNotices();
  }

  Future<String?> _staffId() =>
      (widget.staffIdReader ?? SessionService.getStaffId)();

  Future<void> _start() async {
    final id = await _staffId();
    await _queue.load();
    if (!mounted || id == null || _queue.countFor(id) == 0) return;
    setState(() {
      _visible = true;
      _failed = false;
      _canSkip = false;
    });
    _skipTimer?.cancel();
    _skipTimer = Timer(const Duration(seconds: 12), () {
      if (mounted) setState(() => _canSkip = true);
    });

    await _svc.syncNow();
    // Sinkron bisa sudah dijalankan pemicu lain: tunggu sampai selesai.
    while (mounted && _svc.syncing) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (!mounted) return;
    _skipTimer?.cancel();
    final remaining = _queue.countFor(id);
    if (remaining == 0 || _svc.lastErrorIsNetwork) {
      // Selesai, atau tanpa sinyal: lanjut (absen tetap tersimpan).
      setState(() => _visible = false);
    } else {
      setState(() {
        _failed = true;
        _canSkip = true;
      });
    }
    _maybeShowNotices();
  }

  Future<void> _maybeShowNotices() async {
    if (_showingNotices || !mounted || _svc.syncing) return;
    if (_svc.notices.isEmpty) return;
    _showingNotices = true;
    final list = _svc.takeNotices();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hasil pengiriman absen'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final n in list)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(n.message),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Mengerti'))
        ],
      ),
    );
    _showingNotices = false;
    if (mounted) _maybeShowNotices();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_visible)
          Positioned.fill(
            child: Material(
              color: Colors.white,
              child: SafeArea(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!_failed)
                          const CircularProgressIndicator(
                              color: AppColors.brandNavy)
                        else
                          const Icon(Icons.sync_problem_rounded,
                              size: 52, color: AppColors.slate400),
                        const SizedBox(height: 18),
                        Text(_failed ? 'Belum bisa sinkron' : 'Menyinkronkan…',
                            style: GoogleFonts.inter(
                                fontSize: 18, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 8),
                        Text(
                          _failed
                              ? (_svc.lastError ?? 'Absen Anda masih tersimpan di HP.')
                              : 'Mengirim ${_svc.done} dari ${_svc.total} absen',
                          textAlign: TextAlign.center,
                          style: GoogleFonts.inter(
                              fontSize: 13, color: AppColors.slate600),
                        ),
                        if (!_failed && _svc.total > 0) ...[
                          const SizedBox(height: 14),
                          LinearProgressIndicator(
                              value: _svc.total == 0
                                  ? null
                                  : _svc.done / _svc.total,
                              color: AppColors.brandNavy),
                        ],
                        const SizedBox(height: 20),
                        if (_failed)
                          FilledButton(
                              onPressed: _start, child: const Text('Coba lagi')),
                        if (_canSkip)
                          TextButton(
                              onPressed: () {
                                setState(() => _visible = false);
                              },
                              child: const Text('Lanjut tanpa sinkron')),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Kartu di Beranda: "N absen belum terkirim" + daftar + "Terakhir sinkron".
class OfflineStatusBanner extends StatelessWidget {
  final AttendanceProvider attendance;
  final OfflineSyncService? service;
  const OfflineStatusBanner(
      {super.key, required this.attendance, this.service});

  static String formatWaktu(DateTime t) {
    try {
      return DateFormat('d MMM HH.mm', 'id_ID').format(t);
    } catch (_) {
      return '${t.day}/${t.month} ${t.hour.toString().padLeft(2, '0')}.${t.minute.toString().padLeft(2, '0')}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final svc = service ?? OfflineSyncService.instance;
    return AnimatedBuilder(
      animation: Listenable.merge([attendance, svc]),
      builder: (context, _) {
        final pending = attendance.pendingEvents;
        final last = svc.lastSyncAt;
        if (pending.isEmpty && last == null) return const SizedBox.shrink();
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: pending.isEmpty ? Colors.transparent : const Color(0xFFFFF4E5),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (pending.isNotEmpty) ...[
                Row(children: [
                  const Icon(Icons.cloud_upload_outlined,
                      size: 18, color: Color(0xFFB45309)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('${pending.length} absen belum terkirim',
                        style: GoogleFonts.inter(
                            fontSize: 13, fontWeight: FontWeight.w700)),
                  ),
                  if (svc.syncing)
                    Text('Menyinkronkan…',
                        style: GoogleFonts.inter(fontSize: 12))
                  else
                    TextButton(
                        onPressed: () => svc.syncNow(),
                        child: const Text('Kirim sekarang')),
                ]),
                for (final e in pending)
                  Padding(
                    padding: const EdgeInsets.only(left: 26, top: 2),
                    child: Text(
                        '${OfflineSyncService.labelFor(e)} · belum terkirim',
                        style: GoogleFonts.inter(
                            fontSize: 12, color: AppColors.slate600)),
                  ),
              ],
              if (last != null)
                Padding(
                  padding: EdgeInsets.only(top: pending.isEmpty ? 0 : 6),
                  child: Text('Terakhir sinkron: ${formatWaktu(last)}',
                      style: GoogleFonts.inter(
                          fontSize: 11, color: AppColors.slate400)),
                ),
            ],
          ),
        );
      },
    );
  }
}
