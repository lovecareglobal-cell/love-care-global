import 'package:flutter/material.dart';

// Client dashboard now uses the same screen as main home (GuestMapHomePage in main.dart).
// This file is kept only so the import in main.dart does not break.
class ClientDashboardScreen extends StatelessWidget {
  const ClientDashboardScreen({super.key});
  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) Navigator.pushReplacementNamed(context, '/client-dashboard');
    });
    return const Scaffold(body: Center(child: CircularProgressIndicator()));
  }
}
