import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

/// iPhone only, hidden on Android and Web.
class AppleSignInButton extends StatelessWidget {
  const AppleSignInButton({super.key, this.onSuccess});
  final VoidCallback? onSuccess;

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) {
      return const SizedBox.shrink();
    }
    return SizedBox(
      width: double.infinity,
      height: 50,
      child: SignInWithAppleButton(
        onPressed: () async {
          try {
            final credential = await SignInWithApple.getAppleIDCredential(
              scopes: [
                AppleIDAuthorizationScopes.email,
                AppleIDAuthorizationScopes.fullName,
              ],
            );
            final oauth = OAuthProvider('apple.com').credential(
              idToken: credential.identityToken,
              accessToken: credential.authorizationCode,
            );
            await FirebaseAuth.instance.signInWithCredential(oauth);
            onSuccess?.call();
          } catch (e) {
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('Apple sign in failed: $e')),
              );
            }
          }
        },
      ),
    );
  }
}
