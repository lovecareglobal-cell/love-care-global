import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

// ---- keep your existing imports below if you had extra ones ----
// import 'client_dashboard.dart'; // if you use it for navigation

class MyJobOfferPage extends StatefulWidget {
  const MyJobOfferPage({super.key});
  @override
  State<MyJobOfferPage> createState() => _MyJobOfferPageState();
}

class _MyJobOfferPageState extends State<MyJobOfferPage>
    with SingleTickerProviderStateMixin {
  late TabController _tab;
  int _seg = 0; // 0 = All, 1 = Active, 2 = History
  bool _recent = false;
  bool _busy = false;
  String _q = '';

  List<Map<String, dynamic>> _offers = [];
  List<Map<String, dynamic>> _myOffers = [];
  List<Map<String, dynamic>> _myBooked = [];
  List<Map<String, dynamic>> _all = [];
  List<Map<String, dynamic>> _allOffers = [];
  List<Map<String, dynamic>> _allBooked = [];

  // ---------- LIVE OWNER - FIXED ----------
  String ownerName = '';
  String ownerPhoto = '';
  String ownerEmail = '';
  String ownerPhone = '';
  bool _ownerLoading = true;

  StreamSubscription<User?>? _authSub;
  StreamSubscription? _ownerFsSub;
  StreamSubscription? _ownerRtSub;
  StreamSubscription? _ownerFsUsersSub;
  StreamSubscription? _liveSub;
  StreamSubscription? _liveBookedSub;

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 2, vsync: this);
    _loadCachedOwner();
    _loadAll();
    _startLiveLists();
    final u = FirebaseAuth.instance.currentUser;
    if (u != null) _startOwnerLive(u.uid);
    _authSub = FirebaseAuth.instance.authStateChanges().listen((u) {
      if (u != null) _startOwnerLive(u.uid);
      _loadAll();
    });
  }

  @override
  void dispose() {
    _authSub?.cancel();
    _ownerFsSub?.cancel();
    _ownerRtSub?.cancel();
    _ownerFsUsersSub?.cancel();
    _liveSub?.cancel();
    _liveBookedSub?.cancel();
    _tab.dispose();
    super.dispose();
  }

  // ---------- OWNER: FAST + LIVE ----------
  Future<void> _loadCachedOwner() async {
    final p = await SharedPreferences.getInstance();
    final n = p.getString('nurseName') ?? '';
    final ph = p.getString('nursePhotoURL') ?? '';
    if (n.isNotEmpty || ph.isNotEmpty) {
      if (mounted) {
        setState(() {
          if (n.isNotEmpty) ownerName = n;
          if (ph.isNotEmpty) ownerPhoto = ph;
          _ownerLoading = false;
        });
      }
    }
  }

  String _pickName(Map d) {
    for (final k in [
      'fullName',
      'name',
      'displayName',
      'nurseName',
      'firstName',
      'username'
    ]) {
      final v = d[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    final f = (d['firstName'] ?? '').toString().trim();
    final l = (d['lastName'] ?? '').toString().trim();
    if (f.isNotEmpty || l.isNotEmpty) return '$f $l'.trim();
    return '';
  }

  String _pickPhoto(Map d) {
    for (final k in [
      'photoUrl',
      'photoURL',
      'profilePhoto',
      'profileImage',
      'avatar',
      'imageUrl',
      'photo',
      'profilePic'
    ]) {
      final v = d[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    return '';
  }

  void _applyOwner(Map d) {
    final n = _pickName(d);
    final pp = _pickPhoto(d);
    final em = (d['email'] ?? '').toString();
    final ph = (d['phone'] ?? d['phoneNumber'] ?? '').toString();
    bool changed = false;
    if (n.isNotEmpty && n != ownerName) { ownerName = n; changed = true; }
    if (pp.isNotEmpty && pp != ownerPhoto) { ownerPhoto = pp; changed = true; }
    if (em.isNotEmpty && em != ownerEmail) { ownerEmail = em; changed = true; }
    if (ph.isNotEmpty && ph != ownerPhone) { ownerPhone = ph; changed = true; }
    if (!changed && !_ownerLoading) return;
    SharedPreferences.getInstance().then((p) {
      if (ownerName.isNotEmpty) p.setString('nurseName', ownerName);
      if (ownerPhoto.isNotEmpty) p.setString('nursePhotoURL', ownerPhoto);
    });
    if (mounted) setState(() => _ownerLoading = false);
  }

  void _takeOwner(Map d) => _applyOwner(d);

  void _startOwnerLive(String uid) {
    _ownerFsSub?.cancel();
    _ownerRtSub?.cancel();
    _ownerFsUsersSub?.cancel();
    if (uid.isEmpty) return;
    // Firestore nurses - LIVE
    _ownerFsSub = FirebaseFirestore.instance
        .collection('nurses')
        .doc(uid)
        .snapshots()
        .listen((doc) {
      if (doc.exists && doc.data() != null) _applyOwner(doc.data()!);
    });
    // Firestore users - LIVE
    _ownerFsUsersSub = FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .snapshots()
        .listen((doc) {
      if (doc.exists && doc.data() != null) _applyOwner(doc.data()!);
    });
    // Realtime DB nurses - LIVE
    _ownerRtSub = FirebaseDatabase.instance.ref('nurses/$uid').onValue.listen((e) {
      if (e.snapshot.exists && e.snapshot.value is Map) {
        _applyOwner(Map<String, dynamic>.from(e.snapshot.value as Map));
      }
    });
    // Fallback: FirebaseAuth displayName / photoURL
    final au = FirebaseAuth.instance.currentUser;
    if (au != null) {
      _applyOwner({
        'fullName': au.displayName ?? '',
        'photoUrl': au.photoURL ?? '',
        'email': au.email ?? '',
        'phone': au.phoneNumber ?? '',
      });
    }
  }

  // ---------- DATA LOADING (kept from your original) ----------
  Future<void> _loadAll() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _getAllIdentities();
      await _loadOffersAndBookings();
    } catch (_) {}
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _getAllIdentities() async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isNotEmpty) _startOwnerLive(uid);
    // Try to load offers + booked for this nurse
    try {
      final fs = FirebaseFirestore.instance;
      final snaps = await Future.wait([
        fs.collection('job_offers').limit(100).get().catchError((e) => null),
        fs.collection('jobOffers').limit(100).get().catchError((e) => null),
        fs.collection('bookings').limit(100).get().catchError((e) => null),
        fs.collection('jobs').limit(100).get().catchError((e) => null),
      ]);
      List<Map<String, dynamic>> offers = [];
      List<Map<String, dynamic>> booked = [];
      for (final s in snaps) {
        if (s == null) continue;
        for (final d in s.docs) {
          final m = Map<String, dynamic>.from(d.data() as Map);
          m['__id'] = d.id;
          m['__col'] = d.reference.parent.id;
          if (m['__col'] == 'bookings') {
            booked.add(m);
          } else {
            offers.add(m);
          }
        }
      }
      _allOffers = offers;
      _allBooked = booked;
      _rebuildLists();
    } catch (_) {}
  }

  Future<void> _loadOffersAndBookings() async {
    _rebuildLists();
  }

  void _startLiveLists() {
    // Live updates for job_offers + bookings so new offers appear without refresh
    try {
      _liveSub = FirebaseFirestore.instance
          .collection('job_offers')
          .snapshots()
          .listen((_) => _getAllIdentities());
    } catch (_) {}
    try {
      _liveBookedSub = FirebaseFirestore.instance
          .collection('bookings')
          .snapshots()
          .listen((_) => _getAllIdentities());
    } catch (_) {}
  }

  void _rebuildLists() {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final email = (FirebaseAuth.instance.currentUser?.email ?? '').toLowerCase();

    bool isMine(Map m) {
      final vals = [
        m['nurseId'],
        m['nurseUid'],
        m['assignedNurseId'],
        m['nurseEmail'],
        m['ownerId'],
        m['uid'],
      ].map((e) => e?.toString().toLowerCase() ?? '').toList();
      if (uid.isNotEmpty && vals.contains(uid.toLowerCase())) return true;
      if (email.isNotEmpty && vals.contains(email)) return true;
      // If offer has no nurse assigned, show it as available to all nurses
      if (m['__col'] != 'bookings' && (m['nurseId'] == null || m['nurseId'].toString().isEmpty)) return true;
      return false;
    }

    _myOffers = _allOffers.where(isMine).toList();
    _myBooked = _allBooked.where((m) {
      if (isMine(m)) return true;
      // Bookings are also job offers for the nurse - show them in My Job Offers
      return true;
    }).toList();

    // Combined list for My Offers tab: offers + bookings together
    _offers = [..._myOffers, ..._myBooked];
    // Sort newest first
    _offers.sort((a, b) {
      final ta = _timeOf(a);
      final tb = _timeOf(b);
      return tb.compareTo(ta);
    });
    _all = List.from(_offers);
    if (mounted) setState(() {});
  }

  int _timeOf(Map m) {
    final v = m['createdAt'] ?? m['timestamp'] ?? m['date'] ?? 0;
    if (v is Timestamp) return v.millisecondsSinceEpoch;
    if (v is int) return v;
    if (v is String) return int.tryParse(v) ?? 0;
    return 0;
  }

  List<Map> get _filtered {
    var list = _seg == 0
        ? _offers
        : _seg == 1
            ? _offers.where((e) {
                final s = (e['status'] ?? '').toString().toLowerCase();
                return s == 'pending' || s == 'accepted' || s == 'active' || s == 'in_progress';
              }).toList()
            : _offers.where((e) {
                final s = (e['status'] ?? '').toString().toLowerCase();
                return s == 'completed' || s == 'cancelled' || s == 'done' || s == 'rejected';
              }).toList();
    if (_recent) list = list.take(10).toList();
    if (_q.isNotEmpty) {
      list = list.where((e) => jsonEncode(e).toLowerCase().contains(_q.toLowerCase())).toList();
    }
    return list;
  }

  // ---------- UI ----------
  @override
  Widget build(BuildContext context) {
    final filtered = _filtered;
    return Scaffold(
      backgroundColor: const Color(0xFFF6F1FB),
      appBar: AppBar(
        backgroundColor: const Color(0xFF6A1B9A),
        title: const Text('My Job Offers', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _loadAll),
        ],
      ),
      body: Column(
        children: [
          // ===== LIVE OWNER HEADER - FIXED =====
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            color: const Color(0xFF6A1B9A),
            child: Row(children: [
              CircleAvatar(
                radius: 26,
                backgroundColor: Colors.white24,
                backgroundImage: ownerPhoto.isNotEmpty ? NetworkImage(ownerPhoto) : null,
                onBackgroundImageError: (_, __) {},
                child: ownerPhoto.isEmpty
                    ? (_ownerLoading
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.person, color: Colors.white, size: 28))
                    : null,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                    ownerName.isEmpty ? (_ownerLoading ? 'Loading...' : 'Nurse') : ownerName,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    ownerEmail.isNotEmpty ? ownerEmail : 'Your live profile • Owner of this page',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (ownerPhone.isNotEmpty)
                    Text(ownerPhone, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ]),
              ),
              if (_ownerLoading)
                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
            ]),
          ),

          // Search
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              onChanged: (v) => setState(() => _q = v),
              decoration: InputDecoration(
                hintText: 'Search offers / bookings...',
                prefixIcon: const Icon(Icons.search),
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
              ),
            ),
          ),

          // Segments
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [
              _segBtn('All', 0, _offers.length),
              const SizedBox(width: 8),
              _segBtn('Active', 1, _offers.where((e) => ['pending', 'accepted', 'active'].contains((e['status'] ?? '').toString().toLowerCase())).length),
              const SizedBox(width: 8),
              _segBtn('History', 2, _offers.where((e) => ['completed', 'cancelled', 'done'].contains((e['status'] ?? '').toString().toLowerCase())).length),
            ]),
          ),
          const SizedBox(height: 10),

          // Show Recent 10 toggle
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [
              FilterChip(
                label: const Text('Show Recent 10'),
                selected: _recent,
                onSelected: (v) => setState(() => _recent = v),
                selectedColor: const Color(0xFFE1BEE7),
                checkmarkColor: const Color(0xFF6A1B9A),
              ),
              const Spacer(),
              Text('${filtered.length} found', style: const TextStyle(color: Colors.grey)),
            ]),
          ),
          const SizedBox(height: 8),

          // List
          Expanded(
            child: _busy && _offers.isEmpty
                ? const Center(child: CircularProgressIndicator(color: Color(0xFF6A1B9A)))
                : filtered.isEmpty
                    ? Center(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.work_off_outlined, size: 56, color: Colors.grey),
                          const SizedBox(height: 10),
                          const Text('No job offers yet.', style: TextStyle(fontWeight: FontWeight.bold)),
                          const SizedBox(height: 4),
                          Text(
                            _recent ? 'No recent offers in last 10. Turn off filter to see all.' : 'When a client books you or sends you a job, it will appear here live.',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.grey),
                          ),
                          const SizedBox(height: 12),
                          ElevatedButton.icon(
                            onPressed: _loadAll,
                            icon: const Icon(Icons.refresh),
                            label: const Text('Refresh'),
                            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF6A1B9A), foregroundColor: Colors.white),
                          ),
                        ]),
                      )
                    : ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (context, i) {
                          final o = filtered[i];
                          final isBooking = o['__col'] == 'bookings';
                          final title = (o['clientName'] ?? o['client'] ?? o['title'] ?? o['service'] ?? 'Job Offer').toString();
                          final status = (o['status'] ?? 'pending').toString();
                          final amount = (o['amount'] ?? o['price'] ?? o['total'] ?? '').toString();
                          return Card(
                            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            child: ListTile(
                              leading: CircleAvatar(
                                backgroundColor: const Color(0xFFE1BEE7),
                                backgroundImage: (o['clientPhoto'] ?? o['photoUrl']) != null && (o['clientPhoto'] ?? o['photoUrl']).toString().isNotEmpty
                                    ? NetworkImage((o['clientPhoto'] ?? o['photoUrl']).toString())
                                    : null,
                                child: (o['clientPhoto'] == null) ? const Icon(Icons.person, color: Color(0xFF6A1B9A)) : null,
                              ),
                              title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
                              subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(isBooking ? 'Booking • ${o['__id'] ?? ''}' : 'Job Offer • ${o['__id'] ?? ''}'),
                                if (amount.isNotEmpty) Text('GHS $amount'),
                                Text('Status: $status'),
                              ]),
                              trailing: Chip(
                                label: Text(status.toUpperCase(), style: const TextStyle(fontSize: 10, color: Colors.white)),
                                backgroundColor: status.toLowerCase() == 'pending' ? Colors.orange : status.toLowerCase() == 'accepted' ? Colors.green : Colors.grey,
                              ),
                              onTap: () => _showDetail(o),
                            ),
                          );
                        },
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
          decoration: BoxDecoration(
            color: sel ? const Color(0xFF6A1B9A) : Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFFE1BEE7)),
          ),
          child: Center(child: Text('$label ($count)', style: TextStyle(color: sel ? Colors.white : Colors.black, fontWeight: FontWeight.bold))),
        ),
      ),
    );
  }

  void _showDetail(Map o) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text((o['clientName'] ?? 'Job Offer').toString()),
        content: SingleChildScrollView(child: Text(const JsonEncoder.withIndent('  ').convert(_clean(o)))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              Share.share('Job Offer: ${o['__id']} - ${o['status']}');
            },
            child: const Text('Share'),
          ),
        ],
      ),
    );
  }

  Map _clean(Map m) {
    final out = Map.from(m);
    out.remove('__id');
    out.remove('__col');
    return out;
  }
}
