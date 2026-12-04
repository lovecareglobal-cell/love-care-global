import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

class LiveNurseMap extends StatefulWidget {
  const LiveNurseMap({super.key});
  @override
  State<LiveNurseMap> createState() => _LiveNurseMapState();
}

class _LiveNurseMapState extends State<LiveNurseMap> {
  GoogleMapController? _c;
  static const LatLng _accra = LatLng(5.6037, -0.1870);
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Live Nurse'), backgroundColor: const Color(0xFFC2185B)),
      body: GoogleMap(
        initialCameraPosition: const CameraPosition(target: _accra, zoom: 14),
        myLocationEnabled: true,
        myLocationButtonEnabled: true,
        zoomControlsEnabled: true,
        markers: const {Marker(markerId: MarkerId('test'), position: _accra, infoWindow: InfoWindow(title: 'Accra Test'))},
        onMapCreated: (c) => _c = c,
      ),
    );
  }
}
