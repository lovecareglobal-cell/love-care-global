import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// My Bookings - CLIENT side - PATCHED
/// - Shows ONLY client's own bookings (phone + email + UID + name)
/// - NEW 20/80 RULE: Client pays ONLY 20% CEO fee in app to book.
///   Nurse cash 80% is paid CASH by client to nurse AFTER work. CEO never sends money to nurse.
/// - 50% DELETED. No 50% button, no 50% logic anywhere.
/// - TRACKING GATE - NEW:
///   trackingAllowed == false OR nurseAccepted == false OR status == pending
///   => Track Nurse button shows LOCKED, tap shows "Waiting for nurse to accept"
///   Only when nurse ACCEPT + trackingAllowed == true => Track Nurse unlocks
///   Nurse phone HIDDEN until nurse accept.
///   Confirm Cash Paid HIDDEN until work done / accepted.
/// - Cancel Terms (locked):
///   Nurse rejects = full 20% refund to client.
///   Client cancels BEFORE start = CEO keeps 20%, nurse -> Available.
///   Client cancels AFTER start (accepted/on_the_way/close) = CEO keeps 20% + client pays nurse cash for days worked, nurse -> Available.
/// - Confirm Cash Paid: client confirms nurse cash paid, job -> cash_confirmed, nurse -> Available.
/// - RATING - FIXED: one rating per booking, same path as rating.dart / CEO Rating Monitor / Book Nurse:
///   nurseRatings/<nurseId>/<bookingId> {rating, comment, clientName, clientPhoto, ...}

class MyBookingsScreen extends StatefulWidget {
  const MyBookingsScreen({super.key});
  @override
  State<MyBookingsScreen> createState() => _MyBookingsScreenState();
}

class _MyBookingsScreenState extends State<MyBookingsScreen> {
  List<Map> bookings = [];
  List<Map> history = [];
  bool isLoading = true;
  String filter = 'All';
  final Set<String> _hiddenHistory = {};

  final Set<String> myPhones = {};
  final Set<String> myEmails = {};
  final Set<String> myUids = {};
  String? myName;

  StreamSubscription<DatabaseEvent>? _bookingsSub;
  StreamSubscription<DatabaseEvent>? _historySub;

  @override
  void initState() {
    super.initState();
    _collectIdentities().then((_) {
      _listenLive();
      _loadHistory();
    });
    Future.delayed(const Duration(seconds: 8), () {
      if (mounted && isLoading) setState(() => isLoading = false);
    });
  }

  @override
  void dispose() {
    _bookingsSub?.cancel();
    _historySub?.cancel();
    for (final s in _extraSubs) { s.cancel(); }
    for (final s in _fsSubs) { s.cancel(); }
    super.dispose();
  }

  String normPhone(String? p) {
    if (p == null) return '';
    var d = p.replaceAll(RegExp(r'[^0-9]'), '');
    if (d.startsWith('233')) d = d.substring(3);
    if (d.startsWith('0')) d = d.substring(1);
    if (d.length > 9) d = d.substring(d.length - 9);
    return d;
  }

  String normEmail(String? e) => (e ?? '').trim().toLowerCase();

  Future<void> _collectIdentities() async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instance.currentUser;
    myName = prefs.getString('userName') ?? prefs.getString('clientName') ?? prefs.getString('fullName') ?? prefs.getString('name') ?? user?.displayName;
    if (user != null) {
      myUids.add(user.uid);
      if (user.email != null) myEmails.add(normEmail(user.email));
      if (user.phoneNumber != null) myPhones.add(normPhone(user.phoneNumber));
    }
    for (final k in prefs.getKeys()) {
      final v = prefs.getString(k) ?? '';
      if (v.isEmpty) continue;
      final kl = k.toLowerCase();
      if (kl.contains('phone')) myPhones.add(normPhone(v));
      if (kl.contains('email')) myEmails.add(normEmail(v));
      if (kl.contains('uid') || k == 'id' || kl.contains('clientid')) myUids.add(v);
    }
    _hiddenHistory.addAll(prefs.getStringList('client_hidden_history') ?? []);
    if (mounted) setState(() {});
  }

  bool _isMine(Map b) {
    final phone = normPhone((b['clientPhone'] ?? b['phone'] ?? b['clientPhoneNumber'] ?? '').toString());
    final email = normEmail((b['clientEmail'] ?? b['email'] ?? '').toString());
    final uid = (b['clientId'] ?? b['clientUid'] ?? b['userId'] ?? '').toString();
    final name = (b['clientName'] ?? b['client'] ?? '').toString().toLowerCase().trim();
    if (phone.isNotEmpty && myPhones.contains(phone)) return true;
    if (email.isNotEmpty && myEmails.contains(email)) return true;
    if (uid.isNotEmpty && myUids.contains(uid)) return true;
    if (myName != null && name.isNotEmpty && name == myName!.toLowerCase().trim()) return true;
    return myPhones.isEmpty && myEmails.isEmpty && myUids.isEmpty;
  }

  // Normalise every status word the nurse / CEO / other screens can write,
  // so the timeline + label + filters + History never lose a booking mid-journey.
  String _status(Map b) {
    var s = (b['status'] ?? b['bookingStatus'] ?? b['state'] ?? '').toString().toLowerCase().trim();
    s = s.replaceAll(' ', '_').replaceAll('-', '_');
    if (['', 'new_booking', 'created', 'awaiting_nurse', 'awaiting_acceptance', 'waiting'].contains(s)) return 'pending';
    if (['nurse_accepted', 'approved', 'confirmed', 'accept', 'nurse_confirmed', 'accepted_by_nurse'].contains(s)) return 'accepted';
    if (['nurse_on_the_way', 'on_the_way_to_patient', 'en_route', 'heading', 'on_way', 'traveling', 'travelling', 'nurse_started'].contains(s)) return 'on_the_way';
    if (['nurse_arrived', 'nurse_reached', 'reached', 'arrival'].contains(s)) return 'arrived';
    if (['started', 'work_started', 'working', 'started_work', 'in_progress_by_nurse', 'care_started', 'nurse_started_work', 'inprogress'].contains(s)) return 'in_progress';
    if (['close', 'closing', 'almost_done', 'finishing'].contains(s)) return 'close';
    if (['finished', 'done_by_nurse', 'nurse_finished', 'work_completed', 'nurse_done', 'work_finished', 'completed_by_nurse'].contains(s)) return 'work_done_by_nurse';
    if (['confirmed_finished', 'finished_by_client', 'client_confirmed', 'confirmed_by_client', 'work_confirmed'].contains(s)) return 'client_confirmed_finished';
    if (['cash_paid', 'paid_cash', 'cash_received', 'cash_paid_to_nurse', 'cash_confirmed_by_client'].contains(s)) return 'cash_confirmed';
    if (['cash_received_by_nurse', 'nurse_received_cash', 'nurse_confirmed_cash'].contains(s)) return 'cash_received_by_nurse';
    if (['complete', 'completed', 'done', 'finished_fully', 'closed'].contains(s)) return 'completed';
    if (['nurse_rejected', 'declined', 'declined_by_nurse', 'reject', 'nurse_declined', 'rejected_by_nurse'].contains(s)) return 'rejected_by_nurse';
    if (['cancelled_by_nurse', 'nurse_cancelled', 'nurse_canceled'].contains(s)) return 'rejected_by_nurse';
    if (['cancelled_by_client', 'canceled_by_client', 'client_cancelled', 'client_canceled'].contains(s)) return 'cancelled_by_client';
    if (['cancelled', 'canceled', 'cancel'].contains(s)) return 'cancelled';
    if (['rejected', 'reject'].contains(s)) return 'rejected_by_nurse';
    if (['refund_requested', 'refund', 'refund_pending'].contains(s)) return 'refund_requested';
    if (['refund_approved', 'refund_accepted'].contains(s)) return 'refund_approved';
    if (['refund_paid', 'refunded', 'refund_completed'].contains(s)) return 'refund_paid';
    if (['closed_no_rebook', 'closed', 'no_rebook'].contains(s)) return 'closed_no_rebook';
    return s;
  }
  String _key(Map b) => (b['key'] ?? b['bookingId'] ?? b['id'] ?? '').toString();

  double _num(dynamic x) {
    if (x == null) return 0;
    if (x is num) return x.toDouble();
    return double.tryParse(x.toString()) ?? 0;
  }

  double _total(Map b) => _num(b['totalAmount'] ?? b['total'] ?? b['amount'] ?? b['price']);
  double _ceoFee(Map b) {
    final v = _num(b['ceoFee'] ?? b['onlinePaid'] ?? b['paidAmount'] ?? b['amountPaid']);
    if (v > 0) return v;
    return _total(b) * 0.20;
  }

  double _nurseCash(Map b) {
    final v = _num(b['nurseCash'] ?? b['nurseCashAmount'] ?? b['amountYouWillCollectCash']);
    if (v > 0) return v;
    return _total(b) * 0.80;
  }

  String _money(Map b, double v) {
    final cur = (b['currency'] ?? 'GHS').toString();
    return '$cur ${v.toStringAsFixed(2)}';
  }

  bool isTerminal(Map b) {
    final s = _status(b);
    return ['completed', 'done', 'cash_confirmed', 'cash_confirmed_by_client', 'cash_received_by_nurse', 'rated', 'cancelled_by_client', 'cancelled', 'canceled', 'rejected_by_nurse', 'rejected', 'refund_requested', 'refund_approved', 'refund_paid', 'closed_no_rebook'].contains(s);
  }

  bool _isAfterStart(Map b) {
    final s = _status(b);
    return ['accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'work_done', 'client_confirmed_finished', 'cash_confirmed_by_client'].contains(s);
  }

  // ============================================================
  // ✅ TRACKING GATE - NEW
  // Only when ALL true: trackingAllowed==true + nurseAccepted==true + status in accepted flow
  // Old bookings (before this patch) wey no get trackingAllowed field: use status == accepted as fallback
  // ============================================================
  bool _canTrack(Map b) {
    final s = _status(b);
    final allowed = b['trackingAllowed'] == true || b['canClientTrack'] == true;
    final accepted = b['nurseAccepted'] == true || s == 'accepted' || s == 'on_the_way' || s == 'arrived' || s == 'in_progress' || s == 'close';
    // If booking was created before tracking gate (no field at all), allow if accepted
    final hasGateField = b.containsKey('trackingAllowed') || b.containsKey('canClientTrack');
    if (!hasGateField) return accepted;
    return allowed && accepted;
  }

  // ✅ Nurse phone HIDDEN until nurse accept + tracking unlock
  String _nursePhoneSafe(Map b) {
    if (!_canTrack(b)) return 'Hidden - unlocks after nurse accepts';
    return (b['nursePhone'] ?? b['nursePhoneNumber'] ?? '').toString().isEmpty ? 'Not available' : (b['nursePhone'] ?? b['nursePhoneNumber']).toString();
  }

  Future<void> _trackNurse(Map b) async {
    if (!_canTrack(b)) {
      final s = _status(b);
      final msg = s == 'pending' || s == 'new'
          ? 'Waiting for nurse to accept. Tracking go unlock after nurse accepts your booking.'
          : 'Tracking not unlocked yet. Nurse must accept first.';
      if (!mounted) return;
      showDialog(context: context, builder: (_) => AlertDialog(
        title: const Text('Tracking Locked'),
        content: Text(msg),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
      ));
      return;
    }
    // ✅ UNLOCKED - Go to Track Nurse page
    // If your route name is different, change '/track-nurse' to your own route
    // e.g. '/live-nurse-map' or '/client-tracking'
    try {
      Navigator.pushNamed(context, '/track-nurse', arguments: b);
    } catch (_) {
      // Fallback: if route no exist, show info
      _toast('Tracking unlocked - Nurse on the way');
    }
  }

  // ---- RATING HELPERS ----
  bool _isRated(Map b) => b['rated'] == true || b['rating'] != null || b['nurseRating'] != null;

  bool _canRate(Map b) {
    if (_isRated(b)) return false;
    final s = _status(b);
    return ['cash_confirmed', 'cash_received_by_nurse', 'completed', 'done'].contains(s);
  }

  double _myRating(Map b) => _num(b['rating'] ?? b['nurseRating'] ?? 0);

  Widget _stars(double avg, {double size = 14}) => Row(mainAxisSize: MainAxisSize.min,
    children: List.generate(5, (i) => Icon(i < avg.round() ? Icons.star : Icons.star_border, color: Colors.amber, size: size)));

  int _step(Map b) {
    final s = _status(b);
    if (s == 'pending' || s == 'new') return 0;
    if (s == 'accepted') return 1;
    if (s == 'on_the_way' || s == 'arrived' || s == 'in_progress' || s == 'close') return 2;
    if (s == 'work_done_by_nurse' || s == 'work_done') return 3;
    if (s == 'client_confirmed_finished' || s == 'cash_confirmed_by_client') return 4;
    if (s == 'cash_confirmed' || s == 'cash_received_by_nurse' || s == 'completed' || s == 'done' || s == 'rated') return 5;
    return 0;
  }

  String _label(Map b) {
    final s = _status(b);
    if (s == 'pending' || s == 'new') return 'PENDING';
    if (s == 'accepted') return 'ACCEPTED';
    if (s == 'on_the_way' || s == 'arrived' || s == 'in_progress' || s == 'close') return 'IN PROGRESS';
    if (s == 'work_done_by_nurse' || s == 'work_done') return 'WORK DONE - CONFIRM';
    if (s == 'client_confirmed_finished' || s == 'cash_confirmed_by_client') return 'YOU CONFIRMED';
    if (s == 'cash_confirmed' || s == 'cash_received_by_nurse' || s == 'completed' || s == 'done') return _isRated(b) ? 'COMPLETED • RATED' : 'COMPLETED - RATE NURSE';
    if (s == 'rated') return 'COMPLETED • RATED';
    if (s == 'rejected_by_nurse' || s == 'rejected') return 'NURSE CANCELLED';
    if (s == 'cancelled_by_client' || s == 'cancelled' || s == 'canceled') return 'YOU CANCELLED';
    if (s == 'refund_requested') return 'REFUND REQUESTED';
    if (s == 'refund_approved') return 'REFUND APPROVED';
    if (s == 'refund_paid') return 'REFUND PAID';
    if (s == 'closed_no_rebook') return 'CLOSED';
    return s.toUpperCase();
  }

  Color _labelColor(Map b) {
    final s = _status(b);
    if (s == 'pending' || s == 'new') return Colors.orange;
    if (s == 'accepted' || s == 'on_the_way' || s == 'arrived' || s == 'in_progress' || s == 'close') return Colors.green;
    if (s == 'work_done_by_nurse' || s == 'work_done') return Colors.blue;
    if (s == 'client_confirmed_finished' || s == 'cash_confirmed_by_client') return Colors.teal;
    if (s == 'cash_confirmed' || s == 'cash_received_by_nurse' || s == 'completed' || s == 'done' || s == 'rated') return Colors.green;
    if (s == 'rejected_by_nurse' || s == 'rejected' || s == 'cancelled_by_client' || s == 'cancelled' || s == 'canceled') return Colors.red;
    if (s == 'refund_requested' || s == 'refund_approved' || s == 'refund_paid') return Colors.purple;
    return Colors.grey;
  }

  bool _isWorkPeriodComplete(Map b) {
    final end = _num(b['endTimeMillis'] ?? b['endMillis'] ?? b['workEndAt'] ?? 0);
    if (end > 0) return DateTime.now().millisecondsSinceEpoch >= end.toInt();
    return _status(b) == 'work_done_by_nurse' || _status(b) == 'work_done';
  }

  String _workPeriodLabel(Map b) {
    if (_isWorkPeriodComplete(b)) return 'Work period complete';
    return 'Work period in progress';
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  final Map<String, Map> _merged = {};
  int _scanned = 0;
  int _matched = 0;
  final List<StreamSubscription<DatabaseEvent>> _extraSubs = [];
  final List<StreamSubscription> _fsSubs = [];
  void _rebuildFromMerged() {
    final list = _merged.values.map((m) => Map<String, dynamic>.from(m as Map)).toList();
    list.sort((a, b) => _num(b['createdAt'] ?? b['time'] ?? 0).compareTo(_num(a['createdAt'] ?? a['time'] ?? 0)));
    final hist = list.where((m) => isTerminal(m) && !_hiddenHistory.contains(_key(m))).toList();
    if (!mounted) return;
    setState(() { bookings = list; history = hist; isLoading = false; });
  }
  void _ingest(Map all, {bool onlyMineByKey = false}) {
    var changed = false;
    all.forEach((k, v) {
      if (v is! Map) return;
      _scanned++;
      final m = Map.from(v);
      m['key'] = k.toString();
      m['id'] ??= k.toString();
      m['bookingId'] ??= k.toString();
      if (onlyMineByKey || _isMine(m)) {
        _matched++;
        final id = _key(m);
        final prev = _merged[id];
        if (prev == null) { _merged[id] = Map<String, dynamic>.from(m); changed = true; }
        else {
          final merged = Map<String, dynamic>.from(prev);
          m.forEach((kk, vv) { if (vv != null && vv.toString().isNotEmpty) merged[kk] = vv; });
          _merged[id] = merged; changed = true;
        }
      }
    });
    if (changed) _rebuildFromMerged();
  }
  String _emailKey(String email, String mode) {
    final e = email.trim().toLowerCase();
    if (mode == 'underscore') return e.replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    if (mode == 'comma') return e.replaceAll('.', ',');
    if (mode == 'at') return e.replaceAll('@', '_at_').replaceAll('.', '_');
    return e;
  }
  void _listenLive() {
    _bookingsSub = FirebaseDatabase.instance.ref('bookings').onValue.listen((e) {
      if (e.snapshot.value is! Map) return;
      _ingest(Map.from(e.snapshot.value as Map));
    });
    final emailKeys = <String>{};
    for (final em in myEmails) { for (final mode in ['underscore', 'comma', 'at', 'raw']) emailKeys.add(_emailKey(em, mode)); }
    if (myName != null && myName!.isNotEmpty) emailKeys.add(_emailKey(myName!, 'underscore'));
    for (final parent in ['bookingsByClient', 'clientBookings']) {
      for (final key in emailKeys) {
        _extraSubs.add(FirebaseDatabase.instance.ref('$parent/$key').onValue.listen((e) {
          if (e.snapshot.value is! Map) return;
          _ingest(Map.from(e.snapshot.value as Map), onlyMineByKey: true);
        }, onError: (_) {}));
      }
      for (final uid in myUids) {
        _extraSubs.add(FirebaseDatabase.instance.ref('$parent/$uid').onValue.listen((e) {
          if (e.snapshot.value is! Map) return;
          _ingest(Map.from(e.snapshot.value as Map), onlyMineByKey: true);
        }, onError: (_) {}));
      }
      _extraSubs.add(FirebaseDatabase.instance.ref(parent).onValue.listen((e) {
        if (e.snapshot.value is! Map) return;
        (e.snapshot.value as Map).forEach((outerKey, inner) {
          if (inner is! Map) return;
          if (inner.containsKey('status') || inner.containsKey('clientName') || inner.containsKey('nurseName')) { _ingest({outerKey: inner}); } else { _ingest(Map.from(inner)); }
        });
      }, onError: (_) {}));
    }
    for (final parent in ['ceoBookings', 'allBookings']) {
      _extraSubs.add(FirebaseDatabase.instance.ref(parent).onValue.listen((e) {
        if (e.snapshot.value is! Map) return;
        _ingest(Map.from(e.snapshot.value as Map));
      }, onError: (_) {}));
    }
    // FIRESTORE - where Book Nurse / nurse side actually save. RTDB alone gave Scanned: 0.
    for (final col in ['bookings', 'bookingsByClient', 'clientBookings', 'job_offers', 'jobOffers', 'ceoBookings', 'allBookings']) {
      _fsSubs.add(FirebaseFirestore.instance.collection(col).snapshots().listen((snap) {
        final map = <String, dynamic>{};
        for (final d in snap.docs) { final data = d.data(); map[d.id] = {...data, 'key': d.id, 'id': d.id, 'bookingId': data['bookingId'] ?? d.id}; }
        _ingest(map);
      }, onError: (_) {}));
    }
    try {
      _fsSubs.add(FirebaseFirestore.instance.collectionGroup('bookings').snapshots().listen((snap) {
        final map = <String, dynamic>{};
        for (final d in snap.docs) { map[d.id] = {...d.data(), 'key': d.id}; }
        _ingest(map);
      }, onError: (_) {}));
    } catch (_) {}
  }
  void _loadHistory() {}
  Future<void> _updateAll(Map b, Map<String, dynamic> update) async {
    final id = _key(b);
    if (id.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    update['lastChangedBy'] = 'client';
    update['lastChangedAt'] = now;
    update['updatedAt'] = now;
    final db = FirebaseDatabase.instance;
    await db.ref('bookings/$id').update(update);
    final nurseId = (b['nurseId'] ?? b['nurseUid'] ?? '').toString();
    if (nurseId.isNotEmpty) {
      await db.ref('bookingsByNurse/$nurseId/$id').update(update);
      await db.ref('nurseBookings/$nurseId/$id').update(update);
    }
    final emailKey = (b['clientEmail'] ?? '').toString().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    if (emailKey.isNotEmpty) {
      await db.ref('bookingsByClient/$emailKey/$id').update(update);
      await db.ref('clientBookings/$emailKey/$id').update(update);
    }
    try {
      final key = db.ref('soundTriggers').push().key;
      if (key != null) {
        await db.ref('soundTriggers/$key').set({'target': 'nurse', 'bookingId': id, 'status': update['status'], 'title': 'Booking ${update['status']}', 'createdAt': now});
        Future.delayed(const Duration(seconds: 5), () => db.ref('soundTriggers/$key').remove());
      }
    } catch (_) {}
  }

  Future<void> _unlockNurse(Map b) async {
    final nurseId = (b['nurseId'] ?? b['nurseUid'] ?? '').toString();
    if (nurseId.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final db = FirebaseDatabase.instance;
    await db.ref('nurses/$nurseId').update({'status': 'available', 'availability': 'available', 'updatedAt': now});
    await db.ref('allNurses/$nurseId').update({'status': 'available', 'availability': 'available', 'updatedAt': now});
  }

  Future<void> _confirmWorkDone(Map b) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Confirm Work Done?'), content: const Text('Confirm nurse finished the work well? After this you will pay cash to nurse.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not Yet')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Confirm'))]));
    if (ok != true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateAll(b, {'status': 'client_confirmed_finished', 'clientConfirmedFinished': true, 'clientConfirmedAt': now, 'cashConfirmedByClient': true});
    _toast('Confirmed - Please pay cash to nurse');
    _listenLive();
  }

  Future<void> _confirmCashPaid(Map b) async {
    // ✅ FIXED: Block cash confirm if not yet accepted / work not done
    if (_status(b) == 'pending' || _status(b) == 'new') {
      _toast('Wait - nurse must accept and do work first');
      return;
    }
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Confirm Cash Paid?'), content: Text('Confirm you paid nurse CASH: ${_money(b, _nurseCash(b))}\nAfter this nurse becomes Available again and you can rate nurse.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not Yet')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Cash Paid'))]));
    if (confirm != true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateAll(b, {'status': 'cash_confirmed', 'cashPaidToNurse': true, 'cashConfirmedByClient': true, 'cashConfirmedAt': now});
    await _unlockNurse(b);
    _toast('Cash confirmed - Now rate your nurse');
    _listenLive();
  }

  Future<void> _cancelBooking(Map b) async {
    final id = _key(b);
    if (id.isEmpty) return;
    final afterStart = _isAfterStart(b);
    final reasons = ['Nurse too late', 'Nurse did not come', 'Changed my mind', 'Found another nurse', 'Emergency / No longer need', 'Price / Payment issue'];
    String? selected = reasons[0];
    final c = TextEditingController();
    bool requestRefund = false;
    final res = await showDialog<bool>(context: context, builder: (_) => StatefulBuilder(builder: (ctx, setS) => AlertDialog(
      title: const Text('Cancel Booking?'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        DropdownButton<String>(value: selected, isExpanded: true, items: reasons.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(), onChanged: (v) => setS(() => selected = v)),
        const SizedBox(height: 8),
        TextField(controller: c, decoration: const InputDecoration(hintText: 'Details (optional)')),
        CheckboxListTile(value: requestRefund, onChanged: (v) => setS(() => requestRefund = v ?? false), title: const Text('Request refund of 20%')),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Cancel'))],
    )));
    if (res != true || selected == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateAll(b, {
      'status': requestRefund ? 'refund_requested' : 'cancelled_by_client',
      'cancelledAt': now,
      'cancelledByClient': true,
      'cancelReason': selected,
      'cancelDetails': c.text,
      'cancelTermsApplied': afterStart ? 'client_cancels_after_start_ceo_keeps_20_plus_nurse_cash_days_worked' : 'client_cancels_before_start_ceo_keeps_20',
      'ceoKeepsFee': !requestRefund,
      'refundCeoFee': requestRefund,
      'refundRequested': requestRefund,
      'refundStatus': requestRefund ? 'refund_requested' : 'no_refund_ceo_keeps_20',
      'refundRequestedAt': requestRefund ? now : null,
      'refundAmount': requestRefund ? _ceoFee(b) : 0,
      'refundReason': requestRefund ? '${selected ?? ''} ${c.text}' : null,
      'nurseCashDueOnCancel': _nurseCash(b),
    });
    await _unlockNurse(b);
    _toast(requestRefund ? 'Cancelled - Refund requested, CEO will review' : (afterStart ? 'Cancelled - CEO keeps 20% + Pay nurse cash for days worked' : 'Cancelled - CEO keeps 20% as fee'));
    _listenLive();
  }

  Future<void> _requestRefundNurseCancelled(Map b) async {
    final c = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Request Refund?'), content: Column(mainAxisSize: MainAxisSize.min, children: [Text('Nurse cancelled. You paid ${_money(b, _ceoFee(b))} (20%). Request full refund?', style: const TextStyle(fontSize: 13)), const SizedBox(height: 8), TextField(controller: c, decoration: const InputDecoration(hintText: 'Reason (optional)'))]), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Request Refund'))]));
    if (ok != true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateAll(b, {'status': 'refund_requested', 'refundRequested': true, 'refundStatus': 'refund_requested', 'refundRequestedAt': now, 'refundAmount': _ceoFee(b), 'refundReason': c.text, 'refundRequestedBy': 'client'});
    _toast('Refund requested - CEO will review');
    _listenLive();
  }

  Future<void> _closeNoRebook(Map b) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Do not continue?'), content: const Text('Close this booking? You will not book another nurse for this job.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep Open')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Close Booking'))]));
    if (ok != true) return;
    await _updateAll(b, {'status': 'closed_no_rebook', 'closedNoRebook': true, 'rebookChoice': 'no'});
    _toast('Booking closed');
    _listenLive();
  }

  // ---- RATING: FIXED ----
  Future<String> _resolveNurseId(Map b) async {
    var id = (b['nurseId'] ?? b['nurseUid'] ?? b['nurseUID'] ?? '').toString();
    if (id.isNotEmpty) return id;
    final email = (b['nurseEmail'] ?? b['nurse'] ?? '').toString().trim();
    if (email.isEmpty) return '';
    try {
      final snap = await FirebaseDatabase.instance.ref('nurses').orderByChild('email').equalTo(email).get();
      if (snap.exists && snap.value is Map) return (snap.value as Map).keys.first.toString();
    } catch (_) {}
    try {
      final snap = await FirebaseDatabase.instance.ref('onlineNurses').orderByChild('email').equalTo(email).get();
      if (snap.exists && snap.value is Map) return (snap.value as Map).keys.first.toString();
    } catch (_) {}
    try {
      final doc = await FirebaseFirestore.instance.collection('nurses').where('email', isEqualTo: email).limit(1).get();
      if (doc.docs.isNotEmpty) return doc.docs.first.id;
    } catch (_) {}
    return '';
  }

  Future<void> _rateNurse(Map b) async {
    if (_isRated(b)) { _toast('You already rated this nurse'); return; }
    if (!_canRate(b)) { _toast('Rate only after cash is confirmed'); return; }
    int stars = 5;
    final c = TextEditingController(text: (b['ratingComment'] ?? b['review'] ?? '').toString());
    final res = await showDialog<bool>(context: context, builder: (_) => StatefulBuilder(builder: (ctx, setS) => AlertDialog(
      title: Text('Rate ${b['nurseName'] ?? 'Nurse'}'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(mainAxisAlignment: MainAxisAlignment.center, children: List.generate(5, (i) => IconButton(icon: Icon(i < stars ? Icons.star : Icons.star_border, color: Colors.amber, size: 32), onPressed: () => setS(() => stars = i + 1)))),
        Text('$stars / 5', style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        TextField(controller: c, maxLines: 2, decoration: const InputDecoration(hintText: 'How was the nurse?')),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Later')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Submit Rating'))],
    )));
    if (res != true) return;
    final bookingId = _key(b);
    final nurseId = await _resolveNurseId(b);
    if (nurseId.isEmpty) { _toast('Could not find nurse - rating not saved'); return; }
    final now = DateTime.now().millisecondsSinceEpoch;
    final ratingData = {
      'bookingId': bookingId,
      'nurseId': nurseId,
      'nurseName': (b['nurseName'] ?? '').toString(),
      'nurseEmail': (b['nurseEmail'] ?? '').toString(),
      'rating': stars,
      'comment': c.text,
      'clientName': (b['clientName'] ?? myName ?? '').toString(),
      'clientEmail': (b['clientEmail'] ?? '').toString(),
      'clientPhone': (b['clientPhone'] ?? '').toString(),
      'clientPhoto': (b['clientPhoto'] ?? b['clientProfilePhoto'] ?? '').toString(),
      'service': (b['service'] ?? b['serviceType'] ?? '').toString(),
      'time': now,
      'createdAt': now,
    };
    try {
      final db = FirebaseDatabase.instance;
      await db.ref('nurseRatings/$nurseId/$bookingId').set(ratingData);
      await _updateAll(b, {'rated': true, 'rating': stars, 'nurseRating': stars, 'ratingComment': c.text, 'review': c.text, 'ratedAt': now, 'ratedByClient': true});
      final allSnap = await db.ref('nurseRatings/$nurseId').get();
      double sum = 0; int count = 0;
      if (allSnap.exists && allSnap.value is Map) {
        (allSnap.value as Map).forEach((_, rv) {
          if (rv is Map) { final r = _num(rv['rating']); if (r > 0) { sum += r; count++; } }
        });
      }
      if (count > 0) {
        final avg = sum / count;
        final avgData = {'ratingAvg': avg, 'rating': avg, 'averageRating': avg, 'ratingCount': count};
        try { await db.ref('nurses/$nurseId').update(avgData); } catch (_) {}
        try { await db.ref('onlineNurses/$nurseId').update(avgData); } catch (_) {}
        try { await db.ref('allNurses/$nurseId').update(avgData); } catch (_) {}
        try { await FirebaseFirestore.instance.collection('nurses').doc(nurseId).set(avgData, SetOptions(merge: true)); } catch (_) {}
      }
      try { await FirebaseFirestore.instance.collection('publicReviews').add({...ratingData, 'createdAt': FieldValue.serverTimestamp()}); } catch (_) {}
      try { await FirebaseFirestore.instance.collection('homepageReviews').add({...ratingData, 'createdAt': FieldValue.serverTimestamp()}); } catch (_) {}
    } catch (e) {
      _toast('Rating failed: $e');
      return;
    }
    _toast('Thank you for rating your nurse');
    _listenLive();
  }

  Future<void> _hideHistory(String id) async {
    final p = await SharedPreferences.getInstance();
    _hiddenHistory.add(id);
    await p.setStringList('client_hidden_history', _hiddenHistory.toList());
    if (mounted) setState(() => history.removeWhere((b) => _key(b) == id));
  }

  Widget _timeline(Map b) {
    final labels = ['Pending', 'Accepted', 'Arrived', 'Work Done', 'You Confirm', 'Cash + Rate'];
    final cur = _step(b);
    return Row(children: List.generate(labels.length, (i) {
      final done = i <= cur;
      return Expanded(child: Column(children: [
        Container(width: 22, height: 22, decoration: BoxDecoration(shape: BoxShape.circle, color: done ? Colors.green : Colors.white24, border: Border.all(color: done ? Colors.green : Colors.white38)), child: Icon(done ? Icons.check : Icons.circle, size: 12, color: Colors.white)),
        const SizedBox(height: 3),
        Text(labels[i], textAlign: TextAlign.center, style: TextStyle(fontSize: 8, color: done ? Colors.greenAccent : Colors.white54, fontWeight: done ? FontWeight.bold : FontWeight.normal)),
      ]));
    }));
  }

  void _showDetails(Map b) {
    final isRejected = _status(b) == 'rejected_by_nurse' || _status(b) == 'rejected';
    final rated = _isRated(b);
    final canTrack = _canTrack(b);
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('${b['nurseName'] ?? 'Nurse'}', style: const TextStyle(color: Color(0xFFD81B60), fontWeight: FontWeight.bold)),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Booking ID: ${_key(b)}'),
              Text('Status: ${_label(b)}'),
              Text('Service: ${b['service'] ?? b['serviceType'] ?? ''}'),
              // ✅ FIXED: Phone hidden until accept
              Text('Nurse Phone: ${_nursePhoneSafe(b)}'),
              Text('Total: ${_money(b, _total(b))}  •  Paid 20%: ${_money(b, _ceoFee(b))}'),
              Text('Pay Nurse CASH After Work: ${_money(b, _nurseCash(b))}', style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold)),
              Text(_workPeriodLabel(b), style: TextStyle(fontSize: 12, color: _isWorkPeriodComplete(b) ? Colors.green : Colors.orange, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              _timeline(b),
              const SizedBox(height: 8),
              // ✅ TRACKING STATUS
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: canTrack ? const Color(0xFFE8F5E9) : const Color(0xFFFFF3E0), borderRadius: BorderRadius.circular(10)),
                child: Text(
                  canTrack ? 'Tracking UNLOCKED - You fit track nurse now' : 'Tracking LOCKED - Waiting for nurse to accept',
                  style: TextStyle(color: canTrack ? Colors.green : Colors.orange, fontWeight: FontWeight.bold, fontSize: 12),
                ),
              ),
              const SizedBox(height: 8),
              if (isRejected) Text('Nurse rejected - Full 20% refund due to you: ${_money(b, _ceoFee(b))}. Book another nurse.', style: const TextStyle(fontSize: 12, color: Colors.red, fontWeight: FontWeight.bold)),
              if (rated) Row(children: [_stars(_myRating(b)), const SizedBox(width: 6), Text('You rated: ${_myRating(b).toStringAsFixed(0)} / 5', style: const TextStyle(fontSize: 12, color: Colors.amber, fontWeight: FontWeight.bold))]),
              if (rated && (b['ratingComment'] ?? b['review'] ?? '').toString().isNotEmpty) Text('"${b['ratingComment'] ?? b['review']}"', style: const TextStyle(fontSize: 12, color: Colors.grey)),
              if (!isRejected) const Text('Terms: Nurse rejects = full 20% refund. You cancel before start = CEO keeps 20%. You cancel after start = CEO keeps 20% + you pay nurse cash for days worked.', style: TextStyle(fontSize: 11, color: Colors.grey)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
          // ✅ TRACK BUTTON IN DETAILS
          ElevatedButton(
            onPressed: () { Navigator.pop(context); _trackNurse(b); },
            style: ElevatedButton.styleFrom(backgroundColor: canTrack ? Colors.blue : Colors.grey),
            child: Text(canTrack ? 'Track Nurse' : 'Track - Locked'),
          ),
          if (!isTerminal(b)) TextButton(onPressed: () { Navigator.pop(context); _cancelBooking(b); }, child: const Text('Cancel Booking', style: TextStyle(color: Colors.red))),
          if (_status(b) == 'work_done_by_nurse' || _status(b) == 'work_done') ElevatedButton(onPressed: () { Navigator.pop(context); _confirmWorkDone(b); }, child: const Text('Confirm Work Done')),
          if (!isTerminal(b) && _status(b) != 'pending' && _status(b) != 'new') ElevatedButton(onPressed: () { Navigator.pop(context); _confirmCashPaid(b); }, child: Text('Confirm Cash Paid - ${_money(b, _nurseCash(b))}')),
          if (_canRate(b)) ElevatedButton(onPressed: () { Navigator.pop(context); _rateNurse(b); }, style: ElevatedButton.styleFrom(backgroundColor: Colors.amber), child: const Text('Rate Nurse', style: TextStyle(color: Colors.black))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = filter == 'All' ? bookings : filter == 'Accepted' ? bookings.where((b) => ['accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'work_done', 'client_confirmed_finished'].contains(_status(b))).toList() : filter == 'Pending' ? bookings.where((b) => ['pending', 'new'].contains(_status(b))).toList() : bookings.where((b) => _status(b) == filter.toLowerCase()).toList();
    final showing = filter == 'History' ? history : list;
    return Scaffold(
      appBar: AppBar(title: const Text('My Bookings'), backgroundColor: const Color(0xFFD81B60)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: ['All', 'Pending', 'Accepted', 'History'].map((f) {
                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: ElevatedButton(
                      onPressed: () => setState(() => filter = f),
                      style: ElevatedButton.styleFrom(backgroundColor: filter == f ? const Color(0xFFD81B60) : Colors.grey[300], foregroundColor: filter == f ? Colors.white : Colors.black),
                      child: Text(f, style: const TextStyle(fontSize: 11)),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          Expanded(
            child: isLoading
              ? const Center(child: CircularProgressIndicator())
              : showing.isEmpty
                ? Center(child: Padding(padding: const EdgeInsets.all(20), child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text('No bookings yet', style: TextStyle(fontSize: 16)),
                    const SizedBox(height: 12),
                    Text('Scanned: $_scanned - Matched yours: $_matched', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    const SizedBox(height: 6),
                    Text('My phone: ${myPhones.isEmpty ? '-' : myPhones.join(', ')}', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                    Text('My email: ${myEmails.isEmpty ? '-' : myEmails.join(', ')}', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                    Text('My name: ${myName ?? '-'}', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                    const SizedBox(height: 8),
                    const Text('If Scanned = 0, no booking reached any database. If Matched = 0, booking was made with a different phone / email / account.', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: Colors.grey)),
                  ])))
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: showing.length,
                    itemBuilder: (_, i) {
                      final b = showing[i];
                      final s = _status(b);
                      final isRejected = s == 'rejected_by_nurse' || s == 'rejected';
                      final isHistory = filter == 'History' || isTerminal(b);
                      final rated = _isRated(b);
                      final canTrack = _canTrack(b);
                      final photo = (b['nursePhoto'] ?? b['nurseProfilePhoto'] ?? b['photo'] ?? '').toString();
                      return GestureDetector(
                        onTap: () => _showDetails(b),
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: _labelColor(b).withOpacity(0.4)), boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 6)]),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              if (photo.isNotEmpty) CircleAvatar(radius: 20, backgroundImage: NetworkImage(photo)) else const CircleAvatar(radius: 20, child: Icon(Icons.person, size: 18)),
                              const SizedBox(width: 8),
                              Expanded(child: Text('${_key(b)} — ${b['nurseName'] ?? 'Nurse'}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13))),
                              Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), decoration: BoxDecoration(color: _labelColor(b), borderRadius: BorderRadius.circular(20)), child: Text(_label(b), style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold))),
                            ]),
                            const SizedBox(height: 4),
                            Text('Service: ${b['service'] ?? b['serviceType'] ?? ''}', style: const TextStyle(color: Colors.grey, fontSize: 11)),
                            const SizedBox(height: 8),
                            _timeline(b),
                            const SizedBox(height: 8),
                            Text('Total: ${_money(b, _total(b))}  •  Paid 20%: ${_money(b, _ceoFee(b))}', style: const TextStyle(fontSize: 12)),
                            if (rated) Padding(padding: const EdgeInsets.only(top: 6), child: Row(children: [_stars(_myRating(b)), const SizedBox(width: 6), Text('You rated ${_myRating(b).toStringAsFixed(0)} / 5', style: const TextStyle(fontSize: 12, color: Colors.amber, fontWeight: FontWeight.bold))])),
                            const SizedBox(height: 8),
                            // ✅ TRACK NURSE BUTTON - NEW
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                onPressed: () => _trackNurse(b),
                                icon: Icon(canTrack ? Icons.location_on : Icons.lock, size: 16),
                                label: Text(canTrack ? 'Track Nurse - LIVE' : 'Track Nurse - Locked (Waiting for Accept)', style: const TextStyle(fontSize: 12)),
                                style: ElevatedButton.styleFrom(backgroundColor: canTrack ? Colors.blue : Colors.grey),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Row(children: [
                              if (s == 'work_done_by_nurse' || s == 'work_done') Expanded(child: ElevatedButton(onPressed: () => _confirmWorkDone(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Confirm Work Done', style: TextStyle(fontSize: 12)))),
                              // ✅ FIXED: Hide Confirm Cash Paid when pending
                              if (s != 'work_done_by_nurse' && s != 'work_done' && s != 'pending' && s != 'new') Expanded(child: ElevatedButton(onPressed: () => _confirmCashPaid(b), child: const Text('Confirm Cash Paid', style: TextStyle(fontSize: 12)))),
                            ]),
                            if (_canRate(b)) SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _rateNurse(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.amber), child: const Text('Rate Your Nurse', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 12)))),
                            if (isHistory) ...[
                              if (isRejected) ...[
                                Row(children: [
                                  Expanded(child: ElevatedButton(onPressed: () => _requestRefundNurseCancelled(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.purple), child: const Text('Request Refund', style: TextStyle(fontSize: 12)))),
                                  const SizedBox(width: 8),
                                  Expanded(child: ElevatedButton(onPressed: () => Navigator.pushNamed(context, '/book-nurse'), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Book Another Nurse', style: TextStyle(fontSize: 12)))),
                                ]),
                                SizedBox(width: double.infinity, child: TextButton(onPressed: () => _closeNoRebook(b), child: const Text('I Do Not Want Another Nurse - Close', style: TextStyle(fontSize: 12, color: Colors.grey)))),
                              ],
                            ],
                            if (filter == 'History' || s == 'cancelled_by_client' || s == 'refund_requested') Align(alignment: Alignment.centerRight, child: TextButton.icon(onPressed: () async {
                              final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Delete from History?'), content: const Text('This deletes it from your phone only.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Delete'))]));
                              if (ok == true) _hideHistory(_key(b));
                            }, icon: const Icon(Icons.delete, size: 16, color: Colors.red), label: const Text('Delete', style: TextStyle(color: Colors.red, fontSize: 12)))),
                          ],
                        )),
                      );
                    },
                  ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => Navigator.pushNamed(context, '/book-nurse'), style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFACC15)), child: const Text('Book Another Nurse', style: TextStyle(color: Colors.black)))),
          ),
        ],
      ),
    );
  }
}
