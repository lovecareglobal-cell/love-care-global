import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'ceo_observe_map.dart';

/// CEO Booking Progress - OPEN ONE BOOKING ID
/// Shows EVERYTHING live till end of rating
/// + Observe on Map button during journey (On The Way / Arrived / In Progress)

class CeoBookingProgressScreen extends StatefulWidget {
  final String bookingId;
  final Map? initialData;
  const CeoBookingProgressScreen({super.key, required this.bookingId, this.initialData});
  @override
  State<CeoBookingProgressScreen> createState() => _CeoBookingProgressScreenState();
}

class _CeoBookingProgressScreenState extends State<CeoBookingProgressScreen> {
  Map<String, dynamic> b = {};
  bool _loading = true;
  StreamSubscription? _fsSub;
  StreamSubscription<DatabaseEvent>? _rtdbSub;
  Timer? _tick;

  final Color darkPink = const Color(0xFF8E0038);
  final Color darkBg = const Color(0xFF4A001E);
  final Color cardBg = const Color(0xFF5A0A2E);

  @override
  void initState() {
    super.initState();
    if (widget.initialData != null) b = Map<String, dynamic>.from(widget.initialData!);
    _load();
    _tick = Timer.periodic(const Duration(seconds: 10), (_) { if (mounted) setState(() {}); });
    try {
      _fsSub = FirebaseFirestore.instance.collection('ceoBookings').doc(widget.bookingId).snapshots().listen((doc) {
        if (doc.exists && mounted) setState(() { b.addAll(doc.data()!); _loading = false; });
      });
    } catch (_) {}
    try {
      _rtdbSub = FirebaseDatabase.instance.ref('ceoBookings/${widget.bookingId}').onValue.listen((e) {
        if (e.snapshot.exists && e.snapshot.value is Map && mounted) setState(() { b.addAll(Map<String, dynamic>.from(e.snapshot.value as Map)); });
      });
    } catch (_) {}
  }

  @override
  void dispose() { _fsSub?.cancel(); _rtdbSub?.cancel(); _tick?.cancel(); super.dispose(); }

  Future<void> _load() async {
    try {
      final doc = await FirebaseFirestore.instance.collection('ceoBookings').doc(widget.bookingId).get();
      if (doc.exists && mounted) setState(() { b.addAll(doc.data()!); });
    } catch (_) {}
    try {
      final snap = await FirebaseDatabase.instance.ref('ceoBookings/${widget.bookingId}').get();
      if (snap.exists && snap.value is Map && mounted) setState(() { b.addAll(Map<String, dynamic>.from(snap.value as Map)); });
    } catch (_) {}
    // Also fetch nurse live location from nurse private Firestore (for map)
    try {
      final nid = (b['nurseId'] ?? '').toString();
      if (nid.isNotEmpty) {
        final ndoc = await FirebaseFirestore.instance.collection('bookingsByNurse').doc(nid).collection('bookings').doc(widget.bookingId).get();
        if (ndoc.exists && mounted) setState(() { b.addAll(ndoc.data()!); });
      }
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  String _s() {
    var s = (b['status'] ?? 'pending').toString().toLowerCase().trim();
    if (['pending', 'new', 'waiting'].contains(s)) return 'pending';
    if (['accepted', 'accept', 'approved'].contains(s)) return 'accepted';
    if (['on_the_way', 'onway', 'on_way', 'en_route'].contains(s)) return 'on_the_way';
    if (['arrived', 'reach', 'reached'].contains(s)) return 'arrived';
    if (['started', 'work_started', 'working', 'in_progress', 'start_work'].contains(s)) return 'in_progress';
    if (['close', 'closing'].contains(s)) return 'close';
    if (['finished', 'work_completed', 'work_done', 'work_done_by_nurse'].contains(s)) return 'work_done_by_nurse';
    if (['client_confirmed_finished'].contains(s)) return 'client_confirmed_finished';
    if (['cash_paid', 'cash_confirmed'].contains(s)) return 'cash_confirmed';
    if (['cash_received_by_nurse', 'nurse_received_cash'].contains(s)) return 'cash_received_by_nurse';
    if (['complete', 'completed', 'done'].contains(s)) return 'completed';
    if (['nurse_rejected', 'declined', 'rejected_by_nurse'].contains(s)) return 'rejected_by_nurse';
    if (['cancelled_by_client', 'client_cancelled'].contains(s)) return 'cancelled_by_client';
    if (['cancelled', 'canceled'].contains(s)) return 'cancelled';
    if (['cancel_requested_by_client', 'cancel_requested_by_nurse', 'cancel_requested'].contains(s)) return 'cancel_requested';
    if (['cancel_pending_ceo', 'cancel_waiting_ceo'].contains(s)) return 'cancel_pending_ceo';
    if (['refund_requested'].contains(s)) return 'refund_requested';
    if (['refund_approved'].contains(s)) return 'refund_approved';
    if (['refund_paid', 'refunded'].contains(s)) return 'refund_paid';
    if (['closed_no_rebook'].contains(s)) return 'closed_no_rebook';
    return s;
  }
  double _num(dynamic x) { if (x == null) return 0; if (x is num) return x.toDouble(); return double.tryParse(x.toString()) ?? 0; }
  String _clientEmailKey() => (b['clientEmail'] ?? '').toString().trim().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
  int _days() { final d = _num(b['days'] ?? b['durationDays'] ?? 1); return d <= 0 ? 1 : d.toInt(); }
  int _startAt() { final v = b['startWorkAt'] ?? b['workStartedAt'] ?? 0; if (v is int) return v; return int.tryParse(v.toString()) ?? 0; }
  int _endAt() { final v = b['expectedEndAt'] ?? 0; if (v is int && v > 0) return v; final s = _startAt(); if (s > 0) return s + (_days() * 24 * 60 * 60 * 1000); return 0; }
  bool _timerStarted() => _startAt() > 0;
  bool _timerDone() { final e = _endAt(); if (e <= 0) return false; return DateTime.now().millisecondsSinceEpoch >= e; }
  String _remaining() {
    final e = _endAt(); if (e <= 0) return '';
    final diff = e - DateTime.now().millisecondsSinceEpoch;
    if (diff <= 0) return 'Time reached';
    final d = diff ~/ (24 * 60 * 60 * 1000); final h = (diff % (24 * 60 * 60 * 1000)) ~/ (60 * 60 * 1000); final m = (diff % (60 * 60 * 1000)) ~/ (60 * 1000);
    if (d > 0) return '$d days $h hrs left';
    if (h > 0) return '$h hrs $m mins left';
    return '$m mins left';
  }
  String _date(int ms) { if (ms <= 0) return '-'; final dt = DateTime.fromMillisecondsSinceEpoch(ms); return '${dt.day}/${dt.month}/${dt.year} ${dt.hour}:${dt.minute.toString().padLeft(2, '0')}'; }
  void _toast(String m) { if (!mounted) return; ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m))); }

  Future<void> _ceoUpdate(String newStatus, {Map<String, dynamic>? extra}) async {
    final id = widget.bookingId;
    final now = DateTime.now().millisecondsSinceEpoch;
    final payload = <String, dynamic>{'status': newStatus, 'lastChangedBy': 'ceo', 'lastChangedAt': now, 'updatedAt': now};
    if (extra != null) payload.addAll(extra);
    final nurseId = (b['nurseId'] ?? '').toString();
    final emailKey = _clientEmailKey();
    final clientUid = (b['clientId'] ?? b['clientUid'] ?? b['userId'] ?? '').toString();
    setState(() { b['status'] = newStatus; if (extra != null) b.addAll(extra); });
    try {
      final fs = FirebaseFirestore.instance;
      await fs.collection('ceoBookings').doc(id).set(payload, SetOptions(merge: true));
      await fs.collection('ceoNotifications').doc(id).set({'bookingId': id, 'type': 'ceo_action', 'status': newStatus, 'seen': false, 'updatedAt': now}, SetOptions(merge: true));
      if (nurseId.isNotEmpty) { await fs.collection('bookingsByNurse').doc(nurseId).collection('bookings').doc(id).set(payload, SetOptions(merge: true)); await fs.collection('job_offers').doc(nurseId).collection('offers').doc(id).set(payload, SetOptions(merge: true)); }
      if (emailKey.isNotEmpty) await fs.collection('bookingsByClient').doc(emailKey).collection('bookings').doc(id).set(payload, SetOptions(merge: true));
      if (clientUid.isNotEmpty) await fs.collection('bookingsByClient').doc(clientUid).collection('bookings').doc(id).set(payload, SetOptions(merge: true));
    } catch (_) {}
    try {
      final db = FirebaseDatabase.instance;
      await db.ref('ceoBookings/$id').update(payload);
      if (nurseId.isNotEmpty) { await db.ref('bookingsByNurse/$nurseId/$id').update(payload); await db.ref('nurseBookings/$nurseId/$id').update(payload); }
      if (emailKey.isNotEmpty) { await db.ref('bookingsByClient/$emailKey/$id').update(payload); await db.ref('clientBookings/$emailKey/$id').update(payload); }
      if (clientUid.isNotEmpty) { await db.ref('bookingsByClient/$clientUid/$id').update(payload); await db.ref('clientBookings/$clientUid/$id').update(payload); }
    } catch (_) {}
  }

  Future<void> _setNurseAvailable() async {
    final nid = (b['nurseId'] ?? '').toString(); if (nid.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    try { await FirebaseDatabase.instance.ref('nurses/$nid').update({'status': 'available', 'availability': 'available', 'isBusy': false, 'updatedAt': now}); await FirebaseDatabase.instance.ref('onlineNurses/$nid').update({'status': 'available', 'isBusy': false}); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('nurses').doc(nid).set({'status': 'available', 'availability': 'available', 'isBusy': false, 'updatedAt': now}, SetOptions(merge: true)); } catch (_) {}
  }

  void _openMap() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => CeoObserveMapScreen(bookingId: widget.bookingId, booking: b)));
  }

  Widget _dot(bool done, bool current) => Container(width: 30, height: 30, decoration: BoxDecoration(shape: BoxShape.circle, color: done ? Colors.green : current ? Colors.blue : Colors.transparent, border: Border.all(color: Colors.white, width: 2)), child: done ? const Icon(Icons.check, size: 16, color: Colors.white) : null);
  Widget _line(bool done) => Expanded(child: Container(height: 3, color: done ? Colors.green : Colors.white24));

  Widget _row(String title, String sub, int ms, bool done, bool current) {
    return Padding(padding: const EdgeInsets.only(bottom: 12), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _dot(done, current), const SizedBox(width: 12),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: TextStyle(color: done ? Colors.greenAccent : current ? Colors.white : Colors.white70, fontWeight: FontWeight.bold, fontSize: 14)), const SizedBox(height: 2), Text(sub, style: const TextStyle(color: Colors.white60, fontSize: 12)), if (ms > 0) Text(_date(ms), style: const TextStyle(color: Colors.white38, fontSize: 11))])),
      if (done) const Icon(Icons.check_circle, color: Colors.green, size: 20),
      if (current) Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3), decoration: BoxDecoration(color: Colors.blue, borderRadius: BorderRadius.circular(10)), child: const Text('LIVE', style: TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold))),
    ]));
  }

  @override
  Widget build(BuildContext context) {
    final s = _s();
    final ceoFee = _num(b['ceoFee'] ?? b['amountPaid'] ?? 0);
    final nurseCash = _num(b['nurseCash'] ?? b['nurseCashAmount'] ?? 0);
    final total = _num(b['total'] ?? b['totalAmount'] ?? (ceoFee + nurseCash));
    final dist = _num(b['nurseDistanceMeters']);
    final progress = dist > 0 ? ((5000 - dist) / 5000).clamp(0.0, 1.0) : (s == 'arrived' ? 1.0 : 0.0);
    final canObserveMap = ['accepted', 'on_the_way', 'arrived', 'in_progress', 'close'].contains(s);
    final step = s == 'pending' ? 0 : s == 'accepted' ? 1 : ['on_the_way', 'arrived', 'in_progress', 'close'].contains(s) ? 2 : s == 'work_done_by_nurse' ? 3 : s == 'client_confirmed_finished' ? 4 : ['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s) ? 5 : 0;

    return Scaffold(
      backgroundColor: darkBg,
      appBar: AppBar(backgroundColor: darkPink, foregroundColor: Colors.white, title: Text(widget.bookingId)),
      body: _loading ? const Center(child: CircularProgressIndicator(color: Colors.white)) : RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.all(12), children: [
        Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: cardBg, borderRadius: BorderRadius.circular(12)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [Expanded(child: Text(widget.bookingId, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 17))), Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5), decoration: BoxDecoration(color: s == 'cancel_pending_ceo' ? Colors.red : Colors.blue, borderRadius: BorderRadius.circular(12)), child: Text(s.toUpperCase(), style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)))]),
          const SizedBox(height: 8),
          Text('Client: ${b['clientName'] ?? ''} - ${b['clientEmail'] ?? ''}', style: const TextStyle(color: Colors.white70, fontSize: 13)),
          Text('Nurse: ${b['nurseName'] ?? ''} - ${b['nursePhone'] ?? ''}', style: const TextStyle(color: Colors.white70, fontSize: 13)),
          Text('Service: ${b['serviceType'] ?? 'Daily'} - ${_days()} day(s)', style: const TextStyle(color: Colors.white70, fontSize: 13)),
          Text('Location: ${b['patientLocation'] ?? ''}', style: const TextStyle(color: Colors.white70, fontSize: 13)),
        ])),
        const SizedBox(height: 12),

        // ===== OBSERVE ON MAP - ONLY DURING JOURNEY =====
        if (canObserveMap) SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: _openMap, icon: const Icon(Icons.map, color: Colors.white), label: const Text('Observe on Map - Live Journey', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), style: ElevatedButton.styleFrom(backgroundColor: Colors.blue, padding: const EdgeInsets.all(14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))))),
        if (canObserveMap) const SizedBox(height: 12),

        // ===== UBER JOURNEY =====
        if (['accepted', 'on_the_way', 'arrived'].contains(s)) Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: s == 'arrived' ? Colors.green : Colors.blue, borderRadius: BorderRadius.circular(12)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [Icon(s == 'arrived' ? Icons.check_circle : Icons.location_on, color: Colors.white), const SizedBox(width: 8), Expanded(child: Text(s == 'arrived' ? 'Nurse has arrived' : (b['proximityMessage'] ?? 'Nurse is on the way'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15)))]),
          const SizedBox(height: 4),
          Text(s == 'arrived' ? 'Nurse is at client home now' : (b['proximityEta'] ?? b['journeyUpdate'] ?? 'Waiting...'), style: const TextStyle(color: Colors.white70, fontSize: 12)),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: progress, backgroundColor: Colors.white30, valueColor: const AlwaysStoppedAnimation<Color>(Colors.white)),
          const SizedBox(height: 6),
          Text('Distance: ${dist > 1000 ? '${(dist / 1000).toStringAsFixed(1)} km' : '${dist.toInt()}m'} away', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          if (b['arrivedBy'] == 'system_auto') const Padding(padding: EdgeInsets.only(top: 4), child: Text('System marked Arrived automatically - 100m', style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold))),
        ])),
        if (['accepted', 'on_the_way', 'arrived'].contains(s)) const SizedBox(height: 12),

        // ===== TIMELINE =====
        Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: cardBg, borderRadius: BorderRadius.circular(12)), child: Column(children: [
          Row(children: [_dot(step >= 0, step == 0), _line(step >= 1), _dot(step >= 1, step == 1), _line(step >= 2), _dot(step >= 2, step == 2), _line(step >= 3), _dot(step >= 3, step == 3), _line(step >= 4), _dot(step >= 4, step == 4), _line(step >= 5), _dot(step >= 5, step == 5)]),
          const SizedBox(height: 8),
          const Row(children: [Expanded(child: Text('Pending', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 9))), Expanded(child: Text('Accepted', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 9))), Expanded(child: Text('Arrived', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 9))), Expanded(child: Text('Work Done', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 9))), Expanded(child: Text('Client OK', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 9))), Expanded(child: Text('Cash+Rated', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 9)))]),
        ])),
        const SizedBox(height: 12),

        // ===== LIVE PROGRESS TILL RATING =====
        Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: cardBg, borderRadius: BorderRadius.circular(12)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [const Text('Live Progress', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)), const SizedBox(width: 8), Container(width: 8, height: 8, decoration: const BoxDecoration(color: Colors.green, shape: BoxShape.circle)), const SizedBox(width: 4), const Text('LIVE', style: TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.bold))]),
          const SizedBox(height: 14),
          _row('Pending', 'Client booked nurse', _num(b['createdAt']), step >= 0, s == 'pending'),
          _row('Accepted', 'Nurse accepted - Tracking unlocked', _num(b['acceptedAt'] ?? b['nurseAcceptedAt']), step >= 1, s == 'accepted'),
          _row('On The Way', 'Nurse journey - Uber updates live', _num(b['onTheWayAt']), ['on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s), s == 'on_the_way'),
          _row('Arrived', b['arrivedBy'] == 'system_auto' ? 'System marked Arrived - Nurse reached home (100m)' : 'Nurse arrived at client home', _num(b['arrivedAt']), ['arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s), s == 'arrived'),
          _row('Work Started', b['startWorkBy'] == 'system_auto' ? 'System auto-started - Stayed 2 mins' : 'Nurse started work - Timer + Lock', _num(b['workStartedAt'] ?? b['startWorkAt']), ['in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s), s == 'in_progress'),
          _row('Work Done by Nurse', 'Nurse says work done', _num(b['workDoneAt'] ?? b['workFinishedAt']), ['work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s), s == 'work_done_by_nurse'),
          _row('Client Confirmed Finished', 'Client confirmed work is done', _num(b['clientConfirmedAt']), ['client_confirmed_finished', 'cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s), s == 'client_confirmed_finished'),
          _row('Cash Confirmed', 'Client paid cash to nurse', _num(b['cashConfirmedAt']), ['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s), s == 'cash_confirmed'),
          _row('Cash Received by Nurse', 'Nurse confirmed cash received', _num(b['cashReceivedAt'] ?? b['cash80ConfirmedAt']), ['cash_received_by_nurse', 'completed'].contains(s), s == 'cash_received_by_nurse'),
          _row('Completed + Rated', b['rating'] != null ? 'Client rated ${b['rating']} / 5 - ${b['ratingComment'] ?? ''}' : 'Waiting client rating - END', _num(b['ratedAt']), s == 'completed', s == 'completed'),
          if (['cancel_requested', 'cancel_pending_ceo', 'cancelled', 'refund_requested', 'refund_approved', 'refund_paid', 'rejected_by_nurse'].contains(s)) ...[const Divider(color: Colors.white24), _row('Cancel / Refund', 'Cancel by ${b['cancelRequestedBy'] ?? ''} - Refund: ${b['refundStatus'] ?? '-'}', _num(b['cancelRequestedAt'] ?? b['refundRequestedAt']), true, false)],
        ])),
        const SizedBox(height: 12),

        if (_timerStarted()) Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: Colors.black.withOpacity(0.35), borderRadius: BorderRadius.circular(12)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(_timerDone() ? 'TIME REACHED' : 'WORKING - ${_remaining()} - Nurse LOCKED', style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold)), const SizedBox(height: 6), Text('Start: ${_date(_startAt())}  |  End: ${_date(_endAt())}', style: const TextStyle(color: Colors.white70, fontSize: 12))])),
        if (_timerStarted()) const SizedBox(height: 12),

        Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: cardBg, borderRadius: BorderRadius.circular(12)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Money Split', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          Row(children: [const Expanded(child: Text('Total', style: TextStyle(color: Colors.white70))), Text('GHS ${total.toStringAsFixed(2)}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))]),
          const SizedBox(height: 4),
          Row(children: [const Expanded(child: Text('CEO 20%', style: TextStyle(color: Colors.white70))), Text('GHS ${ceoFee.toStringAsFixed(2)}', style: const TextStyle(color: Colors.yellow, fontWeight: FontWeight.bold))]),
          const SizedBox(height: 4),
          Row(children: [const Expanded(child: Text('Nurse Cash 80%', style: TextStyle(color: Colors.white70))), Text('GHS ${nurseCash.toStringAsFixed(2)}', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold))]),
        ])),
        const SizedBox(height: 12),

        if (s == 'cancel_pending_ceo') Row(children: [Expanded(child: ElevatedButton(onPressed: () async { await _ceoUpdate('cancelled', extra: {'cancelApprovedByCeo': true, 'refundStatus': 'refund_requested'}); await _setNurseAvailable(); _toast('Cancel approved'); }, style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Approve Cancel', style: TextStyle(color: Colors.white)))), const SizedBox(width: 8), Expanded(child: ElevatedButton(onPressed: () async { await _ceoUpdate('in_progress', extra: {'cancelRequestedBy': ''}); _toast('Cancel rejected'); }, style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Reject Cancel', style: TextStyle(color: Colors.white))))]),
        if (s == 'refund_requested') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () async { await _ceoUpdate('refund_approved', extra: {'refundApprovedByCeo': true}); _toast('Refund approved'); }, style: ElevatedButton.styleFrom(backgroundColor: Colors.purple), child: const Text('Approve Refund', style: TextStyle(color: Colors.white)))),
        if (s == 'refund_approved') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () async { await _ceoUpdate('refund_paid', extra: {'refundPaidBy': 'ceo'}); _toast('Refund paid'); }, style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Mark Refund Paid', style: TextStyle(color: Colors.white)))),
        const SizedBox(height: 20),
      ])),
    );
  }
}
