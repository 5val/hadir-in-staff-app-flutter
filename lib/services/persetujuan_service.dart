import 'api_client.dart';
import 'session_service.dart';

/// Satu poin teks persetujuan (judul pendek + isi).
class PersetujuanPoin {
  final String judul;
  final String isi;
  const PersetujuanPoin({required this.judul, required this.isi});

  factory PersetujuanPoin.fromApi(Map<String, dynamic> m) => PersetujuanPoin(
        judul: (m['judul'] ?? '').toString(),
        isi: (m['isi'] ?? '').toString(),
      );
}

/// Status + teks persetujuan foto wajah dari server
/// (`GET /mobile/staff/:id/persetujuan/foto-wajah`, kontrak di
/// backend `docs/api-contracts/sprint3.md` 2026-12-11).
///
/// Teks SELALU dari server, jangan ditulis mati di app: server menaikkan
/// `versi` saat teks berubah dan staf diminta setuju sekali lagi.
class PersetujuanFotoWajah {
  final String versi;
  final String judul;
  final String pengantar;
  final List<PersetujuanPoin> poin;
  final String centang;
  final String tautanKebijakan;
  final bool sudahSetuju;

  const PersetujuanFotoWajah({
    required this.versi,
    required this.judul,
    required this.pengantar,
    required this.poin,
    required this.centang,
    required this.tautanKebijakan,
    required this.sudahSetuju,
  });

  factory PersetujuanFotoWajah.fromApi(Map<String, dynamic> m) =>
      PersetujuanFotoWajah(
        versi: (m['versi'] ?? '').toString(),
        judul: (m['judul'] ?? '').toString(),
        pengantar: (m['pengantar'] ?? '').toString(),
        poin: ((m['poin'] as List?) ?? const [])
            .map((e) => PersetujuanPoin.fromApi(Map<String, dynamic>.from(e as Map)))
            .toList(),
        centang: (m['centang'] ?? '').toString(),
        tautanKebijakan: (m['tautanKebijakan'] ?? '').toString(),
        sudahSetuju: m['sudahSetuju'] == true,
      );
}

/// Persetujuan pemakaian foto wajah (11 Des 2026). Diminta sekali di awal:
/// gerbangnya di `MainScreen#_hydrateProfile`, SEBELUM gerbang dokumen
/// onboarding (yang meminta pas foto). Server hanya mencatat; check-in tidak
/// memeriksanya.
class PersetujuanService {
  const PersetujuanService._();

  static Future<String> _staffId() async {
    final id = await SessionService.getStaffId();
    if (id == null || id.isEmpty) {
      throw ApiException('Sesi tidak ditemukan. Silakan masuk kembali.');
    }
    return id;
  }

  static Future<PersetujuanFotoWajah> fotoWajah() async {
    final id = await _staffId();
    final res =
        await ApiClient.instance.get('/mobile/staff/$id/persetujuan/foto-wajah');
    return PersetujuanFotoWajah.fromApi(res.asMap);
  }

  /// Kirim persetujuan untuk [versi] yang DITAMPILKAN ke staf. Server
  /// menjawab 409 bila teks sudah berganti versi (muat ulang lalu tampilkan).
  static Future<void> setujuiFotoWajah(String versi) async {
    final id = await _staffId();
    await ApiClient.instance.post('/mobile/staff/$id/persetujuan/foto-wajah',
        body: {'versi': versi});
  }
}
