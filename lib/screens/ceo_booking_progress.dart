import 'dart:async';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';

/// CEO Booking Progress - FINAL, matches BOTH files 1:1
/// SOURCES (LIVE):
///  A. RTDB bookings/{BK}         <- Nurse _syncCeoCentral: status + nurseName + amount=CASH(40) + clientName + evidence log
///  B. RTDB ceoBookings/{BK}      <- Nurse _syncToCEO + Client _updateAll: status only
///  C. Firestore ceoBookings/{BK} <- Nurse _syncToCEO: status only
///  D. Firestore collectionGroup bookings/offers <- Full booking: totalAmount=50, nurseCash=40, ceoFee=10
/// STATUS: copied 1:1 from _normStatus / _status in both files
/// MONEY: Total from totalAmount/total, Cash from nurseCash/payLater OR bookings.amount (central), CEO = Total - Cash
/// FIX: No FieldPath.documentId() - collectionGroup filtered by doc.id in Dart

typedef CEOBookingProgressScreen = CeoBookingProgressScreen;

class CeoBookingProgressScreen extends StatefulWidget {
  final String? bookingId;
  const CeoBookingProgressScreen({super.key, this.bookingId});
  @override
  State<CeoBookingProgressScreen> createState() => _CeoBookingProgressScreenState();
}

class _CeoBookingProgressScreenState extends State<CeoBookingProgressScreen> {
  final Map<String, Map<String, dynamic>> _merged = {};
  final Map<String, String> _nurseNames = {};
  final Set<String> _resolvingNurse = {};
  final Set<String> _deletedIds = {};
  bool _loading = true;
  String _filter = 'all';
  String _search = '';
  bool _didOpenBookingId = false;

  List<Map<String, dynamic>> get _bookings {
    final list = _merged.values.toList();
    list.sort((a, b) => _time(b).compareTo(_time(a)));
    return list;
  }

  int _time(Map b) => int.tryParse('${b['createdAt'] ?? b['time'] ?? b['updatedAt'] ?? 0}') ?? 0;

  @override
  void initState() {
    super.initState();
    _listenDeletedIds();
    _listenRtdbBookingsCentral();
    _listenRtdbCeo();
    _listenFirestore();
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) { if (mounted) setState(() {}); });
  }

  @override
  void dispose() { _ticker?.cancel(); super.dispose(); }


  String _normId(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    final s = raw.toString().trim();
    if (s.startsWith('BK_')) return s;
    if (s.startsWith('bk')) return 'BK_${s.substring(2)}';
    return s;
  }

  String _displayId(Map b) => _normId((b['bookingId'] ?? b['key'] ?? b['id'] ?? '').toString());
  String _nurseIdOf(Map b) => (b['nurseId'] ?? b['nurseUid'] ?? b['selectedNurseId'] ?? b['assignedNurseId'] ?? b['nurseID'] ?? '').toString();
  String _clientName(Map b) {
    for (final k in ['clientName', 'clientFullName', 'patientName', 'client', 'fullName', 'customerName']) {
      final v = (b[k] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    for (final k in ['clientInfo', 'patient', 'customer']) {
      final m = b[k];
      if (m is Map) {
        for (final kk in ['name', 'fullName', 'displayName']) {
          final v = (m[kk] ?? '').toString().trim();
          if (v.isNotEmpty) return v;
        }
      }
    }
    return '';
  }
  String _nameFromProfile(Map m) {
    final first = (m['firstName'] ?? '').toString().trim();
    final last = (m['lastName'] ?? '').toString().trim();
    if (first.isNotEmpty && last.isNotEmpty) return '$first $last';
    for (final k in ['name', 'fullName', 'displayName', 'nurseName', 'nurseFullName']) {
      final v = (m[k] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    if (first.isNotEmpty) return first;
    if (last.isNotEmpty) return last;
    return '';
  }
  String _nurseName(Map b) {
    // FIX 1: booking nurseName is often '' (book_nurse saved selectedNurseName
    // from nurses.name, which can be empty). Check every key + nested map,
    // then fall back to the resolved name looked up by nurseId.
    for (final k in ['nurseName', 'nurseFullName', 'nurseDisplayName', 'assignedNurseName', 'selectedNurseName', 'nurse']) {
      final v = (b[k] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    for (final k in ['nurseInfo', 'selectedNurse', 'assignedNurse', 'nurseProfile']) {
      final m = b[k];
      if (m is Map) {
        final v = _nameFromProfile(Map<String, dynamic>.from(m));
        if (v.isNotEmpty) return v;
      }
    }
    final nid = _nurseIdOf(b);
    if (nid.isNotEmpty && _nurseNames.containsKey(nid)) return _nurseNames[nid]!;
    return '';
  }
  // Look the nurse up by nurseId in nurses / onlineNurses (RTDB + Firestore).
  // Called from _mergeOne whenever a card has a nurseId but no nurseName.
  Future<void> _resolveNurseName(Map b) async {
    if (_nurseName(b).isNotEmpty) return;
    final nid = _nurseIdOf(b);
    if (nid.isEmpty || _resolvingNurse.contains(nid)) return;
    _resolvingNurse.add(nid);
    String found = '';
    try {
      final snap = await FirebaseDatabase.instance.ref('nurses/$nid').get();
      if (snap.exists && snap.value is Map) found = _nameFromProfile(Map<String, dynamic>.from(snap.value as Map));
    } catch (_) {}
    if (found.isEmpty) {
      try {
        final snap = await FirebaseDatabase.instance.ref('onlineNurses/$nid').get();
        if (snap.exists && snap.value is Map) found = _nameFromProfile(Map<String, dynamic>.from(snap.value as Map));
      } catch (_) {}
    }
    if (found.isEmpty) {
      try {
        final doc = await FirebaseFirestore.instance.collection('nurses').doc(nid).get();
        if (doc.exists && doc.data() != null) found = _nameFromProfile(Map<String, dynamic>.from(doc.data()!));
      } catch (_) {}
    }
    if (found.isEmpty) {
      try {
        final doc = await FirebaseFirestore.instance.collection('users').doc(nid).get();
        if (doc.exists && doc.data() != null) found = _nameFromProfile(Map<String, dynamic>.from(doc.data()!));
      } catch (_) {}
    }
    _resolvingNurse.remove(nid);
    if (found.isEmpty || !mounted) return;
    _nurseNames[nid] = found;
    setState(() {
      for (final e in _merged.values) {
        if (_nurseIdOf(e) == nid && _nurseName(e).isEmpty) e['nurseName'] = found;
      }
      final id = _displayId(b);
      if (id.isNotEmpty && _merged.containsKey(id)) _merged[id]!['nurseName'] = found;
    });
  }
  void _listenDeletedIds() {
    try {
      FirebaseDatabase.instance.ref('deletedBookings').onValue.listen((e) {
        final v = e.snapshot.value;
        if (v is! Map || !mounted) return;
        setState(() {
          for (final k in v.keys) {
            final id = _normId(k.toString());
            _deletedIds.add(id);
            _merged.remove(id);
          }
        });
      });
    } catch (_) {}
    try {
      FirebaseFirestore.instance.collection('deletedBookings').snapshots().listen((snap) {
        if (!mounted) return;
        setState(() {
          for (final d in snap.docs) {
            final id = _normId(d.id);
            _deletedIds.add(id);
            _merged.remove(id);
          }
        });
      }, onError: (_) {});
    } catch (_) {}
  }

  String _status(Map b) {
    var s = (b['status'] ?? 'pending').toString().toLowerCase().trim();
    if (['pending', 'new', 'waiting'].contains(s)) return 'pending';
    if (['accepted', 'accept', 'approved'].contains(s)) return 'accepted';
    if (['on_the_way', 'onway', 'on_way', 'en_route'].contains(s)) return 'on_the_way';
    if (['arrived', 'reach', 'reached'].contains(s)) return 'arrived';
    if (['started', 'work_started', 'working', 'in_progress', 'start_work'].contains(s)) return 'in_progress';
    if (['close', 'closing'].contains(s)) return 'close';
    if (['finished', 'work_completed', 'work_done', 'work_done_by_nurse'].contains(s)) return 'work_done_by_nurse';
    if (['client_confirmed_finished'].contains(s)) return 'client_confirmed_finished';
    if (['cash_paid', 'cash_confirmed'].contains(s)) return 'cash_confirmed';
    if (['cash_received_by_nurse', 'nurse_received_cash'].contains(s)) return 'cash_received_by_nurse';
    if (['complete', 'completed', 'done'].contains(s)) return 'completed';
    if (['nurse_rejected', 'declined', 'rejected_by_nurse'].contains(s)) return 'rejected_by_nurse';
    if (['cancelled_by_client', 'client_cancelled'].contains(s)) return 'cancelled_by_client';
    if (['cancelled', 'canceled'].contains(s)) return 'cancelled';
    if (['cancel_requested_by_client', 'cancel_requested_by_nurse', 'cancel_requested'].contains(s)) return 'cancel_requested';
    if (['cancel_pending_ceo', 'cancel_waiting_ceo'].contains(s)) return 'cancel_pending_ceo';
    if (['refund_requested'].contains(s)) return 'refund_requested';
    if (['refund_approved'].contains(s)) return 'refund_approved';
    if (['refund_paid', 'refunded'].contains(s)) return 'refund_paid';
    if (['closed_no_rebook'].contains(s)) return 'closed_no_rebook';
    return s;
  }

  int _step(Map b) {
    final s = _status(b);
    if (s == 'pending') return 0;
    if (s == 'accepted') return 1;
    if (['on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) return 2;
    if (s == 'work_done_by_nurse') return 3;
    if (s == 'client_confirmed_finished') return 4;
    if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s)) return 5;
    return 0;
  }

  String _label(Map b) {
    final s = _status(b);
    if (s == 'pending') return 'PENDING';
    if (s == 'accepted') return 'ACCEPTED';
    if (['on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) return 'IN PROGRESS';
    if (s == 'work_done_by_nurse') return 'WORK DONE - CONFIRM';
    if (s == 'client_confirmed_finished') return 'YOU CONFIRMED';
    if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s)) return 'COMPLETED';
    if (s == 'rejected_by_nurse') return 'NURSE CANCELLED';
    if (['cancelled_by_client', 'cancelled'].contains(s)) return 'CANCELLED';
    if (s == 'cancel_requested') return 'CANCEL REQUESTED';
    if (s == 'cancel_pending_ceo') return 'WAITING CEO';
    if (s == 'refund_requested') return 'REFUND REQUESTED';
    if (s == 'refund_approved') return 'REFUND APPROVED';
    if (s == 'refund_paid') return 'REFUND PAID';
    return s.toUpperCase();
  }

  double _num(dynamic x) {
    if (x == null) return 0;
    if (x is num) return x.toDouble();
    return double.tryParse(x.toString()) ?? 0;
  }

  double _total(Map b) => _num(b['totalAmount'] ?? b['total'] ?? b['grandTotal']);

  double _nurseCash(Map b) {
    final c = _num(b['nurseCash'] ?? b['nurseCashAmount'] ?? b['payLater']);
    if (c > 0) return c;
    final central = _num(b['_centralCash']);
    if (central > 0) return central;
    if (_total(b) > 0) return _total(b) * 0.8;
    return _num(b['amount']);
  }

  double _ceoFee(Map b) {
    final v = _num(b['ceoFee'] ?? b['amountPaid']);
    if (v > 0) return v;
    if (_total(b) > 0) return _total(b) * 0.20;
    return 0;
  }

  String _money(double v) => 'GHS ${v.toStringAsFixed(2)}';

  String _date(dynamic ms) {
    if (ms == null) return '';
    final n = ms is num ? ms.toInt() : int.tryParse(ms.toString()) ?? 0;
    if (n <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(n);
    return '${d.day}/${d.month}/${d.year} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
  }


  int? _parseMs(dynamic v) {
    if (v == null) return null;
    if (v is num) { final n = v.toInt(); if (n <= 0) return null; return n < 10000000000 ? n * 1000 : n; }
    if (v is Timestamp) return v.millisecondsSinceEpoch;
    final s = v.toString().trim();
    if (s.isEmpty) return null;
    final n = int.tryParse(s);
    if (n != null) return n < 10000000000 ? n * 1000 : n;
    final d = DateTime.tryParse(s);
    if (d != null) return d.millisecondsSinceEpoch;
    return null;
  }
  int? _startMs(Map b) {
    for (final k in ['startAt','startedAt','startTime','workStartAt','acceptedAt','bookingStart','scheduledStart','startDate','date']) { final v = _parseMs(b[k]); if (v != null) return v; }
    return _parseMs(b['createdAt'] ?? b['time']);
  }
  int? _endMs(Map b) {
    for (final k in ['endAt','endedAt','endTime','bookingEnd','scheduledEnd','periodEnd','endDate','expiresAt','expiryAt','terminateAt','terminationAt','finishAt']) { final v = _parseMs(b[k]); if (v != null) return v; }
    final start = _startMs(b);
    if (start == null) return null;
    double hours = 0;
    for (final k in ['durationHours','durationInHours','hours','periodHours','bookingHours']) { final h = _num(b[k]); if (h > 0) { hours = h; break; } }
    if (hours == 0) { final d = _num(b['durationDays'] ?? b['days'] ?? b['periodDays']); if (d > 0) hours = d * 24; }
    if (hours == 0) { final m = _num(b['durationMinutes'] ?? b['minutes']); if (m > 0) hours = m / 60; }
    if (hours == 0) { final raw = (b['duration'] ?? b['period'] ?? '').toString().toLowerCase(); final n = double.tryParse(raw.replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0; if (n > 0) hours = raw.contains('day') ? n * 24 : raw.contains('min') ? n / 60 : n; }
    if (hours <= 0) return null;
    return start + (hours * 3600000).toInt();
  }
  String _dateTimeFull(int ms) { final d = DateTime.fromMillisecondsSinceEpoch(ms); const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec']; var h = d.hour; final ap = h >= 12 ? 'PM' : 'AM'; h = h % 12; if (h == 0) h = 12; return '${d.day} ${months[d.month - 1]} ${d.year}, $h:${d.minute.toString().padLeft(2, '0')} $ap'; }
  String _endsLabel(Map b) { final e = _endMs(b); if (e == null) return 'Ends: Not set'; return 'Ends: ${_dateTimeFull(e)}'; }
  String _remainingLabel(Map b) { final e = _endMs(b); if (e == null) return ''; final diff = e - DateTime.now().millisecondsSinceEpoch; if (diff <= 0) return 'TERMINATED'; final mins = diff ~/ 60000; if (mins < 60) return '$mins min left'; final hrs = mins ~/ 60; if (hrs < 24) return '$hrs h ${mins % 60} min left'; final days = hrs ~/ 24; return '$days d ${hrs % 24} h left'; }
  Timer? _ticker;
  void _mergeOne(String key, Map<String, dynamic> incoming, String source) {
    final id = _normId((incoming['bookingId'] ?? incoming['key'] ?? incoming['id'] ?? key).toString());
    if (id.isEmpty) return;
    // Tombstone: CEO already deleted this booking - never let a stale
    // private mirror (client/nurse app still open) bring it back.
    if (_deletedIds.contains(id)) {
      if (_merged.containsKey(id) && mounted) setState(() => _merged.remove(id));
      return;
    }
    final existing = _merged[id];
    final Map<String, dynamic> norm = Map<String, dynamic>.from(incoming);
    if (source == 'rtdb-central' && norm['amount'] != null) {
      norm['_centralCash'] = norm['amount'];
      norm.remove('amount');
    }
    if (existing == null) {
      final m = Map<String, dynamic>.from(norm);
      m['id'] = id;
      m['bookingId'] = id;
      m['key'] = id;
      m['_sources'] = <String>[source];
      m['_rtdbCentralStatus'] = source == 'rtdb-central' ? incoming['status'] : null;
      m['_rtdbCeoStatus'] = source == 'rtdb-ceo' ? incoming['status'] : null;
      m['_fsCeoStatus'] = source == 'fs-ceo' ? incoming['status'] : null;
      m['_fsFullStatus'] = source.startsWith('fs-full') ? incoming['status'] : null;
      _merged[id] = m;
    } else {
      norm.forEach((k, v) {
        if (v == null) return;
        if (v is String && v.isEmpty) return;
        if (k == 'status') {
          if (_step(<String, dynamic>{...existing, 'status': v}) > _step(existing)) existing['status'] = v;
          return;
        }
        if (existing[k] == null || (existing[k] is String && existing[k].toString().isEmpty) || (_num(existing[k]) == 0 && _num(v) != 0)) {
          existing[k] = v;
        }
      });
      final List<String> srcs = List<String>.from(existing['_sources'] as List? ?? <String>[]);
      if (!srcs.contains(source)) srcs.add(source);
      existing['_sources'] = srcs;
      if (source == 'rtdb-central') existing['_rtdbCentralStatus'] = incoming['status'];
      if (source == 'rtdb-ceo') existing['_rtdbCeoStatus'] = incoming['status'];
      if (source == 'fs-ceo') existing['_fsCeoStatus'] = incoming['status'];
      if (source.startsWith('fs-full')) existing['_fsFullStatus'] = incoming['status'];
      String bestStatus = existing['status']?.toString() ?? 'pending';
      int bestStep = _step({'status': bestStatus});
      for (final k in ['_rtdbCentralStatus', '_rtdbCeoStatus', '_fsCeoStatus', '_fsFullStatus']) {
        final s = existing[k]?.toString();
        if (s != null && _step({'status': s}) > bestStep) {
          bestStep = _step({'status': s});
          bestStatus = s;
        }
      }
      existing['status'] = bestStatus;
      if (incoming['cashConfirmed'] == true) existing['cashConfirmed'] = true;
      if (incoming['rating'] != null) existing['rating'] = incoming['rating'];
      if (incoming['rated'] == true) existing['rated'] = true;
    }
    if (mounted) setState(() => _loading = false);
    _maybeOpenBookingId();
    final merged = _merged[id];
    if (merged != null && _nurseName(merged).isEmpty) _resolveNurseName(merged);
  }

  void _maybeOpenBookingId() {
    if (_didOpenBookingId || widget.bookingId == null || widget.bookingId!.isEmpty) return;
    final want = _normId(widget.bookingId);
    final found = _merged[want];
    if (found != null && mounted) {
      _didOpenBookingId = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.push(context, MaterialPageRoute(builder: (_) => _BookingTraceDetail(booking: Map<String, dynamic>.from(found), displayId: _displayId(found))));
      });
    }
  }

  void _listenRtdbBookingsCentral() {
    FirebaseDatabase.instance.ref('bookings').onValue.listen((e) {
      final v = e.snapshot.value;
      if (v is Map) {
        v.forEach((k, val) {
          if (val is Map) {
            final m = Map<String, dynamic>.from(val);
            m['id'] = k;
            m['bookingId'] = m['bookingId'] ?? k;
            _mergeOne(k.toString(), m, 'rtdb-central');
          }
        });
      }
    });
  }

  void _listenRtdbCeo() {
    FirebaseDatabase.instance.ref('ceoBookings').onValue.listen((e) {
      final v = e.snapshot.value;
      if (v is Map) {
        v.forEach((k, val) {
          if (val is Map) {
            final m = Map<String, dynamic>.from(val);
            m['id'] = k;
            m['bookingId'] = m['bookingId'] ?? k;
            _mergeOne(k.toString(), m, 'rtdb-ceo');
          }
        });
      }
    });
  }

  void _listenFirestore() {
    FirebaseFirestore.instance.collection('ceoBookings').snapshots().listen((snap) {
      for (final doc in snap.docs) {
        final m = Map<String, dynamic>.from(doc.data());
        m['id'] = doc.id;
        m['bookingId'] = m['bookingId'] ?? doc.id;
        m.forEach((k, v) {
          if (v is Timestamp) m[k] = v.millisecondsSinceEpoch;
        });
        _mergeOne(doc.id, m, 'fs-ceo');
      }
    }, onError: (_) {});
    FirebaseFirestore.instance.collectionGroup('bookings').snapshots().listen((snap) {
      for (final doc in snap.docs) {
        final m = Map<String, dynamic>.from(doc.data());
        m['id'] = m['bookingId'] ?? m['key'] ?? doc.id;
        m['bookingId'] = m['bookingId'] ?? doc.id;
        m['key'] = m['key'] ?? doc.id;
        m.forEach((k, v) {
          if (v is Timestamp) m[k] = v.millisecondsSinceEpoch;
        });
        _mergeOne(m['id'].toString(), m, 'fs-full-bookings');
      }
    }, onError: (_) {});
    FirebaseFirestore.instance.collectionGroup('offers').snapshots().listen((snap) {
      for (final doc in snap.docs) {
        final m = Map<String, dynamic>.from(doc.data());
        m['id'] = m['bookingId'] ?? m['key'] ?? doc.id;
        m['bookingId'] = m['bookingId'] ?? doc.id;
        m.forEach((k, v) {
          if (v is Timestamp) m[k] = v.millisecondsSinceEpoch;
        });
        _mergeOne(m['id'].toString(), m, 'fs-full-offers');
      }
    }, onError: (_) {});
  }

  Future<void> _deleteBooking(Map b) async {
    final displayId = _displayId(b);
    final realId = displayId.isEmpty ? (b['id'] ?? '').toString() : displayId;
    if (realId.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('Delete $displayId ?', style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
        content: Text('Delete PERMANENTLY from EVERYWHERE:\n• RTDB bookings + ceoBookings + ceo_central\n• RTDB private: bookingsByNurse + bookingsByClient + nurseBookings + clientBookings\n• Firestore ceoBookings + bookings + ALL private bookings / offers\n• ALL chats / trace / ratings\n\nNo undo. It will NOT come back. Continue?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Yes, Delete All', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
        ],
      ),
    );
    if (confirm != true) return;
    final nurseId = _nurseIdOf(b);
    final clientUid = (b['clientId'] ?? b['clientUid'] ?? b['userId'] ?? '').toString();
    final clientEmail = (b['clientEmail'] ?? b['clientAuthEmail'] ?? '').toString();
    final clientEmailKey = clientEmail.toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    final clientPhone = (b['clientPhone'] ?? b['clientAuthPhone'] ?? b['patientPhone'] ?? '').toString();
    final clientKeys = <String>{clientUid, clientEmail, clientEmailKey, clientPhone}..removeWhere((e) => e.isEmpty);
    final now = DateTime.now().millisecondsSinceEpoch;
    // 1. TOMBSTONE FIRST - so a stale nurse/client app still open cannot
    // re-write the booking back while we are deleting the mirrors.
    _deletedIds.add(realId);
    if (mounted) setState(() => _merged.remove(realId));
    try { await FirebaseDatabase.instance.ref('deletedBookings/$realId').set({'bookingId': realId, 'deletedAt': now, 'deletedBy': 'ceo'}); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('deletedBookings').doc(realId).set({'bookingId': realId, 'deletedAt': now, 'deletedBy': 'ceo'}); } catch (_) {}
    Future<void> rtdbDel(String path) async { try { await FirebaseDatabase.instance.ref(path).remove(); } catch (_) {} }
    Future<void> fsDel(String col, String docId) async { try { await FirebaseFirestore.instance.collection(col).doc(docId).delete(); } catch (_) {} }
    // 2. RTDB central + CEO + chats / trace / ratings
    for (final path in ['bookings/$realId', 'ceoBookings/$realId', 'ceo_central/bookings/$realId', 'ceoNotifications/$realId', 'booking_messages/$realId', 'booking_events/$realId', 'booking_ratings/$realId', 'booking_chats/$realId', 'chats/$realId', 'booking_traces/$realId', 'ceo_evidence/$realId']) {
      await rtdbDel(path);
    }
    // 3. RTDB PRIVATE mirrors - known keys
    if (nurseId.isNotEmpty) {
      for (final parent in ['bookingsByNurse', 'nurseBookings', 'job_offers', 'nurseJobOffers']) {
        await rtdbDel('$parent/$nurseId/$realId');
      }
    }
    for (final ck in clientKeys) {
      for (final parent in ['bookingsByClient', 'clientBookings']) {
        await rtdbDel('$parent/$ck/$realId');
      }
    }
    // 4. RTDB PRIVATE mirrors - SWEEP: catch any key variant we did not know
    // (other email / uid / phone key, nurse changed, etc).
    for (final parent in ['bookingsByNurse', 'nurseBookings', 'bookingsByClient', 'clientBookings', 'job_offers']) {
      try {
        final snap = await FirebaseDatabase.instance.ref(parent).get();
        if (snap.exists && snap.value is Map) {
          final m = Map<String, dynamic>.from(snap.value as Map);
          for (final ownerKey in m.keys) {
            final child = m[ownerKey];
            if (child is Map && child.containsKey(realId)) await rtdbDel('$parent/$ownerKey/$realId');
          }
        }
      } catch (_) {}
    }
    // 5. FIRESTORE central
    await fsDel('ceoBookings', realId);
    await fsDel('bookings', realId);
    await fsDel('ceoNotifications', realId);
    // 6. FIRESTORE PRIVATE mirrors - collectionGroup sweep. This is what
    // brought the card back before: bookingsByClient/.../bookings/{id},
    // bookingsByNurse/.../bookings/{id} and job_offers/.../offers/{id}
    // were never deleted, so the collectionGroup listener re-added them.
    for (final group in ['bookings', 'offers']) {
      try {
        final snap = await FirebaseFirestore.instance.collectionGroup(group).get();
        for (final doc in snap.docs) {
          final d = doc.data();
          final did = (d['bookingId'] ?? d['key'] ?? d['id'] ?? doc.id).toString();
          if (doc.id == realId || _normId(did) == realId) {
            try { await doc.reference.delete(); } catch (_) {}
          }
        }
      } catch (_) {}
    }
    // 7. Firestore ratings for this booking
    for (final col in ['ratings', 'booking_ratings', 'nurseRatings']) {
      try {
        final snap = await FirebaseFirestore.instance.collection(col).where('bookingId', isEqualTo: realId).get();
        for (final doc in snap.docs) { try { await doc.reference.delete(); } catch (_) {} }
      } catch (_) {}
    }
    if (mounted) {
      setState(() => _merged.remove(realId));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$displayId deleted permanently')));
    }
  }

  List<Map<String, dynamic>> get _filtered {
    var list = _bookings;
    if (_filter != 'all') {
      list = list.where((b) {
        final s = _status(b);
        if (_filter == 'pending') return s == 'pending';
        if (_filter == 'accepted') return s == 'accepted';
        if (_filter == 'arrived') return ['on_the_way', 'arrived', 'in_progress', 'close'].contains(s);
        if (_filter == 'work_done') return s == 'work_done_by_nurse';
        if (_filter == 'client_ok') return s == 'client_confirmed_finished';
        if (_filter == 'cash_rated') return ['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s);
        if (_filter == 'disputed') return s.contains('cancel') || s.contains('dispute') || s.contains('refund') || s.contains('rejected');
        return true;
      }).toList();
    }
    if (_search.trim().isNotEmpty) {
      final q = _search.toLowerCase();
      list = list.where((b) => _displayId(b).toLowerCase().contains(q) || _clientName(b).toLowerCase().contains(q) || _nurseName(b).toLowerCase().contains(q)).toList();
    }
    return list;
  }

  Color _statusColor(Map b) {
    final s = _status(b);
    if (s == 'pending') return Colors.orange;
    if (['accepted', 'on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) return Colors.blue;
    if (s == 'work_done_by_nurse') return Colors.blue;
    if (['cash_confirmed', 'completed'].contains(s)) return Colors.green;
    if (['rejected_by_nurse', 'cancelled', 'cancelled_by_client'].contains(s)) return Colors.red;
    if (s == 'cancel_requested' || s == 'cancel_pending_ceo') return Colors.purple;
    if (s.startsWith('refund')) return Colors.purple;
    return Colors.grey;
  }

  Widget _bookingCard(Map b) {
    final step = _step(b);
    final steps = ['Pending', 'Accepted', 'Arrived', 'Work Done', 'Client OK', 'Cash + Rated'];
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Column(
          children: [
            ListTile(
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => _BookingTraceDetail(booking: Map<String, dynamic>.from(b), displayId: _displayId(b)))),
              leading: Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: const Color(0xFF880E4F), borderRadius: BorderRadius.circular(10)), child: const Icon(Icons.receipt_long, color: Colors.white)),
              title: Text(_displayId(b), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: Color(0xFF880E4F))),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 3),
                  Text('Client: ${_clientName(b).isEmpty ? '-' : _clientName(b)}  •  Nurse: ${_nurseName(b).isEmpty ? '-' : _nurseName(b)}'),
                  Text('Total: ${_money(_total(b))}  •  Cash to Nurse: ${_money(_nurseCash(b))}  •  CEO Keeps: ${_money(_ceoFee(b))}'),
                  Text('${_endsLabel(b)}  •  ${_remainingLabel(b)}', style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF880E4F))),
                  Text('Date: ${_date(b['createdAt'])}  •  Sources: ${(b['_sources'] as List? ?? []).join(' + ')}'),
                  Text('Central: ${b['_rtdbCentralStatus'] ?? '-'}  •  CEO RTDB: ${b['_rtdbCeoStatus'] ?? '-'}  •  FS CEO: ${b['_fsCeoStatus'] ?? '-'}  •  FS Full: ${b['_fsFullStatus'] ?? '-'}', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                  const SizedBox(height: 4),
                  Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3), decoration: BoxDecoration(color: _statusColor(b), borderRadius: BorderRadius.circular(8)), child: Text('AUTO: ${_label(b)}', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold))),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      for (int k = 0; k < 6; k++)
                        Expanded(
                          child: Column(
                            children: [
                              Icon(k <= step ? Icons.check_circle : Icons.circle_outlined, color: k <= step ? Colors.green : Colors.grey, size: 20),
                              const SizedBox(height: 2),
                              Text(steps[k], textAlign: TextAlign.center, style: TextStyle(fontSize: 9, color: k <= step ? Colors.green : Colors.grey, fontWeight: k <= step ? FontWeight.bold : FontWeight.normal)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
              ),
              trailing: const Icon(Icons.arrow_forward_ios, size: 16),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => _BookingTraceDetail(booking: Map<String, dynamic>.from(b), displayId: _displayId(b)))), icon: const Icon(Icons.visibility, size: 18, color: Color(0xFF880E4F)), label: const Text('Open Trace', style: TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.bold)), style: OutlinedButton.styleFrom(side: const BorderSide(color: Color(0xFF880E4F)))),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(onPressed: () => _deleteBooking(b), icon: const Icon(Icons.delete_forever, size: 18, color: Colors.white), label: const Text('Delete Booking', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), style: ElevatedButton.styleFrom(backgroundColor: Colors.red)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, title: const Text('CEO - Booking Progress (AUTO)', style: TextStyle(fontWeight: FontWeight.bold))),
      body: Column(
        children: [
          const Padding(padding: EdgeInsets.fromLTRB(12, 12, 12, 4), child: Row(children: [Icon(Icons.circle, color: Colors.green, size: 12), SizedBox(width: 6), Text('LIVE - Central + ceoBookings + Firestore full', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold))])),
          Padding(padding: const EdgeInsets.all(12), child: TextField(onChanged: (v) => setState(() => _search = v), decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search BK_..., client, nurse', border: OutlineInputBorder()))),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                for (final f in ['all', 'pending', 'accepted', 'arrived', 'work_done', 'client_ok', 'cash_rated', 'disputed'])
                  Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(label: Text(f.replaceAll('_', ' ').toUpperCase()), selected: _filter == f, onSelected: (_) => setState(() => _filter = f))),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _filtered.isEmpty
                    ? const Center(child: Text('No bookings found'))
                    : ListView.builder(
                        padding: const EdgeInsets.all(12),
                        itemCount: _filtered.length,
                        itemBuilder: (ctx, i) => _bookingCard(_filtered[i]),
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
  String _lastStatus = '';
  final TextEditingController _msgCtrl = TextEditingController();

  String get _id => (_b['id'] ?? _b['bookingId'] ?? widget.booking['id'] ?? widget.booking['bookingId']).toString();

  final List<Map<String, String>> _steps = [
    {'key': 'pending', 'label': 'Pending'},
    {'key': 'accepted', 'label': 'Accepted'},
    {'key': 'arrived', 'label': 'Arrived'},
    {'key': 'work_done', 'label': 'Work Done'},
    {'key': 'client_ok', 'label': 'Client OK'},
    {'key': 'cash_rated', 'label': 'Cash + Rated'},
  ];

  @override
  void initState() {
    super.initState();
    _b = Map<String, dynamic>.from(widget.booking);
    if (_b['_centralCash'] == null && _b['amount'] != null && _b['totalAmount'] == null && _b['total'] == null) {
      _b['_centralCash'] = _b['amount'];
    }
    _lastStatus = _status(_b);
    _resolveNurseName();
    _listenRtdbCentral();
    _listenRtdbCeo();
    _listenFirestoreCeo();
    _listenFirestoreFull();
    _listenMessages();
    _listenEvents();
    _listenNurseLocation();
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) { if (mounted) setState(() {}); });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _msgCtrl.dispose();
    super.dispose();
  }

  double _numD(dynamic x) { if (x == null) return 0; if (x is num) return x.toDouble(); return double.tryParse(x.toString()) ?? 0; }
  int? _parseMs(dynamic v) {
    if (v == null) return null;
    if (v is num) { final n = v.toInt(); if (n <= 0) return null; return n < 10000000000 ? n * 1000 : n; }
    if (v is Timestamp) return v.millisecondsSinceEpoch;
    final s = v.toString().trim();
    if (s.isEmpty) return null;
    final n = int.tryParse(s);
    if (n != null) return n < 10000000000 ? n * 1000 : n;
    final d = DateTime.tryParse(s);
    if (d != null) return d.millisecondsSinceEpoch;
    return null;
  }
  int? _startMs(Map b) {
    for (final k in ['startAt','startedAt','startTime','workStartAt','acceptedAt','bookingStart','scheduledStart','startDate','date']) { final v = _parseMs(b[k]); if (v != null) return v; }
    return _parseMs(b['createdAt'] ?? b['time']);
  }
  int? _endMs(Map b) {
    for (final k in ['endAt','endedAt','endTime','bookingEnd','scheduledEnd','periodEnd','endDate','expiresAt','expiryAt','terminateAt','terminationAt','finishAt']) { final v = _parseMs(b[k]); if (v != null) return v; }
    final start = _startMs(b);
    if (start == null) return null;
    double hours = 0;
    for (final k in ['durationHours','durationInHours','hours','periodHours','bookingHours']) { final h = _numD(b[k]); if (h > 0) { hours = h; break; } }
    if (hours == 0) { final d = _numD(b['durationDays'] ?? b['days'] ?? b['periodDays']); if (d > 0) hours = d * 24; }
    if (hours == 0) { final m = _numD(b['durationMinutes'] ?? b['minutes']); if (m > 0) hours = m / 60; }
    if (hours == 0) { final raw = (b['duration'] ?? b['period'] ?? '').toString().toLowerCase(); final n = double.tryParse(raw.replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0; if (n > 0) hours = raw.contains('day') ? n * 24 : raw.contains('min') ? n / 60 : n; }
    if (hours <= 0) return null;
    return start + (hours * 3600000).toInt();
  }
  String _dateTimeFull(int ms) { final d = DateTime.fromMillisecondsSinceEpoch(ms); const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec']; var h = d.hour; final ap = h >= 12 ? 'PM' : 'AM'; h = h % 12; if (h == 0) h = 12; return '${d.day} ${months[d.month - 1]} ${d.year}, $h:${d.minute.toString().padLeft(2, '0')} $ap'; }
  String _endsLabel(Map b) { final e = _endMs(b); if (e == null) return 'Ends: Not set'; return 'Ends: ${_dateTimeFull(e)}'; }
  String _remainingLabel(Map b) { final e = _endMs(b); if (e == null) return ''; final diff = e - DateTime.now().millisecondsSinceEpoch; if (diff <= 0) return 'TERMINATED'; final mins = diff ~/ 60000; if (mins < 60) return '$mins min left'; final hrs = mins ~/ 60; if (hrs < 24) return '$hrs h ${mins % 60} min left'; final days = hrs ~/ 24; return '$days d ${hrs % 24} h left'; }
  Timer? _ticker;
  String _status(Map b) {
    var s = (b['status'] ?? 'pending').toString().toLowerCase().trim();
    if (['pending', 'new', 'waiting'].contains(s)) return 'pending';
    if (['accepted', 'accept', 'approved'].contains(s)) return 'accepted';
    if (['on_the_way', 'onway', 'on_way', 'en_route'].contains(s)) return 'on_the_way';
    if (['arrived', 'reach', 'reached'].contains(s)) return 'arrived';
    if (['started', 'work_started', 'working', 'in_progress', 'start_work'].contains(s)) return 'in_progress';
    if (['close', 'closing'].contains(s)) return 'close';
    if (['finished', 'work_completed', 'work_done', 'work_done_by_nurse'].contains(s)) return 'work_done_by_nurse';
    if (['client_confirmed_finished'].contains(s)) return 'client_confirmed_finished';
    if (['cash_paid', 'cash_confirmed'].contains(s)) return 'cash_confirmed';
    if (['cash_received_by_nurse', 'nurse_received_cash'].contains(s)) return 'cash_received_by_nurse';
    if (['complete', 'completed', 'done'].contains(s)) return 'completed';
    if (['cancelled', 'canceled'].contains(s)) return 'cancelled';
    if (['cancel_requested'].contains(s)) return 'cancel_requested';
    if (['cancel_pending_ceo'].contains(s)) return 'cancel_pending_ceo';
    return s;
  }

  int _step(Map b) {
    final s = _status(b);
    if (s == 'pending') return 0;
    if (s == 'accepted') return 1;
    if (['on_the_way', 'arrived', 'in_progress', 'close'].contains(s)) return 2;
    if (s == 'work_done_by_nurse') return 3;
    if (s == 'client_confirmed_finished') return 4;
    if (['cash_confirmed', 'cash_received_by_nurse', 'completed'].contains(s)) return 5;
    return 0;
  }

  double _num(dynamic x) {
    if (x == null) return 0;
    if (x is num) return x.toDouble();
    return double.tryParse(x.toString()) ?? 0;
  }

  double? _numOrNull(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString());
  }

  String _date(dynamic ms) {
    if (ms == null) return '';
    final n = ms is num ? ms.toInt() : int.tryParse(ms.toString()) ?? 0;
    if (n <= 0) return 'Pending';
    final d = DateTime.fromMillisecondsSinceEpoch(n);
    return '${d.day}/${d.month}/${d.year} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
  }

  String _money(double v) => 'GHS ${v.toStringAsFixed(2)}';
  double _total(Map b) => _num(b['totalAmount'] ?? b['total'] ?? b['grandTotal']);

  double _nurseCash(Map b) {
    final c = _num(b['nurseCash'] ?? b['nurseCashAmount'] ?? b['payLater']);
    if (c > 0) return c;
    final central = _num(b['_centralCash']);
    if (central > 0) return central;
    if (_total(b) > 0) return _total(b) * 0.8;
    return _num(b['amount']);
  }

  double _ceoFee(Map b) {
    final v = _num(b['ceoFee'] ?? b['amountPaid']);
    if (v > 0) return v;
    if (_total(b) > 0) return _total(b) * 0.20;
    return 0;
  }

  String _nurseIdOf(Map b) => (b['nurseId'] ?? b['nurseUid'] ?? b['selectedNurseId'] ?? b['assignedNurseId'] ?? '').toString();
  String _clientName(Map b) {
    for (final k in ['clientName', 'clientFullName', 'patientName', 'client', 'fullName', 'customerName']) {
      final v = (b[k] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    return '';
  }
  String _nameFromProfile(Map m) {
    final first = (m['firstName'] ?? '').toString().trim();
    final last = (m['lastName'] ?? '').toString().trim();
    if (first.isNotEmpty && last.isNotEmpty) return '$first $last';
    for (final k in ['name', 'fullName', 'displayName', 'nurseName', 'nurseFullName']) {
      final v = (m[k] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    if (first.isNotEmpty) return first;
    if (last.isNotEmpty) return last;
    return '';
  }
  String _nurseName(Map b) {
    for (final k in ['nurseName', 'nurseFullName', 'nurseDisplayName', 'assignedNurseName', 'selectedNurseName', 'nurse']) {
      final v = (b[k] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    for (final k in ['nurseInfo', 'selectedNurse', 'assignedNurse', 'nurseProfile']) {
      final m = b[k];
      if (m is Map) {
        final v = _nameFromProfile(Map<String, dynamic>.from(m));
        if (v.isNotEmpty) return v;
      }
    }
    return '';
  }
  bool _resolvingNurse = false;
  Future<void> _resolveNurseName() async {
    if (_nurseName(_b).isNotEmpty || _resolvingNurse) return;
    final nid = _nurseIdOf(_b);
    if (nid.isEmpty) return;
    _resolvingNurse = true;
    String found = '';
    try {
      final snap = await FirebaseDatabase.instance.ref('nurses/$nid').get();
      if (snap.exists && snap.value is Map) found = _nameFromProfile(Map<String, dynamic>.from(snap.value as Map));
    } catch (_) {}
    if (found.isEmpty) {
      try {
        final snap = await FirebaseDatabase.instance.ref('onlineNurses/$nid').get();
        if (snap.exists && snap.value is Map) found = _nameFromProfile(Map<String, dynamic>.from(snap.value as Map));
      } catch (_) {}
    }
    if (found.isEmpty) {
      try {
        final doc = await FirebaseFirestore.instance.collection('nurses').doc(nid).get();
        if (doc.exists && doc.data() != null) found = _nameFromProfile(Map<String, dynamic>.from(doc.data()!));
      } catch (_) {}
    }
    _resolvingNurse = false;
    if (found.isEmpty || !mounted) return;
    setState(() => _b['nurseName'] = found);
  }

  double _distanceKm(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371;
    final dLat = (lat2 - lat1) * 3.14159 / 180;
    final dLon = (lon2 - lon1) * 3.14159 / 180;
    final a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1 * 3.14159 / 180) * cos(lat2 * 3.14159 / 180) * sin(dLon / 2) * sin(dLon / 2);
    return r * 2 * atan2(sqrt(a), sqrt(1 - a));
  }

  Future<void> _logEvent(String action, String by, {String proof = ''}) async {
    await FirebaseDatabase.instance.ref('booking_events/$_id').push().set({'action': action, 'by': by, 'proof': proof, 'createdAt': DateTime.now().millisecondsSinceEpoch});
  }

  void _mergeDetail(Map<String, dynamic> incoming, String source) {
    if (!mounted) return;
    setState(() {
      if (source == 'rtdb-central' && incoming['amount'] != null) _b['_centralCash'] = incoming['amount'];
      incoming.forEach((k, v) {
        if (v == null) return;
        if (v is String && v.isEmpty) return;
        if (k == 'status') return;
        if (k == 'amount' && source == 'rtdb-central') return;
        if (_b[k] == null || _num(_b[k]) == 0 && _num(v) != 0) _b[k] = v;
      });
      if (source == 'rtdb-central') _b['_rtdbCentralStatus'] = incoming['status'];
      if (source == 'rtdb-ceo') _b['_rtdbCeoStatus'] = incoming['status'];
      if (source == 'fs-ceo') _b['_fsCeoStatus'] = incoming['status'];
      if (source.startsWith('fs-full')) _b['_fsFullStatus'] = incoming['status'];
      String best = _b['status']?.toString() ?? 'pending';
      int bestStep = _step({'status': best});
      for (final k in ['_rtdbCentralStatus', '_rtdbCeoStatus', '_fsCeoStatus', '_fsFullStatus']) {
        final s = _b[k]?.toString();
        if (s != null && _step({'status': s}) > bestStep) {
          bestStep = _step({'status': s});
          best = s;
        }
      }
      _b['status'] = best;
      if (incoming['cashConfirmed'] == true) _b['cashConfirmed'] = true;
      if (incoming['rating'] != null) _b['rating'] = incoming['rating'];
    });
    final s = _status(_b);
    if (s != _lastStatus && s != 'pending') {
      _logEvent('AUTO-DETECTED: $s (Central:${_b['_rtdbCentralStatus']} / CEO RTDB:${_b['_rtdbCeoStatus']} / FS CEO:${_b['_fsCeoStatus']} / FS Full:${_b['_fsFullStatus']})', 'SYSTEM (Auto)', proof: 'merged all 4 sources');
      _lastStatus = s;
    }
    _checkGpsAutoMark();
    if (_nurseName(_b).isEmpty) _resolveNurseName();
  }

  void _listenRtdbCentral() {
    FirebaseDatabase.instance.ref('bookings/$_id').onValue.listen((e) {
      final v = e.snapshot.value;
      if (v is Map) {
        final m = Map<String, dynamic>.from(v);
        m['id'] = _id;
        _mergeDetail(m, 'rtdb-central');
      }
    });
  }

  void _listenRtdbCeo() {
    FirebaseDatabase.instance.ref('ceoBookings/$_id').onValue.listen((e) {
      final v = e.snapshot.value;
      if (v is Map) {
        final m = Map<String, dynamic>.from(v);
        m['id'] = _id;
        _mergeDetail(m, 'rtdb-ceo');
      }
    });
  }

  void _listenFirestoreCeo() {
    FirebaseFirestore.instance.collection('ceoBookings').doc(_id).snapshots().listen((doc) {
      if (!doc.exists) return;
      final m = Map<String, dynamic>.from(doc.data() ?? {});
      m['id'] = _id;
      m.forEach((k, v) {
        if (v is Timestamp) m[k] = v.millisecondsSinceEpoch;
      });
      _mergeDetail(m, 'fs-ceo');
    }, onError: (_) {});
  }

  void _listenFirestoreFull() {
    FirebaseFirestore.instance.collectionGroup('bookings').snapshots().listen((snap) {
      for (final doc in snap.docs) {
        if (doc.id != _id) continue;
        final m = Map<String, dynamic>.from(doc.data());
        m['id'] = _id;
        m.forEach((k, v) {
          if (v is Timestamp) m[k] = v.millisecondsSinceEpoch;
        });
        _mergeDetail(m, 'fs-full');
      }
    }, onError: (_) {});
  }

  void _listenMessages() {
    FirebaseDatabase.instance.ref('booking_messages/$_id').onValue.listen((e) {
      final v = e.snapshot.value;
      final List<Map<String, dynamic>> list = [];
      if (v is Map) {
        v.forEach((k, val) {
          if (val is Map) {
            final m = Map<String, dynamic>.from(val);
            m['id'] = k;
            list.add(m);
          }
        });
      }
      list.sort((a, b) => (a['createdAt'] ?? 0).toString().compareTo((b['createdAt'] ?? 0).toString()));
      if (mounted) setState(() => _messages = list);
    });
  }

  void _listenEvents() {
    FirebaseDatabase.instance.ref('booking_events/$_id').onValue.listen((e) {
      final v = e.snapshot.value;
      final List<Map<String, dynamic>> list = [];
      if (v is Map) {
        v.forEach((k, val) {
          if (val is Map) {
            final m = Map<String, dynamic>.from(val);
            m['id'] = k;
            list.add(m);
          }
        });
      }
      list.sort((a, b) => (b['createdAt'] ?? 0).toString().compareTo((a['createdAt'] ?? 0).toString()));
      if (mounted) setState(() => _events = list);
    });
  }

  void _listenNurseLocation() {
    FirebaseDatabase.instance.ref('nurse_locations/$_id').onValue.listen((e) {
      final v = e.snapshot.value;
      if (v is Map && mounted) {
        setState(() => _nurseLoc = Map<String, dynamic>.from(v));
        _checkGpsAutoMark();
      }
    });
  }

  Future<void> _checkGpsAutoMark() async {
    if (_nurseLoc == null) return;
    final nLat = _numOrNull(_nurseLoc!['lat'] ?? _nurseLoc!['latitude'] ?? _nurseLoc!['nurseLiveLat']);
    final nLng = _numOrNull(_nurseLoc!['lng'] ?? _nurseLoc!['longitude'] ?? _nurseLoc!['nurseLiveLng']);
    final cLat = _numOrNull(_b['patientLat'] ?? _b['clientLat'] ?? _b['lat'] ?? _b['patientLatitude']);
    final cLng = _numOrNull(_b['patientLng'] ?? _b['clientLng'] ?? _b['lng'] ?? _b['patientLongitude']);
    if (nLat == null || nLng == null || cLat == null || cLng == null) return;
    final dist = _distanceKm(nLat, nLng, cLat, cLng);
    final s = _status(_b);
    if ((s == 'accepted' || s == 'on_the_way') && dist <= 0.1) {
      await FirebaseDatabase.instance.ref('ceoBookings/$_id').update({'status': 'arrived', 'arrivedBy': 'system_auto', 'arrivedAt': DateTime.now().millisecondsSinceEpoch});
      await _logEvent('AUTO-MARKED: arrived', 'SYSTEM (Auto)', proof: 'GPS within ${(dist * 1000).toStringAsFixed(0)}m');
    }
  }

  Future<void> _sendCeoMessage() async {
    final txt = _msgCtrl.text.trim();
    if (txt.isEmpty) return;
    await FirebaseDatabase.instance.ref('booking_messages/$_id').push().set({'sender': 'CEO', 'text': txt, 'createdAt': DateTime.now().millisecondsSinceEpoch});
    _msgCtrl.clear();
  }

  @override
  Widget build(BuildContext context) {
    final step = _step(_b);
    final nLat = _numOrNull(_nurseLoc?['lat'] ?? _nurseLoc?['latitude'] ?? _nurseLoc?['nurseLiveLat']);
    final nLng = _numOrNull(_nurseLoc?['lng'] ?? _nurseLoc?['longitude'] ?? _nurseLoc?['nurseLiveLng']);
    final cLat = _numOrNull(_b['patientLat'] ?? _b['clientLat'] ?? _b['patientLatitude']);
    final cLng = _numOrNull(_b['patientLng'] ?? _b['clientLng'] ?? _b['patientLongitude']);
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
                    Text('Client: ${_clientName(_b).isEmpty ? '-' : _clientName(_b)}  •  Nurse: ${_nurseName(_b).isEmpty ? '-' : _nurseName(_b)}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 6),
                    Text('Service: ${_b['serviceType'] ?? _b['service'] ?? ''}'),
                    Text('Total: ${_money(_total(_b))}  •  Cash to Nurse: ${_money(_nurseCash(_b))}  •  CEO Keeps: ${_money(_ceoFee(_b))}', style: const TextStyle(fontWeight: FontWeight.bold)),
                    Text('${_endsLabel(_b)}  •  ${_remainingLabel(_b)}', style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF880E4F))),
                    Text('Address: ${_b['patientLocation'] ?? _b['address'] ?? _b['location'] ?? ''}'),
                    Text('Merged: ${_status(_b)}  •  Central: ${_b['_rtdbCentralStatus'] ?? '-'}  •  CEO RTDB: ${_b['_rtdbCeoStatus'] ?? '-'}  •  FS CEO: ${_b['_fsCeoStatus'] ?? '-'}  •  FS Full: ${_b['_fsFullStatus'] ?? '-'}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    const SizedBox(height: 6),
                    Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5), decoration: BoxDecoration(color: step >= 5 ? Colors.green : step == 0 ? Colors.orange : Colors.blue, borderRadius: BorderRadius.circular(8)), child: Text('AUTO: ${_status(_b).toUpperCase()}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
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
                              Container(width: 24, height: 24, decoration: BoxDecoration(shape: BoxShape.circle, color: i <= step ? Colors.green : Colors.grey), child: i <= step ? const Icon(Icons.check, size: 14, color: Colors.white) : null),
                              if (i != _steps.length - 1) Container(width: 2, height: 24, color: Colors.grey),
                            ],
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(_steps[i]['label'] ?? '', style: TextStyle(fontWeight: i == step ? FontWeight.bold : FontWeight.normal)),
                                Text(_date(_b['${_steps[i]['key']}At']), style: const TextStyle(color: Colors.grey, fontSize: 12)),
                              ],
                            ),
                          ),
                          if (i == step) const Text('IN PROGRESS', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    const SizedBox(height: 12),
                    const Text('Live from Central + ceoBookings + Firestore full. No manual update needed.', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey)),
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
                    if (_events.isEmpty) const Text('No events yet - Nurse _logCeoEvidence writes here automatically.', style: TextStyle(color: Colors.grey)),
                    for (final ev in _events)
                      ListTile(leading: const Icon(Icons.history, size: 20), title: Text(ev['action']?.toString() ?? ''), subtitle: Text('${ev['by'] ?? ''} • ${_date(ev['createdAt'])}${ev['proof'] != null && ev['proof'].toString().isNotEmpty ? '\nProof: ${ev['proof']}' : ''}')),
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
                    for (final m in _messages)
                      ListTile(leading: CircleAvatar(child: Text((m['sender'] ?? '?').toString().substring(0, 1))), title: Text(m['sender']?.toString() ?? ''), subtitle: Text('${m['text'] ?? ''}\n${_date(m['createdAt'])}')),
                    Row(
                      children: [
                        Expanded(child: TextField(controller: _msgCtrl, decoration: const InputDecoration(hintText: 'Type message as CEO...', border: OutlineInputBorder()))),
                        const SizedBox(width: 8),
                        IconButton(onPressed: _sendCeoMessage, icon: const Icon(Icons.send, color: Color(0xFF880E4F))),
                      ],
                    ),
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
                    Text('Total: ${_money(_total(_b))}  •  Cash to Nurse: ${_money(_nurseCash(_b))}  •  CEO Keeps: ${_money(_ceoFee(_b))}'),
                    Text('Cash Confirmed: ${_b['cashConfirmed'] == true ? 'YES ✅' : 'NO - Pending'}'),
                    Text('Rating: ${_b['rating'] ?? 'Not rated yet'}  •  Rated: ${_b['rated'] == true ? 'YES' : 'NO'}'),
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
