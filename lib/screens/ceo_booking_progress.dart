import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';

class CEOBookingProgressScreen extends StatefulWidget {
  final String bookingId;
  const CEOBookingProgressScreen({super.key, required this.bookingId});

  @override
  State<CEOBookingProgressScreen> createState() => _CEOBookingProgressScreenState();
}

class _CEOBookingProgressScreenState extends State<CEOBookingProgressScreen> {
  Map<String, dynamic> _merged = {};
  Map<String, dynamic>? get b => _merged.isEmpty ? null : _merged;
  final List<StreamSubscription> _subs = [];
  bool _loading = false; // NEVER block paint on Firebase
  String _nurseId = '';
  int _lastTs = 0;
  String _liveSource = '';
  List<Map<String, dynamic>> _allBookings = [];
  String _diag = 'waiting...';

  @override
  void initState() {
    super.initState();
    _listenAll();
  }

  // ROOT CAUSE FIX: client/nurse never write to bookings/{id} after creation.
  // They write to ceoBookings, bookingsByNurse, bookingsByClient, Firestore
  // bookingsByNurse/job_offers/bookings. So CEO must listen to ALL of them
  // and merge by newest updatedAt, otherwise the balls never move.
  void _listenAll() {
    try { _listenAllInner(); } catch (e) { if (mounted) setState(() => _diag = 'listen error: $e'); }
  }
  void _listenAllInner() {
    final db = FirebaseDatabase.instance;
    final fs = FirebaseFirestore.instance;
    void apply(Map m, String src) {
      if (m.isEmpty) return;
      final ts = _num(m['lastChangedAt'] ?? m['updatedAt'] ?? m['time'] ?? m['createdAt'] ?? 0).toInt();
      final nid = (m['nurseId'] ?? m['nurseUid'] ?? '').toString();
      final cid = (m['clientId'] ?? m['clientUid'] ?? m['userId'] ?? '').toString();
      if (cid.isNotEmpty) _listenClientMirror(cid);
      if (nid.isNotEmpty && _nurseId.isEmpty) { _nurseId = nid; _listenNurseMirrors(); }
      if (!mounted) return;
      setState(() {
        // Newer event wins for status; other fields merge so nothing is lost
        if (ts >= _lastTs) { _lastTs = ts; _liveSource = src; }
        for (final e in m.entries) {
          final k = e.key.toString();
          if (k == 'status' && ts < _lastTs) continue;
          _merged[k] = e.value;
        }
        _loading = false;
      });
    }
    Map<String, dynamic> asMap(dynamic v) { if (v is Map) return Map<String, dynamic>.from(v.map((k, val) => MapEntry(k.toString(), val))); return {}; }
    _subs.add(db.ref('bookings/${widget.bookingId}').onValue.listen((e) => apply(asMap(e.snapshot.value), 'bookings')));
    _subs.add(db.ref('ceoBookings/${widget.bookingId}').onValue.listen((e) => apply(asMap(e.snapshot.value), 'ceoBookings')));
    _subs.add(db.ref('ceoNotifications/${widget.bookingId}').onValue.listen((e) => apply(asMap(e.snapshot.value), 'ceoNotifications')));
    _subs.add(fs.collection('bookings').doc(widget.bookingId).snapshots().listen((d) { if (d.exists) apply(Map<String, dynamic>.from(d.data()!), 'Firestore bookings'); }));
    // NurseId is not known yet - resolve once, then listen to nurse mirrors
    db.ref('ceoBookings/${widget.bookingId}/nurseId').get().then((s) { if (s.exists) { _nurseId = s.value.toString(); _listenNurseMirrors(); } });
    db.ref('bookings/${widget.bookingId}/nurseId').get().then((s) { if (s.exists) { _nurseId = s.value.toString(); _listenNurseMirrors(); } });
    Future<void> scanAll() async {
      try {
        for (final path in ['ceoBookings', 'bookings']) {
          final s = await db.ref(path).get();
          if (s.exists && s.value is Map) {
            final List<Map<String, dynamic>> all = [];
            (s.value as Map).forEach((k, v) {
              if (v is Map) {
                final m = asMap(v); m['bookingId'] = m['bookingId'] ?? k.toString(); m['_key'] = k.toString();
                all.add(m);
                if (k.toString() == widget.bookingId || (m['bookingId'] ?? '').toString() == widget.bookingId) apply(m, 'scan:$path');
              }
            });
            if (mounted) setState(() { _allBookings = all; _diag = 'scanned $path: ${all.length} bookings'; _loading = false; });
          }
        }
      } catch (e) { if (mounted) setState(() => _diag = 'scan failed: $e'); }
    }
    scanAll();
    // Safety: if nothing arrives in 8s, stop spinner - stream will still update later
    Future.delayed(const Duration(seconds: 8), () { if (mounted && _loading) setState(() => _loading = false); });
  }

  bool _clientListening = false;
  void _listenClientMirror(String cid) {
    if (_clientListening || cid.isEmpty) return;
    _clientListening = true;
    final db = FirebaseDatabase.instance;
    Map<String, dynamic> asMap(dynamic v) { if (v is Map) return Map<String, dynamic>.from(v.map((k, val) => MapEntry(k.toString(), val))); return {}; }
    void apply2(Map m, String src) {
      if (m.isEmpty || !mounted) return;
      final ts = _num(m['lastChangedAt'] ?? m['updatedAt'] ?? m['time'] ?? m['createdAt'] ?? 0).toInt();
      setState(() { if (ts >= _lastTs) _lastTs = ts; for (final e in m.entries) { final k = e.key.toString(); if (k == 'status' && ts < _lastTs) continue; _merged[k] = e.value; } _liveSource = src; _loading = false; });
    }
    _subs.add(db.ref('bookingsByClient/$cid/${widget.bookingId}').onValue.listen((e) => apply2(asMap(e.snapshot.value), 'bookingsByClient')));
    _subs.add(db.ref('clientBookings/$cid/${widget.bookingId}').onValue.listen((e) => apply2(asMap(e.snapshot.value), 'clientBookings')));
  }

  bool _nurseListening = false;
  void _listenNurseMirrors() {
    if (_nurseListening || _nurseId.isEmpty) return;
    _nurseListening = true;
    final db = FirebaseDatabase.instance;
    final fs = FirebaseFirestore.instance;
    Map<String, dynamic> asMap(dynamic v) { if (v is Map) return Map<String, dynamic>.from(v.map((k, val) => MapEntry(k.toString(), val))); return {}; }
    void apply(Map m, String src) {
      if (m.isEmpty || !mounted) return;
      final ts = _num(m['lastChangedAt'] ?? m['updatedAt'] ?? m['time'] ?? m['createdAt'] ?? 0).toInt();
      setState(() { if (ts >= _lastTs) _lastTs = ts; for (final e in m.entries) { final k = e.key.toString(); if (k == 'status' && ts < _lastTs) continue; _merged[k] = e.value; } _liveSource = src; _loading = false; });
    }
    _subs.add(db.ref('bookingsByNurse/$_nurseId/${widget.bookingId}').onValue.listen((e) => apply(asMap(e.snapshot.value), 'bookingsByNurse')));
    _subs.add(db.ref('nurseBookings/$_nurseId/${widget.bookingId}').onValue.listen((e) => apply(asMap(e.snapshot.value), 'nurseBookings')));
    _subs.add(fs.collection('bookingsByNurse').doc(_nurseId).collection('bookings').doc(widget.bookingId).snapshots().listen((d) { if (d.exists) apply(Map<String, dynamic>.from(d.data()!), 'Firestore bookingsByNurse'); }));
    _subs.add(fs.collection('job_offers').doc(_nurseId).collection('offers').doc(widget.bookingId).snapshots().listen((d) { if (d.exists) apply(Map<String, dynamic>.from(d.data()!), 'Firestore job_offers'); }));
  }

  @override
  void dispose() {
    for (final s in _subs) { s.cancel(); }
    super.dispose();
  }

  // Normalise EVERY status word client/nurse use into CEO timeline
  String _norm(String raw) {
    final s = raw.toLowerCase().trim();
    if (['pending', 'new', 'waiting', ''].contains(s)) return 'pending';
    if (['accepted', 'accept', 'approved'].contains(s)) return 'accepted';
    if (['on_the_way', 'onway', 'on_way', 'en_route'].contains(s)) return 'on_the_way';
    if (['arrived', 'reach', 'reached'].contains(s)) return 'arrived';
    if (['started', 'work_started', 'working', 'in_progress', 'start_work'].contains(s)) return 'work_started';
    if (['close', 'closing'].contains(s)) return 'work_started';
    if (['finished', 'work_completed', 'work_done', 'work_done_by_nurse'].contains(s)) return 'work_done';
    if (['client_confirmed_finished', 'client_confirmed', 'client_confirmed_finished'].contains(s)) return 'client_confirmed';
    if (['cash_paid', 'cash_confirmed', 'cash_received_by_nurse', 'nurse_received_cash', 'cash_confirmed_by_nurse'].contains(s)) return 'cash_confirmed';
    if (['complete', 'completed', 'done', 'rated'].contains(s)) return 'cash_confirmed';
    if (s.startsWith('cancel') || s.startsWith('refund') || s.contains('reject')) return s;
    return s;
  }

  int _rank(String norm) {
    const order = ['pending', 'accepted', 'on_the_way', 'arrived', 'work_started', 'work_done', 'client_confirmed', 'cash_confirmed'];
    final i = order.indexOf(norm);
    return i < 0 ? 0 : i;
  }

  num _timeFor(String norm) {
    const keys = {'accepted': ['acceptedAt', 'accepted'], 'on_the_way': ['onTheWayAt', 'on_way_at', 'onTheWay'], 'arrived': ['arrivedAt', 'arrived'], 'work_started': ['workStartedAt', 'startWorkAt', 'workStarted', 'startedAt'], 'work_done': ['workDoneAt', 'workDone', 'finishedAt'], 'client_confirmed': ['clientConfirmedAt', 'clientConfirmedFinishedAt', 'clientConfirmed'], 'cash_confirmed': ['cashConfirmedAt', 'cash80ConfirmedAt', 'cashConfirmed', 'cashPaidAt']};
    for (final k in (keys[norm] ?? [])) { final v = _num(b?[k] ?? 0); if (v > 0) return v; }
    return 0;
  }

  // ---------- HELPERS ----------
  num _num(dynamic x) {
    if (x == null) return 0;
    if (x is num) return x;
    return num.tryParse(x.toString()) ?? 0;
  }

  String _date(num ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms.toInt());
    return '${d.day}/${d.month}/${d.year} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
  }

  String _money(dynamic v) {
    final n = _num(v);
    if (n == 0) return 'GHS 0';
    return 'GHS ${n.toStringAsFixed(0)}';
  }

  Future<void> _writeEverywhere(Map<String, dynamic> update) async {
    update['lastChangedBy'] = 'ceo';
    update['lastChangedAt'] = DateTime.now().millisecondsSinceEpoch;
    update['updatedAt'] = update['lastChangedAt'];
    final db = FirebaseDatabase.instance;
    try { await db.ref('bookings/${widget.bookingId}').update(update); } catch (_) {}
    try { await db.ref('ceoBookings/${widget.bookingId}').update(update); } catch (_) {}
    try { await db.ref('ceoNotifications/${widget.bookingId}').update({'bookingId': widget.bookingId, 'status': update['status'], 'message': 'Booking ${widget.bookingId} -> ${update['status']}', 'seen': false, 'updatedAt': update['updatedAt']}); } catch (_) {}
    if (_nurseId.isNotEmpty) {
      try { await db.ref('bookingsByNurse/$_nurseId/${widget.bookingId}').update(update); } catch (_) {}
      try { await db.ref('nurseBookings/$_nurseId/${widget.bookingId}').update(update); } catch (_) {}
    }
    try { await FirebaseFirestore.instance.collection('bookings').doc(widget.bookingId).set(update, SetOptions(merge: true)); } catch (_) {}
    if (_nurseId.isNotEmpty) {
      try { await FirebaseFirestore.instance.collection('bookingsByNurse').doc(_nurseId).collection('bookings').doc(widget.bookingId).set(update, SetOptions(merge: true)); } catch (_) {}
      try { await FirebaseFirestore.instance.collection('job_offers').doc(_nurseId).collection('offers').doc(widget.bookingId).set(update, SetOptions(merge: true)); } catch (_) {}
    }
    if (mounted) setState(() => _merged.addAll(update));
  }

  Future<void> _updateStatus(String status) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final Map<String, dynamic> update = {'status': status};
    if (status == 'accepted') update['acceptedAt'] = now;
    if (status == 'on_the_way') update['onTheWayAt'] = now;
    if (status == 'arrived') update['arrivedAt'] = now;
    if (status == 'work_started') update['workStartedAt'] = now;
    if (status == 'work_done') update['workDoneAt'] = now;
    if (status == 'client_confirmed') update['clientConfirmedAt'] = now;
    await _writeEverywhere(update);
  }

  Future<void> _confirmCash() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _writeEverywhere({
      'cashConfirmedAt': now,
      'status': 'cash_confirmed',
      'paymentStatus': 'paid_cash',
    });
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cash confirmed')),
      );
    }
  }

  // ---------- BUILD ----------
  @override
  Widget build(BuildContext context) {
    // ALWAYS PAINT - nothing here ever returns an empty Scaffold. This fixes the blank grey screen.
    if (b == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Booking Progress')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          Text('Booking ID passed in: "${widget.bookingId}"', style: const TextStyle(fontWeight: FontWeight.bold)),
          if (widget.bookingId.isEmpty) const Text('WARNING: Booking ID is EMPTY - the screen that opened this did not pass an ID. Open it from CEO Notifications by tapping a booking.', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          ElevatedButton(onPressed: _listenAll, child: const Text('Reload / Scan again')),
          const SizedBox(height: 8),
          Text('Diag: $_diag'),
          const SizedBox(height: 12),
          const Text('Tap a booking below to open its progress:', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          if (_allBookings.isEmpty) const Text('No bookings found at ceoBookings / bookings yet. Create a booking first, then open it from CEO Notifications.'),
          ..._allBookings.map((m) => Card(child: ListTile(title: Text((m['nurseName'] ?? 'Nurse').toString()), subtitle: Text('ID: ${m['bookingId']} - Status: ${m['status'] ?? ''}'), onTap: () => Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => CEOBookingProgressScreen(bookingId: (m['bookingId'] ?? m['_key']).toString())))))),
        ]),
      );
    }

    final rawStatus = (b!['status'] ?? '').toString();
    final status = _norm(rawStatus);
    final nurseName = (b!['nurseName'] ?? b!['nurse_name'] ?? 'Nurse').toString();
    final service = (b!['service'] ?? b!['serviceType'] ?? '').toString();
    final amount = _money(b!['amount'] ?? b!['price'] ?? b!['total']);
    final rank = _rank(status);
    // A stage is done if its rank <= current rank OR its timestamp exists
    // OR the booking has rating / cash flags. This is what makes balls
    // mark themselves automatically from client + nurse updates.
    bool done(String norm) => _rank(norm) <= rank || _timeFor(norm) > 0;
    final hasPending = true;
    final hasAccepted = done('accepted');
    final hasOnWay = done('on_the_way');
    final hasArrived = done('arrived');
    final hasWorkStarted = done('work_started');
    final hasWorkDone = done('work_done');
    final hasClientConfirmed = done('client_confirmed');
    final hasCashConfirmed = done('cash_confirmed') || _num(b!['cash80ConfirmedAt']) > 0;
    final hasRated = (b!['rated'] == true || b!['rating'] != null || _num(b!['ratedAt']) > 0) && hasCashConfirmed;

    final isCurrentPending = status == 'pending';
    final isCurrentAccepted = status == 'accepted';
    final isCurrentOnWay = status == 'on_the_way';
    final isCurrentArrived = status == 'arrived';
    final isCurrentWorkStarted = status == 'work_started';
    final isCurrentWorkDone = status == 'work_done';

    return Scaffold(
      appBar: AppBar(title: const Text('Booking Progress')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Booking ID: ${widget.bookingId}  |  Live: ${_liveSource.isEmpty ? _diag : _liveSource}'),
            TextButton(onPressed: _listenAll, child: const Text('Reload')),
            // Header Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(service, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    Text('Nurse: $nurseName'),
                    Text('Amount: $amount', style: const TextStyle(fontWeight: FontWeight.bold)),
                    Text('Status: $status'),
                    Text('Live from: ${_liveSource.isEmpty ? 'waiting...' : _liveSource}', style: const TextStyle(color: Colors.green, fontSize: 12, fontWeight: FontWeight.bold)),
                    if ((b!['proximityMessage'] ?? '').toString().isNotEmpty) Text('${b!['proximityMessage']}', style: const TextStyle(color: Colors.blue, fontSize: 12)),
                    if ((b!['arrivedBy'] ?? '') == 'system_auto') const Text('Arrived automatically - nurse reached home', style: TextStyle(color: Colors.green, fontSize: 12)),
                    Text('Booking ID: ${widget.bookingId}'),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text('Progress Timeline', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),

            // ===== TIMELINE =====
            _row('Pending', 'Booking created', _num(b!['createdAt']), hasPending, isCurrentPending),
            _row('Accepted', 'Nurse accepted job', _timeFor('accepted'), hasAccepted, isCurrentAccepted),
            _row('On The Way', 'Nurse is on the way', _timeFor('on_the_way'), hasOnWay, isCurrentOnWay),
            _row('Arrived', 'Nurse arrived', _timeFor('arrived'), hasArrived, isCurrentArrived),
            _row('Work Started', 'Work started', _timeFor('work_started'), hasWorkStarted, isCurrentWorkStarted),
            _row('Work Done', 'Work completed', _timeFor('work_done'), hasWorkDone, isCurrentWorkDone),
            _row('Client Confirmed', 'Client confirmed work', _timeFor('client_confirmed'), hasClientConfirmed, status == 'client_confirmed'),
            _row('Cash + Rating', 'Cash confirmed + client rated', _timeFor('cash_confirmed'), hasCashConfirmed, status == 'cash_confirmed'),
            _row('Rated', 'Client rated nurse', _num(b!['ratedAt']), hasRated, hasRated),

            const SizedBox(height: 20),

            // ===== ACTION BUTTONS =====
            if (status == 'pending' || status == '')
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => _updateStatus('accepted'),
                  child: const Text('Accept Job'),
                ),
              ),
            if (status == 'accepted')
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => _updateStatus('on_the_way'),
                  child: const Text('On The Way'),
                ),
              ),
            if (status == 'on_the_way')
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => _updateStatus('arrived'),
                  child: const Text('Mark Arrived'),
                ),
              ),
            if (status == 'arrived')
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => _updateStatus('work_started'),
                  child: const Text('Start Work'),
                ),
              ),
            if (status == 'work_started')
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => _updateStatus('work_done'),
                  child: const Text('Mark Work Done'),
                ),
              ),
            if (status == 'work_done')
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => _updateStatus('client_confirmed'),
                  child: const Text('Client Confirmed'),
                ),
              ),
            if (status == 'client_confirmed')
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _confirmCash,
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
                  child: const Text('Confirm Cash Received', style: TextStyle(color: Colors.white)),
                ),
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  // FIXED: num instead of int - so _num(double) works
  Widget _row(String title, String sub, num ms, bool done, bool current) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            done ? Icons.check_circle : Icons.radio_button_unchecked,
            color: done ? Colors.green : (current ? Colors.orange : Colors.grey),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontWeight: current ? FontWeight.bold : FontWeight.normal,
                    color: current ? Colors.orange : null,
                  ),
                ),
                Text(sub, style: const TextStyle(color: Colors.grey, fontSize: 13)),
                if (ms > 0) Text(_date(ms.toInt()), style: const TextStyle(fontSize: 12, color: Colors.grey)),
                if (current) const Text('Current step', style: TextStyle(color: Colors.orange, fontSize: 12, fontWeight: FontWeight.bold)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
