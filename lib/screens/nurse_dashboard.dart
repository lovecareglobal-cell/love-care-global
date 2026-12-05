import 'dart:async';
import 'dart:convert';
import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;

class NurseDashboardScreen extends StatefulWidget {
  const NurseDashboardScreen({super.key});
  @override
  State<NurseDashboardScreen> createState() => _NurseDashboardScreenState();
}

class _NurseDashboardScreenState extends State<NurseDashboardScreen> with SingleTickerProviderStateMixin {
  String currentNurseId = 'demo-nurse';
  String _gpsPlaceName = '';
  double? _gpsLat, _gpsLng;
  String nurseName = 'Nurse', nurseEmail = '', nursePhone = '', nurseSpecialty = 'General Nursing', photoUrl = '';
  bool isOnline = false;
  String saveStatus = '';
  List<Map> myBookings = [];
  final Set<String> _hiddenIds = {};
  late TabController _tab;
  final AudioPlayer _player = AudioPlayer();
  final Set<String> _seenRing = {};
  StreamSubscription<Position>? _liveGpsSub;
  Timer? _liveGpsTimer;
  bool _liveGpsActive = false;

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 2, vsync: this);
    _loadNurse();
    _startSoundListener();
    _loadHidden();
  }

  @override
  void dispose() {
    _stopLiveGps();
    _player.dispose();
    _tab.dispose();
    super.dispose();
  }

  Future<void> _loadHidden() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _hiddenIds.addAll(p.getStringList('nurse_hidden_history') ?? []));
  }

  Future<void> _hideFromHistory(String id) async {
    final p = await SharedPreferences.getInstance();
    _hiddenIds.add(id);
    await p.setStringList('nurse_hidden_history', _hiddenIds.toList());
    if (mounted) setState(() {});
  }

  double _v(dynamic x) {
    if (x == null) return 0;
    if (x is num) return x.toDouble();
    return double.tryParse(x.toString()) ?? 0;
  }

  double _nurseCash(Map b) {
    double c = _v(b['nurseCash']);
    if (c > 0) return c;
    c = _v(b['nurseCashAmount']);
    if (c > 0) return c;
    c = _v(b['amountYouWillCollectCash']);
    if (c > 0) return c;
    final total = _v(b['totalAmount'] ?? b['total'] ?? b['amount']);
    if (total > 0) return total * 0.80;
    return 0;
  }

  String _nurseCashStr(Map b) {
    final cur = (b['currency'] ?? 'GHS').toString();
    return '$cur ${_nurseCash(b).toStringAsFixed(2)}';
  }

  String _status(Map b) => (b['status'] ?? '').toString().toLowerCase();

  bool _isHistory(Map b) {
    final s = _status(b);
    return s == 'completed' || s == 'done' || s == 'cash_received_by_nurse' || s == 'cash_confirmed_by_client' || s == 'client_confirmed_finished' || s == 'rejected_by_nurse' || s == 'rejected' || s == 'cancelled' || s == 'canceled' || s == 'rated';
  }

  List<Map> get _active => myBookings.where((b) => !_isHistory(b) && !_hiddenIds.contains(b['id'].toString())).toList();
  List<Map> get _history => myBookings.where((b) => _isHistory(b) && !_hiddenIds.contains(b['id'].toString())).toList();

  String _label(Map b) {
    final s = _status(b);
    if (s == 'pending' || s == 'new') return 'PENDING';
    if (s == 'accepted') return 'ACCEPTED';
    if (s == 'arrived' || s == 'on_the_way' || s == 'in_progress') return 'IN PROGRESS';
    if (s == 'work_done_by_nurse' || s == 'work_done') return 'WORK DONE';
    if (s == 'client_confirmed_finished' || s == 'cash_confirmed_by_client') return 'CLIENT CONFIRMED';
    if (s == 'cash_received_by_nurse' || s == 'completed' || s == 'done') return 'COMPLETED';
    if (s == 'rated') return 'COMPLETED • RATED';
    if (s == 'rejected_by_nurse' || s == 'rejected') return 'REJECTED';
    if (s == 'cancelled' || s == 'canceled') return 'CANCELLED';
    return s.toUpperCase();
  }

  Color _labelColor(Map b) {
    final s = _status(b);
    if (s == 'pending' || s == 'new') return Colors.orange;
    if (s == 'accepted') return Colors.green;
    if (s == 'arrived' || s == 'on_the_way' || s == 'in_progress' || s == 'work_done_by_nurse' || s == 'work_done') return Colors.blue;
    if (s == 'client_confirmed_finished' || s == 'cash_confirmed_by_client') return Colors.teal;
    if (s == 'completed' || s == 'done' || s == 'cash_received_by_nurse' || s == 'rated') return Colors.green;
    if (s == 'rejected_by_nurse' || s == 'rejected' || s == 'cancelled' || s == 'canceled') return Colors.red;
    return Colors.grey;
  }

  int _step(Map b) {
    final s = _status(b);
    if (s == 'pending' || s == 'new') return 0;
    if (s == 'accepted') return 1;
    if (s == 'arrived' || s == 'on_the_way' || s == 'in_progress') return 2;
    if (s == 'work_done_by_nurse' || s == 'work_done') return 3;
    if (s == 'client_confirmed_finished' || s == 'cash_confirmed_by_client') return 4;
    if (s == 'cash_received_by_nurse' || s == 'completed' || s == 'done' || s == 'rated') return 5;
    return 0;
  }

  Future<void> _loadNurse() async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instance.currentUser;
    final uid = user?.uid ?? prefs.getString('nurseId') ?? 'demo-nurse';
    currentNurseId = uid;
    nurseName = prefs.getString('nurseName') ?? prefs.getString('fullName') ?? user?.displayName ?? 'Nurse';
    nurseEmail = prefs.getString('nurseEmail') ?? user?.email ?? '';
    nursePhone = prefs.getString('nursePhone') ?? prefs.getString('phone') ?? '';
    nurseSpecialty = prefs.getString('nurseSpecialty') ?? prefs.getString('specialty') ?? 'General Nursing';
    photoUrl = prefs.getString('userPhoto') ?? prefs.getString('photoUrl') ?? prefs.getString('photo') ?? '';
    if (!mounted) return;
    setState(() {});
    try {
      final snap = await FirebaseDatabase.instance.ref('nurses/$uid').get();
      if (snap.exists && snap.value is Map) {
        final m = Map.from(snap.value as Map);
        if (mounted) setState(() {
          nurseName = (m['name'] ?? m['fullName'] ?? nurseName).toString();
          nurseEmail = (m['email'] ?? nurseEmail).toString();
          nursePhone = (m['phone'] ?? nursePhone).toString();
          nurseSpecialty = (m['specialty'] ?? nurseSpecialty).toString();
          photoUrl = (m['photoUrl'] ?? m['photo'] ?? photoUrl).toString();
          isOnline = (m['isOnline'] ?? m['online'] ?? false) == true;
        });
      }
    } catch (_) {}
    _listenBookings();
  }

  void _listenBookings() {
    final uid = currentNurseId;
    final emailKey = nurseEmail.toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    final phone9 = nursePhone.length >= 9 ? nursePhone.substring(nursePhone.length - 9) : nursePhone;
    void merge(dynamic v) {
      if (v == null) return;
      final List<Map> list = [];
      if (v is Map) {
        v.forEach((k, val) {
          if (val is Map) {
            final m = Map.from(val);
            m['id'] ??= k.toString();
            m['bookingId'] ??= k.toString();
            list.add(m);
          }
        });
      }
      if (!mounted) return;
      final byId = <String, Map>{};
      for (final b in myBookings) byId[b['id'].toString()] = b;
      for (final b in list) byId[b['id'].toString()] = {...byId[b['id'].toString()] ?? {}, ...b};
      final merged = byId.values.toList();
      merged.sort((a, b) => _v(b['createdAt'] ?? b['time'] ?? 0).compareTo(_v(a['createdAt'] ?? a['time'] ?? 0)));
      setState(() => myBookings = merged);
    }
    FirebaseDatabase.instance.ref('bookingsByNurse/$uid').onValue.listen((e) => merge(e.snapshot.value));
    FirebaseDatabase.instance.ref('nurseBookings/$uid').onValue.listen((e) => merge(e.snapshot.value));
    FirebaseDatabase.instance.ref('bookings').onValue.listen((e) {
      if (e.snapshot.value is Map) {
        final Map m = Map.from(e.snapshot.value as Map);
        final filtered = <String, dynamic>{};
        m.forEach((k, v) {
          if (v is Map) {
            final nid = (v['nurseId'] ?? v['nurseUid'] ?? '').toString();
            final nphone = (v['nursePhone'] ?? '').toString();
            if (nid == uid || (phone9.isNotEmpty && nphone.contains(phone9)) || (emailKey.isNotEmpty && (v['nurseEmail'] ?? '').toString().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_') == emailKey)) filtered[k] = v;
          }
        });
        merge(filtered);
      }
    });
  }

  Future<void> _updateBooking(Map b, Map<String, dynamic> update) async {
    final id = b['id'].toString();
    final now = DateTime.now().millisecondsSinceEpoch;
    update['lastChangedBy'] = 'nurse';
    update['lastChangedUid'] = currentNurseId;
    update['lastChangedAt'] = now;
    update['updatedAt'] = now;
    final db = FirebaseDatabase.instance;
    await db.ref('bookings/$id').update(update);
    await db.ref('bookingsByNurse/$currentNurseId/$id').update(update);
    await db.ref('nurseBookings/$currentNurseId/$id').update(update);
    final emailKey = (b['clientEmail'] ?? '').toString().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    if (emailKey.isNotEmpty) {
      await db.ref('bookingsByClient/$emailKey/$id').update(update);
      await db.ref('clientBookings/$emailKey/$id').update(update);
    }
    try { await FirebaseFirestore.instance.collection('bookings').doc(id).update(update); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('jobOffers').doc(id).update(update); } catch (_) {}
    await _sendSoundTrigger('client', {'bookingId': id, 'status': update['status'], 'title': 'Booking ${update['status']}'});
  }

  Future<void> _acceptBooking(Map b) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateBooking(b, {'status': 'accepted', 'accepted': true, 'acceptedAt': now, 'nurseName': nurseName});
    await _lockNurse();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Accepted')));
  }

  Future<void> _rejectBooking(Map b) async {
    final c = TextEditingController();
    final reason = await showDialog<String>(context: context, builder: (_) => AlertDialog(title: const Text('Reject this job?'), content: Column(mainAxisSize: MainAxisSize.min, children: [TextField(controller: c, decoration: const InputDecoration(hintText: 'e.g. Too far, busy')), const SizedBox(height: 8), const Text('Client gets FULL 20% refund. You become Available again.', style: TextStyle(fontSize: 11, color: Colors.grey))]), actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')), ElevatedButton(onPressed: () => Navigator.pop(context, c.text), child: const Text('Reject'))]));
    if (reason == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateBooking(b, {'status': 'rejected_by_nurse', 'rejectedAt': now, 'rejectedBy': currentNurseId, 'rejectedByNurseId': currentNurseId, 'rejectedByNurseName': nurseName, 'rejectReason': reason, 'refundCeoFee': true, 'refundStatus': 'refund_due_full_20'});
    await _unlockNurse();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Rejected - Client gets full 20% refund')));
  }

  Future<void> _arrived(Map b) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateBooking(b, {'status': 'arrived', 'arrivedAt': now, 'inProgress': true});
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('You arrived - Work started')));
  }

  Future<void> _workDone(Map b) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Work Done?'), content: const Text('Client will be asked to confirm work is done.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not Yet')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Work Done'))]));
    if (ok != true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateBooking(b, {'status': 'work_done_by_nurse', 'workDoneAt': now, 'workDoneByNurse': true, 'needsClientConfirm': true});
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Work Done sent - Waiting for client to confirm')));
  }

  Future<void> _confirmCashReceived(Map b) async {
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Confirm Cash Received?'), content: Text('Confirm client paid you CASH: ${_nurseCashStr(b)}\nAfter this, client will be asked to rate you.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not Yet')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes, Cash Received'))]));
    if (confirm != true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateBooking(b, {'status': 'cash_received_by_nurse', 'cashPaidToNurse': true, 'nurseCashPaid': true, 'cashConfirmedByNurse': true, 'cashConfirmedAt': now, 'completedAt': now, 'completed': true, 'needsRating': true, 'ratingRequestedAt': now});
    await _unlockNurse();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Cash confirmed - Client will rate you - Job moved to History')));
  }

  Future<void> _lockNurse() async {
    final uid = currentNurseId;
    final now = DateTime.now().millisecondsSinceEpoch;
    final m = {'isOnline': true, 'online': true, 'status': 'busy', 'availability': 'busy', 'updatedAt': now};
    final db = FirebaseDatabase.instance;
    await db.ref('nurses/$uid').update(m);
    await db.ref('allNurses/$uid').update(m);
  }

  Future<void> _unlockNurse() async {
    final uid = currentNurseId;
    final now = DateTime.now().millisecondsSinceEpoch;
    final m = {'status': 'available', 'availability': 'available', 'updatedAt': now};
    final db = FirebaseDatabase.instance;
    await db.ref('nurses/$uid').update(m);
    await db.ref('allNurses/$uid').update(m);
  }

  Future<void> _toggleOnline(bool v) async {
    setState(() => isOnline = v);
    final uid = currentNurseId;
    final now = DateTime.now().millisecondsSinceEpoch;
    final db = FirebaseDatabase.instance;
    if (v) {
      try {
        final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high).timeout(const Duration(seconds: 3));
        _gpsLat = pos.latitude; _gpsLng = pos.longitude;
        try {
          final p = await placemarkFromCoordinates(pos.latitude, pos.longitude).timeout(const Duration(seconds: 3));
          if (p.isNotEmpty) _gpsPlaceName = '${p.first.locality ?? ''}, ${p.first.administrativeArea ?? ''}';
        } catch (_) {}
      } catch (_) {}
      final m = {'isOnline': true, 'online': true, 'status': 'available', 'availability': 'available', 'nurseId': uid, 'name': nurseName, 'email': nurseEmail, 'phone': nursePhone, 'specialty': nurseSpecialty, 'photoUrl': photoUrl, 'lat': _gpsLat, 'lng': _gpsLng, 'latitude': _gpsLat, 'longitude': _gpsLng, 'locationName': _gpsPlaceName, 'lastSeen': now, 'updatedAt': now};
      await db.ref('onlineNurses/$uid').set(m);
      await db.ref('nursePresence/$uid').set({'online': true, 'lastSeen': now});
      await db.ref('liveNurseLocations/$uid').set(m);
      await db.ref('liveNurses/$uid').set(m);
      await db.ref('nurses/$uid').update(m);
      await db.ref('allNurses/$uid').update(m);
      _startLiveGps();
    } else {
      await db.ref('onlineNurses/$uid').remove();
      await db.ref('liveNurseLocations/$uid').remove();
      await db.ref('liveNurses/$uid').remove();
      await db.ref('liveTracking/$uid').remove();
      await db.ref('nurseLocations/$uid').remove();
      await db.ref('nursePresence/$uid').set({'online': false, 'lastSeen': now});
      await db.ref('nurses/$uid').update({'isOnline': false, 'online': false, 'status': 'offline', 'updatedAt': now});
      await db.ref('allNurses/$uid').update({'isOnline': false, 'online': false, 'status': 'offline', 'updatedAt': now});
      _stopLiveGps();
    }
    if (mounted) setState(() => saveStatus = v ? 'ONLINE' : 'OFFLINE');
  }

  void _startLiveGps() {
    if (_liveGpsActive) return;
    _liveGpsActive = true;
    _liveGpsTimer = Timer.periodic(const Duration(seconds: 10), (_) async {
      try {
        final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high).timeout(const Duration(seconds: 5));
        final now = DateTime.now().millisecondsSinceEpoch;
        final m = {'lat': pos.latitude, 'lng': pos.longitude, 'latitude': pos.latitude, 'longitude': pos.longitude, 'updatedAt': now, 'lastSeen': now};
        final db = FirebaseDatabase.instance;
        await db.ref('liveNurseLocations/$currentNurseId').update(m);
        await db.ref('liveNurses/$currentNurseId').update(m);
        await db.ref('nurses/$currentNurseId').update(m);
      } catch (_) {}
    });
  }

  void _stopLiveGps() {
    _liveGpsActive = false;
    _liveGpsTimer?.cancel();
    _liveGpsSub?.cancel();
  }

  void _startSoundListener() {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    FirebaseDatabase.instance.ref('bookings').onChildChanged.listen((e) async {
      try {
        if (e.snapshot.value is! Map) return;
        final m = Map.from(e.snapshot.value as Map);
        final nid = (m['nurseId'] ?? m['nurseUid'] ?? '').toString();
        if (nid != currentNurseId && nid != uid) return;
        if ((m['lastChangedBy'] ?? '') == 'nurse') return;
        final changedAt = _v(m['lastChangedAt'] ?? m['updatedAt'] ?? 0);
        if (changedAt > 0 && DateTime.now().millisecondsSinceEpoch - changedAt.toInt() > 120000) return;
        final key = '${m['id']}_${m['lastChangedAt']}';
        if (_seenRing.contains(key)) return;
        _seenRing.add(key);
        await _player.play(AssetSource('sounds/booking.mp3'));
      } catch (_) {}
    });
  }

  Future<void> _sendSoundTrigger(String target, Map<String, dynamic> data) async {
    try {
      final db = FirebaseDatabase.instance;
      final key = db.ref('soundTriggers').push().key;
      if (key == null) return;
      await db.ref('soundTriggers/$key').set({...data, 'target': target, 'fromNurse': currentNurseId, 'createdAt': DateTime.now().millisecondsSinceEpoch});
      Future.delayed(const Duration(seconds: 5), () => db.ref('soundTriggers/$key').remove());
    } catch (_) {}
  }

  Widget _timeline(Map b) {
    final labels = ['Pending', 'Accepted', 'Arrived', 'Work Done', 'Client OK', 'Cash + Rated'];
    final cur = _step(b);
    final isRejected = _status(b) == 'rejected_by_nurse' || _status(b) == 'rejected';
    if (isRejected) return Container(padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: Colors.red.withOpacity(0.12), borderRadius: BorderRadius.circular(10)), child: const Text('REJECTED — Client gets full 20% refund', style: TextStyle(color: Colors.redAccent, fontSize: 11, fontWeight: FontWeight.bold)));
    return Row(children: List.generate(labels.length, (i) {
      final done = i <= cur;
      return Expanded(child: Column(children: [
        Container(width: 22, height: 22, decoration: BoxDecoration(shape: BoxShape.circle, color: done ? Colors.green : Colors.white24, border: Border.all(color: done ? Colors.green : Colors.white38)), child: Icon(done ? Icons.check : Icons.circle, size: 12, color: Colors.white)),
        const SizedBox(height: 3),
        Text(labels[i], textAlign: TextAlign.center, style: TextStyle(fontSize: 8, color: done ? Colors.greenAccent : Colors.white54, fontWeight: done ? FontWeight.bold : FontWeight.normal)),
      ]));
    }));
  }

  Widget _bookingCard(Map b, {bool history = false}) {
    final s = _status(b);
    final rated = b['rating'] != null || b['nurseRating'] != null;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(14), border: Border.all(color: _labelColor(b).withOpacity(0.4))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('${b['id']} — ${b['clientName'] ?? 'Client'}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13))),
          Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), decoration: BoxDecoration(color: _labelColor(b), borderRadius: BorderRadius.circular(20)), child: Text(_label(b), style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold))),
        ]),
        const SizedBox(height: 4),
        Text('Service: ${b['service'] ?? b['serviceType'] ?? ''}', style: const TextStyle(color: Colors.white60, fontSize: 11)),
        if ((b['patientLocation'] ?? b['clientLocation'] ?? '').toString().isNotEmpty) Text('Location: ${b['patientLocation'] ?? b['clientLocation']}', style: const TextStyle(color: Colors.white60, fontSize: 11)),
        const SizedBox(height: 8),
        _timeline(b),
        const SizedBox(height: 8),
        Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: history && (s == 'completed' || s == 'done' || s == 'cash_received_by_nurse' || s == 'rated') ? const Color(0xFF22C55E).withOpacity(0.12) : const Color(0xFFFACC15).withOpacity(0.08), borderRadius: BorderRadius.circular(12)), child: Row(children: [
          Icon(history && (s == 'completed' || s == 'done' || s == 'cash_received_by_nurse' || s == 'rated') ? Icons.check_circle : Icons.money, color: history ? Colors.greenAccent : const Color(0xFFFACC15), size: 18),
          const SizedBox(width: 6),
          Expanded(child: Text(history && (s == 'completed' || s == 'done' || s == 'cash_received_by_nurse' || s == 'rated') ? 'Collected: ${_nurseCashStr(b)}' : 'To Collect CASH after work: ${_nurseCashStr(b)}', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13))),
        ])),
        if (rated) Padding(padding: const EdgeInsets.only(top: 6), child: Text('⭐ Client rated you: ${b['rating'] ?? b['nurseRating']} / 5  ${b['ratingComment'] ?? b['review'] ?? ''}', style: const TextStyle(color: Colors.amber, fontSize: 11, fontWeight: FontWeight.bold))),
        if (!history) ...[
          const SizedBox(height: 8),
          if (s == 'pending' || s == 'new') Row(children: [Expanded(child: ElevatedButton(onPressed: () => _acceptBooking(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept'))), const SizedBox(width: 8), Expanded(child: ElevatedButton(onPressed: () => _rejectBooking(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject')))]),
          if (s == 'accepted') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _arrived(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.blue), child: const Text('I Arrived - Start Work'))),
          if (s == 'arrived' || s == 'on_the_way' || s == 'in_progress') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _workDone(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.orange), child: const Text('Work Done'))),
          if (s == 'work_done_by_nurse' || s == 'work_done') const Padding(padding: EdgeInsets.only(top: 6), child: Text('Waiting for client to confirm work is done...', style: TextStyle(color: Colors.orangeAccent, fontSize: 11))),
          if (s == 'client_confirmed_finished' || s == 'cash_confirmed_by_client') SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _confirmCashReceived(b), style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF22C55E)), child: Text('Cash Collected - ${_nurseCashStr(b)}'))),
        ],
        if (history) ...[
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: Text(s == 'rejected_by_nurse' || s == 'rejected' ? 'Refund: Full 20% to client' : rated ? 'Completed + Rated' : 'Waiting for client rating...', style: const TextStyle(color: Colors.white60, fontSize: 11))),
            TextButton.icon(onPressed: () async {
              final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Delete from History?'), content: const Text('This deletes it from your phone only.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Delete'))]));
              if (ok == true) _hideFromHistory(b['id'].toString());
            }, icon: const Icon(Icons.delete, size: 16, color: Colors.redAccent), label: const Text('Delete', style: TextStyle(color: Colors.redAccent, fontSize: 12))),
          ]),
        ],
      ]),
    );
  }

  Widget _stat(String label, String value, Color color) => Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(16)), child: Column(children: [Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: color)), const SizedBox(height: 4), Text(label, style: const TextStyle(color: Colors.white60, fontSize: 11), textAlign: TextAlign.center)]));

  @override
  Widget build(BuildContext context) {
    final pending = myBookings.where((b) => _status(b) == 'pending' || _status(b) == 'new').length;
    final accepted = myBookings.where((b) => _status(b) == 'accepted' || _status(b) == 'arrived' || _status(b) == 'on_the_way' || _status(b) == 'in_progress' || _status(b) == 'work_done_by_nurse' || _status(b) == 'work_done' || _status(b) == 'client_confirmed_finished' || _status(b) == 'cash_confirmed_by_client').length;
    final completed = myBookings.where((b) => _status(b) == 'completed' || _status(b) == 'done' || _status(b) == 'cash_received_by_nurse' || _status(b) == 'rated').length;
    double toCollect = 0, collected = 0;
    for (final b in myBookings) {
      final s = _status(b);
      if (s == 'completed' || s == 'done' || s == 'cash_received_by_nurse' || s == 'rated') collected += _nurseCash(b);
      else if (!_isHistory(b)) toCollect += _nurseCash(b);
    }
    return Scaffold(
      backgroundColor: const Color(0xFF2B0718),
      appBar: AppBar(title: const Text('Nurse Dashboard', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)), backgroundColor: const Color(0xFF880E4F), actions: [IconButton(icon: const Icon(Icons.settings), onPressed: () => Navigator.pushNamed(context, '/nurse-settings')), IconButton(icon: const Icon(Icons.notifications), onPressed: () => Navigator.pushNamed(context, '/sound-settings'))]),
      drawer: Drawer(child: Container(color: const Color(0xFF2B0718), child: ListView(padding: EdgeInsets.zero, children: [
        DrawerHeader(decoration: const BoxDecoration(color: Color(0xFF4A0E2E)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [CircleAvatar(radius: 28, backgroundImage: photoUrl.isNotEmpty ? NetworkImage(photoUrl) : null, child: photoUrl.isEmpty ? Text(nurseName.isNotEmpty ? nurseName[0] : 'N') : null), const SizedBox(height: 8), Text(nurseName, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), Text(nurseEmail, style: const TextStyle(color: Colors.white60, fontSize: 11))])),
        ListTile(title: const Text('My Job Offers', style: TextStyle(color: Colors.white)), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/my-job-offers', arguments: {'nurseId': currentNurseId, 'nurseName': nurseName, 'photoUrl': photoUrl, 'phone': nursePhone, 'email': nurseEmail}); }),
        ListTile(title: const Text('My Cash Earnings', style: TextStyle(color: Color(0xFFFACC15))), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/my-job-offers'); }),
        ListTile(title: const Text('Nurse Group Chat', style: TextStyle(color: Colors.white)), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/nurse-group-chat'); }),
        ListTile(title: const Text('Sound Settings', style: TextStyle(color: Colors.white)), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/sound-settings'); }),
        ListTile(title: const Text('Nurse Settings', style: TextStyle(color: Colors.white)), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/nurse-settings'); }),
        ListTile(title: const Text('SOS', style: TextStyle(color: Colors.red)), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/sos'); }),
      ]))),
      body: SingleChildScrollView(padding: const EdgeInsets.all(14), child: Column(children: [
        Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(20)), child: Row(children: [CircleAvatar(radius: 26, backgroundImage: photoUrl.isNotEmpty ? NetworkImage(photoUrl) : null, child: photoUrl.isEmpty ? Text(nurseName.isNotEmpty ? nurseName[0] : 'N') : null), const SizedBox(width: 12), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(nurseName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)), Text(nurseSpecialty, style: const TextStyle(color: Colors.white60, fontSize: 12)), Text(nursePhone, style: const TextStyle(color: Colors.white60, fontSize: 12))])), IconButton(icon: const Icon(Icons.edit, color: Colors.white70), onPressed: () => Navigator.pushNamed(context, '/nurse-settings'))])),
        const SizedBox(height: 12),
        Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(20)), child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(isOnline ? 'ONLINE — Visible to clients' : 'OFFLINE — Hidden from clients', style: TextStyle(fontWeight: FontWeight.bold, color: isOnline ? const Color(0xFF86EFAC) : const Color(0xFFF8BBD0)))]), Switch(value: isOnline, onChanged: _toggleOnline)])),
        const SizedBox(height: 12),
        Row(children: [Expanded(child: _stat('Pending', '$pending', Colors.orange)), const SizedBox(width: 8), Expanded(child: _stat('Active', '$accepted', Colors.green)), const SizedBox(width: 8), Expanded(child: _stat('Completed', '$completed', Colors.blue))]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: const Color(0xFFFACC15).withOpacity(0.12), borderRadius: BorderRadius.circular(16), border: Border.all(color: const Color(0xFFFACC15).withOpacity(0.3))), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('To Collect (Active)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)), Text('GHS ${toCollect.toStringAsFixed(2)}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFFFACC15))), const Text('Cash from client, NOT CEO', style: TextStyle(fontSize: 10, color: Colors.white60))]))),
          const SizedBox(width: 8),
          Expanded(child: Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: const Color(0xFF22C55E).withOpacity(0.12), borderRadius: BorderRadius.circular(16), border: Border.all(color: const Color(0xFF22C55E).withOpacity(0.3))), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('Collected', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)), Text('GHS ${collected.toStringAsFixed(2)}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.greenAccent)), const Text('Cash already collected', style: TextStyle(fontSize: 10, color: Colors.white60))]))),
        ]),
        const SizedBox(height: 12),
        SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => Navigator.pushNamed(context, '/my-job-offers'), style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFACC15)), child: const Text('See My Job Offers', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold)))),
        const SizedBox(height: 12),
        Container(decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(16)), child: TabBar(controller: _tab, indicatorColor: const Color(0xFFFACC15), labelColor: Colors.white, unselectedLabelColor: Colors.white60, tabs: [Tab(text: 'My Bookings (${_active.length})'), Tab(text: 'History (${_history.length})')])),
        const SizedBox(height: 12),
        SizedBox(
          height: 520,
          child: TabBarView(controller: _tab, children: [
            _active.isEmpty ? const Center(child: Text('No active bookings. Go ONLINE.', style: TextStyle(color: Colors.white60))) : ListView(children: _active.map((b) => _bookingCard(b)).toList()),
            _history.isEmpty ? const Center(child: Text('No history yet. Completed jobs will appear here.', style: TextStyle(color: Colors.white60))) : ListView(children: _history.map((b) => _bookingCard(b, history: true)).toList()),
          ]),
        ),
        const SizedBox(height: 20),
      ])),
    );
  }
}
