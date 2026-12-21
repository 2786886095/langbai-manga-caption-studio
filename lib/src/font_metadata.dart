import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;

/// Reads single-face SFNT TTF/OTF metadata without rendering or networking.
/// Imported collections are deliberately rejected: v1 identities are face0.
///
/// Also inspects TrueType `loca`/`glyf` outlines and OpenType `fvar` weight
/// axes so both bundled and user-imported fonts automatically guard against:
/// 1. Empty 0-contour glyphs mapped to printing code points (silent blanks);
/// 2. Inverted-hole contour winding defects (solid black blocks like `回`);
/// 3. Ultra-thin default Variable Font weights (`wght` default 100/200).
class SfntFontMetadata {
  SfntFontMetadata._(
    this.family,
    this.subfamily,
    this.postScriptName,
    this.glyphCount,
    this._bytes,
    this._cmaps, {
    Uint8List? emptyGlyphBits,
    Set<int> invertedHoleGlyphIds = const <int>{},
    this.hasWghtAxis = false,
    this.wghtMin = 400,
    this.wghtDefault = 400,
    this.wghtMax = 400,
  })  : _emptyGlyphBits = emptyGlyphBits,
        _invertedHoleGlyphIds = invertedHoleGlyphIds;

  final String family;
  final String subfamily;
  final String postScriptName;
  final int glyphCount;
  final ByteData _bytes;
  final List<({int start, int end, int format})> _cmaps;
  final Uint8List? _emptyGlyphBits;
  final Set<int> _invertedHoleGlyphIds;
  final bool hasWghtAxis;
  final double wghtMin;
  final double wghtDefault;
  final double wghtMax;

  /// Number of glyphs in this font with detected inverted-hole winding defects.
  int get invertedHoleGlyphCount => _invertedHoleGlyphIds.length;

  /// Clamps a target variable `wght` axis value into this font's valid range,
  /// or returns `null` for static (non-variable) fonts.
  double? recommendedWght({double target = 600.0}) =>
      hasWghtAxis ? target.clamp(wghtMin, wghtMax).toDouble() : null;

  bool _isEmptyGlyphId(int glyph) {
    final bits = _emptyGlyphBits;
    if (bits == null || glyph <= 0 || glyph >= glyphCount) return false;
    return (bits[glyph >> 3] & (1 << (glyph & 7))) != 0;
  }

  int glyphIdFor(int rune) {
    for (final map in _cmaps) {
      final glyph = _glyph(map, rune);
      if (glyph > 0 && glyph < glyphCount) return glyph;
    }
    return 0;
  }

  bool hasGlyph(int rune) {
    final glyph = glyphIdFor(rune);
    if (glyph <= 0) return false;
    if (!_isNonPrinting(rune) && _isEmptyGlyphId(glyph)) return false;
    return true;
  }

  /// Returns `true` when [rune] maps to a glyph whose TrueType outline has an
  /// inverted-hole winding defect (renders as a solid black block like `回`).
  bool hasInvertedHole(int rune) {
    if (_isNonPrinting(rune)) return false;
    final glyph = glyphIdFor(rune);
    if (glyph <= 0) return false;
    return _invertedHoleGlyphIds.contains(glyph);
  }

  /// Returns `true` when [rune] maps to a printing character whose glyph has
  /// zero contours (empty shell that suppresses Skia fallback).
  bool isEmptyGlyph(int rune) {
    if (_isNonPrinting(rune)) return false;
    final glyph = glyphIdFor(rune);
    if (glyph <= 0) return false;
    return _isEmptyGlyphId(glyph);
  }

  /// Returns `true` when [rune] maps to a glyph whose TrueType outline will
  /// render visually broken (either an inverted-hole solid black block, or a
  /// zero-contour empty glyph mapped to a printing character that would
  /// otherwise suppress Skia font fallback and render blank space).
  bool hasDefectiveOutline(int rune) {
    if (_isNonPrinting(rune)) return false;
    final glyph = glyphIdFor(rune);
    if (glyph <= 0) return false;
    return _invertedHoleGlyphIds.contains(glyph) || _isEmptyGlyphId(glyph);
  }

  List<int> missingCodePoints(String text) => {
        for (final rune in text.runes)
          if (!_isNonPrinting(rune) && !hasGlyph(rune)) rune,
      }.toList(growable: false);

  int _glyph(({int start, int end, int format}) map, int rune) {
    final start = map.start;
    if (map.format == 12) {
      var low = 0;
      var high = _bytes.getUint32(start + 12) - 1;
      while (low <= high) {
        final middle = (low + high) ~/ 2;
        final offset = start + 16 + middle * 12;
        final first = _bytes.getUint32(offset);
        final last = _bytes.getUint32(offset + 4);
        if (rune < first) {
          high = middle - 1;
        } else if (rune > last) {
          low = middle + 1;
        } else {
          return _bytes.getUint32(offset + 8) + rune - first;
        }
      }
    } else if (map.format == 4 && rune <= 0xffff) {
      final count = _bytes.getUint16(start + 6) ~/ 2;
      final ends = start + 14;
      final starts = ends + count * 2 + 2;
      final deltas = starts + count * 2;
      final ranges = deltas + count * 2;
      var low = 0;
      var high = count - 1;
      while (low <= high) {
        final i = (low + high) >> 1;
        final last = _bytes.getUint16(ends + i * 2);
        if (rune > last) {
          low = i + 1;
          continue;
        }
        final first = _bytes.getUint16(starts + i * 2);
        if (rune < first) {
          high = i - 1;
          continue;
        }
        final delta = _bytes.getInt16(deltas + i * 2);
        final rangeOffset = _bytes.getUint16(ranges + i * 2);
        if (rangeOffset == 0) return (rune + delta) & 0xffff;
        final offset = ranges + i * 2 + rangeOffset + (rune - first) * 2;
        if (offset + 2 > map.end) return 0;
        final glyph = _bytes.getUint16(offset);
        return glyph == 0 ? 0 : (glyph + delta) & 0xffff;
      }
    } else if (map.format == 0 && rune <= 255) {
      return _bytes.getUint8(start + 6 + rune);
    }
    return 0;
  }
}

bool _isNonPrinting(int rune) =>
    rune <= 0x20 ||
    rune == 0x7f ||
    rune == 0x00a0 ||
    rune == 0x00ad ||
    rune == 0x034f ||
    rune == 0x115f ||
    rune == 0x1160 ||
    rune == 0x1680 ||
    rune == 0x180e ||
    (rune >= 0x2000 && rune <= 0x200f) ||
    (rune >= 0x2028 && rune <= 0x202f) ||
    rune == 0x205f ||
    (rune >= 0x2060 && rune <= 0x206f) ||
    rune == 0x2800 ||
    rune == 0x3000 ||
    rune == 0x3164 ||
    rune == 0xffa0 ||
    rune == 0xfeff ||
    (rune >= 0xfe00 && rune <= 0xfe0f) ||
    (rune >= 0xe0020 && rune <= 0xe007f) ||
    (rune >= 0xe0100 && rune <= 0xe01ef);

SfntFontMetadata inspectFont(Uint8List bytes) =>
    _inspectFontCore(bytes, runStaticOutlineScan: true).metadata;

({
  SfntFontMetadata metadata,
  ({
    ByteData data,
    int glyfBase,
    Int32List offsets,
    int glyphCount,
    double areaScale,
    Map<int, List<int>> compositeLinks,
  })? pendingOutlineScan,
}) _inspectFontCore(Uint8List bytes, {required bool runStaticOutlineScan}) {
  if (bytes.length < 12 || bytes.length > 64 * 1024 * 1024) {
    throw const FormatException('字体文件为空、过短或超过64MB。');
  }
  final data = ByteData.sublistView(bytes);
  final signature = data.getUint32(0);
  if (signature == 0x74746366) {
    throw const FormatException('暂不支持TTC字体集合，请导入独立TTF/OTF字体。');
  }
  final isTrueType = signature == 0x00010000 || signature == 0x74727565;
  if (!isTrueType && signature != 0x4f54544f) {
    throw const FormatException('仅支持真正的TTF或OTF字体文件。');
  }
  final count = data.getUint16(4);
  if (count == 0 || 12 + count * 16 > bytes.length) {
    throw const FormatException('字体表目录不完整。');
  }
  final tables = <String, ({int offset, int length})>{};
  for (var i = 0; i < count; i++) {
    final start = 12 + i * 16;
    final tag = latin1.decode(bytes.sublist(start, start + 4));
    final offset = data.getUint32(start + 8);
    final length = data.getUint32(start + 12);
    if (offset > bytes.length || length > bytes.length - offset) {
      throw const FormatException('字体表超出文件边界。');
    }
    tables[tag] = (offset: offset, length: length);
  }
  final name = tables['name'];
  final cmap = tables['cmap'];
  final maxp = tables['maxp'];
  if (name == null ||
      name.length < 6 ||
      cmap == null ||
      cmap.length < 4 ||
      maxp == null ||
      maxp.length < 6 ||
      data.getUint16(maxp.offset + 4) < 1) {
    throw const FormatException('字体缺少有效name、cmap或maxp表。');
  }
  final head = tables['head'];
  final hhea = tables['hhea'];
  final hmtx = tables['hmtx'];
  if (head == null ||
      head.length < 54 ||
      data.getUint32(head.offset + 12) != 0x5f0f3cf5 ||
      hhea == null ||
      hhea.length < 36 ||
      hmtx == null) {
    throw const FormatException('字体缺少有效头部或水平度量表。');
  }
  final glyphCount = data.getUint16(maxp.offset + 4);
  final metricsCount = data.getUint16(hhea.offset + 34);
  if (metricsCount == 0 ||
      metricsCount > glyphCount ||
      hmtx.length < metricsCount * 4 + (glyphCount - metricsCount) * 2) {
    throw const FormatException('字体水平度量数据不完整。');
  }
  var hasWghtAxis = false;
  var wghtMin = 400.0;
  var wghtDefault = 400.0;
  var wghtMax = 400.0;
  final fvar = tables['fvar'];
  if (fvar != null && fvar.length >= 16) {
    final axesOffset = data.getUint16(fvar.offset + 4);
    final axisCount = data.getUint16(fvar.offset + 8);
    final axisSize = data.getUint16(fvar.offset + 10);
    if (axesOffset >= 16 &&
        axisSize >= 20 &&
        axesOffset + axisCount * axisSize <= fvar.length) {
      for (var i = 0; i < axisCount; i++) {
        final at = fvar.offset + axesOffset + i * axisSize;
        if (data.getUint32(at) == 0x77676874 /* 'wght' */) {
          final minV = data.getInt32(at + 4) / 65536.0;
          final defV = data.getInt32(at + 8) / 65536.0;
          final maxV = data.getInt32(at + 12) / 65536.0;
          if (minV.isFinite &&
              defV.isFinite &&
              maxV.isFinite &&
              minV > 0 &&
              maxV >= minV &&
              maxV <= 1000 &&
              defV >= minV &&
              defV <= maxV) {
            hasWghtAxis = true;
            wghtMin = minV;
            wghtDefault = defV;
            wghtMax = maxV;
          }
          break;
        }
      }
    }
  }
  final rawUpm = data.getUint16(head.offset + 18);
  final unitsPerEm = rawUpm >= 16 ? rawUpm.toDouble() : 1000.0;
  final areaScale = (unitsPerEm / 1000.0) * (unitsPerEm / 1000.0);
  Uint8List? emptyGlyphBits;
  final invertedHoleGlyphIds = <int>{};
  ({
    ByteData data,
    int glyfBase,
    Int32List offsets,
    int glyphCount,
    double areaScale,
    Map<int, List<int>> compositeLinks,
  })? pendingOutlineScan;
  if (isTrueType) {
    final loca = tables['loca'];
    final glyf = tables['glyf'];
    final format = data.getInt16(head.offset + 50);
    if (loca == null ||
        glyf == null ||
        (format != 0 && format != 1) ||
        loca.length < (glyphCount + 1) * (format == 0 ? 2 : 4)) {
      throw const FormatException('TrueType字体轮廓定位数据不完整。');
    }
    emptyGlyphBits = Uint8List((glyphCount + 7) >> 3);
    final offsets = Int32List(glyphCount + 1);
    final compositeLinks = <int, List<int>>{};
    var previous = 0;
    for (var i = 0; i <= glyphCount; i++) {
      final offset = format == 0
          ? data.getUint16(loca.offset + i * 2) * 2
          : data.getUint32(loca.offset + i * 4);
      if (offset < previous || offset > glyf.length) {
        throw const FormatException('TrueType字形轮廓越界。');
      }
      offsets[i] = offset;
      if (i > 0) {
        final gid = i - 1;
        final len = offset - previous;
        if (len == 0) {
          emptyGlyphBits[gid >> 3] |= 1 << (gid & 7);
        } else if (len >= 10) {
          final numContours = data.getInt16(glyf.offset + previous);
          if (numContours == 0) {
            emptyGlyphBits[gid >> 3] |= 1 << (gid & 7);
          } else if (numContours < 0) {
            final comps = _compositeComponentIds(
              data,
              glyf.offset + previous + 10,
              glyf.offset + offset,
            );
            compositeLinks[gid] = comps;
          }
        }
      }
      previous = offset;
    }
    if (compositeLinks.isNotEmpty) {
      _propagateCompositeEmpty(compositeLinks, glyphCount, emptyGlyphBits);
    }
    // Scan static TrueType outlines for non-zero-winding inverted-hole defects
    // (solid black blocks like ZCOOL XiaoWei's `回`/`痼`). Variable fonts
    // (`fvar`/`gvar`) use overlapping stroke contours by design and are skipped.
    if (!tables.containsKey('fvar') && !tables.containsKey('gvar')) {
      if (runStaticOutlineScan) {
        _scanInvertedHoleGlyphs(
          data,
          glyf.offset,
          offsets,
          glyphCount,
          areaScale,
          compositeLinks,
          invertedHoleGlyphIds,
        );
      } else {
        pendingOutlineScan = (
          data: data,
          glyfBase: glyf.offset,
          offsets: offsets,
          glyphCount: glyphCount,
          areaScale: areaScale,
          compositeLinks: compositeLinks,
        );
      }
    }
  } else {
    final cff = tables['CFF '];
    final cff2 = tables['CFF2'];
    if (cff != null) {
      _validateCffTable(data, cff.offset, cff.length);
    } else if (cff2 != null) {
      _validateCff2Table(data, cff2.offset, cff2.length);
    } else {
      throw const FormatException('OpenType字体没有CFF轮廓数据。');
    }
  }
  final names = <int, ({String value, int priority})>{};
  final nameCount = data.getUint16(name.offset + 2);
  final strings = name.offset + data.getUint16(name.offset + 4);
  if (name.offset + 6 + nameCount * 12 > name.offset + name.length) {
    throw const FormatException('字体名称表不完整。');
  }
  for (var i = 0; i < nameCount; i++) {
    final at = name.offset + 6 + i * 12;
    final platform = data.getUint16(at);
    final language = data.getUint16(at + 4);
    final id = data.getUint16(at + 6);
    final length = data.getUint16(at + 8);
    final offset = strings + data.getUint16(at + 10);
    if (offset < name.offset || offset + length > name.offset + name.length) {
      throw const FormatException('字体名称字符串越界。');
    }
    if (!const {1, 2, 6, 16, 17}.contains(id)) continue;
    String value;
    if (platform == 0 || platform == 3) {
      if (length.isOdd) continue;
      value = String.fromCharCodes([
        for (var j = offset; j < offset + length; j += 2) data.getUint16(j),
      ]);
    } else if (platform == 1) {
      value = latin1.decode(bytes.sublist(offset, offset + length));
    } else {
      continue;
    }
    value = value.replaceAll('\u0000', '').trim();
    final priority = (platform == 3 ? 10 : 0) +
        (language == 0x0409
            ? 4
            : language == 0x0804
                ? 3
                : 0);
    if (value.isNotEmpty &&
        (names[id] == null || priority > names[id]!.priority)) {
      names[id] = (value: value, priority: priority);
    }
  }
  final family = names[16]?.value ?? names[1]?.value;
  if (family == null) throw const FormatException('字体没有有效family名称。');
  final cmaps = <({int start, int end, int format})>[];
  final mapCount = data.getUint16(cmap.offset + 2);
  if (4 + mapCount * 8 > cmap.length) {
    throw const FormatException('字体字符映射目录不完整。');
  }
  for (var i = 0; i < mapCount; i++) {
    final at = cmap.offset + 4 + i * 8;
    final platform = data.getUint16(at);
    final encoding = data.getUint16(at + 2);
    if (platform != 0 &&
        !(platform == 3 && (encoding == 1 || encoding == 10))) {
      continue;
    }
    final start = cmap.offset + data.getUint32(at + 4);
    if (start < cmap.offset || start + 6 > cmap.offset + cmap.length) {
      throw const FormatException('字体字符映射越界。');
    }
    final format = data.getUint16(start);
    if (!const {0, 4, 12}.contains(format)) continue;
    if (format == 12 && start + 16 > cmap.offset + cmap.length) {
      throw const FormatException('字体Unicode映射不完整。');
    }
    final length =
        format == 12 ? data.getUint32(start + 4) : data.getUint16(start + 2);
    final end = start + length;
    if (end > cmap.offset + cmap.length || length < 6) {
      throw const FormatException('字体字符映射长度无效。');
    }
    if (format == 0 && length < 262 ||
        format == 4 &&
            (length < 16 ||
                data.getUint16(start + 6).isOdd ||
                16 + data.getUint16(start + 6) * 4 > length) ||
        format == 12 && 16 + data.getUint32(start + 12) * 12 > length) {
      throw const FormatException('字体字符映射数据不完整。');
    }
    cmaps.add((
      start: start - cmap.offset,
      end: end - cmap.offset,
      format: format,
    ));
  }
  if (cmaps.isEmpty) throw const FormatException('字体没有可读取的Unicode字符映射。');
  // Retain only the compact cmap slice (~10-200 KB) instead of pinning the
  // entire 17-26 MB font buffer inside metadata.
  final cmapBytes =
      Uint8List.fromList(bytes.sublist(cmap.offset, cmap.offset + cmap.length));
  return (
    metadata: SfntFontMetadata._(
      family,
      names[17]?.value ?? names[2]?.value ?? '',
      names[6]?.value ?? '',
      data.getUint16(maxp.offset + 4),
      ByteData.sublistView(cmapBytes),
      cmaps,
      emptyGlyphBits: emptyGlyphBits,
      invertedHoleGlyphIds: Set<int>.unmodifiable(invertedHoleGlyphIds),
      hasWghtAxis: hasWghtAxis,
      wghtMin: wghtMin,
      wghtDefault: wghtDefault,
      wghtMax: wghtMax,
    ),
    pendingOutlineScan: pendingOutlineScan,
  );
}

/// Asynchronous variant of [inspectFont] that yields periodically on Web
/// during large static TrueType `glyf` scans so 40k+ glyph CJK fonts never
/// freeze the browser UI event loop.
Future<SfntFontMetadata> inspectFontAsync(Uint8List bytes) async {
  if (!kIsWeb) {
    return inspectFont(bytes);
  }
  final parsed = _inspectFontCore(bytes, runStaticOutlineScan: false);
  if (parsed.pendingOutlineScan == null) {
    return parsed.metadata;
  }
  final scan = parsed.pendingOutlineScan!;
  final defective = <int>{};
  const chunkSize = 1500;
  for (var startGid = 1; startGid < scan.glyphCount; startGid += chunkSize) {
    final endGid = math.min(scan.glyphCount, startGid + chunkSize);
    _scanInvertedHoleRange(
      scan.data,
      scan.glyfBase,
      scan.offsets,
      startGid,
      endGid,
      scan.areaScale,
      defective,
    );
    if (endGid < scan.glyphCount) {
      await Future<void>.delayed(Duration.zero);
    }
  }
  if (defective.isNotEmpty && scan.compositeLinks.isNotEmpty) {
    _propagateCompositeDefects(scan.compositeLinks, scan.glyphCount, defective);
  }
  return SfntFontMetadata._(
    parsed.metadata.family,
    parsed.metadata.subfamily,
    parsed.metadata.postScriptName,
    parsed.metadata.glyphCount,
    parsed.metadata._bytes,
    parsed.metadata._cmaps,
    emptyGlyphBits: parsed.metadata._emptyGlyphBits,
    invertedHoleGlyphIds: Set<int>.unmodifiable(defective),
    hasWghtAxis: parsed.metadata.hasWghtAxis,
    wghtMin: parsed.metadata.wghtMin,
    wghtDefault: parsed.metadata.wghtDefault,
    wghtMax: parsed.metadata.wghtMax,
  );
}

void _validateCffTable(ByteData data, int offset, int length) {
  if (length < 4) {
    throw const FormatException('OpenType CFF轮廓表过短。');
  }
  final major = data.getUint8(offset);
  final hdrSize = data.getUint8(offset + 2);
  final offSize = data.getUint8(offset + 3);
  if (major != 1 || hdrSize < 4 || hdrSize > length || offSize < 1 || offSize > 4) {
    throw const FormatException('OpenType CFF轮廓头无效。');
  }
  var pos = offset + hdrSize;
  final end = offset + length;
  // CFF v1 requires Name INDEX, Top DICT INDEX, String INDEX, Global Subr INDEX.
  for (var idx = 0; idx < 4; idx++) {
    if (pos + 2 > end) {
      throw const FormatException('OpenType CFF索引结构不完整。');
    }
    final count = data.getUint16(pos);
    pos += 2;
    if (idx < 2 && count == 0) {
      throw const FormatException('OpenType CFF缺少字体定义数据。');
    }
    if (count == 0) continue;
    if (pos + 1 > end) {
      throw const FormatException('OpenType CFF索引偏移大小缺失。');
    }
    final idxOffSize = data.getUint8(pos);
    pos += 1;
    if (idxOffSize < 1 || idxOffSize > 4) {
      throw const FormatException('OpenType CFF索引偏移大小无效。');
    }
    final offsetsBytes = (count + 1) * idxOffSize;
    if (pos + offsetsBytes > end) {
      throw const FormatException('OpenType CFF索引偏移表越界。');
    }
    int readOff(int at) {
      var v = 0;
      for (var b = 0; b < idxOffSize; b++) {
        v = (v << 8) | data.getUint8(at + b);
      }
      return v;
    }

    final firstOff = readOff(pos);
    if (firstOff != 1) {
      throw const FormatException('OpenType CFF索引首偏移无效。');
    }
    var prevOff = firstOff;
    for (var i = 1; i <= count; i++) {
      final cur = readOff(pos + i * idxOffSize);
      if (cur < prevOff) {
        throw const FormatException('OpenType CFF索引偏移非单调递增。');
      }
      prevOff = cur;
    }
    final dataStart = pos + offsetsBytes - 1; // 1-based offsets
    final nextPos = dataStart + prevOff;
    if (nextPos < pos + offsetsBytes || nextPos > end) {
      throw const FormatException('OpenType CFF索引数据超出表边界。');
    }
    if (idx == 1 && prevOff <= 1) {
      throw const FormatException('OpenType CFF Top DICT 为空。');
    }
    pos = nextPos;
  }
}

void _validateCff2Table(ByteData data, int offset, int length) {
  if (length < 5) {
    throw const FormatException('OpenType CFF2轮廓表过短。');
  }
  final major = data.getUint8(offset);
  final hdrSize = data.getUint8(offset + 2);
  final topDictLen = data.getUint16(offset + 3);
  if (major != 2 ||
      hdrSize < 5 ||
      hdrSize > length ||
      topDictLen == 0 ||
      hdrSize + topDictLen > length) {
    throw const FormatException('OpenType CFF2轮廓头或Top DICT无效。');
  }
}

void _propagateCompositeEmpty(
  Map<int, List<int>> compositeLinks,
  int glyphCount,
  Uint8List emptyGlyphBits,
) {
  // 0 = unvisited, 1 = visiting (cycle guard), 2 = resolved
  final state = <int, int>{};
  final resolved = <int, bool>{};

  bool isEmpty(int gid) {
    if (gid <= 0 || gid >= glyphCount) return true;
    if ((emptyGlyphBits[gid >> 3] & (1 << (gid & 7))) != 0) return true;
    final comps = compositeLinks[gid];
    if (comps == null) return false;
    final st = state[gid] ?? 0;
    if (st == 2) return resolved[gid]!;
    if (st == 1) return false; // Cycle guard: conservatively non-empty.
    state[gid] = 1;
    var allEmpty = true;
    for (final comp in comps) {
      if (comp > 0 && comp < glyphCount && !isEmpty(comp)) {
        allEmpty = false;
        break;
      }
    }
    state[gid] = 2;
    resolved[gid] = allEmpty;
    if (allEmpty) {
      emptyGlyphBits[gid >> 3] |= 1 << (gid & 7);
    }
    return allEmpty;
  }

  for (final gid in compositeLinks.keys) {
    isEmpty(gid);
  }
}

void _propagateCompositeDefects(
  Map<int, List<int>> compositeLinks,
  int glyphCount,
  Set<int> outDefectiveGlyphIds,
) {
  final state = <int, int>{};
  final resolved = <int, bool>{};

  bool isDefective(int gid) {
    if (gid <= 0 || gid >= glyphCount) return false;
    if (outDefectiveGlyphIds.contains(gid)) return true;
    final comps = compositeLinks[gid];
    if (comps == null) return false;
    final st = state[gid] ?? 0;
    if (st == 2) return resolved[gid]!;
    if (st == 1) return false; // Cycle guard.
    state[gid] = 1;
    var hasDefect = false;
    for (final comp in comps) {
      if (comp > 0 && comp < glyphCount && isDefective(comp)) {
        hasDefect = true;
        break;
      }
    }
    state[gid] = 2;
    resolved[gid] = hasDefect;
    if (hasDefect) {
      outDefectiveGlyphIds.add(gid);
    }
    return hasDefect;
  }

  for (final gid in compositeLinks.keys) {
    isDefective(gid);
  }
}

void _scanInvertedHoleRange(
  ByteData data,
  int glyfBase,
  Int32List offsets,
  int startGid,
  int endGid,
  double areaScale,
  Set<int> outDefectiveGlyphIds,
) {
  for (var gid = startGid; gid < endGid; gid++) {
    final relStart = offsets[gid];
    final relEnd = offsets[gid + 1];
    final len = relEnd - relStart;
    if (len < 10) continue;
    final start = glyfBase + relStart;
    final end = glyfBase + relEnd;
    final numContours = data.getInt16(start);
    if (numContours >= 2 &&
        numContours <= 64 &&
        _simpleGlyphHasInvertedHole(
          data,
          start,
          end,
          numContours,
          areaScale,
        )) {
      outDefectiveGlyphIds.add(gid);
    }
  }
}

void _scanInvertedHoleGlyphs(
  ByteData data,
  int glyfBase,
  Int32List offsets,
  int glyphCount,
  double areaScale,
  Map<int, List<int>> compositeLinks,
  Set<int> outDefectiveGlyphIds,
) {
  _scanInvertedHoleRange(
    data,
    glyfBase,
    offsets,
    1,
    glyphCount,
    areaScale,
    outDefectiveGlyphIds,
  );
  if (outDefectiveGlyphIds.isNotEmpty && compositeLinks.isNotEmpty) {
    _propagateCompositeDefects(compositeLinks, glyphCount, outDefectiveGlyphIds);
  }
}

List<int> _compositeComponentIds(ByteData data, int offset, int end) {
  final ids = <int>[];
  var pos = offset;
  while (pos + 4 <= end) {
    final flags = data.getUint16(pos);
    final compGid = data.getUint16(pos + 2);
    ids.add(compGid);
    pos += 4;
    pos += (flags & 0x0001) != 0 ? 4 : 2; // ARG_1_AND_2_ARE_WORDS
    if ((flags & 0x0008) != 0) {
      pos += 2; // WE_HAVE_A_SCALE
    } else if ((flags & 0x0040) != 0) {
      pos += 4; // WE_HAVE_AN_X_AND_Y_SCALE
    } else if ((flags & 0x0080) != 0) {
      pos += 8; // WE_HAVE_A_TWO_BY_TWO
    }
    if ((flags & 0x0020) == 0) break; // MORE_COMPONENTS
  }
  return ids;
}

bool _simpleGlyphHasInvertedHole(
  ByteData data,
  int start,
  int end,
  int numContours,
  double areaScale,
) {
  final minContourArea = 400.0 * areaScale;
  final minHoleArea = 4000.0 * areaScale;
  final endPtsOffset = start + 10;
  final instrLenPos = endPtsOffset + numContours * 2;
  if (instrLenPos + 2 > end) return false;
  final endPts = Int32List(numContours);
  var prevEnd = -1;
  for (var i = 0; i < numContours; i++) {
    final ep = data.getUint16(endPtsOffset + i * 2);
    if (ep <= prevEnd) return false;
    endPts[i] = ep;
    prevEnd = ep;
  }
  final pointCount = prevEnd + 1;
  if (pointCount < 6 || pointCount > 4096) return false;

  final instrLen = data.getUint16(instrLenPos);
  var pos = instrLenPos + 2 + instrLen;
  if (pos >= end) return false;

  final flags = Uint8List(pointCount);
  var p = 0;
  while (p < pointCount) {
    if (pos >= end) return false;
    final flag = data.getUint8(pos++);
    flags[p++] = flag;
    if ((flag & 0x08) != 0) {
      if (pos >= end) return false;
      final repeat = data.getUint8(pos++);
      if (p + repeat > pointCount) return false;
      for (var r = 0; r < repeat; r++) {
        flags[p++] = flag;
      }
    }
  }

  final xs = Int32List(pointCount);
  var curX = 0;
  for (var i = 0; i < pointCount; i++) {
    final f = flags[i];
    if ((f & 0x02) != 0) {
      if (pos >= end) return false;
      final dx = data.getUint8(pos++);
      curX += (f & 0x10) != 0 ? dx : -dx;
    } else if ((f & 0x10) == 0) {
      if (pos + 2 > end) return false;
      curX += data.getInt16(pos);
      pos += 2;
    }
    xs[i] = curX;
  }

  final ys = Int32List(pointCount);
  var curY = 0;
  for (var i = 0; i < pointCount; i++) {
    final f = flags[i];
    if ((f & 0x04) != 0) {
      if (pos >= end) return false;
      final dy = data.getUint8(pos++);
      curY += (f & 0x20) != 0 ? dy : -dy;
    } else if ((f & 0x20) == 0) {
      if (pos + 2 > end) return false;
      curY += data.getInt16(pos);
      pos += 2;
    }
    ys[i] = curY;
  }

  // Fast zero-allocation raw bbox/area precheck before quadratic flattening so
  // the 95%+ of multi-contour glyphs without nested holes skip curve expansion.
  final rawMinX = Int32List(numContours);
  final rawMaxX = Int32List(numContours);
  final rawMinY = Int32List(numContours);
  final rawMaxY = Int32List(numContours);
  final rawAbsArea = Float64List(numContours);
  var validRawCount = 0;
  var cStart = 0;
  for (var c = 0; c < numContours; c++) {
    final cEnd = endPts[c];
    final rawLen = cEnd - cStart + 1;
    if (rawLen >= 3) {
      var minX = xs[cStart];
      var maxX = minX;
      var minY = ys[cStart];
      var maxY = minY;
      var area2 = 0.0;
      for (var i = 0; i < rawLen; i++) {
        final idx = cStart + i;
        final nextIdx = cStart + (i + 1 == rawLen ? 0 : i + 1);
        final x1 = xs[idx];
        final y1 = ys[idx];
        if (x1 < minX) minX = x1;
        if (x1 > maxX) maxX = x1;
        if (y1 < minY) minY = y1;
        if (y1 > maxY) maxY = y1;
        area2 += x1.toDouble() * ys[nextIdx].toDouble() -
            xs[nextIdx].toDouble() * y1.toDouble();
      }
      rawMinX[c] = minX;
      rawMaxX[c] = maxX;
      rawMinY[c] = minY;
      rawMaxY[c] = maxY;
      rawAbsArea[c] = (area2 * 0.5).abs();
      if (rawAbsArea[c] >= minContourArea * 0.4) {
        validRawCount++;
      }
    }
    cStart = cEnd + 1;
  }
  if (validRawCount < 2) return false;

  var anyRoughNested = false;
  for (var i = 0; i < numContours && !anyRoughNested; i++) {
    final ai = rawAbsArea[i];
    if (ai < minHoleArea * 0.5) continue;
    for (var j = 0; j < numContours; j++) {
      if (i == j || rawAbsArea[j] <= ai * 0.9) continue;
      if (rawMinX[j] <= rawMinX[i] + 2 &&
          rawMaxX[j] >= rawMaxX[i] - 2 &&
          rawMinY[j] <= rawMinY[i] + 2 &&
          rawMaxY[j] >= rawMaxY[i] - 2) {
        anyRoughNested = true;
        break;
      }
    }
  }
  if (!anyRoughNested) return false;

  // Flatten TrueType quadratic Bezier contours accurately into true curve
  // polygons (evaluating quadratic segments at t = 0.25, 0.5, 0.75) so signed
  // area, bounding boxes, and point-in-polygon tests match rendered curves.
  final contours = <({
    Float64List px,
    Float64List py,
    double area,
    double xMin,
    double yMin,
    double xMax,
    double yMax,
  })>[];

  cStart = 0;
  for (var c = 0; c < numContours; c++) {
    final cEnd = endPts[c];
    final rawLen = cEnd - cStart + 1;
    if (rawLen >= 3) {
      final polyX = <double>[];
      final polyY = <double>[];
      // Find an on-curve start point, or synthesize an implied midpoint if all
      // points in this contour are off-curve.
      var firstOn = -1;
      for (var i = 0; i < rawLen; i++) {
        if ((flags[cStart + i] & 0x01) != 0) {
          firstOn = i;
          break;
        }
      }
      double curStartX;
      double curStartY;
      int iterStart;
      if (firstOn >= 0) {
        curStartX = xs[cStart + firstOn].toDouble();
        curStartY = ys[cStart + firstOn].toDouble();
        iterStart = 1;
      } else {
        final x0 = xs[cStart].toDouble();
        final y0 = ys[cStart].toDouble();
        final xLast = xs[cStart + rawLen - 1].toDouble();
        final yLast = ys[cStart + rawLen - 1].toDouble();
        curStartX = (x0 + xLast) * 0.5;
        curStartY = (y0 + yLast) * 0.5;
        firstOn = 0;
        iterStart = 0;
      }
      polyX.add(curStartX);
      polyY.add(curStartY);

      void emitQuad(
        double p0x,
        double p0y,
        double cx,
        double cy,
        double p1x,
        double p1y,
      ) {
        // Subdivide quadratic Bezier into 4 exact curve segments when non-linear.
        final midChordX = (p0x + p1x) * 0.5;
        final midChordY = (p0y + p1y) * 0.5;
        if ((cx - midChordX).abs() + (cy - midChordY).abs() > 0.5) {
          for (final t in const [0.25, 0.5, 0.75]) {
            final u = 1.0 - t;
            final uu = u * u;
            final ut2 = 2.0 * u * t;
            final tt = t * t;
            polyX.add(uu * p0x + ut2 * cx + tt * p1x);
            polyY.add(uu * p0y + ut2 * cy + tt * p1y);
          }
        }
        polyX.add(p1x);
        polyY.add(p1y);
      }

      var prevX = curStartX;
      var prevY = curStartY;
      var hasCtrl = false;
      var ctrlX = 0.0;
      var ctrlY = 0.0;

      for (var step = iterStart; step <= rawLen; step++) {
        final idx = cStart + ((firstOn + step) % rawLen);
        final px = xs[idx].toDouble();
        final py = ys[idx].toDouble();
        final onCurve = (flags[idx] & 0x01) != 0;
        if (onCurve) {
          if (hasCtrl) {
            emitQuad(prevX, prevY, ctrlX, ctrlY, px, py);
            hasCtrl = false;
          } else if (step < rawLen) {
            polyX.add(px);
            polyY.add(py);
          }
          prevX = px;
          prevY = py;
        } else {
          if (hasCtrl) {
            final mx = (ctrlX + px) * 0.5;
            final my = (ctrlY + py) * 0.5;
            emitQuad(prevX, prevY, ctrlX, ctrlY, mx, my);
            prevX = mx;
            prevY = my;
          }
          ctrlX = px;
          ctrlY = py;
          hasCtrl = true;
        }
      }
      if (hasCtrl) {
        emitQuad(prevX, prevY, ctrlX, ctrlY, curStartX, curStartY);
      }
      // Remove duplicate closing vertex if coincident with start.
      if (polyX.length > 3 &&
          (polyX.last - polyX.first).abs() < 1e-6 &&
          (polyY.last - polyY.first).abs() < 1e-6) {
        polyX.removeLast();
        polyY.removeLast();
      }

      final n = polyX.length;
      if (n >= 3) {
        var area = 0.0;
        var xMin = polyX[0];
        var xMax = polyX[0];
        var yMin = polyY[0];
        var yMax = polyY[0];
        for (var i = 0; i < n; i++) {
          final x1 = polyX[i];
          final y1 = polyY[i];
          final j = i + 1 == n ? 0 : i + 1;
          area += x1 * polyY[j] - polyX[j] * y1;
          if (x1 < xMin) xMin = x1;
          if (x1 > xMax) xMax = x1;
          if (y1 < yMin) yMin = y1;
          if (y1 > yMax) yMax = y1;
        }
        area *= 0.5;
        if (area.abs() >= minContourArea) {
          contours.add((
            px: Float64List.fromList(polyX),
            py: Float64List.fromList(polyY),
            area: area,
            xMin: xMin,
            yMin: yMin,
            xMax: xMax,
            yMax: yMax,
          ));
        }
      }
    }
    cStart = cEnd + 1;
  }

  if (contours.length < 2) return false;

  int ambientWindingAt(double x, double y, int skipIdx, double minAbsArea) {
    var w = 0;
    for (var j = 0; j < contours.length; j++) {
      if (j == skipIdx) continue;
      final b = contours[j];
      if (b.area.abs() <= minAbsArea) continue;
      if (x < b.xMin || x > b.xMax || y < b.yMin || y > b.yMax) continue;
      if (_pointInPolygon(x, y, b.px, b.py)) {
        w += b.area > 0 ? 1 : -1;
      }
    }
    return w;
  }

  for (var i = 0; i < contours.length; i++) {
    final a = contours[i];
    final absA = a.area.abs();
    if (absA < minHoleArea) continue;

    // Pick a strictly verified interior point of contour `a`.
    final nA = a.px.length;
    var ix = 0.0;
    var iy = 0.0;
    for (var k = 0; k < nA; k++) {
      ix += a.px[k];
      iy += a.py[k];
    }
    ix /= nA;
    iy /= nA;
    if (!_pointInPolygon(ix, iy, a.px, a.py)) {
      final scan = _interiorScanlinePoint(a.px, a.py, (a.yMin + a.yMax) * 0.5);
      if (scan == null) continue;
      ix = scan.$1;
      iy = scan.$2;
    }

    // Compute exact ambient non-zero winding at contour `a`'s interior across
    // ALL larger enclosing contours — including tangent holes whose bbox shares
    // an edge with `a` (e.g. NotoSansSymbols2 U+1F7D5 Circled Triangle).
    final ambientWinding = ambientWindingAt(ix, iy, i, absA);
    if (ambientWinding == 0 || (ambientWinding > 0) != (a.area > 0)) {
      continue;
    }

    // Find the innermost enclosing parent contour whose winding matches `a`
    // and verify that all sampled interior-nudged boundary points of `a` lie
    // strictly inside that parent AND share the same non-zero ambient winding
    // sign (ruling out overlapping/crossing strokes and concentric islands).
    var innermostParentArea = double.infinity;
    final step = nA >= 8 ? (nA ~/ 8) : 1;

    for (var j = 0; j < contours.length; j++) {
      if (i == j) continue;
      final b = contours[j];
      final absB = b.area.abs();
      if (absB <= absA || (b.area > 0) != (a.area > 0)) continue;
      if (b.xMin <= a.xMin + 1.5 &&
          b.yMin <= a.yMin + 1.5 &&
          b.xMax >= a.xMax - 1.5 &&
          b.yMax >= a.yMax - 1.5 &&
          _pointInPolygon(ix, iy, b.px, b.py)) {
        var insideAll = true;
        for (var k = 0; k < nA; k += step) {
          final sx = a.px[k] + (ix - a.px[k]) * 0.03;
          final sy = a.py[k] + (iy - a.py[k]) * 0.03;
          if (!_pointInPolygon(sx, sy, b.px, b.py)) {
            insideAll = false;
            break;
          }
          final sw = ambientWindingAt(sx, sy, i, absA);
          if (sw == 0 || (sw > 0) != (a.area > 0)) {
            insideAll = false;
            break;
          }
        }
        if (insideAll && absB < innermostParentArea) {
          innermostParentArea = absB;
        }
      }
    }

    if (innermostParentArea.isFinite && absA / innermostParentArea >= 0.25) {
      return true;
    }
  }
  return false;
}

(double, double)? _interiorScanlinePoint(
  Float64List px,
  Float64List py,
  double y,
) {
  final xs = <double>[];
  final n = px.length;
  var j = n - 1;
  for (var i = 0; i < n; i++) {
    final yi = py[i];
    final yj = py[j];
    if ((yi > y) != (yj > y)) {
      xs.add((px[j] - px[i]) * (y - yi) / (yj - yi) + px[i]);
    }
    j = i;
  }
  if (xs.length < 2) return null;
  xs.sort();
  for (var k = 0; k + 1 < xs.length; k += 2) {
    final midX = (xs[k] + xs[k + 1]) * 0.5;
    if ((xs[k + 1] - xs[k]) > 0.5 && _pointInPolygon(midX, y, px, py)) {
      return (midX, y);
    }
  }
  return null;
}

bool _pointInPolygon(double x, double y, Float64List px, Float64List py) {
  var inside = false;
  final n = px.length;
  var j = n - 1;
  for (var i = 0; i < n; i++) {
    final yi = py[i];
    final yj = py[j];
    if ((yi > y) != (yj > y)) {
      final xi = px[i];
      final xj = px[j];
      final intersectX = (xj - xi) * (y - yi) / (yj - yi) + xi;
      if (x < intersectX) {
        inside = !inside;
      }
    }
    j = i;
  }
  return inside;
}
