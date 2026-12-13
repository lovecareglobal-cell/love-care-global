import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:math' as math;
import 'live_nurse_map.dart';

class ClientDashboardScreen extends StatefulWidget {
  const ClientDashboardScreen({super.key});
  @override
  State<ClientDashboardScreen> createState() => _ClientDashboardScreenState();
}

class _ClientDashboardScreenState extends State<ClientDashboardScreen> {
  String clientName = 'Client';
  String clientPhone = '';
  int myBookingsCount = 0;
  int liveNursesCount = 0;
  DateTime ghanaNow = DateTime.now().toUtc();
  double? clientLat;
  double? clientLng;
  double? patientLat;
  double? patientLng;
  bool _disposed = false;

  StreamSubscription<DatabaseEvent>? _bookingsSub;
  StreamSubscription<DatabaseEvent>? _liveSub;
  StreamSubscription<DatabaseEvent>? _nursesSub;
  StreamSubscription<DatabaseEvent>? _busySub;
  StreamSubscription<DatabaseEvent>? _busySub2;
  final Set<String> _busyNurseIds = {};
  String? autoPickedNurseId;
  int nearbyCount = 0;
  List<Map<String, dynamic>> nearbyNurses = [];
  Timer? _clockTimer;

  @override
  void initState() {
    super.initState();
    _loadClient();
    _listenBookingsCountLive();
    _loadLiveNursesCount();
    _listenNearbyLive();
    _listenBusyNurses();
    _startClock();
    _getGPS();
  }

  @override
  void dispose() {
    _disposed = true;
    _bookingsSub?.cancel();
    _liveSub?.cancel();
    _nursesSub?.cancel();
    _busySub?.cancel();
    _busySub2?.cancel();
    _clockTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadClient() async {
    final prefs = await SharedPreferences.getInstance();
    final auth = FirebaseAuth.instance.currentUser;
    if (!mounted) return;
    setState(() {
      clientName = prefs.getString('clientName') ?? prefs.getString('fullName') ?? auth?.displayName ?? 'Client';
      clientPhone = prefs.getString('clientPhone') ?? prefs.getString('phone') ?? auth?.phoneNumber ?? '';
    });
  }

  String normPhone(String? p) {
    if (p == null) return '';
    var d = p.replaceAll(RegExp(r'[^0-9]'), '');
    if (d.startsWith('233')) d = '0${d.substring(3)}';
    if (d.length > 10) d = d.substring(d.length - 10);
    return d;
  }

  void _listenBookingsCountLive() {
    _bookingsSub?.cancel();
    _bookingsSub = FirebaseDatabase.instance.ref('bookings').onValue.listen((e) {
      if (_disposed || !mounted) return;
      if (!e.snapshot.exists || e.snapshot.value == null) {
        setState(() => myBookingsCount = 0);
        return;
      }
      final val = e.snapshot.value;
      int count = 0;
      if (val is Map) {
        val.forEach((k, v) {
          if (v is Map) {
            final s = '${v['status'] ?? ''}'.toLowerCase();
            if (s.contains('complete') || s.contains('cancel') || s.contains('reject')) return;
            final p = normPhone('${v['clientPhone'] ?? v['phone'] ?? ''}');
            final u = '${v['clientId'] ?? v['userId'] ?? v['uid'] ?? ''}';
            final myP = normPhone(clientPhone);
            final myUid = FirebaseAuth.instance.currentUser?.uid ?? '';
            if ((myP.isEmpty && myUid.isEmpty) || p == myP || (u.isNotEmpty && u == myUid)) count++;
          }
        });
      }
      setState(() => myBookingsCount = count);
    }, onError: (_) {});
  }

  void _loadLiveNursesCount() {
    _liveSub?.cancel();
    _nursesSub?.cancel();
    _busySub?.cancel();
    _busySub2?.cancel();
    _liveSub = FirebaseDatabase.instance.ref('onlineNurses').onValue.listen((e) {
      if (_disposed || !mounted) return;
      int count = 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (e.snapshot.exists && e.snapshot.value is Map) {
        (e.snapshot.value as Map).forEach((k, v) {
          if (v is Map) {
            final isOnline = v['isOnline'] == true || v['online'] == true;
            final lastSeen = int.tryParse('${v['lastSeen'] ?? v['timestamp'] ?? 0}') ?? 0;
            if (isOnline) {
              if (lastSeen == 0 || now - lastSeen < 2 * 60 * 1000) count++;
            } else if (lastSeen != 0 && now - lastSeen < 2 * 60 * 1000 && !v.containsKey('isOnline')) {
              count++;
            }
          } else if (v == true) count++;
        });
      }
      setState(() => liveNursesCount = count);
    });
  }

  // BOTTOM FIX: bottom must use the SAME live source as the top (onlineNurses + nurses lat/lng),
  // not nurseLocations / a 2-minute lastSeen filter. Top counted 1, bottom counted 0 because
  // LiveNurseMap / book flow looked in nurseLocations and filtered out the nurse.
  // This listener: onlineNurses onValue + nurses onValue, merged, distance <= 50km, no lastSeen filter.
  bool _bookingPeriodOver(Map m) {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final k in ['expectedEndAt', 'endAt', 'workEndAt', 'bookingEndAt', 'endTimeMs']) {
      final v = int.tryParse('${m[k] ?? 0}') ?? 0;
      if (v > 0) return now >= v;
    }
    final day = int.tryParse('${m['createdAt'] ?? m['time'] ?? 0}') ?? 0;
    final endStr = (m['endTime'] ?? '').toString();
    if (day > 0 && endStr.contains(':')) {
      try { final parts = endStr.split(':'); final d = DateTime.fromMillisecondsSinceEpoch(day); final end = DateTime(d.year, d.month, d.day, int.parse(parts[0]), int.parse(parts[1])); return now >= end.millisecondsSinceEpoch; } catch (_) {}
    }
    return false;
  }

  void _listenBusyNurses() {
    const active = {'accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_started', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed'};
    void apply(dynamic v) {
      final Set<String> busy = {};
      if (v is Map) {
        v.forEach((k, val) {
          if (val is Map) {
            final m = Map<String, dynamic>.from(val.map((kk, vv) => MapEntry(kk.toString(), vv)));
            final s = (m['status'] ?? '').toString().toLowerCase().trim();
            final nid = (m['nurseId'] ?? m['nurseUid'] ?? '').toString();
            if (nid.isNotEmpty && active.contains(s) && !_bookingPeriodOver(m)) busy.add(nid);
          }
        });
      }
      _busyNurseIds.clear(); _busyNurseIds.addAll(busy);
      _listenNearbyLive();
    }
    _busySub = FirebaseDatabase.instance.ref('bookings').onValue.listen((e) => apply(e.snapshot.value));
    _busySub2 = FirebaseDatabase.instance.ref('ceoBookings').onValue.listen((e) => apply(e.snapshot.value));
  }

  void _listenNearbyLive() {
    Map<String, dynamic> online = {};
    Map<String, dynamic> nurses = {};
    void recompute() {
      final List<Map<String, dynamic>> list = [];
      online.forEach((uid, v) {
        if (v is! Map) return;
        final m = Map<String, dynamic>.from(v);
        final isOnline = m['isOnline'] == true || m['online'] == true || m['availability'] == 'Available';
        if (!isOnline) return;
        if (_busyNurseIds.contains(uid)) return;
        if (m['isBusy'] == true || m['hasActiveBooking'] == true || (m['currentBookingId'] ?? '').toString().isNotEmpty) return;
        if ((m['status'] ?? '').toString().toLowerCase() == 'busy') return;
        final n = nurses[uid] is Map ? Map<String, dynamic>.from(nurses[uid] as Map) : <String, dynamic>{};
        double la = double.tryParse('${m['lat'] ?? m['latitude'] ?? n['lat'] ?? n['latitude'] ?? ''}') ?? 0;
        double lo = double.tryParse('${m['lng'] ?? m['longitude'] ?? n['lng'] ?? n['longitude'] ?? ''}') ?? 0;
        if (la == 0 || lo == 0) return; // still count as online at top, but cannot show on map without location
        if (clientLat != null && clientLng != null) {
          final dist = _distKm(clientLat!, clientLng!, la, lo);
          if (dist > 500) return;
          list.add({...m, ...n, 'uid': uid, 'lat': la, 'lng': lo, 'distance': dist});
        } else {
          list.add({...m, ...n, 'uid': uid, 'lat': la, 'lng': lo, 'distance': 0.0});
        }
      });
      list.sort((a, b) => (a['distance'] as double).compareTo(b['distance'] as double));
      if (mounted) setState(() { nearbyNurses = list; nearbyCount = list.length; if (list.isNotEmpty) autoPickedNurseId = list.first['uid']?.toString(); });
    }
    _liveSub?.cancel();
    // Re-create top-count + nearby from the same onlineNurses stream so they can never disagree
    _liveSub = FirebaseDatabase.instance.ref('onlineNurses').onValue.listen((e) {
      if (_disposed || !mounted) return;
      online = (e.snapshot.value is Map) ? Map<String, dynamic>.from(e.snapshot.value as Map) : {};
      int c = 0;
      online.forEach((_, v) { if (v is Map && (v['isOnline'] == true || v['online'] == true || v['availability'] == 'Available')) c++; else if (v == true) c++; });
      setState(() => liveNursesCount = c);
      recompute();
    });
    _nursesSub = FirebaseDatabase.instance.ref('nurses').onValue.listen((e) {
      if (_disposed || !mounted) return;
      nurses = (e.snapshot.value is Map) ? Map<String, dynamic>.from(e.snapshot.value as Map) : {};
      recompute();
    });
  }

  double _distKm(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180;
    final dLon = (lon2 - lon1) * math.pi / 180;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) + math.cos(lat1 * math.pi / 180) * math.cos(lat2 * math.pi / 180) * math.sin(dLon / 2) * math.sin(dLon / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  void _startClock() {
    _clockTimer?.cancel();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || !mounted) return;
      setState(() => ghanaNow = DateTime.now().toUtc());
    });
  }

  String get ghanaTime => DateFormat('EEE • MMM d, y • hh:mm:ss a').format(ghanaNow);


  Future<void> _getGPS() async {
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return;
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high).timeout(const Duration(seconds: 10));
      if (!mounted) return;
      setState(() { clientLat = pos.latitude; clientLng = pos.longitude; patientLat = pos.latitude; patientLng = pos.longitude; });
    } catch (_) {}
  }

  Future<void> _onContinueWithNurse(Map sel) async {
    // FIX: Book Nurse re-filtered from scratch and lost the tapped nurse.
    // Save her AND pass her as route arguments, so Book Nurse can keep her.
    final id = (sel['id'] ?? sel['uid'] ?? '').toString();
    final name = (sel['name'] ?? sel['fullName'] ?? '').toString();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('dashboardSelectedNurseId', id);
    await prefs.setString('dashboardSelectedNurseName', name);
    // NEW: pass the WHOLE nearby pool (500km, already filtered by dashboard) so
    // Book Nurse's "Choose Different Nurse" can randomly pick ANOTHER nurse
    // from the same pool - without Book Nurse having to search by itself.
    final poolIds = nearbyNurses.map((e) => (e['uid'] ?? e['id'] ?? '').toString()).where((e) => e.isNotEmpty).toList();
    final poolNames = nearbyNurses.map((e) => (e['name'] ?? e['fullName'] ?? '').toString()).toList();
    await prefs.setStringList('dashboardNursePoolIds', poolIds);
    await prefs.setStringList('dashboardNursePoolNames', poolNames);
    if (!mounted) return;
    Navigator.pushNamed(context, '/book-nurse', arguments: {'preselectedNurseId': id, 'preselectedNurseName': name, 'preselectedPoolIds': poolIds, 'preselectedPoolNames': poolNames});
  }

  void _openBookNurseWithAutoPicked() {
    if (nearbyNurses.isEmpty) { Navigator.pushNamed(context, '/book-nurse'); return; }
    final n = nearbyNurses.firstWhere((e) => e['uid']?.toString() == autoPickedNurseId, orElse: () => nearbyNurses.first);
    _onContinueWithNurse({'id': n['uid'], 'uid': n['uid'], 'name': n['name']});
  }

  Future<void> _logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    try { await FirebaseAuth.instance.signOut(); } catch (_) {}
    if (!mounted) return;
    Navigator.pushNamedAndRemoveUntil(context, '/home', (r) => false);
  }


  @override
  Widget build(BuildContext context) {
    const pink = Color(0xFFE91E63);
    const darkPink = Color(0xFF880E4F);
    final mapHeight = MediaQuery.of(context).size.height - 330;
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: pink,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Hi, $clientName', style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
            Text('$liveNursesCount ONLINE • $ghanaTime', style: const TextStyle(color: Colors.white, fontSize: 12)),
          ],
        ),
        actions: [
          IconButton(icon: const Icon(Icons.notifications, color: Colors.white, size: 28), onPressed: () => Navigator.pushNamed(context, '/sound-settings')),
        ],
      ),
      drawer: Drawer(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            DrawerHeader(
              decoration: const BoxDecoration(color: pink),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(radius: 28, backgroundColor: Colors.white, child: Text(clientName.isNotEmpty ? clientName[0].toUpperCase() : 'C', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: pink))),
                  const SizedBox(height: 10),
                  Text(clientName, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                  Text(clientPhone, style: const TextStyle(color: Colors.white70, fontSize: 13)),
                  const SizedBox(height: 4),
                  Text('$liveNursesCount ONLINE', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                ],
              ),
            ),
            ListTile(leading: const Icon(Icons.local_hospital, color: darkPink), title: const Text('Book Nurse'), onTap: () { Navigator.pop(context); _openBookNurseWithAutoPicked(); }),
            ListTile(leading: const Icon(Icons.calendar_today, color: darkPink), title: Text('My Bookings ($myBookingsCount)'), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/my-bookings'); }),
            ListTile(leading: const Icon(Icons.sos, color: Colors.red), title: const Text('SOS Emergency'), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/sos'); }),
            ListTile(leading: const Icon(Icons.report_problem, color: darkPink), title: const Text('Complaint'), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/client-complaint'); }),
            ListTile(leading: const Icon(Icons.money_off, color: darkPink), title: const Text('Refund Query'), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/refund-query'); }),
            ListTile(leading: const Icon(Icons.settings, color: darkPink), title: const Text('Settings'), onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/client-settings'); }),
            const Divider(),
            ListTile(leading: const Icon(Icons.logout, color: darkPink), title: const Text('Logout'), onTap: () { Navigator.pop(context); _logout(); }),
          ],
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: LiveNurseMap(
              patientLat: patientLat,
              patientLng: patientLng,
              clientLat: clientLat,
              clientLng: clientLng,
              searchRadiusKm: 500,
              autoPickNearest: true,
              hideRoute: true,
              mapHeight: mapHeight > 300 ? mapHeight : 360,
              onSelect: (sel) => _onContinueWithNurse(sel),
            ),
          ),
          Container(width: double.infinity, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12), color: Colors.white, child: Row(children: [Icon(nearbyCount > 0 ? Icons.check_circle : Icons.location_off, color: nearbyCount > 0 ? Colors.green : Colors.orange), const SizedBox(width: 8), Expanded(child: Text(nearbyCount > 0 ? '$nearbyCount nurse${nearbyCount == 1 ? '' : 's'} nearby - Tap a nurse on the map to book' : (liveNursesCount > 0 ? '$liveNursesCount nurse online - waiting for location / within 500km' : 'No nurses nearby. Try again later.'), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.black87))), if (nearbyCount > 0) TextButton(onPressed: _openBookNurseWithAutoPicked, child: const Text('Book Nurse'))])),
          if (nearbyNurses.isNotEmpty) Container(width: double.infinity, padding: const EdgeInsets.all(12), color: Colors.white, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('All AVAILABLE nurses near patient - ${nearbyNurses.length} - Busy nurses skipped until booking period is over - System auto-picked nearest', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.black54)), const SizedBox(height: 8), SizedBox(height: 86, child: ListView.builder(scrollDirection: Axis.horizontal, itemCount: nearbyNurses.length, itemBuilder: (_, i) { final n = nearbyNurses[i]; final isPick = n['uid']?.toString() == autoPickedNurseId; final photo = (n['photo'] ?? n['photoURL'] ?? '').toString(); return GestureDetector(onTap: () => _onContinueWithNurse({'id': n['uid'], 'uid': n['uid'], 'name': n['name']}), child: Container(width: 150, margin: const EdgeInsets.only(right: 8), padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: isPick ? const Color(0xFFE91E63).withOpacity(0.12) : Colors.grey.shade100, border: Border.all(color: isPick ? const Color(0xFFE91E63) : Colors.grey.shade300), borderRadius: BorderRadius.circular(12)), child: Column(children: [CircleAvatar(radius: 20, backgroundImage: photo.isNotEmpty ? NetworkImage(photo) : null, child: photo.isEmpty ? const Icon(Icons.person) : null), const SizedBox(height: 4), Text((n['name'] ?? 'Nurse').toString(), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)), Text(isPick ? 'AUTO-PICKED - NEAREST' : '${(n['distance'] as double).toStringAsFixed(1)} km', style: TextStyle(color: isPick ? const Color(0xFFE91E63) : Colors.black54, fontSize: 10, fontWeight: isPick ? FontWeight.bold : FontWeight.normal))]))); }))])),
        ],
      ),
    );
  }
}
