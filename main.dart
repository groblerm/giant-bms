import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'daly.dart';

const bg = Color(0xFF0A0F24);
const surface = Color(0xFF161E40);
const ink = Color(0xFFF2F5FF);
const dim = Color(0xFF8F9BC4);
const chargeC = Color(0xFF3DF2B0);
const drawC = Color(0xFFFFA24A);
const lowC = Color(0xFFFF5C7A);
const voltC = Color(0xFF5EC8FF);
const powerC = Color(0xFFB79CFF);
const tempC = Color(0xFFFF9F7A);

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
        home: const Launcher(),
      );
}

// ───────────────────────── Scan ─────────────────────────

/// Opens the last used battery straight away, or the scan screen the first time.
class Launcher extends StatefulWidget {
  const Launcher({super.key});
  @override
  State<Launcher> createState() => _LauncherState();
}

class _LauncherState extends State<Launcher> {
  bool loaded = false;
  String? lastId;
  String lastName = '';

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() {
        lastId = p.getString('lastId');
        lastName = p.getString('lastName') ?? '';
        loaded = true;
      });
    }).catchError((_) {
      if (mounted) setState(() => loaded = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!loaded) return const Scaffold(backgroundColor: bg);
    if (lastId == null) return const ScanPage();
    return Dashboard(device: BluetoothDevice.fromId(lastId!), name: lastName);
  }
}

Future<void> saveLastDevice(BluetoothDevice d) async {
  final p = await SharedPreferences.getInstance();
  await p.setString('lastId', d.remoteId.str);
  await p.setString('lastName', d.platformName);
}

class ScanPage extends StatefulWidget {
  const ScanPage({super.key, this.canCancel = false});
  final bool canCancel;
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
      appBar: AppBar(
        title: const Text('Find your battery'),
        actions: [
          if (widget.canCancel)
            TextButton(
              onPressed: () async {
                await FlutterBluePlus.stopScan();
                if (!context.mounted) return;
                Navigator.pushReplacement(
                    context, MaterialPageRoute(builder: (_) => const Launcher()));
              },
              child: const Text('Cancel'),
            ),
        ],
      ),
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
                        await saveLastDevice(r.device);
                        if (!context.mounted) return;
                        Navigator.pushReplacement(
                            context,
                            MaterialPageRoute(
                                builder: (_) => Dashboard(
                                    device: r.device, name: r.device.platformName)));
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

const pageGradient = BoxDecoration(
  gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0xFF090E22), Color(0xFF121C42)]),
);

String fmtHours(double h) {
  if (h >= 100) return '99+ h';
  final mins = (h * 60).round();
  final hh = mins ~/ 60, mm = mins % 60;
  return hh > 0 ? '$hh h $mm min' : '$mm min';
}

/// Everything derived from the battery data that the screens need.
class _View {
  _View(this.b) {
    final avg = b.avgCurrent ?? 0;
    charging = avg > 0.3;
    drawing = avg < -0.3;
    final s = b.soc;
    color = !b.connected
        ? dim
        : (s != null && s <= b.reservePercent)
            ? lowC
            : charging
                ? chargeC
                : drawC;
    stateLabel = !b.connected
        ? 'OFFLINE'
        : charging
            ? 'CHARGING'
            : drawing
                ? 'DISCHARGING'
                : 'IDLE';
    heroLabel = charging ? 'TIME TO FULL' : 'TIME LEFT';
    final hl = b.hoursToReserve, hf = b.hoursToFull;
    if (!b.connected) {
      big = '—';
      small = b.status;
    } else if (charging && hf != null) {
      big = fmtHours(hf);
      small = 'until fully charged';
    } else if (drawing && hl != null) {
      big = hl == 0 ? 'At reserve' : fmtHours(hl);
      small = 'until ${b.reservePercent.toStringAsFixed(0)}% sleep level';
    } else {
      big = s == null ? '…' : 'Idle';
      small = 'No significant load';
    }
  }
  final DalyClient b;
  late final bool charging, drawing;
  late final Color color;
  late final String stateLabel, heroLabel, big, small;
}

class Dashboard extends StatefulWidget {
  const Dashboard({super.key, required this.device, required this.name});
  final BluetoothDevice device;
  final String name;
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  late final DalyClient bms;
  bool car = false;
  Timer? _saveTimer;

  @override
  void initState() {
    super.initState();
    bms = DalyClient(widget.device);
    _loadPrefs().then((_) => bms.start());
    _saveTimer = Timer.periodic(const Duration(minutes: 2), (_) => _saveLog());
  }

  Future<void> _loadPrefs() async {
    final p = await SharedPreferences.getInstance();
    bms.reservePercent = p.getDouble('reserve') ?? 20;
    bms.capacityOverrideAh = p.getDouble('capacity') ?? 0;
    bms.alertPercent = p.getDouble('alert') ?? 30;
    bms.loadLog(p.getString('log') ?? '');
  }

  Future<void> _saveLog() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('log', bms.encodeLog());
    } catch (_) {}
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _saveLog();
    WakelockPlus.disable();
    bms.shutdown();
    super.dispose();
  }

  void _toggleCar() {
    setState(() => car = !car);
    if (car) {
      WakelockPlus.enable();
    } else {
      WakelockPlus.disable();
    }
  }

  Future<void> _settings() async {
    final reserve = TextEditingController(text: bms.reservePercent.toStringAsFixed(0));
    final alert = TextEditingController(text: bms.alertPercent.toStringAsFixed(0));
    final cap = TextEditingController(
        text: bms.capacityOverrideAh > 0 ? bms.capacityOverrideAh.toStringAsFixed(0) : '');
    final est = bms.ratedAh == null ? '?' : bms.ratedAh!.toStringAsFixed(0);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: surface,
        title: const Text('Settings'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                controller: reserve,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Sleep level (%)')),
            TextField(
                controller: alert,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'Low-charge alert (%)',
                    helperText: 'Vibrates and shows a warning. 0 = off')),
            TextField(
                controller: cap,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                    labelText: 'Battery capacity (Ah)',
                    helperText: 'Leave empty to estimate (now about $est Ah)')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok == true) {
      final p = await SharedPreferences.getInstance();
      bms.reservePercent = (double.tryParse(reserve.text) ?? 20).clamp(0, 90).toDouble();
      bms.alertPercent = (double.tryParse(alert.text) ?? 30).clamp(0, 90).toDouble();
      bms.capacityOverrideAh = double.tryParse(cap.text) ?? 0;
      await p.setDouble('reserve', bms.reservePercent);
      await p.setDouble('alert', bms.alertPercent);
      await p.setDouble('capacity', bms.capacityOverrideAh);
      setState(() {});
    }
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
              Text(widget.name.isEmpty ? widget.device.remoteId.str : widget.name,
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
        actions: [
          IconButton(
              tooltip: 'History',
              icon: const Icon(Icons.insights),
              onPressed: () => Navigator.push(context,
                  MaterialPageRoute(builder: (_) => HistoryPage(bms: bms)))),
          IconButton(
              tooltip: 'Car mode',
              icon: Icon(car ? Icons.close : Icons.directions_car),
              onPressed: _toggleCar),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            color: surface,
            onSelected: (v) {
              if (v == 'settings') {
                _settings();
              } else if (v == 'health') {
                Navigator.push(context,
                    MaterialPageRoute(builder: (_) => HealthPage(bms: bms)));
              } else if (v == 'info') {
                Navigator.push(context,
                    MaterialPageRoute(builder: (_) => BmsInfoPage(bms: bms)));
              } else if (v == 'explore') {
                Navigator.push(context,
                    MaterialPageRoute(builder: (_) => ExplorerPage(bms: bms)));
              } else if (v == 'new') {
                Navigator.pushReplacement(context,
                    MaterialPageRoute(builder: (_) => const ScanPage(canCancel: true)));
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'health', child: Text('Health check')),
              PopupMenuItem(value: 'settings', child: Text('Settings')),
              PopupMenuItem(value: 'info', child: Text('BMS information')),
              PopupMenuItem(value: 'explore', child: Text('Explore BMS data')),
              PopupMenuItem(value: 'new', child: Text('Find new device')),
            ],
          ),
        ],
      ),
      body: Container(
        decoration: pageGradient,
        child: ListenableBuilder(
          listenable: bms,
          builder: (context, _) => car ? _carBody() : _body(context),
        ),
      ),
    );
  }

  Widget _banner(IconData icon, String text, Color c) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
            color: c.withOpacity(0.14),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.withOpacity(0.45))),
        child: Row(children: [
          Icon(icon, color: c, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(color: ink, fontSize: 14))),
        ]),
      );

  Widget _bigStat(String label, String value, Color c) => Expanded(
        child: Column(children: [
          FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(value,
                  style: TextStyle(
                      fontSize: 42,
                      fontWeight: FontWeight.w800,
                      color: c,
                      fontFeatures: tabular))),
          const SizedBox(height: 2),
          Text(label,
              style: const TextStyle(color: dim, fontSize: 12, letterSpacing: 2)),
        ]),
      );

  Widget _carBody() {
    final vw = _View(bms);
    final soc = bms.soc, v = bms.voltage, cur = bms.current;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          if (bms.alertActive)
            _banner(Icons.battery_alert,
                'Charge is below ${bms.alertPercent.toStringAsFixed(0)}%', lowC),
          if (bms.hasAlarm)
            _banner(Icons.info_outline, 'BMS flag set (${bms.activeAlarms.join(', ')})', drawC),
          Text(vw.stateLabel,
              style: TextStyle(
                  color: vw.color,
                  fontSize: 16,
                  letterSpacing: 3,
                  fontWeight: FontWeight.w700)),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(soc == null ? '--%' : '${soc.toStringAsFixed(0)}%',
                style: TextStyle(
                    fontSize: 170,
                    fontWeight: FontWeight.w800,
                    height: 1.05,
                    color: vw.color,
                    fontFeatures: tabular)),
          ),
          const SizedBox(height: 8),
          Text(vw.heroLabel,
              style: const TextStyle(color: dim, fontSize: 14, letterSpacing: 3)),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(vw.big,
                style: const TextStyle(
                    fontSize: 64, fontWeight: FontWeight.w800, color: ink)),
          ),
          Text(vw.small, style: const TextStyle(color: dim, fontSize: 16)),
          const SizedBox(height: 36),
          Row(children: [
            _bigStat('VOLTS', v == null ? '--' : v.toStringAsFixed(1), voltC),
            _bigStat(
                'AMPS',
                cur == null ? '--' : cur.toStringAsFixed(1),
                vw.charging ? chargeC : vw.drawing ? drawC : ink),
            _bigStat('WATTS',
                (v != null && cur != null) ? (v * cur).abs().toStringAsFixed(0) : '--', powerC),
          ]),
        ]),
      ),
    );
  }

  Widget _healthCard() {
    final worst = overallLevel(buildHealth(bms));
    final c = levelColor(worst);
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => Navigator.push(
          context, MaterialPageRoute(builder: (_) => HealthPage(bms: bms))),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: cardDecoration(),
        child: Row(children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
                color: c.withOpacity(0.15), borderRadius: BorderRadius.circular(11)),
            child: Icon(Icons.health_and_safety_outlined, size: 20, color: c),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Battery health', style: TextStyle(color: dim, fontSize: 13)),
              const SizedBox(height: 2),
              Text(verdictText(worst),
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c)),
            ]),
          ),
          const Icon(Icons.chevron_right, color: dim),
        ]),
      ),
    );
  }

  Widget _statusCard() {
    final chips = <Widget>[
      bms.hasAlarm
          ? const _Chip(Icons.info_outline, 'BMS flag set', drawC)
          : const _Chip(Icons.verified_user_outlined, 'No alarms', chargeC),
    ];
    if (bms.chargeMos != null) {
      final on = bms.chargeMos == 1;
      chips.add(_Chip(Icons.input, 'Charge ${on ? 'on' : 'off'}', on ? chargeC : lowC));
    }
    if (bms.dischargeMos != null) {
      final on = bms.dischargeMos == 1;
      chips.add(_Chip(Icons.output, 'Discharge ${on ? 'on' : 'off'}', on ? chargeC : lowC));
    }
    if (bms.chargeMos == null &&
        bms.extraWords.length >= 4 &&
        bms.extraWords[2] <= 1 &&
        bms.extraWords[3] <= 1) {
      final cOn = bms.extraWords[2] == 1, dOn = bms.extraWords[3] == 1;
      chips.add(_Chip(Icons.input, 'Charge switch: ${cOn ? 'on' : 'off'} (likely)',
          cOn ? chargeC : drawC));
      chips.add(_Chip(Icons.output, 'Discharge switch: ${dOn ? 'on' : 'off'} (likely)',
          dOn ? chargeC : drawC));
    }
    if (bms.extraWords.isNotEmpty) {
      final st = bms.extraWords[0];
      chips.add(_Chip(
          Icons.sync_alt,
          'BMS state: ${st == 0 ? 'resting' : st == 1 ? 'charging' : st == 2 ? 'discharging' : 'code $st'}',
          voltC));
    }
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: cardDecoration(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Row(children: [
          Icon(Icons.shield_outlined, size: 16, color: dim),
          SizedBox(width: 8),
          Text('Status', style: TextStyle(color: dim, fontSize: 13)),
        ]),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: chips),
      ]),
    );
  }

  Widget _body(BuildContext context) {
    final vw = _View(bms);
    final soc = bms.soc, cur = bms.current, v = bms.voltage;
    final color = vw.color;
    final temps = bms.temps;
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
        if (bms.alertActive)
          _banner(Icons.battery_alert,
              'Charge is below ${bms.alertPercent.toStringAsFixed(0)}%', lowC),
        if (bms.hasAlarm)
          _banner(Icons.info_outline,
              'The BMS has set a flag (${bms.activeAlarms.join(', ')}). Its meaning is not confirmed. See Battery health.',
              drawC),
        Center(
          child: SizedBox(
            width: 220,
            height: 220,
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
                      Text(vw.stateLabel,
                          style: TextStyle(
                              color: col ?? color,
                              fontSize: 12,
                              letterSpacing: 2.6,
                              fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(soc == null ? '--' : soc.toStringAsFixed(0),
                              style: const TextStyle(
                                  fontSize: 68,
                                  fontWeight: FontWeight.w800,
                                  height: 1,
                                  letterSpacing: -1.5,
                                  fontFeatures: tabular)),
                          const SizedBox(width: 2),
                          const Text('%',
                              style: TextStyle(
                                  fontSize: 22,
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
        const SizedBox(height: 14),
        Center(
          child: Text(vw.heroLabel,
              style: const TextStyle(
                  color: dim,
                  fontSize: 12,
                  letterSpacing: 2.4,
                  fontWeight: FontWeight.w600)),
        ),
        const SizedBox(height: 6),
        Text(vw.big,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w800,
                color: color,
                letterSpacing: -0.5)),
        const SizedBox(height: 2),
        Text(vw.small, textAlign: TextAlign.center, style: const TextStyle(color: dim)),
        const SizedBox(height: 16),
        Row(children: [
          Expanded(
              child: _Tile(
                  icon: Icons.electric_bolt,
                  accent: voltC,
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
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
              child: _Tile(
                  icon: Icons.flash_on,
                  accent: powerC,
                  label: 'Power',
                  value: (v != null && cur != null)
                      ? (v * cur).abs().toStringAsFixed(0)
                      : '--',
                  unit: 'W')),
          const SizedBox(width: 12),
          Expanded(
              child: _Tile(
                  icon: Icons.thermostat,
                  accent: tempC,
                  label: temps.length > 1 ? 'Temp 1 / 2' : 'Temperature',
                  value: temps.isEmpty
                      ? '--'
                      : temps.map((t) => t.toStringAsFixed(0)).join(' / '),
                  unit: '°C')),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
              child: _Tile(
                  icon: Icons.battery_charging_full,
                  accent: chargeC,
                  label: 'Energy left',
                  value: (bms.remainingAh != null && v != null)
                      ? (bms.remainingAh! * v).toStringAsFixed(0)
                      : '--',
                  unit: 'Wh')),
          const SizedBox(width: 12),
          Expanded(
              child: _Tile(
                  icon: Icons.autorenew,
                  accent: dim,
                  label: 'Cycles',
                  value: bms.cycles?.toString() ?? '--',
                  unit: '')),
        ]),
        const SizedBox(height: 10),
        _healthCard(),
        const SizedBox(height: 10),
        _statusCard(),
        if (bms.cells.isNotEmpty) ...[
          const SizedBox(height: 10),
          _cellsCard(color),
        ],
        if (bms.currentHistory.length >= 2) ...[
          const SizedBox(height: 10),
          _sparkCard(color),
        ],
        const SizedBox(height: 10),
        _sessionCard(),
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
                    '${bms.status} · sent ${bms.txCount} · received ${bms.rxCount}${bms.lastError.isEmpty ? '' : '\nError: ${bms.lastError}'}\nAlarm bytes: ${bms.alarmBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')}\nBlock 2 words: ${bms.block2.map((w) => w.toRadixString(16)).join(' ')}\nBMS words (94, 104, 106, 108, 114): ${bms.extraWords.join(' ')}',
                    style: const TextStyle(color: dim, fontSize: 12)),
              ),
              TextButton.icon(
                onPressed: bms.lastFrameHex.isEmpty
                    ? null
                    : () async {
                        await Clipboard.setData(ClipboardData(text: bms.lastFrameHex));
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                            content: Text('Latest full data frame copied.')));
                      },
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Copy latest data frame'),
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

  Widget _sessionCard() {
    Widget stat(String label, String value, Color c) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(value,
                style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: c,
                    fontFeatures: tabular)),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(color: dim, fontSize: 12)),
          ]),
        );
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: cardDecoration(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Row(children: [
          Icon(Icons.timelapse, size: 16, color: dim),
          SizedBox(width: 8),
          Text('Since you opened the app', style: TextStyle(color: dim, fontSize: 13)),
        ]),
        const SizedBox(height: 14),
        Row(children: [
          stat('Used', '${bms.sessionAhOut.toStringAsFixed(2)} Ah', drawC),
          stat('Charged', '${bms.sessionAhIn.toStringAsFixed(2)} Ah', chargeC),
          stat('Peak draw', '${bms.peakDraw.toStringAsFixed(1)} A', ink),
        ]),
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

// ───────────────────────── History ─────────────────────────

String _hm(int t) {
  final d = DateTime.fromMillisecondsSinceEpoch(t * 1000);
  return '${d.month}/${d.day} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.bms});
  final DalyClient bms;
  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  int hours = 6;

  Widget _chartCard(String title, String value, CustomPainter painter) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: cardDecoration(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(title, style: const TextStyle(color: dim, fontSize: 13)),
            const Spacer(),
            Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 12),
          SizedBox(height: 90, width: double.infinity, child: CustomPaint(painter: painter)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('History'), backgroundColor: Colors.transparent),
      body: Container(
        decoration: pageGradient,
        child: ListenableBuilder(
          listenable: widget.bms,
          builder: (context, _) {
            final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
            final all = widget.bms.log;
            final rows = hours == 0
                ? List<LogRow>.from(all)
                : all.where((r) => r.t >= now - hours * 3600).toList();
            return ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
              children: [
                Wrap(spacing: 8, children: [
                  for (final h in [1, 6, 24, 0])
                    ChoiceChip(
                      label: Text(h == 0 ? 'All' : '$h h'),
                      selected: hours == h,
                      onSelected: (_) => setState(() => hours = h),
                    ),
                ]),
                const SizedBox(height: 16),
                if (rows.length < 2)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Text(
                        'Not enough data yet. The app records a point every 30 seconds while it is open and connected.',
                        style: TextStyle(color: dim)),
                  )
                else ...[
                  Text('${rows.length} points · ${_hm(rows.first.t)} to ${_hm(rows.last.t)}',
                      style: const TextStyle(color: dim, fontSize: 12)),
                  const SizedBox(height: 12),
                  _chartCard(
                      'Charge',
                      '${rows.last.soc.toStringAsFixed(0)} %',
                      _LinePainter(rows.map((r) => r.soc).toList(), chargeC,
                          minV: 0, maxV: 100)),
                  _chartCard(
                      'Voltage',
                      '${rows.last.v.toStringAsFixed(1)} V',
                      _LinePainter(rows.map((r) => r.v).toList(), voltC)),
                  _chartCard(
                      'Current',
                      '${rows.last.a.toStringAsFixed(1)} A',
                      _LinePainter(rows.map((r) => r.a).toList(), drawC)),
                  _chartCard(
                      'Temperature',
                      '${rows.last.temp.toStringAsFixed(0)} °C',
                      _LinePainter(rows.map((r) => r.temp).toList(), tempC)),
                  if (rows.any((r) => r.delta > 0))
                    _chartCard(
                        'Cell imbalance',
                        '${rows.last.delta} mV',
                        _LinePainter(rows.map((r) => r.delta.toDouble()).toList(), powerC,
                            minV: 0)),
                ],
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.copy),
                      label: const Text('Copy CSV'),
                      onPressed: () async {
                        await Clipboard.setData(
                            ClipboardData(text: widget.bms.csv(hours)));
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                            content: Text('Copied. Paste it into a note or email.')));
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('Clear log'),
                      onPressed: () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (c) => AlertDialog(
                            backgroundColor: surface,
                            title: const Text('Clear the whole log?'),
                            actions: [
                              TextButton(
                                  onPressed: () => Navigator.pop(c, false),
                                  child: const Text('Cancel')),
                              TextButton(
                                  onPressed: () => Navigator.pop(c, true),
                                  child: const Text('Clear')),
                            ],
                          ),
                        );
                        if (ok == true) {
                          widget.bms.log.clear();
                          setState(() {});
                        }
                      },
                    ),
                  ),
                ]),
              ],
            );
          },
        ),
      ),
    );
  }
}

// ───────────────────────── Health check ─────────────────────────

enum HLevel { good, watch, bad, info }

Color levelColor(HLevel l) {
  switch (l) {
    case HLevel.good:
      return chargeC;
    case HLevel.watch:
      return drawC;
    case HLevel.bad:
      return lowC;
    case HLevel.info:
      return voltC;
  }
}

IconData levelIcon(HLevel l) {
  switch (l) {
    case HLevel.good:
      return Icons.check_circle_outline;
    case HLevel.watch:
      return Icons.visibility_outlined;
    case HLevel.bad:
      return Icons.warning_amber_rounded;
    case HLevel.info:
      return Icons.info_outline;
  }
}

class HealthItem {
  HealthItem(this.level, this.title, this.value, this.detail);
  final HLevel level;
  final String title, value, detail;
}

HLevel overallLevel(List<HealthItem> items) {
  if (items.any((i) => i.level == HLevel.bad)) return HLevel.bad;
  if (items.any((i) => i.level == HLevel.watch)) return HLevel.watch;
  return HLevel.good;
}

String verdictText(HLevel l) => l == HLevel.bad
    ? 'Needs attention'
    : l == HLevel.watch
        ? 'Worth watching'
        : 'Looking healthy';

List<HealthItem> buildHealth(DalyClient b) {
  final items = <HealthItem>[];
  final cells = b.cells;

  if (cells.length >= 2) {
    final mn = cells.reduce(math.min), mx = cells.reduce(math.max);
    final avg = cells.reduce((a, c) => a + c) / cells.length;
    final dMv = ((mx - mn) * 1000).round();
    final lowIdx = cells.indexOf(mn) + 1, highIdx = cells.indexOf(mx) + 1;

    final bal = dMv < 40 ? HLevel.good : dMv < 100 ? HLevel.watch : HLevel.bad;
    items.add(HealthItem(
        bal,
        'Cell balance',
        '$dMv mV',
        'The gap between the highest cell (cell $highIdx) and the lowest (cell $lowIdx). ${bal == HLevel.good ? 'The cells are well matched.' : ((b.soc ?? 0) >= 95 && dMv >= 100) ? 'The pack reads full and the gap is still large, so this is a real imbalance rather than a timing effect.' : 'Cells compare best when the pack is nearly full or has rested for a while, so check again after a full charge.'}'));

    // one cell running ahead of the rest (typical at the top of a charge)
    final others = <double>[
      for (var i = 0; i < cells.length; i++)
        if (i != highIdx - 1) cells[i]
    ];
    final othersAvg = others.reduce((a, c) => a + c) / others.length;
    final ahead = ((mx - othersAvg) * 1000).round();
    if (mx >= 3.45 && ahead >= 120) {
      items.add(HealthItem(
          HLevel.bad,
          'Cell running ahead',
          'Cell $highIdx',
          'Cell $highIdx is at ${mx.toStringAsFixed(3)} V while the other cells average ${othersAvg.toStringAsFixed(3)} V. The BMS stops charging when the highest cell reaches its limit, so the other cells may never get fully charged, and the built-in balancer is too slow to close a gap this big. This is worth raising with Giant Lithium.'));
    }

    // weakest cell, using the saved history where there is enough of it
    final recent = b.log.length > 2000 ? b.log.sublist(b.log.length - 2000) : b.log;
    final counts = <int, int>{};
    var total = 0;
    for (final r in recent) {
      if (r.lowCell > 0) {
        counts[r.lowCell] = (counts[r.lowCell] ?? 0) + 1;
        total++;
      }
    }
    if (total >= 20) {
      var topIdx = counts.keys.first;
      counts.forEach((k, v) {
        if (v > counts[topIdx]!) topIdx = k;
      });
      final share = counts[topIdx]! / total;
      final topV = topIdx <= cells.length ? cells[topIdx - 1] : mn;
      final below = ((avg - topV) * 1000).round();
      final lvl = (share >= 0.8 && below >= 80)
          ? HLevel.bad
          : (share >= 0.8 && below >= 40)
              ? HLevel.watch
              : HLevel.good;
      items.add(HealthItem(
          lvl,
          'Weakest cell',
          'Cell $topIdx',
          'Cell $topIdx has been the lowest in ${(share * 100).round()}% of the last $total logged readings and sits $below mV below the pack average. ${lvl == HLevel.good ? 'No single cell is consistently lagging.' : 'A cell that always lags usually holds a little less charge than the others, which limits how much of the pack you can use.'}'));
    } else {
      final below = ((avg - mn) * 1000).round();
      final lvl = below >= 80 ? HLevel.bad : below >= 40 ? HLevel.watch : HLevel.good;
      items.add(HealthItem(
          lvl,
          'Weakest cell',
          'Cell $lowIdx',
          'Cell $lowIdx is the lowest right now, $below mV below the pack average. Leave the app running for a while so it can tell whether it is always the same cell.'));
    }

    // voltage limits
    var vl = HLevel.good;
    var vd = 'All cells are between ${mn.toStringAsFixed(2)} V and ${mx.toStringAsFixed(2)} V.';
    if (mx >= 3.65) {
      vl = HLevel.bad;
      vd = 'A cell is at ${mx.toStringAsFixed(3)} V, at or above the usual 3.65 V upper limit.';
    } else if (mn <= 2.9) {
      vl = HLevel.bad;
      vd = 'A cell is down at ${mn.toStringAsFixed(3)} V, which is very low.';
    } else if (mn <= 3.0) {
      vl = HLevel.watch;
      vd = 'A cell is getting low at ${mn.toStringAsFixed(3)} V. Recharge soon.';
    }
    items.add(HealthItem(vl, 'Cell voltage range',
        '${mn.toStringAsFixed(2)} to ${mx.toStringAsFixed(2)} V', vd));
  }

  // temperature
  final t = b.temps;
  if (t.isNotEmpty) {
    final hi = t.reduce(math.max), lo = t.reduce(math.min);
    final charging = (b.avgCurrent ?? 0) > 0.3;
    var lvl = HLevel.good;
    var d = 'Normal. Roughly 5 to 45 °C is comfortable for LiFePO4, and charging should not happen below 0 °C.';
    if (hi >= 55) {
      lvl = HLevel.bad;
      d = 'Running hot. Reduce the load or improve ventilation.';
    } else if (hi >= 45) {
      lvl = HLevel.watch;
      d = 'A little warm. Keep an eye on it under heavy load or charging.';
    } else if (charging && lo < 0) {
      lvl = HLevel.bad;
      d = 'Charging below 0 °C can permanently damage lithium iron phosphate cells.';
    } else if (lo < 5) {
      lvl = HLevel.watch;
      d = 'Cold. Charging is not recommended below 0 °C.';
    } else if (t.length > 1 && hi - lo >= 8) {
      lvl = HLevel.watch;
      d = 'The two sensors differ by ${(hi - lo).toStringAsFixed(0)} °C, so one part of the pack is warmer than the other.';
    }
    items.add(HealthItem(lvl, 'Temperature',
        '${t.map((x) => x.toStringAsFixed(0)).join(' / ')} °C', d));
  }

  // protection alarms
  items.add(b.hasAlarm
      ? HealthItem(HLevel.watch, 'BMS flag', 'Set',
          'The BMS has set an internal flag (${b.activeAlarms.join(', ')}). What this flag means on your battery is not confirmed, and the original Smart BMS app shows no warning. It showed up after charging, when one cell was running high, so it may be related to that. If it stays on, mention the code to Giant Lithium.')
      : HealthItem(HLevel.good, 'Protection alarms', 'None',
          'The BMS is not reporting any warnings or protections.'));

  // rough internal resistance from how pack voltage follows current
  final iH = b.currentHistory, vH = b.cellSumHistory;
  final n = math.min(iH.length, vH.length);
  var irValue = 'Not enough data';
  var irDetail = 'Needs a clear change in load (about 3 A or more) within the last 10 minutes. Switch something on or off, then check again.';
  if (n >= 60) {
    final I = iH.sublist(iH.length - n), V = vH.sublist(vH.length - n);
    final mI = I.reduce((a, c) => a + c) / n, mV = V.reduce((a, c) => a + c) / n;
    var cov = 0.0, varI = 0.0;
    for (var k = 0; k < n; k++) {
      cov += (I[k] - mI) * (V[k] - mV);
      varI += (I[k] - mI) * (I[k] - mI);
    }
    final range = I.reduce(math.max) - I.reduce(math.min);
    if (varI > 0 && range >= 3) {
      final r = cov / varI * 1000;
      if (r > 0.5 && r < 200) {
        irValue = '${r.toStringAsFixed(1)} mΩ';
        irDetail = 'A rough estimate of the pack resistance, from how voltage moves with current over the last 10 minutes. Treat it as a trend to compare over time, not an exact figure.';
      }
    }
  }
  items.add(HealthItem(HLevel.info, 'Internal resistance (rough)', irValue, irDetail));

  if (b.cycles != null) {
    items.add(HealthItem(
        HLevel.info,
        'Charge cycles',
        '${b.cycles}',
        b.cycles! < 1000
            ? 'Low wear so far. LiFePO4 batteries are usually rated for thousands of cycles; check the figure on your spec sheet.'
            : 'Check this against the cycle rating on your spec sheet.'));
  }
  return items;
}

Widget healthTile(HealthItem i) {
  final c = levelColor(i.level);
  return Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(16),
    decoration: cardDecoration(),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(levelIcon(i.level), size: 18, color: c),
        const SizedBox(width: 8),
        Expanded(
            child: Text(i.title,
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
        Text(i.value, style: TextStyle(color: c, fontWeight: FontWeight.w700)),
      ]),
      const SizedBox(height: 8),
      Text(i.detail, style: const TextStyle(color: dim, fontSize: 13, height: 1.4)),
    ]),
  );
}

class HealthPage extends StatelessWidget {
  const HealthPage({super.key, required this.bms});
  final DalyClient bms;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          title: const Text('Battery health'), backgroundColor: Colors.transparent),
      body: Container(
        decoration: pageGradient,
        child: ListenableBuilder(
          listenable: bms,
          builder: (context, _) {
            final items = buildHealth(bms);
            final worst = overallLevel(items);
            final c = levelColor(worst);
            final flagged = items
                .where((i) => i.level == HLevel.watch || i.level == HLevel.bad)
                .length;
            return ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                      color: c.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: c.withOpacity(0.4))),
                  child: Row(children: [
                    Icon(levelIcon(worst), color: c, size: 40),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(verdictText(worst),
                            style: TextStyle(
                                fontSize: 24, fontWeight: FontWeight.w800, color: c)),
                        const SizedBox(height: 4),
                        Text(
                            flagged == 0
                                ? 'Nothing flagged right now.'
                                : '$flagged thing${flagged == 1 ? '' : 's'} to look at below.',
                            style: const TextStyle(color: dim)),
                      ]),
                    ),
                  ]),
                ),
                for (final i in items) healthTile(i),
                const SizedBox(height: 4),
                const Text(
                    'This is a guide based on what the battery reports, not a lab test. For a true capacity check, fully charge the battery, then run it down at a steady load and compare the Ah delivered with the rated capacity. If a problem keeps showing up, contact Giant Lithium.',
                    style: TextStyle(color: dim, fontSize: 12, height: 1.4)),
              ],
            );
          },
        ),
      ),
    );
  }
}

// ───────────────────────── Explorer ─────────────────────────

class ExplorerPage extends StatefulWidget {
  const ExplorerPage({super.key, required this.bms});
  final DalyClient bms;
  @override
  State<ExplorerPage> createState() => _ExplorerPageState();
}

class _ExplorerPageState extends State<ExplorerPage> {
  final startC = TextEditingController(text: '003E');
  final endC = TextEditingController(text: '00FF');
  final sizeC = TextEditingController(text: '8');
  final List<String> out = [];
  bool running = false;
  bool stop = false;

  @override
  void dispose() {
    stop = true;
    widget.bms.exploring = false;
    startC.dispose();
    endC.dispose();
    sizeC.dispose();
    super.dispose();
  }

  String _h4(int v) => v.toRadixString(16).padLeft(4, '0').toUpperCase();

  Future<void> _scan() async {
    final start = int.tryParse(startC.text.trim(), radix: 16);
    final end = int.tryParse(endC.text.trim(), radix: 16);
    final size = (int.tryParse(sizeC.text.trim()) ?? 8).clamp(1, 32).toInt();
    if (start == null || end == null || end < start || end > 0xFFFF) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Enter From and To as hex, for example 003E and 00FF.')));
      return;
    }
    setState(() {
      running = true;
      stop = false;
      out.clear();
    });
    var reg = start;
    while (reg <= end && !stop) {
      final n = math.min(size, end - reg + 1);
      final r = await widget.bms.readRegisters(reg, n);
      final d = r.data;
      String line;
      if (d != null) {
        final words = [for (var i = 0; i + 1 < d.length; i += 2) (d[i] << 8) | d[i + 1]];
        line = '${_h4(reg)}: ${words.map((w) => w.toRadixString(16).padLeft(4, '0')).join(' ')}';
      } else if (r.error != null) {
        line = '${_h4(reg)} (+$n): error code ${r.error}';
      } else {
        line = '${_h4(reg)} (+$n): no reply';
      }
      if (!mounted) return;
      setState(() => out.add(line));
      reg += n;
    }
    widget.bms.exploring = false;
    if (mounted) setState(() => running = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          title: const Text('Explore BMS data'), backgroundColor: Colors.transparent),
      body: Container(
        decoration: pageGradient,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
          children: [
            const Text(
                'Asks the battery for blocks of its internal data and shows what comes back. This is read-only: it never writes to the battery or changes any setting. Numbers are in hex.',
                style: TextStyle(color: dim, fontSize: 13, height: 1.4)),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                  child: TextField(
                      controller: startC,
                      decoration: const InputDecoration(labelText: 'From (hex)'))),
              const SizedBox(width: 12),
              Expanded(
                  child: TextField(
                      controller: endC,
                      decoration: const InputDecoration(labelText: 'To (hex)'))),
              const SizedBox(width: 12),
              Expanded(
                  child: TextField(
                      controller: sizeC,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Block size'))),
            ]),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                child: FilledButton.icon(
                  icon: Icon(running ? Icons.stop : Icons.search),
                  label: Text(running ? 'Stop' : 'Scan'),
                  onPressed: running ? () => setState(() => stop = true) : _scan,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.copy),
                  label: const Text('Copy results'),
                  onPressed: out.isEmpty
                      ? null
                      : () async {
                          await Clipboard.setData(ClipboardData(text: out.join('\n')));
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Copied. Paste it into the chat.')));
                        },
                ),
              ),
            ]),
            const SizedBox(height: 16),
            for (final l in out)
              Text(l,
                  style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      color: (l.contains('no reply') || l.contains('error')) ? dim : ink)),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────── BMS information ─────────────────────────

class BmsInfoPage extends StatefulWidget {
  const BmsInfoPage({super.key, required this.bms});
  final DalyClient bms;
  @override
  State<BmsInfoPage> createState() => _BmsInfoPageState();
}

class _BmsInfoPageState extends State<BmsInfoPage> {
  final Map<int, int> regs = {};
  bool loading = true;
  bool stop = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    stop = true;
    widget.bms.exploring = false;
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      regs.clear();
    });
    const starts = [0x0086, 0x008E, 0x0096, 0x009E, 0x00AE, 0x00B6, 0x00BE, 0x00C6];
    for (final st in starts) {
      if (stop) return;
      final r = await widget.bms.readRegisters(st, 8);
      final d = r.data;
      if (d != null) {
        for (var i = 0; i + 1 < d.length; i += 2) {
          regs[st + (i ~/ 2)] = (d[i] << 8) | d[i + 1];
        }
      }
      if (mounted) setState(() {});
    }
    widget.bms.exploring = false;
    if (mounted) setState(() => loading = false);
  }

  String _h4(int v) => v.toRadixString(16).padLeft(4, '0').toUpperCase();

  String _ascii(List<int> list) {
    final out = <int>[];
    for (final r in list) {
      final v = regs[r];
      if (v == null) continue;
      for (final c in [v >> 8, v & 0xFF]) {
        if (c >= 32 && c < 127) out.add(c);
      }
    }
    return String.fromCharCodes(out);
  }

  Widget _row(String label, String value, {String? note}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(label, style: const TextStyle(color: dim, fontSize: 13))),
            Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
          ]),
          if (note != null)
            Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(note, style: const TextStyle(color: dim, fontSize: 11))),
        ]),
      );

  Widget _card(String title, List<Widget> rows) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: cardDecoration(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(color: dim, fontSize: 13)),
          const SizedBox(height: 4),
          ...rows,
        ]),
      );

  @override
  Widget build(BuildContext context) {
    String volts(int r, double div, int dec) =>
        regs[r] == null ? '--' : '${(regs[r]! / div).toStringAsFixed(dec)} V';
    String amps(int r) =>
        regs[r] == null ? '--' : '${((regs[r]! - 30000) / 10).toStringAsFixed(0)} A';
    String temp(int r) => regs[r] == null ? '--' : '${regs[r]! - 40} °C';
    String text(List<int> l) {
      final t = _ascii(l);
      return t.isEmpty ? '--' : t;
    }

    String dateGuess() {
      final a = regs[0xCC], b = regs[0xCD];
      if (a == null || b == null) return '--';
      String two(int v) => v.toString().padLeft(2, '0');
      return '20${two(a >> 8)}-${two(a & 0xFF)}-${two(b >> 8)}';
    }

    final raw = regs.keys.toList()..sort();
    return Scaffold(
      appBar: AppBar(
          title: const Text('BMS information'), backgroundColor: Colors.transparent),
      body: Container(
        decoration: pageGradient,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
          children: [
            if (loading) const LinearProgressIndicator(),
            if (!loading && regs.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Text(
                    'No reply from the battery. Make sure it is connected, then reopen this page.',
                    style: TextStyle(color: dim)),
              ),
            if (regs.isNotEmpty) ...[
              const SizedBox(height: 12),
              _card('Hardware', [
                _row('Controller chip', text([0xB9, 0xBA, 0xBB, 0xBC])),
                _row('Version code', text([0xC9, 0xCA, 0xCB])),
                _row('Date code', dateGuess(), note: 'A guess based on the pattern.'),
              ]),
              _card('Protection limits set in the BMS', [
                _row('Cell over-voltage', volts(0x8B, 1000, 2)),
                _row('Cell under-voltage', volts(0x8D, 1000, 2)),
                _row('Pack over-voltage', volts(0x8F, 10, 1)),
                _row('Pack under-voltage', volts(0x91, 10, 1)),
                _row('Current limits', '${amps(0x96)} / ${amps(0x93)}',
                    note: 'Charge / discharge. Which is which is a guess.'),
                _row('Temperature limits',
                    '${temp(0x97)}, ${temp(0x99)}, ${temp(0x9B)}, ${temp(0x9D)}',
                    note: 'Order is not confirmed.'),
              ]),
              _card('Other values (not identified yet)', [
                for (final r in [0x86, 0x8A, 0x9F, 0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5])
                  if (regs[r] != null) _row('Register ${_h4(r)}', '${regs[r]}'),
              ]),
              Theme(
                data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('All values read (hex)',
                      style: TextStyle(color: dim, fontSize: 13)),
                  children: [
                    for (final r in raw)
                      Align(
                          alignment: Alignment.centerLeft,
                          child: Text('${_h4(r)}: ${_h4(regs[r]!)}',
                              style: const TextStyle(
                                  fontFamily: 'monospace', fontSize: 11, color: dim))),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                  'Read from the battery. The labels are my best reading of the Daly data layout and are not confirmed, so check anything important with Giant Lithium.',
                  style: TextStyle(color: dim, fontSize: 12, height: 1.4)),
            ],
          ],
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.icon, this.text, this.color);
  final IconData icon;
  final String text;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
            color: color.withOpacity(0.12),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withOpacity(0.35))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Flexible(child: Text(text, style: TextStyle(color: color, fontSize: 13))),
        ]),
      );
}

class _LinePainter extends CustomPainter {
  _LinePainter(this.data, this.color, {this.minV, this.maxV});
  final List<double> data;
  final Color color;
  final double? minV, maxV;

  @override
  void paint(Canvas canvas, Size size) {
    if (data.length < 2) return;
    final lo = minV ?? data.reduce(math.min);
    var hi = maxV ?? data.reduce(math.max);
    if (hi - lo < 0.5) hi = lo + 0.5;
    double y(double v) => size.height - 4 - ((v - lo) / (hi - lo)) * (size.height - 8);
    final dx = size.width / (data.length - 1);
    final path = Path()..moveTo(0, y(data[0]));
    for (var i = 1; i < data.length; i++) {
      path.lineTo(i * dx, y(data[i]));
    }
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color.withOpacity(0.25), color.withOpacity(0.0)],
          ).createShader(Offset.zero & size));
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round
          ..color = color);
  }

  @override
  bool shouldRepaint(_LinePainter o) => true;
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
        padding: const EdgeInsets.all(12),
        decoration: cardDecoration(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                  color: accent.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(9)),
              child: Icon(icon, size: 16, color: accent),
            ),
            const SizedBox(width: 8),
            Flexible(
                child: Text(label,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: dim, fontSize: 13))),
          ]),
          const SizedBox(height: 6),
          Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(value,
                    style: TextStyle(
                        fontSize: 27,
                        fontWeight: FontWeight.w700,
                        color: valueColor,
                        fontFeatures: tabular)),
                const SizedBox(width: 4),
                Text(unit, style: const TextStyle(color: dim, fontSize: 15)),
              ]),
        ]),
      );
}

Color _shift(Color c, double deg) {
  final h = HSLColor.fromColor(c);
  return h.withHue((h.hue + deg) % 360).toColor();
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
    final c = rect.center;
    final r = rect.width / 2;

    // soft inner glow
    canvas.drawCircle(
        c,
        r - stroke,
        Paint()
          ..shader = RadialGradient(
            colors: [color.withOpacity(0.18), color.withOpacity(0.0)],
          ).createShader(Rect.fromCircle(center: c, radius: r - stroke)));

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
            ..color = color.withOpacity(0.32)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16));
      final shader = SweepGradient(
        startAngle: 0,
        endAngle: sweep,
        colors: [_shift(color, -38), color],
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
      if (frac < 0.995) {
        final e = start + sweep;
        canvas.drawCircle(c + Offset(math.cos(e), math.sin(e)) * r, 4.5,
            Paint()..color = Colors.white.withOpacity(0.95));
      }
    }

    // tick at the sleep level
    final a = start + reserveSweep;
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
