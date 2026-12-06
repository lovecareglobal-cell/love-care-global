import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

class MyJobOfferScreen extends StatefulWidget {
  const MyJobOfferScreen({super.key});
  @override
  State<MyJobOfferScreen> createState() => _MyJobOfferPageState();
}

typedef MyJobOfferPage = MyJobOfferScreen;

class _MyJobOfferPageState extends State<MyJobOfferScreen> {
  int _seg = 0;
  bool _recent = false;
  bool _busy = false;
  String _q = '';

  List<Map<String, dynamic>> _offers = [];
  List<Map<String, dynamic>> _allOffers = [];
  List<Map<String, dynamic>> _allBooked = [];

  static const Color darkPink = Color(0xFF880E4F);
  static const Color pinkPrimary = Color(0xFFC2185B);
  static const Color pinkLight = Color(0xFFFCE4EC);
  static const Color pinkChip = Color(0xFFF8BBD0);
  static const Color pinkBorder = Color(0xFFF48FB1);

  String ownerName = '';
  double ownerRatingAvg = 0;
  int ownerRatingCount = 0;
  String ownerPhoto = '';
  String ownerEmail = '';
  String ownerPhone = '';
  String ownerUid = '';
  bool _ownerLoading = true;

  StreamSubscription<User?>? _authSub;
  StreamSubscription? _ownerFsSub;
  StreamSubscription? _ownerRtSub;
  StreamSubscription? _ownerFsUsersSub;
  StreamSubscription? _liveRtSub;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _loadCachedOwner();
    _loadCachedBookings();
    _loadAll();
    _startLiveLists();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _offers.any((o) => _normStatus(o) == 'in_progress')) {
        setState(() {});
      }
    });
    final u = FirebaseAuth.instance.currentUser;
    if (u != null) {
      ownerUid = u.uid;
      _startOwnerLive(u.uid);
    }
    _authSub = FirebaseAuth.instance.authStateChanges().listen((u) {
      if (u != null) {
        ownerUid = u.uid;
        _startOwnerLive(u.uid);
      }
      _loadAll();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _authSub?.cancel();
    _ownerFsSub?.cancel();
    _ownerRtSub?.cancel();
    _ownerFsUsersSub?.cancel();
    _liveRtSub?.cancel();
    super.dispose();
  }

  Future<void> _loadCachedOwner() async {
    final p = await SharedPreferences.getInstance();
    final n = p.getString('nurseName') ?? '';
    final ph = p.getString('nursePhotoURL') ?? '';
    final em = p.getString('nurseEmail') ?? '';
    final phn = p.getString('nursePhone') ?? '';
    if (mounted) {
      setState(() {
        if (n.isNotEmpty) ownerName = n;
        if (ph.isNotEmpty) ownerPhoto = ph;
        if (em.isNotEmpty) ownerEmail = em;
        if (phn.isNotEmpty) ownerPhone = phn;
        _ownerLoading = false;
      });
    }
  }

  Future<void> _loadCachedBookings() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('myJobOffersCache');
      final cacheUid = p.getString('myJobOffersCacheUid') ?? '';
      final myUid = FirebaseAuth.instance.currentUser?.uid ?? '';
      if (raw != null && raw.isNotEmpty && cacheUid == myUid && myUid.isNotEmpty) {
        final List list = jsonDecode(raw) as List;
        _offers = list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        if (mounted) setState(() {});
      }
    } catch (_) {}
  }

  Future<void> _saveCachedBookings() async {
    try {
      final p = await SharedPreferences.getInstance();
      final myUid = FirebaseAuth.instance.currentUser?.uid ?? '';
      if (myUid.isEmpty) return;
      await p.setString('myJobOffersCache', jsonEncode(_offers));
      await p.setString('myJobOffersCacheUid', myUid);
    } catch (_) {}
  }

  String _pickName(Map d) {
    for (final k in ['fullName', 'name', 'displayName', 'nurseName', 'firstName']) {
      final v = d[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    return '';
  }

  String _pickPhoto(Map d) {
    for (final k in ['photoUrl', 'photoURL', 'profilePhoto', 'avatar', 'photo']) {
      final v = d[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    return '';
  }

  void _applyOwner(Map d) {
    final n = _pickName(d);
    final pp = _pickPhoto(d);
    final avg = double.tryParse((d['ratingAvg'] ?? d['rating'] ?? d['averageRating'] ?? 0).toString()) ?? 0;
    final cnt = int.tryParse((d['ratingCount'] ?? 0).toString()) ?? 0;
    if (avg > 0 || cnt > 0) { ownerRatingAvg = avg; ownerRatingCount = cnt; }
    final em = (d['email'] ?? '').toString();
    final ph = (d['phone'] ?? d['phoneNumber'] ?? '').toString();
    bool changed = false;
    if (n.isNotEmpty && n != ownerName) { ownerName = n; changed = true; }
    if (pp.isNotEmpty && pp != ownerPhoto) { ownerPhoto = pp; changed = true; }
    if (em.isNotEmpty && em != ownerEmail) { ownerEmail = em; changed = true; }
    if (ph.isNotEmpty && ph != ownerPhone) { ownerPhone = ph; changed = true; }
    if (!changed && !_ownerLoading) return;
    SharedPreferences.getInstance().then((p) {
      if (ownerName.isNotEmpty) p.setString('nurseName', ownerName);
      if (ownerPhoto.isNotEmpty) p.setString('nursePhotoURL', ownerPhoto);
      if (ownerEmail.isNotEmpty) p.setString('nurseEmail', ownerEmail);
      if (ownerPhone.isNotEmpty) p.setString('nursePhone', ownerPhone);
    });
    if (mounted) setState(() => _ownerLoading = false);
    _rebuildLists();
  }

  Widget _myRatingBadge() {
    if (ownerRatingAvg <= 0) {
      return const Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.star_border, color: Colors.white70, size: 14),
        SizedBox(width: 2),
        Text('Not rated yet', style: TextStyle(color: Colors.white70, fontSize: 12)),
      ]);
    }
    return Row(mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.star, color: Colors.amber, size: 15),
      const SizedBox(width: 2),
      Text(ownerRatingAvg.toStringAsFixed(1), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
      if (ownerRatingCount > 0) Text(' (${ownerRatingCount})', style: const TextStyle(color: Colors.white70, fontSize: 12)),
      const SizedBox(width: 4),
      const Text('Tap to see reviews', style: TextStyle(color: Colors.white70, fontSize: 11, decoration: TextDecoration.underline)),
    ]);
  }

  Future<void> _showMyRating() async {
    final uid = ownerUid.isNotEmpty ? ownerUid : FirebaseAuth.instance.currentUser?.uid ?? '';
    List<Map> reviews = [];
    try {
      final snap = await FirebaseDatabase.instance.ref('nurseRatings/$uid').get();
      if (snap.exists && snap.value is Map) {
        (snap.value as Map).forEach((_, v) { if (v is Map) reviews.add(Map<String, dynamic>.from(v)); });
        reviews.sort((a, b) => (b['createdAt'] ?? b['timestamp'] ?? 0).toString().compareTo((a['createdAt'] ?? a['timestamp'] ?? 0).toString()));
      }
    } catch (_) {}
    if (!mounted) return;
    final group = ownerRatingAvg >= 4.5 ? '5-Star Group' : ownerRatingAvg >= 3.5 ? '4-Star Group' : ownerRatingAvg >= 2.5 ? '3-Star Group' : ownerRatingAvg >= 1.5 ? '2-Star Group' : ownerRatingAvg > 0 ? '1-Star Group' : 'Not rated yet';
    showDialog(context: context, builder: (_) => AlertDialog(
      title: const Text('My Rating', style: TextStyle(color: darkPink, fontWeight: FontWeight.bold)),
      content: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [const Icon(Icons.star, color: Colors.amber, size: 22), const SizedBox(width: 6),
          Text(ownerRatingAvg > 0 ? ownerRatingAvg.toStringAsFixed(1) : 'Not rated yet', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold))]),
        Text('$ownerRatingCount rating${ownerRatingCount == 1 ? '' : 's'}  •  $group', style: const TextStyle(color: Colors.grey)),
        const SizedBox(height: 12),
        const Text('Latest reviews', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        if (reviews.isEmpty) const Text('No reviews yet. Ratings from clients will appear here.'),
        for (final r in reviews.take(10)) Padding(padding: const EdgeInsets.only(bottom: 8), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('⭐ ${r['rating'] ?? r['stars'] ?? ''}  •  ${r['clientName'] ?? r['client'] ?? 'Client'}', style: const TextStyle(fontWeight: FontWeight.bold)),
          if ((r['comment'] ?? r['review'] ?? '').toString().isNotEmpty) Text((r['comment'] ?? r['review']).toString()),
        ])),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    ));
  }

  void _startOwnerLive(String uid) {
    _ownerFsSub?.cancel();
    _ownerRtSub?.cancel();
    _ownerFsUsersSub?.cancel();
    if (uid.isEmpty) return;
    _ownerFsSub = FirebaseFirestore.instance.collection('nurses').doc(uid).snapshots().listen((doc) {
      if (doc.exists && doc.data() != null) _applyOwner(doc.data()!);
    });
    _ownerFsUsersSub = FirebaseFirestore.instance.collection('users').doc(uid).snapshots().listen((doc) {
      if (doc.exists && doc.data() != null) _applyOwner(doc.data()!);
    });
    _ownerRtSub = FirebaseDatabase.instance.ref('nurses/$uid').onValue.listen((e) {
      if (e.snapshot.exists && e.snapshot.value is Map) {
        _applyOwner(Map<String, dynamic>.from(e.snapshot.value as Map));
      }
    });
  }

  Future<void> _loadAll() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _getAllIdentities();
    } catch (_) {}
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _getAllIdentities() async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isNotEmpty) {
      ownerUid = uid;
      _startOwnerLive(uid);
    }
    List<Map<String, dynamic>> rtBooked = [];
    List<Map<String, dynamic>> rtOffers = [];
    try {
      final db = FirebaseDatabase.instance;
      final results = await Future.wait([
        db.ref('bookings').get(),
        db.ref('job_offers').get(),
        db.ref('jobOffers').get(),
      ]);
      for (int idx = 0; idx < results.length; idx++) {
        final snap = results[idx];
        if (!snap.exists) continue;
        final val = snap.value;
        if (val is Map) {
          for (final entry in val.entries) {
            final v = entry.value;
            if (v is Map) {
              final m = Map<String, dynamic>.from(v);
              m['__id'] = entry.key.toString();
              m['__col'] = idx == 0 ? 'bookings' : (idx == 1 ? 'job_offers' : 'jobOffers');
              m['__source'] = 'rtdb';
              if (m['__col'] == 'bookings') {
                rtBooked.add(m);
              } else {
                rtOffers.add(m);
              }
            }
          }
        }
      }
    } catch (_) {}
    _allBooked = rtBooked;
    _allOffers = rtOffers;
    _rebuildLists();
    try {
      final fs = FirebaseFirestore.instance;
      final snaps = await Future.wait([
        fs.collection('job_offers').limit(100).get().catchError((e) => null),
        fs.collection('bookings').limit(100).get().catchError((e) => null),
      ]);
      List<Map<String, dynamic>> fsOffers = [];
      List<Map<String, dynamic>> fsBooked = [];
      for (final s in snaps) {
        if (s == null) continue;
        for (final d in s.docs) {
          final m = Map<String, dynamic>.from(d.data() as Map);
          m['__id'] = d.id;
          m['__col'] = d.reference.parent.id;
          m['__source'] = 'firestore';
          if (m['__col'] == 'bookings') {
            fsBooked.add(m);
          } else {
            fsOffers.add(m);
          }
        }
      }
      Map<String, Map<String, dynamic>> seen = {};
      for (final m in [..._allOffers, ...fsOffers, ..._allBooked, ...fsBooked]) {
        seen['${m['__source']}_${m['__col']}_${m['__id']}'] = m;
      }
      final merged = seen.values.toList();
      _allOffers = merged.where((m) => m['__col'] != 'bookings').toList();
      _allBooked = merged.where((m) => m['__col'] == 'bookings').toList();
      _rebuildLists();
    } catch (_) {}
  }

  void _startLiveLists() {
    try {
      _liveRtSub = FirebaseDatabase.instance.ref('bookings').onValue.listen((_) => _getAllIdentities());
    } catch (_) {}
  }

  bool _isMine(Map m) {
    final uid = (ownerUid.isNotEmpty ? ownerUid : FirebaseAuth.instance.currentUser?.uid ?? '').toLowerCase().trim();
    final email = (FirebaseAuth.instance.currentUser?.email ?? ownerEmail).toLowerCase().trim();
    final myName = ownerName.toLowerCase().trim();
    final myPhone = ownerPhone.trim().toLowerCase();
    List<String> vals = [];
    void addVal(dynamic v) {
      final s = (v ?? '').toString().trim().toLowerCase();
      if (s.isEmpty) return;
      if (s == 'unknown' || s == 'client' || s == 'n/a' || s == 'null' || s == 'none') return;
      vals.add(s);
    }
    addVal(m['nurseId']);
    addVal(m['nurseUid']);
    addVal(m['assignedNurseId']);
    addVal(m['selectedNurseId']);
    addVal(m['nurseEmail']);
    addVal(m['nurseName']);
    addVal(m['nurse']);
    addVal(m['nurseFullName']);
    addVal(m['nursePhone']);
    if (m['nurse'] is Map) {
      final nm = Map<String, dynamic>.from(m['nurse'] as Map);
      addVal(nm['id']);
      addVal(nm['uid']);
      addVal(nm['email']);
      addVal(nm['name']);
    }
    if (m['selectedNurse'] is Map) {
      final nm = Map<String, dynamic>.from(m['selectedNurse'] as Map);
      addVal(nm['id']);
      addVal(nm['uid']);
      addVal(nm['email']);
      addVal(nm['name']);
    }
    if (uid.isNotEmpty && vals.contains(uid)) return true;
    if (email.isNotEmpty && vals.contains(email)) return true;
    if (myName.isNotEmpty && vals.contains(myName)) return true;
    if (myPhone.isNotEmpty && vals.contains(myPhone)) return true;
    return false;
  }

  void _rebuildLists() {
    final myBooked = _allBooked.where((m) => _isMine(m)).toList();
    final myOffers = _allOffers.where((m) {
      if (_isMine(m)) return true;
      final col = (m['__col'] ?? '').toString();
      final status = (m['status'] ?? '').toString().toLowerCase().trim();
      final hasNurse = (m['nurseId'] ?? m['nurseName'] ?? m['nurse'] ?? '').toString().trim().isNotEmpty;
      if ((col == 'job_offers' || col == 'jobOffers') && !hasNurse && (status == 'open' || status == 'available' || status == '')) {
        return true;
      }
      return false;
    }).toList();
    _offers = [...myOffers, ...myBooked];
    _offers.sort((a, b) => _timeOf(b).compareTo(_timeOf(a)));
    _saveCachedBookings();
    if (mounted) setState(() {});
  }

  int _timeOf(Map m) {
    final v = m['createdAt'] ?? m['timestamp'] ?? m['date'] ?? 0;
    if (v is Timestamp) return v.millisecondsSinceEpoch;
    if (v is int) return v;
    if (v is String) {
      final p = int.tryParse(v);
      if (p != null) return p;
      final dt = DateTime.tryParse(v);
      if (dt != null) return dt.millisecondsSinceEpoch;
    }
    return 0;
  }

  // Same canonical statuses as client My Bookings - so both sides never disagree.
  String _normStatus(Map m) {
    var s = (m['status'] ?? m['bookingStatus'] ?? m['state'] ?? '').toString().toLowerCase().trim().replaceAll(' ', '_').replaceAll('-', '_');
    if (['', 'new_booking', 'created', 'awaiting_nurse', 'awaiting_acceptance', 'waiting'].contains(s)) return 'pending';
    if (['nurse_accepted', 'approved', 'confirmed', 'accept', 'nurse_confirmed', 'accepted_by_nurse'].contains(s)) return 'accepted';
    if (['nurse_on_the_way', 'on_the_way_to_patient', 'en_route', 'heading', 'on_way', 'traveling', 'travelling', 'nurse_started'].contains(s)) return 'on_the_way';
    if (['nurse_arrived', 'nurse_reached', 'reached', 'arrival'].contains(s)) return 'arrived';
    if (['started', 'work_started', 'working', 'started_work', 'in_progress_by_nurse', 'care_started', 'nurse_started_work', 'inprogress'].contains(s)) return 'in_progress';
    if (['close', 'closing', 'almost_done', 'finishing'].contains(s)) return 'close';
    if (['work_completed', 'finished', 'done_by_nurse', 'nurse_finished', 'work_finished', 'completed_by_nurse'].contains(s)) return 'work_done_by_nurse';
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

  // Every nurse action is reported to CEO Notifications - same keys the CEO room reads.
  Future<void> _reportToCEO(Map o, String newStatus, Map<String, dynamic> payload) async {
    final id = (o['__id'] ?? o['bookingId'] ?? '').toString();
    if (id.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final nurse = ownerName.isNotEmpty ? ownerName : (o['nurseName'] ?? 'Nurse').toString();
    final client = _clientName(o);
    final key = 'booking_${id}_$newStatus';
    final entry = {
      'type': 'booking', 'title': 'Booking: $newStatus',
      'message': 'Nurse $nurse - $newStatus. Client: $client. Booking: $id.',
      'createdAt': now, 'bookingId': id, 'nurseName': nurse, 'clientName': client,
      'amount': o['total'] ?? o['amount'] ?? o['price'] ?? o['careCost'],
      'status': newStatus, 'read': false, 'lastChangedBy': 'nurse',
    };
    try { await FirebaseDatabase.instance.ref('ceoNotifications/$key').set(entry); } catch (_) {}
    try { await FirebaseDatabase.instance.ref('ceoNotificationRoom/$key').set(entry); } catch (_) {}
    try { await FirebaseDatabase.instance.ref('ceoBookings/$id').update(payload); } catch (_) {}
  }

  int _parseTime(dynamic v) {
    if (v == null) return 0;
    if (v is Timestamp) return v.millisecondsSinceEpoch;
    if (v is int) return v < 10000000000 ? v * 1000 : v;
    if (v is String) {
      final p = int.tryParse(v);
      if (p != null) return p < 10000000000 ? p * 1000 : p;
      final dt = DateTime.tryParse(v);
      if (dt != null) return dt.millisecondsSinceEpoch;
    }
    return 0;
  }

  double _durationHoursOf(Map m) {
    if (m['durationHours'] != null) return double.tryParse(m['durationHours'].toString()) ?? 24;
    if (m['duration'] != null) {
      final d = m['duration'].toString().toLowerCase();
      final num = double.tryParse(d.replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0;
      if (d.contains('day')) return num * 24;
      if (d.contains('min')) return num / 60;
      if (d.contains('week')) return num * 24 * 7;
      return num;
    }
    if (m['hours'] != null) return double.tryParse(m['hours'].toString()) ?? 24;
    if (m['days'] != null) return (double.tryParse(m['days'].toString()) ?? 1) * 24;
    return 24;
  }

  String _durationText(Map m) {
    final h = _durationHoursOf(m);
    if (h >= 24 && h % 24 == 0) return '${(h / 24).toInt()} Day(s)';
    if (h < 1) return '${(h * 60).toInt()} mins';
    return '${h.toInt()} Hours';
  }

  int _workStartOf(Map m) {
    for (final k in ['workStartTime', 'workStartedAt', 'actualStartTime', 'startWorkAt', 'startedAt']) {
      final t = _parseTime(m[k]);
      if (t > 0) return t;
    }
    return 0;
  }

  int _workEndOf(Map m) {
    final start = _workStartOf(m);
    if (start == 0) return 0;
    return start + (_durationHoursOf(m) * 3600 * 1000).toInt();
  }

  bool _hasStarted(Map m) => _workStartOf(m) > 0;
  bool _isPeriodFinished(Map m) {
    if (!_hasStarted(m)) return false;
    return DateTime.now().millisecondsSinceEpoch >= _workEndOf(m);
  }

  double _progressOf(Map m) {
    if (!_hasStarted(m)) return 0;
    final start = _workStartOf(m);
    final end = _workEndOf(m);
    if (end <= start) return 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now <= start) return 0;
    if (now >= end) return 1;
    return (now - start) / (end - start);
  }

  String _countdownText(Map m) {
    if (!_hasStarted(m)) return 'Not started yet';
    final remain = _workEndOf(m) - DateTime.now().millisecondsSinceEpoch;
    if (remain <= 0) return '00:00:00 - FINISHED';
    final h = remain ~/ 3600000;
    final min = (remain % 3600000) ~/ 60000;
    final sec = (remain % 60000) ~/ 1000;
    return '${h.toString().padLeft(2, '0')}:${min.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')} left';
  }

  String _periodText(Map m) {
    if (!_hasStarted(m)) return 'Period: ${_durationText(m)} - Tap START WORK at client house';
    final s = DateTime.fromMillisecondsSinceEpoch(_workStartOf(m));
    final e = DateTime.fromMillisecondsSinceEpoch(_workEndOf(m));
    return 'Started: ${s.day}/${s.month} ${s.hour}:${s.minute.toString().padLeft(2, '0')} -> Ends: ${e.day}/${e.month} ${e.hour}:${e.minute.toString().padLeft(2, '0')}';
  }

  Map<String, dynamic>? get _activeBusyBooking {
    for (final o in _offers) {
      final s = _normStatus(o);
      if (s == 'accepted' || s == 'on_the_way' || s == 'arrived' || s == 'in_progress' || s == 'close' || s == 'work_done_by_nurse') {
        if (s == 'work_done_by_nurse') return o;
        if (!_isPeriodFinished(o)) return o;
      }
    }
    return null;
  }

  bool get _isBusy => _activeBusyBooking != null;

  // ============================================================
  // ✅ PATCHED - _updateStatus now syncs to ALL copies
  // Before: only bookings/$id + Firestore - Client My Bookings never saw Accept
  // Now: bookings + bookingsByNurse + nurseBookings + bookingsByClient + ceoBookings + allBookings
  // ============================================================
  Future<void> _updateStatus(Map o, String newStatus, {Map<String, dynamic>? extra}) async {
    final id = (o['__id'] ?? o['bookingId'] ?? '').toString();
    if (id.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final payload = <String, dynamic>{'status': newStatus, 'updatedAt': now, 'lastChangedBy': 'nurse', 'lastChangedAt': now};
    if (extra != null) payload.addAll(extra);
    try {
      await FirebaseDatabase.instance.ref('bookings/$id').update(payload);
    } catch (_) {}
    // ✅ SYNC to all copies - so Client My Bookings sees Accept instantly
    try {
      final nurseId = (o['nurseId'] ?? o['nurseUid'] ?? ownerUid).toString();
      if (nurseId.isNotEmpty) {
        await FirebaseDatabase.instance.ref('bookingsByNurse/$nurseId/$id').update(payload);
        await FirebaseDatabase.instance.ref('nurseBookings/$nurseId/$id').update(payload);
      }
    } catch (_) {}
    try {
      final clientEmail = (o['clientEmail'] ?? o['email'] ?? '').toString().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
      if (clientEmail.isNotEmpty) {
        await FirebaseDatabase.instance.ref('bookingsByClient/$clientEmail/$id').update(payload);
        await FirebaseDatabase.instance.ref('clientBookings/$clientEmail/$id').update(payload);
      }
      // Also try the dot->comma key Book Nurse uses
      final clientEmailComma = (o['clientEmail'] ?? '').toString().replaceAll('.', ',');
      if (clientEmailComma.isNotEmpty && clientEmailComma != clientEmail) {
        await FirebaseDatabase.instance.ref('bookingsByClient/$clientEmailComma/$id').update(payload);
      }
    } catch (_) {}
    try {
      await FirebaseDatabase.instance.ref('ceoBookings/$id').update(payload);
      await FirebaseDatabase.instance.ref('allBookings/$id').update(payload);
    } catch (_) {}
    try {
      await FirebaseFirestore.instance.collection('bookings').doc(id).set(payload, SetOptions(merge: true));
    } catch (_) {}
    await _reportToCEO(o, newStatus, payload);
    final idx = _offers.indexWhere((e) => (e['__id'] ?? '') == id);
    if (idx >= 0) {
      setState(() {
        _offers[idx]['status'] = newStatus;
        if (extra != null) _offers[idx].addAll(extra);
      });
    }
    _loadAll();
  }

  // ============================================================
  // ✅ PATCHED - ACCEPT UNLOCKS TRACKING
  // This be the ONE line wey unlocks Client tracking in My Bookings
  // ============================================================
  Future<void> _acceptBooking(Map o) async {
    if (_isBusy && (_activeBusyBooking?['__id'] != o['__id'])) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('You are BUSY with ${_activeBusyBooking?['__id']}. Finish it first.')));
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'accepted', extra: {
      'acceptedAt': now,
      'nurseAccepted': true,
      'nurseAcceptedAt': now,
      // ✅ TRACKING UNLOCK - Client can now track nurse
      'trackingAllowed': true,
      'canClientTrack': true,
      'acceptedByNurse': true,
      'nurseId': ownerUid.isNotEmpty ? ownerUid : (o['nurseId'] ?? ''),
      'nurseName': ownerName,
      'nursePhone': ownerPhone,
    });
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Accepted. Tracking unlocked for client. Go to client house, then tap START WORK.')));
  }

  // ✅ NEW - REJECT: Lock tracking again, nurse -> Available, CEO keeps logic in My Bookings
  Future<void> _rejectBooking(Map o) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Reject Booking?'),
      content: const Text('Reject this job? Client go get full 20% refund. You go become Available again.'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep Job')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject'))],
    ));
    if (ok != true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'rejected_by_nurse', extra: {
      'rejectedAt': now,
      'rejectedByNurse': true,
      'trackingAllowed': false,
      'canClientTrack': false,
      'nurseAccepted': false,
      'refundDue': true,
    });
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Rejected. Client go get refund.')));
  }

  Future<void> _onTheWay(Map o) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'on_the_way', extra: {'onTheWayAt': now, 'trackingAllowed': true, 'canClientTrack': true, 'nurseAccepted': true});
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('On The Way. Client can track you.'))); 
  }

  Future<void> _arrived(Map o) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'arrived', extra: {'arrivedAt': now, 'trackingAllowed': true, 'canClientTrack': true, 'nurseAccepted': true});
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Arrived at client house. Tap START WORK.')));
  }

  Future<void> _startWork(Map o) async {
    if (_hasStarted(o)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Work already started. Timer dey run.')));
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Start Work?'),
        content: Text('You dey for client house now? System go start counting ${_durationText(o)} from NOW. Booking: ${o['__id']}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not yet')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Start Now')),
        ],
      ),
    );
    if (confirm != true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final end = now + (_durationHoursOf(o) * 3600 * 1000).toInt();
    await _updateStatus(o, 'in_progress', extra: {
      'workStartTime': now,
      'workStartedAt': now,
      'startedAt': now,
      'workEndTime': end,
      'endTime': end,
      // Keep tracking unlocked during work
      'trackingAllowed': true,
      'canClientTrack': true,
      'nurseAccepted': true,
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Work Started! Timer dey run for ${_durationText(o)}')));
  }

  Future<void> _markCompleted(Map o) async {
    if (!_hasStarted(o)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Tap START WORK first at client house.')));
      return;
    }
    if (!_isPeriodFinished(o)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Period not finished. ${_countdownText(o)}')));
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Work Completed?'),
        content: Text('Confirm you don finish work for ${o['__id']}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Completed')),
        ],
      ),
    );
    if (confirm != true) return;
    await _updateStatus(o, 'work_done_by_nurse', extra: {'workCompletedAt': DateTime.now().millisecondsSinceEpoch, 'paymentStatus': 'awaiting_client_confirmation', 'paymentMethod': 'cash'});
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Marked Completed. Waiting for client cash confirm.')));
  }

  Future<void> _clientConfirmCash(Map o) async {
    if (!_hasStarted(o)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Work never start yet.')));
      return;
    }
    if (!_isPeriodFinished(o)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Cannot confirm yet. ${_countdownText(o)}')));
      return;
    }
    if (_normStatus(o) != 'work_done_by_nurse') {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Nurse must mark Work Completed first.')));
      return;
    }
    await _updateStatus(o, 'cash_confirmed', extra: {'paymentStatus': 'paid_cash', 'paidAt': DateTime.now().millisecondsSinceEpoch, 'completedAt': DateTime.now().millisecondsSinceEpoch});
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Cash Confirmed. Booking Completed. Nurse FREE.')));
  }

  String _clientName(Map m) {
    for (final k in ['clientName', 'clientFullName', 'client', 'customerName', 'patientName', 'userName']) {
      final v = m[k];
      if (v != null && v.toString().trim().isNotEmpty && v.toString().toLowerCase() != 'client') return v.toString().trim();
    }
    if (m['client'] is Map) {
      final c = Map<String, dynamic>.from(m['client'] as Map);
      if (c['name'] != null && c['name'].toString().trim().isNotEmpty) return c['name'].toString().trim();
    }
    return 'Client';
  }

  String _clientPhoto(Map m) {
    for (final k in ['clientPhoto', 'clientPhotoUrl', 'clientImage', 'customerPhoto', 'photoUrl']) {
      final v = m[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    return '';
  }

  String _clientPhone(Map m) {
    for (final k in ['clientPhone', 'clientNumber', 'customerPhone', 'phone', 'phoneNumber', 'contact']) {
      final v = m[k];
      if (v != null && v.toString().trim().isNotEmpty && v.toString().toLowerCase() != 'n/a') return v.toString().trim();
    }
    return '';
  }

  String _clientLocation(Map m) {
    for (final k in ['location', 'address', 'clientAddress', 'homeAddress', 'destination']) {
      final v = m[k];
      if (v != null && v.toString().trim().isNotEmpty && v.toString().toLowerCase() != 'n/a') return v.toString().trim();
    }
    return '';
  }

  double? _latOf(Map m) {
    for (final k in ['lat', 'latitude', 'clientLat']) {
      final v = m[k];
      if (v != null) {
        final d = double.tryParse(v.toString());
        if (d != null && d != 0) return d;
      }
    }
    return null;
  }

  double? _lngOf(Map m) {
    for (final k in ['lng', 'lon', 'longitude', 'clientLng']) {
      final v = m[k];
      if (v != null) {
        final d = double.tryParse(v.toString());
        if (d != null && d != 0) return d;
      }
    }
    return null;
  }

  Future<void> _callClient(String phone) async {
    final uri = Uri.parse('tel:$phone');
    if (await canLaunchUrl(uri)) await launchUrl(uri);
  }

  Future<void> _whatsappClient(String phone) async {
    String p = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (p.startsWith('0')) p = '233${p.substring(1)}';
    final uri = Uri.parse('https://wa.me/$p');
    if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _navigateToClient(Map m) async {
    final lat = _latOf(m);
    final lng = _lngOf(m);
    final addr = _clientLocation(m);
    Uri uri;
    if (lat != null && lng != null) {
      uri = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lng&travelmode=driving');
    } else if (addr.isNotEmpty) {
      uri = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=${Uri.encodeComponent(addr)}&travelmode=driving');
    } else {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Client location no dey.')));
      return;
    }
    if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  List<Map> get _filtered {
    List<Map> list;
    if (_seg == 0) {
      list = _offers;
    } else if (_seg == 1) {
      list = _offers.where((e) {
        final s = _normStatus(e);
        return ['pending', 'accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed'].contains(s);
      }).toList();
    } else {
      list = _offers.where((e) {
        final s = _normStatus(e);
        return ['completed', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'rejected', 'refund_requested', 'refund_approved', 'refund_paid', 'closed_no_rebook', 'rated'].contains(s);
      }).toList();
    }
    if (_recent) list = list.take(10).toList();
    if (_q.isNotEmpty) {
      list = list.where((e) => jsonEncode(e).toLowerCase().contains(_q.toLowerCase())).toList();
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filtered;
    final activeCount = _offers.where((e) => ['pending', 'accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed'].contains(_normStatus(e))).length;
    final histCount = _offers.where((e) => ['completed', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'rejected', 'refund_requested', 'refund_approved', 'refund_paid', 'closed_no_rebook', 'rated'].contains(_normStatus(e))).length;
    return Scaffold(
      backgroundColor: pinkLight,
      appBar: AppBar(
        backgroundColor: darkPink,
        title: const Text('My Job Offers', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _loadAll)],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            color: darkPink,
            child: Row(
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: Colors.white24,
                  backgroundImage: ownerPhoto.isNotEmpty ? NetworkImage(ownerPhoto) : null,
                  child: ownerPhoto.isEmpty ? const Icon(Icons.person, color: Colors.white) : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(ownerName.isEmpty ? 'Nurse' : ownerName, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18)),
                      const SizedBox(height: 2),
                      GestureDetector(onTap: _showMyRating, child: _myRatingBadge()),
                      Text(ownerEmail.isNotEmpty ? ownerEmail : 'Your live profile', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (_isBusy)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.all(12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.orange.shade100, borderRadius: BorderRadius.circular(12)),
              child: Text('LOCKED - BUSY with ${_activeBusyBooking?['__id']} - ${_activeBusyBooking != null ? _countdownText(_activeBusyBooking!) : ''}'),
            ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              onChanged: (v) => setState(() => _q = v),
              decoration: InputDecoration(
                hintText: 'Search my offers...',
                prefixIcon: const Icon(Icons.search, color: pinkPrimary),
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                _segBtn('All', 0, _offers.length),
                const SizedBox(width: 8),
                _segBtn('Active', 1, activeCount),
                const SizedBox(width: 8),
                _segBtn('History', 2, histCount),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.work_off_outlined, size: 56, color: pinkPrimary),
                        const SizedBox(height: 10),
                        const Text('No job offers yet.', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.black)),
                        const SizedBox(height: 12),
                        ElevatedButton(onPressed: _loadAll, style: ElevatedButton.styleFrom(backgroundColor: pinkPrimary), child: const Text('Refresh', style: TextStyle(color: Colors.white))),
                      ],
                    ),
                  )
                : ListView.builder(
                    itemCount: filtered.length,
                    itemBuilder: (context, i) {
                      return _buildCard(filtered[i]);
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _segBtn(String label, int idx, int count) {
    final sel = _seg == idx;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _seg = idx),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(color: sel ? darkPink : Colors.white, borderRadius: BorderRadius.circular(10), border: Border.all(color: pinkBorder)),
          child: Center(child: Text('$label ($count)', style: TextStyle(color: sel ? Colors.white : Colors.black, fontWeight: FontWeight.bold))),
        ),
      ),
    );
  }

  Widget _buildCard(Map o) {
    final cName = _clientName(o);
    final cPhoto = _clientPhoto(o);
    final cPhone = _clientPhone(o);
    final cLoc = _clientLocation(o);
    final statusRaw = (o['status'] ?? 'pending').toString();
    final status = _normStatus(o);
    final amount = (o['amount'] ?? o['price'] ?? o['total'] ?? '').toString();
    final started = _hasStarted(o);
    final finished = _isPeriodFinished(o);
    final progress = _progressOf(o);
    return Card(
      color: Colors.white,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: pinkBorder)),
      child: InkWell(
        onTap: () => _showDetail(o),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(radius: 26, backgroundColor: pinkChip, backgroundImage: cPhoto.isNotEmpty ? NetworkImage(cPhoto) : null, child: cPhoto.isEmpty ? const Icon(Icons.person, color: darkPink) : null),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(cName == 'Client' ? 'Booking ${o['__id']}' : cName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                        Text('Booking - ${o['__id'] ?? ''}', style: const TextStyle(color: Colors.black54, fontSize: 12)),
                      ],
                    ),
                  ),
                  Chip(label: Text(status.toUpperCase(), style: const TextStyle(fontSize: 10, color: Colors.white)), backgroundColor: pinkPrimary),
                ],
              ),
              const SizedBox(height: 8),
              if (cPhone.isNotEmpty) Text('Phone: $cPhone'),
              if (cLoc.isNotEmpty) Text('Location: $cLoc'),
              if (amount.isNotEmpty && amount != '0') Text('GHS $amount - Cash to Nurse'),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: started ? Colors.blue.shade50 : Colors.grey.shade100, borderRadius: BorderRadius.circular(10)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(started ? _countdownText(o) : 'Not Started - ${_durationText(o)}', style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(value: progress, backgroundColor: Colors.white, color: pinkPrimary, minHeight: 8),
                    const SizedBox(height: 4),
                    Text(_periodText(o), style: const TextStyle(fontSize: 11, color: Colors.black54)),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              if (status == 'pending')
                Row(children: [
                  Expanded(child: ElevatedButton(onPressed: () => _acceptBooking(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept', style: TextStyle(color: Colors.white)))),
                  const SizedBox(width: 8),
                  Expanded(child: ElevatedButton(onPressed: () => _rejectBooking(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject', style: TextStyle(color: Colors.white)))),
                ]),
              if (status == 'accepted')
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(onPressed: () => _onTheWay(o), icon: const Icon(Icons.directions_car), label: const Text('ON THE WAY'), style: ElevatedButton.styleFrom(backgroundColor: darkPink, foregroundColor: Colors.white)),
                ),
              if (status == 'on_the_way')
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(onPressed: () => _arrived(o), icon: const Icon(Icons.location_on), label: const Text('ARRIVED AT CLIENT HOUSE'), style: ElevatedButton.styleFrom(backgroundColor: darkPink, foregroundColor: Colors.white)),
                ),
              if (status == 'arrived')
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(onPressed: () => _startWork(o), icon: const Icon(Icons.play_arrow), label: const Text('START WORK - I am at Client House'), style: ElevatedButton.styleFrom(backgroundColor: darkPink, foregroundColor: Colors.white)),
                ),
              if (status == 'in_progress')
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(onPressed: finished ? () => _markCompleted(o) : null, icon: const Icon(Icons.check_circle), label: Text(finished ? 'Work Completed' : _countdownText(o)), style: ElevatedButton.styleFrom(backgroundColor: finished ? darkPink : Colors.grey, foregroundColor: Colors.white)),
                ),
              if (status == 'work_done_by_nurse')
                Container(width: double.infinity, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.purple.shade50, borderRadius: BorderRadius.circular(8)), child: const Text('Waiting for Client to confirm Cash Payment.', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
              if (status == 'cash_confirmed' || status == 'completed')
                Container(width: double.infinity, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.teal.shade50, borderRadius: BorderRadius.circular(8)), child: const Text('COMPLETED - Cash Paid - Nurse FREE', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Colors.teal))),
            ],
          ),
        ),
      ),
    );
  }

  void _showDetail(Map o) {
    final cName = _clientName(o);
    final cPhoto = _clientPhoto(o);
    final cPhone = _clientPhone(o);
    final cLoc = _clientLocation(o);
    final status = _normStatus(o);
    final amount = (o['amount'] ?? o['price'] ?? o['total'] ?? '').toString();
    final started = _hasStarted(o);
    final finished = _isPeriodFinished(o);
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(cName, style: const TextStyle(color: darkPink, fontWeight: FontWeight.bold)),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (cPhoto.isNotEmpty) Center(child: CircleAvatar(radius: 40, backgroundImage: NetworkImage(cPhoto))),
              const SizedBox(height: 10),
              Text('Booking ID: ${o['__id'] ?? ''}'),
              Text('Status: ${status.toUpperCase()}'),
              if (cPhone.isNotEmpty) Text('Client Number: $cPhone'),
              if (cLoc.isNotEmpty) Text('Location: $cLoc'),
              if (amount.isNotEmpty) Text('Amount: GHS $amount - Cash'),
              const SizedBox(height: 10),
              Text('Timer: ${_countdownText(o)}'),
              Text(_periodText(o)),
              Text('Duration: ${_durationText(o)}'),
              const SizedBox(height: 14),
              if (status == 'pending')
                Row(children: [
                  Expanded(child: ElevatedButton(onPressed: () { Navigator.pop(context); _acceptBooking(o); }, style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept', style: TextStyle(color: Colors.white)))),
                  const SizedBox(width: 8),
                  Expanded(child: ElevatedButton(onPressed: () { Navigator.pop(context); _rejectBooking(o); }, style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject', style: TextStyle(color: Colors.white)))),
                ]),
              if (status == 'accepted')
                SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: () { Navigator.pop(context); _onTheWay(o); }, icon: const Icon(Icons.directions_car), label: const Text('ON THE WAY'), style: ElevatedButton.styleFrom(backgroundColor: darkPink, foregroundColor: Colors.white))),
              if (status == 'on_the_way')
                SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: () { Navigator.pop(context); _arrived(o); }, icon: const Icon(Icons.location_on), label: const Text('ARRIVED'), style: ElevatedButton.styleFrom(backgroundColor: darkPink, foregroundColor: Colors.white))),
              if (status == 'arrived')
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(onPressed: () {
                    Navigator.pop(context);
                    _startWork(o);
                  }, icon: const Icon(Icons.play_arrow), label: const Text('START WORK'), style: ElevatedButton.styleFrom(backgroundColor: darkPink, foregroundColor: Colors.white)),
                ),
              if (status == 'in_progress')
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(onPressed: finished ? () {
                    Navigator.pop(context);
                    _markCompleted(o);
                  } : null, child: Text(finished ? 'Work Completed' : 'Period Not Finished')),
                ),
              if (status == 'work_done_by_nurse')
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(onPressed: () {
                    Navigator.pop(context);
                    _clientConfirmCash(o);
                  }, style: ElevatedButton.styleFrom(backgroundColor: Colors.teal), child: Text('Client: I Have Paid Cash GHS $amount', style: const TextStyle(color: Colors.white))),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: ElevatedButton.icon(onPressed: cPhone.isNotEmpty ? () => _callClient(cPhone) : null, icon: const Icon(Icons.call), label: const Text('Call'), style: ElevatedButton.styleFrom(backgroundColor: Colors.green, foregroundColor: Colors.white))),
                  const SizedBox(width: 8),
                  Expanded(child: ElevatedButton.icon(onPressed: cPhone.isNotEmpty ? () => _whatsappClient(cPhone) : null, icon: const Icon(Icons.chat), label: const Text('WhatsApp'), style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF25D366), foregroundColor: Colors.white))),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(onPressed: () => _navigateToClient(o), icon: const Icon(Icons.navigation), label: const Text('Navigate to Client Home'), style: ElevatedButton.styleFrom(backgroundColor: darkPink, foregroundColor: Colors.white)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        ],
      ),
    );
  }
}
