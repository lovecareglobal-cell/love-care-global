import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

// WHY THIS FILE EXISTS: in-app sound only plays while the app is OPEN.
// When the app is closed/killed, only the phone can wake it - via FCM push.
// FIX 2026-12-12: This file was using channel 'booking_alerts' + sound 'booking_alert'.
// functions/index.js sends channel 'love_care_booking' + sound 'love_care_bell'.
// Mismatch = phone could not find the sound, so push came silent / barely heard.
// This file now uses EXACTLY the same channel + sound as index.js.
// It also DELETES the old wrong channels once, so the phone forgets the old silent setting.
// Android NEVER updates an existing channel's sound/importance from code -
// you must delete it or use a new channel id. That is why "Allow" alone did not fix it.

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage m) async {
  await Firebase.initializeApp();
  await _showLocal(m);
}

final FlutterLocalNotificationsPlugin _local = FlutterLocalNotificationsPlugin();

// THE ONE channel. Must match functions/index.js exactly.
const AndroidNotificationChannel _channel = AndroidNotificationChannel(
  'love_care_booking',
  'Love Care Booking',
  description: 'Booking steps - Pending to Cash & Rate - rings even when app is closed',
  importance: Importance.max,
  playSound: true,
  sound: RawResourceAndroidNotificationSound('love_care_bell'),
);

Future<void> _showLocal(RemoteMessage m) async {
  await _local.initialize(
    const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
  );
  final android = _local.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  // Delete old wrong / silent channels created by the old version.
  // If we do not delete them, Android keeps the old silent setting forever.
  try { await android?.deleteNotificationChannel('booking_alerts'); } catch (_) {}
  try { await android?.deleteNotificationChannel('love_care_alerts'); } catch (_) {}
  await android?.createNotificationChannel(_channel);
  final n = m.notification;
  await _local.show(
    m.hashCode,
    n?.title ?? 'Love Care Global',
    n?.body ?? 'Booking update',
    NotificationDetails(
      android: AndroidNotificationDetails(
        'love_care_booking',
        'Love Care Booking',
        channelDescription: 'Booking steps - Pending to Cash & Rate',
        importance: Importance.max,
        priority: Priority.high,
        playSound: true,
        sound: const RawResourceAndroidNotificationSound('love_care_bell'),
        ticker: 'Booking update',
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
      // This shows the phone "Allow notifications?" popup once.
      await fm.requestPermission(alert: true, badge: true, sound: true, provisional: false);
      await fm.setForegroundNotificationPresentationOptions(alert: true, badge: true, sound: true);
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
      FirebaseMessaging.onMessage.listen((m) => _showLocal(m));
      // Create the channel NOW on login, not only when the first push arrives.
      // Otherwise Settings shows "This app has not posted any notifications"
      // and the user cannot see / check Love Care Booking before the first test.
      try {
        final android2 = _local.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
        await _local.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
        try { await android2?.deleteNotificationChannel('booking_alerts'); } catch (_) {}
        try { await android2?.deleteNotificationChannel('love_care_alerts'); } catch (_) {}
        await android2?.createNotificationChannel(_channel);
      } catch (_) {}
      // MUST subscribe - functions/index.js sends to topic user_<uid>.
      // Without this, the phone never gets the push at all.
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
