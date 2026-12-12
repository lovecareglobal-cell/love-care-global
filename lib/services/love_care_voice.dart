import 'package:flutter_tts/flutter_tts.dart';

// MISSING FILE - makes the phone SAY "Love Care Global" instead of just a bell.
// No mp3 needed. The phone itself speaks it, on Android + iOS.
// Used by push_service.dart + sound_settings.dart on every booking step.

class LoveCareVoice {
  static final FlutterTts _tts = FlutterTts();
  static bool _ready = false;

  static Future<void> _init() async {
    if (_ready) return;
    try {
      await _tts.setLanguage('en-US');
      await _tts.setSpeechRate(0.9);
      await _tts.setVolume(1.0);
      await _tts.setPitch(1.0);
      await _tts.awaitSpeakCompletion(true);
      _ready = true;
    } catch (_) {}
  }

  // The sound you asked for
  static Future<void> speak() async => speakText('Love Care Global');

  static Future<void> speakStep(String stepLabel) async {
    await speakText('Love Care Global. $stepLabel');
  }

  static Future<void> speakText(String text) async {
    try {
      await _init();
      await _tts.stop();
      await _tts.speak(text);
    } catch (_) {}
  }

  static Future<void> stop() async {
    try { await _tts.stop(); } catch (_) {}
  }
}
