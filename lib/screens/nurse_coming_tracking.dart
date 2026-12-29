
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:url_launcher/url_launcher.dart';

/// Nurse Coming - Bolt style live tracking.
/// Open: Navigator.push(context, MaterialPageRoute(builder:(_)=>NurseComingTrackingPage(bookingId: id)));
/// Or route: /nurse-coming with arguments bookingId String.
class NurseComingTrackingPage extends StatefulWidget{
  final String bookingId;
  const NurseComingTrackingPage({super.key,required this.bookingId});
  @override State<NurseComingTrackingPage> createState()=>_State();
}
class _State extends State<NurseComingTrackingPage>{
  Map<String,dynamic> b={}; LatLng? nursePos,clientPos; GoogleMapController? map;
  final _note=TextEditingController();
  double _num(dynamic v)=>v is num?v.toDouble():double.tryParse('${v??0}')??0;
  LatLng? _pos(Map m,List<String> la,List<String> lo){
    for(final a in la)for(final o in lo){final x=_num(m[a]),y=_num(m[o]);if(x!=0&&y!=0)return LatLng(x,y);}return null;}
  @override void initState(){super.initState();_listen();}
  void _listen(){
    FirebaseDatabase.instance.ref('bookings/${widget.bookingId}').onValue.listen((e){
      final v=e.snapshot.value; if(v is! Map)return;
      setState((){b=Map<String,dynamic>.from(v);
        clientPos=_pos(b,['clientLat','lat','latitude','destinationLat','patientLat','patientLatitude'],['clientLng','lng','longitude','destinationLng','patientLng','patientLongitude'])??clientPos;
        nursePos=_pos(b,['nurseLat'],['nurseLng'])??nursePos;});
      _listenNurse(); _fit();
    });
    FirebaseDatabase.instance.ref('nurse_locations/${widget.bookingId}').onValue.listen((e){
      final v=e.snapshot.value; if(v is Map)setState(()=>nursePos=_pos(Map.from(v),['lat','latitude'],['lng','longitude'])??nursePos); _fit();});
  }
  bool _nurseListening=false;
  void _listenNurse(){
    if(_nurseListening)return; final id='${b['nurseId']??b['selectedNurseId']??''}'; if(id.isEmpty)return;
    _nurseListening=true;
    for(final node in['onlineNurses/$id','nurseLocations/$id','nurses/$id']){
      FirebaseDatabase.instance.ref(node).onValue.listen((e){final v=e.snapshot.value;
        if(v is Map)setState(()=>nursePos=_pos(Map.from(v),['lat','latitude','nurseLat'],['lng','longitude','nurseLng'])??nursePos); _fit();});
    }
  }
  double get _km{ if(nursePos==null||clientPos==null)return 0;
    const r=6371.0; final dLa=(clientPos!.latitude-nursePos!.latitude)*pi/180;
    final dLo=(clientPos!.longitude-nursePos!.longitude)*pi/180;
    final a=sin(dLa/2)*sin(dLa/2)+cos(nursePos!.latitude*pi/180)*cos(clientPos!.latitude*pi/180)*sin(dLo/2)*sin(dLo/2);
    return r*2*atan2(sqrt(a),sqrt(1-a)); }
  int get _etaMin=>_km<=0?0:max(1,(_km/30*60).ceil()); // 30 km/h town speed
  void _fit(){ if(map==null||nursePos==null||clientPos==null)return;
    map!.animateCamera(CameraUpdate.newLatLngBounds(LatLngBounds(
      southwest:LatLng(min(nursePos!.latitude,clientPos!.latitude),min(nursePos!.longitude,clientPos!.longitude)),
      northeast:LatLng(max(nursePos!.latitude,clientPos!.latitude),max(nursePos!.longitude,clientPos!.longitude))),80)); }
  String get _status=>'${b['status']??'pending'}'.toLowerCase();
  String get _title=>_status.contains('arriv')?'Nurse arrived':_status.contains('accept')?'Nurse arriving in':'Waiting for nurse';
  Future<void> _sendNote()async{ final t=_note.text.trim(); if(t.isEmpty)return;
    await FirebaseDatabase.instance.ref('booking_messages/${widget.bookingId}').push().set(
      {'sender':'client','text':t,'createdAt':DateTime.now().millisecondsSinceEpoch}); _note.clear(); }
  @override Widget build(BuildContext context){
    final name='${b['nurseName']??b['selectedNurseName']??'Your Nurse'}';
    final photo='${b['nursePhoto']??b['nursePhotoUrl']??b['photoUrl']??''}';
    final phone='${b['nursePhone']??''}';
    final dest='${b['destination']??b['clientAddress']??b['address']??b['locationName']??'Client location'}';
    return Scaffold(body:Stack(children:[
      GoogleMap(initialCameraPosition:CameraPosition(target:clientPos??nursePos??const LatLng(5.6037,-0.1870),zoom:14),
        onMapCreated:(c){map=c;_fit();},myLocationEnabled:true,zoomControlsEnabled:false,
        markers:{ if(clientPos!=null)Marker(markerId:const MarkerId('client'),position:clientPos!,
            icon:BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen),infoWindow:const InfoWindow(title:'Care here')),
          if(nursePos!=null)Marker(markerId:const MarkerId('nurse'),position:nursePos!,
            icon:BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRose),infoWindow:InfoWindow(title:name))},
        polylines:{ if(nursePos!=null&&clientPos!=null)Polyline(polylineId:const PolylineId('route'),
            points:[nursePos!,clientPos!],color:const Color(0xFF14532D),width:6)}),
      SafeArea(child:Padding(padding:const EdgeInsets.all(16),child:Row(children:[
        CircleAvatar(backgroundColor:Colors.white,child:IconButton(icon:const Icon(Icons.arrow_back,color:Colors.black),
          onPressed:()=>Navigator.pop(context))),
        const SizedBox(width:12),
        Container(padding:const EdgeInsets.symmetric(horizontal:14,vertical:10),
          decoration:BoxDecoration(color:const Color(0xFF15803D),borderRadius:BorderRadius.circular(12)),
          child:const Text('Care here\nTap to edit',style:TextStyle(color:Colors.white,fontWeight:FontWeight.bold))),
      ]))),
      Positioned(left:16,bottom:340,child:ElevatedButton.icon(
        style:ElevatedButton.styleFrom(backgroundColor:Colors.white,foregroundColor:Colors.black,
          shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(999))),
        onPressed:()=>Navigator.pushNamed(context,'/sos'),
        icon:const Icon(Icons.shield),label:const Text('Safety'))),
      DraggableScrollableSheet(initialChildSize:.42,minChildSize:.32,maxChildSize:.75,
        builder:(_,scroll)=>Container(decoration:const BoxDecoration(color:Colors.white,
          borderRadius:BorderRadius.vertical(top:Radius.circular(24))),
          child:ListView(controller:scroll,padding:const EdgeInsets.all(20),children:[
            Center(child:Container(width:44,height:5,decoration:BoxDecoration(color:Colors.grey.shade300,borderRadius:BorderRadius.circular(99)))),
            const SizedBox(height:16),
            Row(crossAxisAlignment:CrossAxisAlignment.start,children:[
              Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Text(_title,style:const TextStyle(fontSize:18)),
                Text(_status.contains('arriv')?'Now':'$_etaMin min',
                  style:const TextStyle(fontSize:42,fontWeight:FontWeight.w900)),
                Text('${_km.toStringAsFixed(1)} km away • Status: $_status',style:const TextStyle(color:Colors.grey)),
              ])),
              Stack(children:[CircleAvatar(radius:42,backgroundColor:Colors.pink.shade100,
                backgroundImage:photo.startsWith('http')?NetworkImage(photo):null,
                child:photo.startsWith('http')?null:const Icon(Icons.person,size:42,color:Color(0xFF880E4F))),
                const Positioned(right:0,top:0,child:Icon(Icons.star,color:Colors.amber))]),
            ]),
            const SizedBox(height:8),
            Text(name,style:const TextStyle(fontSize:20,fontWeight:FontWeight.bold)),
            Text('${b['service']??'Home Nursing'} • Booking ${widget.bookingId}',style:const TextStyle(color:Colors.grey)),
            const SizedBox(height:16),
            Row(children:[Expanded(child:TextField(controller:_note,
              decoration:InputDecoration(hintText:'Any care notes?',prefixIcon:const Icon(Icons.chat_bubble),
                filled:true,fillColor:Colors.grey.shade100,border:OutlineInputBorder(
                borderRadius:BorderRadius.circular(999),borderSide:BorderSide.none)),
              onSubmitted:(_)=>_sendNote())),
              const SizedBox(width:10),
              CircleAvatar(radius:28,backgroundColor:Colors.grey.shade100,child:IconButton(
                icon:const Icon(Icons.phone,color:Colors.black),
                onPressed:phone.isEmpty?null:()=>launchUrl(Uri.parse('tel:$phone'))))]),
            const Divider(height:36),
            Row(children:[const Expanded(child:Text('Route',style:TextStyle(fontSize:20,fontWeight:FontWeight.bold))),
              TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Edit',style:TextStyle(color:Color(0xFF15803D),fontWeight:FontWeight.bold)))]),
            ListTile(leading:const Icon(Icons.circle,color:Color(0xFF15803D),size:14),title:Text(dest)),
            ListTile(leading:const Icon(Icons.location_on,color:Color(0xFF880E4F)),title:Text('$name live location')),
          ]))),
    ]));
  }
}
