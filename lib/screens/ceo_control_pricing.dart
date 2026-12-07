import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';

/// CEO Control Pricing - FULL FILE - ALL PAYSTACK CURRENCIES
/// - Set rate per hour SEPARATELY for EACH currency Paystack receives.
///   GHS, NGN, USD, ZAR, KES, UGX, TZS, XOF, GMD, RWF, ZMW, EGP
/// - NO CONVERSION: KES client pays KES only, NGN pays NGN only.
///   CEO must set KES rate for KES client to book. If CEO leaves KES = 0 / empty,
///   Book Nurse will BLOCK KES and show "CEO has not set rate for KES yet".
/// - Saves to config/rates = { GHS:{hourly,rate}, NGN:{hourly,rate}, USD:{hourly,rate}... }
///   PLUS ceoPricing, pricing, publicPricing, settings/pricing, ceoSettings/pricing,
///   appSettings/pricing, pricingConfig, loveCarePricing, ceoControlPricing
/// - Loads: tries config/rates + 9 other paths, same as before.
/// - Preview: per currency: {rate}/hr -> CEO 20% | Nurse 80%
/// - Split is 80% nurse / 20% CEO - same as Book Nurse.

class CEOControlPricingScreen extends StatefulWidget {
  const CEOControlPricingScreen({super.key});
  @override
  State<CEOControlPricingScreen> createState() => _CEOControlPricingScreenState();
}

class _CEOControlPricingScreenState extends State<CEOControlPricingScreen> {
  // ONE controller per Paystack currency - SAME order as Book Nurse
  final _ghsCtrl = TextEditingController(); // Ghana - Cedis
  final _ngnCtrl = TextEditingController(); // Nigeria - Naira
  final _usdCtrl = TextEditingController(); // USA - Dollars
  final _zarCtrl = TextEditingController(); // South Africa - Rand
  final _kesCtrl = TextEditingController(); // Kenya - Shilling
  final _ugxCtrl = TextEditingController(); // Uganda - Shilling
  final _tzsCtrl = TextEditingController(); // Tanzania - Shilling
  final _xofCtrl = TextEditingController(); // West Africa - CFA
  final _gmdCtrl = TextEditingController(); // Gambia - Dalasi
  final _rwfCtrl = TextEditingController(); // Rwanda - Franc
  final _zmwCtrl = TextEditingController(); // Zambia - Kwacha
  final _egpCtrl = TextEditingController(); // Egypt - Pound

  String savedStatus = 'Not saved';
  String? errorMsg, successMsg;
  bool showCalc = false;

  // Helper: all currencies in one place
  List<Map<String, dynamic>> get _all => [
    {'code': 'GHS', 'label': 'GHS - Ghana Cedis (GH₵)', 'ctrl': _ghsCtrl, 'hint': 'e.g. 50'},
    {'code': 'NGN', 'label': 'NGN - Nigeria Naira (₦)', 'ctrl': _ngnCtrl, 'hint': 'e.g. 5000'},
    {'code': 'USD', 'label': 'USD - USA Dollars (\$)', 'ctrl': _usdCtrl, 'hint': 'e.g. 8'},
    {'code': 'ZAR', 'label': 'ZAR - South Africa Rand (R)', 'ctrl': _zarCtrl, 'hint': 'e.g. 150'},
    {'code': 'KES', 'label': 'KES - Kenya Shilling (KSh)', 'ctrl': _kesCtrl, 'hint': 'e.g. 1200'},
    {'code': 'UGX', 'label': 'UGX - Uganda Shilling (USh)', 'ctrl': _ugxCtrl, 'hint': 'e.g. 30000'},
    {'code': 'TZS', 'label': 'TZS - Tanzania Shilling (TSh)', 'ctrl': _tzsCtrl, 'hint': 'e.g. 20000'},
    {'code': 'XOF', 'label': 'XOF - West Africa CFA (CFA)', 'ctrl': _xofCtrl, 'hint': 'e.g. 5000'},
    {'code': 'GMD', 'label': 'GMD - Gambia Dalasi (D)', 'ctrl': _gmdCtrl, 'hint': 'e.g. 500'},
    {'code': 'RWF', 'label': 'RWF - Rwanda Franc (FRw)', 'ctrl': _rwfCtrl, 'hint': 'e.g. 10000'},
    {'code': 'ZMW', 'label': 'ZMW - Zambia Kwacha (K)', 'ctrl': _zmwCtrl, 'hint': 'e.g. 200'},
    {'code': 'EGP', 'label': 'EGP - Egypt Pound (E£)', 'ctrl': _egpCtrl, 'hint': 'e.g. 400'},
  ];

  // Backward compat for old code that used _cedisCtrl / _dollarsCtrl
  TextEditingController get _cedisCtrl => _ghsCtrl;
  TextEditingController get _dollarsCtrl => _usdCtrl;

  @override
  void initState() {
    super.initState();
    _loadPricing();
  }

  @override
  void dispose() {
    _ghsCtrl.dispose();
    _ngnCtrl.dispose();
    _usdCtrl.dispose();
    _zarCtrl.dispose();
    _kesCtrl.dispose();
    _ugxCtrl.dispose();
    _tzsCtrl.dispose();
    _xofCtrl.dispose();
    _gmdCtrl.dispose();
    _rwfCtrl.dispose();
    _zmwCtrl.dispose();
    _egpCtrl.dispose();
    super.dispose();
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  void _calcPreview() {
    bool any = false;
    for (final c in _all) {
      if ((double.tryParse((c['ctrl'] as TextEditingController).text) ?? 0) > 0) any = true;
    }
    setState(() => showCalc = any);
  }

  double _val(TextEditingController ctrl) => double.tryParse(ctrl.text.trim()) ?? 0;

  // ===== LOAD - same as before, but for ALL currencies =====
  Future<void> _loadPricing() async {
    _toast('Loading — Tries config/rates + 9 other paths...');
    final paths = ['config/rates', 'ceoPricing', 'pricing', 'publicPricing', 'settings/pricing', 'ceoSettings/pricing', 'appSettings/pricing', 'pricingConfig', 'loveCarePricing', 'ceoControlPricing'];
    Map<String, double>? loaded;
    String loadedFrom = '';
    for (final path in paths) {
      try {
        final snap = await FirebaseDatabase.instance.ref(path).get();
        if (!snap.exists) continue;
        final v = Map<String, dynamic>.from(snap.value as Map);
        Map<String, double> found = {};
        if (path == 'config/rates') {
          // config/rates = { GHS:{hourly}, USD:{hourly}, KES:{hourly}... }
          v.forEach((k, val) {
            final code = k.toString().toUpperCase();
            if (val is Map) {
              final m = Map<String, dynamic>.from(val);
              final r = double.tryParse((m['hourly'] ?? m['rate'] ?? 0).toString()) ?? 0;
              if (r > 0) found[code] = r;
            } else if (val is num) {
              if (val > 0) found[code] = val.toDouble();
            }
          });
        } else {
          // Simple paths: { cedis, dollars, GHS, USD, KES... } or { KES:{hourly} }
          final cedis = double.tryParse((v['cedis'] ?? v['cedisPerHour'] ?? v['ghs'] ?? v['GHS'] ?? 0).toString()) ?? 0;
          final dollars = double.tryParse((v['dollars'] ?? v['dollarsPerHour'] ?? v['usd'] ?? v['USD'] ?? 0).toString()) ?? 0;
          if (cedis > 0) found['GHS'] = cedis;
          if (dollars > 0) found['USD'] = dollars;
          v.forEach((k, val) {
            final code = k.toString().toUpperCase();
            if (code.length == 3) {
              if (val is num && val > 0) found[code] = val.toDouble();
              if (val is Map) {
                final m = Map<String, dynamic>.from(val);
                final r = double.tryParse((m['hourly'] ?? m['rate'] ?? 0).toString()) ?? 0;
                if (r > 0) found[code] = r;
              }
            }
          });
        }
        if (found.isNotEmpty) { loaded = found; loadedFrom = path; break; }
      } catch (_) {}
    }
    if (loaded != null) {
      for (final c in _all) {
        final code = c['code'] as String;
        if (loaded!.containsKey(code)) {
          (c['ctrl'] as TextEditingController).text = loaded![code]!.toString();
        }
      }
      setState(() {
        savedStatus = 'Loaded from $loadedFrom';
        successMsg = 'Loaded from $loadedFrom - ${loaded!.entries.map((e) => '${e.key} ${e.value}/hr').join(' | ')}';
        errorMsg = null;
      });
      _calcPreview();
    } else {
      _toast('No pricing — Enter new and Save');
    }
  }

  // ===== SAVE - ALL currencies, NO conversion =====
  Future<void> _savePricing() async {
    // At least GHS + USD required, others optional but recommended.
    // If CEO leaves KES = 0 / empty, Book Nurse will BLOCK KES - that is intentional.
    final ghs = _val(_ghsCtrl);
    final usd = _val(_usdCtrl);
    if (ghs <= 0 || usd <= 0) {
      setState(() { errorMsg = 'Enter at least GHS & USD. Others optional - leave 0 to BLOCK that currency.'; successMsg = null; });
      _toast('Enter at least GHS & USD');
      return;
    }

    // Build maps for ALL currencies that CEO set > 0
    Map<String, double> rates = {};
    for (final c in _all) {
      final r = _val(c['ctrl'] as TextEditingController);
      if (r > 0) rates[c['code'] as String] = r;
    }

    _toast('Saving ${rates.length} currencies — Saves to config/rates + 9 paths...');

    // config/rates = { GHS:{hourly,rate}, KES:{hourly,rate}... } - Book Nurse reads this GENERIC
    final Map<String, dynamic> configRatesData = {'updatedAt': DateTime.now().millisecondsSinceEpoch};
    rates.forEach((code, r) {
      configRatesData[code] = {'hourly': r, 'rate': r};
    });

    // Simple paths: flat map { GHS:50, USD:8, KES:1200... } + old keys for backward compat
    final Map<String, dynamic> pricingData = {
      'cedis': ghs,
      'dollars': usd,
      'cedisPerHour': ghs,
      'dollarsPerHour': usd,
      'ghs': ghs,
      'usd': usd,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    };
    rates.forEach((code, r) {
      pricingData[code] = r;
      pricingData[code.toLowerCase()] = r;
    });

    final simplePaths = ['ceoPricing', 'pricing', 'publicPricing', 'settings/pricing', 'ceoSettings/pricing', 'appSettings/pricing', 'pricingConfig', 'loveCarePricing', 'ceoControlPricing'];
    int saved = 0;
    final db = FirebaseDatabase.instance;
    for (final path in simplePaths) {
      try { await db.ref(path).set(pricingData); saved++; } catch (_) {}
    }
    try {
      await db.ref('config/rates').set(configRatesData); saved++;
    } catch (_) {
      // Fallback double-write per currency
      try {
        for (final e in rates.entries) {
          await db.ref('config/rates/${e.key}/hourly').set(e.value);
        }
        saved++;
      } catch (_) {}
    }
    // Double-write per currency, same as before - ensures Book Nurse live listener sees it
    try {
      for (final e in rates.entries) {
        await db.ref('config/rates/${e.key}/hourly').set(e.value);
      }
    } catch (_) {}

    setState(() {
      savedStatus = 'Saved to $saved paths — LIVE';
      successMsg = '✅ SAVED — ${rates.entries.map((e) => '${e.key} ${e.value}/hr').join(' + ')} — Saved to $saved paths — Including config/rates — Book Nurse reads LIVE, no conversion.';
      errorMsg = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0E0A1C),
      appBar: AppBar(
          title: const Text('CEO Control Pricing', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
          backgroundColor: const Color(0xFF1A1633),
          actions: [
            Center(child: Padding(padding: const EdgeInsets.only(right: 8), child: Column(mainAxisSize: MainAxisSize.min, children: [const Text('LIVE Firebase', style: TextStyle(fontSize: 10, color: Color(0xFFA78BFA))), Text(savedStatus, style: const TextStyle(fontSize: 10, color: Color(0xFFFBBF24)))]))),
            IconButton(icon: const Icon(Icons.volume_up), onPressed: () => Navigator.pushNamed(context, '/sound-settings')),
            TextButton(onPressed: () => Navigator.pushNamed(context, '/ceo-dashboard'), child: const Text('Dashboard', style: TextStyle(fontSize: 10, color: Color(0xFFD8B4FE)))),
          ]),
      body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Center(
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 500),
                  child: Column(children: [
                    Container(width: 70, height: 70, decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFFA855F7), Color(0xFFD8B4FE)]), borderRadius: BorderRadius.circular(16)), child: const Center(child: Text('💰', style: TextStyle(fontSize: 34)))),
                    const SizedBox(height: 12),
                    const Text('CEO Control Pricing — ALL Paystack Currencies', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    const Text('Set rate per hour SEPARATELY for EACH currency. KES client pays KES only. If you leave a currency 0 / empty, Book Nurse will BLOCK that currency. No conversion.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: Colors.white60)),
                    const SizedBox(height: 16),
                    if (errorMsg != null) Container(width: double.infinity, padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.red.withOpacity(0.12), border: Border.all(color: Colors.red.withOpacity(0.3)), borderRadius: BorderRadius.circular(12)), child: Text(errorMsg!, style: const TextStyle(fontSize: 12, color: Color(0xFFFCA5A5)))),
                    if (successMsg != null) Container(width: double.infinity, padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.green.withOpacity(0.12), border: Border.all(color: Colors.green.withOpacity(0.3)), borderRadius: BorderRadius.circular(12)), child: Text(successMsg!, style: const TextStyle(fontSize: 12, color: Color(0xFF86EFAC)))),
                    const SizedBox(height: 16),
                    // ONE FIELD PER CURRENCY - same pattern as before, now 12
                    ..._all.map((c) {
                      final ctrl = c['ctrl'] as TextEditingController;
                      return Column(children: [
                        Align(alignment: Alignment.centerLeft, child: Text('💵 RATE PER HOUR — ${c['label']} — Saves to config/rates/${c['code']}/hourly', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                        const SizedBox(height: 6),
                        TextField(controller: ctrl, keyboardType: TextInputType.number, decoration: InputDecoration(hintText: c['hint'] as String, border: const OutlineInputBorder()), onChanged: (_) => _calcPreview()),
                        const SizedBox(height: 16),
                      ]);
                    }),
                    if (showCalc)
                      Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(color: Colors.black26, border: Border.all(color: Colors.purple.withOpacity(0.15)), borderRadius: BorderRadius.circular(12)),
                          child: Text(
                            'Preview — NO CONVERSION:\n' +
                                _all.map((c) {
                                  final r = _val(c['ctrl'] as TextEditingController);
                                  if (r <= 0) return '${c['code']}: NOT SET - Book Nurse will BLOCK ${c['code']}';
                                  return '${c['code']}: $r/hr → CEO ${(r * 0.2).toStringAsFixed(2)} | Nurse ${(r * 0.8).toStringAsFixed(2)} — Saves to config/rates/${c['code']}/hourly';
                                }).join('\n'),
                            style: const TextStyle(fontSize: 11, color: Color(0xFFC4B5FD)),
                          )),
                    const SizedBox(height: 16),
                    SizedBox(width: double.infinity, child: ElevatedButton(style: ElevatedButton.styleFrom(backgroundColor: Colors.green, padding: const EdgeInsets.symmetric(vertical: 14)), onPressed: _savePricing, child: const Text('💾 SAVE PRICING — Saves to config/rates PLUS 9 paths — LIVE affects Book Nurse', style: TextStyle(fontSize: 11)))),
                    const SizedBox(height: 10),
                    SizedBox(width: double.infinity, child: OutlinedButton(onPressed: _loadPricing, child: const Text('🔄 Reload Pricing'))),
                  ]))))),
    );
  }
}
