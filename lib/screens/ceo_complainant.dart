import 'dart:async';
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:url_launcher/url_launcher.dart';

/// CEO Complainant - Flutter version of ceo-complainant.html
/// - Loads: allComplaints + clientComplaints + nurseComplaints + ceoComplaints, dedupe by key (first wins), sorted createdAt desc, refresh every 20s — same as HTML loadComplaints()
/// - normalizeComplaint: id, complaintId (complaintId ?? id), bookingId, clientName (Client), clientPhone, nurseName (Nurse), nurseId, service (Nursing Care), amount, complaintType (other), complaintText, status (pending), from (from ?? type includes client ? client : nurse), type, createdAt (createdAt ?? time), evidenceCount (evidenceCount ?? evidenceFiles.length), evidenceFiles, hasAudio, hasVideo, audioUrl, videoUrl
/// - Stats: Total, Client (from client OR type includes client_complaint), Nurse (from nurse OR type includes nurse_complaint), Pending, Resolved — "{total} Complaints | {client} Client→Nurse | {nurse} Nurse→Client" — same as HTML updateStats()
/// - Render: search (clientName + nurseName + bookingId + complaintType + complaintText) + 3 columns/tabs: Client (👤 Client → Nurse), Nurse (👩‍⚕️ Nurse → Client), All — same as HTML renderComplaints/renderColumn()
///   Card: badge 👤 Client → Nurse / 👩‍⚕️ Nurse → Client, badge status pending/resolved, badge 📎 evidenceCount, 🎤 Audio, 🎥 Video, "{client} complains about {nurse}" / "{nurse} complains about {client}", 📋 bookingId (first 12) • complaintType • complaintText (first 80), time
/// - View Complaint (modal): avatar, "{client} → {nurse}" / "{nurse} → {client}", complaintId • time, Type, Text, Evidence: Audio (audio player link), Video (video link), Files (name/type, image thumb, 👁️ View) — same as HTML viewComplaint()
/// - CEO Feedback Actionment — same as HTML ceoFeedbackAction / ceoFeedbackActionFull():
///   Fields: Victim (nurse/client dropdown), Punishment Type, Extra (Trust % / Deduct Rating Points / Days — shown when type includes trust/fine/suspend), CEO Message (textarea), CEO Voice (Record/Stop — MediaRecorder audio/webm in HTML; Flutter: record via device recorder — here: voice note via "Record Voice" uses audioplayers/record plugin if added, stored as base64 in HTML; Flutter stores voiceUrl placeholder + hasVoice flag, same DB shape)
///   Validate: victim required, punishment required, if no message AND no voice -> confirm "Feedback Action without message?"
///   Confirm: "⚖️ CONFIRM REVIEWMENT\n\nVictim: {TYPE} — {name}\nFeedback Actionment: {TYPE}\nExtra: {extra}\n\nMessage: {first 100}...\n\nThis will APPLY IMMEDIATELY on system! Restrict Accessed cannot book, suspended cannot go online."
///   punishmentId = "REVIEW-{complaintId}-{now}"
///   Effects (same as HTML): warning -> trustDeduct 5 ; decrease_trust -> trustDeduct parse(extra) ?? 20 ; suspend* -> isTemporarySuspended true, days 1/3/7/30 or parse(extra) ?? 3, suspendUntil = now + days*24h, trustDeduct 10, canBook false ; block* -> isRestricted true, isTemporarySuspended true, suspendUntil = block_permanent ? 0 : now+30d, trustDeduct 30, canBook false ; ban_booking -> canBook false, trustDeduct 15 ; fine_deduct -> trustDeduct 10 ; (guidance / reduce_rating / resolve_no_punish -> no block, trustDeduct 0)
///   punishmentData: {punishmentId, complaintId, action, victimType, victimId, victimName, victimPhone, victimEmail, ceoMessage, hasVoice, voiceUrl, extraValue, createdAt, createdAtStr, complaintDetails, evidenceReviewed true, applied true, status active, isRead false, isListened false, ceoId CEO, immediateEffect true, suspendUntil, suspendUntilStr (or PERMANENT), trustDeduct, isRestricted, isTemporarySuspended, canBook}
///   Victim keys: [victimId, victimEmail, victimEmailKey (lower, .#$@[] -> _), victimPhoneKey (digits last 9), victimPhone] filter len>2, dedupe
///   For each key: set ceoPunishments/{key}/{punishmentId} + userPunishments + nursePunishments + clientPunishments + punishments/{key}/{punishmentId} + notifications/{key}/{punishmentId} {type punishment, title "⚖️ CEO Feedback Actionment: {TYPE}", message first 200, fullMessage, punishmentId, complaintId, victimType, action, hasVoice, createdAt, isRead false, immediateEffect true, suspendUntil, isRestricted}
///   Main: allPunishments/{punishmentId} + punishmentsByComplaint/{complaintId}/{punishmentId} + ceoActions/{punishmentId} + punishmentsByEmail/{emailKey}/{punishmentId} + punishmentsByPhone/{phoneKey}/{punishmentId}
///   Victim record — nurse: nurses/{victimId} {isRestricted, isTemporarySuspended, suspendUntil, suspendUntilStr, canBeBooked canBook, canGoOnline !(restricted||suspended), isOnline/online false if blocked/suspended, lastPunishment, lastPunishmentType, lastPunishmentAt, punishmentCount +1, hasActivePunishment true} + if blocked/suspended: remove onlineNurses + liveNurses, nursePresence/{id} {status offline, isOnline false, isRestricted, isTemporarySuspended, suspendUntil, lastPunishment}, nurseLocations/{id} {isOnline false, isRestricted, isTemporarySuspended} + trustScore transaction max(0, 100-trustDeduct) + rating transaction max(1, 5-trustDeduct/20)
///   Victim record — client: clients/{victimId} {isRestricted, isTemporarySuspended, suspendUntil, suspendUntilStr, canBook, canBookNurse canBook, lastPunishment, lastPunishmentType, lastPunishmentAt, punishmentCount +1, hasActivePunishment true} + fallback allowedClients/{emailKey} + clientsByEmail/{emailKey} same fields
///   + mark complaint resolved in allComplaints + clientComplaints + nurseComplaints + ceoComplaints {status resolved, resolvedAt, punishmentId} (HTML did not explicitly mark resolved — this keeps Pending/Resolved stats truthful; same complaintId)
/// - Live: allComplaints + clientComplaints + nurseComplaints + ceoComplaints onChildAdded within 60s -> toast "🚨 NEW Complaint LIVE" + reload — same as HTML attachLiveComplaints()
/// - NO alert buttons — only Sound Settings.

class CEOComplainantScreen extends StatefulWidget {
  const CEOComplainantScreen({super.key});
  @override
  State<CEOComplainantScreen> createState() => _CEOComplainantScreenState();
}

class _CEOComplainantScreenState extends State<CEOComplainantScreen> {
  List<Map> allComplaints = [];
  String search = '';
  String tab = 'all'; // all / client / nurse
  Timer? _timer;
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadComplaints();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) => _loadComplaints());
  }

  @override
  void dispose() { _timer?.cancel(); super.dispose(); }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  // ============ SANCTIONS — arranged structure (one place defines every sanction) ============
  // Each sanction: id, label, what it does (effect), default days. The dialog, the preview,
  // the DB write and the nurse-record update ALL read from this list — no copy-paste effects.
  // Sanction record shape (saved under sanctions/ + sanctionsByNurse/ + sanctionsByComplaint/):
  // {sanctionId, complaintId, nurseId, nurseName, nursePhoto, nursePhone, nurseEmail,
  //  type, label, durationDays, reason, ceoMessage, status: active|lifted, createdAt,
  //  effects: {trustDeduct, isRestricted, isSuspended, suspendUntil, canBook, canGoOnline}}
  static const List<Map<String, dynamic>> sanctionTypes = [
    {'id': 'warning', 'label': '⚠️ Warning — Yellow card, no block', 'trustDeduct': 5, 'isRestricted': false, 'isSuspended': false, 'canBook': true, 'canGoOnline': true, 'days': 0},
    {'id': 'decrease_trust', 'label': '📉 Deduct Trust Score (enter %)', 'trustDeduct': 20, 'isRestricted': false, 'isSuspended': false, 'canBook': true, 'canGoOnline': true, 'days': 0},
    {'id': 'reduce_rating', 'label': '⭐ Reduce Rating', 'trustDeduct': 10, 'isRestricted': false, 'isSuspended': false, 'canBook': true, 'canGoOnline': true, 'days': 0},
    {'id': 'suspend_1day', 'label': '⏸️ Suspend 1 Day — Cannot go online / be booked', 'trustDeduct': 10, 'isRestricted': false, 'isSuspended': true, 'canBook': false, 'canGoOnline': false, 'days': 1},
    {'id': 'suspend_3days', 'label': '⏸️ Suspend 3 Days', 'trustDeduct': 10, 'isRestricted': false, 'isSuspended': true, 'canBook': false, 'canGoOnline': false, 'days': 3},
    {'id': 'suspend_7days', 'label': '⏸️ Suspend 7 Days', 'trustDeduct': 10, 'isRestricted': false, 'isSuspended': true, 'canBook': false, 'canGoOnline': false, 'days': 7},
    {'id': 'suspend_30days', 'label': '⏸️ Suspend 30 Days', 'trustDeduct': 10, 'isRestricted': false, 'isSuspended': true, 'canBook': false, 'canGoOnline': false, 'days': 30},
    {'id': 'block_temporary', 'label': '🚫 Restrict Access 30 Days — Must appeal', 'trustDeduct': 30, 'isRestricted': true, 'isSuspended': true, 'canBook': false, 'canGoOnline': false, 'days': 30},
    {'id': 'block_permanent', 'label': '🚫 Restrict Access Permanent — Banned forever', 'trustDeduct': 30, 'isRestricted': true, 'isSuspended': true, 'canBook': false, 'canGoOnline': false, 'days': 0},
    {'id': 'ban_booking', 'label': '🚫 Ban Booking — Cannot take new jobs', 'trustDeduct': 15, 'isRestricted': false, 'isSuspended': false, 'canBook': false, 'canGoOnline': true, 'days': 0},
    {'id': 'resolve_no_punish', 'label': '✅ Resolve — No sanction, just advice', 'trustDeduct': 0, 'isRestricted': false, 'isSuspended': false, 'canBook': true, 'canGoOnline': true, 'days': 0},
  ];

  Map<String, dynamic> _sanctionDef(String id) => sanctionTypes.firstWhere((s) => s['id'] == id, orElse: () => sanctionTypes.first);

  String _sanctionEffectText(Map<String, dynamic> def, int days) {
    final parts = <String>[];
    if ((def['trustDeduct'] as int) > 0) parts.add('Trust -${def['trustDeduct']}');
    if (def['isSuspended'] == true) parts.add(days > 0 ? 'Suspended $days day(s)' : 'Suspended');
    if (def['isRestricted'] == true) parts.add(def['id'] == 'block_permanent' ? 'Restricted PERMANENT' : 'Restricted');
    if (def['canBook'] == false) parts.add('Cannot be booked');
    if (def['canGoOnline'] == false) parts.add('Cannot go online');
    return parts.isEmpty ? 'No block — advice only' : parts.join(' • ');
  }

  Future<List<Map>> _loadSanctionsForNurse(String nurseId) async {
    if (nurseId.isEmpty) return [];
    final Map<String, Map> byId = {};
    for (final path in ['sanctionsByNurse/$nurseId', 'nursePunishments/$nurseId', 'punishments/$nurseId']) {
      try {
        final snap = await FirebaseDatabase.instance.ref(path).get();
        if (!snap.exists || snap.value is! Map) continue;
        (snap.value as Map).forEach((k, v) { if (v is Map) byId[k.toString()] = Map<String, dynamic>.from(v); });
      } catch (_) {}
    }
    final list = byId.values.toList()..sort((a, b) => ((b['createdAt'] ?? 0) as num).compareTo((a['createdAt'] ?? 0) as num));
    return list;
  }

  Future<void> _liftSanction(Map c, Map s) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('Lift sanction?'), content: Text('Lift "${s['label'] ?? s['action'] ?? s['type']}" for ${s['nurseName'] ?? c['nurseName']}?\nShe will be able to go online / be booked again.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Lift'))]));
    if (ok != true) return;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final nurseId = (s['nurseId'] ?? s['victimId'] ?? c['nurseId']).toString();
      final sid = (s['sanctionId'] ?? s['punishmentId'] ?? s['id']).toString();
      final db = FirebaseDatabase.instance;
      for (final path in ['sanctions/$sid', 'sanctionsByNurse/$nurseId/$sid', 'sanctionsByComplaint/${c['complaintId'] ?? c['id']}/$sid']) {
        await db.ref(path).update({'status': 'lifted', 'liftedAt': now}).catchError((_) {});
      }
      await db.ref('nurses/$nurseId').update({'isRestricted': false, 'isTemporarySuspended': false, 'suspendUntil': 0, 'suspendUntilStr': '', 'canBeBooked': true, 'canGoOnline': true, 'hasActivePunishment': false, 'lastSanctionLiftedAt': now}).catchError((_) {});
      _toast('✅ Sanction lifted');
      _loadComplaints();
    } catch (e) { _toast('Lift failed: $e'); }
  }

  Map _normalize(String id, Map v) { final rn = v['reportedNurse'] is Map ? Map<String, dynamic>.from(v['reportedNurse'] as Map) : <String, dynamic>{}; return {'id': id, 'complaintId': v['complaintId'] ?? id, 'bookingId': v['bookingId'] ?? '', 'clientName': v['clientName'] ?? 'Client', 'clientPhone': v['clientPhone'] ?? '', 'clientId': v['clientId'] ?? v['clientUid'] ?? '', 'clientEmail': v['clientEmail'] ?? '', 'nurseName': v['nurseName'] ?? rn['name'] ?? 'Nurse', 'nurseId': v['nurseId'] ?? v['nurseUid'] ?? rn['id'] ?? '', 'nurseEmail': v['nurseEmail'] ?? rn['email'] ?? '', 'nursePhone': v['nursePhone'] ?? rn['phone'] ?? '', 'nursePhoto': v['nursePhoto'] ?? rn['photo'] ?? '', 'nurseSpecialty': v['nurseSpecialty'] ?? rn['specialty'] ?? '', 'reportedNurse': rn, 'service': v['service'] ?? 'Nursing Care', 'amount': v['amount'] ?? 0, 'complaintType': v['complaintType'] ?? 'other', 'complaintText': v['complaintText'] ?? '', 'status': v['status'] ?? 'pending', 'from': v['from'] ?? ((v['type'] ?? '').toString().contains('client') ? 'client' : 'nurse'), 'type': v['type'] ?? '', 'createdAt': v['createdAt'] ?? v['time'] ?? DateTime.now().millisecondsSinceEpoch, 'evidenceCount': v['evidenceCount'] ?? ((v['evidenceFiles'] as List?)?.length ?? 0), 'evidenceFiles': v['evidenceFiles'] ?? [], 'hasAudio': v['hasAudio'] ?? false, 'hasVideo': v['hasVideo'] ?? false, 'audioUrl': v['audioUrl'] ?? '', 'videoUrl': v['videoUrl'] ?? '', 'raw': v}; }

  Future<void> _loadComplaints() async {
    Map<String, Map> map = {};
    for (final path in ['allComplaints', 'clientComplaints', 'nurseComplaints', 'ceoComplaints']) {
      try {
        final snap = await FirebaseDatabase.instance.ref(path).get();
        if (!snap.exists) continue;
        (snap.value as Map).forEach((k, val) { if (val is Map && !map.containsKey(k)) map[k] = Map<String, dynamic>.from(val); });
      } catch (_) {}
    }
    final list = map.entries.map((e) => _normalize(e.key.toString(), e.value)).toList();
    // ENRICH: old complaints saved before photo/phone were stored — fetch the reported nurse's record so CEO still gets full details.
    for (final c in list) {
      final nid = (c['nurseId'] ?? '').toString();
      if (nid.isEmpty) continue;
      if ((c['nursePhoto'] ?? '').toString().isNotEmpty && (c['nursePhone'] ?? '').toString().isNotEmpty) continue;
      for (final path in ['nurses/$nid', 'onlineNurses/$nid', 'nurse_registrations/$nid']) {
        try {
          final snap = await FirebaseDatabase.instance.ref(path).get();
          if (!snap.exists || snap.value is! Map) continue;
          final m = Map<String, dynamic>.from(snap.value as Map);
          if ((c['nursePhoto'] ?? '').toString().isEmpty) c['nursePhoto'] = (m['photo'] ?? m['photoUrl'] ?? m['profilePhoto'] ?? m['profilePic'] ?? m['image'] ?? m['imageUrl'] ?? m['nursePhoto'] ?? '').toString();
          if ((c['nursePhone'] ?? '').toString().isEmpty) c['nursePhone'] = (m['phone'] ?? m['phoneNumber'] ?? m['nursePhone'] ?? m['mobile'] ?? '').toString();
          if ((c['nurseEmail'] ?? '').toString().isEmpty) c['nurseEmail'] = (m['email'] ?? m['nurseEmail'] ?? '').toString();
          if ((c['nurseSpecialty'] ?? '').toString().isEmpty) c['nurseSpecialty'] = (m['specialty'] ?? m['service'] ?? m['serviceType'] ?? '').toString();
          if ((c['nurseName'] ?? 'Nurse') == 'Nurse') c['nurseName'] = (m['name'] ?? m['nurseName'] ?? m['fullName'] ?? 'Nurse').toString();
        } catch (_) {}
      }
    }
    list.sort((a, b) => ((b['createdAt'] ?? 0) as num).compareTo((a['createdAt'] ?? 0) as num));
    setState(() => allComplaints = list);
    _attachLive();
  }

  void _attachLive() {
    for (final path in ['allComplaints', 'clientComplaints', 'nurseComplaints', 'ceoComplaints']) {
      FirebaseDatabase.instance.ref(path).onChildAdded.listen((e) {
        if (!e.snapshot.exists) return;
        final v = Map<String, dynamic>.from(e.snapshot.value as Map);
        if (DateTime.now().millisecondsSinceEpoch - ((v['createdAt'] ?? v['time'] ?? 0) as num) < 60000) { _toast('🚨 NEW Complaint LIVE'); _loadComplaints(); }
      });
    }
  }

  bool _isClient(Map c) => c['from'] == 'client' || (c['type'] ?? '').toString().contains('client_complaint') || (c['type'] ?? '').toString().contains('client');
  List<Map> get filtered {
    var list = List<Map>.from(allComplaints);
    if (search.isNotEmpty) list = list.where((c) => '${c['clientName']} ${c['nurseName']} ${c['bookingId']} ${c['complaintType']} ${c['complaintText']}'.toLowerCase().contains(search)).toList();
    if (tab == 'client') list = list.where((c) => _isClient(c)).toList();
    if (tab == 'nurse') list = list.where((c) => !_isClient(c)).toList();
    return list;
  }

  String _formatTime(dynamic t) => t == null ? '' : DateTime.fromMillisecondsSinceEpoch((t as num).toInt()).toString();

  Future<void> _viewComplaint(Map c) async {
    final sanctions = await _loadSanctionsForNurse((c['nurseId'] ?? '').toString());
    final isClient = _isClient(c);
    showDialog(context: context, builder: (_) => AlertDialog(
      title: Text(isClient ? '👤 ${c['clientName']} → 👩‍⚕️ ${c['nurseName']}' : '👩‍⚕️ ${c['nurseName']} → 👤 ${c['clientName']}'),
      content: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${c['complaintId']} • ${_formatTime(c['createdAt'])}', style: const TextStyle(fontSize: 11, color: Colors.white60)),
        const SizedBox(height: 10),
        // ---- REPORTED NURSE — full details CEO asked for ----
        Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.red.withOpacity(0.12), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.red.withOpacity(0.4))), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('👩‍⚕️ REPORTED NURSE', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
          const SizedBox(height: 8),
          Row(children: [
            (c['nursePhoto'] ?? '').toString().isNotEmpty ? CircleAvatar(radius: 32, backgroundImage: NetworkImage(c['nursePhoto'])) : CircleAvatar(radius: 32, backgroundColor: Colors.purple, child: Text((c['nurseName'] ?? 'N').toString().isNotEmpty ? (c['nurseName'] as String)[0].toUpperCase() : 'N', style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold))),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(c['nurseName'], style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
              if ((c['nurseSpecialty'] ?? '').toString().isNotEmpty) Text(c['nurseSpecialty'], style: const TextStyle(color: Colors.white70, fontSize: 11)),
              Text('ID: ${c['nurseId']}', style: const TextStyle(color: Colors.white60, fontSize: 10)),
              if ((c['nurseEmail'] ?? '').toString().isNotEmpty) Text('Email: ${c['nurseEmail']}', style: const TextStyle(color: Colors.white70, fontSize: 11)),
            ])),
          ]),
          const SizedBox(height: 8),
          Row(children: [Expanded(child: Text('📞 Nurse Phone: ${(c['nursePhone'] ?? '').toString().isEmpty ? 'Not on file' : c['nursePhone']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.greenAccent))), if ((c['nursePhone'] ?? '').toString().isNotEmpty) TextButton(onPressed: () => launchUrl(Uri.parse('tel:${(c['nursePhone'] as String).replaceAll(RegExp(r'[^0-9+]'), '')}')), child: const Text('📞 CALL'))]),
        ])),
        const SizedBox(height: 10),
        // ---- REPORTING CLIENT — full details ----
        Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.blue.withOpacity(0.12), borderRadius: BorderRadius.circular(12)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('👤 REPORTING CLIENT', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
          const SizedBox(height: 6),
          Text('Name: ${c['clientName']}', style: const TextStyle(fontSize: 13)),
          Text('Phone: ${(c['clientPhone'] ?? '').toString().isEmpty ? 'Not on file' : c['clientPhone']}', style: const TextStyle(fontSize: 13)),
          if ((c['clientEmail'] ?? '').toString().isNotEmpty) Text('Email: ${c['clientEmail']}', style: const TextStyle(fontSize: 13)),
          Text('Booking: ${c['bookingId']} • Service: ${c['service']} • Amount: GHS ${c['amount']}', style: const TextStyle(fontSize: 12, color: Colors.white70)),
        ])),
        const SizedBox(height: 10),
        Text('📝 Type: ${c['complaintType']}', style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(10)), child: Text(c['complaintText'], style: const TextStyle(fontSize: 13))),
        const SizedBox(height: 10),
        // ---- SANCTION HISTORY for this nurse (newest first) ----
        Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.orange.withOpacity(0.10), borderRadius: BorderRadius.circular(12)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('⚖️ SANCTIONS ON ${c['nurseName']} (${sanctions.length})', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
          const SizedBox(height: 6),
          if (sanctions.isEmpty) const Text('No sanctions yet on this nurse.', style: TextStyle(color: Colors.white60, fontSize: 12)),
          ...sanctions.map((s) => Padding(padding: const EdgeInsets.only(bottom: 6), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Text('• ${s['label'] ?? s['action'] ?? s['type']} — ${s['status'] ?? 'active'} • ${_formatTime(s['createdAt'])}${(s['reason'] ?? s['ceoMessage'] ?? '').toString().isNotEmpty ? '\n  Reason: ${s['reason'] ?? s['ceoMessage']}' : ''}', style: const TextStyle(fontSize: 11))),
            if ((s['status'] ?? 'active') == 'active' && (s['type'] ?? s['action']) != 'resolve_no_punish') TextButton(onPressed: () { Navigator.pop(context); _liftSanction(c, s); }, child: const Text('Lift', style: TextStyle(fontSize: 11))),
          ]))),
        ])),
        const SizedBox(height: 10),
        const Text('🎤 Audio + 🎥 Video + 📎 Files — Evidence', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
        if (c['hasAudio'] == true && (c['audioUrl'] as String).isNotEmpty) TextButton(onPressed: () => launchUrl(Uri.parse(c['audioUrl']), mode: LaunchMode.externalApplication), child: const Text('🎤 Play Audio')),
        if (c['hasVideo'] == true && (c['videoUrl'] as String).isNotEmpty) TextButton(onPressed: () => launchUrl(Uri.parse(c['videoUrl']), mode: LaunchMode.externalApplication), child: const Text('🎥 Play Video')),
        if ((c['evidenceFiles'] as List).isNotEmpty) ...((c['evidenceFiles'] as List).map((f) {
          final fm = f is Map ? Map<String, dynamic>.from(f) : {};
          return ListTile(leading: Text((fm['type'] ?? '').toString().startsWith('image/') ? '🖼️' : (fm['type'] ?? '').toString().startsWith('video/') ? '🎥' : '📎'), title: Text(fm['name'] ?? 'Evidence', style: const TextStyle(fontSize: 12)), subtitle: Text(fm['type'] ?? 'File', style: const TextStyle(fontSize: 10)), trailing: (fm['url'] ?? '').toString().isNotEmpty ? TextButton(onPressed: () => launchUrl(Uri.parse(fm['url'])), child: const Text('👁️ View')) : null);
        }).toList()),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')), ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.red), onPressed: () { Navigator.pop(context); _openSanctionDialog(c); }, child: const Text('⚖️ Apply Sanction to Nurse'))],
    ));
  }

  // Structured sanction dialog: ALWAYS the reported nurse (no victim dropdown to misclick),
  // type -> live effect preview -> reason/message -> confirm -> apply.
  void _openSanctionDialog(Map c) {
    String typeId = 'warning';
    final reasonCtrl = TextEditingController();
    final extraCtrl = TextEditingController(); // trust % override for decrease_trust
    showDialog(context: context, builder: (_) => StatefulBuilder(builder: (ctx, setD) {
      final def = _sanctionDef(typeId);
      final trustDeduct = typeId == 'decrease_trust' ? (int.tryParse(extraCtrl.text) ?? 20) : (def['trustDeduct'] as int);
      final days = (def['days'] as int);
      final effDef = {...def, 'trustDeduct': trustDeduct};
      return AlertDialog(
        title: const Text('⚖️ Apply Sanction'),
        content: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // Who — locked to the reported nurse, with photo + phone, so CEO can verify before applying.
          Row(children: [
            (c['nursePhoto'] ?? '').toString().isNotEmpty ? CircleAvatar(radius: 24, backgroundImage: NetworkImage(c['nursePhoto'])) : CircleAvatar(radius: 24, backgroundColor: Colors.purple, child: Text((c['nurseName'] ?? 'N').toString().isNotEmpty ? (c['nurseName'] as String)[0].toUpperCase() : 'N')),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(c['nurseName'], style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)), Text('📞 ${c['nursePhone'] ?? 'No phone on file'}', style: const TextStyle(fontSize: 11, color: Colors.greenAccent)), Text('ID: ${c['nurseId']}', style: const TextStyle(fontSize: 10, color: Colors.white60))])),
          ]),
          const SizedBox(height: 12),
          const Text('SANCTION TYPE', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
          DropdownButton<String>(value: typeId, isExpanded: true, items: sanctionTypes.map((s) => DropdownMenuItem(value: s['id'] as String, child: Text(s['label'] as String, style: const TextStyle(fontSize: 12)))).toList(), onChanged: (v) => setD(() => typeId = v ?? 'warning')),
          if (typeId == 'decrease_trust') ...[const SizedBox(height: 8), TextField(controller: extraCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(hintText: 'Trust % to deduct (default 20)', border: OutlineInputBorder()), onChanged: (_) => setD(() {}))],
          const SizedBox(height: 10),
          Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.red.withOpacity(0.12), borderRadius: BorderRadius.circular(10)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('EFFECT — what will happen', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)), const SizedBox(height: 4), Text(_sanctionEffectText(effDef, days), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.orangeAccent))])),
          const SizedBox(height: 10),
          const Text('REASON / CEO MESSAGE — nurse will read this', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFF60A5FA))),
          TextField(controller: reasonCtrl, maxLines: 4, decoration: const InputDecoration(hintText: 'Why this sanction? What must she do differently?', border: OutlineInputBorder())),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')), ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.red), onPressed: () { Navigator.pop(context); _applySanction(c, typeId, trustDeduct, reasonCtrl.text); }, child: const Text('⚖️ APPLY SANCTION'))],
      );
    }));
  }

  Future<void> _applySanction(Map c, String typeId, int trustDeduct, String reason) async {
    final def = _sanctionDef(typeId);
    final days = (def['days'] as int);
    final now = DateTime.now().millisecondsSinceEpoch;
    final nurseId = (c['nurseId'] ?? '').toString();
    final nurseName = (c['nurseName'] ?? 'Nurse').toString();
    if (nurseId.isEmpty) { _toast('No reported nurse on this complaint'); return; }
    if (reason.trim().isEmpty && typeId != 'resolve_no_punish') {
      final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('No reason given'), content: const Text('Apply this sanction without a reason the nurse can read?'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Continue'))]));
      if (ok != true) return;
    }
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('⚖️ CONFIRM SANCTION'), content: Text('Nurse: $nurseName\nSanction: ${def['label']}\nEffect: ${_sanctionEffectText({...def, 'trustDeduct': trustDeduct}, days)}\n\nReason: ${reason.isEmpty ? '(none)' : reason}\n\nThis applies IMMEDIATELY.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(context, true), child: const Text('APPLY'))]));
    if (confirm != true) return;
    try {
      final sanctionId = 'SANCTION-${c['complaintId'] ?? c['id']}-$now';
      final isSuspended = def['isSuspended'] == true;
      final isRestricted = def['isRestricted'] == true;
      final suspendUntil = isSuspended || isRestricted ? (typeId == 'block_permanent' ? 0 : now + days * 24 * 60 * 60 * 1000) : 0;
      final effects = {'trustDeduct': trustDeduct, 'isRestricted': isRestricted, 'isSuspended': isSuspended, 'suspendUntil': suspendUntil, 'canBook': def['canBook'], 'canGoOnline': def['canGoOnline']};
      final data = {'sanctionId': sanctionId, 'complaintId': c['complaintId'] ?? c['id'], 'nurseId': nurseId, 'nurseName': nurseName, 'nursePhoto': c['nursePhoto'] ?? '', 'nursePhone': c['nursePhone'] ?? '', 'nurseEmail': c['nurseEmail'] ?? '', 'nurseSpecialty': c['nurseSpecialty'] ?? '', 'type': typeId, 'label': def['label'], 'durationDays': days, 'reason': reason, 'ceoMessage': reason, 'status': 'active', 'createdAt': now, 'createdAtStr': DateTime.now().toString(), 'effects': effects, 'trustDeduct': trustDeduct, 'isRestricted': isRestricted, 'isTemporarySuspended': isSuspended, 'suspendUntil': suspendUntil, 'suspendUntilStr': suspendUntil != 0 ? DateTime.fromMillisecondsSinceEpoch(suspendUntil).toString() : (isRestricted ? 'PERMANENT' : ''), 'canBook': def['canBook'], 'ceoId': 'CEO', 'applied': true, 'immediateEffect': true};
      final db = FirebaseDatabase.instance;
      // One sanction, three indexes — sanctions list, by nurse (history), by complaint (audit trail).
      await db.ref('sanctions/$sanctionId').set(data);
      await db.ref('sanctionsByNurse/$nurseId/$sanctionId').set(data);
      await db.ref('sanctionsByComplaint/${c['complaintId'] ?? c['id']}/$sanctionId').set(data);
      await db.ref('ceoSanctions/$sanctionId').set(data);
      // Notify the nurse (same shape her Notices screen already reads).
      await db.ref('notifications/$nurseId/$sanctionId').set({'type': 'sanction', 'title': '⚖️ CEO Sanction: ${def['label']}', 'message': reason.length > 200 ? reason.substring(0, 200) : reason, 'fullMessage': reason, 'sanctionId': sanctionId, 'complaintId': c['complaintId'] ?? c['id'], 'victimType': 'nurse', 'action': typeId, 'createdAt': now, 'isRead': false, 'immediateEffect': true, 'suspendUntil': suspendUntil, 'isRestricted': isRestricted}).catchError((_) {});
      // Apply to the nurse record — single update, effects from the catalogue, not re-typed.
      final countSnap = await db.ref('nurses/$nurseId/punishmentCount').get();
      final count = ((countSnap.value ?? 0) as num).toInt() + 1;
      await db.ref('nurses/$nurseId').update({'isRestricted': isRestricted, 'isTemporarySuspended': isSuspended, 'suspendUntil': suspendUntil, 'suspendUntilStr': data['suspendUntilStr'], 'canBeBooked': def['canBook'], 'canGoOnline': def['canGoOnline'], if (isRestricted || isSuspended) 'isOnline': false, if (isRestricted || isSuspended) 'online': false, 'lastSanction': sanctionId, 'lastSanctionType': typeId, 'lastSanctionAt': now, 'lastPunishment': sanctionId, 'lastPunishmentType': typeId, 'lastPunishmentAt': now, 'punishmentCount': count, 'sanctionCount': count, 'hasActivePunishment': true});
      if (isRestricted || isSuspended) {
        await db.ref('onlineNurses/$nurseId').remove().catchError((_) {});
        await db.ref('liveNurses/$nurseId').remove().catchError((_) {});
        await db.ref('nursePresence/$nurseId').set({'status': 'offline', 'isOnline': false, 'isRestricted': isRestricted, 'isTemporarySuspended': isSuspended, 'suspendUntil': suspendUntil, 'lastSanction': sanctionId}).catchError((_) {});
        await db.ref('nurseLocations/$nurseId').update({'isOnline': false, 'isRestricted': isRestricted, 'isTemporarySuspended': isSuspended}).catchError((_) {});
      }
      if (trustDeduct > 0) {
        await db.ref('nurses/$nurseId/trustScore').runTransaction((Object? cur) { final v = (cur as num?) ?? 100; return Transaction.success(((v - trustDeduct).clamp(0, 100))); }).catchError((_) {});
        await db.ref('nurses/$nurseId/rating').runTransaction((Object? cur) { final v = (cur as num?) ?? 5; return Transaction.success(((v - trustDeduct / 20).clamp(1, 5))); }).catchError((_) {});
      }
      for (final p in ['allComplaints', 'clientComplaints', 'nurseComplaints', 'ceoComplaints']) {
        await db.ref('$p/${c['id']}').update({'status': 'resolved', 'resolvedAt': now, 'sanctionId': sanctionId}).catchError((_) {});
      }
      _toast('✅ Sanction applied — $nurseName: ${def['label']}');
      _loadComplaints();
    } catch (e) { _toast('Sanction failed: $e'); }
  }

  void _openPunishment(Map c) {
    String victimType = _isClient(c) ? 'nurse' : 'client'; // default: punish the accused side
    String punishType = 'warning';
    final extraCtrl = TextEditingController();
    final msgCtrl = TextEditingController();
    bool hasVoice = false;
    showDialog(context: context, builder: (_) => StatefulBuilder(builder: (ctx, setD) => AlertDialog(
      title: const Text('⚖️ CEO Feedback Actionment — Read & Listen'),
      content: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('WHO to punish — Nurse or Client', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
        DropdownButton<String>(value: victimType, isExpanded: true, items: [DropdownMenuItem(value: 'nurse', child: Text('👩‍⚕️ Nurse — ${c['nurseName'] ?? c['nurseId']}')), DropdownMenuItem(value: 'client', child: Text('👤 Client — ${c['clientName'] ?? c['clientId']}'))], onChanged: (v) => setD(() => victimType = v ?? 'nurse')),
        const SizedBox(height: 10),
        const Text('REVIEWMENT TYPE', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
        DropdownButton<String>(value: punishType, isExpanded: true, items: const [
          DropdownMenuItem(value: 'guidance', child: Text('⚠️ Warning — Yellow card, no block')),
          DropdownMenuItem(value: 'decrease_trust', child: Text('📉 Adjust Trust Score -10% to -50%')),
          DropdownMenuItem(value: 'fine_deduct', child: Text('💰 Deduct Rating Points — Deduct from wallet')),
          DropdownMenuItem(value: 'suspend_1day', child: Text('⏸️ Temporary Restriction 1 Day — Cannot book/be booked')),
          DropdownMenuItem(value: 'suspend_3days', child: Text('⏸️ Temporary Restriction 3 Days')),
          DropdownMenuItem(value: 'suspend_7days', child: Text('⏸️ Temporary Restriction 7 Days')),
          DropdownMenuItem(value: 'suspend_30days', child: Text('⏸️ Temporary Restriction 30 Days')),
          DropdownMenuItem(value: 'block_temporary', child: Text('🚫 Restrict Access Temporary — Must appeal')),
          DropdownMenuItem(value: 'block_permanent', child: Text('🚫 Restrict Access Permanent — Banned forever')),
          DropdownMenuItem(value: 'ban_booking', child: Text('🚫 Ban Booking — Cannot book new jobs')),
          DropdownMenuItem(value: 'reduce_rating', child: Text('⭐ Reduce Rating — Lower stars')),
          DropdownMenuItem(value: 'resolve_no_punish', child: Text('✅ Resolve — No punishment, just advice')),
        ], onChanged: (v) => setD(() => punishType = v ?? 'warning')),
        if (punishType.contains('trust') || punishType.contains('fine') || punishType.contains('suspend')) Column(children: [const SizedBox(height: 8), const Text('Extra: Trust % to deduct / Deduct Rating Points amount / Days', style: TextStyle(fontSize: 10, color: Color(0xFFFACC15))), TextField(controller: extraCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(hintText: 'e.g., 20 for 20% or 50 for GHS 50'))]),
        const SizedBox(height: 10),
        const Text('📝 CEO MESSAGE — Write to Victim (They will READ this)', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFF60A5FA))),
        TextField(controller: msgCtrl, maxLines: 4, decoration: const InputDecoration(hintText: 'Write your judgment / advice / punishment reason...')),
        const SizedBox(height: 10),
        const Text('🎤 CEO VOICE — Speak to Victim (They will LISTEN)', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFFA78BFA))),
        Row(children: [Expanded(child: OutlinedButton(onPressed: () { _toast('Voice recording: add record package (record: ^5.0) to record audio/webm — same as HTML MediaRecorder. For now, type your message and it will be delivered as text.'); setD(() => hasVoice = false); }, child: const Text('🎤 Record Voice'))), const SizedBox(width: 8), if (hasVoice) const Chip(label: Text('🎤 Voice recorded'))]),
        const SizedBox(height: 8),
        const Text('Victim will read this in their punishment inbox + notification', style: TextStyle(fontSize: 9, color: Colors.white60)),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')), ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.red), onPressed: () { Navigator.pop(context); _applyPunishment(c, victimType, punishType, extraCtrl.text, msgCtrl.text, hasVoice); }, child: const Text('⚖️ APPLY IMMEDIATELY'))],
    )));
  }

  Future<void> _applyPunishment(Map c, String victimType, String punishType, String extraValue, String ceoMessage, bool hasVoice) async {
    if (victimType.isEmpty) { _toast('Select WHO to punish — Nurse or Client'); return; }
    if (punishType.isEmpty) { _toast('Select REVIEWMENT TYPE'); return; }
    if (ceoMessage.trim().isEmpty && !hasVoice) {
      final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('No message or voice'), content: const Text('Feedback Action without message?'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Continue'))]));
      if (ok != true) return;
    }
    final victimId = victimType == 'nurse' ? (c['nurseId'] ?? c['nurseUid'] ?? c['nurseEmail'] ?? c['nursePhone'] ?? '').toString() : (c['clientId'] ?? c['clientUid'] ?? c['clientEmail'] ?? c['clientPhone'] ?? '').toString();
    final victimName = victimType == 'nurse' ? (c['nurseName'] ?? 'Nurse') : (c['clientName'] ?? 'Client');
    final victimPhone = victimType == 'nurse' ? (c['nursePhone'] ?? '').toString() : (c['clientPhone'] ?? '').toString();
    final victimEmail = victimType == 'nurse' ? (c['nurseEmail'] ?? '').toString() : (c['clientEmail'] ?? '').toString();
    final confirm = await showDialog<bool>(context: context, builder: (_) => AlertDialog(title: const Text('⚖️ CONFIRM REVIEWMENT'), content: Text('Victim: ${victimType.toUpperCase()} — $victimName\nFeedback Actionment: ${punishType.toUpperCase()}\nExtra: ${extraValue.isEmpty ? 'N/A' : extraValue}\n\nMessage: ${ceoMessage.length > 100 ? ceoMessage.substring(0, 100) : ceoMessage}...\n\nThis will APPLY IMMEDIATELY on system! Restrict Accessed cannot book, suspended cannot go online.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(context, true), child: const Text('APPLY'))]));
    if (confirm != true) return;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final punishmentId = 'REVIEW-${c['id']}-$now';
      int suspendUntil = 0, trustDeduct = 0; bool isRestricted = false, isTemp = false, canBook = true;
      if (punishType == 'warning') trustDeduct = 5;
      else if (punishType == 'decrease_trust') trustDeduct = int.tryParse(extraValue) ?? 20;
      else if (punishType.contains('suspend')) {
        isTemp = true;
        int days = 1;
        if (punishType == 'suspend_1day') days = 1;
        else if (punishType == 'suspend_3days') days = 3;
        else if (punishType == 'suspend_7days') days = 7;
        else if (punishType == 'suspend_30days') days = 30;
        else if (punishType == 'suspend') days = int.tryParse(extraValue) ?? 3;
        suspendUntil = now + days * 24 * 60 * 60 * 1000;
        trustDeduct = 10; canBook = false;
      } else if (punishType.contains('block')) {
        isRestricted = true; isTemp = true;
        suspendUntil = punishType == 'block_permanent' ? 0 : now + 30 * 24 * 60 * 60 * 1000;
        trustDeduct = 30; canBook = false;
      } else if (punishType == 'ban_booking') { canBook = false; trustDeduct = 15; }
      else if (punishType == 'fine_deduct') trustDeduct = 10;
      final suspendStr = suspendUntil != 0 ? DateTime.fromMillisecondsSinceEpoch(suspendUntil).toString() : (isRestricted && punishType == 'block_permanent' ? 'PERMANENT' : '');
      final punishmentData = {'punishmentId': punishmentId, 'complaintId': c['complaintId'] ?? c['id'], 'action': punishType, 'victimType': victimType, 'victimId': victimId, 'victimName': victimName, 'victimPhone': victimPhone, 'victimEmail': victimEmail, 'ceoMessage': ceoMessage, 'hasVoice': hasVoice, 'voiceUrl': '', 'extraValue': extraValue, 'createdAt': now, 'createdAtStr': DateTime.now().toString(), 'complaintDetails': c, 'evidenceReviewed': true, 'applied': true, 'status': 'active', 'isRead': false, 'isListened': false, 'ceoId': 'CEO', 'immediateEffect': true, 'suspendUntil': suspendUntil, 'suspendUntilStr': suspendStr, 'trustDeduct': trustDeduct, 'isRestricted': isRestricted, 'isTemporarySuspended': isTemp, 'canBook': canBook};
      final emailKey = victimEmail.isNotEmpty ? victimEmail.toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_') : '';
      final phoneKey = victimPhone.isNotEmpty ? victimPhone.replaceAll(RegExp(r'[^0-9]'), '').substring(victimPhone.replaceAll(RegExp(r'[^0-9]'), '').length >= 9 ? victimPhone.replaceAll(RegExp(r'[^0-9]'), '').length - 9 : 0) : '';
      final keys = [victimId, victimEmail, emailKey, phoneKey, victimPhone].where((k) => k.isNotEmpty && k.length > 2).toSet().toList();
      final db = FirebaseDatabase.instance;
      for (final key in keys) {
        await db.ref('ceoPunishments/$key/$punishmentId').set(punishmentData).catchError((_) {});
        await db.ref('userPunishments/$key/$punishmentId').set(punishmentData).catchError((_) {});
        await db.ref('nursePunishments/$key/$punishmentId').set(punishmentData).catchError((_) {});
        await db.ref('clientPunishments/$key/$punishmentId').set(punishmentData).catchError((_) {});
        await db.ref('punishments/$key/$punishmentId').set(punishmentData).catchError((_) {});
        await db.ref('notifications/$key/$punishmentId').set({'type': 'punishment', 'title': '⚖️ CEO Feedback Actionment: ${punishType.toUpperCase()}', 'message': ceoMessage.length > 200 ? ceoMessage.substring(0, 200) : ceoMessage, 'fullMessage': ceoMessage, 'punishmentId': punishmentId, 'complaintId': c['complaintId'] ?? c['id'], 'victimType': victimType, 'action': punishType, 'hasVoice': hasVoice, 'createdAt': now, 'isRead': false, 'immediateEffect': true, 'suspendUntil': suspendUntil, 'isRestricted': isRestricted}).catchError((_) {});
      }
      await db.ref('allPunishments/$punishmentId').set(punishmentData).catchError((_) {});
      await db.ref('punishmentsByComplaint/${c['complaintId'] ?? c['id']}/$punishmentId').set(punishmentData).catchError((_) {});
      await db.ref('ceoActions/$punishmentId').set(punishmentData).catchError((_) {});
      if (emailKey.isNotEmpty) await db.ref('punishmentsByEmail/$emailKey/$punishmentId').set(punishmentData).catchError((_) {});
      if (phoneKey.isNotEmpty) await db.ref('punishmentsByPhone/$phoneKey/$punishmentId').set(punishmentData).catchError((_) {});
      if (victimType == 'nurse') {
        final countSnap = await db.ref('nurses/$victimId/punishmentCount').get();
        final count = ((countSnap.value ?? 0) as num).toInt() + 1;
        await db.ref('nurses/$victimId').update({'isRestricted': isRestricted, 'isTemporarySuspended': isTemp, 'suspendUntil': suspendUntil, 'suspendUntilStr': suspendStr, 'canBeBooked': canBook, 'canGoOnline': !isRestricted && !isTemp, if (isRestricted || isTemp) 'isOnline': false, if (isRestricted || isTemp) 'online': false, 'lastPunishment': punishmentId, 'lastPunishmentType': punishType, 'lastPunishmentAt': now, 'punishmentCount': count, 'hasActivePunishment': true});
        if (isRestricted || isTemp) {
          await db.ref('onlineNurses/$victimId').remove().catchError((_) {});
          await db.ref('liveNurses/$victimId').remove().catchError((_) {});
          await db.ref('nursePresence/$victimId').set({'status': 'offline', 'isOnline': false, 'isRestricted': isRestricted, 'isTemporarySuspended': isTemp, 'suspendUntil': suspendUntil, 'lastPunishment': punishmentId}).catchError((_) {});
          await db.ref('nurseLocations/$victimId').update({'isOnline': false, 'isRestricted': isRestricted, 'isTemporarySuspended': isTemp}).catchError((_) {});
        }
        if (trustDeduct > 0) {
          await db.ref('nurses/$victimId/trustScore').runTransaction((Object? cur) { final v = (cur as num?) ?? 100; return Transaction.success(((v - trustDeduct).clamp(0, 100))); }).catchError((_) {});
          await db.ref('nurses/$victimId/rating').runTransaction((Object? cur) { final v = (cur as num?) ?? 5; return Transaction.success(((v - trustDeduct / 20).clamp(1, 5))); }).catchError((_) {});
        }
      } else {
        final countSnap = await db.ref('clients/$victimId/punishmentCount').get();
        final count = ((countSnap.value ?? 0) as num).toInt() + 1;
        try {
          await db.ref('clients/$victimId').update({'isRestricted': isRestricted, 'isTemporarySuspended': isTemp, 'suspendUntil': suspendUntil, 'suspendUntilStr': suspendStr, 'canBook': canBook, 'canBookNurse': canBook, 'lastPunishment': punishmentId, 'lastPunishmentType': punishType, 'lastPunishmentAt': now, 'punishmentCount': count, 'hasActivePunishment': true});
        } catch (_) {
          if (emailKey.isNotEmpty) { await db.ref('allowedClients/$emailKey').update({'isRestricted': isRestricted, 'isTemporarySuspended': isTemp, 'suspendUntil': suspendUntil, 'canBook': canBook}).catchError((_) {}); await db.ref('clientsByEmail/$emailKey').update({'isRestricted': isRestricted, 'isTemporarySuspended': isTemp, 'suspendUntil': suspendUntil, 'canBook': canBook}).catchError((_) {}); }
        }
      }
      // Mark complaint resolved in all complaint paths
      for (final p in ['allComplaints', 'clientComplaints', 'nurseComplaints', 'ceoComplaints']) {
        await db.ref('$p/${c['id']}').update({'status': 'resolved', 'resolvedAt': now, 'punishmentId': punishmentId}).catchError((_) {});
      }
      _toast('✅ Feedback Actionment APPLIED — $victimName $punishType');
      _loadComplaints();
    } catch (e) { _toast('Action failed: $e'); }
  }

  @override
  Widget build(BuildContext context) {
    final total = allComplaints.length;
    final clientCount = allComplaints.where((c) => _isClient(c)).length;
    final nurseCount = total - clientCount;
    final pending = allComplaints.where((c) => c['status'] == 'pending').length;
    final resolved = allComplaints.where((c) => c['status'] == 'resolved').length;
    final list = filtered;
    return Scaffold(
      backgroundColor: const Color(0xFF0C0A1E),
      appBar: AppBar(title: const Text('CEO Complainant', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)), backgroundColor: const Color(0xFF1A1633), actions: [Center(child: Padding(padding: const EdgeInsets.only(right: 8), child: Text('$total Complaints | $clientCount Client→Nurse | $nurseCount Nurse→Client', style: const TextStyle(fontSize: 10, color: Colors.white60)))), IconButton(icon: const Icon(Icons.volume_up), onPressed: () => Navigator.pushNamed(context, '/sound-settings'))]),
      body: Column(children: [
        Padding(padding: const EdgeInsets.all(12), child: Wrap(spacing: 8, runSpacing: 8, children: [
          _stat('Total', '$total'), _stat('Client', '$clientCount'), _stat('Nurse', '$nurseCount'), _stat('Pending', '$pending'), _stat('Resolved', '$resolved'),
        ])),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(children: [
          Expanded(child: TextField(controller: _searchCtrl, decoration: const InputDecoration(hintText: 'Search client / nurse / booking / type / text', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8)), onChanged: (v) => setState(() => search = v.toLowerCase().trim()))),
          const SizedBox(width: 8),
          ElevatedButton(onPressed: _loadComplaints, child: const Text('🔄 Refresh')),
        ])),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: _tabBtn('client', '👤 Client ($clientCount client)')),
          Expanded(child: _tabBtn('nurse', '👩‍⚕️ Nurse ($nurseCount nurse)')),
          Expanded(child: _tabBtn('all', '📦 All ($total total)')),
        ]),
        Expanded(child: list.isEmpty ? const Center(child: Text('No complaints', style: TextStyle(color: Colors.white60))) : ListView.builder(padding: const EdgeInsets.all(12), itemCount: list.length, itemBuilder: (_, i) {
          final c = list[i]; final isClient = _isClient(c);
          return InkWell(onTap: () => _viewComplaint(c), child: Container(margin: const EdgeInsets.only(bottom: 10), padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: const Color(0xFF1A1633), borderRadius: BorderRadius.circular(14)), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            (isClient && (c['nursePhoto'] ?? '').toString().isNotEmpty) ? CircleAvatar(radius: 22, backgroundImage: NetworkImage(c['nursePhoto'])) : CircleAvatar(backgroundColor: isClient ? Colors.red : Colors.purple, child: Text((isClient ? c['clientName'] : c['nurseName']).toString().isNotEmpty ? (isClient ? c['clientName'] : c['nurseName']).toString()[0].toUpperCase() : 'C')),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: 6, children: [Chip(label: Text(isClient ? '👤 Client → Nurse' : '👩‍⚕️ Nurse → Client', style: const TextStyle(fontSize: 10)), backgroundColor: isClient ? Colors.red.withOpacity(0.2) : Colors.purple.withOpacity(0.2)), Chip(label: Text(c['status'], style: const TextStyle(fontSize: 10))), if ((c['evidenceCount'] as int) > 0) Chip(label: Text('📎 ${c['evidenceCount']}', style: const TextStyle(fontSize: 10))), if (c['hasAudio'] == true) const Chip(label: Text('🎤 Audio', style: TextStyle(fontSize: 10))), if (c['hasVideo'] == true) const Chip(label: Text('🎥 Video', style: TextStyle(fontSize: 10)))]),
              const SizedBox(height: 6),
              Text(isClient ? '👤 ${c['clientName']} complains about 👩‍⚕️ ${c['nurseName']}' : '👩‍⚕️ ${c['nurseName']} complains about 👤 ${c['clientName']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
              const SizedBox(height: 4),
              Text('📋 ${(c['bookingId'] as String).length > 12 ? (c['bookingId'] as String).substring(0, 12) : c['bookingId']} • ${c['complaintType']} • ${(c['complaintText'] as String).length > 80 ? (c['complaintText'] as String).substring(0, 80) + '...' : c['complaintText']}', style: const TextStyle(fontSize: 11, color: Colors.white60)),
              Text(_formatTime(c['createdAt']), style: const TextStyle(fontSize: 10, color: Colors.white60)),
            ])),
          ])));
        })),
      ]),
    );
  }

  Widget _stat(String label, String value) => Container(width: 110, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: const Color(0xFF1A1633), borderRadius: BorderRadius.circular(12)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(label, style: const TextStyle(color: Colors.white60, fontSize: 11)), Text(value, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))]));
  Widget _tabBtn(String key, String label) => InkWell(onTap: () => setState(() => tab = key), child: Container(padding: const EdgeInsets.symmetric(vertical: 10), color: tab == key ? Colors.purple : Colors.transparent, child: Center(child: Text(label, style: TextStyle(fontSize: 11, fontWeight: tab == key ? FontWeight.bold : FontWeight.normal)))));
}
