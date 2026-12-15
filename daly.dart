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

  Future<void> start() async {
    if (_starting) return;
    _starting = true;
    try {
      status = 'Connecting…';
      _notify();
      await device.connect(timeout: const Duration(seconds: 15));
      status = 'Reading services…';
      _notify();
      final services = await device.discoverServices();
      final s = services.firstWhere((x) => x.uuid == _svc,
          orElse: () => throw 'Service FFF0 not found on this device');
      _rx = s.characteristics.firstWhere((c) => c.uuid == _rxUuid);
      _tx = s.characteristics.firstWhere((c) => c.uuid == _txUuid);
      await _rx!.setNotifyValue(true);
      await _rxSub?.cancel();
      _rxSub = _rx!.onValueReceived.listen(_onData);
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
    if (!connected || _tx == null) return;
    try {
      await _tx!.write(_frame(0x90), withoutResponse: true);
      await Future.delayed(const Duration(milliseconds: 200));
      await _tx!.write(_frame(0x93), withoutResponse: true);
    } catch (e) {
      status = 'Write failed: $e';
      _notify();
    }
  }

  void _onData(List<int> data) {
    _buf.addAll(data);
    while (true) {
      final start = _buf.indexOf(0xA5);
      if (start < 0) {
        _buf.clear();
        return;
      }
      if (start > 0) _buf.removeRange(0, start);
      if (_buf.length < 13) return;
      final frame = _buf.sublist(0, 13);
      _buf.removeRange(0, 13);
      var sum = 0;
      for (var i = 0; i < 12; i++) {
        sum += frame[i];
      }
      if ((sum & 0xFF) != frame[12]) continue; // bad checksum, resync
      _handle(frame);
    }
  }

  void _handle(List<int> f) {
    final hex = f.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
    rawLog.insert(0, hex);
    if (rawLog.length > 12) rawLog.removeLast();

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
