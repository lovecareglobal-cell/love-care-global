import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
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

// ---- Google Maps marker icons (photo in circle / cluster count) ----
// Cache so the same photo is not re-downloaded on every rebuild.
final Map<String, BitmapDescriptor> _iconCache = {};

Future<BitmapDescriptor> _photoIcon(String url, {int size = 132, Color border = Colors.white}) async {
  if (url.isNotEmpty && _iconCache.containsKey(url)) return _iconCache[url]!;
  try {
    Uint8List bytes;
    if (url.isEmpty) {
      bytes = await _circleIconBytes(null, size: size, border: border);
    } else {
      final res = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) throw Exception('photo');
      bytes = await _circleIconBytes(res.bodyBytes, size: size, border: border);
    }
    final d = BitmapDescriptor.bytes(bytes);
    if (url.isNotEmpty) _iconCache[url] = d;
    return d;
  } catch (_) {
    return BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRose);
  }
}

Future<Uint8List> _circleIconBytes(Uint8List? photoBytes, {required int size, required Color border}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final double r = size / 2;
  final center = ui.Offset(r, r);
  // White border ring
  final borderPaint = ui.Paint()..color = border..style = ui.PaintingStyle.fill;
  canvas.drawCircle(center, r, borderPaint);
  // Clip inner circle
  final clipPath = ui.Path()..addOval(ui.Rect.fromCircle(center: center, radius: r - 5));
  canvas.save();
  canvas.clipPath(clipPath);
  if (photoBytes != null) {
    final codec = await ui.instantiateImageCodec(photoBytes, targetWidth: size, targetHeight: size);
    final frame = await codec.getNextFrame();
    final img = frame.image;
    canvas.drawImageRect(img, ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()), ui.Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()), ui.Paint());
    img.dispose();
  } else {
    final bg = ui.Paint()..color = _pink;
    canvas.drawRect(ui.Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()), bg);
  }
  canvas.restore();
  final picture = recorder.endRecording();
  final out = await picture.toImage(size, size);
  final data = await out.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

Future<BitmapDescriptor> _clusterIcon(int count) async {
  final key = 'cluster_$count';
  if (_iconCache.containsKey(key)) return _iconCache[key]!;
  const int size = 150;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final center = const ui.Offset(75, 75);
  canvas.drawCircle(center, 70, ui.Paint()..color = Colors.white);
  canvas.drawCircle(center, 62, ui.Paint()..color = _pink);
  final tp = ui.TextPainter(text: ui.TextSpan(text: '$count', style: const ui.TextStyle(color: Colors.white, fontSize: 52, fontWeight: ui.FontWeight.bold)), textDirection: ui.TextDirection.ltr);
  tp.layout();
  tp.paint(canvas, ui.Offset(75 - tp.width / 2, 75 - tp.height / 2));
  final picture = recorder.endRecording();
  final img = await picture.toImage(size, size);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  final d = BitmapDescriptor.bytes(data!.buffer.asUint8List());
  _iconCache[key] = d;
  return d;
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
  GoogleMapController? _ctrl;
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
  Set<Marker> _markers = {};
  bool _markersLoading = false;

  double get _plat { final v = widget.patientLat ?? widget.clientLat ?? 0; return v == 0 ? 5.6037 : v; }
  double get _plng { final v = widget.patientLng ?? widget.clientLng ?? 0; return v == 0 ? -0.1870 : v; }

  @override
  void initState() {
    super.initState();
    final db = FirebaseDatabase.instance;
    _subs.add(db.ref('onlineNurses').onValue.listen((e) { _online = _asMap(e.snapshot.value); _rebuild(); }));
    _subs.add(db.ref('nurses').onValue.listen((e) { _profiles = _asMap(e.snapshot.value); _rebuild(); }));
    _subs.add(db.ref('nurseLocations').onValue.listen((e) { _locs = _asMap(e.snapshot.value); _rebuild(); }));
  }

  @override
  void dispose() {
    for (final s in _subs) { s.cancel(); }
    super.dispose();
  }

  void _rebuild() {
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
    if (!mounted) return;
    final bool wasEmpty = _selected == null;
    setState(() {
      _nurses = list;
      _loaded = true;
      if (_selected != null && !_nurses.any((n) => n['uid'] == _selected!['uid'])) _selected = null;
      if (_selected == null && widget.autoPickNearest && _nurses.isNotEmpty) _selected = _nurses.first;
    });
    if (wasEmpty && _selected != null) _loadRoute();
    if (_selected != null) {
      final updated = _nurses.firstWhere((n) => n['uid'] == _selected!['uid'], orElse: () => _selected!);
      if ((_asDouble(updated['lat']) - _asDouble(_selected!['lat'])).abs() > 0.0005 || (_asDouble(updated['lng']) - _asDouble(_selected!['lng'])).abs() > 0.0005) {
        _selected = updated;
        _loadRoute();
      }
    }
    _refreshMarkers();
  }

  Future<void> _loadRoute() async {
    if (_selected == null || _routeLoading) return;
    _routeLoading = true;
    final pts = await _routePoints(LatLng(_asDouble(_selected!['lat']), _asDouble(_selected!['lng'])), LatLng(_plat, _plng));
    if (!mounted) return;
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

  Future<void> _refreshMarkers() async {
    if (_markersLoading || !mounted) return;
    _markersLoading = true;
    final Set<Marker> markers = {};
    markers.add(Marker(markerId: const MarkerId('patient'), position: LatLng(_plat, _plng), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRose), infoWindow: const InfoWindow(title: 'Patient')));
    for (final c in _clusters()) {
      if (c.nurses.length > 1 && _zoom < 15) {
        final icon = await _clusterIcon(c.nurses.length);
        markers.add(Marker(markerId: MarkerId('cluster_${c.center.latitude}_${c.center.longitude}'), position: c.center, icon: icon, onTap: () { _ctrl?.animateCamera(CameraUpdate.newLatLngZoom(c.center, _zoom + 2)); }));
      } else {
        for (final n in c.nurses) {
          final isSel = _selected != null && _selected!['uid'] == n['uid'];
          final icon = await _photoIcon((n['photo'] ?? '').toString(), border: isSel ? _pink : Colors.white);
          markers.add(Marker(markerId: MarkerId('nurse_${n['uid']}'), position: LatLng(_asDouble(n['lat']), _asDouble(n['lng'])), icon: icon, infoWindow: InfoWindow(title: '${n['name']}', snippet: '${_asDouble(n['distance']).toStringAsFixed(1)} km away'), onTap: () => _pick(n)));
        }
      }
    }
    if (!mounted) return;
    setState(() { _markers = markers; _markersLoading = false; });
  }

  void _pick(Map n) {
    setState(() => _selected = n);
    _ctrl?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(_asDouble(n['lat']), _asDouble(n['lng'])), math.max(_zoom, 15)));
    _loadRoute();
    _refreshMarkers();
  }

  void _pickNext() {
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
        Expanded(child: GoogleMap(
          initialCameraPosition: CameraPosition(target: LatLng(_plat, _plng), zoom: 13),
          markers: _markers,
          polylines: _route.length > 1 ? {Polyline(polylineId: const PolylineId('route'), points: _route, color: _pink, width: 5), Polyline(polylineId: const PolylineId('route_bg'), points: _route, color: Colors.white.withOpacity(0.35), width: 8, zIndex: 0)} : {},
          myLocationEnabled: false,
          zoomControlsEnabled: true,
          onMapCreated: (c) { _ctrl = c; if (mounted) _refreshMarkers(); },
          onCameraMove: (pos) { _zoom = pos.zoom; },
          onCameraIdle: () => _refreshMarkers(),
        )),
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
  Set<Marker> _markers = {};

  @override
  void initState() {
    super.initState();
    _sub = FirebaseDatabase.instance.ref('nurseLocations/${widget.nurseId}').onValue.listen((e) async {
      final d = _asMap(e.snapshot.value);
      final lat = _asDouble(d['lat'] ?? d['latitude']);
      final lng = _asDouble(d['lng'] ?? d['longitude']);
      if ((lat != 0 || lng != 0) && mounted) {
        setState(() { _lat = lat; _lng = lng; });
        final pts = await _routePoints(LatLng(lat, lng), LatLng(widget.patientLat, widget.patientLng));
        if (mounted) setState(() => _route = pts);
        _refreshMarkers();
      }
    });
  }

  Future<void> _refreshMarkers() async {
    final markers = <Marker>{
      Marker(markerId: const MarkerId('patient'), position: LatLng(widget.patientLat, widget.patientLng), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRose), infoWindow: InfoWindow(title: widget.patientName.isEmpty ? 'Patient' : widget.patientName)),
    };
    if (_lat != null && _lng != null) {
      final icon = await _photoIcon(widget.nursePhoto);
      markers.add(Marker(markerId: const MarkerId('nurse'), position: LatLng(_lat!, _lng!), icon: icon, infoWindow: InfoWindow(title: widget.nurseName)));
    }
    if (mounted) setState(() => _markers = markers);
  }

  @override
  void dispose() { _sub?.cancel(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final distKm = (_lat == null) ? 0.0 : Geolocator.distanceBetween(_lat!, _lng!, widget.patientLat, widget.patientLng) / 1000;
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(title: Text(widget.nurseName, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)), backgroundColor: _darkPink),
      body: Column(children: [
        Container(width: double.infinity, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), color: _card, child: Text(_lat == null ? 'Locating nurse...' : '${distKm.toStringAsFixed(1)} km • ${_etaMin(distKm)} min', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold, fontSize: 13))),
        Expanded(child: GoogleMap(
          initialCameraPosition: CameraPosition(target: LatLng(widget.patientLat, widget.patientLng), zoom: 13),
          markers: _markers,
          polylines: _route.length > 1 ? {Polyline(polylineId: const PolylineId('route'), points: _route, color: _pink, width: 5)} : {},
        )),
        Container(padding: const EdgeInsets.all(12), color: _card, child: SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: _navigating || _lat == null ? null : () async { setState(() => _navigating = true); await _openGoogleMaps(widget.patientLat, widget.patientLng, widget.patientName); if (mounted) setState(() => _navigating = false); }, icon: const Icon(Icons.navigation, color: Colors.white), label: const Text('Navigate', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), style: ElevatedButton.styleFrom(backgroundColor: _pink, padding: const EdgeInsets.symmetric(vertical: 14))))),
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
  Set<Marker> _markers = {};
  @override
  void initState() {
    super.initState();
    _sub = FirebaseDatabase.instance.ref('nurseLocations/${widget.nurseId}').onValue.listen((e) async {
      final d = _asMap(e.snapshot.value);
      final lat = _asDouble(d['lat'] ?? d['latitude']);
      final lng = _asDouble(d['lng'] ?? d['longitude']);
      if ((lat != 0 || lng != 0) && mounted) {
        setState(() { _lat = lat; _lng = lng; });
        final icon = await _photoIcon(widget.nursePhoto);
        if (mounted) setState(() { _markers = {Marker(markerId: const MarkerId('patient'), position: LatLng(widget.patientLat, widget.patientLng), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRose)), Marker(markerId: const MarkerId('nurse'), position: LatLng(lat, lng), icon: icon, infoWindow: InfoWindow(title: widget.nurseName))}; });
      }
    });
  }
  @override
  void dispose() { _sub?.cancel(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    return SizedBox(height: 220, child: ClipRRect(borderRadius: BorderRadius.circular(14), child: GoogleMap(
      initialCameraPosition: CameraPosition(target: LatLng(widget.patientLat, widget.patientLng), zoom: 13),
      markers: _markers,
      zoomControlsEnabled: false,
      liteModeEnabled: false,
    )));
  }
}
