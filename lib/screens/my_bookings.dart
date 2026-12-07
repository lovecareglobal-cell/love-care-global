import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// My Bookings - CLIENT - MIRRORED + TIMER + 3-WAY CANCEL
/// Timer: Start Work -> expectedEndAt = start + days*24h
/// While timer runs: WorkDone/Cash/Rating LOCKED, Nurse BUSY
/// Cancel during timer: Client Request -> Nurse Agree -> CEO Approve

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
  String myPhoto = '';
  StreamSubscription<DatabaseEvent>? _bookingsSub;
  final List<StreamSubscription<DatabaseEvent>> _extraSubs = [];
  final List<StreamSubscription> _fsSubs = [];
  final Map<String, Map> _merged = {};
  int _scanned = 0;
  int _matched = 0;

  @override
  void initState() {
    super.initState();
    _collectIdentities().then((_) => _listenLive());
    Future.delayed(
      const Duration(seconds: 8),
      () {
        if (mounted && isLoading) {
          setState(() => isLoading = false);
        }
      },
    );
  }

  @override
  void dispose() {
    _bookingsSub?.cancel();
    for (final s in _extraSubs) {
      s.cancel();
    }
    for (final s in _fsSubs) {
      s.cancel();
    }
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
    myName = prefs.getString('clientName') ??
        prefs.getString('userName') ??
        prefs.getString('fullName') ??
        prefs.getString('name') ??
        user?.displayName;
    myPhoto = prefs.getString('clientPhoto') ??
        prefs.getString('clientProfilePhoto') ??
        prefs.getString('userPhoto') ??
        prefs.getString('photo') ??
        prefs.getString('profilePhoto') ??
        user?.photoURL ??
        '';
    if (user != null) {
      myUids.add(user.uid);
      if (user.email != null) myEmails.add(normEmail(user.email));
      if (user.phoneNumber != null) myPhones.add(normPhone(user.phoneNumber));
      try {
        final snap =
            await FirebaseDatabase.instance.ref('clients/${user.uid}').get();
        if (snap.exists && snap.value is Map) {
          final m = Map.from(snap.value as Map);
          final p = (m['photo'] ??
                  m['profilePhoto'] ??
                  m['photoUrl'] ??
                  m['photoURL'] ??
                  '')
              .toString();
          if (p.isNotEmpty) myPhoto = p;
        }
      } catch (_) {}
    }
    for (final k in prefs.getKeys()) {
      final kl = k.toLowerCase();
      if (kl.contains('nurse')) continue;
      final v = prefs.getString(k) ?? '';
      if (v.isEmpty) continue;
      if (kl.contains('phone')) {
        final n = normPhone(v);
        if (n.isNotEmpty) myPhones.add(n);
      }
      if (kl.contains('email')) {
        final e = normEmail(v);
        if (e.isNotEmpty && e.contains('@')) myEmails.add(e);
      }
      if (kl.contains('uid') || k == 'id' || kl.contains('clientid')) {
        myUids.add(v);
      }
    }
    _hiddenHistory.addAll(prefs.getStringList('client_hidden_history') ?? []);
    if (mounted) setState(() {});
  }

  bool _isMine(Map b) {
    final phone = normPhone((b['clientPhone'] ?? b['phone'] ?? '').toString());
    final email = normEmail((b['clientEmail'] ?? b['email'] ?? '').toString());
    final uid = (b['clientId'] ?? b['clientUid'] ?? b['userId'] ?? '').toString();
    final name =
        (b['clientName'] ?? b['client'] ?? '').toString().toLowerCase().trim();
    if (phone.isNotEmpty && myPhones.contains(phone)) return true;
    if (email.isNotEmpty && myEmails.contains(email)) return true;
    if (uid.isNotEmpty && myUids.contains(uid)) return true;
    if (myName != null && name.isNotEmpty && name == myName!.toLowerCase().trim()) {
      return true;
    }
    return myPhones.isEmpty && myEmails.isEmpty && myUids.isEmpty;
  }

  String _status(Map b) {
    var s = (b['status'] ?? b['bookingStatus'] ?? '')
        .toString()
        .toLowerCase()
        .trim()
        .replaceAll(' ', '_')
        .replaceAll('-', '_');
    if (['', 'new_booking', 'created', 'awaiting_nurse', 'waiting'].contains(s)) {
      return 'pending';
    }
    if (['nurse_accepted', 'approved', 'confirmed', 'accept'].contains(s)) {
      return 'accepted';
    }
    if (['nurse_on_the_way', 'on_the_way', 'en_route', 'on_way'].contains(s)) {
      return 'on_the_way';
    }
    if (['nurse_arrived', 'reached'].contains(s)) return 'arrived';
    if (['started', 'work_started', 'working', 'in_progress'].contains(s)) {
      return 'in_progress';
    }
    if (['close', 'closing'].contains(s)) return 'close';
    if (['finished', 'work_completed', 'work_done'].contains(s)) {
      return 'work_done_by_nurse';
    }
    if (['client_confirmed_finished'].contains(s)) {
      return 'client_confirmed_finished';
    }
    if (['cash_paid', 'cash_confirmed'].contains(s)) return 'cash_confirmed';
    if (['cash_received_by_nurse', 'nurse_received_cash'].contains(s)) {
      return 'cash_received_by_nurse';
    }
    if (['complete', 'completed', 'done'].contains(s)) return 'completed';
    if (['nurse_rejected', 'declined', 'rejected_by_nurse'].contains(s)) {
      return 'rejected_by_nurse';
    }
    if (['cancelled_by_client', 'client_cancelled'].contains(s)) {
      return 'cancelled_by_client';
    }
    if (['cancelled', 'canceled'].contains(s)) return 'cancelled';
    if (['cancel_requested_by_client', 'cancel_requested_by_nurse', 'cancel_requested']
        .contains(s)) {
      return 'cancel_requested';
    }
    if (['cancel_pending_ceo', 'cancel_waiting_ceo'].contains(s)) {
      return 'cancel_pending_ceo';
    }
    if (['refund_requested'].contains(s)) return 'refund_requested';
    if (['refund_approved'].contains(s)) return 'refund_approved';
    if (['refund_paid', 'refunded'].contains(s)) return 'refund_paid';
    if (['closed_no_rebook'].contains(s)) return 'closed_no_rebook';
    return s;
  }

  String _key(Map b) => (b['key'] ?? b['bookingId'] ?? b['id'] ?? '').toString();

  double _num(dynamic x) {
    if (x == null) return 0;
    if (x is num) return x.toDouble();
    return double.tryParse(x.toString()) ?? 0;
  }

  double _total(Map b) =>
      _num(b['totalAmount'] ?? b['total'] ?? b['amount'] ?? b['price']);

  double _ceoFee(Map b) {
    final v = _num(b['ceoFee'] ?? b['amountPaid']);
    if (v > 0) return v;
    return _total(b) * 0.20;
  }

  double _nurseCash(Map b) {
    final v = _num(b['nurseCash'] ?? b['nurseCashAmount']);
    if (v > 0) return v;
    return _total(b) * 0.80;
  }

  String _money(Map b, double v) =>
      '${(b['currency'] ?? 'GHS')} ${v.toStringAsFixed(2)}';

  int _days(Map b) {
    final d = _num(b['days'] ?? b['durationDays'] ?? 1);
    return d <= 0 ? 1 : d.toInt();
  }

  int _startAt(Map b) {
    final v = b['startWorkAt'] ?? b['workStartedAt'] ?? 0;
    if (v is int) return v;
    return int.tryParse(v.toString()) ?? 0;
  }

  int _endAt(Map b) {
    final v = b['expectedEndAt'] ?? 0;
    if (v is int && v > 0) return v;
    final s = _startAt(b);
    if (s > 0) return s + (_days(b) * 24 * 60 * 60 * 1000);
    return 0;
  }

  bool _timerStarted(Map b) => _startAt(b) > 0;

  bool _timerDone(Map b) {
    final e = _endAt(b);
    if (e <= 0) return false;
    return DateTime.now().millisecondsSinceEpoch >= e;
  }

  String _remainingText(Map b) {
    final e = _endAt(b);
    if (e <= 0) return '';
    final diff = e - DateTime.now().millisecondsSinceEpoch;
    if (diff <= 0) return 'Time reached - Work Done now open';
    final days = diff ~/ (24 * 60 * 60 * 1000);
    final hours = (diff % (24 * 60 * 60 * 1000)) ~/ (60 * 60 * 1000);
    final mins = (diff % (60 * 60 * 1000)) ~/ (60 * 1000);
    if (days > 0) return '$days d $hours h $mins m remaining';
    return '$hours h $mins m remaining';
  }

  bool isTerminal(Map b) => [
        'completed',
        'cash_confirmed',
        'cash_received_by_nurse',
        'cancelled_by_client',
        'cancelled',
        'rejected_by_nurse',
        'refund_requested',
        'refund_approved',
        'refund_paid',
        'closed_no_rebook',
      ].contains(_status(b));

  bool _isAfterStart(Map b) => [
        'accepted',
        'on_the_way',
        'arrived',
        'in_progress',
        'close',
        'work_done_by_nurse',
        'client_confirmed_finished',
      ].contains(_status(b));

  bool _canTrack(Map b) {
    final s = _status(b);
    final allowed = b['trackingAllowed'] == true || b['canClientTrack'] == true;
    final accepted = b['nurseAccepted'] == true ||
        ['accepted', 'on_the_way', 'arrived', 'in_progress', 'close']
            .contains(s);
    if (!b.containsKey('trackingAllowed') && !b.containsKey('canClientTrack')) {
      return accepted;
    }
    return allowed && accepted;
  }

  String _nursePhoneSafe(Map b) {
    if (!_canTrack(b)) return 'Hidden - unlocks after nurse accepts';
    return (b['nursePhone'] ?? '').toString().isEmpty
        ? 'Not available'
        : b['nursePhone'].toString();
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(m)),
    );
  }

  void _rebuildFromMerged() {
    final list =
        _merged.values.map((m) => Map<String, dynamic>.from(m as Map)).toList();
    list.sort(
      (a, b) => _num(b['createdAt'] ?? b['time'] ?? 0)
          .compareTo(_num(a['createdAt'] ?? a['time'] ?? 0)),
    );
    final hist = list
        .where((m) => isTerminal(m) && !_hiddenHistory.contains(_key(m)))
        .toList();
    if (!mounted) return;
    setState(() {
      bookings = list;
      history = hist;
      isLoading = false;
    });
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
        if (prev == null) {
          _merged[id] = Map<String, dynamic>.from(m);
          changed = true;
        } else {
          final merged = Map<String, dynamic>.from(prev);
          m.forEach((kk, vv) {
            if (vv != null && vv.toString().isNotEmpty) merged[kk] = vv;
          });
          _merged[id] = merged;
          changed = true;
        }
      }
    });
    if (changed) {
      _rebuildFromMerged();
    } else if (mounted) {
      setState(() => isLoading = false);
    }
  }

  String _emailKey(String email, String mode) {
    final e = email.trim().toLowerCase();
    if (mode == 'underscore') {
      return e.replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    }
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
    for (final em in myEmails) {
      for (final mode in ['underscore', 'comma', 'at', 'raw']) {
        emailKeys.add(_emailKey(em, mode));
      }
    }

    for (final parent in ['bookingsByClient', 'clientBookings']) {
      for (final key in emailKeys) {
        _extraSubs.add(
          FirebaseDatabase.instance.ref('$parent/$key').onValue.listen(
            (e) {
              if (e.snapshot.value is! Map) return;
              _ingest(Map.from(e.snapshot.value as Map), onlyMineByKey: true);
            },
            onError: (_) {},
          ),
        );
      }
      for (final uid in myUids) {
        _extraSubs.add(
          FirebaseDatabase.instance.ref('$parent/$uid').onValue.listen(
            (e) {
              if (e.snapshot.value is! Map) return;
              _ingest(Map.from(e.snapshot.value as Map), onlyMineByKey: true);
            },
            onError: (_) {},
          ),
        );
      }
      _extraSubs.add(
        FirebaseDatabase.instance.ref(parent).onValue.listen(
          (e) {
            if (e.snapshot.value is! Map) return;
            (e.snapshot.value as Map).forEach((outerKey, inner) {
              if (inner is! Map) return;
              if (inner.containsKey('status')) {
                _ingest({outerKey: inner});
              } else {
                _ingest(Map.from(inner));
              }
            });
          },
          onError: (_) {},
        ),
      );
    }

    for (final parent in ['ceoBookings', 'allBookings']) {
      _extraSubs.add(
        FirebaseDatabase.instance.ref(parent).onValue.listen(
          (e) {
            if (e.snapshot.value is! Map) return;
            _ingest(Map.from(e.snapshot.value as Map));
          },
          onError: (_) {},
        ),
      );
    }

    for (final col in [
      'bookings',
      'bookingsByClient',
      'clientBookings',
      'job_offers',
      'ceoBookings'
    ]) {
      _fsSubs.add(
        FirebaseFirestore.instance.collection(col).snapshots().listen(
          (snap) {
            final map = <String, dynamic>{};
            for (final d in snap.docs) {
              final data = d.data();
              map[d.id] = {
                ...data,
                'key': d.id,
                'id': d.id,
                'bookingId': data['bookingId'] ?? d.id,
              };
            }
            _ingest(map);
          },
          onError: (_) {},
        ),
      );
    }
  }

  Future<void> _updateAll(Map b, Map<String, dynamic> update) async {
    final id = _key(b);
    if (id.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    update['lastChangedBy'] = 'client';
    update['lastChangedAt'] = now;
    update['updatedAt'] = now;
    final db = FirebaseDatabase.instance;
    await db.ref('bookings/$id').update(update);
    final nurseId = (b['nurseId'] ?? '').toString();
    if (nurseId.isNotEmpty) {
      await db.ref('bookingsByNurse/$nurseId/$id').update(update);
      await db.ref('nurseBookings/$nurseId/$id').update(update);
    }
    final emailKey = (b['clientEmail'] ?? '')
        .toString()
        .toLowerCase()
        .replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    if (emailKey.isNotEmpty) {
      await db.ref('bookingsByClient/$emailKey/$id').update(update);
      await db.ref('clientBookings/$emailKey/$id').update(update);
    }
    final uid = (b['clientId'] ?? '').toString();
    if (uid.isNotEmpty) {
      await db.ref('bookingsByClient/$uid/$id').update(update);
      await db.ref('clientBookings/$uid/$id').update(update);
    }
    await db.ref('ceoBookings/$id').update(update);
    await db.ref('allBookings/$id').update(update);
    try {
      await FirebaseFirestore.instance
          .collection('bookings')
          .doc(id)
          .set(update, SetOptions(merge: true));
    } catch (_) {}
  }

  Future<void> _unlockNurse(Map b) async {
    final nurseId = (b['nurseId'] ?? '').toString();
    if (nurseId.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await FirebaseDatabase.instance.ref('nurses/$nurseId').update({
      'status': 'available',
      'availability': 'available',
      'isBusy': false,
      'updatedAt': now,
    });
    await FirebaseDatabase.instance
        .ref('onlineNurses/$nurseId')
        .update({'status': 'available', 'isBusy': false});
  }

  Future<void> _trackNurse(Map b) async {
    if (!_canTrack(b)) {
      showDialog(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Tracking Locked'),
          content: const Text(
            'Waiting for nurse to accept. Tracking go unlock after nurse accepts.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }
    try {
      Navigator.pushNamed(context, '/track-nurse', arguments: b);
    } catch (_) {
      _toast('Tracking unlocked');
    }
  }

  bool _isRated(Map b) => b['rated'] == true || b['rating'] != null;

  bool _canRate(Map b) =>
      !_isRated(b) &&
      ['cash_confirmed', 'cash_received_by_nurse', 'completed']
          .contains(_status(b)) &&
      _timerDone(b);

  double _myRating(Map b) => _num(b['rating'] ?? 0);

  Widget _stars(double avg, {double size = 14}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(
        5,
        (i) => Icon(
          i < avg.round() ? Icons.star : Icons.star_border,
          color: Colors.amber,
          size: size,
        ),
      ),
    );
  }

  String _label(Map b) {
    final s = _status(b);
    if (s == 'pending') return 'PENDING';
    if (s == 'accepted') return 'ACCEPTED';
    if (['on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) {
      return 'IN PROGRESS';
    }
    if (s == 'work_done_by_nurse') return 'WORK DONE - CONFIRM';
    if (s == 'client_confirmed_finished') return 'YOU CONFIRMED';
    if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s)) {
      return _isRated(b) ? 'COMPLETED - RATED' : 'COMPLETED - RATE NURSE';
    }
    if (s == 'rejected_by_nurse') return 'NURSE CANCELLED';
    if (['cancelled_by_client', 'cancelled'].contains(s)) return 'YOU CANCELLED';
    if (s == 'cancel_requested') return 'CANCEL REQUESTED';
    if (s == 'cancel_pending_ceo') return 'WAITING CEO';
    if (s == 'refund_requested') return 'REFUND REQUESTED';
    if (s == 'refund_approved') return 'REFUND APPROVED';
    if (s == 'refund_paid') return 'REFUND PAID';
    return s.toUpperCase();
  }

  Color _labelColor(Map b) {
    final s = _status(b);
    if (s == 'pending') return Colors.orange;
    if (['accepted', 'on_the_way', 'arrived', 'in_progress', 'close']
        .contains(s)) {
      return Colors.green;
    }
    if (s == 'work_done_by_nurse') return Colors.blue;
    if (['cash_confirmed', 'completed'].contains(s)) return Colors.green;
    if (['rejected_by_nurse', 'cancelled', 'cancelled_by_client']
        .contains(s)) {
      return Colors.red;
    }
    if (s == 'cancel_requested' || s == 'cancel_pending_ceo') {
      return Colors.purple;
    }
    if (s.startsWith('refund')) return Colors.purple;
    return Colors.grey;
  }

  int _step(Map b) {
    final s = _status(b);
    if (s == 'pending') return 0;
    if (s == 'accepted') return 1;
    if (['on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) return 2;
    if (s == 'work_done_by_nurse') return 3;
    if (s == 'client_confirmed_finished') return 4;
    if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s)) {
      return 5;
    }
    return 0;
  }

  Widget _timeline(Map b) {
    final labels = [
      'Pending',
      'Accepted',
      'Arrived',
      'Work Done',
      'You Confirm',
      'Cash + Rate',
    ];
    final cur = _step(b);
    return Row(
      children: List.generate(labels.length, (i) {
        final done = i <= cur;
        return Expanded(
          child: Column(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: done ? Colors.green : Colors.white24,
                  border: Border.all(
                    color: done ? Colors.green : Colors.white38,
                  ),
                ),
                child: Icon(
                  done ? Icons.check : Icons.circle,
                  size: 12,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                labels[i],
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 8,
                  color: done ? Colors.greenAccent : Colors.white54,
                  fontWeight: done ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ],
          ),
        );
      }),
    );
  }

  Future<void> _confirmWorkDone(Map b) async {
    if (_timerStarted(b) && !_timerDone(b)) {
      _toast('Timer never finish yet - ${_remainingText(b)}');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Confirm Work Done?'),
        content: const Text('Confirm nurse finished work well?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Not Yet'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Yes, Confirm'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _updateAll(b, {
      'status': 'client_confirmed_finished',
      'clientConfirmedFinished': true,
    });
    _toast('Confirmed - Please pay cash to nurse');
    _listenLive();
  }

  Future<void> _confirmCashPaid(Map b) async {
    if (_status(b) == 'pending') {
      _toast('Wait - nurse must accept and do work first');
      return;
    }
    if (_timerStarted(b) && !_timerDone(b)) {
      _toast('Timer never finish yet - ${_remainingText(b)}');
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Confirm Cash Paid?'),
        content: Text(
          'Confirm you paid nurse CASH: ${_money(b, _nurseCash(b))}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Not Yet'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Yes, Cash Paid'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await _updateAll(b, {
      'status': 'cash_confirmed',
      'cashPaidToNurse': true,
      'cashConfirmedByClient': true,
    });
    _toast('Cash confirmed - Nurse go confirm e receive am');
    _listenLive();
  }

  Future<void> _requestCancel(Map b) async {
    final s = _status(b);
    if (!_timerStarted(b) && s == 'pending') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Cancel Booking?'),
          content: const Text('Cancel before start: CEO keeps 20%'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('No'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              child: const Text('Yes, Cancel'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      await _updateAll(b, {
        'status': 'cancelled_by_client',
        'cancelledByClient': true,
        'ceoKeepsFee': true,
      });
      await _unlockNurse(b);
      _toast('Cancelled - CEO keeps 20%');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Request Cancel?'),
        content: Text(
          'Timer dey run - ${_remainingText(b)}. Cancel need Nurse agree + CEO approve. CEO keeps 20% + pay nurse for days worked.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('No'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Yes, Request Cancel'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _updateAll(b, {
      'status': 'cancel_requested',
      'cancelRequestedBy': 'client',
      'cancelRequestedAt': DateTime.now().millisecondsSinceEpoch,
      'cancelReason': 'client_request',
    });
    _toast('Cancel requested - Waiting Nurse agree + CEO approve');
  }

  Future<void> _agreeNurseCancel(Map b) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Agree to Cancel?'),
        content: const Text(
          'Nurse want cancel. You agree? Go to CEO for final approve.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('No'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Yes, Agree'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _updateAll(b, {
      'status': 'cancel_pending_ceo',
      'clientAgreedCancel': true,
      'cancelAgreedAt': DateTime.now().millisecondsSinceEpoch,
    });
    _toast('You agree - Waiting CEO approve');
  }

  Future<void> _rejectCancelRequest(Map b) async {
    await _updateAll(b, {
      'status': 'in_progress',
      'cancelRequestedBy': '',
      'cancelRejectedBy': 'client',
    });
    _toast('You reject cancel - Work continue, timer still dey run');
  }

  Future<String> _resolveNurseId(Map b) async =>
      (b['nurseId'] ?? '').toString();

  Future<void> _rateNurse(Map b) async {
    if (_isRated(b)) {
      _toast('You already rated');
      return;
    }
    if (!_canRate(b)) {
      _toast('Rate only after cash + timer finish');
      return;
    }
    int stars = 5;
    final c = TextEditingController();
    final res = await showDialog<bool>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('Rate ${b['nurseName'] ?? 'Nurse'}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(
                  5,
                  (i) => IconButton(
                    icon: Icon(
                      i < stars ? Icons.star : Icons.star_border,
                      color: Colors.amber,
                      size: 32,
                    ),
                    onPressed: () => setS(() => stars = i + 1),
                  ),
                ),
              ),
              TextField(
                controller: c,
                maxLines: 2,
                decoration: const InputDecoration(
                  hintText: 'How was nurse?',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Later'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Submit'),
            ),
          ],
        ),
      ),
    );
    if (res != true) return;
    final bookingId = _key(b);
    final nurseId = await _resolveNurseId(b);
    if (nurseId.isEmpty) {
      _toast('Could not find nurse');
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final ratingData = {
      'bookingId': bookingId,
      'nurseId': nurseId,
      'nurseName': (b['nurseName'] ?? '').toString(),
      'rating': stars,
      'comment': c.text,
      'clientName': (b['clientName'] ?? myName ?? '').toString(),
      'clientEmail': (b['clientEmail'] ?? '').toString(),
      'clientPhone': (b['clientPhone'] ?? '').toString(),
      'clientPhoto': myPhoto,
      'time': now,
      'createdAt': now,
    };
    try {
      final db = FirebaseDatabase.instance;
      await db.ref('nurseRatings/$nurseId/$bookingId').set(ratingData);
      await _updateAll(b, {
        'rated': true,
        'rating': stars,
        'ratingComment': c.text,
        'ratedAt': now,
        'status': 'completed',
      });
      final allSnap = await db.ref('nurseRatings/$nurseId').get();
      double sum = 0;
      int count = 0;
      if (allSnap.exists && allSnap.value is Map) {
        (allSnap.value as Map).forEach((_, rv) {
          if (rv is Map) {
            final r = _num(rv['rating']);
            if (r > 0) {
              sum += r;
              count++;
            }
          }
        });
      }
      if (count > 0) {
        final avg = sum / count;
        final avgData = {
          'ratingAvg': avg,
          'rating': avg,
          'averageRating': avg,
          'ratingCount': count,
        };
        await db.ref('nurses/$nurseId').update(avgData);
        await db.ref('onlineNurses/$nurseId').update(avgData);
      }
      await _unlockNurse(b);
    } catch (e) {
      _toast('Rating failed: $e');
      return;
    }
    _toast('Thank you - Nurse now Available again');
    _listenLive();
  }

  // FIXED - expanded, no compressed brackets
  Widget _emptyWidget() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'No bookings yet',
              style: TextStyle(fontSize: 16),
            ),
            const SizedBox(height: 12),
            Text(
              'Scanned: $_scanned - Matched yours: $_matched',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 6),
            Text(
              'My phone: ${myPhones.isEmpty ? '-' : myPhones.join(', ')}',
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
            Text(
              'My email: ${myEmails.isEmpty ? '-' : myEmails.join(', ')}',
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
            Text(
              'My name: ${myName ?? '-'}',
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 8),
            const Text(
              'If Scanned = 0, no booking reached database. If Matched = 0, booking was made with different phone / email.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bookingCard(Map b) {
    final s = _status(b);
    final rated = _isRated(b);
    final canTrack = _canTrack(b);
    final photo =
        (b['nursePhoto'] ?? b['nurseProfilePhoto'] ?? b['photo'] ?? '')
            .toString();
    final timerRunning = _timerStarted(b) && !_timerDone(b);
    final cancelByNurse = (b['cancelRequestedBy'] ?? '').toString() == 'nurse';
    final cancelByClient =
        (b['cancelRequestedBy'] ?? '').toString() == 'client';

    return GestureDetector(
      onTap: () {
        showDialog(
          context: context,
          builder: (_) => AlertDialog(
            title: Text('${b['nurseName'] ?? 'Nurse'}'),
            content: Text(
              'Booking: ${_key(b)}\nStatus: ${_label(b)}\nTotal: ${_money(b, _total(b))}\nPaid 20%: ${_money(b, _ceoFee(b))}\nPay Nurse CASH: ${_money(b, _nurseCash(b))}\nNurse Phone: ${_nursePhoneSafe(b)}\nTimer: ${_timerStarted(b) ? _remainingText(b) : 'Not started'}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close'),
              ),
              ElevatedButton(
                onPressed: () {
                  Navigator.pop(context);
                  _trackNurse(b);
                },
                child: Text(canTrack ? 'Track Nurse' : 'Track - Locked'),
              ),
            ],
          ),
        );
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _labelColor(b).withOpacity(0.4),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (photo.isNotEmpty)
                  CircleAvatar(
                    radius: 20,
                    backgroundImage: NetworkImage(photo),
                  )
                else
                  const CircleAvatar(
                    radius: 20,
                    child: Icon(Icons.person, size: 18),
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${_key(b)} - ${b['nurseName'] ?? 'Nurse'}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _labelColor(b),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _label(b),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 9,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Service: ${b['service'] ?? b['serviceType'] ?? ''} - ${_days(b)} day(s)',
              style: const TextStyle(color: Colors.grey, fontSize: 11),
            ),
            const SizedBox(height: 8),
            _timeline(b),
            if (_timerStarted(b))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: timerRunning
                        ? Colors.orange.shade50
                        : Colors.green.shade50,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        timerRunning ? Icons.timer : Icons.check_circle,
                        size: 16,
                        color: timerRunning ? Colors.orange : Colors.green,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          timerRunning
                              ? 'WORKING - ${_remainingText(b)} - Nurse LOCKED'
                              : 'TIME REACHED - Work Done now open',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (s == 'cancel_requested')
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.purple.shade50,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    cancelByNurse
                        ? 'Nurse want cancel - Agree or Reject? Waiting CEO after you agree.'
                        : cancelByClient
                            ? 'You requested cancel - Waiting Nurse agree + CEO approve.'
                            : 'Cancel requested - Waiting agreement + CEO.',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Colors.purple,
                    ),
                  ),
                ),
              ),
            if (s == 'cancel_pending_ceo')
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Both agree - Waiting CEO final approve',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: Colors.purple,
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Text(
              'Total: ${_money(b, _total(b))}  -  Paid 20%: ${_money(b, _ceoFee(b))}',
              style: const TextStyle(fontSize: 12),
            ),
            if (rated)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    _stars(_myRating(b)),
                    const SizedBox(width: 6),
                    Text(
                      'You rated ${_myRating(b).toStringAsFixed(0)} / 5',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.amber,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () => _trackNurse(b),
                icon: Icon(
                  canTrack ? Icons.location_on : Icons.lock,
                  size: 16,
                ),
                label: Text(
                  canTrack ? 'Track Nurse - LIVE' : 'Track Nurse - Locked',
                  style: const TextStyle(fontSize: 12),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: canTrack ? Colors.blue : Colors.grey,
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (s == 'cancel_requested' && cancelByNurse)
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => _agreeNurseCancel(b),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.purple,
                      ),
                      child: const Text(
                        'Agree Cancel',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => _rejectCancelRequest(b),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green,
                      ),
                      child: const Text(
                        'Reject - Continue',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                ],
              ),
            if (s == 'in_progress' ||
                s == 'accepted' ||
                s == 'on_the_way' ||
                s == 'arrived')
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: () => _requestCancel(b),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red,
                  ),
                  child: Text(
                    _timerStarted(b)
                        ? 'Request Cancel (Need Nurse + CEO)'
                        : 'Cancel Booking',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            if (s == 'work_done_by_nurse')
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => _confirmWorkDone(b),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green,
                      ),
                      child: const Text(
                        'Confirm Work Done',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                ],
              ),
            if (s == 'client_confirmed_finished')
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => _confirmCashPaid(b),
                      child: const Text(
                        'Confirm Cash Paid',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                ],
              ),
            if (_canRate(b))
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => _rateNurse(b),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.amber,
                  ),
                  child: const Text(
                    'Rate Your Nurse',
                    style: TextStyle(
                      color: Colors.black,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            if (s == 'rejected_by_nurse')
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => _requestCancel(b),
                      child: const Text(
                        'Request Refund',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () =>
                          Navigator.pushNamed(context, '/book-nurse'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green,
                      ),
                      child: const Text(
                        'Book Another',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = filter == 'All'
        ? bookings
        : filter == 'Pending'
            ? bookings
                .where((b) => ['pending'].contains(_status(b)))
                .toList()
            : filter == 'Active'
                ? bookings
                    .where(
                      (b) => [
                        'accepted',
                        'on_the_way',
                        'arrived',
                        'in_progress',
                        'close',
                        'work_done_by_nurse',
                        'client_confirmed_finished',
                        'cancel_requested',
                        'cancel_pending_ceo',
                      ].contains(_status(b)),
                    )
                    .toList()
                : bookings
                    .where((b) => _status(b) == filter.toLowerCase())
                    .toList();
    final showing = filter == 'History' ? history : list;

    return Scaffold(
      appBar: AppBar(
        title: const Text('My Bookings'),
        backgroundColor: const Color(0xFFD81B60),
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            color: const Color(0xFFFDE7F0),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 28,
                  backgroundImage:
                      myPhoto.isNotEmpty ? NetworkImage(myPhoto) : null,
                  child: myPhoto.isEmpty
                      ? const Icon(Icons.person, size: 28)
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        myName ?? 'My Bookings',
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 17,
                        ),
                      ),
                      Text(
                        myEmails.isEmpty ? '' : myEmails.first,
                        style: const TextStyle(
                          color: Colors.grey,
                          fontSize: 12,
                        ),
                      ),
                      Text(
                        myPhones.isEmpty ? '' : myPhones.join(', '),
                        style: const TextStyle(
                          color: Colors.grey,
                          fontSize: 12,
                        ),
                      ),
                      const Text(
                        'You - Client Owner',
                        style: TextStyle(
                          color: Colors.green,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.verified, color: Colors.green),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: ['All', 'Pending', 'Active', 'History'].map((f) {
                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: ElevatedButton(
                      onPressed: () => setState(() => filter = f),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: filter == f
                            ? const Color(0xFFD81B60)
                            : Colors.grey[300],
                        foregroundColor:
                            filter == f ? Colors.white : Colors.black,
                      ),
                      child: Text(
                        f,
                        style: const TextStyle(fontSize: 11),
                      ),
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
                    ? _emptyWidget()
                    : ListView.builder(
                        padding: const EdgeInsets.all(12),
                        itemCount: showing.length,
                        itemBuilder: (_, i) => _bookingCard(showing[i]),
                      ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.pushNamed(context, '/book-nurse'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFACC15),
                ),
                child: const Text(
                  'Book Another Nurse',
                  style: TextStyle(color: Colors.black),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
