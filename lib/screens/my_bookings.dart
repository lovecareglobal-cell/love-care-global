import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/push_service.dart';
import 'nurse_coming_tracking.dart';

/// My Bookings - CLIENT - SAME DESIGN AS NURSE DASHBOARD SCREENSHOT
/// SAVE: Privately at RTDB
///   RTDB bookingsByClient/<myEmail>/<BK> + clientBookings/<myEmail>/<BK>
///   RTDB bookingsByNurse/<selectedNurseId>/<BK> + nurseBookings/<selectedNurseId>/<BK>
///   RTDB ceoBookings/<BK> + ceoNotifications/<BK>
/// READ: Privately from SELECTED NURSE at Firestore
///   Firestore bookingsByNurse/<selectedNurseId>/bookings/<BK>
///   Firestore job_offers/<selectedNurseId>/offers/<BK>
///   Firestore bookingsByClient/<myEmail>/bookings/<BK> (fallback to find nurseId)
/// UBER JOURNEY: Reads proximityMessage / proximityEta / journeyUpdate / nurseDistanceMeters from Firestore nurse
/// ALL LOGICS: _normStatus, Timer, Confirm Finished, Confirm Cash, 3-way Cancel, Track, Rate, Unlock

class MyBookingsScreen extends StatefulWidget {
  const MyBookingsScreen({super.key});
  @override
  State<MyBookingsScreen> createState() => _MyBookingsScreenState();
}

class _MyBookingsScreenState extends State<MyBookingsScreen> {
  final Set<String> _comingOpened = {};
  void _maybeOpenComing(Map b){ final id=_key(b); if(id.isEmpty||_comingOpened.contains(id))return; if(!['accepted','on_the_way'].contains(_status(b)))return; _comingOpened.add(id); WidgetsBinding.instance.addPostFrameCallback((_){ if(mounted) Navigator.push(context, MaterialPageRoute(builder:(_)=>NurseComingTrackingPage(bookingId:id))); }); }
  List<Map> bookings = [];
  bool isLoading = true;
  String filter = 'All';
  String _tab = 'My Bookings';
  final Set<String> _hiddenHistory = {};
  final Set<String> myPhones = {};
  final Set<String> myEmails = {};
  final Set<String> myUids = {};
  String? myName;
  String myPhoto = '';
  String? mySelectedNurseId;
  StreamSubscription? _fsSub;
  Timer? _refreshTimer;

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final Map<String, int> _lastStep = {};
  bool _firstLoadDone = false;
  // PATCHED: ALL SOUND MUTED in My Bookings - no test sound, no stage sound, no beep, no vibration.
  bool _soundOn = false;
  bool _journeyChecking = false;

  final Color darkPink = const Color(0xFF8E0038);
  final Color darkBg = const Color(0xFF4A001E);
  final Color cardBg = const Color(0xFF5A0A2E);
  final Color yellowBtn = const Color(0xFFFFC107);

  @override
  void initState() {
    super.initState();
    _collectIdentities().then((_) { _loadAllFromFirestoreNurse(); if (myUids.isNotEmpty) PushService.init(myUids.first); });
    // PATCHED: Sound Settings / test-sound button removed - sound is always OFF here.
    // Closed-app attention is the 2 Arkesel voice calls, SMS is OFF.
    _soundOn = false; // PATCHED: muted
    // Re-read every 10 sec like Uber - so journey updates show live
    _refreshTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted) _loadAllFromFirestoreNurse(silent: true);
    });
    Future.delayed(const Duration(seconds: 8), () {
      if (mounted && isLoading) setState(() => isLoading = false);
    });
  }

  @override
  void dispose() {
    _fsSub?.cancel();
    _refreshTimer?.cancel();
    super.dispose();
  }

  // ===== IDENTITIES =====
  String normPhone(String? p) {
    if (p == null) return '';
    var d = p.replaceAll(RegExp(r'[^0-9]'), '');
    if (d.startsWith('233')) d = d.substring(3);
    if (d.startsWith('0')) d = d.substring(1);
    return d;
  }

  Future<void> _collectIdentities() async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instance.currentUser;
    myName = prefs.getString('name') ?? user?.displayName;
    myPhoto = prefs.getString('photo') ?? '';
    final phone = prefs.getString('phone') ?? user?.phoneNumber ?? '';
    final email = prefs.getString('email') ?? user?.email ?? '';
    final uid = user?.uid ?? prefs.getString('uid') ?? '';
    if (phone.isNotEmpty) {
      myPhones.add(phone);
      myPhones.add(normPhone(phone));
      myPhones.add('0${normPhone(phone)}');
      myPhones.add('233${normPhone(phone)}');
    }
    if (email.isNotEmpty) {
      myEmails.add(email.trim().toLowerCase());
      myEmails.add(email.trim().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_'));
    }
    if (uid.isNotEmpty) myUids.add(uid);
    if (mounted) setState(() {});
  }

  // ===== READ PRIVATELY FROM SELECTED NURSE AT FIRESTORE =====
  Future<void> _loadAllFromFirestoreNurse({bool silent = false}) async {
    final fs = FirebaseFirestore.instance;
    final Map<String, Map> merged = {};
    Set<String> nurseIds = {};
    if (mySelectedNurseId != null && mySelectedNurseId!.isNotEmpty) nurseIds.add(mySelectedNurseId!);
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastNurse = prefs.getString('lastNurseId') ?? prefs.getString('selectedNurseId') ?? '';
      if (lastNurse.isNotEmpty) nurseIds.add(lastNurse);
    } catch (_) {}

    // Step 1: Find nurseIds from my own Firestore private bookings
    try {
      for (final e in myEmails) {
        final snap = await fs.collection('bookingsByClient').doc(e).collection('bookings').get();
        for (final d in snap.docs) {
          final m = Map<String, dynamic>.from(d.data());
          m['key'] = d.id;
          m['bookingId'] = d.id;
          merged[d.id] = m;
          final nid = (m['nurseId'] ?? '').toString();
          if (nid.isNotEmpty) nurseIds.add(nid);
        }
      }
      for (final u in myUids) {
        final snap = await fs.collection('bookingsByClient').doc(u).collection('bookings').get();
        for (final d in snap.docs) {
          final m = Map<String, dynamic>.from(d.data());
          m['key'] = d.id;
          m['bookingId'] = d.id;
          if (!merged.containsKey(d.id)) merged[d.id] = m; else merged[d.id]!.addAll(m);
          final nid = (m['nurseId'] ?? '').toString();
          if (nid.isNotEmpty) nurseIds.add(nid);
        }
      }
    } catch (_) {}

    // Step 2: Read privately from SELECTED NURSE at Firestore - MAIN READ (Uber + Arrived + Timer)
    for (final nid in nurseIds) {
      try {
        final snap = await fs.collection('bookingsByNurse').doc(nid).collection('bookings').get();
        for (final d in snap.docs) {
          final m = Map<String, dynamic>.from(d.data());
          m['key'] = d.id;
          m['bookingId'] = d.id;
          final ce = (m['clientEmail'] ?? '').toString().trim().toLowerCase();
          final ceKey = ce.replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
          final cu = (m['clientId'] ?? m['clientUid'] ?? m['userId'] ?? '').toString();
          final isMine = myEmails.contains(ce) || myEmails.contains(ceKey) || myUids.contains(cu) || merged.containsKey(d.id);
          if (!isMine) continue;
          if (!merged.containsKey(d.id)) merged[d.id] = m; else merged[d.id]!.addAll(m);
        }
      } catch (_) {}
      try {
        final snap2 = await fs.collection('job_offers').doc(nid).collection('offers').get();
        for (final d in snap2.docs) {
          final m = Map<String, dynamic>.from(d.data());
          m['key'] = d.id;
          m['bookingId'] = d.id;
          final ce = (m['clientEmail'] ?? '').toString().trim().toLowerCase();
          final ceKey = ce.replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
          final cu = (m['clientId'] ?? m['clientUid'] ?? m['userId'] ?? '').toString();
          final isMine = myEmails.contains(ce) || myEmails.contains(ceKey) || myUids.contains(cu) || merged.containsKey(d.id);
          if (!isMine) continue;
          if (!merged.containsKey(d.id)) merged[d.id] = m; else merged[d.id]!.addAll(m);
        }
      } catch (_) {}
    }

    bookings = merged.values.toList();
    bookings.sort((a, b) => _time(b).compareTo(_time(a)));
    if (mounted) setState(() => isLoading = false);
    _checkJourneyAndSound();
  }

  // ===== ALL LOGICS - KEPT =====
  String _status(Map b) {
    var s = (b['status'] ?? 'pending').toString().toLowerCase().trim();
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
  String _key(Map b) => (b['key'] ?? b['bookingId'] ?? b['id'] ?? '').toString();
  int _time(Map b) => int.tryParse('${b['createdAt'] ?? b['time'] ?? 0}') ?? 0;
  double _total(Map b) => _num(b['totalAmount'] ?? b['total'] ?? b['amount'] ?? b['price']);
  double _ceoFee(Map b) {
    final v = _num(b['ceoFee'] ?? b['amountPaid']);
    if (v > 0) return v;
    return _total(b) * 0.20;
  }
  double _nurseCash(Map b) => _num(b['nurseCash'] ?? b['nurseCashAmount'] ?? b['payLater'] ?? (_total(b) - _ceoFee(b)));
  String _money(Map b, double v) => 'GHS ${v.toStringAsFixed(2)}';
  int _days(Map m) {
    final d = _num(m['days'] ?? m['durationDays'] ?? 1);
    return d <= 0 ? 1 : d.toInt();
  }
  int _nurseStartedAt(Map m) {
    final v = m['nurseStartedWorkAt'] ?? m['workStartedAt'] ?? m['startWorkAt'] ?? 0;
    if (v is int) return v;
    return int.tryParse(v.toString()) ?? 0;
  }
  int _clientStartedAt(Map m) {
    final v = m['clientConfirmedWorkStartAt'] ?? m['clientConfirmedStartAt'] ?? m['clientStartedWorkAt'] ?? 0;
    if (v is int) return v;
    return int.tryParse(v.toString()) ?? 0;
  }
  // COUNTDOWN STARTS ONLY WHEN BOTH CONFIRM WORK STARTED.
  // Nurse taps Start Work -> nurse side only. Client taps Confirm Work
  // Started -> workStartConfirmedAt set, timer starts from that moment.
  int _workStartConfirmedAt(Map m) {
    final v = m['workStartConfirmedAt'] ?? 0;
    final explicit = v is int ? v : int.tryParse(v.toString()) ?? 0;
    if (explicit > 0) return explicit;
    final n = _nurseStartedAt(m);
    final c = _clientStartedAt(m);
    if (n > 0 && c > 0) return n > c ? n : c;
    if (['work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(_status(m))) return n;
    return 0;
  }
  bool _isWorkStartConfirmed(Map m) => _workStartConfirmedAt(m) > 0;
  // 6 BALLS (Client OK ball REMOVED - it is not a step, it is the
  // confirmation that turns Work Done green).
  // Work Done: GREEN only after CLIENT confirms work done.
  // YELLOW while nurse says work done but client has NOT confirmed.
  bool _isWorkDoneConfirmed(Map m) => m['clientConfirmedFinished'] == true || m['clientOK'] == true || ['client_confirmed_finished', 'cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(_status(m));
  // Cash Paid: GREEN only after NURSE confirms cash received.
  // YELLOW while client says paid but nurse has NOT confirmed receipt.
  // cash_confirmed alone = client said paid, NOT nurse confirmed.
  bool _isCashReceived(Map m) => m['cashReceivedByNurse'] == true || m['nurseConfirmedCash'] == true || m['rated'] == true || ['cash_received_by_nurse', 'completed'].contains(_status(m));
  bool _isCashPending(Map m) => !_isCashReceived(m) && (['cash_confirmed'].contains(_status(m)) || m['cashPaidToNurse'] == true || m['cashConfirmedByClient'] == true);
  String _workStartWaitingText(Map m) {
    if (_nurseStartedAt(m) <= 0) return 'Work not started yet - period not reached';
    return 'Nurse says work started - Waiting for you to confirm - Timer not started yet';
  }
  int _startAt(Map m) => _workStartConfirmedAt(m);
  int _endAt(Map m) {
    final s = _startAt(m);
    if (s <= 0) return 0;
    final v = m['expectedEndAt'] ?? 0;
    final ev = v is int ? v : int.tryParse(v.toString()) ?? 0;
    if (ev > s) return ev;
    final hrs = _num(m['totalHours'] ?? m['durationHours'] ?? 0);
    if (hrs > 0) return s + (hrs * 60 * 60 * 1000).toInt();
    return s + (_days(m) * 24 * 60 * 60 * 1000);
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
    if (e <= 0) return _workStartWaitingText(m);
    final diff = e - DateTime.now().millisecondsSinceEpoch;
    if (diff <= 0) return 'Time reached - Work Done now open';
    final days = diff ~/ (24 * 60 * 60 * 1000);
    final hours = (diff % (24 * 60 * 60 * 1000)) ~/ (60 * 60 * 1000);
    final mins = (diff % (60 * 60 * 1000)) ~/ (60 * 1000);
    if (days > 0) return '$days days $hours hrs left';
    if (hours > 0) return '$hours hrs $mins mins left';
    return '$mins mins left';
  }
  bool _isRated(Map b) => b['rated'] == true || b['rating'] != null;
  bool _canRate(Map b) =>
      !_isRated(b) &&
      ['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(_status(b)) &&
      _timerDone(b);
  bool _canTrack(Map b) =>
      ['accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished'].contains(_status(b)) ||
      (b['trackingAllowed'] == true || b['canClientTrack'] == true);
  double _myRating(Map b) => _num(b['rating'] ?? 0);

  // PATCHED: Muted - no sound at all in My Bookings. Test-sound button removed.
  // Kept as no-op so all existing callers (_alertIfAlreadyPastPending, _checkJourneyAndSound, etc.)
  // keep working without playing anything.
  void _playStageSound([int? step]) {
    return;
  }

  // PATCHED: Nurse phone is PRIVATE until booking is successful.
  // Successful = work done + cash confirmed/received + completed. Before that, no phone, no Call button.
  bool _isSuccessfulBooking(Map b) {
    return ['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(_status(b));
  }
  String _nursePhone(Map b) {
    return (b['nursePhone'] ?? b['nurse_phone'] ?? b['phone'] ?? '').toString().trim();
  }
  String _telNumber(String raw) {
    var d = raw.replaceAll(RegExp(r'[^0-9+]'), '');
    if (d.startsWith('+')) return d;
    if (d.startsWith('233')) return '+$d';
    if (d.startsWith('0')) return '+233${d.substring(1)}';
    if (d.length == 9) return '+233$d';
    return d;
  }
  Future<void> _callNurse(Map b) async {
    final phone = _nursePhone(b);
    if (phone.isEmpty) { _toast('Nurse phone not available yet'); return; }
    final nurse = (b['nurseName'] ?? 'Nurse').toString();
    final tel = _telNumber(phone);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: cardBg,
        title: Text('Call $nurse?', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        content: Text('Nurse phone:\n$phone\n\nThis number is shown only because this booking was successful.', style: const TextStyle(color: Colors.white70)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel', style: TextStyle(color: Colors.white70))),
          TextButton(
            onPressed: () async { await Clipboard.setData(ClipboardData(text: phone)); if (mounted) Navigator.pop(context, false); _toast('Nurse phone copied'); },
            child: const Text('Copy Number', style: TextStyle(color: Colors.white)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
            child: const Text('Call Now', style: TextStyle(color: Colors.white)),
          ),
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
  // Arkesel SMS: Flutter cannot send SMS directly. This queues one SMS per
  // step in RTDB arkeselQueue/ - your backend / Cloud Function with the
  // Arkesel API key sends it. Without the key + function, no SMS can arrive.
  Future<void> _queueArkeselSms(Map b, int step) async {
    try {
      final id = _key(b);
      final prefs = await SharedPreferences.getInstance();
      final flag = 'arkesel_sent_${id}_$step';
      if (prefs.getBool(flag) == true) return;
      final phone = (b['clientPhone'] ?? b['client_phone'] ?? '').toString().isNotEmpty ? (b['clientPhone'] ?? b['client_phone']).toString() : (myPhones.isNotEmpty ? myPhones.first : '');
      if (phone.isEmpty) return;
      final nurse = (b['nurseName'] ?? 'Your nurse').toString();
      final msg = step == 1
          ? 'LOVE CARE GLOBAL: $nurse has ACCEPTED your booking $id. She is on her way.'
          : step == 2
          ? 'LOVE CARE GLOBAL: $nurse has ARRIVED at your home for booking $id.'
          : step == 3
          ? 'LOVE CARE GLOBAL: $nurse has STARTED WORK for booking $id. Please confirm Start Work to start the timer.'
          : 'LOVE CARE GLOBAL: Booking $id update - ${_status(b)}.';
      await FirebaseDatabase.instance.ref('arkeselQueue/${id}_$step').set({
        'bookingId': id, 'to': phone, 'message': msg, 'provider': 'arkesel',
        'step': step, 'status': 'pending', 'createdAt': DateTime.now().millisecondsSinceEpoch,
      });
      await prefs.setBool(flag, true);
    } catch (_) {}
  }
  // First-load alert: if booking is ALREADY Accepted/Arrived when client opens
  // the screen, old code stayed silent (first load = silent). Now ring once.
  Future<void> _alertIfAlreadyPastPending(Map b, int step) async {
    if (step <= 0) return;
    final id = _key(b);
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('client_alerted_${id}_$step') == true) return;
    await prefs.setBool('client_alerted_${id}_$step', true);
    _playStageSound(step);
    await _queueArkeselSms(b, step);
    if (!mounted) return;
    final nurse = (b['nurseName'] ?? 'Your nurse').toString();
    final text = step == 1 ? '$nurse has ACCEPTED your booking.' : step == 2 ? '$nurse has ARRIVED at your home.' : step == 3 ? '$nurse has STARTED WORK. Confirm it to start the timer.' : 'Booking update: ${_status(b)}';
    await showDialog(context: context, builder: (_) => AlertDialog(
      title: const Text('Nurse Update'),
      content: Text(text),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
    ));
  }

  double _haversine(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * math.pi / 180;
    final dLon = (lon2 - lon1) * math.pi / 180;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) + math.cos(lat1 * math.pi / 180) * math.cos(lat2 * math.pi / 180) * math.sin(dLon / 2) * math.sin(dLon / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  String _stageFor(double dist) {
    if (dist <= 100) return 'Arrived';
    if (dist <= 200) return '200m away';
    if (dist <= 500) return '500m away';
    if (dist <= 1000) return '1km away';
    if (dist <= 2000) return '2km away';
    return '5km away';
  }

  Future<void> _checkJourneyAndSound() async {
    for (final b in bookings) {
      final step = _step(b);
      final id = _key(b);
      _maybeOpenComing(b);
      if (_firstLoadDone && _lastStep.containsKey(id) && _lastStep[id] != step) {
        _playStageSound(step);
        await _queueArkeselSms(b, step);
      } else if (!_firstLoadDone && !_lastStep.containsKey(id)) {
        // First load but already Accepted/Arrived - alert once, do not stay silent.
        await _alertIfAlreadyPastPending(b, step);
      }
      _lastStep[id] = step;
    }
    _firstLoadDone = true;
    if (_journeyChecking) return;
    _journeyChecking = true;
    try {
      for (final b in List<Map>.from(bookings)) {
        final s = _status(b);
        if (!['accepted', 'on_the_way'].contains(s)) continue;
        final nid = (b['nurseId'] ?? '').toString();
        final pLat = _num(b['patientLat'] ?? b['patientLatitude']);
        final pLng = _num(b['patientLng'] ?? b['patientLongitude']);
        if (nid.isEmpty || pLat == 0 || pLng == 0) continue;
        final snap = await FirebaseDatabase.instance.ref('nurses/$nid').get();
        if (!snap.exists || snap.value is! Map) continue;
        final n = Map<String, dynamic>.from(snap.value as Map);
        final nLat = _num(n['lat'] ?? n['latitude']);
        final nLng = _num(n['lng'] ?? n['longitude']);
        if (nLat == 0 || nLng == 0) continue;
        final dist = _haversine(pLat, pLng, nLat, nLng);
        final etaMin = (dist / 1000 / 30 * 60).ceil();
        if (dist <= 100) {
          await _updateAll(b, {'status': 'arrived', 'arrivedBy': 'system_auto', 'arrivedAt': DateTime.now().millisecondsSinceEpoch, 'proximityMessage': 'Nurse has arrived', 'proximityEta': 'Your nurse is at your home now', 'nurseDistanceMeters': dist, 'journeyUpdate': 'Arrived'});
          _playStageSound(2);
          await _queueArkeselSms(b, 2);
          _toast('Nurse has arrived at your home');
          continue;
        }
        final msg = 'Nurse is ${_stageFor(dist)} - on the way to you';
        if ((b['proximityMessage'] ?? '') != msg) {
          await _updateAll(b, {'proximityMessage': msg, 'proximityEta': 'About $etaMin min away', 'nurseDistanceMeters': dist, 'journeyUpdate': _stageFor(dist)});
        }
      }
    } catch (_) {} finally { _journeyChecking = false; }
  }

  void _openNotifications() {
    showModalBottomSheet(context: context, backgroundColor: cardBg, shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))), builder: (_) => Padding(padding: const EdgeInsets.all(16), child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('Notifications', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18)), const SizedBox(height: 12), if (bookings.isEmpty) const Text('No notifications yet.', style: TextStyle(color: Colors.white70)), ...bookings.take(10).map((b) => ListTile(title: Text('${_key(b)} - ${b['nurseName'] ?? ''}', style: const TextStyle(color: Colors.white)), subtitle: Text('Status: ${_status(b)}', style: const TextStyle(color: Colors.white70))))])));
  }

  void _openSettings() {
    try { Navigator.pushNamed(context, '/client-settings'); } catch (_) { try { Navigator.pushNamed(context, '/nurse-settings'); } catch (_) { _toast('Settings - add route /client-settings in main.dart'); } }
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  // ===== SAVE PRIVATELY AT RTDB - EVERY BUTTON / CONFIRM =====
  Future<void> _updateAll(Map b, Map<String, dynamic> payload) async {
    final id = _key(b);
    if (id.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    payload['lastChangedBy'] = 'client';
    payload['lastChangedAt'] = now;
    payload['updatedAt'] = now;

    final nurseId = (b['nurseId'] ?? '').toString();
    final db = FirebaseDatabase.instance;

    // 1. SAVE PRIVATELY AT RTDB - CLIENT PRIVATE
    try {
      for (final k in [...myEmails, ...myUids, ...myPhones]) {
        if (k.isEmpty) continue;
        await db.ref('bookingsByClient/$k/$id').update(payload);
        await db.ref('clientBookings/$k/$id').update(payload);
      }
    } catch (_) {}

    // 2. SAVE PRIVATELY AT RTDB - SELECTED NURSE ONLY
    try {
      if (nurseId.isNotEmpty) {
        await db.ref('bookingsByNurse/$nurseId/$id').update(payload);
        await db.ref('nurseBookings/$nurseId/$id').update(payload);
      }
    } catch (_) {}

    // 3b. SAVE FIRESTORE TOO - My Bookings READS from Firestore, so RTDB-only
    // write was wiped by reload below (Confirm Work Started bug).
    try {
      final fs = FirebaseFirestore.instance;
      await fs.collection('bookings').doc(id).set(payload, SetOptions(merge: true));
      if (nurseId.isNotEmpty) {
        await fs.collection('bookingsByNurse').doc(nurseId).collection('bookings').doc(id).set(payload, SetOptions(merge: true));
        await fs.collection('job_offers').doc(nurseId).collection('offers').doc(id).set(payload, SetOptions(merge: true));
      }
      for (final k in [...myEmails, ...myUids]) {
        if (k.isEmpty) continue;
        await fs.collection('bookingsByClient').doc(k).collection('bookings').doc(id).set(payload, SetOptions(merge: true));
      }
    } catch (_) {}

    // 3a. CENTRAL NODE - server onBookingChanged watches ONLY bookings/{id}.
    // Without this, client steps (Cash Paid, Rating) NEVER fired the server,
    // so the nurse's closed app NEVER rang for steps 6 and 7.
    try { await db.ref('bookings/$id').update(payload); } catch (_) {}

    // 3a. BACKGROUND ALERT - push + Arkesel SMS to the NURSE via pushQueue.
    await _queueStepAlert(b, payload['status']?.toString() ?? _status(b), rated: payload['rated'] == true);

    // 3. SAVE RTDB CEO - PROGRESS + NOTIFICATION
    try {
      await db.ref('ceoBookings/$id').update(payload);
      await db.ref('ceoNotifications/$id').update({
        'bookingId': id, 'status': payload['status'],
        'message': 'Booking $id -> ${payload['status']}', 'seen': false, 'updatedAt': now,
      });
    } catch (_) {}

    final idx = bookings.indexWhere((e) => _key(e) == id);
    if (idx >= 0) {
      setState(() {
        bookings[idx].addAll(payload);
      });
    }
    await _loadAllFromFirestoreNurse(silent: true);
  }

  static const Map<String, String> _stepTitles = {
    'accepted': 'Nurse accepted your booking', 'on_the_way': 'Nurse is on the way',
    'arrived': 'Nurse has arrived', 'in_progress': 'Nurse says work started',
    'work_done_by_nurse': 'Nurse says work done', 'client_confirmed_finished': 'Client confirmed work done',
    'cash_confirmed': 'Cash confirmed', 'cancel_requested': 'Cancel requested', 'rejected': 'Booking rejected',
  };
  Future<void> _queueStepAlert(Map b, String status, {bool rated = false}) async {
    if (status == 'completed' && !rated) return;
    if (!{'cash_confirmed', 'completed'}.contains(status)) return;
    final toUid = (b['nurseId'] ?? '').toString();
    final toPhone = (b['nursePhone'] ?? b['nurse_phone'] ?? b['phone'] ?? '').toString();
    if (toUid.isEmpty && toPhone.isEmpty) return;
    try {
      await FirebaseDatabase.instance.ref('pushQueue/${_key(b)}_$status').set({
        'bookingId': _key(b), 'status': status, 'toUid': toUid, 'toPhone': toPhone,
        'title': _stepTitles[status] ?? 'Booking update',
        'body': '${_stepTitles[status] ?? 'Booking update'} - ${_key(b)}. Open Love Care Global.',
        'from': 'client', 'createdAt': DateTime.now().millisecondsSinceEpoch, 'sent': false,
      });
    } catch (_) {}
  }

  Future<void> _unlockNurse(String nurseId) async {
    if (nurseId.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      await FirebaseDatabase.instance.ref('nurses/$nurseId').update({
        'status': 'available', 'availability': 'available', 'isBusy': false, 'updatedAt': now,
      });
      await FirebaseDatabase.instance.ref('onlineNurses/$nurseId').update({'status': 'available', 'isBusy': false});
    } catch (_) {}
  }

  // ===== CLIENT ACTIONS - ALL KEPT =====
  // CLIENT CONFIRMS WORK STARTED - this second confirmation starts the timer.
  Future<void> _confirmWorkStarted(Map b) async {
    if (_nurseStartedAt(b) <= 0) {
      _toast('Wait - nurse must tap Start Work first');
      return;
    }
    if (_isWorkStartConfirmed(b)) {
      _toast('Work already started - timer is running');
      return;
    }
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Confirm Work Started?'),
      content: const Text('Confirm nurse has started work? Timer starts now.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not Yet')),
        ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Work Started')),
      ],
    ));
    if (ok != true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateAll(b, {'status': 'in_progress', 'clientConfirmedWorkStart': true, 'clientConfirmedWorkStartAt': now, 'workStartConfirmedByBoth': true, 'workStartConfirmedAt': now});
    _toast('Confirmed - Timer started now');
  }

  Future<void> _confirmFinished(Map b) async {
    if (_status(b) == 'pending') {
      _toast('Wait - nurse must accept and do work first');
      return;
    }
    if (!_timerStarted(b)) {
      _toast(_workStartWaitingText(b));
      return;
    }
    if (!_timerDone(b)) {
      _toast('Timer never finish yet - ${_remainingText(b)}');
      return;
    }
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Confirm Finished?'),
      content: const Text('Confirm nurse finished work well?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not Yet')),
        ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Confirm')),
      ],
    ));
    if (ok != true) return;
    await _updateAll(b, {'status': 'client_confirmed_finished', 'clientConfirmedFinished': true});
    _toast('Confirmed - Please pay cash to nurse');
  }

  Future<void> _confirmCashPaid(Map b) async {
    if (_status(b) == 'pending') {
      _toast('Wait - nurse must accept and do work first');
      return;
    }
    if (!_timerStarted(b)) {
      _toast(_workStartWaitingText(b));
      return;
    }
    if (!_timerDone(b)) {
      _toast('Timer never finish yet - ${_remainingText(b)}');
      return;
    }
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Confirm Cash Paid?'),
      content: Text('Confirm you paid nurse CASH: ${_money(b, _nurseCash(b))}'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not Yet')),
        ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Cash Paid')),
      ],
    ));
    if (confirm != true) return;
    await _updateAll(b, {'status': 'cash_confirmed', 'cashPaidToNurse': true, 'cashConfirmedByClient': true});
    _toast('Cash confirmed - Nurse go confirm e receive am');
  }

  Future<void> _requestCancel(Map b) async {
    final s = _status(b);
    if (!_timerStarted(b) && s == 'pending') {
      final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
        title: const Text('Cancel Booking?'),
        content: const Text('Cancel this booking? Go to CEO for refund.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Cancel')),
        ],
      ));
      if (ok != true) return;
      await _updateAll(b, {'status': 'cancel_requested', 'cancelRequestedBy': 'client', 'cancelRequestedAt': DateTime.now().millisecondsSinceEpoch, 'cancelReason': 'client_request'});
      _toast('Cancel requested - Waiting Nurse agree + CEO approve');
      return;
    }
    final ok2 = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Request Cancel?'),
      content: Text('Timer dey run - ${_remainingText(b)}. Cancel need Nurse agree + CEO approve.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
        ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Request Cancel')),
      ],
    ));
    if (ok2 != true) return;
    await _updateAll(b, {'status': 'cancel_requested', 'cancelRequestedBy': 'client', 'cancelRequestedAt': DateTime.now().millisecondsSinceEpoch, 'cancelReason': 'client_request'});
    _toast('Cancel requested - Waiting Nurse agree + CEO approve');
  }

  Future<void> _agreeNurseCancel(Map b) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Agree to Cancel?'),
      content: const Text('Nurse want cancel. You agree? Go to CEO for final approve.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
        ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Agree')),
      ],
    ));
    if (ok != true) return;
    await _updateAll(b, {'status': 'cancel_pending_ceo', 'clientAgreedCancel': true, 'cancelAgreedAt': DateTime.now().millisecondsSinceEpoch});
    _toast('You agree - Waiting CEO approve');
  }

  Future<void> _rejectCancelRequest(Map b) async {
    await _updateAll(b, {'status': 'in_progress', 'cancelRequestedBy': '', 'cancelRejectedBy': 'client'});
    _toast('You reject cancel - Work continue, timer still dey run');
  }

  Future<void> _trackNurse(Map b) async {
    if (!_canTrack(b)) {
      showDialog(context: context, builder: (_) => AlertDialog(
        title: const Text('Tracking Locked'),
        content: const Text('Waiting for nurse to accept. Tracking go unlock after nurse accepts.'),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
      ));
      return;
    }
    Navigator.push(context, MaterialPageRoute(builder: (_) => NurseComingTrackingPage(bookingId: _key(b))));
  }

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
    final res = await showDialog<bool>(context: context, builder: (_) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: Text('Rate ${b['nurseName'] ?? 'Nurse'}'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: List.generate(5, (i) => IconButton(
            icon: Icon(i < stars ? Icons.star : Icons.star_border, color: Colors.amber, size: 32),
            onPressed: () => setS(() => stars = i + 1),
          ))),
          TextField(controller: c, decoration: const InputDecoration(labelText: 'Comment (optional)'), maxLines: 2),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Submit Rating')),
        ],
      ),
    ));
    if (res != true) return;
    final id = _key(b);
    final nurseId = (b['nurseId'] ?? '').toString();
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      await FirebaseDatabase.instance.ref('nurseRatings/$nurseId/$id').set({
        'bookingId': id, 'nurseId': nurseId, 'clientName': myName ?? '',
        'rating': stars, 'comment': c.text.trim(), 'time': now, 'createdAt': now,
      });
    } catch (_) {}
    await _updateAll(b, {'rated': true, 'rating': stars, 'ratingComment': c.text.trim(), 'ratedAt': now, 'status': 'completed'});
    try {
      final allSnap = await FirebaseDatabase.instance.ref('nurseRatings/$nurseId').get();
      double sum = 0; int count = 0;
      if (allSnap.exists && allSnap.value is Map) {
        (allSnap.value as Map).forEach((_, rv) {
          if (rv is Map) {
            final r = double.tryParse('${rv['rating'] ?? 0}') ?? 0;
            if (r > 0) { sum += r; count++; }
          }
        });
      }
      if (count > 0) {
        final avg = sum / count;
        await FirebaseDatabase.instance.ref('nurses/$nurseId').update({'ratingAvg': avg, 'rating': avg, 'averageRating': avg, 'ratingCount': count});
        await FirebaseDatabase.instance.ref('onlineNurses/$nurseId').update({'ratingAvg': avg, 'rating': avg, 'averageRating': avg, 'ratingCount': count});
      }
    } catch (_) {}
    await _unlockNurse(nurseId);
    _toast('Thank you - Nurse now Available again');
  }

  // ===== UI - SAME DESIGN AS NURSE DASHBOARD =====
  // 7 BALLS: 0 Pending, 1 Accepted, 2 Arrived, 3 Start Work (GREEN ONLY after
  // CLIENT confirms - nurse tapping Start Work alone = ORANGE pending, timer
  // still waits for client confirm), 4 Work Done,
  // 5 Cash Paid (NO Client OK ball)
  int _step(Map b) {
    final s = _status(b);
    if (s == 'pending') return 0;
    if (s == 'accepted') return 1;
    if (s == 'on_the_way') return 1;
    if (s == 'arrived') return 2;
    if (['in_progress', 'close'].contains(s)) return _nurseStartedAt(b) > 0 ? 3 : 2;
    if (s == 'work_done_by_nurse') return 4;
    if (s == 'client_confirmed_finished') return 5;
    if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s)) return 6;
    return 0;
  }

  String _label(Map b) {
    final s = _status(b);
    if (s == 'pending') return 'PENDING';
    if (s == 'accepted') return 'ACCEPTED';
    if (['on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) return 'IN PROGRESS';
    if (s == 'work_done_by_nurse') return 'WORK DONE - CONFIRM';
    if (s == 'client_confirmed_finished') return 'YOU CONFIRMED';
    if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s)) return _isRated(b) ? 'COMPLETED - RATED' : 'COMPLETED - RATE NURSE';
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
    if (['accepted', 'on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) return Colors.blue;
    if (s == 'work_done_by_nurse') return Colors.blue;
    if (['cash_confirmed', 'completed'].contains(s)) return Colors.green;
    if (['rejected_by_nurse', 'cancelled', 'cancelled_by_client'].contains(s)) return Colors.red;
    if (s == 'cancel_requested' || s == 'cancel_pending_ceo') return Colors.purple;
    if (s.startsWith('refund')) return Colors.purple;
    return Colors.grey;
  }

  // FIX: Start Work ball has 3 states, not 2.
  // done = client confirmed (green check). pending = nurse tapped Start Work
  // but client has NOT confirmed yet (orange hourglass, NOT green).
  // Before this fix, status 'in_progress' alone made the ball green, so it
  // looked confirmed while the text correctly said "Waiting for you to confirm".
  Widget _timelineDot(bool done, {bool pending = false}) {
    return Container(
      width: 26, height: 26,
      decoration: BoxDecoration(shape: BoxShape.circle, color: done ? Colors.green : (pending ? Colors.amber : Colors.transparent), border: Border.all(color: pending ? Colors.amber : Colors.white, width: 2)),
      child: done ? const Icon(Icons.check, size: 16, color: Colors.white) : (pending ? const Icon(Icons.hourglass_top, size: 16, color: Colors.white) : null),
    );
  }

  Widget _timelineItem(String label, bool done, {bool pending = false}) {
    return Column(children: [
      _timelineDot(done, pending: pending),
      const SizedBox(height: 4),
      Text(label, textAlign: TextAlign.center, style: TextStyle(color: done ? Colors.greenAccent : (pending ? Colors.yellowAccent : Colors.white70), fontSize: 9, fontWeight: (done || pending) ? FontWeight.bold : FontWeight.normal)),
    ]);
  }

  // ===== UBER JOURNEY BANNER - INSIDE CARD =====
  Widget _uberBanner(Map b) {
    final s = _status(b);
    if (!['accepted', 'on_the_way', 'arrived'].contains(s)) return const SizedBox.shrink();
    // Show only if nurse don start journey or is on the way
    final hasJourney = b['proximityMessage'] != null || b['proximityEta'] != null || b['nurseDistanceMeters'] != null || s == 'arrived';
    if (!hasJourney && s == 'accepted') {
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: Colors.blue, borderRadius: BorderRadius.circular(10)),
        child: const Row(children: [
          Icon(Icons.check_circle, color: Colors.white, size: 22),
          SizedBox(width: 8),
          Expanded(child: Text('Nurse accepted - Waiting for nurse to start journey', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14))),
        ]),
      );
    }
    if (!hasJourney) return const SizedBox.shrink();
    final isArrived = s == 'arrived';
    final msg = isArrived ? 'Nurse has arrived' : (b['proximityMessage'] ?? 'Nurse is on the way to you');
    final eta = isArrived ? 'Your nurse is at your home now' : (b['proximityEta'] ?? b['journeyUpdate'] ?? '');
    final dist = _num(b['nurseDistanceMeters']);
    final progress = dist > 0 ? ((5000 - dist) / 5000).clamp(0.0, 1.0) : (isArrived ? 1.0 : 0.0);

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: isArrived ? Colors.green : Colors.blue, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Icon(isArrived ? Icons.check_circle : Icons.location_on, color: Colors.white, size: 22),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(msg, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14)),
            const SizedBox(height: 2),
            Text(eta, style: const TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: progress,
              backgroundColor: Colors.white30,
              valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
            ),
            if (b['journeyUpdate'] != null && !isArrived)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Journey: ${b['journeyUpdate']}', style: const TextStyle(color: Colors.white70, fontSize: 10)),
              ),
          ]),
        ),
        const SizedBox(width: 8),
        Icon(isArrived ? Icons.home : Icons.directions_car, color: Colors.white, size: 22),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pending = bookings.where((b) => _status(b) == 'pending').length;
    final active = bookings.where((b) => ['accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed', 'cancel_requested', 'cancel_pending_ceo'].contains(_status(b))).length;
    final completed = bookings.where((b) => ['completed', 'cash_received_by_nurse'].contains(_status(b))).length;

    double toPayCash = 0;
    for (final b in bookings) {
      final s = _status(b);
      if (['work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed'].contains(s)) {
        toPayCash += _nurseCash(b);
      }
    }
    if (toPayCash == 0) {
      for (final b in bookings) {
        final s = _status(b);
        if (['accepted', 'on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) {
          toPayCash += _nurseCash(b);
        }
      }
    }
    double paidCash = 0;
    for (final b in bookings) {
      final s = _status(b);
      if (['cash_received_by_nurse', 'completed'].contains(s)) paidCash += _nurseCash(b);
    }

    final myList = bookings.where((b) {
      final s = _status(b);
      return !['completed', 'cash_received_by_nurse', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'refund_paid'].contains(s);
    }).toList();
    final history = bookings.where((b) {
      final s = _status(b);
      return ['completed', 'cash_received_by_nurse', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'refund_paid'].contains(s);
    }).toList();
    final showList = _tab == 'My Bookings' ? myList : history;

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: darkBg,
      drawer: Drawer(backgroundColor: darkBg, child: ListView(children: [
        DrawerHeader(decoration: BoxDecoration(color: darkPink), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [const Icon(Icons.person, color: Colors.white, size: 40), const SizedBox(height: 8), Text(myName ?? 'Client', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), Text(myEmails.isNotEmpty ? myEmails.first : '', style: const TextStyle(color: Colors.white70))])),
        ListTile(leading: const Icon(Icons.book, color: Colors.white), title: const Text('Book a Nurse', style: TextStyle(color: Colors.white)), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/book-nurse'); }),
        ListTile(leading: const Icon(Icons.list_alt, color: Colors.white), title: const Text('My Bookings', style: TextStyle(color: Colors.white)), onTap: () { Navigator.pop(context); _toast('You are on My Bookings'); }),
        ListTile(leading: const Icon(Icons.settings, color: Colors.white), title: const Text('Settings', style: TextStyle(color: Colors.white)), onTap: () { Navigator.pop(context); _openSettings(); }),
        ListTile(leading: const Icon(Icons.notifications, color: Colors.white), title: const Text('Notifications', style: TextStyle(color: Colors.white)), onTap: () { Navigator.pop(context); _openNotifications(); }),
        const Divider(color: Colors.white24),
        ListTile(leading: const Icon(Icons.logout, color: Colors.white), title: const Text('Logout', style: TextStyle(color: Colors.white)), onTap: () async { Navigator.pop(context); await FirebaseAuth.instance.signOut(); if (mounted) Navigator.pushNamedAndRemoveUntil(context, '/login', (r) => false); }),
      ])),
      appBar: AppBar(
        backgroundColor: darkPink, foregroundColor: Colors.white,
        leading: IconButton(icon: const Icon(Icons.menu), onPressed: () => _scaffoldKey.currentState?.openDrawer()),
        title: const Text('My Bookings'),
        actions: [
          IconButton(icon: const Icon(Icons.settings), onPressed: _openSettings),
          IconButton(icon: const Icon(Icons.notifications), onPressed: _openNotifications),
        ],
      ),
      body: isLoading
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : RefreshIndicator(
              onRefresh: () => _loadAllFromFirestoreNurse(),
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
                    Expanded(child: _moneyCard('To Pay Cash (Active)', toPayCash, 'Cash to nurse, NOT CEO', Colors.yellow)),
                    const SizedBox(width: 10),
                    Expanded(child: _moneyCard('Cash Paid', paidCash, 'Cash already paid', Colors.green)),
                  ]),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () => Navigator.pushNamed(context, '/book-nurse'),
                      style: ElevatedButton.styleFrom(backgroundColor: yellowBtn, padding: const EdgeInsets.all(14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                      child: const Text('Book Another Nurse', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 16)),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(color: Colors.white.withOpacity(0.15), borderRadius: BorderRadius.circular(10)),
                    child: Row(children: [
                      Expanded(child: _tabBtn('My Bookings (${myList.length})', _tab == 'My Bookings')),
                      Expanded(child: _tabBtn('History (${history.length})', _tab == 'History')),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  if (showList.isEmpty)
                    const Padding(padding: EdgeInsets.all(20), child: Text('No bookings yet. Book a nurse - only YOUR bookings show here.', style: TextStyle(color: Colors.white70), textAlign: TextAlign.center)),
                  ...showList.map((b) => _card(b)),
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

  Widget _card(Map b) {
    final s = _status(b);
    final id = _key(b);
    final step = _step(b);
    final timerRunning = _timerRunning(b);
    final cancelByNurse = (b['cancelRequestedBy'] ?? '') == 'nurse';
    final cancelByClient = (b['cancelRequestedBy'] ?? '') == 'client';
    final cash = _nurseCash(b);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: cardBg, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.white.withOpacity(0.15))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text('$id - ${b['nurseName'] ?? 'Nurse'}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16))),
          const SizedBox(width: 8),
          Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5), decoration: BoxDecoration(color: _labelColor(b), borderRadius: BorderRadius.circular(12)), child: Text(_label(b), style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold))),
        ]),
        const SizedBox(height: 6),
        Text('Service: ${b['serviceType'] ?? 'Daily'}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
        Text('Location: ${b['patientLocation'] ?? ''}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
        Text('Nurse: ${b['nurseName'] ?? ''}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
        // PATCHED: Phone hidden until successful. After success, show number + Call button below.
        if (_isSuccessfulBooking(b) && _nursePhone(b).isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('Nurse Phone: ${_nursePhone(b)}', style: const TextStyle(color: Colors.greenAccent, fontSize: 12, fontWeight: FontWeight.bold)),
          ),
        if (!_isSuccessfulBooking(b))
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('Nurse phone will show after successful booking', style: TextStyle(color: Colors.white38, fontSize: 11)),
          ),
        const SizedBox(height: 12),
        // ===== UBER BANNER - INSIDE CARD =====
        _uberBanner(b),
        // 6 BALLS: Pending, Accepted, Arrived, Start Work, Work Done, Cash Paid.
        // NO Client OK ball - client confirming work done turns Work Done GREEN.
        // Start Work: YELLOW while nurse says started, client not confirmed.
        // Work Done: YELLOW while nurse says done, client not confirmed.
        // Cash Paid: YELLOW while client says paid, nurse not confirmed receipt.
        Row(children: [
          Expanded(child: _timelineItem('Pending', step >= 0)),
          Expanded(child: _timelineItem('Accepted', step >= 1)),
          Expanded(child: _timelineItem('Arrived', step >= 2)),
          Expanded(child: _timelineItem('Start Work', _isWorkStartConfirmed(b), pending: _nurseStartedAt(b) > 0 && !_isWorkStartConfirmed(b))),
          Expanded(child: _timelineItem('Work Done', _isWorkDoneConfirmed(b), pending: _status(b) == 'work_done_by_nurse' && !_isWorkDoneConfirmed(b))),
          Expanded(child: _timelineItem('Cash Paid', _isCashReceived(b), pending: _isCashPending(b))),
        ]),
        const SizedBox(height: 12),
        Container(
          width: double.infinity, padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: Colors.black.withOpacity(0.35), borderRadius: BorderRadius.circular(8)),
          child: Row(children: [
            const Icon(Icons.account_balance_wallet, color: Colors.yellow, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text('To Pay CASH to nurse: GHS ${cash.toStringAsFixed(2)}', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13))),
          ]),
        ),
        if (_timerStarted(b))
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(timerRunning ? 'WORKING - ${_remainingText(b)} - Nurse LOCKED' : 'TIME REACHED - Work Done now open', style: const TextStyle(color: Colors.orange, fontSize: 11, fontWeight: FontWeight.bold))),
        if (!_timerStarted(b) && _nurseStartedAt(b) > 0)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(_workStartWaitingText(b), style: const TextStyle(color: Colors.orange, fontSize: 11, fontWeight: FontWeight.bold))),
        if (b['arrivedBy'] == 'system_auto')
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('System marked Arrived automatically - Nurse reached your home', style: TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.bold))),
        if (b['startWorkBy'] == 'system_auto')
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('System auto-started work - Nurse stayed 2 mins at your home', style: TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.bold))),
        if (s == 'cancel_requested')
          Padding(padding: const EdgeInsets.only(top: 8), child: Container(width: double.infinity, padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: Colors.purple.shade50, borderRadius: BorderRadius.circular(8)), child: Text(cancelByNurse ? 'Nurse want cancel - Agree or Reject? Waiting CEO after you agree.' : cancelByClient ? 'You requested cancel - Waiting Nurse agree + CEO approve.' : 'Cancel requested - Waiting agreement + CEO.', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.purple)))),
        if (s == 'cancel_pending_ceo')
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('Both agree - Waiting CEO final approve', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.purple))),
        if (s == 'work_done_by_nurse')
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('Nurse says work done - Confirm if true + pay cash', style: TextStyle(color: Colors.orange, fontSize: 12))),
        if (s == 'cash_received_by_nurse')
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('Cash received by nurse - Please rate nurse', style: TextStyle(color: Colors.green, fontSize: 12))),
        const SizedBox(height: 10),
        if (s == 'pending') SizedBox(width: double.infinity, child: OutlinedButton(onPressed: () => _requestCancel(b), style: OutlinedButton.styleFrom(foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)), child: const Text('Cancel Booking'))),
        if (['accepted', 'on_the_way', 'arrived'].contains(s)) Row(children: [
          Expanded(child: ElevatedButton(onPressed: () => _trackNurse(b), child: const Text('Track Nurse'))),
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton(onPressed: () => _requestCancel(b), style: OutlinedButton.styleFrom(foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)), child: const Text('Request Cancel'))),
        ]),
        if (s == 'in_progress' && _nurseStartedAt(b) > 0 && !_isWorkStartConfirmed(b)) Column(children: [
          SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _confirmWorkStarted(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Confirm Work Started - Start Timer', style: TextStyle(color: Colors.white)))),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _trackNurse(b), child: const Text('Track Nurse'))),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: OutlinedButton(onPressed: () => _requestCancel(b), style: OutlinedButton.styleFrom(foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)), child: const Text('Request Cancel (Need Nurse + CEO)'))),
        ]),
        if (s == 'in_progress' && !(_nurseStartedAt(b) > 0 && !_isWorkStartConfirmed(b))) Column(children: [
          SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _trackNurse(b), child: const Text('Track Nurse'))),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: OutlinedButton(onPressed: () => _requestCancel(b), style: OutlinedButton.styleFrom(foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)), child: const Text('Request Cancel (Need Nurse + CEO)'))),
        ]),
        if (s == 'work_done_by_nurse') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _confirmFinished(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Confirm Work Finished', style: TextStyle(color: Colors.white)))),
        if (s == 'client_confirmed_finished') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _confirmCashPaid(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Confirm Cash Paid to Nurse', style: TextStyle(color: Colors.white)))),
        if (s == 'cancel_requested' && cancelByNurse) Row(children: [
          Expanded(child: ElevatedButton(onPressed: () => _agreeNurseCancel(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.purple), child: const Text('Agree Cancel', style: TextStyle(color: Colors.white)))),
          const SizedBox(width: 8),
          Expanded(child: ElevatedButton(onPressed: () => _rejectCancelRequest(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Reject - Continue', style: TextStyle(color: Colors.white)))),
        ]),
        if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s) && !_isRated(b)) SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _rateNurse(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.amber), child: const Text('Rate Nurse', style: TextStyle(color: Colors.black)))),
        // PATCHED: Call Nurse - ONLY after successful booking, ONLY this booking's nurse.
        if (_isSuccessfulBooking(b) && _nursePhone(b).isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () => _callNurse(b),
                icon: const Icon(Icons.call, color: Colors.white, size: 18),
                label: const Text('Call Nurse', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.green, padding: const EdgeInsets.all(14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
              ),
            ),
          ),
        if (_isRated(b)) Row(children: [
          const Icon(Icons.star, color: Colors.amber, size: 16),
          const SizedBox(width: 4),
          Text('You rated ${_myRating(b).toStringAsFixed(0)} / 5', style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ]),
        if (s == 'rejected_by_nurse') Row(children: [
          Expanded(child: ElevatedButton(onPressed: () => _requestCancel(b), child: const Text('Request Refund', style: TextStyle(fontSize: 12)))),
          const SizedBox(width: 8),
          Expanded(child: ElevatedButton(onPressed: () => Navigator.pushNamed(context, '/book-nurse'), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Book Another', style: TextStyle(fontSize: 12)))),
        ]),
      ]),
    );
  }
}


class _TrackNurseScreen extends StatefulWidget {
  final Map<String, dynamic> booking;
  const _TrackNurseScreen({required this.booking});
  @override
  State<_TrackNurseScreen> createState() => _TrackNurseScreenState();
}

class _TrackNurseScreenState extends State<_TrackNurseScreen> {
  GoogleMapController? _ctrl;
  StreamSubscription<DatabaseEvent>? _nurseSub;
  StreamSubscription<DatabaseEvent>? _bookSub;
  double? _nLat, _nLng;
  String _status = 'on_the_way';
  String _msg = 'Nurse is on the way to you';
  double _dist = 0;
  String _nurseName = '';
  String _nursePhoto = '';

  double _num(dynamic x) => x is num ? x.toDouble() : double.tryParse(x?.toString() ?? '') ?? 0;
  double _haversine(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * math.pi / 180;
    final dLon = (lon2 - lon1) * math.pi / 180;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) + math.cos(lat1 * math.pi / 180) * math.cos(lat2 * math.pi / 180) * math.sin(dLon / 2) * math.sin(dLon / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  @override
  void initState() {
    super.initState();
    _status = (widget.booking['status'] ?? 'on_the_way').toString();
    _nurseName = (widget.booking['nurseName'] ?? 'Nurse').toString();
    final nid = (widget.booking['nurseId'] ?? '').toString();
    if (nid.isNotEmpty) {
      _nurseSub = FirebaseDatabase.instance.ref('nurses/$nid').onValue.listen((e) {
        if (e.snapshot.value is! Map) return;
        final n = Map<String, dynamic>.from(e.snapshot.value as Map);
        final la = _num(n['lat'] ?? n['latitude']);
        final lo = _num(n['lng'] ?? n['longitude']);
        if (la == 0 || lo == 0) return;
        _nursePhoto = (n['photo'] ?? n['photoURL'] ?? '').toString();
        final pLat = _num(widget.booking['patientLat'] ?? widget.booking['patientLatitude']);
        final pLng = _num(widget.booking['patientLng'] ?? widget.booking['patientLongitude']);
        final d = pLat == 0 ? 0.0 : _haversine(pLat, pLng, la, lo);
        if (!mounted) return;
        setState(() { _nLat = la; _nLng = lo; _dist = d; if (d > 0 && d <= 100) _status = 'arrived'; if (d > 100) _msg = d <= 200 ? 'Nurse is 200m away' : d <= 500 ? 'Nurse is 500m away' : d <= 1000 ? 'Nurse is 1km away' : d <= 2000 ? 'Nurse is 2km away' : 'Nurse is on the way to you'; else if (d <= 100) _msg = 'Nurse has arrived'; });
        if (_ctrl != null) _ctrl!.animateCamera(CameraUpdate.newLatLng(LatLng(la, lo)));
      });
      _bookSub = FirebaseDatabase.instance.ref('bookingsByNurse/$nid/${widget.booking['bookingId'] ?? widget.booking['key'] ?? ''}').onValue.listen((e) {
        if (e.snapshot.value is! Map) return;
        final b = Map<String, dynamic>.from(e.snapshot.value as Map);
        if (!mounted) return;
        setState(() { _status = (b['status'] ?? _status).toString(); if ((b['proximityMessage'] ?? '').toString().isNotEmpty) _msg = b['proximityMessage'].toString(); });
      });
    }
  }

  @override
  void dispose() { _nurseSub?.cancel(); _bookSub?.cancel(); _ctrl?.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final pLat = _num(widget.booking['patientLat'] ?? widget.booking['patientLatitude']);
    final pLng = _num(widget.booking['patientLng'] ?? widget.booking['patientLongitude']);
    final eta = (_dist / 1000 / 30 * 60).ceil();
    final Set<Marker> markers = {};
    if (_nLat != null && _nLng != null) markers.add(Marker(markerId: const MarkerId('nurse'), position: LatLng(_nLat!, _nLng!), infoWindow: InfoWindow(title: _nurseName, snippet: _msg)));
    if (pLat != 0 && pLng != 0) markers.add(Marker(markerId: const MarkerId('patient'), position: LatLng(pLat, pLng), infoWindow: const InfoWindow(title: 'Your Home'), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed)));
    return Scaffold(
      appBar: AppBar(title: Text('Track $_nurseName'), backgroundColor: const Color(0xFF8E0038), foregroundColor: Colors.white),
      body: Stack(children: [
        GoogleMap(initialCameraPosition: CameraPosition(target: LatLng(_nLat ?? pLat, _nLng ?? pLng), zoom: 14), markers: markers, myLocationEnabled: true, onMapCreated: (c) => _ctrl = c),
        Positioned(left: 12, right: 12, bottom: 16, child: Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: Colors.black.withOpacity(0.85), borderRadius: BorderRadius.circular(14)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [CircleAvatar(backgroundImage: _nursePhoto.isNotEmpty ? NetworkImage(_nursePhoto) : null, child: _nursePhoto.isEmpty ? const Icon(Icons.person, color: Colors.white) : null), const SizedBox(width: 10), Expanded(child: Text(_nurseName, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))), Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5), decoration: BoxDecoration(color: _status == 'arrived' ? Colors.green : Colors.blue, borderRadius: BorderRadius.circular(12)), child: Text(_status.toUpperCase(), style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)))]),
          const SizedBox(height: 8),
          Text(_msg, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text(_dist > 0 ? '${(_dist / 1000).toStringAsFixed(2)} km away - About $eta min' : 'Waiting for nurse location...', style: const TextStyle(color: Colors.white70)),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: _dist > 0 ? ((5000 - _dist) / 5000).clamp(0.0, 1.0) : 0, backgroundColor: Colors.white30, valueColor: const AlwaysStoppedAnimation<Color>(Colors.white)),
        ]))),
      ]),
    );
  }
}
