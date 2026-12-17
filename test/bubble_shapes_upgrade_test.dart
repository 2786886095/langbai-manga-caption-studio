import 'dart:ui' as ui;

import 'package:bubble_caption_studio/src/bcs_script_exporter.dart';
import 'package:bubble_caption_studio/src/bubble_painter.dart';
import 'package:bubble_caption_studio/src/exporter.dart';
import 'package:bubble_caption_studio/src/layout_engine.dart';
import 'package:bubble_caption_studio/src/models.dart';
import 'package:bubble_caption_studio/src/project_codec.dart';
import 'package:bubble_caption_studio/src/script_parser.dart';
import 'package:bubble_caption_studio/src/text_layout_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('orthogonal BubbleShape preserves legacy enum indices 0..10 and custom at 11', () {
    expect(BubbleShape.ellipse.index, 0);
    expect(BubbleShape.rounded.index, 1);
    expect(BubbleShape.shout.index, 2);
    expect(BubbleShape.thought.index, 3);
    expect(BubbleShape.whisper.index, 4);
    expect(BubbleShape.plainText.index, 5);
    expect(BubbleShape.electric.index, 10);
    expect(BubbleShape.custom.index, 11);
    expect(BubbleShape.values, hasLength(12));
  });

  test('every BubbleShape round-trips through BCS v3 and project codec',
      () async {
    final page = await _blankPage(1000, 1000);
    addTearDown(page.image.dispose);

    final captions = <CaptionLine>[];
    final placements = <BubblePlacement>[];
    for (var i = 0; i < BubbleShape.values.length; i++) {
      final shape = BubbleShape.values[i];
      final caption = CaptionLine(
        speaker: '',
        text: '测试气泡 ${bcsShapeName(shape)}',
        bubbleId: 'p1-b${i + 1}',
      );
      captions.add(caption);
      placements.add(
        BubblePlacement(
          caption: caption,
          x: 40.0 + (i % 4) * 220,
          y: 40.0 + (i ~/ 4) * 220,
          width: 190,
          height: 130,
          shape: shape,
          tailDirection: TailDirection.values[i % TailDirection.values.length],
          strokeWidth: 3.0,
          fillOpacity: .95,
        ),
      );
    }
    page
      ..captions = captions
      ..placements = placements;

    // BCS v3 export -> parse -> layout round trip
    final script = buildBcsScript([page]);
    for (final shape in BubbleShape.values) {
      expect(script, contains('@气泡=${bcsShapeName(shape)}\n'));
    }
    final parsed = parseCaptionScript(script);
    expect(parsed.warnings, isEmpty);
    final restored = const LayoutEngine().arrange(
      parsed.sections.single.captions,
      imageWidth: page.originalWidth,
      imageHeight: page.originalHeight,
    );
    expect(restored, hasLength(BubbleShape.values.length));
    for (var i = 0; i < BubbleShape.values.length; i++) {
      expect(restored[i].shape, BubbleShape.values[i]);
    }

    // Project JSON encode -> decode round trip
    final encoded = encodeProject([page], script);
    final decoded = await decodeProject(encoded);
    addTearDown(() {
      for (final p in decoded.pages) {
        p.image.dispose();
      }
    });
    expect(decoded.pages.single.placements, hasLength(BubbleShape.values.length));
    for (var i = 0; i < BubbleShape.values.length; i++) {
      expect(decoded.pages.single.placements[i].shape, BubbleShape.values[i]);
    }
  });

  test('parser maps AI emotion and medium aliases cleanly with zero warnings',
      () {
    const cases = <String, BubbleShape>{
      '旁白框': BubbleShape.rounded,
      '柔雾气泡': BubbleShape.softGlow,
      '回忆': BubbleShape.softGlow,
      '梦境': BubbleShape.softGlow,
      'softGlow': BubbleShape.softGlow,
      '颤抖气泡': BubbleShape.wavy,
      '害怕': BubbleShape.wavy,
      '哭腔': BubbleShape.wavy,
      '结巴': BubbleShape.wavy,
      '闪光气泡': BubbleShape.flash,
      '海胆气泡': BubbleShape.flash,
      '顿悟': BubbleShape.flash,
      '暗黑气泡': BubbleShape.gloom,
      '阴沉气泡': BubbleShape.gloom,
      '黑化': BubbleShape.gloom,
      '杀气': BubbleShape.gloom,
      '绝望': BubbleShape.gloom,
      '电波气泡': BubbleShape.electric,
      '电话': BubbleShape.electric,
      '广播': BubbleShape.electric,
      '系统音': BubbleShape.electric,
      '怒吼': BubbleShape.shout,
      '大喊': BubbleShape.shout,
      '悄悄话': BubbleShape.whisper,
      '虚弱': BubbleShape.whisper,
      '吐槽': BubbleShape.thought,
      '拟声词': BubbleShape.plainText,
      // Legacy alias compatibility: '圆角' stays mapped to BubbleShape.rounded.
      '圆角': BubbleShape.rounded,
    };

    for (final entry in cases.entries) {
      final parsed = parseCaptionScript(
        '[001.png]\n@气泡=${entry.key}\n测试正文',
      );
      expect(parsed.warnings, isEmpty, reason: 'Alias ${entry.key}');
      expect(
        parsed.byFile['001.png']!.single.layout!.shape,
        entry.value,
        reason: 'Alias ${entry.key}',
      );
    }
  });

  test('all 11 shapes paint, hit-test, and layout safely across aspect ratios',
      () async {
    const testRects = [
      Rect.fromLTWH(40, 40, 260, 150),
      Rect.fromLTWH(40, 40, 420, 96),
      Rect.fromLTWH(40, 40, 120, 280),
      Rect.fromLTWH(40, 40, 64, 48),
      Rect.fromLTWH(40, 40, 16, 8),
    ];
    for (final shape in BubbleShape.values) {
      for (final rect in testRects) {
        final bubble = BubblePlacement(
          caption: const CaptionLine(speaker: '', text: '漫画台词', bubbleId: 'b1'),
          x: rect.left,
          y: rect.top,
          width: rect.width,
          height: rect.height,
          shape: shape,
          tailDirection: TailDirection.downRight,
          strokeWidth: 3.0,
          fillOpacity: 1.0,
          fontColorValue: 0xffe94d72,
        );
        expect(
          bubbleContainsPoint(bubble, rect.center),
          isTrue,
          reason: '$shape at $rect should contain its center',
        );
        final layout = const TextLayoutService().layout(bubble);
        expect(layout.effectiveFontSize.isFinite, isTrue);
        expect(layout.availableRect.width, greaterThan(0));
        expect(layout.availableRect.height, greaterThan(0));
        layout.dispose();

        final page = await _blankPage(520, 420);
        page.placements = [bubble];
        final rec = ui.PictureRecorder();
        final painter = PagePainter(page: page);
        painter.paint(Canvas(rec), const Size(520, 420));
        painter.releaseLayouts();
        rec.endRecording().dispose();
        page.image.dispose();
      }
    }
  });

  test('preview and PNG export match pixel-for-pixel across all new/upgraded shapes',
      () async {
    final page = await _blankPage(640, 480);
    addTearDown(page.image.dispose);
    page.placements = const [
      BubblePlacement(
        caption: CaptionLine(speaker: '', text: '旁白', bubbleId: 'b1'),
        x: 20,
        y: 20,
        width: 180,
        height: 110,
        shape: BubbleShape.rounded,
      ),
      BubblePlacement(
        caption: CaptionLine(speaker: '', text: '耳语', bubbleId: 'b2'),
        x: 230,
        y: 20,
        width: 180,
        height: 110,
        shape: BubbleShape.whisper,
        tailDirection: TailDirection.downLeft,
      ),
      BubblePlacement(
        caption: CaptionLine(speaker: '', text: '惊喊!', bubbleId: 'b3'),
        x: 430,
        y: 20,
        width: 180,
        height: 110,
        shape: BubbleShape.shout,
        tailDirection: TailDirection.downRight,
      ),
      BubblePlacement(
        caption: CaptionLine(speaker: '', text: '心理', bubbleId: 'b4'),
        x: 20,
        y: 180,
        width: 180,
        height: 110,
        shape: BubbleShape.thought,
      ),
      BubblePlacement(
        caption: CaptionLine(speaker: '', text: '闪光', bubbleId: 'b5'),
        x: 230,
        y: 180,
        width: 180,
        height: 110,
        shape: BubbleShape.flash,
      ),
      BubblePlacement(
        caption: CaptionLine(speaker: '', text: '阴沉', bubbleId: 'b6'),
        x: 430,
        y: 180,
        width: 180,
        height: 110,
        shape: BubbleShape.gloom,
        tailDirection: TailDirection.upRight,
      ),
      BubblePlacement(
        caption: CaptionLine(speaker: '', text: '柔雾', bubbleId: 'b7'),
        x: 20,
        y: 340,
        width: 180,
        height: 110,
        shape: BubbleShape.softGlow,
        fontColorValue: 0xff9b3b65,
      ),
      BubblePlacement(
        caption: CaptionLine(speaker: '', text: '颤抖', bubbleId: 'b8'),
        x: 230,
        y: 340,
        width: 180,
        height: 110,
        shape: BubbleShape.wavy,
      ),
      BubblePlacement(
        caption: CaptionLine(speaker: '', text: '电波', bubbleId: 'b9'),
        x: 430,
        y: 340,
        width: 180,
        height: 110,
        shape: BubbleShape.electric,
      ),
    ];

    final rec = ui.PictureRecorder();
    final painter = PagePainter(page: page);
    painter.paint(Canvas(rec), const Size(640, 480));
    painter.releaseLayouts();
    final pic = rec.endRecording();
    final preview = await pic.toImage(640, 480);
    pic.dispose();
    final expected =
        (await preview.toByteData(format: ui.ImageByteFormat.rawRgba))!
            .buffer
            .asUint8List();
    preview.dispose();

    final exported = await renderPageForExport(page, 0);
    final codec = await ui.instantiateImageCodec(exported.bytes);
    final img = (await codec.getNextFrame()).image;
    final actual = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!
        .buffer
        .asUint8List();
    img.dispose();
    codec.dispose();

    expect(actual, expected);
  });

  test('BubbleShapePreviewPainter renders visible pixels for all 11 shapes',
      () async {
    for (final shape in BubbleShape.values) {
      final rec = ui.PictureRecorder();
      BubbleShapePreviewPainter(
        shape: shape,
        strokeColor: const Color(0xff1d1b1c),
        fillColor: Colors.white,
      ).paint(Canvas(rec), const Size(44, 29));
      final pic = rec.endRecording();
      final img = await pic.toImage(44, 29);
      pic.dispose();
      final bytes = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!
          .buffer
          .asUint8List();
      img.dispose();

      var visible = 0;
      for (var i = 3; i < bytes.length; i += 4) {
        if (bytes[i] > 16) visible++;
      }
      expect(
        visible,
        greaterThan(25),
        reason: 'Thumbnail preview for $shape should render clearly',
      );
    }
  });

  test('all tailed speech bubbles form a single clean closed contour in all 4 directions',
      () {
    const rect = Rect.fromLTWH(40, 40, 290, 152);
    for (final shape in const [
      BubbleShape.ellipse,
      BubbleShape.whisper,
      BubbleShape.wavy,
      BubbleShape.shout,
      BubbleShape.gloom,
      BubbleShape.electric,
    ]) {
      for (final dir in TailDirection.values) {
        final bubble = BubblePlacement(
          caption: const CaptionLine(speaker: '', text: '无接缝检验', bubbleId: 't1'),
          x: rect.left,
          y: rect.top,
          width: rect.width,
          height: rect.height,
          shape: shape,
          tailDirection: dir,
        );
        final metrics = bubbleOutlinePath(rect, bubble).computeMetrics().toList();
        expect(
          metrics,
          hasLength(1),
          reason: '$shape ($dir) must produce one seamless outline without orphan notches',
        );
      }
    }
  });

  test('dark gloom bubble automatically lifts dark text for high contrast', () {
    const bubble = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '暗黑台词', bubbleId: 'g1'),
      x: 20,
      y: 20,
      width: 240,
      height: 120,
      shape: BubbleShape.gloom,
      fontColorValue: 0xff141518,
      fillOpacity: 1.0,
    );
    final result = const TextLayoutService().layout(bubble);
    final renderedColor = (result.painter.text! as TextSpan).style!.color!;
    expect(renderedColor.computeLuminance(), greaterThan(0.8));
    // Stored model color remains untouched.
    expect(bubble.fontColorValue, 0xff141518);
    result.dispose();
  });
}

Future<ImagePage> _blankPage(int width, int height) async {
  final rec = ui.PictureRecorder();
  Canvas(rec);
  final pic = rec.endRecording();
  final image = await pic.toImage(width, height);
  pic.dispose();
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
      .buffer
      .asUint8List();
  return ImagePage(name: '001.png', bytes: bytes, image: image);
}
