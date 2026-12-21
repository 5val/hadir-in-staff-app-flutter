// ============================================================
// STAFFSYNC MODELS
// ============================================================

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'subscription_info.dart';

class AppSession {
  static UserProfile? _currentUser;

  static UserProfile get currentUser => _currentUser ?? SampleData._users.first;

  static bool get isSupervisor => currentUser.role == UserRole.supervisor;
  static bool get isAdmin => currentUser.role == UserRole.admin;

  static void setUser(String username, String password) {
    try {
      _currentUser = SampleData._users.firstWhere(
        (u) => u.username == username && u.password == password,
      );
    } catch (_) {}
  }

  static void setUserById(String id) {
    try {
      _currentUser = SampleData._users.firstWhere(
        (u) => u.id == id,
      );
    } catch (_) {}
  }

  static void setUserByPhone(String phone) {
    try {
      final user = findUserByPhone(phone);
      if (user != null) {
        _currentUser = user;
      }
    } catch (_) {}
  }

  /// Profil staff asli dari backend (diisi setelah hidrasi di MainScreen).
  static StaffProfile? staff;

  /// Set profil staff dari backend & sinkronkan [currentUser] agar seluruh
  /// layar yang membaca AppSession.currentUser menampilkan data asli.
  static void setStaff(StaffProfile profile) {
    staff = profile;
    _currentUser = profile.toUserProfile();
  }

  static void clearUser() {
    _currentUser = null;
    staff = null;
  }

  static void updateEmail(String newEmail) {
    final current = currentUser;
    final updated = current.copyWith(email: newEmail);
    _currentUser = updated;

    final index = SampleData._users.indexWhere((u) => u.id == updated.id);
    if (index != -1) {
      SampleData._users[index] = updated;
    }
  }

  static void updatePhoneNumber(String newPhone) {
    final current = currentUser;
    final updated = current.copyWith(phoneNumber: newPhone);
    _currentUser = updated;

    final index = SampleData._users.indexWhere((u) => u.id == updated.id);
    if (index != -1) {
      SampleData._users[index] = updated;
    }
  }

  /// Returns UserProfile if credentials valid, else null.
  static UserProfile? validateLogin(String username, String password) {
    try {
      return SampleData._users.firstWhere(
        (u) =>
            (u.employeeId.toLowerCase() == username.toLowerCase() ||
                u.username.toLowerCase() == username.toLowerCase()) &&
            u.password == password,
      );
    } catch (_) {
      return null;
    }
  }

  static UserProfile? findUserByPhone(String phone) {
    try {
      final normalizedInput = phone.replaceAll(RegExp(r'\D'), '');
      if (normalizedInput.isEmpty) return null;
      return SampleData._users.firstWhere((u) {
        final normalizedUser = u.phoneNumber.replaceAll(RegExp(r'\D'), '');
        // Match exact or trailing suffix if length is sufficient (e.g. 0812... vs 62812...)
        if (normalizedInput == normalizedUser) return true;
        if (normalizedInput.length >= 9 && normalizedUser.length >= 9) {
          final suffixInput =
              normalizedInput.substring(normalizedInput.length - 9);
          final suffixUser =
              normalizedUser.substring(normalizedUser.length - 9);
          return suffixInput == suffixUser;
        }
        return false;
      });
    } catch (_) {
      return null;
    }
  }
}

// ── Position Master ──────────────────────────────────────────
class PositionModel {
  final String id;
  final String name;
  final String divisionId;
  final int annualLeaveQuota;
  final int earlyCheckoutToleranceMinutes;
  final int minLeaveAdvanceDays;
  final int payrollPeriodDays;
  final bool payrollEndMonth;
  final int operationalHours;
  final int extraHourAllowance;
  final PayrollType payrollType;

  // Tambahan properti baru untuk salary_screen
  final int baseSalary;
  final int dailyBonus;
  final int healthAllowance;
  final int transportAllowance;
  final int salaryDisbursementDay;

  const PositionModel({
    required this.id,
    required this.name,
    required this.divisionId,
    required this.annualLeaveQuota,
    required this.earlyCheckoutToleranceMinutes,
    required this.minLeaveAdvanceDays,
    required this.payrollPeriodDays,
    required this.operationalHours,
    required this.extraHourAllowance,
    required this.payrollType,
    this.payrollEndMonth = true,
    // Require properti baru
    required this.baseSalary,
    required this.dailyBonus,
    required this.healthAllowance,
    required this.transportAllowance,
    required this.salaryDisbursementDay,
  });
}

enum PayrollType { weekly, biweekly, monthly }

// ── Division ─────────────────────────────────────────────────
class DivisionModel {
  final String id;
  final String name;

  const DivisionModel({required this.id, required this.name});
}

// ── Shift ────────────────────────────────────────────────────
class ShiftModel {
  final String id;
  final String name;
  final TimeOfDay startTime;
  final TimeOfDay endTime;
  final int breakDurationMinutes;

  // Sprint 3: jam istirahat TETAP dari Shift (`Shift.jamIstirahatMulai`/
  // `jamIstirahatSelesai`, "HH:mm"), dipakai sebagai target countdown
  // istirahat yang selalu mengarah ke jam SELESAI tetap, bukan durasi
  // sejak staff menekan tombol. Null bila Shift tidak punya jam istirahat
  // terkonfigurasi (mengikuti nullability kolom di backend) — di kasus itu
  // UI fallback ke [breakDurationMinutes].
  final String? jamIstirahatMulai;
  final String? jamIstirahatSelesai;

  const ShiftModel({
    required this.id,
    required this.name,
    required this.startTime,
    required this.endTime,
    this.breakDurationMinutes = 60,
    this.jamIstirahatMulai,
    this.jamIstirahatSelesai,
  });

  String get startTimeStr =>
      '${startTime.hour.toString().padLeft(2, '0')}:${startTime.minute.toString().padLeft(2, '0')}';
  String get endTimeStr =>
      '${endTime.hour.toString().padLeft(2, '0')}:${endTime.minute.toString().padLeft(2, '0')}';

  Duration get workDuration {
    final start = startTime.hour * 60 + startTime.minute;
    final end = endTime.hour * 60 + endTime.minute;
    return Duration(minutes: end - start - breakDurationMinutes);
  }
}

// ── User Profile ──────────────────────────────────────────────
class UserProfile {
  final String id;
  final String name;
  final String username;
  final String password;
  final String employeeId;
  final String nik; // ← Nomor Induk Karyawan, dipakai di slip PDF
  final String positionId;
  final String divisionId;
  final String email;
  final String phoneNumber;
  final UserRole role;
  final ShiftModel currentShift;
  final PositionModel position;
  final int points;
  final double maxOvertimeHours;

  const UserProfile({
    required this.id,
    required this.name,
    required this.username,
    required this.password,
    required this.employeeId,
    this.nik = '-',
    required this.positionId,
    required this.divisionId,
    required this.email,
    required this.phoneNumber,
    required this.role,
    required this.currentShift,
    required this.position,
    this.points = 0,
    this.maxOvertimeHours = 4.0,
  });

  UserProfile copyWith({int? points, String? email, String? phoneNumber}) =>
      UserProfile(
        id: id,
        name: name,
        username: username,
        password: password,
        employeeId: employeeId,
        nik: nik,
        positionId: positionId,
        divisionId: divisionId,
        email: email ?? this.email,
        phoneNumber: phoneNumber ?? this.phoneNumber,
        role: role,
        currentShift: currentShift,
        position: position,
        points: points ?? this.points,
        maxOvertimeHours: maxOvertimeHours,
      );
}

enum UserRole { staff, supervisor, admin }

// ── Attendance ────────────────────────────────────────────────
class AttendanceRecord {
  final String id;

  /// Tanggal CHECK-IN (`Attendance.tanggalMasuk`). Ini tetap identitas satu
  /// baris absensi: shift malam yang masuk tanggal N dan pulang tanggal N+1
  /// tetap SATU baris, milik tanggal N.
  final DateTime date;

  /// Tanggal CHECK-OUT (`Attendance.tanggalKeluar`), null bila belum
  /// check-out. Untuk shift siang nilainya sama dengan [date]; untuk shift
  /// malam ia [date] + 1 hari. Ditambahkan 2026-09-11 bersamaan dengan
  /// pemecahan kolom tanggal di backend — sebelumnya tanggal check-out tidak
  /// pernah tersimpan sehingga [workDuration] shift malam selalu 0.
  final DateTime? dateKeluar;
  final DateTime? checkIn;
  final DateTime? checkOut;
  final DateTime? breakStart;
  final DateTime? breakEnd;
  final AttendanceStatus status;
  final String? locationLabel;
  final bool useGps;
  final int? lateMinutes;
  final int? overtimeMinutes;
  final int pointsEarned;
  final String? overtimeReason;
  final bool overtimeApplied;
  final RequestStatus overtimeStatus;

  // ── Fase 8: kolom nyata dari tabel `attendance` ──────────────────
  /// Total menit istirahat hari itu (`Attendance.breakDurasi`), akumulatif.
  /// Ini satu-satunya data istirahat yang disimpan — TIDAK ada jam mulai/
  /// selesai istirahat sebagai data yang ditampilkan.
  final int breakMinutes;

  /// Sedang istirahat sekarang (`Attendance.breakMulaiAt` masih terisi).
  final bool isOnBreak;

  /// Kapan istirahat yang sedang berjalan dimulai — dipakai HANYA untuk
  /// menghitung timer berjalan di layar, tidak pernah ditampilkan sebagai jam.
  final DateTime? breakStartedAt;

  /// Uang makan yang didapat hari itu (`Attendance.uangMakan`), rupiah.
  final int uangMakan;

  /// Foto absensi (URL Drive / path server), kosong bila tidak ada.
  final String fotoMasuk;
  final String fotoKeluar;

  /// MOMEN NYATA baris absensi ini dibuat (`Attendance.createdAt`) —
  /// yaitu detik saat tombol check-in benar-benar ditekan, menurut jam SERVER.
  ///
  /// Berbeda dari [checkIn] yang merupakan JAM TERCATAT ("08:05") dan bisa
  /// saja bukan waktu sungguhan (mis. jam yang di-hardcode saat pengujian,
  /// atau entri manual admin). Timer "waktu kerja" di layar dihitung dari
  /// SINI supaya selalu mulai 00:00:00 tepat saat check-in, bukan melompat ke
  /// selisih terhadap jam masuk yang tercatat.
  final DateTime? recordedAt;

  /// Terakhir kali baris ini diubah (`Attendance.updatedAt`). Dipakai sebagai
  /// perkiraan momen check-out untuk membekukan timer setelah pulang.
  final DateTime? lastUpdatedAt;

  // ── 2026-09-10: snapshot 5 term Shift, diambil SEKALI saat check-in ────
  //
  // Bugfix "mid-shift Shift edit" (lihat `resolveShiftTerms` di backend,
  // `docs/api-contracts/sprint3.md` entri "Attendance shift-terms snapshot").
  // Semua null berarti belum ada sesi terbuka hari ini LEWAT jalur ini, atau
  // baris pra-migrasi -- pemanggil HARUS jatuh balik ke nilai Shift LIVE
  // (office-wide, `CalendarService`) di kasus itu, persis seperti fallback
  // backend sendiri. Jangan mengarang nilai default di sini.
  final String? jamMasukShiftSnapshot;
  final String? jamPulangShiftSnapshot;
  final int? toleransiMasukSnapshot;
  final int? toleransiPulangSnapshot;
  final int? durasiIstirahatSnapshot;

  const AttendanceRecord({
    required this.id,
    required this.date,
    this.dateKeluar,
    this.checkIn,
    this.checkOut,
    this.breakStart,
    this.breakEnd,
    required this.status,
    this.locationLabel,
    this.useGps = false,
    this.lateMinutes,
    this.overtimeMinutes,
    this.pointsEarned = 0,
    this.overtimeReason,
    this.overtimeApplied = false,
    this.overtimeStatus = RequestStatus.pending,
    this.breakMinutes = 0,
    this.isOnBreak = false,
    this.breakStartedAt,
    this.uangMakan = 0,
    this.fotoMasuk = '',
    this.fotoKeluar = '',
    this.recordedAt,
    this.lastUpdatedAt,
    this.jamMasukShiftSnapshot,
    this.jamPulangShiftSnapshot,
    this.toleransiMasukSnapshot,
    this.toleransiPulangSnapshot,
    this.durasiIstirahatSnapshot,
  });

  /// Bangun dari JSON backend (/api/mobile/staff/:id/attendance).
  /// Backend menyimpan `tanggal` (ISO date), `checkIn`/`checkOut` "HH:mm",
  /// `status` (hadir|terlambat|izin|cuti|alpha|pulang_awal), `keterlambatan`,
  /// `lembur`, `lokasi`.
  factory AttendanceRecord.fromApi(Map<String, dynamic> j) {
    // Backend mengirim `tanggal` sebagai local-midnight yang diserialisasi ke
    // UTC (mis. "…T17:00:00.000Z" untuk WIB). Konversi ke lokal dulu agar
    // komponen tanggalnya tidak mundur satu hari.
    // `tanggalMasuk` adalah nama kolom sejak 2026-09-11; `tanggal` dibaca
    // sebagai cadangan supaya app ini tetap jalan terhadap backend versi lama
    // (backend baru juga masih mengirim alias itu — lihat
    // `serializeAttendance` di routes/mobile/attendance.ts).
    DateTime? parseTanggal(dynamic raw) {
      final p = DateTime.tryParse((raw ?? '').toString())?.toLocal();
      return p == null ? null : DateTime(p.year, p.month, p.day);
    }

    final base = parseTanggal(j['tanggalMasuk'] ?? j['tanggal']) ?? DateTime.now();
    final baseKeluar = parseTanggal(j['tanggalKeluar']);

    DateTime? combineOn(DateTime day, dynamic hhmm) {
      final s = hhmm?.toString() ?? '';
      final parts = s.split(':');
      if (parts.length < 2) return null;
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      if (h == null || m == null) return null;
      return DateTime(day.year, day.month, day.day, h, m);
    }

    DateTime? combine(dynamic hhmm) => combineOn(base, hhmm);

    /// Jam check-out DITEMPELKAN pada tanggal keluarnya, bukan pada tanggal
    /// masuk. Ini yang membuat shift malam benar: check-in 22:00 tanggal N,
    /// check-out 05:00 tanggal N+1 -> durasi 7 jam. Sebelum kolom
    /// `tanggalKeluar` ada, keduanya ditempel pada tanggal yang sama sehingga
    /// selisihnya negatif dan `workDuration` selalu jatuh ke 0.
    ///
    /// Bila `tanggalKeluar` tidak dikirim (baris pra-migrasi / backend lama),
    /// dipakai tebakan yang sama seperti di server: jam check-out yang lebih
    /// kecil dari jam check-in hanya mungkin berarti menyeberang tengah malam.
    DateTime? combineCheckOut(dynamic hhmm) {
      final onKeluar = baseKeluar == null ? null : combineOn(baseKeluar, hhmm);
      if (onKeluar != null) return onKeluar;
      final onBase = combineOn(base, hhmm);
      if (onBase == null) return null;
      final masuk = combineOn(base, j['checkIn']);
      if (masuk != null && onBase.isBefore(masuk)) {
        return onBase.add(const Duration(days: 1));
      }
      return onBase;
    }

    AttendanceStatus mapStatus(String s) {
      switch (s) {
        case 'terlambat':
          return AttendanceStatus.late;
        case 'izin':
        case 'cuti':
          return AttendanceStatus.leave;
        case 'alpha':
          return AttendanceStatus.absent;
        default:
          return AttendanceStatus.present;
      }
    }

    int? asIntN(dynamic v) =>
        v == null ? null : (v is num ? v.toInt() : int.tryParse('$v'));
    final lokasi = (j['lokasi'] ?? '').toString();

    // Fase 8: `breakMulaiAt` non-null berarti staff SEDANG istirahat.
    final breakMulaiAt =
        DateTime.tryParse((j['breakMulaiAt'] ?? '').toString())?.toLocal();

    return AttendanceRecord(
      id: (j['id'] ?? '').toString(),
      date: base,
      dateKeluar: baseKeluar,
      checkIn: combine(j['checkIn']),
      checkOut: combineCheckOut(j['checkOut']),
      status: mapStatus((j['status'] ?? '').toString()),
      locationLabel: lokasi.isEmpty ? null : lokasi,
      useGps: true,
      lateMinutes: asIntN(j['keterlambatan']),
      overtimeMinutes: asIntN(j['lembur']),
      breakMinutes: asIntN(j['breakDurasi']) ?? 0,
      isOnBreak: breakMulaiAt != null,
      breakStartedAt: breakMulaiAt,
      uangMakan: asIntN(j['uangMakan']) ?? 0,
      fotoMasuk: (j['fotoMasuk'] ?? '').toString(),
      fotoKeluar: (j['fotoKeluar'] ?? '').toString(),
      recordedAt: DateTime.tryParse((j['createdAt'] ?? '').toString())?.toLocal(),
      lastUpdatedAt:
          DateTime.tryParse((j['updatedAt'] ?? '').toString())?.toLocal(),
      jamMasukShiftSnapshot: j['jamMasukShiftSnapshot']?.toString(),
      jamPulangShiftSnapshot: j['jamPulangShiftSnapshot']?.toString(),
      toleransiMasukSnapshot: asIntN(j['toleransiMasukSnapshot']),
      toleransiPulangSnapshot: asIntN(j['toleransiPulangSnapshot']),
      durasiIstirahatSnapshot: asIntN(j['durasiIstirahatSnapshot']),
    );
  }

  /// true bila check-out terjadi di hari kalender BERIKUTNYA dari check-in
  /// (shift malam). Dibaca dari FAKTA [dateKeluar] bila tersedia; kalau tidak,
  /// dari perbandingan jam — sama seperti `isCheckoutNextDay` di backend.
  bool get checkoutNextDay {
    if (dateKeluar != null) return dateKeluar!.isAfter(date);
    if (checkIn == null || checkOut == null) return false;
    return checkOut!.isBefore(checkIn!);
  }

  /// Durasi kerja bersih = (checkout - checkin) - durasi istirahat.
  ///
  /// Fase 8: durasi istirahat kini diambil dari [breakMinutes] (kolom
  /// `Attendance.breakDurasi` di DB) — sebelumnya dihitung dari
  /// breakStart/breakEnd yang tidak pernah terisi dari backend sama sekali,
  /// sehingga istirahat tidak pernah benar-benar dipotong dari jam kerja.
  Duration? get workDuration {
    if (checkIn == null || checkOut == null) return null;
    final raw = checkOut!.difference(checkIn!);
    final breakDur = breakMinutes > 0
        ? Duration(minutes: breakMinutes)
        : ((breakStart != null && breakEnd != null)
            ? breakEnd!.difference(breakStart!)
            : Duration.zero);
    final net = raw - breakDur;
    return net.isNegative ? Duration.zero : net;
  }

  AttendanceRecord copyWith({
    String? id,
    DateTime? date,
    DateTime? dateKeluar,
    DateTime? checkIn,
    DateTime? checkOut,
    DateTime? breakStart,
    DateTime? breakEnd,
    AttendanceStatus? status,
    String? locationLabel,
    bool? useGps,
    int? lateMinutes,
    int? overtimeMinutes,
    int? pointsEarned,
    String? overtimeReason,
    bool? overtimeApplied,
    RequestStatus? overtimeStatus,
    int? breakMinutes,
    bool? isOnBreak,
    DateTime? breakStartedAt,
    int? uangMakan,
    String? fotoMasuk,
    String? fotoKeluar,
  }) {
    return AttendanceRecord(
      id: id ?? this.id,
      date: date ?? this.date,
      dateKeluar: dateKeluar ?? this.dateKeluar,
      checkIn: checkIn ?? this.checkIn,
      checkOut: checkOut ?? this.checkOut,
      breakStart: breakStart ?? this.breakStart,
      breakEnd: breakEnd ?? this.breakEnd,
      status: status ?? this.status,
      locationLabel: locationLabel ?? this.locationLabel,
      useGps: useGps ?? this.useGps,
      lateMinutes: lateMinutes ?? this.lateMinutes,
      overtimeMinutes: overtimeMinutes ?? this.overtimeMinutes,
      pointsEarned: pointsEarned ?? this.pointsEarned,
      overtimeReason: overtimeReason ?? this.overtimeReason,
      overtimeApplied: overtimeApplied ?? this.overtimeApplied,
      overtimeStatus: overtimeStatus ?? this.overtimeStatus,
      breakMinutes: breakMinutes ?? this.breakMinutes,
      isOnBreak: isOnBreak ?? this.isOnBreak,
      breakStartedAt: breakStartedAt ?? this.breakStartedAt,
      uangMakan: uangMakan ?? this.uangMakan,
      fotoMasuk: fotoMasuk ?? this.fotoMasuk,
      fotoKeluar: fotoKeluar ?? this.fotoKeluar,
    );
  }
}

enum AttendanceStatus { present, late, absent, leave, holiday }

// ── Leave Request ─────────────────────────────────────────────
class LeaveRequest {
  final String id;
  final LeaveType type;
  final DateTime startDate;
  final DateTime endDate;
  final RequestStatus status;
  final String? reason;
  final String? adminNote;
  final String? employeeName;
  final List<String> attachmentPaths;
  final List<AllowanceType> allowances;
  final DateTime submittedAt;

  /// Jumlah hari sebenarnya dari server (`LeaveRequest.jumlahHari` --
  /// `lib/leave-days.ts`, dihitung dari hari kerja shift staff dan TIDAK
  /// menghitung hari libur). Null hanya untuk baris lama/tanpa nilai ini.
  ///
  /// BUG DIPERBAIKI 2026-09-22: [dayCount] di bawah sebelumnya SELALU
  /// menghitung mentah dari tanggal (`endDate - startDate + 1`), yang ikut
  /// menghitung hari libur -- untuk pengajuan yang menyeberangi hari libur,
  /// durasi di detail app jadi lebih besar dari yang sebenarnya, berbeda
  /// dari web (sudah benar sejak F0, membaca `jumlahHari` server) dan dari
  /// `sisaCuti` yang benar-benar dipotong.
  final int? jumlahHari;

  const LeaveRequest({
    required this.id,
    required this.type,
    required this.startDate,
    required this.endDate,
    required this.status,
    this.reason,
    this.adminNote,
    this.attachmentPaths = const [],
    this.allowances = const [],
    this.employeeName,
    required this.submittedAt,
    this.jumlahHari,
  });

  /// Durasi yang ditampilkan: `jumlahHari` server bila ada (sudah
  /// mengecualikan hari libur), kalau tidak jatuh ke hitungan tanggal mentah
  /// (kalender lama pra-F0, atau data lokal sebelum sinkron ke server).
  int get dayCount => jumlahHari ?? (endDate.difference(startDate).inDays + 1);

  /// Bangun dari JSON backend (/api/mobile/staff/:id/leave).
  /// Backend: `tipe` (Cuti|Izin|Sakit|Dinas), `subTipe`, `alasan`,
  /// `tanggalMulai`/`tanggalSelesai` (ISO date), `status`, `alasanTolak`,
  /// `diajukanPada`.
  factory LeaveRequest.fromApi(Map<String, dynamic> j) {
    LeaveType mapType(String tipe, String subTipe) {
      switch (tipe) {
        case 'Cuti':
          return LeaveType.annual;
        case 'Sakit':
          return LeaveType.sick;
        case 'Dinas':
          return LeaveType.dinas;
        case 'Izin':
        case 'Ijin': // enum DB memakai ejaan "Ijin"
          return subTipe.toLowerCase().contains('seminar')
              ? LeaveType.seminar
              : LeaveType.school;
        default:
          return LeaveType.school;
      }
    }

    RequestStatus mapStatus(String s) {
      switch (s) {
        case 'approved':
          return RequestStatus.approved;
        case 'rejected':
          return RequestStatus.rejected;
        default:
          return RequestStatus.pending;
      }
    }

    DateTime parseDate(dynamic v) {
      final p = DateTime.tryParse(v?.toString() ?? '');
      return p == null ? DateTime.now() : DateTime(p.year, p.month, p.day);
    }

    DateTime parseTs(dynamic v) =>
        DateTime.tryParse(v?.toString() ?? '')?.toLocal() ?? DateTime.now();

    final tolak = (j['alasanTolak'] ?? '').toString();

    return LeaveRequest(
      id: (j['id'] ?? '').toString(),
      type: mapType((j['tipe'] ?? '').toString(), (j['subTipe'] ?? '').toString()),
      startDate: parseDate(j['tanggalMulai']),
      endDate: parseDate(j['tanggalSelesai']),
      status: mapStatus((j['status'] ?? '').toString()),
      reason: (j['alasan'] ?? '').toString(),
      adminNote: tolak.isEmpty ? null : tolak,
      submittedAt: parseTs(j['diajukanPada']),
      jumlahHari: (j['jumlahHari'] as num?)?.toInt(),
      // Fase 8: terisi ketika backend menyertakan relasi `staff` — yaitu
      // pada endpoint pengajuan BAWAHAN, di mana kartu harus menampilkan
      // nama pengaju. Untuk pengajuan sendiri relasi ini tidak dikirim dan
      // nilainya tetap null (layar riwayat sendiri memang tidak memakainya).
      employeeName: j['staff'] is Map
          ? ((j['staff'] as Map)['nama'] ?? '').toString()
          : null,
    );
  }
}

enum LeaveType { annual, sick, seminar, school, dinas }

enum RequestStatus { pending, approved, rejected }

enum AllowanceType { health, accommodation, transport, spp }

// ── Salary Slip ───────────────────────────────────────────────
/// Kelompok komponen gaji — Fase 8.
///
/// Struktur slip mengikuti aturan yang diminta:
///   Gaji Bersih   = pendapatan pokok (gaji pokok, bonus, lembur, THR)
///                   dikurangi PPh 21
///   Take Home Pay = Gaji Bersih + Tunjangan − Potongan
///
/// Karena itu komponen tidak lagi cukup dibedakan "pendapatan vs potongan"
/// saja — tunjangan harus bisa dipisahkan dari pendapatan pokok, dan PPh
/// harus bisa dipisahkan dari potongan lain.
enum SalaryGroup {
  /// Gaji pokok, bonus tepat waktu/kehadiran, lembur, THR.
  pendapatanPokok,

  /// Tunjangan + fasilitas + uang makan — ditampilkan DI BAWAH gaji bersih.
  tunjangan,

  /// PPh 21 — dipotong untuk mendapat "gaji bersih".
  pajak,

  /// Denda keterlambatan, potongan alpha, BPJS — dipotong dari gaji bersih
  /// untuk mendapat take home pay.
  potongan,
}

class SalaryComponent {
  /// Kunci baris yang sama dengan server (`lib/slip-revision-diff.ts`):
  /// `col:<kolom>`, `tunjangan:<nama>`, `fasilitas:<kategori>`. Dipakai untuk
  /// mencocokkan baris dengan bagian yang ditolak staff dan revisi HR.
  final String key;
  final String label;
  final String note;
  final int amount;
  final SalaryGroup group;

  /// Sprint 2 EPIC 9: komponen ini TAMPIL di rincian tapi TIDAK ikut menambah
  /// Take Home Pay (`gajiNetto` server). Yang masuk kategori ini:
  ///   - tunjangan dengan `bentuk: "barang"` (kena pajak, tapi bukan uang tunai)
  ///   - semua item Fasilitas (natura — hanya kelebihan di atas batas yang kena
  ///     pajak, nominalnya sendiri tidak pernah ditransfer)
  ///   - uang makan (dijumlah live dari Attendance, backend belum wire ke
  ///     `gajiNetto`)
  /// Dipakai UI untuk menandai baris dengan badge, supaya staff tidak bingung
  /// kenapa jumlah rincian tunjangan lebih besar dari yang menambah THP.
  final bool excludedFromThp;

  const SalaryComponent({
    this.key = '',
    required this.label,
    this.note = '',
    required this.amount,
    required this.group,
    this.excludedFromThp = false,
  });

  /// Kompatibilitas dengan layar lama yang hanya mengenal "potongan atau bukan".
  bool get isDeduction =>
      group == SalaryGroup.pajak || group == SalaryGroup.potongan;

  /// [note] + penjelasan eksplisit kalau komponen ini tidak menambah THP.
  /// Dipakai di media yang tidak bisa menampilkan badge (PDF cetak slip);
  /// di layar, badge "Di luar THP" yang membawa informasi ini.
  String get noteWithThpNotice {
    if (!excludedFromThp) return note;
    const notice = 'tidak termasuk gaji bersih';
    return note.isEmpty ? notice : '$note — $notice';
  }
}

class LeaveRecord {
  final String reason;
  final DateTime startDate;
  final DateTime endDate;
  final int totalDays;
  final String status; // 'Disetujui' | 'Ditolak' | 'Menunggu'

  const LeaveRecord({
    required this.reason,
    required this.startDate,
    required this.endDate,
    required this.totalDays,
    required this.status,
  });
}

/// "12 Okt 2026, 14.05" (locale id_ID; locale default bila belum
/// di-inisialisasi, mis. di test).
String formatTanggalJam(DateTime d) {
  try {
    return DateFormat('dd MMM yyyy, HH.mm', 'id_ID').format(d);
  } catch (_) {
    return DateFormat('dd MMM yyyy, HH.mm').format(d);
  }
}

/// Satu baris slip yang diubah admin/manajer setelah staff menolak (dari
/// `slip_gaji.revisions[].perubahan`, lihat backend lib/slip-revision-diff.ts).
class SlipLineRevision {
  final String key;
  final String label;
  final int sebelum;
  final int sesudah;
  final String? oleh;
  final DateTime? pada;
  final String? alasan;

  const SlipLineRevision({
    required this.key,
    required this.label,
    required this.sebelum,
    required this.sesudah,
    this.oleh,
    this.pada,
    this.alasan,
  });

  /// Gabungkan semua revisi SETELAH [ditolakAt] per kunci baris: `sebelum`
  /// dari revisi pertama, `sesudah`/oleh/pada dari yang terakhir. Baris yang
  /// akhirnya kembali ke angka semula tidak ditandai. Revisi sebelum staff
  /// menolak tidak relevan (staff tidak pernah melihat angka lamanya).
  static Map<String, SlipLineRevision> sinceRejection(
      Object? raw, DateTime? ditolakAt) {
    if (ditolakAt == null || raw is! List) return const {};
    final out = <String, SlipLineRevision>{};
    for (final rev in raw.whereType<Map>()) {
      final at = DateTime.tryParse((rev['editedAt'] ?? '').toString())?.toLocal();
      if (at == null || !at.isAfter(ditolakAt)) continue;
      final changes = rev['perubahan'];
      if (changes is! List) continue;
      final nama = (rev['editedByNama'] ?? rev['editedBy'] ?? '').toString().trim();
      final alasan = (rev['reason'] ?? '').toString().trim();
      for (final c in changes.whereType<Map>()) {
        final key = (c['key'] ?? '').toString();
        if (key.isEmpty) continue;
        final prev = out[key];
        out[key] = SlipLineRevision(
          key: key,
          label: (c['label'] ?? key).toString(),
          sebelum: prev?.sebelum ?? (c['sebelum'] as num?)?.toInt() ?? 0,
          sesudah: (c['sesudah'] as num?)?.toInt() ?? 0,
          oleh: nama.isEmpty ? null : nama,
          pada: at,
          alasan: alasan.isEmpty ? null : alasan,
        );
      }
    }
    out.removeWhere((_, r) => r.sebelum == r.sesudah);
    return out;
  }
}

class SalarySlip {
  /// `slip_gaji.id` -- dibutuhkan untuk konfirmasi/tolak dan unduh PDF.
  final String id;

  /// Kunci periode dari server: "2026-08" (Bulanan), "2026-W37" (Mingguan,
  /// minggu ISO) atau "2026-09-10" (Harian).
  final String periodeKey;

  /// Status alur konfirmasi (lihat backend `lib/slip-status.ts`). Slip `draft`
  /// tidak pernah dikirim ke app. Nilai yang mungkin di sini:
  /// `menunggu_konfirmasi` | `dikonfirmasi` | `ditolak` | `terkunci`.
  final String statusSlip;

  /// Alasan yang staff tulis saat menolak slip (hanya terisi setelah ditolak).
  final String? alasanTolak;

  /// `slip_gaji.dikirimKonfirmasiAt` persis seperti dikirim server (string
  /// ISO, TIDAK diparse ulang). Dikirim balik pada konfirmasi/tolak supaya
  /// server bisa menolak (409) bila HR sudah memperbarui slip sejak staff
  /// membukanya. Null di server lama.
  final String? dikirimKonfirmasiAt;

  /// `slip_gaji.createdAt` (null di server lama). Dipakai menentukan tipe
  /// periode terkini bila `dikirimKonfirmasiAt` kosong.
  final DateTime? createdAt;

  /// Alasan tolak yang boleh ditampilkan: hanya selama status sekarang
  /// `ditolak`. Setelah HR menghitung ulang/kirim ulang, alasan lama hanya
  /// riwayat dan disembunyikan.
  String? get alasanTolakTampil => statusSlip == 'ditolak' ? alasanTolak : null;

  /// Server: true hanya bila slip sudah `terkunci`. Selama false app HANYA
  /// boleh menampilkan -- tanpa tombol unduh/simpan (permintaan klien).
  final bool bisaUnduh;

  final String period;
  final DateTime periodStart;
  final DateTime periodEnd;
  final String transferBy;
  final List<SalaryComponent> components;
  final int workingDays;
  final int presentDays;
  final int lateDays;
  final int overtimeHours;
  final int? leaveDays;
  final int? permissionDays;
  final List<LeaveRecord>? leaveHistory;
  final List<LeaveRecord>? permissionHistory;

  /// ANGKA TAKE HOME PAY RESMI dari server (`slip_gaji.gajiNetto`) — jumlah
  /// yang benar-benar ditransfer HRD. JANGAN dihitung ulang di client: server
  /// (`payroll-calc.ts`) sudah memakai formula resmi
  /// `gajiNetto = totalPendapatan + totalTunjanganUang`, di mana
  /// `totalPendapatan` sudah memperhitungkan PPh 21 dan potongan BPJS staff.
  final int gajiNetto;

  /// `slip_gaji.totalTunjanganUang` — HANYA tunjangan `bentuk: "uang"`, yaitu
  /// bagian tunjangan yang benar-benar menambah [gajiNetto]. Tunjangan
  /// `bentuk: "barang"`, Fasilitas, dan uang makan TIDAK termasuk di sini.
  final int totalTunjanganUang;

  /// Kapan HR menyetujui slip ini untuk dicairkan (`slip_gaji.siapDicairkanAt`);
  /// null bila belum / batal disetujui / server versi lama.
  final DateTime? siapDicairkanAt;

  /// `unpaid` | `paid` (`slip_gaji.statusBayar`). Default `unpaid`.
  final String statusBayar;

  /// `harian` | `mingguan` | `bulanan`. Dari server (`periodeType`); bila
  /// tidak ada diturunkan dari bentuk kunci periode (lihat [inferPeriodeType]).
  final String periodeType;

  /// Kapan & oleh siapa (nama admin) gaji dicairkan (`paidAt`/`paidOleh`).
  final DateTime? paidAt;
  final String? paidOleh;

  /// Flag server: staff masih boleh membatalkan persetujuannya. Null = server
  /// lama tidak mengirim -> diturunkan di [bisaBatalSetujuEfektif].
  final bool? bisaBatalSetuju;

  /// Flag server: slip ini menunggu tindakan staff. Null = turunan status.
  final bool? perluAksiServer;

  /// Flag server: bukti pembayaran tersedia. Null = turunan status bayar.
  final bool? adaBuktiBayarServer;

  /// Bukti transfer milik batch pencairan gabungan (lebih dari satu slip):
  /// disimpan HR, staff tidak boleh melihatnya. Absen = false.
  final bool buktiGabungan;

  /// Server: staff masih boleh menolak. Penolakan hanya boleh SEKALI per slip;
  /// slip yang sudah pernah ditolak lalu dikirim ulang HR hanya bisa dikonfirmasi.
  final bool bisaTolak;

  /// Kapan staff menolak (bertahan setelah HR mengirim ulang). Null = belum
  /// pernah ditolak. Batal-setuju juga mengisinya (slip menjadi `ditolak`),
  /// jadi ini jangkar diff revisi, BUKAN penanda jatah Tolak terpakai.
  final DateTime? ditolakAt;

  /// Kapan jatah Tolak sekali terpakai (hanya diisi oleh Tolak sungguhan,
  /// bukan batal-setuju). Null = jatah masih utuh.
  final DateTime? tolakDipakaiAt;

  /// Kunci baris yang dicentang staff saat menolak (lihat [SalaryComponent.key];
  /// plus `umum:kehadiran` / `umum:thp`).
  final List<String> bagianTolak;

  /// Revisi HR SETELAH staff menolak, per kunci baris (sebelum -> sesudah
  /// digabung dari semua revisi sejak penolakan).
  final Map<String, SlipLineRevision> revisi;

  const SalarySlip({
    required this.id,
    required this.periodeKey,
    required this.statusSlip,
    required this.alasanTolak,
    this.dikirimKonfirmasiAt,
    this.createdAt,
    required this.bisaUnduh,
    required this.period,
    required this.periodStart,
    required this.periodEnd,
    required this.transferBy,
    required this.components,
    required this.workingDays,
    required this.presentDays,
    required this.lateDays,
    required this.overtimeHours,
    required this.leaveDays,
    required this.permissionDays,
    required this.leaveHistory,
    required this.permissionHistory,
    required this.gajiNetto,
    required this.totalTunjanganUang,
    this.siapDicairkanAt,
    this.statusBayar = 'unpaid',
    this.periodeType = 'bulanan',
    this.paidAt,
    this.paidOleh,
    this.bisaBatalSetuju,
    this.perluAksiServer,
    this.adaBuktiBayarServer,
    this.buktiGabungan = false,
    bool? bisaTolak,
    this.ditolakAt,
    this.tolakDipakaiAt,
    this.bagianTolak = const [],
    this.revisi = const {},
  }) : bisaTolak = bisaTolak ??
            (statusSlip == 'menunggu_konfirmasi' && tolakDipakaiAt == null);

  /// Alias agar kompatibel dengan salary_screen yang pakai `slip.workDays`
  int get workDays => workingDays;

  /// Jumlah hari alpha (tidak hadir tanpa cuti/izin). Cuti & izin dikeluarkan
  /// agar tidak dihitung sebagai ketidakhadiran.
  int get absentDays {
    final absent =
        workingDays - presentDays - (leaveDays ?? 0) - (permissionDays ?? 0);
    return absent < 0 ? 0 : absent;
  }

  /// Bangun dari JSON backend (/api/mobile/staff/:id/gaji/slip).
  /// Backend `SlipGaji` tidak menyimpan rincian kehadiran, jadi statistik
  /// (hari kerja/hadir/cuti/izin + riwayat) dihitung server dari tabel
  /// Attendance & LeaveRequest lalu disertakan di respons.
  factory SalarySlip.fromApi(Map<String, dynamic> j) {
    int gi(String k) => (j[k] as num?)?.toInt() ?? 0;

    List<LeaveRecord> parseHistory(String key) {
      final raw = j[key];
      if (raw is! List) return const [];
      return raw.whereType<Map>().map((m) {
        final map = m.map((k, v) => MapEntry(k.toString(), v));
        DateTime parseDate(String k) =>
            DateTime.tryParse((map[k] ?? '').toString()) ?? DateTime.now();
        return LeaveRecord(
          reason: (map['reason'] ?? '').toString(),
          startDate: parseDate('startDate'),
          endDate: parseDate('endDate'),
          totalDays: (map['totalDays'] as num?)?.toInt() ?? 1,
          status: (map['status'] ?? 'Disetujui').toString(),
        );
      }).toList();
    }

    // Periode bisa Bulanan ("2026-08"), Mingguan ("2026-W37") atau Harian
    // ("2026-09-10"). Dulu hanya bentuk bulanan yang dipahami, jadi slip
    // Mingguan tampil sebagai "Januari 2026". Rentang tanggal memakai snapshot
    // server (`periodeStart`/`periodeEndExclusive`) bila ada.
    final periodeRaw = (j['periode'] ?? '').toString();
    final periode = SalarySlip.parsePeriode(
      periodeRaw,
      startIso: j['periodeStart']?.toString(),
      endExclusiveIso: j['periodeEndExclusive']?.toString(),
    );
    final periodLabel = periode.label;
    final start = periode.start;
    final end = periode.end;

    final components = <SalaryComponent>[];
    void add(SalaryGroup group, String key, String label, String note,
        int amount,
        {bool excludedFromThp = false}) {
      if (amount != 0) {
        components.add(SalaryComponent(
          key: key,
          label: label,
          note: note,
          amount: amount,
          group: group,
          excludedFromThp: excludedFromThp,
        ));
      }
    }

    // ── Pendapatan pokok ──────────────────────────────────────
    add(SalaryGroup.pendapatanPokok, 'col:gajiPokok', 'Gaji Pokok', '', gi('gajiPokok'));
    add(SalaryGroup.pendapatanPokok, 'col:bonusTepat', 'Bonus Tepat Waktu',
        'Per hari absen masuk tepat waktu', gi('bonusTepat'));
    add(SalaryGroup.pendapatanPokok, 'col:bonusKehadiran', 'Bonus Kehadiran',
        'Hadir penuh (hari izin tidak membatalkan)', gi('bonusKehadiran'));
    add(SalaryGroup.pendapatanPokok, 'col:lemburTotal', 'Lembur', '${gi('lemburJam')} jam',
        gi('lemburTotal'));
    add(SalaryGroup.pendapatanPokok, 'col:thrAmount', 'THR', '', gi('thrAmount'));

    // ── Tunjangan (dinamis dari DB) ───────────────────────────
    //
    // Fase 8: dibaca dari `tunjanganBreakdown`/`fasilitasBreakdown` —
    // sebelumnya app membaca 4 kolom lama (tunjanganTransport/Makan/
    // Kesehatan/Tambahan) yang backend sudah tandai DEPRECATED dan selalu
    // isi 0, jadi bagian tunjangan di slip praktis selalu kosong meskipun
    // staff punya tunjangan.
    // Sprint 2 EPIC 9b: setiap item punya `bentuk` ("uang" | "barang") —
    // field ini sudah lama dikirim backend tapi tidak pernah dibaca app.
    // Tunjangan `barang` tetap kena pajak dan tetap ditampilkan, TAPI tidak
    // pernah ikut ke `gajiNetto`/THP karena tidak pernah dicairkan tunai.
    final tunjanganRaw = j['tunjanganBreakdown'];
    if (tunjanganRaw is List) {
      for (final item in tunjanganRaw.whereType<Map>()) {
        final nama = (item['nama'] ?? 'Tunjangan').toString();
        final jumlah = (item['jumlah'] as num?)?.toInt() ?? 0;
        final periode = (item['periode'] ?? '').toString();
        final bentuk = (item['bentuk'] ?? 'uang').toString();
        final isBarang = bentuk == 'barang';
        final note = [
          if (periode == 'harian') 'Dibayar per hari hadir',
          if (isBarang) 'Berbentuk barang',
        ].join(', ');
        add(SalaryGroup.tunjangan, 'tunjangan:$nama', nama, note, jumlah,
            excludedFromThp: isBarang);
      }
    }

    // Fasilitas (natura) — hanya kelebihan di atas batas per kategori yang
    // kena pajak (PP 55/2022 + PMK 66/2023), dan nominalnya TIDAK PERNAH
    // masuk ke `gajiNetto`/THP.
    final fasilitasRaw = j['fasilitasBreakdown'];
    if (fasilitasRaw is List) {
      for (final item in fasilitasRaw.whereType<Map>()) {
        final kategori = (item['kategori'] ?? 'Fasilitas').toString();
        final nominal = (item['nominal'] as num?)?.toInt() ?? 0;
        add(SalaryGroup.tunjangan, 'fasilitas:$kategori', kategori,
            'Natura', nominal,
            excludedFromThp: true);
      }
    }

    // Uang makan — dijumlahkan server dari Attendance.uangMakan per hari.
    // Sejak 2026-08-03 backend sudah me-wire angka ini ke `gajiNetto`
    // (PMK 66/2023: tunjangan berbentuk uang adalah objek PPh21, kena pajak
    // dan ikut Take Home Pay, sama seperti Tunjangan tunai lainnya) — jadi
    // TIDAK ditandai excludedFromThp lagi.
    add(SalaryGroup.tunjangan, 'col:uangMakan', 'Uang Makan',
        '${gi('uangMakanDays')} hari memenuhi syarat', gi('uangMakan'));

    // ── Pajak & potongan ──────────────────────────────────────
    add(SalaryGroup.pajak, 'col:pajakPPh21', 'PPh 21', 'Pajak penghasilan', gi('pajakPPh21'));
    add(SalaryGroup.potongan, 'col:dendaTerlambat', 'Denda Keterlambatan', '', gi('dendaTerlambat'));
    add(SalaryGroup.potongan, 'col:potonganAlpha', 'Potongan Alpha', '', gi('potonganAlpha'));
    // Sprint 2 EPIC 9c: `potonganBPJS` sekarang BISA nonzero (BPJS skema split
    // — sebagian ditanggung perusahaan, sebagian dipotong dari gaji staff).
    // Dulu selalu 0 sehingga baris ini praktis tidak pernah tampil.
    add(SalaryGroup.potongan, 'col:potonganBPJS', 'Potongan BPJS',
        'BPJS bagian karyawan (dipotong dari gaji)', gi('potonganBPJS'));

    final bank = AppSession.staff?.namaBank ?? '';

    DateTime? date(String k) =>
        j[k] == null ? null : DateTime.tryParse(j[k].toString())?.toLocal();
    final ditolakAt = date('ditolakAt');
    final bagianRaw = j['bagianTolak'];
    final paidOleh = (j['paidOleh'] ?? '').toString().trim();

    return SalarySlip(
      id: (j['id'] ?? '').toString(),
      periodeKey: periodeRaw,
      statusSlip: (j['statusSlip'] ?? 'terkunci').toString(),
      alasanTolak: (j['alasanTolak'] is String &&
              (j['alasanTolak'] as String).trim().isNotEmpty)
          ? (j['alasanTolak'] as String)
          : null,
      dikirimKonfirmasiAt: (j['dikirimKonfirmasiAt'] is String &&
              (j['dikirimKonfirmasiAt'] as String).isNotEmpty)
          ? j['dikirimKonfirmasiAt'] as String
          : null,
      // Server yang memutuskan. Bila field tidak ada (backend lama) anggap
      // hanya slip terkunci yang boleh diunduh.
      createdAt: j['createdAt'] == null ? null : DateTime.tryParse(j['createdAt'].toString()),
      bisaUnduh: j['bisaUnduh'] is bool
          ? j['bisaUnduh'] as bool
          : (j['statusSlip'] ?? 'terkunci') == 'terkunci',
      period: periodLabel,
      periodStart: start,
      periodEnd: end,
      transferBy: bank.isNotEmpty ? '$bank Transfer' : 'Bank Transfer',
      components: components,
      workingDays: gi('workingDays'),
      presentDays: gi('presentDays'),
      lateDays: gi('lateDays'),
      overtimeHours: gi('overtimeHours') != 0 ? gi('overtimeHours') : gi('lemburJam'),
      leaveDays: gi('leaveDays'),
      permissionDays: gi('permissionDays'),
      leaveHistory: parseHistory('leaveHistory'),
      permissionHistory: parseHistory('permissionHistory'),
      gajiNetto: gi('gajiNetto'),
      totalTunjanganUang: gi('totalTunjanganUang'),
      siapDicairkanAt: j['siapDicairkanAt'] == null
          ? null
          : DateTime.tryParse(j['siapDicairkanAt'].toString()),
      statusBayar: (j['statusBayar'] ?? 'unpaid').toString().toLowerCase(),
      periodeType: normalizePeriodeType(j['periodeType']?.toString(), periodeRaw),
      paidAt: date('paidAt'),
      paidOleh: paidOleh.isEmpty ? null : paidOleh,
      bisaBatalSetuju: j['bisaBatalSetuju'] is bool ? j['bisaBatalSetuju'] as bool : null,
      perluAksiServer: j['perluAksi'] is bool ? j['perluAksi'] as bool : null,
      adaBuktiBayarServer: j['adaBuktiBayar'] is bool ? j['adaBuktiBayar'] as bool : null,
      buktiGabungan: j['buktiGabungan'] == true,
      bisaTolak: j['bisaTolak'] is bool ? j['bisaTolak'] as bool : null,
      ditolakAt: ditolakAt,
      tolakDipakaiAt: date('tolakDipakaiAt'),
      bagianTolak: bagianRaw is List
          ? bagianRaw.map((e) => e.toString()).toList()
          : const [],
      revisi: SlipLineRevision.sinceRejection(j['revisions'], ditolakAt),
    );
  }

  /// Tipe periode dari kunci: `YYYY-Www` mingguan, `YYYY-MM-DD` harian,
  /// selainnya (`YYYY-MM`) bulanan.
  static String inferPeriodeType(String key) {
    if (RegExp(r'^\d{4}-W\d{2}$').hasMatch(key)) return 'mingguan';
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(key)) return 'harian';
    return 'bulanan';
  }

  /// Nilai server dipakai bila valid; selain itu diturunkan dari [key].
  static String normalizePeriodeType(String? raw, String key) {
    final t = (raw ?? '').trim().toLowerCase();
    if (t == 'harian' || t == 'mingguan' || t == 'bulanan') return t;
    return inferPeriodeType(key);
  }

  static const _bulanPendek = [
    '', 'Jan', 'Feb', 'Mar', 'Apr', 'Mei', 'Jun',
    'Jul', 'Agu', 'Sep', 'Okt', 'Nov', 'Des'
  ];
  static const _hari = [
    '', 'Senin', 'Selasa', 'Rabu', 'Kamis', 'Jumat', 'Sabtu', 'Minggu'
  ];

  /// Nomor minggu ISO dari kunci `YYYY-Www`; null bila bukan kunci mingguan.
  static int? _isoWeek(String key) {
    final m = RegExp(r'^\d{4}-W(\d{2})$').firstMatch(key);
    return m == null ? null : int.parse(m.group(1)!);
  }

  /// Label periode untuk daftar & filter staff:
  /// Harian "Senin, 5 Okt 2026"; Mingguan "Minggu 40 · 28 Sep–4 Okt";
  /// Bulanan "Oktober 2026". Ditulis tanpa `intl` supaya tidak bergantung
  /// pada inisialisasi locale.
  String get periodeLabel {
    switch (periodeType) {
      case 'harian':
        final d = periodStart;
        return '${_hari[d.weekday]}, ${d.day} ${_bulanPendek[d.month]} ${d.year}';
      case 'mingguan':
        final week = _isoWeek(periodeKey);
        final a = periodStart;
        final b = periodEnd;
        final range = '${a.day} ${_bulanPendek[a.month]}–${b.day} ${_bulanPendek[b.month]}';
        return week == null ? range : 'Minggu $week · $range';
      default:
        return period;
    }
  }

  /// Staff boleh membatalkan persetujuannya: server menentukan; bila tidak
  /// mengirim flag, turunan dari aturan D1 (disetujui staff, belum siap cair,
  /// belum dibayar). Server tetap memvalidasi (409).
  bool get bisaBatalSetujuEfektif =>
      bisaBatalSetuju ??
      ((statusSlip == 'terkunci' || statusSlip == 'dikonfirmasi') &&
          siapDicairkanAt == null &&
          !sudahDicairkan);

  /// Slip menunggu tindakan staff (alert + animasi perhatian).
  bool get perluAksi => perluAksiServer ?? perluKonfirmasi;

  /// Tombol "Lihat bukti pembayaran" tampil: harus sudah dibayar dan server
  /// tidak menyatakan bukti tidak ada.
  bool get adaBuktiBayar =>
      sudahDicairkan && !buktiGabungan && (adaBuktiBayarServer ?? true);

  /// Catatan bagi staff bila buktinya gabungan (tombol bukti disembunyikan).
  bool get tampilCatatanBuktiGabungan => sudahDicairkan && buktiGabungan;

  static const _bulan = [
    '', 'Januari', 'Februari', 'Maret', 'April', 'Mei', 'Juni',
    'Juli', 'Agustus', 'September', 'Oktober', 'November', 'Desember'
  ];

  /// Label + rentang tanggal sebuah kunci periode. [startIso]/
  /// [endExclusiveIso] adalah snapshot server (end EKSKLUSIF); bila tidak ada
  /// rentang dihitung dari kuncinya.
  static ({String label, DateTime start, DateTime end}) parsePeriode(
    String key, {
    String? startIso,
    String? endExclusiveIso,
  }) {
    DateTime? serverDate(String? iso) {
      if (iso == null || iso.isEmpty) return null;
      final d = DateTime.tryParse(iso);
      if (d == null) return null;
      final u = d.toUtc(); // @db.Date = tengah malam UTC
      return DateTime(u.year, u.month, u.day);
    }

    final snapStart = serverDate(startIso);
    final snapEndExcl = serverDate(endExclusiveIso);
    final snapEnd = snapEndExcl == null
        ? null
        : DateTime(snapEndExcl.year, snapEndExcl.month, snapEndExcl.day - 1);

    final weekly = RegExp(r'^(\d{4})-W(\d{2})$').firstMatch(key);
    if (weekly != null) {
      final year = int.parse(weekly.group(1)!);
      final week = int.parse(weekly.group(2)!);
      // Kamis 4 Januari selalu berada di minggu ISO ke-1.
      final jan4 = DateTime(year, 1, 4);
      final monday1 = DateTime(year, 1, 4 - (jan4.weekday - 1));
      final start = DateTime(monday1.year, monday1.month, monday1.day + (week - 1) * 7);
      return (
        label: 'Minggu ke-$week $year',
        start: snapStart ?? start,
        end: snapEnd ?? DateTime(start.year, start.month, start.day + 6),
      );
    }

    final daily = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(key);
    if (daily != null) {
      final y = int.parse(daily.group(1)!);
      final m = int.parse(daily.group(2)!);
      final d = int.parse(daily.group(3)!);
      final day = DateTime(y, m, d);
      final name = (m >= 1 && m <= 12) ? _bulan[m] : daily.group(2)!;
      return (label: '$d $name $y', start: snapStart ?? day, end: snapEnd ?? day);
    }

    final parts = key.split('-');
    final now = DateTime.now();
    final year = parts.isNotEmpty ? int.tryParse(parts[0]) ?? now.year : now.year;
    final month = parts.length > 1 ? int.tryParse(parts[1]) ?? 1 : 1;
    final label = (month >= 1 && month <= 12) ? '${_bulan[month]} $year' : key;
    return (
      label: label,
      start: snapStart ?? DateTime(year, month, 1),
      end: snapEnd ?? DateTime(year, month + 1, 0),
    );
  }

  bool get perluKonfirmasi => statusSlip == 'menunggu_konfirmasi';
  bool get sudahDikonfirmasi => statusSlip == 'dikonfirmasi';
  bool get ditolak => statusSlip == 'ditolak';

  /// Slip yang sudah ditolak staff lalu dikembalikan HR ke `draft` untuk
  /// direvisi (server hanya mengirim draft bila pernah ditolak).
  bool get sedangDirevisi => statusSlip == 'draft';
  bool get terkunci => statusSlip == 'terkunci';

  /// Teks status di kartu untuk staff, benar untuk setiap keadaan:
  /// menunggu_konfirmasi "Perlu konfirmasi Anda", ditolak "Anda menolak --
  /// menunggu perbaikan HR", terkunci/dikonfirmasi "Disetujui", terkunci +
  /// siap cair "Sedang diproses pencairan", paid "Sudah dicairkan".
  String get statusLabel {
    // Dibayar menang atas status slip apa pun (baris legacy).
    if (sudahDicairkan) return 'Sudah dicairkan';
    if (statusSlip == 'menunggu_konfirmasi') return 'Perlu konfirmasi Anda';
    // `draft` = dikembalikan HR untuk direvisi setelah staff menolak.
    if (statusSlip == 'ditolak' || statusSlip == 'draft') {
      return 'Anda menolak — menunggu perbaikan HR';
    }
    if (sedangDiprosesPencairan) return 'Sedang diproses pencairan';
    if (statusSlip == 'terkunci' || statusSlip == 'dikonfirmasi') return 'Disetujui';
    return statusSlip;
  }

  /// Salinan dengan status alur konfirmasi yang baru (dipakai setelah staff
  /// menekan Konfirmasi/Tolak, supaya layar langsung mengikuti tanpa muat ulang).
  SalarySlip copyWith({
    String? statusSlip,
    String? alasanTolak,
    bool? bisaUnduh,
    DateTime? siapDicairkanAt,
    String? statusBayar,
    bool? bisaBatalSetuju,
    bool? perluAksiServer,
    bool? adaBuktiBayarServer,
    DateTime? paidAt,
    bool? bisaTolak,
    DateTime? ditolakAt,
    DateTime? tolakDipakaiAt,
    List<String>? bagianTolak,
  }) {
    return SalarySlip(
      id: id,
      periodeKey: periodeKey,
      statusSlip: statusSlip ?? this.statusSlip,
      alasanTolak: alasanTolak ?? this.alasanTolak,
      dikirimKonfirmasiAt: dikirimKonfirmasiAt,
      createdAt: createdAt,
      bisaUnduh: bisaUnduh ?? this.bisaUnduh,
      period: period,
      periodStart: periodStart,
      periodEnd: periodEnd,
      transferBy: transferBy,
      components: components,
      workingDays: workingDays,
      presentDays: presentDays,
      lateDays: lateDays,
      overtimeHours: overtimeHours,
      leaveDays: leaveDays,
      permissionDays: permissionDays,
      leaveHistory: leaveHistory,
      permissionHistory: permissionHistory,
      gajiNetto: gajiNetto,
      totalTunjanganUang: totalTunjanganUang,
      siapDicairkanAt: siapDicairkanAt ?? this.siapDicairkanAt,
      statusBayar: statusBayar ?? this.statusBayar,
      periodeType: periodeType,
      paidAt: paidAt ?? this.paidAt,
      paidOleh: paidOleh,
      bisaBatalSetuju: bisaBatalSetuju ?? this.bisaBatalSetuju,
      perluAksiServer: perluAksiServer ?? this.perluAksiServer,
      adaBuktiBayarServer: adaBuktiBayarServer ?? this.adaBuktiBayarServer,
      buktiGabungan: buktiGabungan,
      bisaTolak: bisaTolak ?? this.bisaTolak,
      ditolakAt: ditolakAt ?? this.ditolakAt,
      tolakDipakaiAt: tolakDipakaiAt ?? this.tolakDipakaiAt,
      bagianTolak: bagianTolak ?? this.bagianTolak,
      revisi: revisi,
    );
  }

  /// Slip sudah dicairkan (`statusBayar = paid`).
  bool get sudahDicairkan => statusBayar == 'paid';

  /// HR sudah menyetujui pencairan tetapi belum dibayar.
  bool get sedangDiprosesPencairan => siapDicairkanAt != null && !sudahDicairkan;

  /// Pernah ditolak staff (alasan & bagian yang ditolak tetap ditampilkan
  /// setelah HR merevisi / mengirim ulang).
  bool get pernahDitolak => ditolakAt != null || alasanTolak != null;

  /// Baris [key] termasuk bagian yang dicentang staff saat menolak.
  bool ditolakBagian(String key) => bagianTolak.contains(key);

  /// "Dicairkan 12 Okt 2026, 14.05 oleh Budi" -- null bila belum dicairkan.
  String? get pencairanDetail {
    if (!sudahDicairkan) return null;
    final when = paidAt == null ? '' : ' ${formatTanggalJam(paidAt!)}';
    final who = paidOleh == null ? '' : ' oleh $paidOleh';
    return 'Dicairkan$when$who';
  }

  /// Label pencairan untuk staff; null bila belum ada kabar pencairan.
  String? get pencairanLabel {
    if (sudahDicairkan) return 'Sudah dicairkan';
    if (sedangDiprosesPencairan) return 'Sedang diproses pencairan';
    return null;
  }

  int _sum(SalaryGroup group) => components
      .where((c) => c.group == group)
      .fold(0, (sum, c) => sum + c.amount);

  /// Pendapatan pokok: gaji pokok + bonus + lembur + THR.
  int get pendapatanPokok => _sum(SalaryGroup.pendapatanPokok);

  /// Total tunjangan YANG DITAMPILKAN di rincian (termasuk tunjangan barang,
  /// fasilitas & uang makan). Ini angka TAMPILAN — bukan angka yang menambah
  /// Take Home Pay. Yang menambah THP hanya [totalTunjanganUang].
  int get totalTunjangan => _sum(SalaryGroup.tunjangan);

  /// Bagian dari [totalTunjangan] yang TIDAK menambah Take Home Pay
  /// (tunjangan bentuk barang + fasilitas + uang makan).
  int get tunjanganDiluarThp {
    final selisih = totalTunjangan - totalTunjanganUang;
    return selisih < 0 ? 0 : selisih;
  }

  /// PPh 21.
  int get pajak => _sum(SalaryGroup.pajak);

  /// Potongan selain pajak: denda keterlambatan, alpha, BPJS.
  int get totalPotongan => _sum(SalaryGroup.potongan);

  /// GAJI BERSIH = gaji pokok (dan pendapatan pokok lainnya) − PPh 21.
  ///
  /// Fase 8, sesuai aturan yang diminta: "gaji bersih: gaji pokok - pph, dan
  /// lainnya". Tunjangan TIDAK masuk di sini — ia ditampilkan terpisah di
  /// bawah gaji bersih, lalu ikut ke take home pay.
  int get gajiBersih => pendapatanPokok - pajak;

  /// TAKE HOME PAY = `gajiNetto` dari server, BUKAN hitung ulang di client.
  ///
  /// Server sudah menghitung dengan formula resmi (termasuk aturan Fasilitas &
  /// tunjangan-barang yang tidak masuk THP, dan potongan BPJS staff kalau ada)
  /// — app hanya MENAMPILKAN, tidak boleh menduplikasi logika ini. Setiap kali
  /// backend mengubah formula, versi hitung-manual akan salah lagi tanpa ada
  /// yang sadar; membaca `gajiNetto` langsung membuat app otomatis ikut benar.
  ///
  /// Identitas yang berlaku (bisa dipakai sanity-check):
  ///   [pendapatanPokok] − [totalDeduction] + [totalTunjanganUang] == [gajiNetto]
  int get takeHomePay => gajiNetto;

  // ── Kompatibilitas layar lama ────────────────────────────────

  /// Total pendapatan yang benar-benar dibayarkan tunai: pendapatan pokok +
  /// tunjangan bentuk uang saja (tanpa barang/fasilitas/uang makan).
  int get totalIncome => pendapatanPokok + totalTunjanganUang;

  /// Seluruh potongan = PPh 21 + denda + alpha + potongan BPJS. Sama dengan
  /// `slip_gaji.totalPotongan` di server.
  int get totalDeduction => pajak + totalPotongan;

  int get netSalary => gajiNetto;
}

// ── Notification ──────────────────────────────────────────────
class AppNotification {
  final String id;
  final String title;
  final String message;
  final NotificationType type;

  /// Sprint 3 Fase 6 (2026-09-07) -- the RAW backend `type` string (e.g.
  /// `leave_approved`, `lembur_rejected`, `location_transfer_approved`),
  /// kept alongside the coarse [type] enum above (which stays exactly as
  /// it was -- every existing screen that reads `.type` for its
  /// approval/rejection/reminder/info color+icon+filter logic keeps
  /// working unchanged). This is what deep-linking (`target` below) is
  /// resolved from -- the coarse enum alone can't tell a leave decision
  /// apart from a lembur decision, both map to the same `approval`/
  /// `rejection` bucket.
  ///
  /// Dipakai juga oleh `services/notification_menu_hints.dart` untuk
  /// menempelkan kalimat "Buka menu Akun > Dokumen Saya ..." — alasan yang
  /// sama: enum kasar di atas tidak bisa membedakan dokumen ditolak dari
  /// cuti ditolak, padahal keduanya menuntun ke menu yang berbeda.
  final String rawType;

  final DateTime createdAt;
  final bool isRead;
  final bool isTeam;

  /// The backend's `metadata` JSON object (e.g. `{leaveId: "..."}`,
  /// `{lemburId: "..."}`, `{transferId: "...", staffId: "..."}`) -- was
  /// previously discarded entirely on parse. Empty map when the backend
  /// sent none.
  final Map<String, dynamic> metadata;

  const AppNotification({
    required this.id,
    required this.title,
    required this.message,
    required this.type,
    required this.createdAt,
    this.isRead = false,
    this.isTeam = false,
    this.rawType = '',
    this.metadata = const {},
  });

  /// Bangun dari JSON backend (/api/mobile/staff/:id/notifications).
  /// Backend: `type` (leave_approved|leave_rejected|...), `title`, `body`,
  /// `readAt`, `createdAt`, `metadata`.
  factory AppNotification.fromApi(Map<String, dynamic> j) {
    final type = (j['type'] ?? '').toString();
    NotificationType mapType(String t) {
      if (t.contains('approved')) return NotificationType.approval;
      if (t.contains('rejected')) return NotificationType.rejection;
      if (t.contains('reminder')) return NotificationType.reminder;
      return NotificationType.info;
    }

    final rawMetadata = j['metadata'];

    return AppNotification(
      id: (j['id'] ?? '').toString(),
      title: notificationFallbackTitle(type,
          title: (j['title'] ?? '').toString(),
          body: (j['body'] ?? '').toString()),
      message: (j['body'] ?? '').toString(),
      type: mapType(type),
      createdAt: DateTime.tryParse((j['createdAt'] ?? '').toString())?.toLocal() ??
          DateTime.now(),
      isRead: j['readAt'] != null,
      isTeam: false,
      rawType: type,
      metadata: rawMetadata is Map
          ? Map<String, dynamic>.from(rawMetadata)
          : const {},
    );
  }
}

enum NotificationType { approval, rejection, reminder, info }

/// Sprint 3 Fase 6 (2026-09-07) -- deep-link target resolved from a
/// notification's raw backend `type`. `none` when there's nothing
/// sensible to navigate to (info/reminder types, or a type this app
/// doesn't recognize yet).
enum NotificationTarget { leave, lembur, locationTransfer, gaji, none }

/// Aturan pemetaan `type` backend → [NotificationTarget], sebagai fungsi
/// murni atas String.
///
/// Dipisah dari extension di bawah karena notifikasi HP hanya membawa
/// `rawType` di dalam payload-nya — objek [AppNotification]-nya sudah tidak
/// ada lagi saat notifikasi itu diketuk (bisa berjam-jam kemudian, setelah
/// app ditutup). Kedua jalur deep-link memanggil fungsi yang sama ini supaya
/// tujuan yang dipilih tidak mungkin berbeda antara tombol "Lihat Detail" di
/// dalam app dan ketukan pada notifikasi di status bar.
NotificationTarget notificationTargetFromRawType(String rawType) {
  if (rawType.startsWith('leave_')) return NotificationTarget.leave;
  if (rawType.startsWith('lembur_')) return NotificationTarget.lembur;
  if (rawType.startsWith('location_transfer_')) {
    return NotificationTarget.locationTransfer;
  }
  // Slip gaji: SEMUA tipe berawalan `slip_` / `gaji_` / `pencairan_` (alur
  // konfirmasi, kunci, siap cair, dicairkan, batal-setuju, ...) membuka tab
  // Gaji. Sengaja berbasis awalan, bukan daftar tipe, supaya tipe baru dari
  // backend otomatis ikut tanpa perubahan app.
  if (rawType.startsWith('slip_') ||
      rawType.startsWith('gaji_') ||
      rawType.startsWith('pencairan_')) {
    return NotificationTarget.gaji;
  }
  return NotificationTarget.none;
}

/// Judul yang terbaca untuk notifikasi yang `title`-nya kosong dari server:
/// diambil dari isi pesan bila ada, kalau tidak dari `type`-nya.
String notificationFallbackTitle(String rawType, {String title = '', String body = ''}) {
  final t = title.trim();
  if (t.isNotEmpty) return t;
  if (rawType.startsWith('slip_') ||
      rawType.startsWith('gaji_') ||
      rawType.startsWith('pencairan_')) {
    return 'Slip gaji';
  }
  if (rawType.startsWith('leave_')) return 'Cuti & izin';
  if (rawType.startsWith('lembur_')) return 'Lembur';
  final b = body.trim();
  if (b.isNotEmpty) {
    final cut = b.indexOf(RegExp(r'[.!?]'));
    final first = cut > 0 ? b.substring(0, cut) : b;
    return first.length > 60 ? '${first.substring(0, 57)}...' : first;
  }
  return 'Notifikasi';
}

extension AppNotificationRouting on AppNotification {
  NotificationTarget get target => notificationTargetFromRawType(rawType);
}

extension NotificationTargetTab on NotificationTarget {
  /// Which staff bottom-nav tab (see `MainScreen`) this target should open.
  /// Null = nothing to navigate to, or the current layout has no tabs
  /// (Admin).
  ///
  /// Lembur juga tab 1, BUKAN Home. Catatan asli di sini ("its
  /// history/status lives inside the Home tab") mengikuti CLAUDE.md yang
  /// sudah kedaluwarsa; di kode yang berlaku sekarang lembur ada seluruhnya
  /// di `LeaveTab` — sub-tab "Lembur" (daftar hari yang bisa diajukan,
  /// `_buildLemburTab`) dan blok "Riwayat Pengajuan Lembur" di sub-tab
  /// "Riwayat" (lihat komentar Fase 8 di `leave_tab.dart`, yang memang
  /// memindahkannya ke sana dan menghapus `overtime_history_screen.dart`).
  /// Home tidak menampilkan pengajuan lembur sama sekali, jadi deep-link ke
  /// sana membuat staff mendarat di layar yang tidak menyebut notifikasinya.
  /// Ini juga menyamakan tujuan deep-link dengan kalimat petunjuk menu di
  /// `services/notification_menu_hints.dart` ("Cuti & Izin > Lembur") —
  /// keduanya sebelumnya menunjuk tempat yang berbeda.
  ///
  /// Pindah Lokasi memang BELUM punya layar staff sama sekali, jadi ia tetap
  /// jatuh ke Home (index 0) daripada mengarang layar baru.
  int? get staffTabIndex {
    switch (this) {
      case NotificationTarget.leave:
      case NotificationTarget.lembur:
        return 1;
      case NotificationTarget.locationTransfer:
        return 0;
      case NotificationTarget.gaji:
        // Tab "Gaji" = slot 3 di IndexedStack MainScreen (slot 2 = FAB).
        return 3;
      case NotificationTarget.none:
        return null;
    }
  }
}

// ── App State ─────────────────────────────────────────────────
enum AttendanceState {
  notCheckedIn,
  checkedIn,
  onBreak,
  breakEnded,
  checkedOut,
}

// ============================================================
// SAMPLE DATA
// ============================================================

class SampleData {
  static const DivisionModel divMarketing = DivisionModel(
    id: 'D001',
    name: 'Marketing',
  );
  static const DivisionModel divIT = DivisionModel(
    id: 'D002',
    name: 'IT',
  );
  static const DivisionModel divHR = DivisionModel(
    id: 'D003',
    name: 'HR',
  );

  static const PositionModel posSalesExecutive = PositionModel(
    id: 'P001',
    name: 'Sales Executive',
    divisionId: 'D001',
    annualLeaveQuota: 12,
    earlyCheckoutToleranceMinutes: 30,
    minLeaveAdvanceDays: 3,
    payrollPeriodDays: 30,
    operationalHours: 8,
    extraHourAllowance: 3,
    payrollType: PayrollType.monthly,
    payrollEndMonth: true,
    // Value untuk properti baru
    baseSalary: 5000000,
    dailyBonus: 50000,
    healthAllowance: 200000,
    transportAllowance: 500000,
    salaryDisbursementDay: 25,
  );

  static const PositionModel posITSupervisor = PositionModel(
    id: 'P002',
    name: 'IT Supervisor',
    divisionId: 'D002',
    annualLeaveQuota: 15,
    earlyCheckoutToleranceMinutes: 60,
    minLeaveAdvanceDays: 3,
    payrollPeriodDays: 30,
    operationalHours: 8,
    extraHourAllowance: 3,
    payrollType: PayrollType.monthly,
    payrollEndMonth: true,
    // Value untuk properti baru
    baseSalary: 10000000,
    dailyBonus: 75000,
    healthAllowance: 200000,
    transportAllowance: 500000,
    salaryDisbursementDay: 25,
  );
  static const PositionModel posHR = PositionModel(
    id: 'P003',
    name: 'Admin HR',
    divisionId: 'D003',
    annualLeaveQuota: 15,
    earlyCheckoutToleranceMinutes: 60,
    minLeaveAdvanceDays: 3,
    payrollPeriodDays: 30,
    operationalHours: 8,
    extraHourAllowance: 3,
    payrollType: PayrollType.monthly,
    payrollEndMonth: true,
    // Value untuk properti baru
    baseSalary: 10000000,
    dailyBonus: 75000,
    healthAllowance: 200000,
    transportAllowance: 500000,
    salaryDisbursementDay: 25,
  );

  static const ShiftModel morningShift = ShiftModel(
    id: 'SH001',
    name: 'Shift Pagi',
    startTime: TimeOfDay(hour: 8, minute: 0),
    endTime: TimeOfDay(hour: 17, minute: 0),
    breakDurationMinutes: 60,
  );

//   static const UserProfile currentUser = UserProfile(
//     id: 'U001',
//     name: 'Ahmad Rizki',
//     employeeId: 'EMP-2024-001',
//     positionId: 'P001',
//     divisionId: 'D001',
//     email: 'ahmad.rizki@staffsync.id',
//     role: UserRole.staff,
//     currentShift: morningShift,
//     position: posSalesExecutive,
//     points: 420,
//   );

  // ── Demo login users ───────────────────────────────────────
  // User 1 — Supervisor      : phone 081234567890
  // User 2 — Karyawan biasa  : phone 089876543210
  // User 3 — Admin           : phone 08111222333
  static final List<UserProfile> _users = [
    const UserProfile(
      id: 'U001',
      name: 'Rina Kartika',
      username: 'rina',
      password: '123456',
      employeeId: 'EMP-2024-001',
      nik: '3578012505900002',
      positionId: 'P002',
      divisionId: 'D002',
      email: 'rina.kartika@hadirin.id',
      phoneNumber: '081234567890',
      role: UserRole.supervisor,
      currentShift: morningShift,
      position: posITSupervisor,
      points: 420,
      maxOvertimeHours: 4.0,
    ),
    const UserProfile(
      id: 'U002',
      name: 'Ahmad Rizki',
      username: 'ahmad',
      password: '123456',
      employeeId: 'EMP-2024-002',
      nik: '3174081207950003',
      positionId: 'P001',
      divisionId: 'D001',
      email: 'ahmad.rizki@staffsync.id',
      phoneNumber: '089876543210',
      role: UserRole.staff,
      currentShift: morningShift,
      position: posSalesExecutive,
      points: 420,
      maxOvertimeHours: 3.5,
    ),
    const UserProfile(
      id: 'U003',
      name: 'Admin Hadir-In',
      username: 'admin',
      password: '123456',
      employeeId: 'ADM-2024-001',
      nik: '3174081207950005',
      positionId: 'P003',
      divisionId: 'D003',
      email: 'admin@hadirin.id',
      phoneNumber: '08111222333',
      role: UserRole.admin,
      currentShift: morningShift,
      position: posHR,
      points: 1000,
      maxOvertimeHours: 6.0,
    ),
    const UserProfile(
      id: 'U004',
      name: 'Budi Santoso',
      username: 'budi',
      password: '123456',
      employeeId: 'EMP-2024-003',
      nik: '3578012505900010',
      positionId: 'P001',
      divisionId: 'D001',
      email: 'budi.santoso@hadirin.id',
      phoneNumber: '081300400500',
      role: UserRole.staff,
      currentShift: morningShift,
      position: posSalesExecutive,
      points: 280,
      maxOvertimeHours: 2.0,
    ),
    const UserProfile(
      id: 'U005',
      name: 'Dewi Lestari',
      username: 'dewi',
      password: '123456',
      employeeId: 'EMP-2024-004',
      nik: '3174081207950020',
      positionId: 'P001',
      divisionId: 'D001',
      email: 'dewi.lestari@hadirin.id',
      phoneNumber: '082211223344',
      role: UserRole.staff,
      currentShift: morningShift,
      position: posSalesExecutive,
      points: 350,
      maxOvertimeHours: 4.5,
    ),
    const UserProfile(
      id: 'U006',
      name: 'Fajar Nugroho',
      username: 'fajar',
      password: '123456',
      employeeId: 'EMP-2024-005',
      nik: '3578012505900030',
      positionId: 'P002',
      divisionId: 'D002',
      email: 'fajar.nugroho@hadirin.id',
      phoneNumber: '083344556677',
      role: UserRole.staff,
      currentShift: morningShift,
      position: posITSupervisor,
      points: 410,
      maxOvertimeHours: 5.0,
    ),
  ];

  static List<UserProfile> get allUsers => _users;

  /// Active user — set by AppSession
  static UserProfile get currentUser => AppSession.currentUser;

  static final List<AttendanceRecord> recentAttendance = [
    AttendanceRecord(
      id: 'A001',
      date: DateTime.now().subtract(const Duration(days: 1)),
      checkIn: DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day - 1, 8, 0),
      checkOut: DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day - 1, 19, 30),
      status: AttendanceStatus.present,
      locationLabel:
          'Jl. Sudirman No. 12, Kel. Karet Tengsin, Kec. Tanah Abang',
      useGps: true,
      pointsEarned: 10,
    ),
    AttendanceRecord(
      id: 'A002',
      date: DateTime.now().subtract(const Duration(days: 2)),
      checkIn: DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day - 2, 8, 15),
      checkOut: DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day - 2, 18, 15),
      status: AttendanceStatus.late,
      locationLabel: 'Jl. Gatot Subroto, Kel. Menteng Atas, Kec. Setiabudi',
      useGps: true,
      lateMinutes: 45,
      pointsEarned: 5,
    ),
    AttendanceRecord(
      id: 'A003',
      date: DateTime.now().subtract(const Duration(days: 3)),
      checkIn: DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day - 3, 8, 0),
      checkOut: DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day - 3, 17, 0),
      status: AttendanceStatus.present,
      locationLabel: 'Jl. HR Rasuna Said, Kel. Kuningan Timur, Kec. Setiabudi',
      useGps: false,
      pointsEarned: 15,
    ),
    AttendanceRecord(
      id: 'A004',
      date: DateTime.now().subtract(const Duration(days: 4)),
      status: AttendanceStatus.leave,
      pointsEarned: 0,
    ),
    AttendanceRecord(
      id: 'A005',
      date: DateTime.now().subtract(const Duration(days: 5)),
      checkIn: DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day - 5, 8, 0),
      checkOut: DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day - 5, 20, 0),
      status: AttendanceStatus.present,
      locationLabel: 'Jl. Kuningan, Kel. Guntur, Kec. Setiabudi',
      useGps: true,
      pointsEarned: 10,
    ),
  ];

  static final List<LeaveRequest> leaveRequests = [
    LeaveRequest(
      id: 'L001',
      type: LeaveType.annual,
      startDate: DateTime.now().add(const Duration(days: 7)),
      endDate: DateTime.now().add(const Duration(days: 9)),
      status: RequestStatus.approved,
      reason: 'Keperluan keluarga',
      submittedAt: DateTime.now().subtract(const Duration(days: 2)),
      allowances: [],
    ),
    LeaveRequest(
      id: 'L002',
      type: LeaveType.sick,
      startDate: DateTime.now().subtract(const Duration(days: 4)),
      endDate: DateTime.now().subtract(const Duration(days: 4)),
      status: RequestStatus.approved,
      reason: 'Demam',
      submittedAt: DateTime.now().subtract(const Duration(days: 4)),
      allowances: [AllowanceType.health],
    ),
    LeaveRequest(
      id: 'L003',
      type: LeaveType.seminar,
      startDate: DateTime.now().add(const Duration(days: 14)),
      endDate: DateTime.now().add(const Duration(days: 14)),
      status: RequestStatus.pending,
      reason: 'Seminar Digital Marketing Indonesia 2024',
      submittedAt: DateTime.now().subtract(const Duration(days: 1)),
      allowances: [AllowanceType.accommodation, AllowanceType.transport],
    ),
  ];

  static final List<LeaveRequest> subordinateLeaveRequests = [
    LeaveRequest(
      id: 'L001',
      employeeName: 'Ahmad Rizki',
      type: LeaveType.annual,
      startDate: DateTime.now().add(const Duration(days: 7)),
      endDate: DateTime.now().add(const Duration(days: 9)),
      status: RequestStatus.pending,
      reason: 'Keperluan keluarga',
      submittedAt: DateTime.now().subtract(const Duration(days: 2)),
      allowances: [],
    ),
    LeaveRequest(
      id: 'L002',
      employeeName: 'Budi Santoso',
      type: LeaveType.sick,
      startDate: DateTime.now().subtract(const Duration(days: 4)),
      endDate: DateTime.now().subtract(const Duration(days: 4)),
      status: RequestStatus.pending,
      reason: 'Demam',
      submittedAt: DateTime.now().subtract(const Duration(days: 4)),
      allowances: [AllowanceType.health],
    ),
    LeaveRequest(
      id: 'L003',
      employeeName: 'Dewi Lestari',
      type: LeaveType.seminar,
      startDate: DateTime.now().add(const Duration(days: 14)),
      endDate: DateTime.now().add(const Duration(days: 14)),
      status: RequestStatus.pending,
      reason: 'Seminar Digital Marketing Indonesia 2024',
      submittedAt: DateTime.now().subtract(const Duration(days: 1)),
      allowances: [AllowanceType.accommodation, AllowanceType.transport],
    ),
  ];

  /// Fase 8: daftar slip gaji contoh DIHAPUS. Slip gaji sekarang selalu
  /// datang dari backend (`GET /mobile/staff/:id/gaji/slip`, lihat
  /// `SalaryService`) — tidak ada satu pun layar yang membaca daftar ini,
  /// dan membiarkannya hanya mengundang layar baru memakai angka karangan.
  static final List<SalarySlip> salaryHistory = <SalarySlip>[];

  static final List<AppNotification> notifications = [
    AppNotification(
      id: 'N001',
      title: 'Pengajuan Izin Disetujui',
      message: 'Pengajuan izin sakit Anda tanggal 12 Jan telah disetujui.',
      type: NotificationType.approval,
      createdAt: DateTime.now().subtract(const Duration(hours: 3)),
    ),
    AppNotification(
      id: 'N002',
      title: 'Seminar Menunggu Verifikasi',
      message:
          'Pengajuan seminar tanggal 14 Feb masih menunggu persetujuan admin.',
      type: NotificationType.info,
      createdAt: DateTime.now().subtract(const Duration(hours: 10)),
    ),
    AppNotification(
      id: 'N003',
      title: 'Pengingat absen pulang',
      message: 'Jangan lupa absen pulang sebelum meninggalkan kantor.',
      type: NotificationType.reminder,
      createdAt: DateTime.now().subtract(const Duration(days: 1)),
      isRead: true,
    ),
  ];

  static final List<LeaveRequest> employeeApplications = [
    LeaveRequest(
      id: 'L004',
      type: LeaveType.annual,
      startDate: DateTime.now().add(const Duration(days: 10)),
      endDate: DateTime.now().add(const Duration(days: 12)),
      status: RequestStatus.pending,
      reason: 'Acara pernikahan keluarga',
      submittedAt: DateTime.now().subtract(const Duration(days: 1)),
      allowances: [],
    ),
    LeaveRequest(
      id: 'L005',
      type: LeaveType.sick,
      startDate: DateTime.now().subtract(const Duration(days: 1)),
      endDate: DateTime.now().subtract(const Duration(days: 1)),
      status: RequestStatus.pending,
      reason: 'Sakit tifus',
      submittedAt: DateTime.now().subtract(const Duration(days: 1)),
      allowances: [AllowanceType.health],
    ),
  ];

  static const List<String> motivationalMessages = [
    "Selamat datang! Hari yang produktif menanti. 🌟",
    "Semangat! Anda pasti bisa melewati hari ini dengan luar biasa! 💪",
    "Setiap langkah kecil membawa perubahan besar. Ayo mulai! 🚀",
    "Anda adalah bintang tim kami. Tetap bersinar! ⭐",
    "Hari baru, peluang baru. Jadikan hari ini berarti! 🎯",
  ];

  static const List<String> breakMessages = [
    "Saatnya istirahat sejenak. Anda sudah bekerja keras. 🌿",
    "Waktu istirahat adalah investasi produktivitas. Nikmati! ☕",
    "Isi ulang tenaga Anda, istirahat ini layak Anda dapatkan! 🔋",
  ];

  static const List<String> checkoutMessages = [
    "Terima kasih untuk hari ini! Anda luar biasa. 🙌",
    "Kerja keras hari ini sudah tercatat. Sampai besok! 🌙",
    "Kerja bagus! Istirahat yang baik ya malam ini. ⭐",
  ];
}

// ============================================================
// STAFF PROFILE (data asli dari backend /api/mobile/staff/:id/profile)
// ============================================================
/// Representasi profil staff dari backend. Menyimpan field mentah + relasi
/// (divisi, jabatan, shift, lokasi) dan dapat dipetakan ke [UserProfile]
/// lewat [toUserProfile] agar kompatibel dengan layar yang sudah ada.
class StaffProfile {
  final String id;
  final String nama;
  final String email;
  final String phone;
  final String level;
  final String statusKepegawaian;
  final String status;
  final int sisaCuti;
  final int totalCuti;
  final String photo;
  final String namaBank;
  final String nomorRekening;
  final String namaPemilikRekening;

  // Relasi (nama-nama siap tampil)
  final String divisiNama;
  final String divisiColor;
  final String jabatanNama;

  /// `Jabatan.periodeGaji` huruf kecil (`harian|mingguan|bulanan`); null bila
  /// server tidak mengirim.
  final String? jabatanPeriodeGaji;
  final bool jabatanIsSupervisor;
  final int gajiPokok;
  final int maxExtraHour;
  final String shiftNama;
  final String jamMasuk; // "08:00"
  final String jamPulang; // "17:00"
  final String lokasiNama;
  final String lokasiAlamat;
  // Fase 8: titik & radius geofence lokasi kerja, dipakai layar absensi untuk
  // memberi tahu staff apakah ia sudah berada di area kantor. Null = staff
  // belum ditempatkan pada Lokasi mana pun (server pun melewati pengecekan).
  final double? lokasiLatitude;
  final double? lokasiLongitude;
  final int lokasiRadius;

  // Sprint 2 OTP/auth overhaul: nomor kontak admin office (staff tidak lagi
  // bisa ganti nomor HP sendiri — arahkan ke admin lewat nomor ini). Kosong
  // bila HRD belum mengisinya di Portal Office.
  final String kontakAdminPhone;

  /// Tanggal mulai bekerja (`joinDate`, tanggal saja). Null bila server lama
  /// tidak mengirimnya (fail-open: tidak ada pembatasan di client).
  final DateTime? joinDate;

  /// Status langganan office dari `office.subscriptionStatus`
  /// (`active|read_only|locked|archived`). Null = server lama tanpa field itu
  /// (diperlakukan active; server tetap menggerbang sendiri).
  final String? subscriptionStatus;
  final int? daysRemaining;
  final String? subscriptionEnd;

  /// Kontak AGENT pemegang klien (bukan admin office); bisa null/kosong.
  final SubscriptionKontak? subscriptionKontak;

  /// Langganan office sudah berakhir dan app dalam mode baca saja.
  bool get isReadOnlyMode => subscriptionStatus == 'read_only';

  const StaffProfile({
    required this.id,
    required this.nama,
    required this.email,
    required this.phone,
    required this.level,
    required this.statusKepegawaian,
    required this.status,
    required this.sisaCuti,
    required this.totalCuti,
    required this.photo,
    required this.namaBank,
    required this.nomorRekening,
    required this.namaPemilikRekening,
    required this.divisiNama,
    required this.divisiColor,
    required this.jabatanNama,
    this.jabatanPeriodeGaji,
    required this.jabatanIsSupervisor,
    required this.gajiPokok,
    required this.maxExtraHour,
    required this.shiftNama,
    required this.jamMasuk,
    required this.jamPulang,
    required this.lokasiNama,
    required this.lokasiAlamat,
    this.lokasiLatitude,
    this.lokasiLongitude,
    this.lokasiRadius = 100,
    this.kontakAdminPhone = '',
    this.joinDate,
    this.subscriptionStatus,
    this.daysRemaining,
    this.subscriptionEnd,
    this.subscriptionKontak,
  });

  factory StaffProfile.fromJson(Map<String, dynamic> j) {
    Map<String, dynamic> rel(String key) =>
        j[key] is Map ? Map<String, dynamic>.from(j[key] as Map) : const {};
    final divisi = rel('divisi');
    final jabatan = rel('jabatan');
    final shift = rel('shift');
    final lokasi = rel('lokasi');
    final office = rel('office');
    int asInt(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

    return StaffProfile(
      id: (j['id'] ?? '').toString(),
      nama: (j['nama'] ?? '').toString(),
      email: (j['email'] ?? '').toString(),
      phone: (j['phone'] ?? '').toString(),
      level: (j['level'] ?? '').toString(),
      statusKepegawaian: (j['statusKepegawaian'] ?? '').toString(),
      status: (j['status'] ?? '').toString(),
      sisaCuti: asInt(j['sisaCuti']),
      totalCuti: asInt(j['totalCuti']),
      photo: (j['photo'] ?? '').toString(),
      namaBank: (j['namaBank'] ?? '').toString(),
      nomorRekening: (j['nomorRekening'] ?? '').toString(),
      namaPemilikRekening: (j['namaPemilikRekening'] ?? '').toString(),
      divisiNama: (divisi['nama'] ?? '-').toString(),
      divisiColor: (divisi['color'] ?? '#3b82f6').toString(),
      jabatanNama: (jabatan['nama'] ?? '-').toString(),
      jabatanPeriodeGaji: _periodeGajiOrNull(jabatan['periodeGaji']),
      jabatanIsSupervisor: jabatan['isSupervisor'] == true,
      gajiPokok: asInt(jabatan['gajiPokok']),
      maxExtraHour: asInt(jabatan['maxExtraHour']),
      shiftNama: (shift['nama'] ?? '-').toString(),
      jamMasuk: (shift['jamMasuk'] ?? '08:00').toString(),
      jamPulang: (shift['jamPulang'] ?? '17:00').toString(),
      lokasiNama: (lokasi['nama'] ?? '-').toString(),
      lokasiAlamat: (lokasi['alamat'] ?? '-').toString(),
      lokasiLatitude: (lokasi['latitude'] as num?)?.toDouble(),
      lokasiLongitude: (lokasi['longitude'] as num?)?.toDouble(),
      lokasiRadius: asInt(lokasi['radius']) == 0 ? 100 : asInt(lokasi['radius']),
      kontakAdminPhone: (office['kontakAdminPhone'] ?? '').toString(),
      joinDate: parseJoinDate(j['joinDate']),
      subscriptionStatus: _blankToNull(office['subscriptionStatus']),
      daysRemaining: (office['daysRemaining'] as num?)?.toInt(),
      subscriptionEnd: _blankToNull(office['subscriptionEnd']),
      subscriptionKontak: SubscriptionKontak.fromJson(office['kontak']),
    );
  }

  static String? _blankToNull(Object? v) {
    final t = (v ?? '').toString().trim();
    return t.isEmpty ? null : t;
  }

  /// "YYYY-MM-DD"/ISO -> tanggal tanpa jam (bagian tanggal diambil apa adanya,
  /// tanpa konversi zona waktu). Null bila tidak terbaca.
  static DateTime? parseJoinDate(Object? raw) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(raw?.toString() ?? '');
    if (m == null) return null;
    return DateTime(
        int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!));
  }

  /// Rekening gaji sudah terisi lengkap (bank, nomor, dan nama pemilik).
  /// Dipakai banner pengingat di Home; slip tanpa rekening tidak punya tujuan
  /// transfer saat dicairkan.
  bool get rekeningLengkap =>
      namaBank.trim().isNotEmpty &&
      nomorRekening.trim().isNotEmpty &&
      namaPemilikRekening.trim().isNotEmpty;

  /// Nomor rekening dengan hanya 4 digit terakhir terlihat ("******7890").
  String get nomorRekeningMasked => maskRekening(nomorRekening);

  static String maskRekening(String nomor) {
    final n = nomor.trim();
    if (n.length <= 4) return n;
    return '${'*' * (n.length - 4)}${n.substring(n.length - 4)}';
  }

  /// Salinan dengan rekening baru -- dipakai setelah staff menyimpan rekening
  /// supaya banner dan layar lain langsung ikut tanpa menunggu muat ulang profil.
  StaffProfile copyWithRekening({
    required String namaBank,
    required String nomorRekening,
    required String namaPemilikRekening,
  }) {
    return StaffProfile(
      id: id,
      nama: nama,
      email: email,
      phone: phone,
      level: level,
      statusKepegawaian: statusKepegawaian,
      status: status,
      sisaCuti: sisaCuti,
      totalCuti: totalCuti,
      photo: photo,
      namaBank: namaBank,
      nomorRekening: nomorRekening,
      namaPemilikRekening: namaPemilikRekening,
      divisiNama: divisiNama,
      divisiColor: divisiColor,
      jabatanNama: jabatanNama,
      jabatanPeriodeGaji: jabatanPeriodeGaji,
      jabatanIsSupervisor: jabatanIsSupervisor,
      gajiPokok: gajiPokok,
      maxExtraHour: maxExtraHour,
      shiftNama: shiftNama,
      jamMasuk: jamMasuk,
      jamPulang: jamPulang,
      lokasiNama: lokasiNama,
      lokasiAlamat: lokasiAlamat,
      lokasiLatitude: lokasiLatitude,
      lokasiLongitude: lokasiLongitude,
      lokasiRadius: lokasiRadius,
      kontakAdminPhone: kontakAdminPhone,
      joinDate: joinDate,
      subscriptionStatus: subscriptionStatus,
      daysRemaining: daysRemaining,
      subscriptionEnd: subscriptionEnd,
      subscriptionKontak: subscriptionKontak,
    );
  }

  static String? _periodeGajiOrNull(dynamic v) {
    final t = (v ?? '').toString().trim().toLowerCase();
    return (t == 'harian' || t == 'mingguan' || t == 'bulanan') ? t : null;
  }

  static TimeOfDay _parseTime(String hhmm) {
    final parts = hhmm.split(':');
    final h = parts.isNotEmpty ? int.tryParse(parts[0]) ?? 8 : 8;
    final m = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
    return TimeOfDay(hour: h, minute: m);
  }

  /// Petakan ke [UserProfile] lama agar layar existing tetap berfungsi.
  UserProfile toUserProfile() {
    final pos = PositionModel(
      id: '',
      name: jabatanNama,
      divisionId: divisiNama,
      annualLeaveQuota: totalCuti,
      earlyCheckoutToleranceMinutes: 30,
      minLeaveAdvanceDays: 3,
      payrollPeriodDays: 30,
      operationalHours: 8,
      extraHourAllowance: maxExtraHour,
      payrollType: PayrollType.monthly,
      payrollEndMonth: true,
      baseSalary: gajiPokok,
      dailyBonus: 0,
      healthAllowance: 0,
      transportAllowance: 0,
      salaryDisbursementDay: 25,
    );
    final shift = ShiftModel(
      id: '',
      name: shiftNama,
      startTime: _parseTime(jamMasuk),
      endTime: _parseTime(jamPulang),
    );
    return UserProfile(
      id: id,
      name: nama,
      username: email,
      password: '',
      employeeId: id,
      nik: '-',
      positionId: '',
      divisionId: divisiNama,
      email: email,
      phoneNumber: phone,
      role: jabatanIsSupervisor ? UserRole.supervisor : UserRole.staff,
      currentShift: shift,
      position: pos,
      points: 0,
      maxOvertimeHours: maxExtraHour.toDouble(),
    );
  }
}
