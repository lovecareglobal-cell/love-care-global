import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'sound_settings.dart';

// PUSH THAT RINGS WHEN THE APP IS CLOSED
// Dart only. Do NOT paste functions/index.js (JavaScript) into this file.
// index.js stays in functions/index.js. This file stays in lib/screens/push_service.dart.
// JS in this file = build fails with: Undefined name 'pending', 'console', 'admin', triple-equals not supported.

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    await PushService.showPush(message.data,
        title: message.notification?.title, body: message.notification?.body);
  } catch (_) {}
}

class PushService {
  static final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();
  static bool _ready = false;

  static Future<void> init(String uid) async {
    if (uid.isEmpty) return;
    try {
      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission(
          alert: true, badge: true, sound: true, provisional: false);
      try {
        await messaging.subscribeToTopic('user_' + uid);
      } catch (_) {}
      final token = await messaging.getToken();
      if (token != null && token.isNotEmpty) await _saveToken(uid, token);
      messaging.onTokenRefresh.listen((t) => _saveToken(uid, t));
      await _initLocal();
      FirebaseMessaging.onMessage.listen((m) async {
        await showPush(m.data,
            title: m.notification?.title, body: m.notification?.body);
      });
      FirebaseMessaging.onMessageOpenedApp.listen((m) {});
    } catch (_) {}
  }

  static Future<void> _saveToken(String uid, String token) async {
    try {
      await FirebaseDatabase.instance.ref('nurses/$uid').update({'fcmToken': token});
    } catch (_) {}
    try {
      await FirebaseDatabase.instance.ref('clients/$uid').update({'fcmToken': token});
    } catch (_) {}
    try {
      await FirebaseDatabase.instance.ref('onlineNurses/$uid').update({'fcmToken': token});
    } catch (_) {}
    try {
      await FirebaseDatabase.instance.ref('users/$uid').update({'fcmToken': token});
    } catch (_) {}
  }

  static Future<void> _initLocal() async {
    if (_ready) return;
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const ios = DarwinInitializationSettings(
        requestSoundPermission: true,
        requestAlertPermission: true,
        requestBadgePermission: true);
    await _local.initialize(
        const InitializationSettings(android: android, iOS: ios));
    const channel = AndroidNotificationChannel(
      'love_care_booking',
      'Love Care Booking',
      description: 'New booking / Accept / stage sounds',
      importance: Importance.max,
      playSound: true,
      enableVibration: true,
    );
    await _local
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
    _ready = true;
  }

  static Future<void> showPush(Map<String, dynamic> data,
      {String? title, String? body}) async {
    await _initLocal();
    try {
      await SoundService.playStage();
    } catch (_) {}
    await _local.show(
      DateTime.now().millisecondsSinceEpoch ~/ 1000,
      title ?? 'Love Care Global',
      body ?? 'New booking - tap to open',
      const NotificationDetails(
        android: AndroidNotificationDetails(
            'love_care_booking', 'Love Care Booking',
            importance: Importance.max,
            priority: Priority.max,
            playSound: true,
            enableVibration: true,
            ticker: 'Love Care Global'),
        iOS: DarwinNotificationDetails(
            presentAlert: true, presentSound: true, presentBadge: true),
      ),
      payload: data['bookingId']?.toString(),
    );
  }
}
