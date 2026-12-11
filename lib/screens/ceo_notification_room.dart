import 'dart:async';
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// CEO Notifications — restructured, lively, NO withdrawal.
/// Timeline: Registration -> Approval -> Booking -> Payment -> Journey ->
/// Work -> Cash -> Rating -> Completed / History.
/// LIVE: listeners on ceoNotifications + every source-of-truth node, so a
/// new registration, a new booking, an accept, on-the-way, arrived, work done,
/// cash, rating or complaint appears here without Refresh.
/// Withdrawal is fully removed: no filter, no listener, no badge, old
/// withdrawal rows in ceoNotifications are hidden, never written again.
class CEONotificationRoomScreen extends StatefulWidget {
  const CEONotificationRoomScreen({super.key});
  @override
  State<CEONotificationRoomScreen> createState() => _CEONotificationRoomScreenState();
}

class _CEONotificationRoomScreenState extends State<CEONotificationRoomScreen> {
  List<Map> all = [];
  String currentFilter = 'all';
  String search = '';
  final _searchCtrl = TextEditingController();
  final AudioPlayer _player = AudioPlayer();
  List<String> myPhones = [], myEmails = [], myUids = [];
  final List<StreamSubscription<DatabaseEvent>> _subs = [];
  final Set<String> _written = {};
  final Map<String, String> _photoById = {};
  final Map<String, String> _photoByName = {};
  bool _readyToRing = false;

  static const _pink = Color(0xFFC2185B);
  static const _bg = Color(0xFF0E0A1C);
  static const _card = Color(0xFF1A1633);

  @override
  void initState() {
    super.initState();
    _loadCeoNotifications();
    _listenPeoplePhotos();
    _listenRegistrations();
    _listenBookings();
    _listenPayments();
    _listenRatings();
    _listenComplaintsIncidents();
    _listenMessages();
    _listenPenalties();
    _listenOnline();
    _getIds().then((_) => _startReceiverSound());
    Future.delayed(const Duration(seconds: 3), () { if (mounted) _readyToRing = true; });
  }

  @override
  void dispose() {
    for (final s in _subs) { s.cancel(); }
    _searchCtrl.dispose();
    _player.dispose();
    super.dispose();
  }

  // ---------- HELPERS ----------
  void _toast(String m) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m))); }

  int _asMillis(dynamic v) {
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v) ?? DateTime.tryParse(v)?.millisecondsSinceEpoch ?? 0;
    return 0;
  }

  num _toNum(dynamic v, [num f = 0]) {
    if (v is num) return v;
    if (v is String) return num.tryParse(v) ?? f;
    return f;
  }

  String _photoOf(Map v) {
    for (final k in ['photo', 'photoUrl', 'photoURL', 'image', 'imageUrl', 'profilePhoto', 'profileImage', 'profilePic', 'avatar', 'avatarUrl', 'nursePhoto', 'clientPhoto', 'picture', 'userPhoto']) {
      final s = (v[k] ?? '').toString().trim();
      if (s.isNotEmpty && s != 'null' && s.startsWith('http')) return s;
    }
    return '';
  }

  String _photoFor(Map e) {
    for (final k in ['personPhoto', 'photo', 'nursePhoto', 'clientPhoto']) {
      final s = (e[k] ?? '').toString().trim();
      if (s.isNotEmpty && s.startsWith('http')) return s;
    }
    for (final k in ['personId', 'nurseId', 'clientId', 'bookingId']) {
      final id = (e[k] ?? '').toString();
      if (id.isNotEmpty && (_photoById[id] ?? '').isNotEmpty) return _photoById[id]!;
    }
    final name = (e['personName'] ?? e['nurseName'] ?? e['clientName'] ?? '').toString().toLowerCase().trim();
    if (name.isNotEmpty && (_photoByName[name] ?? '').isNotEmpty) return _photoByName[name]!;
    return '';
  }

  Widget _avatar(Map e, double radius) {
    final photo = _photoFor(e);
    final name = (e['personName'] ?? e['nurseName'] ?? e['clientName'] ?? e['title'] ?? '?').toString();
    final initial = name.isNotEmpty ? name.trim()[0].toUpperCase() : '?';
    if (photo.isEmpty) return CircleAvatar(radius: radius, backgroundColor: _pink, child: Text(initial, style: TextStyle(fontSize: radius * 0.8, fontWeight: FontWeight.bold, color: Colors.white)));
    return CircleAvatar(radius: radius, backgroundColor: _pink, backgroundImage: NetworkImage(photo), onBackgroundImageError: (_, __) {});
  }

  bool _isWithdrawal(Map e) {
    final t = '${e['type']} ${e['title']} ${e['stage']}'.toLowerCase();
    return t.contains('withdraw');
  }

  String _stageOf(Map e) {
    final s = (e['stage'] ?? e['type'] ?? '').toString().toLowerCase();
    if (s.contains('regist') || s.contains('approv')) return 'registration';
    if (s.contains('payment') || s.contains('pay')) return 'payment';
    if (s.contains('journey') || s.contains('on_the_way') || s.contains('arrived') || s.contains('onway')) return 'journey';
    if (s.contains('complet') || s.contains('history') || s.contains('cash') || s.contains('work_done')) return 'completed';
    if (s.contains('rating') || s.contains('rated')) return 'rating';
    if (s.contains('complaint')) return 'complaint';
    if (s.contains('incident')) return 'incident';
    if (s.contains('message') || s.contains('chat')) return 'message';
    if (s.contains('penalt')) return 'penalty';
    if (s.contains('booking')) return 'booking';
    return 'booking';
  }

  String _stageLabel(String stage) {
    switch (stage) {
      case 'registration': return 'REGISTRATION';
      case 'payment': return 'PAYMENT';
      case 'journey': return 'JOURNEY';
      case 'completed': return 'COMPLETED';
      case 'rating': return 'RATING';
      case 'complaint': return 'COMPLAINT';
      case 'incident': return 'INCIDENT';
      case 'message': return 'MESSAGE';
      case 'penalty': return 'PENALTY';
      default: return 'BOOKING';
    }
  }

  Color _stageColor(String stage) {
    switch (stage) {
      case 'registration': return Colors.blue;
      case 'payment': return Colors.green;
      case 'journey': return Colors.amber;
      case 'completed': return Colors.teal;
      case 'rating': return Colors.purple;
      case 'complaint': return Colors.red;
      case 'incident': return Colors.deepOrange;
      case 'message': return Colors.cyan;
      case 'penalty': return Colors.redAccent;
      default: return _pink;
    }
  }

  String _timeAgo(int ms) {
    if (ms <= 0) return '';
    final diff = DateTime.now().millisecondsSinceEpoch - ms;
    if (diff < 60000) return 'Just now';
    if (diff < 3600000) return '${diff ~/ 60000}m ago';
    if (diff < 86400000) return '${diff ~/ 3600000}h ago';
    if (diff < 7 * 86400000) return '${diff ~/ 86400000}d ago';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  String _dateLabel(int ms) {
    if (ms <= 0) return 'Earlier';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    if (day == today) return 'Today';
    if (day == today.subtract(const Duration(days: 1))) return 'Yesterday';
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  void _sortAll() { all.sort((a, b) => _asMillis(b['createdAt']).compareTo(_asMillis(a['createdAt']))); }

  void _addActivity(String key, Map<String, dynamic> entry) {
    if (_isWithdrawal(entry)) return;
    final idx = all.indexWhere((n) => n['id'] == key);
    if (idx == -1) {
      all.add({...entry, 'id': key});
    } else {
      final oldRead = all[idx]['read'];
      all[idx] = {...all[idx], ...entry, 'id': key};
      if (oldRead == true) all[idx]['read'] = true;
    }
  }

  void _safeSetState() { if (mounted) setState(() {}); }

  Future<void> _writeOnce(String key, Map<String, dynamic> entry) async {
    if (_isWithdrawal(entry)) return;
    if (_written.contains(key)) return;
    _written.add(key);
    try {
      final ref = FirebaseDatabase.instance.ref('ceoNotifications/$key');
      final snap = await ref.get();
      if (snap.exists) return;
      await ref.set({...entry, 'id': key, 'read': false});
    } catch (_) {}
  }

  Future<void> _getIds() async {
    final prefs = await SharedPreferences.getInstance();
    myPhones = []; myEmails = []; myUids = [];
    for (final k in prefs.getKeys()) {
      final v = prefs.getString(k) ?? '';
      final kl = k.toLowerCase();
      if (kl.contains('phone')) { final p = v.replaceAll(RegExp(r'[^0-9]'), ''); final p9 = p.length >= 9 ? p.substring(p.length - 9) : p; if (p9.isNotEmpty) myPhones.add(p9); }
      if (kl.contains('email')) myEmails.add(v.toLowerCase().trim());
      if (kl.contains('uid') || k == 'id') myUids.add(v);
    }
  }

  bool _isMyBooking(Map b) {
    final bPhones = [(b['clientPhone'] ?? ''), (b['phone'] ?? ''), (b['nursePhone'] ?? '')].map((e) => e.toString().replaceAll(RegExp(r'[^0-9]'), '')).map((p) => p.length >= 9 ? p.substring(p.length - 9) : p).toList();
    final bEmails = [(b['clientEmail'] ?? ''), (b['email'] ?? ''), (b['nurseEmail'] ?? '')].map((e) => e.toString().toLowerCase().trim()).toList();
    final bUids = [b['clientUid'], b['clientId'], b['uid'], b['nurseId'], b['nurseUid']].map((e) => e?.toString() ?? '').toList();
    return myPhones.any((p) => bPhones.contains(p)) || myEmails.any((e) => bEmails.contains(e)) || myUids.any((u) => bUids.contains(u));
  }

  // ---------- LIVE SOURCES ----------
  void _listen(String path, void Function(DatabaseEvent e) onData) {
    try {
      _subs.add(FirebaseDatabase.instance.ref(path).onValue.listen(onData, onError: (_) {}));
    } catch (_) {}
  }

  void _loadCeoNotifications() {
    for (final path in ['ceoNotifications', 'ceoNotificationRoom']) {
      _listen(path, (e) {
        if (!e.snapshot.exists) return;
        final raw = e.snapshot.value;
        if (raw is Map) {
          raw.forEach((k, v) {
            if (v is! Map) return;
            final val = Map<String, dynamic>.from(v);
            if (_isWithdrawal(val)) return;
            _addActivity(k.toString(), {...val, 'source': path});
          });
        } else if (raw is List) {
          for (var i = 0; i < raw.length; i++) {
            final v = raw[i];
            if (v is! Map) continue;
            final val = Map<String, dynamic>.from(v);
            if (_isWithdrawal(val)) continue;
            _addActivity((val['id'] ?? i).toString(), {...val, 'source': path});
          }
        }
        _sortAll();
        _safeSetState();
      });
    }
  }

  void _listenPeoplePhotos() {
    for (final path in ['clients', 'clientUsers', 'allowedClients', 'allowedClientsByUid', 'nurses', 'nurseUsers', 'allowedNurses', 'allowedNursesByUid', 'pending_nurses']) {
      _listen(path, (e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        (e.snapshot.value as Map).forEach((k, v) {
          if (v is! Map) return;
          final photo = _photoOf(Map<String, dynamic>.from(v));
          if (photo.isEmpty) return;
          _photoById[k.toString()] = photo;
          final name = ((v['fullName'] ?? v['name'] ?? v['displayName'] ?? '')).toString().toLowerCase().trim();
          if (name.isNotEmpty) _photoByName[name] = photo;
        });
        _safeSetState();
      });
    }
  }

  void _listenRegistrations() {
    final paths = {
      'pending_nurses': 'New Nurse Registration — Waiting Approval',
      'nurses': 'Nurse Registered',
      'nurseUsers': 'Nurse Registered',
      'allowedNurses': 'Nurse Approved',
      'allowedNursesByUid': 'Nurse Approved',
      'clients': 'Client Registered',
      'clientUsers': 'Client Registered',
      'allowedClients': 'Client Approved',
      'allowedClientsByUid': 'Client Approved',
    };
    paths.forEach((path, label) {
      _listen(path, (e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        (e.snapshot.value as Map).forEach((k, v) {
          if (v is! Map) return;
          final p = Map<String, dynamic>.from(v);
          final name = (p['fullName'] ?? p['name'] ?? p['displayName'] ?? p['clientName'] ?? p['nurseName'] ?? 'Unknown').toString();
          String title = label;
          final approval = (p['approvalStatus'] ?? p['status'] ?? '').toString().toLowerCase();
          if (approval == 'approved') title = 'Registration Approved';
          if (approval == 'rejected') title = 'Registration Rejected';
          if (approval == 'pending') title = 'Registration — Waiting Approval';
          final isNurse = path.toLowerCase().contains('nurse');
          final key = 'reg_${path}_$k';
          final entry = <String, dynamic>{
            'type': 'registration', 'stage': 'registration', 'title': title,
            'message': '$name — $title. Phone: ${p['phone'] ?? p['phoneNumber'] ?? ''} ${p['email'] ?? ''}'.trim(),
            'createdAt': _asMillis(p['createdAt'] ?? p['registeredAt'] ?? p['approvedAt'] ?? p['time']),
            'personName': name, 'personPhoto': _photoOf(p),
            'personId': k.toString(), 'nurseName': isNurse ? name : '', 'clientName': isNurse ? '' : name,
            'phone': (p['phone'] ?? p['phoneNumber'] ?? '').toString(), 'email': (p['email'] ?? '').toString(),
            'read': false, 'source': 'activity',
          };
          _addActivity(key, entry);
          _writeOnce(key, entry);
        });
        _sortAll();
        _safeSetState();
      });
    });
  }

  Map<String, dynamic> _bookingStage(String status, Map b) {
    final s = status.toLowerCase().trim().replaceAll(' ', '_');
    final client = (b['clientName'] ?? b['clientFullName'] ?? 'Client').toString();
    final nurse = (b['nurseName'] ?? '').toString();
    final care = (b['careType'] ?? b['service'] ?? '').toString();
    final who = nurse.isNotEmpty ? '$client booked $nurse' : client;
    switch (s) {
      case 'pending': case 'new': case 'waiting': case 'requested': case 'awaiting_nurse':
        return {'stage': 'booking', 'title': 'New Booking — Pending', 'message': '$who — New booking waiting for nurse. ${care.isNotEmpty ? 'Care: $care.' : ''}'.trim()};
      case 'accepted': case 'confirmed': case 'approved':
        return {'stage': 'booking', 'title': 'Nurse Accepted Booking', 'message': '$nurse accepted booking from $client. ${care.isNotEmpty ? 'Care: $care.' : ''}'.trim()};
      case 'rejected': case 'declined': case 'reject':
        return {'stage': 'booking', 'title': 'Nurse Rejected Booking', 'message': '$nurse rejected booking from $client.'.trim()};
      case 'cancelled': case 'canceled': case 'cancel':
        return {'stage': 'completed', 'title': 'Booking Cancelled', 'message': 'Booking cancelled — $who.'.trim()};
      case 'on_the_way': case 'onway': case 'on-way': case 'journey': case 'journey_started': case 'en_route': case 'heading': case 'on_the_way_to_client':
        return {'stage': 'journey', 'title': 'Nurse On The Way', 'message': '$nurse is on the way to $client.'.trim()};
      case 'arrived': case 'close': case 'nearby': case 'reached': case 'arrived_at_client':
        return {'stage': 'journey', 'title': 'Nurse Arrived', 'message': '$nurse arrived at $client location.'.trim()};
      case 'work_started': case 'workstarted': case 'started': case 'in_progress': case 'work_in_progress':
        return {'stage': 'booking', 'title': 'Work Started — Timer Running', 'message': 'Work started — $who. Timer counting.'.trim()};
      case 'work_done': case 'workdone': case 'timer_complete': case 'timer_completed': case 'timercomplete': case 'done':
        return {'stage': 'completed', 'title': 'Work Done — Timer Complete', 'message': 'Work done — $who. Waiting for final payment.'.trim()};
      case 'cash_received': case 'cash': case 'cashreceived': case 'final_payment': case 'finalpayment': case 'paid': case 'payment_confirmed': case 'fully_paid':
        return {'stage': 'payment', 'title': 'Final Payment — Cash Received', 'message': 'Final payment received — $who.'.trim()};
      case 'rated': case 'rating_done': case 'reviewed':
        return {'stage': 'rating', 'title': 'Client Rated Nurse', 'message': '$client rated $nurse.'.trim()};
      case 'completed': case 'history': case 'archived': case 'finished':
        return {'stage': 'completed', 'title': 'Booking Completed — History', 'message': 'Booking completed — $who. Moved to History.'.trim()};
      case 'extended': case 'extension': case 'extend':
        return {'stage': 'booking', 'title': 'Booking Extended — New Period', 'message': '$client extended booking with $nurse — new period, new booking.'.trim()};
      case 'payment_20': case 'deposit': case 'partial': case 'twenty_percent':
        return {'stage': 'payment', 'title': '20% Payment Received', 'message': '20% payment received — $who.'.trim()};
      default:
        return {'stage': 'booking', 'title': 'Booking: $status', 'message': '$who — Booking $status. ${care.isNotEmpty ? 'Care: $care.' : ''}'.trim()};
    }
  }

  void _handleBooking(String bookingId, Map b) {
    final status = (b['status'] ?? b['bookingStatus'] ?? 'pending').toString();
    final info = _bookingStage(status, b);
    final key = 'booking_${bookingId}_${status.toLowerCase().replaceAll(' ', '_')}';
    final entry = <String, dynamic>{
      'type': 'booking', 'stage': info['stage'], 'title': info['title'], 'message': info['message'],
      'createdAt': _asMillis(b['updatedAt'] ?? b['createdAt'] ?? b['time'] ?? b['timestamp']),
      'bookingId': bookingId.toString(),
      'clientName': (b['clientName'] ?? b['clientFullName'] ?? '').toString(),
      'nurseName': (b['nurseName'] ?? '').toString(),
      'personName': (b['clientName'] ?? b['nurseName'] ?? 'Client').toString(),
      'personPhoto': _photoOf(b),
      'nursePhoto': (b['nursePhoto'] ?? b['nurseImage'] ?? '').toString(),
      'clientPhoto': (b['clientPhoto'] ?? b['clientImage'] ?? '').toString(),
      'clientId': (b['clientId'] ?? b['clientUid'] ?? '').toString(),
      'nurseId': (b['nurseId'] ?? b['nurseUid'] ?? '').toString(),
      'personId': (b['clientId'] ?? b['nurseId'] ?? '').toString(),
      'amount': b['payNow'] ?? b['amount'] ?? b['total'] ?? b['careCost'] ?? b['finalAmount'],
      'status': status, 'read': false, 'source': 'activity',
    };
    _addActivity(key, entry);
    _writeOnce(key, entry);
  }

  void _listenBookings() {
    for (final path in ['bookings', 'ceoBookings', 'job_offers', 'jobOffers']) {
      _listen(path, (e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        (e.snapshot.value as Map).forEach((k, v) {
          if (v is! Map) return;
          final m = Map<String, dynamic>.from(v);
          if (m.containsKey('status') || m.containsKey('clientName') || m.containsKey('nurseName') || m.containsKey('clientId')) {
            _handleBooking(k.toString(), m);
          } else {
            m.forEach((k2, v2) { if (v2 is Map) _handleBooking(k2.toString(), Map<String, dynamic>.from(v2)); });
          }
        });
        _sortAll();
        _safeSetState();
      });
    }
    for (final path in ['bookingsByNurse', 'bookingsByClient']) {
      _listen(path, (e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        (e.snapshot.value as Map).forEach((_, v) {
          if (v is! Map) return;
          (Map<String, dynamic>.from(v)).forEach((k2, v2) {
            if (v2 is! Map) return;
            _handleBooking(k2.toString(), Map<String, dynamic>.from(v2));
          });
        });
        _sortAll();
        _safeSetState();
      });
    }
  }

  void _listenPayments() {
    for (final path in ['payments', 'transactions', 'paystackPayments']) {
      _listen(path, (e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        (e.snapshot.value as Map).forEach((k, v) {
          if (v is! Map) return;
          final p = Map<String, dynamic>.from(v);
          final key = 'payment_$k';
          final entry = <String, dynamic>{
            'type': 'payment', 'stage': 'payment', 'title': 'Payment: ${p['status'] ?? 'paid'}',
            'message': '${p['clientName'] ?? p['name'] ?? 'Client'} — Payment ${p['status'] ?? ''}. Booking: ${p['bookingId'] ?? ''}.',
            'createdAt': _asMillis(p['createdAt'] ?? p['time']),
            'bookingId': (p['bookingId'] ?? '').toString(), 'amount': p['amount'],
            'personName': (p['clientName'] ?? p['name'] ?? 'Client').toString(), 'read': false, 'source': 'activity',
          };
          _addActivity(key, entry);
          _writeOnce(key, entry);
        });
        _sortAll();
        _safeSetState();
      });
    }
  }

  void _listenRatings() {
    for (final path in ['nurseRatings', 'ratings', 'clientRatings', 'nurseReviews']) {
      _listen(path, (e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        (e.snapshot.value as Map).forEach((nurseId, perNurse) {
          if (perNurse is! Map) return;
          // Two shapes: ratings/{nurseId}/{bookingId} OR ratings/{bookingId} flat.
          if (perNurse.containsKey('rating') || perNurse.containsKey('stars')) {
            final r = Map<String, dynamic>.from(perNurse);
            final key = 'rating_${nurseId}_flat';
            final entry = <String, dynamic>{'type': 'rating', 'stage': 'rating', 'title': 'Rating: ${r['rating'] ?? r['stars'] ?? ''} / 5', 'message': '${r['clientName'] ?? 'Client'} rated ${r['nurseName'] ?? ''} — ${r['rating'] ?? ''}/5. ${r['comment'] ?? r['review'] ?? ''}'.trim(), 'createdAt': _asMillis(r['createdAt'] ?? r['time']), 'bookingId': (r['bookingId'] ?? '').toString(), 'nurseName': (r['nurseName'] ?? '').toString(), 'personName': (r['clientName'] ?? 'Client').toString(), 'read': false, 'source': 'activity'};
            _addActivity(key, entry);
            _writeOnce(key, entry);
            return;
          }
          perNurse.forEach((bookingId, v) {
            if (v is! Map) return;
            final r = Map<String, dynamic>.from(v);
            final key = 'rating_${nurseId}_$bookingId';
            final entry = <String, dynamic>{'type': 'rating', 'stage': 'rating', 'title': 'Rating: ${r['rating'] ?? r['stars'] ?? ''} / 5', 'message': '${r['clientName'] ?? 'Client'} rated ${r['nurseName'] ?? ''} — ${r['rating'] ?? ''}/5. ${r['comment'] ?? r['review'] ?? ''}'.trim(), 'createdAt': _asMillis(r['createdAt'] ?? r['time']), 'bookingId': bookingId.toString(), 'nurseName': (r['nurseName'] ?? '').toString(), 'personName': (r['clientName'] ?? 'Client').toString(), 'read': false, 'source': 'activity'};
            _addActivity(key, entry);
            _writeOnce(key, entry);
          });
        });
        _sortAll();
        _safeSetState();
      });
    }
  }

  void _listenComplaintsIncidents() {
    for (final path in ['complaints', 'clientComplaints', 'nurseComplaints']) {
      _listen(path, (e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        (e.snapshot.value as Map).forEach((k, v) {
          if (v is! Map) return;
          final c = Map<String, dynamic>.from(v);
          final key = 'complaint_$k';
          final entry = <String, dynamic>{'type': 'complaint', 'stage': 'complaint', 'title': 'Complaint: ${c['subject'] ?? c['type'] ?? ''}'.trim(), 'message': (c['message'] ?? c['details'] ?? 'A complaint was submitted.').toString(), 'createdAt': _asMillis(c['createdAt'] ?? c['time']), 'bookingId': (c['bookingId'] ?? '').toString(), 'personName': (c['clientName'] ?? c['nurseName'] ?? c['name'] ?? 'User').toString(), 'read': false, 'source': 'activity'};
          _addActivity(key, entry);
          _writeOnce(key, entry);
        });
        _sortAll();
        _safeSetState();
      });
    }
    for (final path in ['incidents', 'incidentReports', 'ceoIncidents']) {
      _listen(path, (e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        (e.snapshot.value as Map).forEach((k, v) {
          if (v is! Map) return;
          final c = Map<String, dynamic>.from(v);
          final key = 'incident_$k';
          final entry = <String, dynamic>{'type': 'incident', 'stage': 'incident', 'title': 'Incident: ${c['title'] ?? c['type'] ?? ''}'.trim(), 'message': (c['description'] ?? c['message'] ?? c['details'] ?? 'An incident was recorded.').toString(), 'createdAt': _asMillis(c['createdAt'] ?? c['time']), 'bookingId': (c['bookingId'] ?? '').toString(), 'personName': (c['reportedByName'] ?? c['clientName'] ?? c['nurseName'] ?? 'User').toString(), 'read': false, 'source': 'activity'};
          _addActivity(key, entry);
          _writeOnce(key, entry);
        });
        _sortAll();
        _safeSetState();
      });
    }
  }

  void _listenMessages() {
    for (final path in ['chats', 'messages', 'groupChat', 'group_chat', 'conversations', 'chatMessages']) {
      _listen(path, (e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        void handleMsg(String key, Map m) {
          final entry = <String, dynamic>{'type': 'message', 'stage': 'message', 'title': 'Message: ${m['senderName'] ?? m['sender'] ?? 'User'}', 'message': (m['text'] ?? m['message'] ?? m['content'] ?? 'Sent a message').toString(), 'createdAt': _asMillis(m['createdAt'] ?? m['timestamp'] ?? m['time']), 'bookingId': (m['bookingId'] ?? '').toString(), 'nurseName': (m['nurseName'] ?? m['senderName'] ?? '').toString(), 'personName': (m['senderName'] ?? m['sender'] ?? 'User').toString(), 'read': false, 'source': 'activity'};
          _addActivity(key, entry);
          _writeOnce(key, entry);
        }
        (e.snapshot.value as Map).forEach((k1, v1) {
          if (v1 is Map && (v1['text'] != null || v1['message'] != null)) {
            handleMsg('msg_${path}_$k1', Map<String, dynamic>.from(v1));
          } else if (v1 is Map) {
            v1.forEach((k2, v2) { if (v2 is Map) handleMsg('msg_${path}_${k1}_$k2', Map<String, dynamic>.from(v2)); });
          }
        });
        _sortAll();
        _safeSetState();
      });
    }
  }

  void _listenPenalties() {
    for (final path in ['ceoPenalties', 'allPenalties']) {
      _listen(path, (e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        (e.snapshot.value as Map).forEach((k, v) {
          if (v is! Map) return;
          final p = Map<String, dynamic>.from(v);
          final key = 'penalty_$k';
          final entry = <String, dynamic>{'type': 'penalty', 'stage': 'penalty', 'title': 'Penalty: ${p['action'] ?? ''}', 'message': '${p['personName'] ?? ''} — ${p['action'] ?? ''}. Reason: ${p['reason'] ?? ''}', 'createdAt': _asMillis(p['createdAt'] ?? p['time']), 'bookingId': (p['bookingId'] ?? '').toString(), 'personName': (p['personName'] ?? '').toString(), 'personPhoto': (p['personPhoto'] ?? '').toString(), 'read': false, 'source': 'activity'};
          _addActivity(key, entry);
          _writeOnce(key, entry);
        });
        _sortAll();
        _safeSetState();
      });
    }
  }

  void _listenOnline() {
    _listen('onlineNurses', (e) {
      if (!e.snapshot.exists || e.snapshot.value is! Map) return;
      (e.snapshot.value as Map).forEach((k, v) {
        if (v is! Map) return;
        final n = Map<String, dynamic>.from(v);
        final name = (n['nurseName'] ?? n['name'] ?? 'Nurse').toString();
        final key = 'online_${k}_online';
        final entry = <String, dynamic>{'type': 'booking', 'stage': 'booking', 'title': 'Nurse Online', 'message': '$name is online and visible to clients.', 'createdAt': _asMillis(n['updatedAt'] ?? n['createdAt'] ?? n['time']), 'personName': name, 'personPhoto': _photoOf(n), 'nurseName': name, 'personId': k.toString(), 'read': false, 'source': 'activity'};
        _addActivity(key, entry);
      });
      _sortAll();
      _safeSetState();
    });
    _listen('nursePresence', (e) {
      if (!e.snapshot.exists || e.snapshot.value is! Map) return;
      (e.snapshot.value as Map).forEach((k, v) {
        if (v is! Map) return;
        final n = Map<String, dynamic>.from(v);
        final status = (n['status'] ?? (n['isOnline'] == true ? 'online' : 'offline')).toString().toLowerCase();
        if (status != 'online' && status != 'offline') return;
        final name = (n['nurseName'] ?? n['name'] ?? 'Nurse').toString();
        final key = 'presence_${k}_$status';
        final entry = <String, dynamic>{'type': 'booking', 'stage': 'booking', 'title': status == 'online' ? 'Nurse Online' : 'Nurse Offline', 'message': '$name went $status.', 'createdAt': _asMillis(n['updatedAt'] ?? n['createdAt'] ?? n['time']), 'personName': name, 'nurseName': name, 'personId': k.toString(), 'read': false, 'source': 'activity'};
        _addActivity(key, entry);
      });
      _sortAll();
      _safeSetState();
    });
  }

  // ---------- SOUND — receiver only ----------
  void _startReceiverSound() {
    try { _subs.add(FirebaseDatabase.instance.ref('bookings').onChildChanged.listen((e) { if (!e.snapshot.exists) return; final v = Map<String, dynamic>.from(e.snapshot.value as Map); if (_isMyBooking(v)) return; _playCustomSound(); })); } catch (_) {}
    try { _subs.add(FirebaseDatabase.instance.ref('bookings').onChildAdded.listen((e) { if (!e.snapshot.exists) return; final v = Map<String, dynamic>.from(e.snapshot.value as Map); final tt = _asMillis(v['time'] ?? v['createdAt'] ?? 0); if (tt > 0 && DateTime.now().millisecondsSinceEpoch - tt > 120000) return; if (_isMyBooking(v)) return; _playCustomSound(); })); } catch (_) {}
  }

  Future<void> _playCustomSound() async {
    if (!_readyToRing) return;
    final prefs = await SharedPreferences.getInstance();
    final custom = prefs.getString('lcg_custom_song');
    if (custom != null && custom.isNotEmpty) { try { await _player.play(UrlSource(custom)); return; } catch (_) {} }
    try { await _player.play(AssetSource('sounds/${prefs.getString('lcg_sound_choice') ?? 'bell'}.mp3')); } catch (_) {}
  }

  // ---------- ACTIONS ----------
  Future<void> _markRead(Map n) async {
    final id = n['id'];
    try {
      await FirebaseDatabase.instance.ref('ceoNotifications/$id').update({'read': true}).catchError((_) {});
      await FirebaseDatabase.instance.ref('ceoNotificationRoom/$id').update({'read': true}).catchError((_) {});
      setState(() => n['read'] = true);
      _toast('Marked read');
    } catch (e) { _toast(e.toString()); }
  }

  Future<void> _markAllRead() async {
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Mark all as read?'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Mark All'))]));
    if (confirm != true) return;
    try {
      for (final n in all) {
        if (n['read'] != true) {
          await FirebaseDatabase.instance.ref('ceoNotifications/${n['id']}').update({'read': true}).catchError((_) {});
          await FirebaseDatabase.instance.ref('ceoNotificationRoom/${n['id']}').update({'read': true}).catchError((_) {});
          n['read'] = true;
        }
      }
      setState(() {});
      _toast('All marked read');
    } catch (e) { _toast(e.toString()); }
  }

  Future<void> _deleteOne(Map n) async {
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Delete this notification?'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete'))]));
    if (confirm != true) return;
    try {
      await FirebaseDatabase.instance.ref('ceoNotifications/${n['id']}').remove().catchError((_) {});
      await FirebaseDatabase.instance.ref('ceoNotificationRoom/${n['id']}').remove().catchError((_) {});
      setState(() => all.removeWhere((x) => x['id'] == n['id']));
      _toast('Deleted');
    } catch (e) { _toast(e.toString()); }
  }

  Future<void> _deleteAll() async {
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: Text('Delete ALL ${all.length} notifications?'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete All'))]));
    if (confirm != true) return;
    final ctrl = TextEditingController();
    final c = await showDialog<String>(context: context, builder: (_) => AlertDialog(title: const Text('Type DELETE to confirm:'), content: TextField(controller: ctrl), actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')), ElevatedButton(onPressed: () => Navigator.pop(context, ctrl.text), child: const Text('Confirm'))]));
    if (c != 'DELETE') return;
    try {
      await FirebaseDatabase.instance.ref('ceoNotifications').remove();
      await FirebaseDatabase.instance.ref('ceoNotificationRoom').remove();
      setState(() => all = []);
      _toast('All deleted');
    } catch (e) { _toast(e.toString()); }
  }

  void _showDetail(Map n) {
    final stage = _stageOf(n);
    final ms = _asMillis(n['createdAt']);
    showDialog(context: context, builder: (_) => AlertDialog(
      title: Row(children: [_avatar(n, 20), const SizedBox(width: 8), Expanded(child: Text(n['title'] ?? 'Notification', style: const TextStyle(fontSize: 14)))]),
      content: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Chip(label: Text(_stageLabel(stage), style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white)), backgroundColor: _stageColor(stage), padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
        const SizedBox(height: 8),
        Text(n['message'] ?? '', style: const TextStyle(fontSize: 13)),
        const SizedBox(height: 10),
        if ((n['personName'] ?? '').toString().isNotEmpty) Text('Person: ${n['personName']}', style: const TextStyle(fontSize: 12, color: Colors.white70)),
        if ((n['bookingId'] ?? '').toString().isNotEmpty) Text('Booking ID: ${n['bookingId']}', style: const TextStyle(fontSize: 12, color: Colors.white70)),
        if (n['amount'] != null) Text('Amount: GHS ${n['amount']}', style: const TextStyle(fontSize: 12, color: Colors.white70)),
        if (ms > 0) Text('Time: ${DateTime.fromMillisecondsSinceEpoch(ms)}', style: const TextStyle(fontSize: 12, color: Colors.white70)),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')), if (n['read'] != true) ElevatedButton(onPressed: () { Navigator.pop(context); _markRead(n); }, child: const Text('Mark Read'))],
    ));
  }

  // ---------- FILTERED + GROUPED ----------
  List<Map> get filtered {
    var list = List<Map>.from(all);
    if (currentFilter != 'all') {
      list = list.where((n) {
        final stage = _stageOf(n);
        if (currentFilter == 'completed') return stage == 'completed' || stage == 'rating' || (n['title'] ?? '').toString().contains('Cash') || (n['title'] ?? '').toString().contains('Work Done');
        return stage == currentFilter;
      }).toList();
    }
    if (search.isNotEmpty) {
      final s = search.toLowerCase();
      list = list.where((n) => '${n['title']} ${n['message']} ${n['personName']} ${n['nurseName']} ${n['clientName']} ${n['bookingId']} ${n['phone']}'.toLowerCase().contains(s)).toList();
    }
    return list;
  }

  Map<String, List<Map>> get grouped {
    final map = <String, List<Map>>{};
    for (final n in filtered) {
      final label = _dateLabel(_asMillis(n['createdAt']));
      map.putIfAbsent(label, () => []).add(n);
    }
    // Keep Today first, then Yesterday, then date order (list already sorted desc).
    final ordered = <String, List<Map>>{};
    for (final k in ['Today', 'Yesterday']) { if (map.containsKey(k)) ordered[k] = map[k]!; }
    for (final k in map.keys) { if (!ordered.containsKey(k)) ordered[k] = map[k]!; }
    return ordered;
  }

  Widget _stat(String label, String value, String filterValue) {
    final sel = currentFilter == filterValue;
    return GestureDetector(
      onTap: () => setState(() => currentFilter = sel && filterValue != 'all' ? 'all' : filterValue),
      child: Container(width: 132, padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: sel ? _pink.withOpacity(0.25) : _card, borderRadius: BorderRadius.circular(14), border: Border.all(color: sel ? _pink : Colors.transparent)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(label, style: const TextStyle(color: Colors.white60, fontSize: 11)), const SizedBox(height: 2), Text(value, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 20))])),
    );
  }

  Widget _filterChip(String label, String value) {
    final sel = currentFilter == value;
    return GestureDetector(
      onTap: () => setState(() => currentFilter = value),
      child: Container(margin: const EdgeInsets.only(right: 8), padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), decoration: BoxDecoration(color: sel ? _pink : Colors.transparent, borderRadius: BorderRadius.circular(20), border: Border.all(color: Colors.white54)), child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
    );
  }

  Widget _notifCard(Map n) {
    final isUnread = n['read'] != true;
    final stage = _stageOf(n);
    final ms = _asMillis(n['createdAt']);
    final bookingId = (n['bookingId'] ?? '').toString();
    final person = (n['personName'] ?? n['nurseName'] ?? n['clientName'] ?? '').toString();
    return InkWell(
      onTap: () => _showDetail(n),
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: _card, borderRadius: BorderRadius.circular(16), border: Border(left: BorderSide(color: isUnread ? const Color(0xFFFACC15) : Colors.transparent, width: 4))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _avatar(n, 24),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3), decoration: BoxDecoration(color: _stageColor(stage).withOpacity(0.2), borderRadius: BorderRadius.circular(999)), child: Text(_stageLabel(stage), style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: _stageColor(stage)))),
              const SizedBox(width: 6),
              if (isUnread) Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2), decoration: BoxDecoration(color: const Color(0xFFFACC15), borderRadius: BorderRadius.circular(999)), child: const Text('NEW', style: TextStyle(fontSize: 8, fontWeight: FontWeight.bold, color: Colors.black))),
              const Spacer(),
              Text(_timeAgo(ms), style: const TextStyle(fontSize: 10, color: Colors.white60)),
            ]),
            const SizedBox(height: 5),
            Text(n['title'] ?? 'Notification', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            const SizedBox(height: 3),
            Text(n['message'] ?? '', style: const TextStyle(fontSize: 12, color: Colors.white70)),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 4, children: [
              if (person.isNotEmpty) Chip(label: Text(person, style: const TextStyle(fontSize: 10)), backgroundColor: Colors.white10, padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
              if (bookingId.isNotEmpty) Chip(label: Text('ID: ${bookingId.length > 12 ? bookingId.substring(bookingId.length - 8) : bookingId}', style: const TextStyle(fontSize: 10)), backgroundColor: Colors.white10, padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
              if (n['amount'] != null) Chip(label: Text('GHS ${n['amount']}', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold)), backgroundColor: Colors.green.withOpacity(0.2), padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              if (isUnread) OutlinedButton(onPressed: () => _markRead(n), child: const Text('Read', style: TextStyle(fontSize: 11))),
              if (isUnread) const SizedBox(width: 6),
              OutlinedButton(onPressed: () => _showDetail(n), child: const Text('Details', style: TextStyle(fontSize: 11))),
              const SizedBox(width: 6),
              OutlinedButton(onPressed: () => _deleteOne(n), child: const Text('Delete', style: TextStyle(fontSize: 11, color: Colors.red))),
            ]),
          ])),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = filtered;
    final unread = all.where((n) => n['read'] != true).length;
    final todayCount = all.where((n) => _dateLabel(_asMillis(n['createdAt'])) == 'Today').length;
    final regCount = all.where((n) => _stageOf(n) == 'registration').length;
    final bookCount = all.where((n) => ['booking', 'payment', 'journey'].contains(_stageOf(n))).length;
    final doneCount = all.where((n) => _stageOf(n) == 'completed' || _stageOf(n) == 'rating').length;
    final filters = ['all', 'registration', 'booking', 'payment', 'journey', 'completed', 'rating', 'complaint', 'incident', 'message', 'penalty'];
    final labels = {'all': 'All', 'registration': 'Registration', 'booking': 'Booking', 'payment': 'Payment', 'journey': 'Journey', 'completed': 'Completed', 'rating': 'Rating', 'complaint': 'Complaint', 'incident': 'Incident', 'message': 'Message', 'penalty': 'Penalty'};
    final groups = grouped;
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        title: Row(children: [Container(width: 9, height: 9, decoration: const BoxDecoration(color: Colors.green, shape: BoxShape.circle)), const SizedBox(width: 8), const Text('CEO Notifications', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold))]),
        backgroundColor: _card,
        actions: [
          Center(child: Padding(padding: const EdgeInsets.only(right: 8), child: Chip(label: Text('${list.length} • $unread Unread', style: const TextStyle(fontSize: 11))))),
          IconButton(icon: const Icon(Icons.volume_up), onPressed: () => Navigator.pushNamed(context, '/sound-settings')),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [
              _stat('Total', '${all.length}', 'all'), const SizedBox(width: 8),
              _stat('Unread', '$unread', 'all'), const SizedBox(width: 8),
              _stat('Today', '$todayCount', 'all'), const SizedBox(width: 8),
              _stat('Registration', '$regCount', 'registration'), const SizedBox(width: 8),
              _stat('Booking', '$bookCount', 'booking'), const SizedBox(width: 8),
              _stat('Completed', '$doneCount', 'completed'),
            ])),
            const SizedBox(height: 12),
            TextField(controller: _searchCtrl, decoration: const InputDecoration(hintText: 'Search name / booking ID / message', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8), prefixIcon: Icon(Icons.search)), onChanged: (v) => setState(() => search = v.trim())),
            const SizedBox(height: 10),
            SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: filters.map((f) => _filterChip(labels[f]!, f)).toList())),
            const SizedBox(height: 8),
            Row(children: [
              TextButton(onPressed: _markAllRead, child: const Text('Mark All Read', style: TextStyle(fontSize: 11))),
              TextButton(onPressed: _deleteAll, child: const Text('Delete All', style: TextStyle(fontSize: 11, color: Colors.red))),
              const Spacer(),
              const Text('LIVE', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.green)),
            ]),
            const SizedBox(height: 8),
          ]),
        ),
        Expanded(child: list.isEmpty
          ? const Center(child: Text('No notifications yet\nCEO receives everything from registration to booking end', textAlign: TextAlign.center, style: TextStyle(color: Colors.white60)))
          : ListView.builder(padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), itemCount: groups.length, itemBuilder: (_, gi) {
              final label = groups.keys.elementAt(gi);
              final items = groups[label]!;
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white70))),
                ...items.map(_notifCard).toList(),
              ]);
            }),
        ),
      ]),
    );
  }
}
