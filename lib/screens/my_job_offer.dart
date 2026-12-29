import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

class MyJobOffersScreen extends StatefulWidget {
  const MyJobOffersScreen({super.key});

  @override
  State<MyJobOffersScreen> createState() => _MyJobOffersScreenState();
}

class _MyJobOffersScreenState extends State<MyJobOffersScreen> with SingleTickerProviderStateMixin {
  StreamSubscription<Position>? _gpsSub;
  Future<void> _publishLocation(String bookingId) async {
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return;
    await _gpsSub?.cancel();
    _gpsSub = Geolocator.getPositionStream(locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 20)).listen((p) async {
      final data = {'lat': p.latitude, 'lng': p.longitude, 'latitude': p.latitude, 'longitude': p.longitude, 'updatedAt': DateTime.now().millisecondsSinceEpoch};
      await FirebaseDatabase.instance.ref('nurse_locations/$bookingId').set(data);
      await FirebaseDatabase.instance.ref('bookings/$bookingId').update({'nurseLat': p.latitude, 'nurseLng': p.longitude});
    });
  }
  late TabController _tabController;
  List<Map<String, dynamic>> _offers = [];
  bool _loading = true;

  // --- Monitoring (live trip) - INSIDE THIS SCREEN ONLY ---
  Timer? _monitoringTimer;
  Map<String, dynamic>? _monitoringBooking;
  Map<String, dynamic>? _currentLocation;
  bool _isMonitoring = false;
  String _monitoringStatus = '';
  StreamSubscription<DatabaseEvent>? _locationSub;
  StreamSubscription<DatabaseEvent>? _bookingSub;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadOffers();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _monitoringTimer?.cancel();
    _locationSub?.cancel();
    _bookingSub?.cancel();
    super.dispose();
  }

  Future<void> _loadOffers() async {
    setState(() => _loading = true);
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
      if (uid.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      final snap = await FirebaseDatabase.instance
          .ref('bookings')
          .orderByChild('nurseId')
          .equalTo(uid)
          .get();

      final List<Map<String, dynamic>> list = [];
      if (snap.value is Map) {
        final map = Map<String, dynamic>.from(snap.value as Map);
        map.forEach((key, value) {
          if (value is Map) {
            final item = Map<String, dynamic>.from(value);
            item['id'] = key;
            list.add(item);
          }
        });
      }
      list.sort((a, b) => _num(b['createdAt']).compareTo(_num(a['createdAt'])));
      if (mounted) {
        setState(() {
          _offers = list;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _loading = false);
    }
  }

  num _num(dynamic v) {
    if (v == null) return 0;
    if (v is num) return v;
    return num.tryParse(v.toString()) ?? 0;
  }

  List<Map<String, dynamic>> _filtered(String status) {
    if (status == 'all') return _offers;
    if (status == 'pending') {
      return _offers.where((o) => (o['status'] ?? 'pending').toString() == 'pending').toList();
    }
    if (status == 'active') {
      return _offers.where((o) {
        final s = (o['status'] ?? '').toString();
        return ['accepted', 'on_the_way', 'arrived', 'work_started'].contains(s);
      }).toList();
    }
    return _offers.where((o) => (o['status'] ?? '').toString() == status).toList();
  }

  // ---------- MONITORING ----------
  void _startMonitoring(Map o) {
    _monitoringBooking = Map<String, dynamic>.from(o);
    _isMonitoring = true;
    _monitoringStatus = 'Monitoring started';

    final bookingId = o['id']?.toString() ?? '';
    if (bookingId.isEmpty) return;

    _bookingSub = FirebaseDatabase.instance.ref('bookings/$bookingId').onValue.listen((event) {
      final v = event.snapshot.value;
      if (v is Map && mounted) {
        setState(() {
          _monitoringBooking = Map<String, dynamic>.from(v);
        });
      }
    });

    _locationSub = FirebaseDatabase.instance.ref('nurse_locations/$bookingId').onValue.listen((event) {
      final v = event.snapshot.value;
      if (v is Map && mounted) {
        setState(() {
          _currentLocation = Map<String, dynamic>.from(v);
        });
      }
    });

    _monitoringTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted) setState(() => _monitoringStatus = 'Last check: ${DateTime.now().hour}:${DateTime.now().minute}');
    });
    setState(() {});
  }

  void _stopMonitoring() {
    _monitoringTimer?.cancel();
    _locationSub?.cancel();
    _bookingSub?.cancel();
    setState(() {
      _isMonitoring = false;
      _monitoringBooking = null;
      _currentLocation = null;
      _monitoringStatus = '';
    });
  }

  Future<void> _updateStatus(String bookingId, String status) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final Map<String, dynamic> update = {'status': status};
    if (status == 'accepted') update['acceptedAt'] = now;
    if (status == 'on_the_way') update['onTheWayAt'] = now;
    if (status == 'arrived') update['arrivedAt'] = now;
    if (status == 'work_started') update['workStartedAt'] = now;
    if (status == 'work_done') update['workDoneAt'] = now;

    await FirebaseDatabase.instance.ref('bookings/$bookingId').update(update);
    try {
      await FirebaseFirestore.instance.collection('bookings').doc(bookingId).update(update);
    } catch (_) {}
    if (status == 'accepted' || status == 'on_the_way') _publishLocation(bookingId);
    if (status == 'arrived' || status == 'work_started' || status == 'work_done') { await _gpsSub?.cancel(); _gpsSub = null; }
    _loadOffers();
  }

  String _date(dynamic ms) {
    if (ms == null) return '';
    final n = ms is num ? ms.toInt() : int.tryParse(ms.toString()) ?? 0;
    if (n <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(n);
    return '${d.day}/${d.month}/${d.year} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
  }

  String _money(dynamic v) {
    if (v == null) return 'GHS 0';
    final n = v is num ? v : num.tryParse(v.toString()) ?? 0;
    return 'GHS ${n.toStringAsFixed(0)}';
  }

  // ---------- VIEW PROGRESS - INSIDE SAME SCREEN, NO Navigator, NO main.dart ----------
  void _showProgressSheet(Map o) {
    final status = (o['status'] ?? 'pending').toString();
    final steps = [
      ('Pending', true),
      ('Accepted', o['acceptedAt'] != null || ['accepted', 'on_the_way', 'arrived', 'work_started', 'work_done', 'work_done_by_nurse'].contains(status)),
      ('On The Way', o['onTheWayAt'] != null || ['on_the_way', 'arrived', 'work_started', 'work_done', 'work_done_by_nurse'].contains(status)),
      ('Arrived', o['arrivedAt'] != null || ['arrived', 'work_started', 'work_done', 'work_done_by_nurse'].contains(status)),
      ('Work Started', o['workStartedAt'] != null || ['work_started', 'work_done', 'work_done_by_nurse'].contains(status)),
      ('Work Done', o['workDoneAt'] != null || status == 'work_done' || status == 'work_done_by_nurse' || status == 'WORK_DONE_BY_NURSE'),
    ];
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(child: Container(width: 40, height: 5, decoration: BoxDecoration(color: Colors.grey.shade300, borderRadius: BorderRadius.circular(10)))),
            const SizedBox(height: 12),
            Text('Progress - ${o['id']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: Color(0xFF880E4F))),
            const SizedBox(height: 4),
            Text('Service: ${o['service'] ?? o['serviceType'] ?? 'Service'} • Status: ${_prettyStatus(status)}', style: const TextStyle(color: Colors.black87)),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: const Color(0xFFFFF3F6), borderRadius: BorderRadius.circular(12)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Monitoring', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF880E4F))),
                  const SizedBox(height: 4),
                  Text(_monitoringStatus.isEmpty ? 'Monitoring: ${o['service'] ?? 'Booking'}' : _monitoringStatus, style: const TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.w600)),
                  if (_currentLocation != null)
                    Text('Lat: ${_currentLocation!['lat']} , Lng: ${_currentLocation!['lng']}', style: const TextStyle(color: Colors.black87)),
                  if (_currentLocation == null)
                    Text(_nurseLatText(o), style: const TextStyle(color: Colors.black87)),
                ],
              ),
            ),
            const SizedBox(height: 12),
            ...steps.map((s) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(children: [
                    Icon(s.$2 ? Icons.check_circle : Icons.radio_button_unchecked, color: s.$2 ? Colors.green : Colors.grey),
                    const SizedBox(width: 10),
                    Text(s.$1, style: TextStyle(fontWeight: s.$2 ? FontWeight.bold : FontWeight.normal, color: s.$2 ? Colors.black : Colors.grey)),
                  ]),
                )),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () {
                  Navigator.pop(context);
                  _startMonitoring(o);
                },
                style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF880E4F)),
                child: const Text('Start Monitor', style: TextStyle(color: Colors.white)),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _nurseLatText(Map o) {
    final lat = o['patientLat'] ?? o['lat'] ?? '';
    final lng = o['patientLng'] ?? o['lng'] ?? '';
    if ('$lat'.isEmpty && '$lng'.isEmpty) return 'Location go show when Monitor start';
    return 'Lat: $lat , Lng: $lng';
  }

  Widget _drawerItem({required IconData icon, required String title, required VoidCallback onTap, bool isCurrent = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      child: Container(
        decoration: BoxDecoration(
          color: isCurrent ? const Color(0xFF880E4F) : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFF880E4F).withOpacity(0.35), width: 1),
        ),
        child: ListTile(
          leading: Icon(icon, color: isCurrent ? Colors.white : const Color(0xFF880E4F), size: 28),
          title: Text(title, style: TextStyle(color: isCurrent ? Colors.white : const Color(0xFF880E4F), fontWeight: FontWeight.bold, fontSize: 17)),
          trailing: Icon(Icons.arrow_forward_ios, color: isCurrent ? Colors.white : const Color(0xFF880E4F), size: 16),
          onTap: onTap,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: Drawer(
        backgroundColor: Colors.white,
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            const DrawerHeader(
              decoration: BoxDecoration(color: Color(0xFF880E4F)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.favorite, color: Colors.white, size: 40),
                  SizedBox(height: 6),
                  Text('LOVE CARE GLOBAL HOME NURSING', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                  SizedBox(height: 4),
                  Text('Trusted Care, With Love\nAccra, Ghana', style: TextStyle(color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: Text('NURSE MENU', style: TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.bold, fontSize: 13, letterSpacing: 1)),
            ),
            _drawerItem(icon: Icons.home, title: 'Home', onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/home'); }),
            _drawerItem(icon: Icons.dashboard, title: 'Nurse Dashboard', onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/nurse-dashboard'); }),
            _drawerItem(icon: Icons.work, title: 'My Job Offers', isCurrent: true, onTap: () => Navigator.pop(context)),
            _drawerItem(icon: Icons.settings, title: 'Nurse Settings', onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/nurse-settings'); }),
          ],
        ),
      ),
      appBar: AppBar(
        title: const Text('My Job Offers'),
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          labelStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          indicatorColor: Colors.white,
          indicatorWeight: 3,
          labelPadding: const EdgeInsets.symmetric(horizontal: 20),
          tabAlignment: TabAlignment.start,
          tabs: const [Tab(text: 'All'), Tab(text: 'Pending'), Tab(text: 'Active')],
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (_isMonitoring && _monitoringBooking != null)
                  Container(
                    width: double.infinity,
                    color: const Color(0xFFFFF3F6),
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.location_on, color: Color(0xFF880E4F)),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Monitoring: ${_monitoringBooking!['service'] ?? 'Booking'}',
                                style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF880E4F), fontSize: 15),
                              ),
                            ),
                            TextButton(
                              onPressed: _stopMonitoring,
                              child: const Text('Stop', style: TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.bold)),
                            ),
                          ],
                        ),
                        Text(_monitoringStatus, style: const TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.w600)),
                        if (_currentLocation != null) Text('Lat: ${_currentLocation!['lat']} , Lng: ${_currentLocation!['lng']}', style: const TextStyle(color: Colors.black87)),
                      ],
                    ),
                  ),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [_listView(_filtered('all')), _listView(_filtered('pending')), _listView(_filtered('active'))],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _listView(List<Map<String, dynamic>> items) {
    if (items.isEmpty) return const Center(child: Text('No job offers yet'));
    return RefreshIndicator(
      onRefresh: _loadOffers,
      child: ListView.builder(
        padding: const EdgeInsets.all(12),
        itemCount: items.length,
        itemBuilder: (context, i) {
          final o = items[i];
          final status = (o['status'] ?? 'pending').toString();
          final service = (o['service'] ?? o['serviceType'] ?? 'Service').toString();
          final client = (o['clientName'] ?? o['client_name'] ?? 'Client').toString();
          return Card(
            margin: const EdgeInsets.only(bottom: 12),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(child: Text(service, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(color: _statusColor(status), borderRadius: BorderRadius.circular(8)),
                        child: Text(_prettyStatus(status), style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text('Client: $client'),
                  Text('Amount: ${_money(o['amount'] ?? o['price'])}'),
                  Text('Date: ${_date(o['createdAt'])}'),
                  if (o['address'] != null) Text('Address: ${o['address']}'),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [
                      if (status == 'pending')
                        ElevatedButton(onPressed: () => _updateStatus(o['id'].toString(), 'accepted'), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept', style: TextStyle(color: Colors.white))),
                      if (status == 'pending')
                        ElevatedButton(onPressed: () => _updateStatus(o['id'].toString(), 'rejected'), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject', style: TextStyle(color: Colors.white))),
                      if (status == 'accepted') ElevatedButton(onPressed: () => _updateStatus(o['id'].toString(), 'on_the_way'), child: const Text('On The Way')),
                      if (status == 'on_the_way') ElevatedButton(onPressed: () => _updateStatus(o['id'].toString(), 'arrived'), child: const Text('Arrived')),
                      if (status == 'arrived') ElevatedButton(onPressed: () => _updateStatus(o['id'].toString(), 'work_started'), child: const Text('Start Work')),
                      if (status == 'work_started') ElevatedButton(onPressed: () => _updateStatus(o['id'].toString(), 'work_done'), child: const Text('Work Done')),
                      ElevatedButton(onPressed: () => _startMonitoring(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.blue), child: const Text('Monitor', style: TextStyle(color: Colors.white))),
                      TextButton(onPressed: () => _showProgressSheet(o), child: const Text('View Progress')),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  String _prettyStatus(String s) {
    switch (s) {
      case 'work_done_by_nurse':
      case 'WORK_DONE_BY_NURSE':
      case 'work_done':
      case 'WORK_DONE':
        return 'Work Done';
      case 'work_started':
      case 'WORK_STARTED':
        return 'Work Started';
      case 'on_the_way':
      case 'ON_THE_WAY':
        return 'On The Way';
      case 'client_confirmed':
      case 'CLIENT_CONFIRMED':
        return 'Confirmed';
      case 'pending':
      case 'PENDING':
        return 'Pending';
      case 'accepted':
      case 'ACCEPTED':
        return 'Accepted';
      case 'arrived':
      case 'ARRIVED':
        return 'Arrived';
      case 'rejected':
      case 'REJECTED':
        return 'Rejected';
      case 'cancelled':
      case 'CANCELLED':
        return 'Cancelled';
      default:
        return s.replaceAll('_', ' ').toUpperCase();
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'pending':
        return Colors.orange;
      case 'accepted':
      case 'on_the_way':
      case 'arrived':
      case 'work_started':
        return Colors.blue;
      case 'work_done':
      case 'WORK_DONE_BY_NURSE':
      case 'work_done_by_nurse':
      case 'client_confirmed':
        return Colors.green;
      case 'rejected':
      case 'cancelled':
        return Colors.red;
      default:
        return Colors.grey;
    }
  }
}
