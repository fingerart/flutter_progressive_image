import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'speed_meter.dart';

enum _Sign {
  jpeg(<int>[0xFF, 0xD8]),
  gif(<int>[0x47, 0x49, 0x46, 0x38, 0x39, 0x61]),
  png(<int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
  ;

  const _Sign(this._marker);

  final List<int> _marker;
}

///
const _jpegFileFormat = <int>[0xFF, 0xD8];
const _jpegSOF2 = <int>[0xFF, 0xC4];
const _jpegSOS = <int>[0xFF, 0xDA];
const _jpegEOI = <int>[0xFF, 0xD9];

/// https://www.rfc-editor.org/rfc/rfc2083.html
///
/// ```
/// +----+----+----+----+----+----+----+----+
/// |                 sig                   |
/// +----+----+----+----+----+----+----+----+
/// |Chunk...                               |
/// +----+----+----+----+----+----+----+----+
/// |   chunk length    |     chunk type    |
/// |           chunk data...               |
/// |         |     CRC           | Chunk...|
/// +----+----+----+----+----+----+----+----+
/// ```
///
/// 判断是否支持渐进式：
/// ```
/// IHDR chunk data
/// +----+----+----+----+----+----+----+----+
/// |      Width        |      Height       |
/// |    |    |    |    |    |
/// +----+----+----+----+-^--+
///                       |
///                       +---- Interlace method
/// ```
///
/// 判断文件结束：IEND chunk
const _pngFileFormat = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

const _gifFileFormat = <int>[0x47, 0x49, 0x46, 0x38, 0x39, 0x61];
const _gifEOI = <int>[0x3B];

typedef DetectResult = (int state, List<int>? detectAt);

class ProgressiveConverter extends Converter<List<int>, Uint8List> {
  const ProgressiveConverter();

  @override
  Uint8List convert(List<int> input) => Uint8List.fromList(input);

  @override
  Sink<List<int>> startChunkedConversion(Sink<Uint8List> sink) {
    return ProgressiveConverterSink(sink);
  }
}

class ProgressiveConverterSink extends ByteConversionSinkBase {
  final _speedMetrics = SpeedMetrics();
  final Sink<Uint8List> _target;
  final _chunks = <int>[];
  late int _maxMarkerLen;
  int _contentLength = 0;
  _Phase? _phase = _Phase.phaseSignature;
  int _detectPos = 0;

  ProgressiveConverterSink(this._target) {
    // 保证长度有序性
    assert(() {
      for (int i = 1; i < _Sign.values.length; i++) {
        if (_Sign.values[i - 1]._marker.length >
            _Sign.values[i]._marker.length) {
          throw Exception('$_Sign[${i - 1}]>[$i]');
        }
      }
      return true;
    }());
    _maxMarkerLen = _Sign.values.last._marker.length;
  }

  @override
  void add(List<int> chunk) {
    _chunks.addAll(chunk);
    _contentLength += chunk.length;
    _speedMetrics.metrics(chunk.length);

    print('Speed: ${(_speedMetrics.bytePerSec / 1000).toStringAsFixed(1)}kB/s');

    switch (_phase) {
      case _Phase.phaseSignature:
        if (_Sign.jpeg._marker.length <= _chunks.length &&
            _equal(_Sign.jpeg._marker, _chunks, dstStart: 0)) {
          _detectPos = _Sign.jpeg._marker.length;
          _phase = _Phase.phaseJpegSOS;
          break;
        } else if (_Sign.gif._marker.length <= _chunks.length &&
            _equal(_Sign.gif._marker, _chunks, dstStart: 0)) {
          throw UnsupportedError('未实现');
        } else if (_Sign.png._marker.length <= _chunks.length &&
            _equal(_Sign.png._marker, _chunks, dstStart: 0)) {
          _detectPos = _Sign.png._marker.length;
          _phase = _Phase.phasePngChunks;
          break;
        }

        // 不受支持的图片格式
        if (_maxMarkerLen <= _chunks.length) {
          _phase = null;
        }
      case _Phase.phaseJpegSOS:
        var (newPos, markerPos) = detectMarkerPos(
          _jpegSOS,
          _chunks,
          start: _detectPos,
        );
        _detectPos = newPos;
        if (markerPos != -1) {
          _emit(markerPos, append: _jpegEOI);
        }
        break;
      case _Phase.phasePngChunks:
        break;
      case null:
    }
  }

  @override
  void close() {
    _emit(_contentLength);
    _chunks.clear();
    _target.close();
    _speedMetrics.dispose();
  }

  @pragma('vm:prefer-inline')
  void _emit(int endPos, {List<int>? append}) {
    if (_chunks.isEmpty) return;

    var chunks =
        _chunks.length == endPos ? _chunks : _chunks.sublist(0, endPos);
    if (append != null) {
      chunks = List.of(chunks)..addAll(append);
    }
    Uint8List bytes = Uint8List.fromList(chunks);

    print(
        'emit progressive frame: ${bytes.length} - ${DateTime.now().millisecondsSinceEpoch}');
    _target.add(bytes);
  }

  /// 检测标记位置
  (int newPos, int markerPos) detectMarkerPos(
    List<int> src,
    List<int> dst, {
    required int start,
  }) {
    int newPos = start,
        markerPos = -1,
        srcLen = src.length,
        dstLen = dst.length,
        srcFirst = src.first;
    assert(dstLen - start >= srcLen);

    while (srcLen <= (dstLen - start)) {
      if (srcFirst != dst[start] || !_equal(src, dst, dstStart: start)) {
        start++;
        newPos = start;
        continue;
      }

      markerPos = start;
      newPos = start + srcLen;
      break;
    }

    return (newPos, markerPos);
  }

  /// 消耗指定长度的数据
  @pragma('vm:prefer-inline')
  void untilLength(int length) {}

  /// 指定[src]与[dst]的某个位置相等
  @pragma('vm:prefer-inline')
  bool _equal(List<int> src, List<int> dst, {int dstStart = 0}) {
    if (src.length > (dst.length - dstStart)) return false;
    for (int i = 0; i < src.length; i++) {
      if (src[i] != dst[dstStart + i]) {
        return false;
      }
    }
    return true;
  }
}

enum _Phase {
  phaseSignature,
  phasePngChunks,
  phaseJpegSOS,
}
