import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Nurse Dashboard - YOUR DESIGN KEPT + ALL LOGICS
/// SAVE: Firestore PRIVATE (bookingsByNurse/<myId> + bookingsByClient/<client> + ceoBookings)
/// READ: RTDB PRIVATE (bookingsByNurse/<myId> + bookingsByClient/<clientEmail> - from private client)
/// + RTDB live for CEO + Client sync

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
  String _tab = 'My Bookings';
  StreamSubscription<DatabaseEvent>? _liveSub;
  StreamSubscription<DatabaseEvent>? _liveClientSub;
  Timer? _tickTimer;

  final Color darkPink = const Color(0xFF8E0038);
  final Color darkBg = const Color(0xFF4A001E);
  final Color cardBg = const Color(0xFF5A0A2E);
  final Color yellowBtn = const Color(0xFFFFC107);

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
    _liveClientSub?.cancel();
    _tickTimer?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    ownerUid = FirebaseAuth.instance.currentUser?.uid ?? prefs.getString('uid') ?? '';
    ownerPhone = prefs.getString('phone') ?? FirebaseAuth.instance.currentUser?.phoneNumber ?? '';
    ownerName = prefs.getString('name') ?? '';
    ownerPhoto = prefs.getString('photo') ?? '';
    _startLive();
    await _loadAll();
  }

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

  // ===== READ FROM RTDB - PRIVATE NURSE + PRIVATE CLIENT =====
  void _startLive() {
    final uid = ownerUid.isNotEmpty ? ownerUid : FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) return;
    try {
      // 1. Nurse private RTDB
      _liveSub = FirebaseDatabase.instance.ref('bookingsByNurse/$uid').onValue.listen((_) => _loadAll());
    } catch (_) {}
  }

  void _startLiveFromClient(String clientEmailKey) {
    if (clientEmailKey.isEmpty) return;
    try {
      _liveClientSub?.cancel();
      // 2. Read from RTDB from private client - so nurse see client confirm/cash/cancel live
      _liveClientSub = FirebaseDatabase.instance.ref('bookingsByClient/$clientEmailKey').onValue.listen((_) => _loadAll());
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

    // READ RTDB PRIVATE NURSE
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

    // READ RTDB FROM PRIVATE CLIENT - client confirm / cash / cancel / rating
    try {
      final db = FirebaseDatabase.instance;
      final Set<String> clientKeys = {};
      for (final m in rtBooked) {
        final ek = _clientEmailKey(m);
        if (ek.isNotEmpty) clientKeys.add(ek);
        final cu = (m['clientId'] ?? m['clientUid'] ?? m['userId'] ?? '').toString();
        if (cu.isNotEmpty) clientKeys.add(cu);
      }
      for (final ck in clientKeys) {
        _startLiveFromClient(ck);
        try {
          final s1 = await db.ref('bookingsByClient/$ck').get();
          if (s1.exists && s1.value is Map) {
            (s1.value as Map).forEach((k, v) {
              if (v is Map) {
                final m = Map<String, dynamic>.from(v);
                m['__id'] = k.toString();
                rtBooked.add(m);
              }
            });
          }
        } catch (_) {}
        try {
          final s2 = await db.ref('clientBookings/$ck').get();
          if (s2.exists && s2.value is Map) {
            (s2.value as Map).forEach((k, v) {
              if (v is Map) {
                final m = Map<String, dynamic>.from(v);
                m['__id'] = k.toString();
                rtBooked.add(m);
              }
            });
          }
        } catch (_) {}
      }
    } catch (_) {}

    // Merge - keep latest by updatedAt, only my bookings (nurseId == me OR client linked)
    final Map<String, Map<String, dynamic>> seen = {};
    for (final m in rtBooked) {
      final id = m['__id'].toString();
      final nid = (m['nurseId'] ?? '').toString();
      // Only keep if this booking belongs to me OR no nurseId yet but client linked to my booking
      if (nid.isNotEmpty && nid != ownerUid && !_myKeys.contains(nid)) {
        // Still keep if we already have it from my private path
        if (!seen.containsKey(id)) continue;
      }
      if (!seen.containsKey(id)) {
        seen[id] = m;
      } else {
        final oldTime = int.tryParse('${seen[id]!['updatedAt'] ?? seen[id]!['lastChangedAt'] ?? 0}') ?? 0;
        final newTime = int.tryParse('${m['updatedAt'] ?? m['lastChangedAt'] ?? 0}') ?? 0;
        if (newTime >= oldTime) seen[id]!.addAll(m); else seen[id]!.addAll(m);
      }
    }
    _offers = seen.values.toList();
    _offers.sort((a, b) => _time(b).compareTo(_time(a)));
    if (mounted) setState(() {});
  }

  // ===== ALL LOGICS - KEPT =====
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
  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  // ===== SAVE PRIVATELY AT FIRESTORE + RTDB PRIVATE =====
  Future<void> _syncToCEO(String bookingId, Map<String, dynamic> payload) async {
    if (bookingId.isEmpty) return;
    // Firestore CEO
    try {
      await FirebaseFirestore.instance.collection('ceoBookings').doc(bookingId).set(payload, SetOptions(merge: true));
      await FirebaseFirestore.instance.collection('ceoNotifications').doc(bookingId).set({
        'bookingId': bookingId, 'type': 'booking_update', 'status': payload['status'], 'seen': false,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      }, SetOptions(merge: true));
    } catch (_) {}
    // RTDB CEO for live
    try {
      await FirebaseDatabase.instance.ref('ceoBookings/$bookingId').update(payload);
      await FirebaseDatabase.instance.ref('ceoNotifications/$bookingId').update({
        'bookingId': bookingId, 'type': 'booking_update', 'status': payload['status'],
        'message': 'Booking $bookingId -> ${payload['status']}', 'seen': false,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {}
  }

  Future<void> _syncToClient(Map o, String bookingId, Map<String, dynamic> payload) async {
    final emailKey = _clientEmailKey(o);
    final clientUid = (o['clientId'] ?? o['clientUid'] ?? o['userId'] ?? '').toString();
    // Firestore private client
    try {
      final fs = FirebaseFirestore.instance;
      if (emailKey.isNotEmpty) await fs.collection('bookingsByClient').doc(emailKey).collection('bookings').doc(bookingId).set(payload, SetOptions(merge: true));
      if (clientUid.isNotEmpty) await fs.collection('bookingsByClient').doc(clientUid).collection('bookings').doc(bookingId).set(payload, SetOptions(merge: true));
    } catch (_) {}
    // RTDB private client for live
    try {
      final db = FirebaseDatabase.instance;
      if (emailKey.isNotEmpty) {
        await db.ref('bookingsByClient/$emailKey/$bookingId').update(payload);
        await db.ref('clientBookings/$emailKey/$bookingId').update(payload);
      }
      if (clientUid.isNotEmpty) {
        await db.ref('bookingsByClient/$clientUid/$bookingId').update(payload);
        await db.ref('clientBookings/$clientUid/$bookingId').update(payload);
      }
    } catch (_) {}
  }

  // EVERY BUTTON / CONFIRM GOES THROUGH HERE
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

    // 1. SAVE PRIVATELY AT FIRESTORE - NURSE PRIVATE FIRST
    try {
      final fs = FirebaseFirestore.instance;
      await fs.collection('bookingsByNurse').doc(nurseId).collection('bookings').doc(id).set(payload, SetOptions(merge: true));
      await fs.collection('job_offers').doc(nurseId).collection('offers').doc(id).set(payload, SetOptions(merge: true));
      await fs.collection('nurseBookings').doc(nurseId).collection('bookings').doc(id).set(payload, SetOptions(merge: true));
    } catch (_) {}

    // 2. SAVE PRIVATELY AT FIRESTORE - CLIENT PRIVATE
    // 3. SAVE CEO AT FIRESTORE
    await _syncToClient(o, id, payload);
    await _syncToCEO(id, payload);

    // 4. SAVE RTDB PRIVATE - NURSE + CLIENT + CEO (for live read)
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

    await _loadAll();
  }

  Future<void> _setNurseBusy(String nurseId, bool busy) async {
    if (nurseId.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      await FirebaseDatabase.instance.ref('nurses/$nurseId').update({
        'status': busy ? 'busy' : 'available', 'availability': busy ? 'busy' : 'available', 'isBusy': busy, 'updatedAt': now,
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

  // ===== ALL ACTIONS - SAME AS BEFORE =====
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
    _toast('Work Started - Timer Start + Lock');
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

  // ===== UI - SAME DESIGN AS SCREENSHOT =====
  int _step(Map o) {
    final s = _normStatus(o);
    if (s == 'pending') return 0;
    if (s == 'accepted') return 1;
    if (['on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) return 2;
    if (s == 'work_done_by_nurse') return 3;
    if (s == 'client_confirmed_finished') return 4;
    if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s)) return 5;
    return 0;
  }

  Widget _timelineDot(bool done) {
    return Container(
      width: 26, height: 26,
      decoration: BoxDecoration(shape: BoxShape.circle, color: done ? Colors.green : Colors.transparent, border: Border.all(color: Colors.white, width: 2)),
      child: done ? const Icon(Icons.check, size: 16, color: Colors.white) : null,
    );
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
        if (['accepted', 'on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) {
          toCollect += _num(o['nurseCash'] ?? 0);
        }
      }
    }
    double collected = 0;
    for (final o in _offers) {
      final s = _normStatus(o);
      if (['cash_received_by_nurse', 'completed'].contains(s)) {
        collected += _num(o['nurseCash'] ?? o['nurseCashAmount'] ?? 0);
      }
    }
    final myBookings = _offers.where((e) {
      final s = _normStatus(e);
      return !['completed', 'cash_received_by_nurse', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'refund_paid'].contains(s);
    }).toList();
    final history = _offers.where((e) {
      final s = _normStatus(e);
      return ['completed', 'cash_received_by_nurse', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'refund_paid'].contains(s);
    }).toList();
    final showList = _tab == 'My Bookings' ? myBookings : history;

    return Scaffold(
      backgroundColor: darkBg,
      appBar: AppBar(
        backgroundColor: darkPink, foregroundColor: Colors.white,
        leading: IconButton(icon: const Icon(Icons.menu), onPressed: () {}),
        title: const Text('Nurse Dashboard'),
        actions: [
          IconButton(icon: const Icon(Icons.settings), onPressed: () {}),
          IconButton(icon: const Icon(Icons.notifications), onPressed: () {}),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : RefreshIndicator(
              onRefresh: _loadAll,
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  Row(children: [
                    Expanded(child: _topCard('$pending', 'Pending', Colors.orange)),
                    const SizedBox(width: 10),
                    Expanded(child: _topCard('$active', 'Active', Colors.green)),
                    const SizedBox(width: 10),
                    Expanded(child: _topCard('$completed', 'Completed', Colors.blue)),
                  ]),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: _moneyCard('To Collect (Active)', toCollect, 'Cash from client, NOT CEO', Colors.yellow)),
                    const SizedBox(width: 10),
                    Expanded(child: _moneyCard('Collected', collected, 'Cash already collected', Colors.green)),
                  ]),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () => _loadAll(),
                      style: ElevatedButton.styleFrom(backgroundColor: yellowBtn, padding: const EdgeInsets.all(14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                      child: const Text('See My Job Offers', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 16)),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(color: Colors.white.withOpacity(0.15), borderRadius: BorderRadius.circular(10)),
                    child: Row(children: [
                      Expanded(child: _tabBtn('My Bookings (${myBookings.length})', _tab == 'My Bookings')),
                      Expanded(child: _tabBtn('History (${history.length})', _tab == 'History')),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  if (showList.isEmpty)
                    const Padding(padding: EdgeInsets.all(20), child: Text('No job offers yet. Only bookings assigned to YOU show here.', style: TextStyle(color: Colors.white70), textAlign: TextAlign.center)),
                  ...showList.map((o) => _yourCard(o)),
                ],
              ),
            ),
    );
  }

  Widget _topCard(String value, String label, Color color) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.white.withOpacity(0.12), borderRadius: BorderRadius.circular(12)),
      child: Column(children: [
        Text(value, style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: color)),
        const SizedBox(height: 4),
        Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
      ]),
    );
  }

  Widget _moneyCard(String title, double amount, String sub, Color color) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.black.withOpacity(0.25), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.white.withOpacity(0.15))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(color: Colors.white, fontSize: 12)),
        const SizedBox(height: 4),
        Text('GHS ${amount.toStringAsFixed(2)}', style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 2),
        Text(sub, style: const TextStyle(color: Colors.white54, fontSize: 10)),
      ]),
    );
  }

  Widget _tabBtn(String label, bool active) {
    return GestureDetector(
      onTap: () => setState(() => _tab = active ? _tab : (label.startsWith('My') ? 'My Bookings' : 'History')),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: active ? Colors.white.withOpacity(0.2) : Colors.transparent, borderRadius: BorderRadius.circular(8)),
        child: Text(label, textAlign: TextAlign.center, style: TextStyle(color: active ? Colors.white : Colors.white70, fontWeight: active ? FontWeight.bold : FontWeight.normal)),
      ),
    );
  }

  Widget _yourCard(Map o) {
    final status = _normStatus(o);
    final id = _id(o);
    final step = _step(o);
    final cancelByClient = (o['cancelRequestedBy'] ?? '') == 'client';
    final cancelByNurse = (o['cancelRequestedBy'] ?? '') == 'nurse';
    final timerRunning = _timerRunning(o);
    final toCollectOne = _num(o['nurseCash'] ?? o['nurseCashAmount'] ?? o['payLater'] ?? 0);
    String badge = status.toUpperCase();
    Color badgeColor = Colors.orange;
    if (status == 'pending') { badge = 'PENDING'; badgeColor = Colors.orange; }
    if (status == 'accepted') { badge = 'ACCEPTED'; badgeColor = Colors.blue; }
    if (['on_the_way', 'arrived', 'in_progress', 'close'].contains(status)) { badge = 'IN PROGRESS'; badgeColor = Colors.blue; }
    if (status == 'work_done_by_nurse') { badge = 'WORK DONE'; badgeColor = Colors.blue; }
    if (status == 'client_confirmed_finished') { badge = 'CLIENT OK'; badgeColor = Colors.green; }
    if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(status)) { badge = 'COMPLETED'; badgeColor = Colors.green; }
    if (status == 'cancel_requested') { badge = 'CANCEL REQUESTED'; badgeColor = Colors.purple; }
    if (status == 'cancel_pending_ceo') { badge = 'WAITING CEO'; badgeColor = Colors.purple; }
    if (status == 'rejected_by_nurse') { badge = 'REJECTED'; badgeColor = Colors.red; }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: cardBg, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.white.withOpacity(0.15))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text('$id - ${o['clientName'] ?? ''}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16))),
          const SizedBox(width: 8),
          Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5), decoration: BoxDecoration(color: badgeColor, borderRadius: BorderRadius.circular(12)), child: Text(badge, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold))),
        ]),
        const SizedBox(height: 6),
        Text('Service: ${o['serviceType'] ?? 'Daily'}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
        Text('Location: ${o['patientLocation'] ?? 'Same location as client'}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _timelineItem('Pending', step >= 0)),
          Expanded(child: _timelineItem('Accepted', step >= 1)),
          Expanded(child: _timelineItem('Arrived', step >= 2)),
          Expanded(child: _timelineItem('Work Done', step >= 3)),
          Expanded(child: _timelineItem('Client OK', step >= 4)),
          Expanded(child: _timelineItem('Cash + Rated', step >= 5)),
        ]),
        const SizedBox(height: 12),
        Container(
          width: double.infinity, padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: Colors.black.withOpacity(0.35), borderRadius: BorderRadius.circular(8)),
          child: Row(children: [
            const Icon(Icons.account_balance_wallet, color: Colors.yellow, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text('To Collect CASH after work: GHS ${toCollectOne.toStringAsFixed(2)}', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13))),
          ]),
        ),
        if (_timerStarted(o))
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(timerRunning ? 'WORKING - ${_remainingText(o)} - Nurse LOCKED' : 'TIME REACHED - Work Done now open', style: const TextStyle(color: Colors.orange, fontSize: 11, fontWeight: FontWeight.bold))),
        if (status == 'cancel_requested')
          Padding(padding: const EdgeInsets.only(top: 8), child: Container(width: double.infinity, padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: Colors.purple.shade50, borderRadius: BorderRadius.circular(8)), child: Text(cancelByClient ? 'Client want cancel - Agree or Reject? Waiting CEO after you agree.' : cancelByNurse ? 'You requested cancel - Waiting Client agree + CEO approve.' : 'Cancel requested', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.purple)))),
        if (status == 'cancel_pending_ceo')
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('Both agree - Waiting CEO final approve', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.purple))),
        if (status == 'work_done_by_nurse')
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('Waiting for client to confirm work is done', style: TextStyle(color: Colors.orange, fontSize: 12))),
        if (status == 'client_confirmed_finished')
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('Client confirmed - Waiting cash', style: TextStyle(color: Colors.green, fontSize: 12))),
        if (status == 'cash_received_by_nurse')
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('Cash received - Waiting client rating. You are Available again.', style: TextStyle(color: Colors.green, fontSize: 12))),
        const SizedBox(height: 10),
        if (status == 'pending') Row(children: [
          Expanded(child: ElevatedButton(onPressed: () => _acceptBooking(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept', style: TextStyle(color: Colors.white)))),
          const SizedBox(width: 8),
          Expanded(child: ElevatedButton(onPressed: () => _rejectBooking(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject', style: TextStyle(color: Colors.white)))),
        ]),
        if (status == 'accepted') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _updateStatus(o, 'on_the_way', extra: {'onTheWayAt': DateTime.now().millisecondsSinceEpoch}), child: const Text('On The Way'))),
        if (status == 'on_the_way') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _updateStatus(o, 'arrived', extra: {'arrivedAt': DateTime.now().millisecondsSinceEpoch}), child: const Text('Arrived'))),
        if (status == 'arrived') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _startWork(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Start Work - Timer Start + Lock', style: TextStyle(color: Colors.white)))),
        if (status == 'in_progress') Column(children: [
          SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _workDone(o), style: ElevatedButton.styleFrom(backgroundColor: timerRunning ? Colors.grey : Colors.blue), child: Text(timerRunning ? 'Work Done LOCKED - ${_remainingText(o)}' : 'Work Done', style: const TextStyle(color: Colors.white)))),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: OutlinedButton(onPressed: () => _requestCancel(o), style: OutlinedButton.styleFrom(foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)), child: const Text('Request Cancel (Need Client + CEO)'))),
        ]),
        if (status == 'cancel_requested' && cancelByClient) Row(children: [
          Expanded(child: ElevatedButton(onPressed: () => _agreeClientCancel(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.purple), child: const Text('Agree Cancel', style: TextStyle(color: Colors.white)))),
          const SizedBox(width: 8),
          Expanded(child: ElevatedButton(onPressed: () => _rejectCancelRequest(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Reject - Continue', style: TextStyle(color: Colors.white)))),
        ]),
        if (status == 'cash_confirmed') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _confirmCashReceived(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Confirm Cash Received', style: TextStyle(color: Colors.white)))),
        if (status == 'accepted' || status == 'on_the_way') SizedBox(width: double.infinity, child: TextButton(onPressed: () => _requestCancel(o), child: const Text('Request Cancel', style: TextStyle(color: Colors.red)))),
      ]),
    );
  }

  Widget _timelineItem(String label, bool done) {
    return Column(children: [
      _timelineDot(done),
      const SizedBox(height: 4),
      Text(label, textAlign: TextAlign.center, style: TextStyle(color: done ? Colors.greenAccent : Colors.white70, fontSize: 9, fontWeight: done ? FontWeight.bold : FontWeight.normal)),
    ]);
  }
}
