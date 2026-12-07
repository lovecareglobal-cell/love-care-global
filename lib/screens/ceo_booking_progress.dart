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
  Map<String, dynamic>? b;
  StreamSubscription<DatabaseEvent>? _sub;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  void _listen() {
    _sub = FirebaseDatabase.instance.ref('bookings/${widget.bookingId}').onValue.listen((e) {
      final v = e.snapshot.value;
      if (v is Map) {
        setState(() {
          b = Map<String, dynamic>.from(v.map((k, val) => MapEntry(k.toString(), val)));
          _loading = false;
        });
      } else {
        setState(() => _loading = false);
      }
    }, onError: (_) {
      setState(() => _loading = false);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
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

  Future<void> _updateStatus(String status) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final Map<String, dynamic> update = {'status': status};

    if (status == 'accepted') update['acceptedAt'] = now;
    if (status == 'on_the_way') update['onTheWayAt'] = now;
    if (status == 'arrived') update['arrivedAt'] = now;
    if (status == 'work_started') update['workStartedAt'] = now;
    if (status == 'work_done') update['workDoneAt'] = now;
    if (status == 'client_confirmed') update['clientConfirmedAt'] = now;

    await FirebaseDatabase.instance.ref('bookings/${widget.bookingId}').update(update);

    // Also update Firestore if exists
    try {
      await FirebaseFirestore.instance.collection('bookings').doc(widget.bookingId).update(update);
    } catch (_) {}
  }

  Future<void> _confirmCash() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await FirebaseDatabase.instance.ref('bookings/${widget.bookingId}').update({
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
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (b == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Booking Progress')),
        body: const Center(child: Text('Booking not found')),
      );
    }

    final status = (b!['status'] ?? '').toString();
    final nurseName = (b!['nurseName'] ?? b!['nurse_name'] ?? 'Nurse').toString();
    final service = (b!['service'] ?? b!['serviceType'] ?? '').toString();
    final amount = _money(b!['amount'] ?? b!['price'] ?? b!['total']);

    // Timeline states
    final hasPending = true;
    final hasAccepted = _num(b!['acceptedAt']) > 0 || ['accepted', 'on_the_way', 'arrived', 'work_started', 'work_done', 'client_confirmed', 'cash_confirmed'].contains(status);
    final hasOnWay = _num(b!['onTheWayAt']) > 0 || ['on_the_way', 'arrived', 'work_started', 'work_done', 'client_confirmed', 'cash_confirmed'].contains(status);
    final hasArrived = _num(b!['arrivedAt']) > 0 || ['arrived', 'work_started', 'work_done', 'client_confirmed', 'cash_confirmed'].contains(status);
    final hasWorkStarted = _num(b!['workStartedAt']) > 0 || ['work_started', 'work_done', 'client_confirmed', 'cash_confirmed'].contains(status);
    final hasWorkDone = _num(b!['workDoneAt']) > 0 || ['work_done', 'client_confirmed', 'cash_confirmed'].contains(status);
    final hasClientConfirmed = _num(b!['clientConfirmedAt']) > 0 || ['client_confirmed', 'cash_confirmed'].contains(status);
    final hasCashConfirmed = _num(b!['cashConfirmedAt']) > 0 || status == 'cash_confirmed';

    final isCurrentPending = status == 'pending' || status == '';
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
            _row('Accepted', 'Nurse accepted job', _num(b!['acceptedAt']), hasAccepted, isCurrentAccepted),
            _row('On The Way', 'Nurse is on the way', _num(b!['onTheWayAt']), hasOnWay, isCurrentOnWay),
            _row('Arrived', 'Nurse arrived', _num(b!['arrivedAt']), hasArrived, isCurrentArrived),
            _row('Work Started', 'Work started', _num(b!['workStartedAt']), hasWorkStarted, isCurrentWorkStarted),
            _row('Work Done', 'Work completed', _num(b!['workDoneAt']), hasWorkDone, isCurrentWorkDone),
            _row('Client Confirmed', 'Client confirmed work', _num(b!['clientConfirmedAt']), hasClientConfirmed, false),
            _row('Cash Confirmed', 'Cash payment confirmed', _num(b!['cashConfirmedAt']), hasCashConfirmed, false),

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
