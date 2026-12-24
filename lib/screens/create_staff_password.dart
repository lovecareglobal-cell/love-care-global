import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';

class CreateStaffPasswordPage extends StatefulWidget {
  const CreateStaffPasswordPage({super.key});
  @override
  State<CreateStaffPasswordPage> createState() => _CreateStaffPasswordPageState();
}

class _CreateStaffPasswordPageState extends State<CreateStaffPasswordPage> {
  final _name = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();

  final _db = FirebaseDatabase.instance;
  String? _editingKey;
  bool _busy = false;
  String _msg = '';

  String _clean(String u) => u.trim().toLowerCase().replaceAll(' ', '');
  String _key(String u) => _clean(u).replaceAll('.', '_');

  Future<void> _save() async {
    final name = _name.text.trim();
    final username = _clean(_username.text);
    final password = _password.text.trim();

    if (name.isEmpty || username.isEmpty || password.isEmpty) {
      setState(() => _msg = 'Enter Name, Username and Password');
      return;
    }

    setState(() { _busy = true; _msg = 'Saving...'; });

    try {
      final ref = _db.ref('ceoAllowedUsers');

      // Check username not taken by another staff
      final snap = await ref.get();
      if (snap.exists && snap.value is Map) {
        for (final entry in (snap.value as Map).entries) {
          if (entry.value is! Map) continue;
          final m = Map<String, dynamic>.from(entry.value);
          if ((m['username'] ?? '').toString().toLowerCase() == username &&
              entry.key.toString() != _editingKey) {
            setState(() { _busy = false; _msg = 'Username already taken'; });
            return;
          }
        }
      }

      final key = _editingKey ?? _key(username);

      await ref.child(key).set({
        'name': name,
        'username': username,
        'password': password,
        'staffPassword': password,
        'phone': _phone.text.trim(),
        'email': _email.text.trim(),
        'role': 'staff',
        'isActive': true,
        'canEnterCeoDashboard': true,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      });

      setState(() {
        _busy = false;
        _msg = _editingKey == null
            ? '✅ Staff created\nUsername: $username\nPassword: $password'
            : '✅ Staff updated\nUsername: $username\nPassword: $password';
      });
      _cancel();
    } catch (e) {
      setState(() { _busy = false; _msg = 'Failed: $e'; });
    }
  }

  void _edit(String key, Map<String, dynamic> s) {
    setState(() {
      _editingKey = key;
      _name.text = (s['name'] ?? '').toString();
      _username.text = (s['username'] ?? '').toString();
      _password.text = (s['password'] ?? s['staffPassword'] ?? '').toString();
      _phone.text = (s['phone'] ?? '').toString();
      _email.text = (s['email'] ?? '').toString();
      _msg = 'Editing ${s['username']}';
    });
  }

  Future<void> _delete(String key, String username) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete Staff?'),
        content: Text('Delete $username? They cannot login again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (yes != true) return;
    await _db.ref('ceoAllowedUsers/$key').remove();
    if (mounted) setState(() => _msg = '🗑 Deleted $username');
  }

  void _cancel() {
    _editingKey = null;
    _name.clear(); _username.clear(); _password.clear();
    _phone.clear(); _email.clear();
  }

  Widget _field(String label, TextEditingController c, String hint) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: c,
        style: const TextStyle(color: Colors.white),
        decoration: InputDecoration(
          labelText: label, hintText: hint,
          labelStyle: const TextStyle(color: Colors.white70),
          hintStyle: const TextStyle(color: Colors.white38),
          filled: true, fillColor: const Color(0xFF0C0A1E),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0C0A1E),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1A1633),
        foregroundColor: Colors.white,
        title: const Text('Create Staff Password'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Create Staff', textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                const Text('Staff will login with this Username + Password to enter CEO Dashboard',
                    textAlign: TextAlign.center, style: TextStyle(color: Color(0xFF9A95B8))),
                const SizedBox(height: 20),
                _field('Staff Full Name', _name, 'e.g. Kwaku Osei'),
                _field('Username', _username, 'e.g. kwaku.osei'),
                _field('Staff Password', _password, 'Password CEO gives staff'),
                _field('Phone (optional)', _phone, 'e.g. 024...'),
                _field('Email (optional)', _email, 'e.g. kwaku@gmail.com'),
                ElevatedButton(
                  onPressed: _busy ? null : _save,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFACC15),
                    padding: const EdgeInsets.all(15),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                  ),
                  child: Text(_editingKey == null ? 'Create Staff' : 'Update Staff',
                      style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w800)),
                ),
                if (_editingKey != null)
                  TextButton(
                    onPressed: () => setState(() { _cancel(); _msg = ''; }),
                    child: const Text('Cancel Edit'),
                  ),
                if (_msg.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Text(_msg, textAlign: TextAlign.center,
                        style: const TextStyle(color: Color(0xFF86EFAC), fontWeight: FontWeight.bold)),
                  ),
                const SizedBox(height: 30),
                const Text('Your Staffs', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),
                StreamBuilder<DatabaseEvent>(
                  stream: _db.ref('ceoAllowedUsers').onValue,
                  builder: (context, snap) {
                    if (!snap.hasData) return const Center(child: CircularProgressIndicator());
                    final value = snap.data!.snapshot.value;
                    if (value == null || value is! Map) {
                      return const Text('No staff yet', style: TextStyle(color: Colors.white70));
                    }
                    final items = value.entries.where((e) => e.value is Map).toList();
                    if (items.isEmpty) return const Text('No staff yet', style: TextStyle(color: Colors.white70));

                    return Column(
                      children: items.map((e) {
                        final key = e.key.toString();
                        final s = Map<String, dynamic>.from(e.value);
                        return Card(
                          color: const Color(0xFF1A1633),
                          child: ListTile(
                            title: Text((s['name'] ?? '').toString(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                            subtitle: Text(
                              'Username: ${s['username'] ?? ''}\nPassword: ${s['password'] ?? s['staffPassword'] ?? ''}',
                              style: const TextStyle(color: Color(0xFF9A95B8)),
                            ),
                            isThreeLine: true,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.edit, color: Color(0xFF38BDF8)),
                                  onPressed: () => _edit(key, s),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete, color: Colors.red),
                                  onPressed: () => _delete(key, (s['username'] ?? '').toString()),
                                ),
                              ],
                            ),
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
