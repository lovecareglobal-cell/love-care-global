
import 'dart:io';
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SoundService {
  static final AudioPlayer _player = AudioPlayer();
  static final FlutterTts _tts = FlutterTts();
  static const _kEnabled = 'sound_enabled';
  static const _kVolume = 'sound_volume';
  static const _kSound = 'sound_choice';
  static const _kCustomPath = 'sound_custom_path';
  static const _kCustomName = 'sound_custom_name';
  static const _kVoice = 'sound_voice';

  static const Map<String, String> sounds = {
    'Default': 'sounds/notification.wav',
    'Bell': 'sounds/notification.wav',
    'Chime': 'sounds/notification.wav',
    'Alert': 'sounds/notification.wav',
    'My Song': 'CUSTOM',
  };

  static Future<bool> isEnabled() async => (await SharedPreferences.getInstance()).getBool(_kEnabled) ?? true;
  static Future<double> volume() async => (await SharedPreferences.getInstance()).getDouble(_kVolume) ?? 1.0;
  static Future<String> choice() async => (await SharedPreferences.getInstance()).getString(_kSound) ?? 'Default';
  static Future<String> customPath() async => (await SharedPreferences.getInstance()).getString(_kCustomPath) ?? '';
  static Future<String> customName() async => (await SharedPreferences.getInstance()).getString(_kCustomName) ?? '';
  static Future<bool> voiceOn() async => (await SharedPreferences.getInstance()).getBool(_kVoice) ?? true;

  static Future<bool> playStage() async {
    if (!await isEnabled()) return false;
    return play();
  }

  static Future<bool> play() async {
    try {
      final v = await volume();
      final c = await choice();
      final voice = await voiceOn();
      await _player.stop();
      await _player.setVolume(v);
      await _player.setReleaseMode(ReleaseMode.stop);
      if (c == 'My Song') {
        final path = await customPath();
        if (path.isNotEmpty && File(path).existsSync()) {
          await _player.play(DeviceFileSource(path));
        } else {
          await _player.play(AssetSource('sounds/notification.wav'));
        }
      } else {
        await _player.play(AssetSource(sounds[c] ?? 'sounds/notification.wav'));
      }
      if (voice) {
        try {
          await _tts.setVolume(v);
          await _tts.setSpeechRate(0.55);
          await _tts.setPitch(1.0);
          await _tts.speak('Love Care Global');
          await Future.delayed(const Duration(milliseconds: 1800));
          await _tts.speak('Love Care Global');
        } catch (_) {}
      }
      return true;
    } catch (_) {
      try { await SystemSound.play(SystemSoundType.alert); } catch (_) {}
      try { await HapticFeedback.vibrate(); } catch (_) {}
      return false;
    }
  }

  // BACKWARD-COMPAT: dashboard_alerts.dart -> playCustomSound, my_bookings / nurse_dashboard -> playStep
  static Future<bool> playCustomSound([String? name]) async {
    if (!await isEnabled()) return false;
    final ok = await play();
    if (await SoundService.voiceOn()) {
      try {
        final msg = name == 'new_nurse_job' ? 'Love Care Global, new nurse job' : name == 'new_client_booking' ? 'Love Care Global, new client booking' : name == null || name.isEmpty ? 'Love Care Global' : 'Love Care Global, $name';
        await SoundService._tts.setSpeechRate(0.55);
        await SoundService._tts.speak(msg);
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
    if (await SoundService.voiceOn()) {
      try { await SoundService._tts.setSpeechRate(0.55); await SoundService._tts.speak('Love Care Global, booking $label'); } catch (_) {}
    }
    return ok;
  }

  static Future<bool> playSound() async => playStage();
  static Future<bool> playAlert() async => playStage();
  static Future<bool> playNotification() async => playStage();
  static Future<bool> playBookingSound() async => playCustomSound('new_client_booking');

  static Future<String> pickOwnSong() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.audio, allowMultiple: false, withData: true);
    if (result == null || result.files.isEmpty) return '';
    final file = result.files.first;
    final name = file.name;
    try {
      final dir = await getApplicationSupportDirectory();
      final saved = File('${dir.path}/my_song_${DateTime.now().millisecondsSinceEpoch}_$name');
      if (file.path != null) { await File(file.path!).copy(saved.path); }
      else if (file.bytes != null) { await saved.writeAsBytes(file.bytes as Uint8List); }
      else { return ''; }
      final p = await SharedPreferences.getInstance();
      await p.setString(_kCustomPath, saved.path);
      await p.setString(_kCustomName, name);
      await p.setString(_kSound, 'My Song');
      return name;
    } catch (_) {
      if (file.bytes != null) {
        try { await _player.stop(); await _player.play(BytesSource(file.bytes as Uint8List)); } catch (_) {}
        final p = await SharedPreferences.getInstance();
        await p.setString(_kCustomName, name);
        await p.setString(_kSound, 'My Song');
        return name;
      }
      return '';
    }
  }

  static Future<void> stop() async { try { await _player.stop(); } catch (_) {} try { await _tts.stop(); } catch (_) {} }
}

class SoundSettingsScreen extends StatefulWidget {
  const SoundSettingsScreen({super.key});
  @override
  State<SoundSettingsScreen> createState() => _SoundSettingsScreenState();
}

class _SoundSettingsScreenState extends State<SoundSettingsScreen> {
  bool _enabled = true;
  bool _voice = true;
  double _volume = 1.0;
  String _choice = 'Default';
  String _customName = '';
  String _status = 'Tap PLAY TEST SOUND below.';

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    _enabled = await SoundService.isEnabled();
    _volume = await SoundService.volume();
    _choice = await SoundService.choice();
    _customName = await SoundService.customName();
    _voice = await SoundService.voiceOn();
    if (mounted) setState(() {});
  }

  Future<void> _saveEnabled(bool v) async { (await SharedPreferences.getInstance()).setBool('sound_enabled', v); setState(() => _enabled = v); }
  Future<void> _saveVoice(bool v) async { (await SharedPreferences.getInstance()).setBool('sound_voice', v); setState(() => _voice = v); }
  Future<void> _saveVolume(double v) async { (await SharedPreferences.getInstance()).setDouble('sound_volume', v); setState(() => _volume = v); }
  Future<void> _saveChoice(String v) async { (await SharedPreferences.getInstance()).setString('sound_choice', v); setState(() => _choice = v); }

  Future<void> _pick() async {
    setState(() => _status = 'Picking song from your phone...');
    final name = await SoundService.pickOwnSong();
    if (!mounted) return;
    if (name.isEmpty) { setState(() => _status = 'No song picked.'); return; }
    await _load();
    setState(() => _status = 'Your song saved: $name - tap PLAY TEST SOUND to hear it.');
  }

  Future<void> _test() async {
    setState(() => _status = 'Playing... Love Care Global...');
    final ok = await SoundService.play();
    if (!mounted) return;
    setState(() => _status = ok ? 'Played for ~6 seconds - you should have heard "Love Care Global" twice.' : 'Played system alert instead - check setup steps below.');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sound Settings')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SwitchListTile(title: const Text('Sound ON'), value: _enabled, onChanged: _saveEnabled),
        SwitchListTile(title: const Text('Voice says "Love Care Global"'), value: _voice, onChanged: _saveVoice),
        ListTile(title: const Text('Volume'), subtitle: Slider(value: _volume, min: 0, max: 1, onChanged: _saveVolume)),
        ListTile(title: const Text('Sound'), trailing: DropdownButton<String>(value: _choice, items: SoundService.sounds.keys.map((k) => DropdownMenuItem(value: k, child: Text(k))).toList(), onChanged: (v) { if (v != null) _saveChoice(v); })),
        if (_customName.isNotEmpty) ListTile(leading: const Icon(Icons.music_note), title: const Text('My Song'), subtitle: Text(_customName)),
        const SizedBox(height: 8),
        SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: _pick, icon: const Icon(Icons.folder_open), label: const Text('PICK MY OWN SONG FROM PHONE'))),
        const SizedBox(height: 8),
        SizedBox(width: double.infinity, child: ElevatedButton(onPressed: _test, child: const Text('PLAY TEST SOUND'))),
        const SizedBox(height: 12),
        Text(_status),
        const SizedBox(height: 24),
        const Text('Setup - do these once:', style: TextStyle(fontWeight: FontWeight.bold)),
        const Text('1. Put 6-second notification.wav in: assets/sounds/notification.wav\n2. pubspec.yaml -> flutter: assets: - assets/sounds/\n3. pubspec.yaml -> dependencies: audioplayers: ^6.4.0, file_picker: ^8.1.4, path_provider: ^2.1.5, flutter_tts: ^4.2.0\n4. flutter pub get, then FULL rebuild (not hot reload).'),
      ]),
    );
  }
}
