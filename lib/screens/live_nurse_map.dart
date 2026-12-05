import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

// ===== COLORS =====
const _darkPink = Color(0xFF880E4F);
const _pink = Color(0xFFC2185B);
const _bg = Color(0xFFF5F5F5);
const _card = Colors.white;
const _textDark = Colors.black87;
const _textGrey = Colors.black54;

// Accra fallback if patient location no dey
const double _fallbackLat = 5.6037;
const double _fallbackLng = -0.1870;

// ===== HELPERS =====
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

// Real road route - OSRM - so pink line go follow road, no be straight line
Future<List<LatLng>> _routePoints(LatLng from, LatLng to) async {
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
    return coords.map((c) => LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble())).toList();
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

// ============================================================
// 1. LIVE NURSE MAP - BOOK NURSE PAGE - GOOGLE MAP + TILES
// NO Scaffold, NO AppBar - Book Nurse page already get Scaffold.
// Fixed height 360 - e get end, no endless scroll.
// Tiles: Real Google Map tiles - need API Key + build.yml fixed
// ============================================================

class LiveNurseMap extends StatefulWidget {
  final double? patientLat;
  final double? patientLng;
  final double? clientLat;
  final double? clientLng;
  final double searchRadiusKm;
  final bool autoPickNearest;
  final bool hideRoute;
  final double? mapHeight;
  final ValueChanged<Map<String, dynamic>>? onSelect;
  const LiveNurseMap({
    super.key,
    this.patientLat,
    this.patientLng,
    this.clientLat,
    this.clientLng,
    this.searchRadiusKm = 20,
    this.autoPickNearest = true,
    this.hideRoute = false,
    this.mapHeight,
    this.onSelect,
  });
  @override
  State<LiveNurseMap> createState() => _LiveNurseMapState();
}

class _LiveNurseMapState extends State<LiveNurseMap> {
  GoogleMapController? _mapCtrl;
  List<Map> _nurses = [];
  Map? _selected;
  final List<StreamSubscription<DatabaseEvent>> _subs = [];
  Map<String, dynamic> _online = {};
  Map<String, dynamic> _profiles = {};
  Map<String, dynamic> _locs = {};
  bool _loaded = false;
  List<LatLng> _route = [];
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
    // LOGIC 1: Who dey online?
    _subs.add(db.ref('onlineNurses').onValue.listen((e) {
      if (_disposed || !mounted) return;
      _online = _asMap(e.snapshot.value);
      _rebuild();
    }));
    // LOGIC 2: Nurse profile - name, photo, phone
    _subs.add(db.ref('nurses').onValue.listen((e) {
      if (_disposed || !mounted) return;
      _profiles = _asMap(e.snapshot.value);
      _rebuild();
    }));
    // LOGIC 3: Nurse live location - lat/lng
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
    _mapCtrl?.dispose();
    super.dispose();
  }

  // LOGIC 4: Filter - only online + get valid lat/lng + inside 20km + sort by nearest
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
        'uid': uid,
        'name': prof['name'] ?? prof['fullName'] ?? 'Nurse',
        'photo': prof['photo'] ?? prof['photoUrl'] ?? prof['image'] ?? '',
        'photoUrl': prof['photo'] ?? prof['photoUrl'] ?? prof['image'] ?? '',
        'video': prof['video'] ?? prof['videoUrl'] ?? prof['introVideo'] ?? '',
        'specialty': prof['specialty'] ?? 'Home Nursing',
        'ratingAvg': prof['ratingAvg'] ?? prof['rating'] ?? prof['averageRating'] ?? 0,
        'ratingCount': prof['ratingCount'] ?? 0,
        'phone': '',
        'lat': lat,
        'lng': lng,
        'distance': dist,
      });
    }
    list.sort((a, b) => _asDouble(a['distance']).compareTo(_asDouble(b['distance'])));
    setState(() {
      _nurses = list;
      _loaded = true;
      // LOGIC 5: Auto pick nearest nurse
      if (_selected == null && list.isNotEmpty && widget.autoPickNearest) {
        _selected = list.first;
        _loadRoute();
      }
    });
  }

  // LOGIC 6: Load road route patient -> nurse
  Future<void> _loadRoute() async {
    if (widget.hideRoute) { if (mounted) setState(() => _route = []); return; }
    if (_selected == null) return;
    final from = LatLng(_plat, _plng);
    final to = LatLng(_asDouble(_selected!['lat']), _asDouble(_selected!['lng']));
    final r = await _routePoints(from, to);
    if (!_disposed && mounted) setState(() => _route = r);
  }

  // LOGIC 7: Look at another nurse - cycle
  void _pickNext() {
    if (_nurses.isEmpty) return;
    final idx = _selected == null ? -1 : _nurses.indexWhere((n) => n['id'] == _selected!['id']);
    final next = _nurses[(idx + 1) % _nurses.length];
    setState(() => _selected = next);
    _loadRoute();
    // Move camera to new nurse
    _mapCtrl?.animateCamera(CameraUpdate.newLatLng(LatLng(_asDouble(next['lat']), _asDouble(next['lng']))));
  }

  void _showPhotoVideo(Map sel) {
    final photo = (sel['photo'] ?? '').toString();
    final video = (sel['video'] ?? '').toString();
    showModalBottomSheet(context: context, isScrollControlled: true, backgroundColor: Colors.white, shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))), builder: (_) => _NurseMediaSheet(photo: photo, video: video, name: (sel['name'] ?? 'Nurse').toString()));
  }

  @override
  Widget build(BuildContext context) {
    final sel = _selected;

    // LOGIC 8: Markers - blue = patient, rose = nurse, green = selected nurse
    final Set<Marker> markers = {};
    markers.add(Marker(
      markerId: const MarkerId('patient'),
      position: LatLng(_plat, _plng),
      infoWindow: const InfoWindow(title: 'Patient Location'),
      icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueBlue),
    ));
    for (final n in _nurses) {
      final isSel = sel != null && sel['id'] == n['id'];
      markers.add(Marker(
        markerId: MarkerId('nurse_${n['id']}'),
        position: LatLng(_asDouble(n['lat']), _asDouble(n['lng'])),
        infoWindow: InfoWindow(title: (n['name'] ?? 'Nurse').toString(), snippet: '${_asDouble(n['distance']).toStringAsFixed(1)} km away'),
        icon: BitmapDescriptor.defaultMarkerWithHue(isSel ? BitmapDescriptor.hueGreen : BitmapDescriptor.hueRose),
        onTap: () {
          setState(() => _selected = n);
          _loadRoute();
        },
      ));
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Top status bar
        Container(
          width: double.infinity, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), color: _card,
          child: Text(
            !_loaded ? 'Loading nurses...' : _nurses.isEmpty ? 'No nurses nearby. Try again later.' : '${_nurses.length} nurse${_nurses.length == 1 ? '' : 's'} nearby • Tap pin to select',
            style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold, fontSize: 13)),
        ),
        // ===== GOOGLE MAP - TILES GO COME HERE =====
        // Fixed 360 height - e get end, no endless scroll
        // Tiles need: API Key in Manifest (build.yml dey inject am) + SHA-1 match
        SizedBox(
          height: widget.mapHeight ?? 360,
          width: double.infinity,
          child: GoogleMap(
            initialCameraPosition: CameraPosition(target: LatLng(_plat, _plng), zoom: 13),
            onMapCreated: (c) => _mapCtrl = c,
            markers: markers,
            polylines: widget.hideRoute ? {} : (_route.length > 1 ? {Polyline(polylineId: const PolylineId('route'), points: _route, color: _pink, width: 5, jointType: JointType.round, startCap: Cap.roundCap, endCap: Cap.roundCap)} : {}),
            myLocationEnabled: false,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: true,
            mapToolbarEnabled: false,
            compassEnabled: true,
            mapType: MapType.normal, // Normal Google tiles - streets, names, buildings
          ),
        ),
        // Selected nurse card - all logics
        if (sel != null)
          Container(
            padding: const EdgeInsets.all(12), color: _card,
            child: Column(children: [
              Row(children: [
                _photo((sel['photo'] ?? '').toString(), 56),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text((sel['name'] ?? 'Nurse').toString().toUpperCase(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: _textDark)),
                  const SizedBox(height: 2),
                  Text('${_asDouble(sel['distance']).toStringAsFixed(1)} km away • ${_etaMin(_asDouble(sel['distance']))} min • ONLINE', style: const TextStyle(color: Colors.green, fontSize: 12, fontWeight: FontWeight.bold)),
                  Row(children: [const Icon(Icons.star, color: Colors.amber, size: 15), const SizedBox(width: 3), Text(_asDouble(sel['ratingAvg']) > 0 ? '${_asDouble(sel['ratingAvg']).toStringAsFixed(1)} (${_asDouble(sel['ratingCount']).toInt()})' : 'Not rated yet', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: _textDark))]),
                  Text('Tap pin or Look At Another One to change', style: const TextStyle(color: _textGrey, fontSize: 11)),
                ])),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () { final m = Map<String, dynamic>.from(sel); m.remove('phone'); if (widget.onSelect != null) { widget.onSelect!(m); } else { Navigator.pop(context, m); } },
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.green, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12)),
                  child: Text('Continue With Nurse ${(sel['name'] ?? '').toString().split(' ').first}', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13))),
              ]),
              const SizedBox(height: 10),
              SizedBox(width: double.infinity, child: OutlinedButton(onPressed: () => _showPhotoVideo(sel), style: OutlinedButton.styleFrom(foregroundColor: _darkPink, side: const BorderSide(color: Colors.black26)), child: const Text('Watch Photo + Video'))),
              const SizedBox(height: 8),
              SizedBox(width: double.infinity, child: OutlinedButton(onPressed: _pickNext, style: OutlinedButton.styleFrom(foregroundColor: _darkPink, side: const BorderSide(color: Colors.black26)), child: const Text('Look At Another One'))),
            ]),
          ),
        if (sel == null && _loaded)
          const Padding(padding: EdgeInsets.all(16), child: Text('No nurses nearby. Try again later.', style: TextStyle(color: _textGrey))),
      ],
    );
  }
}

// ============================================================
// 2. UBER LIVE MAP - CLIENT DEY TRACK NURSE DEY COME - FULL PAGE
// ============================================================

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
  double? _lat; double? _lng; List<LatLng> _route = [];
  StreamSubscription<DatabaseEvent>? _sub; bool _disposed = false;
  GoogleMapController? _ctrl;
  @override
  void initState() {
    super.initState();
    _sub = FirebaseDatabase.instance.ref('nurseLocations/${widget.nurseId}').onValue.listen((e) async {
      if (_disposed || !mounted) return;
      final m = _asMap(e.snapshot.value);
      final lat = _asDouble(m['lat'] ?? m['latitude']);
      final lng = _asDouble(m['lng'] ?? m['longitude']);
      if (!_isValidLatLng(lat, lng)) return;
      final r = await _routePoints(LatLng(lat, lng), LatLng(widget.patientLat, widget.patientLng));
      if (!_disposed && mounted) setState(() { _lat = lat; _lng = lng; _route = r; });
    });
  }
  @override
  void dispose() { _disposed = true; _sub?.cancel(); _ctrl?.dispose(); super.dispose(); }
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
          child: Text(_lat == null ? 'Locating nurse...' : '${distKm.toStringAsFixed(1)} km • ${_etaMin(distKm)} min • Nurse dey come', style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold, fontSize: 13))),
        Expanded(child: GoogleMap(
          initialCameraPosition: CameraPosition(target: LatLng(safeLat, safeLng), zoom: 13),
          onMapCreated: (c) => _ctrl = c,
          markers: {
            Marker(markerId: const MarkerId('patient'), position: LatLng(safeLat, safeLng), infoWindow: const InfoWindow(title: 'Patient'), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueBlue)),
            if (_lat != null && _lng != null) Marker(markerId: const MarkerId('nurse'), position: LatLng(_lat!, _lng!), infoWindow: InfoWindow(title: widget.nurseName), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen)),
          },
          polylines: _route.length > 1 ? {Polyline(polylineId: const PolylineId('route'), points: _route, color: _pink, width: 5)} : {},
          mapType: MapType.normal,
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

// ============================================================
// 3. NURSE TRIP MAP - NURSE DEY GO PATIENT HOUSE
// ============================================================

class NurseTripMap extends StatefulWidget {
  final String nurseId; final String nurseName; final String nursePhoto; final double patientLat; final double patientLng;
  const NurseTripMap({super.key, required this.nurseId, required this.nurseName, required this.nursePhoto, required this.patientLat, required this.patientLng});
  @override
  State<NurseTripMap> createState() => _NurseTripMapState();
}

class _NurseTripMapState extends State<NurseTripMap> {
  double? _lat; double? _lng; List<LatLng> _route = [];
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
      final r = await _routePoints(LatLng(widget.patientLat, widget.patientLng), LatLng(lat, lng));
      if (!_disposed && mounted) setState(() { _lat = lat; _lng = lng; _route = r; });
    });
  }
  @override
  void dispose() { _disposed = true; _sub?.cancel(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.nurseName, style: const TextStyle(color: Colors.white)), backgroundColor: _darkPink, iconTheme: const IconThemeData(color: Colors.white)),
      body: GoogleMap(
        initialCameraPosition: CameraPosition(target: LatLng(widget.patientLat, widget.patientLng), zoom: 13),
        markers: {
          Marker(markerId: const MarkerId('patient'), position: LatLng(widget.patientLat, widget.patientLng), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueBlue)),
          if (_lat != null && _lng != null) Marker(markerId: const MarkerId('nurse'), position: LatLng(_lat!, _lng!), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen)),
        },
        polylines: _route.length > 1 ? {Polyline(polylineId: const PolylineId('route'), points: _route, color: _pink, width: 5)} : {},
        mapType: MapType.normal,
      ),
    );
  }
}


class _NurseMediaSheet extends StatefulWidget {
  final String photo; final String video; final String name;
  const _NurseMediaSheet({required this.photo, required this.video, required this.name});
  @override State<_NurseMediaSheet> createState() => _NurseMediaSheetState();
}
class _NurseMediaSheetState extends State<_NurseMediaSheet> {
  VideoPlayerController? _ctrl; bool _failed = false;
  @override void initState() { super.initState(); if (widget.video.isNotEmpty) { final c = VideoPlayerController.networkUrl(Uri.parse(widget.video)); c.initialize().then((_) { if (mounted) setState(() => _ctrl = c); }).catchError((_) { if (mounted) setState(() => _failed = true); }); } }
  @override void dispose() { _ctrl?.dispose(); super.dispose(); }
  @override Widget build(BuildContext context) {
    return DraggableScrollableSheet(initialChildSize: 0.85, maxChildSize: 0.95, minChildSize: 0.5, expand: false, builder: (_, ctrl) => SingleChildScrollView(controller: ctrl, padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Center(child: Container(width: 40, height: 5, decoration: BoxDecoration(color: Colors.black12, borderRadius: BorderRadius.circular(10)))),
      const SizedBox(height: 12),
      Text(widget.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
      const SizedBox(height: 12),
      const Text('Photo', style: TextStyle(fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      ClipRRect(borderRadius: BorderRadius.circular(14), child: widget.photo.isNotEmpty ? Image.network(widget.photo, height: 220, width: double.infinity, fit: BoxFit.cover) : Container(height: 140, color: Colors.black12, child: const Center(child: Text('No photo')))),
      const SizedBox(height: 16),
      const Text('Video', style: TextStyle(fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      if (widget.video.isEmpty) Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(color: Colors.black12, borderRadius: BorderRadius.circular(12)), child: const Text('No video for this nurse.'))
      else if (_ctrl == null && !_failed) Container(height: 220, color: Colors.black, child: const Center(child: CircularProgressIndicator(color: Colors.white)))
      else if (_ctrl != null) Column(children: [ClipRRect(borderRadius: BorderRadius.circular(14), child: AspectRatio(aspectRatio: _ctrl!.value.aspectRatio, child: VideoPlayer(_ctrl!))), const SizedBox(height: 8), SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: () => setState(() => _ctrl!.value.isPlaying ? _ctrl!.pause() : _ctrl!.play()), icon: Icon(_ctrl!.value.isPlaying ? Icons.pause : Icons.play_arrow), label: Text(_ctrl!.value.isPlaying ? 'Pause Video' : 'Play Video')))])
      else const Text('Video could not load.'),
      const SizedBox(height: 20),
    ])));
  }
}
