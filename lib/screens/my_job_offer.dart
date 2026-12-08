import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';

class MyJobOffersScreen extends StatefulWidget {
  const MyJobOffersScreen({super.key});

  @override
  State<MyJobOffersScreen> createState() => _MyJobOffersScreenState();
}

class _MyJobOffersScreenState extends State<MyJobOffersScreen> with SingleTickerProviderStateMixin {
  late TabController _tabController;
  List<Map<String, dynamic>> _offers = [];
  bool _loading = true;

  // --- Monitoring (live trip) ---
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
      // Newest first
      list.sort((a, b) {
        final at = _num(a['createdAt']);
        final bt = _num(b['createdAt']);
        return bt.compareTo(at);
      });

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
    // FIXED: Convert raw Map to Map<String, dynamic>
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

  // ---------- FIXED DRAWER ITEM - DARK PINK BOLD ON WHITE, NOT WHITISH ----------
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
          title: Text(
            title,
            style: TextStyle(
              color: isCurrent ? Colors.white : const Color(0xFF880E4F),
              fontWeight: FontWeight.bold,
              fontSize: 17,
            ),
          ),
          trailing: Icon(Icons.arrow_forward_ios, color: isCurrent ? Colors.white : const Color(0xFF880E4F), size: 16),
          onTap: onTap,
        ),
      ),
    );
  }

  // ---------- BUILD ----------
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
            _drawerItem(
              icon: Icons.home,
              title: 'Home',
              onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/home'); },
            ),
            _drawerItem(
              icon: Icons.dashboard,
              title: 'Nurse Dashboard',
              onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/nurse-dashboard'); },
            ),
            _drawerItem(
              icon: Icons.work,
              title: 'My Job Offers',
              isCurrent: true,
              onTap: () => Navigator.pop(context),
            ),
            _drawerItem(
              icon: Icons.settings,
              title: 'Nurse Settings',
              onTap: () { Navigator.pop(context); Navigator.pushNamed(context, '/nurse-settings'); },
            ),
          ],
        ),
      ),
      appBar: AppBar(
        title: const Text('My Job Offers'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(text: 'All'),
            Tab(text: 'Pending'),
            Tab(text: 'Active'),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (_isMonitoring && _monitoringBooking != null)
                  Container(
                    width: double.infinity,
                    color: Colors.blue.shade50,
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.location_on, color: Colors.blue),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Monitoring: ${_monitoringBooking!['service'] ?? 'Booking'}',
                                style: const TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            TextButton(onPressed: _stopMonitoring, child: const Text('Stop')),
                          ],
                        ),
                        Text(_monitoringStatus),
                        if (_currentLocation != null)
                          Text('Lat: ${_currentLocation!['lat']} , Lng: ${_currentLocation!['lng']}'),
                      ],
                    ),
                  ),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      _listView(_filtered('all')),
                      _listView(_filtered('pending')),
                      _listView(_filtered('active')),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _listView(List<Map<String, dynamic>> items) {
    if (items.isEmpty) {
      return const Center(child: Text('No job offers yet'));
    }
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
                        child: Text(status.toUpperCase(), style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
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
                        ElevatedButton(
                          onPressed: () => _updateStatus(o['id'].toString(), 'accepted'),
                          style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
                          child: const Text('Accept', style: TextStyle(color: Colors.white)),
                        ),
                      if (status == 'pending')
                        ElevatedButton(
                          onPressed: () => _updateStatus(o['id'].toString(), 'rejected'),
                          style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                          child: const Text('Reject', style: TextStyle(color: Colors.white)),
                        ),
                      if (status == 'accepted')
                        ElevatedButton(
                          onPressed: () => _updateStatus(o['id'].toString(), 'on_the_way'),
                          child: const Text('On The Way'),
                        ),
                      if (status == 'on_the_way')
                        ElevatedButton(
                          onPressed: () => _updateStatus(o['id'].toString(), 'arrived'),
                          child: const Text('Arrived'),
                        ),
                      if (status == 'arrived')
                        ElevatedButton(
                          onPressed: () => _updateStatus(o['id'].toString(), 'work_started'),
                          child: const Text('Start Work'),
                        ),
                      if (status == 'work_started')
                        ElevatedButton(
                          onPressed: () => _updateStatus(o['id'].toString(), 'work_done'),
                          child: const Text('Work Done'),
                        ),
                      ElevatedButton(
                        onPressed: () => _startMonitoring(o),
                        style: ElevatedButton.styleFrom(backgroundColor: Colors.blue),
                        child: const Text('Monitor', style: TextStyle(color: Colors.white)),
                      ),
                      TextButton(
                        onPressed: () {
                          if (o['id'] != null) {
                            Navigator.pushNamed(context, '/ceo-booking-progress', arguments: o['id'].toString());
                          }
                        },
                        child: const Text('View Progress'),
                      ),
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
