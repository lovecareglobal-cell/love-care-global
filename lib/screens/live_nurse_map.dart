import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

// TEST MAP - matches book_nurse.dart call sites:
// LiveNurseMap(patientLat: ..., patientLng: ...) and UberLiveMap(...)
// Accepts all likely param names so it compiles with any of them.

class LiveNurseMap extends StatefulWidget {
  final double? patientLat;
  final double? patientLng;
  final double? clientLat;
  final double? clientLng;
  final double? latitude;
  final double? longitude;
  final double? nurseLat;
  final double? nurseLng;
  final String? patientName;
  final String? patientPhoto;
  final String? clientName;
  final dynamic nurses;
  final dynamic onNurseSelected;
  final dynamic onSelect;
  const LiveNurseMap({
    super.key,
    this.patientLat,
    this.patientLng,
    this.clientLat,
    this.clientLng,
    this.latitude,
    this.longitude,
    this.nurseLat,
    this.nurseLng,
    this.patientName,
    this.patientPhoto,
    this.clientName,
    this.nurses,
    this.onNurseSelected,
    this.onSelect,
  });
  @override
  State<LiveNurseMap> createState() => _LiveNurseMapState();
}

class _LiveNurseMapState extends State<LiveNurseMap> {
  @override
  Widget build(BuildContext context) {
    final double lat = widget.patientLat ?? widget.clientLat ?? widget.latitude ?? widget.nurseLat ?? 5.6037;
    final double lng = widget.patientLng ?? widget.clientLng ?? widget.longitude ?? widget.nurseLng ?? -0.1870;
    final LatLng target = LatLng(lat, lng);
    // NOT const - const Marker set fails on google_maps_flutter 2.15 (no primitive equality)
    final Set<Marker> markers = {
      Marker(markerId: const MarkerId('test'), position: target, infoWindow: const InfoWindow(title: 'Accra Test')),
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Live Nurse'), backgroundColor: const Color(0xFFC2185B)),
      body: GoogleMap(
        initialCameraPosition: CameraPosition(target: target, zoom: 14),
        myLocationEnabled: true,
        myLocationButtonEnabled: true,
        zoomControlsEnabled: true,
        markers: markers,
      ),
    );
  }
}

// Alias used by book_nurse.dart line ~616: UberLiveMap(...)
class UberLiveMap extends StatelessWidget {
  final double? patientLat;
  final double? patientLng;
  final double? clientLat;
  final double? clientLng;
  final double? latitude;
  final double? longitude;
  final double? nurseLat;
  final double? nurseLng;
  final String? patientName;
  final String? patientPhoto;
  final String? clientName;
  final dynamic nurses;
  final dynamic onNurseSelected;
  final dynamic onSelect;
  const UberLiveMap({
    super.key,
    this.patientLat,
    this.patientLng,
    this.clientLat,
    this.clientLng,
    this.latitude,
    this.longitude,
    this.nurseLat,
    this.nurseLng,
    this.patientName,
    this.patientPhoto,
    this.clientName,
    this.nurses,
    this.onNurseSelected,
    this.onSelect,
  });
  @override
  Widget build(BuildContext context) {
    return LiveNurseMap(
      patientLat: patientLat,
      patientLng: patientLng,
      clientLat: clientLat,
      clientLng: clientLng,
      latitude: latitude,
      longitude: longitude,
      nurseLat: nurseLat,
      nurseLng: nurseLng,
      patientName: patientName,
      patientPhoto: patientPhoto,
      clientName: clientName,
      nurses: nurses,
      onNurseSelected: onNurseSelected,
      onSelect: onSelect,
    );
  }
}
