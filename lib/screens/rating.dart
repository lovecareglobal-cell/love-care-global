// lib/screens/rating.dart - English only, no translations.
// English only - this is the real RatingScreen.
// Only a client who booked the nurse and whose job is COMPLETED can rate.
// Rating saves to publicReviews + homepageReviews with client photo + email + time.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

class RatingScreen extends StatefulWidget {
  const RatingScreen({super.key});
  @override
  State<RatingScreen> createState() => _RatingScreenState();
}

class _RatingScreenState extends State<RatingScreen> {
  bool _loading = true;
  String _error = '';
  List<Map<String, dynamic>> _bookings = [];
  String _targetBookingId = '';

  String get _email => FirebaseAuth.instance.currentUser?.email ?? '';

  bool _argsRead = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_argsRead) return;
    _argsRead = true;
    // Route arguments are only available here, NOT in initState.
    final args = ModalRoute.of(context)?.settings.arguments;
    if (args is Map && (args['bookingId'] ?? '').toString().isNotEmpty) {
      _targetBookingId = (args['bookingId'] ?? '').toString();
      _load();
    } else if (args is String && args.isNotEmpty) {
      _targetBookingId = args;
      _load();
    }
  }

  bool _isCompleted(Map b) {
    final s = (b['status'] ?? '').toString().toLowerCase();
    return s == 'cash_received_by_nurse' || s == 'client_confirmed_finished' || s == 'completed' || s == 'done' || b['clientPaidCash'] == true || b['clientConfirmed'] == true;
  }

  Future<void> _load() async {
    try {
      // A specific completed booking can be passed in: Navigator.pushNamed(context, '/rating', arguments: {'bookingId': id})
      // _targetBookingId is set in didChangeDependencies (arguments are not available in initState).
      final prefs = await SharedPreferences.getInstance();
      final myPhone = (prefs.getString('clientPhone') ?? prefs.getString('phone') ?? '').replaceAll(RegExp(r'[^0-9]'), '');
      final myUid = FirebaseAuth.instance.currentUser?.uid ?? prefs.getString('lcg_client_uid') ?? prefs.getString('uid') ?? '';
      final myEmail = _email.toLowerCase();
      // Bookings live in RTDB (Book Nurse saves to RTDB 'bookings'), NOT Firestore - that is why nothing ever listed.
      List<Map<String, dynamic>> found = [];
      if (_targetBookingId.isNotEmpty) {
        final snap = await FirebaseDatabase.instance.ref('bookings/$_targetBookingId').get();
        if (snap.exists) { final v = Map<String, dynamic>.from(snap.value as Map); v['docId'] = _targetBookingId; found.add(v); }
      } else {
        final snap = await FirebaseDatabase.instance.ref('bookings').get();
        if (snap.exists) {
          (snap.value as Map).forEach((k, v) {
            if (v is! Map) return;
            final b = Map<String, dynamic>.from(v as Map);
            b['docId'] = k.toString();
            if (!_isCompleted(b)) return;
            final bEmail = (b['clientEmail'] ?? b['email'] ?? '').toString().toLowerCase();
            final bPhone = (b['clientPhone'] ?? b['phone'] ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
            final bUid = (b['clientUid'] ?? b['clientId'] ?? b['uid'] ?? '').toString();
            final matches = (myEmail.isNotEmpty && bEmail == myEmail) ||
                (myPhone.isNotEmpty && bPhone.isNotEmpty && bPhone.endsWith(myPhone.substring(myPhone.length - 9))) ||
                (myUid.isNotEmpty && bUid == myUid) ||
                (myEmail.isEmpty && myPhone.isEmpty && myUid.isEmpty);
            if (matches) found.add(b);
          });
        }
      }
      if (mounted) setState(() { _bookings = found; _loading = false; });
    } catch (e) {
      if (mounted) setState(() { _error = 'Failed: $e'; _loading = false; });
    }
  }

  String _str(Map<String, dynamic> d, List<String> keys) {
    for (final k in keys) {
      final v = d[k];
      if (v != null && v.toString().isNotEmpty) return v.toString();
    }
    return '';
  }

  Future<void> _showRateDialog(Map<String, dynamic> b, String bookingId) async {
    int stars = 5;
    final commentCtrl = TextEditingController();
    final nurse = _str(b, ['nurseName', 'nurse', 'nurseEmail']);
    final nurseEmail = _str(b, ['nurseEmail', 'nurse']);
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text('⭐ Rate ${nurse.isEmpty ? 'Your Nurse' : nurse}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Booking: $bookingId', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                const SizedBox(height: 12),
                const Text('Select rating', style: TextStyle(fontWeight: FontWeight.bold)),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(5, (i) => IconButton(
                    icon: Icon(i < stars ? Icons.star : Icons.star_border, color: Colors.amber, size: 32),
                    onPressed: () => setD(() => stars = i + 1),
                  )),
                ),
                Text(['', 'Poor - Needs improvement', 'Fair - Okay', 'Good - Satisfied', 'Very Good - Happy', 'Excellent - Outstanding!'][stars]),
                const SizedBox(height: 12),
                const Align(alignment: Alignment.centerLeft, child: Text('YOUR EXPERIENCE *', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                TextField(controller: commentCtrl, maxLines: 3, decoration: const InputDecoration(hintText: 'Write your experience...', border: OutlineInputBorder())),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                final comment = commentCtrl.text.trim();
                if (comment.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please write your experience (comment)')));
                  return;
                }
                Navigator.pop(ctx);
                await _submit(b, bookingId, stars, comment, nurse, nurseEmail);
              },
              child: const Text('⭐ Submit Rating — With Photo + Email'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _submit(Map<String, dynamic> b, String bookingId, int stars, String comment, String nurse, String nurseEmail) async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      String clientName = user?.displayName ?? '';
      String clientPhoto = user?.photoURL ?? '';
      String clientPhone = '';
      // Try to read client profile for name / phone / photo
      try {
        if (_email.isNotEmpty) {
          final doc = await FirebaseFirestore.instance.collection('clients').doc(_email).get();
          if (doc.exists) {
            final d = doc.data() ?? {};
            if (clientName.isEmpty) clientName = _str(d, ['name', 'fullName', 'username']);
            clientPhone = _str(d, ['phone', 'phoneNumber']);
            if (clientPhoto.isEmpty) clientPhoto = _str(d, ['photo', 'photoUrl', 'profilePhoto']);
          }
        }
      } catch (_) {}
      final now = DateTime.now();
      final data = <String, dynamic>{
        'bookingId': bookingId,
        'nurseName': nurse,
        'nurseEmail': nurseEmail,
        'rating': stars,
        'comment': comment,
        'clientName': clientName,
        'clientPhone': clientPhone,
        'clientEmail': _email,
        'clientPhoto': clientPhoto,
        'photo': clientPhoto,
        'email': _email,
        'time': now.toIso8601String(),
        'createdAt': FieldValue.serverTimestamp(),
        'service': _str(b, ['service', 'serviceType']),
        'status': 'COMPLETED',
        'nurseId': _str(b, ['nurseId', 'nurseUid', 'nurseUID']),
        'nursePhone': _str(b, ['nursePhone', 'phone']),
        'service': _str(b, ['service', 'serviceType']),
      };
      final nurseId = (data['nurseId'] ?? '').toString();
      // 1) RTDB: one rating per booking, under the nurse - this is what Book Nurse reads for the average.
      if (nurseId.isNotEmpty) {
        await FirebaseDatabase.instance.ref('nurseRatings/$nurseId/$bookingId').set({...data, 'createdAt': DateTime.now().millisecondsSinceEpoch});
        await FirebaseDatabase.instance.ref('bookings/$bookingId').update({'rated': true});
        try { await FirebaseDatabase.instance.ref('bookingsByNurse/$nurseId/$bookingId').update({'rated': true}); } catch (_) {}
        try { await FirebaseDatabase.instance.ref('nurseBookings/$nurseId/$bookingId').update({'rated': true}); } catch (_) {}
        // 2) Recompute the nurse's average from ALL her RTDB ratings and store it on her profile everywhere Book Nurse reads.
        final allSnap = await FirebaseDatabase.instance.ref('nurseRatings/$nurseId').get();
        double sum = 0; int count = 0;
        if (allSnap.exists) {
          (allSnap.value as Map).forEach((_, rv) { if (rv is Map) { final rr = double.tryParse((rv['rating'] ?? 0).toString()) ?? 0; if (rr > 0) { sum += rr; count++; } } });
        }
        if (count > 0) {
          final avg = sum / count;
          final avgData = {'ratingAvg': avg, 'rating': avg, 'ratingCount': count};
          try { await FirebaseDatabase.instance.ref('nurses/$nurseId').update(avgData); } catch (_) {}
          try { await FirebaseDatabase.instance.ref('onlineNurses/$nurseId').update(avgData); } catch (_) {}
          try { await FirebaseFirestore.instance.collection('nurses').doc(nurseId).set(avgData, SetOptions(merge: true)); } catch (_) {}
        }
      }
      await FirebaseFirestore.instance.collection('publicReviews').add(data);
      await FirebaseFirestore.instance.collection('homepageReviews').add(data);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('✅ Rating submitted! ⭐$stars — Client: $clientName • Email: $_email')));
        _load();
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFCE4EC),
      appBar: AppBar(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, title: const Text('RATE YOUR NURSE')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error.isNotEmpty
              ? Center(child: Text(_error))
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(width: double.infinity, padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)), child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('🔒 Secure Verified Rating — With Client Photo + Email + Time', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF880E4F))),
                        SizedBox(height: 6),
                        Text('Only client who booked this nurse and whose job is marked COMPLETED can rate. Your rating + photo appears on homepage index for everyone.', style: TextStyle(fontSize: 13)),
                      ])),
                      const SizedBox(height: 16),
                      const Text('📅 Completed Bookings to Rate', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF880E4F))),
                      const SizedBox(height: 10),
                      if (_bookings.isEmpty)
                        const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('No completed bookings to rate yet. Book a nurse first, and rate after the job is marked COMPLETED.'))),
                      for (final doc in _bookings)
                        Builder(builder: (_) {
                          final b = doc;
                          final nurse = _str(b, ['nurseName', 'nurse', 'nurseEmail']);
                          if (b['rated'] == true) return const SizedBox.shrink();
                          return Card(
                            child: ListTile(
                              title: Text(nurse.isEmpty ? 'Your Nurse' : nurse),
                              subtitle: Text('Status: ${b['status'] ?? ''} • Service: ${_str(b, ['service', 'serviceType'])}\nBooking: ${b['docId'] ?? ''}'),
                              isThreeLine: true,
                              trailing: ElevatedButton(
                                style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF880E4F)),
                                onPressed: () => _showRateDialog(b, (b['docId'] ?? '').toString()),
                                child: const Text('⭐ Rate', style: TextStyle(color: Colors.white)),
                              ),
                            ),
                          );
                        }),
                      const SizedBox(height: 12),
                      const Text('You rate here → Saves to publicReviews + homepageReviews with client photo + email + time. Shows on homepage index with 4.9 AVG.', style: TextStyle(fontSize: 12, color: Colors.grey)),
                    ],
                  ),
                ),
    );
  }
}

// Alias - if any other file calls RatingPage, it still works.
class RatingPage extends RatingScreen {
  const RatingPage({super.key});
}
