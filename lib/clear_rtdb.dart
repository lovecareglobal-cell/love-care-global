import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';

/// Clear All RTDB - FRESH TEST ONLY
/// Deletes EVERYTHING in Realtime Database, but DOES NOT touch Firebase Auth.
/// Auth users remain - you can still login with same email/phone.
/// After wipe: Recreate CEO Pricing + 1 Test Nurse + Book again with real payment.
///
/// HOW TO USE:
/// 1. Save as lib/clear_rtdb.dart
/// 2. In main.dart add route: '/clear-rtdb': (context) => const ClearRTDBScreen(),
/// 3. Run app, go to /clear-rtdb, type DELETE, press WIPE
/// 4. Wait for "DONE - RTDB is empty", then close app and test fresh booking.

class ClearRTDBScreen extends StatefulWidget {
  const ClearRTDBScreen({super.key});
  @override
  State<ClearRTDBScreen> createState() => _ClearRTDBScreenState();
}

class _ClearRTDBScreenState extends State<ClearRTDBScreen> {
  final _confirmCtrl = TextEditingController();
  bool _wiping = false;
  String _log = 'Ready. This will delete ALL RTDB.\nAuth will NOT be deleted.';
  double _progress = 0;

  // ALL top-level RTDB nodes in your app - add any missing one here
  final List<String> _allNodes = [
    'bookings',
    'bookingsByClient',
    'bookingsByNurse',
    'nurseBookings',
    'clientBookings',
    'ceoBookings',
    'allBookings',
    'job_offers',
    'jobOffers',
    'nurses',
    'nurseLocations',
    'nurseLocation',
    'onlineNurses',
    'onlineNurseLocations',
    'clients',
    'users',
    'config',
    'ceoPricing',
    'pricing',
    'publicPricing',
    'settings',
    'ceoSettings',
    'appSettings',
    'pricingConfig',
    'loveCarePricing',
    'ceoControlPricing',
    'nurseRatings',
    'ratings',
    'reviews',
    'notifications',
    'chats',
    'messages',
    'transactions',
    'payments',
    'paystackPayments',
    'refunds',
    'cancelRequests',
    'support',
    'reports',
    'admin',
    'ceo',
  ];

  @override
  void dispose() {
    _confirmCtrl.dispose();
    super.dispose();
  }

  void _addLog(String s) {
    if (!mounted) return;
    setState(() => _log += '\n$s');
  }

  Future<void> _wipeAll() async {
    if (_confirmCtrl.text.trim() != 'DELETE') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Type DELETE exactly to confirm')),
      );
      return;
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('DELETE ALL RTDB?'),
        content: const Text(
          'This will DELETE:\n- All bookings\n- All nurses\n- All clients data in RTDB\n- All CEO pricing\n- All ratings\n\nAuth users will REMAIN.\n\nAre you 100% sure?',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('NO, Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('YES, DELETE ALL'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    setState(() {
      _wiping = true;
      _progress = 0;
      _log = 'Wiping started... Auth NOT touched.\n';
    });

    final db = FirebaseDatabase.instance;
    int done = 0;
    int failed = 0;

    for (final node in _allNodes) {
      try {
        await db.ref(node).remove();
        done++;
        _addLog('✅ Deleted: $node');
      } catch (e) {
        failed++;
        _addLog('⚠️ Failed: $node - $e');
      }
      if (mounted) setState(() => _progress = (done + failed) / _allNodes.length);
    }

    // Final: Delete ROOT itself to catch any leftover node we didn't list
    // This is the nuclear option - removes everything under root
    try {
      await db.ref().remove();
      _addLog('✅ Deleted: ROOT (any leftover nodes)');
    } catch (e) {
      _addLog('⚠️ Root delete failed (may be blocked by rules): $e');
    }

    // Verify: check root is empty
    try {
      final snap = await db.ref().get();
      if (!snap.exists || snap.value == null) {
        _addLog('\n🎉 DONE - RTDB is EMPTY');
        _addLog('Auth still intact - you can still login.');
        _addLog('Next: Recreate CEO Pricing + 1 Nurse, then book fresh.');
      } else {
        _addLog('\n⚠️ RTDB still has data: ${snap.value}');
        _addLog('Check Rules - may block delete. Set Rules to allow delete temporarily.');
      }
    } catch (e) {
      _addLog('\nVerify failed: $e');
    }

    if (mounted) setState(() => _wiping = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF2B0718),
      appBar: AppBar(
        title: const Text('Clear All RTDB - Fresh Test', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
        backgroundColor: const Color(0xFF880E4F),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: Colors.red.withOpacity(0.15), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.red)),
              child: const Text(
                '⚠️ DANGER: This deletes ALL RTDB data.\n\nDeletes: bookings, nurses, clients, pricing, ratings, everything.\nDoes NOT delete: Firebase Auth users.\n\nUse only for fresh test.',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 16),
            const Text('Type DELETE to confirm:', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            TextField(
              controller: _confirmCtrl,
              decoration: const InputDecoration(hintText: 'Type DELETE', border: OutlineInputBorder(), hintStyle: TextStyle(color: Colors.white38), labelStyle: TextStyle(color: Colors.white70)),
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            if (_wiping) Column(children: [LinearProgressIndicator(value: _progress, backgroundColor: Colors.white24, color: Colors.red), const SizedBox(height: 8), Text('${(_progress * 100).toInt()}% wiped', style: const TextStyle(color: Colors.white))]),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _wiping ? null : _wipeAll,
                style: ElevatedButton.styleFrom(backgroundColor: Colors.red, padding: const EdgeInsets.symmetric(vertical: 18)),
                child: Text(_wiping ? 'WIPING...' : '🗑️ WIPE ALL RTDB NOW', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              ),
            ),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(12)),
              child: Text(_log, style: const TextStyle(color: Colors.white70, fontSize: 12, fontFamily: 'monospace')),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () => Navigator.pushNamed(context, '/book-nurse'),
                style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white38)),
                child: const Text('Go to Book Nurse - Fresh Test'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
