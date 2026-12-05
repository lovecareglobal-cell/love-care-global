
import 'dart:async';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';

/// CEO Rating Monitor - Live ratings, High to Low + Star Groups
/// Reads: nurses + onlineNurses + nurseRatings
/// Rating source of truth: nurseRatings/<nurseId>/<bookingId> {rating, comment, clientName, clientPhoto, time}
/// Average is also kept on nurses/<id> as ratingAvg / ratingCount by rating.dart
/// Sort: High to Low by ratingAvg, then ratingCount. Groups: 5,4,3,2,1, Unrated.

class CEORatingMonitorScreen extends StatefulWidget {
  const CEORatingMonitorScreen({super.key});
  @override
  State<CEORatingMonitorScreen> createState() => _CEORatingMonitorScreenState();
}

class _CEORatingMonitorScreenState extends State<CEORatingMonitorScreen> {
  static const pink = Color(0xFFC2185B);
  static const dark = Color(0xFF2B0718);
  List<Map<String, dynamic>> nurses = [];
  Map<String, List<Map<String, dynamic>>> ratingsByNurse = {};
  bool loading = true;
  String view = 'All'; // All | 5 | 4 | 3 | 2 | 1 | Unrated
  String query = '';
  StreamSubscription<DatabaseEvent>? _nursesSub;
  StreamSubscription<DatabaseEvent>? _ratingsSub;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void dispose() {
    _nursesSub?.cancel();
    _ratingsSub?.cancel();
    super.dispose();
  }

  void _listen() {
    final db = FirebaseDatabase.instance;
    _nursesSub = db.ref('nurses').onValue.listen((e) {
      final map = <String, Map<String, dynamic>>{};
      if (e.snapshot.value is Map) {
        (e.snapshot.value as Map).forEach((k, v) {
          if (v is Map) map['$k'] = {'id': '$k', ...Map<String, dynamic>.from(v)};
        });
      }
      // Also include online-only nurses
      db.ref('onlineNurses').get().then((snap) {
        if (snap.value is Map) {
          (snap.value as Map).forEach((k, v) {
            if (v is Map && !map.containsKey('$k')) {
              map['$k'] = {'id': '$k', ...Map<String, dynamic>.from(v)};
            }
          });
        }
        if (mounted) setState(() { nurses = map.values.toList(); loading = false; });
      });
      if (mounted) setState(() { nurses = map.values.toList(); loading = false; });
    });
    _ratingsSub = db.ref('nurseRatings').onValue.listen((e) {
      final out = <String, List<Map<String, dynamic>>>{};
      if (e.snapshot.value is Map) {
        (e.snapshot.value as Map).forEach((nurseId, v) {
          if (v is Map) {
            final list = <Map<String, dynamic>>[];
            v.forEach((bookingId, r) {
              if (r is Map) list.add({'bookingId': '$bookingId', ...Map<String, dynamic>.from(r)});
            });
            list.sort((a, b) => _ts(b).compareTo(_ts(a)));
            out['$nurseId'] = list;
          }
        });
      }
      if (mounted) setState(() => ratingsByNurse = out);
    });
  }

  int _ts(Map m) {
    final v = m['createdAt'] ?? m['time'] ?? 0;
    if (v is int) return v;
    return DateTime.tryParse('$v')?.millisecondsSinceEpoch ?? 0;
  }

  double _avg(Map n) {
    final id = '${n['id'] ?? n['uid'] ?? n['email'] ?? ''}';
    final list = ratingsByNurse[id];
    if (list != null && list.isNotEmpty) {
      double s = 0; int c = 0;
      for (final r in list) { final v = double.tryParse('${r['rating'] ?? 0}') ?? 0; if (v > 0) { s += v; c++; } }
      if (c > 0) return s / c;
    }
    return double.tryParse('${n['ratingAvg'] ?? n['rating'] ?? 0}') ?? 0;
  }

  int _count(Map n) {
    final id = '${n['id'] ?? n['uid'] ?? n['email'] ?? ''}';
    final list = ratingsByNurse[id];
    if (list != null && list.isNotEmpty) return list.length;
    return int.tryParse('${n['ratingCount'] ?? 0}') ?? 0;
  }

  String _photo(Map n) => '${n['photo'] ?? n['photoUrl'] ?? n['profilePhoto'] ?? n['image'] ?? ''}';
  String _name(Map n) => '${n['name'] ?? n['fullName'] ?? n['nurseName'] ?? n['username'] ?? 'Nurse'}';
  // Groups are NOT stored in the database. They are calculated here,
  // every time the screen rebuilds, from the live average.
  // So a nurse moves groups the moment her average crosses a line.
  // Thresholds (rounded to nearest star):
  //   5 Star: 4.5 - 5.0 | 4 Star: 3.5 - 4.49 | 3 Star: 2.5 - 3.49
  //   2 Star: 1.5 - 2.49 | 1 Star: 0.1 - 1.49 | Unrated: no ratings yet
  // Example: 1.4 avg = 1 Star group. One new 4-star rating pushes her
  // to ~1.8 avg -> she instantly moves to the 2 Star group.
  String _group(double avg) {
    if (avg <= 0) return 'Unrated';
    if (avg >= 4.5) return '5';
    if (avg >= 3.5) return '4';
    if (avg >= 2.5) return '3';
    if (avg >= 1.5) return '2';
    return '1';
  }

  // Remembers each nurse's last group, so we can flash "Moved up" when she changes group.
  final Map<String, String> _lastGroup = {};
  final Set<String> _justMoved = {};

  void _trackMoves(List<Map<String, dynamic>> list) {
    for (final n in list) {
      final id = '${n['id'] ?? ''}';
      final g = '${n['_group']}';
      final prev = _lastGroup[id];
      if (prev != null && prev != g && g != 'Unrated') _justMoved.add(id);
      _lastGroup[id] = g;
    }
  }

  List<Map<String, dynamic>> get filtered {
    var list = nurses.map((n) => {...n, '_avg': _avg(n), '_count': _count(n), '_group': _group(_avg(n))}).toList();
    list.sort((a, b) {
      final c = (b['_avg'] as double).compareTo(a['_avg'] as double);
      if (c != 0) return c;
      return (b['_count'] as int).compareTo(a['_count'] as int);
    });
    _trackMoves(list);
    if (view != 'All') list = list.where((n) => n['_group'] == view).toList();
    if (query.trim().isNotEmpty) {
      final q = query.trim().toLowerCase();
      list = list.where((n) => _name(n).toLowerCase().contains(q) || '${n['email'] ?? ''}'.toLowerCase().contains(q)).toList();
    }
    return list;
  }

  Map<String, int> get groupCounts {
    final m = {'5': 0, '4': 0, '3': 0, '2': 0, '1': 0, 'Unrated': 0};
    for (final n in nurses) { m[_group(_avg(n))] = (m[_group(_avg(n))] ?? 0) + 1; }
    return m;
  }

  @override
  Widget build(BuildContext context) {
    final list = filtered;
    final counts = groupCounts;
    final totalRatings = ratingsByNurse.values.fold<int>(0, (a, b) => a + b.length);
    return Scaffold(
      backgroundColor: dark,
      appBar: AppBar(backgroundColor: pink, foregroundColor: Colors.white,
        title: const Text('Rating Monitor', style: TextStyle(fontWeight: FontWeight.bold))),
      body: Column(children: [
        Padding(padding: const EdgeInsets.all(12), child: Row(children: [
          Expanded(child: _stat('${nurses.length}', 'Nurses')),
          const SizedBox(width: 8),
          Expanded(child: _stat('$totalRatings', 'Ratings')),
          const SizedBox(width: 8),
          Expanded(child: _stat(nurses.isEmpty ? '-' : (nurses.map(_avg).reduce((a, b) => a + b) / nurses.length).toStringAsFixed(1), 'Avg')),
        ])),
        SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [
            _chip('All', 'All (${nurses.length})'),
            _chip('5', '5 Stars (${counts['5']})'),
            _chip('4', '4 Stars (${counts['4']})'),
            _chip('3', '3 Stars (${counts['3']})'),
            _chip('2', '2 Stars (${counts['2']})'),
            _chip('1', '1 Star (${counts['1']})'),
            _chip('Unrated', 'Unrated (${counts['Unrated']})'),
          ])),
        Padding(padding: const EdgeInsets.all(12), child: TextField(
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(hintText: 'Search nurse', hintStyle: const TextStyle(color: Colors.white54),
            prefixIcon: const Icon(Icons.search, color: Colors.white54),
            filled: true, fillColor: const Color(0xFF4A0E2E),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none)),
          onChanged: (v) => setState(() => query = v))),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [const Icon(Icons.sort, color: Colors.amber, size: 18), const SizedBox(width: 6),
            Text(view == 'All' ? 'High to Low' : 'Group: $view Star', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))])),
        const SizedBox(height: 8),
        Expanded(child: loading
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : list.isEmpty
            ? const Center(child: Text('No nurses in this group', style: TextStyle(color: Colors.white70)))
            : ListView.builder(itemCount: list.length, padding: const EdgeInsets.symmetric(horizontal: 12),
                itemBuilder: (_, i) => _nurseCard(list[i], i + 1))),
      ]),
    );
  }

  Widget _stat(String v, String label) => Container(padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(12)),
    child: Column(children: [Text(v, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
      Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12))]));

  Widget _chip(String key, String label) => Padding(padding: const EdgeInsets.only(right: 8),
    child: ChoiceChip(label: Text(label), selected: view == key, selectedColor: pink,
      labelStyle: TextStyle(color: view == key ? Colors.white : Colors.white70),
      backgroundColor: const Color(0xFF4A0E2E),
      onSelected: (_) => setState(() => view = key)));

  Widget _stars(double avg, {double size = 14}) => Row(mainAxisSize: MainAxisSize.min,
    children: List.generate(5, (i) => Icon(i < avg.round() ? Icons.star : Icons.star_border, color: Colors.amber, size: size)));

  Widget _nurseCard(Map n, int rank) {
    final avg = n['_avg'] as double;
    final count = n['_count'] as int;
    final id = '${n['id'] ?? ''}';
    final ratings = ratingsByNurse[id] ?? [];
    final photo = _photo(n);
    return Container(margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xFF4A0E2E), borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          CircleAvatar(radius: 28, backgroundColor: Colors.white24,
            backgroundImage: photo.isNotEmpty ? NetworkImage(photo) : null,
            child: photo.isEmpty ? const Icon(Icons.person, color: Colors.white) : null),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('#$rank  ${_name(n)}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
              if (_justMoved.contains('${n['id'] ?? ''}'))
                Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(color: Colors.amber, borderRadius: BorderRadius.circular(12)),
                  child: const Text('Moved group', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 11))),
            ]),
            Text('${n['email'] ?? ''}', style: const TextStyle(color: Colors.white60, fontSize: 12)),
            const SizedBox(height: 4),
            Row(children: [_stars(avg), const SizedBox(width: 6),
              Text(avg > 0 ? '${avg.toStringAsFixed(1)} ($count)' : 'No ratings', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))]),
          ])),
          Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(color: pink, borderRadius: BorderRadius.circular(20)),
            child: Text(avg <= 0 ? 'Unrated' : '${_group(avg)} Star', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12))),
        ]),
        if (ratings.isNotEmpty) ...[
          const SizedBox(height: 10),
          const Divider(color: Colors.white24),
          for (final r in ratings.take(5)) Padding(padding: const EdgeInsets.only(bottom: 8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              CircleAvatar(radius: 14, backgroundImage: ('${r['clientPhoto'] ?? ''}').isNotEmpty ? NetworkImage('${r['clientPhoto']}') : null,
                child: ('${r['clientPhoto'] ?? ''}').isEmpty ? const Icon(Icons.person, size: 14) : null),
              const SizedBox(width: 8),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [_stars(double.tryParse('${r['rating'] ?? 0}') ?? 0, size: 12), const SizedBox(width: 6),
                  Text('${r['clientName'] ?? 'Client'}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12))]),
                if ('${r['comment'] ?? ''}'.isNotEmpty) Text('${r['comment']}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
              ])),
            ])),
        ],
      ]));
  }
}
