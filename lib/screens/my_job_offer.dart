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

class _MyJobOfferPageState extends State<MyJobOfferScreen> with SingleTickerProviderStateMixin {
  late TabController _tab;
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
  String ownerPhoto = '';
  String ownerEmail = '';
  String ownerPhone = '';
  String ownerUid = '';
  bool _ownerLoading = true;

  StreamSubscription<User?>? _authSub;
  StreamSubscription? _ownerFsSub;
  StreamSubscription? _ownerRtSub;
  StreamSubscription? _ownerFsUsersSub;
  StreamSubscription? _liveFsSub;
  StreamSubscription? _liveRtSub;
  StreamSubscription? _liveRtJobsSub;
  Timer? _countdownTimer; // LIVE MONITORING

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 2, vsync: this);
    _loadCachedOwner();
    _loadCachedBookings();
    _loadAll();
    _startLiveLists();
    // LIVE COUNTDOWN - refresh every 1 sec when work dey run
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _offers.any((o) => _normStatus(o) == 'in_progress')) setState(() {});
    });
    final u = FirebaseAuth.instance.currentUser;
    if (u != null) { ownerUid = u.uid; _startOwnerLive(u.uid); }
    _authSub = FirebaseAuth.instance.authStateChanges().listen((u) {
      if (u != null) { ownerUid = u.uid; _startOwnerLive(u.uid); }
      _loadAll();
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _authSub?.cancel(); _ownerFsSub?.cancel(); _ownerRtSub?.cancel(); _ownerFsUsersSub?.cancel();
    _liveFsSub?.cancel(); _liveRtSub?.cancel(); _liveRtJobsSub?.cancel();
    _tab.dispose();
    super.dispose();
  }

  Future<void> _loadCachedOwner() async {
    final p = await SharedPreferences.getInstance();
    final n = p.getString('nurseName') ?? '';
    final ph = p.getString('nursePhotoURL') ?? '';
    final em = p.getString('nurseEmail') ?? '';
    final phn = p.getString('nursePhone') ?? '';
    if (n.isNotEmpty || ph.isNotEmpty) {
      if (mounted) setState(() {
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
    for (final k in ['fullName', 'name', 'displayName', 'nurseName', 'firstName', 'username']) {
      final v = d[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    final f = (d['firstName'] ?? '').toString().trim();
    final l = (d['lastName'] ?? '').toString().trim();
    if (f.isNotEmpty || l.isNotEmpty) return '$f $l'.trim();
    return '';
  }

  String _pickPhoto(Map d) {
    for (final k in ['photoUrl', 'photoURL', 'profilePhoto', 'profileImage', 'avatar', 'imageUrl', 'photo', 'profilePic']) {
      final v = d[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    return '';
  }

  void _applyOwner(Map d) {
    final n = _pickName(d);
    final pp = _pickPhoto(d);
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

  void _startOwnerLive(String uid) {
    _ownerFsSub?.cancel(); _ownerRtSub?.cancel(); _ownerFsUsersSub?.cancel();
    if (uid.isEmpty) return;
    _ownerFsSub = FirebaseFirestore.instance.collection('nurses').doc(uid).snapshots().listen((doc) {
      if (doc.exists && doc.data() != null) _applyOwner(doc.data()!);
    });
    _ownerFsUsersSub = FirebaseFirestore.instance.collection('users').doc(uid).snapshots().listen((doc) {
      if (doc.exists && doc.data() != null) _applyOwner(doc.data()!);
    });
    _ownerRtSub = FirebaseDatabase.instance.ref('nurses/$uid').onValue.listen((e) {
      if (e.snapshot.exists && e.snapshot.value is Map) _applyOwner(Map<String, dynamic>.from(e.snapshot.value as Map));
    });
    final au = FirebaseAuth.instance.currentUser;
    if (au != null) _applyOwner({'fullName': au.displayName ?? '', 'photoUrl': au.photoURL ?? '', 'email': au.email ?? '', 'phone': au.phoneNumber ?? ''});
  }

  Future<void> _loadAll() async {
    if (_busy) return;
    setState(() => _busy = true);
    try { await _getAllIdentities(); } catch (_) {}
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _getAllIdentities() async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isNotEmpty) { ownerUid = uid; _startOwnerLive(uid); }
    List<Map<String, dynamic>> rtBooked = [];
    List<Map<String, dynamic>> rtOffers = [];
    try {
      final db = FirebaseDatabase.instance;
      final results = await Future.wait([db.ref('bookings').get(), db.ref('job_offers').get(), db.ref('jobOffers').get()]);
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
              m['bookingId'] ??= m['__id'];
              if (m['__col'] == 'bookings') { rtBooked.add(m); } else { rtOffers.add(m); }
            }
          }
        } else if (val is List) {
          for (int i = 0; i < val.length; i++) {
            final v = val[i];
            if (v is Map) {
              final m = Map<String, dynamic>.from(v);
              m['__id'] = m['bookingId']?.toString() ?? m['id']?.toString() ?? i.toString();
              m['__col'] = 'bookings'; m['__source'] = 'rtdb';
              rtBooked.add(m);
            }
          }
        }
      }
    } catch (_) {}
    _allBooked = rtBooked; _allOffers = rtOffers; _rebuildLists();
    try {
      final fs = FirebaseFirestore.instance;
      final snaps = await Future.wait([
        fs.collection('job_offers').limit(100).get().catchError((e) => null),
        fs.collection('jobOffers').limit(100).get().catchError((e) => null),
        fs.collection('bookings').limit(100).get().catchError((e) => null),
      ]);
      List<Map<String, dynamic>> fsOffers = [];
      List<Map<String, dynamic>> fsBooked = [];
      for (final s in snaps) {
        if (s == null) continue;
        for (final d in s.docs) {
          final m = Map<String, dynamic>.from(d.data() as Map);
          m['__id'] = d.id; m['__col'] = d.reference.parent.id; m['__source'] = 'firestore';
          if (m['__col'] == 'bookings') { fsBooked.add(m); } else { fsOffers.add(m); }
        }
      }
      Map<String, Map<String, dynamic>> seen = {};
      for (final m in [..._allOffers, ...fsOffers, ..._allBooked, ...fsBooked]) seen['${m['__source']}_${m['__col']}_${m['__id']}'] = m;
      final merged = seen.values.toList();
      _allOffers = merged.where((m) => m['__col'] != 'bookings').toList();
      _allBooked = merged.where((m) => m['__col'] == 'bookings').toList();
      _rebuildLists();
    } catch (_) {}
  }

  void _startLiveLists() {
    try { _liveFsSub = FirebaseFirestore.instance.collection('bookings').snapshots().listen((_) => _getAllIdentities()); } catch (_) {}
    try { _liveRtSub = FirebaseDatabase.instance.ref('bookings').onValue.listen((_) => _getAllIdentities()); } catch (_) {}
    try { _liveRtJobsSub = FirebaseDatabase.instance.ref('job_offers').onValue.listen((_) => _getAllIdentities()); } catch (_) {}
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
    addVal(m['nurseId']); addVal(m['nurseUid']); addVal(m['assignedNurseId']); addVal(m['nurseUID']); addVal(m['selectedNurseId']);
    addVal(m['nurseEmail']); addVal(m['nurse_email']); addVal(m['ownerId']);
    addVal(m['nurseName']); addVal(m['nurse']); addVal(m['nurse_name']); addVal(m['assignedNurse']); addVal(m['selectedNurse']); addVal(m['nurseFullName']);
    addVal(m['nursePhone']); addVal(m['nurse_phone']);
    if (m['nurse'] is Map) { final nm = Map<String, dynamic>.from(m['nurse'] as Map); addVal(nm['id']); addVal(nm['uid']); addVal(nm['email']); addVal(nm['name']); addVal(nm['fullName']); }
    if (m['nurseData'] is Map) { final nm = Map<String, dynamic>.from(m['nurseData'] as Map); addVal(nm['id']); addVal(nm['uid']); addVal(nm['email']); addVal(nm['name']); addVal(nm['fullName']); }
    if (m['selectedNurse'] is Map) { final nm = Map<String, dynamic>.from(m['selectedNurse'] as Map); addVal(nm['id']); addVal(nm['uid']); addVal(nm['email']); addVal(nm['name']); addVal(nm['fullName']); }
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
      final hasNurse = (m['nurseId'] ?? m['nurseUid'] ?? m['nurseName'] ?? m['nurse'] ?? m['selectedNurseId'] ?? '').toString().trim().isNotEmpty;
      if ((col == 'job_offers' || col == 'jobOffers' || col == 'jobs') && !hasNurse && (status == 'open' || status == 'available' || status == '')) return true;
      return false;
    }).toList();
    _offers = [...myOffers, ...myBooked];
    _offers.sort((a, b) => _timeOf(b).compareTo(_timeOf(a)));
    _saveCachedBookings();
    if (mounted) setState(() {});
  }

  int _timeOf(Map m) {
    final v = m['createdAt'] ?? m['timestamp'] ?? m['date'] ?? m['created_at'] ?? 0;
    if (v is Timestamp) return v.millisecondsSinceEpoch;
    if (v is int) return v;
    if (v is double) return v.toInt();
    if (v is String) { final p = int.tryParse(v); if (p != null) return p; final dt = DateTime.tryParse(v); if (dt != null) return dt.millisecondsSinceEpoch; return 0; }
    return 0;
  }

  String _normStatus(Map m) => (m['status'] ?? '').toString().toLowerCase().trim();

  // ---------- TIME / PERIOD LOGIC - START WORK IS THE TRIGGER ----------
  int _parseTime(dynamic v) {
    if (v == null) return 0;
    if (v is Timestamp) return v.millisecondsSinceEpoch;
    if (v is int) return v < 10000000000 ? v * 1000 : v;
    if (v is double) return v.toInt();
    if (v is String) {
      final p = int.tryParse(v);
      if (p != null) return p < 10000000000 ? p * 1000 : p;
      final dt = DateTime.tryParse(v);
      if (dt != null) return dt.millisecondsSinceEpoch;
      return 0;
    }
    return 0;
  }

  double _durationHoursOf(Map m) {
    if (m['durationHours'] != null) return double.tryParse(m['durationHours'].toString()) ?? 0;
    if (m['duration'] != null) {
      final d = m['duration'].toString().toLowerCase();
      final num = double.tryParse(d.replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0;
      if (d.contains('day')) return num * 24;
      if (d.contains('min')) return num / 60;
      if (d.contains('week')) return num * 24 * 7;
      return num;
    }
    if (m['periodHours'] != null) return double.tryParse(m['periodHours'].toString()) ?? 0;
    if (m['hours'] != null) return double.tryParse(m['hours'].toString()) ?? 0;
    if (m['days'] != null) return (double.tryParse(m['days'].toString()) ?? 0) * 24;
    return 24; // default 1 day
  }

  String _durationText(Map m) {
    final h = _durationHoursOf(m);
    if (h >= 24 && h % 24 == 0) return '${(h / 24).toInt()} Day${h == 24 ? '' : 's'}';
    if (h < 1) return '${(h * 60).toInt()} mins';
    return '${h.toInt()} Hours';
  }

  // WORK START TIME - ONLY SET WHEN NURSE TAPS START WORK AT CLIENT HOUSE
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
    final h = _durationHoursOf(m);
    return start + (h * 3600 * 1000).toInt();
  }

  bool _hasStarted(Map m) => _workStartOf(m) > 0;

  bool _isPeriodFinished(Map m) {
    if (!_hasStarted(m)) return false;
    final end = _workEndOf(m);
    if (end == 0) return false;
    return DateTime.now().millisecondsSinceEpoch >= end;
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
    final end = _workEndOf(m);
    final remain = end - DateTime.now().millisecondsSinceEpoch;
    if (remain <= 0) return '00:00:00 - FINISHED';
    final h = remain ~/ 3600000;
    final min = (remain % 3600000) ~/ 60000;
    final sec = (remain % 60000) ~/ 1000;
    return '${h.toString().padLeft(2,'0')}:${min.toString().padLeft(2,'0')}:${sec.toString().padLeft(2,'0')} left';
  }

  String _periodText(Map m) {
    if (!_hasStarted(m)) return 'Period: ${_durationText(m)} - Tap START WORK at client house to begin counting';
    final s = DateTime.fromMillisecondsSinceEpoch(_workStartOf(m));
    final e = DateTime.fromMillisecondsSinceEpoch(_workEndOf(m));
    return 'Started: ${s.day}/${s.month} ${s.hour}:${s.minute.toString().padLeft(2,'0')} → Ends: ${e.day}/${e.month} ${e.hour}:${e.minute.toString().padLeft(2,'0')}';
  }

  Map<String, dynamic>? get _activeBusyBooking {
    for (final o in _offers) {
      final s = _normStatus(o);
      if ((s == 'accepted' || s == 'active' || s == 'in_progress' || s == 'confirmed' || s == 'work_completed') && !_isPeriodFinished(o) && s != 'completed' && s != 'cancelled') {
        // If accepted but not started yet, still busy - e don accept, e must go
        // If in_progress, busy until period finish
        return o;
      }
    }
    return null;
  }

  bool get _isBusy => _activeBusyBooking != null;

  // ---------- STATUS UPDATE ----------
  Future<void> _updateBookingStatus(Map o, String newStatus, {Map<String, dynamic>? extra}) async {
    final id = (o['__id'] ?? o['bookingId'] ?? '').toString();
    if (id.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final payload = <String, dynamic>{'status': newStatus, 'updatedAt': now, if (extra != null) ...extra};
    try { await FirebaseDatabase.instance.ref('bookings/$id').update(payload); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('bookings').doc(id).set(payload, SetOptions(merge: true)); } catch (_) {}
    final idx = _offers.indexWhere((e) => (e['__id'] ?? '') == id);
    if (idx >= 0) { setState(() { _offers[idx]['status'] = newStatus; if (extra != null) _offers[idx].addAll(extra); }); }
    _loadAll();
  }

  Future<void> _acceptBooking(Map o) async {
    if (_isBusy && (_activeBusyBooking?['__id'] != o['__id'])) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('You are BUSY with ${_activeBusyBooking?['__id']}. Finish it or client must cancel before you take new one.')));
      return;
    }
    await _updateBookingStatus(o, 'accepted', extra: {'acceptedAt': DateTime.now().millisecondsSinceEpoch});
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Booking Accepted. Go to client house, then tap START WORK.')));
  }

  // ⭐ START WORK - NURSE AT CLIENT HOUSE
  Future<void> _startWork(Map o) async {
    if (_hasStarted(o)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Work already started. Timer dey run.')));
      return;
    }
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Start Work?'),
      content: Text('You dey for client house now?\n\nOnce you tap START, system go start counting ${_durationText(o)} from NOW. You cannot pause am.\n\nBooking: ${o['__id']}'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not yet')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: darkPink), child: const Text('Yes, Start Work Now', style: TextStyle(color: Colors.white)))],
    ));
    if (confirm != true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final end = now + (_durationHoursOf(o) * 3600 * 1000).toInt();
    await _updateBookingStatus(o, 'in_progress', extra: {
      'workStartTime': now,
      'workStartedAt': now,
      'actualStartTime': now,
      'startWorkAt': now,
      'startedAt': now,
      'workEndTime': end,
      'endTime': end,
      'workStatus': 'in_progress',
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Work Started! Timer dey run for ${_durationText(o)}. Ends at ${DateTime.fromMillisecondsSinceEpoch(end)}')));
  }

  Future<void> _markWorkCompleted(Map o) async {
    if (!_hasStarted(o)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('You never start work yet. Tap START WORK at client house first.')));
      return;
    }
    if (!_isPeriodFinished(o)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Period not finished yet. ${_countdownText(o)}. Wait until timer finish.')));
      return;
    }
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Work Completed?'),
      content: Text('Confirm say you don finish work for ${o['__id']}? Client go need to confirm cash payment after.'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: darkPink), child: const Text('Yes, Completed', style: TextStyle(color: Colors.white)))],
    ));
    if (confirm != true) return;
    await _updateBookingStatus(o, 'work_completed', extra: {'workCompletedAt': DateTime.now().millisecondsSinceEpoch, 'paymentStatus': 'awaiting_client_confirmation', 'paymentMethod': 'cash'});
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Marked Work Completed. Waiting for client to confirm cash payment.')));
  }

  Future<void> _clientConfirmCashPaid(Map o) async {
    if (!_hasStarted(o)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Work never start yet.')));
      return;
    }
    if (!_isPeriodFinished(o)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Cannot confirm payment yet. Period not finished. ${_countdownText(o)}')));
      return;
    }
    if (_normStatus(o) != 'work_completed') {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Nurse must mark Work Completed first before you confirm cash payment.')));
      return;
    }
    await _updateBookingStatus(o, 'completed', extra: {'paymentStatus': 'paid_cash', 'paidAt': DateTime.now().millisecondsSinceEpoch, 'paymentConfirmedBy': 'client', 'completedAt': DateTime.now().millisecondsSinceEpoch});
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Cash Payment Confirmed. Booking Completed. Nurse is now FREE.')));
  }

  // ---------- CLIENT HELPERS ----------
  String _clientName(Map m) {
    for (final k in ['clientName', 'clientFullName', 'client', 'client_name', 'customerName', 'patientName', 'userName', 'bookedByName', 'title']) {
      final v = m[k];
      if (v != null && v.toString().trim().isNotEmpty && v.toString().toLowerCase() != 'client') return v.toString().trim();
    }
    if (m['client'] is Map) { final c = Map<String, dynamic>.from(m['client'] as Map); for (final k in ['name', 'fullName', 'displayName']) { if (c[k] != null && c[k].toString().trim().isNotEmpty) return c[k].toString().trim(); } }
    if (m['clientData'] is Map) { final c = Map<String, dynamic>.from(m['clientData'] as Map); for (final k in ['name', 'fullName', 'displayName']) { if (c[k] != null && c[k].toString().trim().isNotEmpty) return c[k].toString().trim(); } }
    return 'Client';
  }

  String _clientPhoto(Map m) {
    for (final k in ['clientPhoto', 'clientPhotoUrl', 'client_photo', 'clientImage', 'customerPhoto', 'patientPhoto', 'userPhoto', 'photoUrl', 'clientAvatar']) {
      final v = m[k]; if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    if (m['client'] is Map) { final c = Map<String, dynamic>.from(m['client'] as Map); for (final k in ['photoUrl', 'photoURL', 'photo', 'profilePhoto', 'avatar']) { if (c[k] != null && c[k].toString().trim().isNotEmpty) return c[k].toString().trim(); } }
    if (m['clientData'] is Map) { final c = Map<String, dynamic>.from(m['clientData'] as Map); for (final k in ['photoUrl', 'photoURL', 'photo', 'profilePhoto', 'avatar']) { if (c[k] != null && c[k].toString().trim().isNotEmpty) return c[k].toString().trim(); } }
    return '';
  }

  String _clientPhone(Map m) {
    for (final k in ['clientPhone', 'client_phone', 'clientNumber', 'customerPhone', 'patientPhone', 'userPhone', 'phone', 'phoneNumber', 'contact', 'contactNumber']) {
      final v = m[k]; if (v != null && v.toString().trim().isNotEmpty && v.toString().toLowerCase() != 'n/a') return v.toString().trim();
    }
    if (m['client'] is Map) { final c = Map<String, dynamic>.from(m['client'] as Map); for (final k in ['phone', 'phoneNumber', 'contact']) { if (c[k] != null && c[k].toString().trim().isNotEmpty) return c[k].toString().trim(); } }
    if (m['clientData'] is Map) { final c = Map<String, dynamic>.from(m['clientData'] as Map); for (final k in ['phone', 'phoneNumber', 'contact']) { if (c[k] != null && c[k].toString().trim().isNotEmpty) return c[k].toString().trim(); } }
    return '';
  }

  String _clientLocation(Map m) {
    for (final k in ['location', 'address', 'clientAddress', 'clientLocation', 'homeAddress', 'pickupAddress', 'destination', 'place']) {
      final v = m[k]; if (v != null && v.toString().trim().isNotEmpty && v.toString().toLowerCase() != 'n/a') return v.toString().trim();
    }
    if (m['location'] is Map) { final l = Map<String, dynamic>.from(m['location'] as Map); if (l['address'] != null && l['address'].toString().trim().isNotEmpty) return l['address'].toString().trim(); }
    return '';
  }

  double? _latOf(Map m) {
    for (final k in ['lat', 'latitude', 'clientLat', 'clientLatitude', 'destLat']) { final v = m[k]; if (v != null) { final d = double.tryParse(v.toString()); if (d != null && d != 0) return d; } }
    if (m['location'] is Map) { final l = Map<String, dynamic>.from(m['location'] as Map); final d = double.tryParse((l['lat'] ?? l['latitude'] ?? '').toString()); if (d != null && d != 0) return d; }
    return null;
  }

  double? _lngOf(Map m) {
    for (final k in ['lng', 'lon', 'longitude', 'clientLng', 'clientLongitude', 'destLng']) { final v = m[k]; if (v != null) { final d = double.tryParse(v.toString()); if (d != null && d != 0) return d; } }
    if (m['location'] is Map) { final l = Map<String, dynamic>.from(m['location'] as Map); final d = double.tryParse((l['lng'] ?? l['lon'] ?? l['longitude'] ?? '').toString()); if (d != null && d != 0) return d; }
    return null;
  }

  Future<void> _callClient(String phone) async { final uri = Uri.parse('tel:$phone'); if (await canLaunchUrl(uri)) await launchUrl(uri); }
  Future<void> _whatsappClient(String phone) async { String p = phone.replaceAll(RegExp(r'[^0-9]'), ''); if (p.startsWith('0')) p = '233${p.substring(1)}'; final uri = Uri.parse('https://wa.me/$p'); if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication); }
  Future<void> _navigateToClient(Map m) async {
    final lat = _latOf(m); final lng = _lngOf(m); final addr = _clientLocation(m);
    Uri uri;
    if (lat != null && lng != null) uri = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lng&travelmode=driving');
    else if (addr.isNotEmpty) uri = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=${Uri.encodeComponent(addr)}&travelmode=driving');
    else { if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Client location no dey for this booking.'))); return; }
    if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  List<Map> get _filtered {
    var list = _seg == 0 ? _offers : _seg == 1 ? _offers.where((e) { final s = _normStatus(e); return s == 'pending' || s == 'accepted' || s == 'active' || s == 'in_progress' || s == 'confirmed' || s == 'work_completed'; }).toList() : _offers.where((e) { final s = _normStatus(e); return s == 'completed' || s == 'cancelled' || s == 'done' || s == 'rejected'; }).toList();
    if (_recent) list = list.take(10).toList();
    if (_q.isNotEmpty) list = list.where((e) => jsonEncode(e).toLowerCase().contains(_q.toLowerCase())).toList();
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filtered;
    final activeCount = _offers.where((e) => ['pending', 'accepted', 'active', 'in_progress', 'confirmed', 'work_completed'].contains(_normStatus(e))).length;
    final histCount = _offers.where((e) => ['completed', 'cancelled', 'done', 'rejected'].contains(_normStatus(e))).length;
    return Scaffold(
      backgroundColor: pinkLight,
      appBar: AppBar(backgroundColor: darkPink, title: const Text('My Job Offers', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), iconTheme: const IconThemeData(color: Colors.white), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _loadAll)]),
      body: Column(children: [
        Container(width: double.infinity, padding: const EdgeInsets.all(14), decoration: const BoxDecoration(color: darkPink, borderRadius: BorderRadius.only(bottomLeft: Radius.circular(18), bottomRight: Radius.circular(18))), child: Row(children: [
          CircleAvatar(radius: 26, backgroundColor: Colors.white24, backgroundImage: ownerPhoto.isNotEmpty ? NetworkImage(ownerPhoto) : null, onBackgroundImageError: (_, __) {}, child: ownerPhoto.isEmpty ? (_ownerLoading ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.person, color: Colors.white, size: 28)) : null),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(ownerName.isEmpty ? (_ownerLoading ? 'Loading...' : 'Nurse') : ownerName, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18), maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 2),
            Text(ownerEmail.isNotEmpty ? ownerEmail : 'Your live profile • Owner of this page', style: const TextStyle(color: Colors.white70, fontSize: 12), maxLines: 1, overflow: TextOverflow.ellipsis),
            if (ownerPhone.isNotEmpty) Text(ownerPhone, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ])),
          if (_ownerLoading) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
        ])),
        if (_isBusy) Container(width: double.infinity, margin: const EdgeInsets.all(12), padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.orange.shade100, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.orange)), child: Row(children: [
          const Icon(Icons.lock, color: Colors.orange),
          const SizedBox(width: 8),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('🔒 YOU ARE BUSY', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.black)),
            Text('Booking ${_activeBusyBooking?['__id']} - ${_activeBusyBooking != null ? _countdownText(_activeBusyBooking!) : ''}', style: const TextStyle(fontSize: 12)),
            const Text('No one can book you until you finish it or client cancels it.', style: TextStyle(fontSize: 12, color: Colors.black54)),
          ])),
        ])),
        if (!_isBusy && _offers.isNotEmpty) Container(width: double.infinity, margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6), padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.green.shade50, borderRadius: BorderRadius.circular(10), border: Border.all(color: Colors.green.shade200)), child: const Row(children: [Icon(Icons.check_circle, color: Colors.green, size: 18), SizedBox(width: 6), Text('✅ You are FREE - Available for new bookings', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.green))])),
        Padding(padding: const EdgeInsets.all(12), child: TextField(onChanged: (v) => setState(() => _q = v), decoration: InputDecoration(hintText: 'Search my offers...', prefixIcon: const Icon(Icons.search, color: pinkPrimary), filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none)))),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(children: [_segBtn('All', 0, _offers.length), const SizedBox(width: 8), _segBtn('Active', 1, activeCount), const SizedBox(width: 8), _segBtn('History', 2, histCount)])),
        const SizedBox(height: 10),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(children: [FilterChip(label: const Text('Show Recent 10'), selected: _recent, onSelected: (v) => setState(() => _recent = v), selectedColor: pinkChip, checkmarkColor: darkPink, backgroundColor: Colors.white, labelStyle: TextStyle(color: _recent ? darkPink : Colors.black87, fontWeight: FontWeight.bold)), const Spacer(), Text('${filtered.length} found', style: const TextStyle(color: Colors.black54))])),
        const SizedBox(height: 8),
        Expanded(child: _busy && _offers.isEmpty ? const Center(child: CircularProgressIndicator(color: pinkPrimary)) : filtered.isEmpty ? Center(child: Padding(padding: const EdgeInsets.all(20), child: Column(mainAxisSize: MainAxisSize.min, children: [const Icon(Icons.work_off_outlined, size: 56, color: pinkPrimary), const SizedBox(height: 10), const Text('No job offers yet.', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.black, fontSize: 16)), const SizedBox(height: 4), Text(_recent ? 'No recent offers in last 10.' : 'When a client selects you, it will appear here live - only for you.', textAlign: TextAlign.center, style: const TextStyle(color: Colors.black54)), const SizedBox(height: 12), ElevatedButton.icon(onPressed: _loadAll, icon: const Icon(Icons.refresh), label: const Text('Refresh'), style: ElevatedButton.styleFrom(backgroundColor: pinkPrimary, foregroundColor: Colors.white))])))
        : ListView.builder(itemCount: filtered.length, itemBuilder: (context, i) {
          final o = filtered[i];
          final isBooking = o['__col'] == 'bookings';
          final cName = _clientName(o);
          final cPhoto = _clientPhoto(o);
          final cPhone = _clientPhone(o);
          final cLoc = _clientLocation(o);
          final statusRaw = (o['status'] ?? 'pending').toString();
          final status = _normStatus(o);
          final amount = (o['amount'] ?? o['price'] ?? o['total'] ?? o['totalAmount'] ?? '').toString();
          final payment = (o['paymentStatus'] ?? '').toString();
          final started = _hasStarted(o);
          final finished = _isPeriodFinished(o);
          final progress = _progressOf(o);
          return Card(color: Colors.white, margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: pinkBorder)), child: InkWell(onTap: () => _showDetail(o), child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              CircleAvatar(radius: 26, backgroundColor: pinkChip, backgroundImage: cPhoto.isNotEmpty ? NetworkImage(cPhoto) : null, onBackgroundImageError: (_, __) {}, child: cPhoto.isEmpty ? const Icon(Icons.person, color: darkPink) : null),
              const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(cName == 'Client' ? 'Booking ${o['__id']}' : cName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                Text(isBooking ? 'Booking • ${o['__id'] ?? ''}' : 'Job Offer • ${o['__id'] ?? ''}', style: const TextStyle(color: Colors.black54, fontSize: 12)),
              ])),
              Chip(label: Text(statusRaw.toUpperCase(), style: const TextStyle(fontSize: 10, color: Colors.white)), backgroundColor: status == 'pending' ? Colors.orange : status == 'accepted' ? Colors.blue : status == 'in_progress' ? Colors.green : status == 'work_completed' ? Colors.purple : status == 'completed' ? Colors.teal : status == 'cancelled' ? Colors.red : pinkPrimary),
            ]),
            const SizedBox(height: 8),
            if (cPhone.isNotEmpty) Text('📞 $cPhone'),
            if (cLoc.isNotEmpty) Text('📍 $cLoc', maxLines: 1, overflow: TextOverflow.ellipsis),
            if (amount.isNotEmpty && amount != '0') Text('💰 GHS $amount • Cash to Nurse'),
            const SizedBox(height: 8),
            // LIVE TIMER BOX
            Container(width: double.infinity, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: started ? (finished ? Colors.green.shade50 : Colors.blue.shade50) : Colors.grey.shade100, borderRadius: BorderRadius.circular(10)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(started ? Icons.timer : Icons.play_circle, size: 18, color: started ? Colors.green : Colors.grey),
                const SizedBox(width: 6),
                Expanded(child: Text(started ? _countdownText(o) : 'Not Started - ${_durationText(o)}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15))),
                if (started) Text('${(progress * 100).toInt()}%', style: const TextStyle(fontWeight: FontWeight.bold)),
              ]),
              const SizedBox(height: 6),
              ClipRRect(borderRadius: BorderRadius.circular(10), child: LinearProgressIndicator(value: progress, backgroundColor: Colors.white, color: finished ? Colors.green : pinkPrimary, minHeight: 8)),
              const SizedBox(height: 4),
              Text(_periodText(o), style: const TextStyle(fontSize: 11, color: Colors.black54)),
            ])),
            if (payment.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text('Payment: $payment', style: const TextStyle(fontSize: 12, color: Colors.black54))),
            const SizedBox(height: 10),
            if (status == 'pending') Row(children: [Expanded(child: ElevatedButton(onPressed: () => _acceptBooking(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept', style: TextStyle(color: Colors.white))))]),
            // ACCEPTED BUT NOT STARTED - SHOW START WORK
            if (status == 'accepted' || status == 'confirmed') Row(children: [Expanded(child: ElevatedButton.icon(onPressed: () => _startWork(o), icon: const Icon(Icons.play_arrow), label: const Text('▶ START WORK - I am at Client House'), style: ElevatedButton.styleFrom(backgroundColor: darkPink, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 12))))]),
            if (status == 'in_progress') Row(children: [
              Expanded(child: ElevatedButton.icon(onPressed: finished ? () => _markWorkCompleted(o) : null, icon: const Icon(Icons.check_circle, size: 18), label: Text(finished ? 'Work Completed' : _countdownText(o)), style: ElevatedButton.styleFrom(backgroundColor: finished ? darkPink : Colors.grey, foregroundColor: Colors.white))),
            ]),
            if (status == 'work_completed') Container(width: double.infinity, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.purple.shade50, borderRadius: BorderRadius.circular(8)), child: const Text('⏳ Waiting for Client to confirm Cash Payment.', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold))),
            if (status == 'completed') Container(width: double.infinity, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.teal.shade50, borderRadius: BorderRadius.circular(8)), child: const Text('✅ Completed • Cash Paid • Nurse is FREE', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.teal))),
          ])))),
        })),
      ]),
    );
  }

  Widget _segBtn(String label, int idx, int count) {
    final sel = _seg == idx;
    return Expanded(child: GestureDetector(onTap: () => setState(() => _seg = idx), child: Container(padding: const EdgeInsets.symmetric(vertical: 10), decoration: BoxDecoration(color: sel ? darkPink : Colors.white, borderRadius: BorderRadius.circular(10), border: Border.all(color: pinkBorder)), child: Center(child: Text('$label ($count)', style: TextStyle(color: sel ? Colors.white : Colors.black, fontWeight: FontWeight.bold))))));
  }

  void _showDetail(Map o) {
    final cName = _clientName(o);
    final cPhoto = _clientPhoto(o);
    final cPhone = _clientPhone(o);
    final cLoc = _clientLocation(o);
    final statusRaw = (o['status'] ?? 'pending').toString().toUpperCase();
    final status = _normStatus(o);
    final amount = (o['amount'] ?? o['price'] ?? o['total'] ?? o['totalAmount'] ?? '').toString();
    final service = (o['service'] ?? o['serviceName'] ?? o['serviceType'] ?? o['title'] ?? '').toString();
    final notes = (o['notes'] ?? o['description'] ?? o['message'] ?? '').toString();
    final payment = (o['paymentStatus'] ?? 'not_paid').toString();
    final started = _hasStarted(o);
    final finished = _isPeriodFinished(o);
    final progress = _progressOf(o);
    final lat = _latOf(o); final lng = _lngOf(o);

    showModalBottomSheet(context: context, isScrollControlled: true, backgroundColor: Colors.transparent, builder: (_) => StatefulBuilder(builder: (ctx, setSheetState) {
      // Live update inside sheet too
      return Container(decoration: const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.only(topLeft: Radius.circular(20), topRight: Radius.circular(20))), padding: const EdgeInsets.all(16), child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Center(child: Container(width: 50, height: 5, decoration: BoxDecoration(color: pinkBorder, borderRadius: BorderRadius.circular(10)))),
        const SizedBox(height: 14),
        Row(children: [
          CircleAvatar(radius: 34, backgroundColor: pinkChip, backgroundImage: cPhoto.isNotEmpty ? NetworkImage(cPhoto) : null, onBackgroundImageError: (_, __) {}, child: cPhoto.isEmpty ? const Icon(Icons.person, color: darkPink, size: 36) : null),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(cName, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: darkPink)),
            Text('Booking ID: ${o['__id'] ?? ''}', style: const TextStyle(color: Colors.black54, fontSize: 12)),
            const SizedBox(height: 4),
            Chip(label: Text(statusRaw, style: const TextStyle(color: Colors.white, fontSize: 11)), backgroundColor: pinkPrimary, padding: EdgeInsets.zero),
          ])),
        ]),
        const SizedBox(height: 16),
        const Divider(),
        // LIVE TIMER IN DETAIL
        Container(width: double.infinity, padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: started ? (finished ? Colors.green.shade50 : Colors.blue.shade50) : Colors.grey.shade100, borderRadius: BorderRadius.circular(12), border: Border.all(color: started ? pinkPrimary : Colors.grey.shade300)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(started ? '⏱ LIVE TIMER: ${_countdownText(o)}' : '⏱ TIMER NOT STARTED', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 6),
          ClipRRect(borderRadius: BorderRadius.circular(10), child: LinearProgressIndicator(value: progress, backgroundColor: Colors.white, color: finished ? Colors.green : pinkPrimary, minHeight: 10)),
          const SizedBox(height: 6),
          Text(_periodText(o), style: const TextStyle(fontSize: 12)),
          Text('Duration: ${_durationText(o)} • Payment: $payment • Cash to Nurse', style: const TextStyle(fontSize: 12)),
          if (!started) const Text('Tap START WORK below when you reach client house. System go start counting from that moment.', style: TextStyle(fontSize: 12, color: Colors.black54)),
          if (started && !finished) const Text('System dey monitor. You cannot mark completed until timer reach 00:00:00.', style: TextStyle(fontSize: 12, color: Colors.orange)),
          if (finished) const Text('✅ Period finished. You can now mark Work Completed.', style: TextStyle(fontSize: 12, color: Colors.green, fontWeight: FontWeight.bold)),
        ])),
        const SizedBox(height: 14),
        const Text('📍 CLIENT LOCATION / HOME', style: TextStyle(fontWeight: FontWeight.bold, color: darkPink)),
        const SizedBox(height: 6),
        Text(cLoc.isNotEmpty ? cLoc : 'Location no dey. Call client.', style: const TextStyle(fontSize: 15)),
        if (lat != null && lng != null) Text('GPS: $lat, $lng', style: const TextStyle(color: Colors.black54, fontSize: 12)),
        const SizedBox(height: 14),
        const Text('📞 CLIENT NUMBER', style: TextStyle(fontWeight: FontWeight.bold, color: darkPink)),
        const SizedBox(height: 6),
        Text(cPhone.isNotEmpty ? cPhone : 'Number no dey.', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 14),
        if (service.isNotEmpty) _detailRow('Service', service),
        if (amount.isNotEmpty && amount != '0') _detailRow('Amount', 'GHS $amount - Cash'),
        if (notes.isNotEmpty) _detailRow('Notes', notes),
        const SizedBox(height: 18),
        Row(children: [
          Expanded(child: ElevatedButton.icon(onPressed: cPhone.isNotEmpty ? () => _callClient(cPhone) : null, icon: const Icon(Icons.call), label: const Text('Call'), style: ElevatedButton.styleFrom(backgroundColor: Colors.green, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 12)))),
          const SizedBox(width: 8),
          Expanded(child: ElevatedButton.icon(onPressed: cPhone.isNotEmpty ? () => _whatsappClient(cPhone) : null, icon: const Icon(Icons.chat), label: const Text('WhatsApp'), style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF25D366), foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 12)))),
        ]),
        const SizedBox(height: 10),
        SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: () => _navigateToClient(o), icon: const Icon(Icons.navigation), label: const Text('Navigate to Client Home', style: TextStyle(fontWeight: FontWeight.bold)), style: ElevatedButton.styleFrom(backgroundColor: darkPink, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 14)))),
        const SizedBox(height: 14),
        const Divider(),
        const Text('WORK & PAYMENT FLOW', style: TextStyle(fontWeight: FontWeight.bold, color: darkPink)),
        const SizedBox(height: 10),
        if (status == 'pending') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () { Navigator.pop(context); _acceptBooking(o); }, style: ElevatedButton.styleFrom(backgroundColor: Colors.green, padding: const EdgeInsets.symmetric(vertical: 14)), child: const Text('Accept Booking', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))),
        // START WORK BUTTON - THE KEY
        if (status == 'accepted' || status == 'confirmed') Column(children: [
          SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: () { Navigator.pop(context); _startWork(o); }, icon: const Icon(Icons.play_arrow), label: const Text('▶ START WORK - I am at Client House', style: TextStyle(fontWeight: FontWeight.bold)), style: ElevatedButton.styleFrom(backgroundColor: darkPink, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 16)))),
          const Padding(padding: EdgeInsets.only(top: 6), child: Text('Tap this ONLY when you reach client house. System go start counting your period from NOW.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: Colors.black54))),
        ]),
        if (status == 'in_progress') Column(children: [
          SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: finished ? () { Navigator.pop(context); _markWorkCompleted(o); } : null, icon: const Icon(Icons.check_circle), label: Text(finished ? '✅ Work Completed - Tap to Confirm' : '🔒 ${_countdownText(o)} - Cannot Mark Yet'), style: ElevatedButton.styleFrom(backgroundColor: finished ? darkPink : Colors.grey, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 14)))),
          if (!finished) const Padding(padding: EdgeInsets.only(top: 6), child: Text('Timer dey run. Wait until e reach 00:00:00.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: Colors.black54))),
        ]),
        if (status == 'work_completed') Column(children: [
          Container(width: double.infinity, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.purple.shade50, borderRadius: BorderRadius.circular(8)), child: const Text('Nurse don mark Work Completed. Client must confirm cash payment now.', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold))),
          const SizedBox(height: 10),
          SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: () { Navigator.pop(context); _clientConfirmCashPaid(o); }, icon: const Icon(Icons.money), label: Text('Client: I Have Paid Cash GHS $amount to Nurse'), style: ElevatedButton.styleFrom(backgroundColor: Colors.teal, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 14)))),
        ]),
        if (status == 'completed') Container(width: double.infinity, padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.teal.shade50, borderRadius: BorderRadius.circular(10)), child: const Text('✅ COMPLETED • Cash Paid to Nurse • Nurse is FREE', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.teal))),
        const SizedBox(height: 10),
        SizedBox(width: double.infinity, child: OutlinedButton.icon(onPressed: () { Navigator.pop(context); Share.share('Booking ${o['__id']} - $cName - $cLoc - $cPhone'); }, icon: const Icon(Icons.share), label: const Text('Share Booking'), style: OutlinedButton.styleFrom(foregroundColor: darkPink, side: const BorderSide(color: pinkBorder), padding: const EdgeInsets.symmetric(vertical: 12)))),
        const SizedBox(height: 10),
      ])))),
    })));
  }

  Widget _detailRow(String label, String value) {
    return Padding(padding: const EdgeInsets.only(bottom: 8), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [SizedBox(width: 80, child: Text(label, style: const TextStyle(color: Colors.black54))), Expanded(child: Text(value, style: const TextStyle(fontWeight: FontWeight.w600)))]));
  }

  Map _clean(Map m) { final out = Map.from(m); out.remove('__id'); out.remove('__col'); out.remove('__source'); return out; }
}
