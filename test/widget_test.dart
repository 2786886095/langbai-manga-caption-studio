import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bubble_caption_studio/src/ai_bubble_policy.dart';
import 'package:bubble_caption_studio/src/app.dart';
import 'package:bubble_caption_studio/src/app_localization.dart';
import 'package:bubble_caption_studio/src/app_settings.dart';
import 'package:bubble_caption_studio/src/bcs_script_exporter.dart';
import 'package:bubble_caption_studio/src/bubble_frame_editor_dialog.dart';
import 'package:bubble_caption_studio/src/bubble_painter.dart';
import 'package:bubble_caption_studio/src/bubble_text_editor.dart';
import 'package:bubble_caption_studio/src/custom_bubble_library.dart';
import 'package:bubble_caption_studio/src/custom_tail_library.dart';
import 'package:bubble_caption_studio/src/exporter.dart';
import 'package:bubble_caption_studio/src/file_gateway.dart';
import 'package:bubble_caption_studio/src/font_library.dart';
import 'package:bubble_caption_studio/src/interactive_bubble_guide.dart';
import 'package:bubble_caption_studio/src/layout_engine.dart';
import 'package:bubble_caption_studio/src/models.dart';
import 'package:bubble_caption_studio/src/page_collection.dart';
import 'package:bubble_caption_studio/src/project_codec.dart';
import 'package:bubble_caption_studio/src/script_parser.dart';
import 'package:bubble_caption_studio/src/text_context_menu.dart';
import 'package:bubble_caption_studio/src/text_layout_service.dart';
import 'package:bubble_caption_studio/src/workspace_screen.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('application opens through the local project hub', (
    tester,
  ) async {
    await tester.pumpWidget(const BubbleCaptionApp());
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.title, '浪白漫画字幕工坊');
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  test('workspace chooses dedicated phone layouts and clamps dialogs', () {
    expect(
      workspaceLayoutModeFor(const Size(390, 844)),
      WorkspaceLayoutMode.mobilePortrait,
    );
    expect(
      workspaceLayoutModeFor(const Size(844, 390)),
      WorkspaceLayoutMode.mobileLandscape,
    );
    expect(
      workspaceLayoutModeFor(const Size(1440, 900)),
      WorkspaceLayoutMode.desktop,
    );

    expect(
      workspaceDialogContentSize(
        const Size(390, 844),
        maxWidth: 760,
        maxHeight: 540,
      ),
      const Size(342, 540),
    );
    expect(
      workspaceDialogContentSize(
        const Size(844, 390),
        maxWidth: 760,
        maxHeight: 540,
      ),
      const Size(760, 200),
    );
  });

  test('complete BCS export preserves every page and current bubble style',
      () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final first = ImagePage(
      name: '001.png',
      bytes: Uint8List.fromList(png),
      image: frame.image,
      originalWidth: 832,
      originalHeight: 1216,
    );
    final second = ImagePage(
      name: '002.png',
      bytes: Uint8List.fromList(png),
      image: frame.image,
      originalWidth: 1024,
      originalHeight: 1024,
    );
    const caption = CaptionLine(
      speaker: '',
      text: '这是当前气泡字幕。',
      bubbleId: 'p1-b1',
    );
    first
      ..captions = const [caption]
      ..placements = const [
        BubblePlacement(
          caption: caption,
          x: 45,
          y: 156,
          width: 250,
          height: 195,
          shape: BubbleShape.thought,
          tailDirection: TailDirection.downLeft,
          fontFamily: 'Ma Shan Zheng',
          fontColorValue: 0xff2f78d6,
          fontSize: 36,
          lineHeight: 1.3,
          strokeWidth: 2,
          fillOpacity: .72,
        ),
      ];

    final script = buildBcsScript([first, second]);

    expect(script, startsWith('@格式=BCS顺序字幕脚本\n@版本=3\n'));
    expect(script, contains('[图片 1]\n@原文件名=001.png'));
    expect(script, contains('@原图尺寸=832x1216'));
    expect(script, contains('@矩形=45,156,250,195'));
    expect(script, contains('@尾巴=左下'));
    expect(script, contains('@气泡=心理气泡'));
    expect(script, contains('@字体=Ma Shan Zheng'));
    expect(script, contains('@颜色=#2F78D6'));
    expect(script, contains('@白底透明度=72'));
    expect(script, contains('[图片 2]\n@原文件名=002.png'));
    expect(script, endsWith('@原图尺寸=1024x1024\n'));
    expect(parseCaptionScript(script).sections, hasLength(2));
    expect(bcsScriptFileName('第01话:初遇?'), '第01话_初遇_-BCS字幕脚本.txt');
  });

  testWidgets('editable text exposes the Chinese right-click menu', (
    tester,
  ) async {
    final controller = TextEditingController(text: '测试字幕');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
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

    expect(find.text('剪切'), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);
    expect(find.text('粘贴'), findsOneWidget);
    expect(find.text('全选'), findsOneWidget);
  });

  testWidgets('bubble text keeps focus across live preview rebuilds', (
    tester,
  ) async {
    var text = '';
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: BubbleTextEditor(
              editorId: 'page-1-bubble-1',
              text: text,
              compact: false,
              onChanged: (value) => setState(() => text = value),
            ),
          ),
        ),
      ),
    );

    final field = find.byType(TextFormField);
    await tester.tap(field);
    await tester.enterText(field, '第一次输入');
    await tester.pump();

    expect(text, '第一次输入');
    expect(FocusManager.instance.primaryFocus?.hasFocus, isTrue);

    tester.testTextInput.enterText('第一次输入后继续');
    await tester.pump();

    expect(text, '第一次输入后继续');
    expect(FocusManager.instance.primaryFocus?.hasFocus, isTrue);
    expect(find.text('第一次输入后继续'), findsOneWidget);
  });

  test('settings preserve export preferences and ignore legacy autosave', () {
    final settings = AppSettings.fromJson({
      'exportDirectory': r'D:\成图',
      'askExportLocation': false,
      'autoSave': true,
      'autoSaveSeconds': 10,
      'numberedExportNames': false,
      'languageCode': 'ja',
    });
    expect(settings.exportDirectory, r'D:\成图');
    expect(settings.askExportLocation, isFalse);
    expect(settings.numberedExportNames, isFalse);
    expect(settings.languageCode, 'ja');
    expect(settings.toJson(), isNot(contains('autoSave')));
    expect(settings.toJson(), isNot(contains('autoSaveSeconds')));
  });

  test('direct PNG export detects collisions and overwrites only when allowed',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('langbai-export-test-');
    addTearDown(() => directory.delete(recursive: true));
    const fileName = '0001-captioned-page.png';
    await writeExportImage(
      directory.path,
      fileName,
      Uint8List.fromList([1, 2, 3]),
      overwrite: false,
    );
    expect(await exportImageExists(directory.path, fileName), isTrue);
    await expectLater(
      writeExportImage(
        directory.path,
        fileName,
        Uint8List.fromList([4]),
        overwrite: false,
      ),
      throwsA(isA<FileSystemException>()),
    );
    await writeExportImage(
      directory.path,
      fileName,
      Uint8List.fromList([9, 8]),
      overwrite: true,
    );
    expect(
        await File('${directory.path}${Platform.pathSeparator}$fileName')
            .readAsBytes(),
        [9, 8]);
  });

  test('script maps captions to file names', () {
    final parsed = parseCaptionScript('[001.png]\n小雪：你好\n阿诚: 别出声');
    expect(parsed.byFile['001.png'], hasLength(2));
    expect(parsed.byFile['001.png']!.first.speaker, '小雪');
    expect(parsed.byFile['001.png']!.last.text, '别出声');
  });

  test('natural sorting keeps numbered images in visual order', () {
    expect(naturalSort(['10.png', '2.png', '1.png']), [
      '1.png',
      '2.png',
      '10.png',
    ]);
  });

  test('automatic placements remain inside the image', () {
    const captions = [
      CaptionLine(speaker: 'A', text: '第一句'),
      CaptionLine(speaker: 'B', text: '第二句'),
    ];
    const engine = LayoutEngine();
    final result = engine.arrange(
      captions,
      imageWidth: 1200,
      imageHeight: 1800,
    );
    expect(result, hasLength(2));
    for (final bubble in result) {
      expect(bubble.x, greaterThanOrEqualTo(0));
      expect(bubble.y, greaterThanOrEqualTo(0));
      expect(bubble.x + bubble.width, lessThanOrEqualTo(1200));
      expect(bubble.y + bubble.height, lessThanOrEqualTo(1800));
    }
  });

  test('bubble hit testing selects only the visible bubble shape', () {
    const caption = CaptionLine(speaker: '', text: '测试');
    const bubble = BubblePlacement(
      caption: caption,
      x: 100,
      y: 100,
      width: 200,
      height: 120,
    );
    expect(hitTestBubble(const [bubble], const Offset(150, 150)), 0);
    expect(hitTestBubble(const [bubble], const Offset(101, 101)), -1);
    expect(hitTestBubble(const [bubble], const Offset(90, 150)), -1);
    expect(hitTestBubble(const [bubble], const Offset(320, 150)), -1);

    final tail = bubbleTailGeometry(
      const Rect.fromLTWH(100, 100, 200, 120),
      bubble,
    );
    final tailInterior = Offset(
      (tail.start.dx + tail.tip.dx + tail.end.dx) / 3,
      (tail.start.dy + tail.tip.dy + tail.end.dy) / 3,
    );
    expect(hitTestBubble(const [bubble], tailInterior), 0);
  });

  test('settings reject unsupported language codes', () {
    final settings = AppSettings.fromJson({'languageCode': 'xx'});
    expect(settings.languageCode, 'zh_CN');
    expect(settings.toJson()['languageCode'], 'zh_CN');
  });

  test('all supported languages translate core interface text', () {
    expect(tr('设置', languageCode: 'zh_CN'), '设置');
    expect(tr('设置', languageCode: 'zh_TW'), '設定');
    expect(tr('设置', languageCode: 'en'), 'Settings');
    expect(tr('设置', languageCode: 'ja'), '設定');
    expect(tr('设置', languageCode: 'ko'), '설정');
    expect(
      tr('气泡属性', languageCode: 'en'),
      'Bubble properties',
    );
    expect(
      tr('字幕脚本无法应用', languageCode: 'ja'),
      '字幕スクリプトを適用できません',
    );
    expect(
      tr('批量导出', languageCode: 'ko'),
      '일괄 내보내기',
    );
    expect(
      tr('导出完整 BCS 字幕', languageCode: 'en'),
      'Export complete BCS captions',
    );
    expect(
      tr('导出完整 BCS 字幕', languageCode: 'ja'),
      '完全な BCS 字幕を書き出す',
    );
    expect(
      tr('导出完整 BCS 字幕', languageCode: 'ko'),
      '전체 BCS 자막 내보내기',
    );
    expect(
      tr('导出完整 BCS 字幕', languageCode: 'zh_TW'),
      '匯出完整 BCS 字幕',
    );
  });

  test('script diagnostics follow the selected interface language', () {
    AppLocaleController.instance.setLanguage('en');
    addTearDown(() => AppLocaleController.instance.setLanguage('zh_CN'));
    final parsed = parseCaptionScript('''
@格式=BCS顺序字幕脚本
@版本=2
@坐标单位=px

[图片 1]
@原图尺寸=bad
''');
    expect(parsed.warnings, isNotEmpty);
    expect(parsed.warnings.first, startsWith('Line '));
    expect(parsed.warnings.join(), isNot(contains('必须')));
  });

  testWidgets('all localized AI guides are bundled and preserve BCS tokens', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    for (final asset in const [
      'AI字幕脚本生成指南.md',
      'guides/ai_guide_zh_TW.md',
      'guides/ai_guide_en.md',
      'guides/ai_guide_ja.md',
      'guides/ai_guide_ko.md',
    ]) {
      final guide = await rootBundle.loadString(asset);
      expect(guide, contains('@格式=BCS顺序字幕脚本'), reason: asset);
      expect(guide, contains('@白底透明度=100'), reason: asset);
      expect(guide, contains('对话气泡'), reason: asset);
      expect(guide.length, greaterThan(2500), reason: asset);
    }
  });

  test('legacy font names map to bundled local fonts', () {
    expect(normalizeBubbleFontFamily('Microsoft YaHei'), 'Noto Sans SC');
    expect(normalizeBubbleFontFamily('SimSun'), 'Noto Serif SC');
    expect(normalizeBubbleFontFamily('宋体'), 'Noto Serif SC');
    expect(normalizeBubbleFontFamily('楷体'), 'Ma Shan Zheng');
    expect(normalizeBubbleFontFamily('Imported_Custom'), 'Imported_Custom');
  });

  test('UI font fallback covers Korean and ZCOOL XiaoWei routes defective glyphs',
      () {
    expect(appUiFontFamilyFallback, contains('LXGW WenKai'));
    expect(symbolFallbackFontFamilies, contains('LXGW WenKai'));

    const bubble = BubblePlacement(
      x: 40,
      y: 40,
      width: 320,
      height: 160,
      shape: BubbleShape.thought,
      tailDirection: TailDirection.downLeft,
      caption: CaptionLine(
        speaker: '',
        text: '灯火一灭，我就回不去了……',
      ),
      fontFamily: 'ZCOOL XiaoWei',
      fontSize: 32,
      textSizeMode: TextSizeMode.fixed,
    );
    final result = const TextLayoutService().layout(bubble, includeStroke: false);
    addTearDown(result.dispose);
    final rootSpan = result.painter.text! as TextSpan;
    expect(rootSpan.style?.fontFamily, 'ZCOOL XiaoWei');
    final children = rootSpan.children!.cast<TextSpan>();
    expect(children.map((s) => s.text).join(), '灯火一灭，我就回不去了……');
    final fallbackSpans = children
        .where((s) => s.style?.fontFamily == 'Noto Serif SC')
        .map((s) => s.text)
        .toList();
    expect(fallbackSpans, <String>['灭', '回']);
  });

  test('SFNT inspector auto-detects inverted-hole defects, variable wght axis, and protects imported fonts',
      () {
    final zcoolBytes =
        File('assets/fonts/ZCOOLXiaoWei-Regular.ttf').readAsBytesSync();
    final zcoolMeta = inspectFont(zcoolBytes);
    expect(zcoolMeta.hasWghtAxis, isFalse);
    expect(zcoolMeta.invertedHoleGlyphCount, 8);
    for (final ch in ['回', '圃', '圄', '圊', '崮', '徊', '痼', '蛔']) {
      expect(zcoolMeta.hasDefectiveOutline(ch.runes.first), isTrue,
          reason: 'ZCOOLXiaoWei "$ch" must be detected as inverted-hole defect');
    }
    expect(zcoolMeta.hasDefectiveOutline('鲴'.runes.first), isFalse);
    expect(zcoolMeta.hasDefectiveOutline('我'.runes.first), isFalse);

    // Simulate an arbitrary user-imported custom TTF with inverted-hole glyphs:
    // buildCaptionTextSpan must automatically route defective runes even when
    // the family name is unknown/unhardcoded.
    final importedSpan = TextLayoutService.buildCaptionTextSpan(
      '回家痼疾',
      const TextStyle(fontFamily: 'BCS_Font_user_imported_face0', fontSize: 30),
      metadata: zcoolMeta,
    );
    final importedFallback = importedSpan.children!
        .cast<TextSpan>()
        .where((s) => s.style?.fontFamily == defaultBubbleFontFamily)
        .map((s) => s.text)
        .toList();
    expect(importedFallback, <String>['回', '痼']);

    // Verify zero false positives on clean static CJK fonts (including 46K-glyph LXGW WenKai and Long Cang ©).
    final lxgwMeta = inspectFont(
        File('assets/fonts/LXGWWenKai-Regular.ttf').readAsBytesSync());
    expect(lxgwMeta.invertedHoleGlyphCount, 0);
    expect(lxgwMeta.hasGlyph('한'.runes.first), isTrue);

    final longCangMeta = inspectFont(
        File('assets/fonts/LongCang-Regular.ttf').readAsBytesSync());
    expect(longCangMeta.invertedHoleGlyphCount, 0);

    // Verify Long Cang upstream typo (柘 -> 拓) routes to LXGW WenKai.
    final lcSpan = TextLayoutService.buildCaptionTextSpan(
      '柘木',
      const TextStyle(fontFamily: 'Long Cang', fontSize: 30),
    );
    expect(
      lcSpan.children!
          .cast<TextSpan>()
          .where((s) => s.style?.fontFamily == 'LXGW WenKai')
          .map((s) => s.text)
          .toList(),
      <String>['柘'],
    );

    // Verify Variable Font `fvar` wght axis detection.
    final notoMeta = inspectFont(
        File('assets/fonts/NotoSansSC-Variable.ttf').readAsBytesSync());
    expect(notoMeta.hasWghtAxis, isTrue);
    expect(notoMeta.wghtMin, 100);
    expect(notoMeta.wghtMax, 900);
    expect(notoMeta.recommendedWght(target: 600), 600);
  });

  test('FontLibrary fallback preloading covers Korean 한국어 and defect fonts even after warm startup',
      () async {
    final library = FontLibrary(
      storage: _MemoryFontLibraryStorage(),
      bundle: _FileAssetBundle(),
      registrar: (_, __) async {},
    );
    // Simulate real production startup sequence: ensureFallbackFontsLoaded()
    // runs BEFORE resolve() is called with Korean text.
    await library.ensureFallbackFontsLoaded();
    final res = await library.resolve(
      defaultBubbleFontFamily,
      text: '한국어',
    );
    expect(res.missingFont, isFalse);
    expect(res.missingGlyphs, isEmpty);
    expect(res.fallbackGlyphs.length, 3);

    // Simulate warm ZCOOL XiaoWei cache: first resolve with normal text, then
    // resolve with defective rune `回` — must still preload Noto Serif SC!
    await library.resolve('ZCOOL XiaoWei', text: '你好');
    expect(library.isRegistered('Noto Serif SC'), isFalse);
    await library.resolve('ZCOOL XiaoWei', text: '回家');
    expect(library.isRegistered('Noto Serif SC'), isTrue);
  });

  test('gloom sharp tail stays attached, cloudPuff merges contours, and layout edge cases stay safe',
      () {
    // 1. 300x300 gloom bubble with default sharp tail must stay a single connected contour.
    const gloomBubble = BubblePlacement(
      x: 0,
      y: 0,
      width: 300,
      height: 300,
      shape: BubbleShape.gloom,
      tailDirection: TailDirection.downRight,
      caption: CaptionLine(speaker: '', text: '暗黑'),
    );
    final gloomOutline = bubbleOutlinePath(
      const Rect.fromLTWH(0, 0, 300, 300),
      gloomBubble,
    );
    expect(gloomOutline.computeMetrics().length, 1,
        reason: '300x300 gloom sharp tail must union cleanly into 1 contour without floating detached');

    // 2. cloudPuff bead shape merges into a single outer contour (no tangled interior circles).
    final cloudBead = customTailBeadPath(
      CustomTailBeadShape.cloudPuff,
      const Offset(50, 50),
      20,
    );
    expect(cloudBead.computeMetrics().length, 1,
        reason: 'cloudPuff bead outline must be merged with no internal overlapping circles');

    // 3. lineHeight < 1.0 auto-fit must not oversize single line beyond availableHeight.
    const compactLineBubble = BubblePlacement(
      x: 0,
      y: 0,
      width: 240,
      height: 100,
      shape: BubbleShape.rounded,
      caption: CaptionLine(speaker: '', text: '测试'),
      lineHeight: 0.8,
      textSizeMode: TextSizeMode.fit,
    );
    final compactLayout =
        const TextLayoutService().layout(compactLineBubble, includeStroke: false);
    addTearDown(compactLayout.dispose);
    expect(
      compactLayout.effectiveFontSize,
      lessThanOrEqualTo(compactLayout.availableRect.height + 0.05),
    );

    // 4. Empty bubble with high lineHeight (3.0) must not falsely report overflow.
    const emptyTallLineBubble = BubblePlacement(
      x: 0,
      y: 0,
      width: 240,
      height: 120,
      shape: BubbleShape.rounded,
      caption: CaptionLine(speaker: '', text: ''),
      lineHeight: 3.0,
      textSizeMode: TextSizeMode.fit,
    );
    final emptyLayout = const TextLayoutService()
        .layout(emptyTallLineBubble, includeStroke: false);
    addTearDown(emptyLayout.dispose);
    expect(emptyLayout.overflow, isFalse);

    // 5. CustomBubbleStyle.textAreaFor stays centered under large strokeWidth.
    final customStyle = CustomBubbleStyle(
      id: 'cb_center_test',
      name: 'test',
      bytes: Uint8List(0),
      imageWidth: 100,
      imageHeight: 100,
      createdAt: DateTime.utc(2026),
      textInsetLeft: 0.15,
      textInsetRight: 0.15,
      textInsetTop: 0.15,
      textInsetBottom: 0.15,
    );
    final area = customStyle.textAreaFor(100, 100, stroke: 80);
    expect(area.center.dx, closeTo(50.0, 0.01));
    expect(area.center.dy, closeTo(50.0, 0.01));

    // 6. Tall narrow ellipse with sharp tail & tall thought/shout curved tails stay 1 contour.
    for (final b in const [
      BubblePlacement(
        x: 0,
        y: 0,
        width: 100,
        height: 400,
        shape: BubbleShape.ellipse,
        tailStyle: TailStyle.sharp,
        tailDirection: TailDirection.downRight,
        caption: CaptionLine(speaker: '', text: '竖长'),
      ),
      BubblePlacement(
        x: 0,
        y: 0,
        width: 160,
        height: 400,
        shape: BubbleShape.thought,
        tailStyle: TailStyle.curved,
        tailDirection: TailDirection.downRight,
        caption: CaptionLine(speaker: '', text: '心理'),
      ),
      BubblePlacement(
        x: 0,
        y: 0,
        width: 160,
        height: 400,
        shape: BubbleShape.shout,
        tailStyle: TailStyle.curved,
        tailDirection: TailDirection.downRight,
        caption: CaptionLine(speaker: '', text: '喊叫'),
      ),
    ]) {
      final outline = bubbleOutlinePath(Rect.fromLTWH(0, 0, b.width, b.height), b);
      expect(outline.computeMetrics().length, 1,
          reason: '${b.shape} (${b.width}x${b.height}) tail must remain connected as 1 contour');
    }

    // 7. Wide tail on thin 320x80 ellipse must never protrude top/bottom ear-wings.
    const thinBubble = BubblePlacement(
      x: 0,
      y: 0,
      width: 320,
      height: 80,
      shape: BubbleShape.ellipse,
      tailBaseAngle: 0.0,
      tailWidth: 2.4,
      caption: CaptionLine(speaker: '', text: '扁框'),
    );
    final thinCtrl = bubbleTailControlGeometry(
      const Rect.fromLTWH(0, 0, 320, 80),
      thinBubble,
    );
    expect(thinCtrl.baseStart.dy, greaterThan(0.0));
    expect(thinCtrl.baseStart.dy, lessThan(80.0));
    expect(thinCtrl.baseEnd.dy, greaterThan(0.0));
    expect(thinCtrl.baseEnd.dy, lessThan(80.0));
  });

  test('bundled Chinese fonts load and produce distinct text metrics',
      () async {
    Future<double> measure(String family, String asset) async {
      final loader = FontLoader(family)..addFont(rootBundle.load(asset));
      await loader.load();
      final painter = TextPainter(
        text: TextSpan(
          text: '测试漫画气泡字幕',
          style: TextStyle(fontFamily: family, fontSize: 36),
        ),
        textDirection: ui.TextDirection.ltr,
      )..layout();
      return painter.width;
    }

    final widths = <double>{
      await measure(
          'Test Noto Sans SC', 'assets/fonts/NotoSansSC-Variable.ttf'),
      await measure(
        'Test ZCOOL XiaoWei',
        'assets/fonts/ZCOOLXiaoWei-Regular.ttf',
      ),
      await measure(
        'Test Ma Shan Zheng',
        'assets/fonts/MaShanZheng-Regular.ttf',
      ),
    };
    expect(widths.length, greaterThan(1));
  });

  test('precise script controls style while tail anchor stays fixed', () {
    final parsed = parseCaptionScript('''
[001.png]

@角色=小雪
@坐标=68%,12%
@尺寸=26%,18%
@尾巴=左下
@尾巴位置=35%
@气泡=旁白框
@字体=楷体
@字号=40
@颜色=#D52F4F
@行距=1.4
@描边=4
@白底透明度=65
你迟到了！
''');
    expect(parsed.warnings, hasLength(1));
    expect(parsed.warnings.single, contains('@尾巴位置 已停用'));
    final caption = parsed.byFile['001.png']!.single;
    expect(caption.speaker, '小雪');
    expect(caption.layout!.tailDirection, TailDirection.downLeft);
    expect(caption.layout!.shape, BubbleShape.rounded);
    expect(caption.layout!.fontFamily, 'Ma Shan Zheng');
    expect(caption.layout!.fontColorValue, 0xffd52f4f);

    const engine = LayoutEngine();
    final bubble =
        engine.arrange([caption], imageWidth: 1000, imageHeight: 2000).single;
    expect(bubble.x, 680);
    expect(bubble.y, 240);
    expect(bubble.width, 260);
    expect(bubble.height, 360);
    expect(bubble.fontSize, 40);
    expect(bubble.fillOpacity, .65);
    expect(bubble.tailDirection, TailDirection.downLeft);
    expect(bubble.tailX, .5);
  });

  test('project files preserve images, captions, placement, and style',
      () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final page = ImagePage(
      name: '001.png',
      bytes: Uint8List.fromList(png),
      image: frame.image,
    );
    const caption = CaptionLine(speaker: '小雪', text: '测试工程');
    page
      ..captions = const [caption]
      ..placements = const [
        BubblePlacement(
          caption: caption,
          x: 0,
          y: 0,
          width: 100,
          height: 80,
          shape: BubbleShape.thought,
          tailDirection: TailDirection.downRight,
          tailX: .65,
          fontColorValue: 0xffd52f4f,
          fillOpacity: .45,
        ),
      ]
      ..approved = true;

    final encoded = encodeProject([page], '[001.png]\n小雪：测试工程');
    final rawProject = jsonDecode(utf8.decode(encoded)) as Map<String, dynamic>;
    expect(rawProject['schemaVersion'], 3);
    expect((rawProject['pages'] as List).single['originalWidth'], 1);
    expect((rawProject['pages'] as List).single['pageId'], page.pageId);
    final decoded = await decodeProject(encoded);

    expect(decoded.pages, hasLength(1));
    expect(decoded.pages.single.name, '001.png');
    expect(decoded.pages.single.captions.single.text, '测试工程');
    expect(decoded.pages.single.placements.single.shape, BubbleShape.thought);
    expect(decoded.pages.single.placements.single.tailX, .5);
    expect(decoded.pages.single.placements.single.fillOpacity, .45);
    expect(decoded.pages.single.approved, isTrue);
  });

  test('project files embed placed images while BCS stays caption-only',
      () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final pageFrame =
        await (await ui.instantiateImageCodec(png)).getNextFrame();
    final assetFrame =
        await (await ui.instantiateImageCodec(png)).getNextFrame();
    final page = ImagePage(
      name: '001.png',
      bytes: Uint8List.fromList(png),
      image: pageFrame.image,
    );
    const caption = CaptionLine(
      speaker: '',
      text: '图片与文字共存',
      bubbleId: 'p1-b1',
    );
    page
      ..captions = const [caption]
      ..placements = const [
        BubblePlacement(
          caption: caption,
          x: 40,
          y: 60,
          width: 300,
          height: 180,
        ),
      ]
      ..placedImages = [
        PlacedImage(
          id: 'asset-one',
          name: '表情.png',
          bytes: Uint8List.fromList(png),
          image: assetFrame.image,
          x: 80,
          y: 90,
          width: 96,
          height: 96,
          rotation: .25,
          opacity: .7,
          fit: PlacedImageFit.cover,
          cropX: .2,
          cropY: .8,
          layer: PlacedImageLayer.aboveBubbles,
          bubbleId: 'p1-b1',
        ),
      ];

    final bcs = buildBcsScript([page]);
    expect(bcs, isNot(contains('asset-one')));
    expect(bcs, isNot(contains('表情.png')));

    final packed = encodeProject([page], bcs);
    final packedJson = utf8.decode(packed);
    expect(packedJson, contains('asset-one'));
    expect(packedJson, contains(base64Encode(png)));
    final decoded = await decodeProject(packed);
    final decodedAsset = decoded.pages.single.placedImages.single;
    expect(decodedAsset.name, '表情.png');
    expect(decodedAsset.bubbleId, 'p1-b1');
    expect(decodedAsset.fit, PlacedImageFit.cover);
    expect(decodedAsset.rotation, .25);
    expect(decodedAsset.opacity, .7);

    final manifest = encodeProjectManifest([page], bcs);
    final manifestJson = utf8.decode(manifest);
    expect(manifestJson, contains('asset-one'));
    expect(manifestJson, isNot(contains('"bytes"')));
    final decodedManifest = await decodeProjectManifest(
      manifest,
      (_) async => Uint8List.fromList(png),
      (assetId) async {
        expect(assetId, 'asset-one');
        return Uint8List.fromList(png);
      },
    );
    expect(decodedManifest.pages.single.placedImages.single.bubbleId, 'p1-b1');

    decoded.pages.single.dispose();
    decodedManifest.pages.single.dispose();
    page.dispose();
  });

  test('placed image hit testing supports rotation and topmost order',
      () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final frame = await (await ui.instantiateImageCodec(png)).getNextFrame();
    final bottom = PlacedImage(
      id: 'bottom',
      name: 'bottom.png',
      bytes: Uint8List.fromList(png),
      image: frame.image,
      x: 100,
      y: 100,
      width: 200,
      height: 100,
    );
    final top = bottom.copyWith(id: 'top', rotation: math.pi / 2);
    expect(placedImageContainsPoint(top, const Offset(200, 230)), isTrue);
    expect(placedImageContainsPoint(top, const Offset(305, 150)), isFalse);
    expect(hitTestPlacedImage([bottom, top], const Offset(200, 150)), 1);
    frame.image.dispose();
  });

  test('script-imported captions survive a manifest-only project reload',
      () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final page = ImagePage(
      name: '001.png',
      bytes: Uint8List.fromList(png),
      image: frame.image,
    );
    const caption = CaptionLine(speaker: '', text: '增量工程');
    page
      ..captions = const [caption]
      ..placements = const [
        BubblePlacement(
          caption: caption,
          x: 0,
          y: 0,
          width: 100,
          height: 80,
        ),
      ];

    const importedScript = '''
@格式=BCS顺序字幕脚本
@版本=2
@坐标单位=px

[图片 1]
@原文件名=001.png
@原图尺寸=1x1

@气泡ID=p1-b1
@矩形=0,0,1,1
@尾巴=右下
@气泡=对话气泡
@字体=Noto Sans SC
@字号=34
@颜色=#141518
@行距=1.25
@描边=3
增量工程
''';
    final manifest = encodeProjectManifest([page], importedScript);
    final json = utf8.decode(manifest);
    expect(json, isNot(contains('sourceImage')));
    expect(manifest.length, lessThan(2000));

    final decoded = await decodeProjectManifest(manifest, (pageId) async {
      expect(pageId, page.pageId);
      return Uint8List.fromList(png);
    });
    expect(decoded.pages.single.name, '001.png');
    expect(decoded.pages.single.captions.single.text, '增量工程');
    expect(decoded.script, importedScript);
    decoded.pages.single.dispose();
    page.dispose();
  });

  test(
    'lightweight edit layers update bubbles without embedding images',
    () async {
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final page = ImagePage(
        name: '001.png',
        bytes: Uint8List.fromList(png),
        image: frame.image,
        pageId: 'page-one',
      );
      const caption = CaptionLine(text: '修改后的文字', speaker: '');
      page
        ..captions = const [caption]
        ..placements = const [
          BubblePlacement(
            caption: caption,
            x: 12,
            y: 18,
            width: 240,
            height: 120,
            shape: BubbleShape.whisper,
          ),
        ];
      final edits = encodeProjectEdits([page], 'small script');
      expect(utf8.decode(edits), isNot(contains('sourceImage')));

      page
        ..captions = []
        ..placements = [];
      final result = await applyProjectEdits(edits, [page]);
      expect(result.script, 'small script');
      expect(result.preservedManifestPages, 0);
      expect(page.captions.single.text, '修改后的文字');
      expect(page.placements.single.shape, BubbleShape.whisper);
    },
  );

  test('legacy empty edit pages cannot erase manifest bubbles', () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final page = ImagePage(
      name: '001.png',
      bytes: Uint8List.fromList(png),
      image: frame.image,
      pageId: 'page-one',
    );
    const caption = CaptionLine(text: '主清单仍有的字幕', speaker: '');
    page
      ..captions = const [caption]
      ..placements = const [
        BubblePlacement(
          caption: caption,
          x: 12,
          y: 18,
          width: 240,
          height: 120,
        ),
      ];
    final legacy = utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 1,
      'script': 'stale empty script',
      'pages': [
        {
          'pageId': 'page-one',
          'approved': false,
          'captions': <Object?>[],
          'placements': <Object?>[],
        },
      ],
    }));

    final result = await applyProjectEdits(Uint8List.fromList(legacy), [page]);
    expect(result.recoveredLegacyData, isTrue);
    expect(page.captions.single.text, '主清单仍有的字幕');
    expect(page.placements, hasLength(1));
    page.dispose();
  });

  test(
    'project order uses order rank and permits duplicate file names',
    () async {
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final later = ImagePage(
        name: '001.png',
        bytes: Uint8List.fromList(png),
        image: frame.image,
        pageId: 'later',
        orderRank: 1,
      );
      final first = ImagePage(
        name: '001.png',
        bytes: Uint8List.fromList(png),
        image: frame.image,
        pageId: 'first',
        orderRank: 0,
      );

      final decoded = await decodeProject(encodeProject([later, first], ''));
      expect(decoded.pages.map((page) => page.pageId), ['first', 'later']);
      expect(decoded.pages.map((page) => page.name), ['001.png', '001.png']);
    },
  );

  test('adding images preserves the confirmed import order', () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    ImagePage page(String name) => ImagePage(
          name: name,
          bytes: Uint8List.fromList(png),
          image: frame.image,
        );
    final original = page('010.png');
    final merged = mergeImagePages(
      [original],
      [page('002.png'), page('011.png')],
    );
    expect(merged.map((page) => page.name), ['010.png', '002.png', '011.png']);
    expect(merged.first, same(original));
    expect(merged.map((page) => page.orderRank), [0, 1, 2]);

    final replaced = mergeImagePages(
      [original],
      [page('001.png')],
      replace: true,
    );
    expect(replaced.map((page) => page.name), ['001.png']);
  });

  test('v2 scripts map by section order and declare original dimensions', () {
    final parsed = parseCaptionScript('''
@格式=BCS顺序字幕脚本
@版本=2
@坐标单位=px

[图片 1]
@原文件名=010.png
@原图尺寸=1000x2000

@气泡ID=p1-b1
@矩形=120,240,300,180
@气泡=心理气泡
@尾巴=右下
@颜色=#D52F4F
第一张字幕

[图片 2]
@原文件名=002.png
@原图尺寸=800x1200

@气泡ID=p2-b1
@矩形=40,60,260,140
第二张字幕
''');

    expect(parsed.usesSequentialFormat, isTrue);
    expect(parsed.sections, hasLength(2));
    expect(parsed.sections.first.originalName, '010.png');
    expect(parsed.sections.first.declaredWidth, 1000);
    expect(parsed.sections.first.declaredHeight, 2000);
    final first = parsed.sections.first.captions.single;
    expect(first.bubbleId, 'p1-b1');
    expect(first.layout!.x, 120);
    expect(first.layout!.y, 240);
    expect(first.layout!.width, 300);
    expect(first.layout!.height, 180);
    expect(first.layout!.shape, BubbleShape.thought);
    expect(parsed.sections.last.captions.single.text, '第二张字幕');
    expect(parsed.warnings, isEmpty);
  });

  test('v2 scripts report missing dimensions and out-of-order sections', () {
    final parsed = parseCaptionScript('''
[图片 2]
@原文件名=anything.png
字幕
''');
    expect(parsed.warnings, hasLength(2));
    expect(parsed.warnings.first, contains('[图片 1]'));
    expect(parsed.warnings.last, contains('@原图尺寸'));
  });

  test(
    'v2 validation blocks dimension mismatch and out-of-bounds bubbles',
    () async {
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final page = ImagePage(
        name: 'anything.png',
        bytes: Uint8List.fromList(png),
        image: frame.image,
      );
      final parsed = parseCaptionScript('''
[图片 1]
@原文件名=another-name.png
@原图尺寸=2x1

@气泡ID=p1-b1
@矩形=1,0,2,1
字幕
''');

      final errors = validateScriptForPages(parsed, [page]);
      expect(errors, hasLength(2));
      expect(errors.first, contains('尺寸不一致'));
      expect(errors.last, contains('@矩形 超出原图'));
    },
  );

  test('applying edited scripts preserves manual bubble geometry', () {
    const oldCaption = CaptionLine(speaker: 'A', text: 'old');
    const newCaption = CaptionLine(speaker: 'A', text: 'new');
    const existing = BubblePlacement(
      caption: oldCaption,
      x: 137,
      y: 91,
      width: 284,
      height: 126,
      shape: BubbleShape.thought,
      tailDirection: TailDirection.upRight,
      tailX: .73,
      fontSize: 39,
      fontColorValue: 0xffd52f4f,
    );
    const generated = BubblePlacement(
      caption: newCaption,
      x: 20,
      y: 20,
      width: 180,
      height: 90,
    );

    final result = preserveEditedPlacements(
      const [existing],
      const [generated],
      const [newCaption],
    ).single;

    expect(result.caption.text, 'new');
    expect(result.x, 137);
    expect(result.y, 91);
    expect(result.width, 284);
    expect(result.shape, BubbleShape.thought);
    expect(result.tailDirection, TailDirection.upRight);
    expect(result.tailX, .73);
    expect(result.fontSize, 39);
  });

  test('explicit script geometry overrides an existing manual placement', () {
    const caption = CaptionLine(
      speaker: '',
      text: '使用脚本坐标',
      bubbleId: 'p1-b1',
      layout: CaptionLayoutSpec(
        x: 620,
        y: 140,
        width: 360,
        height: 220,
      ),
    );
    const existing = BubblePlacement(
      caption: caption,
      x: 20,
      y: 30,
      width: 180,
      height: 90,
    );
    const generated = BubblePlacement(
      caption: caption,
      x: 620,
      y: 140,
      width: 360,
      height: 220,
    );

    final result = preserveEditedPlacements(
      const [existing],
      const [generated],
      const [caption],
    ).single;

    expect(result.x, 620);
    expect(result.y, 140);
    expect(result.width, 360);
    expect(result.height, 220);
  });

  test('stable bubble ids preserve geometry when a caption is inserted', () {
    const first = CaptionLine(speaker: '', text: '第一句', bubbleId: 'p1-b1');
    const second = CaptionLine(speaker: '', text: '第二句', bubbleId: 'p1-b2');
    const inserted = CaptionLine(speaker: '', text: '插入句', bubbleId: 'p1-new');
    const existing = [
      BubblePlacement(caption: first, x: 10, y: 20, width: 200, height: 100),
      BubblePlacement(caption: second, x: 333, y: 444, width: 260, height: 130),
    ];
    const captions = [first, inserted, second];
    const generated = [
      BubblePlacement(caption: first, x: 0, y: 0, width: 1, height: 1),
      BubblePlacement(caption: inserted, x: 1, y: 1, width: 1, height: 1),
      BubblePlacement(caption: second, x: 2, y: 2, width: 1, height: 1),
    ];

    final result = preserveEditedPlacements(existing, generated, captions);
    expect(result[0].x, 10);
    expect(result[1].x, 1);
    expect(result[2].x, 333);
    expect(result[2].y, 444);
  });

  test('tail geometry reaches a visible tip in all four directions', () {
    const caption = CaptionLine(speaker: 'A', text: '方向测试');
    const rect = ui.Rect.fromLTWH(100, 100, 240, 120);
    BubbleTailGeometry geometry(TailDirection direction) => bubbleTailGeometry(
          rect,
          BubblePlacement(
            caption: caption,
            x: 100,
            y: 100,
            width: 240,
            height: 120,
            tailDirection: direction,
          ),
        );

    final upLeft = geometry(TailDirection.upLeft).tip;
    final upRight = geometry(TailDirection.upRight).tip;
    final downLeft = geometry(TailDirection.downLeft).tip;
    final downRight = geometry(TailDirection.downRight).tip;
    Offset base(TailDirection direction) {
      final tail = geometry(direction);
      return Offset.lerp(tail.start, tail.end, .5)!;
    }

    expect(upLeft.dx, lessThan(rect.center.dx));
    expect(upLeft.dy, lessThan(rect.top));
    expect(base(TailDirection.upLeft).dx, lessThan(rect.center.dx));
    expect(base(TailDirection.upLeft).dy, lessThan(rect.center.dy));
    expect(upRight.dx, greaterThan(rect.center.dx));
    expect(upRight.dy, lessThan(rect.top));
    expect(base(TailDirection.upRight).dx, greaterThan(rect.center.dx));
    expect(base(TailDirection.upRight).dy, lessThan(rect.center.dy));
    expect(downLeft.dx, lessThan(rect.center.dx));
    expect(downLeft.dy, greaterThan(rect.bottom));
    expect(base(TailDirection.downLeft).dx, lessThan(rect.center.dx));
    expect(base(TailDirection.downLeft).dy, greaterThan(rect.center.dy));
    expect(downRight.dx, greaterThan(rect.center.dx));
    expect(downRight.dy, greaterThan(rect.bottom));
    expect(base(TailDirection.downRight).dx, greaterThan(rect.center.dx));
    expect(base(TailDirection.downRight).dy, greaterThan(rect.center.dy));
    expect(bubbleResizeHandles(rect), hasLength(8));

    const fixedLeft = BubblePlacement(
      caption: caption,
      x: 100,
      y: 100,
      width: 240,
      height: 120,
      tailX: .2,
    );
    const fixedRight = BubblePlacement(
      caption: caption,
      x: 100,
      y: 100,
      width: 240,
      height: 120,
      tailX: .8,
    );
    expect(
      bubbleTailGeometry(rect, fixedLeft).tip,
      bubbleTailGeometry(rect, fixedRight).tip,
    );
  });

  test('dialogue tails stay visible and connected at extreme aspect ratios',
      () {
    const caption = CaptionLine(speaker: '', text: '极端比例');
    const rects = [
      ui.Rect.fromLTWH(10, 20, 60, 660),
      ui.Rect.fromLTWH(10, 20, 660, 60),
    ];
    for (final rect in rects) {
      for (final direction in TailDirection.values) {
        final bubble = BubblePlacement(
          caption: caption,
          x: rect.left,
          y: rect.top,
          width: rect.width,
          height: rect.height,
          tailDirection: direction,
        );
        final tail = bubbleTailGeometry(rect, bubble);
        final outline = bubbleOutlinePath(rect, bubble);
        final base = Offset.lerp(tail.start, tail.end, .5)!;
        final seamDistance = (tail.tip - base).distance;
        final visibleReach = direction == TailDirection.downLeft ||
                direction == TailDirection.downRight
            ? tail.tip.dy - rect.bottom
            : rect.top - tail.tip.dy;

        expect(rect.contains(tail.start), isTrue);
        expect(rect.contains(tail.end), isTrue);
        expect(visibleReach, inInclusiveRange(10.0, 24.0));
        expect(seamDistance, lessThanOrEqualTo(rect.shortestSide * .5));
        expect(bubbleContainsPoint(bubble, base), isTrue);
        expect(
          bubbleContainsPoint(bubble, Offset.lerp(base, tail.tip, .5)!),
          isTrue,
        );
        expect(outline.computeMetrics().length, 1);
      }
    }
  });

  test('unified outline does not stroke an interior tail seam', () async {
    const caption = CaptionLine(speaker: '', text: '无接缝');
    const rect = ui.Rect.fromLTWH(30, 20, 60, 660);
    const bubble = BubblePlacement(
      caption: caption,
      x: 30,
      y: 20,
      width: 60,
      height: 660,
      tailDirection: TailDirection.downRight,
    );
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final outline = bubbleOutlinePath(rect, bubble);
    canvas.drawPath(outline, Paint()..color = Colors.white);
    canvas.drawPath(
      outline,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    final image = await recorder.endRecording().toImage(140, 720);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final tail = bubbleTailGeometry(rect, bubble);
    final base = Offset.lerp(tail.start, tail.end, .5)!;
    final sampleX = base.dx.round();
    final sampleY = (base.dy - 2).round();
    final offset = (sampleY * image.width + sampleX) * 4;

    expect(bytes, isNotNull);
    expect(bytes!.getUint8(offset), greaterThan(220));
    expect(bytes.getUint8(offset + 1), greaterThan(220));
    expect(bytes.getUint8(offset + 2), greaterThan(220));
    expect(bytes.getUint8(offset + 3), 255);
    image.dispose();
  });

  test('preset positions and invalid values are reported safely', () {
    final valid = parseCaptionScript(
      '[001.png]\n@角色=A\n@位置=右下\n@尺寸=20%,10%\n台词',
    );
    final bubble = const LayoutEngine()
        .arrange(valid.byFile['001.png']!, imageWidth: 1000, imageHeight: 1000)
        .single;
    expect(bubble.x, 755);
    expect(bubble.y, 855);

    final invalid = parseCaptionScript(
      '[001.png]\n@角色=A\n@坐标=120%,x\n@尾巴=斜\n台词',
    );
    expect(invalid.warnings, hasLength(2));
  });

  test('expanded comic bubble styles are parsed explicitly', () {
    final whisper = parseCaptionScript('[001.png]\n@气泡=耳语气泡\n@尾巴=左上\n轻声说话');
    final shout = parseCaptionScript('[001.png]\n@气泡=惊喊气泡\n@尾巴=右下\n小心！');
    expect(
      whisper.byFile['001.png']!.single.layout!.shape,
      BubbleShape.whisper,
    );
    expect(shout.byFile['001.png']!.single.layout!.shape, BubbleShape.shout);
  });

  test('narration bubble keeps a true square-corner rectangle', () {
    const rect = ui.Rect.fromLTWH(20, 30, 260, 120);
    const bubble = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '旁白'),
      x: 20,
      y: 30,
      width: 260,
      height: 120,
      shape: BubbleShape.rounded,
    );

    final path = bubbleOutlinePath(rect, bubble);

    expect(path.contains(const ui.Offset(21, 31)), isTrue);
    expect(path.contains(const ui.Offset(279, 149)), isTrue);
    expect(path.contains(const ui.Offset(19, 31)), isFalse);
  });

  test('stretched thought bubbles stay solid in both orientations', () {
    const horizontal = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'thought'),
      x: 20,
      y: 30,
      width: 900,
      height: 160,
      shape: BubbleShape.thought,
    );

    for (var x = 100.0; x <= 840; x += 40) {
      expect(
        bubbleContainsPoint(horizontal, Offset(x, 110)),
        isTrue,
        reason: 'The wide thought bubble must not develop a hole at x=$x.',
      );
    }
    expect(bubbleContainsPoint(horizontal, const Offset(20, 30)), isFalse);
    expect(bubbleContainsPoint(horizontal, const Offset(470, 110)), isTrue);

    const vertical = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'thought'),
      x: 30,
      y: 20,
      width: 160,
      height: 900,
      shape: BubbleShape.thought,
    );
    for (var y = 100.0; y <= 840; y += 40) {
      expect(
        bubbleContainsPoint(vertical, Offset(110, y)),
        isTrue,
        reason: 'The tall thought bubble must not develop a hole at y=$y.',
      );
    }
    expect(bubbleContainsPoint(vertical, const Offset(30, 20)), isFalse);
    expect(bubbleContainsPoint(vertical, const Offset(110, 470)), isTrue);
  });

  test('Codex 6.3 font audit regressions: symbols zero false positives, CFF validation, composite empty, built-in shadowing, strict export, and empty fit cache', () async {
    // P2-01 & P2-04: NotoSansSymbols2 U+1F7D5 / U+1F7D7 / U+1F01A must NOT false-positive,
    // and U+FFA0 / Unicode TAG chars must NOT trigger false missing warnings.
    final symbols2 = inspectFont(
      File('assets/fonts/NotoSansSymbols2-Regular.ttf').readAsBytesSync(),
    );
    expect(symbols2.hasInvertedHole(0x1f7d5), isFalse);
    expect(symbols2.hasInvertedHole(0x1f7d7), isFalse);
    expect(symbols2.hasInvertedHole(0x1f01a), isFalse);
    expect(symbols2.invertedHoleGlyphCount, 0);

    final lxgw = inspectFont(
      File('assets/fonts/LXGWWenKai-Regular.ttf').readAsBytesSync(),
    );
    expect(lxgw.missingCodePoints(String.fromCharCode(0xffa0)), isEmpty);
    expect(
      lxgw.missingCodePoints(String.fromCharCodes([0xe0020, 0xe0067, 0xe007f])),
      isEmpty,
    );

    // P1-02: OTF with empty/invalid CFF table must be rejected before registration.
    final bogusOtf = _buildMinimalBogusOtf();
    expect(() => inspectFont(bogusOtf), throwsFormatException);

    // P2-03: Composite glyph referencing only empty components must be marked empty.
    final compositeEmptyTtf = _buildMinimalCompositeEmptyTtf(0x4e00);
    final compMeta = inspectFont(compositeEmptyTtf);
    expect(compMeta.hasGlyph(0x4e00), isFalse);
    expect(compMeta.isEmptyGlyph(0x4e00), isTrue);

    // P1-03: User-imported font sharing metadata family 'LXGW WenKai' must never
    // shadow builtInRecordFor('LXGW WenKai') or hijack extended CJK fallback.
    final library = FontLibrary(
      storage: _MemoryFontLibraryStorage(),
      bundle: _FileAssetBundle(),
      registrar: (_, __) async {},
    );
    await library.load();
    final builtInLxgwId = library.builtInRecordFor('LXGW WenKai')!.id;
    final fakeLxgwBytes = _buildMinimalStaticTtfWithFamily('LXGW WenKai', 0x4e00);
    final imported = await library.importBytes(fakeLxgwBytes, fileName: 'fake_lxgw.ttf');
    expect(imported.id, isNot(builtInLxgwId));
    expect(library.builtInRecordFor('LXGW WenKai')?.id, builtInLxgwId);
    expect(library.recordFor('LXGW WenKai')?.id, builtInLxgwId);
    await library.ensureExtendedCjkFallbackLoaded();
    final krRes = await library.resolve('Noto Sans SC', text: '한국어');
    expect(krRes.missingGlyphs, isEmpty);
    expect(krRes.fallbackGlyphs, hasLength(3));

    // P2-02: Uncovered PUA inverted-hole glyph must not be silently replaced with tofu
    // and must be reported in missingGlyphs when fallbacks lack it.
    final puaMeta = inspectFont(_buildMinimalInvertedHoleTtf(0xf0000));
    expect(puaMeta.hasInvertedHole(0xf0000), isTrue);
    final puaClassified = library.classifyMissingCodePoints(
      puaMeta,
      String.fromCharCode(0xf0000),
      primaryFamily: 'FakePUA',
    );
    expect(puaClassified.missing, contains(0xf0000));
    final puaSpan = TextLayoutService.buildCaptionTextSpan(
      String.fromCharCode(0xf0000),
      const TextStyle(fontFamily: 'FakePUA', fontSize: 24),
      metadata: puaMeta,
    );
    expect(puaSpan.children, isNull);

    // P1-01: Missing font must fail strict export and report warnings in non-strict export.
    final png1x1 = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final frame = await (await ui.instantiateImageCodec(png1x1)).getNextFrame();
    final page = ImagePage(
      name: 'missing_font.png',
      bytes: Uint8List.fromList(png1x1),
      image: frame.image,
      originalWidth: 64,
      originalHeight: 64,
    )..placements = const [
        BubblePlacement(
          caption: CaptionLine(speaker: '', bubbleId: 'b1', text: '测试'),
          x: 4,
          y: 4,
          width: 56,
          height: 56,
          fontFamily: 'NonExistent_Font_XYZ_999',
        ),
      ];
    addTearDown(page.dispose);
    await expectLater(
      renderPageForExport(
        page,
        0,
        strictFonts: true,
        fontLibrary: library,
      ),
      throwsStateError,
    );
    final nonStrict = await renderPageForExport(
      page,
      0,
      strictFonts: false,
      fontLibrary: library,
    );
    expect(nonStrict.fontWarnings, isNotEmpty);

    // P3-04: Empty auto-fit text must not collide in metrics cache across different fontSize.
    clearTextLayoutCache();
    const svc = TextLayoutService();
    const emptySmall = BubblePlacement(
      caption: CaptionLine(speaker: '', bubbleId: 'e1', text: ''),
      x: 0,
      y: 0,
      width: 240,
      height: 200,
      shape: BubbleShape.plainText,
      fontSize: 20,
      textSizeMode: TextSizeMode.fit,
      lineHeight: 1.25,
    );
    const emptyLarge = BubblePlacement(
      caption: CaptionLine(speaker: '', bubbleId: 'e2', text: ''),
      x: 0,
      y: 0,
      width: 240,
      height: 200,
      shape: BubbleShape.plainText,
      fontSize: 100,
      textSizeMode: TextSizeMode.fit,
      lineHeight: 1.25,
    );
    expect(svc.measureMetrics(emptySmall).effectiveFontSize, closeTo(20, 0.01));
    expect(svc.measureMetrics(emptyLarge).effectiveFontSize, closeTo(72, 0.01));
  });

  test('Codex 6.3 canvas/tail/bubble/cutout/policy regressions', () async {
    // P1-04 & P3-02: Stringified editorRecipe values normalize safely and respect combined opacity.
    final png1x1 = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final decodedStyle = CustomBubbleStyle.fromJson({
      'id': 'cb-str-recipe',
      'name': '字符串配方',
      'imageBase64': base64Encode(png1x1),
      'imageWidth': 64,
      'imageHeight': 64,
      'editorRecipe': {
        'fillColorValue': '4279703579',
        'fillOpacity': '0.5',
      },
    });
    expect(decodedStyle.recipeFillColorValue, 0xff17181b);
    expect(decodedStyle.recipeFillOpacity, closeTo(0.5, 0.001));
    // P2-09 & P3-02: Effective opacity = instance * recipe (0.5 * 1.0 = 0.5 >= 0.45 -> light; 0.5 * 0.5 = 0.25 < 0.45 -> dark).
    expect(
      TextLayoutService.resolveCustomBubbleContrastTextColor(
        requestedColor: const Color(0xff141518),
        customStyle: decodedStyle,
        instanceFillOpacity: 1.0,
      ),
      const Color(0xfff5f6fa),
    );
    expect(
      TextLayoutService.resolveCustomBubbleContrastTextColor(
        requestedColor: const Color(0xff141518),
        customStyle: decodedStyle,
        instanceFillOpacity: 0.5,
      ),
      const Color(0xff141518),
    );

    // P2-10: Large 300x300 gloom sharp, wavy, and electric tips match rendered outline bottom.
    for (final (shape, tailStyle) in const [
      (BubbleShape.gloom, TailStyle.sharp),
      (BubbleShape.wavy, TailStyle.wavy),
      (BubbleShape.electric, TailStyle.electric),
    ]) {
      final b = BubblePlacement(
        caption: const CaptionLine(speaker: '', text: '大框'),
        x: 0,
        y: 0,
        width: 300,
        height: 300,
        shape: shape,
        tailStyle: tailStyle,
        tailDirection: TailDirection.downRight,
      );
      const rect = Rect.fromLTWH(0, 0, 300, 300);
      final ctrl = bubbleTailControlGeometry(rect, b);
      final outline = bubbleOutlinePath(rect, b);
      expect(
        (ctrl.tip.dy - outline.getBounds().bottom).abs(),
        lessThan(3.0),
        reason: '$shape/$tailStyle control tip must match actual rendered tip',
      );
    }

    // P2-11: tailWidth 1.0009 (native) vs 1.0011 (custom geometry) never poison cache.
    debugClearBubbleGeometryCache();
    const bNative = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'a'),
      x: 0,
      y: 0,
      width: 300,
      height: 300,
      shape: BubbleShape.gloom,
      tailStyle: TailStyle.sharp,
      tailWidth: 1.0009,
    );
    const bCustom = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'a'),
      x: 0,
      y: 0,
      width: 300,
      height: 300,
      shape: BubbleShape.gloom,
      tailStyle: TailStyle.sharp,
      tailWidth: 1.0011,
    );
    final ctrlNativeFirst = bubbleTailControlGeometry(const Rect.fromLTWH(0, 0, 300, 300), bNative);
    final ctrlCustomSecond = bubbleTailControlGeometry(const Rect.fromLTWH(0, 0, 300, 300), bCustom);
    expect(ctrlNativeFirst.usesCustomGeometry, isFalse);
    expect(ctrlCustomSecond.usesCustomGeometry, isTrue);

    // P2-12: 1600x80 high-eccentricity ellipse at 4° & tailWidth 2.4 stays strictly inside ellipse.
    final eccentric = BubblePlacement(
      caption: const CaptionLine(speaker: '', text: '超扁'),
      x: 0,
      y: 0,
      width: 1600,
      height: 80,
      shape: BubbleShape.ellipse,
      tailBaseAngle: 4.0 * math.pi / 180.0,
      tailWidth: 2.4,
    );
    final eccCtrl = bubbleTailControlGeometry(const Rect.fromLTWH(0, 0, 1600, 80), eccentric);
    double ellipseNorm(Offset p) {
      final dx = (p.dx - 800.0) / 800.0;
      final dy = (p.dy - 40.0) / 40.0;
      return dx * dx + dy * dy;
    }
    expect(ellipseNorm(eccCtrl.baseCenter), lessThan(1.0));
    expect(ellipseNorm(eccCtrl.baseStart), lessThan(1.0));
    expect(ellipseNorm(eccCtrl.baseEnd), lessThan(1.0));

    // P2-14: Image tail anchor pixel validation matches canvas threshold.
    expect(
      imageTailAnchorPixelDistance(
        imageWidth: 32,
        imageHeight: 32,
        rootX: 0.45,
        rootY: 0.50,
        tipX: 0.55,
        tipY: 0.50,
      ),
      lessThan(kMinImageTailAnchorPixels),
    );

    // P2-15: Explicit tailBend = 0.0 overrides custom bubble's defaultTailBend = 0.6.
    final comboStyle = CustomBubbleStyle(
      id: 'cb-bend-06',
      name: '弯尾组合',
      bytes: Uint8List.fromList(png1x1),
      imageWidth: 64,
      imageHeight: 64,
      supportsTail: true,
      defaultTailBend: 0.6,
      createdAt: DateTime.utc(2026),
    );
    const inheritedBubble = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '继承'),
      x: 0,
      y: 0,
      width: 200,
      height: 120,
      shape: BubbleShape.custom,
      customBubbleStyleId: 'cb-bend-06',
      tailStyle: TailStyle.auto,
    );
    expect(effectiveTailBendFor(inheritedBubble, customStyle: comboStyle), closeTo(0.6, 0.001));
    final zeroedBubble = inheritedBubble.copyWith(tailBend: 0.0, hasExplicitTailBend: true);
    expect(effectiveTailBendFor(zeroedBubble, customStyle: comboStyle), closeTo(0.0, 0.001));

    // P2-18: 800x480 double-line burst renders without throwing or self-crossing artifacts.
    final burstRec = ui.PictureRecorder();
    paintBubbleFrameRecipe(
      Canvas(burstRec),
      const Rect.fromLTWH(0, 0, 800, 480),
      const BubbleFrameRecipe(
        baseShape: BubbleFrameBaseShape.burst,
        strokeStyle: BubbleFrameStrokeStyle.doubleLine,
        strokeWidth: 4,
        detailAmplitude: 0.18,
        shadowBlur: 0,
      ),
    );
    final burstPic = burstRec.endRecording();
    burstPic.dispose();

    // P2-19: Colored anti-aliased edge (255, 127, 127) between white bg and red fg
    // unmixes to clean translucent red (no opaque pink halo!).
    const imgW = 16;
    const imgH = 16;
    final raw = Uint8List(imgW * imgH * 4);
    for (var y = 0; y < imgH; y++) {
      for (var x = 0; x < imgW; x++) {
        final idx = (y * imgW + x) * 4;
        if (x >= 5 && x <= 10 && y >= 5 && y <= 10) {
          // Solid red interior (255, 0, 0, 255)
          raw[idx] = 255;
          raw[idx + 1] = 0;
          raw[idx + 2] = 0;
          raw[idx + 3] = 255;
        } else if (x >= 4 && x <= 11 && y >= 4 && y <= 11) {
          // 50% anti-aliased red over white -> (255, 127, 127, 255)
          raw[idx] = 255;
          raw[idx + 1] = 127;
          raw[idx + 2] = 127;
          raw[idx + 3] = 255;
        } else {
          // White background
          raw[idx] = 255;
          raw[idx + 1] = 255;
          raw[idx + 2] = 255;
          raw[idx + 3] = 255;
        }
      }
    }
    final immBuf = await ui.ImmutableBuffer.fromUint8List(raw);
    final desc = ui.ImageDescriptor.raw(
      immBuf,
      width: imgW,
      height: imgH,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await desc.instantiateCodec();
    final redFrame = await codec.getNextFrame();
    immBuf.dispose();
    desc.dispose();
    codec.dispose();
    addTearDown(redFrame.image.dispose);

    final processed = await processImportedBubbleImage(
      redFrame.image,
      removeBackground: true,
      trimTransparent: false,
      computeBubbleMetrics: false,
    );
    expect(processed.backgroundRemoved, isTrue);
    final outCodec = await ui.instantiateImageCodec(processed.pngBytes);
    final outFrame = await outCodec.getNextFrame();
    outCodec.dispose();
    addTearDown(outFrame.image.dispose);
    final outRgba = (await outFrame.image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    // Check edge pixel (4, 7): previously stayed opaque (255, 127, 127, 255)!
    final edgeIdx = (7 * imgW + 4) * 4;
    final edgeR = outRgba.getUint8(edgeIdx);
    final edgeG = outRgba.getUint8(edgeIdx + 1);
    final edgeB = outRgba.getUint8(edgeIdx + 2);
    final edgeA = outRgba.getUint8(edgeIdx + 3);
    expect(edgeA, lessThan(170), reason: '50% AA red edge must become translucent, not stay opaque pink');
    expect(edgeA, greaterThan(80));
    expect(edgeG, lessThan(20), reason: 'de-haloed red edge must not carry white/pink green spill');
    expect(edgeB, lessThan(20), reason: 'de-haloed red edge must not carry white/pink blue spill');
    expect(edgeR, greaterThan(edgeG + 60));

    // P3-05: Banning 旁白框 in AiBubblePolicy removes contradictory narration corner rule
    // while keeping character font consistency; ja/ko standalone prompts include @字体.
    final rawZhGuide = File('AI字幕脚本生成指南.md').readAsStringSync();
    const noNarrationPolicy = AiBubblePolicy(
      allowedBuiltinShapeNames: ['ellipse', 'thought'],
      enforceStrict: true,
    );
    final syncedGuide = noNarrationPolicy.applyToAiScriptGuide(rawZhGuide, const []);
    final v3SectionEnd = syncedGuide.indexOf('## 独立兼容');
    expect(v3SectionEnd, greaterThan(0));
    final v3Section = syncedGuide.substring(0, v3SectionEnd);
    expect(v3Section, contains('【禁止使用的气泡】'));
    expect(v3Section, contains('旁白框'));
    expect(v3Section, isNot(contains('旁白框默认紧靠画面四个角落')));
    expect(v3Section, contains('【角色字体一致铁律】'));

    final jaGuide = File('guides/ai_guide_ja.md').readAsStringSync();
    final koGuide = File('guides/ai_guide_ko.md').readAsStringSync();
    expect(jaGuide, contains('【フォントと文字色】'));
    expect(koGuide, contains('[글꼴과 글자 색상]'));
  });
}

Uint8List _buildMinimalBogusOtf() {
  return _buildSfntContainer(
    sfntVersion: 0x4f54544f, // 'OTTO'
    tables: {
      'head': _minimalHeadTable(locaFormat: 0),
      'hhea': _minimalHheaTable(numHMetrics: 2),
      'hmtx': Uint8List(8),
      'maxp': _minimalMaxpTable(numGlyphs: 2),
      'name': _minimalNameTable('BogusOTF'),
      'cmap': _minimalCmapFormat4Table(0x4e00, 1),
      'CFF ': Uint8List.fromList([1, 0, 4, 1, 0, 0]), // Empty Name INDEX -> invalid!
    },
  );
}

Uint8List _buildMinimalCompositeEmptyTtf(int rune) {
  // gid 0: .notdef (empty), gid 1: empty simple glyph (len 0),
  // gid 2: composite glyph referencing gid 1!
  final glyf = BytesBuilder();
  final offsets = <int>[0, 0, 0]; // gid 0 len=0, gid 1 len=0
  final comp = ByteData(14)
    ..setInt16(0, -1) // numberOfContours = -1 (composite)
    ..setUint16(10, 0x0002) // flags: ARGS_ARE_XY_VALUES (byte args, no more)
    ..setUint16(12, 1); // component glyphIndex = 1 (empty!)
  glyf.add(comp.buffer.asUint8List());
  offsets.add(14);
  final loca = ByteData(offsets.length * 4);
  for (var i = 0; i < offsets.length; i++) {
    loca.setUint32(i * 4, offsets[i]);
  }
  return _buildSfntContainer(
    sfntVersion: 0x00010000,
    tables: {
      'head': _minimalHeadTable(locaFormat: 1),
      'hhea': _minimalHheaTable(numHMetrics: 3),
      'hmtx': Uint8List(12),
      'maxp': _minimalMaxpTable(numGlyphs: 3),
      'name': _minimalNameTable('CompEmpty'),
      'cmap': _minimalCmapFormat4Table(rune, 2),
      'loca': loca.buffer.asUint8List(),
      'glyf': glyf.toBytes(),
    },
  );
}

Uint8List _buildMinimalStaticTtfWithFamily(String family, int rune) {
  // Simple 1-contour non-empty square glyph at gid 1.
  final g = _encodeSimpleSquareGlyph(0, 0, 600, 600, clockwise: true);
  final loca = ByteData(12)
    ..setUint32(0, 0)
    ..setUint32(4, 0)
    ..setUint32(8, g.length);
  return _buildSfntContainer(
    sfntVersion: 0x00010000,
    tables: {
      'head': _minimalHeadTable(locaFormat: 1),
      'hhea': _minimalHheaTable(numHMetrics: 2),
      'hmtx': Uint8List(8),
      'maxp': _minimalMaxpTable(numGlyphs: 2),
      'name': _minimalNameTable(family),
      'cmap': _minimalCmapFormat4Table(rune, 1),
      'loca': loca.buffer.asUint8List(),
      'glyf': g,
    },
  );
}

Uint8List _buildMinimalInvertedHoleTtf(int rune) {
  // Two concentric CW squares at gid 1 (same winding sign -> inverted-hole black block).
  final g = _encodeTwoSquareGlyph(
    0, 0, 800, 800,
    150, 150, 650, 650,
  );
  final loca = ByteData(12)
    ..setUint32(0, 0)
    ..setUint32(4, 0)
    ..setUint32(8, g.length);
  return _buildSfntContainer(
    sfntVersion: 0x00010000,
    tables: {
      'head': _minimalHeadTable(locaFormat: 1),
      'hhea': _minimalHheaTable(numHMetrics: 2),
      'hmtx': Uint8List(8),
      'maxp': _minimalMaxpTable(numGlyphs: 2),
      'name': _minimalNameTable('InvertedHolePUA'),
      'cmap': _minimalCmapFormat12Table(rune, 1),
      'loca': loca.buffer.asUint8List(),
      'glyf': g,
    },
  );
}

Uint8List _encodeSimpleSquareGlyph(
  int x0,
  int y0,
  int x1,
  int y1, {
  required bool clockwise,
}) {
  final pts = clockwise
      ? [(x0, y0), (x0, y1), (x1, y1), (x1, y0)]
      : [(x0, y0), (x1, y0), (x1, y1), (x0, y1)];
  final out = BytesBuilder();
  final hdr = ByteData(14)
    ..setInt16(0, 1) // 1 contour
    ..setInt16(2, x0)
    ..setInt16(4, y0)
    ..setInt16(6, x1)
    ..setInt16(8, y1)
    ..setUint16(10, 3) // endPt[0] = 3
    ..setUint16(12, 0); // instructionLength = 0
  out.add(hdr.buffer.asUint8List());
  out.add(Uint8List.fromList([1, 1, 1, 1])); // on-curve, 16-bit deltas
  final xBuf = ByteData(8);
  final yBuf = ByteData(8);
  var px = 0;
  var py = 0;
  for (var i = 0; i < 4; i++) {
    xBuf.setInt16(i * 2, pts[i].$1 - px);
    yBuf.setInt16(i * 2, pts[i].$2 - py);
    px = pts[i].$1;
    py = pts[i].$2;
  }
  out.add(xBuf.buffer.asUint8List());
  out.add(yBuf.buffer.asUint8List());
  return out.toBytes();
}

Uint8List _encodeTwoSquareGlyph(
  int ax0,
  int ay0,
  int ax1,
  int ay1,
  int bx0,
  int by0,
  int bx1,
  int by1,
) {
  final pts = [
    (ax0, ay0), (ax0, ay1), (ax1, ay1), (ax1, ay0),
    (bx0, by0), (bx0, by1), (bx1, by1), (bx1, by0),
  ];
  final out = BytesBuilder();
  final hdr = ByteData(16)
    ..setInt16(0, 2) // 2 contours
    ..setInt16(2, ax0)
    ..setInt16(4, ay0)
    ..setInt16(6, ax1)
    ..setInt16(8, ay1)
    ..setUint16(10, 3)
    ..setUint16(12, 7)
    ..setUint16(14, 0);
  out.add(hdr.buffer.asUint8List());
  out.add(Uint8List.fromList(List.filled(8, 1)));
  final xBuf = ByteData(16);
  final yBuf = ByteData(16);
  var px = 0;
  var py = 0;
  for (var i = 0; i < 8; i++) {
    xBuf.setInt16(i * 2, pts[i].$1 - px);
    yBuf.setInt16(i * 2, pts[i].$2 - py);
    px = pts[i].$1;
    py = pts[i].$2;
  }
  out.add(xBuf.buffer.asUint8List());
  out.add(yBuf.buffer.asUint8List());
  return out.toBytes();
}

Uint8List _minimalHeadTable({required int locaFormat}) {
  final b = ByteData(54)
    ..setUint32(12, 0x5f0f3cf5)
    ..setUint16(18, 1000)
    ..setInt16(50, locaFormat);
  return b.buffer.asUint8List();
}

Uint8List _minimalHheaTable({required int numHMetrics}) {
  final b = ByteData(36)..setUint16(34, numHMetrics);
  return b.buffer.asUint8List();
}

Uint8List _minimalMaxpTable({required int numGlyphs}) {
  final b = ByteData(6)
    ..setUint32(0, 0x00010000)
    ..setUint16(4, numGlyphs);
  return b.buffer.asUint8List();
}

Uint8List _minimalNameTable(String family) {
  final strBytes = latin1.encode(family);
  final b = ByteData(6 + 12 + strBytes.length)
    ..setUint16(0, 0)
    ..setUint16(2, 1)
    ..setUint16(4, 18)
    ..setUint16(6, 1) // platform Mac
    ..setUint16(8, 0)
    ..setUint16(10, 0)
    ..setUint16(12, 1) // nameID = 1 (Family)
    ..setUint16(14, strBytes.length)
    ..setUint16(16, 0);
  final out = b.buffer.asUint8List();
  out.setRange(18, 18 + strBytes.length, strBytes);
  return out;
}

Uint8List _minimalCmapFormat4Table(int rune, int gid) {
  // Format 4 subtable with 2 segments: [rune..rune] -> gid, and 0xFFFF sentinel.
  final sub = ByteData(32)
    ..setUint16(0, 4)
    ..setUint16(2, 32)
    ..setUint16(4, 0)
    ..setUint16(6, 4) // segCountX2 = 4 (2 segments)
    ..setUint16(14, rune) // endCode[0]
    ..setUint16(16, 0xffff) // endCode[1]
    ..setUint16(18, 0) // reservedPad
    ..setUint16(20, rune) // startCode[0]
    ..setUint16(22, 0xffff) // startCode[1]
    ..setInt16(24, (gid - rune) & 0xffff) // idDelta[0]
    ..setInt16(26, 1) // idDelta[1]
    ..setUint16(28, 0) // idRangeOffset[0]
    ..setUint16(30, 0); // idRangeOffset[1]
  final out = BytesBuilder();
  final hdr = ByteData(12)
    ..setUint16(0, 0)
    ..setUint16(2, 1)
    ..setUint16(4, 3) // platform Windows
    ..setUint16(6, 1) // Unicode BMP
    ..setUint32(8, 12);
  out.add(hdr.buffer.asUint8List());
  out.add(sub.buffer.asUint8List());
  return out.toBytes();
}

Uint8List _minimalCmapFormat12Table(int rune, int gid) {
  final sub = ByteData(28)
    ..setUint16(0, 12)
    ..setUint32(4, 28)
    ..setUint32(12, 1) // numGroups = 1
    ..setUint32(16, rune)
    ..setUint32(20, rune)
    ..setUint32(24, gid);
  final out = BytesBuilder();
  final hdr = ByteData(12)
    ..setUint16(0, 0)
    ..setUint16(2, 1)
    ..setUint16(4, 3)
    ..setUint16(6, 10) // Unicode full repertoire
    ..setUint32(8, 12);
  out.add(hdr.buffer.asUint8List());
  out.add(sub.buffer.asUint8List());
  return out.toBytes();
}

Uint8List _buildSfntContainer({
  required int sfntVersion,
  required Map<String, Uint8List> tables,
}) {
  final keys = tables.keys.toList()..sort();
  final dirLen = 12 + keys.length * 16;
  var offset = dirLen;
  final dir = ByteData(dirLen)
    ..setUint32(0, sfntVersion)
    ..setUint16(4, keys.length);
  final body = BytesBuilder();
  for (var i = 0; i < keys.length; i++) {
    final tag = keys[i];
    final data = tables[tag]!;
    final at = 12 + i * 16;
    for (var c = 0; c < 4; c++) {
      dir.setUint8(at + c, tag.codeUnitAt(c));
    }
    dir.setUint32(at + 8, offset);
    dir.setUint32(at + 12, data.length);
    body.add(data);
    final pad = (4 - (data.length % 4)) % 4;
    if (pad > 0) body.add(Uint8List(pad));
    offset += data.length + pad;
  }
  final out = BytesBuilder()
    ..add(dir.buffer.asUint8List())
    ..add(body.toBytes());
  return out.toBytes();
}

class _MemoryFontLibraryStorage extends FontLibraryStorage {
  Map<String, dynamic>? _snapshot;

  @override
  Future<Map<String, dynamic>?> read() async => _snapshot;

  @override
  Future<void> write(Map<String, dynamic> snapshot) async {
    _snapshot = snapshot;
  }
}

class _FileAssetBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    final bytes = File(key).readAsBytesSync();
    return ByteData.sublistView(bytes);
  }
}
