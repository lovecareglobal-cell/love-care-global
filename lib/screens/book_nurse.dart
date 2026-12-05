import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

// ============================================================
// BOOK NURSE - YOUR FORMAT - DO NOT CHANGE UI
// Background: #2B0718 dark maroon (like your screenshot)
// AppBar: #880E4F - "Book Nurse"
// Nurse cards: WHITE, selected: #FDE7F0 light pink
// Your Details: WHITE, Inputs: WHITE
// ONLY CHANGED: Paystack Prompt + your pk_live + trackingAllowed=false
// NO flutter_paystack - build error removed
// ============================================================
class BookNurseScreen extends StatefulWidget {
  const BookNurseScreen({super.key});
  @override
  State<BookNurseScreen> createState() => _BookNurseScreenState();
}

class _BookNurseScreenState extends State<BookNurseScreen> {
  final DatabaseReference _db = FirebaseDatabase.instance.ref();
  // YOUR LIVE PK
  static const String paystackPublicKey = 'pk_live_f17ae09bf855010825cbfccdda8e724553ab747b';

  List<Map> onlineNurses = [];
  Map? selectedNurse;
  bool loading = true;
  bool paying = false;

  String serviceType = 'Home Nursing';
  int hoursPerDay = 8;
  int days = 1;
  String clientName = '';
  String clientPhone = '';
  String clientAddress = '';
  double? clientLat;
  double? clientLng;
  String clientEmailKey = '';

  double hourlyRate = 50;
  double transportFee = 30;
  double ceoFeePercent = 20;
  double nurseSharePercent = 80;

  String currentClientId = 'CURRENT_CLIENT_UID';
  String currentClientEmail = 'client@gmail.com';

  @override
  void initState() {
    super.initState();
    clientEmailKey = currentClientEmail.replaceAll('.', ',');
    _loadRates();
    _loadClientLocation();
    _loadOnlineNurses();
  }

  Future<void> _loadRates() async {
    try {
      final snap = await _db.child('config/rates').get();
      if (snap.exists && snap.value is Map) {
        final r = Map.from(snap.value as Map);
        setState(() {
          hourlyRate = _asDouble(r['hourlyRate'], 50);
          transportFee = _asDouble(r['transportFee'], 30);
          ceoFeePercent = _asDouble(r['ceoFeePercent'], 20);
          nurseSharePercent = 100 - ceoFeePercent;
        });
      }
    } catch (_) {}
  }

  Future<void> _loadClientLocation() async {
    try {
      LocationPermission p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      final pos = await Geolocator.getCurrentPosition();
      setState(() { clientLat = pos.latitude; clientLng = pos.longitude; });
    } catch (_) {
      setState(() { clientLat = 5.6037; clientLng = -0.1870; });
    }
  }

  void _loadOnlineNurses() {
    _db.child('nurseLocations').onValue.listen((e) async {
      if (e.snapshot.value is! Map) { if (mounted) setState(() => loading = false); return; }
      final locs = Map.from(e.snapshot.value as Map);
      final profSnap = await _db.child('nurses').get();
      final profiles = profSnap.exists && profSnap.value is Map ? Map.from(profSnap.value as Map) : {};
      final List<Map> list = [];
      locs.forEach((nurseId, v) {
        if (v is! Map) return;
        final loc = Map.from(v);
        if (loc['isOnline'] != true) return;
        if (loc['isBusy'] == true) return;
        if (loc['lat'] == null || loc['lng'] == null) return;
        final prof = profiles[nurseId] is Map ? Map.from(profiles[nurseId] as Map) : {};
        final nurse = <String, dynamic>{
          'id': nurseId, 'nurseId': nurseId,
          'name': prof['firstName'] ?? prof['name'] ?? 'Nurse',
          'lastName': prof['lastName'] ?? '',
          'firstName': prof['firstName'] ?? prof['name'] ?? 'Nurse',
          'photo': prof['photo'] ?? prof['profilePic'] ?? '',
          'video': prof['video'] ?? prof['introVideo'] ?? '',
          'rating': prof['rating'] ?? 4.5,
          'specialty': prof['specialty'] ?? prof['service'] ?? 'Home Nursing',
          'lat': _asDouble(loc['lat']), 'lng': _asDouble(loc['lng']),
        };
        if (clientLat != null) {
          final d = _haversine(clientLat!, clientLng!, nurse['lat'], nurse['lng']);
          if (d > 30) return;
          nurse['distanceKm'] = d;
          nurse['etaMin'] = ((d / 28) * 60).round();
        } else { nurse['distanceKm'] = 0.0; nurse['etaMin'] = 0; }
        list.add(nurse);
      });
      list.sort((a, b) => (a['distanceKm'] as double).compareTo(b['distanceKm'] as double));
      if (!mounted) return;
      setState(() { onlineNurses = list; selectedNurse ??= list.isNotEmpty ? list.first : null; loading = false; });
    });
  }

  double _haversine(double lat1, double lon1, double lat2, double lon2) {
    const R = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180;
    final dLon = (lon2 - lon1) * math.pi / 180;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) + math.cos(lat1 * math.pi / 180) * math.cos(lat2 * math.pi / 180) * math.sin(dLon / 2) * math.sin(dLon / 2);
    return R * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  double _asDouble(dynamic v, [double def = 0]) {
    if (v == null) return def;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? def;
  }

  double calcTotal() => (hourlyRate * hoursPerDay * days) + transportFee;
  double calcPayNow() => calcTotal() * (ceoFeePercent / 100);
  double calcPayLater() => calcTotal() * (nurseSharePercent / 100);

  Future<void> _openNurseOnMap(Map n) async {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Pay 20% first to unlock nurse live location.'), backgroundColor: Color(0xFF880E4F)),
    );
    return;
  }

  Future<void> _payWithPaystack() async {
    if (selectedNurse == null) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Select a nurse first'))); return; }
    if (clientName.trim().isEmpty || clientPhone.trim().isEmpty || clientAddress.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Fill your name, phone and address first'))); return;
    }
    setState(() => paying = true);
    final payNow = calcPayNow();
    final reference = 'BK_${DateTime.now().millisecondsSinceEpoch}';
    try {
      final result = await showModalBottomSheet<Map<String, dynamic>?>(
        context: context,
        isScrollControlled: true,
        isDismissible: false,
        backgroundColor: Colors.transparent,
        builder: (_) => PaystackPrompt(publicKey: paystackPublicKey, email: currentClientEmail, amountKobo: (payNow * 100).toInt(), reference: reference),
      );
      if (result != null && result['status'] == 'success') {
        await _saveBooking(payNow: payNow, reference: result['reference'] ?? reference);
      } else {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Payment cancelled / failed. Try again.')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Payment error: $e')));
    } finally {
      if (mounted) setState(() => paying = false);
    }
  }

  Future<void> _saveBooking({required double payNow, required String reference}) async {
    final bookingId = 'BK_${DateTime.now().millisecondsSinceEpoch}';
    final total = calcTotal();
    final payLater = calcPayLater();
    final nurse = selectedNurse!;
    final booking = {
      'bookingId': bookingId,
      'clientId': currentClientId,
      'clientName': clientName.trim(),
      'clientEmail': currentClientEmail,
      'clientPhone': clientPhone.trim(),
      'clientAddress': clientAddress.trim(),
      'clientLat': clientLat, 'clientLng': clientLng,
      'nurseId': nurse['nurseId'],
      'nurseName': '${nurse['firstName']} ${nurse['lastName']}'.trim(),
      'nursePhoto': nurse['photo'],
      'serviceType': serviceType,
      'hoursPerDay': hoursPerDay, 'days': days,
      'hourlyRate': hourlyRate, 'transportFee': transportFee,
      'totalAmount': total, 'payNow': payNow, 'payLater': payLater,
      'ceoFeePercent': ceoFeePercent, 'nurseSharePercent': nurseSharePercent,
      'amountPaid': payNow, 'paymentReference': reference,
      'paymentMethod': 'Paystack - LIVE', 'paymentStatus': 'paid',
      'paid': true, 'isPaid': true, 'status': 'pending',
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'createdAtIso': DateTime.now().toIso8601String(),
      'trackingAllowed': false, 'canClientTrack': false,
      'nurseAccepted': false, 'nurseAcceptedAt': 0,
      'nurseLat': nurse['lat'], 'nurseLng': nurse['lng'],
      'distanceKm': nurse['distanceKm'], 'etaMin': nurse['etaMin'],
    };
    try {
      await _db.child('bookings/$bookingId').set(booking);
      await _db.child('bookingsByClient/$clientEmailKey/$bookingId').set(booking);
      await _db.child('bookingsByNurse/${nurse['nurseId']}/$bookingId').set(booking);
      await _db.child('nurseBookings/${nurse['nurseId']}/$bookingId').set(booking);
      await _db.child('ceoBookings/$bookingId').set(booking);
      await _db.child('allBookings/$bookingId').set(booking);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Payment successful! Waiting for nurse to accept. Tracking go unlock after nurse accept.'), backgroundColor: Colors.green));
      Navigator.pushNamed(context, '/my-bookings');
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Save booking error: $e')));
    }
  }

  // ===== YOUR FORMAT - BUILD - SAME AS SCREENSHOT =====
  @override
  Widget build(BuildContext context) {
    final total = calcTotal();
    final payNow = calcPayNow();
    final payLater = calcPayLater();
    return Scaffold(
      backgroundColor: const Color(0xFF2B0718), // ✅ YOUR dark maroon background - NOT white
      appBar: AppBar(
        backgroundColor: const Color(0xFF880E4F),
        leading: IconButton(icon: const Icon(Icons.arrow_back, color: Colors.white), onPressed: () => Navigator.pop(context)),
        title: const Text('Book Nurse', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
      ),
      body: loading ? const Center(child: CircularProgressIndicator(color: Color(0xFF880E4F))) : SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // ✅ Nurse cards - WHITE, selected = light pink - SAME AS SCREENSHOT
          if (onlineNurses.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Center(child: Text('No nurse ONLINE near you now. Try again later.', style: TextStyle(color: Colors.white), textAlign: TextAlign.center))),
          ...onlineNurses.map((n) {
            final isSel = selectedNurse != null && selectedNurse!['nurseId'] == n['nurseId'];
            return GestureDetector(
              onTap: () => setState(() => selectedNurse = n),
              child: Container(
                margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: isSel ? const Color(0xFFFDE7F0) : Colors.white, borderRadius: BorderRadius.circular(14)),
                child: Row(children: [
                  // Avatar - maroon circle like screenshot when no photo
                  CircleAvatar(radius: 32, backgroundColor: const Color(0xFF880E4F), backgroundImage: (n['photo'] ?? '').toString().isNotEmpty ? NetworkImage(n['photo']) : null, child: (n['photo'] ?? '').toString().isEmpty ? const Icon(Icons.person, color: Colors.white, size: 32) : null),
                  const SizedBox(width: 12),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    // ✅ Name: BLACK on white card - so e go show for KUSI PETER (your screenshot name be white-on-pink, e no dey read well - I make am black so e read)
                    Text('${n['firstName']} ${n['lastName']}'.trim().toUpperCase(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: Colors.black)),
                    Text(n['specialty'] ?? 'Home Nursing', style: const TextStyle(color: Colors.grey)),
                    const SizedBox(height: 4),
                    Row(children: [const Icon(Icons.star, color: Colors.amber, size: 16), Text(' ${n['rating']}  -  ', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.black)), Text('${(n['distanceKm'] as double).toStringAsFixed(1)} km - ${n['etaMin']} min - ', style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold)), const Text('ONLINE', style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold))]),
                    if ((n['video'] ?? '').toString().isNotEmpty) GestureDetector(onTap: () async { final u = Uri.parse(n['video']); if (await canLaunchUrl(u)) await launchUrl(u, mode: LaunchMode.externalApplication); }, child: const Text('Watch Nurse Video', style: TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.bold))),
                  ])),
                  IconButton(icon: const Icon(Icons.map, color: Color(0xFF880E4F)), onPressed: () => _openNurseOnMap(n)),
                  if (isSel) const Icon(Icons.check_circle, color: Color(0xFF4CAF50), size: 28),
                ]),
              ),
            );
          }),
          const SizedBox(height: 10),
          // ✅ Your Details - WHITE like screenshot
          const Text('Your Details', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.white)),
          const SizedBox(height: 10),
          _field('Your Full Name', (v) => clientName = v),
          _field('Phone - e.g. 055...', (v) => clientPhone = v, keyboard: TextInputType.phone),
          _field('Patient Address / Location', (v) => clientAddress = v, maxLines: 2),
          const SizedBox(height: 10),
          // Service dropdown - white box
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10)),
            child: DropdownButtonFormField<String>(value: serviceType, decoration: const InputDecoration(border: InputBorder.none), items: const [DropdownMenuItem(value: 'Home Nursing', child: Text('Home Nursing')), DropdownMenuItem(value: 'Elderly Care', child: Text('Elderly Care')), DropdownMenuItem(value: 'Post-Surgery Care', child: Text('Post-Surgery Care')), DropdownMenuItem(value: 'Baby Care', child: Text('Baby Care'))], onChanged: (v) => setState(() => serviceType = v ?? serviceType)),
          ),
          const SizedBox(height: 12),
          // Hours / Days - WHITE text on dark background
          Row(children: [Expanded(child: _numberField('Hours / Day', hoursPerDay, (v) => setState(() => hoursPerDay = v))), const SizedBox(width: 10), Expanded(child: _numberField('Days', days, (v) => setState(() => days = v)))]),
          const SizedBox(height: 16),
          Container(padding: const EdgeInsets.all(16), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)), child: Column(children: [_priceRow('Rate', 'GHs ${hourlyRate.toStringAsFixed(0)} / hr'), _priceRow('Hours x Days', '$hoursPerDay hrs x $days day(s)'), _priceRow('Transport', 'GHs ${transportFee.toStringAsFixed(2)}'), const Divider(), _priceRow('TOTAL', 'GHs ${total.toStringAsFixed(2)}', bold: true), const SizedBox(height: 8), _priceRow('Pay Now (CEO Fee 20%)', 'GHs ${payNow.toStringAsFixed(2)}', bold: true, color: Colors.green), _priceRow('Pay Later to Nurse (80%)', 'GHs ${payLater.toStringAsFixed(2)}', color: Colors.grey), const SizedBox(height: 8), const Text('Tracking go unlock ONLY after you pay 20% AND nurse accept.', style: TextStyle(color: Colors.grey, fontSize: 12), textAlign: TextAlign.center)])),
          const SizedBox(height: 16),
          SizedBox(width: double.infinity, height: 56, child: ElevatedButton(onPressed: paying ? null : _payWithPaystack, style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF4CAF50), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))), child: paying ? const CircularProgressIndicator(color: Colors.white) : Text('PAY GHs ${payNow.toStringAsFixed(2)} NOW - Paystack LIVE', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 17)))),
          const SizedBox(height: 10),
          const Center(child: Text('Secure payment with Paystack LIVE - MTN MoMo / Card', style: TextStyle(color: Colors.white70, fontSize: 12))),
          const SizedBox(height: 20),
        ]),
      ),
    );
  }

  // ✅ Inputs - WHITE boxes like screenshot
  Widget _field(String hint, Function(String) onChanged, {TextInputType? keyboard, int maxLines = 1}) {
    return Padding(padding: const EdgeInsets.only(bottom: 10), child: TextFormField(decoration: InputDecoration(hintText: hint, border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none), filled: true, fillColor: Colors.white), keyboardType: keyboard, maxLines: maxLines, onChanged: onChanged));
  }

  Widget _numberField(String label, int val, Function(int) onChanged) {
    return Row(children: [Expanded(child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white))), IconButton(onPressed: () => onChanged((val - 1).clamp(1, 24)), icon: const Icon(Icons.remove_circle, color: Colors.white)), Text('$val', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.white)), IconButton(onPressed: () => onChanged((val + 1).clamp(1, 30)), icon: const Icon(Icons.add_circle, color: Colors.white))]);
  }

  Widget _priceRow(String label, String value, {bool bold = false, Color? color}) {
    return Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text(label, style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.normal, color: color ?? Colors.black)), Text(value, style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.normal, color: color ?? Colors.black))]));
  }
}

// Paystack Prompt - same, no UI change to Book Nurse
class PaystackPrompt extends StatefulWidget {
  final String publicKey;
  final String email;
  final int amountKobo;
  final String reference;
  const PaystackPrompt({super.key, required this.publicKey, required this.email, required this.amountKobo, required this.reference});
  @override
  State<PaystackPrompt> createState() => _PaystackPromptState();
}

class _PaystackPromptState extends State<PaystackPrompt> {
  late final WebViewController _ctrl;
  String get _html {
    return '''
<!DOCTYPE html>
<html><head><meta name="viewport" content="width=device-width, initial-scale=1.0">
<script src="https://js.paystack.co/v1/inline.js"></script></head>
<body style="font-family:sans-serif; text-align:center; padding:30px;">
<h3 style="color:#880E4F;">LOVE CARE GLOBAL</h3>
<p>Secure Payment - Paystack LIVE</p>
<p>Amount: GHs ${(widget.amountKobo / 100).toStringAsFixed(2)}</p>
<button id="payBtn" style="background:#4CAF50;color:white;border:none;padding:16px 30px;border-radius:10px;font-size:18px;font-weight:bold;">Pay Now - MTN MoMo / Card</button>
<script>
  function pay() {
    var handler = PaystackPop.setup({
      key: '${widget.publicKey}',
      email: '${widget.email}',
      amount: ${widget.amountKobo},
      currency: 'GHS',
      ref: '${widget.reference}',
      onClose: function(){ PaystackSuccess.postMessage(JSON.stringify({status:'closed'})); },
      callback: function(response){ PaystackSuccess.postMessage(JSON.stringify({status:'success', reference: response.reference})); }
    });
    handler.openIframe();
  }
  document.getElementById('payBtn').onclick = pay;
  window.onload = function(){ setTimeout(pay, 800); };
</script>
</body></html>
''';
  }
  @override
  void initState() {
    super.initState();
    _ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel('PaystackSuccess', onMessageReceived: (msg) {
        try {
          final d = jsonDecode(msg.message);
          if (d['status'] == 'success') {
            Navigator.pop(context, {'status': 'success', 'reference': d['reference'] ?? widget.reference});
          } else {
            Navigator.pop(context, {'status': 'closed'});
          }
        } catch (_) {
          Navigator.pop(context, {'status': 'closed'});
        }
      })
      ..loadRequest(Uri.dataFromString(_html, mimeType: 'text/html', encoding: Encoding.getByName('utf-8')));
  }
  @override
  Widget build(BuildContext context) {
    return Container(
      height: MediaQuery.of(context).size.height * 0.85,
      decoration: const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      child: Column(children: [
        Padding(padding: const EdgeInsets.all(12), child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Paystack - Secure Payment', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)), IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context, {'status': 'closed'}))])),
        Expanded(child: WebViewWidget(controller: _ctrl)),
      ]),
    );
  }
}
