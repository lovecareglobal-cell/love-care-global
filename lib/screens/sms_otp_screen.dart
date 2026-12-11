import 'dart:async';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

// sms_otp_screen.dart - REPLACES old OTP screen that used Firebase verifyPhoneNumber
// USE: Navigator.push(context, MaterialPageRoute(builder: (_) => SmsOtpScreen(
//   phone: phone, // e.g. +233...
//   onVerified: () { /* save client profile + go to dashboard */ },
// )));
// pubspec.yaml: add  cloud_functions: ^5.6.0  then  flutter pub get
// NO verifyPhoneNumber / NO PhoneAuthProvider / NO reCAPTCHA in this file.
// Calls index.js sendOtp / verifyOtp which send via Arkesel (+233) / Twilio (rest of world).

class SmsOtpScreen extends StatefulWidget {
  final String phone;
  final VoidCallback onVerified;
  const SmsOtpScreen({super.key, required this.phone, required this.onVerified});

  @override
  State<SmsOtpScreen> createState() => _SmsOtpScreenState();
}

class _SmsOtpScreenState extends State<SmsOtpScreen> {
  static const pink = Color(0xFFC2185B);
  final List<TextEditingController> _c = List.generate(6, (_) => TextEditingController());
  final List<FocusNode> _f = List.generate(6, (_) => FocusNode());
  bool _sending = true;
  bool _verifying = false;
  String _msg = '';
  int _resendIn = 30;
  Timer? _timer;

  String get _code => _c.map((e) => e.text).join();

  @override
  void initState() {
    super.initState();
    _sendOtp();
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final x in _c) x.dispose();
    for (final x in _f) x.dispose();
    super.dispose();
  }

  void _startResendTimer() {
    _timer?.cancel();
    setState(() => _resendIn = 30);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (_resendIn <= 1) { t.cancel(); setState(() => _resendIn = 0); return; }
      setState(() => _resendIn--);
    });
  }

  Future<void> _sendOtp() async {
    setState(() { _sending = true; _msg = ''; });
    try {
      final res = await FirebaseFunctions.instance
          .httpsCallable('sendOtp')
          .call({'phone': widget.phone});
      final d = (res.data is Map) ? Map<String, dynamic>.from(res.data as Map) : <String, dynamic>{};
      if (d['ok'] == true) {
        setState(() => _msg = 'SMS OTP sent to ${widget.phone}. Enter 6-digit code.');
        _startResendTimer();
      } else if (d['reason'] == 'wait') {
        setState(() => _msg = 'Wait ${d['retryIn'] ?? 30}s before resending.');
        _startResendTimer();
      } else {
        // Most common: functions not deployed yet, or Arkesel wallet = 0
        setState(() => _msg = (d['message'] ?? 'SMS failed. Check Arkesel balance, then tap Resend.').toString());
      }
    } on FirebaseFunctionsException catch (e) {
      if (e.code == 'not-found' || e.code == 'unavailable') {
        setState(() => _msg = 'sendOtp not found. Deploy functions/index.js first, then Resend.');
      } else {
        setState(() => _msg = 'Send failed: ${e.message ?? e.code}');
      }
    } catch (e) {
      setState(() => _msg = 'Send failed: $e');
    }
    setState(() => _sending = false);
  }

  Future<void> _verify() async {
    if (_code.length != 6) { setState(() => _msg = 'Enter 6-digit code.'); return; }
    setState(() { _verifying = true; _msg = ''; });
    try {
      final res = await FirebaseFunctions.instance
          .httpsCallable('verifyOtp')
          .call({'phone': widget.phone, 'code': _code});
      final d = (res.data is Map) ? Map<String, dynamic>.from(res.data as Map) : <String, dynamic>{};
      if (d['ok'] == true) {
        widget.onVerified();
      } else {
        setState(() => _msg = (d['message'] ?? 'Wrong code. Try again.').toString());
      }
    } on FirebaseFunctionsException catch (e) {
      setState(() => _msg = 'Verify failed: ${e.message ?? e.code}');
    } catch (e) {
      setState(() => _msg = 'Verify failed: $e');
    }
    setState(() => _verifying = false);
  }

  void _onChanged(int i, String v) {
    if (v.length == 1 && i < 5) _f[i + 1].requestFocus();
    if (v.isEmpty && i > 0) _f[i - 1].requestFocus();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF3B0A1E),
      appBar: AppBar(
        backgroundColor: pink,
        title: const Text('Enter SMS OTP', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            const SizedBox(height: 20),
            const Icon(Icons.sms, size: 80, color: pink),
            const SizedBox(height: 16),
            Text('We sent 6-digit SMS code to\n${widget.phone}',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text('Check your SMS. Enter code below.',
                style: TextStyle(color: Colors.white60)),
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: List.generate(6, (i) {
                return SizedBox(
                  width: 48,
                  child: TextField(
                    controller: _c[i],
                    focusNode: _f[i],
                    keyboardType: TextInputType.number,
                    maxLength: 1,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold),
                    decoration: InputDecoration(
                      counterText: '',
                      filled: true,
                      fillColor: Colors.white12,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: pink, width: 2)),
                    ),
                    onChanged: (v) => _onChanged(i, v),
                  ),
                );
              }),
            ),
            const SizedBox(height: 16),
            if (_msg.isNotEmpty)
              Text(_msg, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: pink, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                onPressed: _verifying ? null : _verify,
                child: Text(_verifying ? 'VERIFYING...' : 'VERIFY SMS OTP',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              ),
            ),
            const SizedBox(height: 16),
            TextButton(
              onPressed: (_resendIn > 0 || _sending) ? null : _sendOtp,
              child: Text(_resendIn > 0 ? 'Resend SMS in $_resendIn s' : 'Resend SMS',
                  style: TextStyle(color: _resendIn > 0 ? Colors.white38 : Colors.white)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel Registration', style: TextStyle(color: Colors.redAccent)),
            ),
          ],
        ),
      ),
    );
  }
}
