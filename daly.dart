import 'dart:async';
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
  final List<double> currentHistory = []; // ~1 per second, last 10 min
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
    if (!connected || _tx == null || _polling) return;
    _polling = true;
    try {
      await _tx!.write(_modbusRead(0x0000, 0x003E));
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
          _mode = 'modbus';
          _handleModbus(frame.sublist(3, total - 2));
        } else {
          _buf.removeAt(0);
        }
      }
    }
    _notify();
  }

  void _handleModbus(List<int> p) {
    if (p.length < 100) return;
    int u16(int i) => (p[i] << 8) | p[i + 1];
    voltage = u16(80) / 10.0;
    current = (u16(82) - 30000) / 10.0;
    soc = u16(84) / 10.0;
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
