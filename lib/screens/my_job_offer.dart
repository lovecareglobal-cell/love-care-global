import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MyJobOfferScreen extends StatefulWidget {
  const MyJobOfferScreen({super.key});

  @override
  State<MyJobOfferScreen> createState() => _MyJobOfferScreenState();
}

class _MyJobOfferScreenState extends State<MyJobOfferScreen> {
  // ---------- STATE ----------
  bool _loading = true;
  bool _loadingHistory = false;
  String _debug = '';
  String _identityLine = 'Checking identity...';

  // Identity - NEVER leave as NONE if we can find it
  String? _myUid;
  String? _myPhone;
  String? _myPhoneLast9;
  String? _myEmail;
  String? _myName;

  List<Map<String, dynamic>> _offers = [];
  List<Map<String, dynamic>> _history = [];
  StreamSubscription? _authSub;
  StreamSubscription? _rtdbSub;

  final _db = FirebaseDatabase.instance;
  final _auth = FirebaseAuth.instance;
  final _fs = FirebaseFirestore.instance;

  @override
  void initState() {
    super.initState();
    _init();
    // If login finishes AFTER screen opens, reload
    _authSub = _auth.authStateChanges().listen((user) {
      if (user != null && mounted) {
        _loadAll();
      }
    });
  }

  @override
  void dispose() {
    _authSub?.cancel();
    _rtdbSub?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    await _loadIdentity();
    await _loadAll();
  }

  // ---------- HELPERS ----------
  String _normPhone(String? p) {
    if (p == null) return '';
    var s = p.replaceAll(RegExp(r'[^0-9]'), '');
    // +233 244... -> 244...
    if (s.startsWith('233') && s.length > 9) s = s.substring(s.length - 9);
    if (s.startsWith('0') && s.length == 10) s = s.substring(1);
    if (s.length > 9) s = s.substring(s.length - 9);
    return s;
  }

  String _normEmail(String? e) => (e ?? '').trim().toLowerCase();
  String _normUid(String? u) => (u ?? '').trim();

  String _getStr(Map m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString();
    }
    return '';
  }

  int _getInt(Map m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v == null) continue;
      if (v is int) return v;
      if (v is double) return v.toInt();
      final p = int.tryParse(v.toString());
      if (p != null) return p;
    }
    return 0;
  }

  Map<String, dynamic> _asMap(dynamic v) {
    if (v is Map) return Map<String, dynamic>.from(v);
    if (v is String) {
      try {
        final d = jsonDecode(v);
        if (d is Map) return Map<String, dynamic>.from(d);
      } catch (_) {}
    }
    return {};
  }

  // ---------- 1. IDENTITY - THE MAIN FIX ----------
  Future<void> _loadIdentity() async {
    final prefs = await SharedPreferences.getInstance();
    final user = _auth.currentUser;

    String? uid = user?.uid;
    String? email = user?.email;
    String? phone = user?.phoneNumber;
    String? name = user?.displayName;

    // A. SharedPreferences - check EVERY possible key, any type
    final keys = prefs.getKeys();
    for (final k in keys) {
      final lk = k.toLowerCase();
      final val = prefs.get(k)?.toString() ?? '';
      if (val.isEmpty || val == 'null') continue;
      if (uid == null && (lk.contains('uid') || lk == 'id' || lk.contains('userid'))) {
        uid = val;
      }
      if (email == null && lk.contains('email')) email = val;
      if (phone == null && (lk.contains('phone') || lk.contains('mobile'))) phone = val;
      if (name == null && (lk.contains('name') && !lk.contains('username'))) name = val;
    }

    // Also try known exact keys
    uid ??= prefs.getString('uid') ?? prefs.getString('userId') ?? prefs.getString('nurseId') ?? prefs.getString('nurseUid');
    email ??= prefs.getString('email') ?? prefs.getString('userEmail') ?? prefs.getString('nurseEmail');
    phone ??= prefs.getString('phone') ?? prefs.getString('phoneNumber') ?? prefs.getString('userPhone') ?? prefs.getString('nursePhone');
    name ??= prefs.getString('name') ?? prefs.getString('fullName') ?? prefs.getString('nurseName') ?? prefs.getString('userName');

    // B. Firestore - nurses / users / clients
    if (uid != null && uid.isNotEmpty) {
      for (final coll in ['nurses', 'users', 'clients']) {
        try {
          final doc = await _fs.collection(coll).doc(uid).get();
          if (doc.exists) {
            final d = doc.data() ?? {};
            phone ??= d['phone']?.toString() ?? d['phoneNumber']?.toString() ?? d['mobile']?.toString();
            email ??= d['email']?.toString();
            name ??= d['name']?.toString() ?? d['fullName']?.toString();
            break;
          }
        } catch (_) {}
      }
      // Search by email if uid doc not found
      if ((phone == null || phone!.isEmpty) && email != null && email!.isNotEmpty) {
        try {
          final q = await _fs.collection('nurses').where('email', isEqualTo: email).limit(1).get();
          if (q.docs.isNotEmpty) {
            final d = q.docs.first.data();
            phone ??= d['phone']?.toString();
            name ??= d['name']?.toString();
          }
        } catch (_) {}
      }
    }

    // C. Realtime DB - nurses / onlineNurses / users
    if (uid != null && uid.isNotEmpty) {
      for (final path in ['nurses/$uid', 'onlineNurses/$uid', 'users/$uid', 'nurseProfiles/$uid']) {
        try {
          final snap = await _db.ref(path).get();
          if (snap.exists) {
            final d = _asMap(snap.value);
            phone ??= d['phone']?.toString() ?? d['phoneNumber']?.toString();
            email ??= d['email']?.toString();
            name ??= d['name']?.toString() ?? d['fullName']?.toString();
            break;
          }
        } catch (_) {}
      }
    }

    // D. Save back so next time it is NOT NONE
    if (uid != null && uid.isNotEmpty) await prefs.setString('uid', uid);
    if (email != null && email.isNotEmpty) await prefs.setString('email', email);
    if (phone != null && phone.isNotEmpty) await prefs.setString('phone', phone);
    if (name != null && name.isNotEmpty) await prefs.setString('name', name);

    setState(() {
      _myUid = _normUid(uid);
      _myEmail = _normEmail(email);
      _myPhone = phone;
      _myPhoneLast9 = _normPhone(phone);
      _myName = name;
      _identityLine =
          'Phones: ${_myPhoneLast9!.isEmpty ? "NONE - Login again" : _myPhone} | Emails: ${_myEmail!.isEmpty ? "NONE" : _myEmail} | UIDs: ${_myUid!.isEmpty ? "NONE" : _myUid}';
    });
  }

  // ---------- 2. MATCHING ----------
  bool _isMine(Map m) {
    final nurseUid = _normUid(_getStr(m, ['nurseUid', 'nurseId', 'nurse_id', 'assignedNurseUid', 'nurseUID', 'uid']));
    final nursePhone = _normPhone(_getStr(m, ['nursePhone', 'nurse_phone', 'nurseMobile', 'nursePhoneNumber', 'phone']));
    final nurseEmail = _normEmail(_getStr(m, ['nurseEmail', 'nurse_email', 'email']));

    // Exact match
    if (_myUid != null && _myUid!.isNotEmpty && nurseUid == _myUid) return true;
    if (_myPhoneLast9 != null && _myPhoneLast9!.isNotEmpty && nursePhone == _myPhoneLast9) return true;
    if (_myEmail != null && _myEmail!.isNotEmpty && nurseEmail == _myEmail) return true;

    // Claimed by me?
    final claimedBy = _normUid(_getStr(m, ['claimedByNurse', 'claimedBy', 'claimedNurseUid']));
    if (claimedBy.isNotEmpty && claimedBy == _myUid) return true;

    return false;
  }

  bool _isUnassignedPending(Map m) {
    final status = _getStr(m, ['status']).toLowerCase();
    final nursePhone = _getStr(m, ['nursePhone', 'nurseUid', 'nurseId', 'nurseEmail']);
    return (status == 'pending' || status == 'new' || status == '' ) && nursePhone.isEmpty;
  }

  // ---------- 3. LOAD ALL ----------
  Future<void> _loadAll() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _debug = 'Loading...';
    });

    // Ensure identity is loaded first
    if ((_myUid == null || _myUid!.isEmpty) && (_myPhoneLast9 == null || _myPhoneLast9!.isEmpty)) {
      await _loadIdentity();
    }

    final List<Map<String, dynamic>> all = [];
    final Set<String> seenIds = {};

    void addBooking(Map<String, dynamic> b, String source, String rtPath) {
      final id = _getStr(b, ['bookingId', 'id', 'bookingID', 'key']);
      final key = id.isEmpty ? '${b['clientPhone']}_${b['time']}_${b['createdAt']}' : id;
      if (key.isEmpty) return;
      if (seenIds.contains(key)) return;
      seenIds.add(key);
      b['bookingId'] = id.isEmpty ? key : id;
      b['_source'] = source;
      b['_rtPath'] = rtPath;
      all.add(b);
    }

    // A. LOCAL - myBookings (FIXED: actually parse it)
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('myBookings');
      if (raw != null && raw.isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is List) {
            for (final item in decoded) {
              addBooking(_asMap(item), 'local', '');
            }
          } else if (decoded is Map) {
            addBooking(_asMap(decoded), 'local', '');
          }
        } catch (_) {
          // single map stored as string
          addBooking(_asMap(raw), 'local', '');
        }
      }
      // Also check bookings list key
      final raw2 = prefs.getStringList('bookings');
      if (raw2 != null) {
        for (final s in raw2) {
          addBooking(_asMap(s), 'local', '');
        }
      }
    } catch (_) {}

    // B. RTDB - bookings
    try {
      final snap = await _db.ref('bookings').get();
      if (snap.exists) {
        final data = _asMap(snap.value);
        data.forEach((k, v) {
          final m = _asMap(v);
          if (m.isEmpty) return;
          m['bookingId'] = m['bookingId'] ?? k;
          m['id'] = m['id'] ?? k;
          addBooking(m, 'rtdb', 'bookings/$k');
        });
      }
    } catch (e) {
      _debug += '\nRTDB bookings error: $e';
    }

    // C. RTDB - bookingsByNurse / by phone
    for (final path in [
      if (_myUid != null && _myUid!.isNotEmpty) 'bookingsByNurse/$_myUid',
      if (_myPhoneLast9 != null && _myPhoneLast9!.isNotEmpty) 'bookingsByNursePhone/$_myPhoneLast9',
      if (_myPhone != null && _myPhone!.isNotEmpty) 'bookingsByNursePhone/$_myPhone',
    ]) {
      try {
        final snap = await _db.ref(path).get();
        if (snap.exists) {
          final data = _asMap(snap.value);
          data.forEach((k, v) {
            final m = _asMap(v);
            if (m.isEmpty) return;
            m['bookingId'] = m['bookingId'] ?? k;
            addBooking(m, 'rtdb-by-nurse', 'bookings/$k');
          });
        }
      } catch (_) {}
    }

    // D. Firestore - bookings
    try {
      final qs = await _fs.collection('bookings').limit(100).get();
      for (final d in qs.docs) {
        final m = Map<String, dynamic>.from(d.data());
        m['bookingId'] = m['bookingId'] ?? d.id;
        m['id'] = m['id'] ?? d.id;
        m['_firestoreId'] = d.id;
        addBooking(m, 'firestore', 'bookings/${d.id}');
      }
    } catch (e) {
      _debug += '\nFirestore error: $e';
    }

    // E. Firestore - bookingsByNurse
    if (_myUid != null && _myUid!.isNotEmpty) {
      try {
        final qs = await _fs.collection('bookings').where('nurseUid', isEqualTo: _myUid).get();
        for (final d in qs.docs) {
          final m = Map<String, dynamic>.from(d.data());
          m['bookingId'] = m['bookingId'] ?? d.id;
          addBooking(m, 'firestore', 'bookings/${d.id}');
        }
      } catch (_) {}
    }

    // Sort newest first
    all.sort((a, b) {
      final ta = _getInt(a, ['time', 'createdAt', 'timestamp']);
      final tb = _getInt(b, ['time', 'createdAt', 'timestamp']);
      return tb.compareTo(ta);
    });

    // Split: My Offers vs History vs Claimable
    final offers = <Map<String, dynamic>>[];
    final history = <Map<String, dynamic>>[];
    final claimable = <Map<String, dynamic>>[];

    for (final b in all) {
      final status = _getStr(b, ['status']).toLowerCase();
      final mine = _isMine(b);
      if (mine) {
        if (status == 'completed' || status == 'cancelled' || status == 'canceled' || status == 'rejected') {
          history.add(b);
        } else {
          offers.add(b);
        }
      } else if (_isUnassignedPending(b)) {
        claimable.add(b);
      }
    }

    // Claimable go into offers too, with flag
    for (final c in claimable) {
      c['_claimable'] = true;
      offers.add(c);
    }

    if (!mounted) return;
    setState(() {
      _offers = offers;
      _history = history;
      _loading = false;
      _debug =
          'Found total ${all.length} bookings | Mine ${offers.length + history.length} | History ${history.length} | Identity: ${_myPhoneLast9 ?? ""} / ${_myEmail ?? ""} / ${_myUid ?? ""}';
    });

    _listenRealtime();
  }

  void _listenRealtime() {
    _rtdbSub?.cancel();
    _rtdbSub = _db.ref('bookings').onValue.listen((event) {
      if (!mounted) return;
      if (event.snapshot.exists) {
        // Reload but don't show full loading spinner
        _loadAllQuiet();
      }
    });
  }

  Future<void> _loadAllQuiet() async {
    // Same as _loadAll but without spinner - just call _loadAll with flag
    // To keep simple, we reload
    await _loadAll();
  }

  Future<void> _loadHistory() async {
    setState(() => _loadingHistory = true);
    await _loadAll();
    setState(() => _loadingHistory = false);
  }

  // ---------- 4. UPDATE BOOKING - FIXED: NO DUPLICATE ----------
  Future<void> _updateBooking(Map b, Map<String, dynamic> updates) async {
    final bookingId = _getStr(b, ['bookingId', 'id']);
    if (bookingId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No bookingId - cannot update')));
      return;
    }
    updates['updatedAt'] = DateTime.now().millisecondsSinceEpoch;
    updates['bookingId'] = bookingId;

    try {
      // 1. Main RTDB node - ALWAYS bookings/<bookingId>
      await _db.ref('bookings/$bookingId').update(updates);

      // 2. Original path if different
      final rtPath = b['_rtPath']?.toString() ?? '';
      if (rtPath.isNotEmpty && rtPath != 'bookings/$bookingId') {
        await _db.ref(rtPath).update(updates);
      }

      // 3. Firestore mirror if exists
      try {
        final fid = b['_firestoreId']?.toString() ?? bookingId;
        await _fs.collection('bookings').doc(fid).set(updates, SetOptions(merge: true));
      } catch (_) {}

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Updated ✅')));
        _loadAll();
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Update failed: $e')));
    }
  }

  // ---------- 5. CLAIM - FIXED: WRITES INSIDE BOOKING ----------
  Future<void> _claimBooking(Map b) async {
    if ((_myUid == null || _myUid!.isEmpty) && (_myPhoneLast9 == null || _myPhoneLast9!.isEmpty)) {
      await _loadIdentity();
    }
    final bookingId = _getStr(b, ['bookingId', 'id']);
    await _updateBooking(b, {
      'nurseUid': _myUid ?? '',
      'nurseId': _myUid ?? '',
      'nursePhone': _myPhone ?? _myPhoneLast9 ?? '',
      'nurseEmail': _myEmail ?? '',
      'nurseName': _myName ?? '',
      'claimedByNurse': _myUid ?? '',
      'claimedAt': DateTime.now().millisecondsSinceEpoch,
      'status': 'accepted',
    });
    // Save my identity for future
    final prefs = await SharedPreferences.getInstance();
    if (_myUid != null) await prefs.setString('uid', _myUid!);
    if (_myEmail != null) await prefs.setString('email', _myEmail!);
    if (_myPhone != null) await prefs.setString('phone', _myPhone!);
  }

  Future<void> _accept(Map b) async {
    await _updateBooking(b, {'status': 'accepted'});
  }

  Future<void> _reject(Map b) async {
    await _updateBooking(b, {'status': 'rejected'});
  }

  Future<void> _complete(Map b) async {
    await _updateBooking(b, {'status': 'completed'});
  }

  // ---------- UI ----------
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('My Job Offers'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _loadAll),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadAll,
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  // Identity Card
                  Card(
                    color: Colors.blue.shade50,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Your identity:', style: TextStyle(fontWeight: FontWeight.bold)),
                          const SizedBox(height: 4),
                          Text(_identityLine),
                          const SizedBox(height: 6),
                          Text('Name: ${_myName ?? "—"} | Phone Last9: ${_myPhoneLast9 ?? "NONE"}',
                              style: const TextStyle(fontSize: 12)),
                          Text(_debug, style: const TextStyle(fontSize: 11, color: Colors.grey)),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Tabs-like headers
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton(
                          onPressed: () {},
                          child: Text('My Offers (${_offers.length})'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _loadHistory,
                          child: _loadingHistory
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                              : Text('History (${_history.length})'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  if (_offers.isEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          children: [
                            const Icon(Icons.work_off, size: 48, color: Colors.grey),
                            const SizedBox(height: 8),
                            const Text('No job offers yet', style: TextStyle(fontWeight: FontWeight.bold)),
                            const SizedBox(height: 4),
                            const Text('When a client books you, it will appear here.', textAlign: TextAlign.center),
                            const SizedBox(height: 12),
                            ElevatedButton(onPressed: _loadAll, child: const Text('Refresh')),
                            const SizedBox(height: 8),
                            TextButton(
                              onPressed: () async {
                                await _loadIdentity();
                                await _loadAll();
                              },
                              child: const Text('Reload Identity + Offers'),
                            ),
                          ],
                        ),
                      ),
                    ),

                  ..._offers.map((b) => _offerCard(b)),

                  const SizedBox(height: 20),
                  const Text('History', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  const SizedBox(height: 8),
                  if (_history.isEmpty) const Text('No history yet.'),
                  ..._history.map((b) => _offerCard(b, isHistory: true)),
                ],
              ),
            ),
    );
  }

  Widget _offerCard(Map b, {bool isHistory = false}) {
    final bookingId = _getStr(b, ['bookingId', 'id']);
    final clientName = _getStr(b, ['clientName', 'client_name', 'name']);
    final clientPhone = _getStr(b, ['clientPhone', 'client_phone', 'phone']);
    final status = _getStr(b, ['status']);
    final address = _getStr(b, ['address', 'location', 'clientAddress']);
    final service = _getStr(b, ['service', 'serviceType', 'type', 'careType']);
    final amount = _getInt(b, ['totalAmount', 'amount', 'price']);
    final nurseCash = _getInt(b, ['nurseCash', 'nurseAmount']);
    final isClaimable = b['_claimable'] == true;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(clientName.isEmpty ? 'Client' : clientName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(color: isClaimable ? Colors.orange.shade100 : Colors.green.shade100, borderRadius: BorderRadius.circular(8)),
                  child: Text(isClaimable ? 'CLAIMABLE' : status.toUpperCase(), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text('Booking ID: $bookingId', style: const TextStyle(fontSize: 12, color: Colors.grey)),
            Text('Phone: $clientPhone'),
            if (service.isNotEmpty) Text('Service: $service'),
            if (address.isNotEmpty) Text('Address: $address'),
            if (amount != 0) Text('Total: GH₵ $amount  |  Your 80%: GH₵ $nurseCash'),
            const SizedBox(height: 10),
            if (!isHistory) ...[
              if (isClaimable)
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () => _claimBooking(b),
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
                    child: const Text('Claim This Booking'),
                  ),
                )
              else
                Row(
                  children: [
                    Expanded(child: ElevatedButton(onPressed: () => _accept(b), child: const Text('Accept'))),
                    const SizedBox(width: 8),
                    Expanded(child: OutlinedButton(onPressed: () => _reject(b), child: const Text('Reject'))),
                    const SizedBox(width: 8),
                    Expanded(child: ElevatedButton(onPressed: () => _complete(b), style: ElevatedButton.styleFrom(backgroundColor: Colors.teal), child: const Text('Complete'))),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }
}
