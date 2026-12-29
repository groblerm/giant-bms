import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// Talks to a Daly-protocol BMS over BLE (service FFF0, notify FFF1, write FFF2).
class DalyClient extends ChangeNotifier {
  DalyClient(this.device);

  final BluetoothDevice device;
  static final Guid _svc = Guid('FFF0');
  static final Guid _rxUuid = Guid('FFF1');
  static final Guid _txUuid = Guid('FFF2');

  // Settings (set from the UI)
  double reservePercent = 20; // battery sleeps at this level
  double capacityOverrideAh = 0; // 0 = estimate from BMS data

  // Live data
  double? voltage; // V
  double? current; // A, + charging, - discharging
  double? soc; // %
  double? remainingAh; // Ah (from command 0x93)
  int? chargeMos; // 1 = on
  int? dischargeMos;
  String status = 'Starting…';
  bool connected = false;
  final List<String> rawLog = [];

  BluetoothCharacteristic? _rx, _tx;
  StreamSubscription? _rxSub, _connSub;
  Timer? _timer;
  final List<int> _buf = [];
  final List<_Sample> _samples = [];
  bool _starting = false;
  bool _disposed = false;
  List<double> cells = []; // volts
  List<double> temps = []; // deg C
  int? cycles;
  double sessionAhOut = 0, sessionAhIn = 0, peakDraw = 0;
  DateTime? _lastTick;

  // alerts and alarms
  double alertPercent = 30; // 0 = off
  bool alertActive = false;
  DateTime? _lastAlert;
  bool _hadAlarm = false;
  List<int> alarmBytes = []; // 8 bytes of protection flags
  List<int> block2 = []; // raw 16-bit words of the second data block
  int _pollN = 0;

  // register explorer
  bool exploring = false;
  Completer<RegReply>? _pending;
  int _expectLen = 0;
  List<int> extraWords = []; // words at 94, 104, 106, 108, 114 (meaning unconfirmed)
  String lastFrameHex = '';

  // history log (one row every 30 s)
  final List<LogRow> log = [];
  int _lastLogSec = 0;
  final List<double> currentHistory = []; // ~1 per second, last 10 min
  final List<double> cellSumHistory = []; // sum of cell volts, same timing
  int txCount = 0, rxCount = 0;
  String lastError = '';
  bool _useRead = false, _polling = false;
  String? _mode; // 'a5' or 'modbus' once detected

  Future<void> start() async {
    if (_starting) return;
    _starting = true;
    try {
      status = 'Connecting…';
      _notify();
      await device.connect(timeout: const Duration(seconds: 15));
      try {
        await device.requestMtu(247);
      } catch (_) {}
      status = 'Reading services…';
      _notify();
      final services = await device.discoverServices();
      final s = services.firstWhere((x) => x.uuid == _svc,
          orElse: () => throw 'Service FFF0 not found on this device');
      _rx = s.characteristics.firstWhere((c) => c.uuid == _rxUuid);
      _tx = s.characteristics.firstWhere((c) => c.uuid == _txUuid);
      await _rxSub?.cancel();
      _rxSub = _rx!.onValueReceived.listen(_onData);
      await _rx!.setNotifyValue(true);
      await _connSub?.cancel();
      _connSub = device.connectionState.listen((st) {
        if (st == BluetoothConnectionState.disconnected) {
          connected = false;
          status = 'Disconnected';
          _timer?.cancel();
          _notify();
        }
      });
      connected = true;
      status = 'Connected';
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
      _poll();
    } catch (e) {
      connected = false;
      status = 'Could not connect: $e';
    } finally {
      _starting = false;
      _notify();
    }
  }

  List<int> _frame(int cmd) {
    final f = List<int>.filled(13, 0);
    f[0] = 0xA5;
    f[1] = 0x40;
    f[2] = cmd;
    f[3] = 0x08;
    var sum = 0;
    for (var i = 0; i < 12; i++) {
      sum += f[i];
    }
    f[12] = sum & 0xFF;
    return f;
  }

  Future<void> _poll() async {
    if (!connected || _tx == null || _polling || exploring) return;
    _polling = true;
    try {
      _pollN++;
      if (_pollN % 5 == 0) {
        await _tx!.write(_modbusRead(0x003E, 0x0009));
      } else {
        await _tx!.write(_modbusRead(0x0000, 0x003E));
      }
      txCount++;
      if (!_useRead && rxCount == 0 && txCount > 3) _useRead = true;
      if (_useRead) {
        await Future.delayed(const Duration(milliseconds: 400));
        final v = await _rx!.read();
        _onData(v);
      }
    } catch (e) {
      lastError = '$e';
    } finally {
      _polling = false;
      _notify();
    }
  }

  List<int> _modbusRead(int reg, int count) {
    final f = [0xD2, 0x03, reg >> 8, reg & 0xFF, count >> 8, count & 0xFF];
    final c = _crc16(f);
    return [...f, c & 0xFF, c >> 8];
  }

  int _crc16(List<int> d) {
    var crc = 0xFFFF;
    for (final b in d) {
      crc ^= b;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1;
      }
    }
    return crc & 0xFFFF;
  }

  void _onData(List<int> data) {
    rxCount++;
    final hex = data.take(40).map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
    rawLog.insert(0, 'rx(${data.length}) $hex');
    if (rawLog.length > 12) rawLog.removeLast();
    _buf.addAll(data);
    while (_buf.isNotEmpty) {
      final i = _buf.indexWhere((b) => b == 0xA5 || b == 0xD2);
      if (i < 0) {
        _buf.clear();
        break;
      }
      if (i > 0) _buf.removeRange(0, i);
      if (_buf[0] == 0xA5) {
        if (_buf.length < 13) break;
        final frame = _buf.sublist(0, 13);
        var sum = 0;
        for (var k = 0; k < 12; k++) {
          sum += frame[k];
        }
        if ((sum & 0xFF) == frame[12]) {
          _buf.removeRange(0, 13);
          _mode = 'a5';
          _handle(frame);
        } else {
          _buf.removeAt(0);
        }
      } else {
        if (_buf.length < 3) break;
        if (_buf[1] == 0x83) {
          if (_buf.length < 5) break;
          final ef = _buf.sublist(0, 5);
          final ecrc = _crc16(ef.sublist(0, 3));
          if ((ecrc & 0xFF) == ef[3] && (ecrc >> 8) == ef[4]) {
            _buf.removeRange(0, 5);
            final pend = _pending;
            if (pend != null && !pend.isCompleted) pend.complete(RegReply(null, ef[2]));
          } else {
            _buf.removeAt(0);
          }
          continue;
        }
        if (_buf[1] != 0x03 || _buf[2] > 200 || _buf[2] == 0) {
          _buf.removeAt(0);
          continue;
        }
        final total = 3 + _buf[2] + 2;
        if (_buf.length < total) break;
        final frame = _buf.sublist(0, total);
        final crc = _crc16(frame.sublist(0, total - 2));
        if ((crc & 0xFF) == frame[total - 2] && (crc >> 8) == frame[total - 1]) {
          _buf.removeRange(0, total);
          final payload = frame.sublist(3, total - 2);
          final pend = _pending;
          if (pend != null && !pend.isCompleted && payload.length == _expectLen) {
            pend.complete(RegReply(payload, null));
          } else {
            _mode = 'modbus';
            _handleModbus(payload);
          }
        } else {
          _buf.removeAt(0);
        }
      }
    }
    _notify();
  }

  void _handleModbus(List<int> p) {
    if (p.length == 18) {
      _handleBlock2(p);
      return;
    }
    if (p.length < 100) return;
    if (p.length >= 124) {
      alarmBytes = p.sublist(116, 124);
      extraWords = [for (final i in [94, 104, 106, 108, 114]) (p[i] << 8) | p[i + 1]];
      lastFrameHex = p.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
    }
    int u16(int i) => (p[i] << 8) | p[i + 1];
    voltage = u16(80) / 10.0;
    current = (u16(82) - 30000) / 10.0;
    soc = u16(84) / 10.0;
    final nowT = DateTime.now();
    if (_lastTick != null) {
      final dtH = nowT.difference(_lastTick!).inMilliseconds / 3600000.0;
      if (dtH < 0.002) {
        if (current! < 0) {
          sessionAhOut += -current! * dtH;
        } else {
          sessionAhIn += current! * dtH;
        }
      }
    }
    _lastTick = nowT;
    if (-current! > peakDraw) peakDraw = -current!;
    final rem = u16(96) / 10.0;
    if (soc! > 5 && rem > 0 && rem / (soc! / 100) < 1000) remainingAh = rem;
    final nCells = u16(98).clamp(0, 32).toInt();
    if (nCells > 0 && p.length >= nCells * 2) {
      cells = [for (var i = 0; i < nCells; i++) u16(i * 2) / 1000.0];
    }
    final nTemps = u16(100).clamp(0, 8).toInt();
    temps = [for (var i = 0; i < nTemps; i++) u16(64 + i * 2) - 40.0];
    cycles = u16(102);
    currentHistory.add(current!);
    if (currentHistory.length > 600) currentHistory.removeAt(0);
    cellSumHistory.add(cells.isEmpty ? (voltage ?? 0) : cells.reduce((a, b) => a + b));
    if (cellSumHistory.length > 600) cellSumHistory.removeAt(0);

    // history log
    final nowSec = nowT.millisecondsSinceEpoch ~/ 1000;
    if (nowSec - _lastLogSec >= 30) {
      _lastLogSec = nowSec;
      var lowIdx = 0, dMv = 0;
      if (cells.isNotEmpty) {
        final cmn = cells.reduce(math.min), cmx = cells.reduce(math.max);
        dMv = ((cmx - cmn) * 1000).round();
        lowIdx = cells.indexOf(cmn) + 1;
      }
      log.add(LogRow(nowSec, soc!, voltage!, current!,
          temps.isEmpty ? 0 : temps.reduce(math.max),
          delta: dMv, lowCell: lowIdx));
      if (log.length > 10000) log.removeRange(0, log.length - 10000);
    }

    // low-charge alert
    if (alertPercent > 0 && soc! <= alertPercent) {
      alertActive = true;
      if (_lastAlert == null ||
          nowT.difference(_lastAlert!) > const Duration(minutes: 5)) {
        _lastAlert = nowT;
        HapticFeedback.vibrate();
        Future.delayed(const Duration(milliseconds: 600), HapticFeedback.vibrate);
      }
    } else if (soc! > alertPercent + 2) {
      alertActive = false;
      _lastAlert = null;
    }
    final alarmNow = hasAlarm;
    _hadAlarm = alarmNow;
    _samples.add(_Sample(DateTime.now(), current!));
    final cutoff = DateTime.now().subtract(const Duration(seconds: 45));
    _samples.removeWhere((s) => s.t.isBefore(cutoff));
  }

  void _handle(List<int> f) {
    int u16(int i) => (f[i] << 8) | f[i + 1];
    switch (f[2]) {
      case 0x90:
        voltage = u16(4) / 10.0;
        current = (u16(8) - 30000) / 10.0;
        soc = u16(10) / 10.0;
        _samples.add(_Sample(DateTime.now(), current!));
        final cutoff = DateTime.now().subtract(const Duration(seconds: 45));
        _samples.removeWhere((s) => s.t.isBefore(cutoff));
        break;
      case 0x93:
        chargeMos = f[5];
        dischargeMos = f[6];
        final mAh = (f[8] << 24) | (f[9] << 16) | (f[10] << 8) | f[11];
        remainingAh = mAh / 1000.0;
        break;
    }
    _notify();
  }

  /// Read-only request for [count] registers starting at [reg].
  Future<RegReply> readRegisters(int reg, int count) async {
    exploring = true;
    var waited = 0;
    while (_polling && waited < 3000) {
      await Future.delayed(const Duration(milliseconds: 100));
      waited += 100;
    }
    if (!connected || _tx == null) return RegReply(null, null);
    final c = Completer<RegReply>();
    _pending = c;
    _expectLen = count * 2;
    try {
      await _tx!.write(_modbusRead(reg, count));
      return await c.future.timeout(const Duration(milliseconds: 1500),
          onTimeout: () => RegReply(null, null));
    } catch (e) {
      return RegReply(null, null);
    } finally {
      _pending = null;
    }
  }

  void _handleBlock2(List<int> p) {
    final words = [for (var i = 0; i < 9; i++) (p[i * 2] << 8) | p[i * 2 + 1]];
    block2 = words;
    // Tentative: first two words look like charge / discharge switch states.
    chargeMos = words[0] <= 1 ? words[0] : null;
    dischargeMos = words[1] <= 1 ? words[1] : null;
  }

  bool get hasAlarm => alarmBytes.any((b) => b != 0);

  /// The BMS raises flags in 8 bytes. Their meaning on this battery is not
  /// confirmed, so they are shown as a code instead of guessed names.
  List<String> get activeAlarms => hasAlarm
      ? ['code ${alarmBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')}']
      : <String>[];

  // ---- history log helpers ----
  String encodeLog() => log
      .map((r) =>
          '${r.t},${r.soc.toStringAsFixed(1)},${r.v.toStringAsFixed(1)},${r.a.toStringAsFixed(1)},${r.temp.toStringAsFixed(0)},${r.delta},${r.lowCell}')
      .join(';');

  void loadLog(String s) {
    log.clear();
    if (s.isEmpty) return;
    for (final part in s.split(';')) {
      final f = part.split(',');
      if (f.length != 5 && f.length != 7) continue;
      final t = int.tryParse(f[0]);
      final a = double.tryParse(f[1]);
      final b = double.tryParse(f[2]);
      final c = double.tryParse(f[3]);
      final d = double.tryParse(f[4]);
      if (t == null || a == null || b == null || c == null || d == null) continue;
      log.add(LogRow(t, a, b, c, d,
          delta: f.length == 7 ? (int.tryParse(f[5]) ?? 0) : 0,
          lowCell: f.length == 7 ? (int.tryParse(f[6]) ?? 0) : 0));
    }
  }

  String csv(int hours) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final b = StringBuffer('time,charge_percent,volts,amps,temp_c,delta_mv,lowest_cell\n');
    for (final r in log) {
      if (hours == 0 || r.t >= now - hours * 3600) {
        final time = DateTime.fromMillisecondsSinceEpoch(r.t * 1000).toIso8601String();
        b.writeln('$time,${r.soc.toStringAsFixed(1)},${r.v.toStringAsFixed(1)},${r.a.toStringAsFixed(1)},${r.temp.toStringAsFixed(0)},${r.delta},${r.lowCell}');
      }
    }
    return b.toString();
  }

  /// Current averaged over the last ~45 s, to keep the estimate steady.
  double? get avgCurrent {
    if (_samples.isEmpty) return null;
    return _samples.map((s) => s.a).reduce((a, b) => a + b) / _samples.length;
  }

  double? get ratedAh {
    if (capacityOverrideAh > 0) return capacityOverrideAh;
    if (remainingAh != null && soc != null && soc! > 5) {
      return remainingAh! / (soc! / 100);
    }
    return null;
  }

  /// Hours until the reserve level when discharging; null if not applicable.
  double? get hoursToReserve {
    final a = avgCurrent, cap = ratedAh;
    if (a == null || cap == null || a > -0.3) return null;
    final rem = remainingAh ?? (soc ?? 0) / 100 * cap;
    final usable = rem - cap * reservePercent / 100;
    if (usable <= 0) return 0;
    return usable / -a;
  }

  /// Hours until full when charging; null if not applicable.
  double? get hoursToFull {
    final a = avgCurrent, cap = ratedAh;
    if (a == null || cap == null || a < 0.3) return null;
    final rem = remainingAh ?? (soc ?? 0) / 100 * cap;
    return ((cap - rem) / a).clamp(0, 999).toDouble();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> shutdown() async {
    _disposed = true;
    _timer?.cancel();
    await _rxSub?.cancel();
    await _connSub?.cancel();
    try {
      await device.disconnect();
    } catch (_) {}
  }
}

class _Sample {
  _Sample(this.t, this.a);
  final DateTime t;
  final double a;
}

class LogRow {
  LogRow(this.t, this.soc, this.v, this.a, this.temp, {this.delta = 0, this.lowCell = 0});
  final int t; // seconds since epoch
  final double soc, v, a, temp;
  final int delta; // cell imbalance in mV
  final int lowCell; // 1-based number of the lowest cell, 0 = unknown
}

class RegReply {
  RegReply(this.data, this.error);
  final List<int>? data;
  final int? error; // Modbus exception code, if the battery refused
}
