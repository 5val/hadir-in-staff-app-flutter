/// Tautan halaman hukum publik di web Hadir-In.
///
/// Teks persetujuan data (versi, centang, tautan) tetap dari server
/// (`PersetujuanService`); konstanta ini hanya untuk menu Akun.
class LegalLinks {
  const LegalLinks._();

  static const String privacyPolicy = 'https://hadir-in.id/privacy-policy';

  static Uri get privacyPolicyUri => Uri.parse(privacyPolicy);
}
