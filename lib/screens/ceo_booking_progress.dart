import 'dart:async';
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/services.dart';

class CEOBookingsProgressScreen extends StatefulWidget {
  const CEOBookingsProgressScreen({super.key});
  @override
  State<CEOBookingsProgressScreen> createState() => _CEOBookingsProgressScreenState();
}

// Aliases - so main.dart + old files still work
class CEOBookingsProgressPage extends CEOBookingsProgressScreen {
  const CEOBookingsProgressPage({super.key});
}

class CeoBookingsProgressScreen extends CEOBookingsProgressScreen {
  const CeoBookingsProgressScreen({super.key});
}

class CEOBookingProgressScreen extends CEOBookingsProgressScreen {
  const CEOBookingProgressScreen({super.key});
}

class _CEOBookingsProgressScreenState extends State<CEOBookingsProgressScreen> {
  final DatabaseReference _db = FirebaseDatabase.instance.ref();
  List<Map<String, dynamic>> allBookings = [];
  String currentFilter = 'all';
  bool isLoading = true;

  final List<Map<String, String>> filters = [
    {'key': 'all', 'label': 'All'},
    {'key': 'pending', 'label': 'Pending'},
    {'key': 'accepted', 'label': 'Accepted'},
    {'key': 'on_the_way', 'label': 'On The Way'},
    {'key': 'arrived', 'label': 'Arrived'},
    {'key': 'in_progress', 'label': 'Working - Timer'},
    {'key': 'work_done', 'label': 'Work Done'},
    {'key': 'cash', 'label': 'Cash'},
    {'key': 'cancel_requested', 'label': 'Cancel Requested'},
    {'key': 'cancel_pending_ceo', 'label': 'Wait CEO - Cancel'},
    {'key': 'completed', 'label': 'Completed'},
    {'key': 'client_confirmed', 'label': 'Client Confirmed'},
    {'key': 'rejected', 'label': 'Rejected'},
    {'key': 'cancelled', 'label': 'Cancelled'},
  ];

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  void _loadAll() {
    for (final path in ['bookings', 'ceoBookings', 'allBookings']) {
      _db.child(path).onValue.listen((e) {
        if (e.snapshot.value == null || e.snapshot.value is! Map) return;
        final data = Map<String, dynamic>.from(e.snapshot.value as Map);
        for (final entry in data.entries) {
          if (entry.value is! Map) continue;
          final v = Map<String, dynamic>.from(entry.value as Map);
          final id = entry.key.toString();
          if (id == 'LCG-20251016-ABC123') continue;
          _addOrUpdate({...v, 'id': id, 'bookingId': (v['bookingId'] ?? id).toString()});
        }
        if (mounted) setState(() => isLoading = false);
      });
    }
  }

  void _addOrUpdate(Map<String, dynamic> b) {
    final id = (b['id'] ?? b['bookingId'] ?? '').toString();
    final idx = allBookings.indexWhere((x) => (x['id'] ?? x['bookingId'] ?? '').toString() == id);
    if (idx == -1) {
      allBookings.add(b);
    } else {
      allBookings[idx] = {...allBookings[idx], ...b};
    }
  }

  // SAME canonical statuses as Client + Nurse
  String _statusOf(Map<String, dynamic> b) {
    var s = (b['status'] ?? b['bookingStatus'] ?? '').toString().toLowerCase().trim().replaceAll(' ', '_').replaceAll('-', '_');
    if (['', 'new_booking', 'created', 'awaiting_nurse', 'waiting'].contains(s)) return 'pending';
    if (['nurse_accepted', 'approved', 'confirmed', 'accept'].contains(s)) return 'accepted';
    if (['nurse_on_the_way', 'on_the_way', 'en_route', 'on_way'].contains(s)) return 'on_the_way';
    if (['nurse_arrived', 'reached'].contains(s)) return 'arrived';
    if (['started', 'work_started', 'working', 'in_progress'].contains(s)) return 'in_progress';
    if (['close', 'closing'].contains(s)) return 'close';
    if (['finished', 'work_completed', 'work_done'].contains(s)) return 'work_done_by_nurse';
    if (['client_confirmed_finished'].contains(s)) return 'client_confirmed_finished';
    if (['cash_paid', 'cash_confirmed'].contains(s)) return 'cash_confirmed';
    if (['cash_received_by_nurse'].contains(s)) return 'cash_received_by_nurse';
    if (['complete', 'completed', 'done'].contains(s)) return 'completed';
    if (['nurse_rejected', 'declined', 'rejected_by_nurse'].contains(s)) return 'rejected_by_nurse';
    if (['cancelled_by_client', 'client_cancelled'].contains(s)) return 'cancelled_by_client';
    if (['cancelled', 'canceled'].contains(s)) return 'cancelled';
    if (['cancel_requested_by_client', 'cancel_requested_by_nurse', 'cancel_requested'].contains(s)) return 'cancel_requested';
    if (['cancel_pending_ceo', 'cancel_waiting_ceo'].contains(s)) return 'cancel_pending_ceo';
    if (['refund_requested'].contains(s)) return 'refund_requested';
    if (['refund_approved'].contains(s)) return 'refund_approved';
    if (['refund_paid', 'refunded'].contains(s)) return 'refund_paid';
    return s;
  }

  // TIMER - same as Client + Nurse
  double _num(dynamic x) {
    if (x == null) return 0;
    if (x is num) return x.toDouble();
    return double.tryParse(x.toString()) ?? 0;
  }

  int _days(Map b) {
    final d = _num(b['days'] ?? b['durationDays'] ?? 1);
    return d <= 0 ? 1 : d.toInt();
  }

  int _startAt(Map b) {
    final v = b['startWorkAt'] ?? b['workStartedAt'] ?? 0;
    if (v is int) return v;
    return int.tryParse(v.toString()) ?? 0;
  }

  int _endAt(Map b) {
    final v = b['expectedEndAt'] ?? 0;
    if (v is int && v > 0) return v;
    final s = _startAt(b);
    if (s > 0) return s + (_days(b) * 24 * 60 * 60 * 1000);
    return 0;
  }

  bool _timerStarted(Map b) => _startAt(b) > 0;
  bool _timerDone(Map b) {
    final e = _endAt(b);
    if (e <= 0) return false;
    return DateTime.now().millisecondsSinceEpoch >= e;
  }

  String _remainingText(Map b) {
    final e = _endAt(b);
    if (e <= 0) return '';
    final diff = e - DateTime.now().millisecondsSinceEpoch;
    if (diff <= 0) return 'Time reached';
    final days = diff ~/ (24 * 60 * 60 * 1000);
    final hours = (diff % (24 * 60 * 60 * 1000)) ~/ (60 * 60 * 1000);
    final mins = (diff % (60 * 60 * 1000)) ~/ (60 * 1000);
    if (days > 0) return '$days d $hours h $mins m remaining';
    return '$hours h $mins m remaining';
  }

  List<Map<String, dynamic>> get filtered {
    List<Map<String, dynamic>> list = List.from(allBookings);
    if (currentFilter == 'all') return list;
    if (currentFilter == 'pending') return list.where((b) => _statusOf(b) == 'pending').toList();
    if (currentFilter == 'accepted') return list.where((b) => _statusOf(b) == 'accepted').toList();
    if (currentFilter == 'on_the_way') return list.where((b) => _statusOf(b) == 'on_the_way').toList();
    if (currentFilter == 'arrived') return list.where((b) => _statusOf(b) == 'arrived').toList();
    if (currentFilter == 'in_progress') return list.where((b) => _statusOf(b) == 'in_progress').toList();
    if (currentFilter == 'work_done') return list.where((b) => _statusOf(b) == 'work_done_by_nurse' || _statusOf(b) == 'client_confirmed_finished').toList();
    if (currentFilter == 'cash') return list.where((b) => _statusOf(b) == 'cash_confirmed' || _statusOf(b) == 'cash_received_by_nurse').toList();
    if (currentFilter == 'cancel_requested') return list.where((b) => _statusOf(b) == 'cancel_requested').toList();
    if (currentFilter == 'cancel_pending_ceo') return list.where((b) => _statusOf(b) == 'cancel_pending_ceo').toList();
    if (currentFilter == 'completed') return list.where((b) => _statusOf(b) == 'completed' || _statusOf(b) == 'cash_received_by_nurse').toList();
    if (currentFilter == 'client_confirmed') return list.where((b) => _statusOf(b) == 'client_confirmed_finished').toList();
    if (currentFilter == 'rejected') return list.where((b) => _statusOf(b) == 'rejected_by_nurse').toList();
    if (currentFilter == 'cancelled') return list.where((b) => _statusOf(b) == 'cancelled' || _statusOf(b) == 'cancelled_by_client').toList();
    if (currentFilter == 'close') return list.where((b) => _statusOf(b) == 'close').toList();
    return list;
  }

  String _timeStr(dynamic v) {
    if (v == null) return '-';
    final ms = int.tryParse(v.toString());
    if (ms == null) return v.toString();
    try {
      return DateTime.fromMillisecondsSinceEpoch(ms).toString().split('.').first;
    } catch (_) {
      return v.toString();
    }
  }

  Color _statusColor(String s) {
    if (s == 'pending') return const Color(0xFFF59E0B);
    if (['accepted', 'on_the_way', 'arrived', 'in_progress'].contains(s)) return const Color(0xFF10B981);
    if (s == 'work_done_by_nurse' || s == 'client_confirmed_finished') return const Color(0xFF3B82F6);
    if (s == 'cash_confirmed' || s == 'cash_received_by_nurse' || s == 'completed') return const Color(0xFF10B981);
    if (s == 'cancel_requested' || s == 'cancel_pending_ceo') return const Color(0xFFA855F7);
    if (s.contains('cancelled') || s.contains('rejected')) return const Color(0xFFEF4444);
    return const Color(0xFFF59E0B);
  }

  // UPDATE ALL NODES - same as Client + Nurse, so both sides see CEO decision instantly
  Future<void> _updateAll(Map<String, dynamic> b, Map<String, dynamic> update) async {
    final id = (b['bookingId'] ?? b['id'] ?? '').toString();
    if (id.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    update['lastChangedBy'] = 'ceo';
    update['lastChangedAt'] = now;
    update['updatedAt'] = now;
    for (final path in ['bookings/$id', 'ceoBookings/$id', 'allBookings/$id']) {
      try {
        await _db.child(path).update(update);
      } catch (_) {}
    }
    final nurseId = (b['nurseId'] ?? '').toString();
    if (nurseId.isNotEmpty) {
      for (final path in ['bookingsByNurse/$nurseId/$id', 'nurseBookings/$nurseId/$id']) {
        try {
          await _db.child(path).update(update);
        } catch (_) {}
      }
    }
    final email = (b['clientEmail'] ?? '').toString().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    if (email.isNotEmpty) {
      for (final path in ['bookingsByClient/$email/$id', 'clientBookings/$email/$id']) {
        try {
          await _db.child(path).update(update);
        } catch (_) {}
      }
    }
    final cuid = (b['clientId'] ?? '').toString();
    if (cuid.isNotEmpty) {
      for (final path in ['bookingsByClient/$cuid/$id', 'clientBookings/$cuid/$id']) {
        try {
          await _db.child(path).update(update);
        } catch (_) {}
      }
    }
  }

  Future<void> _setNurseAvailable(String nurseId) async {
    if (nurseId.isEmpty) return;
    try {
      await _db.child('nurses/$nurseId').update({'status': 'available', 'availability': 'available', 'isBusy': false, 'updatedAt': DateTime.now().millisecondsSinceEpoch});
      await _db.child('onlineNurses/$nurseId').update({'status': 'available', 'isBusy': false});
    } catch (_) {}
  }

  // CEO APPROVE CANCEL - 3rd step of 3-way cancel
  Future<void> _approveCancel(Map<String, dynamic> b) async {
    final id = (b['bookingId'] ?? b['id'] ?? '').toString();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF1A1633),
        title: const Text('CEO Approve Cancel?', style: TextStyle(color: Colors.white)),
        content: Text('Approve cancel for $id?\nClient: ${b['clientName'] ?? ''}\nNurse: ${b['nurseName'] ?? ''}\nCEO keeps 20%. Nurse gets cash for days worked. Nurse go Available again.', style: const TextStyle(color: Colors.white70)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Approve Cancel')),
        ],
      ),
    );
    if (ok != true) return;
    await _updateAll(b, {'status': 'cancelled', 'cancelledByCEO': true, 'ceoApprovedCancel': true, 'ceoApprovedAt': DateTime.now().millisecondsSinceEpoch, 'ceoKeepsFee': true});
    await _setNurseAvailable((b['nurseId'] ?? '').toString());
    _toast('Cancel approved - Nurse Available, CEO keeps 20%');
  }

  // CEO REJECT CANCEL - work continue, timer still dey run
  Future<void> _rejectCancel(Map<String, dynamic> b) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF1A1633),
        title: const Text('Reject Cancel?', style: TextStyle(color: Colors.white)),
        content: const Text('Reject cancel? Work go continue, timer still dey run.', style: TextStyle(color: Colors.white70)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Yes, Reject Cancel')),
        ],
      ),
    );
    if (ok != true) return;
    await _updateAll(b, {'status': 'in_progress', 'cancelRequestedBy': '', 'ceoRejectedCancel': true});
    _toast('Cancel rejected - Work continue');
  }

  // CEO FORCE CANCEL - emergency only, bypass 3-way
  Future<void> _forceCancel(Map<String, dynamic> b) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF1A1633),
        title: const Text('FORCE Cancel? (Emergency Only)', style: TextStyle(color: Colors.white)),
        content: const Text('This bypass Client + Nurse agreement. Use only for emergency (nurse sick, fraud, safety).', style: TextStyle(color: Colors.white70)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Force Cancel')),
        ],
      ),
    );
    if (ok != true) return;
    await _updateAll(b, {'status': 'cancelled', 'ceoForceCancelled': true, 'ceoKeepsFee': true});
    await _setNurseAvailable((b['nurseId'] ?? '').toString());
    _toast('Force cancelled by CEO');
  }

  // CEO FORCE FINISH - timer done but nurse no tap Work Done
  Future<void> _forceFinish(Map<String, dynamic> b) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF1A1633),
        title: const Text('Force Finish?', style: TextStyle(color: Colors.white)),
        content: const Text('Mark Work Done even though nurse no tap am? Use when timer don finish and nurse no respond.', style: TextStyle(color: Colors.white70)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.blue), child: const Text('Yes, Force Finish')),
        ],
      ),
    );
    if (ok != true) return;
    await _updateAll(b, {'status': 'work_done_by_nurse', 'ceoForceFinished': true, 'workDoneAt': DateTime.now().millisecondsSinceEpoch});
    _toast('Force finished - Client go confirm now');
  }

  void _viewDetails(Map<String, dynamic> b) {
    final time = _timeStr(b['time'] ?? b['createdAt']);
    final completed = b['clientConfirmedAt'] != null ? _timeStr(b['clientConfirmedAt']) : 'Not yet';
    final s = _statusOf(b);
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF1A1633),
        title: const Text('Booking Details', style: TextStyle(color: Colors.white)),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('ID: ${b['bookingId'] ?? b['id']}', style: const TextStyle(color: Colors.white)),
              Text('Status: $s', style: const TextStyle(color: Colors.white)),
              Text('Nurse: ${b['nurseName'] ?? 'Unknown'}', style: const TextStyle(color: Colors.white)),
              Text('Client: ${b['clientName'] ?? 'Client'}', style: const TextStyle(color: Colors.white)),
              Text('Amount: ${b['currency'] ?? 'GHS'} ${b['amount'] ?? b['total'] ?? 0}', style: const TextStyle(color: Colors.white)),
              Text('Days: ${_days(b)}', style: const TextStyle(color: Colors.white)),
              if (_timerStarted(b)) Text('Timer: ${_remainingText(b)}', style: const TextStyle(color: Colors.white)),
              if (_timerStarted(b)) Text('Start: ${_timeStr(_startAt(b))}', style: const TextStyle(color: Colors.white)),
              if (_timerStarted(b)) Text('Expected End: ${_timeStr(_endAt(b))}', style: const TextStyle(color: Colors.white)),
              Text('Time: $time', style: const TextStyle(color: Colors.white)),
              Text('Completed: $completed', style: const TextStyle(color: Colors.white)),
              if ((b['patientLocation'] ?? '').toString().isNotEmpty) Text('Location: ${b['patientLocation']}', style: const TextStyle(color: Colors.white)),
              if ((b['cancelRequestedBy'] ?? '').toString().isNotEmpty) Text('Cancel Requested By: ${b['cancelRequestedBy']}', style: const TextStyle(color: Colors.white)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
          if (s == 'cancel_pending_ceo' || s == 'cancel_requested') ElevatedButton(onPressed: () { Navigator.pop(context); _approveCancel(b); }, style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Approve Cancel')),
        ],
      ),
    );
  }

  void _trackNurse(Map<String, dynamic> b) {
    final nurseId = (b['nurseId'] ?? '').toString();
    final bookingId = (b['bookingId'] ?? b['id'] ?? '').toString();
    if (nurseId.isEmpty) {
      _toast('No nurse ID for this booking');
      return;
    }
    Navigator.push(context, MaterialPageRoute(builder: (_) => _CeoLiveTrackingScreen(booking: b, nurseId: nurseId, bookingId: bookingId)));
  }

  Future<void> _deleteBooking(Map<String, dynamic> b) async {
    final bookingId = (b['bookingId'] ?? b['id'] ?? '').toString();
    final id = (b['id'] ?? bookingId).toString();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1633),
        title: const Text('Delete booking?', style: TextStyle(color: Colors.white)),
        content: Text('Delete booking $bookingId?\nNurse: ${b['nurseName'] ?? 'Unknown'}\nClient: ${b['clientName'] ?? 'Client'}\nThis removes it from bookings, ceoBookings and allBookings. This cannot be undone.', style: const TextStyle(color: Colors.white70)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white), onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      for (final path in ['bookings', 'ceoBookings', 'allBookings']) {
        await _db.child('$path/$id').remove();
        if (bookingId != id) await _db.child('$path/$bookingId').remove();
      }
      setState(() => allBookings.removeWhere((x) => (x['id'] ?? x['bookingId'] ?? '').toString() == id || (x['bookingId'] ?? x['id'] ?? '').toString() == bookingId));
      _toast('Booking deleted');
    } catch (e) {
      _toast('Delete failed: $e');
    }
  }

  String _csvCell(dynamic v) {
    var t = (v ?? '').toString().replaceAll('"', "'").replaceAll('\n', ' ').replaceAll('\r', ' ');
    return '"$t"';
  }

  void _exportAll() {
    if (allBookings.isEmpty) {
      _toast('No bookings to export');
      return;
    }
    final rows = <List<dynamic>>[
      ['Booking ID', 'Status', 'Nurse', 'Nurse ID', 'Client', 'Client ID', 'Location', 'Amount', 'Currency', 'Days', 'Timer', 'Booked At', 'Completed At'],
    ];
    for (final b in allBookings) {
      rows.add([b['bookingId'] ?? b['id'] ?? '', _statusOf(b), b['nurseName'] ?? '', b['nurseId'] ?? '', b['clientName'] ?? '', b['clientId'] ?? '', b['patientLocation'] ?? '', b['amount'] ?? b['total'] ?? 0, b['currency'] ?? 'GHS', _days(b), _timerStarted(b) ? _remainingText(b) : '-', _timeStr(b['time'] ?? b['createdAt']), _timeStr(b['clientConfirmedAt'] ?? b['completedAt'])]);
    }
    final csv = rows.map((r) => r.map(_csvCell).join(',')).join('\n');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1633),
        title: Text('Export All - ${allBookings.length} bookings', style: const TextStyle(color: Colors.white)),
        content: SizedBox(width: double.maxFinite, child: SingleChildScrollView(child: Text(csv, style: const TextStyle(color: Colors.white70, fontSize: 10)))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          ElevatedButton(onPressed: () { Clipboard.setData(ClipboardData(text: csv)); Navigator.pop(ctx); _toast('CSV copied'); }, child: const Text('Copy CSV')),
        ],
      ),
    );
  }

  Widget _stat(String label, String value, String sub) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: Color(0xFF9A95B8), fontSize: 10)),
          const SizedBox(height: 4),
          Text(value, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
          Text(sub, style: const TextStyle(color: Color(0xFF9A95B8), fontSize: 10)),
        ],
      ),
    );
  }

  Widget _bookingCard(Map<String, dynamic> b) {
    final s = _statusOf(b);
    final timerRunning = _timerStarted(b) && !_timerDone(b);
    final needsCEO = s == 'cancel_pending_ceo' || s == 'cancel_requested';
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: needsCEO ? const Color(0xFF2D1B4E) : const Color(0xFF1A1633), borderRadius: BorderRadius.circular(12), border: Border.all(color: needsCEO ? Colors.purple : Colors.white.withOpacity(0.08))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text('${b['bookingId'] ?? b['id']}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13))),
              Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), decoration: BoxDecoration(color: _statusColor(s), borderRadius: BorderRadius.circular(20)), child: Text(s.toUpperCase(), style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold))),
            ],
          ),
          const SizedBox(height: 6),
          Text('Nurse: ${b['nurseName'] ?? 'Unknown'}  •  Client: ${b['clientName'] ?? 'Client'}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
          Text('Amount: ${b['currency'] ?? 'GHS'} ${b['amount'] ?? b['total'] ?? 0}  •  ${_days(b)} day(s)', style: const TextStyle(color: Colors.white70, fontSize: 12)),
          if (_timerStarted(b))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Container(width: double.infinity, padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: timerRunning ? Colors.orange.withOpacity(0.15) : Colors.green.withOpacity(0.15), borderRadius: BorderRadius.circular(8)), child: Row(children: [Icon(timerRunning ? Icons.timer : Icons.check_circle, size: 14, color: timerRunning ? Colors.orange : Colors.green), const SizedBox(width: 6), Expanded(child: Text(timerRunning ? 'WORKING - ${_remainingText(b)}' : 'TIME REACHED - Work Done can open', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)))])),
            ),
          if (s == 'cancel_requested')
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Cancel requested by ${b['cancelRequestedBy'] ?? ''} - Waiting other side agree, then YOU approve.', style: const TextStyle(color: Colors.purpleAccent, fontSize: 11, fontWeight: FontWeight.bold)),
            ),
          if (s == 'cancel_pending_ceo')
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('BOTH AGREE - YOUR TURN: Approve or Reject Cancel now!', style: TextStyle(color: Colors.purpleAccent, fontSize: 11, fontWeight: FontWeight.bold)),
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              ElevatedButton(onPressed: () => _viewDetails(b), style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFACC15), foregroundColor: Colors.black), child: const Text('Details', style: TextStyle(fontSize: 11))),
              ElevatedButton(onPressed: () => _trackNurse(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.blue), child: const Text('Track', style: TextStyle(fontSize: 11, color: Colors.white))),
              if (needsCEO) ElevatedButton(onPressed: () => _approveCancel(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Approve Cancel', style: TextStyle(fontSize: 11, color: Colors.white))),
              if (needsCEO) ElevatedButton(onPressed: () => _rejectCancel(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Reject Cancel', style: TextStyle(fontSize: 11, color: Colors.white))),
              if (s == 'in_progress' && _timerDone(b)) ElevatedButton(onPressed: () => _forceFinish(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.blue), child: const Text('Force Finish', style: TextStyle(fontSize: 11, color: Colors.white))),
              if (s == 'in_progress' || s == 'accepted' || s == 'on_the_way' || s == 'arrived') ElevatedButton(onPressed: () => _forceCancel(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.red.shade900), child: const Text('Force Cancel (Emergency)', style: TextStyle(fontSize: 11, color: Colors.white))),
              IconButton(onPressed: () => _deleteBooking(b), icon: const Icon(Icons.delete, color: Colors.red, size: 18)),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = filtered;
    final activeNurseIds = <String>{};
    for (final b in allBookings) {
      final s = _statusOf(b);
      if (['accepted', 'on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) {
        final nid = (b['nurseId'] ?? '').toString();
        if (nid.isNotEmpty) activeNurseIds.add(nid);
      }
    }
    final cancelWaiting = allBookings.where((b) => _statusOf(b) == 'cancel_pending_ceo').length;
    return Scaffold(
      backgroundColor: const Color(0xFF0C0A1E),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0C0A1E),
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('CEO Bookings Progress - All Live Bookings', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
            Text('Real-time: Pending, Accepted, On the way, Timer, Cancel, Completed', style: TextStyle(fontSize: 10, color: Color(0xFF9A95B8))),
          ],
        ),
        leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context)),
        actions: [
          TextButton.icon(onPressed: _exportAll, icon: const Icon(Icons.download, size: 16, color: Colors.white), label: const Text('Export All', style: TextStyle(color: Colors.white, fontSize: 11))),
          Chip(label: Text('${allBookings.length} Total', style: const TextStyle(fontSize: 11)), backgroundColor: Colors.white.withOpacity(0.06)),
          TextButton(onPressed: () => Navigator.pushNamed(context, '/ceo-dashboard'), child: const Text('CEO Dashboard', style: TextStyle(color: Colors.white, fontSize: 11))),
          IconButton(icon: const Icon(Icons.refresh), onPressed: () => setState(() => isLoading = true)),
        ],
      ),
      body: Column(
        children: [
          if (cancelWaiting > 0)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.all(12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.purple.shade900, borderRadius: BorderRadius.circular(12)),
              child: Text('⚠️ $cancelWaiting cancel(s) waiting YOUR approve - Tap filter "Wait CEO - Cancel"', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
            ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                _stat('Total', '${allBookings.length}', 'All bookings'),
                _stat('Active Nurses', '${activeNurseIds.length}', 'Working now'),
                _stat('Cancel Wait', '$cancelWaiting', 'Need CEO'),
              ],
            ),
          ),
          Container(
            height: 56,
            color: const Color(0xFF1A1633).withOpacity(0.5),
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              itemCount: filters.length,
              itemBuilder: (_, i) {
                final f = filters[i];
                final sel = currentFilter == f['key'];
                final count = f['key'] == 'all' ? allBookings.length : allBookings.where((b) => _statusOf(b) == f['key'] || (f['key'] == 'cancel_requested' && _statusOf(b) == 'cancel_requested')).length;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text('${f['label']} ($count)', style: TextStyle(color: sel ? Colors.black : Colors.white, fontSize: 11)),
                    selected: sel,
                    selectedColor: const Color(0xFFFACC15),
                    backgroundColor: Colors.white.withOpacity(0.08),
                    onSelected: (_) => setState(() => currentFilter = f['key']!),
                  ),
                );
              },
            ),
          ),
          Expanded(
            child: isLoading && allBookings.isEmpty
                ? const Center(child: CircularProgressIndicator(color: Colors.white))
                : list.isEmpty
                    ? const Center(child: Text('No bookings for this filter', style: TextStyle(color: Colors.white70)))
                    : ListView.builder(itemCount: list.length, itemBuilder: (_, i) => _bookingCard(list[i])),
          ),
        ],
      ),
    );
  }
}

// CEO LIVE TRACKING - same as before
class _CeoLiveTrackingScreen extends StatefulWidget {
  final Map<String, dynamic> booking;
  final String nurseId;
  final String bookingId;
  const _CeoLiveTrackingScreen({required this.booking, required this.nurseId, required this.bookingId});
  @override
  State<_CeoLiveTrackingScreen> createState() => _CeoLiveTrackingScreenState();
}

class _CeoLiveTrackingScreenState extends State<_CeoLiveTrackingScreen> {
  final _db = FirebaseDatabase.instance.ref();
  double? _lat, _lng, _clientLat, _clientLng;
  String _lastUpdate = 'Waiting for nurse location...';
  String _status = '';
  final List<StreamSubscription<DatabaseEvent>> _subs = [];

  double? _asDouble(dynamic v) => v == null ? null : double.tryParse('$v');

  @override
  void initState() {
    super.initState();
    _status = (widget.booking['status'] ?? '').toString();
    _clientLat = _asDouble(widget.booking['clientLat'] ?? widget.booking['clientLatitude'] ?? widget.booking['latitude']);
    _clientLng = _asDouble(widget.booking['clientLng'] ?? widget.booking['clientLongitude'] ?? widget.booking['longitude']);
    for (final path in ['nurseLocations/${widget.nurseId}', 'nurse_locations/${widget.nurseId}', 'liveTracking/${widget.nurseId}', 'tracking/${widget.nurseId}', 'nurses/${widget.nurseId}/location', 'nurses/${widget.nurseId}/currentLocation', 'nurseTracking/${widget.nurseId}']) {
      _subs.add(_db.child(path).onValue.listen((e) {
        if (e.snapshot.value is! Map) return;
        final m = Map<String, dynamic>.from(e.snapshot.value as Map);
        final lat = _asDouble(m['lat'] ?? m['latitude']);
        final lng = _asDouble(m['lng'] ?? m['lon'] ?? m['longitude']);
        if (lat == null || lng == null) return;
        if (!mounted) return;
        setState(() {
          _lat = lat;
          _lng = lng;
          final t = m['updatedAt'] ?? m['timestamp'] ?? m['time'];
          _lastUpdate = t != null ? DateTime.fromMillisecondsSinceEpoch(int.tryParse('$t') ?? DateTime.now().millisecondsSinceEpoch).toString() : 'Just now';
        });
      }));
    }
    for (final path in ['bookings/${widget.bookingId}', 'ceoBookings/${widget.bookingId}']) {
      _subs.add(_db.child(path).onValue.listen((e) {
        if (e.snapshot.value is! Map || !mounted) return;
        final m = Map<String, dynamic>.from(e.snapshot.value as Map);
        if ((m['status'] ?? '').toString().isNotEmpty) setState(() => _status = m['status'].toString());
      }));
    }
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.booking;
    final hasLoc = _lat != null && _lng != null;
    return Scaffold(
      backgroundColor: const Color(0xFF0C0A1E),
      appBar: AppBar(backgroundColor: const Color(0xFF0C0A1E), title: Text('Track Nurse - ${b['nurseName'] ?? 'Nurse'}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)), leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context))),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Booking: ${widget.bookingId}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            Text('Nurse: ${b['nurseName'] ?? 'Unknown'}  •  Client: ${b['clientName'] ?? 'Client'}', style: const TextStyle(color: Colors.white70)),
            Text('Status: ${_status.isEmpty ? 'Unknown' : _status}', style: const TextStyle(color: Color(0xFFFACC15), fontWeight: FontWeight.bold)),
            Text('Location: ${b['patientLocation'] ?? 'N/A'}', style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 14),
            Container(
              height: 260,
              width: double.infinity,
              decoration: BoxDecoration(color: const Color(0xFF1A1633), borderRadius: BorderRadius.circular(14), border: Border.all(color: Colors.white.withOpacity(0.08))),
              child: hasLoc ? CustomPaint(painter: _TrackPainter(nurseLat: _lat!, nurseLng: _lng!, clientLat: _clientLat, clientLng: _clientLng)) : const Center(child: Text('Waiting for nurse to share live location...', style: TextStyle(color: Color(0xFF9A95B8)), textAlign: TextAlign.center)),
            ),
            const SizedBox(height: 12),
            Text(hasLoc ? 'Nurse live location:\nLat: $_lat\nLng: $_lng' : 'No live location yet.\nNurse app must write lat/lng to nurseLocations/<nurseId> in Firebase.', style: const TextStyle(color: Colors.white, fontSize: 13)),
            const SizedBox(height: 6),
            Text('Last update: $_lastUpdate', style: const TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(height: 12),
            ElevatedButton.icon(onPressed: () => setState(() {}), icon: const Icon(Icons.refresh, size: 16), label: const Text('Refresh'), style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFACC15), foregroundColor: Colors.black)),
          ],
        ),
      ),
    );
  }
}

class _TrackPainter extends CustomPainter {
  final double nurseLat, nurseLng;
  final double? clientLat, clientLng;
  _TrackPainter({required this.nurseLat, required this.nurseLng, this.clientLat, this.clientLng});
  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()..color = Colors.white.withOpacity(0.06)..strokeWidth = 1;
    for (double x = 0; x < size.width; x += 30) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (double y = 0; y < size.height; y += 30) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final lats = [nurseLat, if (clientLat != null) clientLat!];
    final lngs = [nurseLng, if (clientLng != null) clientLng!];
    double minLat = lats.reduce((a, b) => a < b ? a : b), maxLat = lats.reduce((a, b) => a > b ? a : b);
    double minLng = lngs.reduce((a, b) => a < b ? a : b), maxLng = lngs.reduce((a, b) => a > b ? a : b);
    if ((maxLat - minLat).abs() < 0.001) {
      minLat -= 0.005;
      maxLat += 0.005;
    }
    if ((maxLng - minLng).abs() < 0.001) {
      minLng -= 0.005;
      maxLng += 0.005;
    }
    Offset toXY(double la, double ln) {
      final x = (ln - minLng) / (maxLng - minLng) * size.width;
      final y = (1 - (la - minLat) / (maxLat - minLat)) * size.height;
      return Offset(x, y);
    }

    if (clientLat != null && clientLng != null) {
      final c = toXY(clientLat!, clientLng!);
      canvas.drawCircle(c, 8, Paint()..color = Colors.green);
      canvas.drawCircle(c, 14, Paint()..color = Colors.green.withOpacity(0.3));
    }
    final n = toXY(nurseLat, nurseLng);
    canvas.drawCircle(n, 8, Paint()..color = Colors.yellow);
    canvas.drawCircle(n, 14, Paint()..color = Colors.yellow.withOpacity(0.3));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
