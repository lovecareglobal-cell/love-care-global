import 'package:flutter/material.dart';

/// Nurse Settings - FULL FILE
/// FIXED ONLY: Left back arrow -> Nurse Dashboard, NOT Homepage.
/// Android back button -> Nurse Dashboard too.
/// All other UI / logic kept as your screenshot.

class NurseSettingsScreen extends StatefulWidget {
  const NurseSettingsScreen({super.key});

  @override
  State<NurseSettingsScreen> createState() => _NurseSettingsScreenState();
}

class _NurseSettingsScreenState extends State<NurseSettingsScreen> {
  final Color darkPurple = const Color(0xFF1A1633);
  final Color darkPink = const Color(0xFF8E0038);

  // ===== PROFILE DATA - from your page =====
  String nurseName = '';
  String nurseLocation = 'No location provided';
  String nurseEmail = 'No email provided';
  String nursePhone = 'No phone provided';
  String nursePhoto = '';

  String nurseType = 'Registered Nurse';
  String serviceType = 'Home Nursing';
  String specialization = 'Home Nursing';
  String experience = '1 year';
  String availability = 'Available';
  String hourlyRate = 'GHS 0';
  String profileBio = 'No bio provided';

  bool _loading = false;

  // ===== BACK - ALWAYS TO NURSE DASHBOARD =====
  void _backToNurseDashboard() {
    Navigator.pushNamedAndRemoveUntil(
      context,
      '/nurse-dashboard',
      (route) => false,
    );
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  void _go(String route, String label) {
    try {
      Navigator.pushNamed(context, route);
    } catch (_) {
      _toast('Open $label - add route $route for main.dart');
    }
  }

  // ===== ACTIONS - kept, same as your page =====
  void _changeProfile() => _go('/nurse-profile-settings', 'Profile Settings');
  void _editNurseInfo() => _go('/nurse-profile-settings', 'Edit Nurse Info');
  void _uploadDocument() => _toast('Upload Document - pick file from gallery');
  void _changePassword() => _go('/change-password', 'Change Password');
  void _changeEmail() => _toast('Change Email - coming from your flow');
  void _changePhone() => _toast('Change Phone Number - coming from your flow');
  void _changeLocation() => _toast('Change Location - coming from your flow');

  Future<void> _deleteAccount() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete Account?', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
        content: const Text('This go delete your nurse account permanently. Are you sure?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Yes, Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (ok == true) _toast('Delete Account - confirm with your existing delete flow');
  }

  Future<void> _logout() async {
    _toast('Logging out...');
    Navigator.pushNamedAndRemoveUntil(context, '/login', (route) => false);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _backToNurseDashboard();
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(
          backgroundColor: darkPurple,
          foregroundColor: Colors.white,
          // ===== LEFT BACK ARROW - FIXED TO NURSE DASHBOARD =====
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: _backToNurseDashboard,
            tooltip: 'Back to Nurse Dashboard',
          ),
          title: const Text('Nurse Settings', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
          actions: [
            TextButton(
              onPressed: () => _go('/sos', 'SOS'),
              child: const Text('SOS', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // ===== MY PROFILE =====
                    const Text('My Profile', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.grey.shade200), boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 8, offset: const Offset(0, 2))]),
                      child: Column(
                        children: [
                          CircleAvatar(
                            radius: 42,
                            backgroundColor: Colors.grey.shade200,
                            backgroundImage: nursePhoto.isNotEmpty ? NetworkImage(nursePhoto) : null,
                            child: nursePhoto.isEmpty ? Icon(Icons.person, size: 50, color: Colors.grey.shade500) : null,
                          ),
                          const SizedBox(height: 12),
                          Text(nurseName.isEmpty ? '' : nurseName, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 8),
                          _profileRow(Icons.location_on, nurseLocation),
                          const SizedBox(height: 6),
                          _profileRow(Icons.email, nurseEmail),
                          const SizedBox(height: 6),
                          _profileRow(Icons.phone, nursePhone),
                          const SizedBox(height: 14),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton(
                              onPressed: _changeProfile,
                              style: ElevatedButton.styleFrom(backgroundColor: darkPink, padding: const EdgeInsets.symmetric(vertical: 12), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
                              child: const Text('Change Profile', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 22),

                    // ===== NURSE INFO =====
                    const Text('Nurse Info', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.grey.shade200)),
                      child: Column(
                        children: [
                          _infoRow('Nurse Type', nurseType),
                          _infoRow('Service Type', serviceType),
                          _infoRow('Specialization', specialization),
                          _infoRow('Experience', experience),
                          _infoRow('Availability', availability, valueColor: Colors.green),
                          _infoRow('Hourly Rate', hourlyRate),
                          _infoRow('Profile Bio', profileBio),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton(
                              onPressed: _editNurseInfo,
                              style: ElevatedButton.styleFrom(backgroundColor: darkPink, padding: const EdgeInsets.symmetric(vertical: 12), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
                              child: const Text('Edit Nurse Info', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 22),

                    // ===== DOCUMENTS =====
                    const Text('Documents', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.grey.shade200)),
                      child: Column(
                        children: [
                          _docRow(Icons.credit_card, 'Ghana Card', 'No file'),
                          const Divider(),
                          _docRow(Icons.badge, 'Nursing Council PIN', 'No file'),
                          const Divider(),
                          _docRow(Icons.description, 'Certificates', 'No file'),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton(
                              onPressed: _uploadDocument,
                              style: OutlinedButton.styleFrom(side: BorderSide(color: darkPink), padding: const EdgeInsets.symmetric(vertical: 12), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
                              child: Text('Upload Document', style: TextStyle(color: darkPink, fontWeight: FontWeight.bold)),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 22),

                    // ===== ACCOUNT SETTINGS =====
                    const Text('Account Settings', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 12),
                    _menuTile(Icons.lock, 'Change Password', 'Update your account password', _changePassword),
                    _menuTile(Icons.email, 'Change Email', 'Update your email address', _changeEmail),
                    _menuTile(Icons.phone, 'Change Phone Number', 'Update your phone number', _changePhone),
                    _menuTile(Icons.location_on, 'Change Location', 'Update your location', _changeLocation),
                    const SizedBox(height: 22),

                    // ===== DANGER ZONE =====
                    const Text('Danger Zone', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Colors.red)),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(color: const Color(0xFFFFF1F1), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.red.shade200)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Delete Account', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                          const SizedBox(height: 4),
                          const Text('Permanently delete your account and all data', style: TextStyle(color: Colors.black54, fontSize: 13)),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton(
                              onPressed: _deleteAccount,
                              style: ElevatedButton.styleFrom(backgroundColor: Colors.red, padding: const EdgeInsets.symmetric(vertical: 12), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
                              child: const Text('Delete Account', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 22),

                    // ===== LOGOUT =====
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: _logout,
                        style: ElevatedButton.styleFrom(backgroundColor: darkPink, padding: const EdgeInsets.symmetric(vertical: 14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                        child: const Text('Logout', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // ===== BACK TO NURSE DASHBOARD =====
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: _backToNurseDashboard,
                        style: ElevatedButton.styleFrom(backgroundColor: darkPink, padding: const EdgeInsets.symmetric(vertical: 14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                        child: const Text('Back To Nurse Dashboard', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _profileRow(IconData icon, String text) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 16, color: Colors.black54),
        const SizedBox(width: 6),
        Flexible(child: Text(text, style: const TextStyle(color: Colors.black54, fontSize: 13), textAlign: TextAlign.center)),
      ],
    );
  }

  Widget _infoRow(String label, String value, {Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text(label, style: const TextStyle(color: Colors.black54, fontSize: 14))),
          Expanded(child: Text(value, textAlign: TextAlign.right, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: valueColor ?? Colors.black87))),
        ],
      ),
    );
  }

  Widget _docRow(IconData icon, String title, String status) {
    return Row(
      children: [
        Icon(icon, color: Colors.black54),
        const SizedBox(width: 10),
        Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))),
        Text(status, style: const TextStyle(color: Colors.black45, fontSize: 12)),
      ],
    );
  }

  Widget _menuTile(IconData icon, String title, String subtitle, VoidCallback onTap) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.grey.shade200)),
      child: ListTile(
        leading: Icon(icon, color: darkPink),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
        subtitle: Text(subtitle, style: const TextStyle(color: Colors.black54, fontSize: 12)),
        trailing: const Icon(Icons.arrow_forward_ios, size: 15, color: Colors.black38),
        onTap: onTap,
      ),
    );
  }
}
