import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'daly.dart';

const bg = Color(0xFF0E1A1F);
const surface = Color(0xFF16262D);
const ink = Color(0xFFE8F1EE);
const dim = Color(0xFF8CA5A8);
const chargeC = Color(0xFF5BE3A0);
const drawC = Color(0xFFFFB547);
const lowC = Color(0xFFFF6B5B);

void main() => runApp(const GiantBmsApp());

class GiantBmsApp extends StatelessWidget {
  const GiantBmsApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Giant BMS',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.dark,
          scaffoldBackgroundColor: bg,
          colorScheme: const ColorScheme.dark(primary: chargeC, surface: surface),
          appBarTheme: const AppBarTheme(
              backgroundColor: bg, elevation: 0, foregroundColor: ink),
        ),
        home: const ScanPage(),
      );
}

// ───────────────────────── Scan ─────────────────────────

class ScanPage extends StatefulWidget {
  const ScanPage({super.key});
  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  List<ScanResult> results = [];
  StreamSubscription? sub;
  bool scanning = false;
  String? error;

  @override
  void initState() {
    super.initState();
    sub = FlutterBluePlus.scanResults.listen((r) {
      final list = r.where((x) => x.device.platformName.isNotEmpty).toList()
        ..sort((a, b) {
          final da = a.device.platformName.startsWith('DL-') ? 0 : 1;
          final db = b.device.platformName.startsWith('DL-') ? 0 : 1;
          return da != db ? da - db : b.rssi - a.rssi;
        });
      if (mounted) setState(() => results = list);
    });
    FlutterBluePlus.isScanning.listen((s) {
      if (mounted) setState(() => scanning = s);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => scan());
  }

  Future<void> scan() async {
    setState(() => error = null);
    final perms = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();
    if (perms[Permission.bluetoothScan]?.isGranted != true ||
        perms[Permission.bluetoothConnect]?.isGranted != true) {
      setState(() => error = 'Allow Nearby devices permission to find your battery.');
      return;
    }
    final btState = await FlutterBluePlus.adapterState
        .where((s) => s != BluetoothAdapterState.unknown)
        .first
        .timeout(const Duration(seconds: 5),
            onTimeout: () => BluetoothAdapterState.unknown);
    if (btState != BluetoothAdapterState.on) {
      setState(() => error = 'Turn Bluetooth on, then scan again.');
      return;
    }
    await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));
  }

  @override
  void dispose() {
    sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Find your battery')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: scanning ? null : scan,
        backgroundColor: scanning ? surface : chargeC,
        foregroundColor: scanning ? dim : bg,
        icon: Icon(scanning ? Icons.bluetooth_searching : Icons.refresh),
        label: Text(scanning ? 'Scanning…' : 'Scan again'),
      ),
      body: error != null
          ? Center(
              child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(error!, textAlign: TextAlign.center)))
          : results.isEmpty
              ? Center(
                  child: Text(
                      scanning
                          ? 'Looking for batteries nearby…'
                          : 'No devices found. Close other BMS apps and scan again.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: dim)))
              : ListView(
                  children: results.map((r) {
                    final isBms = r.device.platformName.startsWith('DL-');
                    return ListTile(
                      leading: Icon(isBms ? Icons.battery_charging_full : Icons.bluetooth,
                          color: isBms ? chargeC : dim),
                      title: Text(r.device.platformName,
                          style: TextStyle(
                              fontWeight: isBms ? FontWeight.w700 : FontWeight.w400)),
                      subtitle: Text('${r.device.remoteId}  ·  ${r.rssi} dBm',
                          style: const TextStyle(color: dim)),
                      onTap: () async {
                        await FlutterBluePlus.stopScan();
                        if (!context.mounted) return;
                        Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) => Dashboard(device: r.device)));
                      },
                    );
                  }).toList(),
                ),
    );
  }
}

// ───────────────────────── Dashboard ─────────────────────────

class Dashboard extends StatefulWidget {
  const Dashboard({super.key, required this.device});
  final BluetoothDevice device;
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  late final DalyClient bms;

  @override
  void initState() {
    super.initState();
    bms = DalyClient(widget.device);
    _loadPrefs().then((_) => bms.start());
  }

  Future<void> _loadPrefs() async {
    final p = await SharedPreferences.getInstance();
    bms.reservePercent = p.getDouble('reserve') ?? 20;
    bms.capacityOverrideAh = p.getDouble('capacity') ?? 0;
  }

  @override
  void dispose() {
    bms.shutdown();
    super.dispose();
  }

  Future<void> _settings() async {
    final reserve = TextEditingController(text: bms.reservePercent.toStringAsFixed(0));
    final cap = TextEditingController(
        text: bms.capacityOverrideAh > 0 ? bms.capacityOverrideAh.toStringAsFixed(0) : '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: surface,
        title: const Text('Time-left settings'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: reserve,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Sleep level (%)')),
          TextField(
              controller: cap,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                  labelText: 'Battery capacity (Ah)',
                  helperText: 'Leave empty to estimate automatically')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok == true) {
      final p = await SharedPreferences.getInstance();
      bms.reservePercent = (double.tryParse(reserve.text) ?? 20).clamp(0, 90).toDouble();
      bms.capacityOverrideAh = double.tryParse(cap.text) ?? 0;
      await p.setDouble('reserve', bms.reservePercent);
      await p.setDouble('capacity', bms.capacityOverrideAh);
      setState(() {});
    }
  }

  String _fmtHours(double h) {
    if (h >= 100) return '99+ h';
    final mins = (h * 60).round();
    final hh = mins ~/ 60, mm = mins % 60;
    return hh > 0 ? '$hh h $mm min' : '$mm min';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.device.platformName),
        actions: [IconButton(icon: const Icon(Icons.tune), onPressed: _settings)],
      ),
      body: ListenableBuilder(
        listenable: bms,
        builder: (context, _) {
          final soc = bms.soc, cur = bms.current, v = bms.voltage;
          final charging = (bms.avgCurrent ?? 0) > 0.3;
          final drawing = (bms.avgCurrent ?? 0) < -0.3;
          final color = soc != null && soc <= bms.reservePercent
              ? lowC
              : charging
                  ? chargeC
                  : drawC;
          final hrsLeft = bms.hoursToReserve, hrsFull = bms.hoursToFull;

          String big, small;
          if (!bms.connected) {
            big = '—';
            small = bms.status;
          } else if (charging && hrsFull != null) {
            big = _fmtHours(hrsFull);
            small = 'until full';
          } else if (drawing && hrsLeft != null) {
            big = hrsLeft == 0 ? 'At reserve' : _fmtHours(hrsLeft);
            small = 'until ${bms.reservePercent.toStringAsFixed(0)}% sleep level';
          } else {
            big = soc == null ? '…' : 'Idle';
            small = 'No significant load';
          }

          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
            children: [
              if (!bms.connected)
                Container(
                  padding: const EdgeInsets.all(14),
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                      color: surface, borderRadius: BorderRadius.circular(10)),
                  child: Row(children: [
                    Expanded(child: Text(bms.status)),
                    TextButton(onPressed: bms.start, child: const Text('Reconnect')),
                  ]),
                ),
              Center(
                child: SizedBox(
                  width: 260,
                  height: 260,
                  child: CustomPaint(
                    painter: _RingPainter(
                        soc: soc ?? 0, reserve: bms.reservePercent, color: color),
                    child: Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(soc == null ? '--' : soc.toStringAsFixed(0),
                            style: const TextStyle(
                                fontSize: 84,
                                fontWeight: FontWeight.w800,
                                height: 1,
                                fontFeatures: [FontFeature.tabularFigures()])),
                        const Text('% charge', style: TextStyle(color: dim, fontSize: 16)),
                      ]),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Text(big,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 34, fontWeight: FontWeight.w700, color: color)),
              Text(small,
                  textAlign: TextAlign.center, style: const TextStyle(color: dim)),
              const SizedBox(height: 24),
              Row(children: [
                Expanded(
                    child: _Tile(
                        label: 'Voltage',
                        value: v == null ? '--' : v.toStringAsFixed(1),
                        unit: 'V')),
                const SizedBox(width: 12),
                Expanded(
                    child: _Tile(
                        label: cur == null
                            ? 'Current'
                            : cur > 0.3
                                ? 'Charging'
                                : cur < -0.3
                                    ? 'Discharging'
                                    : 'Current',
                        value: cur == null ? '--' : cur.abs().toStringAsFixed(1),
                        unit: 'A',
                        valueColor: cur == null
                            ? ink
                            : cur > 0.3
                                ? chargeC
                                : cur < -0.3
                                    ? drawC
                                    : ink)),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                    child: _Tile(
                        label: 'Remaining',
                        value: bms.remainingAh?.toStringAsFixed(1) ?? '--',
                        unit: 'Ah')),
                const SizedBox(width: 12),
                Expanded(
                    child: _Tile(
                        label: 'Power',
                        value: (v != null && cur != null)
                            ? (v * cur).abs().toStringAsFixed(0)
                            : '--',
                        unit: 'W')),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                _Pill('Charge ${bms.chargeMos == null ? '?' : bms.chargeMos == 1 ? 'on' : 'off'}'),
                const SizedBox(width: 8),
                _Pill('Discharge ${bms.dischargeMos == null ? '?' : bms.dischargeMos == 1 ? 'on' : 'off'}'),
              ]),
              const SizedBox(height: 16),
              Text(
                  'v3 · ${bms.status} · sent ${bms.txCount} · received ${bms.rxCount}${bms.lastError.isEmpty ? '' : '\nError: ${bms.lastError}'}',
                  style: const TextStyle(color: dim, fontSize: 12)),
              Theme(
                data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  initiallyExpanded: true,
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Raw data', style: TextStyle(color: dim, fontSize: 14)),
                  children: [
                    for (final l in bms.rawLog)
                      Align(
                          alignment: Alignment.centerLeft,
                          child: Text(l,
                              style: const TextStyle(
                                  fontFamily: 'monospace', fontSize: 11, color: dim))),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.label, required this.value, required this.unit, this.valueColor = ink});
  final String label, value, unit;
  final Color valueColor;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration:
            BoxDecoration(color: surface, borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(color: dim, fontSize: 13)),
          const SizedBox(height: 6),
          Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
            Text(value,
                style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    color: valueColor,
                    fontFeatures: const [FontFeature.tabularFigures()])),
            const SizedBox(width: 4),
            Text(unit, style: const TextStyle(color: dim)),
          ]),
        ]),
      );
}

class _Pill extends StatelessWidget {
  const _Pill(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
            border: Border.all(color: dim.withOpacity(0.4)),
            borderRadius: BorderRadius.circular(20)),
        child: Text(text, style: const TextStyle(color: dim, fontSize: 12)),
      );
}

class _RingPainter extends CustomPainter {
  _RingPainter({required this.soc, required this.reserve, required this.color});
  final double soc, reserve;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 16.0;
    final rect = Rect.fromLTWH(stroke / 2, stroke / 2, size.width - stroke, size.height - stroke);
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = surface;
    canvas.drawArc(rect, 0, math.pi * 2, false, track);

    final reserveSweep = math.pi * 2 * reserve / 100;
    canvas.drawArc(
        rect, -math.pi / 2, reserveSweep, false, Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..color = lowC.withOpacity(0.25));

    canvas.drawArc(
        rect,
        -math.pi / 2,
        math.pi * 2 * (soc / 100).clamp(0, 1),
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..color = color);

    // tick marking the sleep level
    final a = -math.pi / 2 + reserveSweep;
    final c = Offset(size.width / 2, size.height / 2);
    final r1 = size.width / 2 - stroke - 4, r2 = size.width / 2 + 2;
    canvas.drawLine(
        c + Offset(math.cos(a), math.sin(a)) * r1,
        c + Offset(math.cos(a), math.sin(a)) * r2,
        Paint()
          ..color = ink
          ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(_RingPainter o) =>
      o.soc != soc || o.reserve != reserve || o.color != color;
}
