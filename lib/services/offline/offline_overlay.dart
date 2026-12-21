import '../../models/models.dart';
import 'offline_queue.dart';

/// Menempelkan absen yang masih di antrean ke catatan absensi hari ini dari
/// server, supaya status di Home (tombol, timer, jam masuk) langsung
/// mencerminkan absen offline yang BELUM terkirim.
///
/// Murni (tanpa I/O) supaya bisa diuji. Kejadian yang tidak masuk akal
/// terhadap keadaan saat ini diabaikan (server yang memutuskan nanti).
AttendanceRecord? applyPendingEvents(
    AttendanceRecord? server, List<QueuedEvent> pending) {
  if (pending.isEmpty) return server;
  final events = List<QueuedEvent>.from(pending)
    ..sort((a, b) => a.urutan.compareTo(b.urutan));

  var rec = server;
  for (final e in events) {
    final t = e.waktuTampil;
    switch (e.jenis) {
      case QueuedEvent.jenisMasuk:
        if (rec == null || rec.checkOut != null) {
          rec = AttendanceRecord(
            id: 'offline-${e.idKejadian}',
            date: DateTime(t.year, t.month, t.day),
            checkIn: t,
            status: AttendanceStatus.present,
            useGps: true,
            recordedAt: t,
          );
        }
      case QueuedEvent.jenisMulaiIstirahat:
        if (rec != null &&
            rec.checkIn != null &&
            rec.checkOut == null &&
            !rec.isOnBreak) {
          rec = _with(rec, isOnBreak: true, breakStartedAt: t);
        }
      case QueuedEvent.jenisSelesaiIstirahat:
        if (rec != null && rec.isOnBreak) {
          rec = _endBreak(rec, t);
        }
      case QueuedEvent.jenisPulang:
        if (rec != null && rec.checkIn != null && rec.checkOut == null) {
          if (rec.isOnBreak) rec = _endBreak(rec, t);
          rec = _with(rec,
              checkOut: t,
              dateKeluar: DateTime(t.year, t.month, t.day),
              lastUpdatedAt: t);
        }
    }
  }
  return rec;
}

AttendanceRecord _endBreak(AttendanceRecord r, DateTime t) {
  final started = r.breakStartedAt;
  final extra =
      started == null ? 0 : (t.difference(started).inMinutes).clamp(0, 24 * 60);
  return _with(r,
      isOnBreak: false, clearBreakStart: true, breakMinutes: r.breakMinutes + extra);
}

/// Salinan dengan beberapa kolom diubah (`copyWith` bawaan model menghapus
/// snapshot shift dan tidak bisa mengosongkan nilai).
AttendanceRecord _with(
  AttendanceRecord r, {
  DateTime? checkOut,
  DateTime? dateKeluar,
  bool? isOnBreak,
  DateTime? breakStartedAt,
  bool clearBreakStart = false,
  int? breakMinutes,
  DateTime? lastUpdatedAt,
}) {
  return AttendanceRecord(
    id: r.id,
    date: r.date,
    dateKeluar: dateKeluar ?? r.dateKeluar,
    checkIn: r.checkIn,
    checkOut: checkOut ?? r.checkOut,
    breakStart: r.breakStart,
    breakEnd: r.breakEnd,
    status: r.status,
    locationLabel: r.locationLabel,
    useGps: r.useGps,
    lateMinutes: r.lateMinutes,
    overtimeMinutes: r.overtimeMinutes,
    pointsEarned: r.pointsEarned,
    overtimeReason: r.overtimeReason,
    overtimeApplied: r.overtimeApplied,
    overtimeStatus: r.overtimeStatus,
    breakMinutes: breakMinutes ?? r.breakMinutes,
    isOnBreak: isOnBreak ?? r.isOnBreak,
    breakStartedAt:
        clearBreakStart ? null : (breakStartedAt ?? r.breakStartedAt),
    uangMakan: r.uangMakan,
    fotoMasuk: r.fotoMasuk,
    fotoKeluar: r.fotoKeluar,
    recordedAt: r.recordedAt,
    lastUpdatedAt: lastUpdatedAt ?? r.lastUpdatedAt,
    jamMasukShiftSnapshot: r.jamMasukShiftSnapshot,
    jamPulangShiftSnapshot: r.jamPulangShiftSnapshot,
    toleransiMasukSnapshot: r.toleransiMasukSnapshot,
    toleransiPulangSnapshot: r.toleransiPulangSnapshot,
    durasiIstirahatSnapshot: r.durasiIstirahatSnapshot,
  );
}
