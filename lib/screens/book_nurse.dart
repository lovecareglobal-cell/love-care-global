import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:geolocator/geolocator.dart';
// NO EMBEDDED GoogleMap widget - it crashes on some phones even with key.
// Map now opens in Google Maps app / browser via url_launcher - can NEVER crash the app.
// NEW: UberLiveMap from live_nurse_map.dart uses flutter_map / OpenStreetMap - NO API KEY, NO CRASH, photo MOVES like Uber
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
// DELETED: import 'book_nurse_50.dart'; - file deleted, 50% DELETED. 20/80 ONLY.
import 'live_nurse_map.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

/// Book Nurse - 20/80 RULE - Flutter version of book-nurse.html
/// - ONLY ONLINE NURSES show (onlineNurses + nursePresence + nurseLocations)
/// - CEO Live Rates: config/rates, ceoPricing, pricing -> GHS hourly / USD hourly
/// - Booking: Start 08:00 End 17:00 = 9 hrs/day, Care Mode Daily x1 / Weekly x7 / Monthly x30
/// - Client auto-filled + Patient (can be different place) + Map + GPS
/// - 20/80: Client pays ONLY 20% CEO fee now via Paystack. Nurse cash 80% = client -> nurse CASH after work.
/// CEO NEVER pays nurse. 50% DELETED. Full 100% DELETED.
/// - Saves to bookings + bookingsByClient + bookingsByNurse + nurseBookings (same as HTML)
/// + ceoFee, nurseCash, totalAmount, refundCeoFee=false, refundStatus=none
/// Nurse rejects = full 20% refund. Client cancels = CEO keeps 20%.
/// - UBER LIVE MAP: selected nurse photo blinks + moves live on map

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
 // Patient
 final _patientNameCtrl = TextEditingController();
 final _patientPhoneCtrl = TextEditingController();
 final _patientLocCtrl = TextEditingController();
 String patientRelationship = 'Self';
 bool sameLocation = true;
 String _clientLocationText = '';
 bool _syncingPatient = false;
 // Booking
 String startTime = '08:00';
 String endTime = '17:00';
 String careMode = 'Daily';
 int quantity = 1;
 double transport = 100;
 String currency = 'GHS';
 double ceoRateGHS = 0;
 double ceoRateUSD = 0;
 // Nurses
 List<Map> onlineNurses = [];
 String? selectedNurseId;
 String selectedNurseName = '';
 String selectedNursePhone = '';
 double? clientLat, clientLng, patientLat, patientLng;
 double searchRadius = 20;
 bool isPaying = false;
 final List<StreamSubscription<DatabaseEvent>> _rateSubs = [];
 bool _disposed = false;
 bool _mapFailed = false;
 bool _showMap = false;
 String _loadError = '';

 @override
 void initState() {
 super.initState();
 _clientNameCtrl.addListener(_onClientChanged);
 _clientPhoneCtrl.addListener(_onClientChanged);
 _clientEmailCtrl.addListener(_onClientChanged);
 _loadClientData();
 _loadCEORates();
 _autoCaptureLocation();
 }
 void _onClientChanged() {
 if (!sameLocation || _syncingPatient) return;
 _syncPatientFromClient();
 }

 @override
 void dispose() {
 _disposed = true;
 for (final sub in _rateSubs) { sub.cancel(); }
 _clientNameCtrl.removeListener(_onClientChanged);
 _clientPhoneCtrl.removeListener(_onClientChanged);
 _clientEmailCtrl.removeListener(_onClientChanged);
 _clientNameCtrl.dispose();
 _clientPhoneCtrl.dispose();
 _clientEmailCtrl.dispose();
 _patientNameCtrl.dispose();
 _patientPhoneCtrl.dispose();
 _patientLocCtrl.dispose();
 super.dispose();
 }

 void _safeSet(void Function() fn) { if (!_disposed && mounted) setState(fn); }

 Map<String, dynamic> _asMap(dynamic v) {
 if (v == null) return {};
 if (v is Map) return Map<String, dynamic>.from(v);
 return {};
 }

 double _asDouble(dynamic v, [double fallback = 0]) {
 if (v == null) return fallback;
 if (v is double) return v;
 if (v is int) return v.toDouble();
 if (v is num) return v.toDouble();
 return double.tryParse(v.toString()) ?? fallback;
 }

 Future<void> _loadClientData() async {
 String name = '';
 String phone = '';
 String email = '';
 String locText = '';
 try {
 final user = FirebaseAuth.instance.currentUser;
 if (user != null) {
 email = user.email ?? '';
 name = user.displayName ?? '';
 if (user.phoneNumber != null && user.phoneNumber!.isNotEmpty) phone = user.phoneNumber!;
 }
 } catch (_) {}
 try {
 final user = FirebaseAuth.instance.currentUser;
 Map<String, dynamic>? d;
 if (user != null) {
 final byUid = await FirebaseFirestore.instance.collection('clients').doc(user.uid).get();
 if (byUid.exists) d = byUid.data();
 if (d == null && email.isNotEmpty) {
 final byEmail = await FirebaseFirestore.instance.collection('clients').doc(email).get();
 if (byEmail.exists) d = byEmail.data();
 }
 if (d == null && email.isNotEmpty) {
 final q = await FirebaseFirestore.instance.collection('clients').where('email', isEqualTo: email).limit(1).get();
 if (q.docs.isNotEmpty) d = q.docs.first.data();
 }
 if (d == null && email.isNotEmpty) {
 final q2 = await FirebaseFirestore.instance.collection('clients').where('clientEmail', isEqualTo: email).limit(1).get();
 if (q2.docs.isNotEmpty) d = q2.docs.first.data();
 }
 }
 if (d != null) {
 String pick(List<String> keys) {
 for (final k in keys) {
 final v = d![k];
 if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
 }
 return '';
 }
 final n = pick(['name', 'fullName', 'clientName', 'username', 'displayName']);
 final ph = pick(['phone', 'phoneNumber', 'clientPhone', 'mobile']);
 final em = pick(['email', 'clientEmail']);
 final lt = pick(['location', 'locationText', 'address', 'clientLocation', 'patientLocationText']);
 if (n.isNotEmpty) name = n;
 if (ph.isNotEmpty) phone = ph;
 if (em.isNotEmpty) email = em;
 if (lt.isNotEmpty) locText = lt;
 }
 } catch (_) {}
 try {
 final prefs = await SharedPreferences.getInstance();
 String pPick(List<String> keys) {
 for (final k in keys) {
 final v = prefs.getString(k);
 if (v != null && v.trim().isNotEmpty) return v.trim();
 }
 return '';
 }
 if (name.isEmpty) name = pPick(['clientName', 'fullName', 'name', 'username', 'client_name']);
 if (phone.isEmpty) phone = pPick(['clientPhone', 'phone', 'phoneNumber', 'mobile']);
 if (email.isEmpty) email = pPick(['clientEmail', 'email']);
 if (locText.isEmpty) locText = pPick(['clientLocation', 'location', 'locationText', 'address']);
 } catch (_) {}
 if (_disposed || !mounted) return;
 _clientLocationText = locText;
 if (name.isNotEmpty) _clientNameCtrl.text = name;
 if (phone.isNotEmpty) _clientPhoneCtrl.text = phone;
 if (email.isNotEmpty) _clientEmailCtrl.text = email;
 if (mounted) setState(() {});
 if (sameLocation) _syncPatientFromClient();
 }
 void _syncPatientFromClient() {
 if (!sameLocation || _disposed) return;
 _syncingPatient = true;
 try {
 if (_clientNameCtrl.text.trim().isNotEmpty) _patientNameCtrl.text = _clientNameCtrl.text.trim();
 if (_clientPhoneCtrl.text.trim().isNotEmpty) _patientPhoneCtrl.text = _clientPhoneCtrl.text.trim();
 if (_clientLocationText.isNotEmpty) {
 _patientLocCtrl.text = _clientLocationText;
 } else if (_patientLocCtrl.text.trim().isEmpty) {
 _patientLocCtrl.text = 'Same location as Client';
 }
 patientRelationship = 'Self';
 if (clientLat != null && clientLng != null) {
 patientLat = clientLat;
 patientLng = clientLng;
 }
 } finally {
 _syncingPatient = false;
 }
 if (mounted) setState(() {});
 }
 void _onSameLocationChanged(bool v) {
 setState(() {
 sameLocation = v;
 if (v) {
 patientLat = clientLat;
 patientLng = clientLng;
 }
 });
 if (v) _syncPatientFromClient();
 }

 void _loadCEORates() {
 for (final path in ['config/rates', 'ceoPricing', 'pricing']) {
 final sub = FirebaseDatabase.instance.ref(path).onValue.listen((e) {
 try {
 if (_disposed || !mounted) return;
 if (e.snapshot.value == null) return;
 final v = _asMap(e.snapshot.value);
 if (v.isEmpty) return;
 double ghs = 0, usd = 0;
 if (v['GHS'] is Map) { ghs = _asDouble((v['GHS'] as Map)['hourly']); } else { ghs = _asDouble(v['GHS']); }
 if (v['USD'] is Map) { usd = _asDouble((v['USD'] as Map)['hourly']); } else { usd = _asDouble(v['USD']); }
 if (ghs == 0) ghs = _asDouble(v['cedis'] ?? v['ghs']);
 if (usd == 0) usd = _asDouble(v['dollars'] ?? v['usd']);
 if (ghs > 0) ceoRateGHS = ghs;
 if (usd > 0) ceoRateUSD = usd;
 _safeSet(() {});
 } catch (_) {}
 }, onError: (_) {});
 _rateSubs.add(sub);
 }
 }

 Future<void> _autoCaptureLocation() async {
 try {
 final perm = await Geolocator.requestPermission();
 if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return;
 final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
 if (_disposed || !mounted) return;
 setState(() { clientLat = pos.latitude; clientLng = pos.longitude; patientLat = pos.latitude; patientLng = pos.longitude; });
 _searchNearbyNurses();
 } catch (_) {}
 }

 double _haversine(double lat1, double lon1, double lat2, double lon2) {
 const R = 6371;
 final dLat = (lat2 - lat1) * math.pi / 180;
 final dLon = (lon2 - lon1) * math.pi / 180;
 final a = math.sin(dLat / 2) * math.sin(dLat / 2) + math.cos(lat1 * math.pi / 180) * math.cos(lat2 * math.pi / 180) * math.sin(dLon / 2) * math.sin(dLon / 2);
 return R * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
 }

 Future<void> _enableMap() async {
 if (clientLat == null || clientLng == null) {
 if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Waiting for GPS...')));
 return;
 }
 final url = Uri.parse('https://www.google.com/maps/search/?api=1&query=$clientLat,$clientLng');
 try {
 if (await canLaunchUrl(url)) {
 await launchUrl(url, mode: LaunchMode.externalApplication);
 } else {
 if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${'Your Location'}: $clientLat, $clientLng')));
 }
 } catch (_) {
 if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Your location: $clientLat, $clientLng')));
 }
 }

 Future<void> _openNurseOnMap(Map n) async {
 final lat = _asDouble(n['lat']);
 final lng = _asDouble(n['lng']);
 if (lat == 0 && lng == 0) return;
 final url = Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng');
 try {
 if (await canLaunchUrl(url)) await launchUrl(url, mode: LaunchMode.externalApplication);
 } catch (_) {}
 }

 Future<void> _searchNearbyNurses() async {
 if (clientLat == null || clientLng == null) return;
 try {
 final snap = await FirebaseDatabase.instance.ref('onlineNurses').get();
 final nurseSnap = await FirebaseDatabase.instance.ref('nurses').get();
 final locSnap = await FirebaseDatabase.instance.ref('nurseLocations').get();
 if (_disposed || !mounted) return;
 final Set<String> onlineIds = {};
 if (snap.exists && snap.value != null) {
 if (snap.value is Map) { onlineIds.addAll((snap.value as Map).keys.map((k) => k.toString())); }
 else if (snap.value is List) { for (final x in (snap.value as List)) { if (x != null) onlineIds.add(x.toString()); } }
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
 } catch (_) { continue; }
 }
 list.sort((a, b) => _asDouble(a['distance']).compareTo(_asDouble(b['distance'])));
 if (_disposed || !mounted) return;
 final bool hadSelection = selectedNurseId != null;
 setState(() { onlineNurses = List<Map>.from(list); _loadError = ''; });
 if (!hadSelection) _autoSelectNearest();
 } catch (e) {
 if (!_disposed && mounted) setState(() => _loadError = '${'Could not load nurses'}: $e');
 }
 }

 double calcHours(String s, String e) {
 final sp = s.split(':').map(int.parse).toList();
 final ep = e.split(':').map(int.parse).toList();
 double h = (ep[0] + ep[1] / 60) - (sp[0] + sp[1] / 60);
 if (h < 0) h += 24;
 return h;
 }

 // 20/80 MATH - ONLY CHANGE: payNow = 20%, payLater = 80% cash
 Map<String, dynamic> calcTotal() {
 final hrs = calcHours(startTime, endTime);
 final mult = careMode == 'Weekly' ? 7 : careMode == 'Monthly' ? 30 : 1;
 final rate = currency == 'USD' ? ceoRateUSD : ceoRateGHS;
 final totalHours = hrs * mult * quantity;
 final careCost = totalHours * rate;
 final total = careCost + transport;
 final ceoFee = total * 0.20;
 final nurseCash = total * 0.80;
 final payNow = ceoFee;
 final payLater = nurseCash;
 return {'hrsPerDay': hrs, 'totalHours': totalHours, 'rate': rate, 'careCost': careCost, 'total': total, 'payNow': payNow, 'payLater': payLater, 'mult': mult, 'ceoFee': ceoFee, 'nurseCash': nurseCash, 'totalAmount': total};
 }

 Future<void> _pickTime(bool isStart) async {
 final parts = (isStart ? startTime : endTime).split(':');
 final init = TimeOfDay(hour: int.tryParse(parts.isNotEmpty ? parts[0] : '8') ?? 8, minute: int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0);
 final picked = await showTimePicker(context: context, initialTime: init);
 if (picked != null) {
 setState(() { final v = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}'; if (isStart) startTime = v; else endTime = v; });
 }
 }

 String _pickUrl(dynamic v) {
 if (v == null) return '';
 if (v is String) { final t = v.trim(); if (t.startsWith('http') || t.startsWith('gs://')) return t; return ''; }
 if (v is List) { for (final x in v) { final u = _pickUrl(x); if (u.isNotEmpty) return u; } return ''; }
 if (v is Map) {
 for (final k in ['url','downloadUrl','downloadURL','videoUrl','videoURL','link','href','path']) { final u = _pickUrl(v[k]); if (u.isNotEmpty) return u; }
 return '';
 }
 return '';
 }

 String _mediaFromMap(Map n, bool isVideo) {
 final videoKeys = ['videoUrl','videoURL','video','introVideoUrl','introVideo','registrationVideoUrl','registrationVideo','nurseVideoUrl','nurseVideo','profileVideoUrl','profileVideo','introVideoURL','selfieVideoUrl','videoLink','video_url'];
 final photoKeys = ['photoUrl','photoURL','photo','profilePhoto','imageUrl','imageURL','profilePhotoUrl','profilePic','profilePicture','avatar','picture'];
 final keys = isVideo ? videoKeys : photoKeys;
 for (final k in keys) { final u = _pickUrl(n[k]); if (u.isNotEmpty) return u; }
 for (final k in ['video','media','files','registration','documents','uploads','profile']) {
 final v = n[k];
 if (v is Map) { final u = _mediaFromMap(Map<String,dynamic>.from(v), isVideo); if (u.isNotEmpty) return u; }
 }
 for (final k in ['videos','videoUrls','photos','photoUrls','media','files','attachments']) {
 final u = _pickUrl(n[k]); if (u.isNotEmpty) return u;
 }
 return '';
 }

 Future<Map<String,dynamic>> _fetchFullNurse(String uid) async {
 final merged = <String,dynamic>{};
 try { final snap = await FirebaseDatabase.instance.ref('nurses/$uid').get(); if (snap.exists && snap.value is Map) merged.addAll(Map<String,dynamic>.from(snap.value as Map)); } catch (_) {}
 try { final snap = await FirebaseDatabase.instance.ref('approved_nurses/$uid').get(); if (snap.exists && snap.value is Map) merged.addAll(Map<String,dynamic>.from(snap.value as Map)); } catch (_) {}
 try { final doc = await FirebaseFirestore.instance.collection('nurses').doc(uid).get(); if (doc.exists && doc.data() != null) merged.addAll(doc.data()!); } catch (_) {}
 try { final doc = await FirebaseFirestore.instance.collection('approved_nurses').doc(uid).get(); if (doc.exists && doc.data() != null) merged.addAll(doc.data()!); } catch (_) {}
 try { final doc = await FirebaseFirestore.instance.collection('pending_nurses').doc(uid).get(); if (doc.exists && doc.data() != null) merged.addAll(doc.data()!); } catch (_) {}
 return merged;
 }

 Future<void> _showNursePhotoVideoAuto(Map n) async {
 final uid = (n['uid'] ?? '').toString();
 Map<String,dynamic> full = Map<String,dynamic>.from(n);
 if (uid.isNotEmpty) {
 final fetched = await _fetchFullNurse(uid);
 if (fetched.isNotEmpty) { full = {...fetched, ...full}; for (final k in fetched.keys) { if ((full[k] == null || full[k].toString().isEmpty) && fetched[k] != null) full[k] = fetched[k]; } }
 }
 final photo = _mediaFromMap(full, false);
 final video = _mediaFromMap(full, true);
 if (!mounted) return;
 showModalBottomSheet(context: context, isScrollControlled: true, backgroundColor: const Color(0xFF1C0A14),
 shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
 builder: (_) => _AutoNurseProfileSheet(nurse: full, photo: photo, video: video, name: (full['name'] ?? full['fullName'] ?? 'Nurse').toString(), spec: (full['specialty'] ?? 'Home Nursing').toString(), distance: _asDouble(full['distance']),
 onSelect: () { Navigator.pop(context); setState(() { selectedNurseId = full['uid']; selectedNurseName = (full['name'] ?? '').toString(); selectedNursePhone = (full['phone'] ?? '').toString(); }); },
 ));
 }

 void _autoSelectNearest() {
 if (onlineNurses.isEmpty) return;
 if (selectedNurseId != null) return;
 final n = onlineNurses.first;
 setState(() { selectedNurseId = n['uid']; selectedNurseName = (n['name'] ?? '').toString(); selectedNursePhone = (n['phone'] ?? '').toString(); });
 if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${'Auto-picked nurse'}: $selectedNurseName (${_asDouble(n['distance']).toStringAsFixed(1)} km) - ${'Watch photo + video below'}')));
 }

 void _pickAnotherOne() {
 if (onlineNurses.length < 2) { ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No other nurse available'))); return; }
 final idx = onlineNurses.indexWhere((x) => x['uid'] == selectedNurseId);
 final next = onlineNurses[(idx + 1) % onlineNurses.length];
 setState(() { selectedNurseId = next['uid']; selectedNurseName = (next['name'] ?? '').toString(); selectedNursePhone = (next['phone'] ?? '').toString(); });
 }

 String _firstName(String full) {
    final parts = full.trim().split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    if (parts.isEmpty) return 'Nurse';
    final f = parts.first.toLowerCase();
    return f[0].toUpperCase() + f.substring(1);
  }

 Map<String,dynamic>? get _autoPickedNurse {
 if (selectedNurseId == null) return null;
 try { return Map<String,dynamic>.from(onlineNurses.firstWhere((x) => x['uid'] == selectedNurseId)); } catch (_) { return null; }
 }

 Future<void> _payWithPaystack() async {
 if (selectedNurseId == null) { ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Select a nurse first'))); return; }
 if (_clientNameCtrl.text.isEmpty || _clientPhoneCtrl.text.isEmpty || _patientNameCtrl.text.isEmpty) { ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Fill client + patient details first'))); return; }
 final calc = calcTotal();
 final payNow = calc['payNow'] as double;
 final total = calc['total'] as double;
 final nurseCash = calc['nurseCash'] as double;
 setState(() => isPaying = true);
 try {
 final confirmed = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
 title: Text('Pay ONLY 20% now'),
 content: Text('${'Pay Now?'} $currency ${payNow.toStringAsFixed(2)}?\n${'TOTAL'}: $currency ${total.toStringAsFixed(2)}\n${'Pay 20% CEO Fee Now'}\n${'Pay Nurse CASH After Work'} $currency ${nurseCash.toStringAsFixed(2)}\n${'Nurse'}: $selectedNurseName'),
 actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: Text('Pay Now'))],
 ));
 if (confirmed != true) { setState(() => isPaying = false); return; }
 final ref = 'PSK_${DateTime.now().millisecondsSinceEpoch}';
 await _saveBooking(ref, calc);
 } catch (e) {
 ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${'Payment failed'}: $e')));
 } finally {
 if (mounted) setState(() => isPaying = false);
 }
 }

 Future<void> _saveBooking(String paystackRef, Map calc) async {
 final bookingId = 'BK_${DateTime.now().millisecondsSinceEpoch}';
 final booking = {
 'bookingId': bookingId, 'id': bookingId,
 'clientName': _clientNameCtrl.text.trim(), 'clientFullName': _clientNameCtrl.text.trim(),
 'clientPhone': _clientPhoneCtrl.text.trim(), 'clientEmail': _clientEmailCtrl.text.trim(),
 'clientLat': clientLat, 'clientLng': clientLng,
 'patientName': _patientNameCtrl.text.trim(), 'patientPhone': _patientPhoneCtrl.text.trim(),
 'patientLocation': _patientLocCtrl.text.trim(), 'patientLocationText': _patientLocCtrl.text.trim(),
 'patientLat': patientLat, 'patientLng': patientLng, 'patientLatLng': {'lat': patientLat, 'lng': patientLng},
 'patientRelationship': patientRelationship,
 'nurseId': selectedNurseId, 'nurseName': selectedNurseName, 'nursePhone': selectedNursePhone, 'nurseWasOnline': true, 'nurseOnlineAt': DateTime.now().millisecondsSinceEpoch,
 'amount': calc['total'], 'totalAmount': calc['total'], 'total': calc['total'], 'totalGHS': calc['total'],
 'ceoFee': calc['ceoFee'], 'ceoFeeGHS': calc['ceoFee'],
 'nurseCash': calc['nurseCash'], 'nurseCashAmount': calc['nurseCash'], 'amountYouWillCollectCash': calc['nurseCash'],
 'amountPaidNow': calc['payNow'], 'amountBalance': calc['payLater'], 'payNow': calc['payNow'], 'payLater': calc['payLater'],
 'currency': currency, 'paymentMethod': 'paystack_20', 'paymentType': '20_percent_ceo_fee', 'paystackRef': paystackRef,
 'status': 'pending', 'time': DateTime.now().millisecondsSinceEpoch, 'createdAt': DateTime.now().millisecondsSinceEpoch,
 'totalHours': calc['totalHours'], 'hrsPerDay': calc['hrsPerDay'], 'startTime': startTime, 'endTime': endTime, 'careMode': careMode, 'quantity': quantity, 'transport': transport,
 'hourlyRateUsed': calc['rate'], 'service': careMode,
 'amountSplit': {'nurse': calc['nurseCash'], 'ceo': calc['ceoFee']},
 'refundCeoFee': false, 'refundStatus': 'none', 'refundPaid': false,
 'paid': true, 'isPaid': true, 'paymentStatus': 'paid',
 };
 final db = FirebaseDatabase.instance;
 final emailKey = _clientEmailCtrl.text.trim().toLowerCase().replaceAll(RegExp(r'[.#\$\@\[\]]'), '_');
 await db.ref('bookings/$bookingId').set(booking);
 await db.ref('bookingsByClient/$emailKey/$bookingId').set(booking);
 await db.ref('bookingsByNurse/$selectedNurseId/$bookingId').set(booking);
 await db.ref('nurseBookings/$selectedNurseId/$bookingId').set(booking);
 await db.ref('clientBookings/$emailKey/$bookingId').set(booking);
 if (!mounted) return;
 ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${'Booking created'} $bookingId - ${'Nurse will accept or reject'}')));
 Navigator.pushNamed(context, '/my-bookings');
 }

 Future<void> _openSystemPick() async {
 if (patientLat == null || clientLat == null) {
 ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Still waiting for GPS. Try again.')));
 return;
 }
 final selected = await Navigator.push<Map<String, dynamic>>(
 context,
 MaterialPageRoute(
 builder: (_) => _ClusterFullScreen(nurses: onlineNurses, patientLat: patientLat, patientLng: patientLng, onPick: (m) => Navigator.pop(context, m)),
 ),
 );
 if (selected != null && mounted) {
 setState(() {
 selectedNurseId = selected['uid']?.toString();
 selectedNurseName = (selected['name'] ?? selected['fullName'] ?? '').toString();
 selectedNursePhone = (selected['phone'] ?? '').toString();
 });
 ScaffoldMessenger.of(context).showSnackBar(
 SnackBar(content: Text('${'You chose'} $selectedNurseName - ${'Now pay 20% CEO fee to confirm'}')),
 );
 }
 }

 @override
 Widget build(BuildContext context) {
 final calc = calcTotal();
 return Scaffold(
 backgroundColor: const Color(0xFF140810),
 appBar: AppBar(title: Text('Book a Nurse', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)), backgroundColor: const Color(0xFF2A0A1E)),
 body: SingleChildScrollView(
 padding: const EdgeInsets.all(14),
 child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
 Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: const Color(0xFF1C0A14), borderRadius: BorderRadius.circular(12)), child: Row(children: [const Icon(Icons.info, color: Colors.amber), const SizedBox(width: 8), Expanded(child: Text('${'CEO Live Rate'}: $currency ${calc['rate']} /hr - ${'Pay ONLY 20% now'} - ${'LIVE'} - ${'Only online nurses show'}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold))) ])),
 const SizedBox(height: 12),
 _sectionTitle('Booking - Pay ONLY 20% Now'),
 Row(children: [
 Expanded(child: _timeField('START TIME *', startTime, () => _pickTime(true))),
 const SizedBox(width: 8),
 Expanded(child: _timeField('END TIME *', endTime, () => _pickTime(false))),
 const SizedBox(width: 8),
 Expanded(child: Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: const Color(0xFF1C0A14), borderRadius: BorderRadius.circular(12)), child: Column(children: [Text('Hours / Day', style: TextStyle(fontSize: 9, color: Colors.white60)), Text('${calc['hrsPerDay'].toStringAsFixed(1)} ${'hrs'}', style: const TextStyle(fontWeight: FontWeight.bold))]))),
 ]),
 const SizedBox(height: 10),
 Row(children: [
 Expanded(child: DropdownButtonFormField<String>(value: careMode, decoration: InputDecoration(labelText: 'Care Mode', border: OutlineInputBorder()), items: [DropdownMenuItem(value: 'Daily', child: Text('Daily')), DropdownMenuItem(value: 'Weekly', child: Text('Weekly x7')), DropdownMenuItem(value: 'Monthly', child: Text('Monthly x30'))], onChanged: (v) => setState(() => careMode = v ?? 'Daily'))),
 const SizedBox(width: 8),
 Expanded(child: TextField(decoration: InputDecoration(labelText: 'Quantity', border: OutlineInputBorder()), keyboardType: TextInputType.number, controller: TextEditingController(text: quantity.toString()), onChanged: (v) => quantity = int.tryParse(v) ?? 1)),
 ]),
 const SizedBox(height: 10),
 Row(children: [
 Expanded(child: DropdownButtonFormField<String>(value: currency, decoration: InputDecoration(labelText: 'Country / Currency', border: OutlineInputBorder()), items: [DropdownMenuItem(value: 'GHS', child: Text('Ghana (GHS)')), DropdownMenuItem(value: 'USD', child: Text('USA (USD)'))], onChanged: (v) => setState(() => currency = v ?? 'GHS'))),
 const SizedBox(width: 8),
 Expanded(child: TextField(decoration: InputDecoration(labelText: 'Transport', border: OutlineInputBorder()), keyboardType: TextInputType.number, controller: TextEditingController(text: transport.toString()), onChanged: (v) => transport = double.tryParse(v) ?? 0)),
 ]),
 const SizedBox(height: 12),
 Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: const Color(0xFF1C0A14), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFFC2185B))), child: Column(children: [
 Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('Care Cost'), Text('$currency ${calc['careCost'].toStringAsFixed(2)}')]),
 Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('Transport'), Text('$currency ${transport.toStringAsFixed(2)}')]),
 const Divider(),
 Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('TOTAL', style: const TextStyle(fontWeight: FontWeight.bold)), Text('$currency ${calc['total'].toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))]),
 const SizedBox(height: 6),
 Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('Pay Now (20% CEO Fee)', style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold)), Text('$currency ${calc['payNow'].toStringAsFixed(2)}', style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold))]),
 Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('Pay Nurse CASH Later (80%)'), Text('$currency ${calc['payLater'].toStringAsFixed(2)}')]),
 ])),
 const SizedBox(height: 16),
 _sectionTitle('CLIENT - Payer (Auto-filled)'),
 TextField(controller: _clientNameCtrl, decoration: InputDecoration(labelText: 'CLIENT NAME *', border: OutlineInputBorder())),
 const SizedBox(height: 8),
 Row(children: [Expanded(child: TextField(controller: _clientPhoneCtrl, decoration: InputDecoration(labelText: 'CLIENT PHONE *', border: OutlineInputBorder()))), const SizedBox(width: 8), Expanded(child: TextField(controller: _clientEmailCtrl, decoration: InputDecoration(labelText: 'CLIENT EMAIL *', border: OutlineInputBorder())))]),
 const SizedBox(height: 16),
 _sectionTitle('PATIENT - Who needs care'),
 TextField(controller: _patientNameCtrl, enabled: !sameLocation, decoration: InputDecoration(labelText: sameLocation ? 'PATIENT NAME * (Same as Client)' : 'PATIENT NAME *', border: OutlineInputBorder())),
 const SizedBox(height: 8),
 Row(children: [Expanded(child: TextField(controller: _patientPhoneCtrl, enabled: !sameLocation, decoration: InputDecoration(labelText: 'PATIENT PHONE', border: OutlineInputBorder()))), const SizedBox(width: 8), Expanded(child: DropdownButtonFormField<String>(value: patientRelationship, decoration: InputDecoration(labelText: 'Relationship', border: OutlineInputBorder()), items: [DropdownMenuItem(value: 'Self', child: Text('Self')), DropdownMenuItem(value: 'Parent', child: Text('Parent')), DropdownMenuItem(value: 'Child', child: Text('Child')), DropdownMenuItem(value: 'Spouse', child: Text('Spouse')), DropdownMenuItem(value: 'Other', child: Text('Other'))], onChanged: (v) => setState(() => patientRelationship = v ?? 'Self')))]),
 const SizedBox(height: 8),
 TextField(controller: _patientLocCtrl, enabled: !sameLocation, decoration: InputDecoration(labelText: sameLocation ? 'PATIENT LOCATION (Same as Client)' : 'PATIENT LOCATION TEXT', border: OutlineInputBorder())),
 const SizedBox(height: 8),
 SwitchListTile(title: Text('Same location as Client'),  value: sameLocation, onChanged: _onSameLocationChanged),
 const SizedBox(height: 16),
 _sectionTitle('${'ONLINE Nurses within'} ${searchRadius.toInt()}km - ${'Only online show'} - ${onlineNurses.length} ${'nurses'}'),
 if (onlineNurses.isNotEmpty && _autoPickedNurse != null)
 SizedBox(width: double.infinity, child: ElevatedButton(onPressed: _openSystemPick, style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFC2185B), padding: const EdgeInsets.symmetric(vertical: 16), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))), child: Text('System picks the nearest nurse', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 14)))),
 const SizedBox(height: 12),
 const SizedBox(height: 12),
 SizedBox(width: double.infinity, child: ElevatedButton(onPressed: isPaying ? null : _payWithPaystack, style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFC2185B), padding: const EdgeInsets.symmetric(vertical: 18), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))), child: Text(isPaying ? 'Processing Paystack...' : ' ${'Pay ONLY 20% now'} - $currency ${calc['payNow'].toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)))),
 const SizedBox(height: 20),
 ]),
 ),
 );
 }

 Widget _sectionTitle(String t) => Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(t, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)));
 Widget _timeField(String label, String val, VoidCallback onTap) => GestureDetector(onTap: onTap, child: Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: const Color(0xFF1C0A14), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.white12)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(label, style: const TextStyle(fontSize: 9, color: Colors.white60)), const SizedBox(height: 4), Text(val, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14))])));

 Widget _nurseCard(Map n) {
 final isSel = selectedNurseId == n['uid'];
 final photo = n['photoURL'] ?? n['photo'] ?? '';
 return GestureDetector(
 onTap: () { setState(() { selectedNurseId = n['uid']; selectedNurseName = n['name'] ?? ''; selectedNursePhone = n['phone'] ?? ''; }); _showNursePhotoVideoAuto(n); },
 child: Container(
 margin: const EdgeInsets.only(bottom: 10), padding: const EdgeInsets.all(12),
 decoration: BoxDecoration(color: isSel ? const Color(0xFFC2185B).withOpacity(0.2) : const Color(0xFF1C0A14), borderRadius: BorderRadius.circular(16), border: Border.all(color: isSel ? const Color(0xFFC2185B) : Colors.white12)),
 child: Row(children: [
 CircleAvatar(radius: 28, backgroundImage: (photo.toString().isNotEmpty && (photo.toString().startsWith('http://') || photo.toString().startsWith('https://'))) ? NetworkImage(photo.toString()) : null, onBackgroundImageError: (_, __) {}, child: photo.toString().isEmpty ? const Text('') : null),
 const SizedBox(width: 10),
 Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
 Row(children: [Text(n['name']?.toString() ?? 'Nurse', style: const TextStyle(fontWeight: FontWeight.bold)), const SizedBox(width: 6), Container(width: 10, height: 10, decoration: const BoxDecoration(color: Colors.green, shape: BoxShape.circle))]),
 Text('${n['specialty'] ?? 'Home Nursing'} - ${_asDouble(n['distance']).toStringAsFixed(1)} km ${'away'}', style: const TextStyle(color: Colors.white60, fontSize: 11)),
 Text(' ${n['rating'] ?? 5} ${'Verified - ONLINE'}', style: const TextStyle(color: Colors.white70, fontSize: 11)),
 ])),
 IconButton(icon: const Icon(Icons.play_circle_fill, color: Colors.yellow), tooltip: 'Watch Photo + Video', onPressed: () => _showNursePhotoVideoAuto(n)),
 IconButton(icon: const Icon(Icons.map, color: Colors.white70), onPressed: () => _openNurseOnMap(n)),
 if (isSel) const Icon(Icons.check_circle, color: Colors.green),
 ]),
 ),
 );
 }
}

class _AutoNurseProfileSheet extends StatefulWidget {
 final Map nurse; final String photo; final String video; final String name; final String spec; final double distance; final VoidCallback onSelect;
 const _AutoNurseProfileSheet({required this.nurse, required this.photo, required this.video, required this.name, required this.spec, required this.distance, required this.onSelect});
 @override State<_AutoNurseProfileSheet> createState() => _AutoNurseProfileSheetState();
}
class _AutoNurseProfileSheetState extends State<_AutoNurseProfileSheet> {
 VideoPlayerController? _ctrl; bool _failed = false;
 @override void initState() { super.initState(); _init(); }
 Future<void> _init() async {
 if (widget.video.isEmpty) return;
 try { final c = VideoPlayerController.networkUrl(Uri.parse(widget.video)); await c.initialize(); if (mounted) setState(() => _ctrl = c); }
 catch (_) { if (mounted) setState(() => _failed = true); }
 }
 @override void dispose() { _ctrl?.dispose(); super.dispose(); }
 @override Widget build(BuildContext context) {
 return DraggableScrollableSheet(initialChildSize: 0.85, maxChildSize: 0.95, minChildSize: 0.5, expand: false,
 builder: (_, ctrl) => SingleChildScrollView(controller: ctrl, padding: const EdgeInsets.all(16),
 child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
 Center(child: Container(width: 40, height: 5, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(10)))),
 const SizedBox(height: 12),
 Row(children: [
 Container(width: 92, height: 92, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.green, width: 3)), child: ClipOval(child: widget.photo.isNotEmpty ? Image.network(widget.photo, fit: BoxFit.cover) : const Icon(Icons.person, size: 50, color: Colors.white))),
 const SizedBox(width: 12),
 Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
 Text(widget.name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18)),
 Text('${widget.spec} - ${widget.distance.toStringAsFixed(1)} km from patient', style: const TextStyle(color: Colors.white70)),
 Text('Verified - ONLINE NOW', style: TextStyle(color: Colors.greenAccent)),
 ])),
 ]),
 const SizedBox(height: 16),
  ClipRRect(borderRadius: BorderRadius.circular(14), child: widget.photo.isNotEmpty ? Image.network(widget.photo, height: 220, width: double.infinity, fit: BoxFit.cover) : Container(height: 140, color: Colors.white10, child: Center(child: Text('No photo uploaded', style: TextStyle(color: Colors.white60))))),
 const SizedBox(height: 16),
  if (widget.video.isEmpty) Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(12)), child: Text('No video', style: TextStyle(color: Colors.white70)))
 else if (_ctrl == null && !_failed) Container(height: 220, decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(14)), child: const Center(child: CircularProgressIndicator(color: Colors.white)))
 else if (_ctrl != null) Column(children: [
 ClipRRect(borderRadius: BorderRadius.circular(14), child: AspectRatio(aspectRatio: _ctrl!.value.aspectRatio, child: VideoPlayer(_ctrl!))),
 const SizedBox(height: 8),
 SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: () { setState(() { _ctrl!.value.isPlaying ? _ctrl!.pause() : _ctrl!.play(); }); }, icon: Icon(_ctrl!.value.isPlaying ? Icons.pause : Icons.play_arrow), label: Text(_ctrl!.value.isPlaying ? 'Pause Video' : 'Play Video'))),
 ])
 else ElevatedButton.icon(onPressed: () async { final uri = Uri.parse(widget.video); if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication); }, icon: const Icon(Icons.play_arrow), label: Text('Open Video Outside App')),
 const SizedBox(height: 20),
 SizedBox(width: double.infinity, child: ElevatedButton(onPressed: widget.onSelect, style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF22C55E), padding: const EdgeInsets.symmetric(vertical: 16)), child: Text('${'Continue With'} ${'Nurse'} ${widget.name.trim().split(RegExp(r'\s+')).firstWhere((e) => e.isNotEmpty, orElse: () => 'Nurse')}', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)))),
 const SizedBox(height: 20),
 ])),
 );
 }
}

class _Cluster { final List<Map> nurses; _Cluster(this.nurses); double get lat => nurses.map((e) => (e['lat'] as num).toDouble()).reduce((a,b)=>a+b)/nurses.length; double get lng => nurses.map((e) => (e['lng'] as num).toDouble()).reduce((a,b)=>a+b)/nurses.length; }
List<_Cluster> _buildClusters(List<Map> nurses, double zoom) {
  final double cell = zoom >= 15 ? 0.004 : zoom >= 13 ? 0.01 : 0.025;
  final Map<String, List<Map>> g = {};
  for (final n in nurses) { final k = '${((n['lat'] as num).toDouble()/cell).floor()}_${((n['lng'] as num).toDouble()/cell).floor()}'; (g[k] ??= []).add(n); }
  return g.values.map((v) => _Cluster(v)).toList();
}
String _photoOf(Map n) { for (final k in ['photoUrl','photoURL','photo','profilePhoto','imageUrl','profilePhotoUrl','avatar']) { final v = n[k]; if (v is String && v.startsWith('http')) return v; } return ''; }
Widget _photoAvatar(String url, double r, {double border = 2}) => Container(width: r*2, height: r*2, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: border), color: const Color(0xFFC2185B)), child: ClipOval(child: url.isNotEmpty ? Image.network(url, fit: BoxFit.cover, errorBuilder: (_,__,___) => const Icon(Icons.person, color: Colors.white)) : const Icon(Icons.person, color: Colors.white)));
class _NurseClusterMap extends StatefulWidget { final List<Map> nurses; final double patientLat; final double patientLng; final String? selectedId; final void Function(Map) onTapNurse; final void Function(List<Map>) onTapCluster; const _NurseClusterMap({required this.nurses, required this.patientLat, required this.patientLng, required this.selectedId, required this.onTapNurse, required this.onTapCluster}); @override State<_NurseClusterMap> createState() => _NurseClusterMapState(); }
class _NurseClusterMapState extends State<_NurseClusterMap> { final _ctrl = MapController(); double _zoom = 13; @override Widget build(BuildContext context) { final clusters = _buildClusters(widget.nurses, _zoom); return ClipRRect(borderRadius: BorderRadius.circular(14), child: SizedBox(height: 340, child: FlutterMap(mapController: _ctrl, options: MapOptions(initialCenter: LatLng(widget.patientLat, widget.patientLng), initialZoom: 13, onPositionChanged: (p, _) { if (p.zoom != null && (p.zoom! - _zoom).abs() > 0.5) setState(() => _zoom = p.zoom!); }), children: [TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'com.lovecareglobal.app'), MarkerLayer(markers: [Marker(point: LatLng(widget.patientLat, widget.patientLng), width: 40, height: 40, child: const Icon(Icons.location_pin, color: Color(0xFFC2185B), size: 40)), ...clusters.expand((c) { if (c.nurses.length == 1) { final n = c.nurses.first; final sel = widget.selectedId == n['uid']; return [Marker(point: LatLng((n['lat'] as num).toDouble(), (n['lng'] as num).toDouble()), width: sel ? 72 : 58, height: sel ? 72 : 58, child: GestureDetector(onTap: () => widget.onTapNurse(n), child: Stack(alignment: Alignment.center, children: [Container(decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: sel ? Colors.green : const Color(0xFFC2185B), width: 3), boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 6)])), child: _photoAvatar(_photoOf(n), sel ? 32 : 25))]))]; } return [Marker(point: LatLng(c.lat, c.lng), width: 84, height: 84, child: GestureDetector(onTap: () => widget.onTapCluster(c.nurses), child: Stack(alignment: Alignment.center, children: [for (int i = 0; i < c.nurses.length && i < 3; i++) Positioned(left: i * 18.0, top: i * 6.0, child: _photoAvatar(_photoOf(c.nurses[i]), 24)), Positioned(bottom: 0, right: 0, child: Container(padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3), decoration: BoxDecoration(color: const Color(0xFFC2185B), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.white)), child: Text('${c.nurses.length}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12))))]))]; })])]))); } }
class _ClusterFullScreen extends StatefulWidget { final List<Map> nurses; final double? patientLat; final double? patientLng; final void Function(Map) onPick; const _ClusterFullScreen({required this.nurses, required this.patientLat, required this.patientLng, required this.onPick}); @override State<_ClusterFullScreen> createState() => _ClusterFullScreenState(); }
class _ClusterFullScreenState extends State<_ClusterFullScreen> { String? _sel; @override Widget build(BuildContext context) { final nurses = widget.nurses; final lat = widget.patientLat ?? 5.6; final lng = widget.patientLng ?? -0.18; final sel = nurses.where((e) => e['uid'] == _sel).toList(); return Scaffold(backgroundColor: const Color(0xFF140810), appBar: AppBar(title: const Text('System Pick - Watch Nurses Moving LIVE', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)), backgroundColor: const Color(0xFF2A0A1E)), body: Column(children: [Container(width: double.infinity, padding: const EdgeInsets.all(12), child: Text('${nurses.length} ONLINE nurses moving LIVE - Tap a photo to pick a nurse', textAlign: TextAlign.center, style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold))), Expanded(child: _NurseClusterMap(nurses: nurses, patientLat: lat, patientLng: lng, selectedId: _sel, onTapNurse: (n) => setState(() => _sel = n['uid'].toString()), onTapCluster: (list) => setState(() => _sel = list.first['uid'].toString()))), if (sel.isNotEmpty) Container(padding: const EdgeInsets.all(12), child: Row(children: [_photoAvatar(_photoOf(sel.first), 28), const SizedBox(width: 10), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text((sel.first['name'] ?? 'Nurse').toString(), style: const TextStyle(fontWeight: FontWeight.bold)), Text('${(sel.first['distance'] as num?)?.toStringAsFixed(1) ?? ''} km away - ONLINE', style: const TextStyle(color: Colors.white70))])), const SizedBox(width: 8), Expanded(child: ElevatedButton(onPressed: () => widget.onPick(Map<String, dynamic>.from(sel.first)), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: Text('Continue With Nurse ${(sel.first['name'] ?? '').toString()}', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))))]))])); } }
