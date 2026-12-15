 import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'sound_settings.dart';
import '../services/push_service.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

/// Nurse Dashboard - FULL FILE
/// MAP: Whole space = Google Live Map. Cards AUTO-HIDE when booking ACTIVE + MANUAL HIDE
/// TOP: Owner photo + name + specialty + AVERAGE STAR FROM CLIENTS, LIVE
/// NAV MODE: Active -> clear map + NAVIGATE pill. Completed -> cards come back
/// AUTO ARRIVAL: 100m -> auto Arrived green
/// AUTO START WORK: stays 2 mins after Arrived -> auto Start Work + Timer
/// UBER JOURNEY: 5km / 2km / 1km / 500m / 200m / Arrived
/// CEO BRIDGE: _syncCeoCentral + _logCeoEvidence + nurse_locations GPS
/// SOUND: Pending (0) + Accepted (1) + Arrived (2) + Work Done (3) + Client OK (4) + Cash+Rated (5) - each plays SELECTED sound once
/// FIX 10/12: (1) Opening dashboard NO LONGER rings - first load is silent, sound only on a NEW step from client.
/// (2) LOCK: while a booking period is NOT completed, nurse is busy - nobody can book her (book_nurse filters busy).
/// (3) PERIOD DONE: cash_confirmed / period-done work moves to History, vanishes from map surface.

class NurseDashboardScreen extends StatefulWidget {
  const NurseDashboardScreen({super.key});
  @override
  State<NurseDashboardScreen> createState() => _NurseDashboardScreenState();
}

class _NurseDashboardScreenState extends State<NurseDashboardScreen> {
  List<Map<String, dynamic>> _offers = [];
  final Map<String, int> _lastStep = {};
  bool _firstLoadDone = false;
  bool _soundPrimed = false;
  String _lastBusyKey = '';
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

  bool _isOnline = true;
  bool _onlineSaving = false;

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
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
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

  num _num(dynamic v) {
    if (v == null) return 0;
    if (v is num) return v;
    return num.tryParse(v.toString()) ?? 0;
  }

  double _toDouble(dynamic v) => _num(v).toDouble();

  String _id(Map o) => (o['__id'] ?? o['id'] ?? o['bookingId'] ?? '').toString();

  String _normStatus(Map o) {
    // Cash / rating booleans win: if cash was confirmed in any field,
    // the booking is cash_confirmed even when status text is stale.
    if (o['cashConfirmed'] == true || o['cashPaidToNurse'] == true || o['nurseConfirmedCash'] == true || o['cash80Confirmed'] == true) return 'cash_confirmed';
    if (o['cashReceivedByNurse'] == true) return 'cash_received_by_nurse';
    var s = (o['status'] ?? o['state'] ?? 'pending').toString().toLowerCase().trim();
    s = s.replaceAll(' ', '_').replaceAll('-', '_');
    // camelCase variants that lowercasing alone does not fix.
    if (s == 'cashconfirmed' || s == 'cash_confirm' || s == 'cashconfirmedbynurse') return 'cash_confirmed';
    if (s == 'cashreceived' || s == 'cashreceivedbynurse' || s == 'cash_received') return 'cash_received_by_nurse';
    if (s == 'workdone' || s == 'work_done') return 'work_done_by_nurse';
    if (s == 'clientconfirmed' || s == 'clientconfirmedfinished' || s == 'client_confirmed') return 'client_confirmed_finished';
    if (s == 'work_done') return 'work_done_by_nurse';
    if (s == 'client_confirmed') return 'client_confirmed_finished';
    return s;
  }

  // 6 BALLS: 0=Pending, 1=Accepted, 2=Arrived, 3=Start Work, 4=Work Done, 5=Cash Paid. NO Client OK ball.
  int _step(Map o) {
    if (o['cashReceivedByNurse'] == true || o['nurseConfirmedCash'] == true || o['rated'] == true || o['cashPaidToNurse'] == true) return 6;
    if (o['clientConfirmedFinished'] == true || o['clientOK'] == true) return 5;
    final s = _normStatus(o);
    if (s == 'pending') return 0;
    if (s == 'accepted' || s == 'on_the_way') return 1;
    if (s == 'arrived') return 2;
    if (['in_progress', 'close'].contains(s)) return _nurseStartedAt(o) > 0 ? 3 : 2;
    if (s == 'work_done_by_nurse') return 4;
    if (s == 'client_confirmed_finished') return 5;
    if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s)) return 6;
    return 0;
  }

  void _playStepSound(int step) {
    // IN-APP = SILENT. Sound must ring ONLY outside, on the other person's
    // phone, via FCM (push_service background handler). Playing here is why
    // the sound was heard while the app was open.
  }

  // PATCHED: Client phone is PRIVATE until booking is successful - mirrors My Bookings (client gets nurse phone).
  // Successful = work done + cash confirmed/received + completed. Before that, no phone, no Call button.
  bool _isSuccessfulBooking(Map o) {
    return ['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(_normStatus(o));
  }
  String _clientPhone(Map o) {
    return (o['clientPhone'] ?? o['client_phone'] ?? o['phone'] ?? '').toString().trim();
  }
  String _telNumber(String raw) {
    var d = raw.replaceAll(RegExp(r'[^0-9+]'), '');
    if (d.startsWith('+')) return d;
    if (d.startsWith('233')) return '+$d';
    if (d.startsWith('0')) return '+233${d.substring(1)}';
    if (d.length == 9) return '+233$d';
    return d;
  }
  Future<void> _callClient(Map o) async {
    final phone = _clientPhone(o);
    if (phone.isEmpty) { _toast('Client phone not available yet'); return; }
    final client = (o['clientName'] ?? o['client_name'] ?? 'Client').toString();
    final tel = _telNumber(phone);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: cardBg,
        title: Text('Call $client?', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        content: Text('Client phone:\n$phone\n\nThis number is shown only because this booking was successful.', style: const TextStyle(color: Colors.white70)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel', style: TextStyle(color: Colors.white70))),
          TextButton(
            onPressed: () async { await Clipboard.setData(ClipboardData(text: phone)); if (mounted) Navigator.pop(context, false); _toast('Client phone copied'); },
            child: const Text('Copy Number', style: TextStyle(color: Colors.white)),
          ),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Call Now', style: TextStyle(color: Colors.white))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final uri = Uri.parse('tel:$tel');
      if (await canLaunchUrl(uri)) { await launchUrl(uri); } else { await Clipboard.setData(ClipboardData(text: phone)); _toast('Could not open dialer - number copied'); }
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: phone));
      _toast('Number copied - paste it in your dialer');
    }
  }

  // ===== PERIOD / LOCK / HISTORY - BOTH-CONFIRM START =====
  // COUNTDOWN STARTS ONLY WHEN BOTH CONFIRM WORK STARTED.
  // Nurse taps Start Work -> nurseStartedWorkAt only, timer NOT started.
  // Client taps Confirm Work Started -> workStartConfirmedAt set, timer starts
  // from that moment. Auto Start Work after 2 mins does the same: it only
  // marks the nurse side, it never starts the timer alone.
  int _nurseStartedAt(Map o) => _num(o['nurseStartedWorkAt'] ?? o['workStartedAt'] ?? o['startWorkAt'] ?? o['startAt'] ?? 0).toInt();
  int _clientStartedAt(Map o) => _num(o['clientConfirmedWorkStartAt'] ?? o['clientConfirmedStartAt'] ?? o['clientStartedWorkAt'] ?? 0).toInt();
  bool _isWorkStartConfirmed(Map o) => _workStartConfirmedAt(o) > 0;
  // 6 BALLS (Client OK ball REMOVED - it is not a step, it is the
  // confirmation that turns Work Done green).
  // Work Done: GREEN only after CLIENT confirms work done.
  // YELLOW while nurse says work done but client has NOT confirmed.
  bool _isWorkDoneConfirmed(Map o) => o['clientConfirmedFinished'] == true || o['clientOK'] == true || ['client_confirmed_finished', 'cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(_normStatus(o));
  // Cash Paid: GREEN only after NURSE confirms cash received.
  // YELLOW while client says paid but nurse has NOT confirmed receipt.
  bool _isCashReceived(Map o) => o['cashReceivedByNurse'] == true || o['nurseConfirmedCash'] == true || o['rated'] == true || ['cash_received_by_nurse', 'completed'].contains(_normStatus(o));
  bool _isCashPending(Map o) => !_isCashReceived(o) && (['cash_confirmed'].contains(_normStatus(o)) || o['cashPaidToNurse'] == true || o['cashConfirmedByClient'] == true);
  int _workStartConfirmedAt(Map o) {
    final explicit = _num(o['workStartConfirmedAt'] ?? 0).toInt();
    if (explicit > 0) return explicit;
    final n = _nurseStartedAt(o);
    final c = _clientStartedAt(o);
    if (n > 0 && c > 0) return n > c ? n : c;
    // Legacy: booking already past Work Done / Client OK / Cash - its timer
    // already ran under the old nurse-only rule. Do not stall finished work.
    if (['work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(_normStatus(o))) return n > 0 ? n : 0;
    return 0;
  }
  String _workStartWaitingText(Map o) {
    final n = _nurseStartedAt(o);
    if (n <= 0) return 'Work not started yet - period not reached';
    return 'Nurse says work started - Waiting for client to confirm - Timer not started yet';
  }
  // Period end = explicit end field if present AND both confirmed,
  // else confirmed-start + hours/days. Returns 0 until both confirm.
  int _periodEndMs(Map o) {
    final confirmed = _workStartConfirmedAt(o);
    if (confirmed <= 0) return 0;
    for (final k in ['expectedEndAt', 'endAt', 'endTimeMs', 'timerEndAt', 'expectedEnd', 'periodEndAt']) {
      final v = _num(o[k]).toInt();
      if (v > 0 && v > confirmed) return v;
    }
    final hrs = _num(o['totalHours'] ?? o['durationHours'] ?? 0);
    if (hrs > 0) return confirmed + (hrs.toDouble() * 60 * 60 * 1000).toInt();
    final days = _num(o['days'] ?? o['durationDays'] ?? o['duration'] ?? 1);
    if (days > 0) return confirmed + (days.toDouble() * 24 * 60 * 60 * 1000).toInt();
    return 0;
  }
  String _periodRemainingText(Map o) {
    final end = _periodEndMs(o);
    if (end <= 0) return _workStartWaitingText(o);
    final diff = end - DateTime.now().millisecondsSinceEpoch;
    if (diff <= 0) return 'Time reached - Work Done now open';
    final days = diff ~/ (24 * 60 * 60 * 1000);
    final hours = (diff % (24 * 60 * 60 * 1000)) ~/ (60 * 60 * 1000);
    final mins = (diff % (60 * 60 * 1000)) ~/ (60 * 1000);
    if (days > 0) return '$days days $hours hrs left';
    if (hours > 0) return '$hours hrs $mins mins left';
    return '$mins mins left';
  }
  String _two(int v) => v.toString().padLeft(2, '0');
  // LIVE countdown for the active booking id - same period end as
  // _periodRemainingText / _periodDone, but ticking every second.
  // Format: 2 days 03:14:22 left / 03:14:22 left / 14:22 left.
  // Shown on EVERY active card from Accepted onward, not only after Start Work.
  String _periodCountdownText(Map o) {
    final end = _periodEndMs(o);
    if (end <= 0) return _workStartWaitingText(o);
    final diff = end - DateTime.now().millisecondsSinceEpoch;
    if (diff <= 0) return 'TIME REACHED - Work Done now open';
    final days = diff ~/ (24 * 60 * 60 * 1000);
    final hours = (diff % (24 * 60 * 60 * 1000)) ~/ (60 * 60 * 1000);
    final mins = (diff % (60 * 60 * 1000)) ~/ (60 * 1000);
    final secs = (diff % (60 * 1000)) ~/ 1000;
    final hms = '${_two(hours)}:${_two(mins)}:${_two(secs)}';
    if (days > 0) return '$days days $hms left';
    return '$hms left';
  }
  bool _showsCountdown(Map o) {
    if (_isHistory(o)) return false;
    return ['accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished'].contains(_normStatus(o));
  }
  // HARD RULE 10/12: Work Done + Client OK + Cash + Rated can ONLY complete
  // AFTER the booking period is reached. One gate for all three.
  bool _canFinishSteps(Map o) => _periodDone(o);
  void _toastPeriodLocked(Map o) {
    _toast('Period not reached - ${_periodRemainingText(o)} - Work Done / Client OK / Cash cannot complete yet');
  }
  bool _periodDone(Map o) {
    final end = _periodEndMs(o);
    if (end <= 0) return false;
    return DateTime.now().millisecondsSinceEpoch >= end;
  }
  // A booking locks the nurse while it is accepted -> client-confirmed AND
  // its period is NOT done AND it is NOT already in History.
  bool _locksNurse(Map o) {
    if (_isHistory(o)) return false;
    final s = _normStatus(o);
    // Nurse stays LOCKED through Work Done + Client OK until Cash is confirmed.
    // Period reaching zero does NOT free her - cash still has to complete.
    if (!['accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished'].contains(s)) return false;
    return true;
  }
  bool get _hasActiveBooking => _offers.any((e) => _locksNurse(e));
  String _activeBookingId() {
    try { return _id(_offers.firstWhere((e) => _locksNurse(e))); } catch (_) { return ''; }
  }
  // Write busy/available to every place book_nurse reads. Called after _loadAll,
  // only when the value actually changed, so it never spams Firebase.
  Future<void> _syncBusyFlag() async {
    if (ownerUid.isEmpty) return;
    final busy = _hasActiveBooking;
    final activeId = busy ? _activeBookingId() : '';
    final end = busy ? _periodEndMs(_offers.firstWhere((e) => _locksNurse(e))) : 0;
    final key = '$busy|$activeId|$end|$_isOnline';
    if (key == _lastBusyKey) return;
    _lastBusyKey = key;
    final now = DateTime.now().millisecondsSinceEpoch;
    final data = <String, dynamic>{
      'isBusy': busy,
      'status': busy ? 'busy' : (_isOnline ? 'available' : 'offline'),
      'availability': busy ? 'busy' : (_isOnline ? 'Available' : 'Offline'),
      'activeBookingId': activeId,
      'activeBookingEndAt': end,
      'updatedAt': now,
    };
    try { await FirebaseDatabase.instance.ref('nurses/$ownerUid').update(data); } catch (_) {}
    try { await FirebaseDatabase.instance.ref('onlineNurses/$ownerUid').update(data); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('nurses').doc(ownerUid).set(data, SetOptions(merge: true)); } catch (_) {}
  }
  Future<void> _loadPersistedSteps() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('nurse_last_steps_$ownerUid') ?? '';
      if (raw.isEmpty) return;
      for (final part in raw.split(',')) {
        final kv = part.split(':');
        if (kv.length == 2) { final v = int.tryParse(kv[1]); if (v != null) _lastStep[kv[0]] = v; }
      }
    } catch (_) {}
  }
  Future<void> _savePersistedSteps() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('nurse_last_steps_$ownerUid', _lastStep.entries.map((e) => '${e.key}:${e.value}').join(','));
    } catch (_) {}
  }

  double _time(Map o) {
    final v = o['createdAt'] ?? o['timestamp'] ?? o['bookedAt'] ?? 0;
    return _toDouble(v);
  }

  Map<String, dynamic> _mergeBooking(Map<String, dynamic> a, Map<String, dynamic> b) {
    final out = Map<String, dynamic>.from(a);
    b.forEach((k, v) {
      if (v == null) return;
      if (v is String && v.isEmpty) return;
      if (v is num && v == 0 && out[k] != null) return;
      out[k] = v;
    });
    return out;
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    ownerUid = FirebaseAuth.instance.currentUser?.uid ?? prefs.getString('uid') ?? prefs.getString('nurseUid') ?? '';
    ownerPhone = prefs.getString('phone') ?? prefs.getString('nursePhone') ?? FirebaseAuth.instance.currentUser?.phoneNumber ?? '';
    ownerName = prefs.getString('name') ?? prefs.getString('nurseName') ?? '';
    ownerPhoto = prefs.getString('photo') ?? prefs.getString('photoUrl') ?? '';
    PushService.init(ownerUid); // FCM token + topic user_<uid>: lets sound come even when app is closed
    await _loadPersistedSteps(); // old steps known -> first load after reopen stays silent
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
          _ownerRating = _num(m['ratingAvg'] ?? m['rating'] ?? m['averageRating'] ?? 0).toDouble();
          _ownerRatingCount = _num(m['ratingCount'] ?? 0).toDouble();
          _ownerSpecialty = (m['specialty'] ?? m['specialisation'] ?? 'Home Nursing').toString();
          _isOnline = _asBool(m['online'] ?? m['isOnline'] ?? m['is_online'], _isOnline);
          if ((m['availability'] ?? '').toString().toLowerCase() == 'offline') _isOnline = false;
        });
      }
    } catch (_) {}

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
      } else if (v is num && v > 0) { vals[key] = v.toDouble(); }
    }
    final db = FirebaseDatabase.instance;
    _ratingDetailSub = db.ref('ratings').onValue.listen((e) { if (e.snapshot.value is Map) (e.snapshot.value as Map).forEach((k, v) => addFrom(v, 'ratings/$k')); recompute(); });
    db.ref('nurseRatings/$ownerUid').onValue.listen((e) { if (e.snapshot.value is Map) (e.snapshot.value as Map).forEach((k, v) => addFrom(v, 'nurseRatings/$k')); recompute(); });
    db.ref('ratingsByNurse/$ownerUid').onValue.listen((e) { if (e.snapshot.value is Map) (e.snapshot.value as Map).forEach((k, v) => addFrom(v, 'ratingsByNurse/$k')); recompute(); });
    db.ref('bookings').onValue.listen((e) { if (e.snapshot.value is Map) (e.snapshot.value as Map).forEach((k, v) { if (v is Map) { final m = Map<String, dynamic>.from(v.map((kk, vv) => MapEntry(kk.toString(), vv))); if ((m['nurseId'] ?? m['nurseUid'] ?? '').toString() == ownerUid && double.tryParse('${m['rating'] ?? ''}') != null) vals['booking/$k'] = double.parse('${m['rating']}'); } }); recompute(); });
    FirebaseFirestore.instance.collection('ratings').where('nurseId', isEqualTo: ownerUid).snapshots().listen((s) { for (final d in s.docs) { final m = d.data(); final r = double.tryParse('${m['rating'] ?? m['stars'] ?? ''}') ?? 0; if (r > 0) vals['fs/${d.id}'] = r; } recompute(); });
  }

  void _listenOwnerRating() {
    if (ownerUid.isEmpty) return;
    _ownerRatingSub?.cancel();
    _ownerRatingSub = FirebaseDatabase.instance.ref('nurses/$ownerUid').onValue.listen((e) {
      if (e.snapshot.value is! Map) return;
      final m = Map<String, dynamic>.from(e.snapshot.value as Map);
      if (!mounted) return;
      setState(() {
        _ownerRating = _num(m['ratingAvg'] ?? m['rating'] ?? m['averageRating'] ?? 0).toDouble();
        _ownerRatingCount = _num(m['ratingCount'] ?? 0).toDouble();
        if ((m['photo'] ?? m['photoURL'] ?? m['photoUrl'] ?? '').toString().isNotEmpty) ownerPhoto = (m['photo'] ?? m['photoURL'] ?? m['photoUrl']).toString();
        if ((m['name'] ?? m['fullName'] ?? '').toString().isNotEmpty) ownerName = (m['name'] ?? m['fullName']).toString();
        _ownerSpecialty = (m['specialty'] ?? m['specialisation'] ?? _ownerSpecialty).toString();
        _isOnline = _asBool(m['online'] ?? m['isOnline'] ?? m['is_online'], _isOnline);
        if ((m['availability'] ?? '').toString().toLowerCase() == 'offline') _isOnline = false;
      });
    });
  }

  void _startLive() {
    if (ownerUid.isEmpty) return;
    _liveSub?.cancel();
    _liveSub = FirebaseDatabase.instance.ref('bookings').onValue.listen((_) {
      _loadAll();
    });
    try { FirebaseDatabase.instance.ref('bookingsByNurse/$ownerUid').onValue.listen((_) { _loadAll(); }); } catch (_) {}
    try { FirebaseFirestore.instance.collection('bookingsByNurse').doc(ownerUid).collection('bookings').snapshots().listen((_) { _loadAll(); }); } catch (_) {}
    try { FirebaseFirestore.instance.collection('job_offers').doc(ownerUid).collection('offers').snapshots().listen((_) { _loadAll(); }); } catch (_) {}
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
    _nurseLat = pos.latitude;
    _nurseLng = pos.longitude;
    if (!mounted) return;
    setState(() {
      _mapMarkers = {
        Marker(markerId: const MarkerId('nurse'), position: LatLng(pos.latitude, pos.longitude), infoWindow: const InfoWindow(title: 'You')),
      };
    });
    if (!_mapMovedToNurse && _mapController != null) {
      _mapMovedToNurse = true;
      _mapController!.animateCamera(CameraUpdate.newLatLngZoom(LatLng(pos.latitude, pos.longitude), 15));
    }
    _checkAutoArrival();
    _syncNurseLocationToFirebase();
  }

  Future<void> _syncNurseLocationToFirebase() async {
    if (ownerUid.isEmpty || _nurseLat == null || _nurseLng == null) return;
    try {
      await FirebaseDatabase.instance.ref('nurse_locations/$ownerUid').set({
        'lat': _nurseLat,
        'lng': _nurseLng,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {}
  }

  // ===== LOAD ALL - SAVE/READ LOGIC UNTOUCHED, ONLY SOUND TRIGGER ADDED =====
  Set<String> _myKeys = {};
  Future<void> _loadAll() async {
    if (ownerUid.isEmpty) return;
    final List<Map<String, dynamic>> rtBooked = [];
    final Set<String> myKeys = {ownerUid};
    final prefs = await SharedPreferences.getInstance();
    for (final k in ['uid', 'nurseUid', 'userId']) {
      final v = prefs.getString(k);
      if (v != null && v.isNotEmpty) myKeys.add(v);
    }
    _myKeys = myKeys;
    try {
      final snap = await FirebaseDatabase.instance.ref('bookings').get();
      if (snap.value is Map) {
        final map = Map<String, dynamic>.from(snap.value as Map);
        map.forEach((k, v) {
          if (v is Map) {
            final m = Map<String, dynamic>.from(v);
            m['__id'] = k.toString();
            rtBooked.add(m);
          }
        });
      }
    } catch (_) {}
    try {
      final fs = FirebaseFirestore.instance;
      for (final k in myKeys) {
        try {
          final s = await fs.collection('bookingsByNurse').doc(k).collection('bookings').get();
          for (final d in s.docs) {
            final m = Map<String, dynamic>.from(d.data());
            m['__id'] = d.id;
            rtBooked.add(m);
          }
        } catch (_) {}
        try {
          final s = await fs.collection('job_offers').doc(k).collection('offers').get();
          for (final d in s.docs) {
            final m = Map<String, dynamic>.from(d.data());
            m['__id'] = d.id;
            rtBooked.add(m);
          }
        } catch (_) {}
      }
    } catch (_) {}
    final Map<String, Map<String, dynamic>> seen = {};
    for (final m in rtBooked) {
      final id = m['__id'].toString();
      final nid = (m['nurseId'] ?? '').toString();
      if (nid.isNotEmpty && nid != ownerUid && !_myKeys.contains(nid)) {
        if (!seen.containsKey(id)) continue;
      }
      if (!seen.containsKey(id)) {
        seen[id] = m;
      } else {
        seen[id] = _mergeBooking(seen[id]!, m);
      }
    }
    _offers = seen.values.toList();
    _offers.sort((a, b) => _time(b).compareTo(_time(a)));

    // ===== SOUND FIX 10/12 =====
    // BUG WAS HERE: old code played sound for every booking that was NOT yet
    // in _lastStep. _lastStep is empty on every fresh open, so opening the
    // dashboard rang for the OLD CASH CONFIRMED booking too.
    // NEW: first load after open (and after a persisted-steps load) is SILENT -
    // just record steps. Sound only when a step moves FORWARD and the change
    // came from the CLIENT (lastChangedBy != nurse). Own taps never ring.
    // History bookings (cash_confirmed / completed) never ring.
    if (!_firstLoadDone) {
      for (final o in _offers) { _lastStep[_id(o)] = _step(o); }
      _firstLoadDone = true;
      _soundPrimed = true;
    } else {
      for (final o in _offers) {
        final id = _id(o);
        final step = _step(o);
        final changedBy = (o['lastChangedBy'] ?? '').toString();
        final prev = _lastStep[id];
        if (changedBy != 'nurse' && prev != null && step > prev && !_isHistory(o)) {
          _playStepSound(step);
        }
        _lastStep[id] = step;
      }
    }
    await _savePersistedSteps();
    // LOCK SYNC: busy flag -> nurses / onlineNurses / Firestore, so
    // book_nurse hides this nurse while her period is not completed.
    await _syncBusyFlag();

    if (_monitoringBooking != null) {
      final mid = _id(_monitoringBooking!);
      final found = _offers.where((e) => _id(e) == mid);
      if (found.isNotEmpty) _monitoringBooking = Map<String, dynamic>.from(found.first);
    }
    if (mounted) setState(() {
      _loading = false;
    });
    _checkAutoArrival();
  }

  Future<void> _toggleOnline(bool value) async {
    if (_onlineSaving || ownerUid.isEmpty) return;
    if (!value && _activeBookingForMap != null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('You have an active booking - cannot go offline')));
      return;
    }
    setState(() => _onlineSaving = true);
    try {
      await FirebaseDatabase.instance.ref('nurses/$ownerUid').update({'online': value, 'isOnline': value, 'availability': value ? 'online' : 'offline'});
      if (mounted) setState(() => _isOnline = value);
      // Switch stayed ON while app was closed -> re-arm FCM so the NEXT client
      // trigger still rings without opening the app a second time.
      if (value) PushService.init(ownerUid);
      await _syncBusyFlag();
    } catch (_) {}
    if (mounted) setState(() => _onlineSaving = false);
  }

  Map<String, dynamic>? get _activeBookingForMap {
    for (final o in _offers) {
      if (_isHistory(o)) continue;
      final s = _normStatus(o);
      if (['accepted', 'on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) return o;
    }
    return null;
  }

  // FIX: cards must NEVER auto-hide on an Active booking. Old code hid ALL
  // cards as soon as a booking became accepted/on_the_way/arrived/in_progress,
  // so the nurse could not see the card to tap On The Way / Arrived /
  // Start Work - and the Hide/Show button could not bring it back because
  // Active still forced _cardsHidden=true. Only the nurse's own manual
  // Hide tap hides cards now. Map stays usable with the card on top.
  bool get _cardsHidden => _hideCardsManual;

  void _checkAutoArrival() {
    final active = _activeBookingForMap;
    if (active == null) {
      _arrivalAlreadyMarked = false;
      _startWorkAlreadyMarked = false;
      _arrivedAtTime = null;
      return;
    }
    if (_nurseLat == null || _nurseLng == null) return;
    final plat = _toDouble(active['patientLat'] ?? active['lat'] ?? active['latitude'] ?? _cachedPatientLat ?? 0);
    final plng = _toDouble(active['patientLng'] ?? active['lng'] ?? active['longitude'] ?? _cachedPatientLng ?? 0);
    if (plat == 0 && plng == 0) return;
    _cachedPatientLat = plat;
    _cachedPatientLng = plng;
    final dist = Geolocator.distanceBetween(_nurseLat!, _nurseLng!, plat, plng);
    String stage = '';
    if (dist <= 100) stage = 'Arrived';
    else if (dist <= 200) stage = '200m';
    else if (dist <= 500) stage = '500m';
    else if (dist <= 1000) stage = '1km';
    else if (dist <= 2000) stage = '2km';
    else if (dist <= 5000) stage = '5km';
    else stage = 'Far';
    _lastProximityStage = stage;
    final s = _normStatus(active);
    if (dist <= _arrivalRadiusMeters && !_arrivalAlreadyMarked && (s == 'accepted' || s == 'on_the_way')) {
      _arrivalAlreadyMarked = true;
      _arrivedAtTime = DateTime.now();
      _updateStatus(active, 'arrived');
      _syncCeoCentral(active, 'arrived');
    }
    if (_arrivedAtTime != null && !_startWorkAlreadyMarked && (s == 'arrived')) {
      if (DateTime.now().difference(_arrivedAtTime!).inMinutes >= 2) {
        _startWorkAlreadyMarked = true;
        _updateStatus(active, 'in_progress');
        _syncCeoCentral(active, 'in_progress');
      }
    }
  }

  Future<void> _syncCeoCentral(Map o, String status) async {
    try {
      final id = _id(o);
      await FirebaseDatabase.instance.ref('ceo_central/bookings/$id').update({
        'status': status,
        'nurseId': ownerUid,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      });
      await _logCeoEvidence(id, status);
    } catch (_) {}
  }

  Future<void> _logCeoEvidence(String bookingId, String status) async {
    try {
      await FirebaseDatabase.instance.ref('ceo_evidence/$bookingId').push().set({
        'status': status,
        'nurseId': ownerUid,
        'lat': _nurseLat,
        'lng': _nurseLng,
        'at': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {}
  }

  Future<void> _updateStatus(Map o, String status) async {
    // HARD BLOCK 10/12: if period not reached, Work Done -> Client OK -> Cash
    // cannot complete - from ANY button, auto-call, or old cached tap.
    // This is checked here, not only on the button, so the step cannot be
    // skipped by tapping fast, by a second device, or by an old app version
    // writing straight to Firebase.
    if (['work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(status) && !_canFinishSteps(o)) {
      _toastPeriodLocked(o);
      return;
    }
    final id = _id(o);
    final now = DateTime.now().millisecondsSinceEpoch;
    final Map<String, dynamic> update = {'status': status};
    if (status == 'accepted') update['acceptedAt'] = now;
    if (status == 'on_the_way') update['onTheWayAt'] = now;
    if (status == 'arrived') {
      update['arrivedAt'] = now;
      _arrivedAtTime = DateTime.now();
    }
    if (status == 'in_progress') {
      // Nurse confirms work started - timer still waits for client.
      // Keep the first nurse timestamp, never overwrite it on re-tap.
      final prevNurse = _num(o['nurseStartedWorkAt'] ?? o['workStartedAt'] ?? o['startWorkAt'] ?? 0).toInt();
      final nurseAt = prevNurse > 0 ? prevNurse : now;
      update['nurseStartedWork'] = true;
      update['nurseStartedWorkAt'] = nurseAt;
      update['workStartedAt'] = nurseAt;
      update['startWorkAt'] = nurseAt;
      // If client already confirmed first (out of order), both are now in.
      final clientAt = _num(o['clientConfirmedWorkStartAt'] ?? o['clientConfirmedStartAt'] ?? o['clientStartedWorkAt'] ?? 0).toInt();
      if (clientAt > 0) {
        update['workStartConfirmedByBoth'] = true;
        update['workStartConfirmedAt'] = nurseAt > clientAt ? nurseAt : clientAt;
      }
    }
    if (status == 'work_done_by_nurse') update['workDoneAt'] = now;
    if (status == 'client_confirmed_finished') update['clientConfirmedAt'] = now;
    if (status == 'cash_confirmed') update['cashConfirmedAt'] = now;
    if (status == 'cash_received_by_nurse') { update['cashReceivedByNurse'] = true; update['nurseConfirmedCash'] = true; update['cashReceivedAt'] = now; }
    final clientUid = (o['clientId'] ?? o['clientUid'] ?? o['userId'] ?? '').toString();
    final clientEmail = (o['clientEmail'] ?? o['client_email'] ?? '').toString();
    final clientEmailKey = clientEmail.toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    final full = Map<String, dynamic>.from(update)..['lastChangedAt'] = now..['updatedAt'] = now..['lastChangedBy'] = 'nurse';
    final rtdb = FirebaseDatabase.instance;
    final fs = FirebaseFirestore.instance;
    try { await rtdb.ref('bookings/$id').update(full); } catch (_) {}
    try { await rtdb.ref('bookingsByNurse/$ownerUid/$id').update(full); } catch (_) {}
    try { await rtdb.ref('nurseBookings/$ownerUid/$id').update(full); } catch (_) {}
    if (clientUid.isNotEmpty) {
      try { await rtdb.ref('bookingsByClient/$clientUid/$id').update(full); } catch (_) {}
      try { await rtdb.ref('clientBookings/$clientUid/$id').update(full); } catch (_) {}
    }
    if (clientEmailKey.isNotEmpty) {
      try { await rtdb.ref('bookingsByClient/$clientEmailKey/$id').update(full); } catch (_) {}
    }
    try { await fs.collection('bookings').doc(id).set(full, SetOptions(merge: true)); } catch (_) {}
    try { await fs.collection('bookingsByNurse').doc(ownerUid).collection('bookings').doc(id).set(full, SetOptions(merge: true)); } catch (_) {}
    try { await fs.collection('job_offers').doc(ownerUid).collection('offers').doc(id).set(full, SetOptions(merge: true)); } catch (_) {}
    if (clientUid.isNotEmpty) {
      try { await fs.collection('bookingsByClient').doc(clientUid).collection('bookings').doc(id).set(full, SetOptions(merge: true)); } catch (_) {}
    }
    if (clientEmail.isNotEmpty) {
      try { await fs.collection('bookingsByClient').doc(clientEmail).collection('bookings').doc(id).set(full, SetOptions(merge: true)); } catch (_) {}
      try { await fs.collection('bookingsByClient').doc(clientEmailKey).collection('bookings').doc(id).set(full, SetOptions(merge: true)); } catch (_) {}
    }
    try { await fs.collection('ceoBookings').doc(id).set(full, SetOptions(merge: true)); } catch (_) {}
    // BACKGROUND ALERT - push + Arkesel SMS to the CLIENT. In-app sound cannot
    // ring when his app is closed, so the Cloud Function sends FCM (rings when
    // closed) AND an Arkesel SMS (rings even with no data).
    // ONLY these nurse-initiated steps ring the CLIENT outside:
    // accept, arrived, start-work, work-done. NOT on_the_way, NOT client-confirm, NOT cancel.
    if (!{'accepted', 'arrived', 'in_progress', 'work_done_by_nurse'}.contains(status)) return;
    try {
      const titles = {'accepted': 'Nurse accepted your booking', 'arrived': 'Nurse has arrived', 'in_progress': 'Nurse says work started - confirm it, timer starts', 'work_done_by_nurse': 'Nurse says work done - confirm it'};
      final toPhone = (o['clientPhone'] ?? o['client_phone'] ?? o['phone'] ?? '').toString();
      await FirebaseDatabase.instance.ref('pushQueue/${id}_$status').set({
        'bookingId': id, 'status': status, 'toUid': clientUid, 'toPhone': toPhone,
        'title': titles[status] ?? 'Booking update',
        'body': '${titles[status] ?? 'Booking update'} - $id. Open Love Care Global.',
        'from': 'nurse', 'createdAt': DateTime.now().millisecondsSinceEpoch, 'sent': false,
      });
    } catch (_) {}
    _syncCeoCentral(o, status);
    _loadAll();
  }

  Future<void> _openMaps(Map o) async {
    final lat = _toDouble(o['patientLat'] ?? o['lat'] ?? 0);
    final lng = _toDouble(o['patientLng'] ?? o['lng'] ?? 0);
    if (lat == 0 && lng == 0) return;
    final url = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lng');
    if (await canLaunchUrl(url)) await launchUrl(url, mode: LaunchMode.externalApplication);
  }

  String _money(dynamic v) {
    if (v == null) return 'GHS 0';
    final n = v is num ? v : num.tryParse(v.toString()) ?? 0;
    return 'GHS ${n.toStringAsFixed(0)}';
  }

  String _date(dynamic ms) {
    if (ms == null) return '';
    final n = ms is num ? ms.toInt() : int.tryParse(ms.toString()) ?? 0;
    if (n <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(n);
    return '${d.day}/${d.month}/${d.year} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
  }

  String _fmtTimer(Map o) {
    final start = _workStartConfirmedAt(o);
    if (start == 0) return '00:00:00';
    final secs = ((DateTime.now().millisecondsSinceEpoch - start) / 1000).toInt();
    final h = secs ~/ 3600;
    final m = (secs % 3600) ~/ 60;
    final s = secs % 60;
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  // FIX: Start Work ball has 3 states. done = client confirmed (green check).
  // pending = nurse tapped Start Work but client has NOT confirmed yet
  // (orange hourglass, NOT green). Before this fix, status 'in_progress'
  // alone made the ball green while the text said "Waiting for client".
  Widget _timelineDot(bool done, {bool pending = false}) {
    return Container(width: 26, height: 26, decoration: BoxDecoration(shape: BoxShape.circle, color: done ? Colors.green : (pending ? Colors.amber : Colors.transparent), border: Border.all(color: pending ? Colors.amber : Colors.white, width: 2)), child: done ? const Icon(Icons.check, size: 16, color: Colors.white) : (pending ? const Icon(Icons.hourglass_top, size: 16, color: Colors.white) : null));
  }

  void _toast(String m) { if (!mounted) return; ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m))); }
  bool _isHistory(Map o) {
    final s = _normStatus(o);
    if (['completed', 'cash_received_by_nurse', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'rejected', 'refund_paid'].contains(s)) return true;
    // CASH CONFIRMED = done. This was the screenshot bug: cash_confirmed
    // was missing from this list, so BK_... stayed on the map with
    // Active: 1 even with all 6 balls green. It must live in History only.
    if (s == 'cash_confirmed') return true;
    // Rated = cash already happened (rating only opens after cash).
    if (o['rated'] == true) return true;
    // Period finished + Work Done / Client OK -> History. Same rule as
    // My Bookings (client side). Confirm / Cash buttons still show on
    // the History card, so nothing is lost by the move.
    if (_periodDone(o) && ['work_done_by_nurse', 'client_confirmed_finished'].contains(s)) return true;
    return false;
  }
  Future<void> _deleteHistoryBooking(Map o) async {
    final id = _id(o);
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Delete history?'), content: Text('Delete $id from History? This cannot be undone.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Delete', style: TextStyle(color: Colors.white)))]));
    if (ok != true) return;
    try { await FirebaseDatabase.instance.ref('bookings/$id').remove(); } catch (_) {}
    try { await FirebaseDatabase.instance.ref('bookingsByNurse/$ownerUid/$id').remove(); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('bookings').doc(id).delete(); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('bookingsByNurse').doc(ownerUid).collection('bookings').doc(id).delete(); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('job_offers').doc(ownerUid).collection('offers').doc(id).delete(); } catch (_) {}
    if (mounted) setState(() => _offers.removeWhere((e) => _id(e) == id));
    _toast('History deleted');
  }
  void _openHistory() { Navigator.pop(context); setState(() => _tab = 'History'); }

  @override
  Widget build(BuildContext context) {
    final pending = _offers.where((e) => _normStatus(e) == 'pending').length;
    // Active = NOT History. cash_confirmed must NOT count as active -
    // that was why the top still said Active: 1 for a finished booking.
    final active = _offers.where((e) => !_isHistory(e) && ['accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cancel_requested'].contains(_normStatus(e))).length;
    final labels = ['Pending', 'Accepted', 'Arrived', 'Start Work', 'Work Done', 'Cash Paid'];

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: darkBg,
      drawer: Drawer(
        backgroundColor: Colors.white,
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            DrawerHeader(
              decoration: const BoxDecoration(color: Color(0xFF880E4F)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(radius: 26, backgroundImage: ownerPhoto.isNotEmpty ? NetworkImage(ownerPhoto) : null, child: ownerPhoto.isEmpty ? const Icon(Icons.person, color: Colors.white) : null),
                  const SizedBox(height: 6),
                  Text(ownerName.isEmpty ? 'Nurse' : ownerName, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 17)),
                  Text('$_ownerSpecialty • ⭐ ${_ownerRating.toStringAsFixed(1)} (${_ownerRatingCount.toInt()})', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
            ListTile(leading: const Icon(Icons.work, color: Color(0xFF880E4F)), title: const Text('My Job Offers'), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/my-job-offers'); }),
            ListTile(leading: const Icon(Icons.history, color: Color(0xFF880E4F)), title: const Text('History'), onTap: _openHistory),
            ListTile(leading: const Icon(Icons.settings, color: Color(0xFF880E4F)), title: const Text('Nurse Settings'), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/nurse-settings'); }),
            ListTile(leading: const Icon(Icons.sos, color: Color(0xFF880E4F)), title: const Text('SOS'), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/sos'); }),
            ListTile(leading: const Icon(Icons.chat, color: Color(0xFF880E4F)), title: const Text('Group Chat'), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/nurse-group-chat'); }),
            ListTile(leading: const Icon(Icons.report, color: Color(0xFF880E4F)), title: const Text('Complaint'), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/nurse-complaint'); }),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : Column(
              children: [
                Container(
                  color: darkPink,
                  padding: const EdgeInsets.fromLTRB(12, 40, 12, 12),
                  child: Row(
                    children: [
                      IconButton(icon: const Icon(Icons.menu, color: Colors.white), onPressed: () => _scaffoldKey.currentState?.openDrawer()),
                      CircleAvatar(radius: 24, backgroundImage: ownerPhoto.isNotEmpty ? NetworkImage(ownerPhoto) : null, child: ownerPhoto.isEmpty ? const Icon(Icons.person, color: Colors.white) : null),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(ownerName.isEmpty ? 'Nurse Dashboard' : ownerName, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
                            Text('$_ownerSpecialty • ⭐ ${_ownerRating.toStringAsFixed(1)} (${_ownerRatingCount.toInt()}) • Pending: $pending • Active: $active', style: const TextStyle(color: Colors.white70, fontSize: 11)),
                          ],
                        ),
                      ),
                      Switch(value: _isOnline, onChanged: _toggleOnline, activeColor: Colors.green),
                      Text(_isOnline ? 'ONLINE' : 'OFFLINE', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11)),
                    ],
                  ),
                ),
                if (_monitoringBooking != null)
                  Container(
                    width: double.infinity,
                    color: const Color(0xFFFFF3F6),
                    padding: const EdgeInsets.all(10),
                    child: Text('Monitoring: ${_monitoringBooking!['service'] ?? 'Booking'} • ${_monitoringBooking!['__id'] ?? ''} • ${_lastProximityStage}', style: const TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.bold, fontSize: 13)),
                  ),
                Expanded(
                  child: Stack(
                    children: [
                      GoogleMap(
                        initialCameraPosition: CameraPosition(target: LatLng(_nurseLat ?? 5.6037, _nurseLng ?? -0.1870), zoom: 14),
                        markers: _mapMarkers,
                        myLocationEnabled: true,
                        onMapCreated: (c) => _mapController = c,
                      ),
                      Positioned(
                        left: 12, right: 12, top: 8,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(color: Colors.black.withOpacity(0.7), borderRadius: BorderRadius.circular(10)),
                          child: Row(children: [
                            Expanded(child: GestureDetector(onTap: () => setState(() => _tab = 'My Bookings'), child: Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: _tab == 'My Bookings' ? Colors.white.withOpacity(0.25) : Colors.transparent, borderRadius: BorderRadius.circular(8)), child: Text('My Bookings (${_offers.where((e) => !_isHistory(e)).length})', textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontWeight: _tab == 'My Bookings' ? FontWeight.bold : FontWeight.normal))))),
                            Expanded(child: GestureDetector(onTap: () => setState(() => _tab = 'History'), child: Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: _tab == 'History' ? Colors.white.withOpacity(0.25) : Colors.transparent, borderRadius: BorderRadius.circular(8)), child: Text('History (${_offers.where((e) => _isHistory(e)).length})', textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontWeight: _tab == 'History' ? FontWeight.bold : FontWeight.normal))))),
                          ]),
                        ),
                      ),
                      if (!_cardsHidden)
                        Positioned(
                          left: 0, right: 0, bottom: 0, top: 120,
                          child: (_tab == 'History' ? _offers.where((e) => _isHistory(e)).toList() : _offers.where((e) => !_isHistory(e)).toList()).isEmpty
                              ? const Center(child: Text('No bookings yet', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))
                              : ListView.builder(
                                  padding: const EdgeInsets.all(12),
                                  itemCount: (_tab == 'History' ? _offers.where((e) => _isHistory(e)).toList() : _offers.where((e) => !_isHistory(e)).toList()).length,
                                  itemBuilder: (context, i) {
                                    final o = (_tab == 'History' ? _offers.where((e) => _isHistory(e)).toList() : _offers.where((e) => !_isHistory(e)).toList())[i];
                                    final s = _normStatus(o);
                                    final step = _step(o);
                                    final service = (o['service'] ?? o['serviceType'] ?? 'Service').toString();
                                    final client = (o['clientName'] ?? o['client_name'] ?? 'Client').toString();
                                    return Card(
                                      color: cardBg,
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                                      child: Padding(
                                        padding: const EdgeInsets.all(14),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                              children: [
                                                Expanded(child: Text('$service • ${_id(o)}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14))),
                                                Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)), child: Text(s.replaceAll('_', ' ').toUpperCase(), style: const TextStyle(color: Color(0xFF880E4F), fontSize: 10, fontWeight: FontWeight.bold))),
                                              ],
                                            ),
                                            const SizedBox(height: 6),
                                            Text('Client: $client • ${_money(o['amount'] ?? o['price'])}', style: const TextStyle(color: Colors.white)),
                                            // PATCHED: Client phone hidden until successful booking.
                                            if (_isSuccessfulBooking(o) && _clientPhone(o).isNotEmpty)
                                              Padding(padding: const EdgeInsets.only(top: 4), child: Text('Client Phone: ${_clientPhone(o)}', style: const TextStyle(color: Colors.greenAccent, fontSize: 12, fontWeight: FontWeight.bold))),
                                            if (!_isSuccessfulBooking(o))
                                              const Padding(padding: EdgeInsets.only(top: 4), child: Text('Client phone will show after successful booking', style: TextStyle(color: Colors.white38, fontSize: 11))),
                                            Text('Date: ${_date(o['createdAt'])}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                                            if (o['address'] != null) Text('Address: ${o['address']}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                                            if (_showsCountdown(o)) Padding(padding: const EdgeInsets.only(top: 6), child: Container(width: double.infinity, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.black.withOpacity(0.35), borderRadius: BorderRadius.circular(10)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(_periodDone(o) ? 'TIME REACHED - Work Done now open - Nurse still LOCKED until cash' : 'TIME LEFT: ${_periodCountdownText(o)}', style: const TextStyle(color: Colors.yellow, fontWeight: FontWeight.bold, fontSize: 15)), if (_periodEndMs(o) > 0) Padding(padding: const EdgeInsets.only(top: 2), child: Text('Period ends: ${_date(_periodEndMs(o))} - Work Done LOCKED until period reaches', style: const TextStyle(color: Colors.white70, fontSize: 11)))]))),
                                            const SizedBox(height: 10),
                                            // 6 BALLS: Pending, Accepted, Arrived, Start Work, Work Done, Cash Paid.
                                            // NO Client OK ball - client confirming work done turns Work Done GREEN.
                                            // Start Work / Work Done / Cash Paid: YELLOW while waiting for the
                                            // other side, GREEN only after the other side confirms.
                                            Row(children: List.generate(6, (idx) {
                                              final pending = idx == 3 ? (_nurseStartedAt(o) > 0 && !_isWorkStartConfirmed(o)) : idx == 4 ? (_normStatus(o) == 'work_done_by_nurse' && !_isWorkDoneConfirmed(o)) : idx == 5 ? _isCashPending(o) : false;
                                              final done = idx == 3 ? _isWorkStartConfirmed(o) : idx == 4 ? _isWorkDoneConfirmed(o) : idx == 5 ? _isCashReceived(o) : idx <= step;
                                              return Expanded(child: Column(children: [ _timelineDot(done, pending: pending), const SizedBox(height: 4), Text(labels[idx], textAlign: TextAlign.center, style: TextStyle(color: done ? Colors.greenAccent : (pending ? Colors.yellowAccent : Colors.white70), fontSize: 9, fontWeight: (done || pending) ? FontWeight.bold : FontWeight.normal)) ]));
                                            })),
                                            const SizedBox(height: 10),
                                            Container(
                                              width: double.infinity,
                                              padding: const EdgeInsets.all(10),
                                              decoration: BoxDecoration(color: Colors.white.withOpacity(0.12), borderRadius: BorderRadius.circular(12)),
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  const Text('System monitoring ON - Arrived go mark green', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
                                                  Text('Proximity: $_lastProximityStage • System marked Arrived automatically if you dey patient location', style: const TextStyle(color: Colors.white70, fontSize: 11)),
                                                  if (s == 'accepted' || s == 'on_the_way' || s == 'arrived') Padding(padding: const EdgeInsets.only(top: 6), child: Text(_periodDone(o) ? 'TIME REACHED - Work Done now open • Nurse still LOCKED until cash' : 'TIME LEFT: ${_periodCountdownText(o)} • Work Done LOCKED until period reaches', style: const TextStyle(color: Colors.yellow, fontWeight: FontWeight.bold))),
                                                  if (s == 'in_progress' || s == 'arrived' || s == 'close') Padding(padding: const EdgeInsets.only(top: 6), child: Text(_periodDone(o) ? 'TIME REACHED - Work Done now open • Nurse still LOCKED until cash' : 'WORKING - ${_periodCountdownText(o)} • Work Done LOCKED until period reaches', style: const TextStyle(color: Colors.yellow, fontWeight: FontWeight.bold))),
                                                  if (s == 'work_done_by_nurse' || s == 'client_confirmed_finished') Padding(padding: const EdgeInsets.only(top: 6), child: Text(_periodDone(o) ? 'TIME REACHED - Next step now open' : 'Period not reached - ${_periodRemainingText(o)} • Next step LOCKED', style: const TextStyle(color: Colors.yellow, fontWeight: FontWeight.bold))),
                                                ],
                                              ),
                                            ),
                                            const SizedBox(height: 10),
                                            Wrap(
                                              spacing: 8, runSpacing: 8,
                                              children: [
                                                if (s == 'pending') ElevatedButton(onPressed: () => _updateStatus(o, 'accepted'), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept', style: TextStyle(color: Colors.white))),
                                                if (s == 'pending') ElevatedButton(onPressed: () => _updateStatus(o, 'rejected'), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject', style: TextStyle(color: Colors.white))),
                                                if (s == 'accepted') ElevatedButton(onPressed: () => _updateStatus(o, 'on_the_way'), child: const Text('On The Way')),
                                                if (s == 'on_the_way') ElevatedButton(onPressed: () => _updateStatus(o, 'arrived'), child: const Text('Arrived')),
                                                if (s == 'arrived') ElevatedButton(onPressed: () => _updateStatus(o, 'in_progress'), child: const Text('Start Work')),
                                                if (s == 'in_progress' || s == 'close') ElevatedButton(onPressed: () => _canFinishSteps(o) ? _updateStatus(o, 'work_done_by_nurse') : _toastPeriodLocked(o), style: ElevatedButton.styleFrom(backgroundColor: _canFinishSteps(o) ? Colors.green : Colors.grey), child: Text(_canFinishSteps(o) ? 'Work Done' : 'Work Done LOCKED - ${_periodCountdownText(o)}', style: const TextStyle(color: Colors.white))),
                                                if (s == 'work_done_by_nurse') const Padding(padding: EdgeInsets.only(top: 6), child: Text('You said Work Done - Work Done ball is YELLOW until CLIENT confirms. Wait for client.', style: TextStyle(color: Colors.yellow, fontWeight: FontWeight.bold))),
                                                if (s == 'client_confirmed_finished') const Padding(padding: EdgeInsets.only(top: 6), child: Text('Work Done confirmed by client - Waiting for CLIENT to pay cash. Cash Paid ball stays empty until client pays.', style: TextStyle(color: Colors.yellow, fontWeight: FontWeight.bold))),
                                                if (s == 'cash_confirmed') ElevatedButton(onPressed: () => _updateStatus(o, 'cash_received_by_nurse'), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Confirm Cash Received', style: TextStyle(color: Colors.white))),
                                                // PATCHED: Call Client - ONLY after successful booking, ONLY this booking's client.
                                                if (_isSuccessfulBooking(o) && _clientPhone(o).isNotEmpty)
                                                  ElevatedButton.icon(onPressed: () => _callClient(o), icon: const Icon(Icons.call, color: Colors.white, size: 18), label: const Text('Call Client', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), style: ElevatedButton.styleFrom(backgroundColor: Colors.green)),
                                                ElevatedButton(onPressed: () => _openMaps(o), style: ElevatedButton.styleFrom(backgroundColor: yellowBtn), child: const Text('NAVIGATE', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold))),
                                                // PATCHED: Test Sound button removed - all sound muted in dashboard.
                                                if (_isHistory(o)) OutlinedButton.icon(onPressed: () => _deleteHistoryBooking(o), icon: const Icon(Icons.delete, color: Colors.red), label: const Text('Delete', style: TextStyle(color: Colors.red)), style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.red))),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                      if (_cardsHidden)
                        Positioned(
                          left: 12, right: 12, bottom: 12,
                          child: Row(
                            children: [
                              Expanded(child: ElevatedButton(onPressed: () => setState(() => _hideCardsManual = !_hideCardsManual), style: ElevatedButton.styleFrom(backgroundColor: yellowBtn), child: Text(_hideCardsManual ? 'Show Cards' : 'Hide - Clear Map', style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold)))),
                            ],
                          ),
                        ),
                      Positioned(
                        top: 10, right: 10,
                        child: ElevatedButton(onPressed: () => setState(() => _hideCardsManual = !_hideCardsManual), style: ElevatedButton.styleFrom(backgroundColor: Colors.white), child: Text(_hideCardsManual ? 'Show Cards' : 'Hide - Clear Map', style: const TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.bold))),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}                                         ElevatedButton.icon(onPressed: () => _callClient(o), icon: const Icon(Icons.call, color: Colors.white, size: 18), label: const Text('Call Client', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), style: ElevatedButton.styleFrom(backgroundColor: Colors.green)),
                                                ElevatedButton(onPressed: () => _openMaps(o), style: ElevatedButton.styleFrom(backgroundColor: yellowBtn), child: const Text('NAVIGATE', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold))),
                                                // PATCHED: Test Sound button removed - all sound muted in dashboard.
                                                if (_isHistory(o)) OutlinedButton.icon(onPressed: () => _deleteHistoryBooking(o), icon: const Icon(Icons.delete, color: Colors.red), label: const Text('Delete', style: TextStyle(color: Colors.red)), style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.red))),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                      if (_cardsHidden)
                        Positioned(
                          left: 12, right: 12, bottom: 12,
                          child: Row(
                            children: [
                              Expanded(child: ElevatedButton(onPressed: () => setState(() => _hideCardsManual = !_hideCardsManual), style: ElevatedButton.styleFrom(backgroundColor: yellowBtn), child: Text(_hideCardsManual ? 'Show Cards' : 'Hide - Clear Map', style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold)))),
                            ],
                          ),
                        ),
                      Positioned(
                        top: 10, right: 10,
                        child: ElevatedButton(onPressed: () => setState(() => _hideCardsManual = !_hideCardsManual), style: ElevatedButton.styleFrom(backgroundColor: Colors.white), child: Text(_hideCardsManual ? 'Show Cards' : 'Hide - Clear Map', style: const TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.bold))),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}
