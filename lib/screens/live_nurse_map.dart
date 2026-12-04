import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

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

int _etaMin(double km) {
  if (km <= 0) return 1;
  return math.max(1, (km / 28 * 60).round());
}

Future<List<LatLng>> _routePoints(LatLng from, LatLng to) async {
  try {
    final uri = Uri.parse('https://router.project-osrm.org/route/v1/driving/${from.longitude},${from.latitude};${to.longitude},${to.latitude}?overview=full&geometries=geojson');
    final res = await http.get(uri).timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) return [from, to];
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final routes = data['routes'] as List?;
    if (routes == null || routes.isEmpty) return [from, to];
    final coords = (routes.first['geometry']['coordinates'] as List);
    return coords.map((c) => LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble())).toList();
  } catch (_) {
    return [from, to];
  }
}

Future<void> _openGoogleMaps(double lat, double lng, String label) async {
  final uri = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lng&destination_place_id=&travelmode=driving');
  if (await canLaunchUrl(uri)) await launchUrl(uri, mode: LaunchMode.externalApplication);
}

class LiveNurseMap extends StatefulWidget {
  final double? patientLat;
  final double? patientLng;
  final double? clientLat;
  final double? clientLng;
  final double searchRadiusKm;
  final bool autoPickNearest;
  const LiveNurseMap({super.key, this.patientLat, this.patientLng, this.clientLat, this.clientLng, this.searchRadiusKm = 20, this.autoPickNearest = true});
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
  List<LatLng> _route = [];
  bool _routeLoading = false;
  bool _disposed = false;

  double get _plat => widget.patientLat ?? widget.clientLat ?? 0;
  double get _plng => widget.patientLng ?? widget.clientLng ?? 0;

  @override
  void initState() {
    super.initState();
    final db = FirebaseDatabase.instance;
    _subs.add(db.ref('onlineNurses').onValue.listen((e) { if (_disposed) return; _online = _asMap(e.snapshot.value); _rebuild(); }));
    _subs.add(db.ref('nurses').onValue.listen((e) { if (_disposed) return; _profiles = _asMap(e.snapshot.value); _rebuild(); }));
    _subs.add(db.ref('nurseLocations').onValue.listen((e) { if (_disposed) return; _locs = _asMap(e.snapshot.value); _rebuild(); }));
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _subs) { s.cancel(); }
    _subs.clear();
    _ctrl.dispose();
    super.dispose();
  }

  void _rebuild() {
    if (_disposed || !mounted) return;
    final Set<String> onlineIds = {};
    if (_online.isNotEmpty) onlineIds.addAll(_online.keys.map((k) => k.toString()));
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
      double showLat = lat;
      double showLng = lng;
      for (final existing in list) {
        if ((_asDouble(existing['lat']) - lat).abs() < 0.0001 && (_asDouble(existing['lng']) - lng).abs() < 0.0001) { showLat += 0.0006; showLng += 0.0006; }
      }
      list.add({'uid': uid, 'name': (prof['fullName'] ?? prof['name'] ?? prof['nurseName'] ?? 'Nurse').toString(), 'fullName': (prof['fullName'] ?? prof['name'] ?? '').toString(), 'phone': (prof['phone'] ?? '').toString(), 'photo': (prof['photoUrl'] ?? prof['photoURL'] ?? prof['photo'] ?? prof['profilePhoto'] ?? '').toString(), 'specialty': (prof['specialty'] ?? 'Home Nursing').toString(), 'lat': showLat, 'lng': showLng, 'distance': dist});
    }
    list.sort((a, b) => _asDouble(a['distance']).compareTo(_asDouble(b['distance'])));
    if (_disposed || !mounted) return;
    final bool wasEmpty = _selected == null;
    setState(() {
      _nurses = list;
      _loaded = true;
      if (_selected != null && !_nurses.any((n) => n['uid'] == _selected!['uid'])) _selected = null;
      if (_selected == null && widget.autoPickNearest && _nurses.isNotEmpty) _selected = _nurses.first;
    });
    if (_disposed || !mounted) return;
    if (wasEmpty && _selected != null) _loadRoute();
    if (_selected != null) {
      final updated = _nurses.firstWhere((n) => n['uid'] == _selected!['uid'], orElse: () => _selected!);
      if ((_asDouble(updated['lat']) - _asDouble(_selected!['lat'])).abs() > 0.0005 || (_asDouble(updated['lng']) - _asDouble(_selected!['lng'])).abs() > 0.0005) {
        _selected = updated;
        _loadRoute();
      }
    }
  }

  Future<void> _loadRoute() async {
    if (_disposed || !mounted) return;
    if (_selected == null || _routeLoading) return;
    _routeLoading = true;
    final pts = await _routePoints(LatLng(_asDouble(_selected!['lat']), _asDouble(_selected!['lng'])), LatLng(_plat, _plng));
    if (_disposed || !mounted) {
      _routeLoading = false;
      return;
    }
    setState(() { _route = pts; _routeLoading = false; });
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
        if (d <= radius) { hit = c; break; }
      }
      if (hit == null) { out.add(_Cluster(p)..nurses.add(n)); } else {
        hit.nurses.add(n);
        double la = 0, lo = 0;
        for (final x in hit.nurses) { la += _asDouble(x['lat']); lo += _asDouble(x['lng']); }
        hit.center = LatLng(la / hit.nurses.length, lo / hit.nurses.length);
      }
    }
    return out;
  }

  void _pick(Map n) {
    if (_disposed || !mounted) return;
    setState(() => _selected = n);
    try {
      _ctrl.move(LatLng(_asDouble(n['lat']), _asDouble(n['lng'])), math.max(_zoom, 15));
    } catch (_) {}
    _loadRoute();
  }

  void _pickNext() {
    if (_disposed || !mounted) return;
    if (_nurses.isEmpty) return;
    final i = _selected == null ? -1 : _nurses.indexWhere((n) => n['uid'] == _selected!['uid']);
    _pick(_nurses[(i + 1) % _nurses.length]);
  }

  Widget _photo(String url, double size) {
    return Container(width: size, height: size, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2), color: _pink, image: url.isNotEmpty ? DecorationImage(image: NetworkImage(url), fit: BoxFit.cover, onError: (_, __) {}) : null), child: url.isEmpty ? Icon(Icons.person, size: size * 0.6, color: Colors.white) : null);
  }

  @override
  Widget build(BuildContext context) {
    final sel = _selected;
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(title: const Text('Pick a Nurse', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)), backgroundColor: _darkPink),
      body: Column(children: [
        Container(width: double.infinity, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), color: _card, child: Text(_loaded ? '${_nurses.length} nurse${_nurses.length == 1 ? '' : 's'} nearby' : 'Loading nurses...', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13))),
        Expanded(child: FlutterMap(mapController: _ctrl, options: MapOptions(initialCenter: LatLng(_plat, _plng), initialZoom: 13, onPositionChanged: (pos, _) { if (_disposed || !mounted) return; if (pos.zoom != null && (pos.zoom! - _zoom).abs() > 0.1) setState(() => _zoom = pos.zoom!); }), children: [
          TileLayer(urlTemplate: 'https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}{r}.png', subdomains: const ['a', 'b', 'c', 'd'], userAgentPackageName: 'com.lovecareglobal.app'),
          if (_route.length > 1) PolylineLayer(polylines: [Polyline(points: _route, color: Colors.white.withOpacity(0.55), strokeWidth: 5), Polyline(points: _route, color: _pink, strokeWidth: 3)]),
          MarkerLayer(markers: [
            Marker(point: LatLng(_plat, _plng), width: 60, height: 60, child: Column(children: [Container(padding: const EdgeInsets.all(6), decoration: const BoxDecoration(color: _darkPink, shape: BoxShape.circle), child: const Icon(Icons.person_pin_circle, color: Colors.white, size: 26)), Container(padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1), decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(8)), child: const Text('Patient', style: TextStyle(color: Colors.white, fontSize: 9)))])),
            for (final n in _nurses)
              Marker(
                point: LatLng(_asDouble(n['lat']), _asDouble(n['lng'])),
                width: 70,
                height: 70,
                child: GestureDetector(
                  onTap: () => _pick(n),
                  child: Column(
                    children: [
                      _photo((n['photo'] ?? '').toString(), 44),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: sel != null && sel['uid'] == n['uid'] ? _pink : Colors.black87,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '${n['name']} • ${_asDouble(n['distance']).toStringAsFixed(1)}km',
                          style: const TextStyle(color: Colors.white, fontSize: 9),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ]),
        ])),
        if (sel != null)
          Container(padding: const EdgeInsets.all(12), color: _card, child: Column(children: [
            Row(children: [_photo((sel['photo'] ?? '').toString(), 56), const SizedBox(width: 12), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text((sel['name'] ?? 'Nurse').toString().toUpperCase(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)), Text('${_asDouble(sel['distance']).toStringAsFixed(1)} km away • ${_etaMin(_asDouble(sel['distance']))} min • ONLINE', style: const TextStyle(color: Colors.greenAccent, fontSize: 12))])), const SizedBox(width: 8), ElevatedButton(onPressed: () => Navigator.pop(context, Map<String, dynamic>.from(sel)), style: ElevatedButton.styleFrom(backgroundColor: Colors.green, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12)), child: Text('Continue With Nurse ${(sel['name'] ?? '').toString().split(' ').first}', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)))]),
            const SizedBox(height: 10),
            SizedBox(width: double.infinity, child: OutlinedButton(onPressed: _pickNext, style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white38)), child: const Text('Look At Another One'))),
          ])),
        if (sel == null && _loaded) const Padding(padding: EdgeInsets.all(16), child: Text('No nurses nearby. Try again later.', style: TextStyle(color: Colors.white70))),
      ]),
    );
  }
}

class NurseTripMap extends StatefulWidget {
  final String nurseId;
  final String nurseName;
  final String nursePhoto;
  final double patientLat;
  final double patientLng;
  final String patientName;
  const NurseTripMap({super.key, required this.nurseId, required this.nurseName, required this.nursePhoto, required this.patientLat, required this.patientLng, this.patientName = ''});
  @override
  State<NurseTripMap> createState() => _NurseTripMapState();
}

class _NurseTripMapState extends State<NurseTripMap> {
  StreamSubscription<DatabaseEvent>? _sub;
  double? _lat;
  double? _lng;
  List<LatLng> _route = [];
  bool _navigating = false;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _sub = FirebaseDatabase.instance.ref('nurseLocations/${widget.nurseId}').onValue.listen((e) async {
      if (_disposed || !mounted) return;
      final d = _asMap(e.snapshot.value);
      final lat = _asDouble(d['lat'] ?? d['latitude']);
      final lng = _asDouble(d['lng'] ?? d['longitude']);
      if ((lat != 0 || lng != 0) && mounted) {
        setState(() { _lat = lat; _lng = lng; });
        final pts = await _routePoints(LatLng(lat, lng), LatLng(widget.patientLat, widget.patientLng));
        if (_disposed || !mounted) return;
        setState(() => _route = pts);
      }
    });
  }

  @override
  void dispose() { _disposed = true; _sub?.cancel(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final distKm = (_lat == null) ? 0.0 : Geolocator.distanceBetween(_lat!, _lng!, widget.patientLat, widget.patientLng) / 1000;
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(title: Text(widget.nurseName, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)), backgroundColor: _darkPink),
      body: Column(children: [
        Container(width: double.infinity, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), color: _card, child: Text(_lat == null ? 'Locating nurse...' : '${distKm.toStringAsFixed(1)} km • ${_etaMin(distKm)} min', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13))),
        Expanded(child: FlutterMap(options: MapOptions(initialCenter: LatLng(widget.patientLat, widget.patientLng), initialZoom: 13), children: [
          TileLayer(urlTemplate: 'https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}{r}.png', subdomains: const ['a', 'b', 'c', 'd'], userAgentPackageName: 'com.lovecareglobal.app'),
          if (_route.length > 1) PolylineLayer(polylines: [Polyline(points: _route, color: Colors.white.withOpacity(0.55), strokeWidth: 5), Polyline(points: _route, color: _pink, strokeWidth: 3)]),
          MarkerLayer(markers: [
            Marker(point: LatLng(widget.patientLat, widget.patientLng), width: 60, height: 60, child: Column(children: [Container(padding: const EdgeInsets.all(6), decoration: const BoxDecoration(color: _darkPink, shape: BoxShape.circle), child: const Icon(Icons.person_pin_circle, color: Colors.white, size: 26)), if (widget.patientName.isNotEmpty) Container(padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1), decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(8)), child: Text(widget.patientName, style: const TextStyle(color: Colors.white, fontSize: 9)))])),
            if (_lat != null && _lng != null) Marker(point: LatLng(_lat!, _lng!), width: 56, height: 56, child: Container(decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2), color: _pink, image: widget.nursePhoto.isNotEmpty ? DecorationImage(image: NetworkImage(widget.nursePhoto), fit: BoxFit.cover, onError: (_, __) {}) : null), child: widget.nursePhoto.isEmpty ? const Icon(Icons.person, color: Colors.white) : null)),
          ]),
        ])),
        Container(padding: const EdgeInsets.all(12), color: _card, child: SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: _navigating || _lat == null ? null : () async { if (_disposed || !mounted) return; setState(() => _navigating = true); await _openGoogleMaps(widget.patientLat, widget.patientLng, widget.patientName); if (mounted) setState(() => _navigating = false); }, icon: const Icon(Icons.navigation, color: Colors.white), label: const Text('Navigate', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), style: ElevatedButton.styleFrom(backgroundColor: _pink, padding: const EdgeInsets.symmetric(vertical: 14))))),
      ]),
    );
  }
}

class UberLiveMap extends StatefulWidget {
  final String nurseId;
  final String nurseName;
  final String nursePhoto;
  final double patientLat;
  final double patientLng;
  const UberLiveMap({super.key, required this.nurseId, required this.nurseName, required this.nursePhoto, required this.patientLat, required this.patientLng});
  @override
  State<UberLiveMap> createState() => _UberLiveMapState();
}

class _UberLiveMapState extends State<UberLiveMap> {
  StreamSubscription<DatabaseEvent>? _sub;
  double? _lat;
  double? _lng;
  bool _disposed = false;
  @override
  void initState() {
    super.initState();
    _sub = FirebaseDatabase.instance.ref('nurseLocations/${widget.nurseId}').onValue.listen((e) {
      if (_disposed || !mounted) return;
      final d = _asMap(e.snapshot.value);
      final lat = _asDouble(d['lat'] ?? d['latitude']);
      final lng = _asDouble(d['lng'] ?? d['longitude']);
      if ((lat != 0 || lng != 0) && mounted) setState(() { _lat = lat; _lng = lng; });
    });
  }
  @override
  void dispose() { _disposed = true; _sub?.cancel(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    return SizedBox(height: 220, child: ClipRRect(borderRadius: BorderRadius.circular(14), child: FlutterMap(options: MapOptions(initialCenter: LatLng(widget.patientLat, widget.patientLng), initialZoom: 13), children: [
      TileLayer(urlTemplate: 'https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}{r}.png', subdomains: const ['a', 'b', 'c', 'd'], userAgentPackageName: 'com.lovecareglobal.app'),
      MarkerLayer(markers: [
        Marker(point: LatLng(widget.patientLat, widget.patientLng), width: 50, height: 50, child: const Icon(Icons.person_pin_circle, color: _darkPink, size: 40)),
        if (_lat != null && _lng != null) Marker(point: LatLng(_lat!, _lng!), width: 56, height: 56, child: Container(decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2), color: _pink, image: widget.nursePhoto.isNotEmpty ? DecorationImage(image: NetworkImage(widget.nursePhoto), fit: BoxFit.cover, onError: (_, __) {}) : null), child: widget.nursePhoto.isEmpty ? const Icon(Icons.person, color: Colors.white) : null)),
      ]),
    ])));
  }
}
