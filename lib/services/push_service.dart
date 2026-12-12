import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:audioplayers/audioplayers.dart';

// FIX 2026-12-12: Use EXACTLY the channel in your screenshot.
// Screenshot shows: Other -> Love Care Alerts -> ON, Play sound ON, Vibrate ON.
// So channel id = love_care_alerts, name = Love Care Alerts.
// Old file deleted this channel and created love_care_booking instead,
// so Android showed a different / silent channel and the push did not ring.
// DO NOT delete love_care_alerts. Android never updates an existing channel's
// sound from code - deleting it loses the ON settings in your screenshot.

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage m) async {
  await Firebase.initializeApp();
  await _showLocal(m);
  await _playSelectedSound();
}

final FlutterLocalNotificationsPlugin _local = FlutterLocalNotificationsPlugin();

// THE ONE channel. Must match screenshot + functions/index.js exactly.
const AndroidNotificationChannel _channel = AndroidNotificationChannel(
  'love_care_alerts',
  'Love Care Alerts',
  description: 'Booking steps - Booking to Cash & Rate - rings even when app is closed',
  importance: Importance.max,
  playSound: true,
  sound: RawResourceAndroidNotificationSound('love_care_bell'),
);

Future<void> _playSelectedSound() async {
  try {
    final p = await SharedPreferences.getInstance();
    if ((p.getBool('soundEnabled') ?? true) == false) return;
    final id = p.getString('selectedSound') ?? 'default';
    const map = {
      'default': 'sounds/default.mp3',
      'bell': 'sounds/bell.mp3',
      'chime': 'sounds/chime.mp3',
      'ding': 'sounds/ding.mp3',
      'alert': 'sounds/alert.mp3',
      'cash': 'sounds/cash.mp3',
      'applause': 'sounds/applause.mp3',
    };
    final player = AudioPlayer();
    await player.play(AssetSource(map[id] ?? 'sounds/default.mp3'));
  } catch (_) {}
}

Future<void> _showLocal(RemoteMessage m) async {
  await _local.initialize(
    const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
  );
  final android = _local.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  try { await android?.deleteNotificationChannel('booking_alerts'); } catch (_) {}
  // DO NOT delete love_care_alerts - that is the channel in the screenshot.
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
      await fm.requestPermission(alert: true, badge: true, sound: true, provisional: false);
      await fm.setForegroundNotificationPresentationOptions(alert: false, badge: false, sound: false); // FOREGROUND = SILENT: user is already looking at the app, RTDB already updates the screen. Sound only when app is closed / background.
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
      // FOREGROUND: do NOTHING - no banner, no sound. The booking screen already
      // updates live from RTDB. Playing here is the 'sound heard when app is open' bug.
      FirebaseMessaging.onMessage.listen((m) async { /* silent on purpose */ });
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
