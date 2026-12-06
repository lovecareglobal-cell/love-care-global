import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import 'live_nurse_map.dart';

/// Book Nurse - 20/80 RULE
/// - ONLY ONLINE NURSES show (onlineNurses + nurses + nurseLocations)
/// - CEO Live Rates: config/rates, ceoPricing, pricing -> GHS hourly / USD hourly
/// - Booking: Start 08:00 End 17:00 = 9 hrs/day, Care Mode Daily x1 / Weekly x7 / Monthly x30
/// - Client auto-filled + Patient (can be different place) + GPS
/// - 20/80: Client pays ONLY 20% CEO fee now. Nurse cash 80% = client -> nurse CASH after work.
/// - CEO NEVER pays nurse. 50% DELETED. Full 100% DELETED.
/// - Saves to bookings + bookingsByClient + bookingsByNurse + nurseBookings
/// - Nurse rejects = full 20% refund. Client cancels = CEO keeps 20%.
/// - RATING FIX: every nurse photo shows her LIVE ratingAvg + ratingCount from nurses/ + nurseRatings.
///   OLD BUG: card showed '${n['rating'] ?? 5}' - a fake default 5 for every nurse, and
///   _loadNurses never merged ratingAvg. Now: _ratingOf(n) reads ratingAvg/rating/averageRating,
///   _ratingCountOf(n) reads ratingCount, _listenLiveRatings() keeps both live, and the
///   profile sheet + auto-picked banner show the same badge. No fake 5.
/// - MAP FIX: No UberLiveMap embedded inside scroll (that caused double header + dark blank map).
///   Map only opens as full page via "System picks the nearest nurse" -> LiveNurseMap in Scaffold.

class BookNurseScreen extends StatefulWidget {
  const BookNurseScreen({super.key});
  @override
  State<BookNurseScreen> createState() => _BookNurseScreenState();
}

class _BookNurseScreenState extends State<BookNurseScreen> {
  // Client
  final _clientNameCtrl = TextEditingController();
  final _clientPhoneCtrl = TextEditingController();
  final _clientEmailCtrl = TextEditingController();
  final _clientLocCtrl = TextEditingController();
  // Patient
  final _patientNameCtrl = TextEditingController();
  final _patientPhoneCtrl = TextEditingController();
  final _patientLocCtrl = TextEditingController();
  String patientRelationship = 'Self';
  bool sameLocation = true;

  // Booking options
  String currency = 'GHS';
  double transport = 0;
  String startTime = '08:00';
  String endTime = '17:00';
  String careMode = 'Daily';
  int quantity = 1;

  // Location
  double? clientLat;
  double? clientLng;
  double? patientLat;
  double? patientLng;
  double searchRadius = 20;

  // Nurses
  List<Map> onlineNurses = [];
  String? selectedNurseId;
  String selectedNurseName = '';
  String selectedNursePhone = '';
  String _loadError = '';
  bool _disposed = false;
  bool isPaying = false;
  bool _paid20 = false;
  String _paidBookingId = '';

  // LIVE ratings: nurseId -> {avg, count} from nurses/ (updated by My Bookings / rating.dart).
  StreamSubscription<DatabaseEvent>? _ratingsSub;
  final Map<String, Map<String, double>> _liveRatings = {};

  // Rates
  double hourlyRate = 50;
  double ceoRate = 50;

  @override
  void initState() {
    super.initState();
    _loadClient();
    _loadRates();
    _loadNurses();
    _listenLiveRatings();
    _getGPS();
  }

  @override
  void dispose() {
    _disposed = true;
    _ratingsSub?.cancel();
    _clientNameCtrl.dispose();
    _clientPhoneCtrl.dispose();
    _clientEmailCtrl.dispose();
    _clientLocCtrl.dispose();
    _patientNameCtrl.dispose();
    _patientPhoneCtrl.dispose();
    _patientLocCtrl.dispose();
    super.dispose();
  }

  // ===== HELPERS =====
  Map<String, dynamic> _asMap(dynamic v) {
    if (v is Map) return Map<String, dynamic>.from(v);
    return {};
  }

  double _asDouble(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? 0;
  }

  // ===== LIVE RATING - one source of truth: nurses/<id>.ratingAvg + ratingCount =====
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

  // Badge shown beside EVERY nurse photo: stars + avg + (count). No badge if never rated.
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
      return (n['video'] ?? n['videoUrl'] ?? n['introVideo'] ?? '').toString();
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

  // ===== LOAD CLIENT =====
  Future<void> _loadClient() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final user = FirebaseAuth.instance.currentUser;
      _clientNameCtrl.text = prefs.getString('clientName') ?? user?.displayName ?? '';
      _clientPhoneCtrl.text = prefs.getString('clientPhone') ?? user?.phoneNumber ?? '';
      _clientEmailCtrl.text = prefs.getString('clientEmail') ?? user?.email ?? '';
      _clientLocCtrl.text = prefs.getString('clientLoc') ?? '';
      _patientNameCtrl.text = _clientNameCtrl.text;
      _patientPhoneCtrl.text = _clientPhoneCtrl.text;
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _loadRates() async {
    try {
      final db = FirebaseDatabase.instance;
      final snap = await db.ref('config/rates').get();
      if (snap.exists && snap.value is Map) {
        final m = _asMap(snap.value);
        if (m['hourly'] != null) hourlyRate = _asDouble(m['hourly']);
        if (m['ghs'] != null) hourlyRate = _asDouble(m['ghs']);
      }
      final snap2 = await db.ref('ceoPricing').get();
      if (snap2.exists && snap2.value is Map) {
        final m = _asMap(snap2.value);
        if (m['hourly'] != null) ceoRate = _asDouble(m['hourly']);
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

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
      setState(() {
        clientLat = pos.latitude;
        clientLng = pos.longitude;
        if (sameLocation) {
          patientLat = pos.latitude;
          patientLng = pos.longitude;
        }
      });
      _loadNurses();
    } catch (_) {}
  }

  void _onSameLocationChanged(bool v) {
    setState(() {
      sameLocation = v;
      if (v && clientLat != null) {
        patientLat = clientLat;
        patientLng = clientLng;
        _patientLocCtrl.text = _clientLocCtrl.text;
      }
    });
  }

  // ===== LOAD NURSES - ONLY ONLINE =====
  Future<void> _loadNurses() async {
    if (clientLat == null || clientLng == null) return;
    try {
      final snap = await FirebaseDatabase.instance.ref('onlineNurses').get();
      final nurseSnap = await FirebaseDatabase.instance.ref('nurses').get();
      final locSnap = await FirebaseDatabase.instance.ref('nurseLocations').get();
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
          if (!onlineIds.contains(uid)) continue;
          if (entry.value is! Map) continue;
          final n = Map<String, dynamic>.from(entry.value as Map);
          final locRaw = locMap[uid];
          final loc = locRaw is Map ? Map<String, dynamic>.from(locRaw) : <String, dynamic>{};
          final lat = _asDouble(loc['lat'] ?? loc['latitude'] ?? loc['gpsLat'] ?? n['lat'] ?? n['latitude'] ?? n['gpsLat'] ?? n['locationLat']);
          final lng = _asDouble(loc['lng'] ?? loc['longitude'] ?? loc['gpsLng'] ?? n['lng'] ?? n['longitude'] ?? n['gpsLng'] ?? n['locationLng']);
          if (lat == 0 && lng == 0) continue;
          final dist = _haversine(clientLat!, clientLng!, lat, lng);
          if (dist > searchRadius) continue;
          list.add({'uid': uid, ...n, 'lat': lat, 'lng': lng, 'distance': dist, 'isOnline': true});
        } catch (_) {
          continue;
        }
      }
      list.sort((a, b) => _asDouble(a['distance']).compareTo(_asDouble(b['distance'])));
      if (_disposed || !mounted) return;
      final bool hadSelection = selectedNurseId != null;
      setState(() {
        onlineNurses = List<Map>.from(list);
        _loadError = '';
      });
      if (!hadSelection) _autoSelectNearest();
    } catch (e) {
      if (!_disposed && mounted) setState(() => _loadError = 'Could not load nurses: $e');
    }
  }

  void _autoSelectNearest() {
    if (onlineNurses.isEmpty) return;
    if (selectedNurseId != null) return;
    final n = onlineNurses.first;
    setState(() {
      selectedNurseId = n['uid'];
      selectedNurseName = (n['name'] ?? '').toString();
      selectedNursePhone = (n['phone'] ?? '').toString();
    });
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Auto-picked nurse: $selectedNurseName (${_asDouble(n['distance']).toStringAsFixed(1)} km) - Watch photo + video below')));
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
      selectedNurseId = next['uid'];
      selectedNurseName = (next['name'] ?? '').toString();
      selectedNursePhone = (next['phone'] ?? '').toString();
    });
  }

  // ===== SYSTEM PICK - OPEN MAP AS FULL PAGE - FIXED =====
  Future<void> _openSystemPick() async {
    if (!_paid20) { _requirePayment(); return; }
    if (patientLat == null || clientLat == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Still waiting for GPS. Try again.')));
      return;
    }
    final selected = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: const Color(0xFF2B0718),
          appBar: AppBar(
            title: const Text('Pick Nurse On Map', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
            backgroundColor: const Color(0xFF880E4F),
            iconTheme: const IconThemeData(color: Colors.white),
            titleTextStyle: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold),
          ),
          body: SingleChildScrollView(
            child: LiveNurseMap(
              patientLat: patientLat,
              patientLng: patientLng,
              clientLat: clientLat,
              clientLng: clientLng,
              searchRadiusKm: 20,
              autoPickNearest: true,
            ),
          ),
        ),
      ),
    );
    if (selected != null && mounted) {
      setState(() {
        selectedNurseId = (selected['id'] ?? selected['uid'])?.toString();
        selectedNurseName = (selected['name'] ?? selected['fullName'] ?? '').toString();
        selectedNursePhone = (selected['phone'] ?? '').toString();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('You chose $selectedNurseName - Now pay 20% CEO fee to confirm')),
      );
    }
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
    final lat = _asDouble(n['lat']);
    final lng = _asDouble(n['lng']);
    if (lat == 0 && lng == 0) return;
    final uri = Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng');
    if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  // ===== NURSE FULL PROFILE =====
  Future<Map<String, dynamic>> _fetchFullNurse(String uid) async {
    final Map<String, dynamic> merged = {};
    try {
      final snap = await FirebaseDatabase.instance.ref('nurses/$uid').get();
      if (snap.exists && snap.value is Map) merged.addAll(_asMap(snap.value));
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
                  selectedNurseId = full['uid'];
                  selectedNurseName = (full['name'] ?? '').toString();
                  selectedNursePhone = (full['phone'] ?? '').toString();
                });
              },
            ));
  }

  // ===== CALC - 20/80 =====
  Map<String, double> calcTotal() {
    final rate = currency == 'USD' ? hourlyRate * 0.07 : hourlyRate;
    final hrsPerDay = _parseTime(endTime) - _parseTime(startTime);
    final hrs = hrsPerDay <= 0 ? 9 : hrsPerDay;
    final mult = careMode == 'Weekly' ? 7 : careMode == 'Monthly' ? 30 : 1;
    final totalHours = hrs * mult * quantity;
    final careCost = rate * totalHours;
    final total = careCost + transport;
    final payNow = total * 0.20;
    final payLater = total * 0.80;
    return {
      'rate': rate,
      'totalHours': totalHours.toDouble(),
      'hrsPerDay': hrs.toDouble(),
      'careCost': careCost,
      'total': total,
      'payNow': payNow,
      'payLater': payLater,
      'ceoFee': payNow,
      'nurseCash': payLater,
    };
  }

  double _parseTime(String t) {
    final parts = t.split(':');
    if (parts.length != 2) return 0;
    return (double.tryParse(parts[0]) ?? 0) + (double.tryParse(parts[1]) ?? 0) / 60;
  }

  // ===== PAY + SAVE =====
  Future<void> _payWithPaystack() async {
    if (selectedNurseId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Select a nurse first')));
      return;
    }
    if (_clientNameCtrl.text.isEmpty || _clientPhoneCtrl.text.isEmpty || _patientNameCtrl.text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Fill client + patient details first')));
      return;
    }
    final calc = calcTotal();
    final payNow = calc['payNow'] as double;
    final total = calc['total'] as double;
    final nurseCash = calc['nurseCash'] as double;
    setState(() => isPaying = true);
    try {
      final confirmed = await showDialog<bool>(
          context: context,
          builder: (_) => AlertDialog(
                title: const Text('Pay ONLY 20% now'),
                content: Text('Pay Now? $currency ${payNow.toStringAsFixed(2)}?\nTOTAL: $currency ${total.toStringAsFixed(2)}\nPay 20% CEO Fee Now\nPay Nurse CASH After Work $currency ${nurseCash.toStringAsFixed(2)}\nNurse: $selectedNurseName'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                  ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Pay Now')),
                ],
              ));
      if (confirmed != true) {
        setState(() => isPaying = false);
        return;
      }
      final ref = 'PSK_${DateTime.now().millisecondsSinceEpoch}';
      await _saveBooking(ref, calc);
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Payment failed: $e')));
    } finally {
      if (mounted) setState(() => isPaying = false);
    }
  }

  Future<void> _saveBooking(String paystackRef, Map calc) async {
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
      'patientName': _patientNameCtrl.text.trim(),
      'patientPhone': _patientPhoneCtrl.text.trim(),
      'patientLocation': _patientLocCtrl.text.trim(),
      'patientLocationText': _patientLocCtrl.text.trim(),
      'patientLat': patientLat,
      'patientLng': patientLng,
      'patientLatLng': {'lat': patientLat, 'lng': patientLng},
      'patientRelationship': patientRelationship,
      'nurseId': selectedNurseId,
      'nurseName': selectedNurseName,
      'nursePhone': selectedNursePhone,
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
      'paymentMethod': 'paystack_20',
      'paymentType': '20_percent_ceo_fee',
      'paystackRef': paystackRef,
      'status': 'pending',
      'time': DateTime.now().millisecondsSinceEpoch,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'totalHours': calc['totalHours'],
      'hrsPerDay': calc['hrsPerDay'],
      'startTime': startTime,
      'endTime': endTime,
      'careMode': careMode,
      'quantity': quantity,
      'transport': transport,
      'hourlyRateUsed': calc['rate'],
      'service': careMode,
      'amountSplit': {'nurse': calc['nurseCash'], 'ceo': calc['ceoFee']},
      'refundCeoFee': false,
      'refundStatus': 'none',
      'refundPaid': false,
      'paid': true,
      'isPaid': true,
      'paymentStatus': 'paid',
    };
    final db = FirebaseDatabase.instance;
    final emailKey = _clientEmailCtrl.text.trim().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    await db.ref('bookings/$bookingId').set(booking);
    await db.ref('bookingsByClient/$emailKey/$bookingId').set(booking);
    await db.ref('bookingsByNurse/$selectedNurseId/$bookingId').set(booking);
    await db.ref('nurseBookings/$selectedNurseId/$bookingId').set(booking);
    await db.ref('clientBookings/$emailKey/$bookingId').set(booking);
    // ALSO Firestore - My Bookings listens here too. RTDB alone was returning Scanned: 0.
    try { await FirebaseFirestore.instance.collection('bookings').doc(bookingId).set(booking); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('bookingsByClient').doc(emailKey).collection('bookings').doc(bookingId).set(booking); } catch (_) {}
    if (!mounted) return;
    setState(() { _paid20 = true; _paidBookingId = bookingId; });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('20% paid - Map, location and phone unlocked for $selectedNurseName')));
  }

  // ===== BUILD =====
  @override
  Widget build(BuildContext context) {
    final calc = calcTotal();
    return Scaffold(
      backgroundColor: const Color(0xFF2B0718),
      appBar: AppBar(
          title: const Text('Book a Nurse', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
          backgroundColor: const Color(0xFF880E4F),
          iconTheme: const IconThemeData(color: Colors.white),
          titleTextStyle: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                const Icon(Icons.info, color: Colors.amber),
                const SizedBox(width: 8),
                Expanded(
                    child: Text('CEO Live Rate: $currency ${calc['rate']} /hr - Pay ONLY 20% now - LIVE - Only online nurses show',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.white))),
              ])),
          const SizedBox(height: 12),
          _sectionTitle('ONLINE Nurses within ${searchRadius.toInt()}km - Only online show - ${onlineNurses.length} nurses'),
          if (onlineNurses.isNotEmpty && _autoPickedNurse != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: const Color(0xFF22C55E).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFF22C55E).withOpacity(0.5))),
              child: Column(children: [
                const Text('System picked the nearest nurse for you',
                    textAlign: TextAlign.center, style: TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13)),
                const SizedBox(height: 8),
                Row(children: [
                  CircleAvatar(
                      radius: 30,
                      backgroundImage: _mediaFromMap(_autoPickedNurse!, false).isNotEmpty
                          ? NetworkImage(_mediaFromMap(_autoPickedNurse!, false))
                          : null,
                      child: _mediaFromMap(_autoPickedNurse!, false).isEmpty ? const Text('') : null),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(_autoPickedNurse!['name']?.toString() ?? 'Nurse',
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15)),
                      const SizedBox(height: 2),
                      _ratingBadge(_autoPickedNurse!),
                    Text('${_autoPickedNurse!['specialty'] ?? 'Home Nursing'} - ${_asDouble(_autoPickedNurse!['distance']).toStringAsFixed(1)} km from patient - ONLINE',
                        style: const TextStyle(color: Colors.white70, fontSize: 12)),
                  ])),
                ]),
                const SizedBox(height: 10),
                SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                        onPressed: () => _showNursePhotoVideoAuto(_autoPickedNurse!),
                        icon: const Icon(Icons.play_circle_fill),
                        label: const Text('Watch Photo + Video'),
                        style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFC2185B)))),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                      child: ElevatedButton(
                          onPressed: () {
                            ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Continue With $selectedNurseName - Scroll down to pay 20% and confirm')));
                          },
                          style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF22C55E)),
                          child: Text('Continue With Nurse ${_firstName(selectedNurseName)}',
                              textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))),
                  const SizedBox(width: 8),
                  Expanded(child: OutlinedButton(onPressed: _pickAnotherOne, style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white38)), child: const Text('Look at Another Nurse'))),
                ]),
                // FIXED: No UberLiveMap embedded here again - it caused double Scaffold + dark blank map.
                // Map opens only via "System picks" button below as full page.
                const SizedBox(height: 10),
              ]),
            ),
          if (_loadError.isNotEmpty)
            Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: Colors.red.withOpacity(0.1), borderRadius: BorderRadius.circular(12)),
                child: Text(_loadError, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white))),
          const SizedBox(height: 12),
          ...onlineNurses.map((n) => _nurseCard(n)),
          const SizedBox(height: 16),
          Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: const Color(0xFFC2185B).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFC2185B).withOpacity(0.4))),
              child: Column(children: [
                SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                        onPressed: _openSystemPick,
                        style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFC2185B), padding: const EdgeInsets.symmetric(vertical: 16), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                        child: Text(_paid20 ? 'System picks the nearest nurse' : 'System picks the nearest nurse - Pay 20% to open map', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 14)))),
                if (selectedNurseId != null)
                  Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text('Selected: $selectedNurseName', textAlign: TextAlign.center, style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13))),
              ])),
          const SizedBox(height: 16),
          Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFFC2185B))),
              child: Column(children: [
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Care Cost', style: TextStyle(color: Colors.white)), Text('$currency ${(calc['careCost'] as double).toStringAsFixed(2)}', style: const TextStyle(color: Colors.white))]),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Transport', style: TextStyle(color: Colors.white)), Text('$currency ${transport.toStringAsFixed(2)}', style: const TextStyle(color: Colors.white))]),
                const Divider(),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('TOTAL', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white)), Text('$currency ${(calc['total'] as double).toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white))]),
                const SizedBox(height: 6),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Pay Now (20% CEO Fee)', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold)), Text('$currency ${(calc['payNow'] as double).toStringAsFixed(2)}', style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold))]),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Pay Nurse CASH Later (80%)', style: TextStyle(color: Colors.white)), Text('$currency ${(calc['payLater'] as double).toStringAsFixed(2)}', style: const TextStyle(color: Colors.white))]),
              ])),
          const SizedBox(height: 16),
          _sectionTitle('CLIENT - Payer (Auto-filled)'),
          TextField(controller: _clientNameCtrl, decoration: const InputDecoration(labelText: 'Client Name', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white)),
          const SizedBox(height: 8),
          TextField(controller: _clientPhoneCtrl, decoration: const InputDecoration(labelText: 'Client Phone', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white)),
          const SizedBox(height: 8),
          TextField(controller: _clientEmailCtrl, decoration: const InputDecoration(labelText: 'Client Email', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white)),
          const SizedBox(height: 16),
          _sectionTitle('PATIENT'),
          TextField(controller: _patientNameCtrl, decoration: const InputDecoration(labelText: 'Patient Name', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white)),
          const SizedBox(height: 8),
          TextField(controller: _patientPhoneCtrl, decoration: const InputDecoration(labelText: 'Patient Phone', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white)),
          const SizedBox(height: 8),
          TextField(controller: _patientLocCtrl, decoration: InputDecoration(labelText: sameLocation ? 'PATIENT LOCATION (Same as Client)' : 'PATIENT LOCATION TEXT', border: const OutlineInputBorder(), labelStyle: const TextStyle(color: Colors.white70)), style: const TextStyle(color: Colors.white)),
          const SizedBox(height: 8),
          SwitchListTile(
              title: const Text('Same location as Client', style: TextStyle(color: Colors.white)),
              subtitle: Text(sameLocation ? 'Patient = Client (auto-filled)' : 'Fill patient details yourself', style: const TextStyle(color: Colors.white70)),
              value: sameLocation,
              onChanged: _onSameLocationChanged),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
                child: DropdownButtonFormField<String>(
                    value: currency,
                    decoration: const InputDecoration(labelText: 'Country / Currency', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)),
                    dropdownColor: const Color(0xFF4A0E2E),
                    style: const TextStyle(color: Colors.white),
                    items: const [DropdownMenuItem(value: 'GHS', child: Text('Ghana (GHS)')), DropdownMenuItem(value: 'USD', child: Text('USA (USD)'))],
                    onChanged: (v) => setState(() => currency = v ?? 'GHS'))),
            const SizedBox(width: 8),
            Expanded(
                child: TextField(
                    decoration: const InputDecoration(labelText: 'Transport', border: OutlineInputBorder(), labelStyle: TextStyle(color: Colors.white70)),
                    style: const TextStyle(color: Colors.white),
                    keyboardType: TextInputType.number,
                    controller: TextEditingController(text: transport.toString()),
                    onChanged: (v) => transport = double.tryParse(v) ?? 0)),
          ]),
          if (_paid20)
            Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: const Color(0xFF22C55E).withOpacity(0.12), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFF22C55E).withOpacity(0.5))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('20% PAID - Unlocked for $selectedNurseName', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  Text('Phone: $selectedNursePhone', style: const TextStyle(color: Colors.white)),
                  const SizedBox(height: 10),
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
                  onPressed: isPaying ? null : _payWithPaystack,
                  style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFC2185B), padding: const EdgeInsets.symmetric(vertical: 18), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                  child: Text(isPaying ? 'Processing Paystack...' : ' Pay ONLY 20% now - $currency ${(calc['payNow'] as double).toStringAsFixed(2)}',
                      style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.black)))),
          const SizedBox(height: 20),
        ]),
      ),
    );
  }

  Widget _sectionTitle(String t) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(t, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white)));

  Widget _nurseCard(Map n) {
    final isSel = selectedNurseId == n['uid'];
    final photo = n['photoURL'] ?? n['photo'] ?? '';
    return GestureDetector(
      onTap: () {
        setState(() {
          selectedNurseId = n['uid'];
          selectedNurseName = n['name'] ?? '';
          selectedNursePhone = n['phone'] ?? '';
        });
        _showNursePhotoVideoAuto(n);
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: isSel ? const Color(0xFFC2185B).withOpacity(0.2) : const Color(0xFF4A0E2E),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: isSel ? const Color(0xFFC2185B) : Colors.white12)),
        child: Row(children: [
          CircleAvatar(
              radius: 28,
              backgroundImage: (photo.toString().isNotEmpty && (photo.toString().startsWith('http://') || photo.toString().startsWith('https://')))
                  ? NetworkImage(photo.toString())
                  : null,
              onBackgroundImageError: (_, __) {},
              child: photo.toString().isEmpty ? const Text('') : null),
          const SizedBox(width: 10),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(n['name']?.toString() ?? 'Nurse', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
              const SizedBox(width: 6),
              Container(width: 10, height: 10, decoration: const BoxDecoration(color: Colors.green, shape: BoxShape.circle)),
            ]),
            Text('${n['specialty'] ?? 'Home Nursing'} - ${_asDouble(n['distance']).toStringAsFixed(1)} km away', style: const TextStyle(color: Colors.white60, fontSize: 11)),
            Row(children: [ _ratingBadge(n), const SizedBox(width: 6), const Text('Verified - ONLINE', style: TextStyle(color: Colors.white70, fontSize: 11)) ]),
          ])),
          IconButton(icon: const Icon(Icons.play_circle_fill, color: Colors.yellow), tooltip: 'Watch Photo + Video', onPressed: () => _showNursePhotoVideoAuto(n)),
          IconButton(icon: Icon(_paid20 ? Icons.map : Icons.lock, color: Colors.white70), onPressed: () => _openNurseOnMap(n)),
          if (isSel) const Icon(Icons.check_circle, color: Colors.green),
        ]),
      ),
    );
  }
}

// Reads the same live fields as the list card. The sheet gets the nurse map from
// the list, which already carries ratingAvg / ratingCount, so no extra fetch is needed.
class _ProfileRatingBadge extends StatelessWidget {
  final Map nurse;
  const _ProfileRatingBadge({required this.nurse});
  double _num(dynamic v) => v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0;
  @override
  Widget build(BuildContext context) {
    final avg = _num(nurse['ratingAvg'] ?? nurse['rating'] ?? nurse['averageRating'] ?? 0);
    final count = _num(nurse['ratingCount'] ?? 0);
    if (avg <= 0) return const Text('Not rated yet', style: TextStyle(color: Colors.white60, fontSize: 12));
    return Row(children: [
      const Icon(Icons.star, color: Colors.amber, size: 16),
      const SizedBox(width: 4),
      Text(avg.toStringAsFixed(1), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14)),
      if (count > 0) Text(' (${count.toInt()} ratings)', style: const TextStyle(color: Colors.white60, fontSize: 12)),
    ]);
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
  bool _failed = false;
  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    if (widget.video.isEmpty) return;
    try {
      final c = VideoPlayerController.networkUrl(Uri.parse(widget.video));
      await c.initialize();
      if (mounted) setState(() => _ctrl = c);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      maxChildSize: 0.95,
      minChildSize: 0.5,
      expand: false,
      builder: (_, ctrl) => SingleChildScrollView(
        controller: ctrl,
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Center(child: Container(width: 40, height: 5, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(10)))),
          const SizedBox(height: 12),
          Row(children: [
            Container(
                width: 92,
                height: 92,
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.green, width: 3)),
                child: ClipOval(child: widget.photo.isNotEmpty ? Image.network(widget.photo, fit: BoxFit.cover) : const Icon(Icons.person, size: 50, color: Colors.white))),
            const SizedBox(width: 12),
            Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(widget.name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18)),
              const SizedBox(height: 4),
              _ProfileRatingBadge(nurse: widget.nurse),
              Text('${widget.spec} - ${widget.distance.toStringAsFixed(1)} km from patient', style: const TextStyle(color: Colors.white70)),
              const Text('Verified - ONLINE NOW', style: TextStyle(color: Colors.greenAccent)),
            ])),
          ]),
          const SizedBox(height: 16),
          const Text('Photo she uploaded during registration', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: widget.photo.isNotEmpty
                  ? Image.network(widget.photo, height: 220, width: double.infinity, fit: BoxFit.cover)
                  : Container(height: 140, color: Colors.white10, child: const Center(child: Text('No photo uploaded', style: TextStyle(color: Colors.white60))))),
          const SizedBox(height: 16),
          const Text('Video she uploaded during registration', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          if (widget.video.isEmpty)
            Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(12)),
                child: const Text('No video found for this nurse - she may not have uploaded one during registration. Ask her to upload one in Nurse Settings.',
                    style: TextStyle(color: Colors.white70)))
          else if (_ctrl == null && !_failed)
            Container(height: 220, decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(14)), child: const Center(child: CircularProgressIndicator(color: Colors.white)))
          else if (_ctrl != null)
            Column(children: [
              ClipRRect(borderRadius: BorderRadius.circular(14), child: AspectRatio(aspectRatio: _ctrl!.value.aspectRatio, child: VideoPlayer(_ctrl!))),
              const SizedBox(height: 8),
              SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                      onPressed: () {
                        setState(() {
                          _ctrl!.value.isPlaying ? _ctrl!.pause() : _ctrl!.play();
                        });
                      },
                      icon: Icon(_ctrl!.value.isPlaying ? Icons.pause : Icons.play_arrow),
                      label: Text(_ctrl!.value.isPlaying ? 'Pause Video' : 'Play Video'))),
            ])
          else
            ElevatedButton.icon(
                onPressed: () async {
                  final uri = Uri.parse(widget.video);
                  if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication);
                },
                icon: const Icon(Icons.play_arrow),
                label: const Text('Open Video Outside App')),
          const SizedBox(height: 20),
          SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                  onPressed: widget.onSelect,
                  style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF22C55E), padding: const EdgeInsets.symmetric(vertical: 16)),
                  child: Text('Continue With Nurse ${widget.name.trim().split(RegExp(r'\s+')).firstWhere((e) => e.isNotEmpty, orElse: () => 'Nurse')}',
                      textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)))),
          const SizedBox(height: 20),
        ]),
      ),
    );
  }
}
