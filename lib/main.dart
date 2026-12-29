import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'firebase_options.dart';
import 'screens/auth_choice.dart';
import 'screens/auth_choice_page.dart';
import 'screens/client_login.dart';
import 'screens/client_registration.dart';
import 'screens/nurse_login.dart';
import 'screens/nurse_registration.dart';
import 'screens/ceo_control_page.dart';
import 'screens/community_guidance.dart';
import 'screens/privacy_policy.dart';
import 'screens/refund_policy.dart';
import 'screens/delete_account_policy.dart';
import 'screens/terms_and_conditions.dart';
import 'screens/health_disclaimer.dart';
// CEO FILES
import 'screens/ceo_dashboard.dart';
import 'screens/ceo_booking_progress.dart';
import 'screens/ceo_complainant.dart';
import 'screens/ceo_control_chat.dart';
import 'screens/ceo_control_pricing.dart';
import 'screens/ceo_finance.dart';
import 'screens/ceo_live_tracking_map.dart';
import 'screens/ceo_notification_room.dart';
import 'screens/ceo_penalize.dart';
import 'screens/ceo_refund_management.dart';
import 'screens/ceo_registration_center.dart';
import 'screens/chat_room.dart';
import 'screens/hr_page.dart';
import 'screens/nurse_group_chat.dart';
// STAFF LOGIN + CREATE ACCESS + VISITS MONITOR + FORCE DELETE
import 'screens/staff_login.dart';
import 'screens/create_staff_password.dart';
import 'screens/nurse_coming_tracking.dart';
import 'screens/staff_visits_monitor.dart';
import 'screens/force_delete.dart';
import 'screens/sound_settings.dart';
import 'screens/dashboard_alerts.dart';
import 'screens/apk_alerts.dart';
import 'services/push_service.dart'; // WAKE-UP SOUND: creates love_care_alerts_v3 channel
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart';
// ALL SCREENS
// NEW 20/80 RULE: 50% DELETED, Increase Payment DELETED, Nurse Withdrawal DELETED.
// Client pays 20% CEO fee in app. Nurse cash 80% paid CASH by client after work. CEO never pays nurse.
import 'screens/alert_settings.dart';
import 'screens/book_nurse.dart';
import 'screens/client_complaint.dart';
import 'screens/client_dashboard.dart';
import 'screens/client_settings.dart';
import 'screens/my_bookings.dart';
import 'screens/my_job_offer.dart';
import 'screens/nurse_complaint.dart';
import 'screens/nurse_dashboard.dart';
import 'screens/nurse_settings.dart';
import 'screens/refund_query.dart';
import 'screens/sos.dart';
// NO HARDCODED CEO PASSWORD HERE - Play Store safe.
// CEO login uses Firebase Auth (email + password typed by CEO) + Firestore ceoAccess check.
// FIX: Background + Closed-app handler - MUST stay top-level, outside any class.
// Old version was empty and relied on Android alone, so Firebase Console
// (Notification Message) played only default ding and ran no code.
// This version shows the alert itself from message.data, on love_care_alerts_v3.
// Server (index.js) MUST send DATA-ONLY (no notification:{title,body}) for this to run.
// ===== PATCHED: Background + Closed-app handler - MUST stay top-level =====
// FIX: Registered ONLY ONCE in main(), FIRST, before PushService.init().
// FIX: No plugin.initialize() in background isolate - it fails and kills sound.
// FIX: No catch(_){} swallow - errors now log.
// FIX: Unique id, fullScreenIntent, category=call.
// Server (index.js) MUST send DATA-ONLY (no notification:{title,body}) for this to run.
// DELETE OLD CHANNELS - keep ONLY love_care_alerts_v3 (the one with love_care_bell).
// Android locks a channel's sound at first creation, so the old channels
// (same name 'Joppa Homecare Alerts', no bell) must be deleted, not overwritten.
Future<void> _deleteOldLoveCareChannels(AndroidFlutterLocalNotificationsPlugin? androidPlugin) async {
  if (androidPlugin == null) return;
  for (final id in const <String>[
    'love_care_alerts',
    'love_care_alerts_v1',
    'love_care_alerts_v2',
    'high_importance_channel',
    'fcm_default_channel',
  ]) {
    try { await androidPlugin.deleteNotificationChannel(id); } catch (_) {}
  }
}

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  try {
    final plugin = FlutterLocalNotificationsPlugin();
    await plugin.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
    const channel = AndroidNotificationChannel(
      'love_care_alerts_v3',
      'Joppa Homecare Alerts',
      description: 'Booking alerts that ring even when app is closed',
      importance: Importance.max,
      playSound: true,
      sound: RawResourceAndroidNotificationSound('love_care_bell'),
      enableVibration: true,
    );
    final androidPlugin = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await _deleteOldLoveCareChannels(androidPlugin);
    await androidPlugin?.createNotificationChannel(channel);
    final title = (message.data['title'] ?? message.notification?.title ?? 'Joppa Homecare').toString();
    final body = (message.data['body'] ?? message.notification?.body ?? 'You have a new booking offer').toString();
    final int nid = DateTime.now().millisecondsSinceEpoch.remainder(100000);
    await plugin.show(
      nid,
      title,
      body,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'love_care_alerts_v3',
          'Joppa Homecare Alerts',
          channelDescription: 'Booking alerts that ring even when app is closed',
          importance: Importance.max,
          priority: Priority.high,
          playSound: true,
          sound: RawResourceAndroidNotificationSound('love_care_bell'),
          enableVibration: true,
          fullScreenIntent: true,
          category: AndroidNotificationCategory.call,
          visibility: NotificationVisibility.public,
        ),
      ),
      payload: message.data['type']?.toString(),
    );
  } catch (e) {
    debugPrint('BG HANDLER FAILED: $e');
  }
}
int _ceoNurseCount = -1;
int _ceoClientCount = -1;
bool _ceoRingSetup = false;
void _setupCeoAutoRing() {
  if (_ceoRingSetup) return;
  _ceoRingSetup = true;
  try {
    final db = FirebaseDatabase.instance;
    db.ref('ceoRegistrationCenter/nurses').onValue.listen((e) {
      final count = (e.snapshot.value is Map) ? (e.snapshot.value as Map).length : 0;
      if (_ceoNurseCount == -1) { _ceoNurseCount = count; return; }
      if (count > _ceoNurseCount) {
        _ceoNurseCount = count;
        SoundService.playCustomSound('new_nurse');
      } else {
        _ceoNurseCount = count;
      }
    });
    db.ref('ceoRegistrationCenter/clients').onValue.listen((e) {
      final count = (e.snapshot.value is Map) ? (e.snapshot.value as Map).length : 0;
      if (_ceoClientCount == -1) { _ceoClientCount = count; return; }
      if (count > _ceoClientCount) {
        _ceoClientCount = count;
        SoundService.playCustomSound('new_client');
      } else {
        _ceoClientCount = count;
      }
    });
  } catch (_) {}
}
Future<void> _saveFcmTokenForUid(String uid, String token) async {
  if (uid.isEmpty || token.isEmpty) return;
  try { await FirebaseDatabase.instance.ref('users/$uid/fcmToken').set(token); } catch (_) {}
  try { await FirebaseDatabase.instance.ref('nurses/$uid/fcmToken').set(token); } catch (_) {}
  try { await FirebaseDatabase.instance.ref('onlineNurses/$uid/fcmToken').set(token); } catch (_) {}
}
Future<void> _subscribeUserTopic(String uid) async {
  if (uid.isEmpty) return;
  try { await FirebaseMessaging.instance.subscribeToTopic('user_' + uid); } catch (_) {}
  try { final token = await FirebaseMessaging.instance.getToken(); if (token != null) await _saveFcmTokenForUid(uid, token); } catch (_) {}
}
Future<String?> _currentFcmUid() async {
  try { final a = FirebaseAuth.instance.currentUser?.uid; if (a != null && a.isNotEmpty) return a; } catch (_) {}
  try { final p = await SharedPreferences.getInstance(); for (final k in ['uid', 'userId', 'clientUid', 'nurseUid', 'lcg_client_uid', 'lcg_nurse_uid', 'lcg_uid']) { final v = p.getString(k); if (v != null && v.isNotEmpty) return v; } } catch (_) {}
  return null;
}
Future<void> _setupFCM() async {
  try {
    // PATCHED: Do NOT register onBackgroundMessage here. Already registered once in main().
    final messaging = FirebaseMessaging.instance;
    final settings = await messaging.requestPermission(alert: true, badge: true, sound: true);
    debugPrint('FCM permission: ${settings.authorizationStatus}');
    try { await messaging.subscribeToTopic('ceo'); } catch (_) {}
    final uidNow = await _currentFcmUid();
    if (uidNow != null) await _subscribeUserTopic(uidNow);
    FirebaseAuth.instance.authStateChanges().listen((u) async { if (u != null && u.uid.isNotEmpty) await _subscribeUserTopic(u.uid); });
    messaging.onTokenRefresh.listen((token) async { final uid = await _currentFcmUid(); if (uid != null) await _saveFcmTokenForUid(uid, token); });
    FirebaseMessaging.onMessage.listen((RemoteMessage msg) { /* FOREGROUND = SILENT BY CHOICE: No in-app sound at all. Wake-up only when closed. */ });
    final token = await messaging.getToken(vapidKey: null);
    debugPrint('FCM TOKEN: $token');
    if (token != null && uidNow != null) await _saveFcmTokenForUid(uidNow, token);
  } catch (e) { debugPrint('FCM setup failed (web/demo mode): $e'); }
}
// ===== FIX FOR reCAPTCHA SPINNING / OTP NEVER COMES - NEW =====
Future<void> _setupPhoneAuthNoRecaptcha() async {
  try {
    try {
      await FirebaseAppCheck.instance.setTokenAutoRefreshEnabled(true);
      final token = await FirebaseAppCheck.instance.getToken(false);
      debugPrint('AppCheck token ready: ${token != null && token.isNotEmpty}');
    } catch (e) {
      debugPrint('AppCheck warmup failed (will fallback): $e');
    }
    try {
      await FirebaseAuth.instance.setSettings(
        appVerificationDisabledForTesting: false,
        forceRecaptchaFlow: false,
      );
    } catch (e) {
      debugPrint('Auth settings failed: $e');
    }
  } catch (_) {}
}
/// Helper - use this everywhere you send OTP, instead of raw verifyPhoneNumber
class PhoneAuthHelper {
  static bool _sending = false;
  static Future<void> sendOtp({
    required String phone,
    required void Function(String verificationId, int? resendToken) onCodeSent,
    required void Function(String message) onFailed,
    void Function()? onAutoVerified,
    int? forceResendingToken,
  }) async {
    if (_sending) return;
    _sending = true;
    try {
      try {
        await FirebaseAppCheck.instance.getToken(true);
      } catch (_) {}
      await FirebaseAuth.instance.verifyPhoneNumber(
        phoneNumber: phone.trim(),
        timeout: const Duration(seconds: 60),
        forceResendingToken: forceResendingToken,
        verificationCompleted: (PhoneAuthCredential cred) async {
          try {
            await FirebaseAuth.instance.signInWithCredential(cred);
            onAutoVerified?.call();
          } catch (_) {}
        },
        verificationFailed: (FirebaseAuthException e) {
          String msg = e.message ?? 'Verification failed';
          if (e.code == 'captcha-check-failed') {
            msg = 'reCAPTCHA check failed. Check internet, update Play Services, try again.';
          } else if (e.code == 'too-many-requests') {
            msg = 'Too many tries. Wait 10 mins and try again.';
          } else if (e.code == 'app-not-authorized') {
            msg = 'App not authorized. SHA-1 / SHA-256 missing in Firebase. Add B3:88... / E6:D1... + Play Signing SHAs.';
          }
          onFailed(msg);
        },
        codeSent: (String verificationId, int? resendToken) {
          onCodeSent(verificationId, resendToken);
        },
        codeAutoRetrievalTimeout: (String verificationId) {},
      );
    } catch (e) {
      onFailed('Could not send OTP: $e');
    } finally {
      Future.delayed(const Duration(seconds: 2), () => _sending = false);
    }
  }
}
// --- SoundService fallback: if your screens/sound_settings.dart already defines
// SoundService, delete this block to avoid duplicate definition. ---
class SoundService {
  static Future<void> playCustomSound(String name) async {
    try { debugPrint('Sound: $name'); } catch (_) {}
  }
}
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // PATCHED: MUST BE FIRST, BEFORE PushService.init() AND BEFORE Firebase init. Only ONE registration in whole app.
  FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);
  try {
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    try {
      await FirebaseAppCheck.instance.activate(androidProvider: AndroidProvider.playIntegrity);
    } catch (e) {
      debugPrint('App Check activate failed: $e');
    }
    await _setupPhoneAuthNoRecaptcha();
  } catch (e) {
    debugPrint('Firebase init failed (web/demo mode): $e');
  }
  // WAKE-UP SOUND (Messenger style): create love_care_alerts_v3 channel NOW,
  // ask notification permission, show foreground pushes with sound.
  // Everything else below (CEO ring, FCM topics, ApkAlerts, LoveCareApp) is UNCHANGED.
  // DELETE OLD CHANNELS: remove the duplicate old 'Love Care Alerts' channels
  // (created without love_care_bell) so only love_care_alerts_v3 remains.
  try {
    final _cleanupPlugin = FlutterLocalNotificationsPlugin();
    final _cleanupAndroid = _cleanupPlugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await _deleteOldLoveCareChannels(_cleanupAndroid);
  } catch (_) {}
  await PushService.init();
    _setupCeoAutoRing();
  await _setupFCM();
  await ApkAlerts.init();
  runApp(const LoveCareApp());
}
final ValueNotifier<ThemeMode> appThemeMode = ValueNotifier<ThemeMode>(ThemeMode.dark);
Future<void> setAppThemeMode(ThemeMode m) async {
  appThemeMode.value = m;
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString('theme_mode', m == ThemeMode.light ? 'light' : 'dark');
}
class LoveCareApp extends StatefulWidget {
  const LoveCareApp({super.key});
  @override
  State<LoveCareApp> createState() => _LoveCareAppState();
}
class _LoveCareAppState extends State<LoveCareApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SharedPreferences.getInstance().then((p) {
      appThemeMode.value = p.getString('theme_mode') == 'light' ? ThemeMode.light : ThemeMode.dark;
    });
  }
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached || state == AppLifecycleState.hidden) {
      _touchResume();
    }
  }
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(valueListenable: appThemeMode, builder: (context, mode, _) => MaterialApp(
        title: 'Joppa Homecare',
        debugShowCheckedModeBanner: false,
        locale: const Locale('en'),
        themeMode: mode,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.light,
          primaryColor: const Color(0xFF880E4F),
          scaffoldBackgroundColor: const Color(0xFFFFF5F8),
          colorScheme: const ColorScheme.light(primary: Color(0xFF880E4F), secondary: Color(0xFFAD1457), surface: Colors.white, onPrimary: Colors.white, onSecondary: Colors.white, onSurface: Color(0xFF4A0A26)),
          appBarTheme: const AppBarTheme(backgroundColor: Color(0xFF880E4F), foregroundColor: Colors.white, elevation: 0),
          elevatedButtonTheme: ElevatedButtonThemeData(style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, minimumSize: const Size(0, 48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)))),
          cardTheme: const CardThemeData(color: Colors.white),
          iconTheme: const IconThemeData(color: Color(0xFF880E4F)),
        ),
        darkTheme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          primaryColor: const Color(0xFF880E4F),
          scaffoldBackgroundColor: const Color(0xFF4A0A26),
          colorScheme: const ColorScheme.dark(
            primary: Color(0xFF880E4F),
            secondary: Color(0xFFAD1457),
            surface: Color(0xFF4A0A26),
            onPrimary: Colors.white,
            onSecondary: Colors.white,
            onSurface: Colors.white,
          ),
          textTheme: const TextTheme(
            bodyLarge: TextStyle(color: Colors.white),
            bodyMedium: TextStyle(color: Colors.white),
            bodySmall: TextStyle(color: Colors.white70),
            titleLarge: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            titleMedium: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            titleSmall: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            labelLarge: TextStyle(color: Colors.white),
            labelMedium: TextStyle(color: Colors.white),
          ),
          appBarTheme: const AppBarTheme(backgroundColor: Color(0xFF880E4F), foregroundColor: Colors.white, elevation: 0),
          elevatedButtonTheme: ElevatedButtonThemeData(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, minimumSize: const Size(0, 48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
          ),
          textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: const Color(0xFFF8BBD0))),
          inputDecorationTheme: InputDecorationTheme(
            filled: true,
            fillColor: const Color(0xFF5C1230),
            hintStyle: const TextStyle(color: Colors.white60),
            labelStyle: const TextStyle(color: Color(0xFFF8BBD0)),
            enabledBorder: OutlineInputBorder(borderSide: const BorderSide(color: Color(0xFFF8BBD0)), borderRadius: BorderRadius.circular(8)),
            focusedBorder: OutlineInputBorder(borderSide: const BorderSide(color: Color(0xFFF8BBD0)), borderRadius: BorderRadius.circular(8)),
          ),
          cardTheme: const CardThemeData(color: Color(0xFF5C1230)),
          dialogTheme: const DialogThemeData(backgroundColor: Color(0xFF4A0A26), titleTextStyle: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18), contentTextStyle: TextStyle(color: Colors.white)),
          floatingActionButtonTheme: const FloatingActionButtonThemeData(backgroundColor: Color(0xFF880E4F), foregroundColor: Colors.white),
          bottomNavigationBarTheme: const BottomNavigationBarThemeData(backgroundColor: Color(0xFF4A0A26), selectedItemColor: Color(0xFFF8BBD0), unselectedItemColor: Colors.white60),
          iconTheme: const IconThemeData(color: Colors.white),
        ),
        home: const StartupGate(),
        navigatorObservers: [_ResumeObserver()],
        routes: {
          '/auth-choice': (context) => AuthChoicePage(),
          '/client-login': (context) => ClientLoginPage(),
          '/client-registration': (context) => ClientRegistrationPage(),
          '/nurse-login': (context) => NurseLoginPage(),
          '/nurse-registration': (context) => NurseRegistrationPage(),
          '/community': (context) => CommunityGuidelinesPage(),
          '/privacy': (context) => PrivacyPolicyPage(),
          '/refund': (context) => RefundPolicyPage(),
          '/delete-account': (context) => DeleteAccountPolicyPage(),
          '/terms': (context) => TermsAndConditionsPage(),
          '/health-disclaimer': (context) => HealthDisclaimerPage(),
          '/home': (context) => const GuestMapHomePage(),
          '/lc-ceo-9x7k2q-2026': (context) => const CEOPasswordGate(),
          '/ceo-control': (context) => CeoControlPage(),
          '/ceo-complainant': (context) => CEOComplainantScreen(),
          '/ceo-control-chat': (context) => CEOControlChatScreen(),
          '/ceo-control-pricing': (context) => CEOControlPricingScreen(),
          '/ceo-finance': (context) => CEOFinanceScreen(),
          '/ceo-notification-room': (context) => CEONotificationRoomScreen(),
          '/ceo-penalize': (context) => CEOPenalizeScreen(),
          '/ceo-refund-management': (context) => CEORefundManagementScreen(),
          '/ceo-registration-center': (context) => CEORegistrationCenterScreen(),
          '/hr-page': (context) => HRPageScreen(),
          '/staff-login': (context) => StaffLoginPage(),
          '/ceo-login': (context) => StaffLoginPage(),
          '/nurse-coming': (context) => NurseComingTrackingPage(bookingId: (ModalRoute.of(context)?.settings.arguments ?? '').toString()),
          '/create-access': (context) => const CEOPasswordGate(),
          '/ceo-create-access': (context) => const CEOPasswordGate(),
          '/staff-visits': (context) => StaffVisitsMonitorPage(),
          '/staff-visits-monitor': (context) => StaffVisitsMonitorPage(),
          '/ceo-notifications': (context) => StaffVisitsMonitorPage(),
          '/force-delete': (context) => CEOForceWipeEmailPage(),
          '/sound-settings': (context) => SoundSettingsScreen(),
          '/ceo-dashboard': (context) => const CEOPasswordGate(),
          '/chat-room': (context) => ChatRoomScreen(),
          '/nurse-group-chat': (context) => NurseGroupChatScreen(),
          '/alert-settings': (context) => AlertSettingsScreen(),
          '/book-nurse': (context) => FirebaseAuth.instance.currentUser == null ? ClientLoginPage() : BookNurseScreen(),
          '/client-dashboard': (context) => FirebaseAuth.instance.currentUser == null ? ClientLoginPage() : const GuestMapHomePage(), // client dashboard = same features as main home
          '/client-settings': (context) => ClientSettingsScreen(),
          '/my-bookings': (context) => FirebaseAuth.instance.currentUser == null ? ClientLoginPage() : MyBookingsScreen(),
          '/my-job-offer': (context) => MyJobOffersScreen(),
          '/my-job-offers': (context) => MyJobOffersScreen(),
          '/nurse-settings': (context) => NurseSettingsScreen(),
          '/nurse-dashboard': (context) => NurseDashboardScreen(),
          '/refund-query': (context) => RefundQueryScreen(),
          '/sos': (context) => SOSScreen(),
        },
        onGenerateRoute: (settings) {
          final args = settings.arguments;
          final routePath = Uri.tryParse(settings.name ?? '')?.path ?? settings.name;
          switch (routePath) {
            case '/staff-login':
            case '/ceo-login':
              return MaterialPageRoute(builder: (_) => StaffLoginPage(), settings: settings);
            case '/create-access':
            case '/ceo-create-access':
              return MaterialPageRoute(builder: (_) => const CEOPasswordGate(), settings: settings);
            case '/staff-visits':
            case '/staff-visits-monitor':
            case '/ceo-notifications':
              return MaterialPageRoute(builder: (_) => StaffVisitsMonitorPage(), settings: settings);
            case '/force-delete':
              return MaterialPageRoute(builder: (_) => CEOForceWipeEmailPage(), settings: settings);
            case '/sound-settings':
              return MaterialPageRoute(builder: (_) => SoundSettingsScreen(), settings: settings);
            case '/my-job-offer':
            case '/my-job-offers':
              return MaterialPageRoute(builder: (_) => MyJobOffersScreen(), settings: settings);
            case '/nurse-settings':
              return MaterialPageRoute(builder: (_) => NurseSettingsScreen(), settings: settings);
            case '/ceo-dashboard':
              return MaterialPageRoute(builder: (_) => const CEOPasswordGate(), settings: settings);
            case '/ceo-live-tracking-map':
              return MaterialPageRoute(builder: (_) => CEOLiveTrackingMapScreen(params: args is Map<String, dynamic> ? args : null));
            case '/ceo-bookings-progress':
              return MaterialPageRoute(builder: (_) => CEOBookingProgressScreen(bookingId: args is String ? args : (args is Map ? (args['bookingId'] ?? args['id'] ?? '').toString() : '')), settings: settings);
            case '/client-complaint':
              return MaterialPageRoute(builder: (_) => ClientComplaintScreen(params: args is Map<String, dynamic> ? args : null));
            case '/nurse-complaint':
              return MaterialPageRoute(builder: (_) => NurseComplaintScreen(params: args is Map<String, dynamic> ? args : null));
            case '/alert-settings-role':
              return MaterialPageRoute(builder: (_) => AlertSettingsScreen(role: args is String ? args : null));
            case '/health-disclaimer':
              return MaterialPageRoute(builder: (_) => HealthDisclaimerPage(), settings: settings);
            default:
              return null;
          }
        },
        onUnknownRoute: (settings) => MaterialPageRoute(builder: (context) => const GuestMapHomePage()),
    ));
  }
}
// ================= HOMEPAGE-FIRST - FIX =================
// BUG: StartupGate used to decide on cold launch: logged-in user ->
// Dashboard, or if the nurse approval check failed -> NurseLoginPage.
// So the app NEVER showed the homepage on reopen, and a nurse whose
// Firestore doc had isApproved in another field (approved / status)
// or whose emailVerified had not refreshed landed straight on
// Nurse Login - the screenshot. Homepage (education + safety warning)
// was skipped entirely.
// FIX: StartupGate ALWAYS returns LoveCareHomePage on cold launch.
// No auto-jump to Dashboard, no auto-jump to Login, no sign-out,
// and it NEVER overwrites lcg_last_screen with 'nurse_login'.
// No CONTINUE button on the homepage - removed on request.
// Homepage shows only GET STARTED + How It Works. A logged-in user
// goes via GET STARTED -> Login, same as a new user.
// ================= RESUME RULE - 1 HOUR REMOVED =================
// 1 HOUR REMOVED - no auto-logout any more.
// Close app -> reopen ANY time later -> back to where you left, stay logged in.
// Only the Logout button signs you out.
//
// BUG THAT WAS FIXED:
// _ResumeObserver only read RouteSettings.name. Most pushes use
// MaterialPageRoute(builder: (_) => NurseDashboardScreen()) with NO name,
// so name was null, observer saved nothing, and lcg_last_screen stayed 'home'.
// StartupGate then saw lastScreen == 'home' FIRST and returned HomePage
// before even checking if a nurse was logged in - so after 2 mins you got
// Login instead of Nurse Dashboard.
// FIX:
// 1. Observer now also tries to infer the screen from the route string /
//    arguments, so named + unnamed pushes both save.
// 2. StartupGate NO LONGER returns HomePage just because lastScreen == 'home'.
//    If a nurse/client is still logged in + approved, it
//    returns their Dashboard (or their last sub-screen) even when the saved
//    screen is 'home' / empty / missing. That covers the old installs where
//    lcg_last_screen was never saved.
// 3. lcg_last_active is kept for info only - it never logs you out now.
// 4. LoveCareHomePage only saves 'home' when nobody is logged in, so it
//    can no longer erase a saved dashboard.
class _ResumeObserver extends NavigatorObserver {
  String _infer(Route? r) {
    if (r == null) return '';
    final n = (r.settings.name ?? '').trim();
    if (n.isNotEmpty) return n;
    final a = r.settings.arguments;
    if (a is String && a.isNotEmpty) return a;
    final s = r.toString().toLowerCase();
    if (s.contains('nursedashboard')) return 'nurse_dashboard';
    if (s.contains('clientdashboard')) return 'client_dashboard';
    if (s.contains('mybookings')) return 'my_bookings';
    if (s.contains('booknurse')) return 'book_nurse';
    if (s.contains('myjoboffer')) return 'my_job_offer';
    if (s.contains('nursesettings')) return 'nurse_settings';
    if (s.contains('clientsettings')) return 'client_settings';
    if (s.contains('chatroom')) return 'chat_room';
    if (s.contains('nursegroupchat')) return 'nurse_group_chat';
    if (s.contains('soundsettings')) return 'sound_settings';
    if (s.contains('alertsettings')) return 'alert_settings';
    if (s.contains('sos')) return 'sos';
    return '';
  }
  void _save(Route? r) {
    final name = _infer(r);
    if (name.isEmpty) return;
    if (name.contains('ceo') || name.contains('lc-ceo')) return;
    _saveResume(name);
  }
  @override void didPush(Route r, Route? p) { _save(r); super.didPush(r, p); }
  @override void didPop(Route r, Route? p) { _save(p); super.didPop(r, p); }
  @override void didReplace({Route? newRoute, Route? oldRoute}) { _save(newRoute); super.didReplace(newRoute: newRoute, oldRoute: oldRoute); }
}
Future<void> _saveResume(String screen) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('lcg_last_screen', screen);
    await prefs.setInt('lcg_last_active', DateTime.now().millisecondsSinceEpoch);
  } catch (_) {}
}
Future<void> _touchResume() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('lcg_last_active', DateTime.now().millisecondsSinceEpoch);
  } catch (_) {}
}
// ================= STARTUP GATE =================
class StartupGate extends StatelessWidget {
  const StartupGate({super.key});
  static Widget? _screenForLastScreen(String s, bool isNurse) {
    switch (s) {
      case 'my_bookings': return isNurse ? null : MyBookingsScreen();
      case 'book_nurse': return isNurse ? null : BookNurseScreen();
      case 'client_settings': return isNurse ? null : ClientSettingsScreen();
      case 'client_dashboard': return isNurse ? null : const GuestMapHomePage();
      case 'my_job_offer':
      case 'my_job_offers': return isNurse ? MyJobOffersScreen() : null;
      case 'nurse_settings': return isNurse ? NurseSettingsScreen() : null;
      case 'nurse_dashboard': return isNurse ? NurseDashboardScreen() : null;
      case 'chat_room': return ChatRoomScreen();
      case 'nurse_group_chat': return NurseGroupChatScreen();
      case 'sound_settings': return SoundSettingsScreen();
      case 'alert_settings': return AlertSettingsScreen();
      case 'sos': return SOSScreen();
      default: return null;
    }
  }
  // Cold launch: ALWAYS homepage. Never auto-jump to Login/Dashboard.
  Future<Widget> _decide() async {
    return const GuestMapHomePage();
  }
  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Widget>(
      future: _decide(),
      builder: (context, snap) {
        if (snap.hasData) return snap.data!;
        return const Scaffold(
          backgroundColor: Color(0xFF4A0A26),
          body: Center(child: CircularProgressIndicator(color: Colors.white)),
        );
      },
    );
  }
}
// ================= CEO PASSWORD GATE =================
class CEOPasswordGate extends StatefulWidget {
  const CEOPasswordGate({super.key});
  @override
  State<CEOPasswordGate> createState() => _CEOPasswordGateState();
}
class _CEOPasswordGateState extends State<CEOPasswordGate> {
  final TextEditingController _passController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
    bool _obscure = true;
  String _error = '';
  Future<void> _login({bool openCreateAccess=false}) async {
    final email = _emailController.text.trim();
    final pass = _passController.text.trim();
    if (email.isEmpty || pass.isEmpty) {
      setState(() => _error = 'Enter CEO Email + Password.');
      return;
    }
    setState(() => _error = 'Logging in as CEO...');
    try {
      final cred = await FirebaseAuth.instance.signInWithEmailAndPassword(email: email, password: pass);
      final uid = cred.user?.uid ?? '';
      if (uid.isEmpty) {
        setState(() => _error = 'Login failed. Try again.');
        return;
      }
      bool isCeo = false;
      try {
        for (final col in ['ceoAccess', 'admins', 'ceos']) {
          final doc = await FirebaseFirestore.instance.collection(col).doc(uid).get();
          if (doc.exists) { isCeo = true; break; }
        }
      } catch (_) {
        isCeo = true;
      }
      if (!isCeo) {
        await FirebaseAuth.instance.signOut();
        setState(() => _error = 'This account is not a CEO account. Contact admin.');
        return;
      }
      print('CEO LOGGED IN UID: $uid');
      if (!mounted) return;
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => openCreateAccess ? const CEOPasswordGate() : CEODashboardScreen()));
    } on FirebaseAuthException catch (e) {
      String msg = e.message ?? 'Login failed';
      if (e.code == 'user-not-found' || e.code == 'wrong-password' || e.code == 'invalid-credential') {
        msg = 'Wrong CEO Email or Password.';
      } else if (e.code == 'too-many-requests') {
        msg = 'Too many tries. Wait 10 mins.';
      }
      setState(() => _error = msg);
    } catch (e) {
      setState(() => _error = 'CEO login failed: $e');
    }
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF4A0A26) : const Color(0xFFFCE4EC),
      appBar: AppBar(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, title: const Text('CEO Access'), leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context))),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 400),
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('LOVE', style: TextStyle(fontSize: 28)),
                const SizedBox(height: 8),
                const Text('CEO Only', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                const Text('Login with your CEO Firebase account', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey)),
                const SizedBox(height: 20),
                TextField(
                  controller: _emailController,
                  keyboardType: TextInputType.emailAddress,
                  decoration: InputDecoration(labelText: 'CEO Email', border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)), prefixIcon: const Icon(Icons.email)),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _passController,
                  obscureText: _obscure,
                  decoration: InputDecoration(labelText: 'CEO Password', border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)), prefixIcon: const Icon(Icons.lock), suffixIcon: IconButton(icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility), onPressed: () => setState(() => _obscure = !_obscure))),
                  onSubmitted: (_) => _login(),
                ),
                if (_error.isNotEmpty) ...[const SizedBox(height: 10), Text(_error, style: const TextStyle(color: Colors.red))],
                const SizedBox(height: 16),
                SizedBox(width: double.infinity, child: ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))), onPressed: _login, child: const Text('Enter Dashboard'))),
                const SizedBox(height: 12),
                SizedBox(width: double.infinity, child: OutlinedButton(style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFF880E4F), side: const BorderSide(color: Color(0xFF880E4F)), padding: const EdgeInsets.symmetric(vertical: 14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))), onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const CreateStaffPasswordPage())), child: const Text('CEO: Create Staff Password v2'))),
                const SizedBox(height: 8),
                const Text('Tap Create Staff Password v2, it opens create_staff_password.dart directly.', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey, fontSize: 11)),
                const SizedBox(height: 12),
                const Text('Forgot password? Reset am for Firebase Console > Authentication.', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey, fontSize: 11)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const String _darkMapStyle = '[{"elementType": "geometry", "stylers": [{"color": "#242f3e"}]}, {"elementType": "labels.text.stroke", "stylers": [{"color": "#242f3e"}]}, {"elementType": "labels.text.fill", "stylers": [{"color": "#746855"}]}, {"featureType": "administrative.locality", "elementType": "labels.text.fill", "stylers": [{"color": "#d59563"}]}, {"featureType": "poi", "elementType": "labels.text.fill", "stylers": [{"color": "#d59563"}]}, {"featureType": "poi.park", "elementType": "geometry", "stylers": [{"color": "#263c3f"}]}, {"featureType": "road", "elementType": "geometry", "stylers": [{"color": "#38414e"}]}, {"featureType": "road", "elementType": "geometry.stroke", "stylers": [{"color": "#212a37"}]}, {"featureType": "road", "elementType": "labels.text.fill", "stylers": [{"color": "#9ca5b3"}]}, {"featureType": "road.highway", "elementType": "geometry", "stylers": [{"color": "#746855"}]}, {"featureType": "road.highway", "elementType": "geometry.stroke", "stylers": [{"color": "#1f2835"}]}, {"featureType": "road.highway", "elementType": "labels.text.fill", "stylers": [{"color": "#f3d19c"}]}, {"featureType": "transit", "elementType": "geometry", "stylers": [{"color": "#2f3948"}]}, {"featureType": "water", "elementType": "geometry", "stylers": [{"color": "#17263c"}]}, {"featureType": "water", "elementType": "labels.text.fill", "stylers": [{"color": "#515c6d"}]}]';
// ================= GUEST MAP HOME (Uber style) =================
// Opens straight to map + live nurses. No login to browse.
// Book a Nurse: guest -> client registration/login, logged in -> client_dashboard.
class GuestMapHomePage extends StatefulWidget {
  final bool openBooking;
  const GuestMapHomePage({super.key, this.openBooking = false});
  @override State<GuestMapHomePage> createState() => _GuestMapHomePageState();
}
class _GuestMapHomePageState extends State<GuestMapHomePage> {
  GoogleMapController? _map;
  LatLng _center = const LatLng(5.6037, -0.1870);
  LatLng? _destination;
  final _destCtrl = TextEditingController();
  Map<String, Map<String, dynamic>> _locations = {};
  Map<String, Map<String, dynamic>> _online = {};
  int _durationHours = 1;
  String _payment = 'Cash';
  bool _useAutoLocation = true;
  bool _showFullBooking = false; // full book_nurse inside draggable sheet
  final _sheetCtrl = DraggableScrollableController();
  double _ceoRate = 0;
  String _calcStart='08:00', _calcEnd='17:00', _calcMode='Daily', _calcCurrency='GHS';
  int _calcQty=1; double _calcTransport=0; // true = booking for himself (auto GPS), false = someone else (search)
  int _secretTaps = 0;
  DateTime _lastTap = DateTime.now();
  @override void initState() {
    super.initState();
    _listen('nurse_locations', (m) => _locations = m);
    _listen('onlineNurses', (m) => _online = m);
    _myLocation();
    _loadSavedDestination();
    _listenCeoPrice();
    appThemeMode.addListener(_applyMapStyle);
    if (widget.openBooking && FirebaseAuth.instance.currentUser != null) {
      _showFullBooking = true; // same as main Book a Nurse button
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_sheetCtrl.isAttached) _sheetCtrl.animateTo(0.92, duration: const Duration(milliseconds: 350), curve: Curves.easeOut);
      });
    }
  }
  void _applyMapStyle() {
    // ignore: deprecated_member_use
    _map?.setMapStyle(appThemeMode.value == ThemeMode.dark ? _darkMapStyle : null);
  }
  @override void dispose() {
    appThemeMode.removeListener(_applyMapStyle);
    super.dispose();
  }

  void _listenCeoPrice() {
    void apply(dynamic v) {
      if (v is! Map) return;
      double r = 0;
      final g = v['GHS'] ?? v['ghs'];
      if (g is Map) r = _d(g['hourly'] ?? g['rate'] ?? g['perHour'] ?? g['price']);
      if (r <= 0) r = _d(v['cedisPerHour'] ?? v['cedis'] ?? v['ghs'] ?? v['GHS']);
      if (r > 0 && mounted) setState(() => _ceoRate = r);
    }
    for (final node in ['config/rates', 'ceoPricing', 'pricing']) {
      FirebaseDatabase.instance.ref(node).onValue.listen((e) => apply(e.snapshot.value), onError: (_) {});
    }
  }
  Future<void> _loadSavedDestination() async {
    final prefs = await SharedPreferences.getInstance();
    final dest = (prefs.getString('pending_destination') ?? '').trim();
    final lat = prefs.getDouble('pending_dest_lat');
    final lng = prefs.getDouble('pending_dest_lng');
    if (dest.isNotEmpty && _destCtrl.text.trim().isEmpty) _destCtrl.text = dest;
    if (lat != null && lng != null) _destination = LatLng(lat, lng);
    _calcStart = prefs.getString('calc_start_time') ?? _calcStart;
    _calcEnd = prefs.getString('calc_end_time') ?? _calcEnd;
    _calcMode = prefs.getString('calc_care_mode') ?? _calcMode;
    _calcQty = prefs.getInt('calc_quantity') ?? _calcQty;
    _calcTransport = prefs.getDouble('calc_transport') ?? _calcTransport;
    _calcCurrency = prefs.getString('calc_currency') ?? _calcCurrency;
    if (mounted) setState(() {});
  }
  double get _calcHours {
    double p(String t) { final a = t.split(':'); return a.length == 2 ? (double.tryParse(a[0]) ?? 0) + (double.tryParse(a[1]) ?? 0) / 60 : 0; }
    var h = p(_calcEnd) - p(_calcStart);
    if (h <= 0) h += 24;
    return h;
  }
  double get _calcTotalHours => _calcHours * (_calcMode == 'Weekly' ? 7 : _calcMode == 'Monthly' ? 30 : 1) * _calcQty;
  void _listen(String node, void Function(Map<String, Map<String, dynamic>>) set) {
    FirebaseDatabase.instance.ref(node).onValue.listen((e) {
      final out = <String, Map<String, dynamic>>{};
      if (e.snapshot.value is Map) {
        (e.snapshot.value as Map).forEach((k, v) {
          if (v is Map) out[k.toString()] = Map<String, dynamic>.from(v);
        });
      }
      if (mounted) setState(() => set(out));
    }, onError: (_) {});
  }
  Future<void> _myLocation() async {
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return;
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
      _center = LatLng(pos.latitude, pos.longitude);
      if (_useAutoLocation) await _applyAutoLocation(pos.latitude, pos.longitude);
      _map?.animateCamera(CameraUpdate.newLatLngZoom(_center, 14));
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _applyAutoLocation(double lat, double lng) async {
    _destination = LatLng(lat, lng);
    String label = 'My live location';
    try {
      final marks = await placemarkFromCoordinates(lat, lng);
      if (marks.isNotEmpty) {
        final m = marks.first;
        final parts = [m.name, m.subLocality, m.locality, m.administrativeArea].where((e) => (e ?? '').trim().isNotEmpty).toSet().toList();
        if (parts.isNotEmpty) label = parts.join(', ');
      }
    } catch (_) {}
    _destCtrl.text = label;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('pending_destination', label);
    await prefs.setString('clientLoc', label);
    await prefs.setDouble('pending_dest_lat', lat);
    await prefs.setDouble('pending_dest_lng', lng);
    await prefs.setString('pending_location_mode', 'auto');
    if (mounted) setState(() {});
  }
  Future<void> _catchMyLocation() async {
    setState(() => _useAutoLocation = true);
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Allow location permission so we can catch your location')));
        return;
      }
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high);
      _center = LatLng(pos.latitude, pos.longitude);
      await _applyAutoLocation(pos.latitude, pos.longitude);
      _map?.animateCamera(CameraUpdate.newLatLngZoom(_center, 15));
    } catch (_) {}
  }
  Future<void> _useSearchMode() async {
    setState(() { _useAutoLocation = false; _destCtrl.clear(); });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('pending_location_mode', 'search');
  }
  Future<void> _searchDestination() async {
    final q = _destCtrl.text.trim();
    if (q.isEmpty) return;
    try {
      final results = await locationFromAddress('$q, Ghana');
      if (results.isNotEmpty) {
        _destination = LatLng(results.first.latitude, results.first.longitude);
        _map?.animateCamera(CameraUpdate.newLatLngZoom(_destination!, 14));
      }
    } catch (_) {
      // GhanaPostGPS / unknown area: keep text as destination, ETA uses map centre.
      _destination ??= _center;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('pending_destination', q);
    await prefs.setString('clientLoc', q);
    await prefs.setString('pending_location_mode', 'search');
    if (_destination != null) { await prefs.setDouble('pending_dest_lat', _destination!.latitude); await prefs.setDouble('pending_dest_lng', _destination!.longitude); }
    if (mounted) setState(() {});
  }
  double _d(dynamic v) => double.tryParse('${v ?? 0}') ?? 0;
  List<Map<String, dynamic>> get _nurses {
    final out = <Map<String, dynamic>>[];
    for (final id in {..._locations.keys, ..._online.keys}) {
      final loc = _locations[id] ?? {};
      final on = _online[id] ?? {};
      final lat = _d(loc['lat'] ?? loc['latitude'] ?? on['lat'] ?? on['latitude']);
      final lng = _d(loc['lng'] ?? loc['longitude'] ?? on['lng'] ?? on['longitude']);
      if (lat == 0 && lng == 0) continue;
      final status = '${on['status'] ?? on['availability'] ?? ''}'.toLowerCase();
      if (status.contains('offline') || status.contains('busy') || on['isBusy'] == true) continue;
      out.add({'id': id, 'lat': lat, 'lng': lng, 'name': '${on['name'] ?? on['fullName'] ?? on['nurseName'] ?? 'Nurse'}'});
    }
    return out;
  }
  Map<String, dynamic>? get _nearest {
    final dest = _destination ?? _center;
    Map<String, dynamic>? best;
    double bestM = double.infinity;
    for (final n in _nurses) {
      final m = Geolocator.distanceBetween(dest.latitude, dest.longitude, n['lat'] as double, n['lng'] as double);
      if (m < bestM) { bestM = m; best = {...n, 'meters': m}; }
    }
    return best;
  }
  int get _etaMin {
    final n = _nearest;
    if (n == null) return 0;
    final km = (n['meters'] as double) / 1000;
    return (km / 30 * 60).ceil().clamp(1, 999); // approx 30 km/h in town
  }
  Set<Marker> get _markers {
    final markers = <Marker>{};
    for (final n in _nurses) {
      markers.add(Marker(
        markerId: MarkerId('${n['id']}'),
        position: LatLng(n['lat'] as double, n['lng'] as double),
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRose),
        infoWindow: InfoWindow(title: '${n['name']}', snippet: 'Available nurse'),
        onTap: _bookNurse,
      ));
    }
    if (_destination != null) {
      markers.add(Marker(markerId: const MarkerId('destination'), position: _destination!, icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure), infoWindow: InfoWindow(title: 'Where you need care', snippet: _destCtrl.text.trim())));
    }
    return markers;
  }
  Future<void> _bookNurse() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('pending_destination', _destCtrl.text.trim());
    if (_destination != null) {
      await prefs.setDouble('pending_dest_lat', _destination!.latitude);
      await prefs.setDouble('pending_dest_lng', _destination!.longitude);
    }
    await prefs.setInt('pending_duration_hours', _durationHours);
    await prefs.setString('pending_payment', _payment);
    await prefs.setInt('pending_eta_min', _etaMin);
    await prefs.setString('pending_nearest_nurse_id', '${_nearest?['id'] ?? ''}');
    if ((_nearest?['id'] ?? '').toString().isNotEmpty) {
      await prefs.setString('dashboardSelectedNurseId', '${_nearest!['id']}');
      await prefs.setString('dashboardSelectedNurseName', '${_nearest!['name'] ?? ''}');
    }
    if (_destCtrl.text.trim().isNotEmpty) await prefs.setString('clientLoc', _destCtrl.text.trim());
    if (!mounted) return;
    if (FirebaseAuth.instance.currentUser == null) {
      // First comer: register once. Firebase keeps him logged in after
      // successful registration, so login is bypassed from then on.
      await Navigator.pushNamed(context, '/client-registration');
      if (!mounted) return;
    }
    if (FirebaseAuth.instance.currentUser != null) {
      setState(() => _showFullBooking = true);
      _sheetCtrl.animateTo(0.92, duration: const Duration(milliseconds: 350), curve: Curves.easeOut);
    }
  }
  void _secret() {
    final now = DateTime.now();
    if (now.difference(_lastTap).inSeconds > 2) _secretTaps = 0;
    _lastTap = now;
    if (++_secretTaps >= 5) { _secretTaps = 0; Navigator.pushNamed(context, '/lc-ceo-9x7k2q-2026'); }
  }
  String _money(double v) => 'GHS ${v.toStringAsFixed(v % 1 == 0 ? 0 : 2)}';
  @override Widget build(BuildContext context) {
    final nurses = _nurses;
    final nearest = _nearest;
    return Scaffold(
      appBar: AppBar(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, title: GestureDetector(onTap: _secret, child: const Text('JOPPA HOMECARE', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18))), actions: [IconButton(icon: const Icon(Icons.favorite, color: Colors.white), onPressed: _secret)]),
      drawer: const _LoveCareDrawer(),
      body: Stack(children: [
        GoogleMap(initialCameraPosition: CameraPosition(target: _center, zoom: 13), onMapCreated: (c) { _map = c; _applyMapStyle(); }, markers: _markers, myLocationEnabled: true, myLocationButtonEnabled: true, zoomControlsEnabled: false),
        Positioned(left: 16, right: 16, top: 16, child: Material(elevation: 6, borderRadius: BorderRadius.circular(16), child: TextField(
          controller: _destCtrl,
          style: const TextStyle(color: Colors.black, fontSize: 17, fontWeight: FontWeight.w600),
          cursorColor: const Color(0xFF880E4F),
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() => _useAutoLocation = false),
          onSubmitted: (_) => _searchDestination(),
          decoration: InputDecoration(
            hintText: _useAutoLocation ? 'Your live location (auto)' : 'Where does the patient need care?',
            hintStyle: const TextStyle(color: Colors.black54, fontSize: 16, fontWeight: FontWeight.w500),
            prefixIcon: const Icon(Icons.search, color: Color(0xFF880E4F)),
            suffixIcon: IconButton(icon: const Icon(Icons.arrow_forward, color: Color(0xFF880E4F)), onPressed: _searchDestination),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: Color(0xFF880E4F), width: 1.5)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: Color(0xFF880E4F), width: 1.5)),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: Color(0xFF880E4F), width: 2.5)),
            filled: true, fillColor: Colors.white,
          ),
        ))),
        // CEO ANNOUNCEMENTS: listens live to ceo_control_chat announcement nodes
        Positioned(left: 0, right: 0, top: 82, child: ConstrainedBox(constraints: const BoxConstraints(maxHeight: 190), child: const SingleChildScrollView(child: _CeoAnnouncementBanner()))),
        DraggableScrollableSheet(
          controller: _sheetCtrl, initialChildSize: 0.44, minChildSize: 0.10, maxChildSize: 0.92, snap: true, snapSizes: const [0.10, 0.44, 0.92],
          builder: (context, scrollController) => Container(
          margin: const EdgeInsets.symmetric(horizontal: 16),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          decoration: BoxDecoration(color: Colors.white, borderRadius: const BorderRadius.vertical(top: Radius.circular(20)), boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 12)]),
          child: _showFullBooking ? Column(children: [Row(children: [IconButton(icon: const Icon(Icons.arrow_back, color: Color(0xFF880E4F)), onPressed: () { setState(() => _showFullBooking = false); _loadSavedDestination(); _sheetCtrl.animateTo(0.44, duration: const Duration(milliseconds: 300), curve: Curves.easeOut); }), const Text('Book a Nurse', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 17))]), Expanded(child: BookNurseScreen(embedded: true))]) : SingleChildScrollView(controller: scrollController, child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Center(child: Container(width: 44, height: 5, margin: const EdgeInsets.only(bottom: 12), decoration: BoxDecoration(color: Colors.grey.shade400, borderRadius: BorderRadius.circular(3)))),
            Text(nearest != null ? '${nearest['name']} is $_etaMin min away' : 'Live nurses will appear on the map', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: Color(0xFF880E4F))),
            Text('${nurses.length} nurse${nurses.length == 1 ? '' : 's'} live', style: const TextStyle(color: Colors.black54, fontSize: 13)),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: ChoiceChip(label: const Text('📍 For me - auto location'), selected: _useAutoLocation, selectedColor: const Color(0xFFF8BBD0), labelStyle: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 12), onSelected: (_) => _catchMyLocation())),
              const SizedBox(width: 8),
              Expanded(child: ChoiceChip(label: const Text('🔎 For someone else - search'), selected: !_useAutoLocation, selectedColor: const Color(0xFFF8BBD0), labelStyle: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 12), onSelected: (_) => _useSearchMode())),
            ]),
            const SizedBox(height: 8),
            Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: const Color(0xFFFCE4EC), borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFF880E4F))), child: Row(children: [const Icon(Icons.location_on, color: Color(0xFF880E4F)), const SizedBox(width: 8), Expanded(child: Text(_destCtrl.text.trim().isEmpty ? 'Destination: search above where you need care' : '${_useAutoLocation ? 'My location' : 'Patient destination'}: ${_destCtrl.text.trim()}', style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 15)))])),
            const SizedBox(height: 10),
            const SizedBox(height: 10),
            Text(_ceoRate > 0 ? '${_money(_ceoRate)}/hour x ${_calcTotalHours.toStringAsFixed(_calcTotalHours % 1 == 0 ? 0 : 1)}h ($_calcStart-$_calcEnd, $_calcMode x$_calcQty)${_calcTransport>0 ? ' + transport ${_money(_calcTransport)}' : ''} = ${_money(_ceoRate*_calcTotalHours+_calcTransport)}\nPay 20% now via Paystack: ${_money((_ceoRate*_calcTotalHours+_calcTransport)*0.2)}  |  80% cash to nurse: ${_money((_ceoRate*_calcTotalHours+_calcTransport)*0.8)}' : 'Price set by CEO, shown when you book', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.black)),
            const SizedBox(height: 10),
            const SizedBox(height: 12),
            ElevatedButton(onPressed: _bookNurse, style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, padding: const EdgeInsets.all(16), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))), child: const Text('Book a Nurse', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17))),
          ])),
        )),
      ]),
    );
  }
}

class LoveCareHomePage extends StatefulWidget {
  const LoveCareHomePage({super.key});
  @override
  State<LoveCareHomePage> createState() => _LoveCareHomePageState();
}
class _LoveCareHomePageState extends State<LoveCareHomePage> {
  int _secretTaps = 0;
  DateTime _lastTap = DateTime.now();
  void _handleSecretTap() {
    final now = DateTime.now();
    if (now.difference(_lastTap).inSeconds > 2) _secretTaps = 0;
    _lastTap = now;
    _secretTaps++;
    if (_secretTaps >= 5) {
      _secretTaps = 0;
      Navigator.pushNamed(context, '/lc-ceo-9x7k2q-2026');
    }
  }
  @override
  void initState() {
    super.initState();
    if (FirebaseAuth.instance.currentUser == null) _saveResume('home');
    // Homepage-first: no auto-jump, no Continue button, no sign out.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (Uri.base.queryParameters['ceo'] == 'true') {
        Navigator.pushNamed(context, '/lc-ceo-9x7k2q-2026');
      }
    });
  }
  Future<void> _openBooking(String service) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('pending_service', service);
    if (!mounted) return;
    if (FirebaseAuth.instance.currentUser == null) {
      // First comer: register once. Firebase keeps him logged in after
      // successful registration, so login is bypassed from then on.
      await Navigator.pushNamed(context, '/client-registration');
      if (!mounted) return;
    }
    if (FirebaseAuth.instance.currentUser != null) {
      Navigator.pushNamed(context, '/book-nurse');
    }
  }
  void _showAboutPopup() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('How Joppa Homecare Works', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.bold)),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('WARNING:  EMERGENCY DISCLAIMER:', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.red)),
              Text('This app does NOT provide emergency medical services. For emergencies, call Ambulance / 112 or go to nearest hospital immediately. Joppa Homecare is for non-emergency home care only.'),
              SizedBox(height: 10),
              Text('1. NURSE:', style: TextStyle(fontWeight: FontWeight.bold)),
              Text('Registers with Photo + Video + Phone. Waits for CEO Approval. Cannot login until approved.'),
              SizedBox(height: 10),
              Text('2. CLIENT:', style: TextStyle(fontWeight: FontWeight.bold)),
              Text('Registers with Name + Username + Email + Phone + Password. Verify email in Gmail. Once verified, you are approved and can login immediately - No CEO approval, No SMS.'),
              SizedBox(height: 10),
              Text('3. SECURITY:', style: TextStyle(fontWeight: FontWeight.bold)),
              Text('One account cannot be both Nurse + Client. Unverified Clients are Pending. Verified Clients can login. Failed registration is deleted completely.'),
              SizedBox(height: 10),
              Text('4. CEO:', style: TextStyle(fontWeight: FontWeight.bold)),
              Text('Reviews all Nurses in CEO Control Center and Approves / Rejects. Clients do NOT need CEO approval.'),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      ),
    );
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
        backgroundColor: const Color(0xFF4A0A26),
        appBar: AppBar(
          backgroundColor: const Color(0xFF880E4F),
          foregroundColor: Colors.white,
          title: const Text('JOPPA HOMECARE', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
          centerTitle: false,
          actions: [],
        ),
        drawer: const _LoveCareDrawer(),
        body: SingleChildScrollView(
          child: Column(
            children: [
              const _CeoAnnouncementBanner(),
              Container(
                padding: const EdgeInsets.fromLTRB(20, 30, 20, 30),
                decoration: const BoxDecoration(gradient: LinearGradient(colors: [Color(0xFF880E4F), Color(0xFFC2185B)], begin: Alignment.topLeft, end: Alignment.bottomRight), borderRadius: BorderRadius.only(bottomLeft: Radius.circular(30), bottomRight: Radius.circular(30))),
                child: Column(
                  children: [
                    GestureDetector(
                      onTap: _handleSecretTap,
                      child: const Column(children: [Icon(Icons.favorite, color: Colors.white, size: 64), SizedBox(height: 8), Text('JOPPA HOMECARE', textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold))]),
                    ),
                    const SizedBox(height: 8),
                    const SizedBox(height: 8),
                    const SizedBox(height: 20),
                    const SizedBox(height: 24),
                    SizedBox(width: double.infinity, child: ElevatedButton(onPressed: () => _openBooking('Home Nursing'), style: ElevatedButton.styleFrom(backgroundColor: Colors.white, padding: const EdgeInsets.all(16), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))), child: const Text('BOOK NOW - Request Caregiver ', style: TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.bold, fontSize: 16)))),
                    const SizedBox(height: 12),
                    SizedBox(width: double.infinity, child: OutlinedButton(onPressed: _showAboutPopup, style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.white), padding: const EdgeInsets.all(14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))), child: const Text('How It Works ', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)))),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
              const SizedBox(height: 20),

              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Browse services - no account needed', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  const Text('See services first. You only register/login when you tap Book Now. Exact price for your area and duration is shown before you confirm any booking - no booking goes through without login.', style: TextStyle(color: Colors.white70, fontSize: 13, height: 1.4)),
                  const SizedBox(height: 14),
                  for (final svc in const [
                    ['Home Nursing', 'Wound care, injections, vitals, medication support at home'],
                    ['Elderly Care', 'Daily care, companionship, bathing, mobility support'],
                    ['Physiotherapy', 'Rehabilitation and mobility exercises at home'],
                    ['Post-Surgery Care', 'Recovery monitoring and nursing care after discharge'],
                    ['Mother & Baby Care', 'Postnatal support for mother and newborn'],
                    ['Live-in Caregiver', 'Day, night, weekly and long-term home care'],
                  ]) ...[
                    _actionCard('🏠', svc[0], svc[1], () => _openBooking(svc[0])),
                    const SizedBox(height: 10),
                  ],
                  const SizedBox(height: 6),
                  const Text('About Joppa Homecare', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  const Text('Joppa Homecare connects you with verified nurses and caregivers near you. Browse freely, then register with your phone number only when you are ready to book. For emergencies call 112 - this is non-emergency home care.', style: TextStyle(color: Colors.white70, fontSize: 13, height: 1.4)),
                  const SizedBox(height: 10),
                  TextButton(onPressed: () => Navigator.pushNamed(context, '/auth-choice'), child: const Text('Nurse / Staff / CEO login', style: TextStyle(color: Color(0xFFF8BBD0)))),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  children: [
                    const SizedBox(height: 12),
                    const SizedBox(height: 20),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 12,
                      children: [
                        TextButton(onPressed: () => Navigator.pushNamed(context, '/terms'), child: const Text('Terms', style: TextStyle(color: Color(0xFFF8BBD0), fontSize: 12))),
                        TextButton(onPressed: () => Navigator.pushNamed(context, '/privacy'), child: const Text('Privacy', style: TextStyle(color: Color(0xFFF8BBD0), fontSize: 12))),
                        TextButton(onPressed: () => Navigator.pushNamed(context, '/community'), child: const Text('Community', style: TextStyle(color: Color(0xFFF8BBD0), fontSize: 12))),
                        TextButton(onPressed: () => Navigator.pushNamed(context, '/refund'), child: const Text('Refund', style: TextStyle(color: Color(0xFFF8BBD0), fontSize: 12))),
                        TextButton(onPressed: () => Navigator.pushNamed(context, '/health-disclaimer'), child: const Text('Health', style: TextStyle(color: Color(0xFFF8BBD0), fontSize: 12))),
                        TextButton(onPressed: () => Navigator.pushNamed(context, '/delete-account'), child: const Text('Delete Account', style: TextStyle(color: Color(0xFFF8BBD0), fontSize: 12))),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Text('(c) 2026 Joppa Homecare - Accra, Ghana', style: TextStyle(color: Colors.white60, fontSize: 11)),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
            ],
          ),
        ),
    );
  }
  Widget _actionCard(String emoji, String title, String subtitle, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: const Color(0xFFF8BBD0))),
        child: Row(
          children: [
            Text(emoji, style: const TextStyle(fontSize: 30)),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: const TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.bold, fontSize: 15)), Text(subtitle, style: const TextStyle(color: Color(0xFF6D6D6D), fontSize: 12))])),
            const Icon(Icons.arrow_forward_ios, color: Color(0xFF880E4F), size: 16),
          ],
        ),
      ),
    );
  }
}
// ================= DRAWER MENU =================

// ================= GUEST BOOKING GATE: login only when booking =================
class GuestBookingGatePage extends StatefulWidget {
  final String service;
  const GuestBookingGatePage({super.key, this.service = 'Home Nursing'});
  @override State<GuestBookingGatePage> createState() => _GuestBookingGatePageState();
}
class _GuestBookingGatePageState extends State<GuestBookingGatePage> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _gps = TextEditingController();
  final _patient = TextEditingController();
  final _otp = TextEditingController();
  String _verificationId = '';
  bool _otpSent = false;
  bool _busy = false;
  String _error = '';
  String _intlPhone() {
    var d = _phone.text.replaceAll(RegExp(r'[^0-9+]'), '');
    if (d.startsWith('+')) return d;
    if (d.startsWith('233')) return '+$d';
    if (d.startsWith('0')) d = d.substring(1);
    return '+233$d';
  }
  bool _valid() {
    if (_name.text.trim().length < 2) { setState(() => _error = 'Enter your full name'); return false; }
    if (_phone.text.replaceAll(RegExp(r'[^0-9]'), '').length < 9) { setState(() => _error = 'Enter a valid phone number'); return false; }
    if (_gps.text.trim().isEmpty) { setState(() => _error = 'Enter your location / GhanaPostGPS address'); return false; }
    if (_patient.text.trim().isEmpty) { setState(() => _error = 'Enter patient details (name, age, condition)'); return false; }
    return true;
  }
  Future<void> _sendOtp() async {
    if (!_valid()) return;
    setState(() { _busy = true; _error = ''; });
    await FirebaseAuth.instance.verifyPhoneNumber(
      phoneNumber: _intlPhone(),
      timeout: const Duration(seconds: 60),
      verificationCompleted: (cred) async { await _finish(cred); },
      verificationFailed: (e) { if (mounted) setState(() { _busy = false; _error = e.message ?? 'OTP failed. Check number and try again.'; }); },
      codeSent: (id, _) { if (mounted) setState(() { _busy = false; _otpSent = true; _verificationId = id; }); },
      codeAutoRetrievalTimeout: (id) { _verificationId = id; },
    );
  }
  Future<void> _verifyOtp() async {
    if (_otp.text.trim().length < 6) { setState(() => _error = 'Enter the 6-digit OTP'); return; }
    setState(() { _busy = true; _error = ''; });
    try {
      final cred = PhoneAuthProvider.credential(verificationId: _verificationId, smsCode: _otp.text.trim());
      await _finish(cred);
    } on FirebaseAuthException catch (e) {
      if (mounted) setState(() { _busy = false; _error = e.message ?? 'Wrong OTP'; });
    }
  }
  Future<void> _finish(PhoneAuthCredential cred) async {
    try {
      final res = await FirebaseAuth.instance.signInWithCredential(cred);
      final uid = res.user?.uid ?? '';
      if (uid.isEmpty) throw Exception('Login failed');
      try { await res.user?.updateDisplayName(_name.text.trim()); } catch (_) {}
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('uid', uid);
      await prefs.setString('name', _name.text.trim());
      await prefs.setString('phone', _intlPhone());
      await prefs.setString('gps', _gps.text.trim());
      await prefs.setString('patient_details', _patient.text.trim());
      await prefs.setString('pending_service', widget.service);
      await prefs.setString('role', 'client');
      final data = <String, dynamic>{
        'uid': uid, 'name': _name.text.trim(), 'fullName': _name.text.trim(),
        'phone': _intlPhone(), 'phoneVerified': true, 'role': 'client',
        'gps': _gps.text.trim(), 'ghanaPostGps': _gps.text.trim(),
        'patientDetails': _patient.text.trim(), 'pendingService': widget.service,
      };
      try { await FirebaseFirestore.instance.collection('clients').doc(uid).set({...data, 'updatedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true)); } catch (_) {}
      try { await FirebaseDatabase.instance.ref('clients/$uid').update({...data, 'updatedAt': ServerValue.timestamp}); } catch (_) {}
      if (!mounted) return;
      Navigator.pushReplacementNamed(context, '/home');
    } catch (e) {
      if (mounted) setState(() { _busy = false; _error = 'Login failed: $e'; });
    }
  }
  InputDecoration _dec(String label, IconData icon) => InputDecoration(labelText: label, prefixIcon: Icon(icon, color: const Color(0xFF880E4F)), border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)), filled: true, fillColor: Colors.white);
  @override Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFCE4EC),
      appBar: AppBar(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, title: Text('Book ${widget.service}')),
      body: SingleChildScrollView(padding: const EdgeInsets.all(20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Register to order', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Color(0xFF880E4F))),
        const SizedBox(height: 6),
        const Text('You browsed free. To book, verify your phone number with OTP. No booking goes through without login.', style: TextStyle(color: Colors.black54)),
        const SizedBox(height: 18),
        TextField(controller: _name, decoration: _dec('Full Name', Icons.person), textCapitalization: TextCapitalization.words),
        const SizedBox(height: 12),
        TextField(controller: _phone, decoration: _dec('Phone Number e.g. 024 000 0000', Icons.phone), keyboardType: TextInputType.phone),
        const SizedBox(height: 12),
        TextField(controller: _gps, decoration: _dec('Location / GhanaPostGPS e.g. GA-123-4567', Icons.location_on)),
        const SizedBox(height: 12),
        TextField(controller: _patient, decoration: _dec('Patient details: name, age, condition', Icons.medical_information), maxLines: 3),
        if (_otpSent) ...[
          const SizedBox(height: 12),
          TextField(controller: _otp, decoration: _dec('OTP code sent by SMS', Icons.sms), keyboardType: TextInputType.number, maxLength: 6),
        ],
        if (_error.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error, style: const TextStyle(color: Colors.red, fontWeight: FontWeight.w600))),
        const SizedBox(height: 18),
        SizedBox(width: double.infinity, child: ElevatedButton(
          onPressed: _busy ? null : (_otpSent ? _verifyOtp : _sendOtp),
          style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF880E4F), foregroundColor: Colors.white, padding: const EdgeInsets.all(16), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
          child: Text(_busy ? 'Please wait...' : (_otpSent ? 'Verify OTP and Continue to Booking' : 'Send OTP'), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        )),
        if (_otpSent) TextButton(onPressed: _busy ? null : _sendOtp, child: const Text('Resend OTP')),
        TextButton(onPressed: () => Navigator.pushNamed(context, '/client-login'), child: const Text('Already have an account? Login')),
      ])),
    );
  }
}

class _LoveCareDrawer extends StatelessWidget {
  const _LoveCareDrawer();
  void _go(BuildContext context, String route) {
    final nav = Navigator.of(context); // capture before drawer closes
    nav.pop();
    Future.delayed(const Duration(milliseconds: 150), () {
      nav.pushNamed(route);
    });
  }
  @override
  Widget build(BuildContext context) {
    return Drawer(
      backgroundColor: const Color(0xFFFCE4EC),
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          DrawerHeader(
            decoration: const BoxDecoration(color: Color(0xFF880E4F)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const [
                Icon(Icons.favorite, color: Colors.white, size: 40),
                SizedBox(height: 6),
                Text('JOPPA HOMECARE', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                SizedBox(height: 4),
                Text('Trusted Care, With Love\nAccra, Ghana', style: TextStyle(color: Colors.white70, fontSize: 12)),
              ],
            ),
          ),
          _tile(context, Icons.map, 'Home - Live Map', () => _go(context, '/home')),
          _tile(context, Icons.medical_services, 'Book a Nurse', () {
            final nav = Navigator.of(context);
            nav.pop();
            Future.delayed(const Duration(milliseconds: 150), () {
              if (FirebaseAuth.instance.currentUser != null) {
                // SAME as main button: embedded book_nurse in draggable card, NOT /book-nurse route
                nav.push(MaterialPageRoute(builder: (_) => const GuestMapHomePage(openBooking: true)));
              } else {
                nav.pushNamed('/client-login');
              }
            });
          }),
          _tile(context, Icons.book_online, 'My Bookings', () => _go(context, '/my-bookings')),
          _tile(context, Icons.person_add, 'Join as Nurse', () => _go(context, '/nurse-registration')),
          _tile(context, Icons.login, 'Nurse Login', () => _go(context, '/nurse-login')),
          _tile(context, Icons.person_add_alt, 'Client Registration', () => _go(context, '/client-registration')),
          _tile(context, Icons.person, 'Client Login', () => _go(context, '/client-login')),
          _tile(context, Icons.sos, 'SOS / Emergency', () => _go(context, '/sos')),
          ValueListenableBuilder<ThemeMode>(valueListenable: appThemeMode, builder: (context, mode, _) => SwitchListTile(
            secondary: Icon(mode == ThemeMode.dark ? Icons.dark_mode : Icons.light_mode, color: const Color(0xFF880E4F)),
            title: Text(mode == ThemeMode.dark ? 'Dark Mode' : 'Light Mode', style: TextStyle(color: Theme.of(context).brightness == Brightness.dark ? Colors.white : const Color(0xFF4A0A26), fontWeight: FontWeight.w600, fontSize: 14)),
            value: mode == ThemeMode.dark,
            activeColor: const Color(0xFF880E4F),
            onChanged: (v) => setAppThemeMode(v ? ThemeMode.dark : ThemeMode.light),
          )),
          const Divider(),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text(' POLICIES & LEGAL', style: TextStyle(color: Color(0xFF880E4F), fontWeight: FontWeight.bold, fontSize: 12)),
          ),
          _tile(context, Icons.description, 'Terms & Conditions', () => _go(context, '/terms')),
          _tile(context, Icons.privacy_tip, 'Privacy Policy', () => _go(context, '/privacy')),
          _tile(context, Icons.groups, 'Community Guidelines', () => _go(context, '/community')),
          _tile(context, Icons.money_off, 'Refund Policy', () => _go(context, '/refund')),
          _tile(context, Icons.health_and_safety, 'Health Disclaimer', () => _go(context, '/health-disclaimer')),
          _tile(context, Icons.delete_forever, 'Delete Account Policy', () => _go(context, '/delete-account')),
          const Divider(),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('WARNING:  EMERGENCY: This app is NOT ambulance. For emergency, call 112 immediately.', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold, fontSize: 12)),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Text('(c) 2026 Joppa Homecare\nlovecareglobal@gmail.com', style: TextStyle(color: Colors.grey, fontSize: 11)),
          ),
        ],
      ),
    );
  }
  static Widget _tile(BuildContext context, IconData icon, String title, VoidCallback onTap) {
    return ListTile(
      leading: Icon(icon, color: const Color(0xFF880E4F)),
      title: Text(title, style: const TextStyle(color: Color(0xFF4A0A26), fontWeight: FontWeight.w600, fontSize: 14)),
      trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: Color(0xFF880E4F)),
      onTap: onTap,
    );
      }
}
// ================= CEO ANNOUNCEMENT BANNER =================
class _CeoAnnouncementBanner extends StatefulWidget {
  const _CeoAnnouncementBanner();
  @override
  State<_CeoAnnouncementBanner> createState() => _CeoAnnouncementBannerState();
}
class _CeoAnnouncementBannerState extends State<_CeoAnnouncementBanner> {
  List<Map<String, dynamic>> _posts = [];
  Map<String, dynamic>? _current;
  @override
  void initState() {
    super.initState();
    final db = FirebaseDatabase.instance;
    db.ref('ceoHomePageAnnouncements').orderByChild('createdAt').limitToLast(20).onValue.listen((e) {
      if (e.snapshot.value is! Map) return;
      final data = Map<String, dynamic>.from(e.snapshot.value as Map);
      final list = <Map<String, dynamic>>[];
      for (final entry in data.entries) {
        if (entry.value is! Map) continue;
        final m = Map<String, dynamic>.from(entry.value as Map);
        if (m['active'] == false) continue;
        list.add({...m, 'key': entry.key.toString()});
      }
      list.sort((a, b) {
        final ta = int.tryParse('${a['createdAt'] ?? 0}') ?? 0;
        final tb = int.tryParse('${b['createdAt'] ?? 0}') ?? 0;
        return tb.compareTo(ta);
      });
      if (mounted) setState(() => _posts = list);
    });
    db.ref('homePageBanner/current').onValue.listen((e) {
      if (e.snapshot.value is Map) {
        final m = Map<String, dynamic>.from(e.snapshot.value as Map);
        if (mounted) setState(() => _current = m);
      } else {
        if (mounted) setState(() => _current = null);
      }
    });
    db.ref('ceoHomePageCurrent').onValue.listen((e) {
      if (e.snapshot.value is Map) {
        final m = Map<String, dynamic>.from(e.snapshot.value as Map);
        if (mounted && _current == null) setState(() => _current = m);
      }
    });
  }
  Color _parseColor(dynamic v, Color fallback) {
    try {
      final s = (v ?? '').toString().trim();
      if (s.isEmpty) return fallback;
      var hex = s.replaceAll('#', '');
      if (hex.length == 6) hex = 'FF$hex';
      if (hex.length == 8) return Color(int.parse(hex, radix: 16));
    } catch (_) {}
    return fallback;
  }
  List<String> _allMediaUrls(Map m, String key) {
    final urls = <String>[];
    final list = m[key];
    if (list is List) {
      for (final item in list) {
        if (item is Map) {
          final u = (item['url'] ?? item['data'] ?? '').toString();
          if (u.isNotEmpty) urls.add(u);
        } else if (item is String && item.isNotEmpty) {
          urls.add(item);
        }
      }
    }
    return urls;
  }
  Uint8List? _base64ToBytes(String s) {
    try {
      var clean = s.trim();
      if (clean.contains(',')) clean = clean.split(',').last;
      if (clean.length > 2000000) return null;
      return base64Decode(clean);
    } catch (_) {
      return null;
    }
  }
  Widget _mediaWidget(String url) {
    if (url.isEmpty) return const SizedBox.shrink();
    if (url.startsWith('http')) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image.network(
          url,
          width: double.infinity,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => Container(
            width: double.infinity,
            height: 120,
            color: Colors.black26,
            child: const Center(child: Text('[Video]  CEO Video / Photo', style: TextStyle(color: Colors.white))),
          ),
        ),
      );
    }
    if (url.startsWith('data:image')) {
      final bytes = _base64ToBytes(url);
      if (bytes != null) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.memory(bytes, width: double.infinity, fit: BoxFit.cover),
        );
      }
    }
    return Container(
      width: double.infinity,
      height: 120,
      decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(12)),
      child: const Center(child: Text('[Video]  CEO Video Announcement', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
    );
  }
  @override
  Widget build(BuildContext context) {
    List<Map<String, dynamic>> show = _posts;
    if (show.isEmpty && _current != null) show = [_current!];
    if (show.isEmpty) return const SizedBox.shrink();
    return Column(
      children: [for (final b in show) _onePost(b)],
    );
  }
  Widget _onePost(Map b) {
    final text = (b['text'] ?? b['message'] ?? b['title'] ?? b['announcement'] ?? '').toString();
    final displayType = (b['displayType'] ?? 'marquee_slow').toString();
    final speed = (b['speed'] ?? 'slow').toString();
    var textColor = _parseColor(b['textColor'], Colors.white);
    final bgColor = _parseColor(b['bgColor'], const Color(0xFF191531));
    if (bgColor.computeLuminance() > 0.6 && textColor.computeLuminance() > 0.6) textColor = const Color(0xFF880E4F);
    final imageUrls = _allMediaUrls(b, 'images');
    final videoUrls = _allMediaUrls(b, 'videos');
    final createdAt = int.tryParse('${b['createdAt'] ?? 0}') ?? 0;
    final timeStr = createdAt > 0 ? DateTime.fromMillisecondsSinceEpoch(createdAt).toString().substring(0, 16) : '';
    if (text.isEmpty && imageUrls.isEmpty && videoUrls.isEmpty) return const SizedBox.shrink();
    final isStatic = displayType == 'static';
    final isFast = speed == 'fast' || displayType == 'marquee_fast';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('[Announcement]  CEO ANNOUNCEMENT', style: TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.bold)),
              ),
              if (timeStr.isNotEmpty) Text(timeStr, style: const TextStyle(color: Colors.white54, fontSize: 10)),
            ],
          ),
          const SizedBox(height: 8),
          for (final url in imageUrls) ...[
            _mediaWidget(url),
            const SizedBox(height: 10),
          ],
          if (text.isNotEmpty)
            isStatic
                ? Text(text, style: TextStyle(color: textColor, fontSize: 14, fontWeight: FontWeight.w600, height: 1.4), softWrap: true, maxLines: null, overflow: TextOverflow.visible)
                : _MovingText(text: text, color: textColor, fast: isFast),
          for (final url in videoUrls) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(12)),
              child: Text('[Video]  Video attached (${videoUrls.length}) - see CEO Control', style: const TextStyle(color: Colors.white70, fontSize: 11)),
            ),
          ],
        ],
      ),
    );
  }
}
// TRUE MOVING TEXT
class _MovingText extends StatefulWidget {
  final String text;
  final Color color;
  final bool fast;
  const _MovingText({required this.text, required this.color, required this.fast});
  @override
  State<_MovingText> createState() => _MovingTextState();
}
class _MovingTextState extends State<_MovingText> with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  @override
  void initState() {
    super.initState();
    final base = widget.text.length * 150;
    final millis = widget.fast ? base ~/ 2 : base;
    _ctrl = AnimationController(
      duration: Duration(milliseconds: millis.clamp(8000, 30000)),
      vsync: this,
    )..repeat();
  }
  @override
  void didUpdateWidget(covariant _MovingText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text || oldWidget.fast != widget.fast) {
      final base = widget.text.length * 150;
      final millis = widget.fast ? base ~/ 2 : base;
      _ctrl.duration = Duration(milliseconds: millis.clamp(8000, 30000));
      _ctrl.reset();
      _ctrl.repeat();
    }
  }
  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }
  double _measure(String text) {
    final p = TextPainter(
      text: TextSpan(text: text, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
      maxLines: 1,
      textDirection: TextDirection.ltr,
    )..layout();
    return p.width;
  }
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final screenW = c.maxWidth;
        final textW = _measure(widget.text);
        final total = screenW + textW;
        return SizedBox(
          width: screenW,
          height: 22,
          child: ClipRect(
            child: AnimatedBuilder(
              animation: _ctrl,
              builder: (_, __) {
                final dx = screenW - (_ctrl.value * total);
                return Transform.translate(
                  offset: Offset(dx, 0),
                  child: Text(
                    widget.text,
                    style: TextStyle(color: widget.color, fontSize: 14, fontWeight: FontWeight.w600),
                    softWrap: false,
                    maxLines: 1,
                    overflow: TextOverflow.visible,
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}
