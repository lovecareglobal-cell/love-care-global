import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

// WHY THIS FILE EXISTS: in-app SoundService only plays while the app is OPEN.
// When the app is closed/killed, only the OS can wake it - via FCM push.
// This service: (1) saves this phone's FCM token under users/<uid>/fcmToken,
// (2) shows the push with sound even when the app is in background,
// (3) background handler runs when the app is fully closed.
// The Cloud Function (functions/index.js) reads pushQueue/ and sends the
// push to the OTHER side's token + an Arkesel SMS, so the other side hears
// something even with no data / app not installed / FCM blocked.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage m) async {
  await Firebase.initializeApp();
  await _showLocal(m);
}

final FlutterLocalNotificationsPlugin _local = FlutterLocalNotificationsPlugin();
const AndroidNotificationChannel _channel = AndroidNotificationChannel(
  'booking_alerts', 'Booking Alerts',
  description: 'Nurse / client booking step alerts - rings even when app is closed',
  importance: Importance.max, playSound: true, sound: RawResourceAndroidNotificationSound('booking_alert'),
);

Future<void> _showLocal(RemoteMessage m) async {
  await _local.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
  await _local.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(_channel);
  final n = m.notification;
  await _local.show(
    m.hashCode, n?.title ?? 'Love Care Global', n?.body ?? 'Booking update',
    const NotificationDetails(android: AndroidNotificationDetails('booking_alerts', 'Booking Alerts',
      importance: Importance.max, priority: Priority.high, playSound: true,
      sound: RawResourceAndroidNotificationSound('booking_alert'), ticker: 'Booking update')),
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
      FirebaseMessaging.onMessage.listen((m) => _showLocal(m));
      final token = await fm.getToken();
      if (token != null && token.isNotEmpty) {
        await FirebaseDatabase.instance.ref('users/$uid/fcmToken').set(token);
        await FirebaseDatabase.instance.ref('users/$uid/fcmTokenUpdatedAt').set(DateTime.now().millisecondsSinceEpoch);
      }
      fm.onTokenRefresh.listen((t) => FirebaseDatabase.instance.ref('users/$uid/fcmToken').set(t));
    } catch (_) {}
  }
}
