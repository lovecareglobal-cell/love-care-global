import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'live_nurse_map.dart';

/// My Job Offers - PREVIOUS NURSE DASHBOARD - ALL FEATURES + ALL LOGICS KEPT 100%
/// Opened from Nurse Map Home: Menu -> My Job Offers OR PENDING strip tap
/// On The Way -> AUTO-OPENS NurseTripMap (same live_nurse_map.dart as Client)
/// SAVE: Firestore PRIVATE + RTDB PRIVATE
/// AUTO ARRIVAL: 100m -> auto Arrived
/// AUTO START WORK: Stay 2 mins after Arrived -> auto Start Work + Timer
/// UBER: 5km / 2km / 1km / 500m / 200m / Arrived
/// CEO MAP: Writes RTDB nurseLiveLocations / nurseLocations / liveNurseLocations

class MyJobOffersScreen extends StatefulWidget {
  final String initialTab;
  const MyJobOffersScreen({super.key, this.initialTab = 'My Bookings'});
  @override
  State<MyJobOffersScreen> createState() => _MyJobOffersScreenState();
}

class _MyJobOffersScreenState extends State<MyJobOffersScreen> {
  List<Map<String, dynamic>> _offers = [];
  bool _loading = true;
  String ownerUid = '';
  String ownerPhone = '';
  String ownerName = '';
  String ownerPhoto = '';
  late String _tab;
  StreamSubscription<DatabaseEvent>? _liveSub;
  StreamSubscription<DatabaseEvent>? _liveClientSub;
  Timer? _tickTimer;

  Timer? _arrivalTimer;
  Map<String, dynamic>? _monitoringBooking;
  double _arrivalRadiusMeters = 100;
  bool _arrivalAlreadyMarked = false;
  bool _startWorkAlreadyMarked = false;
  DateTime? _arrivedAtTime;
  double? _cachedPatientLat;
  double? _cachedPatientLng;
  String _lastProximityStage = '';

  final Color darkPink = const Color(0xFF8E0038);
  final Color darkBg = const Color(0xFF4A001E);
  final Color cardBg = const Color(0xFF5A0A2E);
  final Color yellowBtn = const Color(0xFFFFC107);

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab;
    _collectIdentities().then((_) => _loadAll());
    _tickTimer = Timer.periodic(const Duration(seconds: 10), (_) { if (mounted) setState(() {}); });
  }

  @override
  void dispose() {
    _arrivalTimer?.cancel();
    _liveSub?.cancel();
    _liveClientSub?.cancel();
    _tickTimer?.cancel();
    super.dispose();
  }

  Future<void> _collectIdentities() async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instance.currentUser;
    ownerUid = user?.uid ?? prefs.getString('uid') ?? '';
    ownerName = prefs.getString('name') ?? user?.displayName ?? 'Nurse';
    ownerPhoto = prefs.getString('photo') ?? '';
    ownerPhone = prefs.getString('phone') ?? user?.phoneNumber ?? '';
    if (mounted) setState(() {});
  }

  String _clientEmailKey(Map o) => (o['clientEmail'] ?? '').toString().trim().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');

  Future<void> _loadAll() async {
    final Map<String, Map<String, dynamic>> merged = {};
    final db = FirebaseDatabase.instance;
    if (ownerUid.isNotEmpty) {
      try {
        final s1 = await db.ref('bookingsByNurse/$ownerUid').get();
        if (s1.exists && s1.value is Map) {
          (s1.value as Map).forEach((id, v) {
            if (v is Map) { final m = Map<String, dynamic>.from(v); m['key'] = id.toString(); m['bookingId'] = id.toString(); merged[id.toString()] = m; }
          });
        }
      } catch (_) {}
      try {
        final s2 = await db.ref('nurseBookings/$ownerUid').get();
        if (s2.exists && s2.value is Map) {
          (s2.value as Map).forEach((id, v) {
            if (v is Map) { final m = Map<String, dynamic>.from(v); m['key'] = id.toString(); m['bookingId'] = id.toString(); if (!merged.containsKey(id.toString())) merged[id.toString()] = m; else merged[id.toString()]!.addAll(m); }
          });
        }
      } catch (_) {}
    }
    if (ownerUid.isNotEmpty) {
      try {
        final fs = FirebaseFirestore.instance;
        final s3 = await fs.collection('bookingsByNurse').doc(ownerUid).collection('bookings').get();
        for (final d in s3.docs) { final m = Map<String, dynamic>.from(d.data()); m['key'] = d.id; m['bookingId'] = d.id; if (!merged.containsKey(d.id)) merged[d.id] = m; else merged[d.id]!.addAll(m); }
        final s4 = await fs.collection('job_offers').doc(ownerUid).collection('offers').get();
        for (final d in s4.docs) { final m = Map<String, dynamic>.from(d.data()); m['key'] = d.id; m['bookingId'] = d.id; if (!merged.containsKey(d.id)) merged[d.id] = m; else merged[d.id]!.addAll(m); }
      } catch (_) {}
    }
    _offers = merged.values.toList();
    _offers.sort((a, b) => _time(b).compareTo(_time(a)));
    if (mounted) setState(() => _loading = false);
    _attachLive();
  }

  void _attachLive() {
    _liveSub?.cancel();
    if (ownerUid.isEmpty) return;
    try {
      _liveSub = FirebaseDatabase.instance.ref('bookingsByNurse/$ownerUid').onValue.listen((e) {
        if (e.snapshot.exists && mounted) _loadAll();
      });
    } catch (_) {}
  }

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

  double _num(dynamic x) { if (x == null) return 0; if (x is num) return x.toDouble(); return double.tryParse(x.toString()) ?? 0; }
  String _id(Map o) => (o['key'] ?? o['bookingId'] ?? o['id'] ?? '').toString();
  int _time(Map o) => int.tryParse('${o['createdAt'] ?? o['time'] ?? 0}') ?? 0;
  double _total(Map o) => _num(o['totalAmount'] ?? o['total'] ?? o['amount'] ?? o['price']);
  double _ceoFee(Map o) { final v = _num(o['ceoFee'] ?? o['amountPaid']); if (v > 0) return v; return _total(o) * 0.20; }
  double _nurseCash(Map o) => _num(o['nurseCash'] ?? o['nurseCashAmount'] ?? o['payLater'] ?? (_total(o) - _ceoFee(o)));
  int _days(Map m) { final d = _num(m['days'] ?? m['durationDays'] ?? 1); return d <= 0 ? 1 : d.toInt(); }
  int _startAt(Map m) { final v = m['startWorkAt'] ?? m['workStartedAt'] ?? 0; if (v is int) return v; return int.tryParse(v.toString()) ?? 0; }
  int _endAt(Map m) { final v = m['expectedEndAt'] ?? 0; if (v is int && v > 0) return v; final s = _startAt(m); if (s > 0) return s + (_days(m) * 24 * 60 * 60 * 1000); return 0; }
  bool _timerStarted(Map m) => _startAt(m) > 0;
  bool _timerDone(Map m) { final e = _endAt(m); if (e <= 0) return false; return DateTime.now().millisecondsSinceEpoch >= e; }
  bool _timerRunning(Map m) => _timerStarted(m) && !_timerDone(m);
  String _remainingText(Map m) {
    final e = _endAt(m); if (e <= 0) return '';
    final diff = e - DateTime.now().millisecondsSinceEpoch;
    if (diff <= 0) return 'Time reached - Work Done now open';
    final days = diff ~/ (24 * 60 * 60 * 1000);
    final hours = (diff % (24 * 60 * 60 * 1000)) ~/ (60 * 60 * 1000);
    final mins = (diff % (60 * 60 * 1000)) ~/ (60 * 1000);
    if (days > 0) return '$days days $hours hrs left';
    if (hours > 0) return '$hours hrs $mins mins left';
    return '$mins mins left';
  }
  void _toast(String m) { if (!mounted) return; ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m))); }

  Future<void> _updateStatus(Map o, String newStatus, {Map<String, dynamic>? extra}) async {
    final id = _id(o);
    if (id.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final payload = <String, dynamic>{'status': newStatus, 'lastChangedBy': 'nurse', 'lastChangedAt': now, 'updatedAt': now};
    if (extra != null) payload.addAll(extra);
    final idx = _offers.indexWhere((e) => _id(e) == id);
    if (idx >= 0) setState(() => _offers[idx].addAll(payload));
    try {
      final fs = FirebaseFirestore.instance;
      if (ownerUid.isNotEmpty) {
        await fs.collection('bookingsByNurse').doc(ownerUid).collection('bookings').doc(id).set(payload, SetOptions(merge: true));
        await fs.collection('job_offers').doc(ownerUid).collection('offers').doc(id).set(payload, SetOptions(merge: true));
      }
      final emailKey = _clientEmailKey(o);
      if (emailKey.isNotEmpty) await fs.collection('bookingsByClient').doc(emailKey).collection('bookings').doc(id).set(payload, SetOptions(merge: true));
      final clientUid = (o['clientId'] ?? o['clientUid'] ?? o['userId'] ?? '').toString();
      if (clientUid.isNotEmpty) await fs.collection('bookingsByClient').doc(clientUid).collection('bookings').doc(id).set(payload, SetOptions(merge: true));
      await fs.collection('ceoBookings').doc(id).set(payload, SetOptions(merge: true));
      await fs.collection('ceoNotifications').doc(id).set({'bookingId': id, 'status': newStatus, 'message': 'Booking $id -> $newStatus', 'seen': false, 'updatedAt': now}, SetOptions(merge: true));
    } catch (_) {}
    try {
      final db = FirebaseDatabase.instance;
      if (ownerUid.isNotEmpty) { await db.ref('bookingsByNurse/$ownerUid/$id').update(payload); await db.ref('nurseBookings/$ownerUid/$id').update(payload); }
      final emailKey = _clientEmailKey(o);
      if (emailKey.isNotEmpty) { await db.ref('bookingsByClient/$emailKey/$id').update(payload); await db.ref('clientBookings/$emailKey/$id').update(payload); }
      await db.ref('ceoBookings/$id').update(payload);
      await db.ref('ceoNotifications/$id').update({'bookingId': id, 'status': newStatus, 'message': 'Booking $id -> $newStatus', 'seen': false, 'updatedAt': now});
    } catch (_) {}
  }

  void _startMonitoring(Map o) {
    _monitoringBooking = o;
    _arrivalAlreadyMarked = false;
    _startWorkAlreadyMarked = false;
    _arrivedAtTime = null;
    _cachedPatientLat = null;
    _cachedPatientLng = null;
    _lastProximityStage = '';
    _arrivalTimer?.cancel();
    _arrivalTimer = Timer.periodic(const Duration(seconds: 10), (_) => _checkArrivalAndStart(o));
  }

  Future<void> _checkArrivalAndStart(Map o) async {
    final idx = _offers.indexWhere((e) => _id(e) == _id(o));
    final current = idx >= 0 ? _offers[idx] : o;
    final cs = _normStatus(current);
    if (cs == 'on_the_way' && !_arrivalAlreadyMarked) {
      final dist = await _distanceToPatient(current);
      if (dist == null) return;
      await _sendProximityUpdate(current, dist);
      if (dist <= _arrivalRadiusMeters) await _autoMarkArrived(current, dist);
      return;
    }
    if (cs == 'arrived' && !_startWorkAlreadyMarked) {
      if (_arrivedAtTime == null) {
        final at = current['arrivedAt'];
        _arrivedAtTime = at != null ? DateTime.fromMillisecondsSinceEpoch(int.tryParse(at.toString()) ?? DateTime.now().millisecondsSinceEpoch) : DateTime.now();
      }
      final dist = await _distanceToPatient(current);
      if (dist == null) return;
      if (dist <= _arrivalRadiusMeters) {
        if (DateTime.now().difference(_arrivedAtTime!).inMinutes >= 2) await _autoMarkStartWork(current);
      } else { _arrivedAtTime = DateTime.now(); }
      return;
    }
    if (['in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed'].contains(cs)) _arrivalTimer?.cancel();
  }

  Future<double?> _distanceToPatient(Map o) async {
    try {
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
      double patientLat = _num(o['patientLat'] ?? o['patientLatitude']);
      double patientLng = _num(o['patientLng'] ?? o['patientLongitude']);
      if (_cachedPatientLat != null && _cachedPatientLng != null) { patientLat = _cachedPatientLat!; patientLng = _cachedPatientLng!; }
      else if (patientLat == 0 || patientLng == 0) {
        final txt = (o['patientLocation'] ?? o['location'] ?? '').toString();
        if (txt.isEmpty) return null;
        final locs = await locationFromAddress(txt);
        if (locs.isEmpty) return null;
        patientLat = locs.first.latitude; patientLng = locs.first.longitude;
        _cachedPatientLat = patientLat; _cachedPatientLng = patientLng;
        try { await FirebaseFirestore.instance.collection('bookingsByNurse').doc(ownerUid).collection('bookings').doc(_id(o)).set({'patientLat': patientLat, 'patientLng': patientLng}, SetOptions(merge: true)); } catch (_) {}
      } else { _cachedPatientLat = patientLat; _cachedPatientLng = patientLng; }
      final distance = Geolocator.distanceBetween(pos.latitude, pos.longitude, patientLat, patientLng);
      final now = DateTime.now().millisecondsSinceEpoch;
      try { await FirebaseFirestore.instance.collection('bookingsByNurse').doc(ownerUid).collection('bookings').doc(_id(o)).set({'nurseLiveLat': pos.latitude, 'nurseLiveLng': pos.longitude, 'nurseDistanceMeters': distance, 'nurseLocationUpdatedAt': now}, SetOptions(merge: true)); } catch (_) {}
      try {
        final gps = {'lat': pos.latitude, 'lng': pos.longitude, 'latitude': pos.latitude, 'longitude': pos.longitude, 'nurseLat': pos.latitude, 'nurseLng': pos.longitude, 'nurseId': ownerUid, 'nurseName': ownerName, 'bookingId': _id(o), 'clientLat': patientLat, 'clientLng': patientLng, 'patientLat': patientLat, 'patientLng': patientLng, 'distance': distance, 'nurseDistanceMeters': distance, 'updatedAt': now, 'lastUpdate': now};
        await FirebaseDatabase.instance.ref('nurseLiveLocations/$ownerUid').set(gps);
        await FirebaseDatabase.instance.ref('nurseLocations/$ownerUid').set(gps);
        await FirebaseDatabase.instance.ref('liveNurseLocations/$ownerUid').set(gps);
        await FirebaseDatabase.instance.ref('ceoBookings/${_id(o)}').update({'nurseLat': pos.latitude, 'nurseLng': pos.longitude, 'clientLat': patientLat, 'clientLng': patientLng, 'nurseDistanceMeters': distance, 'lastUpdate': now});
        await FirebaseDatabase.instance.ref('bookingsByNurse/$ownerUid/${_id(o)}').update({'nurseLat': pos.latitude, 'nurseLng': pos.longitude, 'clientLat': patientLat, 'clientLng': patientLng});
      } catch (_) {}
      return distance;
    } catch (_) { return null; }
  }

  Future<void> _sendProximityUpdate(Map o, double distanceMeters) async {
    String stage = ''; String message = ''; String eta = '';
    if (distanceMeters > 5000) return;
    else if (distanceMeters > 2000) { stage = '5km'; message = 'Nurse is on the way to you'; eta = '${(distanceMeters / 1000).toStringAsFixed(1)} km away - ~${(distanceMeters / 1000 * 3).toInt()} mins'; }
    else if (distanceMeters > 1000) { stage = '2km'; message = 'Nurse is getting closer to you'; eta = '${(distanceMeters / 1000).toStringAsFixed(1)} km away - ~${(distanceMeters / 1000 * 3).toInt()} mins'; }
    else if (distanceMeters > 500) { stage = '1km'; message = 'Nurse is close to you'; eta = '${(distanceMeters / 1000).toStringAsFixed(1)} km away - ~${(distanceMeters / 1000 * 3).toInt()} mins'; }
    else if (distanceMeters > 200) { stage = '500m'; message = 'Nurse is very close to you'; eta = '${distanceMeters.toStringAsFixed(0)}m away - ~2 mins'; }
    else if (distanceMeters > 100) { stage = '200m'; message = 'Nurse is almost here'; eta = '${distanceMeters.toStringAsFixed(0)}m away - ~1 min'; }
    else { stage = 'arrived'; message = 'Nurse has arrived'; eta = 'Your nurse is at your home now'; }
    if (stage == _lastProximityStage) return;
    _lastProximityStage = stage;
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      final fs = FirebaseFirestore.instance;
      final payload = {'proximityStage': stage, 'proximityMessage': message, 'proximityEta': eta, 'journeyUpdate': '$message - $eta', 'nurseDistanceMeters': distanceMeters, 'updatedAt': now};
      if (ownerUid.isNotEmpty) await fs.collection('bookingsByNurse').doc(ownerUid).collection('bookings').doc(_id(o)).set(payload, SetOptions(merge: true));
      final emailKey = _clientEmailKey(o);
      if (emailKey.isNotEmpty) await fs.collection('bookingsByClient').doc(emailKey).collection('bookings').doc(_id(o)).set(payload, SetOptions(merge: true));
      await fs.collection('ceoBookings').doc(_id(o)).set(payload, SetOptions(merge: true));
    } catch (_) {}
    try {
      final db = FirebaseDatabase.instance;
      final id = _id(o);
      final p2 = {'proximityStage': stage, 'proximityMessage': message, 'proximityEta': eta, 'journeyUpdate': '$message - $eta', 'nurseDistanceMeters': distanceMeters};
      await db.ref('bookingsByNurse/$ownerUid/$id').update(p2);
      final emailKey = _clientEmailKey(o);
      if (emailKey.isNotEmpty) await db.ref('bookingsByClient/$emailKey/$id').update(p2);
      await db.ref('ceoBookings/$id').update(p2);
      await db.ref('ceoNotifications/$id').update({'bookingId': id, 'type': 'journey_update', 'status': _normStatus(o), 'message': 'Journey: $message - $eta', 'seen': false, 'updatedAt': now});
    } catch (_) {}
  }

  Future<void> _autoMarkArrived(Map o, double distance) async {
    if (_arrivalAlreadyMarked) return;
    _arrivalAlreadyMarked = true; _arrivedAtTime = DateTime.now();
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'arrived', extra: {'arrivedAt': now, 'arrivedBy': 'system_auto', 'arrivedAuto': true, 'arrivalDistanceMeters': distance, 'proximityStage': 'arrived', 'proximityMessage': 'Nurse has arrived', 'proximityEta': 'Your nurse is at your home now', 'journeyUpdate': 'Nurse has arrived'});
    _toast('System: You don reach client home - Arrived marked green automatically');
  }

  Future<void> _autoMarkStartWork(Map o) async {
    if (_startWorkAlreadyMarked) return;
    _startWorkAlreadyMarked = true; _arrivalTimer?.cancel();
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'in_progress', extra: {'workStartedAt': now, 'startWorkAt': now, 'expectedEndAt': now + (_days(o) * 24 * 60 * 60 * 1000), 'timerStarted': true, 'startWorkBy': 'system_auto', 'startWorkAuto': true});
    _toast('System: Work auto-started - Timer don start');
  }

  Future<void> _accept(Map o) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Accept Booking?'), content: const Text('Accept this booking? You go become Busy.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Accept'))]));
    if (ok != true) return;
    await _updateStatus(o, 'accepted', extra: {'acceptedAt': DateTime.now().millisecondsSinceEpoch, 'nurseAcceptedAt': DateTime.now().millisecondsSinceEpoch, 'accepted': true});
    try { await FirebaseDatabase.instance.ref('nurses/$ownerUid').update({'status': 'busy', 'availability': 'busy', 'isBusy': true}); await FirebaseDatabase.instance.ref('onlineNurses/$ownerUid').update({'status': 'busy', 'isBusy': true}); } catch (_) {}
    _toast('Accepted - Tap On The Way when you start journey');
  }
  Future<void> _reject(Map o) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Reject Booking?'), content: const Text('Reject this booking? Go to CEO for refund.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Reject'))]));
    if (ok != true) return;
    await _updateStatus(o, 'rejected_by_nurse', extra: {'rejectedByNurse': true, 'rejectedAt': DateTime.now().millisecondsSinceEpoch});
    _toast('Rejected - CEO go handle refund');
  }
  Future<void> _onTheWay(Map o) async {
    await _updateStatus(o, 'on_the_way', extra: {'onTheWayAt': DateTime.now().millisecondsSinceEpoch});
    _startMonitoring(o);
    await _distanceToPatient(o);
    _toast('On The Way - Client + CEO dey see your live journey');
    if (!mounted) return;
    double plat = _num(o['patientLat'] ?? o['patientLatitude']);
    double plng = _num(o['patientLng'] ?? o['patientLongitude']);
    // If no lat/lng yet, try geocoding from location text
    if ((plat == 0 || plng == 0) && _cachedPatientLat != null) { plat = _cachedPatientLat!; plng = _cachedPatientLng!; }
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => NurseTripMap(
        nurseId: ownerUid,
        nurseName: ownerName,
        nursePhoto: ownerPhoto,
        patientLat: plat,
        patientLng: plng,
        bookingId: _id(o),
        clientName: (o['clientName'] ?? '').toString(),
        proximityMessage: (o['proximityMessage'] ?? '').toString(),
        proximityEta: (o['proximityEta'] ?? '').toString(),
      ),
    ));
  }
  Future<void> _manualArrived(Map o) async {
    await _updateStatus(o, 'arrived', extra: {'arrivedAt': DateTime.now().millisecondsSinceEpoch, 'arrivedBy': 'nurse_manual'});
    _arrivedAtTime = DateTime.now(); _arrivalAlreadyMarked = true; _toast('Arrived');
  }
  Future<void> _startWork(Map o) async {
    if (_timerStarted(o)) { _toast('Work already started'); return; }
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'in_progress', extra: {'startWorkAt': now, 'workStartedAt': now, 'expectedEndAt': now + (_days(o) * 24 * 60 * 60 * 1000), 'startWorkBy': 'nurse_manual', 'timerStarted': true});
    _toast('Work Started - Timer Start, You are LOCKED till timer finish');
  }
  Future<void> _closeWork(Map o) async {
    if (!_timerDone(o)) { _toast('Timer never finish yet - ${_remainingText(o)}'); return; }
    await _updateStatus(o, 'close'); _toast('Work closed - Tap Work Done');
  }
  Future<void> _workDone(Map o) async {
    if (_timerStarted(o) && !_timerDone(o)) { _toast('Timer never finish yet - ${_remainingText(o)}'); return; }
    await _updateStatus(o, 'work_done_by_nurse', extra: {'workDoneAt': DateTime.now().millisecondsSinceEpoch, 'workFinishedAt': DateTime.now().millisecondsSinceEpoch});
    _toast('Work Done sent - Waiting client confirm + cash');
  }
  Future<void> _confirmCashReceived(Map o) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Confirm Cash Received?'), content: Text('Confirm you received CASH: GHS ${_nurseCash(o).toStringAsFixed(2)} from client?'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not Yet')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Received'))]));
    if (ok != true) return;
    await _updateStatus(o, 'cash_received_by_nurse', extra: {'cashReceivedAt': DateTime.now().millisecondsSinceEpoch, 'cash80ConfirmedAt': DateTime.now().millisecondsSinceEpoch, 'cashReceivedByNurse': true});
    _toast('Cash received - Waiting client rating');
  }
  Future<void> _requestCancel(Map o) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Request Cancel?'), content: const Text('Request cancel? Need Client agree + CEO approve.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Request Cancel'))]));
    if (ok != true) return;
    await _updateStatus(o, 'cancel_requested', extra: {'cancelRequestedBy': 'nurse', 'cancelRequestedAt': DateTime.now().millisecondsSinceEpoch, 'cancelReason': 'nurse_request'});
    _toast('Cancel requested - Waiting Client agree + CEO approve');
  }
  Future<void> _agreeClientCancel(Map o) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Agree to Cancel?'), content: const Text('Client want cancel. You agree? Go to CEO.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Agree'))]));
    if (ok != true) return;
    await _updateStatus(o, 'cancel_pending_ceo', extra: {'nurseAgreedCancel': true, 'cancelAgreedAt': DateTime.now().millisecondsSinceEpoch});
    _toast('You agree - Waiting CEO approve');
  }
  Future<void> _rejectCancelRequest(Map o) async {
    await _updateStatus(o, 'in_progress', extra: {'cancelRequestedBy': '', 'cancelRejectedBy': 'nurse'});
    _toast('You reject cancel - Work continue');
  }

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
  Widget _timelineDot(bool done) => Container(width: 26, height: 26, decoration: BoxDecoration(shape: BoxShape.circle, color: done ? Colors.green : Colors.transparent, border: Border.all(color: Colors.white, width: 2)), child: done ? const Icon(Icons.check, size: 16, color: Colors.white) : null);
  Widget _timelineItem(String label, bool done) => Column(children: [_timelineDot(done), const SizedBox(height: 4), Text(label, textAlign: TextAlign.center, style: TextStyle(color: done ? Colors.greenAccent : Colors.white70, fontSize: 9, fontWeight: done ? FontWeight.bold : FontWeight.normal))]);
  Widget _topCard(String value, String label, Color color) => Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.white.withOpacity(0.12), borderRadius: BorderRadius.circular(12)), child: Column(children: [Text(value, style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: color)), const SizedBox(height: 4), Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12))]));
  Widget _moneyCard(String title, double amount, String sub, Color color) => Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.black.withOpacity(0.25), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.white.withOpacity(0.15))), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: const TextStyle(color: Colors.white, fontSize: 12)), const SizedBox(height: 4), Text('GHS ${amount.toStringAsFixed(2)}', style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.bold)), const SizedBox(height: 2), Text(sub, style: const TextStyle(color: Colors.white54, fontSize: 10))]));
  Widget _tabBtn(String label, bool active) => GestureDetector(onTap: () => setState(() => _tab = active ? _tab : (label.startsWith('My') ? 'My Bookings' : 'History')), child: Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: active ? Colors.white.withOpacity(0.2) : Colors.transparent, borderRadius: BorderRadius.circular(8)), child: Text(label, textAlign: TextAlign.center, style: TextStyle(color: active ? Colors.white : Colors.white70, fontWeight: active ? FontWeight.bold : FontWeight.normal))));

  @override
  Widget build(BuildContext context) {
    final pending = _offers.where((e) => _normStatus(e) == 'pending').length;
    final active = _offers.where((e) => ['accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed'].contains(_normStatus(e))).length;
    final completed = _offers.where((e) => ['completed', 'cash_received_by_nurse'].contains(_normStatus(e))).length;
    double toReceive = 0;
    for (final o in _offers) { final s = _normStatus(o); if (['work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed'].contains(s)) toReceive += _nurseCash(o); }
    if (toReceive == 0) { for (final o in _offers) { final s = _normStatus(o); if (['accepted', 'on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) toReceive += _nurseCash(o); } }
    double received = 0;
    for (final o in _offers) { final s = _normStatus(o); if (['cash_received_by_nurse', 'completed'].contains(s)) received += _nurseCash(o); }
    final myList = _offers.where((e) => !['completed', 'cash_received_by_nurse', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'refund_paid'].contains(_normStatus(e))).toList();
    final history = _offers.where((e) => ['completed', 'cash_received_by_nurse', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'refund_paid'].contains(_normStatus(e))).toList();
    final showList = _tab == 'My Bookings' ? myList : history;

    return Scaffold(
      backgroundColor: darkBg,
      appBar: AppBar(backgroundColor: darkPink, foregroundColor: Colors.white, leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context)), title: const Text('My Job Offers'), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _loadAll)]),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : RefreshIndicator(
              onRefresh: _loadAll,
              child: ListView(padding: const EdgeInsets.all(12), children: [
                Row(children: [Expanded(child: _topCard('$pending', 'Pending', Colors.orange)), const SizedBox(width: 10), Expanded(child: _topCard('$active', 'Active', Colors.green)), const SizedBox(width: 10), Expanded(child: _topCard('$completed', 'Completed', Colors.blue))]),
                const SizedBox(height: 12),
                Row(children: [Expanded(child: _moneyCard('To Receive Cash', toReceive, 'Cash from client, NOT CEO', Colors.yellow)), const SizedBox(width: 10), Expanded(child: _moneyCard('Cash Received', received, 'Cash already received', Colors.green))]),
                const SizedBox(height: 12),
                Container(padding: const EdgeInsets.all(4), decoration: BoxDecoration(color: Colors.white.withOpacity(0.15), borderRadius: BorderRadius.circular(10)), child: Row(children: [Expanded(child: _tabBtn('My Bookings (${myList.length})', _tab == 'My Bookings')), Expanded(child: _tabBtn('History (${history.length})', _tab == 'History'))])),
                const SizedBox(height: 12),
                if (showList.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Text('No job offers yet. Only YOUR bookings show here.', style: TextStyle(color: Colors.white70), textAlign: TextAlign.center)),
                ...showList.map((o) => _card(o)),
              ]),
            ),
    );
  }

  Widget _card(Map o) {
    final s = _normStatus(o);
    final id = _id(o);
    final step = _step(o);
    final cancelByClient = (o['cancelRequestedBy'] ?? '') == 'client';
    final cash = _nurseCash(o);
    final dist = _num(o['nurseDistanceMeters']);
    return Container(margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: cardBg, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.white.withOpacity(0.15))), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [Expanded(child: Text('$id - ${o['clientName'] ?? 'Client'}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16))), Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5), decoration: BoxDecoration(color: s == 'pending' ? Colors.orange : s == 'completed' ? Colors.green : Colors.blue, borderRadius: BorderRadius.circular(12)), child: Text(s.toUpperCase(), style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)))]),
      const SizedBox(height: 6),
      Text('Service: ${o['serviceType'] ?? 'Daily'} - ${_days(o)} day(s)', style: const TextStyle(color: Colors.white70, fontSize: 12)),
      Text('Location: ${o['patientLocation'] ?? ''}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
      Text('Client: ${o['clientName'] ?? ''} - ${o['clientPhone'] ?? ''}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
      const SizedBox(height: 12),
      if (['accepted', 'on_the_way', 'arrived'].contains(s)) Container(width: double.infinity, padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: s == 'arrived' ? Colors.green : Colors.blue, borderRadius: BorderRadius.circular(10)), child: Row(children: [Icon(s == 'arrived' ? Icons.check_circle : Icons.location_on, color: Colors.white), const SizedBox(width: 8), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(s == 'arrived' ? 'You have arrived' : (o['proximityMessage'] ?? 'On the way'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), Text(s == 'arrived' ? 'You are at client home now' : (o['proximityEta'] ?? ''), style: const TextStyle(color: Colors.white70, fontSize: 12)), const SizedBox(height: 6), LinearProgressIndicator(value: dist > 0 ? ((5000 - dist) / 5000).clamp(0.0, 1.0) : (s == 'arrived' ? 1.0 : 0.0), backgroundColor: Colors.white30, valueColor: const AlwaysStoppedAnimation<Color>(Colors.white))]))])),
      if (['accepted', 'on_the_way', 'arrived'].contains(s)) const SizedBox(height: 12),
      Row(children: [Expanded(child: _timelineItem('Pending', step >= 0)), Expanded(child: _timelineItem('Accepted', step >= 1)), Expanded(child: _timelineItem('Arrived', step >= 2)), Expanded(child: _timelineItem('Work Done', step >= 3)), Expanded(child: _timelineItem('Client OK', step >= 4)), Expanded(child: _timelineItem('Cash + Rated', step >= 5))]),
      const SizedBox(height: 12),
      Container(width: double.infinity, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.black.withOpacity(0.35), borderRadius: BorderRadius.circular(8)), child: Row(children: [const Icon(Icons.account_balance_wallet, color: Colors.yellow, size: 18), const SizedBox(width: 8), Expanded(child: Text('Cash to receive: GHS ${cash.toStringAsFixed(2)}', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13)))])),
      if (_timerStarted(o)) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_timerRunning(o) ? 'WORKING - ${_remainingText(o)} - YOU ARE LOCKED' : 'TIME REACHED - Work Done now open', style: const TextStyle(color: Colors.orange, fontSize: 11, fontWeight: FontWeight.bold))),
      if (o['arrivedBy'] == 'system_auto') const Padding(padding: EdgeInsets.only(top: 8), child: Text('System marked Arrived automatically - You reached client home', style: TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.bold))),
      if (o['startWorkBy'] == 'system_auto') const Padding(padding: EdgeInsets.only(top: 8), child: Text('System auto-started work - You stayed 2 mins', style: TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.bold))),
      if (s == 'cancel_requested') Padding(padding: const EdgeInsets.only(top: 8), child: Text(cancelByClient ? 'Client want cancel - Agree or Reject? Waiting CEO after you agree.' : 'You requested cancel - Waiting Client agree + CEO approve.', style: const TextStyle(color: Colors.purpleAccent, fontSize: 11, fontWeight: FontWeight.bold))),
      const SizedBox(height: 10),
      if (s == 'pending') Row(children: [Expanded(child: ElevatedButton(onPressed: () => _accept(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept', style: TextStyle(color: Colors.white)))), const SizedBox(width: 8), Expanded(child: ElevatedButton(onPressed: () => _reject(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject', style: TextStyle(color: Colors.white))))]),
      if (s == 'accepted') Row(children: [Expanded(child: ElevatedButton(onPressed: () => _onTheWay(o), child: const Text('On The Way'))), const SizedBox(width: 8), Expanded(child: OutlinedButton(onPressed: () => _requestCancel(o), style: OutlinedButton.styleFrom(foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)), child: const Text('Request Cancel')))]),
      if (s == 'on_the_way') Row(children: [Expanded(child: ElevatedButton(onPressed: () => _manualArrived(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('I Arrived', style: TextStyle(color: Colors.white)))), const SizedBox(width: 8), Expanded(child: OutlinedButton(onPressed: () => _requestCancel(o), style: OutlinedButton.styleFrom(foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)), child: const Text('Request Cancel')))]),
      if (s == 'arrived') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _startWork(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.blue), child: const Text('Start Work', style: TextStyle(color: Colors.white)))),
      if (s == 'in_progress') Column(children: [Text('Timer: ${_remainingText(o)}', style: const TextStyle(color: Colors.white70)), const SizedBox(height: 8), SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _closeWork(o), child: const Text('Close Work'))), const SizedBox(height: 8), SizedBox(width: double.infinity, child: OutlinedButton(onPressed: () => _requestCancel(o), style: OutlinedButton.styleFrom(foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)), child: const Text('Request Cancel (Need Client + CEO)')))]),
      if (s == 'close') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _workDone(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Work Done', style: TextStyle(color: Colors.white)))),
      if (s == 'work_done_by_nurse') const Text('Waiting client confirm + cash', style: TextStyle(color: Colors.orange)),
      if (s == 'client_confirmed_finished') const Text('Client confirmed - Waiting cash confirm', style: TextStyle(color: Colors.orange)),
      if (s == 'cash_confirmed') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _confirmCashReceived(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Confirm Cash Received', style: TextStyle(color: Colors.white)))),
      if (s == 'cancel_requested' && cancelByClient) Row(children: [Expanded(child: ElevatedButton(onPressed: () => _agreeClientCancel(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.purple), child: const Text('Agree Cancel', style: TextStyle(color: Colors.white)))), const SizedBox(width: 8), Expanded(child: ElevatedButton(onPressed: () => _rejectCancelRequest(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Reject - Continue', style: TextStyle(color: Colors.white))))]),
      if (o['rating'] != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Client rated: ${o['rating']} / 5 - ${o['ratingComment'] ?? ''}', style: const TextStyle(color: Colors.amber))),
    ]));
  }
}
