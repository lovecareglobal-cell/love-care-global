import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Book Nurse - CLIENT side - FULL FILE
/// - OWNER: Client photo + name saved to booking, so Job Offers card shows client face
/// - NURSE: Nurse photo + name saved to booking, so My Bookings card shows nurse face
/// - 20/80 RULE: Client pays ONLY 20% CEO fee in app to book.
///   Nurse cash 80% is paid CASH by client to nurse AFTER work. CEO never sends money to nurse.
/// - NO 50% anywhere.
/// - Tracking locked until nurse accepts.

class BookNurseScreen extends StatefulWidget {
  const BookNurseScreen({super.key});
  @override
  State<BookNurseScreen> createState() => _BookNurseScreenState();
}

class _BookNurseScreenState extends State<BookNurseScreen> {
  // Client photo - owner photo, saved to booking so Job Offers go show client face
  String _clientPhoto = '';

  // Booking options
  String currency = 'GHS';
  List<Map<String, dynamic>> onlineNurses = [];
  List<Map<String, dynamic>> filteredNurses = [];
  String selectedNurseId = '';
  String selectedNurseName = '';
  String selectedNursePhone = '';
  String selectedNurseEmail = '';
  double selectedNursePrice = 0;
  String selectedService = 'Home Nursing';
  String selectedGender = 'Any';
  String searchQuery = '';

  final _clientNameCtrl = TextEditingController();
  final _clientPhoneCtrl = TextEditingController();
  final _clientEmailCtrl = TextEditingController();
  final _clientLocCtrl = TextEditingController();
  final _patientNameCtrl = TextEditingController();
  final _patientPhoneCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();

  DateTime? selectedDate;
  TimeOfDay? selectedTime;
  int selectedDays = 1;
  bool isLoadingNurses = true;
  bool isBooking = false;
  StreamSubscription<DatabaseEvent>? _nursesSub;

  final List<String> services = [
    'Home Nursing',
    'Elderly Care',
    'Post-Surgery Care',
    'Baby / Newborn Care',
    'Physiotherapy Support',
    'Diabetic Care',
    'Wound Care',
    'Companion Care',
    'Hospital Sitting',
    'Palliative Care',
  ];

  @override
  void initState() {
    super.initState();
    _loadClient();
    _loadNurses();
  }

  @override
  void dispose() {
    _nursesSub?.cancel();
    _clientNameCtrl.dispose();
    _clientPhoneCtrl.dispose();
    _clientEmailCtrl.dispose();
    _clientLocCtrl.dispose();
    _patientNameCtrl.dispose();
    _patientPhoneCtrl.dispose();
    _notesCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  // Helper - pick photo from any key name
  String _pickPhoto(Map d) {
    for (final k in ['photoUrl', 'photoURL', 'profilePhoto', 'profilePic', 'profilePicture', 'avatar', 'photo', 'image', 'picture', 'clientPhoto', 'clientProfilePhoto', 'nursePhoto', 'nurseProfilePhoto']) {
      final v = d[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    return '';
  }

  String _pickName(Map d) {
    final fn = (d['firstName'] ?? '').toString().trim();
    final ln = (d['lastName'] ?? '').toString().trim();
    if (fn.isNotEmpty && ln.isNotEmpty) return '$fn $ln';
    for (final k in ['fullName', 'name', 'displayName', 'nurseName', 'clientName']) {
      final v = d[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    return '';
  }

  Future<void> _loadClient() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final user = FirebaseAuth.instance.currentUser;
      _clientNameCtrl.text = prefs.getString('clientName') ?? user?.displayName ?? '';
      _clientPhoneCtrl.text = prefs.getString('clientPhone') ?? user?.phoneNumber ?? '';
      _clientEmailCtrl.text = prefs.getString('clientEmail') ?? user?.email ?? '';
      _clientLocCtrl.text = prefs.getString('clientLoc') ?? '';
      _patientNameCtrl.text = _clientNameCtrl.text;
      _patientPhoneCtrl.text = _clientPhoneCtrl.text;
      // CLIENT PHOTO - check prefs first, then Auth, then Firebase
      _clientPhoto = prefs.getString('clientPhoto') ??
          prefs.getString('clientProfilePhoto') ??
          prefs.getString('userPhoto') ??
          prefs.getString('photo') ??
          prefs.getString('profilePhoto') ??
          user?.photoURL ??
          '';
      // If still empty, fetch from clients/ users/ live
      if (_clientPhoto.isEmpty && user != null) {
        try {
          final snap = await FirebaseDatabase.instance.ref('clients/${user.uid}').get();
          if (snap.exists && snap.value is Map) {
            final p = _pickPhoto(Map.from(snap.value as Map));
            if (p.isNotEmpty) _clientPhoto = p;
          }
        } catch (_) {}
        try {
          if (_clientPhoto.isEmpty) {
            final snap2 = await FirebaseDatabase.instance.ref('users/${user.uid}').get();
            if (snap2.exists && snap2.value is Map) {
              final p = _pickPhoto(Map.from(snap2.value as Map));
              if (p.isNotEmpty) _clientPhoto = p;
            }
          }
        } catch (_) {}
        try {
          if (_clientPhoto.isEmpty) {
            final doc = await FirebaseFirestore.instance.collection('clients').doc(user.uid).get();
            if (doc.exists && doc.data() != null) {
              final p = _pickPhoto(Map<String, dynamic>.from(doc.data()!));
              if (p.isNotEmpty) _clientPhoto = p;
            }
          }
        } catch (_) {}
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  String _selectedNursePhoto() {
    try {
      final m = Map<String, dynamic>.from(
          onlineNurses.firstWhere((x) => (x['uid'] ?? x['id'] ?? '').toString() == selectedNurseId));
      return _pickPhoto(m);
    } catch (_) {
      return '';
    }
  }

  double _num(dynamic x) {
    if (x == null) return 0;
    if (x is num) return x.toDouble();
    return double.tryParse(x.toString()) ?? 0;
  }

  String _emailKey(String email) =>
      email.trim().toLowerCase().replaceAll(RegExp(r'[.#\$@\[\]]'), '_');

  Future<void> _loadNurses() async {
    setState(() => isLoadingNurses = true);
    try {
      // RTDB first - onlineNurses / nurses / allNurses
      final db = FirebaseDatabase.instance;
      final snaps = await Future.wait([
        db.ref('onlineNurses').get(),
        db.ref('nurses').get(),
        db.ref('allNurses').get(),
      ]);
      final Map<String, Map<String, dynamic>> seen = {};
      for (final snap in snaps) {
        if (!snap.exists || snap.value is! Map) continue;
        (snap.value as Map).forEach((k, v) {
          if (v is! Map) return;
          final m = Map<String, dynamic>.from(v);
          m['uid'] ??= k.toString();
          m['id'] ??= k.toString();
          seen[k.toString()] = m;
        });
      }
      var list = seen.values.toList();
      // Only Available / Online nurses show for booking
      list = list.where((m) {
        final s = (m['status'] ?? m['availability'] ?? '').toString().toLowerCase();
        if (s.isEmpty) return true;
        return ['available', 'online', 'active'].contains(s);
      }).toList();
      // Sort by rating desc
      list.sort((a, b) => _num(b['ratingAvg'] ?? b['rating'] ?? 0)
          .compareTo(_num(a['ratingAvg'] ?? a['rating'] ?? 0)));
      // Fetch ratings for each nurse if missing
      for (final m in list) {
        final nid = (m['uid'] ?? m['id'] ?? '').toString();
        if (nid.isEmpty) continue;
        try {
          final rs = await db.ref('nurseRatings/$nid').get();
          if (rs.exists && rs.value is Map) {
            double sum = 0;
            int cnt = 0;
            (rs.value as Map).forEach((_, rv) {
              if (rv is Map) {
                final r = _num(rv['rating']);
                if (r > 0) {
                  sum += r;
                  cnt++;
                }
              }
            });
            if (cnt > 0) {
              m['ratingAvg'] = sum / cnt;
              m['ratingCount'] = cnt;
            }
          }
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          onlineNurses = list;
          filteredNurses = list;
          isLoadingNurses = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => isLoadingNurses = false);
    }
    // Firestore fallback if RTDB empty
    if (onlineNurses.isEmpty) {
      try {
        final qs = await FirebaseFirestore.instance.collection('nurses').limit(100).get();
        final list = qs.docs.map((d) {
          final m = Map<String, dynamic>.from(d.data());
          m['uid'] ??= d.id;
          m['id'] ??= d.id;
          return m;
        }).toList();
        if (mounted && list.isNotEmpty) {
          setState(() {
            onlineNurses = list;
            filteredNurses = list;
          });
        }
      } catch (_) {}
    }
    // Live listener - nurses go live / offline instantly
    _nursesSub = FirebaseDatabase.instance.ref('onlineNurses').onValue.listen((e) {
      if (e.snapshot.value is! Map) return;
      final Map<String, Map<String, dynamic>> seen = {};
      (e.snapshot.value as Map).forEach((k, v) {
        if (v is! Map) return;
        final m = Map<String, dynamic>.from(v);
        m['uid'] ??= k.toString();
        m['id'] ??= k.toString();
        seen[k.toString()] = m;
      });
      if (mounted) {
        setState(() {
          onlineNurses = seen.values.toList();
          _applyFilter();
        });
      }
    });
  }

  void _applyFilter() {
    var list = List<Map<String, dynamic>>.from(onlineNurses);
    if (searchQuery.isNotEmpty) {
      final q = searchQuery.toLowerCase();
      list = list.where((m) {
        final n = _pickName(m).toLowerCase();
        final loc = (m['location'] ?? m['address'] ?? '').toString().toLowerCase();
        return n.contains(q) || loc.contains(q);
      }).toList();
    }
    if (selectedGender != 'Any') {
      list = list.where((m) =>
          (m['gender'] ?? '').toString().toLowerCase() ==
          selectedGender.toLowerCase()).toList();
    }
    filteredNurses = list;
  }

  void _selectNurse(Map<String, dynamic> n) {
    setState(() {
      selectedNurseId = (n['uid'] ?? n['id'] ?? '').toString();
      selectedNurseName = _pickName(n);
      selectedNursePhone = (n['phone'] ?? n['phoneNumber'] ?? '').toString();
      selectedNurseEmail = (n['email'] ?? '').toString();
      selectedNursePrice = _num(n['price'] ?? n['dailyRate'] ?? n['rate'] ?? n['pricePerDay'] ?? 0);
      // If nurse no price, use service default - caller can still book
      if (selectedNursePrice <= 0) selectedNursePrice = 300;
    });
  }

  double get _total => selectedNursePrice * selectedDays;
  double get _ceoFee => _total * 0.20; // 20% ONLY - paid in app
  double get _nurseCash => _total * 0.80; // 80% CASH to nurse after work

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (d != null) setState(() => selectedDate = d);
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.now());
    if (t != null) setState(() => selectedTime = t);
  }

  Future<void> _saveBooking() async {
    if (selectedNurseId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Please select a nurse first')));
      return;
    }
    if (_clientNameCtrl.text.trim().isEmpty ||
        _clientPhoneCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Please fill your name + phone')));
      return;
    }
    if (_clientLocCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Please fill your location')));
      return;
    }
    setState(() => isBooking = true);
    try {
      final user = FirebaseAuth.instance.currentUser;
      final now = DateTime.now().millisecondsSinceEpoch;
      final bookingId = 'BK_$now';
      final emailKey = _emailKey(_clientEmailCtrl.text.trim());

      final booking = <String, dynamic>{
        'bookingId': bookingId,
        'id': bookingId,
        'key': bookingId,
        // CLIENT - OWNER of this booking
        'clientId': user?.uid ?? '',
        'clientUid': user?.uid ?? '',
        'userId': user?.uid ?? '',
        'clientName': _clientNameCtrl.text.trim(),
        'clientPhone': _clientPhoneCtrl.text.trim(),
        'clientEmail': _clientEmailCtrl.text.trim(),
        'clientPhoto': _clientPhoto,
        'clientPhotoUrl': _clientPhoto,
        'clientPhotoURL': _clientPhoto,
        'clientProfilePhoto': _clientPhoto,
        'clientProfilePic': _clientPhoto,
        'clientLocation': _clientLocCtrl.text.trim(),
        'location': _clientLocCtrl.text.trim(),
        'address': _clientLocCtrl.text.trim(),
        // PATIENT
        'patientName': _patientNameCtrl.text.trim().isEmpty
            ? _clientNameCtrl.text.trim()
            : _patientNameCtrl.text.trim(),
        'patientPhone': _patientPhoneCtrl.text.trim().isEmpty
            ? _clientPhoneCtrl.text.trim()
            : _patientPhoneCtrl.text.trim(),
        'patientLocation': _clientLocCtrl.text.trim(),
        // NURSE
        'nurseId': selectedNurseId,
        'nurseUid': selectedNurseId,
        'nurseName': selectedNurseName,
        'nursePhone': selectedNursePhone,
        'nurseEmail': selectedNurseEmail,
        'nursePhoto': _selectedNursePhoto(),
        'nursePhotoUrl': _selectedNursePhoto(),
        'nurseProfilePhoto': _selectedNursePhoto(),
        // SERVICE + TIME
        'service': selectedService,
        'serviceType': selectedService,
        'gender': selectedGender,
        'days': selectedDays,
        'date': selectedDate != null
            ? selectedDate!.toIso8601String().split('T').first
            : DateTime.now().toIso8601String().split('T').first,
        'time': selectedTime != null ? selectedTime!.format(context) : '',
        'notes': _notesCtrl.text.trim(),
        // MONEY - 20/80
        'currency': currency,
        'price': selectedNursePrice,
        'pricePerDay': selectedNursePrice,
        'dailyRate': selectedNursePrice,
        'totalAmount': _total,
        'total': _total,
        'amount': _total,
        'ceoFee': _ceoFee,
        'onlinePaid': _ceoFee,
        'amountPaid': _ceoFee,
        'paidAmount': _ceoFee,
        'nurseCash': _nurseCash,
        'nurseCashAmount': _nurseCash,
        'amountYouWillCollectCash': _nurseCash,
        // STATUS + TRACKING GATE - LOCKED until nurse accepts
        'status': 'pending',
        'bookingStatus': 'pending',
        'state': 'pending',
        'nurseAccepted': false,
        'trackingAllowed': false,
        'canClientTrack': false,
        'acceptedByNurse': false,
        'rated': false,
        'cashPaidToNurse': false,
        'cashConfirmedByClient': false,
        'createdAt': now,
        'time': now,
        'timestamp': now,
        'updatedAt': now,
      };

      final db = FirebaseDatabase.instance;
      // MASTER + ALL COPIES - same bookingId, same data
      await db.ref('bookings/$bookingId').set(booking);
      if (emailKey.isNotEmpty) {
        await db.ref('bookingsByClient/$emailKey/$bookingId').set(booking);
        await db.ref('clientBookings/$emailKey/$bookingId').set(booking);
      }
      if (user != null) {
        await db.ref('bookingsByClient/${user.uid}/$bookingId').set(booking);
        await db.ref('clientBookings/${user.uid}/$bookingId').set(booking);
      }
      await db.ref('bookingsByNurse/$selectedNurseId/$bookingId').set(booking);
      await db.ref('nurseBookings/$selectedNurseId/$bookingId').set(booking);
      await db.ref('job_offers/$bookingId').set(booking);
      await db.ref('jobOffers/$bookingId').set(booking);
      await db.ref('ceoBookings/$bookingId').set(booking);
      await db.ref('allBookings/$bookingId').set(booking);
      try {
        await FirebaseFirestore.instance
            .collection('bookings')
            .doc(bookingId)
            .set(booking);
      } catch (_) {}
      try {
        await FirebaseFirestore.instance
            .collection('job_offers')
            .doc(bookingId)
            .set(booking);
      } catch (_) {}

      // Save client prefs for next time - including photo
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('clientName', _clientNameCtrl.text.trim());
      await prefs.setString('clientPhone', _clientPhoneCtrl.text.trim());
      await prefs.setString('clientEmail', _clientEmailCtrl.text.trim());
      await prefs.setString('clientLoc', _clientLocCtrl.text.trim());
      if (_clientPhoto.isNotEmpty) {
        await prefs.setString('clientPhoto', _clientPhoto);
        await prefs.setString('clientProfilePhoto', _clientPhoto);
      }

      if (!mounted) return;
      setState(() => isBooking = false);
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => AlertDialog(
          title: const Text('Booking Sent!'),
          content: Text(
              'Booking $bookingId sent to $selectedNurseName.\n\nTotal: $currency ${_total.toStringAsFixed(2)}\nYou pay NOW (20% CEO fee): $currency ${_ceoFee.toStringAsFixed(2)}\nPay Nurse CASH after work: $currency ${_nurseCash.toStringAsFixed(2)}\n\nTracking go unlock after nurse accepts.'),
          actions: [
            TextButton(
                onPressed: () {
                  Navigator.pop(context);
                  Navigator.pushNamed(context, '/my-bookings');
                },
                child: const Text('See My Bookings')),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => isBooking = false);
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Booking failed: $e')));
      }
    }
  }

  Widget _stars(double avg) => Row(
        mainAxisSize: MainAxisSize.min,
        children: List.generate(
            5,
            (i) => Icon(i < avg.round() ? Icons.star : Icons.star_border,
                color: Colors.amber, size: 14)),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          title: const Text('Book a Nurse'),
          backgroundColor: const Color(0xFFD81B60)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // OWNER HEADER - CLIENT who dey book
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: const Color(0xFFFDE7F0),
                borderRadius: BorderRadius.circular(12)),
            child: Row(children: [
              CircleAvatar(
                  radius: 26,
                  backgroundImage:
                      _clientPhoto.isNotEmpty ? NetworkImage(_clientPhoto) : null,
                  child: _clientPhoto.isEmpty
                      ? const Icon(Icons.person, size: 26)
                      : null),
              const SizedBox(width: 12),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(
                        _clientNameCtrl.text.isEmpty
                            ? 'Book a Nurse'
                            : _clientNameCtrl.text,
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 16)),
                    Text(_clientEmailCtrl.text,
                        style: const TextStyle(color: Colors.grey, fontSize: 12)),
                    const Text('You - Client booking',
                        style: TextStyle(
                            color: Colors.green,
                            fontSize: 11,
                            fontWeight: FontWeight.bold)),
                  ])),
            ]),
          ),
          const SizedBox(height: 14),
          const Text('1. Your Details',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          TextField(
              controller: _clientNameCtrl,
              decoration: const InputDecoration(
                  labelText: 'Your Name', border: OutlineInputBorder())),
          const SizedBox(height: 8),
          TextField(
              controller: _clientPhoneCtrl,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                  labelText: 'Your Phone', border: OutlineInputBorder())),
          const SizedBox(height: 8),
          TextField(
              controller: _clientEmailCtrl,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(
                  labelText: 'Your Email', border: OutlineInputBorder())),
          const SizedBox(height: 8),
          TextField(
              controller: _clientLocCtrl,
              decoration: const InputDecoration(
                  labelText: 'Your Location / Address',
                  border: OutlineInputBorder())),
          const SizedBox(height: 8),
          TextField(
              controller: _patientNameCtrl,
              decoration: const InputDecoration(
                  labelText: 'Patient Name (if different)',
                  border: OutlineInputBorder())),
          const SizedBox(height: 8),
          TextField(
              controller: _patientPhoneCtrl,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                  labelText: 'Patient Phone', border: OutlineInputBorder())),
          const SizedBox(height: 16),
          const Text('2. Service',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          Wrap(
              spacing: 8,
              runSpacing: 8,
              children: services
                  .map((s) => ChoiceChip(
                        label: Text(s),
                        selected: selectedService == s,
                        onSelected: (_) =>
                            setState(() => selectedService = s),
                      ))
                  .toList()),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
                child: DropdownButtonFormField<String>(
                    value: selectedGender,
                    decoration: const InputDecoration(
                        labelText: 'Nurse Gender',
                        border: OutlineInputBorder()),
                    items: ['Any', 'Female', 'Male']
                        .map((g) =>
                            DropdownMenuItem(value: g, child: Text(g)))
                        .toList(),
                    onChanged: (v) {
                      if (v == null) return;
                      setState(() => selectedGender = v);
                      _applyFilter();
                    })),
            const SizedBox(width: 10),
            Expanded(
                child: TextField(
                    controller: _searchCtrl,
                    onChanged: (v) {
                      searchQuery = v;
                      _applyFilter();
                    },
                    decoration: const InputDecoration(
                        labelText: 'Search nurse / location',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.search)))),
          ]),
          const SizedBox(height: 16),
          Row(children: [
            const Text('3. Select Nurse',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            const Spacer(),
            if (isLoadingNurses)
              const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2)),
          ]),
          const SizedBox(height: 8),
          if (!isLoadingNurses && filteredNurses.isEmpty)
            const Padding(
                padding: EdgeInsets.all(12),
                child: Text('No nurse available now. Try again later.')),
          ...filteredNurses.map((n) {
            final nid = (n['uid'] ?? n['id'] ?? '').toString();
            final sel = nid == selectedNurseId;
            final photo = _pickPhoto(n);
            final name = _pickName(n);
            final price = _num(n['price'] ?? n['dailyRate'] ?? n['rate'] ?? 300);
            final avg = _num(n['ratingAvg'] ?? n['rating'] ?? 0);
            final cnt = _num(n['ratingCount'] ?? 0).toInt();
            final loc = (n['location'] ?? n['address'] ?? '').toString();
            return GestureDetector(
              onTap: () => _selectNurse(n),
              child: Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                    color: sel ? const Color(0xFFFDE7F0) : Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: sel ? const Color(0xFFD81B60) : Colors.grey.shade300,
                        width: sel ? 2 : 1)),
                child: Row(children: [
                  CircleAvatar(
                      radius: 28,
                      backgroundImage:
                          photo.isNotEmpty ? NetworkImage(photo) : null,
                      child: photo.isEmpty
                          ? const Icon(Icons.person, size: 26)
                          : null),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(name.isEmpty ? 'Nurse' : name,
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 15)),
                        Row(children: [
                          _stars(avg),
                          const SizedBox(width: 4),
                          Text(
                              avg > 0
                                  ? '${avg.toStringAsFixed(1)} ($cnt)'
                                  : 'Not rated yet',
                              style: const TextStyle(
                                  fontSize: 11, color: Colors.grey)),
                        ]),
                        if (loc.isNotEmpty)
                          Text(loc,
                              style: const TextStyle(
                                  fontSize: 11, color: Colors.grey)),
                        Text('$currency ${price.toStringAsFixed(2)} / day',
                            style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Colors.green)),
                      ])),
                  if (sel)
                    const Icon(Icons.check_circle,
                        color: Color(0xFFD81B60), size: 28),
                ]),
              ),
            );
          }),
          const SizedBox(height: 12),
          const Text('4. Date, Time & Days',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
                child: ElevatedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.calendar_today, size: 16),
                    label: Text(selectedDate == null
                        ? 'Pick Date'
                        : selectedDate!.toIso8601String().split('T').first))),
            const SizedBox(width: 8),
            Expanded(
                child: ElevatedButton.icon(
                    onPressed: _pickTime,
                    icon: const Icon(Icons.access_time, size: 16),
                    label: Text(selectedTime == null
                        ? 'Pick Time'
                        : selectedTime!.format(context)))),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            const Text('Days: ', style: TextStyle(fontWeight: FontWeight.bold)),
            IconButton(
                onPressed: () {
                  if (selectedDays > 1) setState(() => selectedDays--);
                },
                icon: const Icon(Icons.remove_circle)),
            Text('$selectedDays',
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            IconButton(
                onPressed: () => setState(() => selectedDays++),
                icon: const Icon(Icons.add_circle)),
          ]),
          const SizedBox(height: 8),
          TextField(
              controller: _notesCtrl,
              maxLines: 3,
              decoration: const InputDecoration(
                  labelText: 'Notes for nurse (optional)',
                  border: OutlineInputBorder())),
          const SizedBox(height: 16),
          // SUMMARY - 20/80
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: Colors.yellow.shade50,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.amber)),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      'Nurse: ${selectedNurseName.isEmpty ? 'Not selected yet' : selectedNurseName}',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  Text('Service: $selectedService • $selectedDays day(s)'),
                  const SizedBox(height: 6),
                  Text(
                      'Total: $currency ${_total.toStringAsFixed(2)}',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  Text(
                      'You pay NOW in app (20% CEO fee): $currency ${_ceoFee.toStringAsFixed(2)}',
                      style: const TextStyle(
                          color: Colors.green, fontWeight: FontWeight.bold)),
                  Text(
                      'Pay Nurse CASH after work (80%): $currency ${_nurseCash.toStringAsFixed(2)}',
                      style: const TextStyle(
                          color: Colors.orange, fontWeight: FontWeight.bold)),
                  const Text(
                      'Tracking go unlock after nurse accepts.',
                      style: TextStyle(fontSize: 12, color: Colors.grey)),
                ]),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: ElevatedButton(
              onPressed: isBooking ? null : _saveBooking,
              style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFD81B60)),
              child: isBooking
                  ? const CircularProgressIndicator(color: Colors.white)
                  : Text(
                      selectedNurseId.isEmpty
                          ? 'Select a Nurse to Book'
                          : 'Book Nurse - Pay $currency ${_ceoFee.toStringAsFixed(2)} (20%)',
                      style: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.bold)),
            ),
          ),
          const SizedBox(height: 20),
        ]),
      ),
    );
  }
}
