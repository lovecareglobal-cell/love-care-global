import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';

/// Live Nurse Map - Uber style.
/// - All nearby ONLINE nurses show on the map.
/// - Nurses close together collapse into a cluster bubble with a count.
///   Tap a cluster to zoom in and split it.
/// - The system auto-picks the nearest nurse (autoPickNearest).
/// - Every nurse marker shows the nurse's real photo.
/// - Tapping a photo picks that nurse. "Look At Another One" cycles to the next nearest.
/// - Pops back the picked nurse map: {uid, name, fullName, phone, photo, distance}.
/// Data source (same as Book Nurse): RTDB onlineNurses + nurses + nurseLocations.

const _darkPink = Color(0xFF880E4F);
const _pink = Color(0xFFC2185B);
const _bg = Color(0xFF2B0718);
const _card = Color(0xFF4A0E2E);

Map<String, dynamic> _asMap(dynamic v) {
  if (v is Map) return Map<String, dynamic>.from(v);
  return {};
}

double _asDouble(dynamic v) {
  if (v is num) return v.toDouble();
  return double.tryParse(v?.toString() ?? '') ?? 0;
}

class LiveNurseMap extends StatefulWidget {
  final double? patientLat;
  final double? patientLng;
  final double? clientLat;
  final double? clientLng;
  final double searchRadiusKm;
  final bool autoPickNearest;
  const LiveNurseMap({
    super.key,
    this.patientLat,
    this.patientLng,
    this.clientLat,
    this.clientLng,
    this.searchRadiusKm = 20,
    this.autoPickNearest = true,
  });
  @override
  State<LiveNurseMap> createState() => _LiveNurseMapState();
}

class _Cluster {
  LatLng center;
  final List<Map> nurses = [];
  _Cluster(this.center);
}

class _LiveNurseMapState extends State<LiveNurseMap> {
  final MapController _ctrl = MapController();
  List<Map> _nurses = [];
  Map? _selected;
  double _zoom = 13;
  final List<StreamSubscription<DatabaseEvent>> _subs = [];
  Map<String, dynamic> _online = {};
  Map<String, dynamic> _profiles = {};
  Map<String, dynamic> _locs = {};
  bool _loaded = false;

  double get _plat => widget.patientLat ?? widget.clientLat ?? 0;
  double get _plng => widget.patientLng ?? widget.clientLng ?? 0;

  @override
  void initState() {
    super.initState();
    final db = FirebaseDatabase.instance;
    _subs.add(db.ref('onlineNurses').onValue.listen((e) {
      _online = _asMap(e.snapshot.value);
      _rebuild();
    }));
    _subs.add(db.ref('nurses').onValue.listen((e) {
      _profiles = _asMap(e.snapshot.value);
      _rebuild();
    }));
    _subs.add(db.ref('nurseLocations').onValue.listen((e) {
      _locs = _asMap(e.snapshot.value);
      _rebuild();
    }));
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  void _rebuild() {
    final Set<String> onlineIds = {};
    if (_online.isNotEmpty) {
      onlineIds.addAll(_online.keys.map((k) => k.toString()));
    }
    final List<Map> list = [];
    for (final entry in _profiles.entries) {
      final uid = entry.key.toString();
      if (onlineIds.isNotEmpty && !onlineIds.contains(uid)) continue;
      final prof = _asMap(entry.value);
      final loc = _asMap(_locs[uid]);
      final lat = _asDouble(loc['lat'] ?? loc['latitude'] ?? prof['lat']);
      final lng = _asDouble(loc['lng'] ?? loc['longitude'] ?? prof['lng']);
      if (lat == 0 && lng == 0) continue;
      final dist = Geolocator.distanceBetween(_plat, _plng, lat, lng) / 1000;
      if (dist > widget.searchRadiusKm) continue;
      list.add({
        'uid': uid,
        'name': (prof['fullName'] ?? prof['name'] ?? prof['nurseName'] ?? 'Nurse').toString(),
        'fullName': (prof['fullName'] ?? prof['name'] ?? '').toString(),
        'phone': (prof['phone'] ?? '').toString(),
        'photo': (prof['photoUrl'] ?? prof['photoURL'] ?? prof['photo'] ?? prof['profilePhoto'] ?? '').toString(),
        'specialty': (prof['specialty'] ?? 'Home Nursing').toString(),
        'lat': lat,
        'lng': lng,
        'distance': dist,
      });
    }
    list.sort((a, b) => _asDouble(a['distance']).compareTo(_asDouble(b['distance'])));
    if (!mounted) return;
    setState(() {
      _nurses = list;
      _loaded = true;
      if (_selected != null && !_nurses.any((n) => n['uid'] == _selected!['uid'])) {
        _selected = null;
      }
      if (_selected == null && widget.autoPickNearest && _nurses.isNotEmpty) {
        _selected = _nurses.first;
      }
    });
  }

  double _clusterRadiusKm() {
    if (_zoom >= 15) return 0.15;
    if (_zoom >= 13) return 0.4;
    return 1.0;
  }

  List<_Cluster> _clusters() {
    final radius = _clusterRadiusKm();
    final List<_Cluster> out = [];
    for (final n in _nurses) {
      final p = LatLng(_asDouble(n['lat']), _asDouble(n['lng']));
      _Cluster? hit;
      for (final c in out) {
        final d = Geolocator.distanceBetween(c.center.latitude, c.center.longitude, p.latitude, p.longitude) / 1000;
        if (d <= radius) {
          hit = c;
          break;
        }
      }
      if (hit == null) {
        out.add(_Cluster(p)..nurses.add(n));
      } else {
        hit.nurses.add(n);
        final all = hit.nurses;
        double la = 0, lo = 0;
        for (final x in all) {
          la += _asDouble(x['lat']);
          lo += _asDouble(x['lng']);
        }
        hit.center = LatLng(la / all.length, lo / all.length);
      }
    }
    return out;
  }

  void _pick(Map n) {
    setState(() => _selected = n);
    _ctrl.move(LatLng(_asDouble(n['lat']), _asDouble(n['lng'])), math.max(_zoom, 15));
  }

  void _pickNext() {
    if (_nurses.isEmpty) return;
    final i = _selected == null ? -1 : _nurses.indexWhere((n) => n['uid'] == _selected!['uid']);
    final next = _nurses[(i + 1) % _nurses.length];
    _pick(next);
  }

  Widget _photo(String url, double size) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2),
        color: _pink,
        image: url.isNotEmpty
            ? DecorationImage(image: NetworkImage(url), fit: BoxFit.cover, onError: (_, __) {})
            : null,
      ),
      child: url.isEmpty ? Icon(Icons.person, size: size * 0.6, color: Colors.white) : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final clusters = _clusters();
    final sel = _selected;
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        title: const Text('Pick a Nurse', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
        backgroundColor: _darkPink,
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            color: _card,
            child: Text(
              _loaded ? '${_nurses.length} nurse${_nurses.length == 1 ? '' : 's'} nearby' : 'Loading nurses...',
              style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ),
          Expanded(
            child: FlutterMap(
              mapController: _ctrl,
              options: MapOptions(
                initialCenter: LatLng(_plat, _plng),
                initialZoom: 13,
                onPositionChanged: (pos, _) {
                  if (pos.zoom != null && (pos.zoom! - _zoom).abs() > 0.1) {
                    setState(() => _zoom = pos.zoom!);
                  }
                },
              ),
              children: [
                TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png'),
                MarkerLayer(
                  markers: [
                    Marker(
                      point: LatLng(_plat, _plng),
                      width: 60,
                      height: 60,
                      child: Column(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(6),
                            decoration: const BoxDecoration(color: _darkPink, shape: BoxShape.circle),
                            child: const Icon(Icons.person_pin_circle, color: Colors.white, size: 26),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(8)),
                            child: const Text('Patient', style: TextStyle(color: Colors.white, fontSize: 9)),
                          ),
                        ],
                      ),
                    ),
                    for (final c in clusters)
                      if (c.nurses.length == 1)
                        Marker(
                          point: LatLng(_asDouble(c.nurses.first['lat']), _asDouble(c.nurses.first['lng'])),
                          width: 70,
                          height: 70,
                          child: GestureDetector(
                            onTap: () => _pick(c.nurses.first),
                            child: Column(
                              children: [
                                _photo((c.nurses.first['photo'] ?? '').toString(), 44),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                  decoration: BoxDecoration(
                                    color: sel != null && sel['uid'] == c.nurses.first['uid'] ? _pink : Colors.black87,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    '${c.nurses.first['name']} • ${_asDouble(c.nurses.first['distance']).toStringAsFixed(1)}km',
                                    style: const TextStyle(color: Colors.white, fontSize: 9),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      else
                        Marker(
                          point: c.center,
                          width: 70,
                          height: 70,
                          child: GestureDetector(
                            onTap: () => _ctrl.move(c.center, math.min(_zoom + 2, 18)),
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                _photo((c.nurses.first['photo'] ?? '').toString(), 48),
                                Positioned(
                                  right: 2,
                                  top: 2,
                                  child: Container(
                                    padding: const EdgeInsets.all(5),
                                    decoration: const BoxDecoration(color: _pink, shape: BoxShape.circle),
                                    child: Text('${c.nurses.length}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                  ],
                ),
              ],
            ),
          ),
          if (sel != null)
            Container(
              padding: const EdgeInsets.all(12),
              color: _card,
              child: Column(
                children: [
                  Row(
                    children: [
                      _photo((sel['photo'] ?? '').toString(), 56),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text((sel['name'] ?? 'Nurse').toString().toUpperCase(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                            Text(
                              '${_asDouble(sel['distance']).toStringAsFixed(1)} km away • ONLINE',
                              style: const TextStyle(color: Colors.greenAccent, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(
                        onPressed: () => Navigator.pop(context, Map<String, dynamic>.from(sel)),
                        style: ElevatedButton.styleFrom(backgroundColor: Colors.green, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12)),
                        child: Text('Continue With Nurse ${(sel['name'] ?? '').toString().split(' ').first}', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton(
                      onPressed: _pickNext,
                      style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white38)),
                      child: const Text('Look At Another One'),
                    ),
                  ),
                ],
              ),
            ),
          if (sel == null && _loaded)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No nurses nearby. Try again later.', style: TextStyle(color: Colors.white70)),
            ),
        ],
      ),
    );
  }
}

/// UberLiveMap - small inline map inside Book Nurse.
/// Shows ONE nurse's photo moving LIVE on the map + the patient pin.
/// The photo follows nurseLocations/<nurseId> in realtime, like an Uber car.
class UberLiveMap extends StatefulWidget {
  final String nurseId;
  final String nurseName;
  final String nursePhoto;
  final double patientLat;
  final double patientLng;
  const UberLiveMap({
    super.key,
    required this.nurseId,
    required this.nurseName,
    required this.nursePhoto,
    required this.patientLat,
    required this.patientLng,
  });
  @override
  State<UberLiveMap> createState() => _UberLiveMapState();
}

class _UberLiveMapState extends State<UberLiveMap> {
  StreamSubscription<DatabaseEvent>? _sub;
  double? _lat;
  double? _lng;

  @override
  void initState() {
    super.initState();
    _sub = FirebaseDatabase.instance.ref('nurseLocations/${widget.nurseId}').onValue.listen((e) {
      final d = _asMap(e.snapshot.value);
      final lat = _asDouble(d['lat'] ?? d['latitude']);
      final lng = _asDouble(d['lng'] ?? d['longitude']);
      if ((lat != 0 || lng != 0) && mounted) setState(() {
        _lat = lat;
        _lng = lng;
      });
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 220,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: FlutterMap(
          options: MapOptions(
            initialCenter: LatLng(widget.patientLat, widget.patientLng),
            initialZoom: 13,
          ),
          children: [
            TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png'),
            MarkerLayer(
              markers: [
                Marker(
                  point: LatLng(widget.patientLat, widget.patientLng),
                  width: 50,
                  height: 50,
                  child: const Icon(Icons.person_pin_circle, color: _darkPink, size: 40),
                ),
                if (_lat != null && _lng != null)
                  Marker(
                    point: LatLng(_lat!, _lng!),
                    width: 56,
                    height: 56,
                    child: Container(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        color: _pink,
                        image: widget.nursePhoto.isNotEmpty
                            ? DecorationImage(image: NetworkImage(widget.nursePhoto), fit: BoxFit.cover, onError: (_, __) {})
                            : null,
                      ),
                      child: widget.nursePhoto.isEmpty ? const Icon(Icons.person, color: Colors.white) : null,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
