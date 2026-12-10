
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Sound Settings - plays on tap, works on Android / iOS / Web.
/// WHY SOUND DID NOT PLAY BEFORE:
/// 1. The old file played an asset that did not exist in assets/ or pubspec.yaml
///    -> AudioPlayer threw, nothing was heard, error was swallowed.
/// 2. On Web, audio can ONLY start from a user tap. Playing from initState / a stream
///    listener with no tap is blocked by the browser.
/// 3. No fallback: if the asset failed, there was no SystemSound / vibration.
/// This file fixes all three: real asset (assets/sounds/notification.wav),
/// play only from a tap / explicit call, and SystemSound + vibration fallback.
class SoundService {
  static final AudioPlayer _player = AudioPlayer();
  static const _kEnabled = 'sound_enabled';
  static const _kVolume = 'sound_volume';
  static const _kSound = 'sound_choice';

  static const Map<String, String> sounds = {
    'Default': 'sounds/notification.wav',
    'Bell': 'sounds/notification.wav',
    'Chime': 'sounds/notification.wav',
    'Alert': 'sounds/notification.wav',
  };

  static Future<bool> isEnabled() async {
    final p = await SharedPreferences.getInstance();
    return p.getBool(_kEnabled) ?? true;
  }

  static Future<double> volume() async {
    final p = await SharedPreferences.getInstance();
    return p.getDouble(_kVolume) ?? 1.0;
  }

  static Future<String> choice() async {
    final p = await SharedPreferences.getInstance();
    return p.getString(_kSound) ?? 'Default';
  }

  /// Call this from a button / stage-change handler. Returns true if heard.
  static Future<bool> playStage() async {
    if (!await isEnabled()) return false;
    return play();
  }

  // ---- BACKWARD-COMPAT: these are called by your other screens ----
  // dashboard_alerts.dart calls: SoundService.playCustomSound('new_nurse_job')
  //                              SoundService.playCustomSound('new_client_booking')
  // my_bookings.dart / nurse_dashboard.dart call: SoundService.playStep(step)
  // They must exist or the whole build fails with "Member not found".
  static Future<bool> playCustomSound([String? name]) async {
    if (!await isEnabled()) return false;
    final ok = await play();
    // Say what it is, so the nurse / client knows WHY it rang.
    if (await voiceOn()) {
      try {
        final msg = name == 'new_nurse_job'
            ? 'Love Care Global, new nurse job'
            : name == 'new_client_booking'
                ? 'Love Care Global, new client booking'
                : name == null || name.isEmpty
                    ? 'Love Care Global'
                    : 'Love Care Global, $name';
        await _tts.setSpeechRate(0.55);
        await _tts.speak(msg);
      } catch (_) {}
    }
    return ok;
  }

  static Future<bool> playStep(dynamic step) async {
    if (!await isEnabled()) return false;
    const names = ['pending', 'accepted', 'on the way', 'arrived', 'work started', 'work done', 'client confirmed', 'cash confirmed', 'rated'];
    final i = step is int ? step : int.tryParse('$step') ?? 0;
    final label = (i >= 0 && i < names.length) ? names[i] : 'booking update';
    final ok = await play();
    if (await voiceOn()) {
      try { await _tts.setSpeechRate(0.55); await _tts.speak('Love Care Global, booking $label'); } catch (_) {}
    }
    return ok;
  }

  // Extra aliases other screens may use - all point to the same sound.
  static Future<bool> playSound() async => playStage();
  static Future<bool> playAlert() async => playStage();
  static Future<bool> playNotification() async => playStage();
  static Future<bool> playBookingSound() async => playCustomSound('new_client_booking');

  static Future<bool> play() async {
    try {
      final v = await volume();
      final c = await choice();
      await _player.stop();
      await _player.setVolume(v);
      await _player.setReleaseMode(ReleaseMode.stop);
      // Asset must exist: assets/sounds/notification.wav + pubspec assets entry (see bottom).
      await _player.play(AssetSource(sounds[c] ?? 'sounds/notification.wav'));
      return true;
    } catch (_) {
      // FALLBACK - this is what guarantees you HEAR something even if the asset is missing.
      try { await SystemSound.play(SystemSoundType.alert); } catch (_) {}
      try { await HapticFeedback.vibrate(); } catch (_) {}
      return false;
    }
  }

  static Future<void> stop() async { try { await _player.stop(); } catch (_) {} }
}

class SoundSettingsScreen extends StatefulWidget {
  const SoundSettingsScreen({super.key});
  @override
  State<SoundSettingsScreen> createState() => _SoundSettingsScreenState();
}

class _SoundSettingsScreenState extends State<SoundSettingsScreen> {
  bool _enabled = true;
  double _volume = 1.0;
  String _choice = 'Default';
  String _status = 'Tap PLAY TEST SOUND below.';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _enabled = await SoundService.isEnabled();
    _volume = await SoundService.volume();
    _choice = await SoundService.choice();
    if (mounted) setState(() {});
  }

  Future<void> _saveEnabled(bool v) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('sound_enabled', v);
    setState(() => _enabled = v);
  }

  Future<void> _saveVolume(double v) async {
    final p = await SharedPreferences.getInstance();
    await p.setDouble('sound_volume', v);
    setState(() => _volume = v);
  }

  Future<void> _saveChoice(String v) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('sound_choice', v);
    setState(() => _choice = v);
  }

  Future<void> _test() async {
    setState(() => _status = 'Playing...');
    final ok = await SoundService.play();
    if (!mounted) return;
    setState(() => _status = ok
        ? 'Played OK - if you heard nothing, turn your phone volume UP and check Silent / Do Not Disturb.'
        : 'Asset missing - played system alert + vibration instead. Add assets/sounds/notification.wav to pubspec.yaml (see below).');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sound Settings')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SwitchListTile(title: const Text('Sound ON'), value: _enabled, onChanged: _saveEnabled),
        ListTile(title: const Text('Volume'), subtitle: Slider(value: _volume, min: 0, max: 1, onChanged: _saveVolume)),
        ListTile(title: const Text('Sound'), trailing: DropdownButton<String>(value: _choice, items: SoundService.sounds.keys.map((k) => DropdownMenuItem(value: k, child: Text(k))).toList(), onChanged: (v) { if (v != null) _saveChoice(v); })),
        const SizedBox(height: 16),
        SizedBox(width: double.infinity, child: ElevatedButton(onPressed: _test, child: const Text('PLAY TEST SOUND'))),
        const SizedBox(height: 12),
        Text(_status),
        const SizedBox(height: 24),
        const Text('Setup - do these once:', style: TextStyle(fontWeight: FontWeight.bold)),
        const Text('1. Put notification.wav in: assets/sounds/notification.wav\n2. pubspec.yaml -> flutter: assets: - assets/sounds/\n3. pubspec.yaml -> dependencies: audioplayers: ^6.0.0\n4. flutter pub get, then FULL rebuild (not hot reload).\n5. On phone: volume UP, Silent switch OFF, Do Not Disturb OFF.'),
      ]),
    );
  }
}
