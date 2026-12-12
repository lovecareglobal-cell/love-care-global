import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'love_care_voice.dart';

// push_service.dart - UPDATED to sound as "Love Care Global"
// 1. Shows notification on channel love_care_alerts (your screenshot channel)
// 2. Then SPEAKS "Love Care Global" - works even when app is closed/killed
//    because FCM wakes the background handler.

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage m) async {
  await Firebase.initializeApp();
  await _showLocal(m);
  await _playLoveCareSound(m);
}

final FlutterLocalNotificationsPlugin _local = FlutterLocalNotificationsPlugin();

const AndroidNotificationChannel _channel = AndroidNotificationChannel(
  'love_care_alerts',
  'Love Care Alerts',
  description: 'Booking steps - Booking to Cash & Rate - says Love Care Global',
  importance: Importance.max,
  playSound: true,
  sound: RawResourceAndroidNotificationSound('love_care_bell'),
);

Future<void> _playLoveCareSound(RemoteMessage? m) async {
  try {
    final p = await SharedPreferences.getInstance();
    if ((p.getBool('soundEnabled') ?? true) == false) return;
    // If user picked "voice" in Sound Settings, speak. Otherwise still speak -
    // this is the Love Care Global sound you asked for.
    final step = m?.data['status'] ?? m?.data['stepLabel'] ?? '';
    if (step.isNotEmpty) {
      await LoveCareVoice.speakStep(step.toString());
    } else {
      await LoveCareVoice.speak();
    }
  } catch (_) {}
}

Future<void> _showLocal(RemoteMessage m) async {
  await _local.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
  final android = _local.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  try { await android?.deleteNotificationChannel('booking_alerts'); } catch (_) {}
  await android?.createNotificationChannel(_channel);
  final n = m.notification;
  await _local.show(
    m.hashCode,
    n?.title ?? 'Love Care Global',
    n?.body ?? 'Booking update',
    NotificationDetails(
      android: AndroidNotificationDetails(
        'love_care_alerts',
        'Love Care Alerts',
        channelDescription: 'Booking steps - Booking to Cash & Rate',
        importance: Importance.max,
        priority: Priority.high,
        playSound: true,
        sound: const RawResourceAndroidNotificationSound('love_care_bell'),
        ticker: 'Love Care Global',
        enableVibration: true,
        visibility: NotificationVisibility.public,
      ),
    ),
    payload: m.data['bookingId'] ?? '',
  );
}

class PushService {
  static Future<void> init(String uid) async {
    if (uid.isEmpty) return;
    try {
      final fm = FirebaseMessaging.instance;
      await fm.requestPermission(alert: true, badge: true, sound: true, provisional: false);
      await fm.setForegroundNotificationPresentationOptions(alert: true, badge: true, sound: true);
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
      FirebaseMessaging.onMessage.listen((m) async { await _showLocal(m); await _playLoveCareSound(m); });
      try {
        final android2 = _local.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
        await _local.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
        try { await android2?.deleteNotificationChannel('booking_alerts'); } catch (_) {}
        await android2?.createNotificationChannel(_channel);
      } catch (_) {}
      try { await fm.subscribeToTopic('user_$uid'); } catch (_) {}
      try { await fm.subscribeToTopic('ceo'); } catch (_) {}
      final token = await fm.getToken();
      if (token != null && token.isNotEmpty) {
        await FirebaseDatabase.instance.ref('users/$uid/fcmToken').set(token);
        await FirebaseDatabase.instance.ref('users/$uid/fcmTokenUpdatedAt').set(DateTime.now().millisecondsSinceEpoch);
      }
      fm.onTokenRefresh.listen((t) => FirebaseDatabase.instance.ref('users/$uid/fcmToken').set(t));
    } catch (_) {}
  }
}
