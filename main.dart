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

BoxDecoration cardDecoration() => BoxDecoration(
      color: Colors.white.withOpacity(0.045),
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: Colors.white.withOpacity(0.07)),
    );

const tabular = [FontFeature.tabularFigures()];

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
        backgroundColor: const Color(0xFF16262D),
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
        backgroundColor: Colors.transparent,
        titleSpacing: 0,
        title: ListenableBuilder(
          listenable: bms,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.device.platformName,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              const SizedBox(height: 3),
              Row(children: [
                Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: bms.connected ? chargeC : lowC)),
                const SizedBox(width: 6),
                Text(bms.connected ? 'Live' : 'Offline',
                    style: const TextStyle(fontSize: 12, color: dim)),
              ]),
            ],
          ),
        ),
        actions: [IconButton(icon: const Icon(Icons.tune), onPressed: _settings)],
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF0B1519), Color(0xFF11282E)]),
        ),
        child: ListenableBuilder(listenable: bms, builder: _body),
      ),
    );
  }

  Widget _body(BuildContext context, Widget? _) {
    final soc = bms.soc, cur = bms.current, v = bms.voltage;
    final charging = (bms.avgCurrent ?? 0) > 0.3;
    final drawing = (bms.avgCurrent ?? 0) < -0.3;
    final Color color = !bms.connected
        ? dim
        : (soc != null && soc <= bms.reservePercent)
            ? lowC
            : charging
                ? chargeC
                : drawC;
    final hrsLeft = bms.hoursToReserve, hrsFull = bms.hoursToFull;

    String stateLabel = !bms.connected
        ? 'OFFLINE'
        : charging
            ? 'CHARGING'
            : drawing
                ? 'DISCHARGING'
                : 'IDLE';
    String heroLabel = charging ? 'TIME TO FULL' : 'TIME LEFT';
    String big, small;
    if (!bms.connected) {
      big = '—';
      small = bms.status;
    } else if (charging && hrsFull != null) {
      big = _fmtHours(hrsFull);
      small = 'until fully charged';
    } else if (drawing && hrsLeft != null) {
      big = hrsLeft == 0 ? 'At reserve' : _fmtHours(hrsLeft);
      small = 'until ${bms.reservePercent.toStringAsFixed(0)}% sleep level';
    } else {
      big = soc == null ? '…' : 'Idle';
      small = 'No significant load';
    }

    final temp = bms.temps.isEmpty ? null : bms.temps.reduce(math.max);
    final curColor = cur == null
        ? ink
        : cur > 0.3
            ? chargeC
            : cur < -0.3
                ? drawC
                : ink;

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
      children: [
        if (!bms.connected)
          Container(
            padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
            margin: const EdgeInsets.only(bottom: 12),
            decoration: cardDecoration(),
            child: Row(children: [
              Expanded(child: Text(bms.status, style: const TextStyle(color: dim))),
              TextButton(onPressed: bms.start, child: const Text('Reconnect')),
            ]),
          ),
        Center(
          child: SizedBox(
            width: 280,
            height: 280,
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: soc ?? 0),
              duration: const Duration(milliseconds: 900),
              curve: Curves.easeOutCubic,
              builder: (context, val, _) => TweenAnimationBuilder<Color?>(
                tween: ColorTween(end: color),
                duration: const Duration(milliseconds: 500),
                builder: (context, col, _) => CustomPaint(
                  painter: _RingPainter(
                      soc: val, reserve: bms.reservePercent, color: col ?? color),
                  child: Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(stateLabel,
                          style: TextStyle(
                              color: col ?? color,
                              fontSize: 12,
                              letterSpacing: 2.6,
                              fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(soc == null ? '--' : soc.toStringAsFixed(0),
                              style: const TextStyle(
                                  fontSize: 92,
                                  fontWeight: FontWeight.w800,
                                  height: 1,
                                  letterSpacing: -2,
                                  fontFeatures: tabular)),
                          const SizedBox(width: 2),
                          const Text('%',
                              style: TextStyle(
                                  fontSize: 28,
                                  color: dim,
                                  fontWeight: FontWeight.w600)),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                          bms.remainingAh == null
                              ? ' '
                              : '${bms.remainingAh!.toStringAsFixed(1)} Ah remaining',
                          style: const TextStyle(color: dim, fontSize: 14)),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 22),
        Center(
          child: Text(heroLabel,
              style: const TextStyle(
                  color: dim,
                  fontSize: 12,
                  letterSpacing: 2.4,
                  fontWeight: FontWeight.w600)),
        ),
        const SizedBox(height: 6),
        Text(big,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 42,
                fontWeight: FontWeight.w800,
                color: color,
                letterSpacing: -0.5)),
        const SizedBox(height: 2),
        Text(small, textAlign: TextAlign.center, style: const TextStyle(color: dim)),
        const SizedBox(height: 28),
        Row(children: [
          Expanded(
              child: _Tile(
                  icon: Icons.electric_bolt,
                  label: 'Voltage',
                  value: v == null ? '--' : v.toStringAsFixed(1),
                  unit: 'V')),
          const SizedBox(width: 12),
          Expanded(
              child: _Tile(
                  icon: Icons.swap_vert,
                  label: cur == null
                      ? 'Current'
                      : cur > 0.3
                          ? 'Charging'
                          : cur < -0.3
                              ? 'Discharging'
                              : 'Current',
                  value: cur == null ? '--' : cur.abs().toStringAsFixed(1),
                  unit: 'A',
                  accent: curColor,
                  valueColor: curColor)),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
              child: _Tile(
                  icon: Icons.flash_on,
                  label: 'Power',
                  value: (v != null && cur != null)
                      ? (v * cur).abs().toStringAsFixed(0)
                      : '--',
                  unit: 'W')),
          const SizedBox(width: 12),
          Expanded(
              child: _Tile(
                  icon: Icons.thermostat,
                  label: 'Temperature',
                  value: temp == null ? '--' : temp.toStringAsFixed(0),
                  unit: '°C')),
        ]),
        if (bms.cells.isNotEmpty) ...[
          const SizedBox(height: 12),
          _cellsCard(color),
        ],
        if (bms.currentHistory.length >= 2) ...[
          const SizedBox(height: 12),
          _sparkCard(color),
        ],
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: cardDecoration(),
          child: Row(children: [
            const Icon(Icons.autorenew, size: 16, color: dim),
            const SizedBox(width: 8),
            const Text('Charge cycles', style: TextStyle(color: dim, fontSize: 13)),
            const Spacer(),
            Text(bms.cycles?.toString() ?? '--',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          ]),
        ),
        const SizedBox(height: 8),
        Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Diagnostics', style: TextStyle(color: dim, fontSize: 13)),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                    '${bms.status} · sent ${bms.txCount} · received ${bms.rxCount}${bms.lastError.isEmpty ? '' : '\nError: ${bms.lastError}'}',
                    style: const TextStyle(color: dim, fontSize: 12)),
              ),
              const SizedBox(height: 6),
              for (final l in bms.rawLog)
                Align(
                    alignment: Alignment.centerLeft,
                    child: Text(l,
                        style: const TextStyle(
                            fontFamily: 'monospace', fontSize: 10, color: dim))),
            ],
          ),
        ),
      ],
    );
  }

  Widget _cellsCard(Color accent) {
    final cells = bms.cells;
    final mx = cells.reduce(math.max), mn = cells.reduce(math.min);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: cardDecoration(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.grid_view_rounded, size: 16, color: dim),
          const SizedBox(width: 8),
          const Text('Cells', style: TextStyle(color: dim, fontSize: 13)),
          const Spacer(),
          Text('Δ ${((mx - mn) * 1000).round()} mV',
              style: const TextStyle(color: dim, fontSize: 13)),
        ]),
        const SizedBox(height: 14),
        for (var i = 0; i < cells.length; i++)
          Padding(
            padding: EdgeInsets.only(bottom: i == cells.length - 1 ? 0 : 10),
            child: Row(children: [
              SizedBox(
                  width: 18,
                  child: Text('${i + 1}',
                      style: const TextStyle(color: dim, fontSize: 12))),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: ((cells[i] - 2.8) / (3.65 - 2.8)).clamp(0.0, 1.0).toDouble(),
                    minHeight: 8,
                    backgroundColor: Colors.white.withOpacity(0.07),
                    valueColor: AlwaysStoppedAnimation<Color>(accent),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                  width: 64,
                  child: Text('${cells[i].toStringAsFixed(3)} V',
                      textAlign: TextAlign.right,
                      style: const TextStyle(fontSize: 13, fontFeatures: tabular))),
            ]),
          ),
      ]),
    );
  }

  Widget _sparkCard(Color accent) {
    final data = bms.currentHistory;
    final mins = (data.length / 60).clamp(0.1, 10.0).toDouble();
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: cardDecoration(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.show_chart, size: 16, color: dim),
          const SizedBox(width: 8),
          const Text('Current', style: TextStyle(color: dim, fontSize: 13)),
          const Spacer(),
          Text('last ${mins.toStringAsFixed(mins < 1 ? 1 : 0)} min',
              style: const TextStyle(color: dim, fontSize: 13)),
        ]),
        const SizedBox(height: 12),
        SizedBox(
          height: 90,
          width: double.infinity,
          child: CustomPaint(painter: _SparkPainter(List<double>.from(data), accent)),
        ),
      ]),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.icon,
    required this.label,
    required this.value,
    required this.unit,
    this.accent = dim,
    this.valueColor = ink,
  });
  final IconData icon;
  final String label, value, unit;
  final Color accent, valueColor;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: cardDecoration(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 16, color: accent),
            const SizedBox(width: 6),
            Flexible(
                child: Text(label,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: dim, fontSize: 13))),
          ]),
          const SizedBox(height: 10),
          Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(value,
                    style: TextStyle(
                        fontSize: 32,
                        fontWeight: FontWeight.w700,
                        color: valueColor,
                        fontFeatures: tabular)),
                const SizedBox(width: 4),
                Text(unit, style: const TextStyle(color: dim, fontSize: 15)),
              ]),
        ]),
      );
}

class _RingPainter extends CustomPainter {
  _RingPainter({required this.soc, required this.reserve, required this.color});
  final double soc, reserve;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 18.0;
    final rect = Rect.fromLTWH(
        stroke / 2 + 10, stroke / 2 + 10, size.width - stroke - 20, size.height - stroke - 20);
    const start = -math.pi / 2;

    // track
    canvas.drawArc(
        rect,
        0,
        math.pi * 2,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..color = Colors.white.withOpacity(0.06));

    // reserve zone
    final reserveSweep = math.pi * 2 * (reserve / 100);
    canvas.drawArc(
        rect,
        start,
        reserveSweep,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..color = lowC.withOpacity(0.22));

    // charge arc
    final frac = (soc / 100).clamp(0.0, 1.0).toDouble();
    final sweep = math.pi * 2 * frac;
    if (sweep > 0.01) {
      canvas.drawArc(
          rect,
          start,
          sweep,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = stroke + 8
            ..strokeCap = StrokeCap.round
            ..color = color.withOpacity(0.30)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16));
      final shader = SweepGradient(
        startAngle: 0,
        endAngle: sweep,
        colors: [color.withOpacity(0.45), color],
        transform: const GradientRotation(start),
      ).createShader(rect);
      canvas.drawArc(
          rect,
          start,
          sweep,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = stroke
            ..strokeCap = StrokeCap.round
            ..shader = shader);
    }

    // tick at the sleep level
    final a = start + reserveSweep;
    final c = rect.center;
    final r = rect.width / 2;
    final dir = Offset(math.cos(a), math.sin(a));
    canvas.drawLine(
        c + dir * (r - stroke / 2 - 5),
        c + dir * (r + stroke / 2 + 5),
        Paint()
          ..color = ink.withOpacity(0.9)
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round);
  }

  @override
  bool shouldRepaint(_RingPainter o) =>
      o.soc != soc || o.reserve != reserve || o.color != color;
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.data, this.color);
  final List<double> data;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (data.length < 2) return;
    final m = math.max(1.0, data.map((e) => e.abs()).reduce(math.max));
    final mid = size.height / 2;
    double y(double v) => mid - (v / m) * (size.height / 2 - 4);
    final dx = size.width / (data.length - 1);

    final path = Path()..moveTo(0, y(data[0]));
    for (var i = 1; i < data.length; i++) {
      path.lineTo(i * dx, y(data[i]));
    }
    final fill = Path.from(path)
      ..lineTo(size.width, mid)
      ..lineTo(0, mid)
      ..close();
    canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color.withOpacity(0.28), color.withOpacity(0.0)],
          ).createShader(Offset.zero & size));

    canvas.drawLine(Offset(0, mid), Offset(size.width, mid),
        Paint()..color = Colors.white.withOpacity(0.12)..strokeWidth = 1);

    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round
          ..color = color);
  }

  @override
  bool shouldRepaint(_SparkPainter o) => true;
}
