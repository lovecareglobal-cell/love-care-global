import 'dart:async';
import 'dart:convert';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

/// live_nurse_map.dart - FULL FILE - CLIENT + NURSE CONNECT TO SAME FILE
/// 1. LiveNurseMap  - Book Nurse page - Client sees cluster nurses, picks one
/// 2. UberLiveMap   - Client auto-opens - READS nurseLocations/<nurseId> - tracks nurse coming
/// 3. NurseTripMap  - Nurse auto-opens on On The Way - WRITES + READS nurseLocations/<nurseId>
/// Same RTDB path: nurseLocations / nurseLiveLocations / liveNurseLocations
/// Same route: OSRM driving route
/// CEO reads same GPS on his OSM map

const Color _pink = Color(0xFF8E0038);
const Color _darkPink = Color(0xFF8E0038);
const Color _card = Color(0xFF5A0A2E);
const Color _textGrey = Color(0xFF757575);
const double _fallbackLat = 5.6037;
const double _fallbackLng = -0.1870;

Map<String, dynamic> _asMap(dynamic v) {
  if (v is Map) return Map<String, dynamic>.from(v);
  return {};
}

double _asDouble(dynamic v) {
  if (v == null) return 0;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString()) ?? 0;
}

bool _isValidLatLng(double lat, double lng) {
  if (lat == 0 && lng == 0) return false;
  if (lat < -90 || lat > 90) return false;
  if (lng < -180 || lng > 180) return false;
  return true;
}

Future<List<LatLng>> _routePoints(LatLng from, LatLng to) async {
  try {
    if (!_isValidLatLng(from.latitude, from.longitude)) return [from, to];
    if (!_isValidLatLng(to.latitude, to.longitude)) return [from, to];
    final uri = Uri.parse('https://router.project-osrm.org/route/v1/driving/${from.longitude},${from.latitude};${to.longitude},${to.latitude}?overview=full&geometries=geojson');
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
  final uri = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lng&travelmode=driving');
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
    // LOGIC 3: Nurse locations - live GPS
    _subs.add(db.ref('nurseLocations').onValue.listen((e) {
      if (_disposed || !mounted) return;
      _locs = _asMap(e.snapshot.value);
      _rebuild();
    }));
    // Fallback: also check nurseLiveLocations
    _subs.add(db.ref('nurseLiveLocations').onValue.listen((e) {
      if (_disposed || !mounted) return;
      final m = _asMap(e.snapshot.value);
      m.forEach((k, v) {
        if (!_locs.containsKey(k)) _locs[k] = v;
      });
      _rebuild();
    }));
  }

  void _rebuild() {
    final List<Map> list = [];
    _locs.forEach((nurseId, loc) {
      final l = _asMap(loc);
      final lat = _asDouble(l['lat'] ?? l['latitude'] ?? l['nurseLat']);
      final lng = _asDouble(l['lng'] ?? l['longitude'] ?? l['nurseLng']);
      if (!_isValidLatLng(lat, lng)) return;
      // Distance from patient
      final distKm = Geolocator.distanceBetween(_plat, _plng, lat, lng) / 1000;
      if (distKm > widget.searchRadiusKm) return;
      final profile = _asMap(_profiles[nurseId]);
      final online = _asMap(_online[nurseId]);
      final isOnline = online.isNotEmpty || profile['status'] == 'available' || profile['availability'] == 'available';
      if (!isOnline && _online.isNotEmpty) return;
      list.add({
        'nurseId': nurseId,
        'id': nurseId,
        'lat': lat,
        'lng': lng,
        'name': profile['name'] ?? l['nurseName'] ?? 'Nurse',
        'nurseName': profile['name'] ?? l['nurseName'] ?? 'Nurse',
        'photo': profile['photo'] ?? profile['photoUrl'] ?? l['nursePhoto'] ?? '',
        'phone': profile['phone'] ?? '',
        'rating': profile['rating'] ?? 5.0,
        'distanceKm': distKm,
        'status': profile['status'] ?? 'available',
      });
    });
    list.sort((a, b) => (a['distanceKm'] as double).compareTo(b['distanceKm'] as double));
    if (!_disposed && mounted) {
      setState(() {
        _nurses = list;
        _loaded = true;
        if (widget.autoPickNearest && list.isNotEmpty && _selected == null) {
          _selected = list.first;
          widget.onSelect?.call(Map<String, dynamic>.from(list.first));
          _updateRoute();
        }
      });
    }
  }

  Future<void> _updateRoute() async {
    if (_selected == null || widget.hideRoute) return;
    final lat = _asDouble(_selected!['lat']);
    final lng = _asDouble(_selected!['lng']);
    final r = await _routePoints(LatLng(lat, lng), LatLng(_plat, _plng));
    if (!_disposed && mounted) setState(() => _route = r);
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _subs) s.cancel();
    _mapCtrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Set<Marker> markers = {
      Marker(
        markerId: const MarkerId('patient'),
        position: LatLng(_plat, _plng),
        infoWindow: const InfoWindow(title: 'Patient Home'),
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
      ),
    };
    for (final n in _nurses) {
      final isSel = _selected != null && _selected!['nurseId'] == n['nurseId'];
      markers.add(Marker(
        markerId: MarkerId('nurse_${n['nurseId']}'),
        position: LatLng(_asDouble(n['lat']), _asDouble(n['lng'])),
        infoWindow: InfoWindow(title: '${n['nurseName']}', snippet: '${(n['distanceKm'] as double).toStringAsFixed(1)} km away'),
        icon: BitmapDescriptor.defaultMarkerWithHue(isSel ? BitmapDescriptor.hueGreen : BitmapDescriptor.hueAzure),
        onTap: () {
          setState(() => _selected = n);
          widget.onSelect?.call(Map<String, dynamic>.from(n));
          _updateRoute();
        },
      ));
    }
    final sel = _selected;
    return Column(children: [
      SizedBox(
        height: widget.mapHeight ?? 360,
        child: GoogleMap(
          initialCameraPosition: CameraPosition(target: LatLng(_plat, _plng), zoom: 12),
          markers: markers,
          polylines: _route.length > 1 && !widget.hideRoute ? {Polyline(polylineId: const PolylineId('route'), points: _route, color: _pink, width: 5)} : {},
          mapType: MapType.normal,
          myLocationEnabled: true,
          myLocationButtonEnabled: true,
          onMapCreated: (c) => _mapCtrl = c,
        ),
      ),
      if (sel != null)
        Container(
          padding: const EdgeInsets.all(12),
          color: Colors.white,
          child: Row(children: [
            _photo((sel['photo'] ?? '').toString(), 48),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${sel['nurseName']}', style: const TextStyle(fontWeight: FontWeight.bold)),
              Text('${(sel['distanceKm'] as double).toStringAsFixed(1)} km away • ⭐ ${sel['rating']}', style: const TextStyle(color: _textGrey, fontSize: 12)),
            ])),
            Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4), decoration: BoxDecoration(color: Colors.green, borderRadius: BorderRadius.circular(12)), child: const Text('ONLINE', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold))),
          ]),
        ),
      if (sel == null && _loaded)
        const Padding(padding: EdgeInsets.all(16), child: Text('No nurses nearby. Try again later.', style: TextStyle(color: _textGrey))),
    ]);
  }
}

// ============================================================
// 2. UBER LIVE MAP - CLIENT DEY TRACK NURSE DEY COME - FULL PAGE
// Client auto-opens am from My Bookings -> Track Nurse
// READS ONLY: nurseLocations/<nurseId>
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
  double? _lat;
  double? _lng;
  List<LatLng> _route = [];
  StreamSubscription<DatabaseEvent>? _sub;
  bool _disposed = false;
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
      _ctrl?.animateCamera(CameraUpdate.newLatLng(LatLng(lat, lng)));
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final safeLat = _isValidLatLng(widget.patientLat, widget.patientLng) ? widget.patientLat : _fallbackLat;
    final safeLng = _isValidLatLng(widget.patientLat, widget.patientLng) ? widget.patientLng : _fallbackLng;
    double dist = 0;
    String eta = '';
    if (_lat != null && _lng != null) {
      dist = Geolocator.distanceBetween(_lat!, _lng!, widget.patientLat, widget.patientLng);
      eta = dist > 1000 ? '${(dist / 1000).toStringAsFixed(1)} km away - ~${(dist / 1000 * 3).toInt()} mins' : '${dist.toInt()}m away - ~1 min';
    }
    final arrived = dist > 0 && dist <= 100;
    return Scaffold(
      appBar: AppBar(title: Text(widget.nurseName, style: const TextStyle(color: Colors.white)), backgroundColor: _darkPink, iconTheme: const IconThemeData(color: Colors.white)),
      body: Column(children: [
        Container(width: double.infinity, padding: const EdgeInsets.all(12), color: arrived ? Colors.green : _pink, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(arrived ? 'Nurse has arrived' : 'Nurse is on the way to you', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          Text(eta, style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ])),
        Expanded(
          child: GoogleMap(
            initialCameraPosition: CameraPosition(target: LatLng(safeLat, safeLng), zoom: 13),
            markers: {
              Marker(markerId: const MarkerId('patient'), position: LatLng(safeLat, safeLng), infoWindow: const InfoWindow(title: 'Your Home'), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed)),
              if (_lat != null && _lng != null) Marker(markerId: const MarkerId('nurse'), position: LatLng(_lat!, _lng!), infoWindow: InfoWindow(title: widget.nurseName), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure)),
            },
            polylines: _route.length > 1 ? {Polyline(polylineId: const PolylineId('route'), points: _route, color: _pink, width: 5)} : {},
            mapType: MapType.normal,
            myLocationEnabled: true,
            onMapCreated: (c) => _ctrl = c,
          ),
        ),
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
// NURSE CONNECTS TOO - SAME FILE AS CLIENT
// Nurse: WRITES GPS every 10 sec + READS self + READS patient pin
// Client: READS ONLY via UberLiveMap - same nurseLocations/<nurseId>
// Auto-opens: From My Job Offers -> On The Way -> NurseTripMap opens
// ============================================================

class NurseTripMap extends StatefulWidget {
  final String nurseId;
  final String nurseName;
  final String nursePhoto;
  final double patientLat;
  final double patientLng;
  final String bookingId;
  final String clientName;
  final String proximityMessage;
  final String proximityEta;
  const NurseTripMap({
    super.key,
    required this.nurseId,
    required this.nurseName,
    required this.nursePhoto,
    required this.patientLat,
    required this.patientLng,
    this.bookingId = '',
    this.clientName = '',
    this.proximityMessage = '',
    this.proximityEta = '',
  });
  @override
  State<NurseTripMap> createState() => _NurseTripMapState();
}

class _NurseTripMapState extends State<NurseTripMap> {
  double? _lat;
  double? _lng;
  List<LatLng> _route = [];
  StreamSubscription<DatabaseEvent>? _sub;
  bool _disposed = false;
  GoogleMapController? _ctrl;
  Timer? _writeTimer;
  String _eta = '';
  String _msg = '';

  @override
  void initState() {
    super.initState();
    _msg = widget.proximityMessage;
    _eta = widget.proximityEta;
    _sub = FirebaseDatabase.instance.ref('nurseLocations/${widget.nurseId}').onValue.listen((e) async {
      if (_disposed || !mounted) return;
      final m = _asMap(e.snapshot.value);
      final lat = _asDouble(m['lat'] ?? m['latitude']);
      final lng = _asDouble(m['lng'] ?? m['longitude']);
      if (!_isValidLatLng(lat, lng)) return;
      final r = await _routePoints(LatLng(lat, lng), LatLng(widget.patientLat, widget.patientLng));
      if (!_disposed && mounted) setState(() { _lat = lat; _lng = lng; _route = r; });
    });
    _startWritingGps();
  }

  Future<void> _startWritingGps() async {
    await _writeMyGps();
    _writeTimer = Timer.periodic(const Duration(seconds: 10), (_) => _writeMyGps());
  }

  Future<void> _writeMyGps() async {
    try {
      bool enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return;
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return;
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
      final now = DateTime.now().millisecondsSinceEpoch;
      final dist = Geolocator.distanceBetween(pos.latitude, pos.longitude, widget.patientLat, widget.patientLng);
      final gps = {
        'lat': pos.latitude,
        'lng': pos.longitude,
        'latitude': pos.latitude,
        'longitude': pos.longitude,
        'nurseLat': pos.latitude,
        'nurseLng': pos.longitude,
        'nurseId': widget.nurseId,
        'nurseName': widget.nurseName,
        'bookingId': widget.bookingId,
        'clientLat': widget.patientLat,
        'clientLng': widget.patientLng,
        'patientLat': widget.patientLat,
        'patientLng': widget.patientLng,
        'distance': dist,
        'nurseDistanceMeters': dist,
        'updatedAt': now,
        'lastUpdate': now,
      };
      await FirebaseDatabase.instance.ref('nurseLocations/${widget.nurseId}').set(gps);
      await FirebaseDatabase.instance.ref('nurseLiveLocations/${widget.nurseId}').set(gps);
      await FirebaseDatabase.instance.ref('liveNurseLocations/${widget.nurseId}').set(gps);
      if (widget.bookingId.isNotEmpty) {
        await FirebaseDatabase.instance.ref('ceoBookings/${widget.bookingId}').update({
          'nurseLat': pos.latitude, 'nurseLng': pos.longitude,
          'clientLat': widget.patientLat, 'clientLng': widget.patientLng,
          'nurseDistanceMeters': dist, 'lastUpdate': now,
        });
      }
      if (!_disposed && mounted) {
        setState(() {
          _lat = pos.latitude;
          _lng = pos.longitude;
          _eta = dist > 1000 ? '${(dist / 1000).toStringAsFixed(1)} km away - ~${(dist / 1000 * 3).toInt()} mins' : '${dist.toInt()}m away';
          _msg = dist <= 100 ? 'You have arrived' : dist <= 500 ? 'You are very close' : 'On the way to patient';
        });
      }
      _ctrl?.animateCamera(CameraUpdate.newLatLng(LatLng(pos.latitude, pos.longitude)));
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    _writeTimer?.cancel();
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final safeLat = _isValidLatLng(widget.patientLat, widget.patientLng) ? widget.patientLat : _fallbackLat;
    final safeLng = _isValidLatLng(widget.patientLat, widget.patientLng) ? widget.patientLng : _fallbackLng;
    double dist = 0;
    if (_lat != null && _lng != null) dist = Geolocator.distanceBetween(_lat!, _lng!, widget.patientLat, widget.patientLng);
    final arrived = dist > 0 && dist <= 100;
    return Scaffold(
      appBar: AppBar(
        title: Text('My Trip - ${widget.clientName.isNotEmpty ? widget.clientName : 'Patient'}', style: const TextStyle(color: Colors.white)),
        backgroundColor: _darkPink,
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: Column(children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          color: arrived ? Colors.green : _pink,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_msg.isNotEmpty ? _msg : 'On the way to patient', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            Text(_eta.isNotEmpty ? _eta : widget.proximityEta, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ]),
        ),
        Expanded(
          child: GoogleMap(
            initialCameraPosition: CameraPosition(target: LatLng(safeLat, safeLng), zoom: 13),
            markers: {
              Marker(markerId: const MarkerId('patient'), position: LatLng(safeLat, safeLng), infoWindow: InfoWindow(title: 'Patient Home - ${widget.clientName}'), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed)),
              if (_lat != null && _lng != null)
                Marker(markerId: const MarkerId('nurse'), position: LatLng(_lat!, _lng!), infoWindow: const InfoWindow(title: 'You - Nurse'), icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure)),
            },
            polylines: _route.length > 1 ? {Polyline(polylineId: const PolylineId('route'), points: _route, color: _pink, width: 5)} : {},
            mapType: MapType.normal,
            myLocationEnabled: true,
            myLocationButtonEnabled: true,
            onMapCreated: (c) => _ctrl = c,
          ),
        ),
        Container(
          padding: const EdgeInsets.all(12),
          color: _card,
          child: SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () => _openGoogleMaps(widget.patientLat, widget.patientLng, widget.clientName),
              icon: const Icon(Icons.navigation, color: Colors.white),
              label: const Text('Navigate', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(backgroundColor: _pink, padding: const EdgeInsets.symmetric(vertical: 14)),
            ),
          ),
        ),
      ]),
    );
  }
}

// ============================================================
// 4. NURSE MEDIA SHEET - PHOTO / VIDEO - KEPT FROM YOUR FILE
// ============================================================

class _NurseMediaSheet extends StatefulWidget {
  final String photo;
  final String video;
  final String name;
  const _NurseMediaSheet({required this.photo, required this.video, required this.name});
  @override
  State<_NurseMediaSheet> createState() => _NurseMediaSheetState();
}

class _NurseMediaSheetState extends State<_NurseMediaSheet> {
  VideoPlayerController? _ctrl;
  bool _failed = false;
  @override
  void initState() {
    super.initState();
    if (widget.video.isNotEmpty) {
      final c = VideoPlayerController.network(widget.video);
      c.initialize().then((_) {
        if (mounted) setState(() => _ctrl = c);
      }).catchError((_) {
        if (mounted) setState(() => _failed = true);
      });
    }
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(widget.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
        const SizedBox(height: 12),
        if (widget.photo.isNotEmpty) _photo(widget.photo, 120),
        if (_ctrl != null) AspectRatio(aspectRatio: _ctrl!.value.aspectRatio, child: VideoPlayer(_ctrl!)),
        if (_failed) const Text('Video failed to load'),
        const SizedBox(height: 12),
        ElevatedButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ]),
    );
  }
}
