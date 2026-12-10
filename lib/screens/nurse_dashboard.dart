import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'sound_settings.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

/// Nurse Dashboard - FULL FILE - PATCHED
/// PATCHED ONLY: CEO CENTRAL EVIDENCE BRIDGE - AUTO, NO MANUAL PRESS
/// MENU: my_job_offer / nurse_settings / sos / nurse_group_chat / sound_settings / nurse_complaint
/// MAP: Whole space = Google Live Map. Cards AUTO-HIDE when booking ACTIVE, + MANUAL HIDE button always.
/// TOP: Owner photo + name + specialty + AVERAGE STAR FROM CLIENTS attached to photo, LIVE.
/// NAV MODE: Active (Accepted/OnWay/Arrived/InProgress) -> clear map + NAVIGATE pill. Completed -> cards come back.
/// MANUAL: Tap Hide - Clear Map anytime, tap Show Cards to bring back.
/// SAVE/READ LOGIC FOR BOOKINGS: UNTOUCHED
/// AUTO ARRIVAL: 100m -> auto Arrived green
/// AUTO START WORK: stays 2 mins after Arrived -> auto Start Work + Timer
/// UBER JOURNEY: 5km / 2km / 1km / 500m / 200m / Arrived
/// CEO BRIDGE: _syncCeoCentral + _logCeoEvidence + nurse_locations GPS - CEO Progress auto-marks itself

class NurseDashboardScreen extends StatefulWidget {
  const NurseDashboardScreen({super.key});
  @override
  State<NurseDashboardScreen> createState() => _NurseDashboardScreenState();
}

class _NurseDashboardScreenState extends State<NurseDashboardScreen> {
  List<Map<String, dynamic>> _offers = [];
  final Map<String, int> _lastStep = {};
  bool _firstLoadDone = false;
  bool _loading = true;
  String ownerUid = '';
  String ownerPhone = '';
  String ownerName = '';
  String ownerPhoto = '';
  String _tab = 'My Bookings';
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

  double _ownerRating = 0;
  double _ownerRatingCount = 0;
  String _ownerSpecialty = 'Home Nursing';
  StreamSubscription<DatabaseEvent>? _ownerRatingSub;
  StreamSubscription<DatabaseEvent>? _ratingDetailSub;

  // ===== ONLINE / OFFLINE =====
  bool _isOnline = true;
  bool _onlineSaving = false;

  bool _asBool(dynamic v, bool fallback) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) {
      final s = v.toLowerCase().trim();
      if (['true', '1', 'online', 'available'].contains(s)) return true;
      if (['false', '0', 'offline', 'busy'].contains(s)) return false;
    }
    return fallback;
  }

  // ===== HIDE / SHOW CARDS - MANUAL + AUTO =====
  bool _hideCardsManual = false;
  bool _showDetailsInNav = false;

  GoogleMapController? _mapController;
  double? _nurseLat;
  double? _nurseLng;
  StreamSubscription<Position>? _nursePosSub;
  Set<Marker> _mapMarkers = {};
  bool _mapMovedToNurse = false;

  final Color darkPink = const Color(0xFF8E0038);
  final Color darkBg = const Color(0xFF4A001E);
  final Color cardBg = const Color(0xFF5A0A2E);
  final Color yellowBtn = const Color(0xFFFFC107);
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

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
    _arrivalTimer?.cancel();
    _nursePosSub?.cancel();
    _ownerRatingSub?.cancel();
    _ratingDetailSub?.cancel();
    _mapController?.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    ownerUid = FirebaseAuth.instance.currentUser?.uid ?? prefs.getString('uid') ?? prefs.getString('nurseUid') ?? '';
    ownerPhone = prefs.getString('phone') ?? prefs.getString('nursePhone') ?? FirebaseAuth.instance.currentUser?.phoneNumber ?? '';
    ownerName = prefs.getString('name') ?? prefs.getString('nurseName') ?? '';
    ownerPhoto = prefs.getString('photo') ?? prefs.getString('photoUrl') ?? '';
    _startLive();
    _loadOwnerProfile();
    _listenOwnerRating();
    _listenLiveRatingRecomputed();
    await _loadAll();
    _startNurseLiveMap();
  }

  Future<void> _loadOwnerProfile() async {
    if (ownerUid.isEmpty) return;
    try {
      final snap = await FirebaseDatabase.instance.ref('nurses/$ownerUid').get();
      if (snap.exists && snap.value is Map) {
        final m = Map<String, dynamic>.from(snap.value as Map);
        if (mounted) setState(() {
          if ((m['photo'] ?? m['photoURL'] ?? m['photoUrl'] ?? '').toString().isNotEmpty) ownerPhoto = (m['photo'] ?? m['photoURL'] ?? m['photoUrl']).toString();
          if ((m['name'] ?? m['fullName'] ?? '').toString().isNotEmpty) ownerName = (m['name'] ?? m['fullName']).toString();
          _ownerRating = _num(m['ratingAvg'] ?? m['rating'] ?? m['averageRating'] ?? 0);
          _ownerRatingCount = _num(m['ratingCount'] ?? 0);
          _ownerSpecialty = (m['specialty'] ?? m['specialisation'] ?? 'Home Nursing').toString();
          _isOnline = _asBool(m['online'] ?? m['isOnline'] ?? m['is_online'], _isOnline);
          if ((m['availability'] ?? '').toString().toLowerCase() == 'offline') _isOnline = false;
        });
      }
    } catch (_) {}


  void _listenOwnerRating() {
    if (ownerUid.isEmpty) return;
    _ownerRatingSub?.cancel();
    _ratingDetailSub?.cancel();
    _ownerRatingSub = FirebaseDatabase.instance.ref('nurses/$ownerUid').onValue.listen((e) {
      if (e.snapshot.value is! Map) return;
      final m = Map<String, dynamic>.from(e.snapshot.value as Map);
      if (!mounted) return;
      setState(() {
        _ownerRating = _num(m['ratingAvg'] ?? m['rating'] ?? m['averageRating'] ?? 0);
        _ownerRatingCount = _num(m['ratingCount'] ?? 0);
        if ((m['photo'] ?? m['photoURL'] ?? m['photoUrl'] ?? '').toString().isNotEmpty) ownerPhoto = (m['photo'] ?? m['photoURL'] ?? m['photoUrl']).toString();
        if ((m['name'] ?? m['fullName'] ?? '').toString().isNotEmpty) ownerName = (m['name'] ?? m['fullName']).toString();
        _ownerSpecialty = (m['specialty'] ?? m['specialisation'] ?? _ownerSpecialty).toString();
        _isOnline = _asBool(m['online'] ?? m['isOnline'] ?? m['is_online'], _isOnline);
        if ((m['availability'] ?? '').toString().toLowerCase() == 'offline') _isOnline = false;
      });
    });
  }

  void _listenLiveRatingRecomputed() {
    final Map<String, double> vals = {};
    void recompute() {
      if (vals.isEmpty) return;
      final sum = vals.values.fold<double>(0, (a, b) => a + b);
      if (mounted) setState(() { _ownerRating = sum / vals.length; _ownerRatingCount = vals.length.toDouble(); });
    }
    void addFrom(dynamic v, String key) {
      if (v is Map) {
        final m = Map<String, dynamic>.from(v.map((k, vv) => MapEntry(k.toString(), vv)));
        final nid = (m['nurseId'] ?? m['nurseUid'] ?? '').toString();
        final r = double.tryParse('${m['rating'] ?? m['stars'] ?? m['ratingValue'] ?? ''}') ?? 0;
        if (r > 0 && (nid.isEmpty || nid == ownerUid)) vals[key] = r;
      } else if (v is num && v > 0) {
        vals[key] = v.toDouble();
      }
    }
    final db = FirebaseDatabase.instance;
    _ratingDetailSub = db.ref('ratings').onValue.listen((e) {
      if (e.snapshot.value is Map) (e.snapshot.value as Map).forEach((k, v) => addFrom(v, 'ratings/$k'));
      recompute();
    });
    db.ref('nurseRatings/$ownerUid').onValue.listen((e) {
      if (e.snapshot.value is Map) (e.snapshot.value as Map).forEach((k, v) => addFrom(v, 'nurseRatings/$k'));
      recompute();
    });
    db.ref('ratingsByNurse/$ownerUid').onValue.listen((e) {
      if (e.snapshot.value is Map) (e.snapshot.value as Map).forEach((k, v) => addFrom(v, 'ratingsByNurse/$k'));
      recompute();
    });
    db.ref('bookings').onValue.listen((e) {
      if (e.snapshot.value is Map) (e.snapshot.value as Map).forEach((k, v) { if (v is Map) { final m = Map<String, dynamic>.from(v.map((kk, vv) => MapEntry(kk.toString(), vv))); if ((m['nurseId'] ?? m['nurseUid'] ?? '').toString() == ownerUid && double.tryParse('${m['rating'] ?? ''}') != null) vals['booking/$k'] = double.parse('${m['rating']}'); } });
      recompute();
    });
    FirebaseFirestore.instance.collection('ratings').where('nurseId', isEqualTo: ownerUid).snapshots().listen((s) {
      for (final d in s.docs) { final m = d.data(); final r = double.tryParse('${m['rating'] ?? m['stars'] ?? ''}') ?? 0; if (r > 0) vals['fs/${d.id}'] = r; }
      recompute();
    });
  }

  Future<void> _startNurseLiveMap() async {
    try {
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return;
      if (!await Geolocator.isLocationServiceEnabled()) return;
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
      _onNursePos(pos);
      _nursePosSub = Geolocator.getPositionStream(locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 10)).listen(_onNursePos);
    } catch (_) {}
  }

  void _onNursePos(Position pos) {
    if (!mounted) return;
    setState(() { _nurseLat = pos.latitude; _nurseLng = pos.longitude; });
    // ===== PATCHED: AUTO GPS EVIDENCE for CEO - same booking ID, every 10m move =====
    final activeGps = _activeBookingForMap;
    if (activeGps != null) { final bidGps = _id(activeGps); FirebaseDatabase.instance.ref('nurse_locations/$bidGps').set({'lat': pos.latitude, 'lng': pos.longitude, 'nurseName': ownerName, 'updatedAt': DateTime.now().millisecondsSinceEpoch}).catchError((_) {}); }
    _updateMapMarkers();
    if (!_mapMovedToNurse && _mapController != null && _nurseLat != null) {
      _mapMovedToNurse = true;
      _mapController!.animateCamera(CameraUpdate.newLatLngZoom(LatLng(_nurseLat!, _nurseLng!), 14));
    }
  }

  Map<String, dynamic>? get _activeBookingForMap {
    try { return _offers.firstWhere((e) => ['accepted', 'on_the_way', 'arrived', 'in_progress', 'close'].contains(_normStatus(e))); } catch (_) { return null; }
  }

  void _updateMapMarkers() {
    if (_nurseLat == null || _nurseLng == null) return;
    final Set<Marker> m = {};
    m.add(Marker(markerId: const MarkerId('nurse'), position: LatLng(_nurseLat!, _nurseLng!), infoWindow: InfoWindow(title: 'You - ${ownerName.isEmpty ? 'Nurse' : ownerName}', snippet: 'Live nurse location'), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure)));
    final active = _activeBookingForMap;
    if (active != null) {
      final pLat = _num(active['patientLat'] ?? active['patientLatitude']);
      final pLng = _num(active['patientLng'] ?? active['patientLongitude']);
      if (pLat != 0 && pLng != 0) {
        m.add(Marker(markerId: const MarkerId('patient'), position: LatLng(pLat, pLng), infoWindow: InfoWindow(title: 'Patient - ${active['patientName'] ?? active['clientName'] ?? ''}', snippet: '${active['patientLocation'] ?? ''}'), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed), onTap: () => _toast('Patient: ${active['patientName'] ?? active['clientName'] ?? ''} - ${active['patientLocation'] ?? ''}')));
      }
    }
    if (mounted) setState(() => _mapMarkers = m);
  }

  void _focusPatientOnMap() {
    final active = _activeBookingForMap;
    if (active == null) { _toast('No active booking yet - Map go show patient when you accept job'); return; }
    final pLat = _num(active['patientLat'] ?? active['patientLatitude']);
    final pLng = _num(active['patientLng'] ?? active['patientLongitude']);
    if (pLat == 0 || pLng == 0) { _toast('Patient location never set yet - use patient address text'); return; }
    _mapController?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(pLat, pLng), 15));
  }

  void _focusMeOnMap() {
    if (_nurseLat == null || _nurseLng == null) { _toast('Waiting for your GPS...'); return; }
    _mapController?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(_nurseLat!, _nurseLng!), 15));
  }

  Future<void> _openGoogleNavigation() async {
    final active = _activeBookingForMap;
    if (active == null) { _toast('No active booking to navigate to'); return; }
    final pLat = _num(active['patientLat'] ?? active['patientLatitude']);
    final pLng = _num(active['patientLng'] ?? active['patientLongitude']);
    final addr = (active['patientLocation'] ?? active['location'] ?? '').toString();
    Uri uri;
    if (pLat != 0 && pLng != 0) { uri = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$pLat,$pLng&travelmode=driving'); }
    else if (addr.isNotEmpty) { uri = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=${Uri.encodeComponent(addr)}&travelmode=driving'); }
    else { _toast('Patient location never set yet'); return; }
    try { if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication); else _toast('Cannot open Google Maps'); } catch (_) { _toast('Cannot open Google Maps'); }
  }

  List<String> get _myKeys {
    final phoneKey = ownerPhone.replaceAll(RegExp(r'[^0-9]'), '');
    final keys = <String>[ownerUid];
    if (phoneKey.isNotEmpty && phoneKey != ownerUid) keys.add(phoneKey);
    if (phoneKey.length > 9) { final short = phoneKey.substring(phoneKey.length - 9); if (!keys.contains(short)) keys.add(short); }
    if (phoneKey.startsWith('233') && phoneKey.length > 3) { final g = '0${phoneKey.substring(3)}'; if (!keys.contains(g)) keys.add(g); }
    return keys.where((e) => e.isNotEmpty).toList();
  }

  void _startLive() {
    final uid = ownerUid.isNotEmpty ? ownerUid : FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) return;
    try { _liveSub = FirebaseDatabase.instance.ref('bookingsByNurse/$uid').onValue.listen((_) => _loadAll()); } catch (_) {}
  }

  void _startLiveFromClient(String clientEmailKey) {
    if (clientEmailKey.isEmpty) return;
    try { _liveClientSub?.cancel(); _liveClientSub = FirebaseDatabase.instance.ref('bookingsByClient/$clientEmailKey').onValue.listen((_) => _loadAll()); } catch (_) {}
  }


  Map<String, dynamic> _mergeBooking(Map<String, dynamic> existing, Map<String, dynamic> incoming) {
    final oldStep = _step(existing); final newStep = _step(incoming);
    final out = Map<String, dynamic>.from(existing);
    incoming.forEach((k, v) { if (v == null) return; if (v is String && v.isEmpty) return; if (k == 'status') return;
      if ((k == 'clientConfirmedFinished' || k == 'clientOK' || k == 'cashReceivedByNurse' || k == 'nurseConfirmedCash' || k == 'cashPaidToNurse' || k == 'cashConfirmedByClient' || k == 'rated') && v == true) { out[k] = true; return; }
      if (out[k] == null || (out[k] is String && out[k].toString().isEmpty)) out[k] = v; else if (newStep >= oldStep) out[k] = v; });
    if (newStep > oldStep) out['status'] = incoming['status'];
    else if (newStep == oldStep && incoming['status'] != null) { final inT = int.tryParse('${incoming['lastChangedAt'] ?? incoming['updatedAt'] ?? 0}') ?? 0; final outT = int.tryParse('${out['lastChangedAt'] ?? out['updatedAt'] ?? 0}') ?? 0; if (inT >= outT) out['status'] = incoming['status']; }
    if ((out['cashReceivedByNurse'] == true || out['nurseConfirmedCash'] == true) && _step(out) < 5) out['status'] = 'cash_received_by_nurse';
    else if ((out['clientConfirmedFinished'] == true || out['clientOK'] == true) && _step(out) < 4) out['status'] = 'client_confirmed_finished';
    return out;
  }

  Future<void> _loadAll() async {
    await _getAllIdentities();
    if (mounted) setState(() => _loading = false);
    _updateMapMarkers();
  }
    Future<void> _getAllIdentities() async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isNotEmpty) ownerUid = uid;
    final myKeys = _myKeys;
    List<Map<String, dynamic>> rtBooked = [];
    try {
      final db = FirebaseDatabase.instance;
      final List<Future<DataSnapshot>> futures = [];
      for (final k in myKeys) { futures.add(db.ref('bookingsByNurse/$k').get()); futures.add(db.ref('nurseBookings/$k').get()); }
      final results = await Future.wait(futures);
      for (final snap in results) {
        if (!snap.exists) continue;
        final val = snap.value;
        if (val is Map) { for (final entry in val.entries) { final v = entry.value; if (v is Map) { final m = Map<String, dynamic>.from(v); m['__id'] = entry.key.toString(); rtBooked.add(m); } } }
      }
    } catch (_) {}
    try {
      final db = FirebaseDatabase.instance;
      final Set<String> clientKeys = {};
      for (final m in rtBooked) { final ek = _clientEmailKey(m); if (ek.isNotEmpty) clientKeys.add(ek); final cu = (m['clientId'] ?? m['clientUid'] ?? m['userId'] ?? '').toString(); if (cu.isNotEmpty) clientKeys.add(cu); }
      for (final ck in clientKeys) {
        _startLiveFromClient(ck);
        try { final s1 = await db.ref('bookingsByClient/$ck').get(); if (s1.exists && s1.value is Map) { (s1.value as Map).forEach((k, v) { if (v is Map) { final m = Map<String, dynamic>.from(v); m['__id'] = k.toString(); rtBooked.add(m); } }); } } catch (_) {}
        try { final s2 = await db.ref('clientBookings/$ck').get(); if (s2.exists && s2.value is Map) { (s2.value as Map).forEach((k, v) { if (v is Map) { final m = Map<String, dynamic>.from(v); m['__id'] = k.toString(); rtBooked.add(m); } }); } } catch (_) {}
      }
    } catch (_) {}
    // Firestore copies too - client confirms/cash/rating are written here as well as RTDB.
    try {
      final fs = FirebaseFirestore.instance;
      for (final k in myKeys) {
        for (final coll in ['bookings']) {
          try { final s = await fs.collection('bookingsByNurse').doc(k).collection(coll).get(); for (final d in s.docs) { final m = Map<String, dynamic>.from(d.data()); m['__id'] = d.id; rtBooked.add(m); } } catch (_) {}
        }
        try { final s = await fs.collection('job_offers').doc(k).collection('offers').get(); for (final d in s.docs) { final m = Map<String, dynamic>.from(d.data()); m['__id'] = d.id; rtBooked.add(m); } } catch (_) {}
      }
    } catch (_) {}
    final Map<String, Map<String, dynamic>> seen = {};
    for (final m in rtBooked) {
      final id = m['__id'].toString();
      final nid = (m['nurseId'] ?? '').toString();
      if (nid.isNotEmpty && nid != ownerUid && !_myKeys.contains(nid)) { if (!seen.containsKey(id)) continue; }
      if (!seen.containsKey(id)) { seen[id] = m; } else { seen[id] = _mergeBooking(seen[id]!, m); }
    }
    _offers = seen.values.toList();
    _offers.sort((a, b) => _time(b).compareTo(_time(a)));
    for (final o in _offers) { final id = _id(o); final step = _step(o); if (_firstLoadDone && _lastStep.containsKey(id) && _lastStep[id] != step) { SoundService.playStep(step); } _lastStep[id] = step; }
    _firstLoadDone = true;
    if (_monitoringBooking != null) { final mid = _id(_monitoringBooking!); final found = _offers.where((e) => _id(e) == mid); if (found.isNotEmpty) _monitoringBooking = Map<String, dynamic>.from(found.first); }
    if (mounted) setState(() {});
  }

  Future<void> _toggleOnline(bool value) async {
    if (_onlineSaving || ownerUid.isEmpty) return;
    if (!value && _activeBookingForMap != null) { _toast('You have an active booking - finish it before going Offline'); return; }
    final prev = _isOnline;
    setState(() { _isOnline = value; _onlineSaving = true; });
    final now = DateTime.now().millisecondsSinceEpoch;
    final data = {'online': value, 'isOnline': value, 'is_online': value, 'availability': value ? 'Available' : 'Offline', 'onlineUpdatedAt': now, if (value) 'lastOnlineAt': now, if (!value) 'lastOfflineAt': now};
    try {
      await FirebaseDatabase.instance.ref('nurses/$ownerUid').update(data);
      await FirebaseFirestore.instance.collection('nurses').doc(ownerUid).set(data, SetOptions(merge: true));
      _toast(value ? 'You are ONLINE - clients can see you' : 'You are OFFLINE - clients cannot see you');
    } catch (_) {
      if (mounted) setState(() => _isOnline = prev);
      _toast('Could not change status - try again');
    }
    if (mounted) setState(() => _onlineSaving = false);
  }

  void _openMenu() { _scaffoldKey.currentState?.openDrawer(); }
  void _goMenu(String route, String label) { Navigator.pop(context); try { Navigator.pushNamed(context, route); } catch (_) { _toast('Open $label - add route $route for main.dart'); } }
  void _openSettings() { _goMenu('/nurse-settings', 'Nurse Settings'); }
  void _openNotifications() {
    final notifs = _offers.take(10).toList();
    showModalBottomSheet(context: context, backgroundColor: cardBg, shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))), builder: (_) => Padding(padding: const EdgeInsets.all(16), child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('Notifications', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18)), const SizedBox(height: 12), if (notifs.isEmpty) const Text('No notifications yet. New bookings go show here.', style: TextStyle(color: Colors.white70)), ...notifs.map((o) => ListTile(title: Text('${_id(o)} - ${o['clientName'] ?? ''}', style: const TextStyle(color: Colors.white)), subtitle: Text('Status: ${_normStatus(o)}', style: const TextStyle(color: Colors.white70))))])));
  }

  Future<void> _seeJobOffers() async {
    _toast('Checking job offers...'); await _loadAll(); if (!mounted) return;
    try { Navigator.pushNamed(context, '/my-job-offer'); } catch (_) {}
    if (_offers.isEmpty) { _toast('No job offers yet - UID: $ownerUid - Check if client booked YOU'); return; }
    setState(() => _tab = 'My Bookings'); _toast('${_offers.length} job offer(s) found');
  }

  void _onTabChanged(String tab) { setState(() => _tab = tab); _toast(tab == 'My Bookings' ? 'Showing My Bookings' : 'Showing History'); }

  String _normStatus(Map o) {
    if (o['cashReceivedByNurse'] == true || o['nurseConfirmedCash'] == true) return (o['rated'] == true || o['rating'] != null) ? 'completed' : 'cash_received_by_nurse';
    if ((o['clientConfirmedFinished'] == true || o['clientOK'] == true) && (o['status'] ?? '').toString().toLowerCase().trim() == 'work_done_by_nurse') return 'client_confirmed_finished';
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
  int _time(Map o) => int.tryParse('${o['createdAt'] ?? o['time'] ?? 0}') ?? 0;
  String _id(Map o) => (o['__id'] ?? o['bookingId'] ?? o['id'] ?? '').toString();
  int _days(Map m) { final d = _num(m['days'] ?? m['durationDays'] ?? 1); return d <= 0 ? 1 : d.toInt(); }
  int _startAt(Map m) { final v = m['startWorkAt'] ?? m['workStartedAt'] ?? 0; if (v is int) return v; return int.tryParse(v.toString()) ?? 0; }
  int _endAt(Map m) { final v = m['expectedEndAt'] ?? 0; if (v is int && v > 0) return v; final s = _startAt(m); if (s > 0) return s + (_days(m) * 24 * 60 * 60 * 1000); return 0; }
  bool _timerStarted(Map m) => _startAt(m) > 0;
  bool _timerRunning(Map m) => _timerStarted(m) && !_timerDone(m);
  bool _timerDone(Map m) { final e = _endAt(m); if (e <= 0) return false; return DateTime.now().millisecondsSinceEpoch >= e; }
  String _remainingText(Map m) {
    final e = _endAt(m); if (e <= 0) return '';
    final diff = e - DateTime.now().millisecondsSinceEpoch; if (diff <= 0) return 'Time reached - Work Done now open';
    final days = diff ~/ (24 * 60 * 60 * 1000); final hours = (diff % (24 * 60 * 60 * 1000)) ~/ (60 * 60 * 1000); final mins = (diff % (60 * 60 * 1000)) ~/ (60 * 1000);
    if (days > 0) return '$days days $hours hrs left'; if (hours > 0) return '$hours hrs $mins mins left'; return '$mins mins left';
  }
  String _clientEmailKey(Map o) => (o['clientEmail'] ?? '').toString().trim().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
  void _toast(String m) { if (!mounted) return; ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m))); }

  Future<void> _startArrivalMonitoring(Map o) async {
    _monitoringBooking = Map<String, dynamic>.from(o); _arrivalAlreadyMarked = false; _startWorkAlreadyMarked = false; _arrivedAtTime = null; _cachedPatientLat = null; _cachedPatientLng = null; _lastProximityStage = ''; _arrivalTimer?.cancel();
    LocationPermission perm = await Geolocator.checkPermission(); if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    if (perm == LocationPermission.deniedForever || perm == LocationPermission.denied) { _toast('Give location permission - System need am to auto-mark Arrived'); return; }
    final serviceOn = await Geolocator.isLocationServiceEnabled(); if (!serviceOn) { _toast('Turn on Location - System monitoring need am'); return; }
    _arrivalTimer = Timer.periodic(const Duration(seconds: 10), (_) => _checkArrival()); _toast('System monitoring started - Arrived go mark green when you reach client home');
  }

  Future<void> _checkArrival() async {
    if (_monitoringBooking == null) return; final o = _monitoringBooking!; final s = _normStatus(o);
    if (['cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'cancel_requested', 'cancel_pending_ceo', 'completed', 'cash_received_by_nurse'].contains(s)) { _arrivalTimer?.cancel(); return; }
    if (s == 'on_the_way' && !_arrivalAlreadyMarked) { final dist = await _distanceToPatient(o); if (dist == null) return; await _sendProximityUpdate(o, dist); if (dist <= _arrivalRadiusMeters) await _autoMarkArrived(o, dist); return; }
    if (s == 'arrived' && !_startWorkAlreadyMarked) {
      if (_arrivedAtTime == null) { final at = o['arrivedAt']; if (at != null) _arrivedAtTime = DateTime.fromMillisecondsSinceEpoch(int.tryParse(at.toString()) ?? DateTime.now().millisecondsSinceEpoch); else _arrivedAtTime = DateTime.now(); }
      final dist = await _distanceToPatient(o); if (dist == null) return;
      if (dist <= _arrivalRadiusMeters) { final stayed = DateTime.now().difference(_arrivedAtTime!).inMinutes; if (stayed >= 2) await _autoMarkStartWork(o); } else { _arrivedAtTime = DateTime.now(); } return;
    }
    if (['in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed'].contains(s)) _arrivalTimer?.cancel();
  }

  Future<double?> _distanceToPatient(Map o) async {
    try {
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
      double patientLat = _num(o['patientLat'] ?? o['patientLatitude']); double patientLng = _num(o['patientLng'] ?? o['patientLongitude']);
      if (_cachedPatientLat != null && _cachedPatientLng != null) { patientLat = _cachedPatientLat!; patientLng = _cachedPatientLng!; }
      else if (patientLat == 0 || patientLng == 0) {
        final patientLocationText = (o['patientLocation'] ?? o['location'] ?? '').toString(); if (patientLocationText.isEmpty) return null;
        final locs = await locationFromAddress(patientLocationText); if (locs.isEmpty) return null;
        patientLat = locs.first.latitude; patientLng = locs.first.longitude; _cachedPatientLat = patientLat; _cachedPatientLng = patientLng;
        try { await FirebaseFirestore.instance.collection('bookingsByNurse').doc(ownerUid).collection('bookings').doc(_id(o)).set({'patientLat': patientLat, 'patientLng': patientLng}, SetOptions(merge: true)); } catch (_) {}
      } else { _cachedPatientLat = patientLat; _cachedPatientLng = patientLng; }
      final distance = Geolocator.distanceBetween(pos.latitude, pos.longitude, patientLat, patientLng);
      try { await FirebaseFirestore.instance.collection('bookingsByNurse').doc(ownerUid).collection('bookings').doc(_id(o)).set({'nurseLiveLat': pos.latitude, 'nurseLiveLng': pos.longitude, 'nurseDistanceMeters': distance, 'nurseLocationUpdatedAt': DateTime.now().millisecondsSinceEpoch}, SetOptions(merge: true)); } catch (_) {}
      return distance;
    } catch (_) { return null; }
  }

  Future<void> _sendProximityUpdate(Map o, double distanceMeters) async {
    String stage = ''; String message = ''; String eta = '';
    if (distanceMeters > 5000) return;
    else if (distanceMeters > 2000) { stage = '5km'; message = 'Nurse is on the way to you'; eta = '${(distanceMeters / 1000).toStringAsFixed(1)} km away - ~${(distanceMeters / 1000 * 3).toInt()} mins'; }
    else if (distanceMeters > 1000) { stage = '2km'; message = 'Nurse is getting closer to you'; eta = '${(distanceMeters / 1000).toStringAsFixed(1)} km away - ~${(distanceMeters / 1000 * 3).toInt()} mins'; }
    else if (distanceMeters > 500) { stage = '1km'; message = 'Nurse is closer to you'; eta = '${(distanceMeters / 1000).toStringAsFixed(1)} km away - ~3 mins'; }
    else if (distanceMeters > 200) { stage = '500m'; message = 'Nurse is very close to you'; eta = '${distanceMeters.toInt()}m away - ~2 mins'; }
    else if (distanceMeters > 100) { stage = '200m'; message = 'Nurse is almost here'; eta = '${distanceMeters.toInt()}m away - ~1 min'; }
    else return;
    if (stage == _lastProximityStage) return; _lastProximityStage = stage;
    final now = DateTime.now().millisecondsSinceEpoch;
    final payload = {'proximityStage': stage, 'proximityMessage': message, 'proximityEta': eta, 'nurseDistanceMeters': distanceMeters, 'nurseDistanceKm': distanceMeters / 1000, 'lastProximityAt': now, 'journeyUpdate': '$message - $eta'};
    try { final fs = FirebaseFirestore.instance; final id = _id(o); await fs.collection('bookingsByNurse').doc(ownerUid).collection('bookings').doc(id).set(payload, SetOptions(merge: true)); await fs.collection('job_offers').doc(ownerUid).collection('offers').doc(id).set(payload, SetOptions(merge: true)); final emailKey = _clientEmailKey(o); if (emailKey.isNotEmpty) await fs.collection('bookingsByClient').doc(emailKey).collection('bookings').doc(id).set(payload, SetOptions(merge: true)); await fs.collection('ceoBookings').doc(id).set(payload, SetOptions(merge: true)); } catch (_) {}
    try { final db = FirebaseDatabase.instance; final id = _id(o); await db.ref('bookingsByNurse/$ownerUid/$id').update(payload); final emailKey = _clientEmailKey(o); if (emailKey.isNotEmpty) await db.ref('bookingsByClient/$emailKey/$id').update(payload); await db.ref('ceoBookings/$id').update(payload); await db.ref('ceoNotifications/$id').update({'bookingId': id, 'type': 'journey_update', 'status': _normStatus(o), 'message': 'Journey: $message - $eta', 'seen': false, 'updatedAt': now}); } catch (_) {}
  }
    Future<void> _autoMarkArrived(Map o, double distance) async {
    if (_arrivalAlreadyMarked) return; _arrivalAlreadyMarked = true; _arrivedAtTime = DateTime.now(); final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'arrived', extra: {'arrivedAt': now, 'arrivedBy': 'system_auto', 'arrivedAuto': true, 'arrivalDistanceMeters': distance, 'arrivalNote': 'System marked Arrived - Nurse reached client home within ${distance.toStringAsFixed(0)}m', 'proximityStage': 'arrived', 'proximityMessage': 'Nurse has arrived', 'proximityEta': 'Your nurse is at your home now', 'journeyUpdate': 'Nurse has arrived - Your nurse is at your home now'});
    _toast('System: You don reach client home - Arrived marked green automatically');
  }

  Future<void> _autoMarkStartWork(Map o) async {
    if (_startWorkAlreadyMarked) return; _startWorkAlreadyMarked = true; _arrivalTimer?.cancel(); final now = DateTime.now().millisecondsSinceEpoch; final days = _days(o); final end = now + (days * 24 * 60 * 60 * 1000);
    await _updateStatus(o, 'in_progress', extra: {'workStartedAt': now, 'startWorkAt': now, 'expectedEndAt': end, 'workStartAt': now, 'timerStarted': true, 'startWorkBy': 'system_auto', 'startWorkAuto': true, 'startWorkNote': 'System auto-started work - Nurse stayed 2 mins at client home after Arrived'});
    await _setNurseBusy(ownerUid, true); _toast('System: You stayed 2 mins at client home - Work Started + Timer Start automatically');
  }

  Future<void> _syncToCEO(String bookingId, Map<String, dynamic> payload) async {
    if (bookingId.isEmpty) return;
    try { await FirebaseFirestore.instance.collection('ceoBookings').doc(bookingId).set(payload, SetOptions(merge: true)); await FirebaseFirestore.instance.collection('ceoNotifications').doc(bookingId).set({'bookingId': bookingId, 'type': 'booking_update', 'status': payload['status'], 'seen': false, 'updatedAt': DateTime.now().millisecondsSinceEpoch}, SetOptions(merge: true)); } catch (_) {}
    try { await FirebaseDatabase.instance.ref('ceoBookings/$bookingId').update(payload); await FirebaseDatabase.instance.ref('ceoNotifications/$bookingId').update({'bookingId': bookingId, 'type': 'booking_update', 'status': payload['status'], 'message': 'Booking $bookingId -> ${payload['status']}', 'seen': false, 'updatedAt': DateTime.now().millisecondsSinceEpoch}); } catch (_) {}
  }

  // ===== PATCHED: CEO CENTRAL EVIDENCE BRIDGE - AUTO, NO MANUAL PRESS =====
  Future<void> _logCeoEvidence(String bookingId, String action, String by, {String proof = ''}) async {
    if (bookingId.isEmpty) return;
    try {
      await FirebaseDatabase.instance.ref('booking_events/$bookingId').push().set({'action': action, 'by': by, 'proof': proof, 'createdAt': DateTime.now().millisecondsSinceEpoch});
    } catch (_) {}
  }

  Future<void> _syncCeoCentral(Map o, String bookingId, Map<String, dynamic> payload, {String action = ''}) async {
    if (bookingId.isEmpty) return;
    try {
      await FirebaseDatabase.instance.ref('bookings/$bookingId').update(payload);
      await FirebaseDatabase.instance.ref('bookings/$bookingId').update({'bookingId': bookingId, 'clientName': o['clientName'] ?? o['patientName'] ?? '', 'nurseName': ownerName, 'nursePhone': ownerPhone, 'service': o['service'] ?? o['serviceType'] ?? '', 'amount': o['nurseCash'] ?? o['total'] ?? o['amount'] ?? 0, 'address': o['patientLocation'] ?? o['location'] ?? '', 'clientLat': o['patientLat'] ?? o['patientLatitude'], 'clientLng': o['patientLng'] ?? o['patientLongitude']});
    } catch (_) {}
    if (action.isNotEmpty) await _logCeoEvidence(bookingId, action, 'Nurse - $ownerName', proof: 'Auto from Nurse Dashboard - status: ${payload['status']}');
  }

  Future<void> _syncToClient(Map o, String bookingId, Map<String, dynamic> payload) async {
    final emailKey = _clientEmailKey(o); final clientUid = (o['clientId'] ?? o['clientUid'] ?? o['userId'] ?? '').toString();
    try { final fs = FirebaseFirestore.instance; if (emailKey.isNotEmpty) await fs.collection('bookingsByClient').doc(emailKey).collection('bookings').doc(bookingId).set(payload, SetOptions(merge: true)); if (clientUid.isNotEmpty) await fs.collection('bookingsByClient').doc(clientUid).collection('bookings').doc(bookingId).set(payload, SetOptions(merge: true)); } catch (_) {}
    try { final db = FirebaseDatabase.instance; if (emailKey.isNotEmpty) { await db.ref('bookingsByClient/$emailKey/$bookingId').update(payload); await db.ref('clientBookings/$emailKey/$bookingId').update(payload); } if (clientUid.isNotEmpty) { await db.ref('bookingsByClient/$clientUid/$bookingId').update(payload); await db.ref('clientBookings/$clientUid/$bookingId').update(payload); } } catch (_) {}
  }

  Future<void> _updateStatus(Map o, String newStatus, {Map<String, dynamic>? extra}) async {
    final id = _id(o); if (id.isEmpty) return;
    final nurseId = (o['nurseId'] ?? ownerUid).toString().isNotEmpty ? (o['nurseId'] ?? ownerUid).toString() : ownerUid;
    final now = DateTime.now().millisecondsSinceEpoch;
    final payload = <String, dynamic>{'status': newStatus, 'lastChangedBy': 'nurse', 'lastChangedAt': now, 'updatedAt': now};
    if (extra != null) payload.addAll(extra);
    final idx = _offers.indexWhere((e) => (e['__id'] ?? '') == id);
    if (idx >= 0) { setState(() { _offers[idx]['status'] = newStatus; if (extra != null) _offers[idx].addAll(extra); }); }
    try { final fs = FirebaseFirestore.instance; await fs.collection('bookingsByNurse').doc(nurseId).collection('bookings').doc(id).set(payload, SetOptions(merge: true)); await fs.collection('job_offers').doc(nurseId).collection('offers').doc(id).set(payload, SetOptions(merge: true)); await fs.collection('nurseBookings').doc(nurseId).collection('bookings').doc(id).set(payload, SetOptions(merge: true)); } catch (_) {}
    await _syncToClient(o, id, payload); await _syncToCEO(id, payload);
    // ===== PATCHED: CEO CENTRAL BRIDGE - 1 line =====
    await _syncCeoCentral(o, id, payload, action: 'AUTO: Status -> $newStatus');
    try { final db = FirebaseDatabase.instance; await db.ref('bookingsByNurse/$nurseId/$id').update(payload); await db.ref('nurseBookings/$nurseId/$id').update(payload); for (final k in _myKeys) { if (k != nurseId) { try { await db.ref('bookingsByNurse/$k/$id').update(payload); } catch (_) {} try { await db.ref('nurseBookings/$k/$id').update(payload); } catch (_) {} } } } catch (_) {}
    await _loadAll();
  }

  Future<void> _setNurseBusy(String nurseId, bool busy) async {
    if (nurseId.isEmpty) return; final now = DateTime.now().millisecondsSinceEpoch;
    try { await FirebaseDatabase.instance.ref('nurses/$nurseId').update({'status': busy ? 'busy' : 'available', 'availability': busy ? 'busy' : 'available', 'isBusy': busy, 'updatedAt': now}); await FirebaseDatabase.instance.ref('onlineNurses/$nurseId').update({'status': busy ? 'busy' : 'available', 'isBusy': busy}); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('nurses').doc(nurseId).set({'status': busy ? 'busy' : 'available', 'availability': busy ? 'busy' : 'available', 'isBusy': busy, 'updatedAt': now}, SetOptions(merge: true)); } catch (_) {}
  }

  Future<void> _acceptBooking(Map o) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'accepted', extra: {'acceptedAt': now, 'nurseAccepted': true, 'nurseAcceptedAt': now, 'trackingAllowed': true, 'canClientTrack': true, 'acceptedByNurse': true, 'nurseId': ownerUid.isNotEmpty ? ownerUid : (o['nurseId'] ?? ''), 'nurseName': ownerName, 'nursePhone': ownerPhone, 'nursePhoto': ownerPhoto});
    await _setNurseBusy(ownerUid, true); _toast('Accepted. Tracking unlocked for client.');
  }

  Future<void> _rejectBooking(Map o) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Reject Booking?'), content: const Text('Reject this job? Client go get full 20% refund. You go become Available again.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep Job')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Reject'))]));
    if (ok != true) return; final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'rejected_by_nurse', extra: {'rejectedAt': now, 'rejectedByNurse': true, 'refundStatus': 'refund_requested', 'refundReason': 'nurse_rejected', 'refundRequestedAt': now});
    _arrivalTimer?.cancel(); await _setNurseBusy(ownerUid, false); _toast('Rejected - Client refund go start, you are Available again');
  }

  Future<void> _startWork(Map o) async {
    final now = DateTime.now().millisecondsSinceEpoch; final days = _days(o); final end = now + (days * 24 * 60 * 60 * 1000);
    await _updateStatus(o, 'in_progress', extra: {'workStartedAt': now, 'startWorkAt': now, 'expectedEndAt': end, 'workStartAt': now, 'timerStarted': true});
    _arrivalTimer?.cancel(); await _setNurseBusy(ownerUid, true); _toast('Work Started - Timer Start + Lock');
  }

  Future<void> _workDone(Map o) async {
    if (_timerRunning(o)) { _toast('Work Done LOCKED - ${_remainingText(o)}'); return; }
    await _updateStatus(o, 'work_done_by_nurse', extra: {'workDoneAt': DateTime.now().millisecondsSinceEpoch, 'workFinishedAt': DateTime.now().millisecondsSinceEpoch});
    _toast('Work Done - Waiting client confirm + cash');
  }

  Future<void> _confirmCashReceived(Map o) async {
    if (_timerStarted(o) && !_timerDone(o)) { _toast('Timer never finish yet - ${_remainingText(o)}'); return; }
    if (_normStatus(o) == 'cash_received_by_nurse' || _normStatus(o) == 'completed') { _toast('Cash already confirmed by client - you are Available again.'); await _setNurseBusy(ownerUid, false); return; }
    if (_normStatus(o) != 'cash_confirmed' && _normStatus(o) != 'client_confirmed_finished') { _toast('Wait - Client must confirm finished + cash paid first'); return; }
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Confirm Cash Received?'), content: Text('Confirm you received cash: ${o['nurseCash'] ?? o['payLater'] ?? ''} from client?'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Received'))]));
    if (ok != true) return; final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'cash_received_by_nurse', extra: {'cash80Paid': true, 'cashReceivedAt': now, 'cash80ConfirmedBy': 'nurse', 'cash80ConfirmedAt': now, 'paymentStatus': 'cash_received'});
    _toast('Cash received - Waiting client rating. You are Available again.'); await _setNurseBusy(ownerUid, false);
  }

  Future<void> _requestCancel(Map o) async {
    final s = _normStatus(o); if (s == 'pending') { await _rejectBooking(o); return; }
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Request Cancel?'), content: Text('Timer dey run - ${_remainingText(o)}. Cancel need Client agree + CEO approve.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Request Cancel'))]));
    if (ok != true) return; _arrivalTimer?.cancel(); await _updateStatus(o, 'cancel_requested', extra: {'cancelRequestedBy': 'nurse', 'cancelRequestedAt': DateTime.now().millisecondsSinceEpoch}); _toast('Cancel requested - Waiting Client agree + CEO approve');
  }

  Future<void> _agreeClientCancel(Map o) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Agree to Cancel?'), content: const Text('Client want cancel. You agree? Go to CEO for final approve.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Agree'))]));
    if (ok != true) return; _arrivalTimer?.cancel(); await _updateStatus(o, 'cancel_pending_ceo', extra: {'nurseAgreedCancel': true, 'cancelAgreedAt': DateTime.now().millisecondsSinceEpoch}); _toast('You agree - Waiting CEO approve');
  }

  Future<void> _rejectCancelRequest(Map o) async { await _updateStatus(o, 'in_progress', extra: {'cancelRequestedBy': '', 'cancelRejectedBy': 'nurse'}); _toast('You reject cancel - Work continue, timer still dey run'); }

  int _step(Map o) {
    if (o['cashReceivedByNurse'] == true || o['nurseConfirmedCash'] == true || o['rated'] == true) return 5;
    if (o['clientConfirmedFinished'] == true || o['clientOK'] == true) return 4;
    final s = _normStatus(o);
    if (s == 'pending') return 0; if (s == 'accepted') return 1;
    if (['on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) return 2;
    if (s == 'work_done_by_nurse') return 3; if (s == 'client_confirmed_finished') return 4;
    if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s)) return 5; return 0;
  }

  Widget _timelineDot(bool done) { return Container(width: 26, height: 26, decoration: BoxDecoration(shape: BoxShape.circle, color: done ? Colors.green : Colors.transparent, border: Border.all(color: Colors.white, width: 2)), child: done ? const Icon(Icons.check, size: 16, color: Colors.white) : null); }
    @override
  Widget build(BuildContext context) {
    final pending = _offers.where((e) => _normStatus(e) == 'pending').length;
    final active = _offers.where((e) => ['accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed', 'cancel_requested', 'cancel_pending_ceo'].contains(_normStatus(e))).length;
    final completed = _offers.where((e) => ['completed', 'cash_received_by_nurse'].contains(_normStatus(e))).length;
    double toCollect = 0;
    for (final o in _offers) { final s = _normStatus(o); if (['work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed'].contains(s)) toCollect += _num(o['nurseCash'] ?? o['nurseCashAmount'] ?? o['total'] ?? 0); }
    if (toCollect == 0) { for (final o in _offers) { final s = _normStatus(o); if (['accepted', 'on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) toCollect += _num(o['nurseCash'] ?? 0); } }
    double collected = 0;
    for (final o in _offers) { final s = _normStatus(o); if (['cash_received_by_nurse', 'completed'].contains(s)) collected += _num(o['nurseCash'] ?? o['nurseCashAmount'] ?? 0); }
    final myBookings = _offers.where((e) { final s = _normStatus(e); return !['completed', 'cash_received_by_nurse', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'refund_paid'].contains(s); }).toList();
    final history = _offers.where((e) { final s = _normStatus(e); return ['completed', 'cash_received_by_nurse', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'refund_paid'].contains(s); }).toList();
    final showList = _tab == 'My Bookings' ? myBookings : history;
    final activeBooking = _activeBookingForMap;

    // ===== DECISION: hide cards? AUTO if active, OR MANUAL if nurse tap Hide =====
    final bool isNavigating = activeBooking != null && ['accepted', 'on_the_way', 'arrived', 'in_progress'].contains(_normStatus(activeBooking));
    final bool hideCards = isNavigating || _hideCardsManual;
    final bool showFullTop = !hideCards || _showDetailsInNav;
    if (!isNavigating && _showDetailsInNav) { WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) setState(() => _showDetailsInNav = false); }); }

    return Scaffold(
      key: _scaffoldKey, backgroundColor: darkBg,
      drawer: Drawer(backgroundColor: darkBg, child: ListView(children: [
        DrawerHeader(decoration: BoxDecoration(color: darkPink), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [const Icon(Icons.person, color: Colors.white, size: 40), const SizedBox(height: 8), Text(ownerName.isEmpty ? 'Nurse' : ownerName, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), Text(ownerPhone, style: const TextStyle(color: Colors.white70))])),
        ListTile(leading: const Icon(Icons.home, color: Colors.white), title: const Text('Nurse Dashboard', style: TextStyle(color: Colors.white)), onTap: () { Navigator.pop(context); _toast('You are on Dashboard'); }),
        ListTile(leading: const Icon(Icons.settings, color: Colors.white), title: const Text('Nurse Settings', style: TextStyle(color: Colors.white)), onTap: () => _goMenu('/nurse-settings', 'Nurse Settings')),
        ListTile(leading: const Icon(Icons.sos, color: Colors.red), title: const Text('SOS', style: TextStyle(color: Colors.white)), onTap: () => _goMenu('/sos', 'SOS')),
        ListTile(leading: const Icon(Icons.chat, color: Colors.white), title: const Text('Nurse Group Chat', style: TextStyle(color: Colors.white)), onTap: () => _goMenu('/nurse-group-chat', 'Nurse Group Chat')),
        ListTile(leading: const Icon(Icons.volume_up, color: Colors.white), title: const Text('Sound Settings', style: TextStyle(color: Colors.white)), onTap: () => _goMenu('/sound-settings', 'Sound Settings')),
        ListTile(leading: const Icon(Icons.report_problem, color: Colors.white), title: const Text('Nurse Complaint', style: TextStyle(color: Colors.white)), onTap: () => _goMenu('/nurse-complaint', 'Nurse Complaint')),
        const Divider(color: Colors.white24),
        ListTile(leading: const Icon(Icons.logout, color: Colors.white), title: const Text('Logout', style: TextStyle(color: Colors.white)), onTap: () async { Navigator.pop(context); await FirebaseAuth.instance.signOut(); if (mounted) Navigator.pushNamedAndRemoveUntil(context, '/login', (r) => false); }),
      ])),
      appBar: AppBar(backgroundColor: darkPink, foregroundColor: Colors.white, leading: IconButton(icon: const Icon(Icons.menu), onPressed: _openMenu), title: const Text('Nurse Dashboard'), actions: [IconButton(icon: const Icon(Icons.settings), onPressed: _openSettings), IconButton(icon: const Icon(Icons.notifications), onPressed: _openNotifications)]),
      body: _loading ? const Center(child: CircularProgressIndicator(color: Colors.white)) : Stack(children: [
        GoogleMap(initialCameraPosition: CameraPosition(target: LatLng(_nurseLat ?? 5.6037, _nurseLng ?? -0.1870), zoom: 13), myLocationEnabled: true, myLocationButtonEnabled: false, markers: _mapMarkers, onMapCreated: (c) { _mapController = c; if (_nurseLat != null && _mapController != null) _mapController!.animateCamera(CameraUpdate.newLatLngZoom(LatLng(_nurseLat!, _nurseLng!), 14)); }, onTap: (_) { if (hideCards && _showDetailsInNav) setState(() => _showDetailsInNav = false); }),
        Positioned(top: 10, left: 12, right: 12, child: showFullTop ? Column(children: [
          Container(width: double.infinity, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.black.withOpacity(0.75), borderRadius: BorderRadius.circular(12)), child: Row(children: [
            Stack(clipBehavior: Clip.none, children: [CircleAvatar(radius: 30, backgroundImage: ownerPhoto.isNotEmpty ? NetworkImage(ownerPhoto) : null, child: ownerPhoto.isEmpty ? const Icon(Icons.person, color: Colors.white, size: 30) : null), Positioned(bottom: -6, left: 0, right: 0, child: Center(child: Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3), decoration: BoxDecoration(color: Colors.amber, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.white, width: 1)), child: Row(mainAxisSize: MainAxisSize.min, children: [const Icon(Icons.star, color: Colors.white, size: 12), const SizedBox(width: 2), Text(_ownerRating > 0 ? _ownerRating.toStringAsFixed(1) : '—', style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 12))]))))]),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(ownerName.isEmpty ? 'Nurse' : ownerName, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)), Text(_ownerSpecialty, style: const TextStyle(color: Colors.white70, fontSize: 12)), const SizedBox(height: 4), Text(_ownerRating > 0 ? '⭐ ${_ownerRating.toStringAsFixed(1)} average from ${_ownerRatingCount.toInt()} client(s)' : 'No rating yet - clients go rate you after work', style: const TextStyle(color: Colors.white, fontSize: 12))])),
            Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), decoration: BoxDecoration(color: _isOnline ? Colors.green : Colors.grey, borderRadius: BorderRadius.circular(10)), child: Text(_isOnline ? 'ONLINE' : 'OFFLINE', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold))),
          ])),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => setState(() { _hideCardsManual = true; _showDetailsInNav = false; }), style: ElevatedButton.styleFrom(backgroundColor: Colors.blue), child: const Text('👁 Hide - Clear Map', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))),
          const SizedBox(height: 8),
          Container(width: double.infinity, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6), decoration: BoxDecoration(color: _isOnline ? Colors.green : Colors.black.withOpacity(0.7), borderRadius: BorderRadius.circular(12)), child: Row(children: [Icon(_isOnline ? Icons.wifi : Icons.wifi_off, color: Colors.white), const SizedBox(width: 8), Expanded(child: Text(_isOnline ? 'ONLINE - Visible to clients' : 'OFFLINE - Hidden from clients', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))), Switch(value: _isOnline, activeColor: Colors.white, activeTrackColor: Colors.green.shade800, inactiveThumbColor: Colors.white, onChanged: _onlineSaving ? null : _toggleOnline)])),
          if (isNavigating) Padding(padding: const EdgeInsets.only(top: 6), child: SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => setState(() => _showDetailsInNav = false), style: ElevatedButton.styleFrom(backgroundColor: Colors.black54), child: const Text('Hide Details - Back to Clear Map', style: TextStyle(color: Colors.white))))),
          const SizedBox(height: 8),
          Row(children: [Expanded(child: _topCard('$pending', 'Pending', Colors.orange)), const SizedBox(width: 8), Expanded(child: _topCard('$active', 'Active', Colors.green)), const SizedBox(width: 8), Expanded(child: _topCard('$completed', 'Completed', Colors.blue))]),
          const SizedBox(height: 8),
          Container(width: double.infinity, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.black.withOpacity(0.7), borderRadius: BorderRadius.circular(10)), child: Row(children: [Expanded(child: Text(activeBooking != null ? 'Active: ${activeBooking['patientName'] ?? activeBooking['clientName'] ?? ''} - ${_normStatus(activeBooking)}' : 'No active booking yet - Map go show patient when you accept job', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))), TextButton(onPressed: _focusPatientOnMap, child: const Text('Patient', style: TextStyle(color: Colors.yellow))), TextButton(onPressed: _focusMeOnMap, child: const Text('Me', style: TextStyle(color: Colors.lightBlueAccent)))])),
          const SizedBox(height: 8),
          Row(children: [Expanded(child: _moneyCard('To Collect', toCollect, 'Cash from client', Colors.yellow)), const SizedBox(width: 8), Expanded(child: _moneyCard('Collected', collected, 'Cash collected', Colors.green))]),
        ]) : Container(width: double.infinity, padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), decoration: BoxDecoration(color: Colors.black.withOpacity(0.8), borderRadius: BorderRadius.circular(30)), child: Row(children: [
          CircleAvatar(radius: 18, backgroundImage: ownerPhoto.isNotEmpty ? NetworkImage(ownerPhoto) : null, child: ownerPhoto.isEmpty ? const Icon(Icons.person, color: Colors.white, size: 18) : null),
          const SizedBox(width: 8),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(isNavigating ? 'Going to: ${activeBooking!['patientName'] ?? activeBooking['clientName'] ?? 'Patient'}' : 'Map - Clear View', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13), maxLines: 1, overflow: TextOverflow.ellipsis), Text(isNavigating ? '${_normStatus(activeBooking!).toUpperCase()}  •  ⭐ ${_ownerRating > 0 ? _ownerRating.toStringAsFixed(1) : '—'}' : 'Tap Show Cards to see dashboard', style: const TextStyle(color: Colors.white70, fontSize: 11))])),
          if (isNavigating) ElevatedButton(onPressed: _openGoogleNavigation, style: ElevatedButton.styleFrom(backgroundColor: Colors.blue, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8)), child: const Text('NAVIGATE', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12))),
          if (isNavigating) const SizedBox(width: 6),
          TextButton(onPressed: () => setState(() { _hideCardsManual = false; _showDetailsInNav = true; }), child: const Text('Show Cards', style: TextStyle(color: Colors.yellow))),
        ]))),
        DraggableScrollableSheet(initialChildSize: hideCards && !_showDetailsInNav ? 0.14 : 0.32, minChildSize: 0.14, maxChildSize: 0.85, builder: (_, ctrl) => Container(decoration: BoxDecoration(color: darkBg, borderRadius: const BorderRadius.vertical(top: Radius.circular(20))), child: ListView(controller: ctrl, padding: const EdgeInsets.all(12), children: [
          Center(child: Container(width: 40, height: 5, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(10)))),
          if (hideCards && !_showDetailsInNav) Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Row(children: [Expanded(child: Text(isNavigating ? 'Active booking: ${activeBooking!['patientName'] ?? activeBooking['clientName'] ?? ''} - ${_normStatus(activeBooking!)}' : 'Cards hidden - Map is clear', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))), TextButton(onPressed: () => setState(() { _hideCardsManual = false; _showDetailsInNav = true; }), child: const Text('Show Booking Card', style: TextStyle(color: Colors.yellow)))])),
          const SizedBox(height: 6),
          const SizedBox(height: 12),
          Container(padding: const EdgeInsets.all(4), decoration: BoxDecoration(color: Colors.white.withOpacity(0.15), borderRadius: BorderRadius.circular(10)), child: Row(children: [Expanded(child: _tabBtn('My Bookings (${myBookings.length})', _tab == 'My Bookings', () => _onTabChanged('My Bookings'))), Expanded(child: _tabBtn('History (${history.length})', _tab == 'History', () => _onTabChanged('History')))])),
          const SizedBox(height: 12),
          if (showList.isEmpty) Padding(padding: const EdgeInsets.all(20), child: Column(children: [const Text('No job offers yet. Only bookings assigned to YOU show here.', style: TextStyle(color: Colors.white70), textAlign: TextAlign.center), const SizedBox(height: 8), Text('Your UID: $ownerUid', style: const TextStyle(color: Colors.white54, fontSize: 11), textAlign: TextAlign.center), const SizedBox(height: 12), ElevatedButton(onPressed: _seeJobOffers, child: const Text('Tap to Refresh - Check Again'))])),
          ...showList.map((o) => _yourCard(o)),
        ]))),
      ]),
    );
  }

  Widget _topCard(String value, String label, Color color) { return Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.black.withOpacity(0.7), borderRadius: BorderRadius.circular(12)), child: Column(children: [Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: color)), const SizedBox(height: 2), Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11))])); }
  Widget _moneyCard(String title, double amount, String sub, Color color) { return Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.black.withOpacity(0.7), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.white.withOpacity(0.15))), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: const TextStyle(color: Colors.white, fontSize: 11)), const SizedBox(height: 2), Text('GHS ${amount.toStringAsFixed(2)}', style: TextStyle(color: color, fontSize: 16, fontWeight: FontWeight.bold)), Text(sub, style: const TextStyle(color: Colors.white54, fontSize: 9))])); }
  Widget _tabBtn(String label, bool active, VoidCallback onTap) { return GestureDetector(onTap: onTap, child: Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: active ? Colors.white.withOpacity(0.2) : Colors.transparent, borderRadius: BorderRadius.circular(8)), child: Text(label, textAlign: TextAlign.center, style: TextStyle(color: active ? Colors.white : Colors.white70, fontWeight: active ? FontWeight.bold : FontWeight.normal)))); }

  Widget _yourCard(Map o) {
    final status = _normStatus(o); final id = _id(o); final step = _step(o);
    final cancelByClient = (o['cancelRequestedBy'] ?? '') == 'client'; final cancelByNurse = (o['cancelRequestedBy'] ?? '') == 'nurse';
    final timerRunning = _timerRunning(o); final toCollectOne = _num(o['nurseCash'] ?? o['nurseCashAmount'] ?? o['payLater'] ?? 0);
    final isMonitoring = _monitoringBooking != null && _id(_monitoringBooking!) == id && _arrivalTimer != null && _arrivalTimer!.isActive;
    String badge = status.toUpperCase(); Color badgeColor = Colors.orange;
    if (status == 'pending') { badge = 'PENDING'; badgeColor = Colors.orange; }
    if (status == 'accepted') { badge = 'ACCEPTED'; badgeColor = Colors.blue; }
    if (status == 'on_the_way') { badge = 'ON THE WAY - SYSTEM MONITORING'; badgeColor = Colors.blue; }
    if (['arrived', 'in_progress', 'close'].contains(status)) { badge = 'IN PROGRESS'; badgeColor = Colors.blue; }
    if (status == 'work_done_by_nurse') { badge = 'WORK DONE'; badgeColor = Colors.blue; }
    if (status == 'client_confirmed_finished') { badge = 'CLIENT OK'; badgeColor = Colors.green; }
    if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(status)) { badge = 'COMPLETED'; badgeColor = Colors.green; }
    if (status == 'cancel_requested') { badge = 'CANCEL REQUESTED'; badgeColor = Colors.purple; }
    if (status == 'cancel_pending_ceo') { badge = 'WAITING CEO'; badgeColor = Colors.purple; }
    if (status == 'rejected_by_nurse') { badge = 'REJECTED'; badgeColor = Colors.red; }
    return Container(margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: cardBg, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.white.withOpacity(0.15))), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: Text('$id - ${o['clientName'] ?? ''}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16))), const SizedBox(width: 8), Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5), decoration: BoxDecoration(color: badgeColor, borderRadius: BorderRadius.circular(12)), child: Text(badge, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)))]),
      const SizedBox(height: 6), Text('Service: ${o['serviceType'] ?? 'Daily'}', style: const TextStyle(color: Colors.white70, fontSize: 12)), Text('Location: ${o['patientLocation'] ?? 'Same location as client'}', style: const TextStyle(color: Colors.white70, fontSize: 12)), const SizedBox(height: 12),
      Row(children: [Expanded(child: _timelineItem('Pending', step >= 0)), Expanded(child: _timelineItem('Accepted', step >= 1)), Expanded(child: _timelineItem('Arrived', step >= 2)), Expanded(child: _timelineItem('Work Done', step >= 3)), Expanded(child: _timelineItem('Client OK', step >= 4)), Expanded(child: _timelineItem('Cash + Rated', step >= 5))]),
      const SizedBox(height: 12),
      Container(width: double.infinity, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.black.withOpacity(0.35), borderRadius: BorderRadius.circular(8)), child: Row(children: [const Icon(Icons.account_balance_wallet, color: Colors.yellow, size: 18), const SizedBox(width: 8), Expanded(child: Text('To Collect CASH after work: GHS ${toCollectOne.toStringAsFixed(2)}', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13)))])),
      if (isMonitoring) const Padding(padding: EdgeInsets.only(top: 8), child: Text('System monitoring ON - Arrived go mark green when you reach client home (100m)', style: TextStyle(color: Colors.lightBlueAccent, fontSize: 11, fontWeight: FontWeight.bold))),
      if (o['arrivedBy'] == 'system_auto') const Padding(padding: EdgeInsets.only(top: 8), child: Text('System marked Arrived automatically - Nurse reached client home', style: TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.bold))),
      if (o['startWorkBy'] == 'system_auto') const Padding(padding: EdgeInsets.only(top: 8), child: Text('System auto-started work - Nurse stayed 2 mins at client home', style: TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.bold))),
      if (_timerStarted(o)) Padding(padding: const EdgeInsets.only(top: 8), child: Text(timerRunning ? 'WORKING - ${_remainingText(o)} - Nurse LOCKED' : 'TIME REACHED - Work Done now open', style: const TextStyle(color: Colors.orange, fontSize: 11, fontWeight: FontWeight.bold))),
      if (status == 'cancel_requested') Padding(padding: const EdgeInsets.only(top: 8), child: Container(width: double.infinity, padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: Colors.purple.shade50, borderRadius: BorderRadius.circular(8)), child: Text(cancelByClient ? 'Client want cancel - Agree or Reject? Waiting CEO after you agree.' : cancelByNurse ? 'You requested cancel - Waiting Client agree + CEO approve.' : 'Cancel requested', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.purple)))),
      if (status == 'cancel_pending_ceo') const Padding(padding: EdgeInsets.only(top: 8), child: Text('Both agree - Waiting CEO final approve', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.purple))),
      if (status == 'work_done_by_nurse') const Padding(padding: EdgeInsets.only(top: 8), child: Text('Waiting for client to confirm work is done', style: TextStyle(color: Colors.orange, fontSize: 12))),
      if (status == 'client_confirmed_finished') const Padding(padding: EdgeInsets.only(top: 8), child: Text('Client confirmed - Waiting cash', style: TextStyle(color: Colors.green, fontSize: 12))),
      if (status == 'cash_received_by_nurse') const Padding(padding: EdgeInsets.only(top: 8), child: Text('Cash received - Waiting client rating. You are Available again.', style: TextStyle(color: Colors.green, fontSize: 12))),
      const SizedBox(height: 10),
      if (status == 'pending') Row(children: [Expanded(child: ElevatedButton(onPressed: () => _acceptBooking(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept', style: TextStyle(color: Colors.white)))), const SizedBox(width: 8), Expanded(child: ElevatedButton(onPressed: () => _rejectBooking(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject', style: TextStyle(color: Colors.white))))]),
      if (status == 'accepted') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () async { await _updateStatus(o, 'on_the_way', extra: {'onTheWayAt': DateTime.now().millisecondsSinceEpoch}); await _startArrivalMonitoring(o); }, child: const Text('On The Way'))),
      if (status == 'on_the_way') const SizedBox(width: double.infinity, child: Text('System monitoring - Arrived go mark green by itself when you reach client home', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 12))),
      if (status == 'arrived') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _startWork(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Start Work - Timer Start + Lock (or wait 2 mins - System go start am)', style: TextStyle(color: Colors.white, fontSize: 12)))),
      if (status == 'in_progress') Column(children: [SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _workDone(o), style: ElevatedButton.styleFrom(backgroundColor: timerRunning ? Colors.grey : Colors.blue), child: Text(timerRunning ? 'Work Done LOCKED - ${_remainingText(o)}' : 'Work Done', style: const TextStyle(color: Colors.white)))), const SizedBox(height: 8), SizedBox(width: double.infinity, child: OutlinedButton(onPressed: () => _requestCancel(o), style: OutlinedButton.styleFrom(foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)), child: const Text('Request Cancel (Need Client + CEO)')))]),
      if (status == 'cancel_requested' && cancelByClient) Row(children: [Expanded(child: ElevatedButton(onPressed: () => _agreeClientCancel(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.purple), child: const Text('Agree Cancel', style: TextStyle(color: Colors.white)))), const SizedBox(width: 8), Expanded(child: ElevatedButton(onPressed: () => _rejectCancelRequest(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Reject - Continue', style: TextStyle(color: Colors.white))))]),
      if (status == 'cash_confirmed') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _confirmCashReceived(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Confirm Cash Received', style: TextStyle(color: Colors.white)))),
      if (status == 'accepted' || status == 'on_the_way') SizedBox(width: double.infinity, child: TextButton(onPressed: () => _requestCancel(o), child: const Text('Request Cancel', style: TextStyle(color: Colors.red)))),
    ]));
  }

  Widget _timelineItem(String label, bool done) { return Column(children: [_timelineDot(done), const SizedBox(height: 4), Text(label, textAlign: TextAlign.center, style: TextStyle(color: done ? Colors.greenAccent : Colors.white70, fontSize: 9, fontWeight: done ? FontWeight.bold : FontWeight.normal))]); }
}
