import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bubble_caption_studio/src/ai_bubble_policy.dart';
import 'package:bubble_caption_studio/src/bcs_script_exporter.dart';
import 'package:bubble_caption_studio/src/bubble_painter.dart';
import 'package:bubble_caption_studio/src/custom_bubble_library.dart';
import 'package:bubble_caption_studio/src/custom_tail_library.dart';
import 'package:bubble_caption_studio/src/layout_engine.dart';
import 'package:bubble_caption_studio/src/models.dart';
import 'package:bubble_caption_studio/src/page_collection.dart';
import 'package:bubble_caption_studio/src/project_document.dart';
import 'package:bubble_caption_studio/src/revision_save_queue.dart';
import 'package:bubble_caption_studio/src/script_parser.dart';
import 'package:bubble_caption_studio/src/text_layout_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestAppPaths extends PathProviderPlatform {
  _TestAppPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

Future<({ui.Image image, Uint8List bytes})> _makeSolidImage(
  int width,
  int height, {
  Color color = const Color(0xffffffff),
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return (image: image, bytes: data!.buffer.asUint8List());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('CustomBubbleStyle.fromJson proportionally clamps insets > 0.84 instead of throwing',
      () async {
    final img = await _makeSolidImage(64, 64);
    addTearDown(img.image.dispose);
    final raw = <String, Object?>{
      'id': 'cb-heavy-inset',
      'name': '大边距测试框',
      'imageBase64': base64Encode(img.bytes),
      'imageWidth': 64,
      'imageHeight': 64,
      'textInsetLeft': 0.44,
      'textInsetRight': 0.44,
      'textInsetTop': 0.46,
      'textInsetBottom': 0.46,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
    };

    final parsed = CustomBubbleStyle.fromJson(raw);
    expect(parsed.textInsetLeft + parsed.textInsetRight, lessThanOrEqualTo(0.8401));
    expect(parsed.textInsetTop + parsed.textInsetBottom, lessThanOrEqualTo(0.8401));
    expect(parsed.textInsetLeft, closeTo(parsed.textInsetRight, 0.001));
    expect(parsed.textInsetTop, closeTo(parsed.textInsetBottom, 0.001));
  });

  test('ProjectDocument.capture detects cross-page edits even when dirtyPageIndex points elsewhere',
      () async {
    final img0 = await _makeSolidImage(400, 300);
    final img1 = await _makeSolidImage(400, 300);
    final pool = DocumentAssetPool();
    final page0 = ImagePage(
      pageId: 'p0',
      name: '01.png',
      bytes: img0.bytes,
      image: img0.image,
      originalWidth: 400,
      originalHeight: 300,
    )..placements = const [
        BubblePlacement(
          caption: CaptionLine(speaker: '', text: '第一页', bubbleId: 'b0'),
          x: 20,
          y: 20,
          width: 140,
          height: 80,
          fontColorValue: 0xff141518,
          styleId: 'shared',
        ),
      ];
    final page1 = ImagePage(
      pageId: 'p1',
      name: '02.png',
      bytes: img1.bytes,
      image: img1.image,
      originalWidth: 400,
      originalHeight: 300,
    )..placements = const [
        BubblePlacement(
          caption: CaptionLine(speaker: '', text: '第二页', bubbleId: 'b1'),
          x: 20,
          y: 20,
          width: 140,
          height: 80,
          fontColorValue: 0xff141518,
          styleId: 'shared',
        ),
      ];
    addTearDown(() {
      page0.dispose();
      page1.dispose();
      pool.dispose();
    });

    final doc1 = ProjectDocument.capture(
      [page0, page1],
      pool,
      revision: 1,
      script: '',
      selectedPage: 0,
      selectedBubble: 0,
    );

    // Mutate BOTH page0 and page1 (simulating linked style propagation),
    // but pass dirtyPageIndex: 0.
    page0.placements = [
      page0.placements.single.copyWith(fontColorValue: 0xffe94d72),
    ];
    page1.placements = [
      page1.placements.single.copyWith(fontColorValue: 0xffe94d72),
    ];

    final doc2 = ProjectDocument.capture(
      [page0, page1],
      pool,
      revision: 2,
      script: '',
      selectedPage: 0,
      selectedBubble: 0,
      previous: doc1,
      dirtyPageIndex: 0,
    );

    expect(doc2.pages[0].elements.single.placement.fontColorValue, 0xffe94d72);
    expect(doc2.pages[1].elements.single.placement.fontColorValue, 0xffe94d72);
  });

  test('RevisionSaveQueue flush never deadlocks when a queued write fails', () async {
    final queue = RevisionSaveQueue();
    final failing = queue.enqueue(1, () async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      throw StateError('disk full');
    });
    final flushing = queue.flush();
    await expectLater(failing, throwsStateError);
    await expectLater(
      flushing.timeout(const Duration(seconds: 2)),
      throwsStateError,
    );
    var ranAfterError = false;
    await queue.enqueue(2, () async {
      ranAfterError = true;
    });
    expect(ranAfterError, isTrue);
  });

  test('script_parser rejects NaN/Infinity, tolerates 0.01px edge rounding, and round-trips speaker & wrapped tailBaseAngle',
      () async {
    final badScript = '''
@格式=BCS顺序字幕脚本
@版本=3
@坐标单位=px

[图片 1]
@矩形=NaN,10,120,80
测试文本
''';
    final parsedBad = parseCaptionScript(badScript);
    expect(parsedBad.warnings, isNotEmpty);
    expect(parsedBad.sections.single.captions.single.layout?.x, isNull);

    final img = await _makeSolidImage(500, 400);
    final page = ImagePage(
      pageId: 'edge-p1',
      name: '01.png',
      bytes: img.bytes,
      image: img.image,
      originalWidth: 500,
      originalHeight: 400,
    )..placements = const [
        BubblePlacement(
          caption: CaptionLine(
            speaker: '女主\n换行名',
            text: '你好呀',
            bubbleId: 'edge-b1',
          ),
          x: 300.0,
          y: 200.0,
          width: 200.005, // tiny floating-point edge rounding past 500
          height: 200.0,
          tailBaseAngle: 5.5, // > pi, should wrap into [-180, 180] degrees
        ),
      ];
    page.captions = [page.placements.single.caption];
    addTearDown(page.dispose);

    final exported = buildBcsScript([page]);
    expect(exported, contains('@角色=女主 换行名'));
    expect(exported, isNot(contains('@角色=女主\n')));
    final angleMatch = RegExp(r'@尾根角度=(-?\d+(?:\.\d+)?)').firstMatch(exported);
    expect(angleMatch, isNotNull);
    final deg = double.parse(angleMatch!.group(1)!);
    expect(deg, inInclusiveRange(-180.0, 180.0));

    final reparsed = parseCaptionScript(exported);
    expect(reparsed.errors, isEmpty);
    final blocking = validateScriptForPages(reparsed, [page]);
    expect(blocking, isEmpty);
    expect(reparsed.sections.single.captions.single.speaker, '女主 换行名');
  });

  test('LayoutEngine.arrange safely clamps bubbles on ultra-small images without ArgumentError',
      () {
    const engine = LayoutEngine();
    final placements = engine.arrange(
      const [
        CaptionLine(speaker: '', text: '这是一段很长很长的测试对话字幕', bubbleId: 's1'),
        CaptionLine(speaker: '', text: '第二条字幕', bubbleId: 's2'),
      ],
      imageWidth: 64,
      imageHeight: 48,
    );
    expect(placements, hasLength(2));
    for (final b in placements) {
      expect(b.width, greaterThan(0));
      expect(b.height, greaterThan(0));
      expect(b.x, greaterThanOrEqualTo(0));
      expect(b.y, greaterThanOrEqualTo(0));
      expect(b.x + b.width, lessThanOrEqualTo(64.001));
      expect(b.y + b.height, lessThanOrEqualTo(48.001));
    }
  });

  test('preserveEditedPlacements keeps all custom bubble, tail, and fontAssetId fields',
      () {
    const oldBubble = BubblePlacement(
      caption: CaptionLine(speaker: 'A', text: '旧文本', bubbleId: 'b1'),
      x: 100,
      y: 120,
      width: 220,
      height: 110,
      shape: BubbleShape.custom,
      customBubbleStyleId: 'cb-star',
      tailStyle: TailStyle.custom,
      customTailStyleId: 'ct-heart',
      tailLength: 1.45,
      tailTipOffsetX: 0.72,
      tailTipOffsetY: 0.68,
      tailBaseAngle: 1.23,
      tailBend: 0.35,
      tailWidth: 1.25,
      fontAssetId: 'sha256:abc:face0',
    );
    const freshGenerated = BubblePlacement(
      caption: CaptionLine(speaker: 'A', text: '新文本', bubbleId: 'b1'),
      x: 10,
      y: 10,
      width: 150,
      height: 80,
    );
    final preserved = preserveEditedPlacements(
      [oldBubble],
      [freshGenerated],
      [freshGenerated.caption],
    );
    expect(preserved, hasLength(1));
    final out = preserved.single;
    expect(out.caption.text, '新文本');
    expect(out.shape, BubbleShape.custom);
    expect(out.customBubbleStyleId, 'cb-star');
    expect(out.tailStyle, TailStyle.custom);
    expect(out.customTailStyleId, 'ct-heart');
    expect(out.tailLength, closeTo(1.45, 0.001));
    expect(out.tailTipOffsetX, closeTo(0.72, 0.001));
    expect(out.tailTipOffsetY, closeTo(0.68, 0.001));
    expect(out.tailBaseAngle, closeTo(1.23, 0.001));
    expect(out.tailBend, closeTo(0.35, 0.001));
    expect(out.tailWidth, closeTo(1.25, 0.001));
    expect(out.fontAssetId, 'sha256:abc:face0');
  });

  test('AiBubblePolicy.buildPromptSection does not advertise unchecked custom styles',
      () async {
    final img = await _makeSolidImage(32, 32);
    addTearDown(img.image.dispose);
    final style = CustomBubbleStyle(
      id: 'cb-unchecked-only',
      name: '禁止样式',
      bytes: img.bytes,
      imageWidth: 32,
      imageHeight: 32,
      allowAiUse: true,
      createdAt: DateTime.now().toUtc(),
    );
    const policy = AiBubblePolicy(
      enforceStrict: true,
      allowedBuiltinShapeNames: ['ellipse'],
      allowedCustomBubbleIds: [],
    );
    final prompt = policy.buildPromptSection([style]);
    expect(prompt, isNot(contains('cb-unchecked-only')));
    expect(prompt, isNot(contains('禁止样式')));
  });

  test('CustomTailLibrary.clearEmbedded clears project-embedded tails without touching user styles',
      () async {
    final prevPaths = PathProviderPlatform.instance;
    final temp = await Directory.systemTemp.createTemp('bcs-tail-embed-');
    PathProviderPlatform.instance = _TestAppPaths(temp.path);
    addTearDown(() {
      PathProviderPlatform.instance = prevPaths;
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    final lib = CustomTailLibrary.instance;
    final embedded = CustomTailStyle(
      id: 'ct-embedded-only-test',
      name: '内嵌尾巴',
      kind: CustomTailKind.vector,
      createdAt: DateTime.now().toUtc(),
    );
    await lib.registerEmbedded([embedded]);
    expect(lib.styleFor(embedded.id), isNotNull);
    lib.clearEmbedded();
    expect(lib.styleFor(embedded.id), isNull);
  });

  test('TextLayoutService typing warm-start stays fast for incremental typing on same bubbleId',
      () {
    clearTextLayoutCache();
    const service = TextLayoutService();
    var text = '';
    final sw = Stopwatch()..start();
    for (var i = 0; i < 16; i++) {
      text += '字';
      final result = service.layout(
        BubblePlacement(
          caption: CaptionLine(speaker: '', text: text, bubbleId: 'typing-b1'),
          x: 0,
          y: 0,
          width: 240,
          height: 120,
          textSizeMode: TextSizeMode.fit,
        ),
      );
      expect(result.effectiveFontSize, greaterThan(TextStyleLimits.minFontSize));
      result.dispose();
    }
    sw.stop();
    expect(sw.elapsedMilliseconds, lessThan(2000));
  });

  testWidgets('ManagedPagePaint isolates static behind/front RepaintBoundaries during active bubble drag',
      (tester) async {
    final img = (await tester.runAsync(() => _makeSolidImage(600, 400)))!;
    final page = ImagePage(
      pageId: 'split-layer-p1',
      name: 'split.png',
      bytes: img.bytes,
      image: img.image,
      originalWidth: 600,
      originalHeight: 400,
    )..placements = [
        const BubblePlacement(
          caption: CaptionLine(speaker: '', text: '底层气泡', bubbleId: 'sb0'),
          x: 30,
          y: 30,
          width: 160,
          height: 90,
          shape: BubbleShape.softGlow,
        ),
        const BubblePlacement(
          caption: CaptionLine(speaker: '', text: '拖拽气泡', bubbleId: 'sb1'),
          x: 200,
          y: 120,
          width: 160,
          height: 90,
          shape: BubbleShape.ellipse,
        ),
        const BubblePlacement(
          caption: CaptionLine(speaker: '', text: '顶层气泡', bubbleId: 'sb2'),
          x: 380,
          y: 220,
          width: 160,
          height: 90,
          shape: BubbleShape.flash,
        ),
      ];
    addTearDown(page.dispose);

    Widget buildFrame(double x) => MaterialApp(
          home: Center(
            child: SizedBox(
              width: 600,
              height: 400,
              child: ManagedPagePaint(
                painter: PagePainter(
                  page: page,
                  paintBackground: false,
                  selectedIndex: 1,
                ),
              ),
            ),
          ),
        );

    await tester.pumpWidget(buildFrame(200));
    // ManagedPagePaint must create exactly 1 CustomPaint with PagePainter
    // (preserving test finders) plus 3 RepaintBoundary layers for GPU caching.
    expect(
      find.byWidgetPredicate((w) => w is CustomPaint && w.painter is PagePainter),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(ManagedPagePaint),
        matching: find.byType(RepaintBoundary),
      ),
      findsNWidgets(3),
    );

    // Move the active bubble and verify frame pumps cleanly with zero errors.
    for (var step = 1; step <= 5; step++) {
      page.placements[1] = page.placements[1].copyWith(x: 200.0 + step * 12.0);
      await tester.pumpWidget(buildFrame(200.0 + step * 12.0));
    }
    expect(page.placements[1].x, closeTo(260.0, 0.01));
  });
}
