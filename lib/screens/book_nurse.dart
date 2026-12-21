import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'live_nurse_map.dart';

// ===== PAYSTACK - PUBLIC KEY ONLY - LIVE =====
const String paystackPublicKey = 'pk_live_f17ae09bf855010825cbfccdda8e724553ab747b';

/// Book Nurse - FULL FILE - GPS + GEOCODING + PAYSTACK INLINE + TIMER + 80% CASH + RATING
/// - CLIENT: live GPS auto (Geolocator)
/// - PATIENT: If Same Location = ON -> patient = client GPS
///            If Same Location = OFF (booking for someone else) -> type patient location text
///            -> Geocoding converts text to patientLat / patientLng for map
/// - ONLY ONLINE NURSES show
/// - CEO Live Rates: config/rates + ceoPricing + pricing
/// - Currencies: GHS, NGN, USD, ZAR, KES, UGX, TZS, XOF, GMD, RWF, ZMW, EGP - NO CONVERSION
/// - 20% via REAL Paystack pk_live Inline WebView. NO booking ID before 20%.
/// - After 20%: booking ID BK_... born, status pending, timer starts.
/// FIX 10/12 LOCK: a nurse with an active booking whose period is NOT completed
/// is BUSY - she is hidden from this list and cannot be booked again until
/// her period completes / booking moves to History. Checked at list time AND
/// again just before Paystack, so two clients cannot grab the same nurse.
/// - Timer 08:00-17:00 inside booking ID. Nurse CANNOT confirm 80% before timer finish.
/// - After timer: Nurse Confirm 80% Cash Received -> status completed -> Rating opens.
/// FIX 15/12 - SMS OFF FOR EVERYTHING. Only 2 voice calls exist.
 /// Rest must not push SMS: pending / accepted / arrived / start work /
 /// work done / client OK / cash / rating / cancel = NO SMS. The app saves
 /// smsDisabled:true + noSms:true + smsPendingSent:true so even an old
 /// deployed server sees "SMS already handled" and does not send one.
 /// Server file: index_arkesel_voice_only_no_sms.js (SMS_ENABLED=false).
/// FIX 14/12 - ARKESEL VOICE CALLS, ONLY 2:
///  1. New offer -> NURSE: "You have gotten a new offer, kindly accept or reject."
///  2. Nurse arrived -> CLIENT: "Your nurse has arrived."
///  The rest (accepted / start work / work done / cash / rating / cancel) get
///  NO voice call - SMS / push only. Flags voicePendingSent / voiceArrivedSent
///  below stop the same booking calling twice. Server file: index_arkesel_voice.js
/// FIX 13/12 - ARKESEL: pending SMS went to CLIENT instead of NURSE.
/// WHY (proven from your screenshot + this file): _saveBooking saved
/// 'nursePhone': selectedNursePhone, but selectedNursePhone is EMPTY in
/// 3 real paths - preselected from prefs only, extension fallback, empty
/// nurse list. Server then had no nurse number, fell back to clientPhone,
/// and YOU got the nurse's "Open app to accept" SMS. FIX: _saveBooking now
/// RE-FETCHES the nurse phone from nurses/ + nurse_registrations/ right
/// before saving, writes it as smsToNursePhone + smsTo:'nurse', and REFUSES
/// to save if nursePhone is empty OR equals clientPhone. Server must NEVER
/// fall back to clientPhone (see index_arkesel_fix.js).
/// NOTE: "Sender can't accept replies" in your screenshot is NORMAL -
/// Arkesel sender ID Lovecare is one-way, it is not a bug.
/// FIX 13/12 (3 PROBLEMS, ALL IN THIS FILE):
///  1) TIMER GATE: _workFinished used to be `_workLeft==0`, and _workLeft starts at 0,
///     so buttons looked finished BEFORE work started. Now _workFinished needs
///     _workStarted==true AND now>=_workEndAt. Work Done needs timer finished,
///     Client OK needs Work Done, Cash Paid needs Client OK, Rating needs Cash Paid.
///     Timer starts ONLY in _markStartWork (Start Work GREEN), never on 20% payment.
///  2) CLIENT CANCEL: old code had NO cancel in this file, so CEO/nurse saw nothing.
///     _clientCancelOffer now writes cancelled_by_client + needsCeoReview +
///     needsNurseConfirm to ALL booking copies + ceoCancellations + nurseInbox.
///  3) NURSE PENDING SOUND: _saveBooking now writes pendingAt + needsNurseSound +
///     lastChangedBy=client (what index.js uses to pick the nurse) AND a
///     nurseInbox/<nurseId>/<bookingId> row, so the nurse gets FCM (closed app)
///     + an in-app banner/sound row even if FCM is delayed. Server must send
///     android {channelId:'love_care_alerts_v2', sound:'default'} - see note in _saveBooking.
/// EXTENSION: after rating, client can book SAME nurse again for a continual
/// extended booking by paying another 20%. New BK_ id, new period, same nurse.

class BookNurseScreen extends StatefulWidget {
  // EXTENSION: after rating, client books SAME nurse again with another 20%.
  // Pass these from My Bookings -> Extend. All optional, normal booking when null.
  final String? extendNurseId;
  final String? extendNurseName;
  final String? extendFromBookingId;
  final Map<String, dynamic>? extendPrefill;
  const BookNurseScreen({super.key, this.extendNurseId, this.extendNurseName, this.extendFromBookingId, this.extendPrefill, this.embedded = false});
  final bool embedded;
  @override
  State<BookNurseScreen> createState() => _BookNurseScreenState();
}

class _BookNurseScreenState extends State<BookNurseScreen> {
  final _clientNameCtrl = TextEditingController();
  String _clientPhotoUrl = ''; // client's own photo - shown on top of Book a Nurse
  // CLIENT LOCATION CHOICE: 'gps' = Lively current GPS, 'registration' = location saved at registration.
  String _clientLocationMode = 'gps';
  String _regLocText = '';
  double? _regLat;
  double? _regLng;
  final _clientPhoneCtrl = TextEditingController();
  final _clientEmailCtrl = TextEditingController();
  final _clientLocCtrl = TextEditingController();
  final _patientNameCtrl = TextEditingController();
  final _patientPhoneCtrl = TextEditingController();
  final _patientLocCtrl = TextEditingController();
  String patientRelationship = 'Self';
  bool sameLocation = true;

  String currency = 'GHS';
  double transport = 0;
  String startTime = '08:00';
  String endTime = '17:00';
  bool _use24Hour = false;
  String careMode = 'Daily';
  String homePaymentChoice = '';
  bool _homeDestLocked = false; // destination chosen on home card must not be overwritten by GPS // Cash/MoMo/Card chosen on home card; 20% still via Paystack
  int quantity = 1;

  static const List<Map<String, String>> paystackCurrencies = [
    {'code': 'GHS', 'label': 'Ghana - Cedis (GHS)'},
    {'code': 'NGN', 'label': 'Nigeria - Naira (NGN)'},
    {'code': 'USD', 'label': 'USA / International - Dollars (USD)'},
    {'code': 'ZAR', 'label': 'South Africa - Rand (ZAR)'},
    {'code': 'KES', 'label': 'Kenya - Shilling (KES)'},
    {'code': 'UGX', 'label': 'Uganda - Shilling (UGX)'},
    {'code': 'TZS', 'label': 'Tanzania - Shilling (TZS)'},
    {'code': 'XOF', 'label': 'West Africa - CFA (XOF)'},
    {'code': 'GMD', 'label': 'Gambia - Dalasi (GMD)'},
    {'code': 'RWF', 'label': 'Rwanda - Franc (RWF)'},
    {'code': 'ZMW', 'label': 'Zambia - Kwacha (ZMW)'},
    {'code': 'EGP', 'label': 'Egypt - Pound (EGP)'},
  ];

  double? clientLat;
  double? clientLng;
  double? patientLat;
  double? patientLng;
  double searchRadius = 500; // FIX: match client dashboard (500km) - was 20, so dashboard showed 1 nurse but Book Nurse showed 0

  List<Map> onlineNurses = [];
  String? selectedNurseId;
  String selectedNurseName = '';
  String selectedNursePhone = '';
  String _loadError = '';
  // FIX: pre-selected nurse from client dashboard (route args + SharedPreferences fallback)
  String? _preselectedNurseId;
  String _preselectedNurseName = '';
  bool _preselectedLoaded = false;
  bool _disposed = false;
  bool isPaying = false;
  bool _paid20 = false;
  String _paidBookingId = '';

  // ===== TIMER + 80% CASH =====
  DateTime? _workStartAt;
  DateTime? _workEndAt;
  Timer? _workTimer;
  Duration _workLeft = Duration.zero;
  // FIX 1 - stage flags. Each step is stored in DB, not just local memory,
  // so My Bookings / nurse dashboard / CEO all see the same truth.
  bool _workStarted = false;
  bool _workDone = false;
  bool _clientOk = false;
  bool _rated = false;
  bool _cancelled = false;
  bool _cancelling = false;
  bool _cash80Confirmed = false; // FIX BUILD: was used at lines 174,175,1284,1375,1591,1611 but never declared - this one line fixes all those errors
  // FIX 1 - OLD BUG: _workFinished was `_workLeft==0`, and _workLeft STARTS at 0,
  // so it was TRUE before work even started. Now: must have started AND end passed.
  bool get _workFinished => _workStarted && _workEndAt != null && DateTime.now().isAfter(_workEndAt!);
  bool get _timerFinished => _workFinished;
  String get _timerText {
    if (!_workStarted) return 'Timer NOT started - tap Start Work (green) to start counting';
    if (_workFinished) return 'Timer FINISHED - Work Done / Client OK / Cash Paid / Rating now unlocked';
    final left = _workEndAt!.difference(DateTime.now());
    return 'Timer counting: ${left.inHours}h ${left.inMinutes % 60}m ${left.inSeconds % 60}s left - Work Done / Client OK / Cash Paid / Rating LOCKED';
  }
  // Gate helpers - used by BOTH the buttons (UI) and the methods (server re-check).
  bool get _canWorkDone => _workStarted && _timerFinished && !_workDone && !_cancelled;
  bool get _canClientOk => _workDone && _timerFinished && !_clientOk && !_cancelled;
  bool get _canCashPaid => _clientOk && _timerFinished && !_cash80Confirmed && !_cancelled;
  bool get _canRate => _cash80Confirmed && _timerFinished && !_rated && !_cancelled;

  StreamSubscription<DatabaseEvent>? _ratingsSub;
  final Map<String, Map<String, double>> _liveRatings = {};

  Map<String, double> ceoRates = {};
  double get hourlyRate => ceoRates[currency] ?? 0;
  double get ceoRate => hourlyRate;
  StreamSubscription<DatabaseEvent>? _ratesSub;
  StreamSubscription<DatabaseEvent>? _ratesSub2;
  StreamSubscription<DatabaseEvent>? _ratesSub3;

  bool get _isExtension => (widget.extendNurseId ?? '').isNotEmpty;
  @override
  void initState() {
    super.initState();
    if (_isExtension) {
      selectedNurseId = widget.extendNurseId;
      selectedNurseName = widget.extendNurseName ?? '';
    }
    _loadClient();
    _loadRates();
    _loadNurses();
    _listenLiveRatings();
    _listenRatingsRecomputed();
    _getGPS();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_preselectedLoaded) return;
    _preselectedLoaded = true;
    // Dashboard sends: Navigator.pushNamed('/book-nurse', arguments: {'preselectedNurseId': id, 'preselectedNurseName': name})
    // + SharedPreferences dashboardSelectedNurseId / dashboardSelectedNurseName.
    // Book Nurse NEVER read either before, so it re-filtered from scratch and lost her.
    try {
      final args = ModalRoute.of(context)?.settings.arguments;
      if (args is Map) {
        final id = (args['preselectedNurseId'] ?? args['preselectedId'] ?? args['nurseId'] ?? '').toString();
        if (id.isNotEmpty) { _preselectedNurseId = id; _preselectedNurseName = (args['preselectedNurseName'] ?? args['nurseName'] ?? '').toString(); }
      }
    } catch (_) {}
    _loadPreselectedFromPrefs();
    _loadPreselectedNurseDirect(); // do not wait for prefs / _loadNurses - dashboard args already in hand
  }

  // PRESELECTED = LAW. Dashboard chose her, Book Nurse does NOT search.
  // Fetch her record directly from nurses/<id> and put her in onlineNurses,
  // even if she is not in onlineNurses, has no GPS, or a stale isBusy flag.
  // This runs as soon as didChangeDependencies reads the route arguments,
  // NOT waiting for _loadNurses / GPS / the online list.
  Future<void> _loadPreselectedNurseDirect() async {
    final id = (_preselectedNurseId ?? '').trim();
    if (id.isEmpty) return;
    try {
      final snap = await FirebaseDatabase.instance.ref('nurses/$id').get();
      if (!snap.exists || snap.value is! Map) return;
      final n = Map<String, dynamic>.from(snap.value as Map);
      n['uid'] = id;
      n['distance'] = 0.0;
      if (!mounted) return;
      setState(() {
        selectedNurseId = id;
        if (_preselectedNurseName.isNotEmpty) selectedNurseName = _preselectedNurseName;
        if ((n['name'] ?? '').toString().isNotEmpty) selectedNurseName = n['name'].toString();
        selectedNursePhone = (n['phone'] ?? '').toString();
        final idx = onlineNurses.indexWhere((x) => x['uid']?.toString() == id);
        if (idx >= 0) { onlineNurses[idx] = {...onlineNurses[idx], ...n}; } else { onlineNurses = [n, ...onlineNurses]; }
        _loadError = '';
      });
    } catch (_) {}
  }

  Future<void> _loadPreselectedFromPrefs() async {
    try {
      if ((_preselectedNurseId ?? '').isEmpty) {
        final prefs = await SharedPreferences.getInstance();
        final id = (prefs.getString('dashboardSelectedNurseId') ?? '').trim();
        if (id.isNotEmpty) { _preselectedNurseId = id; _preselectedNurseName = prefs.getString('dashboardSelectedNurseName') ?? ''; }
      }
      if ((_preselectedNurseId ?? '').isNotEmpty) {
        if (mounted) setState(() { selectedNurseId = _preselectedNurseId; if (_preselectedNurseName.isNotEmpty) selectedNurseName = _preselectedNurseName; });
        _loadPreselectedNurseDirect(); // direct fetch first - _loadNurses must never be the only path
        _loadNurses();
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    _ratingsSub?.cancel();
    _ratesSub?.cancel();
    _ratesSub2?.cancel();
    _ratesSub3?.cancel();
    _workTimer?.cancel();
    _clientNameCtrl.dispose();
    _clientPhoneCtrl.dispose();
    _clientEmailCtrl.dispose();
    _clientLocCtrl.dispose();
    _patientNameCtrl.dispose();
    _patientPhoneCtrl.dispose();
    _patientLocCtrl.dispose();
    super.dispose();
  }

  Map<String, dynamic> _asMap(dynamic v) {
    if (v is Map) return Map<String, dynamic>.from(v);
    return {};
  }

  double _asDouble(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? 0;
  }

  double _ratingOf(Map n) {
    final id = (n['uid'] ?? '').toString();
    if (id.isNotEmpty && _liveRatings.containsKey(id)) return _liveRatings[id]!['avg'] ?? 0;
    return _asDouble(n['ratingAvg'] ?? n['rating'] ?? n['averageRating'] ?? 0);
  }

  double _ratingCountOf(Map n) {
    final id = (n['uid'] ?? '').toString();
    if (id.isNotEmpty && _liveRatings.containsKey(id)) return _liveRatings[id]!['count'] ?? 0;
    return _asDouble(n['ratingCount'] ?? 0);
  }

  Widget _ratingBadge(Map n, {double size = 12}) {
    final avg = _ratingOf(n);
    if (avg <= 0) return const Text('Not rated yet', style: TextStyle(color: Colors.white60, fontSize: 11));
    final count = _ratingCountOf(n);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.star, color: Colors.amber, size: 14),
      const SizedBox(width: 2),
      Text(avg.toStringAsFixed(1), style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: size)),
      if (count > 0) Text(' (${count.toInt()})', style: const TextStyle(color: Colors.white60, fontSize: 11)),
    ]);
  }

  void _listenLiveRatings() {
    _ratingsSub = FirebaseDatabase.instance.ref('nurses').onValue.listen((e) {
      if (e.snapshot.value is! Map) return;
      final Map all = Map.from(e.snapshot.value as Map);
      final Map<String, Map<String, double>> next = {};
      all.forEach((k, v) {
        if (v is Map) {
          final m = _asMap(v);
          final avg = _asDouble(m['ratingAvg'] ?? m['rating'] ?? m['averageRating'] ?? 0);
          final count = _asDouble(m['ratingCount'] ?? 0);
          if (avg > 0 || count > 0) next[k.toString()] = {'avg': avg, 'count': count};
        }
      });
      if (!_disposed && mounted) setState(() { _liveRatings.clear(); _liveRatings.addAll(next); });
    });
  }

  void _listenRatingsRecomputed() {
    // Same ONE TRUTH as Nurse Dashboard: recompute from individual ratings.
    // Recomputed average wins over stored ratingAvg, so both screens always match.
    final Map<String, Map<String, double>> sums = {}; // nurseId -> {sum, count}
    void apply(String nid, double r, String key) {
      if (nid.isEmpty || r <= 0) return;
      sums.putIfAbsent(nid, () => {'sum': 0, 'count': 0});
      sums[nid]!['sum'] = sums[nid]!['sum']! + r;
      sums[nid]!['count'] = sums[nid]!['count']! + 1;
      final next = Map<String, Map<String, double>>.from(_liveRatings);
      for (final e in sums.entries) { next[e.key] = {'avg': e.value['sum']! / e.value['count']!, 'count': e.value['count']!}; }
      if (!_disposed && mounted) setState(() { _liveRatings.clear(); _liveRatings.addAll(next); });
    }
    final db = FirebaseDatabase.instance;
    db.ref('ratings').onValue.listen((e) { if (e.snapshot.value is Map) (e.snapshot.value as Map).forEach((k, v) { if (v is Map) { final m = _asMap(v); apply((m['nurseId'] ?? m['nurseUid'] ?? '').toString(), _asDouble(m['rating'] ?? m['stars'] ?? 0), '$k'); } }); });
    db.ref('nurseRatings').onValue.listen((e) { if (e.snapshot.value is Map) (e.snapshot.value as Map).forEach((nid, v) { if (v is Map) (v as Map).forEach((k, vv) { if (vv is Map) { final m = _asMap(vv); apply(nid.toString(), _asDouble(m['rating'] ?? m['stars'] ?? 0), '$k'); } else if (vv is num) apply(nid.toString(), vv.toDouble(), '$k'); }); }); });
    db.ref('bookings').onValue.listen((e) { if (e.snapshot.value is Map) (e.snapshot.value as Map).forEach((k, v) { if (v is Map) { final m = _asMap(v); final r = _asDouble(m['rating'] ?? 0); if (r > 0) apply((m['nurseId'] ?? m['nurseUid'] ?? '').toString(), r, 'booking/$k'); } }); });
    FirebaseFirestore.instance.collection('ratings').snapshots().listen((s) { for (final d in s.docs) { final m = d.data(); apply((m['nurseId'] ?? m['nurseUid'] ?? '').toString(), _asDouble(m['rating'] ?? m['stars'] ?? 0), 'fs/${d.id}'); } });
  }

  double _haversine(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371;
    final dLat = (lat2 - lat1) * math.pi / 180;
    final dLon = (lon2 - lon1) * math.pi / 180;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180) * math.cos(lat2 * math.pi / 180) *
            math.sin(dLon / 2) * math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return r * c;
  }

  String _firstName(String full) {
    final parts = full.trim().split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    if (parts.isEmpty) return 'Nurse';
    final f = parts.first.toLowerCase();
    return f[0].toUpperCase() + f.substring(1);
  }

  String _mediaFromMap(Map n, bool isVideo) {
    if (isVideo) {
      // Registration video: try every name registration / CEO approval can save it under.
      // First non-empty wins - so an empty pool entry can never hide the real upload.
      for (final k in ['video', 'videoUrl', 'videoURL', 'introVideo', 'introVideoUrl', 'profileVideo', 'profileVideoUrl', 'nurseVideo', 'nurseVideoUrl', 'videoLink', 'introductionVideo', 'intro_video_url']) {
        final v = (n[k] ?? '').toString().trim();
        if (v.isNotEmpty) return v;
      }
      return '';
    }
    return (n['photo'] ?? n['photoUrl'] ?? n['photoURL'] ?? n['image'] ?? n['profilePhoto'] ?? '').toString();
  }

  Map<String, dynamic>? get _autoPickedNurse {
    if (selectedNurseId == null) return null;
    try {
      return Map<String, dynamic>.from(onlineNurses.firstWhere((x) => x['uid'] == selectedNurseId));
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadClient() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final user = FirebaseAuth.instance.currentUser;
      _clientNameCtrl.text = prefs.getString('clientName') ?? user?.displayName ?? '';
      _clientPhotoUrl = prefs.getString('clientPhoto') ?? prefs.getString('clientPhotoUrl') ?? user?.photoURL ?? '';
      if (user != null && _clientPhotoUrl.isEmpty) {
        try {
          final snap = await FirebaseDatabase.instance.ref('clients/${user.uid}').get();
          if (snap.exists && snap.value is Map) {
            final m = _asMap(snap.value);
            for (final k in ['photo', 'photoUrl', 'photoURL', 'profilePhoto', 'image', 'avatar']) {
              if ((m[k] ?? '').toString().trim().isNotEmpty) { _clientPhotoUrl = m[k].toString().trim(); break; }
            }
          }
        } catch (_) {}
      }
      if (user != null && _clientPhotoUrl.isEmpty) {
        try {
          final doc = await FirebaseFirestore.instance.collection('clients').doc(user.uid).get();
          final d = doc.data() ?? {};
          for (final k in ['photo', 'photoUrl', 'photoURL', 'profilePhoto', 'image', 'avatar']) {
            if ((d[k] ?? '').toString().trim().isNotEmpty) { _clientPhotoUrl = d[k].toString().trim(); break; }
          }
        } catch (_) {}
      }
      // PHONE FROM REGISTRATION: prefs may hold '' (empty string is NOT null, so ?? never
      // fell through) and Auth phoneNumber may be empty too. Registration record is truth.
      // Same for location: registration location is kept separately so the client can
      // CHOOSE it vs Live GPS, instead of one overwriting the other.
      String regPhone = '', regName = '', regEmail = '', regLoc = '';
      double? regLat, regLng;
      if (user != null) {
        try {
          final snap = await FirebaseDatabase.instance.ref('clients/${user.uid}').get();
          if (snap.exists && snap.value is Map) {
            final m = _asMap(snap.value);
            String pick(List<String> keys) { for (final k in keys) { final v = (m[k] ?? '').toString().trim(); if (v.isNotEmpty) return v; } return ''; }
            regPhone = pick(['phone', 'phoneNumber', 'mobile', 'contact', 'telephone', 'clientPhone']);
            regName = pick(['name', 'fullName', 'clientName', 'username']);
            regEmail = pick(['email', 'clientEmail']);
            regLoc = pick(['location', 'locationText', 'clientLocationText', 'clientLocation', 'address', 'homeAddress', 'residence', 'area', 'city', 'clientLoc']);
            regLat = _asDouble(m['lat'] ?? m['latitude'] ?? m['clientLat'] ?? m['locationLat'] ?? m['latitute']);
            regLng = _asDouble(m['lng'] ?? m['longitude'] ?? m['clientLng'] ?? m['locationLng'] ?? m['long']);
          }
        } catch (_) {}
        try {
          final doc = await FirebaseFirestore.instance.collection('clients').doc(user.uid).get();
          final d = doc.data() ?? {};
          String pickF(List<String> keys) { for (final k in keys) { final v = (d[k] ?? '').toString().trim(); if (v.isNotEmpty) return v; } return ''; }
          if (regPhone.isEmpty) regPhone = pickF(['phone', 'phoneNumber', 'mobile', 'contact', 'telephone', 'clientPhone']);
          if (regName.isEmpty) regName = pickF(['name', 'fullName', 'clientName', 'username']);
          if (regEmail.isEmpty) regEmail = pickF(['email', 'clientEmail']);
          if (regLoc.isEmpty) regLoc = pickF(['location', 'locationText', 'clientLocationText', 'clientLocation', 'address', 'homeAddress', 'residence', 'area', 'city', 'clientLoc']);
          if ((regLat ?? 0) == 0) { final v = _asDouble(d['lat'] ?? d['latitude'] ?? d['clientLat']); if (v != 0) regLat = v; }
          if ((regLng ?? 0) == 0) { final v = _asDouble(d['lng'] ?? d['longitude'] ?? d['clientLng']); if (v != 0) regLng = v; }
        } catch (_) {}
      }
      _clientNameCtrl.text = regName.isNotEmpty ? regName : (prefs.getString('clientName') ?? user?.displayName ?? '');
      // Registration phone wins. Empty prefs '' must NOT block it.
      _clientPhoneCtrl.text = regPhone.isNotEmpty ? regPhone : ((prefs.getString('clientPhone') ?? '').trim().isNotEmpty ? prefs.getString('clientPhone')! : (user?.phoneNumber ?? ''));
      _clientEmailCtrl.text = regEmail.isNotEmpty ? regEmail : (prefs.getString('clientEmail') ?? user?.email ?? '');
      _regLocText = regLoc.isNotEmpty ? regLoc : (prefs.getString('clientLoc') ?? '');
      _regLat = (regLat ?? 0) != 0 ? regLat : null;
      _regLng = (regLng ?? 0) != 0 ? regLng : null;
      _clientLocationMode = prefs.getString('clientLocationMode') ?? 'gps';
      _clientLocCtrl.text = prefs.getString('clientLoc') ?? '';
      _use24Hour = prefs.getBool('timeFormat24') ?? false;
      _patientNameCtrl.text = _clientNameCtrl.text;
      _patientPhoneCtrl.text = _clientPhoneCtrl.text;
      final pre = widget.extendPrefill;
      if (pre != null) {
        String s(dynamic v) => (v ?? '').toString();
        if (s(pre['clientName']).isNotEmpty) _clientNameCtrl.text = s(pre['clientName']);
        if (s(pre['clientPhone']).isNotEmpty) _clientPhoneCtrl.text = s(pre['clientPhone']);
        if (s(pre['clientEmail']).isNotEmpty) _clientEmailCtrl.text = s(pre['clientEmail']);
        if (s(pre['clientLocationText']).isNotEmpty) _clientLocCtrl.text = s(pre['clientLocationText']);
        if (s(pre['patientName']).isNotEmpty) _patientNameCtrl.text = s(pre['patientName']);
        if (s(pre['patientPhone']).isNotEmpty) _patientPhoneCtrl.text = s(pre['patientPhone']);
        if (s(pre['patientLocationText']).isNotEmpty) _patientLocCtrl.text = s(pre['patientLocationText']);
        if (s(pre['patientRelationship']).isNotEmpty) patientRelationship = s(pre['patientRelationship']);
        if (s(pre['currency']).isNotEmpty) currency = s(pre['currency']);
        if (s(pre['careMode']).isNotEmpty) careMode = s(pre['careMode']);
        if (s(pre['startTime']).isNotEmpty) startTime = s(pre['startTime']);
        if (s(pre['endTime']).isNotEmpty) endTime = s(pre['endTime']);
        if (pre['quantity'] is num) quantity = (pre['quantity'] as num).toInt();
        if (pre['transport'] is num) transport = (pre['transport'] as num).toDouble();
        if (pre['sameLocation'] is bool) sameLocation = pre['sameLocation'] as bool;
        if (pre['patientLat'] is num) patientLat = (pre['patientLat'] as num).toDouble();
        if (pre['patientLng'] is num) patientLng = (pre['patientLng'] as num).toDouble();
      }
      // HOME CARD AUTOFILL: destination/duration/payment chosen on main.dart map
      final homeDest = (prefs.getString('pending_destination') ?? '').trim();
      if (homeDest.isNotEmpty) {
        _homeDestLocked = true; _clientLocationMode = 'home';
        _clientLocCtrl.text = homeDest;
        if (sameLocation) _patientLocCtrl.text = homeDest;
        final hLat = prefs.getDouble('pending_dest_lat');
        final hLng = prefs.getDouble('pending_dest_lng');
        if (hLat != null && hLng != null) { clientLat = hLat; clientLng = hLng; if (sameLocation) { patientLat = hLat; patientLng = hLng; } }
      }
      homePaymentChoice = prefs.getString('pending_payment') ?? '';
      startTime = prefs.getString('calc_start_time') ?? startTime;
      endTime = prefs.getString('calc_end_time') ?? endTime;
      careMode = prefs.getString('calc_care_mode') ?? careMode;
      quantity = prefs.getInt('calc_quantity') ?? quantity;
      transport = prefs.getDouble('calc_transport') ?? transport;
      currency = prefs.getString('calc_currency') ?? currency;
      if (mounted) setState(() {});
      // Apply saved choice AFTER everything else loaded, so registration choice is not overwritten by GPS.
      if (_clientLocationMode == 'registration') _applyClientLocationMode('registration', save: false);
    } catch (_) {}
  }

  // CLIENT LOCATION CHOICE - GPS vs REGISTRATION. Called from the two chips below the location field.
  Future<void> _applyClientLocationMode(String mode, {bool save = true}) async {
    _clientLocationMode = mode;
    if (save) { try { final prefs = await SharedPreferences.getInstance(); await prefs.setString('clientLocationMode', mode); } catch (_) {} }
    if (mode == 'registration') {
      // Use the location saved when the client registered - text + coords if registration saved any.
      if (mounted) setState(() {
        _clientLocCtrl.text = _regLocText;
        if (_regLat != null && _regLng != null) { clientLat = _regLat; clientLng = _regLng; if (sameLocation) { patientLat = _regLat; patientLng = _regLng; _patientLocCtrl.text = _regLocText; } }
      });
      if (_regLat != null) _loadNurses();
    } else {
      // Lively current GPS - re-read live position now.
      await _getGPS();
    }
    if (mounted) setState(() {});
  }

  // ===== CEO LIVE RATES - GENERIC, NO CONVERSION =====
  Future<void> _loadRates() async {
    _listenCeoRates();
  }

  void _listenCeoRates() {
    void applyConfigRates(Map v) {
      bool changed = false;
      v.forEach((k, val) {
        final code = k.toString().toUpperCase();
        if (val is Map) {
          final m = _asMap(val);
          final r = _asDouble(m['hourly'] ?? m['rate'] ?? m['perHour'] ?? m['price']);
          if (r > 0 && ceoRates[code] != r) { ceoRates[code] = r; changed = true; }
        } else if (val is num) {
          final r = _asDouble(val);
          if (r > 0 && ceoRates[code] != r) { ceoRates[code] = r; changed = true; }
        }
      });
      if (changed && mounted) setState(() {});
    }

    void applySimplePricing(Map v) {
      bool changed = false;
      final ghs = _asDouble(v['cedis'] ?? v['cedisPerHour'] ?? v['ghs'] ?? v['GHS']);
      final usd = _asDouble(v['dollars'] ?? v['dollarsPerHour'] ?? v['usd'] ?? v['USD']);
      if (ghs > 0 && ceoRates['GHS'] != ghs) { ceoRates['GHS'] = ghs; changed = true; }
      if (usd > 0 && ceoRates['USD'] != usd) { ceoRates['USD'] = usd; changed = true; }
      for (final e in v.entries) {
        final code = e.key.toString().toUpperCase();
        if (code.length == 3 && e.value is num) {
          final r = _asDouble(e.value);
          if (r > 0 && code != 'GHS' && code != 'USD' && ceoRates[code] != r) {
            ceoRates[code] = r; changed = true;
          }
        }
      }
      for (final e in v.entries) {
        final code = e.key.toString().toUpperCase();
        if (code.length == 3 && e.value is Map) {
          final r = _asDouble(_asMap(e.value)['hourly'] ?? _asMap(e.value)['rate']);
          if (r > 0 && ceoRates[code] != r) { ceoRates[code] = r; changed = true; }
        }
      }
      if (changed && mounted) setState(() {});
    }

    try {
      _ratesSub = FirebaseDatabase.instance.ref('config/rates').onValue.listen((e) {
        if (e.snapshot.exists && e.snapshot.value is Map) applyConfigRates(_asMap(e.snapshot.value));
      });
      _ratesSub2 = FirebaseDatabase.instance.ref('ceoPricing').onValue.listen((e) {
        if (e.snapshot.exists && e.snapshot.value is Map) applySimplePricing(_asMap(e.snapshot.value));
      });
      _ratesSub3 = FirebaseDatabase.instance.ref('pricing').onValue.listen((e) {
        if (e.snapshot.exists && e.snapshot.value is Map) applySimplePricing(_asMap(e.snapshot.value));
      });
    } catch (_) {}
  }

  // ===== CLIENT LIVE GPS =====
  Future<void> _getGPS() async {
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return;
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
        if (perm == LocationPermission.denied) return;
      }
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high).timeout(const Duration(seconds: 10));
      if (_disposed || !mounted) return;
      if (_clientLocationMode == 'registration' || _homeDestLocked) return; // home/registration location must not be overwritten by GPS
      setState(() {
        clientLat = pos.latitude;
        clientLng = pos.longitude;
        _clientLocCtrl.text = 'Live GPS: ${pos.latitude.toStringAsFixed(5)}, ${pos.longitude.toStringAsFixed(5)}';
        // If patient = client, patient GPS = client GPS
        if (sameLocation) {
          patientLat = pos.latitude;
          patientLng = pos.longitude;
        }
      });
      _loadNurses();
    } catch (_) {}
  }

  // ===== PATIENT LOCATION - SAME vs SOMEONE ELSE =====
  void _onSameLocationChanged(bool v) {
    setState(() {
      sameLocation = v;
      if (v && clientLat != null) {
        patientLat = clientLat;
        patientLng = clientLng;
        _patientLocCtrl.text = _clientLocCtrl.text;
      } else if (!v) {
        // Booking for someone else - clear patient GPS, user go type location text
        // patientLat / patientLng go be set by _geocodePatientLocation() before payment
        patientLat = null;
        patientLng = null;
        if (_patientLocCtrl.text == _clientLocCtrl.text) _patientLocCtrl.text = '';
      }
    });
  }

  // ===== GEOCODING - Patient text -> lat/lng for map =====
  Future<void> _geocodePatientLocation() async {
    if (sameLocation) {
      // Patient = Client, use client GPS
      if (clientLat != null) {
        patientLat = clientLat;
        patientLng = clientLng;
      }
      return;
    }
    // Booking for someone else - convert typed text to lat/lng
    final text = _patientLocCtrl.text.trim();
    if (text.isEmpty) return;
    // If user type "5.6, -0.18" directly, use am
    final parts = text.split(',');
    if (parts.length == 2) {
      final la = double.tryParse(parts[0].trim());
      final lo = double.tryParse(parts[1].trim());
      if (la != null && lo != null) {
        patientLat = la;
        patientLng = lo;
        return;
      }
    }
    try {
      final locs = await locationFromAddress(text);
      if (locs.isNotEmpty) {
        patientLat = locs.first.latitude;
        patientLng = locs.first.longitude;
        if (mounted) setState(() {});
      }
    } catch (_) {
      // If geocoding fail, keep patientLat null - nurse go use text address
    }
  }

  // ===== NURSE LOCK - FIX 10/12 =====
  int _lockPeriodEndMs(Map o) {
    for (final k in ['expectedEndAt', 'endAt', 'endTimeMs', 'timerEndAt', 'expectedEnd', 'periodEndAt']) {
      final v = _asDouble(o[k]);
      if (v > 0) return v.toInt();
    }
    var start = _asDouble(o['workStartedAt'] ?? o['startWorkAt'] ?? o['startAt'] ?? o['acceptedAt'] ?? 0);
    if (start <= 0) start = _asDouble(o['createdAt'] ?? o['timestamp'] ?? o['dateMs'] ?? 0);
    if (start <= 0) return 0;
    final days = _asDouble(o['days'] ?? o['durationDays'] ?? o['duration'] ?? 1);
    if (days > 0) return (start + days * 24 * 60 * 60 * 1000).toInt();
    return 0;
  }
  bool _lockPeriodDone(Map o) {
    final end = _lockPeriodEndMs(o);
    return end > 0 && DateTime.now().millisecondsSinceEpoch >= end;
  }
  bool _lockIsHistoryBooking(Map o) {
    // Screenshot proof: nurse shows My Bookings (0), Active 0, yet both old cards are
    // CASH CONFIRMED with Client OK + Cash+Rated all green. Those are HISTORY, not live.
    // Normalise: status may be stored as 'client_confirmed_finished', 'Cash Confirmed',
    // 'cash + rated', 'work_done_by_nurse' etc. Anything finished / cash / cancelled /
    // rejected / rated is history - it must NEVER lock the nurse again.
    final s = (o['status'] ?? '').toString().toLowerCase().trim();
    if (s.contains('cash') || s.contains('completed') || s.contains('cancel') ||
        s.contains('reject') || s.contains('refund') || s.contains('rated') ||
        s.contains('client_confirmed') || s.contains('confirmed_finished') ||
        s.contains('finished') || s.contains('work_done') || s.contains('done')) return true;
    return false;
  }
  bool _lockLocksNurse(Map o) {
    // 1. Finished work = FREE. Work Done and Client OK mean the nurse has
    //    already finished - she is free to take the next booking. Only cash
    //    collection / rating is left, and that does not need her body.
    if (_lockIsHistoryBooking(o)) return false;
    // 2. Period already ended = FREE, even if an old test booking was left
    //    stuck on accepted / in_progress and never closed. A booking from
    //    yesterday for 1 day cannot lock her today.
    if (_lockPeriodDone(o)) return false;
    // 3. Only a booking whose work has NOT started/finished AND whose period
    //    has NOT ended locks her: accepted / on_the_way / arrived / in_progress.
    final s = (o['status'] ?? '').toString().toLowerCase().trim();
    if (!['accepted', 'on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) return false;
    return true;
  }
  // Fresh check right before Paystack: nurse doc flag + live bookings. Returns true if FREE.
  Future<bool> _checkNurseStillFree(String nurseId) async {
    if (nurseId.isEmpty) return false;
    try {
      final db = FirebaseDatabase.instance;
      // STALE-FLAG FIX: a completed job offer / booking does NOT clear nurses/<id>/isBusy
      // in the app, so the flag stays true forever. The flag ALONE is therefore ignored here.
      // Only a LIVE locking booking (accepted / on_the_way / arrived / in_progress /
      // work_done_by_nurse / client_confirmed_finished) blocks her. Completed / cash /
      // cancelled / rejected are history and do NOT block - checked via _lockLocksNurse below.
      final bSnap = await db.ref('bookings').get();
      if (bSnap.exists && bSnap.value is Map) {
        for (final e in (bSnap.value as Map).entries) {
          if (e.value is! Map) continue;
          final m = Map<String, dynamic>.from(e.value as Map);
          final bid = (m['bookingId'] ?? m['id'] ?? e.key ?? '').toString();
          if (bid.isNotEmpty && bid == (widget.extendFromBookingId ?? '')) continue;
          if ((m['nurseId'] ?? m['nurseUid'] ?? '').toString() != nurseId) continue;
          if (_lockLocksNurse(m)) return false;
        }
      }
      final byNurse = await db.ref('bookingsByNurse/$nurseId').get();
      if (byNurse.exists && byNurse.value is Map) {
        for (final e in (byNurse.value as Map).entries) {
          if (e.value is! Map) continue;
          final m = Map<String, dynamic>.from(e.value as Map);
          final bid = (m['bookingId'] ?? m['id'] ?? e.key ?? '').toString();
          if (bid.isNotEmpty && bid == (widget.extendFromBookingId ?? '')) continue;
          if (_lockLocksNurse(m)) return false;
        }
      }
    } catch (_) {}
    return true;
  }

  Future<void> _loadNurses() async {
    if (clientLat == null || clientLng == null) {
      // No GPS yet: do NOT return silently - preselected must still appear.
      await _loadPreselectedNurseDirect();
      return;
    }
    try {
      final snap = await FirebaseDatabase.instance.ref('onlineNurses').get();
      final nurseSnap = await FirebaseDatabase.instance.ref('nurses').get();
      final locSnap = await FirebaseDatabase.instance.ref('nurseLocations').get();
      // LOCK: build set of nurses locked by an unfinished booking period.
      final Set<String> busyNurseIds = {};
      try {
        final bSnap = await FirebaseDatabase.instance.ref('bookings').get();
        if (bSnap.exists && bSnap.value is Map) {
          for (final e in (bSnap.value as Map).entries) {
            if (e.value is! Map) continue;
            final m = Map<String, dynamic>.from(e.value as Map);
            final bid = (m['bookingId'] ?? m['id'] ?? e.key ?? '').toString();
            if (bid.isNotEmpty && bid == (widget.extendFromBookingId ?? '')) continue;
            final nid = (m['nurseId'] ?? m['nurseUid'] ?? '').toString();
            if (nid.isNotEmpty && _lockLocksNurse(m)) busyNurseIds.add(nid);
          }
        }
      } catch (_) {}
      if (_disposed || !mounted) return;
      final Set<String> onlineIds = {};
      if (snap.exists && snap.value != null) {
        if (snap.value is Map) {
          onlineIds.addAll((snap.value as Map).keys.map((k) => k.toString()));
        } else if (snap.value is List) {
          for (final x in (snap.value as List)) {
            if (x != null) onlineIds.add(x.toString());
          }
        }
      }
      final nursesMap = _asMap(nurseSnap.exists ? nurseSnap.value : null);
      final locMap = _asMap(locSnap.exists ? locSnap.value : null);
      List<Map> list = [];
      for (final entry in nursesMap.entries) {
        try {
          final uid = entry.key.toString();
          final isExtNurse = _isExtension && uid == widget.extendNurseId;
          final isPreNurse = (_preselectedNurseId ?? '').isNotEmpty && uid == _preselectedNurseId;
          if (!isExtNurse && !isPreNurse && !onlineIds.contains(uid)) continue;
          if (entry.value is! Map) continue;
          final n = Map<String, dynamic>.from(entry.value as Map);
          if (!isPreNurse && busyNurseIds.contains(uid)) continue; // preselected bypasses stale busy set
          final _flagBusy = n['isBusy'] == true || n['isBusy'] == 1 || (n['status'] ?? '').toString().toLowerCase() == 'busy' || (n['availability'] ?? '').toString().toLowerCase() == 'busy';
          if (_flagBusy && !isExtNurse && !isPreNurse) continue; // preselected bypasses stale isBusy flag
          final locRaw = locMap[uid];
          double nLat = 0, nLng = 0;
          if (locRaw is Map) {
            nLat = _asDouble(locRaw['lat'] ?? locRaw['latitude']);
            nLng = _asDouble(locRaw['lng'] ?? locRaw['longitude']);
          } else {
            nLat = _asDouble(n['lat'] ?? n['latitude']);
            nLng = _asDouble(n['lng'] ?? n['longitude']);
          }
          if (!isPreNurse && nLat == 0 && nLng == 0) continue; // preselected: dashboard already located her
          // Nurses are searched around PATIENT location if patient is someone else, else client
          final searchLat = patientLat ?? clientLat!;
          final searchLng = patientLng ?? clientLng!;
          final dist = _haversine(searchLat, searchLng, nLat, nLng);
          if (!isPreNurse && dist > searchRadius) continue; // FIX: never drop the dashboard pre-selected nurse on radius
          n['uid'] = uid;
          n['lat'] = nLat;
          n['lng'] = nLng;
          n['distance'] = dist;
          list.add(n);
        } catch (_) {}
      }
      list.sort((a, b) => _asDouble(a['distance']).compareTo(_asDouble(b['distance'])));
      setState(() {
        onlineNurses = list;
        _loadError = list.isEmpty ? 'No online nurse within ${searchRadius.toInt()}km of patient location yet. Try again.' : '';
        if ((_preselectedNurseId ?? '').isNotEmpty) {
          final pre = list.where((e) => e['uid']?.toString() == _preselectedNurseId).toList();
          if (pre.isNotEmpty) {
            selectedNurseId = _preselectedNurseId;
            selectedNurseName = (pre.first['name'] ?? _preselectedNurseName).toString();
            selectedNursePhone = (pre.first['phone'] ?? '').toString();
            _loadError = '';
          } else if (onlineNurses.isEmpty) {
            // Pre-selected nurse exists in dashboard but not in this snapshot (e.g. onlineNurses key mismatch):
            // keep her selected so Pay 20% still works; _loadNurses will fill her details on next refresh.
            selectedNurseId = _preselectedNurseId;
            if (_preselectedNurseName.isNotEmpty) selectedNurseName = _preselectedNurseName;
            _loadError = '';
          }
        }
        if (_isExtension) {
          final ext = list.where((e) => e['uid']?.toString() == widget.extendNurseId).toList();
          if (ext.isNotEmpty) {
            selectedNurseId = widget.extendNurseId;
            selectedNurseName = (ext.first['name'] ?? widget.extendNurseName ?? '').toString();
            selectedNursePhone = (ext.first['phone'] ?? '').toString();
          } else if (list.isEmpty) {
            _loadError = '';
          }
        } else if (list.isNotEmpty && selectedNurseId == null) {
          selectedNurseId = list.first['uid']?.toString();
          selectedNurseName = (list.first['name'] ?? '').toString();
          selectedNursePhone = (list.first['phone'] ?? '').toString();
        }
      });
    } catch (e) {
      if (mounted) setState(() => _loadError = 'Failed to load nurses: $e');
    }
  }

  Future<void> _openSystemPick() async {
    if (!_paid20) { _requirePayment(); return; }
    // Use patient location for map - if booking for someone else, map go point to patient
    final mapLat = patientLat ?? clientLat;
    final mapLng = patientLng ?? clientLng;
    if (mapLat == null || mapLng == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Still waiting for GPS. Try again.')));
      return;
    }
    final selected = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: const Color(0xFF2B0718),
          appBar: AppBar(title: const Text('Pick Nurse On Map', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)), backgroundColor: const Color(0xFF880E4F), iconTheme: const IconThemeData(color: Colors.white), titleTextStyle: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold)),
          body: SingleChildScrollView(child: LiveNurseMap(patientLat: mapLat, patientLng: mapLng, clientLat: clientLat, clientLng: clientLng, searchRadiusKm: 20, autoPickNearest: true)),
        ),
      ),
    );
    if (selected != null && mounted) {
      setState(() {
        selectedNurseId = (selected['id'] ?? selected['uid'])?.toString();
        selectedNurseName = (selected['name'] ?? selected['fullName'] ?? '').toString();
        selectedNursePhone = (selected['phone'] ?? '').toString();
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('You chose $selectedNurseName - Now pay 20% CEO fee to confirm')));
    }
  }

  void _pickAnotherOne() {
    if (onlineNurses.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No other nurse available')));
      return;
    }
    final idx = onlineNurses.indexWhere((x) => x['uid'] == selectedNurseId);
    final next = onlineNurses[(idx + 1) % onlineNurses.length];
    setState(() {
      selectedNurseId = next['uid']?.toString();
      selectedNurseName = (next['name'] ?? '').toString();
      selectedNursePhone = (next['phone'] ?? '').toString();
    });
  }

  void _requirePayment() {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pay 20% first to unlock nurse location, phone and Google Map navigation.')));
  }

  Future<void> _callNurse() async {
    if (!_paid20) { _requirePayment(); return; }
    if (selectedNursePhone.isEmpty) return;
    final uri = Uri.parse('tel:$selectedNursePhone');
    if (await canLaunchUrl(uri)) await launchUrl(uri);
  }

  Future<void> _openNurseOnMap(Map n) async {
    if (!_paid20) { _requirePayment(); return; }
    // Map go point to PATIENT location, not client, when booking for someone else
    final lat = patientLat ?? _asDouble(n['lat']);
    final lng = patientLng ?? _asDouble(n['lng']);
    if (lat == 0 && lng == 0) return;
    final uri = Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng');
    if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<Map<String, dynamic>> _fetchFullNurse(String uid) async {
    final Map<String, dynamic> merged = {};
    try {
      final snap = await FirebaseDatabase.instance.ref('nurses/$uid').get();
      if (snap.exists && snap.value is Map) merged.addAll(_asMap(snap.value));
      // Registration upload may still live in the registration / CEO nodes - check those too (nurse-only).
      for (final base in ['nurse_registrations/$uid', 'ceoRegistrationCenter/nurses/$uid', 'pending_nurses/$uid']) {
        try {
          final s2 = await FirebaseDatabase.instance.ref(base).get();
          if (s2.exists && s2.value is Map) {
            final m2 = _asMap(s2.value);
            for (final k in m2.keys) { if ((merged[k] == null || merged[k].toString().isEmpty) && m2[k] != null) merged[k] = m2[k]; }
          }
        } catch (_) {}
      }
    } catch (_) {}
    try {
      final doc = await FirebaseFirestore.instance.collection('nurses').doc(uid).get();
      if (doc.exists && doc.data() != null) merged.addAll(doc.data()!);
    } catch (_) {}
    try {
      final doc = await FirebaseFirestore.instance.collection('approved_nurses').doc(uid).get();
      if (doc.exists && doc.data() != null) merged.addAll(doc.data()!);
    } catch (_) {}
    try {
      final doc = await FirebaseFirestore.instance.collection('pending_nurses').doc(uid).get();
      if (doc.exists && doc.data() != null) merged.addAll(doc.data()!);
    } catch (_) {}
    return merged;
  }

  Future<void> _showNursePhotoVideoAuto(Map n) async {
    final uid = (n['uid'] ?? '').toString();
    Map<String, dynamic> full = Map<String, dynamic>.from(n);
    if (uid.isNotEmpty) {
      final fetched = await _fetchFullNurse(uid);
      if (fetched.isNotEmpty) {
        full = {...fetched, ...full};
        for (final k in fetched.keys) {
          if ((full[k] == null || full[k].toString().isEmpty) && fetched[k] != null) full[k] = fetched[k];
        }
      }
    }
    final photo = _mediaFromMap(full, false);
    final video = _mediaFromMap(full, true);
    if (!mounted) return;
    showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: const Color(0xFF4A0E2E),
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
        builder: (_) => _AutoNurseProfileSheet(
              nurse: full,
              photo: photo,
              video: video,
              name: (full['name'] ?? full['fullName'] ?? 'Nurse').toString(),
              spec: (full['specialty'] ?? 'Home Nursing').toString(),
              distance: _asDouble(full['distance']),
              onSelect: () {
                Navigator.pop(context);
                setState(() {
                  selectedNurseId = full['uid']?.toString();
                  selectedNurseName = (full['name'] ?? '').toString();
                  selectedNursePhone = (full['phone'] ?? '').toString();
                });
              },
            ));
  }

  // ===== CALC - 20/80 - NO CONVERSION =====
  Map<String, double> calcTotal() {
    final rate = ceoRates[currency] ?? 0;
    if (rate <= 0) {
      return {'rate': 0, 'totalHours': 0, 'hrsPerDay': 0, 'careCost': 0, 'total': 0, 'payNow': 0, 'payLater': 0, 'ceoFee': 0, 'nurseCash': 0};
    }
    final hrsPerDay = _parseTime(endTime) - _parseTime(startTime);
    final hrs = hrsPerDay <= 0 ? 9 : hrsPerDay;
    final mult = careMode == 'Weekly' ? 7 : careMode == 'Monthly' ? 30 : 1;
    final totalHours = hrs * mult * quantity;
    final careCost = rate * totalHours;
    final total = careCost + transport;
    final payNow = total * 0.20;
    final payLater = total * 0.80;
    return {'rate': rate, 'totalHours': totalHours.toDouble(), 'hrsPerDay': hrs.toDouble(), 'careCost': careCost, 'total': total, 'payNow': payNow, 'payLater': payLater, 'ceoFee': payNow, 'nurseCash': payLater};
  }

  TimeOfDay _timeOf(String t) {
    final parts = t.split(':');
    return TimeOfDay(hour: int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 0, minute: parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0);
  }

  String _formatTime(String t) {
    final tod = _timeOf(t);
    if (_use24Hour) return '${tod.hour.toString().padLeft(2, '0')}:${tod.minute.toString().padLeft(2, '0')}';
    final h = tod.hourOfPeriod == 0 ? 12 : tod.hourOfPeriod;
    return '$h:${tod.minute.toString().padLeft(2, '0')} ${tod.period == DayPeriod.am ? 'AM' : 'PM'}';
  }

  String _durationText() {
    var mins = ((_parseTime(endTime) - _parseTime(startTime)) * 60).round();
    if (mins <= 0) mins += 24 * 60;
    return '${mins ~/ 60}h ${mins % 60}m per day';
  }

  Future<void> _saveCalcPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('calc_start_time', startTime);
    await prefs.setString('calc_end_time', endTime);
    await prefs.setString('calc_care_mode', careMode);
    await prefs.setInt('calc_quantity', quantity);
    await prefs.setDouble('calc_transport', transport);
    await prefs.setString('calc_currency', currency);
  }
  Future<void> _pickClockTime(bool isStart) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _timeOf(isStart ? startTime : endTime),
      builder: (ctx, child) => MediaQuery(data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: _use24Hour), child: child!),
    );
    if (picked == null) return;
    final v = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    setState(() { if (isStart) startTime = v; else endTime = v; }); _saveCalcPrefs();
  }

  Future<void> _setTimeFormat(bool use24) async {
    setState(() => _use24Hour = use24);
    try { (await SharedPreferences.getInstance()).setBool('timeFormat24', use24); } catch (_) {}
  }

  double _parseTime(String t) {
    final parts = t.split(':');
    if (parts.length != 2) return 0;
    return (double.tryParse(parts[0]) ?? 0) + (double.tryParse(parts[1]) ?? 0) / 60;
  }

  // ===== TIMER - starts ONLY after 20% paid =====
  void _startWorkTimer() {
    final now = DateTime.now();
    final sParts = startTime.split(':');
    final eParts = endTime.split(':');
    _workStartAt = DateTime(now.year, now.month, now.day, int.tryParse(sParts[0]) ?? 8, int.tryParse(sParts[1]) ?? 0);
    _workEndAt = DateTime(now.year, now.month, now.day, int.tryParse(eParts[0]) ?? 17, int.tryParse(eParts[1]) ?? 0);
    if (_workEndAt!.isBefore(_workStartAt!)) _workEndAt = _workEndAt!.add(const Duration(days: 1));
    _workTimer?.cancel();
    _workTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_workEndAt == null) return;
      final left = _workEndAt!.difference(DateTime.now());
      if (mounted) setState(() => _workLeft = left.isNegative ? Duration.zero : left);
      if (left.isNegative) _workTimer?.cancel();
    });
    final left0 = _workEndAt!.difference(DateTime.now());
    _workLeft = left0.isNegative ? Duration.zero : left0;
  }

  // ===== REAL PAYSTACK INLINE - WEBVIEW - NO flutter_paystack package =====
  Future<void> _payWithPaystack() async {
    // FIRST: resolve patient location - if booking for someone else, geocode typed text
    await _geocodePatientLocation();
    if (selectedNurseId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Select a nurse first')));
      return;
    }
    // LOCK 10/12: re-check right before Paystack - another client may have
    // booked her seconds ago. If busy, stop BEFORE money is taken.
    if (!await _checkNurseStillFree(selectedNurseId!)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('This nurse is busy on another booking until her period completes - pick another nurse')));
      await _loadNurses();
      return;
    }
    if (_clientNameCtrl.text.isEmpty || _clientPhoneCtrl.text.isEmpty || _patientNameCtrl.text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Fill client + patient details first')));
      return;
    }
    if (!sameLocation && _patientLocCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Booking for someone else - enter patient location')));
      return;
    }
    final calc = calcTotal();
    if ((calc['rate'] as double) <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('CEO has not set rate for $currency yet. Please choose another currency or wait for CEO to set $currency rate.')));
      return;
    }
    final email = _clientEmailCtrl.text.trim();
    if (email.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enter client email for Paystack receipt')));
      return;
    }
    final payNow = calc['payNow'] as double;
    final reference = 'PSK_${DateTime.now().millisecondsSinceEpoch}';
    setState(() => isPaying = true);
    try {
      final result = await Navigator.push<String?>(
        context,
        MaterialPageRoute(builder: (_) => _PaystackWebViewScreen(
          publicKey: paystackPublicKey,
          email: email,
          amountMinor: (payNow * 100).round(),
          currency: currency,
          reference: reference,
          nurseName: selectedNurseName,
        )),
      );
      if (result != null && result.isNotEmpty) {
        await _saveBooking(result, calc);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Paystack payment cancelled / failed - No booking ID created')));
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Payment failed: $e - No booking ID created')));
    } finally {
      if (mounted) setState(() => isPaying = false);
    }
  }

  // ===== ARKESEL FIX - re-fetch nurse phone, never trust stale selectedNursePhone =====
  Future<String> _fetchNursePhoneForSms(String nurseId) async {
    if (nurseId.isEmpty) return '';
    // 1. The variable we already have (works when nurse was picked from the list)
    var phone = selectedNursePhone.trim();
    if (phone.isNotEmpty) return phone;
    // 2. Re-fetch - nurses/<id> is where registration saved it
    for (final path in ['nurses/$nurseId', 'nurse_registrations/$nurseId', 'users/$nurseId', 'nurseProfiles/$nurseId']) {
      try {
        final snap = await FirebaseDatabase.instance.ref(path).get();
        if (snap.exists && snap.value is Map) {
          final m = Map<String, dynamic>.from(snap.value as Map);
          for (final k in ['phone', 'phoneNumber', 'mobile', 'mobileNumber', 'nursePhone', 'contactPhone']) {
            final v = (m[k] ?? '').toString().trim();
            if (v.isNotEmpty) { phone = v; break; }
          }
        }
      } catch (_) {}
      if (phone.isNotEmpty) break;
    }
    // 3. Firestore copy, same keys
    if (phone.isEmpty) {
      try {
        final doc = await FirebaseFirestore.instance.collection('nurses').doc(nurseId).get();
        final m = doc.data() ?? {};
        for (final k in ['phone', 'phoneNumber', 'mobile', 'nursePhone']) {
          final v = (m[k] ?? '').toString().trim();
          if (v.isNotEmpty) { phone = v; break; }
        }
      } catch (_) {}
    }
    return phone;
  }

  // ===== SAVE BOOKING - ONLY after 20% Paystack success =====
  Future<void> _saveBooking(String paystackRef, Map calc) async {
    // ARKESEL FIX - resolve the NURSE number BEFORE the booking is born.
    // If we save with an empty / wrong nursePhone, the server falls back to
    // clientPhone and the client gets the nurse SMS (your screenshot).
    final clientPhoneNow = _clientPhoneCtrl.text.trim();
    final nursePhoneNow = await _fetchNursePhoneForSms(selectedNurseId ?? '');
    if (nursePhoneNow.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Nurse phone not found - booking NOT saved. Ask CEO to check nurse registration, then try again.')));
      return; // DO NOT save, DO NOT let server fall back to clientPhone
    }
    if (nursePhoneNow == clientPhoneNow) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Nurse phone equals client phone - booking NOT saved. This nurse number is wrong, ask CEO to fix it.')));
      return; // Same number = the SMS would go to the client again. Stop.
    }
    selectedNursePhone = nursePhoneNow; // keep Call Nurse + UI in sync with the real number
    final bookingId = 'BK_${DateTime.now().millisecondsSinceEpoch}';
    final booking = {
      'bookingId': bookingId,
      'id': bookingId,
      'clientName': _clientNameCtrl.text.trim(),
      'clientFullName': _clientNameCtrl.text.trim(),
      'clientId': FirebaseAuth.instance.currentUser?.uid ?? '',
      'clientUid': FirebaseAuth.instance.currentUser?.uid ?? '',
      'userId': FirebaseAuth.instance.currentUser?.uid ?? '',
      'clientAuthEmail': FirebaseAuth.instance.currentUser?.email ?? '',
      'clientAuthPhone': FirebaseAuth.instance.currentUser?.phoneNumber ?? '',
      'clientPhone': _clientPhoneCtrl.text.trim(),
      'clientEmail': _clientEmailCtrl.text.trim(),
      'clientLat': clientLat,
      'clientLng': clientLng,
      'clientLocationText': _clientLocCtrl.text.trim(),
      'patientName': _patientNameCtrl.text.trim(),
      'patientPhone': _patientPhoneCtrl.text.trim(),
      'patientLocation': _patientLocCtrl.text.trim(),
      'patientLocationText': _patientLocCtrl.text.trim(),
      'patientLat': patientLat,
      'patientLng': patientLng,
      'patientLatLng': {'lat': patientLat, 'lng': patientLng},
      'patientRelationship': patientRelationship,
      'sameLocation': sameLocation,
      'nurseId': selectedNurseId,
      'nurseName': selectedNurseName,
      'nursePhone': nursePhoneNow,
      // ARKESEL FIX - explicit recipient. Server MUST read ONLY these 2 fields
      // for the pending SMS and MUST NEVER use clientPhone for it.
      'smsTo': 'nurse',
      'smsToNursePhone': nursePhoneNow,
      'smsRecipientUid': selectedNurseId,
      // ARKESEL VOICE - ONLY 2 calls. Flags stop double-calling on re-save.
      // SMS OFF: rest must not push SMS. Server reads this flag and blocks SMS.
      'smsDisabled': true, 'noSms': true, 'smsPendingSent': true, // true = "already handled, do not SMS"
      'voicePendingSent': false,   // CALL 1: new offer -> nurse
      'voiceArrivedSent': false,   // CALL 2: nurse arrived -> client
      'smsPendingTo': nursePhoneNow,
      'nurseWasOnline': true,
      'nurseOnlineAt': DateTime.now().millisecondsSinceEpoch,
      'amount': calc['total'],
      'totalAmount': calc['total'],
      'total': calc['total'],
      'totalGHS': calc['total'],
      'ceoFee': calc['ceoFee'],
      'ceoFeeGHS': calc['ceoFee'],
      'nurseCash': calc['nurseCash'],
      'nurseCashAmount': calc['nurseCash'],
      'amountYouWillCollectCash': calc['nurseCash'],
      'amountPaidNow': calc['payNow'],
      'amountBalance': calc['payLater'],
      'payNow': calc['payNow'],
      'payLater': calc['payLater'],
      'currency': currency,
      'paymentCurrency': currency,
      'paystackCurrency': currency,
      'paymentMethod': 'paystack_20_inline',
      'homePaymentChoice': homePaymentChoice,
      'paymentType': '20_percent_ceo_fee',
      'paystackRef': paystackRef,
      'status': 'pending',
      'time': DateTime.now().millisecondsSinceEpoch,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'totalHours': calc['totalHours'],
      'hrsPerDay': calc['hrsPerDay'],
      'startTime': startTime,
      'endTime': endTime,
      'startTimeDisplay': _formatTime(startTime),
      'endTimeDisplay': _formatTime(endTime),
      'timeFormat': _use24Hour ? '24' : '12',
      'use24Hour': _use24Hour,
      'careMode': careMode,
      'quantity': quantity,
      'transport': transport,
      'hourlyRateUsed': calc['rate'],
      'ceoRatesUsed': ceoRates.map((k, v) => MapEntry(k, v)),
      'service': careMode,
      'amountSplit': {'nurse': calc['nurseCash'], 'ceo': calc['ceoFee']},
      'refundCeoFee': false,
      'refundStatus': 'none',
      'refundPaid': false,
      'paid': true,
      'isPaid': true,
      'paymentStatus': 'paid',
      'cash80Paid': false,
      'cash80ConfirmedBy': '',
      'cash80ConfirmedAt': 0,
      'workFinishedAt': 0,
      'rated': false,
      // FIX 1 - timer stages, all false at birth. Timer does NOT start here.
      'workStarted': false, 'workStartedAt': 0, 'expectedEndAt': 0,
      'workDone': false, 'workDoneAt': 0,
      'clientOk': false, 'clientOkAt': 0, 'clientConfirmed': false,
      // FIX 3 - pending sound trigger: server (index.js) routes by lastChangedBy.
      // lastChangedBy=client => push to NURSE ONLY. needsNurseSound lets the
      // nurse app play its own sound/banner from nurseInbox even if FCM is late.
      'lastChangedBy': 'client', 'pendingAt': DateTime.now().millisecondsSinceEpoch,
      'needsNurseSound': true, 'nurseSoundPlayed': false,
      // FIX 2 - cancel flags, false at birth so CEO/nurse lists stay clean.
      'cancelledByClient': false, 'needsCeoReview': false, 'needsNurseConfirm': false,
      'nurseConfirmedCancel': false, 'ceoSeenCancel': false,
      'isExtension': _isExtension,
      'isExtendedBooking': _isExtension,
      'extendedFromBookingId': widget.extendFromBookingId ?? '',
      'previousBookingId': widget.extendFromBookingId ?? '',
      'extendedFrom': widget.extendFromBookingId ?? '',
    };
    final db = FirebaseDatabase.instance;
    final emailKey = _clientEmailCtrl.text.trim().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    await db.ref('bookings/$bookingId').set(booking);
    await db.ref('bookingsByClient/$emailKey/$bookingId').set(booking);
    await db.ref('bookingsByNurse/$selectedNurseId/$bookingId').set(booking);
    await db.ref('nurseBookings/$selectedNurseId/$bookingId').set(booking);
    await db.ref('clientBookings/$emailKey/$bookingId').set(booking);
    try { await FirebaseFirestore.instance.collection('bookings').doc(bookingId).set(booking); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('bookingsByClient').doc(emailKey).collection('bookings').doc(bookingId).set(booking); } catch (_) {}
    // FIX 3 - nurseInbox row: nurse dashboard listens to nurseInbox/<nurseId>
    // and plays sound + shows the pending banner even if FCM is delayed.
    // Server index.js MUST send: notification{title,body} + android{channelId:
    // 'love_care_alerts_v2', sound:'default', priority:'high'} - data-only = silent.
    try { await db.ref('nurseInbox/$selectedNurseId/$bookingId').set({'bookingId': bookingId, 'type': 'pending', 'title': 'New Booking - 20% Paid', 'body': '${_clientNameCtrl.text.trim()} paid 20% - open Love Care to Accept.', 'nursePhone': nursePhoneNow, 'smsTo': 'nurse', 'clientName': _clientNameCtrl.text.trim(), 'clientPhone': _clientPhoneCtrl.text.trim(), 'createdAt': DateTime.now().millisecondsSinceEpoch, 'needsSound': true, 'seen': false}); } catch (_) {}
    try { await db.ref('pendingAlerts/$bookingId').set({'bookingId': bookingId, 'toUid': selectedNurseId, 'to': 'nurse', 'status': 'pending', 'title': 'New Booking - 20% Paid', 'createdAt': DateTime.now().millisecondsSinceEpoch}); } catch (_) {}
    if (!mounted) return;
    // FIX 1 - DO NOT start timer on payment. Timer starts ONLY at Start Work green.
    setState(() { _paid20 = true; _paidBookingId = bookingId; _cash80Confirmed = false; _workStarted = false; _workDone = false; _clientOk = false; _rated = false; _cancelled = false; _workLeft = Duration(hours: (calc['totalHours'] as num?)?.toInt() ?? 0); });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('20% paid - Pending Booking ID $_paidBookingId - Nurse will hear the pending sound. Timer starts ONLY when nurse taps Start Work.')));
  }

  // ===== FIX 1 - STAGE METHODS: each one re-reads the booking from DB first,
  // so a stale screen / double-tap cannot skip the timer or a previous step. =====
  Future<Map<String, dynamic>?> _freshBooking() async {
    if (_paidBookingId.isEmpty) return null;
    try { final snap = await FirebaseDatabase.instance.ref('bookings/$_paidBookingId').get(); if (snap.exists && snap.value is Map) return Map<String, dynamic>.from(snap.value as Map); } catch (_) {}
    return null;
  }
  Future<void> _updateBookingEverywhere(Map<String, Object?> updates) async {
    final emailKey = _clientEmailCtrl.text.trim().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    for (final p in ['bookings/$_paidBookingId', 'bookingsByClient/$emailKey/$_paidBookingId', 'bookingsByNurse/$selectedNurseId/$_paidBookingId', 'nurseBookings/$selectedNurseId/$_paidBookingId', 'clientBookings/$emailKey/$_paidBookingId']) {
      try { await FirebaseDatabase.instance.ref(p).update(updates); } catch (_) {}
    }
    try { await FirebaseFirestore.instance.collection('bookings').doc(_paidBookingId).update(updates); } catch (_) {}
  }
  void _deny(String msg) { ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg))); }

  // START WORK (green) - ONLY this starts the timer. Not payment, not accept.
  Future<void> _markStartWork() async {
    if (_paidBookingId.isEmpty || _workStarted || _cancelled) return;
    final now = DateTime.now();
    final sParts = startTime.split(':'); final eParts = endTime.split(':');
    final end = DateTime(now.year, now.month, now.day, int.tryParse(eParts[0]) ?? 17, int.tryParse(eParts[1]) ?? 0);
    final dur = end.difference(DateTime(now.year, now.month, now.day, int.tryParse(sParts[0]) ?? 8, int.tryParse(sParts[1]) ?? 0));
    final endMs = now.millisecondsSinceEpoch + (dur.isNegative ? 0 : dur.inMilliseconds);
    await _updateBookingEverywhere({'workStarted': true, 'workStartedAt': now.millisecondsSinceEpoch, 'expectedEndAt': endMs, 'status': 'in_progress', 'lastChangedBy': 'nurse', 'updatedAt': now.millisecondsSinceEpoch});
    if (!mounted) return;
    setState(() { _workStarted = true; _workStartAt = now; _workEndAt = DateTime.fromMillisecondsSinceEpoch(endMs); });
    _startWorkTimer(); // now counts from THIS moment
    _deny('Start Work GREEN - timer started. Work Done unlocks when timer finishes.');
  }

  // WORK DONE - needs: started + timer finished + not cancelled.
  Future<void> _markWorkDone() async {
    if (!_canWorkDone) { _deny('LOCKED: ${_timerText}'); return; }
    final fresh = await _freshBooking();
    if (fresh != null && (fresh['workStarted'] != true)) { _deny('LOCKED: Start Work has not been tapped yet.'); return; }
    if (fresh != null && (fresh['expectedEndAt'] is num) && DateTime.now().millisecondsSinceEpoch < (fresh['expectedEndAt'] as num).toInt()) { _deny('LOCKED: Timer period not finished yet.'); return; }
    await _updateBookingEverywhere({'workDone': true, 'workDoneAt': DateTime.now().millisecondsSinceEpoch, 'workFinishedAt': DateTime.now().millisecondsSinceEpoch, 'status': 'work_done_by_nurse', 'lastChangedBy': 'nurse', 'updatedAt': DateTime.now().millisecondsSinceEpoch});
    if (mounted) setState(() => _workDone = true);
    _deny('Work Done recorded. Client can now tap Client OK.');
  }

  // CLIENT OK - needs: Work Done + timer finished. Nobody can skip Work Done.
  Future<void> _markClientOk() async {
    if (!_canClientOk) { _deny('LOCKED: Work Done must come first AND timer must finish. ${_timerText}'); return; }
    await _updateBookingEverywhere({'clientOk': true, 'clientOkAt': DateTime.now().millisecondsSinceEpoch, 'clientConfirmed': true, 'status': 'client_confirmed_finished', 'lastChangedBy': 'client', 'updatedAt': DateTime.now().millisecondsSinceEpoch});
    if (mounted) setState(() => _clientOk = true);
    _deny('Client OK recorded. Nurse can now confirm Cash Paid.');
  }

  // ===== NURSE CONFIRM 80% CASH - ONLY after timer finish =====
  Future<void> _nurseConfirmCash80() async {
    if (_paidBookingId.isEmpty) return;
    // FIX 1 - full gate: timer finished AND Work Done AND Client OK. Any one missing = denied.
    if (!_canCashPaid) { _deny('LOCKED: Cash Paid needs Client OK first AND timer finished. ${_timerText}'); return; }
    if (!_workFinished) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Work timer has not finished yet. Nurse cannot confirm 80% cash yet.')));
      return;
    }
    final calc = calcTotal();
    final db = FirebaseDatabase.instance;
    final updates = {
      'status': 'completed',
      'paymentStatus': 'completed',
      'cash80Paid': true,
      'cash80Amount': calc['payLater'],
      'cash80Currency': currency,
      'cash80ConfirmedBy': 'nurse',
      'cash80ConfirmedAt': DateTime.now().millisecondsSinceEpoch,
      'workFinishedAt': DateTime.now().millisecondsSinceEpoch,
      'cashPaid': true, 'cashPaidAt': DateTime.now().millisecondsSinceEpoch,
      'refundCeoFee': false,
      'refundStatus': 'none',
    };
    final emailKey = _clientEmailCtrl.text.trim().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    final paths = [
      'bookings/$_paidBookingId',
      'bookingsByClient/$emailKey/$_paidBookingId',
      'bookingsByNurse/$selectedNurseId/$_paidBookingId',
      'nurseBookings/$selectedNurseId/$_paidBookingId',
      'clientBookings/$emailKey/$_paidBookingId',
    ];
    for (final p in paths) {
      try { await db.ref(p).update(updates); } catch (_) {}
    }
    try { await FirebaseFirestore.instance.collection('bookings').doc(_paidBookingId).update(updates); } catch (_) {}
    if (!mounted) return;
    setState(() => _cash80Confirmed = true);
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('80% cash confirmed by nurse - Booking completed - Now rate nurse')));
    Navigator.pushNamed(context, '/rating', arguments: {
      'bookingId': _paidBookingId,
      'nurseId': selectedNurseId,
      'nurseName': selectedNurseName,
      'currency': currency,
    });
  }

  // RATING - needs: Cash Paid + timer finished. Opens /rating only then.
  void _openRating() {
    if (!_canRate) { _deny('LOCKED: Rating opens only after Cash Paid AND timer finished. ${_timerText}'); return; }
    Navigator.pushNamed(context, '/rating', arguments: {'bookingId': _paidBookingId, 'nurseId': selectedNurseId, 'nurseName': selectedNurseName, 'currency': currency});
  }

  // ===== FIX 2 - CLIENT CANCEL OFFER: never deletes, writes flags CEO + nurse see. =====
  Future<void> _clientCancelOffer() async {
    if (_paidBookingId.isEmpty || _cancelled || _cancelling) return;
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(title: const Text('Cancel this offer?'), content: const Text('CEO and nurse will both see this cancellation and nurse must confirm it.'), actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep Booking')), ElevatedButton(onPressed: () => Navigator.pop(c, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Cancel Offer'))]));
    if (ok != true) return;
    setState(() => _cancelling = true);
    final now = DateTime.now().millisecondsSinceEpoch;
    final updates = <String, Object?>{'status': 'cancelled_by_client', 'cancelledByClient': true, 'cancelledBy': 'client', 'cancelledAt': now, 'needsCeoReview': true, 'needsNurseConfirm': true, 'nurseConfirmedCancel': false, 'ceoSeenCancel': false, 'lastChangedBy': 'client', 'updatedAt': now};
    await _updateBookingEverywhere(updates);
    final emailKey = _clientEmailCtrl.text.trim().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    try { await FirebaseDatabase.instance.ref('ceoCancellations/$_paidBookingId').set({...updates, 'bookingId': _paidBookingId, 'clientUid': FirebaseAuth.instance.currentUser?.uid ?? '', 'clientName': _clientNameCtrl.text.trim(), 'nurseUid': selectedNurseId, 'nurseName': selectedNurseName}); } catch (_) {}
    try { await FirebaseDatabase.instance.ref('nurseInbox/$selectedNurseId/$_paidBookingId').set({'bookingId': _paidBookingId, 'type': 'cancelled_by_client', 'title': 'Client Cancelled Offer', 'body': 'Client cancelled booking $_paidBookingId. Tap to confirm.', 'clientName': _clientNameCtrl.text.trim(), 'createdAt': now, 'needsSound': true, 'seen': false}); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('bookings').doc(_paidBookingId).set(updates, SetOptions(merge: true)); } catch (_) {}
    if (mounted) setState(() { _cancelled = true; _cancelling = false; });
    _deny('Offer cancelled - CEO and nurse will now see it to confirm.');
  }

  @override
  Widget build(BuildContext context) {
    final calc = calcTotal();
    final bool rateMissing = (calc['rate'] as double) <= 0;
    return Scaffold(
      backgroundColor: const Color(0xFF2B0718),
      appBar: widget.embedded ? null : AppBar(title: const Text('Book a Nurse', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)), backgroundColor: const Color(0xFF880E4F), iconTheme: const IconThemeData(color: Colors.white), titleTextStyle: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // 1. CLIENT ON TOP - the logged-in client's own photo + name.
          // Not the nurse, not the patient - the person booking. Photo loads from
          // prefs / Auth / clients/<uid>; if no photo, initials are shown.
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFFC2185B).withOpacity(0.4))),
            child: Row(children: [
              CircleAvatar(
                radius: 26,
                backgroundColor: const Color(0xFFC2185B),
                backgroundImage: _clientPhotoUrl.isNotEmpty ? NetworkImage(_clientPhotoUrl) : null,
                child: _clientPhotoUrl.isEmpty ? Text((_clientNameCtrl.text.trim().isNotEmpty ? _clientNameCtrl.text.trim()[0] : 'C').toUpperCase(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 20)) : null,
              ),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Booking as', style: TextStyle(color: Colors.white70, fontSize: 11)),
                Text(_clientNameCtrl.text.trim().isEmpty ? 'Client' : _clientNameCtrl.text.trim(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
                if (_clientEmailCtrl.text.trim().isNotEmpty) Text(_clientEmailCtrl.text.trim(), style: const TextStyle(color: Colors.white70, fontSize: 11)),
              ])),
            ]),
          ),
          const SizedBox(height: 12),
          if (_isExtension) Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.amber, borderRadius: BorderRadius.circular(12)), child: Row(children: [const Icon(Icons.repeat, color: Colors.black), const SizedBox(width: 8), Expanded(child: Text('Extending ${widget.extendFromBookingId ?? ''} - Same nurse $selectedNurseName - Pick a new period and pay another 20% for a new booking', style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 12)))])),
          if (_isExtension) const SizedBox(height: 12),
          Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: rateMissing ? Colors.red.withOpacity(0.2) : const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                Icon(rateMissing ? Icons.warning : Icons.info, color: Colors.amber),
                const SizedBox(width: 8),
                Expanded(child: Text(rateMissing ? 'CEO has NOT set rate for $currency yet - Cannot book in $currency. Select another currency or wait for CEO.' : 'CEO Live Rate: $currency ${calc['rate']} /hr - Pay ONLY 20% now - LIVE - Only online nurses show', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.white))),
              ])),
          const SizedBox(height: 12),
          // GPS status
          Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                Icon(clientLat != null ? Icons.location_on : Icons.location_off, color: clientLat != null ? Colors.greenAccent : Colors.amber),
                const SizedBox(width: 8),
                Expanded(child: Text(clientLat != null ? 'Client Live GPS: ${clientLat!.toStringAsFixed(5)}, ${clientLng!.toStringAsFixed(5)}' : 'Waiting for Client Live GPS... Turn ON location', style: const TextStyle(color: Colors.white, fontSize: 12))),
                if (clientLat == null) TextButton(onPressed: _getGPS, child: const Text('Retry GPS', style: TextStyle(color: Colors.amber))),
              ])),
          const SizedBox(height: 8),
          Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                Icon(patientLat != null ? Icons.person_pin_circle : Icons.person_pin_circle_outlined, color: patientLat != null ? Colors.greenAccent : Colors.amber),
                const SizedBox(width: 8),
                Expanded(child: Text(sameLocation ? 'Patient = Client (Same Location)' : patientLat != null ? 'Patient Location: ${patientLat!.toStringAsFixed(5)}, ${patientLng!.toStringAsFixed(5)} - ${_patientLocCtrl.text}' : 'Patient Location: Type address below - Map go use patient location', style: const TextStyle(color: Colors.white, fontSize: 12))),
              ])),
          const SizedBox(height: 12),
          _sectionTitle('ONLINE Nurses within ${searchRadius.toInt()}km of PATIENT - Only online show - ${onlineNurses.length} nurses'),
          if (onlineNurses.isNotEmpty && _autoPickedNurse != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: const Color(0xFF22C55E).withOpacity(0.12), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFF22C55E).withOpacity(0.5))),
              child: Column(children: [
                const Text('System picked the nearest nurse for you', textAlign: TextAlign.center, style: TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13)),
                const SizedBox(height: 8),
                Row(children: [
                  CircleAvatar(radius: 30, backgroundImage: ((_autoPickedNurse!['photoURL'] ?? _autoPickedNurse!['photo'] ?? '').toString().isNotEmpty) ? NetworkImage((_autoPickedNurse!['photoURL'] ?? _autoPickedNurse!['photo']).toString()) : null, child: ((_autoPickedNurse!['photoURL'] ?? _autoPickedNurse!['photo'] ?? '').toString().isEmpty) ? const Text('') : null),
                  const SizedBox(width: 10),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(selectedNurseName, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), _ratingBadge(_autoPickedNurse!), Text('${_asDouble(_autoPickedNurse!['distance']).toStringAsFixed(1)} km away from PATIENT', style: const TextStyle(color: Colors.white70, fontSize: 12))])),
                ]),
                const SizedBox(height: 10),
                // WATCH VIDEO - preselected nurse's registration video. Opens the same
                // photo+video sheet (plays in-app, Play/Pause button, fallback Open Outside App).
                // Video is fetched fresh from nurses/<uid> + registration nodes, so it works
                // even if the dashboard pool entry did not carry the video URL.
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () { if (_autoPickedNurse != null) _showNursePhotoVideoAuto(_autoPickedNurse!); },
                    icon: const Icon(Icons.play_circle_fill, color: Colors.white),
                    label: Text('Watch ${selectedNurseName.split(' ').first} Video', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFC2185B), padding: const EdgeInsets.symmetric(vertical: 13)),
                  ),
                ),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(child: ElevatedButton(onPressed: () { ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Continue With $selectedNurseName - Scroll down to pay 20% and confirm'))); }, style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF22C55E)), child: Text('Continue With Nurse ${_firstName(selectedNurseName)}', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))),
                  const SizedBox(width: 8),
                  Expanded(child: OutlinedButton(onPressed: _pickAnotherOne, style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white38)), child: const Text('Look at Another Nurse'))),
                ]),
                const SizedBox(height: 10),
              ]),
            ),
          if (_loadError.isNotEmpty) Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.red.withOpacity(0.1), borderRadius: BorderRadius.circular(12)), child: Text(_loadError, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white))),
          const SizedBox(height: 12),
          ...onlineNurses.map((n) => _nurseCard(n)),
          const SizedBox(height: 16),
          Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: const Color(0xFFC2185B).withOpacity(0.12), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFFC2185B).withOpacity(0.4))),
              child: Column(children: [
                SizedBox(width: double.infinity, child: ElevatedButton(onPressed: _openSystemPick, style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFC2185B), padding: const EdgeInsets.symmetric(vertical: 16), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))), child: Text(_paid20 ? 'System picks the nearest nurse' : 'System picks the nearest nurse - Pay 20% to open map', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 14)))),
                if (selectedNurseId != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Selected: $selectedNurseName', textAlign: TextAlign.center, style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13))),
              ])),
          const SizedBox(height: 16),
          Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFFC2185B))),
              child: Column(children: [
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Care Cost', style: TextStyle(color: Colors.white)), Text(rateMissing ? '$currency 0.00' : '$currency ${(calc['careCost'] as double).toStringAsFixed(2)}', style: const TextStyle(color: Colors.white))]),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Transport', style: TextStyle(color: Colors.white)), Text('$currency ${transport.toStringAsFixed(2)}', style: const TextStyle(color: Colors.white))]),
                const Divider(),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('TOTAL', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white)), Text(rateMissing ? '$currency 0.00 - CEO has not set $currency' : '$currency ${(calc['total'] as double).toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white))]),
                const SizedBox(height: 6),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Pay Now (20% CEO Fee)', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold)), Text(rateMissing ? '$currency 0.00' : '$currency ${(calc['payNow'] as double).toStringAsFixed(2)}', style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold))]),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Pay Nurse CASH Later (80%)', style: TextStyle(color: Colors.white)), Text(rateMissing ? '$currency 0.00' : '$currency ${(calc['payLater'] as double).toStringAsFixed(2)}', style: const TextStyle(color: Colors.white))]),
              ])),
          const SizedBox(height: 16),
          _sectionTitle('CLIENT - Payer (Auto-filled) - Live GPS'),
          TextField(controller: _clientNameCtrl, decoration: const InputDecoration(labelText: 'Client Name', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white)),
          const SizedBox(height: 8),
          TextField(controller: _clientPhoneCtrl, decoration: const InputDecoration(labelText: 'Client Phone', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white)),
          const SizedBox(height: 8),
          TextField(controller: _clientEmailCtrl, decoration: const InputDecoration(labelText: 'Client Email', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white)),
          const SizedBox(height: 8),
          TextField(controller: _clientLocCtrl, decoration: const InputDecoration(labelText: 'Client Location Text (optional)', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white)),
          const SizedBox(height: 8),
          // CLIENT LOCATION CHOICE: Lively current GPS OR registration location - tap one, it auto-fills above.
          Wrap(spacing: 8, children: [
            ChoiceChip(label: const Text('Live GPS (Current)'), selected: _clientLocationMode == 'gps', onSelected: (_) => _applyClientLocationMode('gps'), selectedColor: const Color(0xFFC2185B), labelStyle: const TextStyle(color: Colors.white)),
            ChoiceChip(label: const Text('Registration Location'), selected: _clientLocationMode == 'registration', onSelected: (_) => _applyClientLocationMode('registration'), selectedColor: const Color(0xFFC2185B), labelStyle: const TextStyle(color: Colors.white)),
          ]),
          const SizedBox(height: 4),
          Text(_clientLocationMode == 'gps' ? 'Using your lively current GPS position.' : (_regLocText.isEmpty ? 'No registration location saved - type it above or use Live GPS.' : 'Using your registration location: $_regLocText'), style: const TextStyle(color: Colors.white70, fontSize: 11)),
          const SizedBox(height: 16),
          _sectionTitle('PATIENT - Booking for someone? Type patient location'),
          TextField(controller: _patientNameCtrl, decoration: const InputDecoration(labelText: 'Patient Name', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white)),
          const SizedBox(height: 8),
          TextField(controller: _patientPhoneCtrl, decoration: const InputDecoration(labelText: 'Patient Phone', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white)),
          const SizedBox(height: 8),
          TextField(controller: _patientLocCtrl, decoration: InputDecoration(labelText: sameLocation ? 'PATIENT LOCATION (Same as Client)' : 'PATIENT LOCATION TEXT - e.g. Madina, Accra', border: const OutlineInputBorder(), labelStyle: const TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white), onChanged: (v) async { final prefs = await SharedPreferences.getInstance(); await prefs.setString('pending_destination', v.trim()); await prefs.setString('clientLoc', v.trim()); }),
          const SizedBox(height: 8),
          SwitchListTile(title: const Text('Same location as Client', style: TextStyle(color: Colors.white)), subtitle: Text(sameLocation ? 'Patient = Client (auto GPS)' : 'Booking for someone else - Type patient address above, map go use patient location', style: const TextStyle(color: Colors.white70)), value: sameLocation, onChanged: _onSameLocationChanged),
          if (!sameLocation)
            SizedBox(width: double.infinity, child: OutlinedButton.icon(onPressed: () async { await _geocodePatientLocation(); if (mounted) setState(() {}); ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(patientLat != null ? 'Patient location found: ${patientLat!.toStringAsFixed(5)}, ${patientLng!.toStringAsFixed(5)}' : 'Could not find that address - try e.g. Madina, Accra or type lat,lng'))); }, icon: const Icon(Icons.search), label: const Text('Find Patient Location on Map'), style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white38)))),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: DropdownButtonFormField<String>(value: currency, decoration: const InputDecoration(labelText: 'Country / Currency - Paystack', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), dropdownColor: const Color(0xFF4A0E2E), style: const TextStyle(color: Colors.white), items: paystackCurrencies.map((c) => DropdownMenuItem(value: c['code']!, child: Text(c['label']!))).toList(), onChanged: (v) { setState(() => currency = v ?? 'GHS'); _saveCalcPrefs(); })),
            const SizedBox(width: 8),
            Expanded(child: TextField(decoration: const InputDecoration(labelText: 'Transport', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white), keyboardType: TextInputType.number, controller: TextEditingController(text: transport.toString()), onChanged: (v) { transport = double.tryParse(v) ?? 0; _saveCalcPrefs(); })),
          ]),
          const SizedBox(height: 12),
          Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(14)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [const Icon(Icons.access_time, color: Colors.white70, size: 18), const SizedBox(width: 6), const Text('Work Time', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), const Spacer(), ChoiceChip(label: const Text('12-hour'), selected: !_use24Hour, onSelected: (_) => _setTimeFormat(false), selectedColor: const Color(0xFFC2185B), labelStyle: const TextStyle(color: Colors.white)), const SizedBox(width: 6), ChoiceChip(label: const Text('24-hour'), selected: _use24Hour, onSelected: (_) => _setTimeFormat(true), selectedColor: const Color(0xFFC2185B), labelStyle: const TextStyle(color: Colors.white))]),
            const SizedBox(height: 10),
            Row(children: [Expanded(child: _clockButton('Start', startTime, () => _pickClockTime(true))), const SizedBox(width: 8), Expanded(child: _clockButton('End', endTime, () => _pickClockTime(false)))]),
            const SizedBox(height: 8),
            Text(_durationText(), style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ])),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: DropdownButtonFormField<String>(value: careMode, decoration: const InputDecoration(labelText: 'Care Mode', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), dropdownColor: const Color(0xFF4A0E2E), style: const TextStyle(color: Colors.white), items: const [DropdownMenuItem(value: 'Daily', child: Text('Daily x1')), DropdownMenuItem(value: 'Weekly', child: Text('Weekly x7')), DropdownMenuItem(value: 'Monthly', child: Text('Monthly x30'))], onChanged: (v) { setState(() => careMode = v ?? 'Daily'); _saveCalcPrefs(); })),
            const SizedBox(width: 8),
            Expanded(child: TextField(decoration: const InputDecoration(labelText: 'Quantity / Days', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white), keyboardType: TextInputType.number, controller: TextEditingController(text: quantity.toString()), onChanged: (v) { setState(() => quantity = int.tryParse(v) ?? 1); _saveCalcPrefs(); })),
          ]),
          const SizedBox(height: 12),
          if (_paid20)
            Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: Colors.orange.withOpacity(0.12), borderRadius: BorderRadius.circular(14), border: Border.all(color: Colors.orange.withOpacity(0.5))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Pending Booking ID: $_paidBookingId', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  Text(_cash80Confirmed ? 'Status: completed - 80% cash confirmed' : 'Status: pending - 20% paid, 80% CASH after work', style: const TextStyle(color: Colors.white70)),
                  const SizedBox(height: 6),
                  Text('Patient: ${_patientNameCtrl.text} - ${_patientLocCtrl.text}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                  const SizedBox(height: 6),
                  Text(_timerText, style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.bold)),
                  if (_cancelled) const Text('CANCELLED BY CLIENT - waiting for CEO + nurse to confirm', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 10),
                  // START WORK (green) - ONLY this starts the timer.
                  SizedBox(width: double.infinity, child: ElevatedButton(onPressed: (!_workStarted && !_cancelled) ? _markStartWork : null, style: ElevatedButton.styleFrom(backgroundColor: (!_workStarted && !_cancelled) ? Colors.green : Colors.grey, padding: const EdgeInsets.symmetric(vertical: 14)), child: Text(_workStarted ? 'Start Work GREEN - timer counting' : 'Nurse: Start Work (GREEN - starts timer)', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))),
                  const SizedBox(height: 8),
                  // FIX 1 - 4 gated buttons, in order. onPressed:null = untappable when locked.
                  SizedBox(width: double.infinity, child: ElevatedButton(onPressed: _canWorkDone ? _markWorkDone : null, style: ElevatedButton.styleFrom(backgroundColor: _canWorkDone ? Colors.blue : Colors.grey, padding: const EdgeInsets.symmetric(vertical: 14)), child: Text(_workDone ? 'Work Done DONE' : 'Work Done (locked until timer finishes)', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))),
                  const SizedBox(height: 8),
                  SizedBox(width: double.infinity, child: ElevatedButton(onPressed: _canClientOk ? _markClientOk : null, style: ElevatedButton.styleFrom(backgroundColor: _canClientOk ? Colors.teal : Colors.grey, padding: const EdgeInsets.symmetric(vertical: 14)), child: Text(_clientOk ? 'Client OK DONE' : 'Client OK (locked until Work Done + timer finishes)', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: _canCashPaid ? _nurseConfirmCash80 : null,
                      style: ElevatedButton.styleFrom(backgroundColor: _canCashPaid ? Colors.green : Colors.grey, padding: const EdgeInsets.symmetric(vertical: 14)),
                      child: Text(_cash80Confirmed ? 'Cash Paid DONE' : 'Cash Paid - 80% Cash (locked until Client OK + timer finishes)', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(width: double.infinity, child: ElevatedButton(onPressed: _canRate ? _openRating : null, style: ElevatedButton.styleFrom(backgroundColor: _canRate ? Colors.amber : Colors.grey, padding: const EdgeInsets.symmetric(vertical: 14)), child: Text(_rated ? 'Rated DONE' : 'Rating (locked until Cash Paid + timer finishes)', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))),
                  const SizedBox(height: 8),
                  // FIX 2 - Client Cancel Offer, always visible on a live booking.
                  SizedBox(width: double.infinity, child: OutlinedButton(onPressed: (!_cancelled && !_cancelling) ? _clientCancelOffer : null, style: OutlinedButton.styleFrom(foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)), child: Text(_cancelled ? 'Offer Cancelled - CEO + nurse notified' : _cancelling ? 'Cancelling...' : 'Client: Cancel Offer (CEO + nurse will see it)'))),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: ElevatedButton.icon(onPressed: () => _openNurseOnMap({'lat': patientLat, 'lng': patientLng}), icon: const Icon(Icons.map), label: const Text('Google Map'), style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFC2185B)))),
                    const SizedBox(width: 8),
                    Expanded(child: ElevatedButton.icon(onPressed: _callNurse, icon: const Icon(Icons.call), label: const Text('Call Nurse'), style: ElevatedButton.styleFrom(backgroundColor: Colors.green))),
                  ]),
                  const SizedBox(height: 8),
                  SizedBox(width: double.infinity, child: OutlinedButton(onPressed: _openSystemPick, style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white38)), child: const Text('Open Live Nurse Map'))),
                  const SizedBox(height: 8),
                  SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => Navigator.pushNamed(context, '/my-bookings'), style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF22C55E)), child: const Text('Go to My Bookings', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))),
                ])),
          const SizedBox(height: 12),
          SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                  onPressed: (isPaying || rateMissing || _paid20) ? null : _payWithPaystack,
                  style: ElevatedButton.styleFrom(backgroundColor: rateMissing ? Colors.grey : const Color(0xFFC2185B), padding: const EdgeInsets.symmetric(vertical: 18), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                  child: Text(isPaying ? 'Processing Paystack...' : _paid20 ? '20% Already Paid - See Pending Booking Above' : rateMissing ? 'CEO has not set $currency rate yet' : ' Pay ONLY 20% now via Paystack - $currency ${(calc['payNow'] as double).toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.black)))),
          const SizedBox(height: 20),
        ]),
      ),
    );
  }

  Widget _clockButton(String label, String value, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.white38),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            const Icon(Icons.schedule, color: Colors.white70, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11)),
                  Text(_formatTime(value), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String t) => Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(t, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white)));

  Widget _nurseCard(Map n) {
    final isSel = selectedNurseId == n['uid'];
    final photo = n['photoURL'] ?? n['photo'] ?? '';
    final rateForCard = ceoRates[currency] ?? 0;
    return GestureDetector(
      onTap: () {
        setState(() { selectedNurseId = n['uid']?.toString(); selectedNurseName = n['name']?.toString() ?? ''; selectedNursePhone = n['phone']?.toString() ?? ''; });
        _showNursePhotoVideoAuto(n);
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: isSel ? const Color(0xFFC2185B).withOpacity(0.2) : const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(16), border: Border.all(color: isSel ? const Color(0xFFC2185B) : Colors.white12)),
        child: Row(children: [
          CircleAvatar(radius: 28, backgroundImage: (photo.toString().isNotEmpty && (photo.toString().startsWith('http://') || photo.toString().startsWith('https://'))) ? NetworkImage(photo.toString()) : null, onBackgroundImageError: (_, __) {}, child: photo.toString().isEmpty ? const Text('') : null),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text((n['name'] ?? 'Nurse').toString(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), _ratingBadge(n), Text(rateForCard > 0 ? '${_asDouble(n['distance']).toStringAsFixed(1)} km away from PATIENT - $currency $rateForCard /hr' : '${_asDouble(n['distance']).toStringAsFixed(1)} km away - CEO has not set $currency', style: const TextStyle(color: Colors.white70, fontSize: 12))])),
        ]),
      ),
    );
  }
}

// ===== PAYSTACK INLINE WEBVIEW - uses PaystackPop.js =====
class _PaystackWebViewScreen extends StatefulWidget {
  final String publicKey;
  final String email;
  final int amountMinor;
  final String currency;
  final String reference;
  final String nurseName;
  const _PaystackWebViewScreen({required this.publicKey, required this.email, required this.amountMinor, required this.currency, required this.reference, required this.nurseName});
  @override
  State<_PaystackWebViewScreen> createState() => _PaystackWebViewScreenState();
}

class _PaystackWebViewScreenState extends State<_PaystackWebViewScreen> {
  late final WebViewController _controller;
  bool _done = false;

  String get _html {
    return '''
<!DOCTYPE html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
<script src="https://js.paystack.co/v1/inline.js"></script>
<style>body{background:#2B0718;color:#fff;font-family:sans-serif;text-align:center;padding:40px 20px}button{background:#C2185B;color:#fff;border:0;padding:16px 24px;border-radius:12px;font-size:16px;font-weight:bold;width:100%}</style>
</head><body>
<h3>LOVE CARE GLOBAL</h3>
<p>Pay 20% CEO Fee for Nurse ${widget.nurseName}</p>
<p>${widget.currency} ${(widget.amountMinor / 100).toStringAsFixed(2)} - Ref: ${widget.reference}</p>
<button onclick="pay()">Pay Now via Paystack</button>
<p style="font-size:12px;opacity:.7">Secure Paystack Checkout - Card / Bank / USSD</p>
<script>
function pay(){
  var handler = PaystackPop.setup({
    key: '${widget.publicKey}',
    email: '${widget.email}',
    amount: ${widget.amountMinor},
    currency: '${widget.currency}',
    ref: '${widget.reference}',
    onClose: function(){ PaystackChannel.postMessage('CLOSED'); },
    callback: function(response){ PaystackChannel.postMessage('SUCCESS:' + response.reference); }
  });
  handler.openIframe();
}
window.onload = pay;
</script></body></html>
''';
  }

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel('PaystackChannel', onMessageReceived: (msg) {
        if (_done) return;
        final m = msg.message;
        if (m.startsWith('SUCCESS:')) {
          _done = true;
          Navigator.pop(context, m.replaceFirst('SUCCESS:', ''));
        } else if (m == 'CLOSED') {
          if (!_done) Navigator.pop(context, null);
        }
      })
      ..setNavigationDelegate(NavigationDelegate(onPageFinished: (_) {}))
      ..loadRequest(Uri.dataFromString(_html, mimeType: 'text/html', encoding: utf8));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF2B0718),
      appBar: AppBar(title: const Text('Pay 20% via Paystack', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)), backgroundColor: const Color(0xFF880E4F), iconTheme: const IconThemeData(color: Colors.white)),
      body: WebViewWidget(controller: _controller),
    );
  }
}

class _AutoNurseProfileSheet extends StatefulWidget {
  final Map nurse;
  final String photo;
  final String video;
  final String name;
  final String spec;
  final double distance;
  final VoidCallback onSelect;
  const _AutoNurseProfileSheet({required this.nurse, required this.photo, required this.video, required this.name, required this.spec, required this.distance, required this.onSelect});
  @override
  State<_AutoNurseProfileSheet> createState() => _AutoNurseProfileSheetState();
}

class _AutoNurseProfileSheetState extends State<_AutoNurseProfileSheet> {
  VideoPlayerController? _ctrl;
  @override
  void initState() {
    super.initState();
    if (widget.video.isNotEmpty && (widget.video.startsWith('http://') || widget.video.startsWith('https://'))) {
      try { _ctrl = VideoPlayerController.networkUrl(Uri.parse(widget.video))..initialize().then((_) { if (mounted) setState(() {}); }); } catch (_) {}
    }
  }

  @override
  void dispose() { _ctrl?.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Center(child: Text(widget.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white))),
        const SizedBox(height: 4),
        Center(child: Text('${widget.spec} - ${widget.distance.toStringAsFixed(1)} km', style: const TextStyle(color: Colors.white70))),
        const SizedBox(height: 12),
        if (widget.photo.isNotEmpty) ClipRRect(borderRadius: BorderRadius.circular(14), child: Image.network(widget.photo, height: 220, width: double.infinity, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox())),
        const SizedBox(height: 12),
        if (_ctrl != null && _ctrl!.value.isInitialized) AspectRatio(aspectRatio: _ctrl!.value.aspectRatio, child: VideoPlayer(_ctrl!)),
        // Collection if-else-if-else: ONE chain, comma ONLY after the final else branch.
        // (A comma after the middle branch ends the chain - that stray comma was the build error.)
        if (_ctrl != null) Padding(padding: const EdgeInsets.only(top: 8), child: ElevatedButton.icon(onPressed: () { if (_ctrl!.value.isPlaying) { _ctrl!.pause(); } else { _ctrl!.play(); } setState(() {}); }, icon: Icon(_ctrl!.value.isPlaying ? Icons.pause : Icons.play_arrow), label: Text(_ctrl!.value.isPlaying ? 'Pause Video' : 'Play Video')))
        else if (widget.video.isNotEmpty) ElevatedButton.icon(onPressed: () async { final uri = Uri.parse(widget.video); if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication); }, icon: const Icon(Icons.play_arrow), label: const Text('Open Video Outside App'))
        else const Padding(padding: EdgeInsets.only(top: 4), child: Text('No video uploaded for this nurse yet - photo above is from registration.', style: TextStyle(color: Colors.white70, fontSize: 12))),
        const SizedBox(height: 20),
        SizedBox(width: double.infinity, child: ElevatedButton(onPressed: widget.onSelect, style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF22C55E), padding: const EdgeInsets.symmetric(vertical: 16)), child: Text('Continue With Nurse ${widget.name.trim().split(RegExp(r'\s+')).firstWhere((e) => e.isNotEmpty, orElse: () => 'Nurse')}', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)))),
        const SizedBox(height: 20),
      ]),
    );
  }
}
