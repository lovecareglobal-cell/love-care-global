import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// My Job Offers - NURSE - OWNER HEADER - FULL CORRECTED FILE
/// Top: Nurse owner photo + name + rating + email + phone
/// Card: Client photo + Client name + phone + location + cash
/// Class name = MyJobOfferScreen (singular) to match main.dart

class MyJobOfferScreen extends StatefulWidget {
  const MyJobOfferScreen({super.key});
  @override
  State<MyJobOfferScreen> createState() => _MyJobOfferScreenState();
}

class _MyJobOfferScreenState extends State<MyJobOfferScreen> {
  static const Color darkPink = Color(0xFF880E4F);
  static const Color pinkPrimary = Color(0xFFC2185B);
  static const Color pinkLight = Color(0xFFFDE7F0);
  static const Color pinkBorder = Color(0xFFF8BBD0);

  List<Map<String, dynamic>> _offers = [];
  List<Map<String, dynamic>> _allOffers = [];
  List<Map<String, dynamic>> _allBooked = [];
  bool _busy = false;
  bool _ownerLoading = true;
  int _seg = 0;
  String _q = '';
  bool _isBusy = false;
  Map<String, dynamic>? _activeBusyBooking;

  String ownerUid = '';
  String ownerName = '';
  String ownerPhoto = '';
  String ownerEmail = '';
  String ownerPhone = '';
  double ownerRatingAvg = 0;
  int ownerRatingCount = 0;

  final Map<String, Map<String, dynamic>> _clientProfiles = {};

  StreamSubscription<DatabaseEvent>? _liveRtSub;
  StreamSubscription? _ownerFsSub, _ownerFsUsersSub, _ownerRtSub;

  @override
  void initState() {
    super.initState();
    _loadCachedOwner();
    _loadAll();
    _startLiveLists();
  }

  @override
  void dispose() {
    _liveRtSub?.cancel();
    _ownerFsSub?.cancel();
    _ownerFsUsersSub?.cancel();
    _ownerRtSub?.cancel();
    super.dispose();
  }

  Future<void> _loadCachedOwner() async {
    try {
      final p = await SharedPreferences.getInstance();
      ownerName = p.getString('nurseName') ?? '';
      ownerPhoto = p.getString('nursePhotoURL') ?? p.getString('nursePhoto') ?? '';
      ownerEmail = p.getString('nurseEmail') ?? '';
      ownerPhone = p.getString('nursePhone') ?? '';
      ownerUid = FirebaseAuth.instance.currentUser?.uid ?? '';
      if (mounted) setState(() {});
    } catch (_) {}
  }

  String _pickPhoto(Map d) {
    for (final k in ['photoUrl', 'photoURL', 'profilePhoto', 'profilePic', 'profilePicture', 'avatar', 'photo', 'image', 'picture', 'nursePhoto', 'nursePhotoURL', 'nurseProfilePhoto']) {
      final v = d[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    return '';
  }

  String _pickName(Map d) {
    final fn = (d['firstName'] ?? '').toString().trim();
    final ln = (d['lastName'] ?? '').toString().trim();
    if (fn.isNotEmpty && ln.isNotEmpty) return '$fn $ln';
    for (final k in ['fullName', 'name', 'displayName', 'nurseName', 'firstName', 'clientName', 'clientFullName']) {
      final v = d[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    return '';
  }

  void _applyOwner(Map d) {
    final n = _pickName(d);
    final pp = _pickPhoto(d);
    final authPhoto = FirebaseAuth.instance.currentUser?.photoURL ?? '';
    final finalPhoto = pp.isNotEmpty ? pp : authPhoto;
    final avg = double.tryParse((d['ratingAvg'] ?? d['rating'] ?? d['averageRating'] ?? 0).toString()) ?? 0;
    final cnt = int.tryParse((d['ratingCount'] ?? 0).toString()) ?? 0;
    if (avg > 0 || cnt > 0) {
      ownerRatingAvg = avg;
      ownerRatingCount = cnt;
    }
    final em = (d['email'] ?? '').toString();
    final ph = (d['phone'] ?? d['phoneNumber'] ?? '').toString();
    bool changed = false;
    if (n.isNotEmpty && n != ownerName) {
      ownerName = n;
      changed = true;
    }
    if (finalPhoto.isNotEmpty && finalPhoto != ownerPhoto) {
      ownerPhoto = finalPhoto;
      changed = true;
    }
    if (em.isNotEmpty && em != ownerEmail) {
      ownerEmail = em;
      changed = true;
    }
    if (ph.isNotEmpty && ph != ownerPhone) {
      ownerPhone = ph;
      changed = true;
    }
    if (!changed && !_ownerLoading) return;
    SharedPreferences.getInstance().then((p) {
      if (ownerName.isNotEmpty) p.setString('nurseName', ownerName);
      if (ownerPhoto.isNotEmpty) p.setString('nursePhotoURL', ownerPhoto);
      if (ownerEmail.isNotEmpty) p.setString('nurseEmail', ownerEmail);
      if (ownerPhone.isNotEmpty) p.setString('nursePhone', ownerPhone);
    });
    if (mounted) setState(() => _ownerLoading = false);
    _rebuildLists();
  }

  String _clientName(Map m) {
    final cid = (m['clientId'] ?? m['clientUid'] ?? m['userId'] ?? '').toString();
    if (cid.isNotEmpty && _clientProfiles.containsKey(cid)) {
      final cn = _pickName(_clientProfiles[cid]!);
      if (cn.isNotEmpty) return cn;
    }
    for (final k in ['clientName', 'clientFullName', 'client', 'customerName', 'patientName', 'userName', 'name']) {
      final v = m[k];
      if (v != null && v.toString().trim().isNotEmpty && v.toString().toLowerCase() != 'client') return v.toString().trim();
    }
    if (m['client'] is Map) {
      final c = Map<String, dynamic>.from(m['client'] as Map);
      if (c['name'] != null && c['name'].toString().trim().isNotEmpty) return c['name'].toString().trim();
    }
    final pn = (m['patientName'] ?? '').toString().trim();
    if (pn.isNotEmpty) return pn;
    return 'Client';
  }

  String _clientPhoto(Map m) {
    final cid = (m['clientId'] ?? m['clientUid'] ?? m['userId'] ?? '').toString();
    if (cid.isNotEmpty && _clientProfiles.containsKey(cid)) {
      final cp = _pickPhoto(_clientProfiles[cid]!);
      if (cp.isNotEmpty) return cp;
    }
    for (final k in ['clientPhoto', 'clientPhotoUrl', 'clientPhotoURL', 'clientProfilePhoto', 'clientProfilePic', 'clientAvatar', 'clientImage', 'clientPicture', 'customerPhoto', 'photoUrl', 'photoURL', 'patientPhoto', 'userPhoto', 'profilePhoto']) {
      final v = m[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    if (m['client'] is Map) {
      final cp = _pickPhoto(Map<String, dynamic>.from(m['client'] as Map));
      if (cp.isNotEmpty) return cp;
    }
    return '';
  }

  String _clientPhone(Map m) => (m['clientPhone'] ?? m['phone'] ?? m['patientPhone'] ?? '').toString();
  String _clientLocation(Map m) => (m['patientLocation'] ?? m['patientLocationText'] ?? m['clientLocation'] ?? m['location'] ?? m['address'] ?? '').toString();

  Future<void> _fetchClientProfile(Map m) async {
    final cid = (m['clientId'] ?? m['clientUid'] ?? m['userId'] ?? '').toString();
    if (cid.isEmpty) return;
    if (_clientProfiles.containsKey(cid)) return;
    Map<String, dynamic>? found;
    try {
      for (final path in ['clients/$cid', 'users/$cid', 'allUsers/$cid', 'customers/$cid']) {
        final snap = await FirebaseDatabase.instance.ref(path).get();
        if (snap.exists && snap.value is Map) {
          found = Map<String, dynamic>.from(snap.value as Map);
          break;
        }
      }
    } catch (_) {}
    try {
      if (found == null) {
        for (final col in ['clients', 'users', 'customers']) {
          final doc = await FirebaseFirestore.instance.collection(col).doc(cid).get();
          if (doc.exists && doc.data() != null) {
            found = Map<String, dynamic>.from(doc.data()!);
            break;
          }
        }
      }
    } catch (_) {}
    if (found != null && found.isNotEmpty) {
      _clientProfiles[cid] = found;
      if (mounted) setState(() {});
    }
  }

  String _normStatus(Map m) {
    var s = (m['status'] ?? m['bookingStatus'] ?? '').toString().toLowerCase().trim().replaceAll(' ', '_').replaceAll('-', '_');
    if (['', 'new_booking', 'created', 'awaiting_nurse', 'waiting'].contains(s)) return 'pending';
    if (['nurse_accepted', 'approved', 'confirmed', 'accept'].contains(s)) return 'accepted';
    if (['nurse_on_the_way', 'on_the_way', 'en_route'].contains(s)) return 'on_the_way';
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
    if (['refund_requested'].contains(s)) return 'refund_requested';
    if (['refund_approved'].contains(s)) return 'refund_approved';
    if (['refund_paid', 'refunded'].contains(s)) return 'refund_paid';
    if (['closed_no_rebook'].contains(s)) return 'closed_no_rebook';
    return s;
  }

  bool _isMine(Map m) {
    final uid = ownerUid.isNotEmpty ? ownerUid : FirebaseAuth.instance.currentUser?.uid ?? '';
    final nid = (m['nurseId'] ?? m['nurseUid'] ?? '').toString();
    final nEmail = (m['nurseEmail'] ?? '').toString().toLowerCase();
    final nPhone = (m['nursePhone'] ?? '').toString();
    if (uid.isNotEmpty && nid == uid) return true;
    if (ownerEmail.isNotEmpty && nEmail == ownerEmail.toLowerCase()) return true;
    if (ownerPhone.isNotEmpty && nPhone.isNotEmpty && nPhone.contains(ownerPhone)) return true;
    return false;
  }

  int _timeOf(Map m) {
    final v = m['createdAt'] ?? m['timestamp'] ?? 0;
    if (v is Timestamp) return v.millisecondsSinceEpoch;
    if (v is int) return v;
    if (v is String) {
      final p = int.tryParse(v);
      if (p != null) return p;
      final dt = DateTime.tryParse(v);
      if (dt != null) return dt.millisecondsSinceEpoch;
    }
    return 0;
  }

  void _rebuildLists() {
    final myOffers = _allOffers.where((m) => _isMine(m)).toList();
    final myBooked = _allBooked.where((m) => _isMine(m)).toList();
    final openOffers = _allOffers.where((m) {
      if (_isMine(m)) return true;
      final col = (m['__col'] ?? '').toString();
      final status = (m['status'] ?? '').toString().toLowerCase().trim();
      final hasNurse = (m['nurseId'] ?? m['nurseName'] ?? '').toString().trim().isNotEmpty;
      if ((col == 'job_offers' || col == 'jobOffers') && !hasNurse && (status == 'open' || status == 'available' || status == '')) return true;
      return false;
    }).toList();
    _offers = [...myOffers, ...myBooked, ...openOffers];
    final seen = <String>{};
    _offers = _offers.where((m) => seen.add((m['__id'] ?? '').toString())).toList();
    _offers.sort((a, b) => _timeOf(b).compareTo(_timeOf(a)));
    for (final o in _offers) {
      if (_clientPhoto(o).isEmpty || _clientName(o) == 'Client') _fetchClientProfile(o);
    }
    _saveCachedBookings();
    if (mounted) setState(() {});
  }

  Future<void> _saveCachedBookings() async {
    try {
      final p = await SharedPreferences.getInstance();
      final myUid = FirebaseAuth.instance.currentUser?.uid ?? '';
      if (myUid.isEmpty) return;
      await p.setString('myJobOffersCache', jsonEncode(_offers));
      await p.setString('myJobOffersCacheUid', myUid);
    } catch (_) {}
  }

  void _startOwnerLive(String uid) {
    _ownerFsSub?.cancel();
    _ownerRtSub?.cancel();
    _ownerFsUsersSub?.cancel();
    if (uid.isEmpty) return;
    _ownerFsSub = FirebaseFirestore.instance.collection('nurses').doc(uid).snapshots().listen((doc) {
      if (doc.exists && doc.data() != null) _applyOwner(doc.data()!);
    });
    _ownerFsUsersSub = FirebaseFirestore.instance.collection('users').doc(uid).snapshots().listen((doc) {
      if (doc.exists && doc.data() != null) _applyOwner(doc.data()!);
    });
    _ownerRtSub = FirebaseDatabase.instance.ref('nurses/$uid').onValue.listen((e) {
      if (e.snapshot.exists && e.snapshot.value is Map) {
        _applyOwner(Map<String, dynamic>.from(e.snapshot.value as Map));
      }
    });
  }

  Future<void> _loadAll() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _getAllIdentities();
    } catch (_) {}
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _getAllIdentities() async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isNotEmpty) {
      ownerUid = uid;
      _startOwnerLive(uid);
    }
    List<Map<String, dynamic>> rtBooked = [];
    List<Map<String, dynamic>> rtOffers = [];
    try {
      final db = FirebaseDatabase.instance;
      final results = await Future.wait([
        db.ref('bookings').get(),
        db.ref('job_offers').get(),
        db.ref('jobOffers').get(),
        db.ref('bookingsByNurse/$uid').get(),
        db.ref('nurseBookings/$uid').get(),
      ]);
      for (int idx = 0; idx < results.length; idx++) {
        final snap = results[idx];
        if (!snap.exists) continue;
        final val = snap.value;
        if (val is Map) {
          for (final entry in val.entries) {
            final v = entry.value;
            if (v is Map) {
              final m = Map<String, dynamic>.from(v);
              m['__id'] = entry.key.toString();
              m['__col'] = idx == 0 ? 'bookings' : (idx == 1 ? 'job_offers' : idx == 2 ? 'jobOffers' : 'bookings');
              m['__source'] = 'rtdb';
              if (m['__col'] == 'bookings') {
                rtBooked.add(m);
              } else {
                rtOffers.add(m);
              }
            }
          }
        }
      }
    } catch (_) {}
    _allBooked = rtBooked;
    _allOffers = rtOffers;
    _rebuildLists();
    try {
      final fs = FirebaseFirestore.instance;
      final snaps = await Future.wait([
        fs.collection('job_offers').limit(100).get().catchError((e) => null),
        fs.collection('bookings').limit(100).get().catchError((e) => null),
      ]);
      List<Map<String, dynamic>> fsOffers = [];
      List<Map<String, dynamic>> fsBooked = [];
      for (final s in snaps) {
        if (s == null) continue;
        for (final d in s.docs) {
          final m = Map<String, dynamic>.from(d.data());
          m['__id'] = d.id;
          m['__col'] = d.reference.parent.id;
          m['__source'] = 'firestore';
          if (m['__col'] == 'bookings') {
            fsBooked.add(m);
          } else {
            fsOffers.add(m);
          }
        }
      }
      Map<String, Map<String, dynamic>> seen = {};
      for (final m in [..._allOffers, ...fsOffers, ..._allBooked, ...fsBooked]) {
        seen['${m['__source']}_${m['__col']}_${m['__id']}'] = m;
      }
      final merged = seen.values.toList();
      _allOffers = merged.where((m) => m['__col'] != 'bookings').toList();
      _allBooked = merged.where((m) => m['__col'] == 'bookings').toList();
      _rebuildLists();
    } catch (_) {}
  }

  void _startLiveLists() {
    try {
      _liveRtSub = FirebaseDatabase.instance.ref('bookings').onValue.listen((_) => _getAllIdentities());
    } catch (_) {}
  }

  Widget _myRatingBadge() {
    if (ownerRatingAvg <= 0) {
      return const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.star_border, color: Colors.white70, size: 14),
          SizedBox(width: 2),
          Text('Not rated yet', style: TextStyle(color: Colors.white70, fontSize: 12)),
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.star, color: Colors.amber, size: 15),
        const SizedBox(width: 2),
        Text(ownerRatingAvg.toStringAsFixed(1), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
        if (ownerRatingCount > 0) Text(' ($ownerRatingCount)', style: const TextStyle(color: Colors.white70, fontSize: 12)),
        const SizedBox(width: 4),
        const Text('Tap to see reviews', style: TextStyle(color: Colors.white70, fontSize: 11, decoration: TextDecoration.underline)),
      ],
    );
  }

  Future<void> _showMyRating() async {
    final uid = ownerUid.isNotEmpty ? ownerUid : FirebaseAuth.instance.currentUser?.uid ?? '';
    List<Map> reviews = [];
    try {
      final snap = await FirebaseDatabase.instance.ref('nurseRatings/$uid').get();
      if (snap.exists && snap.value is Map) {
        (snap.value as Map).forEach((_, v) {
          if (v is Map) reviews.add(Map<String, dynamic>.from(v));
        });
      }
    } catch (_) {}
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('My Reviews'),
        content: SizedBox(
          width: double.maxFinite,
          child: reviews.isEmpty
              ? const Text('No reviews yet')
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: reviews.length,
                  itemBuilder: (_, i) {
                    final r = reviews[i];
                    final cn = (r['clientName'] ?? 'C').toString();
                    return ListTile(
                      leading: CircleAvatar(child: Text(cn.isEmpty ? 'C' : cn[0])),
                      title: Text('${r['rating'] ?? ''} stars - $cn'),
                      subtitle: Text((r['comment'] ?? '').toString()),
                    );
                  },
                ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      ),
    );
  }

  String _countdownText(Map o) => '';

  // FIXED - was Map payload (dynamic), now Map<String,dynamic>
  Future<void> _reportToCEO(Map o, String newStatus, Map<String, dynamic> payload) async {
    try {
      await FirebaseDatabase.instance.ref('ceoBookings/${o['__id']}').update(Map<String, Object?>.from(payload));
    } catch (_) {}
  }

  Future<void> _updateStatus(Map o, String newStatus, {Map<String, dynamic>? extra}) async {
    final id = (o['__id'] ?? o['bookingId'] ?? o['id'] ?? '').toString();
    if (id.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final payload = <String, dynamic>{'status': newStatus, 'updatedAt': now, 'lastChangedBy': 'nurse', 'lastChangedAt': now};
    if (extra != null) payload.addAll(extra);
    try {
      await FirebaseDatabase.instance.ref('bookings/$id').update(Map<String, Object?>.from(payload));
    } catch (_) {}
    try {
      final nurseId = (o['nurseId'] ?? ownerUid).toString();
      if (nurseId.isNotEmpty) {
        await FirebaseDatabase.instance.ref('bookingsByNurse/$nurseId/$id').update(Map<String, Object?>.from(payload));
        await FirebaseDatabase.instance.ref('nurseBookings/$nurseId/$id').update(Map<String, Object?>.from(payload));
      }
    } catch (_) {}
    try {
      final clientEmail = (o['clientEmail'] ?? '').toString().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
      if (clientEmail.isNotEmpty) {
        await FirebaseDatabase.instance.ref('bookingsByClient/$clientEmail/$id').update(Map<String, Object?>.from(payload));
        await FirebaseDatabase.instance.ref('clientBookings/$clientEmail/$id').update(Map<String, Object?>.from(payload));
      }
      final comma = (o['clientEmail'] ?? '').toString().replaceAll('.', ',');
      if (comma.isNotEmpty) await FirebaseDatabase.instance.ref('bookingsByClient/$comma/$id').update(Map<String, Object?>.from(payload));
    } catch (_) {}
    try {
      await FirebaseDatabase.instance.ref('ceoBookings/$id').update(Map<String, Object?>.from(payload));
      await FirebaseDatabase.instance.ref('allBookings/$id').update(Map<String, Object?>.from(payload));
    } catch (_) {}
    try {
      await FirebaseFirestore.instance.collection('bookings').doc(id).set(payload, SetOptions(merge: true));
    } catch (_) {}
    await _reportToCEO(o, newStatus, payload);
    final idx = _offers.indexWhere((e) => (e['__id'] ?? '') == id);
    if (idx >= 0) {
      setState(() {
        _offers[idx]['status'] = newStatus;
        if (extra != null) _offers[idx].addAll(extra);
      });
    }
    _loadAll();
  }

  Future<void> _acceptBooking(Map o) async {
    if (_isBusy && (_activeBusyBooking?['__id'] != o['__id'])) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('You are BUSY with ${_activeBusyBooking?['__id']}. Finish it first.')));
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    await _updateStatus(o, 'accepted', extra: {'acceptedAt': now, 'nurseAccepted': true, 'nurseAcceptedAt': now, 'trackingAllowed': true, 'canClientTrack': true, 'acceptedByNurse': true, 'nurseId': ownerUid.isNotEmpty ? ownerUid : (o['nurseId'] ?? ''), 'nurseName': ownerName, 'nursePhone': ownerPhone, 'nursePhoto': ownerPhoto});
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Accepted. Tracking unlocked for client.')));
  }

  Future<void> _rejectBooking(Map o) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Reject Booking?'),
        content: const Text('Reject this job? Client go get full 20% refund. You go become Available again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep Job')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject')),
        ],
      ),
    );
    if (ok != true) return;
    await _updateStatus(o, 'rejected_by_nurse', extra: {'nurseAccepted': false, 'trackingAllowed': false, 'canClientTrack': false});
  }

  Future<void> _startWork(Map o) async => await _updateStatus(o, 'in_progress', extra: {'workStartedAt': DateTime.now().millisecondsSinceEpoch});
  Future<void> _arrived(Map o) async => await _updateStatus(o, 'arrived');
  Future<void> _workDone(Map o) async => await _updateStatus(o, 'work_done_by_nurse', extra: {'workDoneAt': DateTime.now().millisecondsSinceEpoch});

  @override
  Widget build(BuildContext context) {
    final activeCount = _offers.where((e) => ['pending', 'accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed'].contains(_normStatus(e))).length;
    final histCount = _offers.where((e) => ['completed', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'refund_requested', 'refund_approved', 'refund_paid', 'closed_no_rebook', 'rated'].contains(_normStatus(e))).length;
    final filtered = _offers.where((o) {
      if (_seg == 1 && !['pending', 'accepted', 'on_the_way', 'arrived', 'in_progress', 'close', 'work_done_by_nurse', 'client_confirmed_finished', 'cash_confirmed'].contains(_normStatus(o))) return false;
      if (_seg == 2 && !['completed', 'cancelled', 'cancelled_by_client', 'rejected_by_nurse', 'refund_requested', 'refund_approved', 'refund_paid', 'closed_no_rebook', 'rated'].contains(_normStatus(o))) return false;
      if (_q.isNotEmpty) {
        final q = _q.toLowerCase();
        return _clientName(o).toLowerCase().contains(q) || (o['__id'] ?? '').toString().toLowerCase().contains(q) || _clientLocation(o).toLowerCase().contains(q);
      }
      return true;
    }).toList();
    return Scaffold(
      backgroundColor: pinkLight,
      appBar: AppBar(backgroundColor: darkPink, title: const Text('My Job Offers', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), iconTheme: const IconThemeData(color: Colors.white), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _loadAll)]),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            color: darkPink,
            child: Row(
              children: [
                CircleAvatar(radius: 26, backgroundColor: Colors.white24, backgroundImage: ownerPhoto.isNotEmpty ? NetworkImage(ownerPhoto) : null, child: ownerPhoto.isEmpty ? const Icon(Icons.person, color: Colors.white) : null),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(ownerName.isEmpty ? 'Nurse' : ownerName, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18)),
                      const SizedBox(height: 2),
                      GestureDetector(onTap: _showMyRating, child: _myRatingBadge()),
                      Text(ownerEmail.isNotEmpty ? ownerEmail : 'Your live profile', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                      if (ownerPhone.isNotEmpty) Text(ownerPhone, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                      const Text('You - Nurse Owner of this page', style: TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.bold)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (_isBusy)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.all(12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.orange.shade100, borderRadius: BorderRadius.circular(12)),
              child: Text('LOCKED - BUSY with ${_activeBusyBooking?['__id']}'),
            ),
          // FIXED - Icon no be const again, because pinkPrimary na static const now e fit be const, but we leave am non-const to be safe
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              onChanged: (v) => setState(() => _q = v),
              decoration: InputDecoration(
                hintText: 'Search my offers...',
                prefixIcon: Icon(Icons.search, color: pinkPrimary),
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                _segBtn('All', 0, _offers.length),
                const SizedBox(width: 8),
                _segBtn('Active', 1, activeCount),
                const SizedBox(width: 8),
                _segBtn('History', 2, histCount),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.work_off_outlined, size: 56, color: pinkPrimary),
                        const SizedBox(height: 10),
                        const Text('No job offers yet.', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.black)),
                        const SizedBox(height: 12),
                        ElevatedButton(onPressed: _loadAll, style: ElevatedButton.styleFrom(backgroundColor: pinkPrimary), child: const Text('Refresh', style: TextStyle(color: Colors.white))),
                      ],
                    ),
                  )
                : ListView.builder(
                    itemCount: filtered.length,
                    itemBuilder: (context, i) => _buildCard(filtered[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _segBtn(String label, int idx, int count) {
    final sel = _seg == idx;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _seg = idx),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(color: sel ? darkPink : Colors.white, borderRadius: BorderRadius.circular(10), border: Border.all(color: pinkBorder)),
          child: Center(child: Text('$label ($count)', style: TextStyle(color: sel ? Colors.white : Colors.black, fontWeight: FontWeight.bold))),
        ),
      ),
    );
  }

  Widget _buildCard(Map o) {
    final cName = _clientName(o);
    final cPhoto = _clientPhoto(o);
    final cPhone = _clientPhone(o);
    final cLoc = _clientLocation(o);
    final status = _normStatus(o);
    final amount = (o['amount'] ?? o['price'] ?? o['total'] ?? o['totalAmount'] ?? '').toString();
    final cash = (o['nurseCash'] ?? o['nurseCashAmount'] ?? '').toString();
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: pinkBorder)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(radius: 24, backgroundImage: cPhoto.isNotEmpty ? NetworkImage(cPhoto) : null, child: cPhoto.isEmpty ? const Icon(Icons.person) : null),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(cName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    Text('Booking ${o['__id'] ?? ''}', style: const TextStyle(color: Colors.grey, fontSize: 11)),
                    Text(cPhone, style: const TextStyle(color: Colors.grey, fontSize: 12)),
                  ],
                ),
              ),
              Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), decoration: BoxDecoration(color: darkPink, borderRadius: BorderRadius.circular(20)), child: Text(status.toUpperCase(), style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold))),
            ],
          ),
          const SizedBox(height: 8),
          Text('Location: $cLoc', style: const TextStyle(fontSize: 12)),
          Text('Total: $amount  •  Your Cash (80%): $cash', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          if (status == 'pending')
            Row(
              children: [
                Expanded(child: ElevatedButton(onPressed: () => _acceptBooking(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Accept', style: TextStyle(color: Colors.white)))),
                const SizedBox(width: 8),
                Expanded(child: ElevatedButton(onPressed: () => _rejectBooking(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('Reject', style: TextStyle(color: Colors.white)))),
              ],
            ),
          if (status == 'accepted')
            Row(
              children: [
                Expanded(child: ElevatedButton(onPressed: () => _arrived(o), child: const Text('Arrived'))),
                const SizedBox(width: 8),
                Expanded(child: ElevatedButton(onPressed: () => _startWork(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.green), child: const Text('Start Work', style: TextStyle(color: Colors.white)))),
              ],
            ),
          if (status == 'in_progress' || status == 'arrived')
            SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _workDone(o), style: ElevatedButton.styleFrom(backgroundColor: Colors.blue), child: const Text('Work Done', style: TextStyle(color: Colors.white)))),
          if (status == 'work_done_by_nurse') const Text('Waiting for client to confirm work done + pay cash', style: TextStyle(color: Colors.orange, fontSize: 12)),
        ],
      ),
    );
  }
}
