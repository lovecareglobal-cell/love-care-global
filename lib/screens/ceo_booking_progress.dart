import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';

/// CEO Booking Progress - AUTO / LIVELY / EVIDENCE VERSION
/// NO manual "Mark as..." buttons. System watches Firebase + GPS + Chat + Cash + Ratings
/// and marks itself. Every auto-mark is logged with time for CEO trace.
/// Delete still dey under each booking ID.

class CeoBookingProgressScreen extends StatefulWidget {
  const CeoBookingProgressScreen({super.key});
  @override
  State<CeoBookingProgressScreen> createState() => _CeoBookingProgressScreenState();
}

class _CeoBookingProgressScreenState extends State<CeoBookingProgressScreen> {
  List<Map<String, dynamic>> _bookings = [];
  bool _loading = true;
  String _filter = 'all';
  String _search = '';

  @override
  void initState() { super.initState(); _listenAllBookings(); }

  String _displayId(Map b) {
    if (b['bookingId'] != null && b['bookingId'].toString().isNotEmpty) return b['bookingId'].toString();
    final raw = (b['id'] ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
    if (raw.length >= 7) return 'bk${raw.substring(raw.length - 7)}';
    if (raw.isNotEmpty) return 'bk$raw';
    return 'bk0000000';
  }

  // LIVELY: onValue, not get() once. Any change for any booking -> list updates instantly.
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

  // AUTO STATUS - derived from REAL evidence, not manual button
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

// =====================================================================
// DETAIL - AUTO WATCHER
// =====================================================================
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

  // AUTO STATUS - same logic as list, from timestamps / cash / ratings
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

  Future<void> _logEvent(String action, String by, {String proof = ''}) async {
    await FirebaseDatabase.instance.ref('booking_events/$_id').push().set({'action': action, 'by': by, 'proof': proof, 'createdAt': DateTime.now().millisecondsSinceEpoch});
  }

  // AUTO: when status changes by evidence, log it + save status field so list updates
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
          // Evidence already in booking (acceptedAt, cashConfirmed, ratings) -> log once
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
      if (v is Map) {
        v.forEach((k, val) { if (val is Map) { final m = Map<String, dynamic>.from(val); m['id'] = k; list.add(m); } });
        list.sort((a, b) => (a['createdAt'] ?? 0).toString().compareTo((b['createdAt'] ?? 0).toString()));
      }
      if (mounted) setState(() => _messages = list);
      // AUTO from chat keywords - real evidence, not manual button
      if (list.isNotEmpty) {
        final last = list.last;
        final text = (last['text'] ?? '').toString().toLowerCase();
        final sender = (last['sender'] ?? '').toString();
        if (sender == 'nurse') {
          if (text.contains('on my way') || text.contains('on the way') || text.contains('coming')) _autoMark('on_the_way', 'Nurse chat: "$text"');
          if (text.contains('arrived') || text.contains('i am here') || text.contains("i'm here")) _autoMark('arrived', 'Nurse chat: "$text"');
          if (text.contains('start') && text.contains('work')) _autoMark('work_started', 'Nurse chat: "$text"');
          if (text.contains('done') || text.contains('finish')) _autoMark('work_done', 'Nurse chat: "$text"');
        }
        if (text.contains('paid') || text.contains('cash')) _autoMark('cash_paid', 'Chat mentions cash: "$text"');
      }
    });
  }

  void _listenEvents() {
    FirebaseDatabase.instance.ref('booking_events/$_id').onValue.listen((e) {
      final v = e.snapshot.value;
      final List<Map<String, dynamic>> list = [];
      if (v is Map) {
        v.forEach((k, val) { if (val is Map) { final m = Map<String, dynamic>.from(val); m['id'] = k; list.add(m); } });
        list.sort((a, b) => (b['createdAt'] ?? 0).toString().compareTo((a['createdAt'] ?? 0).toString()));
      }
      if (mounted) setState(() => _events = list);
    });
  }

  // AUTO from GPS: nurse_locations / bookingId -> {lat, lng, updatedAt}
  void _listenNurseLocation() {
    FirebaseDatabase.instance.ref('nurse_locations/$_id').onValue.listen((e) {
      final v = e.snapshot.value;
      if (v is Map && mounted) setState(() => _nurseLoc = Map<String, dynamic>.from(v));
      _checkGpsAutoMark();
    });
  }

  void _checkGpsAutoMark() {
    final clientLat = _num(_b['clientLat'] ?? _b['lat']);
    final clientLng = _num(_b['clientLng'] ?? _b['lng']);
    final nurseLat = _num(_nurseLoc?['lat']);
    final nurseLng = _num(_nurseLoc?['lng']);
    if (clientLat == null || clientLng == null || nurseLat == null || nurseLng == null) return;
    final dist = _distanceKm(nurseLat, nurseLng, clientLat, clientLng);
    // Nurse don start move = On The Way (if still far but moving - we mark from first GPS after accept)
    if (dist > 0.5 && _autoStatus(_b) == 'accepted') _autoMark('on_the_way', 'GPS: Nurse moving, ${dist.toStringAsFixed(2)} km away');
    // Nurse reach = Arrived (within 200m)
    if (dist <= 0.2) _autoMark('arrived', 'GPS: Nurse within ${dist.toStringAsFixed(2)} km of client');
  }

  Future<void> _sendCeoMessage() async {
    final t = _msgCtrl.text.trim();
    if (t.isEmpty) return;
    _msgCtrl.clear();
    await FirebaseDatabase.instance.ref('booking_messages/$_id').push().set({'sender': 'ceo', 'senderName': 'CEO / Admin', 'text': t, 'createdAt': DateTime.now().millisecondsSinceEpoch});
    await _logEvent('CEO sent message: $t', 'CEO');
  }

  Future<void> _deleteThisBooking() async {
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: Text('Delete ${widget.displayId} ?', style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold)), content: const Text('Delete main booking + ALL chats + ALL trace log. No undo.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Delete All', style: TextStyle(color: Colors.white)))]));
    if (confirm != true) return;
    await FirebaseDatabase.instance.ref('bookings/$_id').remove();
    await FirebaseDatabase.instance.ref('booking_messages/$_id').remove();
    await FirebaseDatabase.instance.ref('booking_events/$_id').remove();
    await FirebaseDatabase.instance.ref('nurse_locations/$_id').remove().catchError((_) {});
    try { await FirebaseFirestore.instance.collection('bookings').doc(_id).delete(); } catch (_) {}
    if (mounted) { Navigator.pop(context); ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${widget.displayId} deleted with all chats'))); }
  }

  String _date(dynamic ms) { if (ms == null) return ''; final n = ms is num ? ms.toInt() : int.tryParse(ms.toString()) ?? 0; if (n <= 0) return ''; final d = DateTime.fromMillisecondsSinceEpoch(n); return '${d.day}/${d.month}/${d.year} ${d.hour}:${d.minute.toString().padLeft(2, '0')}'; }
  String _money(dynamic v) { if (v == null) return 'GHS 0'; final n = v is num ? v : num.tryParse(v.toString()) ?? 0; return 'GHS ${n.toStringAsFixed(0)}'; }

  Widget _ratingCard(String who, dynamic stars, dynamic comment, String emptyText) {
    return Expanded(child: Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.grey.shade300)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(who, style: const TextStyle(fontWeight: FontWeight.bold)), const SizedBox(height: 6), Text(stars == null ? '⭐ Not rated yet' : '⭐ $stars / 5', style: TextStyle(fontWeight: FontWeight.bold, color: stars == null ? Colors.black45 : Colors.orange)), const SizedBox(height: 4), Text(comment?.toString() ?? emptyText, style: const TextStyle(color: Colors.black54, fontSize: 13))])));
  }

  @override
  Widget build(BuildContext context) {
    final status = _autoStatus(_b);
    final idx = _steps.indexWhere((s) => s['key'] == status);
    final currentIdx = idx < 0 ? 0 : idx;
    final cashDone = _b['cashConfirmed'] == true || status == 'cash_paid' || status == 'rated';
    return Scaffold(
      appBar: AppBar(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, leading: IconButton(icon: const Icon(Icons.arrow_back, color: Colors.white), onPressed: () => Navigator.pop(context)), title: Text('${widget.displayId} - AUTO', style: const TextStyle(fontWeight: FontWeight.bold)), actions: [IconButton(onPressed: _deleteThisBooking, icon: const Icon(Icons.delete_forever, color: Colors.white))]),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(children: [Icon(Icons.circle, color: Colors.green, size: 12), SizedBox(width: 6), Text('LIVE AUTO - No manual marking', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold))]),
            const SizedBox(height: 10),
            Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(widget.displayId, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Color(0xFF880E4F))), const SizedBox(height: 6), Text('Service: ${_b['service'] ?? _b['serviceType'] ?? 'Service'}'), Text('Client: ${_b['clientName'] ?? 'Client'}  •  Phone: ${_b['clientPhone'] ?? _b['phone'] ?? '-'}'), Text('Nurse: ${_b['nurseName'] ?? 'Nurse'}  •  Phone: ${_b['nursePhone'] ?? '-'}'), Text('Amount: ${_money(_b['amount'] ?? _b['price'])}'), Text('Address: ${_b['address'] ?? '-'}'), Text('Created: ${_date(_b['createdAt'])}'), const SizedBox(height: 8), Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5), decoration: BoxDecoration(color: const Color(0xFF880E4F), borderRadius: BorderRadius.circular(8)), child: Text('AUTO STATUS: ${status.toUpperCase().replaceAll('_', ' ')}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))), if (_nurseLoc != null) Text('Nurse Live GPS: ${_nurseLoc!['lat']}, ${_nurseLoc!['lng']}', style: const TextStyle(color: Colors.black54, fontSize: 12))]))),
            const SizedBox(height: 16),
            const Text('Booking Journey - Auto from Evidence', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            const SizedBox(height: 10),
            Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(children: [for (int i = 0; i < _steps.length; i++) Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Column(children: [Container(width: 30, height: 30, decoration: BoxDecoration(shape: BoxShape.circle, color: i <= currentIdx ? const Color(0xFF880E4F) : Colors.grey.shade300), child: Icon(i < currentIdx ? Icons.check : i == currentIdx ? Icons.radio_button_checked : Icons.radio_button_unchecked, color: Colors.white, size: 16)), if (i != _steps.length - 1) Container(width: 3, height: 22, color: i < currentIdx ? const Color(0xFF880E4F) : Colors.grey.shade300)]), const SizedBox(width: 10), Expanded(child: Padding(padding: const EdgeInsets.only(top: 4), child: Text(_steps[i]['label']!, style: TextStyle(fontWeight: i == currentIdx ? FontWeight.bold : FontWeight.w600, color: i <= currentIdx ? Colors.black87 : Colors.black45))))), if (i == currentIdx) const Text('◀ AUTO HERE', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold, fontSize: 12))]), const SizedBox(height: 10), const Text('No button to press. System marks itself when GPS / Chat / Cash / Rating evidence arrives.', style: TextStyle(color: Colors.black54, fontSize: 12), textAlign: TextAlign.center)])))),
            const SizedBox(height: 16),
            const Text('💵 Cash Payment - Auto', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            const SizedBox(height: 8),
            Card(color: cashDone ? Colors.green.shade50 : Colors.white, child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(cashDone ? '✅ AUTO: Cash Paid - ${_money(_b['cashAmount'] ?? _b['amount'] ?? _b['price'])}' : '⏳ Waiting for cash evidence - ${_money(_b['amount'] ?? _b['price'])}', style: const TextStyle(fontWeight: FontWeight.bold)), if (cashDone) Text('Confirmed at: ${_date(_b['cashConfirmedAt'])}  •  By: ${_b['cashConfirmedBy'] ?? 'System'}', style: const TextStyle(color: Colors.black54, fontSize: 13)), const SizedBox(height: 4), const Text('Auto-marks when cashConfirmed = true OR chat says "paid / cash" OR client confirms.', style: TextStyle(color: Colors.black54, fontSize: 12))]))),
            const SizedBox(height: 16),
            const Text('⭐ Ratings - Both Sides (Auto)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            const SizedBox(height: 8),
            Row(children: [_ratingCard('Client → Nurse', _b['clientRating'] ?? _b['ratingByClient'], _b['clientRatingComment'] ?? _b['ratingComment'], 'Client never rate nurse yet'), const SizedBox(width: 10), _ratingCard('Nurse → Client', _b['nurseRating'] ?? _b['ratingByNurse'], _b['nurseRatingComment'], 'Nurse never rate client yet')]),
            const SizedBox(height: 16),
            const Text('💬 Full Chat - Live Trace', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            const SizedBox(height: 8),
            Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(children: [SizedBox(height: 300, child: _messages.isEmpty ? const Center(child: Text('No messages yet for this booking ID')) : ListView.builder(itemCount: _messages.length, itemBuilder: (ctx, i) { final m = _messages[i]; final sender = (m['sender'] ?? '').toString(); final isCeo = sender == 'ceo'; final isNurse = sender == 'nurse'; return Align(alignment: isCeo ? Alignment.centerRight : Alignment.centerLeft, child: Container(margin: const EdgeInsets.symmetric(vertical: 4), padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: isCeo ? const Color(0xFF880E4F) : isNurse ? Colors.blue.shade50 : Colors.green.shade50, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.grey.shade300)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('${isCeo ? 'CEO' : isNurse ? 'NURSE' : 'CLIENT'} • ${m['senderName'] ?? ''}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.black54)), Text((m['text'] ?? '').toString(), style: TextStyle(color: isCeo ? Colors.white : Colors.black87)), Text(_date(m['createdAt']), style: TextStyle(fontSize: 10, color: isCeo ? Colors.white70 : Colors.black45))]))); })), const SizedBox(height: 8), Row(children: [Expanded(child: TextField(controller: _msgCtrl, decoration: const InputDecoration(hintText: 'CEO message for this booking ID...', border: OutlineInputBorder()))), const SizedBox(width: 8), IconButton(onPressed: _sendCeoMessage, icon: const Icon(Icons.send, color: Color(0xFF880E4F)))])]))),
            const SizedBox(height: 16),
            const Text('🕵️ Trace Log - Auto Evidence', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            const SizedBox(height: 8),
            Card(child: Padding(padding: const EdgeInsets.all(12), child: _events.isEmpty ? const Text('No trace yet. System go log every auto-mark with time + proof here.', style: TextStyle(color: Colors.black54)) : Column(children: [for (final ev in _events) Padding(padding: const EdgeInsets.symmetric(vertical: 5), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [const Icon(Icons.history, size: 18, color: Color(0xFF880E4F)), const SizedBox(width: 8), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text((ev['action'] ?? '').toString(), style: const TextStyle(fontWeight: FontWeight.w600)), if (ev['proof'] != null && ev['proof'].toString().isNotEmpty) Text('Proof: ${ev['proof']}', style: const TextStyle(color: Colors.black54, fontSize: 12)), Text('By: ${ev['by'] ?? '-'}  •  ${_date(ev['createdAt'])}', style: const TextStyle(color: Colors.black54, fontSize: 12))]))]))]))),
            const SizedBox(height: 12),
            SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: _deleteThisBooking, icon: const Icon(Icons.delete_forever, color: Colors.white), label: const Text('Delete This Booking + All Chats', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), style: ElevatedButton.styleFrom(backgroundColor: Colors.red, padding: const EdgeInsets.symmetric(vertical: 14)))),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}
