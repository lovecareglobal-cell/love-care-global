import 'dart:async';
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:url_launcher/url_launcher.dart';

/// CEO Penalize — restructured, lively.
/// LIVE: RTDB listeners on clients / nurses / penalties / blocked / deleted /
/// suspended re-load the lists, so trust, status, photo and counts update
/// without Refresh. Selected person stays selected across live updates.
/// PHOTO: every person card + selected hero + history row shows the real
/// photo (photo / photoUrl / image / profilePhoto / avatar / ...) with
/// initial-letter fallback. Name + photo always together.
class CEOPenalizeScreen extends StatefulWidget {
  const CEOPenalizeScreen({super.key});
  @override
  State<CEOPenalizeScreen> createState() => _CEOPenalizeScreenState();
}

class _CEOPenalizeScreenState extends State<CEOPenalizeScreen> {
  List<Map> clients = [], nurses = [], penalties = [];
  Map? selectedPerson;
  String selectedPenalty = '';
  String search = '';
  String filter = 'all'; // all | client | nurse | blocked | deleted | suspended | lowTrust
  final _searchCtrl = TextEditingController();
  final _reasonCtrl = TextEditingController();
  final _deleteCtrl = TextEditingController();
  String duration = '', trustDecrease = '', fineAmount = '', evidenceReviewed = 'yes';
  final List<StreamSubscription<DatabaseEvent>> _subs = [];
  Timer? _reloadDebounce;
  bool _loading = false;
  Map<String, int> _bookingCounts = {};
  Map<String, int> _penaltyCounts = {};

  @override
  void initState() {
    super.initState();
    _loadAll();
    _attachLive();
  }

  @override
  void dispose() {
    _reloadDebounce?.cancel();
    for (final s in _subs) { s.cancel(); }
    _searchCtrl.dispose();
    _reasonCtrl.dispose();
    _deleteCtrl.dispose();
    super.dispose();
  }

  void _toast(String m) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m))); }

  // ---------- HELPERS ----------
  num _toNum(dynamic v, [num fallback = 100]) {
    if (v == null) return fallback;
    if (v is num) return v;
    if (v is String) return num.tryParse(v) ?? fallback;
    return fallback;
  }

  String _photoOf(Map v) {
    for (final k in ['photo', 'photoUrl', 'photoURL', 'image', 'imageUrl', 'imageURL', 'profilePhoto', 'profileImage', 'profilePic', 'avatar', 'avatarUrl', 'nursePhoto', 'clientPhoto', 'picture', 'userPhoto', 'photoLink']) {
      final s = (v[k] ?? '').toString().trim();
      if (s.isNotEmpty && s != 'null' && s.startsWith('http')) return s;
    }
    for (final k in ['nurse', 'client', 'profile']) {
      final m = v[k];
      if (m is Map) {
        final s = _photoOf(Map<String, dynamic>.from(m));
        if (s.isNotEmpty) return s;
      }
    }
    return '';
  }

  Widget _avatar(Map p, double radius) {
    final photo = (p['photo'] ?? '').toString();
    final name = (p['name'] ?? '').toString();
    final initial = name.isNotEmpty ? name[0].toUpperCase() : '?';
    if (photo.isEmpty) return CircleAvatar(radius: radius, backgroundColor: const Color(0xFFC2185B), child: Text(initial, style: TextStyle(fontSize: radius * 0.8, fontWeight: FontWeight.bold, color: Colors.white)));
    return CircleAvatar(
      radius: radius,
      backgroundColor: const Color(0xFFC2185B),
      backgroundImage: NetworkImage(photo),
      onBackgroundImageError: (_, __) {},
      child: null,
    );
  }

  Color _trustColor(num t) => t >= 80 ? Colors.green : t >= 60 ? Colors.amber : t >= 40 ? Colors.orange : Colors.red;
  Color _statusColor(String s) => s == 'active' ? Colors.green : s == 'blocked' ? Colors.red : s == 'deleted' ? Colors.grey : s == 'suspended' ? Colors.orange : Colors.green;

  String _formatDate(dynamic ms) {
    if (ms == null) return '';
    final n = _toNum(ms, 0).toInt();
    if (n <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(n);
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  Future<void> _callPhone(String phone) async {
    final clean = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (clean.isEmpty) { _toast('No phone number'); return; }
    final uri = Uri.parse('tel:$clean');
    try { if (await canLaunchUrl(uri)) await launchUrl(uri); } catch (_) {}
  }

  // ---------- LIVE ----------
  void _attachLive() {
    void schedule() {
      _reloadDebounce?.cancel();
      _reloadDebounce = Timer(const Duration(milliseconds: 400), _loadAll);
    }
    for (final path in ['clients', 'clientUsers', 'allowedClients', 'allowedClientsByUid', 'nurses', 'nurseUsers', 'allowedNurses', 'allowedNursesByUid', 'allPenalties', 'ceoPenalties', 'blockedClients', 'blockedNurses', 'deletedClients', 'deletedNurses', 'suspendedClients', 'suspendedNurses', 'onlineNurses']) {
      try {
        _subs.add(FirebaseDatabase.instance.ref(path).onValue.listen((_) => schedule()));
        _subs.add(FirebaseDatabase.instance.ref(path).onChildChanged.listen((_) => schedule()));
        _subs.add(FirebaseDatabase.instance.ref(path).onChildAdded.listen((_) => schedule()));
        _subs.add(FirebaseDatabase.instance.ref(path).onChildRemoved.listen((_) => schedule()));
      } catch (_) {}
    }
  }

  Future<void> _loadAll() async {
    if (_loading) return;
    _loading = true;
    try {
      Map<String, Map> cMap = {}, nMap = {};
      void mergeInto(Map<String, Map> map, String id, Map v) {
        if (!map.containsKey(id)) { map[id] = Map<String, dynamic>.from(v); return; }
        final old = map[id]!;
        for (final e in v.entries) {
          if ((old[e.key] == null || old[e.key].toString().isEmpty) && e.value != null) old[e.key] = e.value;
        }
        if (_photoOf(old).isEmpty && _photoOf(Map<String, dynamic>.from(v)).isNotEmpty) old['photo'] = _photoOf(Map<String, dynamic>.from(v));
      }
      for (final path in ['clients', 'clientUsers', 'allowedClients', 'allowedClientsByUid']) {
        try { final snap = await FirebaseDatabase.instance.ref(path).get(); if (!snap.exists) continue; (snap.value as Map).forEach((k, val) { if (val is Map) mergeInto(cMap, k.toString(), Map<String, dynamic>.from(val)); }); } catch (_) {}
      }
      for (final path in ['nurses', 'nurseUsers', 'allowedNurses', 'allowedNursesByUid']) {
        try { final snap = await FirebaseDatabase.instance.ref(path).get(); if (!snap.exists) continue; (snap.value as Map).forEach((k, val) { if (val is Map) mergeInto(nMap, k.toString(), Map<String, dynamic>.from(val)); }); } catch (_) {}
      }
      Set<String> blocked = {}, deleted = {}, suspended = {};
      for (final p in ['blockedClients', 'blockedNurses']) { try { final s = await FirebaseDatabase.instance.ref(p).get(); if (s.exists) (s.value as Map).forEach((k, _) => blocked.add(k.toString())); } catch (_) {} }
      for (final p in ['deletedClients', 'deletedNurses']) { try { final s = await FirebaseDatabase.instance.ref(p).get(); if (s.exists) (s.value as Map).forEach((k, _) => deleted.add(k.toString())); } catch (_) {} }
      for (final p in ['suspendedClients', 'suspendedNurses']) { try { final s = await FirebaseDatabase.instance.ref(p).get(); if (s.exists) (s.value as Map).forEach((k, _) => suspended.add(k.toString())); } catch (_) {} }
      // Booking counts — best effort from RTDB bookings.
      final counts = <String, int>{};
      for (final path in ['bookings', 'ceoBookings']) {
        try {
          final snap = await FirebaseDatabase.instance.ref(path).get();
          if (!snap.exists || snap.value is! Map) continue;
          (snap.value as Map).forEach((_, val) {
            void countOne(Map m) {
              for (final k in ['clientId', 'clientUid', 'userId']) { final id = (m[k] ?? '').toString(); if (id.isNotEmpty) counts[id] = (counts[id] ?? 0) + 1; }
              for (final k in ['nurseId', 'nurseUid', 'selectedNurseId']) { final id = (m[k] ?? '').toString(); if (id.isNotEmpty) counts[id] = (counts[id] ?? 0) + 1; }
            }
            if (val is Map) {
              final m = Map<String, dynamic>.from(val);
              if (m.containsKey('clientId') || m.containsKey('nurseId') || m.containsKey('status')) countOne(m);
              else m.forEach((_, v2) { if (v2 is Map) countOne(Map<String, dynamic>.from(v2)); });
            }
          });
        } catch (_) {}
      }
      Map _norm(String id, Map v, String type) {
        final name = (v['fullName'] ?? v['name'] ?? v['displayName'] ?? v['clientName'] ?? v['nurseName'] ?? v['username'] ?? 'Unnamed').toString();
        String status = 'active';
        if (deleted.contains(id) || v['isDeleted'] == true) status = 'deleted';
        else if (blocked.contains(id) || v['isBlocked'] == true || v['isRestricted'] == true) status = 'blocked';
        else if (suspended.contains(id) || v['isSuspended'] == true || v['isTemporarySuspended'] == true) status = 'suspended';
        return {'id': id, 'uid': v['uid'] ?? id, 'type': type, 'name': name, 'photo': _photoOf(v), 'phone': (v['phone'] ?? v['phoneNumber'] ?? '').toString(), 'email': (v['email'] ?? '').toString(), 'trustScore': _toNum(v['trustScore'], 100), 'status': status, 'bookings': counts[id] ?? 0, 'raw': v};
      }
      final cList = cMap.entries.map((e) => _norm(e.key, e.value, 'client')).toList();
      final nList = nMap.entries.map((e) => _norm(e.key, e.value, 'nurse')).toList();
      List<Map> pen = [];
      try { final s = await FirebaseDatabase.instance.ref('allPenalties').get(); if (s.exists) (s.value as Map).forEach((k, val) { if (val is Map) pen.add({...Map<String, dynamic>.from(val), 'id': k}); }); } catch (_) {}
      pen.sort((a, b) => ((_toNum(b['createdAt'], 0)).compareTo(_toNum(a['createdAt'], 0))));
      final pc = <String, int>{};
      for (final p in pen) { final id = (p['personId'] ?? '').toString(); if (id.isNotEmpty) pc[id] = (pc[id] ?? 0) + 1; }
      if (!mounted) return;
      setState(() {
        clients = cList;
        nurses = nList;
        penalties = pen;
        _bookingCounts = counts;
        _penaltyCounts = pc;
        // Keep selection lively: refresh its photo / name / trust / status.
        if (selectedPerson != null) {
          final id = selectedPerson!['id'];
          final type = selectedPerson!['type'];
          final pool = type == 'client' ? cList : nList;
          final found = pool.where((p) => p['id'] == id).toList();
          if (found.isNotEmpty) selectedPerson = found.first;
        }
      });
    } finally {
      _loading = false;
    }
  }

  List<Map> get _allPeople => [...clients, ...nurses];

  List<Map> get _visiblePeople {
    var list = List<Map>.from(_allPeople);
    if (filter == 'client') list = list.where((p) => p['type'] == 'client').toList();
    if (filter == 'nurse') list = list.where((p) => p['type'] == 'nurse').toList();
    if (filter == 'blocked') list = list.where((p) => p['status'] == 'blocked').toList();
    if (filter == 'deleted') list = list.where((p) => p['status'] == 'deleted').toList();
    if (filter == 'suspended') list = list.where((p) => p['status'] == 'suspended').toList();
    if (filter == 'lowTrust') list = list.where((p) => (p['trustScore'] as num) < 60).toList();
    if (search.isNotEmpty) list = list.where((p) => '${p['name']} ${p['phone']} ${p['email']}'.toLowerCase().contains(search)).toList();
    list.sort((a, b) => (a['name'] as String).toLowerCase().compareTo((b['name'] as String).toLowerCase()));
    return list;
  }

  List<Map> get _visibleClients => _visiblePeople.where((p) => p['type'] == 'client').toList();
  List<Map> get _visibleNurses => _visiblePeople.where((p) => p['type'] == 'nurse').toList();

  String _penaltyDesc(String a) {
    switch (a) {
      case 'warn': return 'Warning — First offense — Legal';
      case 'decrease_trust': return '-10 to -50 Trust — Visible to all';
      case 'decrease_trust_20': return 'Trust -20 — Quick';
      case 'suspend_24h': return 'Suspend 24 hours — Temp';
      case 'suspend_7d': return 'Suspend 7 days';
      case 'suspend_30d': return 'Suspend 30 days — Serious';
      case 'block_temp': return 'Block until CEO unblocks — Appeal';
      case 'block_permanent': return 'Permanent block — Appeal possible — Serious';
      case 'fine': return 'Add 10-50% extra fee on next bookings';
      case 'require_approval': return 'All future bookings need CEO approval';
      case 'require_100_percent': return 'No 50% option — 100% advance only';
      case 'delete_account': return 'Full account deletion — Cannot login — All data removed — FINAL';
      default: return 'Select penalty';
    }
  }

  // ---------- APPLY / RESTORE — logic unchanged ----------
  Future<void> _applyPenalty() async {
    final person = selectedPerson;
    if (person == null) { _toast('Select a client or nurse'); return; }
    if (selectedPenalty.isEmpty) { _toast('Select penalty'); return; }
    final reason = _reasonCtrl.text.trim();
    if (reason.isEmpty) { _toast('Reason is REQUIRED — Legal protection'); return; }
    if (selectedPenalty == 'delete_account' && _deleteCtrl.text != 'DELETE') { _toast('Type DELETE exactly to confirm deletion'); return; }
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: Text('Apply ${selectedPenalty.toUpperCase()}?'), content: Text('Person: ${person['type'].toString().toUpperCase()} — ${person['name']}\nPenalty: ${selectedPenalty.toUpperCase()}\nReason: $reason\n\nThis will APPLY IMMEDIATELY!'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(context, true), child: const Text('APPLY'))]));
    if (confirm != true) return;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final penaltyId = 'PEN-${person['id']}-$now';
      final type = person['type'].toString();
      int trustDeduct = 0, suspendUntil = 0; bool isBlocked = false, isSuspended = false, isDeleted = false, canLogin = true, balanceFrozen = false, requiresApproval = false, require100 = false;
      int durationMs = 0;
      if (duration == '24h') durationMs = 24 * 60 * 60 * 1000;
      else if (duration == '7d') durationMs = 7 * 24 * 60 * 60 * 1000;
      else if (duration == '30d') durationMs = 30 * 24 * 60 * 60 * 1000;
      else if (duration == '90d') durationMs = 90 * 24 * 60 * 60 * 1000;
      if (selectedPenalty == 'decrease_trust') trustDeduct = int.tryParse(trustDecrease) ?? 20;
      else if (selectedPenalty == 'decrease_trust_20') trustDeduct = 20;
      else if (selectedPenalty == 'suspend_24h') { isSuspended = true; suspendUntil = now + 24 * 60 * 60 * 1000; }
      else if (selectedPenalty == 'suspend_7d') { isSuspended = true; suspendUntil = now + 7 * 24 * 60 * 60 * 1000; }
      else if (selectedPenalty == 'suspend_30d') { isSuspended = true; suspendUntil = now + 30 * 24 * 60 * 60 * 1000; }
      else if (selectedPenalty == 'block_temp') { isBlocked = true; suspendUntil = durationMs > 0 ? now + durationMs : 0; }
      else if (selectedPenalty == 'block_permanent') { isBlocked = true; suspendUntil = 0; }
      else if (selectedPenalty == 'fine') { /* fineAmount stored */ }
      else if (selectedPenalty == 'require_approval') requiresApproval = true;
      else if (selectedPenalty == 'require_100_percent') require100 = true;
      else if (selectedPenalty == 'delete_account') { isDeleted = true; isBlocked = true; canLogin = false; balanceFrozen = true; }
      final penaltyData = {'penaltyId': penaltyId, 'personId': person['id'], 'personType': type, 'personName': person['name'], 'personPhoto': person['photo'], 'personPhone': person['phone'], 'personEmail': person['email'], 'action': selectedPenalty, 'reason': reason, 'duration': duration, 'trustDeduct': trustDeduct, 'fineAmount': fineAmount, 'evidenceReviewed': evidenceReviewed, 'createdAt': now, 'createdAtStr': DateTime.now().toString(), 'ceoId': 'CEO', 'status': 'active', 'suspendUntil': suspendUntil, 'suspendUntilStr': suspendUntil != 0 ? DateTime.fromMillisecondsSinceEpoch(suspendUntil).toString() : (isBlocked && selectedPenalty == 'block_permanent' ? 'PERMANENT' : ''), 'isBlocked': isBlocked, 'isSuspended': isSuspended, 'isDeleted': isDeleted, 'canLogin': canLogin, 'balanceFrozen': balanceFrozen, 'requiresCEOApproval': requiresApproval, 'require100Percent': require100, 'appealPossible': true};
      final db = FirebaseDatabase.instance;
      await db.ref('ceoPenalties/$penaltyId').set(penaltyData);
      await db.ref('allPenalties/$penaltyId').set(penaltyData);
      if (type == 'client') await db.ref('clientPenalties/${person['id']}/$penaltyId').set(penaltyData);
      else await db.ref('nursePenalties/${person['id']}/$penaltyId').set(penaltyData);
      await db.ref('penaltiesByPerson/${person['id']}/$penaltyId').set(penaltyData);
      await db.ref('notifications/${person['id']}/$penaltyId').set({'type': 'penalty', 'title': 'CEO Penalty: ${selectedPenalty.toUpperCase()}', 'message': reason.length > 200 ? reason.substring(0, 200) : reason, 'penaltyId': penaltyId, 'action': selectedPenalty, 'createdAt': now, 'isRead': false});
      final base = type == 'client' ? 'clients' : 'nurses';
      final countSnap = await db.ref('$base/${person['id']}/penaltyCount').get();
      final count = ((_toNum(countSnap.value, 0)).toInt()) + 1;
      await db.ref('$base/${person['id']}').update({'isBlocked': isBlocked, 'isSuspended': isSuspended, 'suspendUntil': suspendUntil, 'lastPenalty': penaltyId, 'lastPenaltyType': selectedPenalty, 'lastPenaltyAt': now, 'penaltyCount': count, 'hasActivePenalty': true, 'requiresCEOApproval': requiresApproval, 'require100Percent': require100, if (fineAmount.isNotEmpty) 'fineAmount': fineAmount, if (fineAmount.isNotEmpty) 'extraFee': fineAmount, if (selectedPenalty == 'delete_account') 'isDeleted': true, if (selectedPenalty == 'delete_account') 'canLogin': false, if (selectedPenalty == 'delete_account') 'balanceFrozen': true});
      if (trustDeduct > 0) {
        await db.ref('$base/${person['id']}/trustScore').runTransaction((Object? cur) { final v = (cur as num?) ?? 100; return Transaction.success(((v - trustDeduct).clamp(0, 100))); }).catchError((_) {});
      }
      if (isBlocked) await db.ref(type == 'client' ? 'blockedClients/${person['id']}' : 'blockedNurses/${person['id']}').set({'personId': person['id'], 'name': person['name'], 'photo': person['photo'], 'reason': reason, 'penaltyId': penaltyId, 'createdAt': now, 'status': 'blocked'});
      if (isSuspended) await db.ref(type == 'client' ? 'suspendedClients/${person['id']}' : 'suspendedNurses/${person['id']}').set({'personId': person['id'], 'name': person['name'], 'photo': person['photo'], 'reason': reason, 'penaltyId': penaltyId, 'createdAt': now, 'suspendUntil': suspendUntil, 'status': 'suspended'});
      if (isDeleted) {
        await db.ref(type == 'client' ? 'deletedClients/${person['id']}' : 'deletedNurses/${person['id']}').set({'personId': person['id'], 'name': person['name'], 'photo': person['photo'], 'reason': reason, 'penaltyId': penaltyId, 'createdAt': now, 'status': 'deleted', 'canLogin': false, 'balanceFrozen': true, 'appealPossible': true});
        if (type == 'nurse') {
          await db.ref('onlineNurses/${person['id']}').remove().catchError((_) {});
          await db.ref('liveNurses/${person['id']}').remove().catchError((_) {});
          await db.ref('nursePresence/${person['id']}').set({'status': 'offline', 'isOnline': false, 'isDeleted': true, 'lastPenalty': penaltyId}).catchError((_) {});
        }
      }
      _toast('Penalty APPLIED — ${person['name']} $selectedPenalty');
      _reasonCtrl.clear(); _deleteCtrl.clear(); setState(() { selectedPenalty = ''; selectedPerson = null; duration = ''; trustDecrease = ''; fineAmount = ''; });
      _loadAll();
    } catch (e) { _toast('Apply failed: $e'); }
  }

  Future<void> _restoreAccount(Map person) async {
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Restore Account?'), content: Text('Restore ${person['name']}?\n\nRemoves from blocked/deleted + Trust reset to 100.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Restore'))]));
    if (confirm != true) return;
    final type = person['type'].toString(); final base = type == 'client' ? 'clients' : 'nurses'; final db = FirebaseDatabase.instance;
    await db.ref(type == 'client' ? 'blockedClients/${person['id']}' : 'blockedNurses/${person['id']}').remove().catchError((_) {});
    await db.ref(type == 'client' ? 'deletedClients/${person['id']}' : 'deletedNurses/${person['id']}').remove().catchError((_) {});
    await db.ref(type == 'client' ? 'suspendedClients/${person['id']}' : 'suspendedNurses/${person['id']}').remove().catchError((_) {});
    await db.ref('$base/${person['id']}').update({'isBlocked': false, 'isSuspended': false, 'isDeleted': false, 'suspendUntil': 0, 'canLogin': true, 'balanceFrozen': false, 'trustScore': 100, 'hasActivePenalty': false, 'restoredAt': DateTime.now().millisecondsSinceEpoch, 'restoredBy': 'CEO'});
    _toast('${person['name']} restored — Trust reset to 100');
    _loadAll();
  }

  // ---------- WIDGETS ----------
  Widget _statusChip(String s) => Chip(label: Text(s.toUpperCase(), style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white)), backgroundColor: _statusColor(s), padding: EdgeInsets.zero, visualDensity: VisualDensity.compact);

  Widget _personCard(Map p) {
    final isSel = selectedPerson?['id'] == p['id'] && selectedPerson?['type'] == p['type'];
    final status = (p['status'] ?? 'active').toString();
    final trust = (p['trustScore'] as num).toDouble();
    final penCount = _penaltyCounts[p['id']] ?? 0;
    final isNurse = p['type'] == 'nurse';
    return InkWell(
      onTap: () => setState(() { selectedPerson = p; selectedPenalty = ''; }),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: isSel ? const Color(0xFFC2185B).withOpacity(0.18) : const Color(0xFF1A1633),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: isSel ? const Color(0xFFC2185B) : Colors.white10),
        ),
        child: Row(children: [
          _avatar(p, 26),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(child: Text(p['name'], maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13))),
              const SizedBox(width: 6),
              _statusChip(status),
            ]),
            const SizedBox(height: 2),
            Text('${isNurse ? 'Nurse' : 'Client'} • ${p['phone'].toString().isEmpty ? 'No phone' : p['phone']} • ${penCount} penalt${penCount == 1 ? 'y' : 'ies'} • ${p['bookings']} bookings', style: const TextStyle(fontSize: 11, color: Colors.white60)),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(child: ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(value: (trust / 100).clamp(0, 1), minHeight: 5, backgroundColor: Colors.white12, valueColor: AlwaysStoppedAnimation(_trustColor(trust))))),
              const SizedBox(width: 8),
              Text('${trust.toInt()}/100', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: _trustColor(trust))),
            ]),
          ])),
          if (status == 'blocked' || status == 'deleted' || status == 'suspended')
            TextButton(onPressed: () => _restoreAccount(p), child: const Text('Restore', style: TextStyle(fontSize: 11, color: Colors.green))),
        ]),
      ),
    );
  }

  Widget _selectedHero() {
    final p = selectedPerson!;
    final trust = (p['trustScore'] as num).toDouble();
    final status = (p['status'] ?? 'active').toString();
    final penCount = _penaltyCounts[p['id']] ?? 0;
    final isNurse = p['type'] == 'nurse';
    final myPenalties = penalties.where((x) => x['personId'] == p['id']).toList();
    final last = myPenalties.isNotEmpty ? myPenalties.first : null;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: const Color(0xFF1A1633), borderRadius: BorderRadius.circular(18), border: Border.all(color: const Color(0xFFC2185B).withOpacity(0.4))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _avatar(p, 48),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p['name'], style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 20)),
            const SizedBox(height: 4),
            Wrap(spacing: 6, runSpacing: 4, children: [
              Chip(label: Text(isNurse ? 'NURSE' : 'CLIENT', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold)), backgroundColor: isNurse ? Colors.purple.withOpacity(0.3) : Colors.blue.withOpacity(0.3), padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
              _statusChip(status),
              Chip(label: Text('Trust ${trust.toInt()}/100', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold)), backgroundColor: _trustColor(trust).withOpacity(0.2), padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
              Chip(label: Text('$penCount penalt${penCount == 1 ? 'y' : 'ies'}', style: const TextStyle(fontSize: 10)), backgroundColor: Colors.white10, padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
              Chip(label: Text('${p['bookings']} bookings', style: const TextStyle(fontSize: 10)), backgroundColor: Colors.white10, padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
            ]),
            const SizedBox(height: 6),
            if ((p['phone'] ?? '').toString().isNotEmpty)
              GestureDetector(onTap: () => _callPhone(p['phone']), child: Text('📞 ${p['phone']}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.green))),
            if ((p['email'] ?? '').toString().isNotEmpty)
              Text('✉️ ${p['email']}', style: const TextStyle(fontSize: 12, color: Colors.white70)),
            if (last != null)
              Padding(padding: const EdgeInsets.only(top: 4), child: Text('Last: ${last['action']} • ${_formatDate(last['createdAt'])}', style: const TextStyle(fontSize: 11, color: Colors.white60))),
          ])),
          IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => selectedPerson = null)),
        ]),
        const SizedBox(height: 10),
        ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(value: (trust / 100).clamp(0, 1), minHeight: 6, backgroundColor: Colors.white12, valueColor: AlwaysStoppedAnimation(_trustColor(trust)))),
        if (status == 'blocked' || status == 'deleted' || status == 'suspended') ...[
          const SizedBox(height: 10),
          SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: () => _restoreAccount(p), icon: const Icon(Icons.restore, size: 18), label: const Text('Restore Account — Trust back to 100'), style: ElevatedButton.styleFrom(backgroundColor: Colors.green))),
        ],
      ]),
    );
  }

  Widget _penaltyForm() {
    final p = selectedPerson!;
    final penaltyActions = [
      {'key': 'warn', 'label': 'Warn', 'sub': 'First offense', 'icon': Icons.warning_amber},
      {'key': 'decrease_trust', 'label': 'Decrease Trust', 'sub': '-10 to -50', 'icon': Icons.trending_down},
      {'key': 'decrease_trust_20', 'label': 'Trust -20', 'sub': 'Quick', 'icon': Icons.trending_down},
      {'key': 'suspend_24h', 'label': 'Suspend 24H', 'sub': 'Temp', 'icon': Icons.pause_circle},
      {'key': 'suspend_7d', 'label': 'Suspend 7 Days', 'sub': 'Temp', 'icon': Icons.pause_circle},
      {'key': 'suspend_30d', 'label': 'Suspend 30 Days', 'sub': 'Serious', 'icon': Icons.pause_circle},
      {'key': 'block_temp', 'label': 'Block Temporary', 'sub': 'Until CEO unblocks', 'icon': Icons.block},
      {'key': 'block_permanent', 'label': 'Block Permanent', 'sub': 'Appeal possible', 'icon': Icons.block},
      {'key': 'fine', 'label': 'Fine', 'sub': 'Extra fee', 'icon': Icons.attach_money},
      {'key': 'require_approval', 'label': 'Require Approval', 'sub': 'CEO approval', 'icon': Icons.lock},
      {'key': 'require_100_percent', 'label': '100% Advance', 'sub': 'No 50% option', 'icon': Icons.credit_card},
      {'key': 'delete_account', 'label': 'DELETE ACCOUNT', 'sub': 'FINAL', 'icon': Icons.delete_forever},
    ];
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: const Color(0xFF1A1633), borderRadius: BorderRadius.circular(18)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          _avatar(p, 20),
          const SizedBox(width: 8),
          Expanded(child: Text('Penalize ${p['name']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15))),
        ]),
        const SizedBox(height: 12),
        GridView.builder(shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, childAspectRatio: 1.05, crossAxisSpacing: 8, mainAxisSpacing: 8), itemCount: penaltyActions.length, itemBuilder: (_, i) {
          final a = penaltyActions[i]; final isSel = selectedPenalty == a['key'];
          final isDelete = a['key'] == 'delete_account';
          return InkWell(
            onTap: () => setState(() => selectedPenalty = a['key'] as String),
            child: Container(padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: isSel ? const Color(0xFFC2185B).withOpacity(0.2) : Colors.black26, borderRadius: BorderRadius.circular(12), border: Border.all(color: isSel ? const Color(0xFFC2185B) : isDelete ? Colors.red.withOpacity(0.5) : Colors.white10)), child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [Icon(a['icon'] as IconData, size: 22, color: isDelete ? Colors.red : Colors.white), const SizedBox(height: 4), Text(a['label'] as String, textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)), Text(a['sub'] as String, textAlign: TextAlign.center, style: const TextStyle(fontSize: 9, color: Colors.white60))])),
          );
        }),
        if (selectedPenalty.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text('Selected: ${selectedPenalty.toUpperCase()}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFFFCD34D))),
          Text(_penaltyDesc(selectedPenalty), style: const TextStyle(fontSize: 11, color: Colors.white60)),
          const SizedBox(height: 10),
          const Text('Reason — Required', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          TextField(controller: _reasonCtrl, maxLines: 3, decoration: const InputDecoration(hintText: 'Type detailed reason...', border: OutlineInputBorder())),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: DropdownButton<String>(value: duration.isEmpty ? null : duration, hint: const Text('Duration'), isExpanded: true, items: const [DropdownMenuItem(value: '24h', child: Text('24 Hours')), DropdownMenuItem(value: '7d', child: Text('7 Days')), DropdownMenuItem(value: '30d', child: Text('30 Days')), DropdownMenuItem(value: '90d', child: Text('90 Days')), DropdownMenuItem(value: 'permanent', child: Text('Permanent')), DropdownMenuItem(value: 'until_appeal', child: Text('Until Appeal'))], onChanged: (v) => setState(() => duration = v ?? ''))),
            const SizedBox(width: 8),
            Expanded(child: DropdownButton<String>(value: trustDecrease.isEmpty ? null : trustDecrease, hint: const Text('Trust Decrease'), isExpanded: true, items: const [DropdownMenuItem(value: '10', child: Text('-10')), DropdownMenuItem(value: '20', child: Text('-20')), DropdownMenuItem(value: '30', child: Text('-30')), DropdownMenuItem(value: '50', child: Text('-50')), DropdownMenuItem(value: '100', child: Text('-100 → 0'))], onChanged: (v) => setState(() => trustDecrease = v ?? ''))),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: DropdownButton<String>(value: fineAmount.isEmpty ? null : fineAmount, hint: const Text('Fine / Extra Fee'), isExpanded: true, items: const [DropdownMenuItem(value: '10%', child: Text('10% Extra Fee')), DropdownMenuItem(value: '20%', child: Text('20% Extra Fee')), DropdownMenuItem(value: '30%', child: Text('30% Extra Fee')), DropdownMenuItem(value: '50%', child: Text('50% Extra Fee')), DropdownMenuItem(value: '100%', child: Text('100% Extra Fee')), DropdownMenuItem(value: 'GHS100', child: Text('GHS 100 Fine')), DropdownMenuItem(value: 'GHS500', child: Text('GHS 500 Fine'))], onChanged: (v) => setState(() => fineAmount = v ?? ''))),
            const SizedBox(width: 8),
            Expanded(child: DropdownButton<String>(value: evidenceReviewed, isExpanded: true, items: const [DropdownMenuItem(value: 'yes', child: Text('Evidence: Yes')), DropdownMenuItem(value: 'partial', child: Text('Evidence: Partial')), DropdownMenuItem(value: 'no', child: Text('Evidence: No'))], onChanged: (v) => setState(() => evidenceReviewed = v ?? 'yes'))),
          ]),
          if (selectedPenalty == 'delete_account') Container(margin: const EdgeInsets.only(top: 12), padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.red.withOpacity(0.1), border: Border.all(color: Colors.red.withOpacity(0.3)), borderRadius: BorderRadius.circular(12)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('DELETE ACCOUNT — FINAL', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.red, fontSize: 13)),
            Text('This will delete ${p['name']} permanently. Cannot login. Balance frozen. Bookings kept for legal. Can appeal. CEO can restore if appeal approved.\n\nType DELETE to confirm:', style: const TextStyle(fontSize: 11, color: Color(0xFFFCA5A5))),
            const SizedBox(height: 8),
            TextField(controller: _deleteCtrl, decoration: const InputDecoration(hintText: 'Type DELETE exactly', border: OutlineInputBorder())),
          ])),
          const SizedBox(height: 14),
          Row(children: [Expanded(child: ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.red, padding: const EdgeInsets.symmetric(vertical: 14)), onPressed: _applyPenalty, child: const Text('Apply Penalty', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)))), const SizedBox(width: 8), Expanded(child: OutlinedButton(onPressed: () => setState(() { selectedPerson = null; selectedPenalty = ''; }), child: const Text('Cancel')))]),
        ],
      ]),
    );
  }

  Widget _historyList() {
    final history = selectedPerson == null ? penalties : penalties.where((p) => p['personId'] == selectedPerson!['id']).toList();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: const Color(0xFF1A1633), borderRadius: BorderRadius.circular(18)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [Text(selectedPerson == null ? 'Penalty History — All' : 'Penalty History — ${selectedPerson!['name']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)), const Spacer(), Chip(label: Text('${history.length} penalties', style: const TextStyle(fontSize: 10)))]),
        const SizedBox(height: 8),
        if (history.isEmpty) const Center(child: Padding(padding: EdgeInsets.all(12), child: Text('No penalties yet.', style: TextStyle(color: Colors.white60, fontSize: 12)))),
        ...history.map((p) {
          final personMap = {'name': (p['personName'] ?? '').toString(), 'photo': (p['personPhoto'] ?? '').toString()};
          return ListTile(
            leading: _avatar(personMap, 20),
            title: Text('${p['personName']} — ${p['action']}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
            subtitle: Text('${p['reason']} • ${_formatDate(p['createdAt'])}', style: const TextStyle(fontSize: 11, color: Colors.white60)),
            trailing: Chip(label: Text((p['status'] ?? 'active').toString(), style: const TextStyle(fontSize: 10))),
          );
        }).toList(),
      ]),
    );
  }

  Widget _stat(String label, String value, String filterValue) {
    final sel = filter == filterValue;
    return GestureDetector(
      onTap: () => setState(() => filter = sel ? 'all' : filterValue),
      child: Container(width: 150, padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: sel ? const Color(0xFFC2185B).withOpacity(0.25) : const Color(0xFF1A1633), borderRadius: BorderRadius.circular(14), border: Border.all(color: sel ? const Color(0xFFC2185B) : Colors.transparent)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(label, style: const TextStyle(color: Colors.white60, fontSize: 11)), const SizedBox(height: 2), Text(value, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 20))])),
    );
  }

  Widget _filterChip(String label, String value) {
    final sel = filter == value;
    return GestureDetector(
      onTap: () => setState(() => filter = value),
      child: Container(margin: const EdgeInsets.only(right: 8), padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), decoration: BoxDecoration(color: sel ? const Color(0xFFC2185B) : Colors.transparent, borderRadius: BorderRadius.circular(20), border: Border.all(color: Colors.white54)), child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))),
    );
  }

  Widget _peoplePane() {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('Clients', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)), const SizedBox(height: 8), ..._visibleClients.map(_personCard).toList(), if (_visibleClients.isEmpty) const Text('No clients match.', style: TextStyle(color: Colors.white60, fontSize: 12))])),
      ]),
      const SizedBox(height: 16),
      Row(children: [const Text('Nurses', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13))]),
      const SizedBox(height: 8),
      ..._visibleNurses.map(_personCard).toList(),
      if (_visibleNurses.isEmpty) const Text('No nurses match.', style: TextStyle(color: Colors.white60, fontSize: 12)),
    ]);
  }

  Widget _detailPane() {
    return Column(children: [
      if (selectedPerson != null) ...[_selectedHero(), const SizedBox(height: 12), _penaltyForm(), const SizedBox(height: 12)],
      _historyList(),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final blocked = clients.where((p) => p['status'] == 'blocked').length + nurses.where((p) => p['status'] == 'blocked').length;
    final deleted = clients.where((p) => p['status'] == 'deleted').length + nurses.where((p) => p['status'] == 'deleted').length;
    final lowTrust = clients.where((p) => (p['trustScore'] as num) < 60).length + nurses.where((p) => (p['trustScore'] as num) < 60).length;
    final suspended = clients.where((p) => p['status'] == 'suspended').length + nurses.where((p) => p['status'] == 'suspended').length;
    return Scaffold(
      backgroundColor: const Color(0xFF0E0A1C),
      appBar: AppBar(title: const Text('CEO Penalize', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)), backgroundColor: const Color(0xFF1A1633), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: _loadAll, tooltip: 'Refresh'), IconButton(icon: const Icon(Icons.volume_up), onPressed: () => Navigator.pushNamed(context, '/sound-settings'))]),
      body: LayoutBuilder(builder: (ctx, c) {
        final wide = c.maxWidth >= 900;
        final header = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [
            _stat('Total Clients', '${clients.length}', 'client'), const SizedBox(width: 8),
            _stat('Total Nurses', '${nurses.length}', 'nurse'), const SizedBox(width: 8),
            _stat('Total Penalties', '${penalties.length}', 'all'), const SizedBox(width: 8),
            _stat('Blocked', '$blocked', 'blocked'), const SizedBox(width: 8),
            _stat('Deleted', '$deleted', 'deleted'), const SizedBox(width: 8),
            _stat('Low Trust', '$lowTrust', 'lowTrust'), const SizedBox(width: 8),
            _stat('Suspended', '$suspended', 'suspended'),
          ])),
          const SizedBox(height: 12),
          TextField(controller: _searchCtrl, decoration: const InputDecoration(hintText: 'Search name / phone / email', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8), prefixIcon: Icon(Icons.search)), onChanged: (v) => setState(() => search = v.toLowerCase().trim())),
          const SizedBox(height: 10),
          SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [_filterChip('All', 'all'), _filterChip('Clients', 'client'), _filterChip('Nurses', 'nurse'), _filterChip('Blocked', 'blocked'), _filterChip('Deleted', 'deleted'), _filterChip('Suspended', 'suspended'), _filterChip('Low Trust', 'lowTrust')])),
          const SizedBox(height: 12),
        ]);
        if (wide) {
          return Padding(
            padding: const EdgeInsets.all(14),
            child: Column(children: [
              header,
              Expanded(child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 380, child: SingleChildScrollView(child: _peoplePane())),
                const SizedBox(width: 14),
                Expanded(child: SingleChildScrollView(child: _detailPane())),
              ])),
            ]),
          );
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.all(14),
          child: Column(children: [header, _peoplePane(), const SizedBox(height: 16), _detailPane()]),
        );
      }),
    );
  }
}
