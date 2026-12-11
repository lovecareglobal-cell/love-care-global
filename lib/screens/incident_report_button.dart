import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';

/// Reusable Record Incident button.
/// Drop it into ANY screen (nurse dashboard, My Bookings, CEO tracking)
/// with the booking map for that screen — it saves to the SAME places
/// as the CEO tracking incident button, so CEO sees it everywhere.
///
/// Usage:
///   RecordIncidentButton(booking: myBooking, recordedBy: 'Nurse', buttonLabel: 'Report Incident')
///   RecordIncidentButton(booking: myBooking, recordedBy: 'Client')
class RecordIncidentButton extends StatelessWidget {
  final Map booking;
  final String recordedBy;
  final String buttonLabel;
  const RecordIncidentButton({super.key, required this.booking, this.recordedBy = 'CEO', this.buttonLabel = 'Record Incident'});

  static const List<String> types = ['Safety', 'Medical Emergency', 'Nurse No-Show', 'Late Arrival', 'Misconduct', 'Payment Dispute', 'Accident / Injury', 'Other'];
  static const List<String> severities = ['Low', 'Medium', 'High', 'Critical'];

  static Color severityColor(String s) {
    if (s == 'Critical') return Colors.red;
    if (s == 'High') return Colors.orange;
    if (s == 'Medium') return Colors.amber;
    return Colors.green;
  }

  static int? _toMs(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toInt() < 10000000000 ? v.toInt() * 1000 : v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }

  static Future<bool> saveIncident(BuildContext context, Map b, String type, String severity, String description, String recordedBy) async {
    final bookingId = (b['id'] ?? b['bookingId'] ?? '').toString();
    if (bookingId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No booking selected')));
      return false;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final ref = FirebaseDatabase.instance.ref('incidents').push();
    final id = ref.key ?? now.toString();
    final data = <String, dynamic>{
      'incidentId': id,
      'bookingId': bookingId,
      'type': type,
      'severity': severity,
      'description': description.trim(),
      'nurseId': (b['nurseId'] ?? b['nurseUid'] ?? '').toString(),
      'nurseName': (b['nurseName'] ?? '').toString(),
      'nursePhone': (b['nursePhone'] ?? '').toString(),
      'clientId': (b['clientId'] ?? b['clientUid'] ?? b['userId'] ?? '').toString(),
      'clientName': (b['clientName'] ?? b['patientName'] ?? '').toString(),
      'clientPhone': (b['clientPhone'] ?? b['patientPhone'] ?? '').toString(),
      'service': (b['service'] ?? b['careMode'] ?? '').toString(),
      'statusAtIncident': (b['status'] ?? '').toString(),
      'nurseLat': b['nurseLat'],
      'nurseLng': b['nurseLng'],
      'clientLat': b['clientLat'] ?? b['patientLat'],
      'clientLng': b['clientLng'] ?? b['patientLng'],
      'recordedBy': recordedBy,
      'recordedByRole': recordedBy.toLowerCase(),
      'resolved': false,
      'status': 'open',
      'createdAt': now,
      'updatedAt': now,
    };
    try { await FirebaseDatabase.instance.ref('incidents/$id').set(data); } catch (_) {}
    try { await FirebaseDatabase.instance.ref('ceoIncidents/$id').set(data); } catch (_) {}
    try { await FirebaseDatabase.instance.ref('bookings/$bookingId/incidents/$id').set(data); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('incidents').doc(id).set(data); } catch (_) {}
    try {
      await FirebaseDatabase.instance.ref('ceoNotifications').push().set({
        'type': 'incident',
        'title': 'Incident: $type ($severity) — by $recordedBy',
        'message': '${description.trim()} — Booking $bookingId • ${b['nurseName']} → ${b['clientName'] ?? b['patientName']}',
        'bookingId': bookingId,
        'incidentId': id,
        'severity': severity,
        'createdAt': now,
      });
    } catch (_) {}
    return true;
  }

  Future<void> _showDialog(BuildContext context) async {
    String type = types.first;
    String severity = 'Medium';
    final descCtrl = TextEditingController();
    var saving = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDlg) {
        return AlertDialog(
          title: Text('Record Incident\n${booking['nurseName'] ?? ''} → ${booking['clientName'] ?? booking['patientName'] ?? ''}'),
          content: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Booking ID: ${booking['id'] ?? booking['bookingId'] ?? ''}', style: const TextStyle(fontSize: 12, color: Colors.white60)),
            const SizedBox(height: 12),
            const Text('Type', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
            const SizedBox(height: 4),
            DropdownButtonFormField<String>(value: type, isExpanded: true, items: types.map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(), onChanged: (v) => setDlg(() => type = v ?? type), decoration: const InputDecoration(border: OutlineInputBorder())),
            const SizedBox(height: 12),
            const Text('Severity', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
            const SizedBox(height: 4),
            Wrap(spacing: 8, children: severities.map((s) => ChoiceChip(label: Text(s), selected: severity == s, selectedColor: severityColor(s).withOpacity(0.35), onSelected: (_) => setDlg(() => severity = s))).toList()),
            const SizedBox(height: 12),
            const Text('What happened?', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
            const SizedBox(height: 4),
            TextField(controller: descCtrl, maxLines: 4, decoration: const InputDecoration(hintText: 'Describe the incident...', border: OutlineInputBorder())),
          ])),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
              onPressed: saving ? null : () async {
                if (descCtrl.text.trim().isEmpty) {
                  ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Write what happened first')));
                  return;
                }
                setDlg(() => saving = true);
                final done = await saveIncident(ctx, booking, type, severity, descCtrl.text, recordedBy);
                if (ctx.mounted) Navigator.pop(ctx, done);
              },
              child: Text(saving ? 'Saving...' : 'Save Incident'),
            ),
          ],
        );
      }),
    );
    descCtrl.dispose();
    if (ok == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('✅ Incident saved')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ElevatedButton.icon(
      onPressed: () => _showDialog(context),
      icon: const Icon(Icons.warning_amber, size: 18),
      label: Text(buttonLabel),
      style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
    );
  }
}
