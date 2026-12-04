import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

const _darkPink = Color(0xFF880E4F);
const _pink = Color(0xFFC2185B);
// MAP FRIENDLY BACKGROUND - NO MORE RED
const _bg = Color(0xFFF5F5F5);
const _card = Colors.white;
const _textDark = Colors.black87;
const _textGrey = Colors.black54;

// Fallback = Accra, so map never goes to 0,0 sea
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

bool _isValidLatLng(double lat, double lng) {
  if (lat == 0 && lng == 0) return false;
  if (lat < -90 || lat > 90) return false;
  if (lng < -180 || lng > 180) return false;
  return true;
}

int _etaMin(double km) {
  if (km <= 0) return 1;
  return math.max(1, (km / 28 * 60).round());
}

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

Future<void> _openGoogleMaps(double lat, double lng, String label) async {
  final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1&destination=$lat,$lng&travelmode=driving');
  if (await canLaunchUrl(uri)) {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}

// ============ LIVE NURSE MAP ============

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
  bool _disposed = false;
  bool _buildingMarkers = false;
  Set<Marker> _markers = {};
  Set<Polyline> _polylines = {};

  double get _plat {
    final v = widget.patientLat ?? widget.clientLat ?? 0;
    if (!_isValidLatLng(v, widget.patientLng ?? widget.clientLng ?? 0)) {
      return _fallbackLat;
    }
    return v;
  }

  double get _plng {
    final v = widget.patientLng ?? widget.clientLng ?? 0;
    if (!_isValidLatLng(widget.patientLat ?? widget.clientLat ?? 0, v)) {
      return _fallbackLng;
    }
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
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    _ctrl = null;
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
      double showLat = lat;
      double showLng = lng;
      for (final existing in list) {
        if ((_asDouble(existing['lat']) - lat).abs() < 0.0001 &&
            (_asDouble(existing['lng']) - lng).abs() < 0.0001) {
          showLat += 0.0006;
          showLng += 0.0006;
        }
      }
      list.add({
        'uid': uid,
        'name': (prof['fullName'] ?? prof['name'] ?? prof['nurseName'] ?? 'Nurse').toString(),
        'fullName': (prof['fullName'] ?? prof['name'] ?? '').toString(),
        'phone': (prof['phone'] ?? '').toString(),
        'photo': (prof['photoUrl'] ?? prof['photoURL'] ?? prof['photo'] ?? prof['profilePhoto'] ?? '').toString(),
        'specialty': (prof['specialty'] ?? 'Home Nursing').toString(),
        'lat': showLat,
        'lng': showLng,
        'distance': dist,
      });
    }
    list.sort((a, b) => _asDouble(a['distance']).compareTo(_asDouble(b['distance'])));
    if (_disposed || !mounted) return;
    final bool wasEmpty = _selected == null;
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
    _buildMarkers();
    if (_disposed || !mounted) return;
    if (wasEmpty && _selected != null) _loadRoute();
    if (_selected != null) {
      final updated = _nurses.firstWhere((n) => n['uid'] == _selected!['uid'], orElse: () => _selected!);
      if ((_asDouble(updated['lat']) - _asDouble(_selected!['lat'])).abs() > 0.0005 ||
          (_asDouble(updated['lng']) - _asDouble(_selected!['lng'])).abs() > 0.0005) {
        _selected = updated;
        _loadRoute();
      }
    }
  }

  void _buildMarkers() {
    if (_disposed || !mounted) return;
    if (_buildingMarkers) return;
    _buildingMarkers = true;
    final Set<Marker> markers = {};
    markers.add(Marker(
      markerId: const MarkerId('patient'),
      position: LatLng(_plat, _plng),
      infoWindow: const InfoWindow(title: 'Patient'),
      icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueViolet),
    ));
    double radiusKm = _zoom >= 15 ? 0.15 : _zoom >= 13 ? 0.4 : 1.0;
    final List<List<Map>> clusters = [];
    for (final n in _nurses) {
      bool added = false;
      for (final c in clusters) {
        final d = Geolocator.distanceBetween(
                _asDouble(c.first['lat']), _asDouble(c.first['lng']),
                _asDouble(n['lat']), _asDouble(n['lng'])) / 1000;
        if (d <= radiusKm) {
          c.add(n);
          added = true;
          break;
        }
      }
      if (!added) clusters.add([n]);
    }
    for (final c in clusters) {
      if (c.length == 1) {
        final n = c.first;
        final isSel = _selected != null && _selected!['uid'] == n['uid'];
        markers.add(Marker(
          markerId: MarkerId(n['uid'].toString()),
          position: LatLng(_asDouble(n['lat']), _asDouble(n['lng'])),
          infoWindow: InfoWindow(
              title: n['name'].toString(),
              snippet: '${_asDouble(n['distance']).toStringAsFixed(1)} km • ${n['specialty']}'),
          icon: isSel
              ? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen)
              : BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRose),
          onTap: () => _pick(n),
        ));
      } else {
        double la = 0, lo = 0;
        for (final x in c) {
          la += _asDouble(x['lat']);
          lo += _asDouble(x['lng']);
        }
        final center = LatLng(la / c.length, lo / c.length);
        markers.add(Marker(
          markerId: MarkerId('cluster_${center.latitude}_${center.longitude}'),
          position: center,
          infoWindow: InfoWindow(title: '${c.length} nurses here', snippet: 'Zoom in to see them'),
          icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
          onTap: () async {
            if (_ctrl != null && !_disposed && mounted) {
              try {
                await _ctrl!.animateCamera(CameraUpdate.newLatLngZoom(center, _zoom + 2));
              } catch (_) {}
            }
          },
        ));
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _buildingMarkers = false;
      if (_disposed || !mounted) return;
      setState(() => _markers = markers);
    });
  }

  Future<void> _loadRoute() async {
    if (_disposed || !mounted) return;
    if (_selected == null || _routeLoading) return;
    _routeLoading = true;
    final pts = await _routePoints(
        LatLng(_asDouble(_selected!['lat']), _asDouble(_selected!['lng'])),
        LatLng(_plat, _plng));
    if (_disposed || !mounted) {
      _routeLoading = false;
      return;
    }
    setState(() {
      _route = pts;
      _routeLoading = false;
      _polylines = {
        Polyline(
            polylineId: const PolylineId('route'),
            points: pts,
            color: _pink,
            width: 5,
            jointType: JointType.round),
      };
    });
  }

  void _pick(Map n) {
    if (_disposed || !mounted) return;
    setState(() => _selected = n);
    _buildMarkers();
    if (_ctrl != null) {
      try {
        _ctrl!.animateCamera(CameraUpdate.newLatLngZoom(
            LatLng(_asDouble(n['lat']), _asDouble(n['lng'])), 15));
      } catch (_) {}
    }
    _loadRoute();
  }

  void _pickNext() {
    if (_disposed || !mounted) return;
    if (_nurses.isEmpty) return;
    final i = _selected == null
        ? -1
        : _nurses.indexWhere((n) => n['uid'] == _selected!['uid']);
    _pick(_nurses[(i + 1) % _nurses.length]);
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
            ? DecorationImage(
                image: NetworkImage(url), fit: BoxFit.cover, onError: (_, __) {})
            : null,
      ),
      child: url.isEmpty
          ? Icon(Icons.person, size: size * 0.6, color: Colors.white)
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final sel = _selected;
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
          title: const Text('Pick a Nurse',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white)),
          backgroundColor: _darkPink,
          iconTheme: const IconThemeData(color: Colors.white)),
      body: Column(children: [
        Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            color: _card,
            child: Text(
                _loaded
                    ? '${_nurses.length} nurse${_nurses.length == 1 ? '' : 's'} nearby'
                    : 'Loading nurses...',
                style: const TextStyle(
                    color: Colors.green,
                    fontWeight: FontWeight.bold,
                    fontSize: 13))),
        Expanded(
            child: Container(
          color: Colors.grey[300],
          child: GoogleMap(
            initialCameraPosition:
                CameraPosition(target: LatLng(_plat, _plng), zoom: 13),
            onMapCreated: (c) {
              _ctrl = c;
            },
            onCameraMove: (pos) {
              _zoom = pos.zoom;
            },
            onCameraIdle: () {
              if (mounted && !_disposed) _buildMarkers();
            },
            markers: _markers,
            polylines: _polylines,
            myLocationEnabled: false,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: true,
            mapToolbarEnabled: false,
          ),
        )),
        if (sel != null)
          Container(
              padding: const EdgeInsets.all(12),
              color: _card,
              child: Column(children: [
                Row(children: [
                  _photo((sel['photo'] ?? '').toString(), 56),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text((sel['name'] ?? 'Nurse').toString().toUpperCase(),
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 16, color: _textDark)),
                        Text(
                            '${_asDouble(sel['distance']).toStringAsFixed(1)} km away • ${_etaMin(_asDouble(sel['distance']))} min • ONLINE',
                            style: const TextStyle(
                                color: Colors.green, fontSize: 12, fontWeight: FontWeight.bold)),
                      ])),
                  const SizedBox(width: 8),
                  ElevatedButton(
                      onPressed: () =>
                          Navigator.pop(context, Map<String, dynamic>.from(sel)),
                      style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.green,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 12)),
                      child: Text(
                          'Continue With Nurse ${(sel['name'] ?? '').toString().split(' ').first}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 13))),
                ]),
                const SizedBox(height: 10),
                SizedBox(
                    width: double.infinity,
                    child: OutlinedButton(
                        onPressed: _pickNext,
                        style: OutlinedButton.styleFrom(
                            foregroundColor: _darkPink,
                            side: const BorderSide(color: Colors.black26)),
                        child: const Text('Look At Another One'))),
              ])),
        if (sel == null && _loaded)
          const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No nurses nearby. Try again later.',
                  style: TextStyle(color: _textGrey))),
      ]),
    );
  }
}

// ============ NURSE TRIP MAP ============

class NurseTripMap extends StatefulWidget {
  final String nurseId;
  final String nurseName;
  final String nursePhoto;
  final double patientLat;
  final double patientLng;
  final String patientName;
  const NurseTripMap({
    super.key,
    required this.nurseId,
    required this.nurseName,
    required this.nursePhoto,
    required this.patientLat,
    required this.patientLng,
    this.patientName = '',
  });
  @override
  State<NurseTripMap> createState() => _NurseTripMapState();
}

class _NurseTripMapState extends State<NurseTripMap> {
  StreamSubscription<DatabaseEvent>? _sub;
  GoogleMapController? _ctrl;
  double? _lat;
  double? _lng;
  List<LatLng> _route = [];
  bool _navigating = false;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _sub = FirebaseDatabase.instance
        .ref('nurseLocations/${widget.nurseId}')
        .onValue
        .listen((e) async {
      if (_disposed || !mounted) return;
      final d = _asMap(e.snapshot.value);
      final lat = _asDouble(d['lat'] ?? d['latitude']);
      final lng = _asDouble(d['lng'] ?? d['longitude']);
      if (_isValidLatLng(lat, lng) && mounted) {
        setState(() {
          _lat = lat;
          _lng = lng;
        });
        final pts = await _routePoints(
            LatLng(lat, lng), LatLng(widget.patientLat, widget.patientLng));
        if (_disposed || !mounted) return;
        setState(() => _route = pts);
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    _ctrl = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final distKm = (_lat == null)
        ? 0.0
        : Geolocator.distanceBetween(
                _lat!, _lng!, widget.patientLat, widget.patientLng) /
            1000;
    final safePatientLat =
        _isValidLatLng(widget.patientLat, widget.patientLng)
            ? widget.patientLat
            : _fallbackLat;
    final safePatientLng =
        _isValidLatLng(widget.patientLat, widget.patientLng)
            ? widget.patientLng
            : _fallbackLng;
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
          title: Text(widget.nurseName,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white)),
          backgroundColor: _darkPink,
          iconTheme: const IconThemeData(color: Colors.white)),
      body: Column(children: [
        Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            color: _card,
            child: Text(
                _lat == null
                    ? 'Locating nurse...'
                    : '${distKm.toStringAsFixed(1)} km • ${_etaMin(distKm)} min',
                style: const TextStyle(
                    color: Colors.green,
                    fontWeight: FontWeight.bold,
                    fontSize: 13))),
        Expanded(
            child: Container(
          color: Colors.grey[300],
          child: GoogleMap(
            initialCameraPosition:
                CameraPosition(target: LatLng(safePatientLat, safePatientLng), zoom: 13),
            onMapCreated: (c) => _ctrl = c,
            markers: {
              Marker(
                  markerId: const MarkerId('patient'),
                  position: LatLng(safePatientLat, safePatientLng),
                  infoWindow: InfoWindow(
                      title: widget.patientName.isNotEmpty ? widget.patientName : 'Patient')),
              if (_lat != null && _lng != null)
                Marker(
                    markerId: const MarkerId('nurse'),
                    position: LatLng(_lat!, _lng!),
                    infoWindow: InfoWindow(title: widget.nurseName),
                    icon: BitmapDescriptor.defaultMarkerWithHue(
                        BitmapDescriptor.hueRose)),
            },
            polylines: {
              if (_route.length > 1)
                Polyline(
                    polylineId: const PolylineId('route'),
                    points: _route,
                    color: _pink,
                    width: 5),
            },
          ),
        )),
        Container(
            padding: const EdgeInsets.all(12),
            color: _card,
            child: SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                    onPressed: _navigating || _lat == null
                        ? null
                        : () async {
                            if (_disposed || !mounted) return;
                            setState(() => _navigating = true);
                            await _openGoogleMaps(widget.patientLat, widget.patientLng, widget.patientName);
                            if (mounted) setState(() => _navigating = false);
                          },
                    icon: const Icon(Icons.navigation, color: Colors.white),
                    label: const Text('Navigate',
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                        backgroundColor: _pink,
                        padding: const EdgeInsets.symmetric(vertical: 14))))),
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
  GoogleMapController? _ctrl;
  double? _lat;
  double? _lng;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _sub = FirebaseDatabase.instance
        .ref('nurseLocations/${widget.nurseId}')
        .onValue
        .listen((e) {
      if (_disposed || !mounted) return;
      final d = _asMap(e.snapshot.value);
      final lat = _asDouble(d['lat'] ?? d['latitude']);
      final lng = _asDouble(d['lng'] ?? d['longitude']);
      if (_isValidLatLng(lat, lng) && mounted) {
        setState(() {
          _lat = lat;
          _lng = lng;
        });
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    _ctrl = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final safeLat = _isValidLatLng(widget.patientLat, widget.patientLng)
        ? widget.patientLat
        : _fallbackLat;
    final safeLng = _isValidLatLng(widget.patientLat, widget.patientLng)
        ? widget.patientLng
        : _fallbackLng;
    return SizedBox(
        height: 220,
        child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Container(
              color: Colors.grey[300],
              child: GoogleMap(
                initialCameraPosition:
                    CameraPosition(target: LatLng(safeLat, safeLng), zoom: 13),
                onMapCreated: (c) => _ctrl = c,
                liteModeEnabled: true,
                markers: {
                  Marker(
                      markerId: const MarkerId('patient'),
                      position: LatLng(safeLat, safeLng)),
                  if (_lat != null && _lng != null)
                    Marker(
                        markerId: const MarkerId('nurse'),
                        position: LatLng(_lat!, _lng!),
                        icon: BitmapDescriptor.defaultMarkerWithHue(
                            BitmapDescriptor.hueRose)),
                },
              ),
            )));
  }
}
