import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/subscription_info.dart';
import '../services/admin_contact.dart';
import '../services/api_client.dart';
import '../services/profile_service.dart';
import '../services/session_service.dart';
import '../services/subscription_gate.dart';
import '../theme/app_theme.dart';
import 'login_screen.dart';
import 'main_screen.dart';

/// Layar penuh saat gerbang backend memblokir seluruh app: langganan office
/// locked/archived atau akun staff ditangguhkan (Sprint 4 Fase 1).
///
/// Dibuka OLEH [SubscriptionGate] (satu kali, dedup), juga saat login ditolak.
/// Isinya mengikuti [SubscriptionGate.blocked] — kejadian 403 berikutnya cukup
/// menyegarkan teks/kontak tanpa membuka layar baru.
class SubscriptionBlockedScreen extends StatefulWidget {
  /// Hanya untuk test: isi awal bila [SubscriptionGate.blocked] kosong.
  final SubscriptionBlock? initial;

  const SubscriptionBlockedScreen({super.key, this.initial});

  /// Pembuka tautan eksternal (WhatsApp/email); dapat diganti di test.
  static Future<bool> Function(Uri uri) launcher = (uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  @override
  State<SubscriptionBlockedScreen> createState() =>
      _SubscriptionBlockedScreenState();
}

class _SubscriptionBlockedScreenState extends State<SubscriptionBlockedScreen> {
  late SubscriptionBlock _block;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _block = SubscriptionGate.blocked.value ??
        widget.initial ??
        const SubscriptionBlock(code: SubscriptionCodes.locked);
    SubscriptionGate.blocked.addListener(_onBlockedChanged);
  }

  @override
  void dispose() {
    SubscriptionGate.blocked.removeListener(_onBlockedChanged);
    SubscriptionGate.blockedScreenClosed();
    super.dispose();
  }

  void _onBlockedChanged() {
    final b = SubscriptionGate.blocked.value;
    if (b != null && mounted) setState(() => _block = b);
  }

  /// Kontak agent hanya relevan untuk langganan; akun ditangguhkan = urusan
  /// admin perusahaan, bukan agent.
  SubscriptionKontak? get _kontak {
    if (_block.isSuspended) return null;
    final k = _block.kontak;
    return (k == null || k.isEmpty) ? null : k;
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _open(Uri uri, String fallbackText) async {
    var ok = false;
    try {
      ok = await SubscriptionBlockedScreen.launcher(uri);
    } catch (_) {
      ok = false;
    }
    if (!ok) _toast('Tidak bisa membuka aplikasi. Hubungi: $fallbackText');
  }

  /// "Coba lagi" = cek ulang ke server. Tanpa sesi (mis. login yang ditolak)
  /// kembali ke layar login agar staff bisa masuk lagi.
  Future<void> _retry() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final token = await SessionService.getToken();
      if (token == null || token.isEmpty) {
        _goLogin();
        return;
      }
      await ProfileService.loadAndCache();
      if (!mounted) return;
      // Profil terbaca = tidak lagi locked/archived/suspended (read_only
      // boleh masuk, hanya mode baca).
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (_) => const MainScreen()),
        (r) => false,
      );
    } on ApiException catch (e) {
      if (e.isSubscriptionBlocking) {
        _toast('Belum ada perubahan. Silakan coba lagi nanti.');
      } else {
        _toast(e.message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _goLogin() {
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(
          builder: (_) =>
              const LoginScreen(destination: LoginDestination.landing)),
      (r) => false,
    );
  }

  Future<void> _logout() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      // clearSession memanggil DELETE fcm-token yang ikut 403 saat terkunci;
      // jangan sampai memicu navigasi/refresh layar ini lagi.
      await SubscriptionGate.runSuppressed(() async {
        try {
          await SessionService.clearSession();
        } catch (_) {}
      });
    } finally {
      SubscriptionGate.reset();
    }
    if (!mounted) return;
    _goLogin();
  }

  @override
  Widget build(BuildContext context) {
    final kontak = _kontak;
    final suspended = _block.isSuspended;
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: AppColors.slate50,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                      suspended
                          ? Icons.person_off_rounded
                          : Icons.lock_clock_rounded,
                      size: 64,
                      color: AppColors.danger),
                  const SizedBox(height: 16),
                  Text(suspended ? 'Akun Ditangguhkan' : 'Langganan Berakhir',
                      key: const Key('blocked-title'),
                      textAlign: TextAlign.center,
                      style: AppText.headline3
                          .copyWith(color: AppColors.slate900)),
                  const SizedBox(height: 10),
                  Text(_block.message,
                      key: const Key('blocked-message'),
                      textAlign: TextAlign.center,
                      style: AppText.body2),
                  const SizedBox(height: 24),
                  if (kontak != null) ...[
                    Text(
                        kontak.nama == null
                            ? 'Hubungi kami:'
                            : 'Hubungi ${kontak.nama}:',
                        key: const Key('blocked-kontak-label'),
                        style: GoogleFonts.inter(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.slate700)),
                    const SizedBox(height: 10),
                    if (kontak.hasWa)
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          key: const Key('blocked-wa'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF25D366),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          onPressed: () =>
                              _open(AdminContact.waUri(kontak.wa!), kontak.wa!),
                          icon: const Icon(Icons.chat_rounded),
                          label: const Text('Hubungi lewat WhatsApp'),
                        ),
                      ),
                    if (kontak.hasWa && kontak.hasEmail)
                      const SizedBox(height: 10),
                    if (kontak.hasEmail)
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          key: const Key('blocked-email'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.brandNavy,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          onPressed: () => _open(
                              Uri(scheme: 'mailto', path: kontak.email),
                              kontak.email!),
                          icon: const Icon(Icons.email_outlined),
                          label: Text(kontak.email!),
                        ),
                      ),
                    const SizedBox(height: 24),
                  ] else ...[
                    Text('Hubungi admin perusahaan Anda.',
                        key: const Key('blocked-no-kontak'),
                        textAlign: TextAlign.center,
                        style: GoogleFonts.inter(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.slate700)),
                    const SizedBox(height: 24),
                  ],
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      key: const Key('blocked-retry'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.brandNavy,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: _busy ? null : _retry,
                      icon: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.refresh_rounded),
                      label: const Text('Coba lagi'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextButton(
                    key: const Key('blocked-logout'),
                    onPressed: _busy ? null : _logout,
                    child: Text('Keluar',
                        style: GoogleFonts.inter(color: AppColors.slate600)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
