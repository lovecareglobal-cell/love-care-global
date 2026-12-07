import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Book Nurse - PUBLIC
/// Every client can see nurses and book.
/// Reads: onlineNurses (public), nurses (public), ceoPricing (public)
/// Saves: bookingsByClient (private) + bookingsByNurse (selected nurse only) + ceoBookings (CEO only)
/// NO timer, NO rating, NO cancel, NO cash confirm, NO tracking here.
class BookNurseScreen extends StatefulWidget {
  const BookNurseScreen({super.key});
  @override
  State<BookNurseScreen> createState() => _BookNurseScreenState();
}

class _BookNurseScreenState extends State<BookNurseScreen> {
  // ===== PUBLIC NURSES LIST =====
  List<Map<String, dynamic>> _nurses = [];
  Map<String, dynamic>? _selectedNurse;
  bool _loadingNurses = true;

  // ===== FORM =====
  final _clientNameCtrl = TextEditingController();
  final _clientPhoneCtrl = TextEditingController();
  final _clientEmailCtrl = TextEditingController();
  final _patientNameCtrl = TextEditingController();
  final _patientLocationCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  String _serviceType = 'Home Care';
  int _days = 1;
  String _currency = 'GHS';

  // ===== RATES FROM CEO - PUBLIC =====
  double _ratePerDay = 0;
  double _ceoFeePercent = 20; // 20% CEO, 80% Nurse
  bool _paying = false;

  @override
  void initState() {
    super.initState();
    _loadClientInfo();
    _loadPublicNurses();
    _loadPublicRates();
  }

  @override
  void dispose() {
    _clientNameCtrl.dispose();
    _clientPhoneCtrl.dispose();
    _clientEmailCtrl.dispose();
    _patientNameCtrl.dispose();
    _patientLocationCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadClientInfo() async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instance.currentUser;
    // FIX: main.dart saves clientEmail / clientUid, registration may save name/phone/email - check both
    _clientNameCtrl.text = prefs.getString('clientName') ?? prefs.getString('name') ?? prefs.getString('fullName') ?? user?.displayName ?? '';
    _clientPhoneCtrl.text = prefs.getString('clientPhone') ?? prefs.getString('phone') ?? prefs.getString('phoneNumber') ?? user?.phoneNumber ?? '';
    _clientEmailCtrl.text = prefs.getString('clientEmail') ?? prefs.getString('email') ?? user?.email ?? '';
    if (mounted) setState(() {});
  }

  // ===== READ PUBLIC - EVERY CLIENT SEE SAME NURSES =====
  Future<void> _loadPublicNurses() async {
    if (mounted) setState(() => _loadingNurses = true);
    final Map<String, Map<String, dynamic>> merged = {};

    // RTDB public - onlineNurses
    try {
      final snap = await FirebaseDatabase.instance.ref('onlineNurses').get();
      if (snap.exists && snap.value is Map) {
        (snap.value as Map).forEach((k, v) {
          if (v is Map) {
            final m = Map<String, dynamic>.from(v);
            m['id'] = k.toString();
            m['nurseId'] = k.toString();
            merged[k.toString()] = m;
          }
        });
      }
    } catch (_) {}

    // RTDB public - nurses (for nurses not online but approved)
    try {
      final snap = await FirebaseDatabase.instance.ref('nurses').get();
      if (snap.exists && snap.value is Map) {
        (snap.value as Map).forEach((k, v) {
          if (v is Map) {
            final m = Map<String, dynamic>.from(v);
            m['id'] = k.toString();
            m['nurseId'] = k.toString();
            if (!merged.containsKey(k.toString())) merged[k.toString()] = m;
            else merged[k.toString()]!.addAll(m);
          }
        });
      }
    } catch (_) {}

    // Firestore public - nurses + approved_nurses
    try {
      final fs = FirebaseFirestore.instance;
      final s1 = await fs.collection('nurses').get();
      for (final d in s1.docs) {
        final m = Map<String, dynamic>.from(d.data());
        m['id'] = d.id;
        m['nurseId'] = d.id;
        if (!merged.containsKey(d.id)) merged[d.id] = m;
        else merged[d.id]!.addAll(m);
      }
      final s2 = await fs.collection('approved_nurses').get();
      for (final d in s2.docs) {
        final m = Map<String, dynamic>.from(d.data());
        m['id'] = d.id;
        m['nurseId'] = d.id;
        if (!merged.containsKey(d.id)) merged[d.id] = m;
        else merged[d.id]!.addAll(m);
      }
    } catch (_) {}

    // Only show available / online / approved nurses
    _nurses = merged.values.where((n) {
      final status = (n['status'] ?? '').toString().toLowerCase();
      final avail = (n['availability'] ?? '').toString().toLowerCase();
      final isBusy = n['isBusy'] == true;
      if (isBusy) return false;
      if (status == 'busy') return false;
      if (status == 'suspended' || status == 'blocked') return false;
      if (avail == 'offline') return false;
      return true;
    }).toList();

    _nurses.sort((a, b) => (_num(b['ratingAvg'] ?? b['rating'] ?? 0)).compareTo(_num(a['ratingAvg'] ?? a['rating'] ?? 0)));

    if (mounted) setState(() => _loadingNurses = false);
  }

  // ===== READ PUBLIC RATES - CEO SETS AM =====
  Future<void> _loadPublicRates() async {
    try {
      final snap = await FirebaseDatabase.instance.ref('ceoPricing').get();
      if (snap.exists && snap.value is Map) {
        final v = snap.value as Map;
        _ratePerDay = _num(v['ratePerDay'] ?? v['dailyRate'] ?? v['pricePerDay'] ?? 0);
        _ceoFeePercent = _num(v['ceoFeePercent'] ?? 20);
        if (_ceoFeePercent <= 0) _ceoFeePercent = 20;
      }
    } catch (_) {}
    try {
      final snap2 = await FirebaseDatabase.instance.ref('config/rates').get();
      if (snap2.exists && snap2.value is Map) {
        final v = snap2.value as Map;
        if (_ratePerDay == 0) _ratePerDay = _num(v['ratePerDay'] ?? v['dailyRate'] ?? 0);
      }
    } catch (_) {}
    if (_ratePerDay == 0) _ratePerDay = 150; // fallback if CEO never set
    if (mounted) setState(() {});
  }

  double _num(dynamic x) {
    if (x == null) return 0;
    if (x is num) return x.toDouble();
    return double.tryParse(x.toString()) ?? 0;
  }

  // ===== CALC ONLY - NO TIMER, NO RATING =====
  Map<String, double> _calc() {
    final nurseRate = _selectedNurse != null ? _num(_selectedNurse!['ratePerDay'] ?? _selectedNurse!['dailyRate'] ?? _selectedNurse!['price'] ?? _ratePerDay) : _ratePerDay;
    final rate = nurseRate > 0 ? nurseRate : _ratePerDay;
    final total = rate * _days;
    final ceoFee = total * (_ceoFeePercent / 100);
    final nurseCash = total - ceoFee;
    final payNow = ceoFee; // Client pays CEO fee (20%) via Paystack now
    final payLater = nurseCash; // Client pays nurse 80% cash later
    return {
      'ratePerDay': rate,
      'total': total,
      'ceoFee': ceoFee,
      'nurseCash': nurseCash,
      'payNow': payNow,
      'payLater': payLater,
    };
  }

  bool _valid() {
    if (_selectedNurse == null) return false;
    if (_clientNameCtrl.text.trim().isEmpty) return false;
    if (_clientPhoneCtrl.text.trim().isEmpty) return false;
    if (_clientEmailCtrl.text.trim().isEmpty) return false;
    if (_patientNameCtrl.text.trim().isEmpty) return false;
    if (_patientLocationCtrl.text.trim().isEmpty) return false;
    if (_days < 1) return false;
    return true;
  }

  // ===== PAYSTACK 20% - THEN SAVE PRIVATE + CEO =====
  Future<void> _payNow() async {
    if (!_valid()) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Select nurse + fill all fields')));
      return;
    }
    final calc = _calc();
    if (mounted) setState(() => _paying = true);

    // --- Call your Paystack function here ---
    // Replace this with your real Paystack checkout.
    // It must return paystackRef on success, null on fail.
    final paystackRef = await _payWithPaystack(
      amount: calc['payNow']!,
      email: _clientEmailCtrl.text.trim(),
      nurseName: _selectedNurse!['name'] ?? 'Nurse',
    );

    if (mounted) setState(() => _paying = false);
    if (paystackRef == null) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Payment failed / cancelled')));
      return;
    }
    await _saveBooking(paystackRef, calc);
  }

  Future<String?> _payWithPaystack({required double amount, required String email, required String nurseName}) async {
    // TODO: Put your real Paystack code here (paystack_pay plugin / webview / inline).
    // For now, confirm dialog to simulate success in test.
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Pay 20% (CEO Fee)'),
        content: Text('Pay GHS ${amount.toStringAsFixed(0)} for $nurseName via Paystack?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Pay Now')),
        ],
      ),
    );
    if (ok != true) return null;
    return 'PSK_${DateTime.now().millisecondsSinceEpoch}';
  }
    // ===== SAVE - PRIVATE + CEO ONLY =====
  Future<void> _saveBooking(String paystackRef, Map<String, double> calc) async {
    if (_selectedNurse == null) return;
    final bookingId = 'BK_${DateTime.now().millisecondsSinceEpoch}';
    final now = DateTime.now().millisecondsSinceEpoch;
    final nurseId = (_selectedNurse!['nurseId'] ?? _selectedNurse!['id'] ?? '').toString();
    final nurseName = (_selectedNurse!['name'] ?? _selectedNurse!['fullName'] ?? 'Nurse').toString();
    final nursePhone = (_selectedNurse!['phone'] ?? '').toString();
    final nursePhoto = (_selectedNurse!['photo'] ?? _selectedNurse!['photoUrl'] ?? '').toString();

    final booking = {
      'bookingId': bookingId,
      'id': bookingId,
      'key': bookingId,
      'clientName': _clientNameCtrl.text.trim(),
      'clientId': FirebaseAuth.instance.currentUser?.uid ?? '',
      'clientUid': FirebaseAuth.instance.currentUser?.uid ?? '',
      'clientEmail': _clientEmailCtrl.text.trim(),
      'clientPhone': _clientPhoneCtrl.text.trim(),
      'patientName': _patientNameCtrl.text.trim(),
      'patientLocation': _patientLocationCtrl.text.trim(),
      'notes': _notesCtrl.text.trim(),
      'serviceType': _serviceType,
      'days': _days,
      'durationDays': _days,
      'nurseId': nurseId,
      'nurseName': nurseName,
      'nursePhone': nursePhone,
      'nursePhoto': nursePhoto,
      'ratePerDay': calc['ratePerDay'],
      'amount': calc['total'],
      'total': calc['total'],
      'totalAmount': calc['total'],
      'ceoFee': calc['ceoFee'],
      'amountPaid': calc['payNow'],
      'nurseCash': calc['nurseCash'],
      'nurseCashAmount': calc['nurseCash'],
      'payNow': calc['payNow'],
      'payLater': calc['payLater'],
      'currency': _currency,
      'paymentMethod': 'paystack_20_inline',
      'paystackRef': paystackRef,
      'status': 'pending',
      'paymentStatus': 'paid',
      'paid': true,
      'cash80Paid': false,
      'rated': false,
      'createdAt': now,
      'time': now,
    };

    final db = FirebaseDatabase.instance;
    final fs = FirebaseFirestore.instance;
    final emailKey = _clientEmailCtrl.text.trim().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');
    final clientUid = FirebaseAuth.instance.currentUser?.uid ?? '';

    try {
      // 1. CLIENT PRIVATE - only this client
      await db.ref('bookingsByClient/$emailKey/$bookingId').set(booking);
      await db.ref('clientBookings/$emailKey/$bookingId').set(booking);
      if (clientUid.isNotEmpty) {
        await db.ref('bookingsByClient/$clientUid/$bookingId').set(booking);
        await db.ref('clientBookings/$clientUid/$bookingId').set(booking);
      }

      // 2. SELECTED NURSE PRIVATE ONLY - other nurses see 0
      await db.ref('bookingsByNurse/$nurseId/$bookingId').set(booking);
      await db.ref('nurseBookings/$nurseId/$bookingId').set(booking);

      // 3. CEO - SEE ALL + NOTIFICATION + PROGRESS
      await db.ref('ceoBookings/$bookingId').set(booking);
      await db.ref('ceoNotifications/$bookingId').set({
        'bookingId': bookingId,
        'type': 'new_booking',
        'status': 'pending',
        'clientName': booking['clientName'],
        'nurseName': nurseName,
        'message': 'New Booking $bookingId - ${booking['clientName']} booked $nurseName - Pending',
        'seen': false,
        'createdAt': now,
      });
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Save failed: $e')));
      return;
    }

    // Firestore backup - same 3 places, private + CEO only
    try {
      final fsBooking = Map<String, dynamic>.from(booking);
      fsBooking['visibleToNurseId'] = nurseId;
      await fs.collection('bookingsByClient').doc(emailKey).collection('bookings').doc(bookingId).set(fsBooking);
      await fs.collection('bookingsByNurse').doc(nurseId).collection('bookings').doc(bookingId).set(fsBooking);
      await fs.collection('job_offers').doc(nurseId).collection('offers').doc(bookingId).set(fsBooking);
      await fs.collection('ceoBookings').doc(bookingId).set(fsBooking);
      await fs.collection('ceoNotifications').doc(bookingId).set({
        'bookingId': bookingId, 'type': 'new_booking', 'status': 'pending', 'seen': false, 'createdAt': now,
      });
    } catch (_) {}

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('20% paid - Booking $bookingId Pending - Go to My Bookings')));
    Navigator.pushNamed(context, '/my-bookings');
  }

  // ===== UI - PUBLIC NURSES + FORM + CALC =====
  @override
  Widget build(BuildContext context) {
    final calc = _calc();
    return Scaffold(
      appBar: AppBar(title: const Text('Book a Nurse'), backgroundColor: const Color(0xFFD81B60), foregroundColor: Colors.white),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          const Text('Select Nurse (Public - Every Client See Same List)', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          if (_loadingNurses)
            const Center(child: CircularProgressIndicator())
          else if (_nurses.isEmpty)
            const Text('No nurses online now. Try again later.')
          else
            ..._nurses.map((n) => _nurseCard(n)),
          const SizedBox(height: 16),
          const Text('Your Details', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          TextField(controller: _clientNameCtrl, decoration: const InputDecoration(labelText: 'Your Name', border: OutlineInputBorder())),
          const SizedBox(height: 8),
          TextField(controller: _clientPhoneCtrl, decoration: const InputDecoration(labelText: 'Your Phone', border: OutlineInputBorder()), keyboardType: TextInputType.phone),
          const SizedBox(height: 8),
          TextField(controller: _clientEmailCtrl, decoration: const InputDecoration(labelText: 'Your Email', border: OutlineInputBorder()), keyboardType: TextInputType.emailAddress),
          const SizedBox(height: 16),
          const Text('Patient Details', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          TextField(controller: _patientNameCtrl, decoration: const InputDecoration(labelText: 'Patient Name', border: OutlineInputBorder())),
          const SizedBox(height: 8),
          TextField(controller: _patientLocationCtrl, decoration: const InputDecoration(labelText: 'Patient Location', border: OutlineInputBorder())),
          const SizedBox(height: 8),
          TextField(controller: _notesCtrl, decoration: const InputDecoration(labelText: 'Notes (optional)', border: OutlineInputBorder()), maxLines: 2),
          const SizedBox(height: 16),
          Row(children: [
            const Text('Service: '),
            DropdownButton<String>(
              value: _serviceType,
              items: const [
                DropdownMenuItem(value: 'Home Care', child: Text('Home Care')),
                DropdownMenuItem(value: 'Hospital Care', child: Text('Hospital Care')),
                DropdownMenuItem(value: 'Elderly Care', child: Text('Elderly Care')),
              ],
              onChanged: (v) => setState(() => _serviceType = v ?? 'Home Care'),
            ),
            const Spacer(),
            const Text('Days: '),
            IconButton(onPressed: () => setState(() => _days = (_days - 1).clamp(1, 30)), icon: const Icon(Icons.remove_circle_outline)),
            Text('$_days', style: const TextStyle(fontWeight: FontWeight.bold)),
            IconButton(onPressed: () => setState(() => _days = (_days + 1).clamp(1, 30)), icon: const Icon(Icons.add_circle_outline)),
          ]),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: Colors.pink.shade50, borderRadius: BorderRadius.circular(12)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Nurse: ${_selectedNurse?['name'] ?? _selectedNurse?['fullName'] ?? 'Not selected'}', style: const TextStyle(fontWeight: FontWeight.bold)),
              Text('Rate per day: $_currency ${calc['ratePerDay']!.toStringAsFixed(0)} x $_days days'),
              Text('Total: $_currency ${calc['total']!.toStringAsFixed(0)}'),
              Text('Pay Now (20% CEO Fee via Paystack): $_currency ${calc['payNow']!.toStringAsFixed(0)}', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.green)),
              Text('Pay Later (80% Cash to Nurse): $_currency ${calc['payLater']!.toStringAsFixed(0)}', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.orange)),
            ]),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _paying ? null : _payNow,
              style: ElevatedButton.styleFrom(backgroundColor: Colors.green, padding: const EdgeInsets.all(16)),
              child: Text(_paying ? 'Paying...' : 'Pay 20% Now - GHS ${calc['payNow']!.toStringAsFixed(0)}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ),
          const SizedBox(height: 8),
          const Text('After payment, go to My Bookings to see progress. Nurse go see job in My Job Offer. CEO go see notification + progress.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: Colors.grey)),
        ],
      ),
    );
  }

  Widget _nurseCard(Map<String, dynamic> n) {
    final id = (n['nurseId'] ?? n['id'] ?? '').toString();
    final selected = _selectedNurse != null && (_selectedNurse!['nurseId'] ?? _selectedNurse!['id']) == id;
    final rating = _num(n['ratingAvg'] ?? n['rating'] ?? n['averageRating'] ?? 0);
    final rate = _num(n['ratePerDay'] ?? n['dailyRate'] ?? n['price'] ?? _ratePerDay);
    // FIX: safe initial - no crash if name empty
    final nurseName = (n['name'] ?? n['fullName'] ?? 'Nurse').toString();
    final initial = nurseName.isNotEmpty ? nurseName.substring(0, 1).toUpperCase() : 'N';
    final photoUrl = (n['photo'] ?? n['photoUrl'] ?? '').toString();
    return Card(
      color: selected ? Colors.green.shade50 : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: selected ? Colors.green : Colors.grey.shade300, width: selected ? 2 : 1)),
      child: ListTile(
        leading: CircleAvatar(
          backgroundImage: photoUrl.isNotEmpty ? NetworkImage(photoUrl) : null,
          child: photoUrl.isEmpty ? Text(initial) : null,
        ),
        title: Text(nurseName, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text('⭐ $rating • $_currency ${rate.toStringAsFixed(0)}/day • ${n['location'] ?? ''}'),
        trailing: selected ? const Icon(Icons.check_circle, color: Colors.green) : const Icon(Icons.radio_button_unchecked),
        onTap: () => setState(() => _selectedNurse = Map<String, dynamic>.from(n)),
      ),
    );
  }
}
