// push_service.dart - WAKE-UP SOUND (Messenger style)
// Paste this into your existing PushService, or replace its channel setup with this.
// WHY: FCM alone does not ring. Android only rings if the CHANNEL on the phone
// is Importance.max + playSound=true. Old channel 'love_care_alerts' is IMMUTABLE
// on Android - changing code cannot fix it. So we use a NEW channel id: love_care_alerts_v2.
// index.js now sends every booking push with:
//   android: { priority: 'high',
//     notification: { channelId: 'love_care_alerts_v2', sound: 'default',
//                     defaultSound: true, visibility: 'public', priority: 'high' } }

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class PushService {
  static final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();
  static const AndroidNotificationChannel _wakeUpChannel =
      AndroidNotificationChannel(
    'love_care_alerts_v2', // MUST match index.js channelId exactly
    'Love Care Alerts', // name shown in phone Settings > Notifications
    description: 'Booking alerts - rings even when app is closed',
    importance: Importance.max, // <-- this is the wake-up switch
    playSound: true, // <-- ring, not silent
    sound: RawResourceAndroidNotificationSound('default'),
    enableVibration: true,
    showBadge: true,
  );

  static Future<void> init() async {
    // 1. Ask permission (Android 13+ needs it, otherwise NO sound at all)
    await FirebaseMessaging.instance.requestPermission(
      alert: true, badge: true, sound: true,
      provisional: false,
    );
    // 2. Create the channel BEFORE any push arrives
    final android = _local.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await android?.createNotificationChannel(_wakeUpChannel);
    // 3. Foreground: show it as a heads-up banner WITH sound too
    await FirebaseMessaging.instance.setForegroundNotificationPresentationOptions(
      alert: true, badge: true, sound: true,
    );
    // 4. When app is OPEN and a push arrives, show it through the same channel
    FirebaseMessaging.onMessage.listen((msg) {
      final n = msg.notification;
      if (n == null) return;
      _local.show(
        n.hashCode,
        n.title,
        n.body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            _wakeUpChannel.id, _wakeUpChannel.name,
            channelDescription: _wakeUpChannel.description,
            importance: Importance.max,
            priority: Priority.high,
            playSound: true,
            sound: RawResourceAndroidNotificationSound('default'),
          ),
        ),
      );
    });
  }
}
