/// 流式 PNG 编码器：逐行写入 RGBA 像素，边压缩边产出 PNG 字节。
///
/// 「生成长图」导出超长海报时，如果一次性 `toImage(pixelRatio)` 再
/// `toByteData(png)`，整张位图会同时驻留显存/内存，只能靠压低倍率来保平安，
/// 图就糊了。这里把海报按条带栅格化后立刻编码进 zlib 流，峰值内存只跟单条带
/// 有关，于是无论多长都可以按固定宽度导出。
///
/// 只实现 PNG 必需子集：8bit RGBA、无隔行、首行 None、其余行 Up 过滤。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 把 RGBA 扫描行编码成一张完整 PNG。
class PngStreamEncoder {
  PngStreamEncoder({
    required this.width,
    required this.height,
    int compressionLevel = 4,
  }) : assert(width > 0),
       assert(height > 0),
       assert(compressionLevel >= -1 && compressionLevel <= 9) {
    _out.add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    final header = Uint8List(13);
    final view = ByteData.sublistView(header);
    view.setUint32(0, width);
    view.setUint32(4, height);
    header[8] = 8; // 位深
    header[9] = 6; // 颜色类型：真彩 + alpha
    header[10] = 0; // 压缩方法
    header[11] = 0; // 过滤方法
    header[12] = 0; // 不隔行
    _writeChunk('IHDR', header);
    _zlib = ZLibEncoder(
      level: compressionLevel,
    ).startChunkedConversion(_CallbackSink(_collectCompressed));
  }

  final int width;
  final int height;

  final BytesBuilder _out = BytesBuilder(copy: false);
  final BytesBuilder _idat = BytesBuilder(copy: false);
  late final ByteConversionSink _zlib;

  Uint8List? _previous;
  Uint8List? _filtered;
  int _rows = 0;
  bool _finished = false;

  static const int _idatChunkSize = 1 << 20;

  /// 追加 [rowCount] 行 RGBA 像素（每行 `width * 4` 字节，行内按 R,G,B,A 排列）。
  ///
  /// 可以按条带分多次调用，只要累计行数正好等于 [height]。数据不足或超出行数
  /// 会直接抛错，避免悄悄导出一张缺行/串行的图。
  void addRgbaRows(Uint8List rgba, {int? rowCount}) {
    if (_finished) throw StateError('PNG 已经结束，不能再写入像素');
    final rowBytes = width * 4;
    final rows = rowCount ?? rgba.length ~/ rowBytes;
    if (rows < 0 || _rows + rows > height) {
      throw ArgumentError('写入行数超过 PNG 高度（$height）');
    }
    if (rgba.length < rows * rowBytes) {
      throw ArgumentError(
        'RGBA 数据不足：需要 ${rows * rowBytes} 字节，实际 ${rgba.length} 字节',
      );
    }
    final previous = _previous ??= Uint8List(rowBytes);
    final filtered = _filtered ??= Uint8List(rowBytes + 1);
    var offset = 0;
    for (var row = 0; row < rows; row++) {
      if (_rows == 0) {
        filtered[0] = 0; // None
        filtered.setRange(1, rowBytes + 1, rgba, offset);
      } else {
        filtered[0] = 2; // Up：与上一行做差，纯色/文字区域会变成大片 0，压缩率更高
        for (var i = 0; i < rowBytes; i++) {
          filtered[i + 1] = (rgba[offset + i] - previous[i]) & 0xFF;
        }
      }
      previous.setRange(0, rowBytes, rgba, offset);
      _zlib.add(filtered);
      _rows++;
      offset += rowBytes;
    }
  }

  /// 收尾并返回完整 PNG 字节。未写满 [height] 行时抛错。
  Uint8List finish() {
    if (_finished) throw StateError('PNG 已经结束');
    if (_rows != height) {
      throw StateError('PNG 行数不足：已写入 $_rows 行，需要 $height 行');
    }
    _finished = true;
    _zlib.close();
    _flushIdat();
    _writeChunk('IEND', const []);
    return _out.takeBytes();
  }

  void _collectCompressed(List<int> data) {
    if (data.isEmpty) return;
    _idat.add(data);
    if (_idat.length >= _idatChunkSize) _flushIdat();
  }

  void _flushIdat() {
    if (_idat.isEmpty) return;
    _writeChunk('IDAT', _idat.takeBytes());
  }

  void _writeChunk(String type, List<int> data) {
    final typeBytes = ascii.encode(type);
    _out.add(_uint32(data.length));
    _out.add(typeBytes);
    _out.add(data);
    var crc = _crc32Update(0xFFFFFFFF, typeBytes);
    crc = _crc32Update(crc, data);
    _out.add(_uint32(crc ^ 0xFFFFFFFF));
  }

  static Uint8List _uint32(int value) {
    final bytes = Uint8List(4);
    ByteData.sublistView(bytes).setUint32(0, value);
    return bytes;
  }
}

/// 把任意 `Sink<List<int>>` 适配给 zlib 的分块编码器。
class _CallbackSink implements Sink<List<int>> {
  _CallbackSink(this._onData);

  final void Function(List<int>) _onData;

  @override
  void add(List<int> data) => _onData(data);

  @override
  void close() {}
}

final List<int> _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
  }
  return c;
}, growable: false);

int _crc32Update(int crc, List<int> data) {
  var c = crc;
  for (var i = 0; i < data.length; i++) {
    c = _crcTable[(c ^ data[i]) & 0xFF] ^ (c >>> 8);
  }
  return c & 0xFFFFFFFF;
}
