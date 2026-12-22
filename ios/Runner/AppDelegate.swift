import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';

// Add beside Google / Phone OTP buttons. Shows ONLY on iPhone.
class AppleSignInButton extends StatelessWidget {
  final VoidCallback? onSuccess;
  const AppleSignInButton({super.key, this.onSuccess});
  @override
  Widget build(BuildContext context) {
    if (kIsWeb || !Platform.isIOS) return const SizedBox.shrink();
    return SizedBox(width: double.infinity, child: ElevatedButton.icon(
      style: ElevatedButton.styleFrom(backgroundColor: Colors.black, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 14)),
      icon: const Icon(Icons.apple),
      label: const Text('Sign in with Apple'),
      onPressed: () async {
        try {
          final provider = AppleAuthProvider()..addScope('email')..addScope('name');
          await FirebaseAuth.instance.signInWithProvider(provider);
          if (!context.mounted) return;
          if (onSuccess != null) { onSuccess!(); }
          else { Navigator.pushNamedAndRemoveUntil(context, '/home', (r) => false); }
        } catch (e) {
          if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Apple sign in failed: $e')));
        }
      },
    ));
  }
}
