import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:bubble_caption_studio/src/agent_activity_dialog.dart';
import 'package:bubble_caption_studio/src/ai_bubble_policy.dart';
import 'package:bubble_caption_studio/src/ai_bubble_policy_dialog.dart';
import 'package:bubble_caption_studio/src/app_settings.dart';
import 'package:bubble_caption_studio/src/app_theme.dart';
import 'package:bubble_caption_studio/src/bcs_script_exporter.dart';
import 'package:bubble_caption_studio/src/bubble_frame_editor_dialog.dart';
import 'package:bubble_caption_studio/src/bubble_painter.dart';
import 'package:bubble_caption_studio/src/custom_bubble_library.dart';
import 'package:bubble_caption_studio/src/custom_tail_library.dart';
import 'package:bubble_caption_studio/src/exporter.dart';
import 'package:bubble_caption_studio/src/image_decoder.dart';
import 'package:bubble_caption_studio/src/interactive_bubble_guide.dart';
import 'package:bubble_caption_studio/src/mcp_bridge.dart';
import 'package:bubble_caption_studio/src/models.dart';
import 'package:bubble_caption_studio/src/project_codec.dart';
import 'package:bubble_caption_studio/src/project_store.dart';
import 'package:bubble_caption_studio/src/script_parser.dart';
import 'package:bubble_caption_studio/src/settings_dialog.dart';
import 'package:bubble_caption_studio/src/tail_editor_dialog.dart';
import 'package:bubble_caption_studio/src/text_layout_service.dart';
import 'package:bubble_caption_studio/src/workspace_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.rootPath);
  final String rootPath;

  @override
  Future<String?> getApplicationSupportPath() async => rootPath;

  @override
  Future<String?> getTemporaryPath() async => rootPath;
}

Future<({ui.Image image, Uint8List bytes})> _makeSolidImage(
  int width,
  int height, {
  Color color = const Color(0xff526072),
}) async {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final image = await rec.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return (image: image, bytes: data!.buffer.asUint8List());
}

Future<Uint8List> _makeCustomBubblePng(int width, int height) async {
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  final rrect = RRect.fromRectAndRadius(
    Rect.fromLTWH(4, 4, width - 8.0, height - 8.0),
    const Radius.circular(24),
  );
  canvas.drawRRect(
    rrect,
    Paint()..color = const Color(0xfffff0f6),
  );
  canvas.drawRRect(
    rrect,
    Paint()
      ..color = const Color(0xffe94d72)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6,
  );
  final img = await rec.endRecording().toImage(width, height);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return data!.buffer.asUint8List();
}

Future<Uint8List> _renderPageRgba(ImagePage page) async {
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  final painter = PagePainter(page: page);
  try {
    painter.paint(
      canvas,
      Size(page.originalWidth.toDouble(), page.originalHeight.toDouble()),
    );
  } finally {
    painter.releaseLayouts();
  }
  final pic = rec.endRecording();
  final img = await pic.toImage(page.originalWidth, page.originalHeight);
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  pic.dispose();
  return data!.buffer.asUint8List();
}

int _diffPixels(Uint8List a, Uint8List b) {
  var diff = 0;
  for (var i = 0; i < a.length && i < b.length; i += 4) {
    if (a[i] != b[i] ||
        a[i + 1] != b[i + 1] ||
        a[i + 2] != b[i + 2] ||
        a[i + 3] != b[i + 3]) {
      diff++;
    }
  }
  return diff;
}

void main() {
  test('all 7 tail styles and tail lengths render distinct pixels and hit-test cleanly',
      () async {
    final bg = await _makeSolidImage(420, 340);
    final page = ImagePage(
      name: 'tail.png',
      bytes: bg.bytes,
      image: bg.image,
      originalWidth: 420,
      originalHeight: 340,
    );
    addTearDown(page.dispose);

    final captures = <TailStyle, Uint8List>{};
    for (final style in [
      TailStyle.none,
      TailStyle.curved,
      TailStyle.sharp,
      TailStyle.wavy,
      TailStyle.electric,
      TailStyle.thought,
    ]) {
      final bubble = BubblePlacement(
        caption: const CaptionLine(speaker: '', text: '尾巴测试', bubbleId: 't1'),
        x: 70,
        y: 50,
        width: 240,
        height: 120,
        shape: BubbleShape.ellipse,
        tailDirection: TailDirection.downRight,
        tailStyle: style,
        tailLength: 1.4,
      );
      page.placements = [bubble];
      page.captions = [bubble.caption];
      captures[style] = await _renderPageRgba(page);
    }

    for (final style in [
      TailStyle.curved,
      TailStyle.sharp,
      TailStyle.wavy,
      TailStyle.electric,
      TailStyle.thought,
    ]) {
      expect(
        _diffPixels(captures[TailStyle.none]!, captures[style]!),
        greaterThan(80),
        reason: '$style should paint visible pixels beyond TailStyle.none',
      );
    }
    expect(_diffPixels(captures[TailStyle.curved]!, captures[TailStyle.sharp]!),
        greaterThan(20));
    expect(_diffPixels(captures[TailStyle.curved]!, captures[TailStyle.wavy]!),
        greaterThan(20));
    expect(
        _diffPixels(captures[TailStyle.curved]!, captures[TailStyle.electric]!),
        greaterThan(40));
    expect(
        _diffPixels(captures[TailStyle.curved]!, captures[TailStyle.thought]!),
        greaterThan(40));

    final shortBubble = BubblePlacement(
      caption: const CaptionLine(speaker: '', text: '短尾', bubbleId: 'len-s'),
      x: 70,
      y: 40,
      width: 240,
      height: 120,
      shape: BubbleShape.ellipse,
      tailDirection: TailDirection.downRight,
      tailStyle: TailStyle.curved,
      tailLength: 0.45,
    );
    final longBubble = shortBubble.copyWith(tailLength: 2.3);
    page.placements = [shortBubble];
    final shortRgba = await _renderPageRgba(page);
    page.placements = [longBubble];
    final longRgba = await _renderPageRgba(page);
    expect(_diffPixels(shortRgba, longRgba), greaterThan(120));

    final longTip = bubbleTailGeometry(
      Rect.fromLTWH(longBubble.x, longBubble.y, longBubble.width, longBubble.height),
      longBubble,
    ).tip;
    final probe = Offset.lerp(
      Offset(longBubble.x + longBubble.width * .7, longBubble.y + longBubble.height),
      longTip,
      0.82,
    )!;
    expect(bubbleContainsPoint(longBubble, probe), isTrue);
    expect(bubbleContainsPoint(shortBubble, probe), isFalse);
    expect(
      bubbleContainsPoint(longBubble.copyWith(tailStyle: TailStyle.none), probe),
      isFalse,
    );

    final shoutNone = BubblePlacement(
      caption: const CaptionLine(speaker: '', text: '怒吼', bubbleId: 'sh-0'),
      x: 70,
      y: 50,
      width: 240,
      height: 120,
      shape: BubbleShape.shout,
      tailStyle: TailStyle.none,
    );
    final shoutLong = shoutNone.copyWith(tailStyle: TailStyle.sharp, tailLength: 2.0);
    page.placements = [shoutNone];
    final shoutNoneRgba = await _renderPageRgba(page);
    page.placements = [shoutLong];
    final shoutLongRgba = await _renderPageRgba(page);
    expect(_diffPixels(shoutNoneRgba, shoutLongRgba), greaterThan(200));
  });

  test('BCS v3 round-trips tailStyle, tailLength, and customBubbleStyleId cleanly',
      () async {
    final bg = await _makeSolidImage(800, 600);
    final page = ImagePage(
      name: 'p1.png',
      bytes: bg.bytes,
      image: bg.image,
      originalWidth: 800,
      originalHeight: 600,
    );
    addTearDown(page.dispose);

    final defaultBubble = BubblePlacement(
      caption: const CaptionLine(speaker: '', text: '普通台词', bubbleId: 'p1-b1'),
      x: 40,
      y: 40,
      width: 260,
      height: 120,
    );
    final customTailBubble = BubblePlacement(
      caption: const CaptionLine(speaker: '', text: '长闪电尾', bubbleId: 'p1-b2'),
      x: 340,
      y: 60,
      width: 280,
      height: 130,
      shape: BubbleShape.custom,
      customBubbleStyleId: 'cb-rose-01',
      tailDirection: TailDirection.downLeft,
      tailStyle: TailStyle.electric,
      tailLength: 1.75,
    );
    page.placements = [defaultBubble, customTailBubble];
    page.captions = [defaultBubble.caption, customTailBubble.caption];

    final exported = buildBcsScript([page], version: 3);
    expect(exported, contains('@气泡=自定义气泡'));
    expect(exported, contains('@自定义气泡ID=cb-rose-01'));
    expect(exported, contains('@尾巴样式=闪电尾'));
    expect(exported, contains('@尾巴长度=1.75'));

    final firstBlock = exported.split('@气泡ID=p1-b2').first;
    expect(firstBlock, isNot(contains('@尾巴样式=')));
    expect(firstBlock, isNot(contains('@尾巴长度=')));

    final parsed = parseCaptionScript(exported);
    expect(parsed.errors, isEmpty);
    expect(parsed.warnings, isEmpty);
    final spec2 = parsed.sections.single.captions[1].layout!;
    expect(spec2.shape, BubbleShape.custom);
    expect(spec2.customBubbleStyleId, 'cb-rose-01');
    expect(spec2.tailStyle, TailStyle.electric);
    expect(spec2.tailLength, closeTo(1.75, 0.001));
  });

  test('custom bubble 9-slice rendering, text safe area, share bundle & project embedding',
      () async {
    final tempDir = await Directory.systemTemp.createTemp('langbai_cb_test_');
    final originalProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    addTearDown(() async {
      CustomBubbleLibrary.instance.debugReset();
      PathProviderPlatform.instance = originalProvider;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    final bubblePng = await _makeCustomBubblePng(240, 140);
    final style = await CustomBubbleLibrary.instance.createFromImageBytes(
      id: 'cb-pink-frame',
      name: '樱粉花边气泡',
      bytes: bubblePng,
      category: '少女漫',
      author: '浪白',
      usageGuide: '少女漫心动告白或甜蜜日常对白时使用',
      scaleMode: CustomBubbleScaleMode.nineSlice,
      sliceLeft: 0.22,
      sliceTop: 0.24,
      sliceRight: 0.22,
      sliceBottom: 0.24,
      textInsetLeft: 0.12,
      textInsetTop: 0.28,
      textInsetRight: 0.12,
      textInsetBottom: 0.14,
      supportsTail: true,
    );

    final bubble = BubblePlacement(
      caption: const CaptionLine(speaker: '', text: '自定义气泡文字居中测试', bubbleId: 'cb-b1'),
      x: 50,
      y: 50,
      width: 300,
      height: 160,
      shape: BubbleShape.custom,
      customBubbleStyleId: style.id,
      tailLength: 1.5,
    );
    final textRect = const TextLayoutService().textArea(bubble);
    expect(textRect.left, closeTo(300 * 0.12, 0.5));
    expect(textRect.top, closeTo(160 * 0.28, 0.5));
    expect(textRect.width, closeTo(300 * (1 - 0.24), 0.5));
    expect(textRect.height, closeTo(160 * (1 - 0.42), 0.5));

    final bg = await _makeSolidImage(440, 320);
    final page = ImagePage(
      name: 'custom.png',
      bytes: bg.bytes,
      image: bg.image,
      originalWidth: 440,
      originalHeight: 320,
    );
    addTearDown(page.dispose);
    page.placements = [bubble];
    page.captions = [bubble.caption];

    final emptyPage = ImagePage(
      name: 'empty.png',
      bytes: bg.bytes,
      image: bg.image.clone(),
      originalWidth: 440,
      originalHeight: 320,
    );
    addTearDown(emptyPage.dispose);
    final emptyRgba = await _renderPageRgba(emptyPage);
    final customRgba = await _renderPageRgba(page);
    expect(_diffPixels(emptyRgba, customRgba), greaterThan(10000));

    final exportedPng = await renderPageForExport(page, 0);
    expect(exportedPng.bytes.length, greaterThan(500));

    final singleJson = encodeCustomBubbleShareBundle([style]);
    final decodedSingle = decodeCustomBubbleShareBundle(singleJson);
    expect(decodedSingle.styles.length, 1);
    expect(decodedSingle.styles.single.id, 'cb-pink-frame');
    expect(decodedSingle.styles.single.effectiveUsageGuide, '少女漫心动告白或甜蜜日常对白时使用');
    expect(decodedSingle.styles.single.textInsetTop, closeTo(0.28, 0.001));
    expect(decodedSingle.styles.single.supportsTail, isTrue);

    final second = style.copyWith(
      id: 'cb-stretch-02',
      name: '拉伸涂鸦框',
      scaleMode: CustomBubbleScaleMode.stretch,
    );
    final packJson = encodeCustomBubbleShareBundle(
      [style, second],
      bundleName: '合集包',
      author: '浪白',
    );
    final decodedPack = decodeCustomBubbleShareBundle(packJson);
    expect(decodedPack.styles.length, 2);
    expect(decodedPack.bundleName, '合集包');
    expect(decodedPack.author, '浪白');

    expect(
      () => decodeCustomBubbleShareBundle('{"format":"unknown"}'),
      throwsFormatException,
    );

    final encodedProject = encodeProject([page], buildBcsScript([page]));
    CustomBubbleLibrary.instance.debugReset();
    expect(CustomBubbleLibrary.instance.styleFor(style.id), isNull);

    final reopened = await decodeProject(encodedProject);
    addTearDown(() {
      for (final p in reopened.pages) {
        p.dispose();
      }
    });
    expect(reopened.customBubbleStyles.length, 1);
    expect(reopened.customBubbleStyles.single.id, 'cb-pink-frame');
    expect(CustomBubbleLibrary.instance.styleFor('cb-pink-frame'), isNotNull);
    expect(CustomBubbleLibrary.instance.imageFor('cb-pink-frame'), isNotNull);
    expect(reopened.pages.single.placements.single.tailLength, closeTo(1.5, 0.001));
  });

  test('BubbleFrameRecipe rasterizer and AiBubblePolicy allowlist & prompt generation work cleanly',
      () async {
    final tempDir = await Directory.systemTemp.createTemp('langbai_editor_test_');
    final originalProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    addTearDown(() async {
      CustomBubbleLibrary.instance.debugReset();
      PathProviderPlatform.instance = originalProvider;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    // 1. Every BubbleFrameBaseShape renders cleanly to PNG and round-trips recipe JSON.
    for (final shape in BubbleFrameBaseShape.values) {
      final recipe = BubbleFrameRecipe(
        baseShape: shape,
        fillColorValue: 0xffeef6ff,
        strokeColorValue: 0xff2563eb,
        strokeWidth: 7,
        strokeStyle: BubbleFrameStrokeStyle.doubleLine,
        sparkleAccents: true,
        freehandStrokes: const [
          BubbleFreehandStroke(
            points: [Offset(0.1, 0.2), Offset(0.3, 0.25), Offset(0.5, 0.2)],
            colorValue: 0xffe94d72,
            width: 6,
          ),
        ],
      );
      final roundTrip = BubbleFrameRecipe.fromJson(recipe.toJson());
      expect(roundTrip.baseShape, shape);
      expect(roundTrip.freehandStrokes.length, 1);
      final png = await renderBubbleFrameRecipeToPng(recipe, width: 400, height: 240);
      expect(png.length, greaterThan(400));
    }

    // 2. Create custom bubble via MCP create_custom_bubble_from_recipe with name & usageGuide.
    final created = await McpBridgeController.instance.executeCommand(
      'create_custom_bubble_from_recipe',
      {
        'id': 'cb-system-blue',
        'name': '系统蓝框',
        'usageGuide': '角色触发游戏系统面板或任务弹窗时使用',
        'baseShape': 'chamfer',
        'fillColor': '#0F172A',
        'strokeColor': '#38BDF8',
        'strokeWidth': 8,
        'supportsTail': false,
      },
    );
    expect(created['styleId'], 'cb-system-blue');
    expect(created['usageGuide'], '角色触发游戏系统面板或任务弹窗时使用');

    // 3. Configure AiBubblePolicy to allow ONLY ellipse, thought, and cb-system-blue.
    const policy = AiBubblePolicy(
      allowedBuiltinShapeNames: ['ellipse', 'thought'],
      allowedCustomBubbleIds: ['cb-system-blue'],
      enforceStrict: true,
      builtInUsageOverrides: {'ellipse': '普通角色张口说话时使用'},
    );
    final settings = AppSettings(aiBubblePolicy: policy);
    final decodedSettings = AppSettings.fromJson(settings.toJson());
    expect(decodedSettings.aiBubblePolicy.enforceStrict, isTrue);
    expect(
      decodedSettings.aiBubblePolicy.resolvedAllowedBuiltins(),
      {BubbleShape.ellipse, BubbleShape.thought},
    );

    final installed = CustomBubbleLibrary.instance.styles;
    final promptSection = decodedSettings.aiBubblePolicy.buildPromptSection(installed);
    expect(promptSection, contains('@气泡=对话气泡'));
    expect(promptSection, contains('普通角色张口说话时使用'));
    expect(promptSection, contains('系统蓝框'));
    expect(promptSection, contains('@自定义气泡ID=cb-system-blue'));
    expect(promptSection, contains('角色触发游戏系统面板或任务弹窗时使用'));
    expect(promptSection, contains('禁止使用的气泡'));
    expect(promptSection, contains('惊喊气泡'));

    // 4. Strict validation passes allowed bubbles and rejects disallowed ones.
    expect(
      decodedSettings.aiBubblePolicy.validateBubbles(
        const [
          (shape: BubbleShape.ellipse, customStyleId: null, label: 'b1'),
          (shape: BubbleShape.custom, customStyleId: 'cb-system-blue', label: 'b2'),
        ],
        installed,
      ),
      isEmpty,
    );
    final violations = decodedSettings.aiBubblePolicy.validateBubbles(
      const [
        (shape: BubbleShape.shout, customStyleId: null, label: 'b3'),
      ],
      installed,
    );
    expect(violations.length, 1);
    expect(violations.first, contains('惊喊气泡'));
  });

  testWidgets('Flutter live MCP WorkspaceController executes full high-privilege pipeline with strict AI bubble policy and undo',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('langbai_mcp_widget_'),
    );
    PathProviderPlatform.instance = _TestPathProvider(tempDir!.path);
    CustomBubbleLibrary.instance.debugReset();
    addTearDown(() {
      CustomBubbleLibrary.instance.debugReset();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final project = await tester.runAsync(() => createLocalProject('MCP 集成测试工程'));
    final img1 = await tester.runAsync(
      () => _makeSolidImage(600, 400, color: const Color(0xff334455)),
    );
    final img2 = await tester.runAsync(
      () => _makeSolidImage(600, 400, color: const Color(0xff553344)),
    );
    final img3 = await tester.runAsync(
      () => _makeSolidImage(600, 400, color: const Color(0xff335544)),
    );
    final customPng = await tester.runAsync(() => _makeCustomBubblePng(200, 120));
    addTearDown(() {
      img1!.image.dispose();
      img2!.image.dispose();
      img3!.image.dispose();
    });

    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: WorkspaceScreen(
            projectId: project!.id,
            projectName: project.name,
            onExitToProjects: () {},
          ),
        ),
      ),
    );
    // Allow WorkspaceScreen initState async load to complete cleanly.
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    final mcp = McpBridgeController.instance;

    Future<Map<String, dynamic>> callMcp(
      String tool,
      Map<String, dynamic> args,
    ) async {
      final res = await tester.runAsync(() => mcp.executeCommand(tool, args));
      await tester.pump(const Duration(milliseconds: 30));
      return res!;
    }

    // 1. Import 2 images
    final importRes = await callMcp('import_images', {
      'files': [
        {'name': '01.png', 'base64': base64Encode(img1!.bytes)},
        {'name': '02.png', 'base64': base64Encode(img2!.bytes)},
      ],
    });
    expect(importRes['totalPages'], 2);

    // 2. Insert 3rd image in the middle (index 1)
    final insertRes = await callMcp('insert_images', {
      'index': 1,
      'files': [
        {'name': 'mid.png', 'base64': base64Encode(img3!.bytes)},
      ],
    });
    expect(insertRes['totalPages'], 3);

    // 3. Reorder pages: move index 2 -> 0
    final reorderRes = await callMcp('reorder_pages', {
      'fromIndex': 2,
      'toIndex': 0,
    });
    final pageOrder = reorderRes['pageOrder'] as List;
    expect((pageOrder[0] as Map)['name'], '02.png');

    // 4. Import custom bubble via MCP with usageGuide
    final customRes = await callMcp('import_custom_bubble_image', {
      'id': 'cb-mcp-demo',
      'name': 'MCP自定义框',
      'usageGuide': '角色发送弹窗私信时使用',
      'supportsTail': true,
      'file': {'name': 'frame.png', 'mime': 'image/png', 'base64': base64Encode(customPng!)},
    });
    expect(customRes['styleId'], 'cb-mcp-demo');

    // 5. Set strict AI bubble policy allowing only ellipse & cb-mcp-demo
    await callMcp('set_ai_bubble_policy', {
      'allowedBuiltinShapes': ['ellipse'],
      'allowedCustomBubbleIds': ['cb-mcp-demo'],
      'enforceStrict': true,
    });
    // Wait briefly for workspace policy listener to refresh _settings
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump(const Duration(milliseconds: 30));

    final policyRes = await callMcp('get_ai_bubble_policy', {});
    expect(policyRes['enforceStrict'], isTrue);
    expect((policyRes['allowedCustomBubbles'] as List).length, 1);

    // Disallowed shape (shout) must be blocked!
    Object? blockedError;
    await tester.runAsync(() async {
      try {
        await mcp.executeCommand('add_bubble', {
          'pageIndex': 0,
          'text': '不允许的惊喊',
          'shape': 'shout',
        });
      } catch (error) {
        blockedError = error;
      }
    });
    expect(blockedError, isA<StateError>());
    expect(blockedError.toString(), contains('惊喊气泡'));

    // Allowed custom bubble with wavy tail + 1.8x length succeeds!
    final addRes = await callMcp('add_bubble', {
      'pageIndex': 0,
      'text': '由外部 Agent 创建的台词！',
      'shape': 'custom',
      'customBubbleStyleId': 'cb-mcp-demo',
      'tailDirection': 'downLeft',
      'tailStyle': 'wavy',
      'tailLength': 1.8,
    });
    final createdBubble = addRes['bubble'] as Map;
    expect(createdBubble['shape'], 'custom');
    expect(createdBubble['tailStyle'], 'wavy');
    expect(createdBubble['tailLength'], 1.8);

    // 6. Export BCS v3 script, edit text, and import back via MCP
    final exportedRes = await callMcp('export_bcs_script', {'version': 3});
    final script = exportedRes['script'] as String;
    expect(script, contains('@尾巴样式=波浪尾'));
    expect(script, contains('@尾巴长度=1.8'));
    expect(script, contains('@自定义气泡ID=cb-mcp-demo'));

    final editedScript = script.replaceFirst('由外部 Agent 创建的台词！', '脚本回写后的新台词');
    final applyRes = await callMcp('import_bcs_script', {'script': editedScript});
    expect(applyRes['bubbleCount'], 1);

    final listRes = await callMcp('list_bubbles', {'pageIndex': 0});
    expect(((listRes['bubbles'] as List).first as Map)['text'], '脚本回写后的新台词');

    // 7. Replace page image keeping annotations
    final replaceRes = await callMcp('replace_page_image', {
      'pageIndex': 0,
      'keepAnnotations': true,
      'file': {'name': 'replaced.png', 'base64': base64Encode(img1.bytes)},
    });
    expect(replaceRes['name'], 'replaced.png');
    expect(replaceRes['bubbleCount'], 1);

    // 8. Undo restores previous image name!
    final undoRes = await callMcp('undo', {'steps': 1});
    expect(undoRes['undoneSteps'], 1);
    final pagesAfterUndo = await callMcp('list_pages', {});
    expect(((pagesAfterUndo['pages'] as List).first as Map)['name'], '02.png');

    // 9. Render preview PNG returns valid base64 PNG
    final previewRes = await callMcp('render_page_preview', {'pageIndex': 0});
    expect((previewRes['pngBase64'] as String).length, greaterThan(100));

    // 9b. Live MCP freeform tail update & reset!
    final freeTailRes = await callMcp('update_bubble', {
      'pageIndex': 0,
      'bubbleIndex': 0,
      'tailTipOffsetX': -0.95,
      'tailTipOffsetY': 0.85,
      'tailBaseAngle': 2.25,
      'tailBend': -0.65,
      'tailWidth': 1.45,
    });
    final updatedTailBubble = freeTailRes['bubble'] as Map;
    expect(updatedTailBubble['tailTipOffsetX'], closeTo(-0.95, 0.01));
    expect(updatedTailBubble['tailTipOffsetY'], closeTo(0.85, 0.01));
    expect(updatedTailBubble['tailBend'], closeTo(-0.65, 0.01));
    expect(updatedTailBubble['tailWidth'], closeTo(1.45, 0.01));

    final resetTailRes = await callMcp('update_bubble', {
      'pageIndex': 0,
      'bubbleIndex': 0,
      'resetTail': true,
    });
    final resetTailBubble = resetTailRes['bubble'] as Map;
    expect(resetTailBubble.containsKey('tailTipOffsetX'), isFalse);
    expect(resetTailBubble.containsKey('tailBend'), isFalse);

    // 10. Open Bubble Frame Editor UI dialog, name a bubble + write usage guide + save!
    CustomBubbleStyle? savedFromEditor;
    showBubbleFrameEditorDialog(
      tester.element(find.byType(WorkspaceScreen)),
    ).then((value) => savedFromEditor = value);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(
      find.byKey(const ValueKey('frame-editor-name')),
      '手绘吐槽气泡',
    );
    await tester.enterText(
      find.byKey(const ValueKey('frame-editor-usage')),
      '主角无语翻白眼内心疯狂吐槽时使用',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('frame-editor-save')));
    final editorDeadline = Stopwatch()..start();
    while (savedFromEditor == null &&
        editorDeadline.elapsed < const Duration(seconds: 6)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(savedFromEditor, isNotNull);
    expect(savedFromEditor!.name, '手绘吐槽气泡');
    expect(savedFromEditor!.effectiveUsageGuide, '主角无语翻白眼内心疯狂吐槽时使用');
    expect(savedFromEditor!.editorRecipe, isNotNull);

    // 11. Open AI Bubble Policy UI dialog, select preset "仅常用 3 款", save!
    AppSettings? savedPolicySettings;
    showAiBubblePolicyDialog(
      tester.element(find.byType(WorkspaceScreen)),
      const AppSettings(),
    ).then((value) => savedPolicySettings = value);
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.tap(find.byKey(const ValueKey('ai-policy-preset-basic3')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-policy-save')));
    final policyDeadline = Stopwatch()..start();
    while (savedPolicySettings == null &&
        policyDeadline.elapsed < const Duration(seconds: 6)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(savedPolicySettings, isNotNull);
    expect(
      savedPolicySettings!.aiBubblePolicy.resolvedAllowedBuiltins(),
      {BubbleShape.ellipse, BubbleShape.thought, BubbleShape.rounded},
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  test('360° freeform tail geometry, seamless union, BCS v3 & codec round-trip',
      () async {
    final bg = await _makeSolidImage(900, 700, color: const Color(0xff1e293b));
    final page = ImagePage(
      name: 'freeform.png',
      bytes: bg.bytes,
      image: bg.image,
      originalWidth: 900,
      originalHeight: 700,
    );

    const rect = ui.Rect.fromLTWH(280, 220, 260, 150);
    final cases = <BubblePlacement>[
      const BubblePlacement(
        caption: CaptionLine(speaker: '', text: '左向弯尾', bubbleId: 'p1-b1'),
        x: 280,
        y: 220,
        width: 260,
        height: 150,
        shape: BubbleShape.ellipse,
        tailStyle: TailStyle.curved,
        tailTipOffsetX: -1.15,
        tailTipOffsetY: 0.12,
        tailBaseAngle: 2.85,
        tailBend: 0.75,
        tailWidth: 1.5,
      ),
      const BubblePlacement(
        caption: CaptionLine(speaker: '', text: '云朵闪电尾', bubbleId: 'p1-b2'),
        x: 280,
        y: 220,
        width: 260,
        height: 150,
        shape: BubbleShape.thought,
        tailStyle: TailStyle.electric,
        tailTipOffsetX: 1.05,
        tailTipOffsetY: 1.15,
        tailBend: -0.35,
        tailWidth: 1.25,
      ),
      const BubblePlacement(
        caption: CaptionLine(speaker: '', text: '上指圆珠', bubbleId: 'p1-b3'),
        x: 280,
        y: 220,
        width: 260,
        height: 150,
        shape: BubbleShape.thought,
        tailStyle: TailStyle.thought,
        tailTipOffsetX: 0.15,
        tailTipOffsetY: -1.25,
        tailBend: 0.6,
        tailWidth: 1.2,
      ),
      const BubblePlacement(
        caption: CaptionLine(speaker: '', text: '爆发自由尖尾', bubbleId: 'p1-b4'),
        x: 280,
        y: 220,
        width: 260,
        height: 150,
        shape: BubbleShape.shout,
        tailStyle: TailStyle.sharp,
        tailTipOffsetX: -0.95,
        tailTipOffsetY: -0.95,
        tailBend: -0.55,
        tailWidth: 1.4,
      ),
      const BubblePlacement(
        caption: CaptionLine(speaker: '', text: '波浪弯尾', bubbleId: 'p1-b5'),
        x: 280,
        y: 220,
        width: 260,
        height: 150,
        shape: BubbleShape.wavy,
        tailStyle: TailStyle.wavy,
        tailTipOffsetX: 0.9,
        tailTipOffsetY: -0.6,
        tailBend: 0.5,
        tailWidth: 1.1,
      ),
    ];

    for (final b in cases) {
      final ctrl = bubbleTailControlGeometry(rect, b);
      expect(
        ctrl.tip.dx,
        closeTo(rect.center.dx + b.tailTipOffsetX! * rect.width, 0.01),
      );
      expect(
        ctrl.tip.dy,
        closeTo(rect.center.dy + b.tailTipOffsetY! * rect.height, 0.01),
      );
      // Tail tip / mid-spine (bendHandle) must be hit-testable!
      final probe = b.tailStyle == TailStyle.thought
          ? ctrl.tip
          : ctrl.spinePoint(0.45);
      expect(
        bubbleContainsPoint(b, probe),
        isTrue,
        reason: 'Freeform tail ${b.caption.text} should hit-test along bent spine',
      );
      if (b.tailStyle != TailStyle.thought) {
        final outline = bubbleOutlinePath(rect, b);
        expect(
          outline.computeMetrics().length,
          1,
          reason: '${b.caption.text} (${b.shape.name}+${b.tailStyle.name}) contours',
        );
      }
    }

    // Round-trip via BCS v3
    page.captions = [for (final b in cases) b.caption];
    page.placements = cases;
    final bcs = buildBcsScript([page], version: 3);
    expect(bcs, contains('@尾尖偏移=-1.15,0.12'));
    expect(bcs, contains('@尾根角度='));
    expect(bcs, contains('@尾巴弯度=0.75'));
    expect(bcs, contains('@尾巴宽度=1.5'));

    final parsed = parseCaptionScript(bcs);
    expect(parsed.errors, isEmpty);
    expect(parsed.warnings, isEmpty);
    final firstSpec = parsed.sections.first.captions.first.layout!;
    expect(firstSpec.tailTipOffsetX, closeTo(-1.15, 0.001));
    expect(firstSpec.tailTipOffsetY, closeTo(0.12, 0.001));
    expect(firstSpec.tailBaseAngle, closeTo(2.85, 0.01));
    expect(firstSpec.tailBend, closeTo(0.75, 0.001));
    expect(firstSpec.tailWidth, closeTo(1.5, 0.001));

    // Round-trip via project codec
    final encoded = encodeProject([page], bcs);
    final decoded = await decodeProject(encoded);
    final restored = decoded.pages.first.placements.first;
    expect(restored.tailTipOffsetX, closeTo(-1.15, 0.001));
    expect(restored.tailTipOffsetY, closeTo(0.12, 0.001));
    expect(restored.tailBaseAngle, closeTo(2.85, 0.001));
    expect(restored.tailBend, closeTo(0.75, 0.001));
    expect(restored.tailWidth, closeTo(1.5, 0.001));

    // Confirm export renders cleanly with zero exceptions
    final rendered = await renderPageForExport(page, 0);
    expect(rendered.bytes.length, greaterThan(1000));
    bg.image.dispose();
  });

  test('detectAutoBubbleGuideMetrics & buildAgentMcpOnboardingPrompt work cleanly',
      () async {
    // Render a transparent 400x260 PNG with a centered white framed bubble
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final rrect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(40, 30, 320, 200),
      const Radius.circular(36),
    );
    canvas.drawRRect(rrect, Paint()..color = Colors.white);
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10,
    );
    final picture = recorder.endRecording();
    final img = await picture.toImage(400, 260);
    final metrics = await detectAutoBubbleGuideMetrics(img);
    img.dispose();
    picture.dispose();

    expect(metrics.insetLeft, greaterThan(0.10));
    expect(metrics.insetRight, greaterThan(0.10));
    expect(metrics.insetTop, greaterThan(0.10));
    expect(metrics.insetBottom, greaterThan(0.10));
    expect(metrics.insetLeft + metrics.insetRight, lessThan(0.70));
    expect(metrics.insetTop + metrics.insetBottom, lessThan(0.70));
    expect(math.max(metrics.sliceLeft, metrics.sliceRight), lessThanOrEqualTo(0.45));

    // Verify onboarding prompt includes URL, stdio snippet, freeform tail docs & policy
    const status = McpServerStatus(
      supported: true,
      enabled: true,
      running: true,
      url: 'http://127.0.0.1:41835/mcp',
      stdioScriptPath: 'C:/mcp/server.js',
      toolCount: 42,
      stdioConfigSnippet: '{"mcpServers":{"langbai":{}}}',
      httpConfigSnippet: '{"url":"http://127.0.0.1:41835/mcp"}',
    );
    final prompt = buildAgentMcpOnboardingPrompt(
      status,
      policy: const AiBubblePolicy(
        allowedBuiltinShapeNames: ['ellipse', 'thought'],
      ),
    );
    expect(prompt, contains('http://127.0.0.1:41835/mcp'));
    expect(prompt, contains('C:/mcp/server.js'));
    expect(prompt, contains('tailTipOffsetX'));
    expect(prompt, contains('removeBackground'));
    expect(prompt, contains('create_custom_tail'));
    expect(prompt, contains('@气泡=对话气泡'));
    expect(prompt, contains('@气泡=心理气泡'));
  });

  test(
      'processImportedBubbleImage removes exterior white backdrop while preserving interior white fill, trims margins, and detects guides',
      () async {
    // Draw a raw 420x300 JPG-like opaque white canvas containing a centered
    // black-outlined white speech bubble with generous outer padding.
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 420, 300),
      Paint()..color = const Color(0xffffffff),
    );
    final bubbleRRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(70, 50, 280, 190),
      const Radius.circular(42),
    );
    canvas.drawRRect(bubbleRRect, Paint()..color = const Color(0xffffffff));
    canvas.drawRRect(
      bubbleRRect,
      Paint()
        ..color = const Color(0xff141518)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10,
    );
    final pic = recorder.endRecording();
    final rawImg = await pic.toImage(420, 300);
    pic.dispose();

    final processed = await processImportedBubbleImage(
      rawImg,
      removeBackground: true,
      bgTolerance: 28,
      trimTransparent: true,
    );
    rawImg.dispose();

    expect(processed.backgroundRemoved, isTrue);
    expect(processed.trimmed, isTrue);
    // Outer 70px/50px white margin was trimmed down close to ~290x200!
    expect(processed.width, lessThan(330));
    expect(processed.height, lessThan(240));
    expect(processed.width, greaterThan(250));
    expect(processed.height, greaterThan(170));

    // Decode output PNG and check corner alpha == 0 (transparent exterior)
    // AND center alpha == 255 & white RGB (interior white preserved!).
    final outImg = await decodeOriginalImage(processed.pngBytes);
    final rgba = (await outImg.toByteData(format: ui.ImageByteFormat.rawRgba))!
        .buffer
        .asUint8List();
    int alphaAt(int x, int y) => rgba[(y * outImg.width + x) * 4 + 3];
    int redAt(int x, int y) => rgba[(y * outImg.width + x) * 4];
    expect(alphaAt(0, 0), 0, reason: 'Exterior corner must be transparent');
    expect(alphaAt(outImg.width - 1, outImg.height - 1), 0);
    expect(
      alphaAt(outImg.width ~/ 2, outImg.height ~/ 2),
      255,
      reason: 'Bubble interior white fill must stay opaque!',
    );
    expect(redAt(outImg.width ~/ 2, outImg.height ~/ 2), greaterThan(240));
    outImg.dispose();

    // Auto-detected safe area should stay comfortably inside the bubble
    expect(processed.metrics.insetLeft, greaterThan(0.08));
    expect(processed.metrics.insetLeft + processed.metrics.insetRight, lessThan(0.65));
    expect(processed.metrics.insetTop + processed.metrics.insetBottom, lessThan(0.65));
  });

  test(
      'CustomTailStyle vector/bead/image rendering, hit-test, share bundle, BCS v3 & project codec round-trip',
      () async {
    final tempDir = await Directory.systemTemp.createTemp('langbai_custom_tail_');
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    addTearDown(() async {
      await tempDir.delete(recursive: true);
    });

    final library = CustomTailLibrary.instance;
    await library.ensureLoaded();

    // 1. Create a sculpted vector tail (seamless union capable)
    final sculpted = CustomTailStyle(
      id: 'ct-test-sculpted',
      name: '双叉电尾',
      kind: CustomTailKind.vector,
      usageGuide: '吐槽爆发用',
      recipe: customTailRecipeForPreset('forked'),
      createdAt: DateTime.utc(2026, 12, 17),
    );
    // 2. Create a heart bead chain tail
    final heartChain = CustomTailStyle(
      id: 'ct-test-hearts',
      name: '心动爱心串',
      kind: CustomTailKind.vector,
      usageGuide: '恋爱心动',
      recipe: customTailRecipeForPreset('heartChain'),
      createdAt: DateTime.utc(2026, 12, 17),
    );
    // 3. Create a transparent image tail
    final tailCanvasRec = ui.PictureRecorder();
    final tc = Canvas(tailCanvasRec);
    final tri = Path()
      ..moveTo(40, 12)
      ..lineTo(80, 12)
      ..lineTo(60, 108)
      ..close();
    tc.drawPath(tri, Paint()..color = const Color(0xfff43f5e));
    tc.drawPath(
      tri,
      Paint()
        ..color = const Color(0xff141518)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4,
    );
    final tailPic = tailCanvasRec.endRecording();
    final tailImg = await tailPic.toImage(120, 120);
    final tailPng = (await tailImg.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    tailImg.dispose();
    tailPic.dispose();

    final imageTail = CustomTailStyle(
      id: 'ct-test-img',
      name: '手绘红尖尾',
      kind: CustomTailKind.image,
      imageBytes: tailPng,
      imageWidth: 120,
      imageHeight: 120,
      rootAnchorX: 0.5,
      rootAnchorY: 0.1,
      tipAnchorX: 0.5,
      tipAnchorY: 0.9,
      createdAt: DateTime.utc(2026, 12, 17),
    );

    await library.upsertAll([sculpted, heartChain, imageTail]);

    // Share bundle round-trip
    final shareJson = encodeCustomTailShareBundle(
      [sculpted, heartChain, imageTail],
      bundleName: '测试尾巴包',
      author: 'tester',
    );
    final decodedShare = decodeCustomTailShareBundle(shareJson);
    expect(decodedShare.styles.length, 3);
    expect(decodedShare.styles[0].id, 'ct-test-sculpted');
    expect(decodedShare.styles[1].recipe.beadShape, CustomTailBeadShape.heart);
    expect(decodedShare.styles[2].isImage, isTrue);

    // Render all 3 custom tails onto an ImagePage + check hit-test & union contours
    final bg = await _makeSolidImage(900, 600, color: const Color(0xff0f172a));
    final page = ImagePage(
      name: 'custom-tails.png',
      bytes: bg.bytes,
      image: bg.image,
      originalWidth: 900,
      originalHeight: 600,
    );
    final placements = <BubblePlacement>[
      const BubblePlacement(
        caption: CaptionLine(speaker: '', text: '矢量塑形尾', bubbleId: 'p1-b1'),
        x: 60,
        y: 120,
        width: 220,
        height: 120,
        shape: BubbleShape.ellipse,
        tailStyle: TailStyle.custom,
        customTailStyleId: 'ct-test-sculpted',
        tailTipOffsetX: -0.75,
        tailTipOffsetY: 1.05,
        tailBend: 0.45,
      ),
      const BubblePlacement(
        caption: CaptionLine(speaker: '', text: '爱心串尾', bubbleId: 'p1-b2'),
        x: 340,
        y: 120,
        width: 220,
        height: 120,
        shape: BubbleShape.thought,
        tailStyle: TailStyle.custom,
        customTailStyleId: 'ct-test-hearts',
        tailTipOffsetX: 0.15,
        tailTipOffsetY: 1.15,
        tailBend: -0.5,
      ),
      const BubblePlacement(
        caption: CaptionLine(speaker: '', text: '贴图尾巴', bubbleId: 'p1-b3'),
        x: 620,
        y: 120,
        width: 220,
        height: 120,
        shape: BubbleShape.ellipse,
        tailStyle: TailStyle.custom,
        customTailStyleId: 'ct-test-img',
        tailTipOffsetX: 0.85,
        tailTipOffsetY: 0.95,
      ),
    ];
    page.captions = [for (final p in placements) p.caption];
    page.placements = placements;

    // Sculpted vector tail with followBubbleColors=true should seamlessly union (1 contour)
    final r0 = Rect.fromLTWH(60, 120, 220, 120);
    expect(bubbleOutlinePath(r0, placements[0]).computeMetrics().length, 1);

    // Hit-testing along each custom tail spine must return true
    for (final b in placements) {
      final r = Rect.fromLTWH(b.x, b.y, b.width, b.height);
      final ctrl = bubbleTailControlGeometry(r, b);
      expect(bubbleContainsPoint(b, ctrl.spinePoint(0.55)), isTrue);
    }

    // BCS v3 round-trip
    final bcs = buildBcsScript([page], version: 3);
    expect(bcs, contains('@尾巴样式=自定义尾巴'));
    expect(bcs, contains('@自定义尾巴ID=ct-test-sculpted'));
    expect(bcs, contains('@自定义尾巴ID=ct-test-hearts'));
    expect(bcs, contains('@自定义尾巴ID=ct-test-img'));
    final parsed = parseCaptionScript(bcs);
    expect(parsed.errors, isEmpty);
    expect(parsed.warnings, isEmpty);
    expect(parsed.sections.first.captions[0].layout!.tailStyle, TailStyle.custom);
    expect(
      parsed.sections.first.captions[0].layout!.customTailStyleId,
      'ct-test-sculpted',
    );

    // Project codec round-trip embeds & restores custom tail styles even after clearing registry
    final encoded = encodeProject([page], bcs);
    await library.remove('ct-test-sculpted');
    await library.remove('ct-test-hearts');
    await library.remove('ct-test-img');
    expect(library.styleFor('ct-test-sculpted'), isNull);

    final decoded = await decodeProject(encoded);
    expect(decoded.pages.first.placements[0].tailStyle, TailStyle.custom);
    expect(
      decoded.pages.first.placements[0].customTailStyleId,
      'ct-test-sculpted',
    );
    expect(library.styleFor('ct-test-sculpted'), isNotNull);
    expect(library.styleFor('ct-test-img')?.isImage, isTrue);

    final rendered = await renderPageForExport(decoded.pages.first, 0);
    expect(rendered.bytes.length, greaterThan(1000));
    bg.image.dispose();
  });

  testWidgets(
      'MCP raw-image-to-usable-bubble pipeline & custom tail editor + MCP lifecycle',
      (tester) async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('langbai_phase_b_mcp_'),
    ))!;
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    addTearDown(() {
      CustomBubbleLibrary.instance.debugReset();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    // Build a raw opaque white-background bubble image for the Agent to process via MCP
    late Uint8List rawPngBytes;
    await tester.runAsync(() async {
      final rec = ui.PictureRecorder();
      final c = Canvas(rec);
      c.drawRect(
        const Rect.fromLTWH(0, 0, 360, 240),
        Paint()..color = Colors.white,
      );
      final rr = RRect.fromRectAndRadius(
        const Rect.fromLTWH(50, 40, 260, 160),
        const Radius.circular(32),
      );
      c.drawRRect(rr, Paint()..color = const Color(0xfffffbeb));
      c.drawRRect(
        rr,
        Paint()
          ..color = const Color(0xff1e293b)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 8,
      );
      final p = rec.endRecording();
      final rawImg = await p.toImage(360, 240);
      rawPngBytes = (await rawImg.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      rawImg.dispose();
      p.dispose();
    });

    final mcp = McpBridgeController.instance;
    await tester.runAsync(() => CustomBubbleLibrary.instance.ensureLoaded());
    await tester.runAsync(() => CustomTailLibrary.instance.ensureLoaded());

    // 1. Agent imports raw white-background image with removeBackground + trimTransparent + autoDetectGuides
    late Map<String, dynamic> imported;
    await tester.runAsync(() async {
      imported = await mcp.executeCommand('import_custom_bubble_image', {
        'id': 'cb-raw-processed',
        'name': 'Agent自动处理气泡',
        'usageGuide': '角色吐槽专用',
        'removeBackground': true,
        'trimTransparent': true,
        'autoDetectGuides': true,
        'supportsTail': true,
        'file': {
          'name': 'raw_bubble.png',
          'base64': base64Encode(rawPngBytes),
        },
      });
    });
    expect(imported['styleId'], 'cb-raw-processed');
    expect(imported['backgroundRemoved'], isTrue);
    expect(imported['trimmed'], isTrue);
    expect(imported['autoDetectedGuides'], isTrue);
    expect((imported['imageWidth'] as int), lessThan(320));

    // 2. Agent renders visual preview with guides + sample text
    late Map<String, dynamic> preview;
    await tester.runAsync(() async {
      preview = await mcp.executeCommand('preview_custom_bubble', {
        'styleId': 'cb-raw-processed',
        'sampleText': '测试居中文字',
        'showGuides': true,
      });
    });
    expect((preview['pngBase64'] as String).length, greaterThan(200));

    // 3. Agent fine-tunes safe area & usage guide via update_custom_bubble
    late Map<String, dynamic> updated;
    await tester.runAsync(() async {
      updated = await mcp.executeCommand('update_custom_bubble', {
        'styleId': 'cb-raw-processed',
        'textInsetLeft': 0.16,
        'textInsetRight': 0.16,
        'usageGuide': '吐槽与内心戏通用',
      });
    });
    expect(updated['textInsetLeft'], closeTo(0.16, 0.001));
    expect(updated['usageGuide'], '吐槽与内心戏通用');

    // 4. Agent creates custom tail, lists tails, exports pack, and deletes cleanly
    late Map<String, dynamic> createdTail;
    await tester.runAsync(() async {
      createdTail = await mcp.executeCommand('create_custom_tail', {
        'id': 'ct-mcp-star',
        'name': '星光串尾',
        'preset': 'starChain',
        'usageGuide': '偶像闪亮登场',
      });
    });
    expect(createdTail['tailStyleId'], 'ct-mcp-star');
    expect(createdTail['mode'], 'beadChain');

    late Map<String, dynamic> tailList;
    await tester.runAsync(() async {
      tailList = await mcp.executeCommand('list_custom_tails', {});
    });
    expect(
      (tailList['styles'] as List).any((e) => (e as Map)['id'] == 'ct-mcp-star'),
      isTrue,
    );

    late Map<String, dynamic> exportedTailPack;
    await tester.runAsync(() async {
      exportedTailPack = await mcp.executeCommand('export_custom_tail_pack', {
        'tailStyleIds': ['ct-mcp-star'],
      });
    });
    expect(exportedTailPack['exportedCount'], 1);
    expect(
      exportedTailPack['packJson'].toString(),
      contains('langbai-custom-tail-pack'),
    );

    // 5. Open Custom Tail Editor UI dialog, pick template, enter name & save
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final hostKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(body: SizedBox(key: hostKey)),
      ),
    );
    await tester.pump();

    CustomTailStyle? savedTailFromUi;
    showTailEditorDialog(hostKey.currentContext!)
        .then((value) => savedTailFromUi = value);
    await tester.pump(const Duration(milliseconds: 160));
    await tester.enterText(
      find.byKey(const ValueKey('tail-editor-name')),
      '手塑闪电尾',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('tail-editor-save')));
    final deadline = Stopwatch()..start();
    while (savedTailFromUi == null &&
        deadline.elapsed < const Duration(seconds: 6)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(savedTailFromUi, isNotNull);
    expect(savedTailFromUi!.name, '手塑闪电尾');

    await tester.runAsync(() => mcp.executeCommand('delete_custom_tail', {
          'tailStyleId': 'ct-mcp-star',
        }));
    await tester.runAsync(() => mcp.executeCommand('delete_custom_bubble', {
          'styleId': 'cb-raw-processed',
        }));
  });

  test(
      'Unified Bubble Combo ([框+尾巴] & [纯气泡框]): auto tail inheritance, bundled share pack, project embedding & MCP preview',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await Directory.systemTemp.createTemp('langbai_combo_test_');
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    addTearDown(() async {
      CustomBubbleLibrary.instance.debugReset();
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    final mcp = McpBridgeController.instance;
    await CustomBubbleLibrary.instance.ensureLoaded();
    await CustomTailLibrary.instance.ensureLoaded();

    // 1. Create a raw white-background pink bubble image
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawRect(const Rect.fromLTWH(0, 0, 380, 240), Paint()..color = Colors.white);
    final rr = RRect.fromRectAndRadius(
      const Rect.fromLTWH(46, 38, 288, 164),
      const Radius.circular(34),
    );
    c.drawRRect(rr, Paint()..color = const Color(0xfffff1f2));
    c.drawRRect(
      rr,
      Paint()
        ..color = const Color(0xffe11d48)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 9,
    );
    final pic = rec.endRecording();
    final rawImg = await pic.toImage(380, 240);
    final rawPng = (await rawImg.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    rawImg.dispose();
    pic.dispose();

    // 2. Agent turns raw image into a complete [Frame + Inline Heart Tail] combo in ONE MCP call!
    final created = await mcp.executeCommand('import_custom_bubble_image', {
      'id': 'cb-heart-combo',
      'name': '心动粉色组合',
      'usageGuide': '角色怦然心动、告白台词专用',
      'removeBackground': true,
      'trimTransparent': true,
      'autoDetectGuides': true,
      'defaultTailLength': 1.35,
      'defaultTailBend': 0.42,
      'defaultTailWidth': 1.15,
      'customTail': {
        'id': 'ct-combo-hearts',
        'name': '心动粉心串',
        'preset': 'heartChain',
      },
      'file': {'name': 'pink_raw.png', 'base64': base64Encode(rawPng)},
    });
    expect(created['comboType'], 'frame_with_tail');
    expect(created['defaultTailStyle'], 'custom');
    expect(created['defaultCustomTailStyleId'], 'ct-combo-hearts');
    expect(created['comboLabel'], '框 + 心动粉心串');

    // 3. A bubble with ONLY shape=custom + customBubbleStyleId + tailStyle=auto
    // automatically inherits the bound custom tail, length, bend, width!
    final comboStyle = CustomBubbleLibrary.instance.styleFor('cb-heart-combo')!;
    const placement = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '组合测试！', bubbleId: 'p1-b1'),
      x: 120,
      y: 120,
      width: 240,
      height: 130,
      shape: BubbleShape.custom,
      customBubbleStyleId: 'cb-heart-combo',
      tailStyle: TailStyle.auto,
    );
    expect(
      effectiveTailStyle(placement.shape, placement.tailStyle, customStyle: comboStyle),
      TailStyle.custom,
    );
    expect(
      effectiveCustomTailStyleId(placement, customStyle: comboStyle),
      'ct-combo-hearts',
    );
    expect(
      effectiveTailLengthFor(placement, customStyle: comboStyle),
      closeTo(1.35, 0.001),
    );
    expect(
      effectiveTailBendFor(placement, customStyle: comboStyle),
      closeTo(0.42, 0.001),
    );
    expect(
      effectiveTailWidthFor(placement, customStyle: comboStyle),
      closeTo(1.15, 0.001),
    );

    // 4. preview_custom_bubble renders the full combo with tail cleanly!
    final comboPreview = await mcp.executeCommand('preview_custom_bubble', {
      'styleId': 'cb-heart-combo',
      'sampleText': '心动粉色组合\n一键带爱心串尾！',
      'showGuides': true,
    });
    expect(comboPreview['comboType'], 'frame_with_tail');
    expect((comboPreview['pngBase64'] as String).length, greaterThan(500));

    // 5. Single-file share bundle automatically embeds `bundledTails`!
    final shareJson = encodeCustomBubbleShareBundle([comboStyle]);
    expect(shareJson, contains('bundledTails'));
    expect(shareJson, contains('ct-combo-hearts'));
    final decodedShare = decodeCustomBubbleShareBundle(shareJson);
    expect(decodedShare.styles.length, 1);
    expect(decodedShare.bundledTails.length, 1);
    expect(decodedShare.bundledTails.first.id, 'ct-combo-hearts');

    // 6. Project codec embeds BOTH the combo bubble AND its bound custom tail
    // even though placement.customTailStyleId is null!
    final bg = await _makeSolidImage(600, 480, color: const Color(0xff1e293b));
    final page = ImagePage(
      name: 'combo.png',
      bytes: bg.bytes,
      image: bg.image,
      originalWidth: 600,
      originalHeight: 480,
    )
      ..captions = [placement.caption]
      ..placements = [placement];
    final encodedProj = encodeProject([page], buildBcsScript([page], version: 3));
    await CustomTailLibrary.instance.remove('ct-combo-hearts');
    expect(CustomTailLibrary.instance.styleFor('ct-combo-hearts'), isNull);
    final decodedProj = await decodeProject(encodedProj);
    expect(CustomTailLibrary.instance.styleFor('ct-combo-hearts'), isNotNull);
    final exportedImg = await renderPageForExport(decodedProj.pages.first, 0);
    expect(exportedImg.bytes.length, greaterThan(1000));
    bg.image.dispose();

    // 7. Switching the combo to [纯气泡框] via MCP update_custom_bubble works cleanly!
    final frameOnly = await mcp.executeCommand('update_custom_bubble', {
      'styleId': 'cb-heart-combo',
      'supportsTail': false,
    });
    expect(frameOnly['comboType'], 'frame_only');
    expect(frameOnly['comboLabel'], '纯气泡框');
    final updatedStyle = CustomBubbleLibrary.instance.styleFor('cb-heart-combo')!;
    expect(
      effectiveTailStyle(placement.shape, placement.tailStyle, customStyle: updatedStyle),
      TailStyle.none,
    );

    // AI policy prompt reflects combo mode clearly
    final promptSection = const AiBubblePolicy().buildPromptSection([updatedStyle]);
    expect(promptSection, contains('【纯气泡框】'));

    await CustomTailLibrary.instance.remove('ct-combo-hearts');
    await CustomBubbleLibrary.instance.remove('cb-heart-combo');
  });

  test(
      'Large high-res bubbles (540x760) keep proportional spikes, submerged seamless tail roots & single contour',
      () {
    const giantRect = Rect.fromLTWH(60, 60, 540, 760);
    final cases = <BubblePlacement>[
      const BubblePlacement(
        caption: CaptionLine(speaker: '', text: '大惊喊短弯尾', bubbleId: 'g1'),
        x: 60,
        y: 60,
        width: 540,
        height: 760,
        shape: BubbleShape.shout,
        tailDirection: TailDirection.downRight,
        tailStyle: TailStyle.auto,
        tailTipOffsetX: 0.32,
        tailTipOffsetY: 0.62,
        tailBend: 0.75,
        tailLength: 0.55,
      ),
      const BubblePlacement(
        caption: CaptionLine(speaker: '', text: '大云朵弯尾', bubbleId: 'g2'),
        x: 60,
        y: 60,
        width: 540,
        height: 760,
        shape: BubbleShape.thought,
        tailStyle: TailStyle.curved,
        tailTipOffsetX: -0.45,
        tailTipOffsetY: 0.72,
        tailBend: -0.65,
      ),
      const BubblePlacement(
        caption: CaptionLine(speaker: '', text: '大波浪尖尾', bubbleId: 'g3'),
        x: 60,
        y: 60,
        width: 540,
        height: 760,
        shape: BubbleShape.wavy,
        tailStyle: TailStyle.sharp,
        tailTipOffsetX: 0.50,
        tailTipOffsetY: 0.65,
        tailBend: 0.55,
      ),
      const BubblePlacement(
        caption: CaptionLine(speaker: '', text: '大暗黑闪电尾', bubbleId: 'g4'),
        x: 60,
        y: 60,
        width: 540,
        height: 760,
        shape: BubbleShape.gloom,
        tailStyle: TailStyle.electric,
        tailTipOffsetX: 0.62,
        tailTipOffsetY: 0.68,
      ),
    ];

    for (final b in cases) {
      final ctrl = bubbleTailControlGeometry(giantRect, b);
      // Base center must sit solidly inside the bubble core (never floating outside!)
      expect(giantRect.contains(ctrl.baseCenter), isTrue);
      // Base half-width scales proportionally with 540px shortest side (no 14px toothpick cap!)
      expect(ctrl.halfBaseWidth, greaterThan(28.0));
      final outline = bubbleOutlinePath(giantRect, b);
      expect(
        outline.computeMetrics().length,
        1,
        reason: '${b.caption.text} must union cleanly into 1 single contour',
      );
    }
  });

  test('detectTailImageAnchors & smart cutout prepare raw white-bg tail PNGs and extract bundledTails',
      () async {
    // Draw a downward-pointing triangular tail on an opaque white canvas
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, 120, 140));
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 120, 140),
      Paint()..color = Colors.white,
    );
    final tailPath = Path()
      ..moveTo(26, 20)
      ..lineTo(94, 20)
      ..lineTo(60, 122)
      ..close();
    canvas.drawPath(tailPath, Paint()..color = const Color(0xffffe4e6));
    canvas.drawPath(
      tailPath,
      Paint()
        ..color = const Color(0xff17181b)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4,
    );
    final pic = recorder.endRecording();
    final rawImg = await pic.toImage(120, 140);
    try {
      final processed = await processImportedBubbleImage(
        rawImg,
        removeBackground: true,
        bgTolerance: 28,
        trimTransparent: true,
        trimPadding: 4,
      );
      expect(processed.backgroundRemoved, isTrue);
      expect(processed.trimmed, isTrue);
      expect(processed.width, lessThan(120));
      expect(processed.height, lessThan(140));

      final trimmedImg = await decodeOriginalImage(processed.pngBytes);
      try {
        final anchors = await detectTailImageAnchors(trimmedImg);
        // Wide top edge should be detected as root; pointy bottom as tip!
        expect(anchors.rootY, lessThan(0.30));
        expect(anchors.tipY, greaterThan(0.75));
      } finally {
        trimmedImg.dispose();
      }
      // Verify MCP import_custom_tail_image (auto cutout + auto anchor detect),
      // update_custom_tail, and preview_custom_tail end-to-end!
      final mcpTailDir =
          await Directory.systemTemp.createTemp('langbai_mcp_tail_');
      final origProvider = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestPathProvider(mcpTailDir.path);
      CustomTailLibrary.instance.debugClear();
      try {
        final rawPngData =
            await rawImg.toByteData(format: ui.ImageByteFormat.png);
        final rawBytes = rawPngData!.buffer.asUint8List();
        final mcp = McpBridgeController.instance;
        final imported = await mcp.executeCommand('import_custom_tail_image', {
          'id': 'ct-mcp-auto-img',
          'name': 'MCP自动抠底尾巴',
          'usageGuide': '角色俏皮歪头时使用',
          'removeBackground': true,
          'trimTransparent': true,
          'file': {'name': 'tail.png', 'base64': base64Encode(rawBytes)},
        });
        expect(imported['tailStyleId'], 'ct-mcp-auto-img');
        expect(imported['backgroundRemoved'], isTrue);
        expect(imported['trimmed'], isTrue);
        expect((imported['rootAnchorY'] as num).toDouble(), lessThan(0.30));
        expect((imported['tipAnchorY'] as num).toDouble(), greaterThan(0.75));

        final refined = await mcp.executeCommand('update_custom_tail', {
          'tailStyleId': 'ct-mcp-auto-img',
          'name': 'MCP精调图片尾巴',
          'rootAnchorX': 0.48,
          'rootAnchorY': 0.10,
          'tipAnchorX': 0.52,
          'tipAnchorY': 0.94,
        });
        expect(refined['name'], 'MCP精调图片尾巴');
        expect(refined['rootAnchorX'], closeTo(0.48, 0.001));
        expect(refined['tipAnchorY'], closeTo(0.94, 0.001));

        final preview = await mcp.executeCommand('preview_custom_tail', {
          'tailStyleId': 'ct-mcp-auto-img',
          'width': 400,
          'height': 320,
          'showAnchors': true,
        });
        expect(preview['width'], 400);
        expect(preview['height'], 320);
        expect((preview['pngBase64'] as String).length, greaterThan(400));
      } finally {
        CustomTailLibrary.instance.debugClear();
        PathProviderPlatform.instance = origProvider;
        try {
          if (mcpTailDir.existsSync()) mcpTailDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    } finally {
      rawImg.dispose();
    }

    // Verify bundledTails extraction from a custom bubble share pack + spec doc
    final sampleTail = CustomTailStyle(
      id: 'ct-bundled-import-test',
      name: '内嵌分享尾巴',
      kind: CustomTailKind.vector,
      createdAt: DateTime.utc(2026, 1, 1),
    );
    final bubblePackJson = jsonEncode({
      'format': customBubblePackFormat,
      'schemaVersion': 1,
      'packName': '气泡组合测试包',
      'styles': const [],
      'bundledTails': [sampleTail.toJson()],
    });
    final extracted = decodeCustomTailShareBundle(bubblePackJson);
    expect(extracted.styles.length, 1);
    expect(extracted.styles.first.id, 'ct-bundled-import-test');
    expect(customTailImportSpecMarkdown(), contains('导入图片尾巴'));
  });

  testWidgets(
      'Canvas removes floating occlusion toolbar, separates Box vs Tail edit modes, and exposes direct tail import actions',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('langbai_tail_mode_ui_'),
    );
    PathProviderPlatform.instance = _TestPathProvider(tempDir!.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    addTearDown(() {
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final project = await tester.runAsync(() => createLocalProject('调框调尾分离测试'));
    final img = await tester.runAsync(
      () => _makeSolidImage(800, 600, color: const Color(0xffe2e8f0)),
    );
    addTearDown(() => img!.image.dispose());

    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: WorkspaceScreen(
            projectId: project!.id,
            projectName: project.name,
            onExitToProjects: () {},
          ),
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }

    final mcp = McpBridgeController.instance;
    await tester.runAsync(() => mcp.executeCommand('import_images', {
          'files': [
            {'name': '01.png', 'base64': base64Encode(img!.bytes)},
          ],
        }));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => mcp.executeCommand('add_bubble', {
          'pageIndex': 0,
          'text': '测试调框与调尾分离',
          'shape': 'thought',
          'x': 200,
          'y': 180,
          'width': 280,
          'height': 100,
        }));
    await tester.pump(const Duration(milliseconds: 80));

    // Select the bubble by tapping its center on the canvas.
    final canvasPaintFinder = find.byType(ManagedPagePaint);
    expect(canvasPaintFinder, findsOneWidget);
    final canvasRect = tester.getRect(canvasPaintFinder);
    final bubbleCenter = Offset(
      canvasRect.left + canvasRect.width * ((200 + 140) / 800),
      canvasRect.top + canvasRect.height * ((180 + 50) / 600),
    );
    await tester.tapAt(bubbleCenter);
    await tester.pump(const Duration(milliseconds: 80));

    // 1. Floating bubble toolbar MUST NOT exist (no canvas occlusion!)
    expect(find.byKey(const ValueKey('floating-bubble-toolbar')), findsNothing);

    // 2. Default state is Box Mode (`tailEditMode == false`)
    PagePainter currentPainter() =>
        tester.widget<ManagedPagePaint>(canvasPaintFinder).painter;
    expect(currentPainter().selectedIndex, 0);
    expect(currentPainter().tailEditMode, isFalse);

    // 3. Top bar toggle chip + 4 collapsible inspector cards exist; by default
    //    only 气泡样式 is expanded so the right sidebar stays compact & clean.
    expect(
      find.byKey(const ValueKey('canvas-toggle-tail-edit-mode')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('inspector-toggle-all-sections')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('inspector-section-bubble')), findsOneWidget);
    expect(find.byKey(const ValueKey('inspector-section-tail')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('inspector-section-typography')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('inspector-section-appearance')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('toggle-tail-edit-mode')), findsNothing);
    expect(find.text('字体颜色'), findsNothing);
    expect(find.text('气泡边框'), findsNothing);

    // 4. Toggle into Tail Edit Mode via the top canvas bar chip — this also
    //    auto-expands the 尾巴设置 accordion card!
    await tester.tap(find.byKey(const ValueKey('canvas-toggle-tail-edit-mode')));
    await tester.pump(const Duration(milliseconds: 80));
    expect(currentPainter().tailEditMode, isTrue);
    expect(find.byKey(const ValueKey('toggle-tail-edit-mode')), findsOneWidget);
    expect(find.byKey(const ValueKey('import-tail-image-quick')), findsOneWidget);
    expect(find.byKey(const ValueKey('import-tail-pack-quick')), findsOneWidget);

    // 5. Dragging inside the bubble body while in Tail Edit Mode MUST NOT move the bubble!
    final beforeDrag =
        await tester.runAsync(() => mcp.executeCommand('list_bubbles', {'pageIndex': 0}));
    final beforeX = ((beforeDrag!['bubbles'] as List).first as Map)['x'] as num;
    await tester.dragFrom(bubbleCenter, const Offset(60, 40));
    await tester.pump(const Duration(milliseconds: 80));
    final afterDrag =
        await tester.runAsync(() => mcp.executeCommand('list_bubbles', {'pageIndex': 0}));
    final afterX = ((afterDrag!['bubbles'] as List).first as Map)['x'] as num;
    expect(afterX, closeTo(beforeX, 0.01));
    expect(currentPainter().tailEditMode, isTrue);

    // 6. Toggle back to Box Mode cleanly
    await tester.tap(find.byKey(const ValueKey('canvas-toggle-tail-edit-mode')));
    await tester.pump(const Duration(milliseconds: 80));
    expect(currentPainter().tailEditMode, isFalse);

    // 7. Tap 文字排版 accordion header to expand typography controls smoothly
    expect(find.byType(AnimatedAccordionCard), findsNWidgets(4));
    expect(find.byType(SmoothCollapse), findsWidgets);
    final typographyHeader = find.descendant(
      of: find.byKey(const ValueKey('inspector-section-typography')),
      matching: find.text('文字排版'),
    );
    await tester.ensureVisible(typographyHeader);
    await tester.tap(typographyHeader);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(find.text('字体颜色'), findsOneWidget);
    expect(find.text('行间距'), findsOneWidget);

    // 8. One-click 展开全部分区 / 折叠全部分区 toggle animates all 4 cards open then closed!
    await tester.tap(find.byKey(const ValueKey('inspector-toggle-all-sections')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(find.text('气泡边框'), findsOneWidget);
    expect(find.text('白底透明度'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('inspector-toggle-all-sections')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pump();
    expect(find.byKey(const ValueKey('toggle-tail-edit-mode')), findsNothing);
    expect(find.text('字体颜色'), findsNothing);
    expect(find.text('气泡边框'), findsNothing);

    // 9. Verify global UI theme drives variable-font wght axis explicitly
    //    (prevents NotoSansSC-Variable default wght=100 Thin rendering).
    final appTheme = buildAppTheme();
    expect(
      appTheme.textTheme.bodyMedium?.fontVariations?.first.value,
      greaterThanOrEqualTo(480),
    );
    expect(
      appTheme.textTheme.labelLarge?.fontVariations?.first.value,
      greaterThanOrEqualTo(580),
    );
    final boldNormalized = normalizeAppFontStyle(
      const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
    );
    expect(boldNormalized?.fontWeight, FontWeight.w400);
    expect(boldNormalized?.fontVariations?.first.value, 660);
  });

  testWidgets(
      'Agent Activity Dialog supports per-step revert (撤回) & restore (回调) plus live undo/redo for both workspace and custom libraries',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('langbai_agent_timeline_'),
    );
    PathProviderPlatform.instance = _TestPathProvider(tempDir!.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    McpBridgeController.instance.debugClearCheckpoints();
    McpBridgeController.instance.activities.value = const [];
    addTearDown(() {
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      McpBridgeController.instance.debugClearCheckpoints();
      McpBridgeController.instance.activities.value = const [];
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final project = (await tester.runAsync(() => createLocalProject('AI撤回回调测试')))!;
    final img = (await tester.runAsync(
      () => _makeSolidImage(800, 600, color: const Color(0xffe2e8f0)),
    ))!;
    addTearDown(() => img.image.dispose());

    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: WorkspaceScreen(
            projectId: project.id,
            projectName: project.name,
            onExitToProjects: () {},
          ),
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }

    final mcp = McpBridgeController.instance;
    await tester.runAsync(() => mcp.executeCommand(
          'import_images',
          {
            'files': [
              {'name': '01.png', 'base64': base64Encode(img.bytes)},
            ],
          },
        ));
    await tester.pump(const Duration(milliseconds: 60));

    // User manually adds a bubble BEFORE AI touches anything:
    // AI-only undo stack MUST stay empty (canAiUndo == false)!
    await tester.tap(find.text('添加空白气泡').first);
    await tester.pump(const Duration(milliseconds: 80));
    expect(mcp.canAiUndo, isFalse);
    expect(mcp.aiUndoCount, 0);

    final added = await tester.runAsync(() => mcp.executeCommand(
          'add_bubble',
          {
            'pageIndex': 0,
            'text': '第一句原始台词',
            'shape': 'ellipse',
          },
          activityId: 'act-step-1',
        ));
    await tester.pump(const Duration(milliseconds: 60));
    final bubbleId =
        ((added!['bubble'] as Map)['bubbleId'] ?? added['bubbleId']) as String;

    await tester.runAsync(() => mcp.executeCommand(
          'update_bubble',
          {
            'bubbleId': bubbleId,
            'text': '第二句AI修改后台词',
            'shape': 'shout',
          },
          activityId: 'act-step-2',
        ));
    await tester.pump(const Duration(milliseconds: 60));

    // Also test global custom tail library checkpoint revert & restore
    await tester.runAsync(() => mcp.executeCommand(
          'create_custom_tail',
          {
            'id': 'ct-timeline-1',
            'name': '时间线测试尾巴',
            'preset': 'heartChain',
          },
          activityId: 'act-tail-1',
        ));
    expect(CustomTailLibrary.instance.styleFor('ct-timeline-1'), isNotNull);
    expect(mcp.aiUndoCount, 3);

    // Populate activity feed matching those exact activity IDs
    final now = DateTime.now();
    mcp.activities.value = [
      AgentActivityEntry(
        id: 'act-tail-1',
        timestamp: now,
        client: 'test-agent',
        tool: 'create_custom_tail',
        category: 'custom_tail',
        isMutation: true,
        summary: '创建自定义尾巴「时间线测试尾巴」',
        status: 'ok',
        durationMs: 12,
      ),
      AgentActivityEntry(
        id: 'act-step-2',
        timestamp: now.subtract(const Duration(seconds: 2)),
        client: 'test-agent',
        tool: 'update_bubble',
        category: 'bubble',
        isMutation: true,
        summary: '修改气泡为惊喊并更新台词',
        status: 'ok',
        durationMs: 15,
        projectId: project.id,
        projectName: project.name,
      ),
      AgentActivityEntry(
        id: 'act-step-1',
        timestamp: now.subtract(const Duration(seconds: 4)),
        client: 'test-agent',
        tool: 'add_bubble',
        category: 'bubble',
        isMutation: true,
        summary: '添加新气泡「第一句原始台词」',
        status: 'ok',
        durationMs: 18,
        projectId: project.id,
        projectName: project.name,
      ),
    ];

    // Open the Agent Activity Dialog via the top toolbar button
    await tester.tap(find.byKey(const ValueKey('agent-activity-button')));
    await tester.pump(const Duration(milliseconds: 120));

    // Mock desktop MCP status AFTER dialog opens (refreshStatus resets on non-web)
    mcp.status.value = const McpServerStatus(
      supported: true,
      enabled: true,
      running: true,
      url: 'http://127.0.0.1:41835/mcp',
      toolCount: 52,
      stdioConfigSnippet: '{"mcpServers":{}}',
      httpConfigSnippet: '{"mcpServers":{}}',
    );
    addTearDown(() => mcp.status.value = McpServerStatus.unsupported);
    await tester.pump(const Duration(milliseconds: 60));

    // Simplified MCP card shows 1 primary copy button; Stdio/HTTP JSON hidden behind advanced toggle!
    expect(find.byKey(const ValueKey('agent-copy-onboarding-prompt')), findsOneWidget);
    expect(find.byKey(const ValueKey('agent-copy-stdio-json')), findsNothing);
    expect(find.byKey(const ValueKey('agent-copy-http-json')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('agent-toggle-advanced-mcp')));
    await tester.pump(const Duration(milliseconds: 280));
    expect(find.byKey(const ValueKey('agent-copy-stdio-json')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('agent-toggle-advanced-mcp')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pump();
    expect(find.byKey(const ValueKey('agent-copy-stdio-json')), findsNothing);

    expect(find.byKey(const ValueKey('activity-revert-act-step-2')), findsOneWidget);
    expect(find.byKey(const ValueKey('activity-restore-act-step-2')), findsOneWidget);
    expect(find.byKey(const ValueKey('agent-dialog-undo')), findsOneWidget);
    expect(find.byKey(const ValueKey('agent-dialog-redo')), findsOneWidget);

    Future<List<Map<String, dynamic>>> currentBubbles() async {
      final res = await tester.runAsync(
        () => mcp.executeCommand('list_bubbles', {'pageIndex': 0}),
      );
      return [
        for (final b in (res!['bubbles'] as List))
          Map<String, dynamic>.from(b as Map),
      ];
    }

    Future<void> drainIo([bool Function()? done]) async {
      for (var i = 0; i < 40; i++) {
        await tester.pump();
        if (done != null && done()) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pump();
    }

    // 1. Revert step 2 (撤回到此步前) -> AI bubble goes back to '第一句原始台词'
    await tester.tap(find.byKey(const ValueKey('activity-revert-act-step-2')));
    await tester.pump(const Duration(milliseconds: 100));
    expect((await currentBubbles()).last['text'], '第一句原始台词');
    expect(mcp.checkpointFor('act-step-2')?.reverted, isTrue);

    // 2. Revert step 1 (撤回到此步前) -> AI bubble removed, USER'S manual bubble stays intact!
    await tester.tap(find.byKey(const ValueKey('activity-revert-act-step-1')));
    await tester.pump(const Duration(milliseconds: 100));
    expect((await currentBubbles()).length, 1);
    expect(mcp.checkpointFor('act-step-1')?.reverted, isTrue);

    // 3. Restore step 2 (回调到此步后) -> jumps straight back to '第二句AI修改后台词'
    await tester.tap(find.byKey(const ValueKey('activity-restore-act-step-2')));
    await tester.pump(const Duration(milliseconds: 100));
    expect((await currentBubbles()).last['text'], '第二句AI修改后台词');
    expect(mcp.checkpointFor('act-step-1')?.reverted, isFalse);
    expect(mcp.checkpointFor('act-step-2')?.reverted, isFalse);

    // 4. AI-only bottom Undo & Redo undo ONLY the 3 AI mutations and NEVER touch user's manual bubble!
    // Undo #1 -> reverts AI tail 'act-tail-1'
    await tester.tap(find.byKey(const ValueKey('agent-dialog-undo')));
    await drainIo(() => mcp.aiUndoCount == 2);
    expect(CustomTailLibrary.instance.styleFor('ct-timeline-1'), isNull);
    expect(mcp.aiUndoCount, 2);
    expect(mcp.aiRedoCount, 1);

    // Undo #2 -> reverts AI bubble edit 'act-step-2'
    await tester.tap(find.byKey(const ValueKey('agent-dialog-undo')));
    await tester.pump(const Duration(milliseconds: 100));
    expect((await currentBubbles()).last['text'], '第一句原始台词');
    expect(mcp.aiUndoCount, 1);

    // Undo #3 -> reverts AI bubble add 'act-step-1', STOPS before user's manual bubble!
    await tester.tap(find.byKey(const ValueKey('agent-dialog-undo')));
    await tester.pump(const Duration(milliseconds: 100));
    expect((await currentBubbles()).length, 1);
    expect(mcp.canAiUndo, isFalse);
    expect(mcp.aiRedoCount, 3);

    // Redo #1, #2, #3 restore all 3 AI steps in exact chronological order!
    await tester.tap(find.byKey(const ValueKey('agent-dialog-redo')));
    await tester.pump(const Duration(milliseconds: 100));
    expect((await currentBubbles()).last['text'], '第一句原始台词');

    await tester.tap(find.byKey(const ValueKey('agent-dialog-redo')));
    await tester.pump(const Duration(milliseconds: 100));
    expect((await currentBubbles()).last['text'], '第二句AI修改后台词');

    await tester.tap(find.byKey(const ValueKey('agent-dialog-redo')));
    await drainIo(() => !mcp.canAiRedo);
    expect(CustomTailLibrary.instance.styleFor('ct-timeline-1'), isNotNull);
    expect(mcp.canAiRedo, isFalse);
    expect(mcp.aiUndoCount, 3);
  });

  test(
      'Global audit regressions: BCS trailing whitespace, AiBubblePolicy empty fallback, smart cutout safety guard',
      () async {
    // 1. BCS v3 exporter preserves trailing spaces & trailing blank lines on the last bubble
    final bg = await _makeSolidImage(600, 400);
    addTearDown(() => bg.image.dispose());
    final page = ImagePage(
      name: 'ws.png',
      bytes: bg.bytes,
      image: bg.image,
      originalWidth: 600,
      originalHeight: 400,
    );
    const captionWithTrailing = CaptionLine(
      speaker: '',
      text: '保留尾随空格  \n',
      bubbleId: 'p1-b1',
    );
    page.captions = [captionWithTrailing];
    page.placements = [
      const BubblePlacement(
        caption: captionWithTrailing,
        x: 60,
        y: 60,
        width: 240,
        height: 120,
      ),
    ];
    final bcs = buildBcsScript([page], version: 3);
    final parsed = parseCaptionScript(bcs);
    expect(parsed.errors, isEmpty);
    expect(parsed.sections.single.captions.single.text, '保留尾随空格  \n');

    // 2. AiBubblePolicy empty allowlist (after custom bubble deletion) falls back to ellipse
    const emptyPolicy = AiBubblePolicy(
      allowedBuiltinShapeNames: [],
      allowedCustomBubbleIds: ['deleted-custom-id'],
      enforceStrict: true,
    );
    expect(emptyPolicy.isPlacementAllowed(BubbleShape.ellipse, null, const []),
        isTrue);
    expect(emptyPolicy.isPlacementAllowed(BubbleShape.shout, null, const []),
        isFalse);

    // 3. Smart cutout aborts if flood-fill would erase >= 98% of a uniform solid image
    final solidWhite = await _makeSolidImage(120, 120, color: Colors.white);
    addTearDown(() => solidWhite.image.dispose());
    final processed = await processImportedBubbleImage(
      solidWhite.image,
      removeBackground: true,
      bgTolerance: 28,
      trimTransparent: true,
    );
    expect(processed.backgroundRemoved, isFalse);
    expect(processed.width, 120);
    expect(processed.height, 120);
  });

  testWidgets(
      'Global audit regressions: collapsed inspector Tail Edit Mode, MCP checkpoints/policy/delete_sticker & custom tail isolation',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('langbai_global_audit_'),
    );
    PathProviderPlatform.instance = _TestPathProvider(tempDir!.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    McpBridgeController.instance.debugClearCheckpoints();
    McpBridgeController.instance.activities.value = const [];
    addTearDown(() {
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      McpBridgeController.instance.debugClearCheckpoints();
      McpBridgeController.instance.activities.value = const [];
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final project = (await tester.runAsync(() => createLocalProject('全局审查回归')))!;
    final img = (await tester.runAsync(
      () => _makeSolidImage(800, 600, color: const Color(0xffcbd5e1)),
    ))!;
    final stickerImg = (await tester.runAsync(
      () => _makeSolidImage(120, 120, color: const Color(0xfff43f5e)),
    ))!;
    addTearDown(() {
      img.image.dispose();
      stickerImg.image.dispose();
    });

    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: WorkspaceScreen(
            projectId: project.id,
            projectName: project.name,
            onExitToProjects: () {},
          ),
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }

    final mcp = McpBridgeController.instance;
    await tester.runAsync(() => mcp.executeCommand('import_images', {
          'files': [
            {'name': '01.png', 'base64': base64Encode(img.bytes)},
            {'name': '02.png', 'base64': base64Encode(img.bytes)},
          ],
        }));
    await tester.pump(const Duration(milliseconds: 60));

    final added = await tester.runAsync(() => mcp.executeCommand('add_bubble', {
          'pageIndex': 0,
          'text': '收起属性面板后调尾',
          'shape': 'thought',
          'x': 200,
          'y': 180,
          'width': 260,
          'height': 100,
        }, activityId: 'audit-add-1'));
    await tester.pump(const Duration(milliseconds: 80));
    final bubbleId =
        ((added!['bubble'] as Map)['bubbleId'] ?? added['bubbleId']) as String;

    // 1. Select bubble, collapse right inspector panel, enter Tail Edit Mode,
    //    and confirm dragging inside the bubble body keeps tailEditMode == true
    //    and never moves the box!
    final canvasFinder = find.byType(ManagedPagePaint);
    PagePainter currentPainter() =>
        tester.widget<ManagedPagePaint>(canvasFinder).painter;
    final canvasRect = tester.getRect(canvasFinder);
    final bubbleCenter = Offset(
      canvasRect.left + canvasRect.width * ((200 + 130) / 800),
      canvasRect.top + canvasRect.height * ((180 + 50) / 600),
    );
    await tester.tapAt(bubbleCenter);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.byTooltip('关闭属性面板'));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.byKey(const ValueKey('canvas-toggle-tail-edit-mode')));
    await tester.pump(const Duration(milliseconds: 80));
    expect(currentPainter().tailEditMode, isTrue);

    final afterCollapsedRect = tester.getRect(canvasFinder);
    final collapsedCenter = Offset(
      afterCollapsedRect.left + afterCollapsedRect.width * ((200 + 130) / 800),
      afterCollapsedRect.top + afterCollapsedRect.height * ((180 + 50) / 600),
    );
    await tester.dragFrom(collapsedCenter, const Offset(50, 35));
    await tester.pump(const Duration(milliseconds: 80));
    expect(currentPainter().tailEditMode, isTrue);
    final afterList = await tester.runAsync(
      () => mcp.executeCommand('list_bubbles', {'pageIndex': 0}),
    );
    expect((((afterList!['bubbles'] as List).first as Map)['x'] as num),
        closeTo(200, 0.1));

    // 2. delete_page creates an undoable AI checkpoint
    await tester.runAsync(() => mcp.executeCommand(
          'delete_page',
          {'pageIndex': 1},
          activityId: 'audit-del-page',
        ));
    await tester.pump(const Duration(milliseconds: 60));
    expect(mcp.checkpointFor('audit-del-page'), isNotNull);

    // 3. Reverting an earlier checkpoint then performing a new AI mutation
    //    prunes obsolete reverted redo branch!
    await tester.runAsync(() => mcp.revertActivity('audit-del-page'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(mcp.aiRedoCount, 1);
    await tester.runAsync(() => mcp.executeCommand(
          'update_bubble',
          {'bubbleId': bubbleId, 'text': '新分支修改'},
          activityId: 'audit-new-branch',
        ));
    await tester.pump(const Duration(milliseconds: 60));
    expect(mcp.aiRedoCount, 0);

    // 4. batch_update_bubbles enforces strict aiBubblePolicy immediately after set_ai_bubble_policy
    await tester.runAsync(() => mcp.executeCommand('set_ai_bubble_policy', {
          'allowedBuiltinShapes': ['ellipse', 'thought'],
          'enforceStrict': true,
        }));
    Object? batchErr;
    await tester.runAsync(() async {
      try {
        await mcp.executeCommand('batch_update_bubbles', {
          'bubbleIds': [bubbleId],
          'patch': {'shape': 'shout'},
        });
      } catch (e) {
        batchErr = e;
      }
    });
    expect(batchErr, isNotNull);
    expect(batchErr.toString(), contains('白名单'));

    // 5. delete_sticker clears selection cleanly without throwing RangeError
    final stickerRes = await tester.runAsync(
      () => mcp.executeCommand('add_sticker_from_file', {
        'pageIndex': 0,
        'file': {
          'name': 'st.png',
          'base64': base64Encode(stickerImg.bytes),
        },
      }),
    );
    await tester.pump(const Duration(milliseconds: 60));
    final stickerId = (stickerRes!['sticker'] is Map
        ? (stickerRes['sticker'] as Map)['id']
        : (stickerRes['stickerId'] ?? stickerRes['id'])) as String;
    await tester.runAsync(
      () => mcp.executeCommand('delete_sticker', {
        'pageIndex': 0,
        'stickerId': stickerId,
      }),
    );
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.takeException(), isNull);

    // 6. Reverting a customBubbles rename checkpoint must NOT wipe an unrelated
    //    custom tail created afterwards!
    final bubblePng = (await tester.runAsync(() => _makeCustomBubblePng(200, 140)))!;
    await tester.runAsync(() => mcp.executeCommand('import_custom_bubble_image', {
          'id': 'cb-iso-1',
          'name': '原名气泡',
          'file': {'name': 'b.png', 'base64': base64Encode(bubblePng)},
        }, activityId: 'audit-cb-add'));
    await tester.runAsync(() => mcp.executeCommand('update_custom_bubble', {
          'styleId': 'cb-iso-1',
          'name': '改名气泡',
        }, activityId: 'audit-cb-rename'));
    await tester.runAsync(() => mcp.executeCommand('create_custom_tail', {
          'id': 'ct-iso-keep',
          'name': '独立尾巴不可丢失',
          'preset': 'heartChain',
        }, activityId: 'audit-ct-add'));
    await tester.runAsync(() => mcp.revertActivity('audit-cb-rename'));
    expect(CustomBubbleLibrary.instance.styleFor('cb-iso-1')?.name, '原名气泡');
    expect(
      CustomTailLibrary.instance.styleFor('ct-iso-keep'),
      isNotNull,
      reason: 'Reverting a bubble-only rename must not wipe unrelated custom tails',
    );
  });

  testWidgets(
      'Narrow viewport UI smoke: AgentActivityDialog (390x844 & 960x640) and SettingsDialog (390x844) render without overflow',
      (tester) async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('langbai_narrow_ui_'),
    );
    PathProviderPlatform.instance = _TestPathProvider(tempDir!.path);
    final mcp = McpBridgeController.instance;
    mcp.status.value = const McpServerStatus(
      supported: true,
      enabled: true,
      running: true,
      url: 'http://127.0.0.1:41835/mcp',
      toolCount: 52,
      stdioConfigSnippet: '{"mcpServers":{"langbai":{}}}',
      httpConfigSnippet: '{"mcpServers":{"langbai":{}}}',
    );
    mcp.activities.value = [
      AgentActivityEntry(
        id: 'narrow-act-1',
        timestamp: DateTime.now(),
        client: 'test-agent',
        tool: 'update_bubble',
        category: 'bubble',
        isMutation: true,
        summary: '窄屏测试：更新了非常长的气泡台词与尾巴自由形态配置',
        status: 'ok',
        durationMs: 24,
      ),
    ];
    addTearDown(() {
      mcp.status.value = McpServerStatus.unsupported;
      mcp.activities.value = const [];
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    for (final viewSize in const [Size(390, 844), Size(960, 640)]) {
      tester.view.physicalSize = viewSize;
      tester.view.devicePixelRatio = 1.0;

      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey('activity-host-$viewSize'),
          theme: buildAppTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showAgentActivityDialog(context),
                  child: const Text('OPEN_ACTIVITY'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OPEN_ACTIVITY'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      // Re-inject desktop status after refreshStatus() ran on non-web VM
      mcp.status.value = const McpServerStatus(
        supported: true,
        enabled: true,
        running: true,
        url: 'http://127.0.0.1:41835/mcp',
        toolCount: 52,
        stdioConfigSnippet: '{"mcpServers":{"langbai":{}}}',
        httpConfigSnippet: '{"mcpServers":{"langbai":{}}}',
      );
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('AI / 外部 Agent 操作记录'), findsOneWidget);
      expect(tester.takeException(), isNull,
          reason: 'No overflow in AgentActivityDialog at $viewSize');

      // Expand advanced MCP section and verify zero overflow too
      await tester.ensureVisible(
        find.byKey(const ValueKey('agent-toggle-advanced-mcp')),
      );
      await tester.tap(find.byKey(const ValueKey('agent-toggle-advanced-mcp')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('agent-copy-stdio-json')), findsOneWidget);
      expect(tester.takeException(), isNull,
          reason: 'No overflow after expanding advanced MCP at $viewSize');
    }

    // SettingsDialog (including McpSettingsSection) at 390x844
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        key: const ValueKey('settings-host-390x844'),
        theme: buildAppTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showAppSettingsDialog(
                  context,
                  const AppSettings(),
                ),
                child: const Text('OPEN_SETTINGS'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('OPEN_SETTINGS'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('AI / MCP 外部 Agent 接入'), findsOneWidget);
    expect(tester.takeException(), isNull,
        reason: 'No overflow in SettingsDialog at 390x844');
  });
}
