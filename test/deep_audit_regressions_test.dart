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
import 'package:bubble_caption_studio/src/project_codec.dart';
import 'package:bubble_caption_studio/src/project_document.dart';
import 'package:bubble_caption_studio/src/revision_save_queue.dart';
import 'package:bubble_caption_studio/src/script_parser.dart';
import 'package:bubble_caption_studio/src/app_settings.dart';
import 'package:bubble_caption_studio/src/export_naming.dart';
import 'package:bubble_caption_studio/src/script_merge.dart';
import 'package:bubble_caption_studio/src/settings_dialog.dart';
import 'package:bubble_caption_studio/src/text_context_menu.dart';
import 'package:bubble_caption_studio/src/text_layout_service.dart';
import 'package:flutter/gestures.dart';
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
    expect(parsedBad.errors, isNotEmpty);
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

  testWidgets(
      'buildAppTextContextMenu binds bundled Noto Sans SC and fallback chain across desktop and mobile platforms',
      (tester) async {
    for (final platform in const [
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.android,
      TargetPlatform.iOS,
    ]) {
      final controller = TextEditingController(text: '右键菜单防方框测试');
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                child: TextField(
                  controller: controller,
                  contextMenuBuilder: buildAppTextContextMenu,
                ),
              ),
            ),
          ),
        ),
      );

      final location = tester.getCenter(find.byType(TextField));
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.addPointer(location: location);
      await gesture.down(location);
      await gesture.up();
      await tester.pumpAndSettle();

      for (final label in const ['剪切', '复制', '粘贴', '全选']) {
        final finder = find.text(label);
        expect(finder, findsOneWidget, reason: '$platform missing $label');
        final textWidget = tester.widget<Text>(finder);
        expect(textWidget.style?.fontFamily, defaultBubbleFontFamily,
            reason: '$platform/$label must explicitly use bundled CJK font');
        expect(textWidget.style?.fontFamilyFallback, appUiFontFamilyFallback,
            reason: '$platform/$label must include symbol fallback chain');
        expect(textWidget.style?.inherit, isTrue,
            reason: '$platform/$label must not drop font inheritance');
      }

      await gesture.removePointer();
      ContextMenuController.removeAny();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    }
  });

  test(
      'every TextField, TextFormField and SelectableText in lib/src uses buildAppTextContextMenu',
      () {
    final offenders = <String>[];
    final dir = Directory('lib/src');
    final pattern = RegExp(r'\b(TextField|TextFormField|SelectableText)\(');
    for (final entity in dir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (!pattern.hasMatch(lines[i])) continue;
        final end = (i + 35) < lines.length ? (i + 35) : lines.length;
        final snippet = lines.sublist(i, end).join('\n');
        if (!snippet.contains('contextMenuBuilder')) {
          offenders.add('${entity.path}:${i + 1}');
        }
      }
    }
    expect(offenders, isEmpty,
        reason: 'Inputs without buildAppTextContextMenu render tofu menus on CanvasKit');
  });

  test(
      'AiBubblePolicy.applyToAiScriptGuide synchronizes selected built-in and custom bubbles into the v3/v2 guide',
      () {
    final rawZh = File('AI字幕脚本生成指南.md').readAsStringSync();
    final allowedCustom = CustomBubbleStyle(
      id: 'cb-pink-heart',
      name: '粉红爱心框',
      category: '情感',
      usageGuide: '少女心动/撒娇专属气泡',
      bytes: Uint8List(4),
      imageWidth: 120,
      imageHeight: 90,
      allowAiUse: true,
      supportsTail: true,
      createdAt: DateTime.utc(2026, 1, 1),
    );
    final blockedCustom = CustomBubbleStyle(
      id: 'cb-blocked',
      name: '禁用测试框',
      category: '特效',
      usageGuide: '不应出现在提示词中',
      bytes: Uint8List(4),
      imageWidth: 120,
      imageHeight: 90,
      allowAiUse: false,
      createdAt: DateTime.utc(2026, 1, 1),
    );
    const policy = AiBubblePolicy(
      allowedBuiltinShapeNames: ['ellipse', 'thought', 'rounded'],
      allowedCustomBubbleIds: ['cb-pink-heart'],
      enforceStrict: true,
      builtInUsageOverrides: {
        'thought': '角色内心吐槽与心理独白（自定义说明）',
      },
    );

    final synced =
        policy.applyToAiScriptGuide(rawZh, [allowedCustom, blockedCustom]);

    expect(synced, isNot(contains('【11频道互斥选框决策树')));
    expect(synced, contains('【当前已同步的 AI 可用气泡清单（共 4 种'));
    expect(synced, contains('@气泡=自定义气泡 + @自定义气泡ID=cb-pink-heart'));
    expect(synced, contains('粉红爱心框'));
    expect(synced, contains('少女心动/撒娇专属气泡'));
    expect(synced, contains('角色内心吐槽与心理独白（自定义说明）'));
    expect(synced, contains('@气泡=对话气泡'));
    expect(synced, contains('@气泡=旁白框'));
    expect(synced, contains('【禁止使用的气泡】'));
    expect(synced, contains('惊喊气泡'));
    expect(synced, contains('【严格拦截已开启】'));
    expect(synced, isNot(contains('cb-blocked')));
    expect(synced, isNot(contains('禁用测试框')));
    // Quick reference table drops disallowed built-ins.
    expect(synced, isNot(contains('| `电波气泡` |')));
    expect(synced, contains('| `心理气泡` |'));
    // Legacy v2 channel line is also synchronized.
    expect(synced, contains('- `@气泡` 当前允许使用（已自动同步）：'));

    // Localized guides prepend the localized synced allowlist right before the example
    // and keep [BUBBLE TYPES] synchronized without contradicting the allowlist.
    final rawEn = File('guides/ai_guide_en.md').readAsStringSync();
    final syncedEn = policy.applyToAiScriptGuide(
      rawEn,
      [allowedCustom, blockedCustom],
      languageCode: 'en',
    );
    expect(syncedEn, contains('Allowed AI Bubble Allowlist'));
    expect(syncedEn, contains('cb-pink-heart'));
    expect(syncedEn, isNot(contains('cb-blocked')));
    expect(syncedEn, isNot(contains('惊喊气泡 = shouting')));
    expect(
      syncedEn.indexOf('cb-pink-heart'),
      lessThan(syncedEn.indexOf('```text')),
    );

    // Uncustomized default policy preserves the original 6-category hierarchy untouched.
    const defaultPolicy = AiBubblePolicy();
    expect(
      defaultPolicy.applyToAiScriptGuide(rawZh, const []),
      contains('【11频道互斥选框决策树'),
    );

    // Fast production section in zh guide also drops disallowed shapes and plainText example is swapped.
    expect(synced, isNot(contains('@气泡使用以下 11 种互斥准确名称')));
    expect(synced, isNot(contains('@气泡=纯文字\n@字体=Noto Sans SC\n@字号=200')));
  });

  test('every ColorPicker in lib/src disables stock hexInputBar and sets portraitOnly: true',
      () {
    final offenders = <String>[];
    final dir = Directory('lib/src');
    final pattern = RegExp(r'\bColorPicker\(');
    for (final entity in dir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (!pattern.hasMatch(lines[i])) continue;
        final end = (i + 35) < lines.length ? (i + 35) : lines.length;
        final snippet = lines.sublist(i, end).join('\n');
        if (snippet.contains('hexInputBar: true') ||
            !snippet.contains('portraitOnly: true')) {
          offenders.add('${entity.path}:${i + 1}');
        }
      }
    }
    expect(offenders, isEmpty,
        reason: 'ColorPicker must avoid stock hexInputBar (tofu context menu) and landscape overflow');
  });

  test('parseCaptionScript strips UTF-8 BOM and parses Unicode minus safely without digit concatenation',
      () {
    const scriptWithBom = '\ufeff@格式=BCS顺序字幕脚本\n'
        '@版本=3\n'
        '@坐标单位=px\n\n'
        '[图片 1]\n'
        '@原文件名=p1.png\n'
        '@原图尺寸=800x1200\n\n'
        '@气泡ID=p1-b1\n'
        '@矩形=40,50,300,150\n'
        '@尾巴=左下\n'
        '@尾巴弯度=－0.6\n'
        '@字距=−2\n'
        '@气泡=对话气泡\n'
        '@字体=Noto Sans SC\n'
        '@字号=34\n'
        '@颜色=#141518\n'
        '@行距=1.25\n'
        '@描边=2\n'
        '@白底透明度=100\n'
        '@正文行数=1\n'
        '你好！\n';
    final parsed = parseCaptionScript(scriptWithBom);
    expect(parsed.errors, isEmpty);
    expect(parsed.version, 3);
    final layout = parsed.sections.single.captions.single.layout!;
    expect(layout.tailBend, closeTo(-0.6, 0.001));
    expect(layout.letterSpacing, closeTo(-2.0, 0.001));

    // Malformed numeric annotation like "1.2x (推荐2倍)" must warn instead of concatenating into 1.22
    const badNumScript = '@格式=BCS顺序字幕脚本\n@版本=3\n@坐标单位=px\n\n'
        '[图片 1]\n@原文件名=p1.png\n@原图尺寸=800x1200\n\n'
        '@气泡ID=p1-b1\n@矩形=40,50,300,150\n@尾巴=左下\n@尾巴宽度=1.2x (推荐2倍)\n'
        '@气泡=对话气泡\n@字体=Noto Sans SC\n@字号=34\n@颜色=#141518\n@行距=1.25\n@描边=2\n@白底透明度=100\n'
        '@正文行数=1\n测试\n';
    final badParsed = parseCaptionScript(badNumScript);
    expect(badParsed.sections.single.captions.single.layout!.tailWidth, isNull);
    expect(badParsed.warnings.any((w) => w.contains('@尾巴宽度')), isTrue);
  });

  test('mergeScriptPlacements preserves v3-only fields on v2 import and supports cross-page move',
      () {
    const oldBubble = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '旧台词', bubbleId: 'b-move'),
      x: 100,
      y: 120,
      width: 240,
      height: 120,
      shape: BubbleShape.custom,
      customBubbleStyleId: 'cb-custom-1',
      tailStyle: TailStyle.custom,
      customTailStyleId: 'ct-custom-1',
      tailLength: 1.6,
      tailBend: -0.4,
      styleId: 'linked-title',
    );
    const baselineV3 = CaptionLine(
      speaker: '',
      text: '旧台词',
      bubbleId: 'b-move',
      layout: CaptionLayoutSpec(
        shape: BubbleShape.custom,
        customBubbleStyleId: 'cb-custom-1',
        tailStyle: TailStyle.custom,
        customTailStyleId: 'ct-custom-1',
        tailLength: 1.6,
        tailBend: -0.4,
        styleId: 'linked-title',
      ),
    );
    // Simulated v2 incoming placement: omits all v3-only directives, updates text only,
    // and is moved onto a different page (empty local `current`).
    const incomingV2 = BubblePlacement(
      caption: CaptionLine(
        speaker: '',
        text: '新台词',
        bubbleId: 'b-move',
        layout: CaptionLayoutSpec(shape: BubbleShape.custom),
      ),
      x: 100,
      y: 120,
      width: 240,
      height: 120,
      shape: BubbleShape.custom,
    );
    final merged = mergeScriptPlacements(
      const [],
      const [incomingV2],
      const [],
      scriptVersion: 2,
      globalCurrentById: const {'b-move': oldBubble},
      globalBaselineById: const {'b-move': baselineV3},
    );
    expect(merged, hasLength(1));
    expect(merged.single.caption.text, '新台词');
    expect(merged.single.customBubbleStyleId, 'cb-custom-1');
    expect(merged.single.tailStyle, TailStyle.custom);
    expect(merged.single.customTailStyleId, 'ct-custom-1');
    expect(merged.single.tailLength, closeTo(1.6, 0.001));
    expect(merged.single.tailBend, closeTo(-0.4, 0.001));
    expect(merged.single.styleId, 'linked-title');
  });

  test('RevisionSaveQueue force: true executes write even when revision matches persistedRevision',
      () async {
    final queue = RevisionSaveQueue(persistedRevision: 5);
    var writes = 0;
    await queue.enqueue(5, () async => writes++);
    expect(writes, 0);
    await queue.enqueue(5, () async => writes++, force: true);
    expect(writes, 1);
  });

  testWidgets(
      'Settings dialog synchronizes numberedExportNames switch with default export naming preset dropdown',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // Start with a previously persisted activeRule (as happens after one batch export).
    const initial = AppSettings(
      numberedExportNames: true,
      exportNaming: ExportNamingSettings(
        activePresetId: 'builtin-numbered',
        activeRule: ExportNamingRule.defaultNumbered,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAppSettingsDialog(context, initial),
              child: const Text('打开设置'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('settings-export-preset-builtin-numbered')),
        findsOneWidget);
    // Toggle the numbered switch OFF -> dropdown must immediately sync to builtin-original.
    await tester.ensureVisible(find.text('导出文件添加 0001、0002 序号'));
    await tester.tap(find.text('导出文件添加 0001、0002 序号'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-export-preset-builtin-original')),
        findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  test('D03/D04/D05: decodeProject rejects duplicate pageId; applyProjectEdits rejects missing fields and duplicate pageId without disposing live stickers',
      () async {
    final red = await _makeSolidImage(60, 60, color: const Color(0xffff0000));
    final blue = await _makeSolidImage(60, 60, color: const Color(0xff0000ff));
    final sticker = await _makeSolidImage(20, 20, color: const Color(0xff00ff00));
    addTearDown(() {
      red.image.dispose();
      blue.image.dispose();
      sticker.image.dispose();
    });

    // D03: duplicate pageId in packaged project must be rejected.
    final dupProjectJson = jsonEncode({
      'format': 'bubble-caption-studio',
      'schemaVersion': 3,
      'revision': 1,
      'script': '',
      'pages': [
        {
          'pageId': 'same-id',
          'orderRank': 0,
          'name': 'a.png',
          'originalWidth': 60,
          'originalHeight': 60,
          'sourceImage': base64Encode(red.bytes),
          'captions': [],
          'placements': [],
        },
        {
          'pageId': 'same-id',
          'orderRank': 1,
          'name': 'b.png',
          'originalWidth': 60,
          'originalHeight': 60,
          'sourceImage': base64Encode(blue.bytes),
          'captions': [],
          'placements': [],
        },
      ],
    });
    await expectLater(
      decodeProject(Uint8List.fromList(utf8.encode(dupProjectJson)),
          registerEmbedded: false),
      throwsFormatException,
    );

    // D04 & D05: missing captions/placements or duplicate pageId in edits must
    // throw FormatException and leave original page captions and sticker intact.
    final page = ImagePage(
      pageId: 'p1',
      name: 'p1.png',
      bytes: red.bytes,
      image: red.image.clone(),
      originalWidth: 60,
      originalHeight: 60,
    )
      ..captions = const [CaptionLine(speaker: '', text: '保留台词', bubbleId: 'b1')]
      ..placements = const [
        BubblePlacement(
          caption: CaptionLine(speaker: '', text: '保留台词', bubbleId: 'b1'),
          x: 5,
          y: 5,
          width: 40,
          height: 30,
        ),
      ]
      ..placedImages = [
        PlacedImage(
          id: 'st-1',
          name: 'st.png',
          bytes: sticker.bytes,
          image: sticker.image.clone(),
          x: 10,
          y: 10,
          width: 20,
          height: 20,
        ),
      ];
    addTearDown(page.dispose);

    final missingFieldsEdits = utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': 5,
      'pages': [
        {'pageId': 'p1', 'approved': true},
      ],
    }));
    await expectLater(
      applyProjectEdits(Uint8List.fromList(missingFieldsEdits), [page],
          projectRevision: 1),
      throwsFormatException,
    );
    expect(page.placements.single.caption.text, '保留台词');

    final dupPageEdits = utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': 5,
      'pages': [
        {
          'pageId': 'p1',
          'captions': [],
          'placements': [],
          'placedImages': [],
        },
        {
          'pageId': 'p1',
          'captions': [],
          'placements': [],
          'placedImages': [
            {
              'id': 'st-1',
              'name': 'st.png',
              'x': 10,
              'y': 10,
              'width': 20,
              'height': 20,
            }
          ],
        },
      ],
    }));
    await expectLater(
      applyProjectEdits(Uint8List.fromList(dupPageEdits), [page],
          projectRevision: 1),
      throwsFormatException,
    );
    expect(page.placedImages.single.image.debugDisposed, isFalse);
  });

  test('D21: RevisionSaveQueue preserves forceToken when higher non-forced revision replaces pending forced task',
      () async {
    final queue = RevisionSaveQueue(persistedRevision: 4);
    final executed = <int>[];
    final f5 = queue.enqueue(5, () async => executed.add(5), force: true);
    final f6 = queue.enqueue(6, () async => executed.add(6));
    expect(await f5, 6);
    expect(await f6, 6);
    expect(await queue.flush(), 6);
    expect(executed, [6]);
  });

  test('H-05 & D26: mergeScriptPlacements preserves concurrent adds, avoids resurrecting deleted baseline bubbles, and never duplicates across pages when applyText=false',
      () {
    const bA = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'A', bubbleId: 'bA'),
      x: 10,
      y: 10,
      width: 200,
      height: 100,
    );
    const bB = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'B_concurrent', bubbleId: 'bB'),
      x: 10,
      y: 130,
      width: 200,
      height: 100,
    );
    const bAEdited = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'A_edited', bubbleId: 'bA'),
      x: 10,
      y: 10,
      width: 200,
      height: 100,
    );
    // H-05: B added concurrently after draft opened -> must survive!
    final merged = mergeScriptPlacements(
      const [bA, bB],
      const [bAEdited],
      [bA.caption],
    );
    expect(merged.map((b) => b.caption.bubbleId), ['bA', 'bB']);
    expect(merged.first.caption.text, 'A_edited');

    // H-05 reverse: B was in baseline, deleted concurrently in current, left untouched in draft -> must NOT resurrect!
    final mergedNoZombie = mergeScriptPlacements(
      const [bA],
      const [bAEdited, bB],
      [bA.caption, bB.caption],
    );
    expect(mergedNoZombie.map((b) => b.caption.bubbleId), ['bA']);

    // D26: applyText=false with cross-page bubble move must not duplicate into target page.
    final page2WithTextDisabled = mergeScriptPlacements(
      const [],
      const [bAEdited],
      const [],
      options: const ScriptImportOptions(text: false, style: true, geometry: false),
      globalCurrentById: const {'bA': bA},
    );
    expect(page2WithTextDisabled, isEmpty);
  });

  test('M-05 & D27: negative, empty, and missing-equals @矩形 emit blocking parser errors',
      () {
    for (final rectLine in [
      '@矩形=-1,0,100,80',
      '@矩形=',
      '@矩形',
    ]) {
      final script = '''
@格式=BCS顺序字幕脚本
@版本=3
@坐标单位=px

[图片 1]
@原图尺寸=800x600

@气泡ID=p1-b1
$rectLine
@气泡=对话气泡
@正文行数=1
测试
''';
      final parsed = parseCaptionScript(script);
      expect(parsed.errors, isNotEmpty, reason: 'Failed to block: $rectLine');
    }
  });

  test('D28: all 5 localized guides preserve prose explanations, replace every fenced BCS example with allowed shapes, and remove stale 11-bubble counts',
      () {
    const policy = AiBubblePolicy(
      allowedBuiltinShapeNames: ['thought'],
      allowedCustomBubbleIds: [],
      enforceStrict: true,
    );
    const guideFiles = {
      'zh': 'AI字幕脚本生成指南.md',
      'zh_TW': 'guides/ai_guide_zh_TW.md',
      'en': 'guides/ai_guide_en.md',
      'ja': 'guides/ai_guide_ja.md',
      'ko': 'guides/ai_guide_ko.md',
    };
    for (final entry in guideFiles.entries) {
      final raw = File(entry.value).readAsStringSync();
      final synced = policy.applyToAiScriptGuide(
        raw,
        const [],
        languageCode: entry.key,
      );
      if (entry.key != 'zh') {
        // Line 10 prose about plainText must NOT be corrupted into 心理气泡!
        expect(synced, isNot(contains('Plain text (`@气泡=心理气泡`)')));
        // Stale 11-channel bullet count must be replaced with 1.
        expect(synced, isNot(contains('(11 ')));
        expect(synced, isNot(contains('（11')));
        // Combined `纯文字` / `旁白框` bullet must not leak when only thought is allowed.
        expect(synced, isNot(contains('  - `纯文字`')));
        expect(synced, isNot(contains('  - `旁白框`')));
      }
      // Extract EVERY fenced ```text ... ``` block that contains a BCS script
      // and verify every bubble shape inside passes strict policy!
      final fenceMatches = RegExp(r'```text\n([\s\S]*?)```').allMatches(synced);
      var checkedExamples = 0;
      for (final m in fenceMatches) {
        final body = m.group(1)!;
        if (!body.trimLeft().startsWith('@格式=BCS顺序字幕脚本')) continue;
        // Skip template snippets with placeholder dimensions like `实际宽度x实际高度`.
        if (body.contains('@矩形=x,y')) {
          expect(body, isNot(contains('@气泡=对话气泡')),
              reason: '${entry.key} template block kept disallowed bubble');
          continue;
        }
        checkedExamples++;
        final parsed = parseCaptionScript(body);
        expect(parsed.errors, isEmpty,
            reason: '${entry.key} fenced BCS example failed parsing: ${parsed.errors}');
        final bubbles = [
          for (final sec in parsed.sections)
            for (final cap in sec.captions)
              (
                shape: cap.layout?.shape ?? BubbleShape.ellipse,
                customStyleId: cap.layout?.customBubbleStyleId,
                label: cap.bubbleId,
              ),
        ];
        expect(bubbles, isNotEmpty);
        final violations = policy.validateBubbles(bubbles, const []);
        expect(violations, isEmpty,
            reason: '${entry.key} fenced BCS example violated policy: $violations');
      }
      expect(checkedExamples, greaterThanOrEqualTo(1),
          reason: 'Expected at least 1 fenced BCS example in ${entry.key}');
    }
  });

  test('H-04/D15/D16/D17: ProjectDocument.mergeThreeWay preserves unrelated manual edits, detects conflicts, blocks cross-page duplicate IDs, and unbinds orphaned stickers',
      () async {
    final img = await _makeSolidImage(200, 200);
    final stickerImg = await _makeSolidImage(20, 20, color: const Color(0xff00aa00));
    final pool = DocumentAssetPool();
    addTearDown(() {
      img.image.dispose();
      stickerImg.image.dispose();
      pool.dispose();
    });

    ImagePage makePage(
      String id,
      List<BubblePlacement> bubbles, {
      List<PlacedImage> stickers = const [],
    }) =>
        ImagePage(
          pageId: id,
          name: '$id.png',
          bytes: img.bytes,
          image: img.image.clone(),
          originalWidth: 200,
          originalHeight: 200,
        )
          ..placements = bubbles
          ..captions = bubbles.map((b) => b.caption).toList()
          ..placedImages = stickers;

    const bA0 = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'A0', bubbleId: 'bA'),
      x: 10,
      y: 10,
      width: 80,
      height: 50,
    );
    const bA1 = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'A_AI', bubbleId: 'bA'),
      x: 10,
      y: 10,
      width: 80,
      height: 50,
    );
    const bB0 = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'B0', bubbleId: 'bB'),
      x: 10,
      y: 90,
      width: 80,
      height: 50,
    );
    const bBManual = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'B0', bubbleId: 'bB'),
      x: 40,
      y: 95,
      width: 80,
      height: 50,
      fontSize: 42,
    );
    const bAiAdded = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'AI_NEW', bubbleId: 'bNew'),
      x: 100,
      y: 10,
      width: 80,
      height: 50,
    );

    ProjectDocument docOf(List<ImagePage> pages, String script) {
      final doc = ProjectDocument.capture(
        pages,
        pool,
        revision: 1,
        script: script,
        selectedPage: 0,
        selectedBubble: 0,
      );
      for (final p in pages) {
        p.dispose();
      }
      return doc;
    }

    // 1. H-04: AI changes bA (bA0 -> bA1); user moves/resizes bB (bB0 -> bBManual).
    // Reverting AI must restore bA0 while keeping bBManual!
    final beforeAi = docOf([makePage('p1', [bA0, bB0])], 'before');
    final afterAi = docOf([makePage('p1', [bA1, bB0])], 'after');
    final currentManual = docOf([makePage('p1', [bA1, bBManual])], 'manual');
    final res = ProjectDocument.mergeThreeWay(
      base: afterAi,
      target: beforeAi,
      current: currentManual,
    );
    expect(res.hasConflict, isFalse);
    final mergedBubbles =
        res.document!.pages.single.elements.map((e) => e.placement).toList();
    expect(mergedBubbles[0].caption.text, 'A0');
    expect(mergedBubbles[1].x, 40);
    expect(mergedBubbles[1].fontSize, 42);

    // 2. D17: AI adds bNew -> user binds a sticker to bNew -> reverting AI
    // removes bNew AND unbinds user's sticker (bubbleId == null) so it stays visible!
    final beforeAdd = docOf([makePage('p1', [bA0])], 's0');
    final afterAdd = docOf([makePage('p1', [bA0, bAiAdded])], 's1');
    final userSticker = PlacedImage(
      id: 'st-user',
      name: 's.png',
      bytes: stickerImg.bytes,
      image: stickerImg.image.clone(),
      x: 110,
      y: 20,
      width: 20,
      height: 20,
      bubbleId: 'bNew',
    );
    final currWithSticker = docOf(
      [makePage('p1', [bA0, bAiAdded], stickers: [userSticker])],
      's2',
    );
    final resSticker = ProjectDocument.mergeThreeWay(
      base: afterAdd,
      target: beforeAdd,
      current: currWithSticker,
    );
    expect(resSticker.hasConflict, isFalse);
    expect(resSticker.document!.pages.single.elements.map((e) => e.id), ['bA']);
    expect(resSticker.document!.pages.single.images.single.id, 'st-user');
    expect(resSticker.document!.pages.single.images.single.bubbleId, isNull);

    // 3. D16: AI deletes bA on page 1 -> user adds same ID bA on page 2 ->
    // reverting AI must detect cross-page duplicate bubbleId conflict!
    final beforeDel = docOf([makePage('p1', [bA0]), makePage('p2', [])], 'd0');
    final afterDel = docOf([makePage('p1', []), makePage('p2', [])], 'd1');
    final currDup = docOf([makePage('p1', []), makePage('p2', [bA0])], 'd2');
    final resDup = ProjectDocument.mergeThreeWay(
      base: afterDel,
      target: beforeDel,
      current: currDup,
    );
    expect(resDup.hasConflict, isTrue);
    expect(resDup.conflicts.join('\n'), contains('跨页重复气泡 ID'));
  });

  test('M-11 & D23 & D24: library persistence failure rolls back atomically and duplicate tail IDs keep live ui.Image intact',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await Directory.systemTemp.createTemp('bcs_lib_atomic_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    addTearDown(() async {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      tailLib.debugClear();
      PathProviderPlatform.instance = originalProvider;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    bubbleLib.debugReset();
    tailLib.debugClear();

    final pngA = (await _makeSolidImage(64, 48, color: const Color(0xffffdddd))).bytes;
    final pngB = (await _makeSolidImage(64, 48, color: const Color(0xffddffdd))).bytes;

    final styleA = CustomBubbleStyle(
      id: 'cb-a',
      name: '原气泡',
      bytes: pngA,
      imageWidth: 64,
      imageHeight: 48,
      createdAt: DateTime.utc(2026),
    );
    await bubbleLib.upsert(styleA);
    final revBefore = bubbleLib.revision.value;

    // M-11: Simulate persistence error on update -> memory & revision stay untouched.
    bubbleLib.debugSaveOverride = (_) async => throw StateError('disk full');
    await expectLater(
      bubbleLib.upsert(styleA.copyWith(name: '失败改名', bytes: pngB)),
      throwsStateError,
    );
    expect(bubbleLib.styleFor('cb-a')?.name, '原气泡');
    expect(bubbleLib.revision.value, revBefore);
    bubbleLib.debugSaveOverride = null;

    // D24: Duplicate image tail IDs in upsertAll must NOT dispose the installed live image.
    final tail1 = CustomTailStyle(
      id: 'ct-dup',
      name: '尾1',
      kind: CustomTailKind.image,
      imageBytes: pngA,
      imageWidth: 64,
      imageHeight: 48,
    );
    final tail2 = CustomTailStyle(
      id: 'ct-dup',
      name: '尾2',
      kind: CustomTailKind.image,
      imageBytes: pngB,
      imageWidth: 64,
      imageHeight: 48,
    );
    await tailLib.upsertAll([tail1, tail2]);
    expect(tailLib.styleFor('ct-dup')?.name, '尾2');
    final installedImg = tailLib.imageFor('ct-dup');
    expect(installedImg, isNotNull);
    expect(installedImg!.debugDisposed, isFalse);

    // D23: importShareBundleAtomic rolls back bundled tails when bubble save fails.
    final newTail = CustomTailStyle(
      id: 'ct-rollback-me',
      name: '应回滚尾巴',
      kind: CustomTailKind.image,
      imageBytes: pngA,
      imageWidth: 64,
      imageHeight: 48,
    );
    final newBubble = CustomBubbleStyle(
      id: 'cb-fail',
      name: '失败气泡',
      bytes: pngB,
      imageWidth: 64,
      imageHeight: 48,
      createdAt: DateTime.utc(2026),
      defaultCustomTailStyleId: 'ct-rollback-me',
    );
    bubbleLib.debugSaveOverride = (_) async => throw StateError('bubble write failed');
    await expectLater(
      bubbleLib.importShareBundleAtomic(
        CustomBubbleImportResult(
          styles: [newBubble],
          bundledTails: [newTail],
        ),
      ),
      throwsStateError,
    );
    expect(bubbleLib.styleFor('cb-fail'), isNull);
    expect(tailLib.styleFor('ct-rollback-me'), isNull);
  });
}
