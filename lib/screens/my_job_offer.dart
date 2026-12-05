import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'live_nurse_map.dart';

/// My Job Offer - Nurse
/// - Listens to bookings/nurseBookings/bookingsByNurse/jobOffers for nurse UID + email key
/// - Accept -> booking accepted -> client sees nurse accepted
/// - Reject -> full 20% refund flag (refundCeoFee=true, refundStatus=pending), client notified
/// - Navigate -> SAME LiveNurseMap as Book Nurse, INSIDE app (no more leaving to Google Maps app)
///   Top-right button still opens Google Maps app if nurse wants turn-by-turn voice.

const Color darkPink = Color(0xFF880E4F);
const Color midPink = Color(0xFFAD1457);
const Color softPink = Color(0xFFFCE4EC);
const Color nurseGreen = Color(0xFF1B5E20);
const Color accentYellow = Color(0xFFFFC107);

class MyJobOfferScreen extends StatefulWidget {
  const MyJobOfferScreen({super.key});
  @override
  State<MyJobOfferScreen> createState() => _MyJobOfferScreenState();
}

class _MyJobOfferScreenState extends State<MyJobOfferScreen> {
  List<Map<String, dynamic>> _offers = [];
  final Set<String> _acceptedIds = {};
  final Set<String> _rejectedIds = {};
  String _nurseName = '';
  String _userName = '';
  String _userPhone = '';
  String _userPhoto = '';
  String _loadError = '';
  bool _loading = true;

  StreamSubscription<DatabaseEvent>? _bookingSub;
  StreamSubscription<DatabaseEvent>? _bookingSub2;
  StreamSubscription<DatabaseEvent>? _bookingSub3;
  StreamSubscription<QuerySnapshot>? _firestoreSub;

  @override
  void initState() {
    super.initState();
    _loadStored();
    _listenOffers();
  }

  @override
  void dispose() {
    _bookingSub?.cancel();
    _bookingSub2?.cancel();
    _bookingSub3?.cancel();
    _firestoreSub?.cancel();
    super.dispose();
  }

  // ===== STORED NURSE INFO =====
  Future<void> _loadStored() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _nurseName = prefs.getString('nurseName') ?? prefs.getString('fullName') ?? '';
      _userName = prefs.getString('userName') ?? prefs.getString('nurseName') ?? '';
      _userPhone = prefs.getString('userPhone') ?? prefs.getString('phone') ?? '';
      _userPhoto = prefs.getString('userPhoto') ?? prefs.getString('photoUrl') ?? prefs.getString('photo') ?? '';
    });
  }

  // ===== LISTEN OFFERS =====
  void _listenOffers() {
    final user = FirebaseAuth.instance.currentUser;
    final uid = user?.uid ?? '';
    final emailKey = (user?.email ?? '').toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');

    _bookingSub = FirebaseDatabase.instance.ref('bookingsByNurse/$uid').onValue.listen((e) {
      _merge(e.snapshot.value);
    });
    _bookingSub2 = FirebaseDatabase.instance.ref('nurseBookings/$uid').onValue.listen((e) {
      _merge(e.snapshot.value);
    });
    _bookingSub3 = FirebaseDatabase.instance.ref('bookings').onValue.listen((e) {
      _merge(e.snapshot.value, filterUid: uid);
    });

    _firestoreSub = FirebaseFirestore.instance.collection('jobOffers').where('nurseId', isEqualTo: uid).snapshots().listen((snap) {
      if (snap.docs.isEmpty) return;
      final list = snap.docs.map((d) => <String, dynamic>{'id': d.id, ...d.data()}).toList();
      _mergeList(list);
    });

    // Also check bookingsByNurse by emailKey if nurse signed with email
    if (emailKey.isNotEmpty && emailKey != '_') {
      FirebaseDatabase.instance.ref('bookingsByNurse/$emailKey').onValue.listen((e) {
        _merge(e.snapshot.value);
      });
    }
  }

  void _merge(dynamic value, {String? filterUid}) {
    if (value == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final List<Map<String, dynamic>> list = [];
    if (value is Map) {
      value.forEach((k, v) {
        if (v is Map) {
          final m = Map<String, dynamic>.from(v);
          m['id'] ??= k.toString();
          m['bookingId'] ??= k.toString();
          if (filterUid != null && filterUid.isNotEmpty) {
            final nid = (m['nurseId'] ?? m['nurseUid'] ?? '').toString();
            if (nid != filterUid) return;
          }
          list.add(m);
        }
      });
    } else if (value is List) {
      for (final v in value) {
        if (v is Map) list.add(Map<String, dynamic>.from(v));
      }
    }
    _mergeList(list);
  }

  void _mergeList(List<Map<String, dynamic>> list) {
    if (!mounted) return;
    final Map<String, Map<String, dynamic>> byId = {};
    for (final o in _offers) {
      byId[_jobId(o)] = o;
    }
    for (final o in list) {
      byId[_jobId(o)] = {...byId[_jobId(o)] ?? {}, ...o};
    }
    final merged = byId.values.toList();
    // Newest first
    merged.sort((a, b) {
      final ta = _asInt(a['createdAt'] ?? a['time'] ?? 0);
      final tb = _asInt(b['createdAt'] ?? b['time'] ?? 0);
      return tb.compareTo(ta);
    });
    setState(() {
      _offers = merged;
      _loading = false;
      _loadError = '';
    });
  }

  int _asInt(dynamic v) {
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }

  double _asDouble(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? 0;
  }

  // ===== HELPERS - JOB FIELDS =====
  String _jobId(Map m) => (m['bookingId'] ?? m['id'] ?? m['jobId'] ?? '').toString();
  String _clientName(Map m) => (m['clientName'] ?? m['clientFullName'] ?? m['client'] ?? 'Client').toString();
  String _clientPhone(Map m) => (m['clientPhone'] ?? m['phone'] ?? '').toString();
  String _clientLocation(Map m) => (m['patientLocation'] ?? m['patientLocationText'] ?? m['clientLocation'] ?? m['location'] ?? '').toString();
  String _title(Map m) => (m['service'] ?? m['careMode'] ?? m['title'] ?? 'Home Nursing').toString();
  String _date(Map m) {
    final t = _asInt(m['createdAt'] ?? m['time'] ?? 0);
    if (t == 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(t);
    return '${d.day}/${d.month}/${d.year} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
  }

  String _total(Map m) {
    final cur = (m['currency'] ?? 'GHS').toString();
    final total = _asDouble(m['totalAmount'] ?? m['total'] ?? m['amount'] ?? 0);
    final cash = _asDouble(m['nurseCash'] ?? m['nurseCashAmount'] ?? 0);
    if (total > 0) return '$cur ${total.toStringAsFixed(2)} (Cash: $cur ${cash.toStringAsFixed(2)})';
    return '$cur 0.00';
  }

  // ===== LOCATION HELPERS - FIXED FOR BOOK NURSE SAVES =====
  // Book Nurse saves patientLat / patientLng / patientLatLng {lat,lng} - NOT lat/lng
  double? _latOf(Map m) {
    for (final k in ['lat', 'latitude', 'clientLat', 'patientLat', 'patientLatitude', 'gpsLat', 'locationLat']) {
      final d = _asDouble(m[k]);
      if (d != 0) return d;
    }
    return null;
  }

  double? _lngOf(Map m) {
    for (final k in ['lng', 'lon', 'longitude', 'clientLng', 'patientLng', 'patientLongitude', 'gpsLng', 'locationLng']) {
      final d = _asDouble(m[k]);
      if (d != 0) return d;
    }
    return null;
  }

  double? _latLngOf(Map m, bool isLat) {
    final v = m['patientLatLng'] ?? m['clientLatLng'] ?? m['locationLatLng'];
    if (v is Map) {
      final d = double.tryParse((isLat ? v['lat'] : v['lng'])?.toString() ?? '');
      if (d != null && d != 0) return d;
    }
    return isLat ? _latOf(m) : _lngOf(m);
  }

  bool _isAccepted(Map m) {
    final id = _jobId(m);
    final s = (m['status'] ?? '').toString().toLowerCase();
    return _acceptedIds.contains(id) || s == 'accepted' || s == 'confirmed' || m['accepted'] == true;
  }

  bool _isRejected(Map m) {
    final id = _jobId(m);
    final s = (m['status'] ?? '').toString().toLowerCase();
    return _rejectedIds.contains(id) || s == 'rejected' || s == 'declined' || m['rejected'] == true;
  }

  // ===== ACCEPT / REJECT =====
  Future<void> _accept(Map m) async {
    final id = _jobId(m);
    if (id.isEmpty) return;
    try {
      await _updateBookingStatus(m, 'accepted', accepted: true);
      if (!mounted) return;
      setState(() {
        _acceptedIds.add(id);
        _rejectedIds.remove(id);
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('You accepted this job. Client will be notified.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Accept failed: $e')));
    }
  }

  Future<void> _reject(Map m) async {
    final id = _jobId(m);
    if (id.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Reject this job?'),
        content: const Text('If you reject, client gets full 20% CEO fee refund. Are you sure?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep Job')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject')),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await _updateBookingStatus(m, 'rejected', rejected: true);
      if (!mounted) return;
      setState(() {
        _rejectedIds.add(id);
        _acceptedIds.remove(id);
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Job rejected. Client refund will be processed.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Reject failed: $e')));
    }
  }

  Future<void> _updateBookingStatus(Map m, String status, {bool accepted = false, bool rejected = false}) async {
    final id = _jobId(m);
    final emailKey = _clientEmailKey(m);
    final nurseId = (m['nurseId'] ?? FirebaseAuth.instance.currentUser?.uid ?? '').toString();
    final update = <String, dynamic>{
      'status': status,
      'accepted': accepted,
      'rejected': rejected,
      'nurseRespondedAt': DateTime.now().millisecondsSinceEpoch,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    };
    if (rejected) {
      update['refundCeoFee'] = true;
      update['refundStatus'] = 'pending';
      update['refundRequestedAt'] = DateTime.now().millisecondsSinceEpoch;
    }
    final db = FirebaseDatabase.instance;
    await db.ref('bookings/$id').update(update);
    if (nurseId.isNotEmpty) {
      await db.ref('bookingsByNurse/$nurseId/$id').update(update);
      await db.ref('nurseBookings/$nurseId/$id').update(update);
    }
    if (emailKey.isNotEmpty) {
      await db.ref('bookingsByClient/$emailKey/$id').update(update);
      await db.ref('clientBookings/$emailKey/$id').update(update);
    }
    // Firestore mirror if exists
    try {
      await FirebaseFirestore.instance.collection('bookings').doc(id).update(update);
    } catch (_) {}
    try {
      await FirebaseFirestore.instance.collection('jobOffers').doc(id).update(update);
    } catch (_) {}
  }

  String _clientEmailKey(Map m) {
    final email = (m['clientEmail'] ?? '').toString().trim().toLowerCase();
    return email.replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
  }

  Future<void> _syncBooking(Map m) async {
    // Re-sync / refresh this one booking from DB
    final id = _jobId(m);
    if (id.isEmpty) return;
    try {
      final snap = await FirebaseDatabase.instance.ref('bookings/$id').get();
      if (snap.exists && snap.value is Map && mounted) {
        final fresh = Map<String, dynamic>.from(snap.value as Map);
        setState(() {
          final idx = _offers.indexWhere((o) => _jobId(o) == id);
          if (idx >= 0) _offers[idx] = {..._offers[idx], ...fresh};
        });
      }
    } catch (_) {}
  }

  void _syncLocal(Map m, String status) {
    final id = _jobId(m);
    setState(() {
      if (status == 'accepted') {
        _acceptedIds.add(id);
        _rejectedIds.remove(id);
      } else {
        _rejectedIds.add(id);
        _acceptedIds.remove(id);
      }
    });
  }

  // ===== CALL CLIENT =====
  Future<void> _callClient(Map m) async {
    final phone = _clientPhone(m);
    if (phone.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Client phone no dey.')));
      return;
    }
    final uri = Uri.parse('tel:$phone');
    if (await canLaunchUrl(uri)) await launchUrl(uri);
  }

  // ===== NAVIGATE - SAME LIVE MAP AS BOOK NURSE - INSIDE APP =====
  Future<void> _navigateToClient(Map m) async {
    final destLat = _latLngOf(m, true);
    final destLng = _latLngOf(m, false);
    final addr = _clientLocation(m);
    final cName = _clientName(m);

    if (destLat == null || destLng == null) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Client location no dey.')));
      return;
    }

    // Get nurse current GPS - this becomes "clientLat" for LiveNurseMap
    double? nurseLat;
    double? nurseLng;
    try {
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) await Geolocator.requestPermission();
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high).timeout(const Duration(seconds: 10));
      nurseLat = pos.latitude;
      nurseLng = pos.longitude;
    } catch (_) {
      nurseLat = destLat;
      nurseLng = destLng;
    }

    if (!mounted) return;
    // SAME MAP as Book Nurse - LiveNurseMap in Scaffold, no external app
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: const Color(0xFF2B0718),
          appBar: AppBar(
            title: Text('Navigate to $cName', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white)),
            backgroundColor: darkPink,
            iconTheme: const IconThemeData(color: Colors.white),
            actions: [
              IconButton(
                icon: const Icon(Icons.open_in_new),
                tooltip: 'Open in Google Maps App',
                onPressed: () async {
                  final uri = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$destLat,$destLng&travelmode=driving');
                  if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication);
                },
              ),
            ],
          ),
          body: SingleChildScrollView(
            child: LiveNurseMap(
              patientLat: destLat, // Client Home = destination
              patientLng: destLng,
              clientLat: nurseLat, // Nurse current location
              clientLng: nurseLng,
              searchRadiusKm: 20,
              autoPickNearest: false, // nurse no need auto-pick another nurse
            ),
          ),
        ),
      ),
    );
  }

  // ===== DETAILS SHEET =====
  void _showDetails(Map m) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF4A0E2E),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.7,
        maxChildSize: 0.95,
        minChildSize: 0.5,
        expand: false,
        builder: (_, ctrl) => SingleChildScrollView(
          controller: ctrl,
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Center(child: Container(width: 40, height: 5, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(10)))),
            const SizedBox(height: 12),
            Text(_title(m), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18)),
            const SizedBox(height: 8),
            Text('Client: ${_clientName(m)}', style: const TextStyle(color: Colors.white70)),
            Text('Phone: ${_clientPhone(m)}', style: const TextStyle(color: Colors.white70)),
            Text('Location: ${_clientLocation(m)}', style: const TextStyle(color: Colors.white70)),
            Text('Patient: ${m['patientName'] ?? _clientName(m)}', style: const TextStyle(color: Colors.white70)),
            Text('Date: ${_date(m)}', style: const TextStyle(color: Colors.white70)),
            Text('Total: ${_total(m)}', style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.bold)),
            Text('Start: ${m['startTime'] ?? '08:00'} - End: ${m['endTime'] ?? '17:00'}', style: const TextStyle(color: Colors.white70)),
            Text('Care Mode: ${m['careMode'] ?? ''} x ${m['quantity'] ?? 1}', style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(onPressed: () => _navigateToClient(m), icon: const Icon(Icons.navigation), label: const Text('Navigate to Client Home'), style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFC2185B))),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(onPressed: () => _callClient(m), icon: const Icon(Icons.call), label: const Text('Call Client'), style: ElevatedButton.styleFrom(backgroundColor: Colors.green)),
            ),
            const SizedBox(height: 16),
            if (!_isAccepted(m) && !_isRejected(m))
              Row(children: [
                Expanded(child: ElevatedButton(onPressed: () => _accept(m), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept Job'))),
                const SizedBox(width: 8),
                Expanded(child: ElevatedButton(onPressed: () => _reject(m), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject Job'))),
              ]),
            const SizedBox(height: 20),
          ]),
        ),
      ),
    );
  }

  // ===== BUILD =====
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF2B0718),
      appBar: AppBar(
        title: const Text('My Job Offers', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white)),
        backgroundColor: darkPink,
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : _offers.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.work_off, size: 60, color: Colors.white30),
                      const SizedBox(height: 12),
                      const Text('No job offers yet', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
                      const SizedBox(height: 6),
                      const Text('When a client books you, their job will appear here.', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70)),
                      const SizedBox(height: 12),
                      if (_loadError.isNotEmpty) Text(_loadError, style: const TextStyle(color: Colors.redAccent)),
                    ]),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () async {
                    _listenOffers();
                    await Future.delayed(const Duration(seconds: 1));
                  },
                  child: ListView.builder(
                    padding: const EdgeInsets.all(14),
                    itemCount: _offers.length,
                    itemBuilder: (context, i) {
                      final o = _offers[i];
                      final accepted = _isAccepted(o);
                      final rejected = _isRejected(o);
                      final lat = _latLngOf(o, true);
                      final lng = _latLngOf(o, false);
                      return GestureDetector(
                        onTap: () => _showDetails(o),
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: accepted
                                ? const Color(0xFF1B5E20).withOpacity(0.2)
                                : rejected
                                    ? Colors.red.withOpacity(0.12)
                                    : const Color(0xFF4A0E2E),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: accepted ? Colors.green : rejected ? Colors.red : Colors.white12),
                          ),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              Expanded(child: Text(_title(o), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15))),
                              if (accepted)
                                Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), decoration: BoxDecoration(color: Colors.green, borderRadius: BorderRadius.circular(20)), child: const Text('ACCEPTED', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)))
                              else if (rejected)
                                Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(20)), child: const Text('REJECTED', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)))
                              else
                                Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), decoration: BoxDecoration(color: Colors.amber, borderRadius: BorderRadius.circular(20)), child: const Text('NEW', style: TextStyle(color: Colors.black, fontSize: 10, fontWeight: FontWeight.bold))),
                            ]),
                            const SizedBox(height: 6),
                            Text('Client: ${_clientName(o)}', style: const TextStyle(color: Colors.white70, fontSize: 13)),
                            Text('Location: ${_clientLocation(o)}', style: const TextStyle(color: Colors.white70, fontSize: 13)),
                            Text('Date: ${_date(o)}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                            Text('Total: ${_total(o)}', style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
                            if (lat != null && lng != null) Text('GPS: ${lat.toStringAsFixed(4)}, ${lng.toStringAsFixed(4)}', style: const TextStyle(color: Colors.greenAccent, fontSize: 11)),
                            const SizedBox(height: 10),
                            Row(children: [
                              Expanded(
                                child: ElevatedButton.icon(
                                  onPressed: () => _navigateToClient(o),
                                  icon: const Icon(Icons.navigation, size: 16),
                                  label: const Text('Navigate to Client Home', style: TextStyle(fontSize: 12)),
                                  style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFC2185B), padding: const EdgeInsets.symmetric(vertical: 10)),
                                ),
                              ),
                              const SizedBox(width: 8),
                              IconButton(onPressed: () => _callClient(o), icon: const Icon(Icons.call, color: Colors.green), tooltip: 'Call Client'),
                              IconButton(onPressed: () => _syncBooking(o), icon: const Icon(Icons.refresh, color: Colors.white70), tooltip: 'Refresh'),
                            ]),
                            const SizedBox(height: 8),
                            if (!accepted && !rejected)
                              Row(children: [
                                Expanded(child: ElevatedButton(onPressed: () => _accept(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept'))),
                                const SizedBox(width: 8),
                                Expanded(child: ElevatedButton(onPressed: () => _reject(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject'))),
                              ]),
                            if (accepted) const Text('You accepted — client notified. Tap Navigate to go to client home.', style: TextStyle(color: Colors.greenAccent, fontSize: 12)),
                            if (rejected) const Text('You rejected — client refund pending.', style: TextStyle(color: Colors.redAccent, fontSize: 12)),
                          ]),
                        ),
                      );
                    },
                  ),
                ),
    );
  }
}
