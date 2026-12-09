import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';

/// CEO Booking Progress - AUTO / LIVELY / EVIDENCE VERSION
/// NO manual "Mark as..." buttons. System watches Firebase + GPS + Chat + Cash + Ratings
/// and marks itself. Every auto-mark is logged with time for CEO trace.
/// Delete still dey under each booking ID.
/// FIXED: Line 394 bracket + CEOBookingProgressScreen alias + bookingId param for main.dart

// ALIAS: main.dart calls it CEOBookingProgressScreen (all caps CEO)
typedef CEOBookingProgressScreen = CeoBookingProgressScreen;

class CeoBookingProgressScreen extends StatefulWidget {
  final String? bookingId;
  const CeoBookingProgressScreen({super.key, this.bookingId});
  @override
  State<CeoBookingProgressScreen> createState() => _CeoBookingProgressScreenState();
}

class _CeoBookingProgressScreenState extends State<CeoBookingProgressScreen> {
  List<Map<String, dynamic>> _bookings = [];
  bool _loading = true;
  String _filter = 'all';
  String _search = '';
  bool _didOpenBookingId = false;

  @override
  void initState() { super.initState(); _listenAllBookings(); }

  String _displayId(Map b) {
    if (b['bookingId'] != null && b['bookingId'].toString().isNotEmpty) return b['bookingId'].toString();
    final raw = (b['id'] ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
    if (raw.length >= 7) return 'bk${raw.substring(raw.length - 7)}';
    if (raw.isNotEmpty) return 'bk$raw';
    return 'bk0000000';
  }

  void _listenAllBookings() {
    FirebaseDatabase.instance.ref('bookings').onValue.listen((e) {
      final v = e.snapshot.value;
      final List<Map<String, dynamic>> list = [];
      if (v is Map) {
        v.forEach((k, val) {
          if (val is Map) {
            final item = Map<String, dynamic>.from(val);
            item['id'] = k;
            item['bookingId'] = item['bookingId'] ?? _displayId(item);
            list.add(item);
          }
        });
      }
      list.sort((a, b) => (b['createdAt'] ?? 0).toString().compareTo((a['createdAt'] ?? 0).toString()));
      if (mounted) setState(() { _bookings = list; _loading = false; });
      // If main.dart opened us with bookingId, jump straight to that booking trace
      if (!_didOpenBookingId && widget.bookingId != null && widget.bookingId!.isNotEmpty && list.isNotEmpty) {
        final want = widget.bookingId!.toString();
        Map<String, dynamic>? found;
        for (final b in list) {
          if (b['id'].toString() == want || _displayId(b) == want || (b['bookingId'] ?? '').toString() == want) { found = b; break; }
        }
        if (found != null && mounted) {
          _didOpenBookingId = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            Navigator.push(context, MaterialPageRoute(builder: (_) => _BookingTraceDetail(booking: found!, displayId: _displayId(found!))));
          });
        }
      }
    });
  }

  Future<void> _deleteBooking(Map b) async {
    final displayId = _displayId(b);
    final realId = (b['id'] ?? '').toString();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('Delete $displayId ?', style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
        content: Text('Delete PERMANENTLY:\n• Main Booking - $displayId\n• ALL chats\n• ALL trace log\n• Cash & Ratings\n\nNo undo. Continue?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Delete All', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
        ],
      ),
    );
    if (confirm != true) return;
    await FirebaseDatabase.instance.ref('bookings/$realId').remove();
    await FirebaseDatabase.instance.ref('booking_messages/$realId').remove();
    await FirebaseDatabase.instance.ref('booking_events/$realId').remove();
    await FirebaseDatabase.instance.ref('booking_ratings/$realId').remove().catchError((_) {});
    await FirebaseDatabase.instance.ref('nurse_locations/$realId').remove().catchError((_) {});
    try { await FirebaseFirestore.instance.collection('bookings').doc(realId).delete(); } catch (_) {}
    if (mounted) { setState(() => _bookings.removeWhere((x) => x['id'] == realId)); ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$displayId deleted with all chats'))); }
  }

  List<Map<String, dynamic>> get _filtered {
    var list = _bookings;
    if (_filter != 'all') list = list.where((b) => _autoStatus(b) == _filter).toList();
    if (_search.trim().isNotEmpty) {
      final q = _search.toLowerCase();
      list = list.where((b) => _displayId(b).toLowerCase().contains(q) || (b['clientName'] ?? '').toString().toLowerCase().contains(q) || (b['nurseName'] ?? '').toString().toLowerCase().contains(q)).toList();
    }
    return list;
  }

  String _autoStatus(Map b) {
    if (b['clientRating'] != null && b['nurseRating'] != null) return 'rated';
    if (b['clientRating'] != null || b['nurseRating'] != null) return 'rated';
    if (b['cashConfirmed'] == true) return 'cash_paid';
    if (b['workDoneAt'] != null) return 'work_done';
    if (b['workStartedAt'] != null) return 'work_started';
    if (b['arrivedAt'] != null) return 'arrived';
    if (b['onTheWayAt'] != null) return 'on_the_way';
    if (b['acceptedAt'] != null) return 'accepted';
    return (b['status'] ?? 'pending').toString();
  }

  Color _statusColor(String s) {
    switch (s) {
      case 'pending': return Colors.orange;
      case 'accepted': case 'on_the_way': case 'arrived': case 'work_started': return Colors.blue;
      case 'work_done': case 'cash_paid': case 'rated': case 'client_confirmed': return Colors.green;
      case 'rejected': case 'cancelled': case 'disputed': return Colors.red;
      default: return Colors.grey;
    }
  }

  String _money(dynamic v) { if (v == null) return 'GHS 0'; final n = v is num ? v : num.tryParse(v.toString()) ?? 0; return 'GHS ${n.toStringAsFixed(0)}'; }
  String _date(dynamic ms) { if (ms == null) return ''; final n = ms is num ? ms.toInt() : int.tryParse(ms.toString()) ?? 0; if (n <= 0) return ''; final d = DateTime.fromMillisecondsSinceEpoch(n); return '${d.day}/${d.month}/${d.year} ${d.hour}:${d.minute.toString().padLeft(2, '0')}'; }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, title: const Text('CEO - Booking Progress (AUTO)', style: TextStyle(fontWeight: FontWeight.bold))),
      body: Column(
        children: [
          const Padding(padding: EdgeInsets.fromLTRB(12, 12, 12, 4), child: Row(children: [Icon(Icons.circle, color: Colors.green, size: 12), SizedBox(width: 6), Text('LIVE - Auto-marking from real events', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold))])),
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(onChanged: (v) => setState(() => _search = v), decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search bk3567543, client, nurse', border: OutlineInputBorder())),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [for (final f in ['all', 'pending', 'accepted', 'on_the_way', 'arrived', 'work_started', 'work_done', 'cash_paid', 'rated', 'disputed']) Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(label: Text(f.replaceAll('_', ' ').toUpperCase()), selected: _filter == f, onSelected: (_) => setState(() => _filter = f)))]),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: _loading ? const Center(child: CircularProgressIndicator()) : _filtered.isEmpty ? const Center(child: Text('No bookings found')) : ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: _filtered.length,
              itemBuilder: (ctx, i) {
                final b = _filtered[i];
                final status = _autoStatus(b);
                return Card(
                  margin: const EdgeInsets.only(bottom: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Column(
                      children: [
                        ListTile(
                          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => _BookingTraceDetail(booking: b, displayId: _displayId(b)))),
                          leading: Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: const Color(0xFF880E4F), borderRadius: BorderRadius.circular(10)), child: const Icon(Icons.receipt_long, color: Colors.white)),
                          title: Text(_displayId(b), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: Color(0xFF880E4F))),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SizedBox(height: 3),
                              Text('Client: ${b['clientName'] ?? 'Client'}  •  Nurse: ${b['nurseName'] ?? 'Nurse'}'),
                              Text('Service: ${b['service'] ?? b['serviceType'] ?? 'Service'}  •  ${_money(b['amount'] ?? b['price'])}'),
                              Text('Date: ${_date(b['createdAt'])}'),
                              const SizedBox(height: 4),
                              Row(children: [
                                Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3), decoration: BoxDecoration(color: _statusColor(status), borderRadius: BorderRadius.circular(8)), child: Text('AUTO: ${status.toUpperCase().replaceAll('_', ' ')}', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold))),
                                const SizedBox(width: 6),
                                if (b['cashConfirmed'] == true) const Text('💵 Cash Paid', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold, fontSize: 12)),
                                if (b['clientRating'] != null || b['nurseRating'] != null) const Text('  ⭐ Rated', style: TextStyle(color: Colors.orange, fontWeight: FontWeight.bold, fontSize: 12)),
                              ]),
                            ],
                          ),
                          trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                          child: Row(children: [
                            Expanded(child: OutlinedButton.icon(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => _BookingTraceDetail(booking: b, displayId: _displayId(b)))), icon: const Icon(Icons.visibility, size: 18, color: Color(0xFF880E4F)), label: const Text('Open Trace', style: TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.bold)), style: OutlinedButton.styleFrom(side: const BorderSide(color: Color(0xFF880E4F))))),
                            const SizedBox(width: 10),
                            Expanded(child: ElevatedButton.icon(onPressed: () => _deleteBooking(b), icon: const Icon(Icons.delete_forever, size: 18, color: Colors.white), label: const Text('Delete Booking', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), style: ElevatedButton.styleFrom(backgroundColor: Colors.red))),
                          ]),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _BookingTraceDetail extends StatefulWidget {
  final Map<String, dynamic> booking;
  final String displayId;
  const _BookingTraceDetail({required this.booking, required this.displayId});
  @override
  State<_BookingTraceDetail> createState() => _BookingTraceDetailState();
}

class _BookingTraceDetailState extends State<_BookingTraceDetail> {
  Map<String, dynamic> _b = {};
  List<Map<String, dynamic>> _messages = [];
  List<Map<String, dynamic>> _events = [];
  Map<String, dynamic>? _nurseLoc;
  String _lastAutoStatus = '';
  final TextEditingController _msgCtrl = TextEditingController();
  String get _id => (_b['id'] ?? widget.booking['id']).toString();

  final List<Map<String, String>> _steps = [
    {'key': 'pending', 'label': 'Pending'},
    {'key': 'accepted', 'label': 'Accepted'},
    {'key': 'on_the_way', 'label': 'On The Way'},
    {'key': 'arrived', 'label': 'Arrived'},
    {'key': 'work_started', 'label': 'Work Started'},
    {'key': 'work_done', 'label': 'Work Done'},
    {'key': 'cash_paid', 'label': 'Cash Paid'},
    {'key': 'rated', 'label': 'Rated (Both Sides)'},
  ];

  @override
  void initState() {
    super.initState();
    _b = Map<String, dynamic>.from(widget.booking);
    _lastAutoStatus = _autoStatus(_b);
    _listenBooking();
    _listenMessages();
    _listenEvents();
    _listenNurseLocation();
  }

  @override
  void dispose() { _msgCtrl.dispose(); super.dispose(); }

  String _autoStatus(Map b) {
    if (b['clientRating'] != null && b['nurseRating'] != null) return 'rated';
    if (b['clientRating'] != null || b['nurseRating'] != null) return 'rated';
    if (b['cashConfirmed'] == true) return 'cash_paid';
    if (b['workDoneAt'] != null) return 'work_done';
    if (b['workStartedAt'] != null) return 'work_started';
    if (b['arrivedAt'] != null) return 'arrived';
    if (b['onTheWayAt'] != null) return 'on_the_way';
    if (b['acceptedAt'] != null) return 'accepted';
    return (b['status'] ?? 'pending').toString();
  }

  double _distanceKm(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371;
    final dLat = (lat2 - lat1) * 3.14159 / 180;
    final dLon = (lon2 - lon1) * 3.14159 / 180;
    final a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1 * 3.14159 / 180) * cos(lat2 * 3.14159 / 180) * sin(dLon / 2) * sin(dLon / 2);
    return r * 2 * atan2(sqrt(a), sqrt(1 - a));
  }

  double? _num(dynamic v) { if (v == null) return null; if (v is num) return v.toDouble(); return double.tryParse(v.toString()); }
  String _date(dynamic ms) { if (ms == null) return ''; final n = ms is num ? ms.toInt() : int.tryParse(ms.toString()) ?? 0; if (n <= 0) return 'Pending'; final d = DateTime.fromMillisecondsSinceEpoch(n); return '${d.day}/${d.month}/${d.year} ${d.hour}:${d.minute.toString().padLeft(2, '0')}'; }
  String _money(dynamic v) { if (v == null) return 'GHS 0'; final n = v is num ? v : num.tryParse(v.toString()) ?? 0; return 'GHS ${n.toStringAsFixed(0)}'; }

  Future<void> _logEvent(String action, String by, {String proof = ''}) async {
    await FirebaseDatabase.instance.ref('booking_events/$_id').push().set({'action': action, 'by': by, 'proof': proof, 'createdAt': DateTime.now().millisecondsSinceEpoch});
  }

  Future<void> _autoMark(String newStatus, String proof) async {
    if (newStatus == _lastAutoStatus) return;
    _lastAutoStatus = newStatus;
    final now = DateTime.now().millisecondsSinceEpoch;
    final Map<String, dynamic> update = {'status': newStatus, 'lastAutoMarkedAt': now, 'lastAutoProof': proof};
    if (newStatus == 'accepted') update['acceptedAt'] = now;
    if (newStatus == 'on_the_way') update['onTheWayAt'] = now;
    if (newStatus == 'arrived') update['arrivedAt'] = now;
    if (newStatus == 'work_started') update['workStartedAt'] = now;
    if (newStatus == 'work_done') update['workDoneAt'] = now;
    await FirebaseDatabase.instance.ref('bookings/$_id').update(update);
    await _logEvent('AUTO-MARKED: $newStatus', 'SYSTEM (Auto)', proof: proof);
  }

  void _listenBooking() {
    FirebaseDatabase.instance.ref('bookings/$_id').onValue.listen((e) {
      final v = e.snapshot.value;
      if (v is Map && mounted) {
        setState(() { _b = Map<String, dynamic>.from(v); _b['id'] = _id; });
        final s = _autoStatus(_b);
        if (s != _lastAutoStatus && s != 'pending') {
          _logEvent('AUTO-DETECTED: $s from booking data', 'SYSTEM (Auto)', proof: 'acceptedAt/cash/rating timestamp in booking');
          _lastAutoStatus = s;
        }
        _checkGpsAutoMark();
      }
    });
  }

  void _listenMessages() {
    FirebaseDatabase.instance.ref('booking_messages/$_id').onValue.listen((e) {
      final v = e.snapshot.value;
      final List<Map<String, dynamic>> list = [];
      if (v is Map) { v.forEach((k, val) { if (val is Map) { final m = Map<String, dynamic>.from(val); m['id'] = k; list.add(m); } }); }
      list.sort((a, b) => (a['createdAt'] ?? 0).toString().compareTo((b['createdAt'] ?? 0).toString()));
      if (mounted) setState(() => _messages = list);
    });
  }

  void _listenEvents() {
    FirebaseDatabase.instance.ref('booking_events/$_id').onValue.listen((e) {
      final v = e.snapshot.value;
      final List<Map<String, dynamic>> list = [];
      if (v is Map) { v.forEach((k, val) { if (val is Map) { final m = Map<String, dynamic>.from(val); m['id'] = k; list.add(m); } }); }
      list.sort((a, b) => (b['createdAt'] ?? 0).toString().compareTo((a['createdAt'] ?? 0).toString()));
      if (mounted) setState(() => _events = list);
    });
  }

  void _listenNurseLocation() {
    FirebaseDatabase.instance.ref('nurse_locations/$_id').onValue.listen((e) {
      final v = e.snapshot.value;
      if (v is Map && mounted) { setState(() => _nurseLoc = Map<String, dynamic>.from(v)); _checkGpsAutoMark(); }
    });
  }

  Future<void> _checkGpsAutoMark() async {
    if (_nurseLoc == null) return;
    final nLat = _num(_nurseLoc!['lat'] ?? _nurseLoc!['latitude']);
    final nLng = _num(_nurseLoc!['lng'] ?? _nurseLoc!['longitude']);
    final cLat = _num(_b['patientLat'] ?? _b['clientLat'] ?? _b['lat']);
    final cLng = _num(_b['patientLng'] ?? _b['clientLng'] ?? _b['lng']);
    if (nLat == null || nLng == null || cLat == null || cLng == null) return;
    final dist = _distanceKm(nLat, nLng, cLat, cLng);
    final s = _autoStatus(_b);
    if (s == 'on_the_way' && dist <= 0.1) { await _autoMark('arrived', 'GPS: Nurse within ${(dist * 1000).toStringAsFixed(0)}m of client - auto Arrived'); }
  }

  Future<void> _sendCeoMessage() async {
    final txt = _msgCtrl.text.trim();
    if (txt.isEmpty) return;
    await FirebaseDatabase.instance.ref('booking_messages/$_id').push().set({'sender': 'CEO', 'text': txt, 'createdAt': DateTime.now().millisecondsSinceEpoch});
    _msgCtrl.clear();
  }

  @override
  Widget build(BuildContext context) {
    final status = _autoStatus(_b);
    final currentIdx = _steps.indexWhere((e) => e['key'] == status);
    final idx = currentIdx < 0 ? 0 : currentIdx;
    final nLat = _num(_nurseLoc?['lat'] ?? _nurseLoc?['latitude']);
    final nLng = _num(_nurseLoc?['lng'] ?? _nurseLoc?['longitude']);
    final cLat = _num(_b['patientLat'] ?? _b['clientLat']);
    final cLng = _num(_b['patientLng'] ?? _b['clientLng']);
    double? distKm;
    if (nLat != null && nLng != null && cLat != null && cLng != null) distKm = _distanceKm(nLat, nLng, cLat, cLng);

    return Scaffold(
      appBar: AppBar(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, title: Text(widget.displayId, style: const TextStyle(fontWeight: FontWeight.bold))),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Client: ${_b['clientName'] ?? ''}  •  Nurse: ${_b['nurseName'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 6),
                    Text('Service: ${_b['service'] ?? _b['serviceType'] ?? ''}  •  ${_money(_b['amount'] ?? _b['price'])}'),
                    Text('Address: ${_b['address'] ?? _b['patientLocation'] ?? _b['location'] ?? ''}'),
                    const SizedBox(height: 6),
                    Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5), decoration: BoxDecoration(color: status == 'pending' ? Colors.orange : status == 'rated' ? Colors.green : Colors.blue, borderRadius: BorderRadius.circular(8)), child: Text('AUTO: ${status.toUpperCase().replaceAll('_', ' ')}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
                    if (distKm != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('📍 Nurse distance: ${distKm.toStringAsFixed(2)} km from client', style: const TextStyle(fontWeight: FontWeight.bold))),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Progress', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 8),
                    for (int i = 0; i < _steps.length; i++)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Column(
                            children: [
                              Container(
                                width: 24,
                                height: 24,
                                decoration: BoxDecoration(shape: BoxShape.circle, color: i <= idx ? Colors.green : Colors.grey),
                                child: i < idx ? const Icon(Icons.check, size: 14, color: Colors.white) : i == idx ? const Icon(Icons.radio_button_checked, size: 14, color: Colors.white) : null,
                              ),
                              if (i != _steps.length - 1) Container(width: 2, height: 24, color: Colors.grey),
                            ],
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(_steps[i]['label'] ?? '', style: TextStyle(fontWeight: i == idx ? FontWeight.bold : FontWeight.normal)),
                                Text(_date(_b['${_steps[i]['key']}At'] ?? _b['${_steps[i]['key']}']), style: const TextStyle(color: Colors.grey, fontSize: 12)),
                              ],
                            ),
                          ),
                          if (i == idx) const Text('IN PROGRESS', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    const SizedBox(height: 12),
                    const Text('The progress is auto-updated when the nurse changes status. No manual update is needed.', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Trace / Evidence Log', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 8),
                    if (_events.isEmpty) const Text('No events yet - system go log here automatically.', style: TextStyle(color: Colors.grey)),
                    for (final ev in _events) ListTile(leading: const Icon(Icons.history, size: 20), title: Text(ev['action']?.toString() ?? ''), subtitle: Text('${ev['by'] ?? ''} • ${_date(ev['createdAt'])}${ev['proof'] != null && ev['proof'].toString().isNotEmpty ? '\nProof: ${ev['proof']}' : ''}')),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Chat (CEO can talk here)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 8),
                    if (_messages.isEmpty) const Text('No messages yet.', style: TextStyle(color: Colors.grey)),
                    for (final m in _messages) ListTile(leading: CircleAvatar(child: Text((m['sender'] ?? '?').toString().substring(0, 1))), title: Text(m['sender']?.toString() ?? ''), subtitle: Text('${m['text'] ?? ''}\n${_date(m['createdAt'])}')),
                    Row(children: [Expanded(child: TextField(controller: _msgCtrl, decoration: const InputDecoration(hintText: 'Type message as CEO...', border: OutlineInputBorder()))), const SizedBox(width: 8), IconButton(onPressed: _sendCeoMessage, icon: const Icon(Icons.send, color: Color(0xFF880E4F)))]),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Cash & Ratings', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 8),
                    Text('Cash Confirmed: ${_b['cashConfirmed'] == true ? 'YES ✅' : 'NO - Pending'}'),
                    Text('Client Rating: ${_b['clientRating'] ?? 'Not rated yet'}'),
                    Text('Nurse Rating: ${_b['nurseRating'] ?? 'Not rated yet'}'),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
