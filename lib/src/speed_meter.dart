import 'dart:async';

class SpeedMetrics {
  /// 延迟启动
  final bool lazy;
  Timer? _timer;

  /// 字节每秒
  int _bytePerSec = 0;

  int get bytePerSec => _bytePerSec;
  int _totalBytes = 0;

  SpeedMetrics({this.lazy = true}) {
    if (!lazy) _start();
  }

  void metrics(int byteCount) {
    if (_timer == null) _start();
    _totalBytes += byteCount;
    _bytePerSec = _totalBytes;
  }

  void dispose() {
    _timer?.cancel();
  }

  void _start() {
    _timer = Timer.periodic(const Duration(milliseconds: 1000), _count);
  }

  void _count([Timer? timer]) {
    _bytePerSec = _totalBytes;
    _totalBytes = 0;
  }
}
