import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Nurse Dashboard - PRIVATE ONLY + CEO SYNC + ALL LOGICS
/// - Read: bookingsByNurse/<myId> only
/// - Write: own private + client private + ceoBookings + ceoNotifications
/// - Timer: Start Work -> expectedEndAt = start + days*24h, WorkDone/Cash/Rating LOCKED while timer runs, Nurse BUSY
/// - Cancel: 3-way Client Request -> Nurse Agree/Reject -> CEO Approve
/// - Cash: 20% Paystack + 80% Cash, Nurse confirm only after timer + client confirm
/// - Rating: Only after cash + timer, then Nurse Available again
/// - Tracking: Locked until Accept

class NurseDashboardScreen extends StatefulWidget {
  const NurseDashboardScreen({super.key});
  @override
  State<NurseDashboardScreen> createState() => _NurseDashboardScreenState();
}

class _NurseDashboardScreenState extends State<NurseDashboardScreen> {
  List<Map<String, dynamic>> _offers = [];
  bool _loading = true;
  String ownerUid = '';
  String ownerPhone = '';
  String ownerName = '';
  String ownerPhoto = '';
  String ownerEmail = '';
  StreamSubscription<DatabaseEvent>? _liveSub;
  Timer? _tickTimer;

  final Color darkPink = const Color(0xFFD81B60);
  final Color pinkBorder = const Color(0xFFF48FB1);

  @override
  void initState() {
    super.initState();
    _init();
    _tickTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _liveSub?.cancel();
    _tickTimer?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    ownerUid = FirebaseAuth.instance.currentUser?.uid ?? prefs.getString('uid') ?? '';
    ownerPhone = prefs.getString('phone') ?? FirebaseAuth.instance.currentUser?.phoneNumber ?? '';
    ownerName = prefs.getString('name') ?? '';
    ownerPhoto = prefs.getString('photo') ?? '';
    ownerEmail = prefs.getString('email') ?? FirebaseAuth.instance.currentUser?.email ?? '';
    _startLive();
    await _loadAll();
  }

  // ===== IDENTITIES =====
  List<String> get _myKeys {
    final phoneKey = ownerPhone.replaceAll(RegExp(r'[^0-9]'), '');
    final keys = <String>[ownerUid];
    if (phoneKey.isNotEmpty && phoneKey != ownerUid) keys.add(phoneKey);
    if (phoneKey.length > 9) {
      final short = phoneKey.substring(phoneKey.length - 9);
      if (!keys.contains(short)) keys.add(short);
    }
    if (phoneKey.startsWith('233') && phoneKey.length > 3) {
      final g = '0${phoneKey.substring(3)}';
      if (!keys.contains(g)) keys.add(g);
    }
    return keys.where((e) => e.isNotEmpty).toList();
  }

  // ===== READ - PRIVATE ONLY =====
  void _startLive() {
    final uid = ownerUid.isNotEmpty ? ownerUid : FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) return;
    try {
      _liveSub = FirebaseDatabase.instance.ref('bookingsByNurse/$uid').onValue.listen((_) => _loadAll());
    } catch (_) {}
  }

  Future<void> _loadAll() async {
    await _getAllIdentities();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _getAllIdentities() async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isNotEmpty) ownerUid = uid;
    final myKeys = _myKeys;
    List<Map<String, dynamic>> rtBooked = [];
    try {
      final db = FirebaseDatabase.instance;
      final List<Future<DatabaseEvent>> futures = [];
      for (final k in myKeys) {
        futures.add(db.ref('bookingsByNurse/$k').get());
        futures.add(db.ref('nurseBookings/$k').get());
      }
      final results = await Future.wait(futures);
      for (final snap in results) {
        if (!snap.exists) continue;
        final val = snap.value;
        if (val is Map) {
          for (final entry in val.entries) {
            final v = entry.value;
            if (v is Map) {
              final m = Map<String, dynamic>.from(v);
              m['__id'] = entry.key.toString();
              rtBooked.add(m);
            }
          }
        }
      }
    } catch (_) {}
    final Map<String, Map<String, dynamic>> seen = {};
    for (final m in rtBooked) seen[m['__id'].toString()] = m;
    _offers = seen.values.toList();
    if (mounted) setState(() {});
    try {
      final fs = FirebaseFirestore.instance;
      final Map<String, Map<String, dynamic>> merged = {};
      for (final m in _offers) merged[m['__id'].toString()] = m;
      for (final k in myKeys) {
        try {
          final snap = await fs.collection('bookingsByNurse').doc(k).collection('bookings').get();
          for (final d in snap.docs) {
            final m = Map<String, dynamic>.from(d.data());
            m['__id'] = d.id;
            if (!merged.containsKey(d.id)) merged[d.id] = m; else merged[d.id]!.addAll(m);
          }
        } catch (_) {}
        try {
          final snap2 = await fs.collection('job_offers').doc(k).collection('offers').get();
          for (final d in snap2.docs) {
            final m = Map<String, dynamic>.from(d.data());
            m['__id'] = d.id;
            if (!merged.containsKey(d.id)) merged[d.id] = m; else merged[d.id]!.addAll(m);
          }
        } catch (_) {}
        try {
          final snap3 = await fs.collection('nurseBookings').doc(k).collection('bookings').get();
          for (final d in snap3.docs) {
            final m = Map<String, dynamic>.from(d.data());
            m['__id'] = d.id;
            if (!merged.containsKey(d.id)) merged[d.id] = m; else merged[d.id]!.addAll(m);
          }
        } catch (_) {}
      }
      _offers = merged.values.toList();
      _offers.sort((a, b) => _time(b).compareTo(_time(a)));
      if (mounted) setState(() {});
    } catch (_) {}
  }

  // ===== HELPERS - ALL YOUR ORIGINALS =====
  String _normStatus(Map o) {
    var s = (o['status'] ?? 'pending').toString().toLowerCase().trim();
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

  double _num(dynamic x) {
    if (x == null) return 0;
    if (x is num) return x.toDouble();
    return double.tryParse(x.toString()) ?? 0;
  }

  int _time(Map o) => int.tryParse('${o['createdAt'] ?? o['time'] ?? 0}') ?? 0;
  String _id(Map o) => (o['__id'] ?? o['bookingId'] ?? o['id'] ?? '').toString();
  int _days(Map m) {
    final d = _num(m['days'] ?? m['durationDays'] ?? 1);
    return d <= 0 ? 1 : d.toInt();
  }
  int _startAt(Map m) {
    final v = m['startWorkAt'] ?? m['workStartedAt'] ?? 0;
    if (v is int) return v;
    return int.tryParse(v.toString()) ?? 0;
  }
  int _endAt(Map m) {
    final v = m['expectedEndAt'] ?? 0;
    if (v is int && v > 0) return v;
    final s = _startAt(m);
    if (s > 0) return s + (_days(m) * 24 * 60 * 60 * 1000);
    return 0;
  }
  bool _timerStarted(Map m) => _startAt(m) > 0;
  bool _timerRunning(Map m) => _timerStarted(m) && !_timerDone(m);
  bool _timerDone(Map m) {
    final e = _endAt(m);
    if (e <= 0) return false;
    return DateTime.now().millisecondsSinceEpoch >= e;
  }
  String _remainingText(Map m) {
    final e = _endAt(m);
    if (e <= 0) return '';
    final diff = e - DateTime.now().millisecondsSinceEpoch;
    if (diff <= 0) return 'Time reached - Work Done now open';
    final days = diff ~/ (24 * 60 * 60 * 1000);
    final hours = (diff % (24 * 60 * 60 * 1000)) ~/ (60 * 60 * 1000);
    final mins = (diff % (60 * 60 * 1000)) ~/ (60 * 1000);
    if (days > 0) return '$days days $hours hrs left';
    if (hours > 0) return '$hours hrs $mins mins left';
    return '$mins mins left';
  }
  String _clientEmailKey(Map o) => (o['clientEmail'] ?? '').toString().trim().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
  bool _isRated(Map b) => b['rated'] == true || b['rating'] != null;

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  // ===== SYNC - PRIVATE + CLIENT + CEO =====
  Future<void> _syncToCEO(String bookingId, Map<String, dynamic> payload) async {
    if (bookingId.isEmpty) return;
    try {
      await FirebaseDatabase.instance.ref('ceoBookings/$bookingId').update(payload);
      await FirebaseDatabase.instance.ref('ceoNotifications/$bookingId').update({
        'bookingId': bookingId, 'type': 'booking_update', 'status': payload['status'],
        'message': 'Booking $bookingId -> ${payload['status']}',
        'seen': false, 'updatedAt': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {}
    try {
      await FirebaseFirestore.instance.collection('ceoBookings').doc(bookingId).set(payload, SetOptions(merge: true));
      await FirebaseFirestore.instance.collection('ceoNotifications').doc(bookingId).set({
        'bookingId': bookingId, 'type': 'booking_update', 'status': payload['status'], 'seen': false,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  Future<void> _syncToClient(Map o, String bookingId, Map<String, dynamic> payload) async {
    final emailKey = _clientEmailKey(o);
    final clientUid = (o['clientId'] ?? o['clientUid'] ?? o['userId'] ?? '').toString();
    final db = FirebaseDatabase.instance;
    try {
      if (emailKey.isNotEmpty) {
        await db.ref('bookingsByClient/$emailKey/$bookingId').update(payload);
        await db.ref('clientBookings/$emailKey/$bookingId').update(payload);
      }
      if (clientUid.isNotEmpty) {
        await db.ref('bookingsByClient/$clientUid/$bookingId').update(payload);
        await db.ref('clientBookings/$clientUid/$bookingId').update(payload);
      }
    } catch (_) {}
    try {
      final fs = FirebaseFirestore.instance;
      if (emailKey.isNotEmpty) await fs.collection('bookingsByClient').doc(emailKey).collection('bookings').doc(bookingId).set(payload, SetOptions(merge: true));
      if (clientUid.isNotEmpty) await fs.collection('bookingsByClient').doc(clientUid).collection('bookings').doc(bookingId).set(payload, SetOptions(merge: true));
    } catch (_) {}
  }

  Future<void> _updateStatus(Map o, String newStatus, {Map<String, dynamic>? extra}) async {
    final id = _id(o);
    if (id.isEmpty) return;
    final nurseId = (o['nurseId'] ?? ownerUid).toString().isNotEmpty ? (o['nurseId'] ?? ownerUid).toString() : ownerUid;
    final now = DateTime.now().millisecondsSinceEpoch;
    final payload = <String, dynamic>{'status': newStatus, 'lastChangedBy': 'nurse', 'lastChangedAt': now, 'updatedAt': now};
    if (extra != null) payload.addAll(extra);
    final idx = _offers.indexWhere((e) => (e['__id'] ?? '') == id);
    if (idx >= 0) {
      setState(() {
        _offers[idx]['status'] = newStatus;
        if (extra != null) _offers[idx].addAll(extra);
      });
    }
    try {
      final db = FirebaseDatabase.instance;
      await db.ref('bookingsByNurse/$nurseId/$id').update(payload);
      await db.ref('nurseBookings/$nurseId/$id').update(payload);
      for (final k in _myKeys) {
        if (k != nurseId) {
          try { await db.ref('bookingsByNurse/$k/$id').update(payload); } catch (_) {}
          try { await db.ref('nurseBookings/$k/$id').update(payload); } catch (_) {}
        }
      }
    } catch (_) {}
    try {
      final fs = FirebaseFirestore.instance;
      await fs.collection('bookingsByNurse').doc(nurseId).collection('bookings').doc(id).set(payload, SetOptions(merge: true));
      await fs.collection('job_offers').doc(nurseId).collection('offers').doc(id).set(payload, SetOptions(merge: true));
    } catch (_) {}
    await _syncToClient(o, id, payload);
    await _syncToCEO(id, payload);
    await _loadAll();
  }

  Future<void> _setNurseBusy(String nurseId, bool busy) async {
    if (nurseId.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      await FirebaseDatabase.instance.ref('nurses/$nurseId').update({
        'status': busy ? 'busy' : 'available',
        'availability': busy ? 'busy' : 'available',
        'isBusy': busy, 'updatedAt': now,
      });
      await FirebaseDatabase.instance.ref('onlineNurses/$nurseId').update({
        'status': busy ? 'busy' : 'available', 'isBusy': busy,
      });
    } catch (_) {}
    try {
      await FirebaseFirestore.instance.collection('nurses').doc(nurseId).set({
        'status': busy ? 'busy' : 'available', 'availability': busy ? 'busy' : 'available', 'isBusy': busy, 'updatedAt': now,
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  // ===== ACTIONS - ALL ORIGINALS =====
  Future<void> _acceptBooking(Map o) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'accepted', extra: {
      'acceptedAt': now, 'nurseAccepted': true, 'nurseAcceptedAt': now,
      'trackingAllowed': true, 'canClientTrack': true, 'acceptedByNurse': true,
      'nurseId': ownerUid.isNotEmpty ? ownerUid : (o['nurseId'] ?? ''),
      'nurseName': ownerName, 'nursePhone': ownerPhone, 'nursePhoto': ownerPhoto,
    });
    await _setNurseBusy(ownerUid, true);
    _toast('Accepted. Tracking unlocked for client.');
  }

  Future<void> _rejectBooking(Map o) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Reject Booking?'),
      content: const Text('Reject this job? Client go get full 20% refund. You go become Available again.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep Job')),
        ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Reject')),
      ],
    ));
    if (ok != true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'rejected_by_nurse', extra: {
      'rejectedAt': now, 'rejectedByNurse': true, 'refundStatus': 'refund_requested',
      'refundReason': 'nurse_rejected', 'refundRequestedAt': now,
    });
    await _setNurseBusy(ownerUid, false);
    _toast('Rejected - Client refund go start, you are Available again');
  }

  Future<void> _startWork(Map o) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final days = _days(o);
    final end = now + (days * 24 * 60 * 60 * 1000);
    await _updateStatus(o, 'in_progress', extra: {
      'workStartedAt': now, 'startWorkAt': now, 'expectedEndAt': end,
      'workStartAt': now, 'timerStarted': true,
    });
    await _setNurseBusy(ownerUid, true);
    _toast('Work Started - Timer Start + Lock - $days day(s) - Ends ${_remainingText(o)}');
  }

  Future<void> _workDone(Map o) async {
    if (_timerRunning(o)) {
      _toast('Work Done LOCKED - ${_remainingText(o)}');
      return;
    }
    await _updateStatus(o, 'work_done_by_nurse', extra: {
      'workDoneAt': DateTime.now().millisecondsSinceEpoch,
      'workFinishedAt': DateTime.now().millisecondsSinceEpoch,
    });
    _toast('Work Done - Waiting client confirm + cash');
  }

  Future<void> _confirmCashReceived(Map o) async {
    if (_timerStarted(o) && !_timerDone(o)) {
      _toast('Timer never finish yet - ${_remainingText(o)}');
      return;
    }
    if (_normStatus(o) != 'cash_confirmed' && _normStatus(o) != 'client_confirmed_finished') {
      _toast('Wait - Client must confirm finished + cash paid first');
      return;
    }
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Confirm Cash Received?'),
      content: Text('Confirm you received cash: ${o['nurseCash'] ?? o['payLater'] ?? ''} from client?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
        ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Received')),
      ],
    ));
    if (ok != true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'cash_received_by_nurse', extra: {
      'cash80Paid': true, 'cashReceivedAt': now, 'cash80ConfirmedBy': 'nurse',
      'cash80ConfirmedAt': now, 'paymentStatus': 'cash_received',
    });
    _toast('Cash received - Waiting client rating. You are Available again.');
    await _setNurseBusy(ownerUid, false);
  }

  Future<void> _requestCancel(Map o) async {
    final s = _normStatus(o);
    if (s == 'pending') {
      await _rejectBooking(o);
      return;
    }
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Request Cancel?'),
      content: Text('Timer dey run - ${_remainingText(o)}. Cancel need Client agree + CEO approve.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
        ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Request Cancel')),
      ],
    ));
    if (ok != true) return;
    await _updateStatus(o, 'cancel_requested', extra: {
      'cancelRequestedBy': 'nurse', 'cancelRequestedAt': DateTime.now().millisecondsSinceEpoch,
    });
    _toast('Cancel requested - Waiting Client agree + CEO approve');
  }

  Future<void> _agreeClientCancel(Map o) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Agree to Cancel?'),
      content: const Text('Client want cancel. You agree? Go to CEO for final approve.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
        ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Agree')),
      ],
    ));
    if (ok != true) return;
    await _updateStatus(o, 'cancel_pending_ceo', extra: {
      'nurseAgreedCancel': true, 'cancelAgreedAt': DateTime.now().millisecondsSinceEpoch,
    });
    _toast('You agree - Waiting CEO approve');
  }

  Future<void> _rejectCancelRequest(Map o) async {
    await _updateStatus(o, 'in_progress', extra: {'cancelRequestedBy': '', 'cancelRejectedBy': 'nurse'});
    _toast('You reject cancel - Work continue, timer still dey run');
  }

  // ===== UI - SUMMARY + TO COLLECT + CARD =====
  Widget _summaryCard(String title, String value, String sub, Color color) {
    return Expanded(child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: pinkBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontSize: 12, color: Colors.grey)),
        Text(value, style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: color)),
        Text(sub, style: const TextStyle(fontSize: 11, color: Colors.grey)),
      ]),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final pending = _offers.where((e) => _normStatus(e) == 'pending').length;
    final active = _offers.where((e) => ['accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed', 'cancel_requested', 'cancel_pending_ceo'].contains(_normStatus(e))).length;
    final completed = _offers.where((e) => ['completed', 'cash_received_by_nurse'].contains(_normStatus(e))).length;
    double toCollect = 0;
    for (final o in _offers) {
      final s = _normStatus(o);
      if (['work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed'].contains(s)) {
        toCollect += _num(o['nurseCash'] ?? o['nurseCashAmount'] ?? o['total'] ?? 0);
      }
    }
    if (toCollect == 0) {
      for (final o in _offers) {
        final s = _normStatus(o);
        if (['in_progress', 'arrived', 'on_the_way'].contains(s)) {
          toCollect += _num(o['nurseCash'] ?? 0);
        }
      }
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Nurse Dashboard'), backgroundColor: darkPink, foregroundColor: Colors.white),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadAll,
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  Row(children: [
                    _summaryCard('My Bookings', '${_offers.length}', 'All jobs for you', darkPink),
                    const SizedBox(width: 8),
                    _summaryCard('Pending', '$pending', 'Need your Accept', Colors.orange),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    _summaryCard('Active', '$active', 'Working / Waiting', Colors.blue),
                    const SizedBox(width: 8),
                    _summaryCard('Completed', '$completed', 'Cash + Rated', Colors.green),
                  ]),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity, padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: pinkBorder)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('To Collect (Cash from client)', style: TextStyle(fontWeight: FontWeight.bold)),
                      Text('GHS ${toCollect.toStringAsFixed(0)}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Colors.green)),
                      const Text('Collect 80% cash from client after timer finish + client confirm', style: TextStyle(fontSize: 11, color: Colors.grey)),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  if (_offers.isEmpty)
                    const Center(child: Padding(padding: EdgeInsets.all(20), child: Text('No job offers yet. Only bookings assigned to YOU show here.'))),
                  ..._offers.map((o) => _card(o)),
                ],
              ),
            ),
    );
  }

  Widget _card(Map o) {
    final status = _normStatus(o);
    final id = _id(o);
    final timerRunning = _timerRunning(o);
    final cancelByClient = (o['cancelRequestedBy'] ?? '') == 'client';
    final cancelByNurse = (o['cancelRequestedBy'] ?? '') == 'nurse';
    return Card(margin: const EdgeInsets.only(bottom: 12), child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Booking $id', style: const TextStyle(fontWeight: FontWeight.bold)),
      Text('Client: ${o['clientName'] ?? ''} - ${o['clientPhone'] ?? ''}'),
      Text('Patient: ${o['patientName'] ?? ''} - ${o['patientLocation'] ?? ''}'),
      Text('Status: $status'),
      Text('Total: ${o['currency'] ?? 'GHS'} ${o['total'] ?? ''} - Cash: ${o['nurseCash'] ?? ''}'),
      if (_timerStarted(o))
        Padding(padding: const EdgeInsets.only(top: 8), child: Row(children: [
          Icon(Icons.timer, size: 16, color: timerRunning ? Colors.orange : Colors.green),
          const SizedBox(width: 6),
          Expanded(child: Text(timerRunning ? 'WORKING - ${_remainingText(o)} - Nurse LOCKED' : 'TIME REACHED - Work Done now open', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
        ])),
      if (status == 'cancel_requested')
        Padding(padding: const EdgeInsets.only(top: 8), child: Container(width: double.infinity, padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: Colors.purple.shade50, borderRadius: BorderRadius.circular(8)), child: Text(cancelByClient ? 'Client want cancel - Agree or Reject? Waiting CEO after you agree.' : cancelByNurse ? 'You requested cancel - Waiting Client agree + CEO approve.' : 'Cancel requested', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.purple)))),
      if (status == 'cancel_pending_ceo')
        const Padding(padding: EdgeInsets.only(top: 8), child: Text('Both agree - Waiting CEO final approve', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.purple))),
      const SizedBox(height: 10),
      if (status == 'pending') Row(children: [
        Expanded(child: ElevatedButton(onPressed: () => _acceptBooking(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept', style: TextStyle(color: Colors.white)))),
        const SizedBox(width: 8),
        Expanded(child: ElevatedButton(onPressed: () => _rejectBooking(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject', style: TextStyle(color: Colors.white)))),
      ]),
      if (status == 'accepted') Column(children: [
        SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _updateStatus(o, 'on_the_way', extra: {'onTheWayAt': DateTime.now().millisecondsSinceEpoch}), child: const Text('On The Way'))),
        const SizedBox(height: 8),
        SizedBox(width: double.infinity, child: TextButton(onPressed: () => _requestCancel(o), child: const Text('Request Cancel', style: TextStyle(color: Colors.red)))),
      ]),
      if (status == 'on_the_way') Column(children: [
        SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _updateStatus(o, 'arrived', extra: {'arrivedAt': DateTime.now().millisecondsSinceEpoch}), child: const Text('Arrived'))),
        const SizedBox(height: 8),
        SizedBox(width: double.infinity, child: TextButton(onPressed: () => _requestCancel(o), child: const Text('Request Cancel', style: TextStyle(color: Colors.red)))),
      ]),
      if (status == 'arrived') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _startWork(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Start Work - Timer Start + Lock', style: TextStyle(color: Colors.white)))),
      if (status == 'in_progress') Column(children: [
        SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _workDone(o), style: ElevatedButton.styleFrom(backgroundColor: timerRunning ? Colors.grey : Colors.blue), child: Text(timerRunning ? 'Work Done LOCKED - ${_remainingText(o)}' : 'Work Done', style: const TextStyle(color: Colors.white)))),
        const SizedBox(height: 8),
        SizedBox(width: double.infinity, child: OutlinedButton(onPressed: () => _requestCancel(o), style: OutlinedButton.styleFrom(foregroundColor: Colors.red), child: const Text('Request Cancel (Need Client + CEO)'))),
      ]),
      if (status == 'cancel_requested' && cancelByClient) Row(children: [
        Expanded(child: ElevatedButton(onPressed: () => _agreeClientCancel(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.purple), child: const Text('Agree Cancel', style: TextStyle(color: Colors.white)))),
        const SizedBox(width: 8),
        Expanded(child: ElevatedButton(onPressed: () => _rejectCancelRequest(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Reject - Continue', style: TextStyle(color: Colors.white)))),
      ]),
      if (status == 'work_done_by_nurse') const Text('Waiting for client to confirm work done + pay cash', style: TextStyle(color: Colors.orange, fontSize: 12)),
      if (status == 'client_confirmed_finished') const Text('Client confirmed - Waiting cash', style: TextStyle(color: Colors.green, fontSize: 12)),
      if (status == 'cash_confirmed') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _confirmCashReceived(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Confirm Cash Received', style: TextStyle(color: Colors.white)))),
      if (status == 'cash_received_by_nurse') const Text('Cash received - Waiting client rating. You are Available again.', style: TextStyle(color: Colors.green, fontSize: 12)),
      if (status == 'accepted' || status == 'on_the_way') SizedBox(width: double.infinity, child: TextButton(onPressed: () => _requestCancel(o), child: const Text('Request Cancel', style: TextStyle(color: Colors.red)))),
    ])));
  }
}
