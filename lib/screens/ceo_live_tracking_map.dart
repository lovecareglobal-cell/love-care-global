import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

/// CEO Live Tracking Map - OSM ONLY, NO Google Map.
/// Leaflet + OSM in HTML -> flutter_map + OSM tiles, Accra 5.6037, -0.1870, zoom 11
/// pubspec: flutter_map, latlong2, url_launcher, cloud_firestore
/// WHAT THIS VERSION FIXES:
///  1. START / END: parses startAt / acceptedAt / startTime (HH:mm) + endAt /
///     expectedEndAt / endTime (HH:mm) + duration (totalHours / hrsPerDay x days).
///     Shows Starts / Ends + live HH:MM:SS countdown ticking every second.
///  2. PHONES: nurse + client phone from every key + nested map + fallback
///     lookup in nurses / users by ID. Both shown everywhere with Call + WhatsApp.
///  3. TRACK EVERY SECOND: push listeners on onlineNurses + nurses +
///     nurseLocations + liveNurseLocations AND a 1-second poll of the selected
///     nurse (5-second poll for all others) until the booking END. Stops polling
///     that booking once now > end. Trail of nurse positions drawn on the map.
///  4. INCIDENT: Record Incident button on the selected banner, on every sidebar
///     card and in the tracking sheet. Saves type + severity + description +
///     booking / nurse / client / GPS snapshot to RTDB incidents + ceoIncidents +
///     bookings/{id}/incidents + Firestore incidents, plus a CEO notification.
///     View Incidents lists them for that booking and can mark one Resolved.
class CEOLiveTrackingMapScreen extends StatefulWidget {
  final Map<String, dynamic>? params;
  const CEOLiveTrackingMapScreen({super.key, this.params});
  @override
  State<CEOLiveTrackingMapScreen> createState() => _CEOLiveTrackingMapScreenState();
}

class _CEOLiveTrackingMapScreenState extends State<CEOLiveTrackingMapScreen> {
  List<Map> activeBookings = [];
  String selectedBookingId = '';
  String searchQuery = '';
  String statusFilter = 'all';
  String currentFilter = 'all';
  final _searchCtrl = TextEditingController();
  final _mapCtrl = MapController();
  Map<String, Map> speedHistory = {};
  bool showSidebar = true;
  bool _didFit = false;
  bool _followNurse = true;
  final List<StreamSubscription<DatabaseEvent>> _subs = [];
  final List<StreamSubscription> _fsSubs = [];
  Timer? _secondTicker;
  Timer? _sheetTimer;
  int _pollTick = 0;
  bool _polling = false;
  final Map<String, List<LatLng>> _trail = {};
  final Set<String> _resolvingPhone = {};
  final Set<String> _endedNotified = {};

  @override
  void initState() {
    super.initState();
    final args = widget.params;
    if (args != null && args['bookingId'] != null) selectedBookingId = args['bookingId'].toString();
    _loadAllBookings();
    _startSecondTicker();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final args = ModalRoute.of(context)?.settings.arguments;
    if (args is Map && args['bookingId'] != null && selectedBookingId.isEmpty) {
      selectedBookingId = args['bookingId'].toString();
    }
  }

  @override
  void dispose() {
    _secondTicker?.cancel();
    _sheetTimer?.cancel();
    for (final s in _subs) { s.cancel(); }
    for (final s in _fsSubs) { s.cancel(); }
    _searchCtrl.dispose();
    super.dispose();
  }

  // ---------- SAFE PARSERS ----------
  double? _toDouble(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim());
    return null;
  }

  int? _toMs(dynamic v) {
    if (v == null) return null;
    if (v is Timestamp) return v.millisecondsSinceEpoch;
    if (v is num) {
      final n = v.toInt();
      if (n <= 0) return null;
      return n < 10000000000 ? n * 1000 : n;
    }
    if (v is String) {
      final s = v.trim();
      if (s.isEmpty) return null;
      final n = int.tryParse(s);
      if (n != null) return n < 10000000000 ? n * 1000 : n;
      final d = DateTime.tryParse(s);
      if (d != null) return d.millisecondsSinceEpoch;
    }
    return null;
  }

  int? _clockMinutes(String? s) {
    if (s == null) return null;
    final m = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([AP]M)?$', caseSensitive: false).firstMatch(s.trim());
    if (m == null) return null;
    var h = int.tryParse(m.group(1)!) ?? 0;
    final min = int.tryParse(m.group(2)!) ?? 0;
    final ap = m.group(4)?.toUpperCase();
    if (ap == 'PM' && h < 12) h += 12;
    if (ap == 'AM' && h == 12) h = 0;
    if (h < 0 || h > 23 || min < 0 || min > 59) return null;
    return h * 60 + min;
  }

  int? _startMs(Map v) {
    for (final k in ['startAt', 'startedAt', 'workStartAt', 'workStartedAt', 'bothConfirmedStartAt', 'clientConfirmedStartAt', 'nurseStartedAt', 'acceptedAt', 'bookingStartAt', 'scheduledStartAt', 'scheduledStart', 'startDate', 'bookingStart']) {
      final ms = _toMs(v[k]);
      if (ms != null) return ms;
    }
    for (final k in ['startTime', 'startTimeDisplay', 'bookingStartTime', 'scheduledStartTime']) {
      final mins = _clockMinutes((v[k] ?? '').toString());
      if (mins != null) {
        final base = _toMs(v['createdAt'] ?? v['time'] ?? v['acceptedAt'] ?? v['bookingDate']) ?? DateTime.now().millisecondsSinceEpoch;
        final d = DateTime.fromMillisecondsSinceEpoch(base);
        final dayStart = DateTime(d.year, d.month, d.day).millisecondsSinceEpoch;
        return dayStart + mins * 60000;
      }
    }
    return _toMs(v['createdAt'] ?? v['time']);
  }

  int? _endMs(Map v) {
    for (final k in ['endAt', 'endedAt', 'expectedEndAt', 'bookingEndAt', 'scheduledEndAt', 'scheduledEnd', 'periodEndAt', 'periodEnd', 'finishAt', 'finishedAt', 'expiresAt', 'expiryAt', 'terminateAt', 'terminationAt', 'workEndAt', 'bookingEnd']) {
      final ms = _toMs(v[k]);
      if (ms != null) return ms;
    }
    for (final k in ['endTime', 'endTimeDisplay', 'bookingEndTime', 'scheduledEndTime']) {
      final mins = _clockMinutes((v[k] ?? '').toString());
      if (mins != null) {
        final start = _startMs(v) ?? _toMs(v['createdAt'] ?? v['time']) ?? DateTime.now().millisecondsSinceEpoch;
        final d = DateTime.fromMillisecondsSinceEpoch(start);
        final dayStart = DateTime(d.year, d.month, d.day).millisecondsSinceEpoch;
        var end = dayStart + mins * 60000;
        if (end <= start) end += 86400000;
        return end;
      }
    }
    final start = _startMs(v);
    if (start == null) return null;
    double hours = 0;
    for (final k in ['totalHours', 'durationHours', 'periodHours', 'bookingHours', 'totalDurationHours']) {
      final h = _toDouble(v[k]) ?? 0;
      if (h > 0) { hours = h; break; }
    }
    if (hours == 0) {
      final perDay = _toDouble(v['hrsPerDay'] ?? v['hoursPerDay']) ?? 0;
      final qty = _toDouble(v['quantity'] ?? v['days'] ?? v['numberOfDays']) ?? 0;
      if (perDay > 0 && qty > 0) hours = perDay * qty;
    }
    if (hours == 0) {
      final days = _toDouble(v['durationDays'] ?? v['periodDays']) ?? 0;
      if (days > 0) hours = days * 24;
    }
    if (hours == 0) {
      final mins = _toDouble(v['durationMinutes'] ?? v['minutes']) ?? 0;
      if (mins > 0) hours = mins / 60;
    }
    if (hours == 0) {
      final raw = (v['duration'] ?? v['period'] ?? '').toString().toLowerCase();
      final n = double.tryParse(raw.replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0;
      if (n > 0) hours = raw.contains('day') ? n * 24 : raw.contains('min') ? n / 60 : n;
    }
    if (hours <= 0) return null;
    return start + (hours * 3600000).toInt();
  }

  // ---------- FORMAT ----------
  String _formatTime(dynamic t) {
    final ms = _toMs(t);
    if (ms == null) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}:${d.second.toString().padLeft(2, '0')}';
  }

  String _formatDateTime(int? ms) {
    if (ms == null) return 'Not set';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    var h = d.hour;
    final ap = h >= 12 ? 'PM' : 'AM';
    h = h % 12;
    if (h == 0) h = 12;
    return '${d.day} ${months[d.month - 1]} ${d.year}, $h:${d.minute.toString().padLeft(2, '0')} $ap';
  }

  String _remainingHMS(Map b) {
    final end = b['endMs'] as int?;
    if (end == null) return 'Ends: Not set';
    final diff = end - DateTime.now().millisecondsSinceEpoch;
    if (diff <= 0) return '00:00:00  •  ENDED';
    final days = diff ~/ 86400000;
    final rem = diff % 86400000;
    final h = (rem ~/ 3600000).toString().padLeft(2, '0');
    final m = ((rem % 3600000) ~/ 60000).toString().padLeft(2, '0');
    final s = ((rem % 60000) ~/ 1000).toString().padLeft(2, '0');
    if (days > 0) return '${days}d $h:$m:$s left';
    return '$h:$m:$s left';
  }

  String _gpsAge(Map b) {
    final last = _toMs(b['lastUpdate']);
    if (last == null) return 'No GPS yet';
    final diff = (DateTime.now().millisecondsSinceEpoch - last) ~/ 1000;
    if (diff < 2) return 'just now';
    if (diff < 60) return '${diff}s ago';
    return '${diff ~/ 60}m ago';
  }

  bool _isEnded(Map b) {
    final end = b['endMs'] as int?;
    if (end == null) return false;
    return DateTime.now().millisecondsSinceEpoch > end;
  }

  String _statusText(String s) {
    if (s == 'pending') return '⏳ Pending';
    if (s == 'accepted') return '✅ Accepted';
    if (s == 'enRoute') return '🚗 En Route';
    if (s == 'arrived') return '📍 Arrived';
    if (s == 'inService') return '👩‍⚕️ In Service';
    if (s == 'workDone') return '✅ Work Done';
    if (s == 'clientOk') return '✅ Client OK';
    if (s == 'cashRated') return '💰 Cash + Rated';
    if (s == 'completed') return '✅ Completed';
    if (s == 'cancelled') return '❌ Cancelled';
    return s;
  }

  // ---------- PHONES ----------
  String _phoneFrom(Map v, List<String> keys, List<String> nestedKeys) {
    for (final k in keys) {
      final s = (v[k] ?? '').toString().trim();
      if (s.isNotEmpty && s != 'null') return s;
    }
    for (final nk in nestedKeys) {
      final m = v[nk];
      if (m is Map) {
        for (final k in ['phone', 'phoneNumber', 'mobile', 'contact', 'clientPhone', 'nursePhone']) {
          final s = (m[k] ?? '').toString().trim();
          if (s.isNotEmpty && s != 'null') return s;
        }
      }
    }
    return '';
  }

  String _digits(String phone) => phone.replaceAll(RegExp(r'[^0-9]'), '');
  String _waDigits(String phone) {
    var d = _digits(phone);
    if (d.startsWith('00')) d = d.substring(2);
    if (d.startsWith('0') && d.length == 10) d = '233${d.substring(1)}';
    return d;
  }

  Future<void> _callPhone(String phone) async {
    final clean = _digits(phone);
    if (clean.isEmpty) { _toast('No phone number'); return; }
    final uri = Uri.parse('tel:$clean');
    try {
      if (await canLaunchUrl(uri)) await launchUrl(uri);
    } catch (_) { _toast('Cannot call $phone'); }
  }

  Future<void> _openWhatsApp(String phone) async {
    final d = _waDigits(phone);
    if (d.isEmpty) { _toast('No phone number'); return; }
    final uri = Uri.parse('https://wa.me/$d');
    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else {
        await _callPhone(phone);
      }
    } catch (_) { await _callPhone(phone); }
  }

  // ---------- DISTANCE / SPEED ----------
  double? _calcDistance(double? lat1, double? lon1, double? lat2, double? lon2) {
    if (lat1 == null || lon1 == null || lat2 == null || lon2 == null) return null;
    const R = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180;
    final dLon = (lon2 - lon1) * math.pi / 180;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) + math.cos(lat1 * math.pi / 180) * math.cos(lat2 * math.pi / 180) * math.sin(dLon / 2) * math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return R * c;
  }

  Map _calcSpeedETA(String bookingId, double? nurseLat, double? nurseLng, double? clientLat, double? clientLng, int lastUpdate) {
    if (nurseLat == null || nurseLng == null || clientLat == null || clientLng == null) return {'speed': 0, 'eta': '--', 'etaMin': 0, 'distance': null};
    final distance = _calcDistance(nurseLat, nurseLng, clientLat, clientLng);
    double speed = 0;
    final prev = speedHistory[bookingId];
    if (prev != null && prev['lastLat'] != null) {
      final movedKm = _calcDistance(prev['lastLat'], prev['lastLng'], nurseLat, nurseLng) ?? 0;
      final timeH = (lastUpdate - (prev['lastTime'] as int)) / 1000 / 3600;
      if (timeH > 0 && movedKm < 2) {
        final instant = movedKm / timeH;
        if (instant < 120) {
          if (prev['speed'] == null || prev['speed'] == 0) prev['speed'] = instant;
          else prev['speed'] = (prev['speed'] as double) * 0.7 + instant * 0.3;
        }
      }
      speed = (prev['speed'] as double?) ?? 0;
    }
    speedHistory[bookingId] = {'lastLat': nurseLat, 'lastLng': nurseLng, 'lastTime': lastUpdate, 'speed': speed};
    int etaMin = 0; String eta = '--';
    if (distance != null && distance < 0.3) { eta = '📍 ARRIVED / CLOSE'; etaMin = 0; }
    else if (speed > 3 && distance != null) { etaMin = ((distance / speed) * 60).round(); eta = etaMin <= 1 ? '1 min' : '$etaMin min'; }
    else if (distance != null) { etaMin = ((distance / 25) * 60).round(); eta = etaMin <= 1 ? '1 min*' : '$etaMin min*'; }
    return {'speed': speed.round(), 'eta': eta, 'etaMin': etaMin, 'distance': distance};
  }

  String _normStatus(Map v) {
    final raw = ((v['status'] ?? v['bookingStatus'] ?? v['trackingStatus'] ?? 'accepted')).toString().toLowerCase();
    if (raw.contains('cancel') || raw.contains('reject') || raw.contains('declin')) return 'cancelled';
    if (raw.contains('cash') || raw.contains('rated') || raw.contains('complete') || raw.contains('done') && raw.contains('cash')) return 'cashRated';
    if (raw.contains('client_confirm') || raw.contains('client_ok') || raw.contains('confirmed_finished')) return 'clientOk';
    if (raw.contains('work_done') || raw.contains('work_completed') || raw.contains('finished')) return 'workDone';
    if (raw.contains('enroute') || raw.contains('en_route') || raw.contains('on_the_way') || raw.contains('onway')) return 'enRoute';
    if (raw.contains('arrived') || raw.contains('reach')) return 'arrived';
    if (raw.contains('inservice') || raw.contains('in_service') || raw.contains('in_progress') || raw.contains('started') || raw.contains('working') || raw.contains('start_work')) return 'inService';
    if (raw.contains('accepted') || v['accepted'] == true || v['isAccepted'] == true) return 'accepted';
    if (raw.contains('pending') || raw.contains('new') || raw.contains('waiting')) return 'pending';
    if (raw.contains('completed')) return 'completed';
    return 'accepted';
  }

  Map? _normalizeBooking(String id, Map v) {
    if (v.isEmpty) return null;
    final status = _normStatus(v);
    if (status == 'cancelled' || status == 'completed') return null;
    double? nurseLat;
    double? nurseLng;
    final nurseMap = v['nurse'] is Map ? Map<String, dynamic>.from(v['nurse'] as Map) : null;
    final locMap = v['nurseLocation'] is Map ? Map<String, dynamic>.from(v['nurseLocation'] as Map) : null;
    nurseLat = _toDouble(v['nurseLat'] ?? v['liveNurseLat'] ?? v['currentLat'] ?? nurseMap?['lat'] ?? nurseMap?['latitude'] ?? nurseMap?['currentLat'] ?? locMap?['lat'] ?? locMap?['latitude'] ?? v['lat']);
    nurseLng = _toDouble(v['nurseLng'] ?? v['liveNurseLng'] ?? v['currentLng'] ?? nurseMap?['lng'] ?? nurseMap?['longitude'] ?? nurseMap?['currentLng'] ?? locMap?['lng'] ?? locMap?['longitude'] ?? v['lng']);
    double? clientLat;
    double? clientLng;
    final clientMap = v['client'] is Map ? Map<String, dynamic>.from(v['client'] as Map) : null;
    final patMap = v['patientLatLng'] is Map ? Map<String, dynamic>.from(v['patientLatLng'] as Map) : null;
    clientLat = _toDouble(v['clientLat'] ?? v['patientLat'] ?? clientMap?['lat'] ?? clientMap?['latitude'] ?? patMap?['lat'] ?? v['patientLat']);
    clientLng = _toDouble(v['clientLng'] ?? v['patientLng'] ?? clientMap?['lng'] ?? clientMap?['longitude'] ?? patMap?['lng'] ?? v['patientLng']);
    final lastUpdate = _toMs(v['lastUpdate'] ?? v['updatedAt'] ?? v['gpsUpdatedAt'] ?? v['nurseUpdatedAt'] ?? v['time'] ?? v['createdAt']) ?? DateTime.now().millisecondsSinceEpoch;
    final live = _calcSpeedETA(id, nurseLat, nurseLng, clientLat, clientLng, lastUpdate);
    final nursePhone = _phoneFrom(v, ['nursePhone', 'nurseAuthPhone', 'nurseMobile', 'nurseContact', 'nursePhoneNumber'], ['nurse', 'nurseInfo', 'selectedNurse']);
    final clientPhone = _phoneFrom(v, ['clientPhone', 'clientAuthPhone', 'clientMobile', 'clientContact', 'clientPhoneNumber', 'patientPhone'], ['client', 'clientInfo', 'patient']);
    final nurseName = (v['nurseName'] ?? v['nurseFullName'] ?? nurseMap?['name'] ?? nurseMap?['fullName'] ?? 'Nurse').toString();
    final clientName = (v['clientName'] ?? v['clientFullName'] ?? v['patientName'] ?? clientMap?['name'] ?? clientMap?['fullName'] ?? 'Client').toString();
    final startMs = _startMs(v);
    final endMs = _endMs(v);
    return {
      'id': id,
      'nurseName': nurseName,
      'nursePhone': nursePhone,
      'nurseId': (v['nurseId'] ?? v['nurseUid'] ?? v['selectedNurseId'] ?? v['assignedNurseId'] ?? nurseMap?['id'] ?? nurseMap?['uid'] ?? '').toString(),
      'clientId': (v['clientId'] ?? v['clientUid'] ?? v['userId'] ?? clientMap?['id'] ?? clientMap?['uid'] ?? '').toString(),
      'nursePhoto': v['nursePhoto'] ?? v['nurseImage'] ?? nurseMap?['photo'] ?? '',
      'clientName': clientName,
      'clientPhone': clientPhone,
      'service': v['service'] ?? v['careMode'] ?? 'Nursing Care',
      'bookingType': v['bookingType'] ?? v['paymentType'] ?? 'Full Payment',
      'status': status,
      'nurseLat': nurseLat,
      'nurseLng': nurseLng,
      'clientLat': clientLat,
      'clientLng': clientLng,
      'distance': live['distance'],
      'eta': live['eta'],
      'speed': live['speed'],
      'etaMin': live['etaMin'],
      'hours': v['hours'] ?? v['hrsPerDay'] ?? '8',
      'totalGHS': v['totalGHS'] ?? v['totalAmount'] ?? v['total'] ?? 0,
      'totalUSD': v['totalUSD'] ?? 0,
      'acceptedAt': _toMs(v['acceptedAt']) ?? _toMs(v['createdAt']) ?? DateTime.now().millisecondsSinceEpoch,
      'startMs': startMs,
      'endMs': endMs,
      'lastUpdate': lastUpdate,
      'raw': v,
    };
  }

  void _collectFromValue(dynamic topVal, Map<String, Map> bookingMap) {
    if (topVal is! Map) return;
    topVal.forEach((k, val) {
      if (val is! Map) return;
      final v = Map<String, dynamic>.from(val);
      // Direct booking: has status / bookingId / nurseId
      if (v.containsKey('status') || v.containsKey('bookingId') || v.containsKey('nurseId') || v.containsKey('nurseName')) {
        _mergeIntoBookingMap(bookingMap, k.toString(), v);
        return;
      }
      // Nested: bookingsByNurse/{owner}/{BK} , bookingsByClient/{owner}/{BK}
      v.forEach((k2, val2) {
        if (val2 is Map) _mergeIntoBookingMap(bookingMap, k2.toString(), Map<String, dynamic>.from(val2));
      });
    });
  }

  void _mergeIntoBookingMap(Map<String, Map> bookingMap, String id, Map<String, dynamic> v) {
    if (!bookingMap.containsKey(id)) {
      bookingMap[id] = v;
    } else {
      final nt = _toMs(v['lastUpdate'] ?? v['updatedAt']) ?? 0;
      final ot = _toMs(bookingMap[id]!['lastUpdate'] ?? bookingMap[id]!['updatedAt']) ?? 0;
      final merged = {...bookingMap[id]!, ...v};
      // Never let a partial / older mirror wipe start, end or phones.
      for (final k in ['startAt', 'endAt', 'expectedEndAt', 'startTime', 'endTime', 'nursePhone', 'clientPhone', 'nurseName', 'clientName', 'nurseId', 'clientId']) {
        if ((merged[k] == null || merged[k].toString().isEmpty) && bookingMap[id]![k] != null) merged[k] = bookingMap[id]![k];
        if ((merged[k] == null || merged[k].toString().isEmpty) && v[k] != null) merged[k] = v[k];
      }
      if (nt >= ot) bookingMap[id] = merged;
      else bookingMap[id] = merged;
    }
  }

  Future<void> _loadAllBookings() async {
    final bookingPaths = ['bookings', 'acceptedBookings', 'activeBookings', 'ceoBookings', 'ceoAcceptedBookings', 'bookingsFull', 'bookings50', 'ceoBookingReceiver', 'allBookings', 'bookingsByNurse', 'bookingsByClient', 'nurseBookings', 'clientBookings', 'job_offers'];
    Map<String, Map> bookingMap = {};
    for (final path in bookingPaths) {
      try {
        final snap = await FirebaseDatabase.instance.ref(path).get();
        if (!snap.exists) continue;
        _collectFromValue(snap.value, bookingMap);
      } catch (_) {}
    }
    await _mergeNurseGps(bookingMap);
    final list = <Map>[];
    bookingMap.forEach((id, v) {
      // Keep every non-terminal booking: pending -> cashRated. Completed /
      // cancelled are dropped inside _normalizeBooking.
      final b = _normalizeBooking(id, v);
      if (b != null) list.add(b);
    });
    list.sort((a, b) => ((_toMs(b['startMs']) ?? _toMs(b['lastUpdate']) ?? 0)).compareTo((_toMs(a['startMs']) ?? _toMs(a['lastUpdate']) ?? 0)));
    if (!mounted) return;
    setState(() => activeBookings = list);
    _lookupMissingPhones();
    _attachLiveTracking();
    _fitOnce();
    _toast('✅ CEO Tracking: ${list.length} active — GPS every 1s until Ends');
  }

  Future<void> _mergeNurseGps(Map<String, Map> bookingMap) async {
    for (final p in ['nurseLocations', 'nurseLiveLocations', 'liveNurseLocations', 'nurseTracking', 'onlineNurses', 'nurses', 'tracking']) {
      try {
        final snap = await FirebaseDatabase.instance.ref(p).get();
        if (!snap.exists) continue;
        (snap.value as Map).forEach((nurseId, loc) {
          if (loc is! Map) return;
          final l = Map<String, dynamic>.from(loc);
          final lat = _toDouble(l['lat'] ?? l['latitude'] ?? l['currentLat'] ?? l['liveLat'] ?? l['nurseLat']);
          final lng = _toDouble(l['lng'] ?? l['longitude'] ?? l['currentLng'] ?? l['liveLng'] ?? l['nurseLng']);
          if (lat == null || lng == null) return;
          bookingMap.forEach((bid, b) {
            if (b['nurseId'] == nurseId || (b['nurse'] is Map && (b['nurse'] as Map)['id'] == nurseId) || (b['nurse'] is Map && (b['nurse'] as Map)['uid'] == nurseId)) {
              final lu = _toMs(l['updatedAt'] ?? l['lastUpdate'] ?? l['gpsUpdatedAt']) ?? DateTime.now().millisecondsSinceEpoch;
              final oldLu = _toMs(b['lastUpdate']) ?? 0;
              if (lu >= oldLu) {
                b['nurseLat'] = lat;
                b['nurseLng'] = lng;
                b['lastUpdate'] = lu;
              }
            }
          });
        });
      } catch (_) {}
    }
  }

  Future<void> _lookupMissingPhones() async {
    for (final b in List<Map>.from(activeBookings)) {
      final nurseId = (b['nurseId'] ?? '').toString();
      final clientId = (b['clientId'] ?? '').toString();
      if (nurseId.isNotEmpty && (b['nursePhone'] ?? '').toString().isEmpty && !_resolvingPhone.contains('n-$nurseId')) {
        _resolvingPhone.add('n-$nurseId');
        _resolveNursePhone(nurseId);
      }
      if (clientId.isNotEmpty && (b['clientPhone'] ?? '').toString().isEmpty && !_resolvingPhone.contains('c-$clientId')) {
        _resolvingPhone.add('c-$clientId');
        _resolveClientPhone(clientId);
      }
    }
  }

  Future<void> _resolveNursePhone(String nurseId) async {
    String phone = '';
    String name = '';
    try {
      final snap = await FirebaseDatabase.instance.ref('nurses/$nurseId').get();
      if (snap.exists && snap.value is Map) {
        final m = Map<String, dynamic>.from(snap.value as Map);
        phone = _phoneFrom(m, ['phone', 'phoneNumber', 'mobile', 'nursePhone'], []);
        name = (m['name'] ?? m['fullName'] ?? '').toString();
      }
    } catch (_) {}
    if (phone.isEmpty) {
      try {
        final snap = await FirebaseDatabase.instance.ref('onlineNurses/$nurseId').get();
        if (snap.exists && snap.value is Map) {
          final m = Map<String, dynamic>.from(snap.value as Map);
          phone = _phoneFrom(m, ['phone', 'phoneNumber', 'mobile', 'nursePhone'], []);
          if (name.isEmpty) name = (m['name'] ?? m['fullName'] ?? '').toString();
        }
      } catch (_) {}
    }
    if (phone.isEmpty) {
      try {
        final doc = await FirebaseFirestore.instance.collection('nurses').doc(nurseId).get();
        if (doc.exists && doc.data() != null) {
          final m = Map<String, dynamic>.from(doc.data()!);
          phone = _phoneFrom(m, ['phone', 'phoneNumber', 'mobile', 'nursePhone'], []);
          if (name.isEmpty) name = (m['name'] ?? m['fullName'] ?? '').toString();
        }
      } catch (_) {}
    }
    _resolvingPhone.remove('n-$nurseId');
    if ((phone.isEmpty && name.isEmpty) || !mounted) return;
    setState(() {
      for (final b in activeBookings) {
        if (b['nurseId'] == nurseId) {
          if (phone.isNotEmpty) b['nursePhone'] = phone;
          if (name.isNotEmpty && (b['nurseName'] == 'Nurse' || (b['nurseName'] ?? '').toString().isEmpty)) b['nurseName'] = name;
          (b['raw'] as Map)['nursePhone'] = phone.isNotEmpty ? phone : (b['raw'] as Map)['nursePhone'];
        }
      }
    });
  }

  Future<void> _resolveClientPhone(String clientId) async {
    String phone = '';
    String name = '';
    for (final path in ['users/$clientId', 'clients/$clientId']) {
      if (phone.isNotEmpty) break;
      try {
        final snap = await FirebaseDatabase.instance.ref(path).get();
        if (snap.exists && snap.value is Map) {
          final m = Map<String, dynamic>.from(snap.value as Map);
          phone = _phoneFrom(m, ['phone', 'phoneNumber', 'mobile', 'clientPhone'], []);
          if (name.isEmpty) name = (m['name'] ?? m['fullName'] ?? '').toString();
        }
      } catch (_) {}
    }
    if (phone.isEmpty) {
      try {
        final doc = await FirebaseFirestore.instance.collection('users').doc(clientId).get();
        if (doc.exists && doc.data() != null) {
          final m = Map<String, dynamic>.from(doc.data()!);
          phone = _phoneFrom(m, ['phone', 'phoneNumber', 'mobile', 'clientPhone'], []);
          if (name.isEmpty) name = (m['name'] ?? m['fullName'] ?? '').toString();
        }
      } catch (_) {}
    }
    _resolvingPhone.remove('c-$clientId');
    if ((phone.isEmpty && name.isEmpty) || !mounted) return;
    setState(() {
      for (final b in activeBookings) {
        if (b['clientId'] == clientId) {
          if (phone.isNotEmpty) b['clientPhone'] = phone;
          if (name.isNotEmpty && (b['clientName'] == 'Client' || (b['clientName'] ?? '').toString().isEmpty)) b['clientName'] = name;
        }
      }
    });
  }

  void _startSecondTicker() {
    _secondTicker?.cancel();
    _secondTicker = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted) return;
      setState(() {});
      if (_polling) return;
      _pollTick++;
      final sel = activeBookings.where((b) => b['id'] == selectedBookingId).toList();
      if (sel.isNotEmpty && !_isEnded(sel.first)) {
        _polling = true;
        await _pollSelectedNurseGps(sel.first);
        _polling = false;
      }
      if (_pollTick % 5 == 0) {
        _polling = true;
        await _pollAllNurseGps();
        _polling = false;
      }
      if (sel.isNotEmpty && _isEnded(sel.first) && !_endedNotified.contains(sel.first['id'])) {
        _endedNotified.add(sel.first['id']);
        _toast('⏹️ Booking ${sel.first['id']} reached its END — tracking stopped at last GPS');
      }
    });
  }

  Future<void> _pollSelectedNurseGps(Map b) async {
    final nurseId = (b['nurseId'] ?? '').toString();
    if (nurseId.isEmpty) return;
    Map<String, dynamic>? best;
    int bestTime = 0;
    for (final path in ['onlineNurses/$nurseId', 'nurseLocations/$nurseId', 'liveNurseLocations/$nurseId', 'nurses/$nurseId']) {
      try {
        final snap = await FirebaseDatabase.instance.ref(path).get();
        if (!snap.exists || snap.value is! Map) continue;
        final m = Map<String, dynamic>.from(snap.value as Map);
        final t = _toMs(m['updatedAt'] ?? m['lastUpdate'] ?? m['gpsUpdatedAt']) ?? 0;
        if (t >= bestTime) { bestTime = t; best = m; }
      } catch (_) {}
    }
    if (best != null) _applyNurseGps(nurseId, best);
  }

  Future<void> _pollAllNurseGps() async {
    for (final path in ['nurseLocations', 'onlineNurses']) {
      try {
        final snap = await FirebaseDatabase.instance.ref(path).get();
        if (!snap.exists || snap.value is! Map) continue;
        (snap.value as Map).forEach((nurseId, loc) {
          if (loc is Map) _applyNurseGps(nurseId.toString(), Map<String, dynamic>.from(loc));
        });
      } catch (_) {}
    }
  }

  void _applyNurseGps(String nurseId, Map<String, dynamic> l) {
    final lat = _toDouble(l['lat'] ?? l['latitude'] ?? l['currentLat'] ?? l['liveLat'] ?? l['nurseLat']);
    final lng = _toDouble(l['lng'] ?? l['longitude'] ?? l['currentLng'] ?? l['liveLng'] ?? l['nurseLng']);
    if (lat == null || lng == null || !mounted) return;
    final lu = _toMs(l['updatedAt'] ?? l['lastUpdate'] ?? l['gpsUpdatedAt']) ?? DateTime.now().millisecondsSinceEpoch;
    setState(() {
      for (int i = 0; i < activeBookings.length; i++) {
        final b = activeBookings[i];
        if (b['nurseId'] != nurseId) continue;
        if (_isEnded(b)) continue;
        final oldLu = _toMs(b['lastUpdate']) ?? 0;
        if (lu < oldLu) continue;
        final mergedRaw = {...(b['raw'] as Map), 'nurseLat': lat, 'nurseLng': lng, 'lastUpdate': lu};
        final nb = _normalizeBooking(b['id'], mergedRaw);
        if (nb == null) continue;
        // Keep phones / start / end that a GPS-only mirror does not carry.
        if ((nb['nursePhone'] ?? '').toString().isEmpty) nb['nursePhone'] = b['nursePhone'];
        if ((nb['clientPhone'] ?? '').toString().isEmpty) nb['clientPhone'] = b['clientPhone'];
        if (nb['startMs'] == null) nb['startMs'] = b['startMs'];
        if (nb['endMs'] == null) nb['endMs'] = b['endMs'];
        activeBookings[i] = nb;
        // Trail: only when nurse actually moved > 10 m.
        final trail = _trail.putIfAbsent(b['id'], () => <LatLng>[]);
        final pt = LatLng(lat, lng);
        if (trail.isEmpty || (_calcDistance(trail.last.latitude, trail.last.longitude, lat, lng) ?? 0) > 0.01) {
          trail.add(pt);
          if (trail.length > 500) trail.removeAt(0);
        }
        if (_followNurse && b['id'] == selectedBookingId) {
          _mapCtrl.move(pt, 15);
        }
      }
    });
  }

  void _mergeFirestoreBooking(String docId, Map<String, dynamic> data) {
    final id = (data['bookingId'] ?? data['key'] ?? data['id'] ?? docId).toString();
    if (id.isEmpty || !mounted) return;
    final idx = activeBookings.indexWhere((b) => b['id'] == id);
    Map<String, dynamic> raw;
    if (idx >= 0) {
      raw = {...(activeBookings[idx]['raw'] as Map), ...data};
    } else {
      raw = Map<String, dynamic>.from(data);
    }
    final nb = _normalizeBooking(id, raw);
    if (nb == null) {
      if (idx >= 0) setState(() => activeBookings.removeAt(idx));
      return;
    }
    // Firestore mirrors often lack phones / GPS - never wipe what RTDB gave us.
    if (idx >= 0) {
      if ((nb['nursePhone'] ?? '').toString().isEmpty) nb['nursePhone'] = activeBookings[idx]['nursePhone'];
      if ((nb['clientPhone'] ?? '').toString().isEmpty) nb['clientPhone'] = activeBookings[idx]['clientPhone'];
      if (nb['startMs'] == null) nb['startMs'] = activeBookings[idx]['startMs'];
      if (nb['endMs'] == null) nb['endMs'] = activeBookings[idx]['endMs'];
      if (nb['nurseLat'] == null) { nb['nurseLat'] = activeBookings[idx]['nurseLat']; nb['nurseLng'] = activeBookings[idx]['nurseLng']; }
    }
    setState(() {
      if (idx >= 0) activeBookings[idx] = nb;
      else activeBookings.insert(0, nb);
    });
  }

  void _attachLiveTracking() {
    for (final s in _subs) { s.cancel(); } _subs.clear();
    for (final s in _fsSubs) { s.cancel(); } _fsSubs.clear();
    for (final path in ['bookings', 'acceptedBookings', 'activeBookings', 'ceoBookings', 'ceoAcceptedBookings']) {
      _subs.add(FirebaseDatabase.instance.ref(path).onChildChanged.listen((e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        final v = Map<String, dynamic>.from(e.snapshot.value as Map);
        final id = e.snapshot.key!;
        final idx = activeBookings.indexWhere((b) => b['id'] == id);
        final raw = idx >= 0 ? {...(activeBookings[idx]['raw'] as Map), ...v} : v;
        final nb = _normalizeBooking(id, raw);
        if (nb == null) {
          if (idx >= 0 && mounted) setState(() => activeBookings.removeAt(idx));
          return;
        }
        if (idx >= 0) {
          if ((nb['nursePhone'] ?? '').toString().isEmpty) nb['nursePhone'] = activeBookings[idx]['nursePhone'];
          if ((nb['clientPhone'] ?? '').toString().isEmpty) nb['clientPhone'] = activeBookings[idx]['clientPhone'];
        }
        if (!mounted) return;
        setState(() {
          if (idx >= 0) activeBookings[idx] = nb;
          else activeBookings.insert(0, nb);
        });
      }));
      _subs.add(FirebaseDatabase.instance.ref(path).onChildAdded.listen((e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        final v = Map<String, dynamic>.from(e.snapshot.value as Map);
        final id = e.snapshot.key!;
        if (activeBookings.any((b) => b['id'] == id)) return;
        final nb = _normalizeBooking(id, v);
        if (nb != null && mounted) setState(() => activeBookings.insert(0, nb));
      }));
    }
    // LIVE nurse GPS - every source the nurse app writes to.
    for (final p in ['liveNurseLocations', 'nurseLiveLocations', 'nurseLocations', 'onlineNurses', 'nurses']) {
      _subs.add(FirebaseDatabase.instance.ref(p).onChildChanged.listen((e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        _applyNurseGps(e.snapshot.key!, Map<String, dynamic>.from(e.snapshot.value as Map));
      }));
      _subs.add(FirebaseDatabase.instance.ref(p).onChildAdded.listen((e) {
        if (!e.snapshot.exists || e.snapshot.value is! Map) return;
        _applyNurseGps(e.snapshot.key!, Map<String, dynamic>.from(e.snapshot.value as Map));
      }));
    }
    // Firestore private mirrors (bookingsByClient / bookingsByNurse / job_offers)
    // carry start / end / phones even when the RTDB central copy is partial.
    try {
      _fsSubs.add(FirebaseFirestore.instance.collectionGroup('bookings').snapshots().listen((snap) {
        for (final doc in snap.docs) {
          final m = Map<String, dynamic>.from(doc.data());
          m.forEach((k, v) { if (v is Timestamp) m[k] = v.millisecondsSinceEpoch; });
          _mergeFirestoreBooking(doc.id, m);
        }
      }, onError: (_) {}));
      _fsSubs.add(FirebaseFirestore.instance.collectionGroup('offers').snapshots().listen((snap) {
        for (final doc in snap.docs) {
          final m = Map<String, dynamic>.from(doc.data());
          m.forEach((k, v) { if (v is Timestamp) m[k] = v.millisecondsSinceEpoch; });
          _mergeFirestoreBooking(doc.id, m);
        }
      }, onError: (_) {}));
    } catch (_) {}
  }

  void _fitOnce() {
    if (_didFit) return;
    final pts = <LatLng>[];
    for (final b in activeBookings) {
      if (b['nurseLat'] != null) pts.add(LatLng(b['nurseLat'], b['nurseLng']));
      if (b['clientLat'] != null) pts.add(LatLng(b['clientLat'], b['clientLng']));
    }
    if (pts.isEmpty) return;
    _didFit = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (pts.length == 1) { _mapCtrl.move(pts.first, 14); return; }
      final bounds = LatLngBounds.fromPoints(pts);
      try { _mapCtrl.fitCamera(CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(60))); } catch (_) {}
    });
  }

  void _toast(String m) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m))); }

  List<Map> get filtered {
    var list = List<Map>.from(activeBookings);
    if (statusFilter != 'all') list = list.where((b) => b['status'] == statusFilter).toList();
    if (currentFilter != 'all') list = list.where((b) => b['status'] == currentFilter).toList();
    if (searchQuery.isNotEmpty) list = list.where((b) => '${b['nurseName']} ${b['clientName']} ${b['id']} ${b['nursePhone']} ${b['clientPhone']}'.toLowerCase().contains(searchQuery)).toList();
    return list;
  }

  void _selectBooking(Map b) {
    setState(() { selectedBookingId = b['id']; showSidebar = false; });
    if (b['nurseLat'] != null && b['nurseLng'] != null) _mapCtrl.move(LatLng(b['nurseLat'], b['nurseLng']), 14);
    _showTrackingInfo(b);
  }

  Widget _gpsCard(String title, String body, Color c) {
    return Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: c.withOpacity(0.12), borderRadius: BorderRadius.circular(12), border: Border.all(color: c.withOpacity(0.4))), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: TextStyle(fontWeight: FontWeight.bold, color: c, fontSize: 12)), const SizedBox(height: 4), Text(body, style: const TextStyle(fontSize: 11))]));
  }

  Widget _phoneRow(String label, String phone, Color c) {
    final shown = phone.isEmpty ? 'Not saved' : phone;
    return Row(children: [
      Expanded(child: Text('$label: $shown', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold))),
      if (phone.isNotEmpty) ...[
        IconButton(icon: Icon(Icons.call, color: c, size: 20), tooltip: 'Call', onPressed: () => _callPhone(phone)),
        IconButton(icon: const Icon(Icons.chat, color: Colors.green, size: 20), tooltip: 'WhatsApp', onPressed: () => _openWhatsApp(phone)),
      ],
    ]);
  }

  // ---------- INCIDENT ----------
  static const List<String> _incidentTypes = ['Safety', 'Medical Emergency', 'Nurse No-Show', 'Late Arrival', 'Misconduct', 'Payment Dispute', 'Accident / Injury', 'Other'];
  static const List<String> _incidentSeverities = ['Low', 'Medium', 'High', 'Critical'];

  Color _severityColor(String s) {
    if (s == 'Critical') return Colors.red;
    if (s == 'High') return Colors.orange;
    if (s == 'Medium') return Colors.amber;
    return Colors.green;
  }

  Future<bool> _saveIncident(Map b, String type, String severity, String description) async {
    final bookingId = (b['id'] ?? '').toString();
    if (bookingId.isEmpty) { _toast('No booking selected'); return false; }
    final now = DateTime.now().millisecondsSinceEpoch;
    final ref = FirebaseDatabase.instance.ref('incidents').push();
    final id = ref.key ?? now.toString();
    final data = <String, dynamic>{
      'incidentId': id,
      'bookingId': bookingId,
      'type': type,
      'severity': severity,
      'description': description.trim(),
      'nurseId': (b['nurseId'] ?? '').toString(),
      'nurseName': (b['nurseName'] ?? '').toString(),
      'nursePhone': (b['nursePhone'] ?? '').toString(),
      'clientId': (b['clientId'] ?? '').toString(),
      'clientName': (b['clientName'] ?? '').toString(),
      'clientPhone': (b['clientPhone'] ?? '').toString(),
      'service': (b['service'] ?? '').toString(),
      'statusAtIncident': (b['status'] ?? '').toString(),
      'nurseLat': b['nurseLat'],
      'nurseLng': b['nurseLng'],
      'clientLat': b['clientLat'],
      'clientLng': b['clientLng'],
      'recordedBy': 'CEO',
      'recordedByRole': 'ceo',
      'resolved': false,
      'status': 'open',
      'createdAt': now,
      'updatedAt': now,
    };
    try { await FirebaseDatabase.instance.ref('incidents/$id').set(data); } catch (_) {}
    try { await FirebaseDatabase.instance.ref('ceoIncidents/$id').set(data); } catch (_) {}
    try { await FirebaseDatabase.instance.ref('bookings/$bookingId/incidents/$id').set(data); } catch (_) {}
    try { await FirebaseFirestore.instance.collection('incidents').doc(id).set(data); } catch (_) {}
    try {
      await FirebaseDatabase.instance.ref('ceoNotifications').push().set({
        'type': 'incident',
        'title': 'Incident: $type ($severity)',
        'message': '${description.trim()} — Booking $bookingId • ${b['nurseName']} → ${b['clientName']}',
        'bookingId': bookingId,
        'incidentId': id,
        'severity': severity,
        'createdAt': now,
      });
    } catch (_) {}
    return true;
  }

  Future<void> _showIncidentDialog(Map b) async {
    String type = _incidentTypes.first;
    String severity = 'Medium';
    final descCtrl = TextEditingController();
    var saving = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDlg) {
        return AlertDialog(
          title: Text('Record Incident\n${b['nurseName']} → ${b['clientName']}'),
          content: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Booking ID: ${b['id']}', style: const TextStyle(fontSize: 12, color: Colors.white60)),
            Text('▶ Starts: ${_formatDateTime(b['startMs'] as int?)}  •  ⏹ Ends: ${_formatDateTime(b['endMs'] as int?)}', style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 12),
            const Text('Type', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
            const SizedBox(height: 4),
            DropdownButtonFormField<String>(value: type, isExpanded: true, items: _incidentTypes.map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(), onChanged: (v) => setDlg(() => type = v ?? type), decoration: const InputDecoration(border: OutlineInputBorder())),
            const SizedBox(height: 12),
            const Text('Severity', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
            const SizedBox(height: 4),
            Wrap(spacing: 8, children: _incidentSeverities.map((s) => ChoiceChip(label: Text(s), selected: severity == s, selectedColor: _severityColor(s).withOpacity(0.35), onSelected: (_) => setDlg(() => severity = s))).toList()),
            const SizedBox(height: 12),
            const Text('What happened?', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
            const SizedBox(height: 4),
            TextField(controller: descCtrl, maxLines: 4, decoration: const InputDecoration(hintText: 'Describe the incident...', border: OutlineInputBorder())),
          ])),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
              onPressed: saving ? null : () async {
                if (descCtrl.text.trim().isEmpty) { _toast('Write what happened first'); return; }
                setDlg(() => saving = true);
                final done = await _saveIncident(b, type, severity, descCtrl.text);
                if (ctx.mounted) Navigator.pop(ctx, done);
              },
              child: Text(saving ? 'Saving...' : 'Save Incident'),
            ),
          ],
        );
      }),
    );
    descCtrl.dispose();
    if (ok == true) _toast('✅ Incident saved');
  }

  Future<void> _showIncidentsList(Map b) async {
    final bookingId = (b['id'] ?? '').toString();
    List<Map<String, dynamic>> items = [];
    try {
      final snap = await FirebaseDatabase.instance.ref('incidents').get();
      if (snap.exists && snap.value is Map) {
        (snap.value as Map).forEach((k, v) {
          if (v is Map) {
            final m = Map<String, dynamic>.from(v);
            if ((m['bookingId'] ?? '').toString() == bookingId) { m['incidentId'] = m['incidentId'] ?? k.toString(); items.add(m); }
          }
        });
      }
    } catch (_) {}
    if (items.isEmpty) {
      try {
        final snap = await FirebaseDatabase.instance.ref('bookings/$bookingId/incidents').get();
        if (snap.exists && snap.value is Map) {
          (snap.value as Map).forEach((k, v) { if (v is Map) { final m = Map<String, dynamic>.from(v); m['incidentId'] = m['incidentId'] ?? k.toString(); items.add(m); } });
        }
      } catch (_) {}
    }
    items.sort((a, b2) => ((_toMs(b2['createdAt']) ?? 0)).compareTo((_toMs(a['createdAt']) ?? 0)));
    if (!mounted) return;
    await showDialog(context: context, builder: (ctx) => AlertDialog(
      title: Text('Incidents • Booking $bookingId'),
      content: SizedBox(width: double.maxFinite, child: items.isEmpty
          ? const Text('No incidents recorded for this booking yet.')
          : ListView.builder(shrinkWrap: true, itemCount: items.length, itemBuilder: (_, i) {
              final it = items[i];
              final resolved = it['resolved'] == true || (it['status'] ?? '') == 'resolved';
              return Card(child: ListTile(
                title: Text('${it['type']} • ${it['severity']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                subtitle: Text('${it['description'] ?? ''}\n${_formatDateTime(_toMs(it['createdAt']))} • ${resolved ? '✅ Resolved' : '🔴 Open'}', style: const TextStyle(fontSize: 12)),
                isThreeLine: true,
                trailing: resolved ? null : TextButton(onPressed: () async {
                  final id = (it['incidentId'] ?? '').toString();
                  final now = DateTime.now().millisecondsSinceEpoch;
                  try { await FirebaseDatabase.instance.ref('incidents/$id').update({'resolved': true, 'status': 'resolved', 'resolvedAt': now, 'updatedAt': now}); } catch (_) {}
                  try { await FirebaseDatabase.instance.ref('ceoIncidents/$id').update({'resolved': true, 'status': 'resolved', 'resolvedAt': now, 'updatedAt': now}); } catch (_) {}
                  try { await FirebaseDatabase.instance.ref('bookings/$bookingId/incidents/$id').update({'resolved': true, 'status': 'resolved', 'resolvedAt': now, 'updatedAt': now}); } catch (_) {}
                  try { await FirebaseFirestore.instance.collection('incidents').doc(id).update({'resolved': true, 'status': 'resolved', 'resolvedAt': now, 'updatedAt': now}); } catch (_) {}
                  if (ctx.mounted) Navigator.pop(ctx);
                  _toast('✅ Incident marked resolved');
                  _showIncidentsList(b);
                }, child: const Text('Resolve')),
              ));
            })),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
    ));
  }

  void _showTrackingInfo(Map b) {
    final id = b['id'].toString();
    _sheetTimer?.cancel();
    showModalBottomSheet(context: context, isScrollControlled: true, builder: (sheetCtx) {
      return StatefulBuilder(builder: (ctx, setSheetState) {
        _sheetTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
          if (mounted) setSheetState(() {});
        });
        final cur = activeBookings.firstWhere((x) => x['id'] == id, orElse: () => b);
        final ended = _isEnded(cur);
        return SingleChildScrollView(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [CircleAvatar(child: Text((cur['nurseName'] as String).isNotEmpty ? (cur['nurseName'] as String)[0] : 'N')), const SizedBox(width: 10), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('${cur['nurseName']} → ${cur['clientName']} — GPS LIVE', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)), Text('Booking ID: ${cur['id']} • ${cur['service']} • ${cur['hours']}h • ${_statusText(cur['status'])}', style: const TextStyle(color: Colors.white60, fontSize: 11))])), IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx))]),
          const SizedBox(height: 10),
          Container(width: double.infinity, padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: ended ? Colors.red.withOpacity(0.15) : Colors.green.withOpacity(0.15), borderRadius: BorderRadius.circular(12)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(ended ? '⏹️ ENDED — tracking stopped' : '🟢 LIVE • every 1s until Ends', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: Colors.green)),
            const SizedBox(height: 4),
            Text('▶ Starts: ${_formatDateTime(cur['startMs'] as int?)}', style: const TextStyle(fontSize: 12)),
            Text('⏹ Ends: ${_formatDateTime(cur['endMs'] as int?)}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
            Text('⏳ Remaining: ${_remainingHMS(cur)}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.amber)),
          ])),
          const SizedBox(height: 10),
          Row(children: [Expanded(child: _gpsCard('👩‍⚕️ Nurse LIVE GPS', cur['nurseLat'] != null ? '📍 ${(cur['nurseLat'] as double).toStringAsFixed(5)}, ${(cur['nurseLng'] as double).toStringAsFixed(5)}\n🏍️ ${cur['speed'] ?? 0} km/h • ⏱️ ${cur['eta']} • 📏 ${cur['distance'] != null ? (cur['distance'] as double).toStringAsFixed(1) + ' km' : ''}\n🕒 ${_formatTime(cur['lastUpdate'])} • ${_gpsAge(cur)}\n🛰️ Updates every 1 second' : 'Waiting for GPS...', Colors.green)), const SizedBox(width: 8), Expanded(child: _gpsCard('👤 Client Location', cur['clientLat'] != null ? '📍 ${(cur['clientLat'] as double).toStringAsFixed(5)}, ${(cur['clientLng'] as double).toStringAsFixed(5)}\n📏 ${cur['distance'] != null ? (cur['distance'] as double).toStringAsFixed(1) + ' km' : ''} • ⏱️ ${cur['eta']}' : 'No client location', Colors.blue))]),
          const SizedBox(height: 12),
          Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: Colors.white.withOpacity(0.06), borderRadius: BorderRadius.circular(12)), child: Column(children: [
            _phoneRow('👩‍⚕️ Nurse phone', (cur['nursePhone'] ?? '').toString(), Colors.green),
            const Divider(height: 12),
            _phoneRow('👤 Client phone', (cur['clientPhone'] ?? '').toString(), Colors.blue),
          ])),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: ElevatedButton.icon(onPressed: () => _callPhone((cur['nursePhone'] ?? '').toString()), icon: const Icon(Icons.call), label: const Text('Call Nurse'), style: ElevatedButton.styleFrom(backgroundColor: Colors.green))),
            const SizedBox(width: 8),
            Expanded(child: ElevatedButton.icon(onPressed: () => _callPhone((cur['clientPhone'] ?? '').toString()), icon: const Icon(Icons.call), label: const Text('Call Client'), style: ElevatedButton.styleFrom(backgroundColor: Colors.blue))),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: OutlinedButton.icon(onPressed: () => _openWhatsApp((cur['nursePhone'] ?? '').toString()), icon: const Icon(Icons.chat), label: const Text('WhatsApp Nurse'))),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton.icon(onPressed: () => _openWhatsApp((cur['clientPhone'] ?? '').toString()), icon: const Icon(Icons.chat), label: const Text('WhatsApp Client'))),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: ElevatedButton.icon(onPressed: () => _showIncidentDialog(cur), icon: const Icon(Icons.warning_amber, size: 18), label: const Text('Record Incident'), style: ElevatedButton.styleFrom(backgroundColor: Colors.orange))),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton.icon(onPressed: () => _showIncidentsList(cur), icon: const Icon(Icons.list_alt, size: 18), label: const Text('View Incidents'))),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: ElevatedButton(onPressed: () { Navigator.pop(ctx); Navigator.pushNamed(context, '/sos', arguments: {'bookingId': cur['id'], 'nurseName': cur['nurseName'], 'clientName': cur['clientName'], 'nurseLat': cur['nurseLat'], 'nurseLng': cur['nurseLng'], 'clientLat': cur['clientLat'], 'clientLng': cur['clientLng'], 'service': cur['service'], 'status': cur['status'], 'hours': cur['hours']}); }, style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: const Text('🚨 SOS'))),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton(onPressed: () { Navigator.pop(ctx); _loadAllBookings(); }, child: const Text('🔄 Refresh'))),
          ]),
        ]));
      });
    }).then((_) { _sheetTimer?.cancel(); _sheetTimer = null; });
  }

  @override
  Widget build(BuildContext context) {
    final total = activeBookings.length;
    final enRoute = activeBookings.where((b) => b['status'] == 'enRoute').length;
    final inService = activeBookings.where((b) => b['status'] == 'inService').length;
    final accepted = activeBookings.where((b) => b['status'] == 'accepted').length;
    final pending = activeBookings.where((b) => b['status'] == 'pending').length;
    final selected = activeBookings.firstWhere((b) => b['id'] == selectedBookingId, orElse: () => {});
    final markers = <Marker>[];
    final polylinePoints = <LatLng>[];
    if (selected.isNotEmpty && selected['nurseLat'] != null && selected['clientLat'] != null) {
      polylinePoints.addAll([LatLng(selected['nurseLat'], selected['nurseLng']), LatLng(selected['clientLat'], selected['clientLng'])]);
    }
    final trailPts = _trail[selectedBookingId] ?? <LatLng>[];
    for (final b in filtered) {
      if (b['nurseLat'] != null && b['nurseLng'] != null) markers.add(Marker(point: LatLng(b['nurseLat'], b['nurseLng']), width: 44, height: 44, child: GestureDetector(onTap: () => _selectBooking(b), child: Stack(alignment: Alignment.center, children: [CircleAvatar(radius: 22, backgroundColor: b['id'] == selectedBookingId ? Colors.purple : const Color(0xFFD81B60), child: Text((b['nurseName'] as String).isNotEmpty ? (b['nurseName'] as String)[0] : 'N', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))), Positioned(bottom: 0, right: 0, child: CircleAvatar(radius: 6, backgroundColor: _isEnded(b) ? Colors.red : Colors.green))]))));
      if (b['clientLat'] != null && b['clientLng'] != null) markers.add(Marker(point: LatLng(b['clientLat'], b['clientLng']), width: 36, height: 36, child: const Icon(Icons.person_pin_circle, color: Colors.blue, size: 36)));
    }
    return Scaffold(
      backgroundColor: const Color(0xFF0E0A1C),
      appBar: AppBar(title: const Text('CEO Live Tracking Map', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)), backgroundColor: const Color(0xFF1A1633), actions: [Center(child: Padding(padding: const EdgeInsets.only(right: 8), child: Row(children: [const CircleAvatar(radius: 5, backgroundColor: Colors.green), const SizedBox(width: 4), Text('$total Active | $accepted Accepted | $enRoute En Route', style: const TextStyle(fontSize: 10))]))), IconButton(icon: Icon(_followNurse ? Icons.my_location : Icons.location_disabled, color: _followNurse ? Colors.green : Colors.white54), tooltip: _followNurse ? 'Following nurse (1s)' : 'Follow nurse', onPressed: () => setState(() => _followNurse = !_followNurse)), IconButton(icon: const Icon(Icons.volume_up), onPressed: () => Navigator.pushNamed(context, '/sound-settings')), IconButton(icon: Icon(showSidebar ? Icons.list : Icons.map), onPressed: () => setState(() => showSidebar = !showSidebar))]),
      body: Column(children: [
        Padding(padding: const EdgeInsets.all(10), child: Row(children: [
          Expanded(child: TextField(controller: _searchCtrl, decoration: const InputDecoration(hintText: 'Search nurse / client / ID / phone', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8)), onChanged: (v) => setState(() => searchQuery = v.toLowerCase().trim()))),
          const SizedBox(width: 8),
          DropdownButton<String>(value: statusFilter, items: const [DropdownMenuItem(value: 'all', child: Text('All')), DropdownMenuItem(value: 'pending', child: Text('Pending')), DropdownMenuItem(value: 'accepted', child: Text('Accepted')), DropdownMenuItem(value: 'enRoute', child: Text('En Route')), DropdownMenuItem(value: 'arrived', child: Text('Arrived')), DropdownMenuItem(value: 'inService', child: Text('In Service')), DropdownMenuItem(value: 'workDone', child: Text('Work Done')), DropdownMenuItem(value: 'clientOk', child: Text('Client OK')), DropdownMenuItem(value: 'cashRated', child: Text('Cash + Rated'))], onChanged: (v) => setState(() => statusFilter = v ?? 'all')),
          const SizedBox(width: 8),
          ElevatedButton(onPressed: _loadAllBookings, child: const Text('🔄 Refresh')),
        ])),
        if (selected.isNotEmpty) Container(width: double.infinity, padding: const EdgeInsets.all(10), color: Colors.purple.withOpacity(0.15), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('📍 Tracking: ${selected['nurseName']} → ${selected['clientName']} — GPS LIVE • every 1s until Ends', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text('▶ Starts: ${_formatDateTime(selected['startMs'] as int?)}  •  ⏹ Ends: ${_formatDateTime(selected['endMs'] as int?)}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
          Text('⏳ Remaining: ${_remainingHMS(selected)}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.amber)),
          Text('Status: ${_statusText(selected['status'])} • ${selected['distance'] != null ? (selected['distance'] as double).toStringAsFixed(1) + ' km • ⏱️ ' + selected['eta'].toString() + ' • 🏍️ ' + selected['speed'].toString() + ' km/h' : ''}', style: const TextStyle(fontSize: 12)),
          Text('Last GPS: ${_formatTime(selected['lastUpdate'])} • ${_gpsAge(selected)}', style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 4),
          Row(children: [
            Expanded(child: GestureDetector(onTap: () => _callPhone((selected['nursePhone'] ?? '').toString()), child: Text('👩‍⚕️ Nurse: ${(selected['nursePhone'] ?? '').toString().isEmpty ? 'Not saved' : selected['nursePhone']} 📞', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.green)))),
            const SizedBox(width: 8),
            Expanded(child: GestureDetector(onTap: () => _callPhone((selected['clientPhone'] ?? '').toString()), child: Text('👤 Client: ${(selected['clientPhone'] ?? '').toString().isEmpty ? 'Not saved' : selected['clientPhone']} 📞', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.lightBlue)))),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: ElevatedButton.icon(onPressed: () => _showIncidentDialog(selected), icon: const Icon(Icons.warning_amber, size: 18), label: const Text('Record Incident'), style: ElevatedButton.styleFrom(backgroundColor: Colors.orange))),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton.icon(onPressed: () => _showIncidentsList(selected), icon: const Icon(Icons.list_alt, size: 18), label: const Text('View Incidents'))),
          ]),
        ])),
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [
          const SizedBox(width: 10),
          _topChip('All ($total)', 'all'), _topChip('Pending ($pending)', 'pending'), _topChip('Accepted ($accepted)', 'accepted'), _topChip('En Route ($enRoute)', 'enRoute'), _topChip('In Service ($inService)', 'inService'),
        ])),
        const SizedBox(height: 6),
        Expanded(child: Row(children: [
          if (showSidebar) SizedBox(width: 300, child: ListView.builder(itemCount: filtered.length, itemBuilder: (_, i) {
            final b = filtered[i];
            return Card(color: b['id'] == selectedBookingId ? Colors.purple.withOpacity(0.2) : null, child: ListTile(leading: CircleAvatar(child: Text((b['nurseName'] as String).isNotEmpty ? (b['nurseName'] as String)[0] : 'N')), title: Text('👩‍⚕️ ${b['nurseName']} → ${b['clientName']}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)), subtitle: Text('${_statusText(b['status'])}\n${b['service']} • ${b['hours']}h • ${b['bookingType']}\n▶ Starts: ${_formatDateTime(b['startMs'] as int?)}\n⏹ Ends: ${_formatDateTime(b['endMs'] as int?)} • ⏳ ${_remainingHMS(b)}\n👩‍⚕️ Nurse: ${(b['nursePhone'] ?? '').toString().isEmpty ? '-' : b['nursePhone']} • 👤 Client: ${(b['clientPhone'] ?? '').toString().isEmpty ? '-' : b['clientPhone']}\nID: ${b['id']} • GPS: ${_formatTime(b['lastUpdate'])} • ${_gpsAge(b)}\n${b['distance'] != null ? (b['distance'] as double).toStringAsFixed(1) + ' km • ' + b['eta'].toString() + ' • ' + b['speed'].toString() + ' km/h' : ''}', style: const TextStyle(fontSize: 11)), isThreeLine: true, trailing: IconButton(icon: const Icon(Icons.warning_amber, color: Colors.orange), tooltip: 'Record Incident', onPressed: () => _showIncidentDialog(b)), onTap: () => _selectBooking(b)));
          })),
          Expanded(child: FlutterMap(
            mapController: _mapCtrl,
            options: const MapOptions(initialCenter: LatLng(5.6037, -0.1870), initialZoom: 11, maxZoom: 18, minZoom: 5),
            children: [
              TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'com.lcg.app'),
              if (polylinePoints.length == 2) PolylineLayer(polylines: [Polyline(points: polylinePoints, color: Colors.purple, strokeWidth: 4)]),
              if (trailPts.length >= 2) PolylineLayer(polylines: [Polyline(points: trailPts, color: Colors.green, strokeWidth: 3)]),
              MarkerLayer(markers: markers),
            ],
          )),
        ])),
      ]),
    );
  }

  Widget _topChip(String label, String val) {
    final sel = currentFilter == val;
    return GestureDetector(onTap: () => setState(() => currentFilter = val), child: Container(margin: const EdgeInsets.only(right: 8, bottom: 6), padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), decoration: BoxDecoration(color: sel ? const Color(0xFFD81B60) : Colors.transparent, borderRadius: BorderRadius.circular(20), border: Border.all(color: Colors.white54)), child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold))));
  }
}
