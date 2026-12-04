import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' as ll;
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

const _darkPink = Color(0xFF880E4F);
const _pink = Color(0xFFC2185B);
const _bg = Color(0xFFF5F5F5);
const _card = Colors.white;
const _textDark = Colors.black87;
const _textGrey = Colors.black54;

const double _fallbackLat = 5.6037;
const double _fallbackLng = -0.1870;

Map<String, dynamic> _asMap(dynamic v) {
  if (v is Map) return Map<String, dynamic>.from(v);
  return {};
}

double _asDouble(dynamic v) {
  if (v is num) return v.toDouble();
  return double.tryParse(v?.toString() ?? '') ?? 0;
}

bool _isValidLatLng(double? lat, double? lng) {
  if (lat == null || lng == null) return false;
  if (lat == 0 && lng == 0) return false;
  if (lat < -90 || lat > 90) return false;
  if (lng < -180 || lng > 180) return false;
  return true;
}

int _etaMin(double km) {
  if (km <= 0) return 1;
  return math.max(1, (km / 28 * 60).round());
}

Future<List<ll.LatLng>> _routePoints(ll.LatLng from, ll.LatLng to) async {
  if (!_isValidLatLng(from.latitude, from.longitude) ||
      !_isValidLatLng(to.latitude, to.longitude)) {
    return [from, to];
  }
  if (from.latitude == to.latitude && from.longitude == to.longitude) {
    return [from, to];
  }
  try {
    final uri = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/${from.longitude},${from.latitude};${to.longitude},${to.latitude}?overview=full&geometries=geojson');
    final res = await http.get(uri).timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) return [from, to];
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final routes = data['routes'] as List?;
    if (routes == null || routes.isEmpty) return [from, to];
    final coords = (routes.first['geometry']['coordinates'] as List);
    if (coords.isEmpty) return [from, to];
    return coords.map((c) => ll.LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble())).toList();
  } catch (_) {
    return [from, to];
  }
}

Future<void> _openGoogleMaps(double? lat, double? lng, String label) async {
  if (lat == null || lng == null) return;
  final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1&destination=$lat,$lng&travelmode=driving');
  if (await canLaunchUrl(uri)) {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}

Widget _photo(String url, double size) {
  if (url.isEmpty) {
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: _pink,
      child: const Icon(Icons.person, color: Colors.white),
    );
  }
  return ClipOval(
    child: Image.network(url, width: size, height: size, fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => CircleAvatar(
            radius: size / 2,
            backgroundColor: _pink,
            child: const Icon(Icons.person, color: Colors.white))),
  );
}

// ============ LIVE NURSE MAP - BOOK NURSE ============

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

class _LiveNurseMapState extends State<LiveNurseMap> {
  final MapController _mapCtrl = MapController();
  List<Map> _nurses = [];
  Map? _selected;
  final List<StreamSubscription<DatabaseEvent>> _subs = [];
  Map<String, dynamic> _online = {};
  Map<String, dynamic> _profiles = {};
  Map<String, dynamic> _locs = {};
  bool _loaded = false;
  List<ll.LatLng> _route = [];
  bool _disposed = false;

  double get _plat {
    final v = widget.patientLat ?? widget.clientLat ?? 0;
    if (!_isValidLatLng(v, widget.patientLng ?? widget.clientLng ?? 0)) return _fallbackLat;
    return v;
  }

  double get _plng {
    final v = widget.patientLng ?? widget.clientLng ?? 0;
    if (!_isValidLatLng(widget.patientLat ?? widget.clientLat ?? 0, v)) return _fallbackLng;
    return v;
  }

  @override
  void initState() {
    super.initState();
    final db = FirebaseDatabase.instance;
    _subs.add(db.ref('onlineNurses').onValue.listen((e) {
      if (_disposed || !mounted) return;
      _online = _asMap(e.snapshot.value);
      _rebuild();
    }));
    _subs.add(db.ref('nurses').onValue.listen((e) {
      if (_disposed || !mounted) return;
      _profiles = _asMap(e.snapshot.value);
      _rebuild();
    }));
    _subs.add(db.ref('nurseLocations').onValue.listen((e) {
      if (_disposed || !mounted) return;
      _locs = _asMap(e.snapshot.value);
      _rebuild();
    }));
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _subs) s.cancel();
    _subs.clear();
    _mapCtrl.dispose();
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
      if (!_isValidLatLng(lat, lng)) continue;
      final dist = Geolocator.distanceBetween(_plat, _plng, lat, lng) / 1000;
      if (dist > widget.searchRadiusKm) continue;
      list.add({
        'id': uid,
        'name': prof['name'] ?? prof['fullName'] ?? 'Nurse',
        'photo': prof['photo'] ?? prof['photoUrl'] ?? prof['image'] ?? '',
        'phone': prof['phone'] ?? '',
        'lat': lat,
        'lng': lng,
        'distance': dist,
      });
    }
    list.sort((a, b) => _asDouble(a['distance']).compareTo(_asDouble(b['distance'])));
    setState(() {
      _nurses = list;
      _loaded = true;
      if (_selected == null && list.isNotEmpty && widget.autoPickNearest) {
        _selected = list.first;
        _loadRoute();
      }
    });
  }

  Future<void> _loadRoute() async {
    if (_selected == null) return;
    final from = ll.LatLng(_plat, _plng);
    final to = ll.LatLng(_asDouble(_selected!['lat']), _asDouble(_selected!['lng']));
    final r = await _routePoints(from, to);
    if (!_disposed && mounted) setState(() => _route = r);
  }

  void _pickNext() {
    if (_nurses.isEmpty) return;
    final idx = _selected == null ? -1 : _nurses.indexWhere((n) => n['id'] == _selected!['id']);
    final next = _nurses[(idx + 1) % _nurses.length];
    setState(() => _selected = next);
    _loadRoute();
  }

  @override
  Widget build(BuildContext context) {
    final sel = _selected;
    final markers = <Marker>[];
    // Patient marker
    markers.add(Marker(
      point: ll.LatLng(_plat, _plng),
      width: 40, height: 40,
      child: const Icon(Icons.location_on, color: Colors.blue, size: 40),
    ));
    // Nurse markers
    for (final n in _nurses) {
      final isSel = sel != null && sel['id'] == n['id'];
      markers.add(Marker(
        point: ll.LatLng(_asDouble(n['lat']), _asDouble(n['lng'])),
        width: isSel ? 60 : 50, height: isSel ? 60 : 50,
        child: GestureDetector(
          onTap: () { setState(() => _selected = n); _loadRoute(); },
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: isSel ? Colors.green : _pink, width: 3),
            ),
            child: ClipOval(child: (n['photo'] ?? '').toString().isEmpty
                ? Container(color: _pink, child: const Icon(Icons.person, color: Colors.white))
                : Image.network((n['photo']).toString(), fit: BoxFit.cover, errorBuilder: (_, __, ___) => Container(color: _pink, child: const Icon(Icons.person, color: Colors.white)))),
          ),
        ),
      ));
    }

    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(title: const Text('Find Nurse Near You', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), backgroundColor: _darkPink, iconTheme: const IconThemeData(color: Colors.white)),
      body: Column(children: [
        Container(
          width: double.infinity, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), color: _card,
          child: Text(
            !_loaded ? 'Loading nurses...' : _nurses.isEmpty ? 'No nurses nearby. Try again later.' : '${_nurses.length} nurse${_nurses.length == 1 ? '' : 's'} nearby',
            style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold, fontSize: 13)),
        ),
        Expanded(
          child: FlutterMap(
            mapController: _mapCtrl,
            options: MapOptions(initialCenter: ll.LatLng(_plat, _plng), initialZoom: 13),
            children: [
              TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'com.example.love_care_global'),
              if (_route.length > 1) PolylineLayer(polylines: [Polyline(points: _route, color: _pink, strokeWidth: 5)]),
              MarkerLayer(markers: markers),
            ],
          ),
        ),
        if (sel != null)
          Container(
            padding: const EdgeInsets.all(12), color: _card,
            child: Column(children: [
              Row(children: [
                _photo((sel['photo'] ?? '').toString(), 56),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text((sel['name'] ?? 'Nurse').toString().toUpperCase(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: _textDark)),
                  Text('${_asDouble(sel['distance']).toStringAsFixed(1)} km away • ${_etaMin(_asDouble(sel['distance']))} min • ONLINE', style: const TextStyle(color: Colors.green, fontSize: 12, fontWeight: FontWeight.bold)),
                ])),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context, Map<String, dynamic>.from(sel)),
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.green, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12)),
                  child: Text('Continue With Nurse ${(sel['name'] ?? '').toString().split(' ').first}', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13))),
              ]),
              const SizedBox(height: 10),
              SizedBox(width: double.infinity, child: OutlinedButton(onPressed: _pickNext, style: OutlinedButton.styleFrom(foregroundColor: _darkPink, side: const BorderSide(color: Colors.black26)), child: const Text('Look At Another One'))),
            ]),
          ),
        if (sel == null && _loaded)
          const Padding(padding: EdgeInsets.all(16), child: Text('No nurses nearby. Try again later.', style: TextStyle(color: _textGrey))),
      ]),
    );
  }
}

// ============ SMALL LIVE MAP ============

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
  double? _lat; double? _lng; List<ll.LatLng> _route = [];
  StreamSubscription<DatabaseEvent>? _sub; bool _disposed = false;
  @override
  void initState() {
    super.initState();
    _sub = FirebaseDatabase.instance.ref('nurseLocations/${widget.nurseId}').onValue.listen((e) async {
      if (_disposed || !mounted) return;
      final m = _asMap(e.snapshot.value);
      final lat = _asDouble(m['lat'] ?? m['latitude']);
      final lng = _asDouble(m['lng'] ?? m['longitude']);
      if (!_isValidLatLng(lat, lng)) return;
      final r = await _routePoints(ll.LatLng(lat, lng), ll.LatLng(widget.patientLat, widget.patientLng));
      if (!_disposed && mounted) setState(() { _lat = lat; _lng = lng; _route = r; });
    });
  }
  @override
  void dispose() { _disposed = true; _sub?.cancel(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final safeLat = _isValidLatLng(widget.patientLat, widget.patientLng) ? widget.patientLat : _fallbackLat;
    final safeLng = _isValidLatLng(widget.patientLat, widget.patientLng) ? widget.patientLng : _fallbackLng;
    double distKm = 0;
    if (_lat != null && _lng != null) distKm = Geolocator.distanceBetween(_lat!, _lng!, safeLat, safeLng) / 1000;
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(title: Text(widget.nurseName, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white)), backgroundColor: _darkPink, iconTheme: const IconThemeData(color: Colors.white)),
      body: Column(children: [
        Container(width: double.infinity, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), color: _card,
          child: Text(_lat == null ? 'Locating nurse...' : '${distKm.toStringAsFixed(1)} km • ${_etaMin(distKm)} min', style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold, fontSize: 13))),
        Expanded(child: FlutterMap(
          options: MapOptions(initialCenter: ll.LatLng(safeLat, safeLng), initialZoom: 13),
          children: [
            TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'com.example.love_care_global'),
            if (_route.length > 1) PolylineLayer(polylines: [Polyline(points: _route, color: _pink, strokeWidth: 5)]),
            MarkerLayer(markers: [
              Marker(point: ll.LatLng(safeLat, safeLng), width: 40, height: 40, child: const Icon(Icons.location_on, color: Colors.blue, size: 40)),
              if (_lat != null && _lng != null) Marker(point: ll.LatLng(_lat!, _lng!), width: 60, height: 60, child: Container(decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.green, width: 3)), child: ClipOval(child: widget.nursePhoto.isEmpty ? Container(color: _pink, child: const Icon(Icons.person, color: Colors.white)) : Image.network(widget.nursePhoto, fit: BoxFit.cover)))),
            ]),
          ],
        )),
        Container(padding: const EdgeInsets.all(12), color: _card, child: SizedBox(width: double.infinity, child: ElevatedButton.icon(
          onPressed: _lat == null ? null : () => _openGoogleMaps(widget.patientLat, widget.patientLng, widget.nurseName),
          icon: const Icon(Icons.navigation, color: Colors.white),
          label: const Text('Navigate', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          style: ElevatedButton.styleFrom(backgroundColor: _pink, padding: const EdgeInsets.symmetric(vertical: 14))))),
      ]),
    );
  }
}

// ============ NURSE TRIP MAP ============

class NurseTripMap extends StatefulWidget {
  final String nurseId; final String nurseName; final String nursePhoto; final double patientLat; final double patientLng;
  const NurseTripMap({super.key, required this.nurseId, required this.nurseName, required this.nursePhoto, required this.patientLat, required this.patientLng});
  @override
  State<NurseTripMap> createState() => _NurseTripMapState();
}

class _NurseTripMapState extends State<NurseTripMap> {
  double? _lat; double? _lng; List<ll.LatLng> _route = [];
  StreamSubscription<DatabaseEvent>? _sub; bool _disposed = false;
  @override
  void initState() {
    super.initState();
    _sub = FirebaseDatabase.instance.ref('nurseLocations/${widget.nurseId}').onValue.listen((e) async {
      if (_disposed || !mounted) return;
      final m = _asMap(e.snapshot.value);
      final lat = _asDouble(m['lat'] ?? m['latitude']);
      final lng = _asDouble(m['lng'] ?? m['longitude']);
      if (!_isValidLatLng(lat, lng)) return;
      final r = await _routePoints(ll.LatLng(widget.patientLat, widget.patientLng), ll.LatLng(lat, lng));
      if (!_disposed && mounted) setState(() { _lat = lat; _lng = lng; _route = r; });
    });
  }
  @override
  void dispose() { _disposed = true; _sub?.cancel(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.nurseName, style: const TextStyle(color: Colors.white)), backgroundColor: _darkPink, iconTheme: const IconThemeData(color: Colors.white)),
      body: FlutterMap(
        options: MapOptions(initialCenter: ll.LatLng(widget.patientLat, widget.patientLng), initialZoom: 13),
        children: [
          TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'com.example.love_care_global'),
          if (_route.length > 1) PolylineLayer(polylines: [Polyline(points: _route, color: _pink, strokeWidth: 5)]),
          MarkerLayer(markers: [
            Marker(point: ll.LatLng(widget.patientLat, widget.patientLng), width: 40, height: 40, child: const Icon(Icons.location_on, color: Colors.blue, size: 40)),
            if (_lat != null && _lng != null) Marker(point: ll.LatLng(_lat!, _lng!), width: 50, height: 50, child: const Icon(Icons.location_on, color: Colors.green, size: 40)),
          ]),
        ],
      ),
    );
  }
}
