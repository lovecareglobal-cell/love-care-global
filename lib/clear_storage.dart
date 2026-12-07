import 'package:flutter/material.dart';
import 'package:firebase_storage/firebase_storage.dart';

/// Clear All Storage - FOR LATER USE ONLY
/// Deletes ALL files in Firebase Storage: nurse photos, videos, client photos, etc.
/// Does NOT delete: Auth users, RTDB, Firestore.
/// Use AFTER you wipe RTDB, or when Storage full with old test photos.
///
/// HOW TO USE (later):
/// 1. Save as lib/clear_storage.dart
/// 2. In main.dart add route: '/clear-storage': (context) => const ClearStorageScreen(),
/// 3. Open link below, type DELETE, press WIPE STORAGE

class ClearStorageScreen extends StatefulWidget {
  const ClearStorageScreen({super.key});
  @override
  State<ClearStorageScreen> createState() => _ClearStorageScreenState();
}

class _ClearStorageScreenState extends State<ClearStorageScreen> {
  final _confirmCtrl = TextEditingController();
  bool _wiping = false;
  String _log = 'Ready. This will delete ALL Storage files.\nAuth + RTDB will NOT be touched.';
  double _progress = 0;
  int _deleted = 0;

  @override
  void dispose() {
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _deleteFolder(Reference ref, String path) async {
    try {
      final res = await ref.listAll();
      for (final file in res.items) {
        try {
          await file.delete();
          _deleted++;
          if (mounted) setState(() => _log += '\n✅ Deleted file: ${file.fullPath}');
        } catch (e) {
          if (mounted) setState(() => _log += '\n⚠️ Failed file: ${file.fullPath} - $e');
        }
      }
      for (final folder in res.prefixes) {
        await _deleteFolder(folder, '$path/${folder.name}');
      }
    } catch (e) {
      if (mounted) setState(() => _log += '\n⚠️ Failed folder: $path - $e');
    }
  }

  Future<void> _wipeStorage() async {
    if (_confirmCtrl.text.trim() != 'DELETE') {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Type DELETE exactly to confirm')));
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('DELETE ALL STORAGE?'),
        content: const Text('This will DELETE:\n- All nurse photos / videos\n- All client photos\n- All files in Storage\n\nAuth + RTDB will REMAIN.\nAre you 100% sure?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('NO, Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('YES, DELETE ALL')),
        ],
      ),
    );
    if (ok != true) return;

    setState(() { _wiping = true; _deleted = 0; _log = 'Wiping Storage started... Auth + RTDB NOT touched.\n'; });
    try {
      final root = FirebaseStorage.instance.ref();
      await _deleteFolder(root, 'root');
      if (mounted) setState(() => _log += '\n🎉 DONE - Storage is EMPTY\nDeleted $_deleted files\nAuth + RTDB still intact.');
    } catch (e) {
      if (mounted) setState(() => _log += '\nError: $e');
    }
    if (mounted) setState(() => _wiping = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF2B0718),
      appBar: AppBar(title: const Text('Clear All Storage - Later Use', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)), backgroundColor: const Color(0xFF880E4F), iconTheme: const IconThemeData(color: Colors.white)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: Colors.orange.withOpacity(0.15), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.orange)), child: const Text('⚠️ LATER USE ONLY: Deletes ALL Storage files.\nDoes NOT delete Auth or RTDB.\nUse when Storage full with old test photos.', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
          const SizedBox(height: 16),
          const Text('Type DELETE to confirm:', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          TextField(controller: _confirmCtrl, decoration: const InputDecoration(hintText: 'Type DELETE', border: OutlineInputBorder(), hintStyle: TextStyle(color: Colors.white38)), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          SizedBox(width: double.infinity, child: ElevatedButton(onPressed: _wiping ? null : _wipeStorage, style: ElevatedButton.styleFrom(backgroundColor: Colors.red, padding: const EdgeInsets.symmetric(vertical: 18)), child: Text(_wiping ? 'WIPING STORAGE...' : '🗑️ WIPE ALL STORAGE NOW', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))),
          const SizedBox(height: 16),
          Container(width: double.infinity, padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(12)), child: Text(_log, style: const TextStyle(color: Colors.white70, fontSize: 12, fontFamily: 'monospace'))),
        ]),
      ),
    );
  }
}
