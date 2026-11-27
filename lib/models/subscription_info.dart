// Model murni (tanpa I/O) untuk gerbang langganan Sprint 4 Fase 1.
//
// Sumber kontrak: backend `docs/api-contracts/sprint3.md` entri 2026-11-16.
// Respons 403 gerbang: `{ success:false, error, code, subscriptionStatus,
// subscriptionEnd, kontak:{nama?,wa?,email?} }`.

/// Nilai field `code` pada 403 gerbang. Hanya ini yang diperlakukan khusus —
/// 403 lain ("tidak berwenang atas data ini") tetap error biasa.
class SubscriptionCodes {
  const SubscriptionCodes._();

  static const readOnly = 'SUBSCRIPTION_READ_ONLY';
  static const locked = 'SUBSCRIPTION_LOCKED';
  static const archived = 'SUBSCRIPTION_ARCHIVED';
  static const suspended = 'STAFF_SUSPENDED';

  static bool isGateCode(String? code) =>
      code == readOnly ||
      code == locked ||
      code == archived ||
      code == suspended;

  /// Kode yang memblokir seluruh app (layar penuh), bukan sekadar mode baca.
  static bool isBlocking(String? code) =>
      code == locked || code == archived || code == suspended;
}

/// Kontak AGENT pemegang klien (bukan admin office). Semua field opsional;
/// `wa` apa adanya dari data agent (format bebas) — app yang menormalkan.
class SubscriptionKontak {
  final String? nama;
  final String? wa;
  final String? email;

  const SubscriptionKontak({this.nama, this.wa, this.email});

  static const empty = SubscriptionKontak();

  bool get hasWa => (wa ?? '').trim().isNotEmpty;
  bool get hasEmail => (email ?? '').trim().isNotEmpty;
  bool get isEmpty => !hasWa && !hasEmail;

  /// Null/bukan Map -> null. Field kosong dibuang.
  static SubscriptionKontak? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    String? pick(String key) {
      final v = raw[key];
      if (v == null) return null;
      final s = v.toString().trim();
      return s.isEmpty ? null : s;
    }

    return SubscriptionKontak(
        nama: pick('nama'), wa: pick('wa'), email: pick('email'));
  }
}

/// Isi layar "langganan berakhir / akun ditangguhkan".
class SubscriptionBlock {
  /// Salah satu [SubscriptionCodes] yang memblokir.
  final String code;

  /// Pesan server (opsional); layar memakai teks bakunya sendiri.
  final String? serverMessage;
  final SubscriptionKontak? kontak;
  final String? subscriptionEnd;

  const SubscriptionBlock({
    required this.code,
    this.serverMessage,
    this.kontak,
    this.subscriptionEnd,
  });

  bool get isSuspended => code == SubscriptionCodes.suspended;
  bool get isArchived => code == SubscriptionCodes.archived;

  /// Pesan bawaan archived (sama dengan pesan server; dipakai bila server tidak
  /// mengirim teks).
  static const archivedDefaultMessage =
      'Akun dikunci karena langganan perusahaan sudah berakhir lebih dari 30 '
      'hari. Hubungi admin perusahaan Anda.';

  /// Judul layar terkunci.
  String get title => isSuspended
      ? 'Akun Ditangguhkan'
      : isArchived
          ? 'Akun dikunci'
          : 'Langganan Berakhir';

  /// Teks utama layar terkunci (sudut pandang staff). Archived memakai pesan
  /// server apa adanya (B4).
  String get message {
    if (isSuspended) return 'Akun Anda ditangguhkan.';
    if (isArchived) {
      final m = (serverMessage ?? '').trim();
      return m.isEmpty ? archivedDefaultMessage : m;
    }
    return 'Langganan perusahaan Anda telah berakhir. '
        'Hubungi admin perusahaan Anda.';
  }
}
