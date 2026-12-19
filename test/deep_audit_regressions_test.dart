import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bubble_caption_studio/src/ai_bubble_policy.dart';
import 'package:bubble_caption_studio/src/ai_bubble_policy_dialog.dart';
import 'package:bubble_caption_studio/src/bcs_script_exporter.dart';
import 'package:bubble_caption_studio/src/bubble_painter.dart';
import 'package:bubble_caption_studio/src/custom_bubble_library.dart';
import 'package:bubble_caption_studio/src/custom_bubble_library_io.dart'
    as bubble_io;
import 'package:bubble_caption_studio/src/custom_tail_library.dart';
import 'package:bubble_caption_studio/src/custom_tail_library_io.dart'
    as tail_io;
import 'package:bubble_caption_studio/src/exporter.dart';
import 'package:bubble_caption_studio/src/file_gateway.dart';
import 'package:bubble_caption_studio/src/layout_engine.dart';
import 'package:bubble_caption_studio/src/mcp_bridge.dart';
import 'package:bubble_caption_studio/src/models.dart';
import 'package:bubble_caption_studio/src/page_collection.dart';
import 'package:bubble_caption_studio/src/project_codec.dart';
import 'package:bubble_caption_studio/src/project_document.dart';
import 'package:bubble_caption_studio/src/project_store.dart'
    show projectVersionIdForBytes;
import 'package:bubble_caption_studio/src/project_store_io.dart' as store_io;
import 'package:bubble_caption_studio/src/revision_save_queue.dart';
import 'package:bubble_caption_studio/src/script_parser.dart';
import 'package:bubble_caption_studio/src/app_settings.dart';
import 'package:bubble_caption_studio/src/export_naming.dart';
import 'package:bubble_caption_studio/src/script_merge.dart';
import 'package:bubble_caption_studio/src/settings_dialog.dart';
import 'package:bubble_caption_studio/src/sticker_library.dart';
import 'package:bubble_caption_studio/src/sticker_library_io.dart'
    as sticker_io;
import 'package:bubble_caption_studio/src/text_context_menu.dart';
import 'package:bubble_caption_studio/src/text_layout_service.dart';
import 'package:bubble_caption_studio/src/workspace_screen.dart';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestAppPaths extends PathProviderPlatform {
  _TestAppPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

Future<void> _r13RemoteSaveEdits(String supportPath, String pid, String name, Uint8List bytes) =>
    Isolate.run(() async {
      PathProviderPlatform.instance = _TestAppPaths(supportPath);
      await store_io.saveLocalProjectEdits(pid, name, bytes);
    });

Future<void> _r13RemoteDelete(String supportPath, String pid) =>
    Isolate.run(() async {
      PathProviderPlatform.instance = _TestAppPaths(supportPath);
      await store_io.deleteLocalProject(pid);
    });

Future<void> _r14RemoteRecreateProject(
  String supportPath,
  String pid,
  String pageId,
  Uint8List imgBytes,
  String name,
  Uint8List manifestBytes,
  Uint8List editsBytes,
) =>
    Isolate.run(() async {
      PathProviderPlatform.instance = _TestAppPaths(supportPath);
      await store_io.deleteLocalProject(pid);
      await store_io.saveLocalProjectImage(pid, pageId, imgBytes);
      await store_io.saveLocalProjectManifest(pid, name, manifestBytes, revision: 1);
      await store_io.saveLocalProjectEdits(pid, name, editsBytes);
    });

Future<void> _r13RemoteSavePacked(String supportPath, String pid, String name, Uint8List bytes, int rev) =>
    Isolate.run(() async {
      PathProviderPlatform.instance = _TestAppPaths(supportPath);
      await store_io.saveLocalProject(pid, name, bytes, revision: rev);
    });

Future<int?> _r13RemoteInspectMax(String supportPath, String pid) =>
    Isolate.run(() async {
      PathProviderPlatform.instance = _TestAppPaths(supportPath);
      return store_io.inspectLocalProjectMaxPersistedRevision(pid);
    });

Future<int> _r11CrossIsolateWriteEdits(String supportPath, String projectId, int rev) {
  return Isolate.run(() async {
    PathProviderPlatform.instance = _TestAppPaths(supportPath);
    final payload = Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': rev,
      'pages': const [
        {'pageId': 'p1', 'captions': [], 'placements': [], 'placedImages': []},
      ],
    })));
    await store_io.saveLocalProjectEdits(projectId, 'writer-$rev', payload);
    final loaded = await store_io.loadLocalProjectEdits(projectId);
    return (jsonDecode(utf8.decode(loaded!)) as Map<String, dynamic>)['revision'] as int;
  });
}

class _R11ObserveTmpFile implements File {
  _R11ObserveTmpFile(this._inner, this._beforeRename);
  final File _inner;
  final Future<void> Function() _beforeRename;

  @override
  String get path => _inner.path;
  @override
  Directory get parent => _inner.parent;
  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) =>
      _inner.writeAsBytes(bytes, mode: mode, flush: flush);
  @override
  Future<File> rename(String newPath) async {
    await _beforeRename();
    return _inner.rename(newPath);
  }
  @override
  Future<bool> exists() => _inner.exists();
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _inner.delete(recursive: recursive);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<String> _r12CrossIsolateCreate(String supportPath, String label) =>
    Isolate.run(() async {
      PathProviderPlatform.instance = _TestAppPaths(supportPath);
      return (await store_io.createLocalProject(label)).id;
    });

Future<void> _r12CrossIsolateSavePacked(
  String supportPath,
  String projectId,
  int rev,
) =>
    Isolate.run(() async {
      PathProviderPlatform.instance = _TestAppPaths(supportPath);
      final payload = Uint8List.fromList(utf8.encode(jsonEncode({
        'format': 'bubble-caption-studio',
        'schemaVersion': 3,
        'allowEmptyPages': true,
        'pages': const [],
        'revision': rev,
        'script': 'rev $rev',
      })));
      await store_io.saveLocalProject(projectId, 'book', payload, revision: rev);
    });

Future<String> _r12CrossIsolateEditReturn(
  String supportPath,
  String projectId,
  int rev,
) =>
    Isolate.run(() async {
      PathProviderPlatform.instance = _TestAppPaths(supportPath);
      try {
        final payload = Uint8List.fromList(utf8.encode(jsonEncode({
          'format': 'bubble-caption-studio-edits',
          'schemaVersion': 3,
          'revision': rev,
          'pages': const [
            {'pageId': 'p1', 'captions': [], 'placements': [], 'placedImages': []},
          ],
        })));
        await store_io.saveLocalProjectEdits(projectId, 'edit-$rev', payload);
        return 'ok';
      } catch (e) {
        return e.toString();
      }
    });

class _R12TempProjectPicker extends FilePicker {
  _R12TempProjectPicker(this.bytes);
  final Uint8List bytes;
  bool fired = false;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    fired = true;
    return FilePickerResult([
      PlatformFile(name: 'copy.bcs.json', size: bytes.length, bytes: bytes),
    ]);
  }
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
    // Verify image remains undisposed even after pumping a real post-frame callback.
    SchedulerBinding.instance.handleBeginFrame(Duration.zero);
    SchedulerBinding.instance.handleDrawFrame();
    await Future<void>.delayed(Duration.zero);
    expect(installedImg.debugDisposed, isFalse);

    // D23 & R03: importShareBundleAtomic holds Tail->Bubble lock order, preserves
    // unrelated tails on rollback, and propagates rollback failure instead of swallowing it.
    final userTail = CustomTailStyle(
      id: 'ct-user-keep',
      name: '人工已有尾巴',
      kind: CustomTailKind.vector,
    );
    await tailLib.upsert(userTail);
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
    expect(tailLib.styleFor('ct-user-keep')?.name, '人工已有尾巴');

    // R03 rollback failure propagation: if compensating tail write fails, error mentions rollback.
    var tailWrites = 0;
    tailLib.debugSaveOverride = (_) async {
      tailWrites++;
      if (tailWrites >= 2) throw StateError('tail rollback disk error');
    };
    await expectLater(
      bubbleLib.importShareBundleAtomic(
        CustomBubbleImportResult(
          styles: [newBubble],
          bundledTails: [newTail],
        ),
      ),
      throwsA(
        predicate<Object>(
          (e) => e.toString().contains('回滚配套尾巴失败'),
        ),
      ),
    );
    tailLib.debugSaveOverride = null;
    bubbleLib.debugSaveOverride = null;
  });

  test('R07/R08/R09: remapped sticker IDs stay unpersisted, colliding normalized keys remap cleanly, and malformed/empty edit stickers reject without wiping manifest',
      () async {
    final pageImg = await _makeSolidImage(100, 100);
    final stickerA = await _makeSolidImage(16, 16, color: const Color(0xffff0000));
    final stickerB = await _makeSolidImage(16, 16, color: const Color(0xff0000ff));
    addTearDown(() {
      pageImg.image.dispose();
      stickerA.image.dispose();
      stickerB.image.dispose();
    });

    // R07 & R08: s甲 and s乙 both normalize to storage key "s_"; decode must remap
    // the second sticker and flag it in unpersistedPlacedImageIds.
    final rawProject = utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio',
      'schemaVersion': 3,
      'revision': 1,
      'script': '',
      'pages': [
        {
          'pageId': 'p1',
          'name': 'p1.png',
          'originalWidth': 100,
          'originalHeight': 100,
          'sourceImage': base64Encode(pageImg.bytes),
          'captions': [],
          'placements': [],
          'placedImages': [
            {
              'id': 's甲',
              'name': 'A',
              'bytes': base64Encode(stickerA.bytes),
              'x': 10,
              'y': 10,
              'width': 16,
              'height': 16,
            },
            {
              'id': 's乙',
              'name': 'B',
              'bytes': base64Encode(stickerB.bytes),
              'x': 30,
              'y': 30,
              'width': 16,
              'height': 16,
            },
          ],
        },
      ],
    }));
    final decoded = await decodeProject(Uint8List.fromList(rawProject));
    addTearDown(() {
      for (final p in decoded.pages) {
        p.dispose();
      }
    });
    expect(decoded.pages.single.placedImages.length, 2);
    final id0 = decoded.pages.single.placedImages[0].id;
    final id1 = decoded.pages.single.placedImages[1].id;
    expect(normalizeAssetStorageKey(id0), isNot(normalizeAssetStorageKey(id1)));
    expect(decoded.unpersistedPlacedImageIds, contains(id1));

    // R09: placedImages:[null] and empty id:"" must throw FormatException without disposing live manifest stickers.
    final nullEdit = utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': 2,
      'script': '',
      'pages': [
        {
          'pageId': 'p1',
          'captions': [],
          'placements': [],
          'placedImages': [null],
        },
      ],
    }));
    await expectLater(
      applyProjectEdits(Uint8List.fromList(nullEdit), decoded.pages),
      throwsFormatException,
    );
    expect(decoded.pages.single.placedImages.length, 2);
    expect(decoded.pages.single.placedImages[0].image.debugDisposed, isFalse);

    final emptyIdEdit = utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': 2,
      'script': '',
      'pages': [
        {
          'pageId': 'p1',
          'captions': [],
          'placements': [],
          'placedImages': [
            {'id': '', 'name': 'empty', 'bytes': base64Encode(stickerA.bytes), 'x': 0, 'y': 0, 'width': 16, 'height': 16},
          ],
        },
      ],
    }));
    await expectLater(
      applyProjectEdits(Uint8List.fromList(emptyIdEdit), decoded.pages),
      throwsFormatException,
    );
  });

  test('R12 & R28: concurrent same-ID add throws conflict; duplicate @矩形 and empty trailing @矩形= emit blocking errors',
      () {
    // R12
    const concurrentOld = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'MCP 新增', bubbleId: 'b-new'),
      x: 10,
      y: 10,
      width: 120,
      height: 80,
    );
    const draftNew = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '草稿新增', bubbleId: 'b-new'),
      x: 20,
      y: 20,
      width: 120,
      height: 80,
    );
    expect(
      () => mergeScriptPlacements([concurrentOld], [draftNew], const []),
      throwsFormatException,
    );

    // R28 duplicate @矩形 masking invalid first @矩形=
    final dupRectParsed = parseCaptionScript('''
@格式=BCS顺序字幕脚本
@版本=3
@坐标单位=px

[图片 1]
@原图尺寸=800x600
@气泡ID=b1
@矩形=
@矩形=10,10,100,80
@正文行数=1
你好
''');
    expect(dupRectParsed.errors, isNotEmpty);

    // R28 trailing empty block with @矩形=
    final emptyBlockRect = parseCaptionScript('''
@格式=BCS顺序字幕脚本
@版本=3
@坐标单位=px

[图片 1]
@原图尺寸=800x600
@气泡ID=b1
@矩形=
''');
    expect(emptyBlockRect.errors, isNotEmpty);
  });

  test('R18/R19/R20: mergeThreeWay transforms user bound sticker on host revert, preserves surviving font bytes, and detects linked styleId split',
      () async {
    final img = await _makeSolidImage(400, 400);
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
          originalWidth: 400,
          originalHeight: 400,
        )
          ..placements = bubbles
          ..captions = bubbles.map((b) => b.caption).toList()
          ..placedImages = stickers;

    ProjectDocument docOf(
      List<ImagePage> pages, {
      Map<String, Uint8List> fonts = const {},
    }) {
      final doc = ProjectDocument.capture(
        pages,
        pool,
        revision: 1,
        script: '',
        selectedPage: 0,
        selectedBubble: 0,
        fonts: fonts,
      );
      for (final p in pages) {
        p.dispose();
      }
      return doc;
    }

    // R18: AI moved bubble from left (20,20) to right (220,20); user added bound
    // sticker at (240,40); reverting AI moves bubble back to (20,20) AND moves sticker to (40,40).
    const bLeft = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'A', bubbleId: 'b1'),
      x: 20,
      y: 20,
      width: 100,
      height: 80,
    );
    final bRight = bLeft.copyWith(x: 220);
    final userSticker = PlacedImage(
      id: 'st-user',
      name: 's',
      bytes: stickerImg.bytes,
      image: stickerImg.image.clone(),
      x: 240,
      y: 40,
      width: 20,
      height: 20,
      bubbleId: 'b1',
    );
    final beforeMove = docOf([makePage('p1', [bLeft])]);
    final afterMove = docOf([makePage('p1', [bRight])]);
    final currentWithSticker = docOf([
      makePage('p1', [bRight], stickers: [userSticker]),
    ]);
    final mergedMove = ProjectDocument.mergeThreeWay(
      base: afterMove,
      target: beforeMove,
      current: currentWithSticker,
    );
    expect(mergedMove.hasConflict, isFalse);
    final movedSticker = mergedMove.document!.pages.single.images.single;
    expect(movedSticker.bubbleId, 'b1');
    expect(movedSticker.x, closeTo(40, 0.01));
    expect(movedSticker.y, closeTo(40, 0.01));

    // R19: AI imported custom font F and applied to b1; user duplicated b1 -> b2;
    // reverting AI keeps b2 AND keeps F's bytes in merged.fonts!
    final fontBytes = Uint8List.fromList([1, 2, 3, 4]);
    const bOldFont = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'A', bubbleId: 'b1'),
      x: 10,
      y: 10,
      width: 100,
      height: 80,
      fontFamily: 'Noto Sans SC',
    );
    final bNewFont = bOldFont.copyWith(fontFamily: 'CustomFontF');
    final bUserDup = bNewFont.copyWith(
      caption: const CaptionLine(speaker: '', text: 'A', bubbleId: 'b2'),
      x: 150,
    );
    final beforeFont = docOf([makePage('p1', [bOldFont])]);
    final afterFont = docOf(
      [makePage('p1', [bNewFont])],
      fonts: {'CustomFontF': fontBytes},
    );
    final currDup = docOf(
      [makePage('p1', [bNewFont, bUserDup])],
      fonts: {'CustomFontF': fontBytes},
    );
    final mergedFont = ProjectDocument.mergeThreeWay(
      base: afterFont,
      target: beforeFont,
      current: currDup,
    );
    expect(mergedFont.hasConflict, isFalse);
    expect(mergedFont.document!.fonts.containsKey('CustomFontF'), isTrue);

    // R20: AI detached b1 from linked style s1 and changed color; user changed b2
    // under s1 to blue; reverting AI would recreate two contradictory definitions of s1 -> conflict!
    const bS1Black = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '1', bubbleId: 'b1'),
      x: 10,
      y: 10,
      width: 100,
      height: 80,
      styleId: 's1',
      fontColorValue: 0xff000000,
    );
    const bS2Black = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '2', bubbleId: 'b2'),
      x: 10,
      y: 120,
      width: 100,
      height: 80,
      styleId: 's1',
      fontColorValue: 0xff000000,
    );
    final bS1AiRed = bS1Black.copyWith(styleId: null, fontColorValue: 0xffff0000);
    final bS2UserBlue = bS2Black.copyWith(fontColorValue: 0xff0000ff);
    final resStyleConflict = ProjectDocument.mergeThreeWay(
      base: docOf([makePage('p1', [bS1AiRed, bS2Black])]),
      target: docOf([makePage('p1', [bS1Black, bS2Black])]),
      current: docOf([makePage('p1', [bS1AiRed, bS2UserBlue])]),
    );
    expect(resStyleConflict.hasConflict, isTrue);
    expect(resStyleConflict.conflicts.join('\n'), contains('关联文字样式「s1」'));
  });

  test('R21 & R22 & R02: reverting global style restores embedded image cache; FrozenCustomStyleSnapshot insulates export; scoped AI revert preserves concurrent user additions',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await Directory.systemTemp.createTemp('bcs_r21_r22_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    addTearDown(() async {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      tailLib.debugClear();
      await McpBridgeController.instance.clearActivities();
      PathProviderPlatform.instance = originalProvider;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    bubbleLib.debugReset();
    tailLib.debugClear();

    final redPng = (await _makeSolidImage(32, 32, color: const Color(0xffff0000))).bytes;
    final bluePng = (await _makeSolidImage(48, 32, color: const Color(0xff0000ff))).bytes;

    // R21: Embedded style is 32x32 red; global override is 48x32 blue; removing
    // global override must immediately serve 32x32 red embedded image (not stale 48x32 blue).
    final embeddedRed = CustomBubbleStyle(
      id: 'cb-x',
      name: '内嵌红',
      bytes: redPng,
      imageWidth: 32,
      imageHeight: 32,
      createdAt: DateTime.utc(2026),
    );
    final globalBlue = CustomBubbleStyle(
      id: 'cb-x',
      name: '全局蓝',
      bytes: bluePng,
      imageWidth: 48,
      imageHeight: 32,
      createdAt: DateTime.utc(2026),
    );
    await bubbleLib.registerEmbeddedStyles([embeddedRed]);
    expect(bubbleLib.imageFor('cb-x')?.width, 32);
    await bubbleLib.upsert(globalBlue);
    expect(bubbleLib.imageFor('cb-x')?.width, 48);

    // R22: Capture frozen export snapshot while globalBlue (48x32) is active,
    // then revert global library -> frozen snapshot still renders 48x32!
    final bgImg = await _makeSolidImage(100, 100);
    final page = ImagePage(
      pageId: 'p1',
      name: 'p1.png',
      bytes: bgImg.bytes,
      image: bgImg.image,
      originalWidth: 100,
      originalHeight: 100,
    )..placements = [
        const BubblePlacement(
          caption: CaptionLine(speaker: '', text: 'Hi', bubbleId: 'b1'),
          x: 10,
          y: 10,
          width: 60,
          height: 40,
          shape: BubbleShape.custom,
          customBubbleStyleId: 'cb-x',
        ),
      ];
    final frozen = await FrozenCustomStyleSnapshot.capture([page]);
    addTearDown(() {
      frozen.dispose();
      page.dispose();
    });

    await bubbleLib.replaceAll(const []);
    // Live library must now serve embedded 32x32 red (R21)!
    expect(bubbleLib.styleFor('cb-x')?.name, '内嵌红');
    expect(bubbleLib.imageFor('cb-x')?.width, 32);
    // Frozen snapshot must still resolve 48x32 blue (R22)!
    frozen.run(() {
      expect(bubbleLib.styleFor('cb-x')?.name, '全局蓝');
      expect(bubbleLib.imageFor('cb-x')?.width, 48);
    });

    // R02: MCP creates tail A while user concurrently adds tail C; reverting AI
    // tail A must remove ONLY A and preserve C!
    final mcp = McpBridgeController.instance;
    final userTailC = CustomTailStyle(
      id: 'ct-manual-c',
      name: '并发人工尾C',
      kind: CustomTailKind.vector,
    );
    await mcp.executeCommand(
      'create_custom_tail',
      {'id': 'ct-ai-a', 'name': 'AI尾A'},
      activityId: 'act-r02-tail',
    );
    await tailLib.upsert(userTailC);
    await mcp.revertActivity('act-r02-tail');
    expect(tailLib.styleFor('ct-ai-a'), isNull);
    expect(tailLib.styleFor('ct-manual-c')?.name, '并发人工尾C');
  });

  test('R24 & R15 & R25: failed force write recovers after higher normal write; corrupt primary never overwrites good .bak; updateAppSettings serializes concurrent writes',
      () async {
    // R24
    final queue = RevisionSaveQueue(persistedRevision: 4);
    final failForce = queue.enqueue(
      5,
      () async => throw StateError('transient disk error'),
      force: true,
    );
    await expectLater(failForce, throwsStateError);
    await expectLater(queue.flush(), throwsStateError);
    final okNormal = await queue.enqueue(6, () async {}, force: false);
    expect(okNormal, 6);
    expect(await queue.flush(), 6);

    // R15 + R25
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await Directory.systemTemp.createTemp('bcs_r15_r25_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    addTearDown(() async {
      PathProviderPlatform.instance = originalProvider;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    await saveAppSettings(const AppSettings(languageCode: 'ja', exportDirectory: 'C:/valid'));
    final primary = File('${tempDir.path}${Platform.pathSeparator}settings.json');
    final backup = File('${primary.path}.bak');
    // Seed valid .bak, then corrupt primary.
    await primary.copy(backup.path);
    await primary.writeAsString('{CORRUPT_JSON');
    // Load recovers from .bak:
    final recovered = await loadAppSettings();
    expect(recovered.languageCode, 'ja');
    // Next save must NOT overwrite good .bak with `{CORRUPT_JSON` before replacing primary!
    await saveAppSettings(const AppSettings(languageCode: 'en'));
    final bakContent = await backup.readAsString();
    expect(() => jsonDecode(bakContent), returnsNormally);
    expect((jsonDecode(bakContent) as Map)['languageCode'], 'ja');

    // R25: Concurrent updateAppSettings preserves both independent fields.
    await Future.wait([
      updateAppSettings((cur) => cur.copyWith(languageCode: 'zh_TW')),
      updateAppSettings((cur) => cur.copyWith(askExportLocation: false)),
    ]);
    final merged = await loadAppSettings();
    expect(merged.languageCode, 'zh_TW');
    expect(merged.askExportLocation, isFalse);
  });

  test('F01 & F17: zero-commit workspace MCP command never captures manual edits; pre-return Ctrl+Z initializes checkpoint as reverted',
      () async {
    final img = await _makeSolidImage(300, 300);
    final pool = DocumentAssetPool();
    final mcp = McpBridgeController.instance;
    addTearDown(() {
      img.image.dispose();
      pool.dispose();
      mcp.debugClearCheckpoints();
    });
    mcp.debugClearCheckpoints();

    ImagePage makePage(String text) => ImagePage(
          pageId: 'p-f01',
          name: 'p1.png',
          bytes: img.bytes,
          image: img.image,
          originalWidth: 300,
          originalHeight: 300,
        )
          ..captions = [CaptionLine(speaker: '', text: text, bubbleId: 'b1')]
          ..placements = [
            BubblePlacement(
              caption: CaptionLine(speaker: '', text: text, bubbleId: 'b1'),
              x: 10,
              y: 10,
              width: 120,
              height: 60,
            ),
          ];

    final pBefore = makePage('原始文本');
    final pManual = makePage('人工输入');
    final pAi = makePage('AI修改');
    final docBefore = ProjectDocument.capture([pBefore], pool,
        revision: 1, script: '', selectedPage: 0, selectedBubble: 0);
    final docManual = ProjectDocument.capture([pManual], pool,
        revision: 2, script: '', selectedPage: 0, selectedBubble: 0);
    final docAi = ProjectDocument.capture([pAi], pool,
        revision: 3, script: '', selectedPage: 0, selectedBubble: 0);

    var liveDoc = docBefore;
    ({ProjectDocument before, ProjectDocument after})? nextCommitPair;
    var simulatePreReturnUndo = false;

    final delegate = AgentWorkspaceHistoryDelegate(
      projectId: () => 'proj-f01',
      captureSnapshot: () => liveDoc,
      restoreSnapshot: (doc, {required String label}) => liveDoc = doc,
      canUndo: () => false,
      canRedo: () => false,
      undoCount: () => 0,
      redoCount: () => 0,
      lastUndoLabel: () => null,
      lastRedoLabel: () => null,
      undo: () {},
      redo: () {},
      consumeLastCommitPair: () {
        final pair = nextCommitPair;
        nextCommitPair = null;
        return pair;
      },
      bindCheckpointToLastCommit: (_) => simulatePreReturnUndo,
      documentRevision: () => liveDoc.revision,
    );
    Future<Map<String, dynamic>> handler(
      String tool,
      Map<String, dynamic> args,
    ) async {
      if (tool == 'batch_update_bubbles') {
        // User edits text while async font lookup runs; tool matches 0 bubbles.
        liveDoc = docManual;
        nextCommitPair = null;
        return {'updatedCount': 0, 'summary': '未匹配到气泡'};
      }
      // F17: Sync commit occurs, then user hits Ctrl+Z before async tool returns.
      nextCommitPair = (before: docManual, after: docAi);
      simulatePreReturnUndo = true;
      return {'summary': 'AI 修改完成'};
    }

    mcp.registerWorkspaceHandler(handler);
    mcp.registerWorkspaceHistoryDelegate(delegate);
    addTearDown(() {
      mcp.unregisterWorkspaceHandler(handler);
      mcp.unregisterWorkspaceHistoryDelegate(delegate, clearProjectId: 'proj-f01');
    });

    // F01: Zero-match batch_update_bubbles must NOT create a checkpoint.
    await mcp.executeCommand(
      'batch_update_bubbles',
      {'bubbleIds': ['non-existent'], 'patch': {'fontFamily': 'Noto Sans SC'}},
      activityId: 'act-f01-zero',
    );
    expect(mcp.checkpointFor('act-f01-zero'), isNull);

    // F17: Ctrl+Z between sync commit and async return must store reverted=true.
    await mcp.executeCommand(
      'update_bubble',
      {'bubbleId': 'b1', 'text': 'AI修改'},
      activityId: 'act-f17-pre-undo',
    );
    final cpF17 = mcp.checkpointFor('act-f17-pre-undo');
    expect(cpF17, isNotNull);
    expect(cpF17!.reverted, isTrue);
  });

  test('F03, F04, F14 & F24: concurrent lock-safe revert preserves queued user bubble; staged two-phase commit hides half-committed tail; corrupted tail rejected; combo revert rolls back atomically',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await Directory.systemTemp.createTemp('bcs_f03_f04_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    final mcp = McpBridgeController.instance;
    bubbleLib.debugReset();
    await tailLib.replaceAll(const [], persist: false);
    tailLib.clearEmbedded();
    mcp.debugClearCheckpoints();
    List<CustomTailStyle> persistedTails = const [];
    List<CustomBubbleStyle> persistedBubbles = const [];
    bubbleLib.debugSaveOverride = (styles) async {
      persistedBubbles = List.of(styles);
    };
    tailLib.debugSaveOverride = (styles) async {
      persistedTails = List.of(styles);
    };
    addTearDown(() async {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      await tailLib.replaceAll(const [], persist: false);
      tailLib.clearEmbedded();
      mcp.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    final red = await _makeSolidImage(24, 24, color: const Color(0xffcc2222));
    final blue = await _makeSolidImage(32, 24, color: const Color(0xff2244cc));
    final green = await _makeSolidImage(40, 24, color: const Color(0xff22aa44));
    addTearDown(() {
      red.image.dispose();
      blue.image.dispose();
      green.image.dispose();
    });

    // F04: While bubble persistence is suspended inside upsertWithOptionalTailAtomic,
    // the staged tail MUST NOT be visible via styleFor(id) yet!
    final bubbleGate = Completer<void>();
    final bubbleEntered = Completer<void>();
    bubbleLib.debugSaveOverride = (styles) async {
      if (!bubbleEntered.isCompleted) bubbleEntered.complete();
      await bubbleGate.future;
      throw StateError('disk full on bubble save');
    };
    final embeddedRedTail = CustomTailStyle(
      id: 'ct-f04',
      name: '内嵌红尾',
      kind: CustomTailKind.image,
      imageBytes: red.bytes,
      imageWidth: 24,
      imageHeight: 24,
    );
    await tailLib.registerEmbedded([embeddedRedTail]);

    final stagedBlueTail = CustomTailStyle(
      id: 'ct-f04',
      name: '半成品蓝尾',
      kind: CustomTailKind.image,
      imageBytes: blue.bytes,
      imageWidth: 32,
      imageHeight: 24,
    );
    final stagedBubble = CustomBubbleStyle(
      id: 'cb-f04',
      name: '组合框',
      bytes: green.bytes,
      imageWidth: 40,
      imageHeight: 24,
      createdAt: DateTime.utc(2026),
      supportsTail: true,
      defaultTailStyle: TailStyle.custom,
      defaultCustomTailStyleId: 'ct-f04',
    );
    final atomicFuture = bubbleLib.upsertWithOptionalTailAtomic(
      style: stagedBubble,
      inlineTail: stagedBlueTail,
    );
    await bubbleEntered.future;
    // CRITICAL F04 assertion: while bubble save is pending, live library STILL serves embedded red!
    expect(tailLib.styleFor('ct-f04')?.name, '内嵌红尾');
    bubbleGate.complete();
    await expectLater(atomicFuture, throwsStateError);
    // Tail disk rolled back & live still serves embedded red.
    expect(persistedTails.any((t) => t.id == 'ct-f04'), isFalse);
    expect(tailLib.styleFor('ct-f04')?.name, '内嵌红尾');

    // Reset save override for F14.
    bubbleLib.debugSaveOverride = (styles) async {
      persistedBubbles = List.of(styles);
    };

    // F14: Corrupted tail image bytes (valid base64, invalid PNG) must throw
    // and never overwrite an existing valid tail with the same ID.
    final validTail = CustomTailStyle(
      id: 'ct-f14',
      name: '有效图片尾',
      kind: CustomTailKind.image,
      imageBytes: red.bytes,
      imageWidth: 24,
      imageHeight: 24,
    );
    await tailLib.upsert(validTail);
    final corruptTail = CustomTailStyle(
      id: 'ct-f14',
      name: '损坏尾巴',
      kind: CustomTailKind.image,
      imageBytes: Uint8List.fromList([1]),
      imageWidth: 1,
      imageHeight: 1,
    );
    await expectLater(
      bubbleLib.importShareBundleAtomicWithDelta(
        CustomBubbleImportResult(
          styles: [stagedBubble],
          bundledTails: [corruptTail],
        ),
      ),
      throwsFormatException,
    );
    expect(tailLib.styleFor('ct-f14')?.name, '有效图片尾');
    expect(tailLib.imageFor('ct-f14')?.width, 24);

    // F03: True concurrent lock interleaving — AI creates A, then user starts
    // slow upsert of C (holding bubble lock), revert(A) starts BEFORE C finishes.
    // Revert MUST wait for C's lock, read live library containing C, remove ONLY A,
    // and preserve C!
    await mcp.executeCommand(
      'import_custom_bubble_image',
      {
        'id': 'cb-ai-a',
        'name': 'AI气泡A',
        'file': {'base64': base64Encode(red.bytes)},
        'autoDetect': false,
        'removeBackground': false,
        'trimTransparent': false,
      },
      activityId: 'act-f03-a',
    );
    expect(bubbleLib.styleFor('cb-ai-a'), isNotNull);

    final userSaveEntered = Completer<void>();
    final userSaveRelease = Completer<void>();
    bubbleLib.debugSaveOverride = (styles) async {
      if (styles.any((s) => s.id == 'cb-user-c') && !userSaveEntered.isCompleted) {
        userSaveEntered.complete();
        await userSaveRelease.future;
      }
      persistedBubbles = List.of(styles);
    };
    final userCFuture = bubbleLib.upsert(
      CustomBubbleStyle(
        id: 'cb-user-c',
        name: '并发人工气泡C',
        bytes: blue.bytes,
        imageWidth: 32,
        imageHeight: 24,
        createdAt: DateTime.utc(2026),
      ),
    );
    await userSaveEntered.future;
    // Start revert WHILE user C holds the bubble lock!
    final revertAFuture = mcp.revertActivity('act-f03-a');
    await Future<void>.delayed(Duration.zero);
    userSaveRelease.complete();
    await Future.wait([userCFuture, revertAFuture]);
    expect(bubbleLib.styleFor('cb-ai-a'), isNull);
    expect(bubbleLib.styleFor('cb-user-c')?.name, '并发人工气泡C');
    expect(persistedBubbles.any((s) => s.id == 'cb-user-c'), isTrue);

    // F24: Combo checkpoint revert fails during bubble persist -> tail disk
    // rolls back cleanly and checkpoint stays unreverted.
    bubbleLib.debugSaveOverride = (styles) async {
      persistedBubbles = List.of(styles);
    };
    await mcp.executeCommand(
      'import_custom_bubble_image',
      {
        'id': 'cb-f24-combo',
        'name': '组合气泡',
        'file': {'base64': base64Encode(green.bytes)},
        'autoDetect': false,
        'removeBackground': false,
        'trimTransparent': false,
        'supportsTail': true,
        'defaultTailStyle': 'custom',
        'customTail': {
          'id': 'ct-f24-combo',
          'name': '配套尾巴',
          'kind': 'vector',
        },
      },
      activityId: 'act-f24-combo',
    );
    expect(bubbleLib.styleFor('cb-f24-combo'), isNotNull);
    expect(tailLib.styleFor('ct-f24-combo'), isNotNull);

    bubbleLib.debugSaveOverride = (_) async {
      throw StateError('bubble disk failure on combo revert');
    };
    await expectLater(
      mcp.revertActivity('act-f24-combo'),
      throwsStateError,
    );
    // Both bubble AND tail must still exist, and checkpoint stays reverted=false!
    expect(bubbleLib.styleFor('cb-f24-combo'), isNotNull);
    expect(tailLib.styleFor('ct-f24-combo'), isNotNull);
    expect(persistedTails.any((t) => t.id == 'ct-f24-combo'), isTrue);
    expect(mcp.checkpointFor('act-f24-combo')?.reverted, isFalse);
  });

  test('F08, F09 & F10: edit-layer inline stickers flagged unpersisted; catalog_ vs catalog space remapped; history-version-* remapped out of reserved namespace with full round-trip',
      () async {
    final bg = await _makeSolidImage(64, 64);
    final imgA = await _makeSolidImage(16, 16, color: const Color(0xffaa0000));
    final imgB = await _makeSolidImage(16, 16, color: const Color(0xff0000aa));
    addTearDown(() {
      bg.image.dispose();
      imgA.image.dispose();
      imgB.image.dispose();
    });

    // F09 & F10: Packed project containing `catalog_`, `catalog `, and `history-version-logo`.
    final packedJson = jsonEncode({
      'format': 'bubble-caption-studio',
      'schemaVersion': 3,
      'revision': 2,
      'script': '',
      'pages': [
        {
          'pageId': 'p1',
          'name': 'p1.png',
          'orderRank': 0,
          'originalWidth': 64,
          'originalHeight': 64,
          'sourceImage': base64Encode(bg.bytes),
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {
              'id': 'catalog_',
              'name': '贴图1',
              'bytes': base64Encode(imgA.bytes),
              'x': 0,
              'y': 0,
              'width': 16,
              'height': 16,
            },
            {
              'id': 'catalog ',
              'name': '贴图2',
              'bytes': base64Encode(imgB.bytes),
              'x': 20,
              'y': 0,
              'width': 16,
              'height': 16,
            },
            {
              'id': 'history-version-logo',
              'name': '贴图3',
              'bytes': base64Encode(imgA.bytes),
              'x': 40,
              'y': 0,
              'width': 16,
              'height': 16,
            },
          ],
        },
      ],
    });
    final decoded = await decodeProject(Uint8List.fromList(utf8.encode(packedJson)));
    addTearDown(() {
      for (final p in decoded.pages) {
        p.dispose();
      }
    });
    final stickers = decoded.pages.first.placedImages;
    expect(stickers.length, 3);
    // `catalog_` kept, `catalog ` remapped to distinct key, `history-version-logo` remapped out of reserved prefix.
    expect(stickers[0].id, 'catalog_');
    expect(stickers[1].id, isNot('catalog '));
    expect(stickers[1].id, isNot('catalog_'));
    expect(
      normalizeAssetStorageKey(stickers[0].id),
      isNot(normalizeAssetStorageKey(stickers[1].id)),
    );
    expect(isReservedHistoryStorageKey(normalizeAssetStorageKey(stickers[2].id)!), isFalse);
    expect(decoded.unpersistedPlacedImageIds, containsAll([stickers[1].id, stickers[2].id]));

    // F08: Edit layer adding a new inline sticker returns it in unpersistedPlacedImageIds,
    // and incremental manifest save + reopen preserves it cleanly!
    final editWithInline = utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': 2,
      'script': '',
      'pages': [
        {
          'pageId': 'p1',
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {
              'id': 'inline-t',
              'name': '编辑层内嵌贴图',
              'bytes': base64Encode(imgB.bytes),
              'x': 8,
              'y': 8,
              'width': 16,
              'height': 16,
            },
          ],
        },
      ],
    }));
    final editRes = await applyProjectEdits(
      Uint8List.fromList(editWithInline),
      decoded.pages,
      projectRevision: 2,
    );
    expect(editRes.unpersistedPlacedImageIds, contains('inline-t'));
    // Simulate incremental persistence of unpersisted stickers & manifest reopen.
    final diskImages = <String, Uint8List>{'p1': bg.bytes};
    final diskAssets = <String, Uint8List>{};
    for (final s in decoded.pages.first.placedImages) {
      if (editRes.unpersistedPlacedImageIds.contains(s.id)) {
        diskAssets[s.id] = s.bytes;
      }
    }
    final manifestBytes = encodeProjectManifest(decoded.pages, '', revision: 3);
    final reopened = await decodeProjectManifest(
      manifestBytes,
      (pid) async => diskImages[pid]!,
      (aid) async => diskAssets[aid]!,
    );
    addTearDown(() {
      for (final p in reopened.pages) {
        p.dispose();
      }
    });
    expect(reopened.pages.first.placedImages.length, 1);
    expect(reopened.pages.first.placedImages.first.id, 'inline-t');
    expect(reopened.pages.first.placedImages.first.bytes, imgB.bytes);
  });

  test('F11, F16, F18, F19, F20, F21, F25 & F26: complete regression checks', () async {
    // F11: text=false concurrent same-ID style conflict AND text=true pure style conflict
    const liveBlue = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '同正文', bubbleId: 'b-f11'),
      x: 10,
      y: 10,
      width: 120,
      height: 80,
      fontColorValue: 0xff0000ff,
    );
    const draftRed = BubblePlacement(
      caption: CaptionLine(
        speaker: '',
        text: '同正文',
        bubbleId: 'b-f11',
        layout: CaptionLayoutSpec(fontColorValue: 0xffff0000),
      ),
      x: 10,
      y: 10,
      width: 120,
      height: 80,
      fontColorValue: 0xffff0000,
    );
    expect(
      () => mergeScriptPlacements(
        [liveBlue],
        [draftRed],
        const [],
        options: const ScriptImportOptions(text: false, style: true, geometry: false),
      ),
      throwsFormatException,
    );
    expect(
      () => mergeScriptPlacements(
        [liveBlue],
        [draftRed],
        const [],
        options: const ScriptImportOptions(text: true, style: true, geometry: true),
      ),
      throwsFormatException,
    );

    // F19: Case A (manual host move + new bound sticker -> AI text revert must NOT double-translate)
    //      Case B (AI host move -> existing independent sticker newly bound by user transforms on revert)
    final pageImg = await _makeSolidImage(600, 400);
    final stkImg = await _makeSolidImage(20, 20, color: const Color(0xff00bb55));
    final pool = DocumentAssetPool();
    addTearDown(() {
      pageImg.image.dispose();
      stkImg.image.dispose();
      pool.dispose();
    });
    ImagePage buildP(BubblePlacement b, List<PlacedImage> imgs) => ImagePage(
          pageId: 'p-f19',
          name: 'p.png',
          bytes: pageImg.bytes,
          image: pageImg.image,
          originalWidth: 600,
          originalHeight: 400,
        )
          ..captions = [b.caption]
          ..placements = [b]
          ..placedImages = imgs;

    const host0 = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '旧词', bubbleId: 'h1'),
      x: 0,
      y: 20,
      width: 100,
      height: 60,
    );
    const host0AiText = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'AI词', bubbleId: 'h1'),
      x: 0,
      y: 20,
      width: 100,
      height: 60,
    );
    const host400UserMove = BubblePlacement(
      caption: CaptionLine(speaker: '', text: 'AI词', bubbleId: 'h1'),
      x: 400,
      y: 20,
      width: 100,
      height: 60,
    );
    final userNewBound = PlacedImage(
      id: 'stk-new',
      name: 's',
      bytes: stkImg.bytes,
      image: stkImg.image,
      x: 410,
      y: 30,
      width: 20,
      height: 20,
      bubbleId: 'h1',
    );
    final mergeA = ProjectDocument.mergeThreeWay(
      base: ProjectDocument.capture([buildP(host0AiText, const [])], pool,
          revision: 2, script: '', selectedPage: 0, selectedBubble: 0),
      target: ProjectDocument.capture([buildP(host0, const [])], pool,
          revision: 1, script: '', selectedPage: 0, selectedBubble: 0),
      current: ProjectDocument.capture([buildP(host400UserMove, [userNewBound])], pool,
          revision: 3, script: '', selectedPage: 0, selectedBubble: 0),
    );
    expect(mergeA.hasConflict, isFalse);
    expect(mergeA.document!.pages.first.elements.first.placement.x, 400);
    expect(mergeA.document!.pages.first.images.first.x, 410);

    final freeSticker = PlacedImage(
      id: 'stk-existing',
      name: 'e',
      bytes: stkImg.bytes,
      image: stkImg.image,
      x: 50,
      y: 50,
      width: 20,
      height: 20,
      bubbleId: null,
    );
    final boundExisting = freeSticker.copyWith(x: 410, y: 30, bubbleId: 'h1');
    final mergeB = ProjectDocument.mergeThreeWay(
      base: ProjectDocument.capture([buildP(host400UserMove, [freeSticker])], pool,
          revision: 2, script: '', selectedPage: 0, selectedBubble: 0),
      target: ProjectDocument.capture([buildP(host0AiText, [freeSticker])], pool,
          revision: 1, script: '', selectedPage: 0, selectedBubble: 0),
      current: ProjectDocument.capture([buildP(host400UserMove, [boundExisting])], pool,
          revision: 3, script: '', selectedPage: 0, selectedBubble: 0),
    );
    expect(mergeB.hasConflict, isFalse);
    expect(mergeB.document!.pages.first.elements.first.placement.x, 0);
    expect(mergeB.document!.pages.first.images.first.x, 10);

    // F20: Re-registering embedded style with same ID & new bytes replaces cached image!
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await Directory.systemTemp.createTemp('bcs_f16_f18_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    bubbleLib.debugReset();
    await tailLib.replaceAll(const [], persist: false);
    tailLib.clearEmbedded();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};
    addTearDown(() async {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      await tailLib.replaceAll(const [], persist: false);
      tailLib.clearEmbedded();
      PathProviderPlatform.instance = originalProvider;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final imgSmall = await _makeSolidImage(16, 16, color: const Color(0xff0000cc));
    final imgWide = await _makeSolidImage(48, 16, color: const Color(0xffcc0000));
    addTearDown(() {
      imgSmall.image.dispose();
      imgWide.image.dispose();
    });
    await bubbleLib.registerEmbeddedStyles([
      CustomBubbleStyle(
        id: 'cb-f20',
        name: '蓝',
        bytes: imgSmall.bytes,
        imageWidth: 16,
        imageHeight: 16,
        createdAt: DateTime.utc(2026),
      ),
    ]);
    expect(bubbleLib.imageFor('cb-f20')?.width, 16);
    await bubbleLib.registerEmbeddedStyles([
      CustomBubbleStyle(
        id: 'cb-f20',
        name: '红',
        bytes: imgWide.bytes,
        imageWidth: 48,
        imageHeight: 16,
        createdAt: DateTime.utc(2026),
      ),
    ]);
    expect(bubbleLib.imageFor('cb-f20')?.width, 48);

    // F21: Frozen export TextLayoutService uses frozen activeRevision, NOT live cache!
    clearTextLayoutCache();
    await bubbleLib.upsert(
      CustomBubbleStyle(
        id: 'cb-f21',
        name: '宽安全区',
        bytes: imgWide.bytes,
        imageWidth: 48,
        imageHeight: 16,
        textInsetLeft: 0.10,
        textInsetRight: 0.10,
        textInsetTop: 0.10,
        textInsetBottom: 0.10,
        createdAt: DateTime.utc(2026),
      ),
    );
    const customBubble = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '测试冻结排版隔离', bubbleId: 'b-f21'),
      x: 0,
      y: 0,
      width: 500,
      height: 200,
      shape: BubbleShape.custom,
      customBubbleStyleId: 'cb-f21',
    );
    final exportPage = buildP(customBubble, const []);
    final frozen = await FrozenCustomStyleSnapshot.capture([exportPage]);
    addTearDown(() => frozen.dispose());
    // Mutate live global bubble to narrow insets (0.35 + 0.35 = 0.70 -> width 150) and populate live cache.
    await bubbleLib.upsert(
      bubbleLib.styleFor('cb-f21')!.copyWith(
        textInsetLeft: 0.35,
        textInsetRight: 0.35,
      ),
    );
    const layoutSvc = TextLayoutService();
    final liveMetrics = layoutSvc.measureMetrics(customBubble);
    expect(liveMetrics.availableRect.width, closeTo(150.0, 1.0));
    final frozenMetrics = frozen.run(() => layoutSvc.measureMetrics(customBubble));
    expect(frozenMetrics.availableRect.width, closeTo(400.0, 1.0));

    // F25 & F26: Pairwise inset normalization (0.84) consistent before/after JSON round-trip,
    // and import_custom_bubble_image preserves independent description & usageGuide.
    final mcp = McpBridgeController.instance;
    mcp.debugClearCheckpoints();
    await mcp.executeCommand(
      'import_custom_bubble_image',
      {
        'id': 'cb-f25-f26',
        'name': '测试描述与边距',
        'description': '这是独立说明',
        'usageGuide': '这是专门的使用指南',
        'file': {'base64': base64Encode(imgWide.bytes)},
        'autoDetect': false,
        'removeBackground': false,
        'trimTransparent': false,
        'textInsetLeft': 0.44,
        'textInsetRight': 0.44,
      },
      activityId: 'act-f25-f26',
    );
    final savedF25 = bubbleLib.styleFor('cb-f25-f26')!;
    expect(savedF25.description, '这是独立说明');
    expect(savedF25.usageGuide, '这是专门的使用指南');
    final widthBefore = savedF25.textAreaFor(1000, 1000).width;
    final reloadedF25 = CustomBubbleStyle.fromJson(savedF25.toJson());
    final widthAfter = reloadedF25.textAreaFor(1000, 1000).width;
    expect(widthBefore, closeTo(160.0, 0.5));
    expect(widthAfter, closeTo(widthBefore, 0.001));

    // F16 & F18: Semantically corrupt bubble library (`styles: [{}]`) never overwrites good `.bak`,
    // and stale policy conflictToken is re-validated inside updateAppSettings!
    await bubble_io.saveCustomBubbleLibrary([savedF25]);
    final libFile = File(
      '${tempDir.path}${Platform.pathSeparator}custom-bubble-library.json',
    );
    final libBak = File('${libFile.path}.bak');
    await libFile.copy(libBak.path);
    // Write syntactically valid JSON with semantically invalid entry `{}`.
    await libFile.writeAsString(jsonEncode({
      'format': customBubbleLibraryFormat,
      'schemaVersion': 1,
      'styles': [<String, Object?>{}],
    }));
    final recoveredStyles = await bubble_io.loadCustomBubbleLibrary();
    expect(recoveredStyles.length, 1);
    expect(recoveredStyles.first.id, 'cb-f25-f26');
    // Next save must NOT overwrite valid .bak with the semantically invalid primary!
    await bubble_io.saveCustomBubbleLibrary([savedF25.copyWith(name: '新版')]);
    final bakDecoded = jsonDecode(await libBak.readAsString()) as Map<String, dynamic>;
    expect(((bakDecoded['styles'] as List).first as Map)['name'], '测试描述与边距');

    // F18: Stale expectedConflictToken rejected inside serialized updateAppSettings!
    await saveAppSettings(const AppSettings(
      aiBubblePolicy: AiBubblePolicy(
        builtInUsageOverrides: {'ellipse': '原说明'},
      ),
    ));
    await mcp.executeCommand(
      'set_ai_bubble_policy',
      {
        'builtInUsageOverrides': {'ellipse': 'AI说明'},
      },
      activityId: 'act-f18-pol',
    );
    // User modifies the SAME override to a diverging value -> genuine 3-way conflict!
    await updateAppSettings(
      (s) => s.copyWith(
        aiBubblePolicy: s.aiBubblePolicy.copyWith(
          builtInUsageOverrides: const {'ellipse': '人工说明1'},
        ),
      ),
    );
    String? firstToken;
    try {
      await mcp.revertActivity('act-f18-pol');
      fail('Expected conflict on overlapping policy edit');
    } on AgentTimelineConflictException catch (e) {
      firstToken = e.conflictToken;
    }
    expect(firstToken, isNotNull);
    // Another concurrent policy edit commits BEFORE user confirms forceOverwrite!
    await updateAppSettings(
      (s) => s.copyWith(
        aiBubblePolicy: s.aiBubblePolicy.copyWith(
          builtInUsageOverrides: const {'ellipse': '并发更新说明2'},
        ),
      ),
    );
    // Stale token MUST be rejected inside updateAppSettings rather than overwriting!
    await expectLater(
      mcp.revertActivity(
        'act-f18-pol',
        forceOverwrite: true,
        expectedConflictToken: firstToken,
      ),
      throwsA(isA<AgentTimelineConflictException>()),
    );
    final stillPreserved = await loadAppSettings();
    expect(
      stillPreserved.aiBubblePolicy.builtInUsageOverrides['ellipse'],
      '并发更新说明2',
    );
  });

  test('Round 2 (H02, H10, M01, M08, M09, Low): dual-library concurrent lock, strict tail validation, clean rollback .bak, duplicate embedded safety, and independent description/usageGuide',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await Directory.systemTemp.createTemp('bcs_r2_libs_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    final mcp = McpBridgeController.instance;
    bubbleLib.debugReset();
    await tailLib.replaceAll(const [], persist: false);
    tailLib.clearEmbedded();
    mcp.debugClearCheckpoints();
    addTearDown(() async {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      await tailLib.replaceAll(const [], persist: false);
      tailLib.clearEmbedded();
      mcp.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    final imgA = await _makeSolidImage(16, 16, color: const Color(0xffcc2222));
    final imgB = await _makeSolidImage(32, 16, color: const Color(0xff22cc22));
    final imgC = await _makeSolidImage(48, 16, color: const Color(0xff2222cc));
    addTearDown(() {
      imgA.image.dispose();
      imgB.image.dispose();
      imgC.image.dispose();
    });

    // H10: Empty image tail data URI and empty imageBytes must be rejected strictly.
    expect(
      () => CustomTailStyle.fromJson(const {
        'id': 'ct-bad-uri',
        'name': '坏尾',
        'kind': 'image',
        'imageBase64': 'data:image/png;base64,',
      }),
      throwsFormatException,
    );
    expect(
      () => CustomTailStyle.fromJson(const {
        'id': 'ct-empty-b64',
        'name': '空尾',
        'kind': 'image',
        'imageBase64': '',
      }),
      throwsFormatException,
    );
    tailLib.debugSaveOverride = (_) async {};
    await expectLater(
      tailLib.upsertAll(const [
        CustomTailStyle(
          id: 'ct-no-bytes',
          name: '缺图尾',
          kind: CustomTailKind.image,
        ),
      ]),
      throwsFormatException,
    );
    final badShareJson = jsonEncode({
      'format': customBubblePackFormat,
      'schemaVersion': 1,
      'styles': [
        CustomBubbleStyle(
          id: 'cb-share-ok',
          name: '好框',
          bytes: imgA.bytes,
          imageWidth: 16,
          imageHeight: 16,
          createdAt: DateTime.utc(2026),
        ).toJson(),
      ],
      'bundledTails': [
        {
          'id': 'ct-corrupt-bundled',
          'name': '坏配套尾',
          'kind': 'image',
          'imageBase64': 'data:image/png;base64,',
        },
      ],
    });
    expect(() => decodeCustomBubbleShareBundle(badShareJson), throwsFormatException);

    // M01: saveCustomTailLibrary(isRollback: true) restores BOTH primary AND .bak
    // without leaving the aborted candidate in `.bak`.
    tailLib.debugSaveOverride = null;
    final oldTail = CustomTailStyle(
      id: 'ct-m01-old',
      name: '旧尾巴',
      kind: CustomTailKind.vector,
    );
    final abortedTail = CustomTailStyle(
      id: 'ct-m01-aborted',
      name: '已回滚尾巴',
      kind: CustomTailKind.vector,
    );
    await tail_io.saveCustomTailLibrary([oldTail]);
    await tail_io.saveCustomTailLibrary([oldTail, abortedTail]);
    await tail_io.saveCustomTailLibrary([oldTail], isRollback: true);
    final tailPrimary = File(
      '${tempDir.path}${Platform.pathSeparator}custom-tail-library.json',
    );
    final tailBak = File('${tailPrimary.path}.bak');
    expect(await tailPrimary.readAsString(), isNot(contains('ct-m01-aborted')));
    expect(await tailBak.readAsString(), isNot(contains('ct-m01-aborted')));
    expect(await tailBak.readAsString(), contains('ct-m01-old'));

    // Low + H02: update_custom_bubble preserves independent description vs usageGuide
    // AND waits for in-flight manual edits inside the serialized library lock.
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};
    await mcp.executeCommand(
      'import_custom_bubble_image',
      {
        'id': 'cb-h02',
        'name': '初始框',
        'description': '保留独立说明',
        'usageGuide': '保留独立指南',
        'file': {'base64': base64Encode(imgA.bytes)},
        'autoDetect': false,
        'removeBackground': false,
        'trimTransparent': false,
      },
      activityId: 'act-h02-init',
    );
    await mcp.executeCommand(
      'update_custom_bubble',
      {
        'styleId': 'cb-h02',
        'name': '改名框',
      },
      activityId: 'act-h02-rename',
    );
    final afterRename = bubbleLib.styleFor('cb-h02')!;
    expect(afterRename.name, '改名框');
    expect(afterRename.description, '保留独立说明');
    expect(afterRename.usageGuide, '保留独立指南');

    // H02 concurrent lock interleaving on update_custom_bubble:
    final saveEntered = Completer<void>();
    final saveRelease = Completer<void>();
    bubbleLib.debugSaveOverride = (styles) async {
      if (styles.any((s) => s.id == 'cb-h02' && s.name == '人工先改名') &&
          !saveEntered.isCompleted) {
        saveEntered.complete();
        await saveRelease.future;
      }
    };
    final manualRenameFuture = bubbleLib.upsert(
      afterRename.copyWith(name: '人工先改名'),
    );
    await saveEntered.future;
    final mcpUpdateFuture = mcp.executeCommand(
      'update_custom_bubble',
      {
        'styleId': 'cb-h02',
        'usageGuide': 'MCP并发更新指南',
      },
      activityId: 'act-h02-concurrent',
    );
    await Future<void>.delayed(Duration.zero);
    saveRelease.complete();
    await Future.wait([manualRenameFuture, mcpUpdateFuture]);
    final afterConcurrent = bubbleLib.styleFor('cb-h02')!;
    expect(afterConcurrent.name, '人工先改名');
    expect(afterConcurrent.usageGuide, 'MCP并发更新指南');
    expect(afterConcurrent.description, '保留独立说明');

    // H02 concurrent lock interleaving on update_custom_tail:
    await tailLib.upsert(
      const CustomTailStyle(
        id: 'ct-h02',
        name: '初始尾',
        kind: CustomTailKind.vector,
        usageGuide: '初始尾指南',
      ),
    );
    final tailSaveEntered = Completer<void>();
    final tailSaveRelease = Completer<void>();
    tailLib.debugSaveOverride = (styles) async {
      if (styles.any((s) => s.id == 'ct-h02' && s.name == '人工先改尾名') &&
          !tailSaveEntered.isCompleted) {
        tailSaveEntered.complete();
        await tailSaveRelease.future;
      }
    };
    final manualTailFuture = tailLib.upsert(
      tailLib.styleFor('ct-h02')!.copyWith(name: '人工先改尾名'),
    );
    await tailSaveEntered.future;
    final mcpTailFuture = mcp.executeCommand(
      'update_custom_tail',
      {
        'id': 'ct-h02',
        'usageGuide': 'MCP并发更新尾指南',
      },
      activityId: 'act-h02-tail',
    );
    await Future<void>.delayed(Duration.zero);
    tailSaveRelease.complete();
    await Future.wait([manualTailFuture, mcpTailFuture]);
    final tailAfter = tailLib.styleFor('ct-h02')!;
    expect(tailAfter.name, '人工先改尾名');
    expect(tailAfter.usageGuide, 'MCP并发更新尾指南');

    // M09: Duplicate embedded IDs in registerEmbeddedStyles / registerEmbedded
    // must NOT dispose the live installed ui.Image after post-frame callback.
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};
    await bubbleLib.registerEmbeddedStyles([
      CustomBubbleStyle(
        id: 'cb-m09-dup',
        name: '内嵌旧',
        bytes: imgA.bytes,
        imageWidth: 16,
        imageHeight: 16,
        createdAt: DateTime.utc(2026),
      ),
      CustomBubbleStyle(
        id: 'cb-m09-dup',
        name: '内嵌新',
        bytes: imgB.bytes,
        imageWidth: 32,
        imageHeight: 16,
        createdAt: DateTime.utc(2026),
      ),
    ]);
    await tailLib.registerEmbedded([
      CustomTailStyle(
        id: 'ct-m09-dup',
        name: '内嵌尾旧',
        kind: CustomTailKind.image,
        imageBytes: imgA.bytes,
        imageWidth: 16,
        imageHeight: 16,
      ),
      CustomTailStyle(
        id: 'ct-m09-dup',
        name: '内嵌尾新',
        kind: CustomTailKind.image,
        imageBytes: imgB.bytes,
        imageWidth: 32,
        imageHeight: 16,
      ),
    ]);
    final liveEmbBubbleImg = bubbleLib.imageFor('cb-m09-dup');
    final liveEmbTailImg = tailLib.imageFor('ct-m09-dup');
    expect(liveEmbBubbleImg?.width, 32);
    expect(liveEmbTailImg?.width, 32);
    SchedulerBinding.instance.handleBeginFrame(Duration.zero);
    SchedulerBinding.instance.handleDrawFrame();
    await Future<void>.delayed(Duration.zero);
    expect(liveEmbBubbleImg!.debugDisposed, isFalse);
    expect(liveEmbTailImg!.debugDisposed, isFalse);

    // M08: Deleting global override while embedded style is replaced concurrently
    // must install the NEW embedded image (48x16), never stale 16x16 pixels!
    await bubbleLib.registerEmbeddedStyles([
      CustomBubbleStyle(
        id: 'cb-m08',
        name: '旧内嵌',
        bytes: imgA.bytes,
        imageWidth: 16,
        imageHeight: 16,
        createdAt: DateTime.utc(2026),
      ),
    ]);
    await bubbleLib.upsert(
      CustomBubbleStyle(
        id: 'cb-m08',
        name: '全局覆盖',
        bytes: imgB.bytes,
        imageWidth: 32,
        imageHeight: 16,
        createdAt: DateTime.utc(2026),
      ),
    );
    final delEntered = Completer<void>();
    final delRelease = Completer<void>();
    bubbleLib.debugSaveOverride = (styles) async {
      if (!styles.any((s) => s.id == 'cb-m08') && !delEntered.isCompleted) {
        delEntered.complete();
        await delRelease.future;
      }
    };
    final deleteFuture = bubbleLib.remove('cb-m08');
    await delEntered.future;
    await bubbleLib.registerEmbeddedStyles([
      CustomBubbleStyle(
        id: 'cb-m08',
        name: '新内嵌',
        bytes: imgC.bytes,
        imageWidth: 48,
        imageHeight: 16,
        createdAt: DateTime.utc(2026),
      ),
    ]);
    delRelease.complete();
    await deleteFuture;
    expect(bubbleLib.styleFor('cb-m08')?.name, '新内嵌');
    expect(bubbleLib.imageFor('cb-m08')?.width, 48);
  });

  test('Round 2 (H06a, H07, M03, M04, M06, M07, M12): shared remap, colliding pages/inline bytes, cross-page merge conflict, target-restored bound sticker, and force revert tail-chain',
      () async {
    final bg = await _makeSolidImage(600, 400);
    final imgA = await _makeSolidImage(16, 16, color: const Color(0xffaa0000));
    final imgB = await _makeSolidImage(24, 16, color: const Color(0xff0000aa));
    final pool = DocumentAssetPool();
    addTearDown(() {
      bg.image.dispose();
      imgA.image.dispose();
      imgB.image.dispose();
      pool.dispose();
    });

    // H06a & M04: Legacy reserved sticker ID (`history-version-logo`) AND colliding
    // page storage keys (`p甲` vs `p乙`) decode cleanly with shared remaps, and
    // applyProjectEdits resolves BOTH remaps!
    final packedJson = jsonEncode({
      'format': 'bubble-caption-studio',
      'schemaVersion': 3,
      'revision': 2,
      'script': '',
      'pages': [
        {
          'pageId': 'p甲',
          'name': 'p1.png',
          'orderRank': 0,
          'originalWidth': 600,
          'originalHeight': 400,
          'sourceImage': base64Encode(bg.bytes),
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {
              'id': 'history-version-logo',
              'name': '旧保留名贴图',
              'bytes': base64Encode(imgA.bytes),
              'x': 10,
              'y': 10,
              'width': 16,
              'height': 16,
            },
          ],
        },
        {
          'pageId': 'p乙',
          'name': 'p2.png',
          'orderRank': 1,
          'originalWidth': 600,
          'originalHeight': 400,
          'sourceImage': base64Encode(bg.bytes),
          'captions': const [],
          'placements': const [],
          'placedImages': const [],
        },
      ],
    });
    final decoded = await decodeProject(Uint8List.fromList(utf8.encode(packedJson)));
    addTearDown(() {
      for (final p in decoded.pages) {
        p.dispose();
      }
    });
    expect(decoded.pages.length, 2);
    expect(
      normalizeAssetStorageKey(decoded.pages[0].pageId),
      isNot(normalizeAssetStorageKey(decoded.pages[1].pageId)),
    );
    expect(decoded.unpersistedPageIds, contains(decoded.pages[1].pageId));
    expect(decoded.pageIdRemap['p乙'], decoded.pages[1].pageId);
    final remappedLogoId = decoded.placedImageIdRemap['history-version-logo'];
    expect(remappedLogoId, isNotNull);
    expect(decoded.pages[0].placedImages.single.id, remappedLogoId);

    // Edit layer references legacy IDs (`history-version-logo`, `p乙`) AND tests M03
    // (different inline bytes under an existing ID allocates fresh unpersisted ID).
    final editLayer = utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': 5,
      'script': 'updated',
      'pages': [
        {
          'pageId': 'p甲',
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {
              'id': 'history-version-logo',
              'name': '旧保留名贴图-新坐标',
              'x': 99,
              'y': 88,
              'width': 16,
              'height': 16,
            },
          ],
        },
        {
          'pageId': 'p乙',
          'captions': const [
            {'speaker': '', 'text': '乙页编辑层台词', 'bubbleId': 'b-p2'},
          ],
          'placements': const [
            {
              'caption': {'speaker': '', 'text': '乙页编辑层台词', 'bubbleId': 'b-p2'},
              'x': 20,
              'y': 20,
              'width': 120,
              'height': 60,
            },
          ],
          'placedImages': [
            {
              'id': remappedLogoId,
              'name': '同ID不同像素贴图',
              'bytes': base64Encode(imgB.bytes),
              'x': 50,
              'y': 50,
              'width': 24,
              'height': 16,
            },
          ],
        },
      ],
    }));
    final editRes = await applyProjectEdits(
      Uint8List.fromList(editLayer),
      decoded.pages,
      projectRevision: 2,
      placedImageIdRemap: decoded.placedImageIdRemap,
      pageIdRemap: decoded.pageIdRemap,
    );
    // H06a: legacy ID resolved cleanly to remapped sticker at x=99.
    expect(decoded.pages[0].placedImages.single.id, remappedLogoId);
    expect(decoded.pages[0].placedImages.single.x, 99);
    // M04: remapped page p乙 received its edit-layer caption!
    expect(decoded.pages[1].placements.single.caption.text, '乙页编辑层台词');
    // M03: conflicting inline bytes under existing ID allocated fresh ID!
    final p2Sticker = decoded.pages[1].placedImages.single;
    expect(p2Sticker.id, isNot(remappedLogoId));
    expect(p2Sticker.bytes, imgB.bytes);
    expect(editRes.unpersistedPlacedImageIds, contains(p2Sticker.id));

    // H07: Cross-page concurrent same-ID addition must throw FormatException!
    const existingOnPage1 = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '第一页已有', bubbleId: 'b-shared'),
      x: 10,
      y: 10,
      width: 120,
      height: 60,
    );
    const incomingOnPage2 = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '第二页并发同ID', bubbleId: 'b-shared'),
      x: 20,
      y: 20,
      width: 120,
      height: 60,
    );
    expect(
      () => mergeScriptPlacements(
        const [],
        const [incomingOnPage2],
        const [],
        options: const ScriptImportOptions(text: true, style: true, geometry: true),
        globalCurrentById: const {'b-shared': existingOnPage1},
      ),
      throwsFormatException,
    );

    // M07: Target-restored bound sticker (deleted by AI, restored on revert)
    // must follow user's concurrent host movement (`x: 40 -> 440`, `stk.x: 50 -> 450`)!
    ImagePage buildPage(BubblePlacement b, List<PlacedImage> imgs) => ImagePage(
          pageId: 'p-m07',
          name: 'p.png',
          bytes: bg.bytes,
          image: bg.image,
          originalWidth: 600,
          originalHeight: 400,
        )
          ..captions = [b.caption]
          ..placements = [b]
          ..placedImages = imgs;
    const hostAt40 = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '宿主', bubbleId: 'h-m07'),
      x: 40,
      y: 20,
      width: 100,
      height: 60,
    );
    const hostAt440 = BubblePlacement(
      caption: CaptionLine(speaker: '', text: '宿主', bubbleId: 'h-m07'),
      x: 440,
      y: 20,
      width: 100,
      height: 60,
    );
    final boundAt50 = PlacedImage(
      id: 'stk-m07',
      name: 's',
      bytes: imgA.bytes,
      image: imgA.image,
      x: 50,
      y: 30,
      width: 16,
      height: 16,
      bubbleId: 'h-m07',
    );
    final mergeM07 = ProjectDocument.mergeThreeWay(
      base: ProjectDocument.capture([buildPage(hostAt40, const [])], pool,
          revision: 2, script: '', selectedPage: 0, selectedBubble: 0),
      target: ProjectDocument.capture([buildPage(hostAt40, [boundAt50])], pool,
          revision: 1, script: '', selectedPage: 0, selectedBubble: 0),
      current: ProjectDocument.capture([buildPage(hostAt440, const [])], pool,
          revision: 3, script: '', selectedPage: 0, selectedBubble: 0),
    );
    expect(mergeM07.hasConflict, isFalse);
    expect(mergeM07.document!.pages.single.elements.single.placement.x, 440);
    expect(mergeM07.document!.pages.single.images.single.id, 'stk-m07');
    expect(mergeM07.document!.pages.single.images.single.x, closeTo(450, 0.01));

    // M06 & M12: Force-reverting pure bubble A when later combo B added tail T
    // reverts BOTH bubbles AND tail T, and keeps reverted branch restorable!
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await Directory.systemTemp.createTemp('bcs_r2_m12_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    final mcp = McpBridgeController.instance;
    bubbleLib.debugReset();
    await tailLib.replaceAll(const [], persist: false);
    tailLib.clearEmbedded();
    mcp.debugClearCheckpoints();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};
    addTearDown(() async {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      await tailLib.replaceAll(const [], persist: false);
      tailLib.clearEmbedded();
      mcp.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    await mcp.executeCommand(
      'import_custom_bubble_image',
      {
        'id': 'cb-m12-a',
        'name': '纯气泡A',
        'file': {'base64': base64Encode(imgA.bytes)},
        'autoDetect': false,
        'removeBackground': false,
        'trimTransparent': false,
      },
      activityId: 'act-m12-a',
    );
    await mcp.executeCommand(
      'import_custom_bubble_image',
      {
        'id': 'cb-m12-b',
        'name': '组合气泡B',
        'file': {'base64': base64Encode(imgB.bytes)},
        'autoDetect': false,
        'removeBackground': false,
        'trimTransparent': false,
        'supportsTail': true,
        'defaultTailStyle': 'custom',
        'customTail': {
          'id': 'ct-m12-t',
          'name': '配套尾T',
          'kind': 'vector',
        },
      },
      activityId: 'act-m12-b',
    );
    // User edits cb-m12-a so reverting act-m12-a triggers a conflict requiring forceOverwrite.
    await bubbleLib.upsert(bubbleLib.styleFor('cb-m12-a')!.copyWith(name: '人工改A'));
    String? token;
    try {
      await mcp.revertActivity('act-m12-a');
      fail('Expected conflict on modified cb-m12-a');
    } on AgentTimelineConflictException catch (e) {
      token = e.conflictToken;
    }
    await mcp.revertActivity(
      'act-m12-a',
      forceOverwrite: true,
      expectedConflictToken: token,
    );
    expect(bubbleLib.styleFor('cb-m12-a'), isNull);
    expect(bubbleLib.styleFor('cb-m12-b'), isNull);
    // M12: Tail T added by later combo B MUST also be reverted!
    expect(tailLib.styleFor('ct-m12-t'), isNull);
    // M06: Both checkpoints remain tracked and restorable.
    expect(mcp.checkpointFor('act-m12-a')?.reverted, isTrue);
    expect(mcp.checkpointFor('act-m12-b')?.reverted, isTrue);
  });

  testWidgets(
      'Round 2 (M11): AiBubblePolicyDialog per-item delta preserves concurrent MCP removals',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r2_m11_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    bubbleLib.debugReset();
    bubbleLib.debugSaveOverride = (_) async {};
    addTearDown(() {
      bubbleLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    const initial = AppSettings(aiBubblePolicy: AiBubblePolicy());
    await tester.runAsync(() async {
      await saveAppSettings(initial);
      await bubbleLib.ensureLoaded();
    });
    AppSettings? dialogResult;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                dialogResult = await showAiBubblePolicyDialog(context, initial);
              },
              child: const Text('打开气泡策略'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开气泡策略'));
    await tester.pumpAndSettle();

    // Concurrent MCP call removes BubbleShape.flash while the dialog is open!
    await tester.runAsync(
      () => updateAppSettings((latest) {
        final keep = latest.aiBubblePolicy
            .resolvedAllowedBuiltins()
            .where((s) => s != BubbleShape.flash)
            .map((s) => s.name)
            .toList();
        return latest.copyWith(
          aiBubblePolicy: latest.aiBubblePolicy.copyWith(
            allowedBuiltinShapeNames: keep,
          ),
        );
      }),
    );

    // User ONLY unchecks BubbleShape.whisper and clicks Save.
    final whisperTile = find.byKey(const ValueKey('ai-policy-builtin-whisper'));
    await tester.ensureVisible(whisperTile);
    await tester.tap(whisperTile);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('ai-policy-save')));
    await tester.pump();
    for (var i = 0; i < 40 && dialogResult == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();

    final snackBars = tester.widgetList<SnackBar>(find.byType(SnackBar)).toList();
    expect(
      snackBars,
      isEmpty,
      reason: snackBars.isEmpty
          ? null
          : 'Unexpected SnackBar: ${(snackBars.first.content as Text).data}',
    );
    expect(dialogResult, isNotNull);
    final mergedAllowed = dialogResult!.aiBubblePolicy.resolvedAllowedBuiltins();
    expect(mergedAllowed.contains(BubbleShape.whisper), isFalse);
    expect(mergedAllowed.contains(BubbleShape.flash), isFalse);
    expect(mergedAllowed.contains(BubbleShape.ellipse), isTrue);
  });

  test('Round 2 (M02): project_store_io preserves history snapshots still referenced by catalog.json.bak',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await Directory.systemTemp.createTemp('bcs_r2_m02_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    addTearDown(() async {
      PathProviderPlatform.instance = originalProvider;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    final created = await store_io.createLocalProject('历史保留测试');
    final versionIds = <String>[];
    for (var rev = 1; rev <= 21; rev++) {
      final payload = Uint8List.fromList(utf8.encode(jsonEncode({
        'format': 'bubble-caption-studio',
        'schemaVersion': 3,
        'allowEmptyPages': true,
        'revision': rev,
        'script': 'rev-$rev',
        'pages': const [],
      })));
      versionIds.add(projectVersionIdForBytes(payload, revision: rev));
      await store_io.saveLocalProject(
        created.id,
        created.name,
        payload,
        revision: rev,
      );
    }
    final historyDir = Directory(
      '${tempDir.path}${Platform.pathSeparator}projects${Platform.pathSeparator}${created.id}${Platform.pathSeparator}history',
    );
    // After 21 saves: primary has rev 2..21, `.bak` has rev 1..20 -> rev 1 MUST still exist!
    final v1File = File(
      '${historyDir.path}${Platform.pathSeparator}${versionIds[0]}.json',
    );
    expect(await v1File.exists(), isTrue);

    // Save rev 22: primary has rev 3..22, `.bak` has rev 2..21 -> rev 1 pruned, rev 2 still exists!
    final payload22 = Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio',
      'schemaVersion': 3,
      'allowEmptyPages': true,
      'revision': 22,
      'script': 'rev-22',
      'pages': const [],
    })));
    await store_io.saveLocalProject(
      created.id,
      created.name,
      payload22,
      revision: 22,
    );
    final v2File = File(
      '${historyDir.path}${Platform.pathSeparator}${versionIds[1]}.json',
    );
    expect(await v1File.exists(), isFalse);
    expect(await v2File.exists(), isTrue);

    // R3-H04: Corrupt `catalog.json.bak` must disable pruning cleanly without
    // deleting valid snapshots or deleting `catalog.json`.
    final bakCatalog = File('${historyDir.path}${Platform.pathSeparator}catalog.json.bak');
    await bakCatalog.writeAsString(jsonEncode({
      'format': 'bubble-caption-studio-history',
      'versions': [
        {'id': 'catalog', 'kind': 'packed', 'name': 'evil', 'createdAt': '2026-01-01T00:00:00Z'},
      ],
    }));
    final payload23 = Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio',
      'schemaVersion': 3,
      'allowEmptyPages': true,
      'revision': 23,
      'script': 'rev-23',
      'pages': const [],
    })));
    await store_io.saveLocalProject(created.id, created.name, payload23, revision: 23);
    final catalogPrimary = File('${historyDir.path}${Platform.pathSeparator}catalog.json');
    expect(await catalogPrimary.exists(), isTrue);
    expect(await v2File.exists(), isTrue);
  });

  test('Round 3 (R3-H03, R3-H05, R3-H09, R3-M03, R3-M08): per-page remap, duplicate reserved IDs, two-pass inline/external & disk check, incomplete asset flag, 100-cap undo embedded state, and leased export snapshot',
      () async {
    final bg = await _makeSolidImage(400, 300);
    final imgA = await _makeSolidImage(16, 16, color: const Color(0xffcc1111));
    final imgB = await _makeSolidImage(24, 16, color: const Color(0xff1111cc));
    final pool = DocumentAssetPool();
    addTearDown(() {
      bg.image.dispose();
      imgA.image.dispose();
      imgB.image.dispose();
      pool.dispose();
    });

    // R3-H03 Repro A: Same raw ID `logo` across two pages with DIFFERENT bytes
    // (page 1 = A, page 2 = B). Per-page remap keeps page 2 referencing B even
    // when edit layer omits `bytes`!
    final packedDiff = jsonEncode({
      'format': 'bubble-caption-studio',
      'schemaVersion': 3,
      'revision': 2,
      'script': '',
      'pages': [
        {
          'pageId': 'p1',
          'name': 'p1.png',
          'orderRank': 0,
          'originalWidth': 400,
          'originalHeight': 300,
          'sourceImage': base64Encode(bg.bytes),
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {
              'id': 'logo',
              'name': 'A',
              'bytes': base64Encode(imgA.bytes),
              'x': 10,
              'y': 10,
              'width': 16,
              'height': 16,
            },
            {
              'id': 'history-version-logo',
              'name': '保留同图1',
              'bytes': base64Encode(imgA.bytes),
              'x': 40,
              'y': 10,
              'width': 16,
              'height': 16,
            },
          ],
        },
        {
          'pageId': 'p2',
          'name': 'p2.png',
          'orderRank': 1,
          'originalWidth': 400,
          'originalHeight': 300,
          'sourceImage': base64Encode(bg.bytes),
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {
              'id': 'logo',
              'name': 'B',
              'bytes': base64Encode(imgB.bytes),
              'x': 20,
              'y': 20,
              'width': 24,
              'height': 16,
            },
            {
              'id': 'history-version-logo',
              'name': '保留同图2',
              'bytes': base64Encode(imgA.bytes),
              'x': 60,
              'y': 20,
              'width': 16,
              'height': 16,
            },
          ],
        },
      ],
    });
    final decoded = await decodeProject(Uint8List.fromList(utf8.encode(packedDiff)));
    addTearDown(() {
      for (final p in decoded.pages) {
        p.dispose();
      }
    });
    expect(decoded.placedImageIdRemapByPage['p2']?['logo'], isNotNull);
    // R3-H03 Repro B: Duplicate reserved ID with same bytes shares ONE safe ID!
    expect(
      decoded.pages[0].placedImages[1].id,
      decoded.pages[1].placedImages[1].id,
    );
    expect(decoded.placedImageIdRemap['history-version-logo'], isNotNull);

    // Edit layer updates coords on p2 for `logo` (no bytes!) and `history-version-logo` on both pages.
    final diskMap = <String, Uint8List>{'logo': imgA.bytes};
    final editsA = utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': 4,
      'script': '',
      'pages': [
        {
          'pageId': 'p1',
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {'id': 'logo', 'name': 'A', 'x': 15, 'y': 10, 'width': 16, 'height': 16},
            {'id': 'history-version-logo', 'name': '保留1', 'x': 45, 'y': 10, 'width': 16, 'height': 16},
          ],
        },
        {
          'pageId': 'p2',
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {'id': 'logo', 'name': 'B-moved', 'x': 88, 'y': 20, 'width': 24, 'height': 16},
            {'id': 'history-version-logo', 'name': '保留2', 'x': 66, 'y': 20, 'width': 16, 'height': 16},
          ],
        },
      ],
    }));
    await applyProjectEdits(
      Uint8List.fromList(editsA),
      decoded.pages,
      projectRevision: 2,
      loadPlacedImage: (id) async {
        final b = diskMap[id];
        if (b == null) throw StateError('项目图片元素不存在：$id');
        return b;
      },
      placedImageIdRemap: decoded.placedImageIdRemap,
      placedImageIdRemapByPage: decoded.placedImageIdRemapByPage,
    );
    // Page 2 MUST still hold imgB (NEVER overwritten by disk `logo` = imgA)!
    expect(decoded.pages[1].placedImages[0].bytes, imgB.bytes);
    expect(decoded.pages[1].placedImages[0].x, 88);
    expect(decoded.pages[1].placedImages[1].x, 66);

    // R3-M03 Repro A & B:
    // (A) Disk has `diskLogo = A`, page has `diskLogo = B`, edit has inline `diskLogo = B`
    //     -> must STILL check disk even though `prev != null` and allocate fresh ID!
    // (B) Edit lists inline `s乙` BEFORE external `s甲` (both normalize to `s_`)
    //     -> two-pass must resolve external `s甲` first and remap inline `s乙` cleanly!
    final pOrder = ImagePage(
      pageId: 'p-order',
      name: 'order.png',
      bytes: bg.bytes,
      image: bg.image.clone(),
      originalWidth: 400,
      originalHeight: 300,
    )
      ..placedImages = [
        PlacedImage(
          id: 'diskLogo',
          name: 'B',
          bytes: imgB.bytes,
          image: imgB.image.clone(),
          x: 0,
          y: 0,
          width: 24,
          height: 16,
        ),
        PlacedImage(
          id: 's甲',
          name: 'ext',
          bytes: imgA.bytes,
          image: imgA.image.clone(),
          x: 50,
          y: 0,
          width: 16,
          height: 16,
        ),
      ];
    addTearDown(pOrder.dispose);
    final orderEdits = utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': 5,
      'script': '',
      'pages': [
        {
          'pageId': 'p-order',
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {
              'id': 's乙',
              'name': 'inline-first',
              'bytes': base64Encode(imgB.bytes),
              'x': 10,
              'y': 10,
              'width': 24,
              'height': 16,
            },
            {
              'id': 's甲',
              'name': 'ext-second',
              'x': 55,
              'y': 10,
              'width': 16,
              'height': 16,
            },
            {
              'id': 'diskLogo',
              'name': 'disk-conflict',
              'bytes': base64Encode(imgB.bytes),
              'x': 90,
              'y': 10,
              'width': 24,
              'height': 16,
            },
          ],
        },
      ],
    }));
    await applyProjectEdits(
      Uint8List.fromList(orderEdits),
      [pOrder],
      projectRevision: 2,
      loadPlacedImage: (id) async {
        if (id == 'diskLogo') return imgA.bytes;
        throw StateError('项目图片元素不存在：$id');
      },
    );
    expect(pOrder.placedImages.length, 3);
    expect(pOrder.placedImages[0].id, isNot('s乙'));
    expect(pOrder.placedImages[1].id, 's甲');
    expect(pOrder.placedImages[2].id, isNot('diskLogo'));

    // R3-H09: Transient asset read failure sets `hasIncompleteAssets == true`.
    final manifestWithBrokenAsset = utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-manifest',
      'schemaVersion': 3,
      'revision': 1,
      'script': '',
      'pages': [
        {
          'pageId': 'p-h09',
          'name': 'h09.png',
          'orderRank': 0,
          'originalWidth': 400,
          'originalHeight': 300,
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {'id': 'broken-sticker', 'name': '坏贴图', 'x': 0, 'y': 0, 'width': 16, 'height': 16},
          ],
        },
      ],
    }));
    final incomplete = await decodeProjectManifest(
      Uint8List.fromList(manifestWithBrokenAsset),
      (_) async => bg.bytes,
      (_) async => throw StateError('transient EIO'),
      false,
    );
    addTearDown(() {
      for (final p in incomplete.pages) {
        p.dispose();
      }
    });
    expect(incomplete.hasIncompleteAssets, isTrue);
    expect(incomplete.failedPlacedImageWarnings, isNotEmpty);

    // R3-H05: 100-entry undo cap AND pure embedded change still attach embedded states!
    final history = EditorHistory();
    ProjectDocument docWithX(double x) {
      final p = ImagePage(
        pageId: 'p-cap',
        name: 'cap.png',
        bytes: bg.bytes,
        image: bg.image,
        originalWidth: 400,
        originalHeight: 300,
      )
        ..captions = const [CaptionLine(speaker: '', text: 't', bubbleId: 'b1')]
        ..placements = [
          BubblePlacement(
            caption: const CaptionLine(speaker: '', text: 't', bubbleId: 'b1'),
            x: x,
            y: 10,
            width: 80,
            height: 40,
          ),
        ];
      return ProjectDocument.capture([p], pool,
          revision: x.toInt(), script: '', selectedPage: 0, selectedBubble: 0);
    }

    for (var i = 0; i < 100; i++) {
      history.record(docWithX(i.toDouble()), docWithX(i + 1.0), 'step-$i');
    }
    expect(history.undoEntries.length, 100);
    final cmdAtCap = history.recordCommand(
      docWithX(100),
      docWithX(101),
      '恢复历史',
      beforeEmbeddedState: 'emb-before',
      afterEmbeddedState: 'emb-after',
    );
    expect(history.undoEntries.length, 100);
    expect(cmdAtCap, isNotNull);
    expect(history.undoEntries.last.beforeEmbeddedState, 'emb-before');
    expect(history.undoEntries.last.afterEmbeddedState, 'emb-after');
    // Pure embedded pixel change (`sameContent == true`, `forceRecord: true`):
    final sameDoc = docWithX(101);
    final pureEmbCmd = history.recordCommand(
      sameDoc,
      sameDoc,
      '恢复纯内嵌版本',
      beforeEmbeddedState: 'emb-v1',
      afterEmbeddedState: 'emb-v2',
      forceRecord: true,
    );
    expect(pureEmbCmd, isNotNull);
    expect(history.undoEntries.last.beforeEmbeddedState, 'emb-v1');
    expect(history.undoEntries.last.afterEmbeddedState, 'emb-v2');

    // R3-M08: FrozenCustomStyleSnapshot.withLease defers dispose until async render ends!
    final snapPage = ImagePage(
      pageId: 'p-lease',
      name: 'lease.png',
      bytes: bg.bytes,
      image: bg.image,
      originalWidth: 400,
      originalHeight: 300,
    );
    final frozen = await FrozenCustomStyleSnapshot.capture([snapPage]);
    final renderGate = Completer<void>();
    final renderStarted = Completer<void>();
    final leaseFuture = frozen.withLease(() async {
      renderStarted.complete();
      await renderGate.future;
      return frozen.run(() => 42);
    });
    await renderStarted.future;
    // Simulate manual download dialog closing mid-render:
    frozen.dispose();
    expect(frozen.isDisposed, isFalse);
    renderGate.complete();
    expect(await leaseFuture, 42);
    expect(frozen.isDisposed, isTrue);
  });

  test('Round 3 (R3-H07, R3-H08, R3-M05, R3-M07, R3-M09, R3-M10, R3-L01): in-lock force revert, image-tail protection, strict share bundles, overlapping embedded cache, standalone tail revert/restore, and error propagation',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = await Directory.systemTemp.createTemp('bcs_r3_libs_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    final mcp = McpBridgeController.instance;
    bubbleLib.debugReset();
    await tailLib.replaceAll(const [], persist: false);
    tailLib.clearEmbedded();
    mcp.debugClearCheckpoints();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};
    addTearDown(() async {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      await tailLib.replaceAll(const [], persist: false);
      tailLib.clearEmbedded();
      mcp.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    final img16 = await _makeSolidImage(16, 16, color: const Color(0xffdd2222));
    final img48 = await _makeSolidImage(48, 16, color: const Color(0xff2222dd));
    addTearDown(() {
      img16.image.dispose();
      img48.image.dispose();
    });

    // R3-L01: Updating ONLY `description` must NOT overwrite `usageGuide`, and
    // clearing `usageGuide` to '' must survive JSON round-trip!
    await mcp.executeCommand(
      'import_custom_bubble_image',
      {
        'id': 'cb-r3-l01',
        'name': '测试框',
        'description': 'D1',
        'usageGuide': 'U1',
        'file': {'base64': base64Encode(img16.bytes)},
        'autoDetect': false,
        'removeBackground': false,
        'trimTransparent': false,
      },
      activityId: 'act-r3-l01-init',
    );
    await mcp.executeCommand(
      'update_custom_bubble',
      {'styleId': 'cb-r3-l01', 'description': 'D2'},
      activityId: 'act-r3-l01-desc',
    );
    expect(bubbleLib.styleFor('cb-r3-l01')?.description, 'D2');
    expect(bubbleLib.styleFor('cb-r3-l01')?.usageGuide, 'U1');
    await mcp.executeCommand(
      'update_custom_bubble',
      {'styleId': 'cb-r3-l01', 'usageGuide': ''},
      activityId: 'act-r3-l01-clear',
    );
    final clearedStyle = bubbleLib.styleFor('cb-r3-l01')!;
    expect(clearedStyle.usageGuide, '');
    final reloadedCleared = CustomBubbleStyle.fromJson(clearedStyle.toJson());
    expect(reloadedCleared.description, 'D2');
    expect(reloadedCleared.usageGuide, '');

    // R3-H07: Force revert MUST preserve concurrent pre-MCP manual rename!
    final saveEntered = Completer<void>();
    final saveRelease = Completer<void>();
    bubbleLib.debugSaveOverride = (styles) async {
      if (styles.any((s) => s.id == 'cb-r3-l01' && s.name == '人工先改名') &&
          !saveEntered.isCompleted) {
        saveEntered.complete();
        await saveRelease.future;
      }
    };
    final manualRename = bubbleLib.upsert(
      bubbleLib.styleFor('cb-r3-l01')!.copyWith(name: '人工先改名'),
    );
    await saveEntered.future;
    final mcpGuide = mcp.executeCommand(
      'update_custom_bubble',
      {'styleId': 'cb-r3-l01', 'usageGuide': 'AI新指南'},
      activityId: 'act-r3-h07',
    );
    await Future<void>.delayed(Duration.zero);
    saveRelease.complete();
    await Future.wait([manualRename, mcpGuide]);
    bubbleLib.debugSaveOverride = (_) async {};
    // User now edits usageGuide to cause conflict on act-r3-h07, then force reverts!
    await bubbleLib.upsert(
      bubbleLib.styleFor('cb-r3-l01')!.copyWith(usageGuide: '人工冲突指南'),
    );
    String? h07Token;
    try {
      await mcp.revertActivity('act-r3-h07');
      fail('Expected conflict');
    } on AgentTimelineConflictException catch (e) {
      h07Token = e.conflictToken;
    }
    await mcp.revertActivity(
      'act-r3-h07',
      forceOverwrite: true,
      expectedConflictToken: h07Token,
    );
    expect(bubbleLib.styleFor('cb-r3-l01')?.name, '人工先改名');
    expect(bubbleLib.styleFor('cb-r3-l01')?.usageGuide, '');

    // R3-H08: Protect image tail inside tail lock for both create_custom_tail
    // AND inline vector customTail inside bubble combo!
    await tailLib.upsert(
      CustomTailStyle(
        id: 'ct-r3-img',
        name: '珍贵图片尾',
        kind: CustomTailKind.image,
        imageBytes: img16.bytes,
        imageWidth: 16,
        imageHeight: 16,
      ),
    );
    await expectLater(
      mcp.executeCommand('create_custom_tail', {'id': 'ct-r3-img', 'name': '矢量覆盖'}),
      throwsStateError,
    );
    await expectLater(
      mcp.executeCommand('import_custom_bubble_image', {
        'id': 'cb-r3-h08',
        'name': '带内联冲突尾的气泡',
        'file': {'base64': base64Encode(img16.bytes)},
        'autoDetect': false,
        'removeBackground': false,
        'trimTransparent': false,
        'supportsTail': true,
        'customTail': {'id': 'ct-r3-img', 'name': '内联矢量覆盖'},
      }),
      throwsStateError,
    );
    expect(tailLib.styleFor('ct-r3-img')?.kind, CustomTailKind.image);

    // R3-M09: Standalone tail X force-revert MUST NOT delete unrelated later combo B's tail Y!
    mcp.debugClearCheckpoints();
    await mcp.executeCommand(
      'create_custom_tail',
      {'id': 'ct-r3-x', 'name': '独立尾X'},
      activityId: 'act-r3-x',
    );
    await mcp.executeCommand(
      'import_custom_bubble_image',
      {
        'id': 'cb-r3-b',
        'name': '后续组合B',
        'file': {'base64': base64Encode(img16.bytes)},
        'autoDetect': false,
        'removeBackground': false,
        'trimTransparent': false,
        'supportsTail': true,
        'defaultTailStyle': 'custom',
        'customTail': {'id': 'ct-r3-y', 'name': '组合尾Y'},
      },
      activityId: 'act-r3-b',
    );
    await tailLib.upsert(tailLib.styleFor('ct-r3-x')!.copyWith(name: '人工改X'));
    String? m09Token;
    try {
      await mcp.revertActivity('act-r3-x');
      fail('Expected conflict on tail X');
    } on AgentTimelineConflictException catch (e) {
      m09Token = e.conflictToken;
    }
    await mcp.revertActivity(
      'act-r3-x',
      forceOverwrite: true,
      expectedConflictToken: m09Token,
    );
    expect(tailLib.styleFor('ct-r3-x'), isNull);
    expect(bubbleLib.styleFor('cb-r3-b'), isNotNull);
    expect(tailLib.styleFor('ct-r3-y'), isNotNull);
    expect(mcp.checkpointFor('act-r3-b')?.reverted, isFalse);
    // Restore tail X cleanly while keeping B and Y intact!
    await mcp.restoreActivity('act-r3-x');
    expect(tailLib.styleFor('ct-r3-x'), isNotNull);
    expect(tailLib.styleFor('ct-r3-y'), isNotNull);

    // R3-M05: Non-list `bundledTails` and corrupt tail pack entries must throw!
    expect(
      () => decodeCustomBubbleShareBundle(jsonEncode({
        'format': customBubblePackFormat,
        'schemaVersion': 1,
        'styles': [bubbleLib.styleFor('cb-r3-b')!.toJson()],
        'bundledTails': 'not-a-list',
      })),
      throwsFormatException,
    );
    expect(
      () => decodeCustomTailShareBundle(jsonEncode({
        'format': customTailPackFormat,
        'schemaVersion': 1,
        'styles': [
          const CustomTailStyle(id: 'ct-ok', name: '好尾', kind: CustomTailKind.vector).toJson(),
          {'id': 'ct-bad', 'name': '坏尾', 'kind': 'image', 'imageBase64': 'data:image/png;base64,'},
        ],
      })),
      throwsFormatException,
    );

    // R3-M07: Overlapping async embedded registrations never leave stale A cached!
    await bubbleLib.registerEmbeddedStyles([
      CustomBubbleStyle(
        id: 'cb-r3-m07',
        name: 'A',
        bytes: img16.bytes,
        imageWidth: 16,
        imageHeight: 16,
        createdAt: DateTime.utc(2026),
      ),
    ]);
    expect(bubbleLib.imageFor('cb-r3-m07')?.width, 16);
    final reg1 = bubbleLib.registerEmbeddedStyles([
      CustomBubbleStyle(
        id: 'cb-r3-m07',
        name: 'B1',
        bytes: Uint8List.fromList(img48.bytes),
        imageWidth: 48,
        imageHeight: 16,
        createdAt: DateTime.utc(2026),
      ),
    ]);
    final reg2 = bubbleLib.registerEmbeddedStyles([
      CustomBubbleStyle(
        id: 'cb-r3-m07',
        name: 'B2',
        bytes: Uint8List.fromList(img48.bytes),
        imageWidth: 48,
        imageHeight: 16,
        createdAt: DateTime.utc(2026),
      ),
    ]);
    await Future.wait([reg1, reg2]);
    expect(bubbleLib.imageFor('cb-r3-m07')?.width, 48);

    // R3-M10: waitForPendingMutations(propagateError: true) surfaces in-flight failures!
    final failGate = Completer<void>();
    final failEntered = Completer<void>();
    bubbleLib.debugSaveOverride = (_) async {
      if (!failEntered.isCompleted) failEntered.complete();
      await failGate.future;
      throw StateError('simulated disk error');
    };
    final failingWrite = bubbleLib.upsert(
      CustomBubbleStyle(
        id: 'cb-r3-m10',
        name: '会失败的写入',
        bytes: img16.bytes,
        imageWidth: 16,
        imageHeight: 16,
        createdAt: DateTime.utc(2026),
      ),
    );
    await failEntered.future;
    final waitFuture = bubbleLib.waitForPendingMutations(propagateError: true);
    failGate.complete();
    await expectLater(failingWrite, throwsStateError);
    await expectLater(waitFuture, throwsStateError);
  });

  testWidgets(
      'Round 3 (R3-L02): AiBubblePolicyDialog allows unchecking last local bubble when MCP added another, and preserves uninstalled explicit custom IDs',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r3_l02_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    bubbleLib.debugReset();
    bubbleLib.debugSaveOverride = (_) async {};
    addTearDown(() {
      bubbleLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    const initial = AppSettings(
      aiBubblePolicy: AiBubblePolicy(
        allowedBuiltinShapeNames: ['ellipse'],
        allowedCustomBubbleIds: ['cb-uninstalled-keep'],
      ),
    );
    await tester.runAsync(() async {
      await saveAppSettings(initial);
      await bubbleLib.ensureLoaded();
    });
    AppSettings? dialogResult;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                dialogResult = await showAiBubblePolicyDialog(context, initial);
              },
              child: const Text('打开策略'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开策略'));
    await tester.pumpAndSettle();

    // Concurrent MCP adds `thought` while dialog only showed `ellipse`.
    await tester.runAsync(
      () => updateAppSettings((latest) => latest.copyWith(
            aiBubblePolicy: latest.aiBubblePolicy.copyWith(
              allowedBuiltinShapeNames: const ['ellipse', 'thought'],
            ),
          )),
    );

    // User unchecks their ONLY locally-checked bubble (`ellipse`) and clicks Save!
    final ellipseTile = find.byKey(const ValueKey('ai-policy-builtin-ellipse'));
    await tester.ensureVisible(ellipseTile);
    await tester.tap(ellipseTile);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('ai-policy-save')));
    await tester.pump();
    for (var i = 0; i < 40 && dialogResult == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();

    expect(dialogResult, isNotNull);
    final savedPolicy = dialogResult!.aiBubblePolicy;
    expect(savedPolicy.resolvedAllowedBuiltins(), {BubbleShape.thought});
    expect(savedPolicy.allowedCustomBubbleIds, ['cb-uninstalled-keep']);
  });

  test(
      'Round 4 (R4-M08): project_store_io never overwrites healthy .bak with corrupt primary JSON and syncs .bak on delete',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r4_m08_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    addTearDown(() {
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final p1 = await store_io.createLocalProject('保留工程1');
    final p2 = await store_io.createLocalProject('待删工程2');
    final projectsDir = Directory('${tempDir.path}${Platform.pathSeparator}projects');
    final catalogFile = File('${projectsDir.path}${Platform.pathSeparator}catalog.json');
    final catalogBak = File('${catalogFile.path}.bak');
    // Seed a healthy backup containing p1 & p2, then corrupt the primary catalog.
    await catalogFile.copy(catalogBak.path);
    await catalogFile.writeAsString('{BROKEN_PRIMARY_JSON');

    // Creating p3 recovers from healthy `.bak` and MUST NOT copy `{BROKEN_PRIMARY_JSON`
    // into `catalog.json.bak`!
    final p3 = await store_io.createLocalProject('新建工程3');
    final bakTextAfterRecovery = await catalogBak.readAsString();
    expect(bakTextAfterRecovery, isNot(contains('BROKEN_PRIMARY_JSON')));
    final bakDecoded = jsonDecode(bakTextAfterRecovery) as List;
    expect(bakDecoded.map((e) => (e as Map)['id']), containsAll([p1.id, p2.id]));

    // Delete p2: both `catalog.json` AND `catalog.json.bak` must drop p2 so
    // corrupting primary later cannot resurrect p2.
    await store_io.deleteLocalProject(p2.id);
    await catalogFile.writeAsString('{CORRUPT_AFTER_DELETE');
    final recovered = await store_io.listLocalProjects();
    expect(recovered.map((e) => e.id), containsAll([p1.id, p3.id]));
    expect(recovered.map((e) => e.id), isNot(contains(p2.id)));
  });

  test(
      'Round 4 (R4-M04 & R4-L02): ambiguous 3rd-page external ref is rejected and Pass 2 always checks disk even on memory conflict',
      () async {
    final imgA = await _makeSolidImage(16, 16, color: const Color(0xffff0000));
    final imgB = await _makeSolidImage(24, 16, color: const Color(0xff00ff00));
    final imgC = await _makeSolidImage(32, 16, color: const Color(0xff0000ff));
    final pageBg = await _makeSolidImage(100, 100, color: const Color(0xffffffff));
    addTearDown(() {
      imgA.image.dispose();
      imgB.image.dispose();
      imgC.image.dispose();
      pageBg.image.dispose();
    });

    // Build a legacy packed project where P1 and P2 share raw placedImage id `logo`
    // with DIFFERENT bytes (A vs B), and P3 has no placedImages.
    final rawProject = {
      'format': 'bubble-caption-studio',
      'schemaVersion': 3,
      'revision': 1,
      'script': '',
      'pages': [
        {
          'pageId': 'p1',
          'name': '01.png',
          'originalWidth': 100,
          'originalHeight': 100,
          'sourceImage': base64Encode(pageBg.bytes),
          'placements': const [],
          'placedImages': [
            {
              'id': 'logo',
              'name': 'logoA.png',
              'bytes': base64Encode(imgA.bytes),
              'x': 10,
              'y': 10,
              'width': 16,
              'height': 16,
            },
          ],
        },
        {
          'pageId': 'p2',
          'name': '02.png',
          'originalWidth': 100,
          'originalHeight': 100,
          'sourceImage': base64Encode(pageBg.bytes),
          'placements': const [],
          'placedImages': [
            {
              'id': 'logo',
              'name': 'logoB.png',
              'bytes': base64Encode(imgB.bytes),
              'x': 20,
              'y': 20,
              'width': 24,
              'height': 16,
            },
          ],
        },
        {
          'pageId': 'p3',
          'name': '03.png',
          'originalWidth': 100,
          'originalHeight': 100,
          'sourceImage': base64Encode(pageBg.bytes),
          'placements': const [],
          'placedImages': const [],
        },
      ],
    };

    final decoded = await decodeProject(
      Uint8List.fromList(utf8.encode(jsonEncode(rawProject))),
      registerEmbedded: false,
    );
    addTearDown(() {
      for (final p in decoded.pages) {
        p.dispose();
      }
    });
    expect(decoded.ambiguousPlacedImageIds, contains('logo'));

    // R4-M04: Edits moves `logo` (without inline bytes) onto P3 -> MUST throw
    // FormatException instead of silently binding P1's pixels onto P3!
    final ambiguousEdits = Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': 2,
      'script': '',
      'pages': [
        {
          'pageId': 'p1',
          'captions': const [],
          'placements': const [],
          'placedImages': const [],
        },
        {
          'pageId': 'p2',
          'captions': const [],
          'placements': const [],
          'placedImages': const [],
        },
        {
          'pageId': 'p3',
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {
              'id': 'logo',
              'name': 'moved.png',
              'x': 5,
              'y': 5,
              'width': 24,
              'height': 16,
            },
          ],
        },
      ],
    })));
    await expectLater(
      applyProjectEdits(
        ambiguousEdits,
        decoded.pages,
        projectRevision: decoded.revision,
        placedImageIdRemap: decoded.placedImageIdRemap,
        placedImageIdRemapByPage: decoded.placedImageIdRemapByPage,
        ambiguousPlacedImageIds: decoded.ambiguousPlacedImageIds,
        pageIdRemap: decoded.pageIdRemap,
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('歧义'),
        ),
      ),
    );

    // R4-L02: Pass 2 inline image whose bytes differ from memory STILL calls
    // `loadPlacedImage` and propagates non-missing disk I/O errors!
    final inlineConflictEdits = Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': 2,
      'script': '',
      'pages': [
        {
          'pageId': 'p1',
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {
              'id': 'logo',
              'name': 'logoC.png',
              'bytes': base64Encode(imgC.bytes),
              'x': 12,
              'y': 12,
              'width': 32,
              'height': 16,
            },
          ],
        },
      ],
    })));
    var diskChecked = false;
    await expectLater(
      applyProjectEdits(
        inlineConflictEdits,
        decoded.pages,
        projectRevision: decoded.revision,
        placedImageIdRemap: decoded.placedImageIdRemap,
        placedImageIdRemapByPage: decoded.placedImageIdRemapByPage,
        ambiguousPlacedImageIds: decoded.ambiguousPlacedImageIds,
        pageIdRemap: decoded.pageIdRemap,
        loadPlacedImage: (assetId) async {
          diskChecked = true;
          throw const FileSystemException('Permission denied (simulated EACCES)');
        },
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(diskChecked, isTrue);
  });

  test(
      'Round 4 (R4-L03 & R4-M07): bundledTails:null rejected and cold-start global load evicts stale embedded texture',
      () async {
    final imgA = await _makeSolidImage(16, 16, color: const Color(0xffff0000));
    final imgB = await _makeSolidImage(40, 20, color: const Color(0xff0000ff));
    addTearDown(() {
      imgA.image.dispose();
      imgB.image.dispose();
    });

    // R4-L03: Explicit `bundledTails: null` must throw FormatException.
    final nullBundledJson = jsonEncode({
      'format': 'langbai-custom-bubble-pack',
      'schemaVersion': 1,
      'styles': [
        CustomBubbleStyle(
          id: 'cb-r4-l03',
          name: '测试',
          bytes: imgA.bytes,
          imageWidth: 16,
          imageHeight: 16,
          createdAt: DateTime.utc(2026),
        ).toJson(),
      ],
      'bundledTails': null,
    });
    expect(
      () => decodeCustomBubbleShareBundle(nullBundledJson),
      throwsFormatException,
    );

    // R4-M07: Embedded bubble A caches texture A (16x16); then global library
    // loads same-ID bubble B (40x20) via `ensureLoaded(force: true)` ->
    // stale texture A MUST be evicted so `ensureDecodedById` decodes B (40x20)!
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r4_m07_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    bubbleLib.debugReset();
    addTearDown(() {
      bubbleLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    await bubbleLib.registerEmbeddedStyles([
      CustomBubbleStyle(
        id: 'cb-r4-m07-same',
        name: '内嵌版A',
        bytes: imgA.bytes,
        imageWidth: 16,
        imageHeight: 16,
        createdAt: DateTime.utc(2026),
      ),
    ]);
    expect(bubbleLib.imageFor('cb-r4-m07-same')?.width, 16);

    // Write global style B with the SAME ID directly to disk and reload!
    await bubble_io.saveCustomBubbleLibrary([
      CustomBubbleStyle(
        id: 'cb-r4-m07-same',
        name: '全局版B',
        bytes: imgB.bytes,
        imageWidth: 40,
        imageHeight: 20,
        createdAt: DateTime.utc(2026),
      ),
    ]);
    await bubbleLib.ensureLoaded(force: true);
    expect(bubbleLib.styleFor('cb-r4-m07-same')?.name, '全局版B');
    // Stale 16x16 embedded texture MUST have been evicted!
    final cachedImmediate = bubbleLib.imageFor('cb-r4-m07-same');
    if (cachedImmediate != null) {
      expect(cachedImmediate.width, 40);
    }
    final decodedGlobal = await bubbleLib.ensureDecodedById('cb-r4-m07-same');
    expect(decodedGlobal?.width, 40);
    expect(decodedGlobal?.height, 20);
  });

  test(
      'Round 4 (R4-M05 & R4-M06): force-revert skips unchanged pack IDs; tail restore/revert atomically handles dependent & rebound bubbles',
      () async {
    final img = await _makeSolidImage(32, 32, color: const Color(0xffcc6699));
    addTearDown(img.image.dispose);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r4_m05_m06_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    final bridge = McpBridgeController.instance;
    bubbleLib.debugReset();
    tailLib.debugClear();
    bridge.debugClearCheckpoints();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};
    addTearDown(() {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      tailLib.debugClear();
      bridge.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    // === R4-M05 ===
    final tailYOriginal = CustomTailStyle(
      id: 'ct-r4-m05-y',
      name: '原有尾巴Y',
      kind: CustomTailKind.vector,
      createdAt: DateTime.utc(2026),
    );
    await tailLib.upsert(tailYOriginal);

    final tailXNew = CustomTailStyle(
      id: 'ct-r4-m05-x',
      name: '新增尾巴X',
      kind: CustomTailKind.vector,
      createdAt: DateTime.utc(2026),
    );
    final packJson = encodeCustomTailShareBundle([tailXNew, tailYOriginal]);
    await bridge.executeCommand(
      'import_custom_tail_pack',
      {'packJson': packJson},
      activityId: 'act-r4-m05-pack',
    );

    // User manually edits BOTH X and Y after MCP import.
    await tailLib.upsert(tailXNew.copyWith(name: '人工改X'));
    await tailLib.upsert(tailYOriginal.copyWith(name: '人工改Y'));

    // Normal revert conflicts on X; force-revert MUST delete X while PRESERVING
    // user's manual edit on Y (because Y was unchanged by the share pack!).
    await expectLater(
      bridge.revertActivity('act-r4-m05-pack'),
      throwsA(isA<AgentTimelineConflictException>()),
    );
    await bridge.revertActivity('act-r4-m05-pack', forceOverwrite: true);
    expect(tailLib.styleFor('ct-r4-m05-x'), isNull);
    expect(tailLib.styleFor('ct-r4-m05-y')?.name, '人工改Y');

    // === R4-M06a: Standalone tail RESTORE ("回调到此步后") back to A ===
    bubbleLib.debugReset();
    tailLib.debugClear();
    bridge.debugClearCheckpoints();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};

    await bridge.executeCommand(
      'create_custom_tail',
      {'id': 'ct-r4-m06-a', 'name': '尾巴A'},
      activityId: 'act-r4-m06-a',
    );
    await bridge.executeCommand(
      'create_custom_tail',
      {'id': 'ct-r4-m06-x', 'name': '尾巴X'},
      activityId: 'act-r4-m06-x',
    );
    await bridge.executeCommand(
      'create_custom_bubble_from_recipe',
      {
        'id': 'cb-r4-m06-b',
        'name': '依赖X的气泡B',
        'supportsTail': true,
        'defaultTailStyle': 'custom',
        'defaultCustomTailStyleId': 'ct-r4-m06-x',
      },
      activityId: 'act-r4-m06-b',
    );
    expect(tailLib.styleFor('ct-r4-m06-a'), isNotNull);
    expect(tailLib.styleFor('ct-r4-m06-x'), isNotNull);
    expect(bubbleLib.styleFor('cb-r4-m06-b'), isNotNull);

    // Restore back to right after A -> X AND dependent bubble B must BOTH be
    // reverted atomically, with B's checkpoint marked reverted!
    await bridge.restoreActivity('act-r4-m06-a');
    expect(tailLib.styleFor('ct-r4-m06-a'), isNotNull);
    expect(tailLib.styleFor('ct-r4-m06-x'), isNull);
    expect(bubbleLib.styleFor('cb-r4-m06-b'), isNull);
    expect(bridge.checkpointFor('act-r4-m06-a')?.reverted, isFalse);
    expect(bridge.checkpointFor('act-r4-m06-x')?.reverted, isTrue);
    expect(bridge.checkpointFor('act-r4-m06-b')?.reverted, isTrue);

    // === R4-M06b: Rebind chain (B bound X -> B rebound Y) revert X ===
    bubbleLib.debugReset();
    tailLib.debugClear();
    bridge.debugClearCheckpoints();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};

    await tailLib.upsert(CustomTailStyle(
      id: 'ct-r4-m06-y',
      name: '既有尾巴Y',
      kind: CustomTailKind.vector,
      createdAt: DateTime.utc(2026),
    ));
    await bridge.executeCommand(
      'create_custom_tail',
      {'id': 'ct-r4-m06-x2', 'name': '尾巴X2'},
      activityId: 'act-r4-m06-x2',
    );
    await bridge.executeCommand(
      'create_custom_bubble_from_recipe',
      {
        'id': 'cb-r4-m06-b2',
        'name': '气泡B2',
        'supportsTail': true,
        'defaultTailStyle': 'custom',
        'defaultCustomTailStyleId': 'ct-r4-m06-x2',
      },
      activityId: 'act-r4-m06-b2-create',
    );
    await bridge.executeCommand(
      'update_custom_bubble',
      {
        'styleId': 'cb-r4-m06-b2',
        'supportsTail': true,
        'defaultTailStyle': 'custom',
        'defaultCustomTailStyleId': 'ct-r4-m06-y',
      },
      activityId: 'act-r4-m06-b2-rebind',
    );

    // Revert X2 -> must transitively revert B2's rebind AND B2's creation AND X2,
    // leaving no dangling bubble and no stale active rebind checkpoint!
    await bridge.revertActivity('act-r4-m06-x2', forceOverwrite: true);
    expect(tailLib.styleFor('ct-r4-m06-x2'), isNull);
    expect(bubbleLib.styleFor('cb-r4-m06-b2'), isNull);
    expect(tailLib.styleFor('ct-r4-m06-y'), isNotNull);
    expect(bridge.checkpointFor('act-r4-m06-x2')?.reverted, isTrue);
    expect(bridge.checkpointFor('act-r4-m06-b2-create')?.reverted, isTrue);
    expect(bridge.checkpointFor('act-r4-m06-b2-rebind')?.reverted, isTrue);
  });

  test(
      'Round 4 (R4-H03 & R4-M09A): expired close A cannot unlock newer close B; sticker write error blocks close',
      () async {
    final bridge = McpBridgeController.instance;
    final lockOwners = <String>{};
    final flushAGate = Completer<void>();
    final flushAEntered = Completer<void>();
    final flushBEntered = Completer<void>();

    Future<void> closeSilently() async {}
    Future<void> flushBeforeSwitch({
      bool lockAfterFlush = false,
      String? lockOwner,
    }) async {
      final owner = lockOwner ?? 'default';
      if (lockAfterFlush) lockOwners.add(owner);
      if (owner == 'close:close-A') {
        if (!flushAEntered.isCompleted) flushAEntered.complete();
        await flushAGate.future;
      } else if (owner == 'close:close-B') {
        if (!flushBEntered.isCompleted) flushBEntered.complete();
      }
    }

    void unlockSwitch({String? lockOwner}) {
      if (lockOwner != null && lockOwner.isNotEmpty) {
        lockOwners.remove(lockOwner);
      } else {
        lockOwners.clear();
      }
    }

    bridge.registerWorkspaceLifecycle(
      closeSilently: closeSilently,
      flushBeforeSwitch: flushBeforeSwitch,
      unlockSwitch: unlockSwitch,
    );
    addTearDown(() {
      debugSaveStickerLibraryOverride = null;
      debugClearStickerSaveError();
      bridge.unregisterWorkspaceLifecycle(
        closeSilently,
        flushBeforeSwitch: flushBeforeSwitch,
        unlockSwitch: unlockSwitch,
      );
    });

    // Start close A; it blocks inside workspace flush holding `close:close-A`.
    final closeAFuture = bridge.debugRunBeforeClose('close-A');
    await flushAEntered.future.timeout(
      const Duration(seconds: 3),
      onTimeout: () => throw TimeoutException('stuck waiting flushAEntered'),
    );
    expect(lockOwners, contains('close:close-A'));

    // User cancels close A after timeout -> releases `close:close-A`.
    bridge.debugNotifyCloseCancelled('close-A');
    expect(lockOwners, isNot(contains('close:close-A')));

    // User initiates close B -> acquires `close:close-B`.
    final closeBFuture = bridge.debugRunBeforeClose('close-B');
    await flushBEntered.future.timeout(
      const Duration(seconds: 3),
      onTimeout: () => throw TimeoutException('stuck waiting flushBEntered'),
    );
    final closeBResult = await closeBFuture.timeout(
      const Duration(seconds: 3),
      onTimeout: () => throw TimeoutException('stuck waiting closeBFuture'),
    );
    expect(closeBResult.sentAck, isTrue);
    expect(closeBResult.ok, isTrue);
    expect(lockOwners, contains('close:close-B'));

    // Now expired close A resumes -> MUST NOT send ACK AND MUST NOT release `close:close-B`!
    flushAGate.complete();
    final closeAResult = await closeAFuture.timeout(
      const Duration(seconds: 3),
      onTimeout: () => throw TimeoutException('stuck waiting closeAFuture'),
    );
    expect(closeAResult.sentAck, isFalse);
    expect(lockOwners, contains('close:close-B'));

    // Clean up B lock before testing R4-M09A sticker failure propagation.
    bridge.debugNotifyCloseCancelled('close-B');
    expect(lockOwners, isEmpty);

    // R4-M09A: In-flight failing `saveStickerLibrary` MUST cause close handshake
    // to fail (`ok == false`) instead of silently succeeding.
    final stickerGate = Completer<void>();
    final stickerEntered = Completer<void>();
    debugSaveStickerLibraryOverride = (_) async {
      if (!stickerEntered.isCompleted) stickerEntered.complete();
      await stickerGate.future;
      throw StateError('simulated sticker disk failure');
    };
    final failingStickerSave = saveStickerLibrary([
      StickerAsset(
        id: 'stk-r4-m09a',
        name: '测试表情包',
        category: '默认',
        bytes: Uint8List.fromList([1, 2, 3]),
        createdAt: DateTime.utc(2026),
      ),
    ]);
    await stickerEntered.future.timeout(
      const Duration(seconds: 3),
      onTimeout: () => throw TimeoutException('stuck waiting stickerEntered'),
    );
    final closeCFuture = bridge.debugRunBeforeClose('close-C');
    await Future<void>.delayed(const Duration(milliseconds: 15));
    stickerGate.complete();
    await expectLater(failingStickerSave, throwsStateError);
    final closeCResult = await closeCFuture.timeout(
      const Duration(seconds: 3),
      onTimeout: () => throw TimeoutException('stuck waiting closeCFuture'),
    );
    expect(closeCResult.sentAck, isTrue);
    expect(closeCResult.ok, isFalse);
    expect(closeCResult.error, contains('simulated sticker disk failure'));
    expect(lockOwners, isEmpty);
  });

  testWidgets(
      'Round 4 (R4-L05): AiBubblePolicyDialog "全选" keeps explicit allowlist mode and preserves uninstalled custom IDs',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r4_l05_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    bubbleLib.debugReset();
    bubbleLib.debugSaveOverride = (_) async {};
    addTearDown(() {
      bubbleLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final img = await tester.runAsync(() => _makeSolidImage(24, 24));
    addTearDown(() => img!.image.dispose());
    await tester.runAsync(() async {
      await bubbleLib.ensureLoaded();
      await bubbleLib.upsert(CustomBubbleStyle(
        id: 'cb-installed-1',
        name: '已安装气泡',
        bytes: img!.bytes,
        imageWidth: 24,
        imageHeight: 24,
        allowAiUse: true,
        createdAt: DateTime.utc(2026),
      ));
    });

    const initial = AppSettings(
      aiBubblePolicy: AiBubblePolicy(
        allowedBuiltinShapeNames: ['ellipse'],
        allowedCustomBubbleIds: ['cb-uninstalled-keep'],
      ),
    );
    await tester.runAsync(() => saveAppSettings(initial));
    AppSettings? dialogResult;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                dialogResult = await showAiBubblePolicyDialog(context, initial);
              },
              child: const Text('打开策略'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开策略'));
    await tester.pumpAndSettle();

    // Tap "全选" when policy is already explicit (`['cb-uninstalled-keep']`) and
    // all installed styles have `allowAiUse == true`.
    await tester.tap(find.byKey(const ValueKey('ai-policy-preset-select-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-policy-save')));
    await tester.pump();
    for (var i = 0; i < 40 && dialogResult == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();

    expect(dialogResult, isNotNull);
    final savedIds = dialogResult!.aiBubblePolicy.allowedCustomBubbleIds;
    expect(savedIds, isNotNull);
    expect(savedIds, containsAll(['cb-uninstalled-keep', 'cb-installed-1']));
  });

  testWidgets(
      'Round 4 (R4-H01 & R4-H02): missing placed-image enters read-only protection, blocks MCP edits, and undo after history restore restores protection without overwriting disk',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r4_h01_h02_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    CustomBubbleLibrary.instance.debugSaveOverride = (_) async {};
    CustomTailLibrary.instance.debugSaveOverride = (_) async {};
    addTearDown(() {
      CustomBubbleLibrary.instance.debugSaveOverride = null;
      CustomTailLibrary.instance.debugSaveOverride = null;
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pageBg = await tester.runAsync(
      () => _makeSolidImage(200, 200, color: const Color(0xffffffff)),
    );
    final stickerOk = await tester.runAsync(
      () => _makeSolidImage(24, 24, color: const Color(0xff00aa00)),
    );
    addTearDown(() {
      pageBg!.image.dispose();
      stickerOk!.image.dispose();
    });

    late String projectId;
    await tester.runAsync(() async {
      final created = await store_io.createLocalProject('只读保护回归工程');
      projectId = created.id;
      await store_io.saveLocalProjectImage(projectId, 'p1', pageBg!.bytes);
      await store_io.saveLocalProjectAsset(projectId, 'stk-ok', stickerOk!.bytes);

      // Version 1 (healthy history version encoded with genuine codec format)
      final healthyBubble = BubblePlacement(
        caption: const CaptionLine(
          speaker: '',
          text: '健康历史版',
          bubbleId: 'b-healthy',
        ),
        x: 20,
        y: 20,
        width: 100,
        height: 60,
      );
      final healthyPage = ImagePage(
        pageId: 'p1',
        name: '01.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 200,
        originalHeight: 200,
      )
        ..captions = [healthyBubble.caption]
        ..placements = [healthyBubble]
        ..placedImages = [
          PlacedImage(
            id: 'stk-ok',
            name: 'ok.png',
            bytes: stickerOk.bytes,
            image: stickerOk.image.clone(),
            x: 10,
            y: 10,
            width: 24,
            height: 24,
          ),
        ];
      final healthyManifest = encodeProjectManifest(
        [healthyPage],
        buildBcsScript([healthyPage]),
        revision: 1,
      );
      healthyPage.dispose();
      await store_io.saveLocalProjectManifest(
        projectId,
        '只读保护回归工程',
        healthyManifest,
        revision: 1,
        recordHistory: true,
      );

      // Version 2 (current primary manifest references missing asset `stk-missing`)
      final incompleteBubble = BubblePlacement(
        caption: const CaptionLine(
          speaker: '',
          text: '残缺当前版',
          bubbleId: 'b-incomplete',
        ),
        x: 20,
        y: 20,
        width: 100,
        height: 60,
      );
      final incompletePage = ImagePage(
        pageId: 'p1',
        name: '01.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 200,
        originalHeight: 200,
      )
        ..captions = [incompleteBubble.caption]
        ..placements = [incompleteBubble]
        ..placedImages = [
          PlacedImage(
            id: 'stk-missing',
            name: 'missing.png',
            bytes: stickerOk.bytes,
            image: stickerOk.image.clone(),
            x: 10,
            y: 10,
            width: 24,
            height: 24,
          ),
        ];
      final incompleteManifest = encodeProjectManifest(
        [incompletePage],
        buildBcsScript([incompletePage]),
        revision: 2,
      );
      incompletePage.dispose();
      await store_io.saveLocalProjectManifest(
        projectId,
        '只读保护回归工程',
        incompleteManifest,
        revision: 2,
        recordHistory: false,
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: WorkspaceScreen(
          projectId: projectId,
          projectName: '只读保护回归工程',
          onExitToProjects: () {},
        ),
      ),
    );
    // Wait for async project load to complete.
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find
          .byKey(const ValueKey('workspace-readonly-protection-banner'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }

    // R4-H02: Banner & read-only status must be visible; mutating MCP command
    // must be rejected while get_app_state reports readOnlyProtected=true!
    expect(
      find.byKey(const ValueKey('workspace-readonly-protection-banner')),
      findsOneWidget,
    );
    expect(find.text('只读保护（未覆盖原工程）'), findsWidgets);

    final stateBefore = await tester.runAsync(
      () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
    );
    expect(stateBefore?['overwriteSaveBlocked'], isTrue);
    expect(stateBefore?['readOnlyProtected'], isTrue);

    Object? mcpAddError;
    await tester.runAsync(() async {
      try {
        await McpBridgeController.instance
            .executeCommand('add_bubble', {'text': '试图修改只读工程'});
      } catch (e) {
        mcpAddError = e;
      }
    });
    expect(mcpAddError, isA<StateError>());

    // R4-H01: Open "恢复历史版本" from the banner and restore healthy Version 1.
    await tester.tap(find.text('恢复历史版本'));
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find.text('保存版本历史').evaluate().isNotEmpty) break;
    }
    expect(find.text('保存版本历史'), findsOneWidget);
    await tester.tap(find.byType(ListTile).first);
    await tester.pump();
    Uint8List? manifestAfterRestore;
    Map<String, dynamic>? stateAfterRestore;
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      manifestAfterRestore = await tester.runAsync<Uint8List?>(
        () => store_io.loadLocalProjectManifest(projectId),
      );
      stateAfterRestore = await tester.runAsync(
        () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
      );
      if (manifestAfterRestore != null &&
          utf8.decode(manifestAfterRestore).contains('健康历史版') &&
          stateAfterRestore?['dirty'] == false &&
          stateAfterRestore?['switching'] == false) {
        break;
      }
    }
    expect(stateAfterRestore?['switching'], isFalse, reason: 'stateAfterRestore=$stateAfterRestore');
    expect(stateAfterRestore?['dirty'], isFalse, reason: 'stateAfterRestore=$stateAfterRestore');
    expect(
      find.byKey(const ValueKey('workspace-readonly-protection-banner')),
      findsNothing,
    );
    expect(utf8.decode(manifestAfterRestore!), contains('健康历史版'));

    // Now undo via workspace history (Ctrl+Z equivalent): MUST re-engage
    // read-only protection immediately, keep `dirty == false`, and NEVER
    // overwrite disk with the incomplete state!
    await tester.runAsync(
      () => McpBridgeController.instance.executeCommand('undo', const {}),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('workspace-readonly-protection-banner')),
      findsOneWidget,
    );
    final stateAfterUndo = await tester.runAsync(
      () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
    );
    expect(stateAfterUndo?['overwriteSaveBlocked'], isTrue);
    expect(stateAfterUndo?['dirty'], isFalse);

    final manifestAfterUndo = await tester.runAsync<Uint8List?>(
      () => store_io.loadLocalProjectManifest(projectId),
    );
    // Healthy manifest on disk MUST NOT be overwritten by the incomplete state!
    expect(utf8.decode(manifestAfterUndo!), contains('健康历史版'));
    expect(utf8.decode(manifestAfterUndo), isNot(contains('残缺当前版')));

    // Unmount cleanly so dispose() runs without throwing or writing back.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test(
      'Round 5 (H-04 & M-10): project_store_io preserves .bak history snapshots on corrupt primary catalog and guards .bak against structurally invalid manifest',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r5_h04_m10_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    addTearDown(() {
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final created = await store_io.createLocalProject('历史保护工程');
    final projectId = created.id;

    Uint8List makeManifestBytes(int rev, String label) =>
        Uint8List.fromList(utf8.encode(jsonEncode({
          'format': 'bubble-caption-studio-manifest',
          'schemaVersion': 3,
          'revision': rev,
          'pages': [
            {
              'pageId': 'p1',
              'name': '$label.png',
              'originalWidth': 100,
              'originalHeight': 100,
              'captions': const [],
              'placements': const [],
              'placedImages': const [],
            },
          ],
          'script': '',
        })));

    // Record V0 and V1 so history/catalog.json and .bak both exist with V0.
    final v0Bytes = makeManifestBytes(1, 'v0');
    final v1Bytes = makeManifestBytes(2, 'v1');
    final v2Bytes = makeManifestBytes(3, 'v2');
    await store_io.saveLocalProjectManifest(
      projectId,
      '历史保护工程',
      v0Bytes,
      revision: 1,
      recordHistory: true,
    );
    await store_io.saveLocalProjectManifest(
      projectId,
      '历史保护工程',
      v1Bytes,
      revision: 2,
      recordHistory: true,
    );
    // Record a 3rd distinct version to rotate catalog.json.bak containing [V1, V0].
    final v1bBytes = makeManifestBytes(20, 'v1b');
    await store_io.saveLocalProjectManifest(
      projectId,
      '历史保护工程',
      v1bBytes,
      revision: 20,
      recordHistory: true,
    );

    final v0Id = projectVersionIdForBytes(v0Bytes, revision: 1);
    final v1Id = projectVersionIdForBytes(v1Bytes, revision: 2);
    final projDir = Directory(
      '${tempDir.path}${Platform.pathSeparator}projects${Platform.pathSeparator}$projectId',
    );
    final historyDir = Directory('${projDir.path}${Platform.pathSeparator}history');
    final historyCatalog =
        File('${historyDir.path}${Platform.pathSeparator}catalog.json');
    final historyCatalogBak =
        File('${historyDir.path}${Platform.pathSeparator}catalog.json.bak');
    final v0File = File('${historyDir.path}${Platform.pathSeparator}$v0Id.json');
    expect(v0File.existsSync(), isTrue);

    // Construct exact H-04 counterexample:
    // Healthy .bak has [V1, V0], while primary catalog.json has [V1, null].
    final bakJson = jsonDecode(await historyCatalogBak.readAsString())
        as Map<String, dynamic>;
    final existingVersions =
        (bakJson['versions'] as List).cast<Map<String, dynamic>>();
    final v1Entry =
        existingVersions.firstWhere((v) => v['id'] == v1Id);
    final v0Entry =
        existingVersions.firstWhere((v) => v['id'] == v0Id);
    await historyCatalogBak.writeAsString(jsonEncode({
      'format': 'bubble-caption-studio-history',
      'schemaVersion': 1,
      'versions': [v1Entry, v0Entry],
    }));
    await historyCatalog.writeAsString(jsonEncode({
      'format': 'bubble-caption-studio-history',
      'schemaVersion': 1,
      'versions': [v1Entry, null],
    }));

    // Recording V2 MUST NOT rotate invalid primary into .bak AND MUST preserve
    // V0 snapshot file still referenced by healthy .bak!
    await store_io.saveLocalProjectManifest(
      projectId,
      '历史保护工程',
      v2Bytes,
      revision: 3,
      recordHistory: true,
    );
    expect(v0File.existsSync(), isTrue);
    final bakAfter = jsonDecode(await historyCatalogBak.readAsString())
        as Map<String, dynamic>;
    final bakIdsAfter = (bakAfter['versions'] as List)
        .map((e) => (e as Map<String, dynamic>)['id'])
        .toList();
    expect(bakIdsAfter, contains(v0Id));

    // M-10: Structurally invalid primary manifest (`pages: null`) MUST fall back
    // to healthy `.bak` on read, and subsequent write MUST NOT rotate the
    // structurally invalid primary into `.bak`!
    final manifestFile =
        File('${projDir.path}${Platform.pathSeparator}manifest.json');
    final manifestBak =
        File('${projDir.path}${Platform.pathSeparator}manifest.json.bak');
    expect(manifestBak.existsSync(), isTrue);
    final healthyBakContent = await manifestBak.readAsString();
    await manifestFile.writeAsString(jsonEncode({
      'format': 'bubble-caption-studio-manifest',
      'schemaVersion': 3,
      'pages': null,
    }));
    final loaded = await store_io.loadLocalProjectManifest(projectId);
    expect(loaded, isNotNull);
    final loadedMap = jsonDecode(utf8.decode(loaded!)) as Map<String, dynamic>;
    expect(loadedMap['pages'], isA<List>());

    // Next save must keep healthy `.bak` intact (never overwrite `.bak` with `pages: null`).
    await store_io.saveLocalProjectManifest(
      projectId,
      '历史保护工程',
      makeManifestBytes(4, 'v4'),
      revision: 4,
      recordHistory: false,
    );
    final bakAfterStructSave = await manifestBak.readAsString();
    expect(bakAfterStructSave, healthyBakContent);
    expect(
      (jsonDecode(bakAfterStructSave) as Map<String, dynamic>)['pages'],
      isA<List>(),
    );
  });

  test(
      'Round 5 (M-07 & M-11): Pass 2 accepts 3rd-page inline bytes despite ambiguous ID; non-Map placedImages triggers hasIncompleteAssets and non-Map pages throws',
      () async {
    final bg1 = await _makeSolidImage(64, 64, color: const Color(0xffffffff));
    final stkA = await _makeSolidImage(16, 16, color: const Color(0xffff0000));
    final stkB = await _makeSolidImage(16, 16, color: const Color(0xff00ff00));
    final stkC = await _makeSolidImage(16, 16, color: const Color(0xff0000ff));
    addTearDown(() {
      bg1.image.dispose();
      stkA.image.dispose();
      stkB.image.dispose();
      stkC.image.dispose();
    });

    // M-07: P1 and P2 both use `logo` with different bytes -> `logo` is ambiguous.
    // P3 in edit layer ALSO uses `id: 'logo'`, but WITH explicit inline `bytes`!
    // Pass 2 MUST succeed using P3's inline bytes and remap cleanly.
    final pages = [
      ImagePage(
        pageId: 'p1',
        name: '1.png',
        bytes: bg1.bytes,
        image: bg1.image.clone(),
        originalWidth: 64,
        originalHeight: 64,
      )..placedImages = [
          PlacedImage(
            id: 'logo',
            name: 'a.png',
            bytes: stkA.bytes,
            image: stkA.image.clone(),
            x: 0,
            y: 0,
            width: 16,
            height: 16,
          ),
        ],
      ImagePage(
        pageId: 'p2',
        name: '2.png',
        bytes: bg1.bytes,
        image: bg1.image.clone(),
        originalWidth: 64,
        originalHeight: 64,
      )..placedImages = [
          PlacedImage(
            id: 'logo-2',
            name: 'b.png',
            bytes: stkB.bytes,
            image: stkB.image.clone(),
            x: 0,
            y: 0,
            width: 16,
            height: 16,
          ),
        ],
      ImagePage(
        pageId: 'p3',
        name: '3.png',
        bytes: bg1.bytes,
        image: bg1.image.clone(),
        originalWidth: 64,
        originalHeight: 64,
      ),
    ];
    addTearDown(() {
      for (final p in pages) {
        p.dispose();
      }
    });

    final editsBytes = Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': 5,
      'script': '',
      'pages': [
        {
          'pageId': 'p1',
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {
              'id': 'logo',
              'name': 'a.png',
              'x': 0,
              'y': 0,
              'width': 16,
              'height': 16,
            },
          ],
        },
        {
          'pageId': 'p2',
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {
              'id': 'logo',
              'name': 'b.png',
              'x': 0,
              'y': 0,
              'width': 16,
              'height': 16,
            },
          ],
        },
        {
          'pageId': 'p3',
          'captions': const [],
          'placements': const [],
          'placedImages': [
            {
              'id': 'logo',
              'name': 'c.png',
              'bytes': base64Encode(stkC.bytes),
              'x': 4,
              'y': 4,
              'width': 16,
              'height': 16,
            },
          ],
        },
      ],
    })));

    final applied = await applyProjectEdits(
      editsBytes,
      pages,
      projectRevision: 4,
      placedImageIdRemapByPage: const {
        'p1': {'logo': 'logo'},
        'p2': {'logo': 'logo-2'},
      },
      ambiguousPlacedImageIds: const {'logo'},
    );
    expect(pages[2].placedImages.length, 1);
    expect(pages[2].placedImages.single.bytes, orderedEquals(stkC.bytes));
    expect(pages[2].placedImages.single.id, isNot('logo'));
    expect(applied.unpersistedPlacedImageIds,
        contains(pages[2].placedImages.single.id));

    // M-11a: Non-Map entry inside `placedImages` MUST set `hasIncompleteAssets`.
    final malformedPlacedImagesProject = Uint8List.fromList(utf8.encode(
      jsonEncode({
        'format': 'bubble-caption-studio',
        'schemaVersion': 3,
        'pages': [
          {
            'pageId': 'p1',
            'name': '1.png',
            'sourceImage': base64Encode(bg1.bytes),
            'originalWidth': 64,
            'originalHeight': 64,
            'captions': const [],
            'placements': const [],
            'placedImages': ['not-a-map'],
          },
        ],
        'script': '',
      }),
    ));
    final decodedBadSticker = await decodeProject(
      malformedPlacedImagesProject,
      registerEmbedded: false,
    );
    addTearDown(() {
      for (final p in decodedBadSticker.pages) {
        p.dispose();
      }
    });
    expect(decodedBadSticker.hasIncompleteAssets, isTrue);
    expect(decodedBadSticker.failedPlacedImageWarnings, isNotEmpty);

    // M-11b: Non-Map entry inside `pages` MUST throw FormatException (never skip).
    final malformedPagesProject = Uint8List.fromList(utf8.encode(
      jsonEncode({
        'format': 'bubble-caption-studio',
        'schemaVersion': 3,
        'pages': [
          'corrupt-page',
          {
            'pageId': 'p1',
            'name': '1.png',
            'sourceImage': base64Encode(bg1.bytes),
            'originalWidth': 64,
            'originalHeight': 64,
            'captions': const [],
            'placements': const [],
            'placedImages': const [],
          },
        ],
        'script': '',
      }),
    ));
    await expectLater(
      decodeProject(malformedPagesProject, registerEmbedded: false),
      throwsFormatException,
    );
  });

  test(
      'Round 5 (M-08, M-09 & M-17): canonical recipe key order; tail restore reverses combo overwrite; bubble restore revives reverted tail; preview clones image safely',
      () async {
    final img1 = await _makeSolidImage(48, 48, color: const Color(0xff2266cc));
    final img2 = await _makeSolidImage(48, 48, color: const Color(0xffcc2266));
    addTearDown(() {
      img1.image.dispose();
      img2.image.dispose();
    });

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r5_m08_m09_m17_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    final bridge = McpBridgeController.instance;
    bubbleLib.debugReset();
    tailLib.debugClear();
    bridge.debugClearCheckpoints();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};
    addTearDown(() {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      tailLib.debugClear();
      bridge.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    // === M-08: Reordered editorRecipe keys in share pack treated as no-op ===
    final bubbleY = CustomBubbleStyle(
      id: 'cb-r5-m08-y',
      name: '既有气泡Y',
      bytes: img1.bytes,
      imageWidth: 48,
      imageHeight: 48,
      editorRecipe: const {'alpha': 1, 'beta': {'x': 10, 'y': 20}},
      createdAt: DateTime.utc(2026),
    );
    await bubbleLib.upsert(bubbleY);
    final bubbleX = CustomBubbleStyle(
      id: 'cb-r5-m08-x',
      name: '新增气泡X',
      bytes: img2.bytes,
      imageWidth: 48,
      imageHeight: 48,
      createdAt: DateTime.utc(2026),
    );
    final bubbleYReordered = bubbleY.copyWith(
      editorRecipe: const {'beta': {'y': 20, 'x': 10}, 'alpha': 1},
    );
    final packJson = encodeCustomBubbleShareBundle([bubbleX, bubbleYReordered]);
    await bridge.executeCommand(
      'import_custom_bubble_pack',
      {'packJson': packJson},
      activityId: 'act-r5-m08-pack',
    );
    await bubbleLib.upsert(bubbleX.copyWith(name: '人工改X'));
    await bubbleLib.upsert(bubbleY.copyWith(name: '人工改Y'));
    await bridge.revertActivity('act-r5-m08-pack', forceOverwrite: true);
    expect(bubbleLib.styleFor('cb-r5-m08-x'), isNull);
    expect(bubbleLib.styleFor('cb-r5-m08-y')?.name, '人工改Y');

    // === M-09 ①: Tail X(v1) -> Combo B overwrites X(v2) -> restoreActivity(X) ===
    bubbleLib.debugReset();
    tailLib.debugClear();
    bridge.debugClearCheckpoints();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};

    await bridge.executeCommand(
      'create_custom_tail',
      {'id': 'ct-r5-m09-x', 'name': '尾巴X-v1'},
      activityId: 'act-r5-m09-x1',
    );
    expect(tailLib.styleFor('ct-r5-m09-x')?.name, '尾巴X-v1');

    final overwrittenTail = CustomTailStyle(
      id: 'ct-r5-m09-x',
      name: '尾巴X-v2',
      kind: CustomTailKind.vector,
      createdAt: DateTime.utc(2026),
    );
    final comboBubble = CustomBubbleStyle(
      id: 'cb-r5-m09-combo',
      name: '组合B',
      bytes: img1.bytes,
      imageWidth: 48,
      imageHeight: 48,
      supportsTail: true,
      defaultTailStyle: TailStyle.custom,
      defaultCustomTailStyleId: 'ct-r5-m09-x',
      createdAt: DateTime.utc(2026),
    );
    await bridge.executeCommand(
      'import_custom_bubble_pack',
      {
        'packJson': encodeCustomBubbleShareBundle(
          [comboBubble],
          extraTails: [overwrittenTail],
        ),
      },
      activityId: 'act-r5-m09-combo',
    );
    expect(tailLib.styleFor('ct-r5-m09-x')?.name, '尾巴X-v2');
    expect(bubbleLib.styleFor('cb-r5-m09-combo'), isNotNull);

    // Restore back to right after X(v1): MUST reverse combo B AND restore X(v1)!
    await bridge.restoreActivity('act-r5-m09-x1');
    expect(tailLib.styleFor('ct-r5-m09-x')?.name, '尾巴X-v1');
    expect(bubbleLib.styleFor('cb-r5-m09-combo'), isNull);
    expect(bridge.checkpointFor('act-r5-m09-combo')?.reverted, isTrue);

    // === M-09 ②: Tail T -> Bubble B refs T -> revert T -> restoreActivity(B) ===
    bubbleLib.debugReset();
    tailLib.debugClear();
    bridge.debugClearCheckpoints();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};

    await bridge.executeCommand(
      'create_custom_tail',
      {'id': 'ct-r5-m09-t', 'name': '前置尾巴T'},
      activityId: 'act-r5-m09-t',
    );
    await bridge.executeCommand(
      'create_custom_bubble_from_recipe',
      {
        'id': 'cb-r5-m09-b',
        'name': '依赖T的气泡B',
        'supportsTail': true,
        'defaultTailStyle': 'custom',
        'defaultCustomTailStyleId': 'ct-r5-m09-t',
      },
      activityId: 'act-r5-m09-b',
    );
    await bridge.revertActivity('act-r5-m09-t');
    expect(tailLib.styleFor('ct-r5-m09-t'), isNull);
    expect(bubbleLib.styleFor('cb-r5-m09-b'), isNull);
    expect(bridge.checkpointFor('act-r5-m09-t')?.reverted, isTrue);
    expect(bridge.checkpointFor('act-r5-m09-b')?.reverted, isTrue);

    // Directly restoring B MUST atomically revive its prerequisite tail T too!
    await bridge.restoreActivity('act-r5-m09-b');
    expect(bubbleLib.styleFor('cb-r5-m09-b'), isNotNull);
    expect(tailLib.styleFor('ct-r5-m09-t'), isNotNull);
    expect(bridge.checkpointFor('act-r5-m09-t')?.reverted, isFalse);
    expect(bridge.checkpointFor('act-r5-m09-b')?.reverted, isFalse);

    // === M-17: preview_custom_bubble survives concurrent style overwrite ===
    await bubbleLib.upsert(CustomBubbleStyle(
      id: 'cb-r5-m17-prev',
      name: '预览气泡',
      bytes: img1.bytes,
      imageWidth: 48,
      imageHeight: 48,
      createdAt: DateTime.utc(2026),
    ));
    final previewFuture = bridge.executeCommand(
      'preview_custom_bubble',
      {'styleId': 'cb-r5-m17-prev', 'text': '预览测试'},
    );
    // Immediately replace the style while preview is awaiting fonts/rendering.
    await bubbleLib.upsert(CustomBubbleStyle(
      id: 'cb-r5-m17-prev',
      name: '预览气泡-新',
      bytes: img2.bytes,
      imageWidth: 48,
      imageHeight: 48,
      createdAt: DateTime.utc(2026),
    ));
    final previewRes = await previewFuture;
    expect(previewRes['pngBase64'], isA<String>());
    expect((previewRes['pngBase64'] as String).isNotEmpty, isTrue);
  });

  test(
      'Round 5 (M-12 & M-15): sticky sticker failure persists across close attempts until next save succeeds; close re-flushes workspace when library update dirties it',
      () async {
    final bridge = McpBridgeController.instance;
    addTearDown(() {
      debugSaveStickerLibraryOverride = null;
      debugClearStickerSaveError();
    });

    // === M-12: Sticky sticker failure ===
    debugSaveStickerLibraryOverride = (_) async {
      throw StateError('disk full for sticker library');
    };
    await expectLater(
      saveStickerLibrary([
        StickerAsset(
          id: 'stk-m12',
          name: 's',
          category: '默认',
          bytes: Uint8List.fromList([1, 2, 3]),
          createdAt: DateTime.utc(2026),
        ),
      ]),
      throwsStateError,
    );
    // Close attempt 1 MUST fail even after the write future already finished!
    await expectLater(
      waitForPendingStickerMutations(propagateError: true),
      throwsStateError,
    );
    // Close attempt 2 MUST STILL fail (sticky across repeated close attempts)!
    await expectLater(
      waitForPendingStickerMutations(propagateError: true),
      throwsStateError,
    );
    // Subsequent successful save clears the sticky failure.
    debugSaveStickerLibraryOverride = (_) async {};
    await saveStickerLibrary(const []);
    await waitForPendingStickerMutations(propagateError: true);

    // === M-15 & M6-13: Fixed-point close drain flushes in-flight store writes AND rejects brand-new writes ===
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r5_m15_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final flushCalls = <String>[];
    final token = Object();
    final bubbleLib = CustomBubbleLibrary.instance;
    bubbleLib.debugReset();
    var slowSaveGate = Completer<void>();
    bubbleLib.debugSaveOverride = (_) => slowSaveGate.future;
    final img = await _makeSolidImage(16, 16);
    addTearDown(() {
      bridge.debugNotifyCloseCancelled('close-m15');
      img.image.dispose();
      bubbleLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    Object? lateWriteDuringCloseError;
    // Start an in-flight bubble upsert BEFORE close begins; release it shortly
    // after close starts so fixed-point draining must await it + re-flush!
    final preCloseUpsert = bubbleLib.upsert(CustomBubbleStyle(
      id: 'cb-r5-m15',
      name: '关闭前发起的在途气泡',
      bytes: img.bytes,
      imageWidth: 16,
      imageHeight: 16,
      createdAt: DateTime.utc(2026),
    ));
    unawaited(Future<void>.delayed(const Duration(milliseconds: 20))
        .then((_) => slowSaveGate.complete()));

    Future<void> closeSilently() async {}
    Future<void> flushBeforeSwitch({
      bool lockAfterFlush = false,
      String? lockOwner,
    }) async {
      flushCalls.add('$lockAfterFlush:${lockOwner ?? ""}');
      if (flushCalls.length == 1) {
        // M6-13: Brand-new dialog writes arriving DURING close MUST be rejected!
        try {
          await bubbleLib.upsert(CustomBubbleStyle(
            id: 'cb-r6-late-rejected',
            name: '关闭期间新提交的气泡',
            bytes: img.bytes,
            imageWidth: 16,
            imageHeight: 16,
            createdAt: DateTime.utc(2026),
          ));
        } catch (err) {
          lateWriteDuringCloseError = err;
        }
      }
    }

    void unlockSwitch({String? lockOwner}) {}
    bridge.registerWorkspaceLifecycle(
      closeSilently: closeSilently,
      flushBeforeSwitch: flushBeforeSwitch,
      unlockSwitch: unlockSwitch,
      token: token,
    );
    addTearDown(() {
      bridge.unregisterWorkspaceLifecycle(
        closeSilently,
        flushBeforeSwitch: flushBeforeSwitch,
        unlockSwitch: unlockSwitch,
        token: token,
      );
    });

    final closeRes = await bridge.debugRunBeforeClose('close-m15');
    await preCloseUpsert;
    expect(closeRes.ok, isTrue);
    expect(lateWriteDuringCloseError, isA<StateError>());
    expect(bubbleLib.styleFor('cb-r5-m15'), isNotNull);
    expect(bubbleLib.styleFor('cb-r6-late-rejected'), isNull);
    // Fixed-point drain must run at least 2 passes: pass 0 saw revision bump
    // from the pre-close in-flight upsert, pass 1 confirmed clean fixed point!
    expect(flushCalls.length, greaterThanOrEqualTo(2));
    expect(flushCalls[0], 'true:close:close-m15');
    expect(flushCalls[1], 'true:close:close-m15');

    // Cancelling close re-opens global write gates cleanly.
    bridge.debugNotifyCloseCancelled('close-m15');
    bubbleLib.debugSaveOverride = (_) async {};
    await bubbleLib.upsert(CustomBubbleStyle(
      id: 'cb-r6-after-cancel',
      name: '取消关闭后可正常写入',
      bytes: img.bytes,
      imageWidth: 16,
      imageHeight: 16,
      createdAt: DateTime.utc(2026),
    ));
    expect(bubbleLib.styleFor('cb-r6-after-cancel'), isNotNull);
  });

  testWidgets(
      'Round 5 (H-01, M-01, M-03, M-04, M-16): real WorkspaceScreen blocks rollback to incomplete state, _moveLayer, AI timeline revert/restore; creates undo for recipe-only history diff; unregisters cleanly on dispose',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r5_ws_e2e_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    CustomBubbleLibrary.instance.debugSaveOverride = (_) async {};
    CustomTailLibrary.instance.debugSaveOverride = (_) async {};
    McpBridgeController.instance.debugClearCheckpoints();
    addTearDown(() {
      CustomBubbleLibrary.instance.debugSaveOverride = null;
      CustomTailLibrary.instance.debugSaveOverride = null;
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      McpBridgeController.instance.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pageBg = await tester.runAsync(
      () => _makeSolidImage(200, 200, color: const Color(0xffffffff)),
    );
    final stickerOk = await tester.runAsync(
      () => _makeSolidImage(24, 24, color: const Color(0xff00aa00)),
    );
    final customPng = await tester.runAsync(
      () => _makeSolidImage(32, 32, color: const Color(0xff3366ff)),
    );
    addTearDown(() {
      pageBg!.image.dispose();
      stickerOk!.image.dispose();
      customPng!.image.dispose();
    });

    late String projectId;
    await tester.runAsync(() async {
      final created = await store_io.createLocalProject('第5轮工作区回归');
      projectId = created.id;
      await store_io.saveLocalProjectImage(projectId, 'p1', pageBg!.bytes);
      await store_io.saveLocalProjectAsset(
          projectId, 'stk-ok', stickerOk!.bytes);

      // Healthy Version 1: embedded bubble with recipe v1
      final bubbleV1 = CustomBubbleStyle(
        id: 'cb-r5-emb',
        name: '嵌入气泡',
        bytes: customPng!.bytes,
        imageWidth: 32,
        imageHeight: 32,
        editorRecipe: const {'strokeWidth': 2, 'cornerRadius': 8},
        createdAt: DateTime.utc(2026),
      );
      final b1 = BubblePlacement(
        caption: const CaptionLine(speaker: '', text: '第一层', bubbleId: 'b1'),
        x: 20,
        y: 20,
        width: 100,
        height: 60,
        shape: BubbleShape.custom,
        customBubbleStyleId: 'cb-r5-emb',
      );
      final b2 = BubblePlacement(
        caption: const CaptionLine(speaker: '', text: '第二层', bubbleId: 'b2'),
        x: 40,
        y: 90,
        width: 100,
        height: 60,
      );
      final healthyPage1 = ImagePage(
        pageId: 'p1',
        name: '01.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 200,
        originalHeight: 200,
      )
        ..captions = [b1.caption, b2.caption]
        ..placements = [b1, b2]
        ..placedImages = [
          PlacedImage(
            id: 'stk-ok',
            name: 'ok.png',
            bytes: stickerOk.bytes,
            image: stickerOk.image.clone(),
            x: 10,
            y: 10,
            width: 24,
            height: 24,
          ),
        ];
      final assets = DocumentAssetPool();
      final healthyDoc = ProjectDocument.capture(
        [healthyPage1],
        assets,
        revision: 1,
        script: buildBcsScript([healthyPage1]),
        selectedPage: 0,
        selectedBubble: 0,
        fonts: const {},
      );
      final v1Manifest = encodeProjectManifestFromDocument(
        healthyDoc,
        revision: 1,
        embeddedBubbleStylesOverride: {bubbleV1.id: bubbleV1},
      );
      // Healthy Version 2 (M-16): IDENTICAL pages/script/PNG, ONLY editorRecipe differs!
      final bubbleV2 = bubbleV1.copyWith(
        editorRecipe: const {'strokeWidth': 6, 'cornerRadius': 24},
      );
      final v2Manifest = encodeProjectManifestFromDocument(
        healthyDoc,
        revision: 2,
        embeddedBubbleStylesOverride: {bubbleV2.id: bubbleV2},
      );
      assets.dispose();
      healthyPage1.dispose();

      // Incomplete History Version 3: missing placed image `stk-bad-hist`
      final badPage = ImagePage(
        pageId: 'p1',
        name: '01.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 200,
        originalHeight: 200,
      )
        ..captions = [b1.caption, b2.caption]
        ..placements = [b1, b2]
        ..placedImages = [
          PlacedImage(
            id: 'stk-bad-hist',
            name: 'bad.png',
            bytes: stickerOk.bytes,
            image: stickerOk.image.clone(),
            x: 10,
            y: 10,
            width: 24,
            height: 24,
          ),
        ];
      final v3BadManifest = encodeProjectManifest(
        [badPage],
        buildBcsScript([badPage]),
        revision: 3,
      );
      badPage.dispose();

      // Save V1 (healthy), V2 (healthy recipe diff), V3 (incomplete history)
      await store_io.saveLocalProjectManifest(
        projectId,
        '第5轮工作区回归',
        v1Manifest,
        revision: 1,
        recordHistory: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await store_io.saveLocalProjectManifest(
        projectId,
        '第5轮工作区回归',
        v2Manifest,
        revision: 2,
        recordHistory: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await store_io.saveLocalProjectManifest(
        projectId,
        '第5轮工作区回归',
        v3BadManifest,
        revision: 3,
        recordHistory: true,
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: WorkspaceScreen(
          projectId: projectId,
          projectName: '第5轮工作区回归',
          onExitToProjects: () {},
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find
          .byKey(const ValueKey('workspace-readonly-protection-banner'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    expect(
      find.byKey(const ValueKey('workspace-readonly-protection-banner')),
      findsOneWidget,
    );

    // === M-01: Open "气泡编辑命令" -> "上移一层" MUST be blocked in read-only mode ===
    await tester.tap(find.byTooltip('气泡编辑命令'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('上移一层'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final stateAfterMove = await tester.runAsync(
      () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
    );
    expect(stateAfterMove?['dirty'], isFalse);
    expect(stateAfterMove?['undoDepth'], 0);

    // === Negative R4-H01: Selecting incomplete history version (first/newest) MUST fail ===
    await tester.tap(find.text('恢复历史版本'));
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find.text('保存版本历史').evaluate().isNotEmpty) break;
    }
    expect(find.text('保存版本历史'), findsOneWidget);
    // Tap newest version (index 0 = V3 incomplete)
    await tester.tap(find.byType(ListTile).at(0));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );
    await tester.pump();
    // Still in read-only protection!
    expect(
      find.byKey(const ValueKey('workspace-readonly-protection-banner')),
      findsOneWidget,
    );

    // === H-01 & M-16: Restore healthy V2 (index 1) -> rollback button MUST stay disabled ===
    await tester.tap(find.text('恢复历史版本'));
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find.text('保存版本历史').evaluate().isNotEmpty) break;
    }
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(ListTile),
    ).at(1)); // V2 (healthy, recipe strokeWidth: 6)
    await tester.pump();
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (find
          .byKey(const ValueKey('workspace-readonly-protection-banner'))
          .evaluate()
          .isEmpty) {
        final st = await tester.runAsync(
          () => McpBridgeController.instance
              .executeCommand('get_app_state', const {}),
        );
        if (st?['dirty'] == false) break;
      }
    }
    expect(
      find.byKey(const ValueKey('workspace-readonly-protection-banner')),
      findsNothing,
    );
    // H-01: Toolbar "回退到最近保存" IconButton MUST be disabled (no incomplete checkpoint)!
    final rollbackBtn = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.restore),
    );
    expect(rollbackBtn.onPressed, isNull);

    // === M-16: Restore healthy V1 (only editorRecipe differs!) -> MUST record undo step ===
    final stateBeforeV1 = await tester.runAsync(
      () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
    );
    expect(stateBeforeV1?['dirty'], isFalse);
    final undoBeforeV1 = stateBeforeV1?['undoDepth'] as int;
    // Open history via header menu -> "保存版本历史" (popup menu button with tooltip '更多操作')
    await tester.tap(find.byTooltip('更多操作').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('保存版本历史'), findsOneWidget);
    await tester.tap(find.text('保存版本历史'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 120; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.text('保存版本历史'),
          )
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    expect(find.byType(AlertDialog), findsOneWidget);
    // Tap V1 (oldest healthy version, last ListTile inside the version dialog)
    final versionTiles = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(ListTile),
    );
    expect(versionTiles, findsAtLeastNWidgets(3));
    await tester.tap(versionTiles.last);
    await tester.pump();
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      final st = await tester.runAsync(
        () => McpBridgeController.instance
            .executeCommand('get_app_state', const {}),
      );
      if ((st?['undoDepth'] as int? ?? 0) > undoBeforeV1 &&
          st?['dirty'] == false) {
        break;
      }
    }
    final stateAfterV1 = await tester.runAsync(
      () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
    );
    expect(stateAfterV1?['undoDepth'], greaterThan(undoBeforeV1));
    expect(
      CustomBubbleLibrary.instance.styleFor('cb-r5-emb')?.editorRecipe?['strokeWidth'],
      2,
    );

    // === M-03: Create AI checkpoint, undo all the way back to protected state,
    // verify AI timeline revertActivity & restoreActivity are BOTH blocked! ===
    await tester.runAsync(
      () => McpBridgeController.instance.executeCommand(
        'add_bubble',
        {'pageIndex': 0, 'text': 'AI新增'},
        activityId: 'act-r5-m03-ai',
      ),
    );
    await tester.pump();
    // Undo back through AI edit + V1 restore + V2 restore -> back to protected state!
    await tester.runAsync(
      () => McpBridgeController.instance.executeCommand('undo', {'steps': 10}),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('workspace-readonly-protection-banner')),
      findsOneWidget,
    );
    Object? revertErr;
    await tester.runAsync(() async {
      try {
        await McpBridgeController.instance.revertActivity('act-r5-m03-ai');
      } catch (e) {
        revertErr = e;
      }
    });
    expect(revertErr, isA<StateError>());
    Object? restoreErr;
    await tester.runAsync(() async {
      try {
        await McpBridgeController.instance.restoreActivity('act-r5-m03-ai');
      } catch (e) {
        restoreErr = e;
      }
    });
    expect(restoreErr, isA<StateError>());

    // === M-04: Unmount WorkspaceScreen -> token unregister MUST clear handler
    // so `get_app_state` falls back to the Project Hub cleanly! ===
    final hubToken = Object();
    Future<Map<String, dynamic>> fakeHubHandler(
      String tool,
      Map<String, dynamic> args,
    ) async =>
        {'screen': 'hub', 'projectCount': 1};
    McpBridgeController.instance
        .registerHubHandler(fakeHubHandler, token: hubToken);
    addTearDown(() => McpBridgeController.instance
        .unregisterHubHandler(fakeHubHandler, token: hubToken));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    final stateAfterUnmount = await tester.runAsync(
      () => McpBridgeController.instance
          .executeCommand('get_app_state', const {}),
    );
    expect(stateAfterUnmount?['screen'], 'hub');
  });

  test(
      'Round 6 (M6-07 A/B/C): MCP dependency graph reverses post-delete tail, rejects pruned-branch dangling ref, and aborts when history cleared while waiting for lock',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r6_m607_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    final bridge = McpBridgeController.instance;
    bubbleLib.debugReset();
    tailLib.debugClear();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};
    bridge.debugClearCheckpoints();
    addTearDown(() {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      tailLib.debugClear();
      bridge.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    // === Counterexample A: create T -> create B(ref T) -> delete B -> delete T -> restore(create B) ===
    final resT = await bridge.executeCommand(
      'create_custom_tail',
      {'name': '依赖尾T'},
      activityId: 'r6-act-create-t',
    );
    final tailId = resT['tailStyleId'] as String;
    final resB = await bridge.executeCommand(
      'create_custom_bubble_from_recipe',
      {
        'name': '引用尾T的气泡B',
        'supportsTail': true,
        'defaultTailStyle': 'custom',
        'defaultCustomTailStyleId': tailId,
      },
      activityId: 'r6-act-create-b',
    );
    final bubbleId = resB['styleId'] as String;
    await bridge.executeCommand(
      'delete_custom_bubble',
      {'styleId': bubbleId},
      activityId: 'r6-act-del-b',
    );
    await bridge.executeCommand(
      'delete_custom_tail',
      {'tailStyleId': tailId},
      activityId: 'r6-act-del-t',
    );
    expect(bubbleLib.styleFor(bubbleId), isNull);
    expect(tailLib.styleFor(tailId), isNull);

    // Restoring `create B` MUST also unwind the post-B `delete T` so T revives too!
    await bridge.restoreActivity('r6-act-create-b');
    expect(bubbleLib.styleFor(bubbleId), isNotNull);
    expect(tailLib.styleFor(tailId), isNotNull);
    expect(bubbleLib.styleFor(bubbleId)?.defaultCustomTailStyleId, tailId);

    // M7-03: Forward replay `restore(create B) -> restore(delete T)` MUST also
    // cascade the reverted `delete B` so BOTH B and T cleanly disappear again!
    await bridge.restoreActivity('r6-act-del-t');
    expect(bubbleLib.styleFor(bubbleId), isNull);
    expect(tailLib.styleFor(tailId), isNull);
    // And restoring `create B` a second time brings both back cleanly!
    await bridge.restoreActivity('r6-act-create-b');
    expect(bubbleLib.styleFor(bubbleId), isNotNull);
    expect(tailLib.styleFor(tailId), isNotNull);

    // Also test bonus `revertActivity(delete B)` after deleting B then deleting T!
    await bridge.executeCommand(
      'delete_custom_bubble',
      {'styleId': bubbleId},
      activityId: 'r6-act-del-b-2',
    );
    await bridge.executeCommand(
      'delete_custom_tail',
      {'tailStyleId': tailId},
      activityId: 'r6-act-del-t-2',
    );
    await bridge.revertActivity('r6-act-del-b-2');
    expect(bubbleLib.styleFor(bubbleId), isNotNull);
    expect(tailLib.styleFor(tailId), isNotNull);

    // === Counterexample B: create T -> create B(ref T) -> revert T (cascades B) -> create U (prunes T) -> restore B ===
    bridge.debugClearCheckpoints();
    bubbleLib.debugReset();
    tailLib.debugClear();
    final resT2 = await bridge.executeCommand(
      'create_custom_tail',
      {'name': '将被剪枝的尾T2'},
      activityId: 'r6-b-create-t2',
    );
    final tailId2 = resT2['tailStyleId'] as String;
    final resB2 = await bridge.executeCommand(
      'create_custom_bubble_from_recipe',
      {
        'name': '引用T2的气泡B2',
        'supportsTail': true,
        'defaultTailStyle': 'custom',
        'defaultCustomTailStyleId': tailId2,
      },
      activityId: 'r6-b-create-b2',
    );
    final bubbleId2 = resB2['styleId'] as String;
    await bridge.revertActivity('r6-b-create-t2');
    expect(tailLib.styleFor(tailId2), isNull);
    expect(bubbleLib.styleFor(bubbleId2), isNull);
    // Creating a new tail U prunes the reverted `customTails` checkpoint for T2!
    await bridge.executeCommand(
      'create_custom_tail',
      {'name': '新分支尾U'},
      activityId: 'r6-b-create-u',
    );
    // Restoring B2 MUST abort with StateError instead of creating a dangling ref to T2!
    await expectLater(
      bridge.restoreActivity('r6-b-create-b2'),
      throwsStateError,
    );
    expect(bubbleLib.styleFor(bubbleId2), isNull);
    expect(tailLib.styleFor(tailId2), isNull);

    // === Counterexample C: clearing history while revert waits for tail lock MUST abort cleanly ===
    final lockGate = Completer<void>();
    final lockHeld = Completer<void>();
    final blocker = tailLib.runWithLock(() async {
      lockHeld.complete();
      await lockGate.future;
    });
    await lockHeld.future;
    final pendingRevert = bridge.revertActivity('r6-b-create-u');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    bridge.debugClearCheckpoints();
    lockGate.complete();
    await blocker;
    await expectLater(pendingRevert, throwsStateError);
    // Tail U must remain untouched AND cleared checkpoints must stay empty!
    expect(tailLib.styles.any((t) => t.name == '新分支尾U'), isTrue);
    expect(bridge.checkpointFor('r6-b-create-u'), isNull);
  });

  test(
      'Round 6 (M6-08, M6-09): project_store_io falls back to .bak on empty manifest without allowEmptyPages, duplicate pageId, and corrupt catalog entry [P, null]',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r6_store_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    addTearDown(() {
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final p1 = await store_io.createLocalProject('工程P');
    final p2 = await store_io.createLocalProject('工程Q');
    final healthyManifest = Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-manifest',
      'schemaVersion': 3,
      'revision': 2,
      'script': '',
      'fonts': <String, Object?>{},
      'pages': [
        {'pageId': 'p-ok', 'name': '01.png', 'originalWidth': 100, 'originalHeight': 100},
      ],
    })));
    await store_io.saveLocalProjectManifest(p1.id, '工程P', healthyManifest, revision: 2);
    // Write a 2nd time so `.bak` holds the healthy manifest!
    await store_io.saveLocalProjectManifest(p1.id, '工程P', healthyManifest, revision: 3);

    final projectsDir = Directory('${tempDir.path}${Platform.pathSeparator}projects');
    final manifestFile = File('${projectsDir.path}${Platform.pathSeparator}${p1.id}${Platform.pathSeparator}manifest.json');
    expect(manifestFile.existsSync(), isTrue);
    expect(File('${manifestFile.path}.bak').existsSync(), isTrue);

    // M6-08(a): Empty pages WITHOUT allowEmptyPages in primary -> must fall back to healthy .bak!
    manifestFile.writeAsStringSync(jsonEncode({
      'format': 'bubble-caption-studio-manifest',
      'schemaVersion': 3,
      'pages': <Object>[],
    }));
    final loadedA = await store_io.loadLocalProjectManifest(p1.id);
    expect(loadedA, isNotNull);
    final decodedA = jsonDecode(utf8.decode(loadedA!)) as Map<String, dynamic>;
    expect((decodedA['pages'] as List).length, 1);

    // M6-08(b): Duplicate pageId in primary -> must fall back to healthy .bak!
    manifestFile.writeAsStringSync(jsonEncode({
      'format': 'bubble-caption-studio-manifest',
      'schemaVersion': 3,
      'pages': [
        {'pageId': 'dup', 'name': '1.png'},
        {'pageId': 'dup', 'name': '2.png'},
      ],
    }));
    final loadedB = await store_io.loadLocalProjectManifest(p1.id);
    expect(loadedB, isNotNull);
    final decodedB = jsonDecode(utf8.decode(loadedB!)) as Map<String, dynamic>;
    expect((decodedB['pages'] as List).single['pageId'], 'p-ok');

    // M6-09: Corrupt primary catalog [P, null] with healthy .bak [P, Q] -> MUST fall back to .bak and keep Q!
    final catalogFile = File('${projectsDir.path}${Platform.pathSeparator}catalog.json');
    final catalogBakFile = File('${catalogFile.path}.bak');
    catalogBakFile.writeAsStringSync(jsonEncode([p1.toJson(), p2.toJson()]));
    catalogFile.writeAsStringSync(jsonEncode([p1.toJson(), null]));
    final listed = await store_io.listLocalProjects();
    expect(listed.map((p) => p.id).toSet(), {p1.id, p2.id});

    // M7-05: Non-string or blank/invalid ID in primary catalog -> MUST also fall back to .bak!
    catalogFile.writeAsStringSync(jsonEncode([p1.toJson(), {'id': <Object>[]}]));
    final listedNonStr = await store_io.listLocalProjects();
    expect(listedNonStr.map((p) => p.id).toSet(), {p1.id, p2.id});
    catalogFile.writeAsStringSync(jsonEncode([p1.toJson(), {'id': '   '}]));
    final listedBlankId = await store_io.listLocalProjects();
    expect(listedBlankId.map((p) => p.id).toSet(), {p1.id, p2.id});
  });

  testWidgets(
      'Round 6 (H6-01, M6-04, M6-05): checkpoint rollback preserves embedded styles, load-failed workspace recovers via healthy history, and bubble IDs never reuse after delete',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r6_ws_e2e_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    CustomBubbleLibrary.instance.debugSaveOverride = (_) async {};
    CustomTailLibrary.instance.debugSaveOverride = (_) async {};
    McpBridgeController.instance.debugClearCheckpoints();
    addTearDown(() {
      CustomBubbleLibrary.instance.debugSaveOverride = null;
      CustomTailLibrary.instance.debugSaveOverride = null;
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      McpBridgeController.instance.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pageBg = await tester.runAsync(
      () => _makeSolidImage(200, 200, color: const Color(0xffffffff)),
    );
    final customPng = await tester.runAsync(
      () => _makeSolidImage(32, 32, color: const Color(0xffcc3388)),
    );
    addTearDown(() {
      pageBg!.image.dispose();
      customPng!.image.dispose();
    });

    // === Part 1: H6-01 + M6-05 ===
    late String projectId;
    await tester.runAsync(() async {
      final created = await store_io.createLocalProject('第6轮检查点回归');
      projectId = created.id;
      await store_io.saveLocalProjectImage(projectId, 'p1', pageBg!.bytes);

      // Healthy Version B (older, NO embedded bubble X)
      const bPlain = BubblePlacement(
        caption: CaptionLine(speaker: '', text: '版本B无自定义框', bubbleId: 'p1-b1'),
        x: 20,
        y: 20,
        width: 100,
        height: 60,
      );
      final pageB = ImagePage(
        pageId: 'p1',
        name: '01.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 200,
        originalHeight: 200,
      )
        ..captions = [bPlain.caption]
        ..placements = [bPlain];
      final poolB = DocumentAssetPool();
      final docB = ProjectDocument.capture(
        [pageB],
        poolB,
        revision: 1,
        script: buildBcsScript([pageB]),
        selectedPage: 0,
        selectedBubble: 0,
        fonts: const {},
      );
      final manifestB = encodeProjectManifestFromDocument(docB, revision: 1);
      poolB.dispose();
      pageB.dispose();

      // Healthy Version A (latest, uses embedded-only custom bubble X)
      final embeddedX = CustomBubbleStyle(
        id: 'cb-r6-only-in-a',
        name: '仅A嵌入的气泡X',
        bytes: customPng!.bytes,
        imageWidth: 32,
        imageHeight: 32,
        createdAt: DateTime.utc(2026),
      );
      const bWithX = BubblePlacement(
        caption: CaptionLine(speaker: '', text: '版本A带嵌入X', bubbleId: 'p1-b1'),
        x: 20,
        y: 20,
        width: 100,
        height: 60,
        shape: BubbleShape.custom,
        customBubbleStyleId: 'cb-r6-only-in-a',
      );
      final pageA = ImagePage(
        pageId: 'p1',
        name: '01.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 200,
        originalHeight: 200,
      )
        ..captions = [bWithX.caption]
        ..placements = [bWithX];
      final poolA = DocumentAssetPool();
      final docA = ProjectDocument.capture(
        [pageA],
        poolA,
        revision: 2,
        script: buildBcsScript([pageA]),
        selectedPage: 0,
        selectedBubble: 0,
        fonts: const {},
      );
      final manifestA = encodeProjectManifestFromDocument(
        docA,
        revision: 2,
        embeddedBubbleStylesOverride: {embeddedX.id: embeddedX},
      );
      poolA.dispose();
      pageA.dispose();

      await store_io.saveLocalProjectManifest(
        projectId,
        '第6轮检查点回归',
        manifestB,
        revision: 1,
        recordHistory: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await store_io.saveLocalProjectManifest(
        projectId,
        '第6轮检查点回归',
        manifestA,
        revision: 2,
        recordHistory: true,
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: WorkspaceScreen(
          projectId: projectId,
          projectName: '第6轮检查点回归',
          onExitToProjects: () {},
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 25));
      if (CustomBubbleLibrary.instance.styleFor('cb-r6-only-in-a') != null &&
          find.byTooltip('更多操作').evaluate().isNotEmpty) {
        break;
      }
    }
    expect(CustomBubbleLibrary.instance.styleFor('cb-r6-only-in-a'), isNotNull);
    expect(find.byTooltip('更多操作'), findsAtLeastNWidgets(1));

    // Restore older healthy Version B (which does NOT contain embedded X)
    await tester.tap(find.byTooltip('更多操作').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('保存版本历史'));
    await tester.pump();
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (find.byType(AlertDialog).evaluate().isNotEmpty) break;
    }
    final tiles = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(ListTile),
    );
    await tester.tap(tiles.last); // Version B (older)
    await tester.pump();
    // H6-03: Trigger lifecycle inactive -> `_flushAutoSave()` mid-restore!
    // Must be blocked during `_applyingVersionRestore` so outgoing A's pages
    // can NEVER be saved mixed with incoming B's embedded styles.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      final st = await tester.runAsync(
        () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
      );
      if (CustomBubbleLibrary.instance.styleFor('cb-r6-only-in-a') == null &&
          st?['dirty'] == false &&
          st?['switching'] == false) {
        break;
      }
    }
    await tester.pump();
    expect(CustomBubbleLibrary.instance.styleFor('cb-r6-only-in-a'), isNull);

    // H6-01: Click toolbar "回退到最近保存" -> MUST restore BOTH A's pages AND embedded bubble X!
    final rollbackBtn = find.widgetWithIcon(IconButton, Icons.restore);
    expect(tester.widget<IconButton>(rollbackBtn).onPressed, isNotNull);
    await tester.tap(rollbackBtn);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump();
    expect(
      CustomBubbleLibrary.instance.styleFor('cb-r6-only-in-a'),
      isNotNull,
      reason: 'H6-01: 回退到最近保存必须同时恢复原健康版本的嵌入气泡定义',
    );

    // M6-05 + M7-01: Deleting p1-b1 and adding a new bubble MUST NOT reuse `p1-b1`!
    await tester.runAsync(
      () => McpBridgeController.instance
          .executeCommand('delete_bubble', {'bubbleId': 'p1-b1'}),
    );
    final added = await tester.runAsync(
      () => McpBridgeController.instance
          .executeCommand('add_bubble', {'pageIndex': 0, 'text': '新气泡B'}),
    );
    final addedBubble = added?['bubble'] as Map<String, dynamic>?;
    expect(addedBubble, isNotNull);
    expect(addedBubble!['bubbleId'], isA<String>());
    expect((addedBubble['bubbleId'] as String).isNotEmpty, isTrue);
    expect(addedBubble['bubbleId'], isNot('p1-b1'));

    // Unmount Part 1 workspace cleanly
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    // === Part 2: M6-04 — Corrupt primary + .bak (loadFailed == true) recovers via healthy history ===
    late String brokenProjId;
    await tester.runAsync(() async {
      final created = await store_io.createLocalProject('第6轮损坏恢复');
      brokenProjId = created.id;
      await store_io.saveLocalProjectImage(brokenProjId, 'p1', pageBg!.bytes);
      final okPage = ImagePage(
        pageId: 'p1',
        name: '01.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 200,
        originalHeight: 200,
      );
      final okManifest = encodeProjectManifest([okPage], '', revision: 1);
      okPage.dispose();
      await store_io.saveLocalProjectManifest(
        brokenProjId,
        '第6轮损坏恢复',
        okManifest,
        revision: 1,
        recordHistory: true,
      );
      // Corrupt BOTH primary manifest AND .bak so opening enters `_loadFailed = true`!
      final projectsDir = Directory('${tempDir.path}${Platform.pathSeparator}projects');
      final mf = File('${projectsDir.path}${Platform.pathSeparator}$brokenProjId${Platform.pathSeparator}manifest.json');
      mf.writeAsStringSync('{CORRUPT_PRIMARY');
      File('${mf.path}.bak').writeAsStringSync('{CORRUPT_BAK');
    });

    await tester.pumpWidget(
      MaterialApp(
        home: WorkspaceScreen(
          projectId: brokenProjId,
          projectName: '第6轮损坏恢复',
          onExitToProjects: () {},
        ),
      ),
    );
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 25));
      if (find.text('项目无法打开').evaluate().isNotEmpty) break;
    }
    expect(find.text('项目无法打开'), findsOneWidget);
    // Tap "恢复历史版本" directly from the load-failed dialog (M6-04)!
    await tester.tap(find.text('恢复历史版本'));
    await tester.pump();
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (find.text('保存版本历史').evaluate().isNotEmpty) break;
    }
    expect(find.text('保存版本历史'), findsOneWidget);
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(ListTile),
    ).first);
    await tester.pump();
    for (var i = 0; i < 150; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      final st = await tester.runAsync(
        () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
      );
      if ((st?['pageCount'] as int? ?? 0) == 1 && st?['dirty'] == false) {
        break;
      }
    }
    final recovered = await tester.runAsync(
      () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
    );
    expect(recovered?['pageCount'], 1);
    expect(recovered?['dirty'], isFalse);
    expect(
      find.byKey(const ValueKey('workspace-readonly-protection-banner')),
      findsNothing,
    );
    // Verify recovered healthy manifest actually persisted over corrupted primary!
    final persistedManifest = await tester.runAsync(
      () => store_io.loadLocalProjectManifest(brokenProjId),
    );
    expect(persistedManifest, isNotNull);
  });

  test(
      'Round 7 (M7-07, M7-08): non-converging close drain fails closed with write gates reopened, and corrupt sticker primary falls back to .bak without overwriting it',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r7_close_sticker_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bridge = McpBridgeController.instance;
    final token = Object();
    debugClearStickerSaveError();
    addTearDown(() {
      debugClearStickerSaveError();
      bridge.unregisterWorkspaceLifecycle(() async {}, token: token);
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    // === M7-08: Corrupt sticker primary `assets:[{}]` MUST fall back to healthy .bak and NEVER overwrite .bak ===
    final healthySticker = StickerAsset(
      id: 'st-healthy-1',
      name: '正常贴纸',
      category: '默认',
      bytes: Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
      createdAt: DateTime.utc(2026),
    );
    await sticker_io.saveStickerLibrary([healthySticker]);
    await sticker_io.saveStickerLibrary([healthySticker]); // seeds `.bak`
    final primaryFile = File(
      '${tempDir.path}${Platform.pathSeparator}sticker-library.json',
    );
    final bakFile = File('${primaryFile.path}.bak');
    expect(bakFile.existsSync(), isTrue);
    // Corrupt primary with structurally broken entry `{}`
    primaryFile.writeAsStringSync(jsonEncode({
      'format': 'langbai-sticker-library',
      'schemaVersion': 1,
      'assets': [<String, Object?>{}],
    }));
    final loaded = await sticker_io.loadStickerLibrary();
    expect(loaded.length, 1);
    expect(loaded.single.id, 'st-healthy-1');
    // Subsequent save MUST NOT copy corrupt primary `{assets:[{}]}` into `.bak`!
    final nextSticker = StickerAsset(
      id: 'st-next-2',
      name: '新贴纸2',
      category: '默认',
      bytes: Uint8List.fromList([1, 2, 3, 4]),
      createdAt: DateTime.utc(2026),
    );
    await sticker_io.saveStickerLibrary([healthySticker, nextSticker]);
    final bakParsed = jsonDecode(bakFile.readAsStringSync()) as Map<String, dynamic>;
    final bakAssets = bakParsed['assets'] as List;
    expect(bakAssets.length, 1);
    expect((bakAssets.single as Map<String, dynamic>)['id'], 'st-healthy-1');

    // === M7-07: Non-converging 6-pass close drain MUST return ok: false and reopen write gates ===
    var passes = 0;
    bridge.registerWorkspaceLifecycle(
      closeSilently: () async {},
      flushBeforeSwitch: ({bool lockAfterFlush = false, String? lockOwner}) async {
        passes++;
        // Mutate tail revision on every flush pass so fixed-point never converges
        CustomTailLibrary.instance.revision.value++;
      },
      unlockSwitch: ({String? lockOwner}) {},
      token: token,
    );
    final closeRes = await bridge.debugRunBeforeClose('r7-nonconverge-close');
    expect(passes, 6);
    expect(closeRes.sentAck, isTrue);
    expect(closeRes.ok, isFalse);
    expect(closeRes.error, isNotNull);
    expect(bridge.isClosingWindow, isFalse);
    expect(isStickerLibraryClosing, isFalse);
  });

  testWidgets(
      'Round 7 (H7-01, H7-03): checkpoint rollback keeps session global bubble override over stale file-open embedded def, and open page popup menu deletes frozen pageId across MCP reorder',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r7_ws_e2e_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    CustomBubbleLibrary.instance.debugSaveOverride = (_) async {};
    CustomTailLibrary.instance.debugSaveOverride = (_) async {};
    McpBridgeController.instance.debugClearCheckpoints();
    addTearDown(() {
      CustomBubbleLibrary.instance.debugSaveOverride = null;
      CustomTailLibrary.instance.debugSaveOverride = null;
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      McpBridgeController.instance.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pageBg = await tester.runAsync(
      () => _makeSolidImage(200, 200, color: const Color(0xffffffff)),
    );
    final redPng = await tester.runAsync(
      () => _makeSolidImage(32, 32, color: const Color(0xffff0000)),
    );
    final bluePng = await tester.runAsync(
      () => _makeSolidImage(32, 32, color: const Color(0xff0000ff)),
    );
    addTearDown(() {
      pageBg!.image.dispose();
      redPng!.image.dispose();
      bluePng!.image.dispose();
    });

    // === Part 1 (H7-01): File opened with embedded RED X -> global BLUE X -> save A -> delete global BLUE -> save B -> rollback -> MUST restore BLUE X! ===
    const overrideId = 'cb-r7-override-x';
    late String h7ProjectId;
    await tester.runAsync(() async {
      final created = await store_io.createLocalProject('第7轮H701覆盖回归');
      h7ProjectId = created.id;
      await store_io.saveLocalProjectImage(h7ProjectId, 'p1', pageBg!.bytes);
      final redStyle = CustomBubbleStyle(
        id: overrideId,
        name: '初始红框X',
        bytes: redPng!.bytes,
        imageWidth: 32,
        imageHeight: 32,
        createdAt: DateTime.utc(2026),
      );
      const b1 = BubblePlacement(
        caption: CaptionLine(speaker: '', text: '初始文案', bubbleId: 'p1-b1'),
        x: 20,
        y: 20,
        width: 100,
        height: 60,
        shape: BubbleShape.custom,
        customBubbleStyleId: overrideId,
      );
      final p1 = ImagePage(
        pageId: 'p1',
        name: '01.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 200,
        originalHeight: 200,
      )
        ..captions = [b1.caption]
        ..placements = [b1];
      final pool = DocumentAssetPool();
      final doc = ProjectDocument.capture(
        [p1],
        pool,
        revision: 1,
        script: buildBcsScript([p1]),
        selectedPage: 0,
        selectedBubble: 0,
        fonts: const {},
      );
      final manifest = encodeProjectManifestFromDocument(
        doc,
        revision: 1,
        embeddedBubbleStylesOverride: {overrideId: redStyle},
      );
      pool.dispose();
      p1.dispose();
      await store_io.saveLocalProjectManifest(
        h7ProjectId,
        '第7轮H701覆盖回归',
        manifest,
        revision: 1,
        recordHistory: true,
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: WorkspaceScreen(
          projectId: h7ProjectId,
          projectName: '第7轮H701覆盖回归',
          onExitToProjects: () {},
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 25));
      if (CustomBubbleLibrary.instance.styleFor(overrideId) != null &&
          find.byTooltip('更多操作').evaluate().isNotEmpty) {
        break;
      }
    }
    expect(CustomBubbleLibrary.instance.styleFor(overrideId)?.bytes, equals(redPng!.bytes));

    // Upsert global BLUE X with SAME id, edit text -> save A
    await tester.runAsync(() async {
      await CustomBubbleLibrary.instance.upsert(
        CustomBubbleStyle(
          id: overrideId,
          name: '全局蓝框X',
          bytes: bluePng!.bytes,
          imageWidth: 32,
          imageHeight: 32,
          createdAt: DateTime.utc(2026),
        ),
      );
      await McpBridgeController.instance.executeCommand(
        'update_bubble',
        {'bubbleId': 'p1-b1', 'text': '保存A蓝框'},
      );
    });
    await tester.pump(const Duration(seconds: 2));
    Map<String, dynamic>? stateAfterA;
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
      stateAfterA = await tester.runAsync(
        () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
      );
      if (stateAfterA?['dirty'] == false) break;
    }
    expect(stateAfterA?['dirty'], isFalse);

    // Delete global BLUE X, edit text -> save B (now effective is file-open RED X!)
    await tester.runAsync(() async {
      await CustomBubbleLibrary.instance.remove(overrideId);
      await McpBridgeController.instance.executeCommand(
        'update_bubble',
        {'bubbleId': 'p1-b1', 'text': '保存B红框'},
      );
    });
    await tester.pump(const Duration(seconds: 2));
    Map<String, dynamic>? stateAfterB;
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
      stateAfterB = await tester.runAsync(
        () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
      );
      if (stateAfterB?['dirty'] == false) break;
    }
    expect(stateAfterB?['dirty'], isFalse);
    expect(CustomBubbleLibrary.instance.styleFor(overrideId)?.bytes, equals(redPng.bytes));

    // Tap toolbar "回退到最近保存" -> MUST restore Save A's BLUE X (NOT stale file-open RED X)!
    final rollbackBtn = find.widgetWithIcon(IconButton, Icons.restore);
    expect(tester.widget<IconButton>(rollbackBtn).onPressed, isNotNull);
    await tester.tap(rollbackBtn);
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
    expect(
      CustomBubbleLibrary.instance.styleFor(overrideId)?.bytes,
      equals(bluePng!.bytes),
      reason: 'H7-01: 回退到保存A必须恢复当时的全局蓝框X，不能被打开时的旧红框X覆盖',
    );
    // Let Part 1 rollback auto-save finish cleanly before unmounting.
    await tester.pump(const Duration(seconds: 2));
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
      final st = await tester.runAsync(
        () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
      );
      if (st?['dirty'] == false) break;
    }

    // Unmount Part 1 workspace cleanly
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    // === Part 2 (H7-03): Open page-menu-0 (Page A), reorder via MCP to [B, A], tap "删除此图片" -> MUST delete A (keep B)! ===
    late String h7MenuProjectId;
    await tester.runAsync(() async {
      final created = await store_io.createLocalProject('第7轮H703菜单冻结');
      h7MenuProjectId = created.id;
      await store_io.saveLocalProjectImage(h7MenuProjectId, 'pA', pageBg!.bytes);
      await store_io.saveLocalProjectImage(h7MenuProjectId, 'pB', pageBg.bytes);
      final pA = ImagePage(
        pageId: 'pA',
        name: '01_A.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 200,
        originalHeight: 200,
      );
      final pB = ImagePage(
        pageId: 'pB',
        name: '02_B.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 200,
        originalHeight: 200,
      );
      final manifest = encodeProjectManifest([pA, pB], '', revision: 1);
      pA.dispose();
      pB.dispose();
      await store_io.saveLocalProjectManifest(
        h7MenuProjectId,
        '第7轮H703菜单冻结',
        manifest,
        revision: 1,
        recordHistory: true,
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: WorkspaceScreen(
          projectId: h7MenuProjectId,
          projectName: '第7轮H703菜单冻结',
          onExitToProjects: () {},
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 25));
      if (find.byKey(const ValueKey('page-menu-0')).evaluate().isNotEmpty) break;
    }
    expect(find.byKey(const ValueKey('page-menu-0')), findsOneWidget);

    // Tap Page A's menu button (currently index 0) -> popup menu opens freezing pageId='pA'
    await tester.tap(find.byKey(const ValueKey('page-menu-0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('删除此图片'), findsOneWidget);

    // While popup menu is OPEN, MCP reorders pages to [pB, pA]! (Now index 0 is pB!)
    var reorderDone = false;
    final reorderFuture = McpBridgeController.instance
        .executeCommand('reorder_pages', {'pageIds': ['pB', 'pA']});
    unawaited(reorderFuture.whenComplete(() => reorderDone = true));
    for (var i = 0; i < 200 && !reorderDone; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 25));
    }
    expect(reorderDone, isTrue, reason: 'reorder_pages should settle promptly');
    await reorderFuture;
    await tester.pump();

    // Tap "删除此图片" in the already-open menu -> MUST delete frozen pA, leaving pB intact!
    await tester.tap(find.text('删除此图片'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump();

    final pagesRes = await tester.runAsync(
      () => McpBridgeController.instance.executeCommand('list_pages', const {}),
    );
    final remainingPages = (pagesRes?['pages'] as List).cast<Map<String, dynamic>>();
    expect(remainingPages.length, 1);
    expect(
      remainingPages.single['pageId'],
      'pB',
      reason: 'H7-03: 菜单打开时冻结的是 pA，重排后点击删除必须删掉 pA 而保留 pB',
    );
  });

  test(
      'Round 8 (H8-02, M8-01, M8-02, M8-06, M8-09, L8-01): strict revision/ID/sticker guards, forced forward tail replay, combo-pack tail roundtrip, and non-colliding frozen scope IDs',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r8_core_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bridge = McpBridgeController.instance;
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    bubbleLib.debugReset();
    tailLib.debugClear();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};
    bridge.debugClearCheckpoints();
    addTearDown(() {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      tailLib.debugClear();
      bridge.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    // === H8-02 & L8-01: Negative revision rejected on load & save; reserved/dot IDs rejected in catalog ===
    final p1 = await store_io.createLocalProject('工程R8A');
    final p2 = await store_io.createLocalProject('工程R8B');
    final rev7Bytes = Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-manifest',
      'schemaVersion': 3,
      'revision': 7,
      'allowEmptyPages': true,
      'pages': <Object>[],
    })));
    await store_io.saveLocalProjectManifest(p1.id, '工程R8A', rev7Bytes, revision: 7);
    await store_io.saveLocalProjectManifest(p1.id, '工程R8A', rev7Bytes, revision: 7);
    final negRevBytes = Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-manifest',
      'schemaVersion': 3,
      'revision': -1,
      'allowEmptyPages': true,
      'pages': <Object>[],
    })));
    await expectLater(
      store_io.saveLocalProjectManifest(p1.id, '工程R8A', negRevBytes, preValidated: true),
      throwsFormatException,
    );
    final projectsDir = Directory('${tempDir.path}${Platform.pathSeparator}projects');
    final mf = File('${projectsDir.path}${Platform.pathSeparator}${p1.id}${Platform.pathSeparator}manifest.json');
    mf.writeAsBytesSync(negRevBytes);
    final loadedMf = await store_io.loadLocalProjectManifest(p1.id);
    expect((jsonDecode(utf8.decode(loadedMf!)) as Map<String, dynamic>)['revision'], 7);

    final catalogFile = File('${projectsDir.path}${Platform.pathSeparator}catalog.json');
    File('${catalogFile.path}.bak').writeAsStringSync(jsonEncode([p1.toJson(), p2.toJson()]));
    for (final badId in ['CON', 'project..x', 'A.']) {
      catalogFile.writeAsStringSync(jsonEncode([p1.toJson(), {'id': badId, 'name': 'Bad'}]));
      final listed = await store_io.listLocalProjects();
      expect(listed.map((p) => p.id).toSet(), {p1.id, p2.id}, reason: 'L8-01: $badId must fall back to .bak');
    }

    // === M8-06: Zero-byte sticker rejected before touching disk ===
    final zeroSticker = StickerAsset(
      id: 'stk-empty-bytes',
      name: '空文件',
      category: '默认',
      bytes: Uint8List(0),
      createdAt: DateTime.utc(2026),
    );
    await expectLater(
      sticker_io.saveStickerLibrary([zeroSticker]),
      throwsFormatException,
    );

    // === M8-01: Forced forward replay `restore(delete T, force: true)` cascades `delete B` ===
    final resT = await bridge.executeCommand(
      'create_custom_tail',
      {'name': '强覆尾T'},
      activityId: 'r8-m01-create-t',
    );
    final tailId = resT['tailStyleId'] as String;
    final resB = await bridge.executeCommand(
      'create_custom_bubble_from_recipe',
      {
        'name': '强覆气泡B',
        'supportsTail': true,
        'defaultTailStyle': 'custom',
        'defaultCustomTailStyleId': tailId,
      },
      activityId: 'r8-m01-create-b',
    );
    final bubbleId = resB['styleId'] as String;
    await bridge.executeCommand('delete_custom_bubble', {'styleId': bubbleId}, activityId: 'r8-m01-del-b');
    await bridge.executeCommand('delete_custom_tail', {'tailStyleId': tailId}, activityId: 'r8-m01-del-t');
    await bridge.restoreActivity('r8-m01-create-b');
    expect(bubbleLib.styleFor(bubbleId), isNotNull);
    expect(tailLib.styleFor(tailId), isNotNull);
    // Manual edit on B so normal restore(delete T) triggers conflict -> force:true MUST succeed!
    await bubbleLib.upsert(bubbleLib.styleFor(bubbleId)!.copyWith(name: '人工修改的B'));
    await expectLater(
      bridge.restoreActivity('r8-m01-del-t'),
      throwsA(isA<AgentTimelineConflictException>()),
    );
    await bridge.restoreActivity('r8-m01-del-t', forceOverwrite: true);
    expect(bubbleLib.styleFor(bubbleId), isNull);
    expect(tailLib.styleFor(tailId), isNull);

    // === M8-02: Combo pack overriding tail X (v1 -> v2 -> v3 -> restore v1 -> restore v3) has zero false conflict ===
    bridge.debugClearCheckpoints();
    bubbleLib.debugReset();
    tailLib.debugClear();
    final resX = await bridge.executeCommand(
      'create_custom_tail',
      {'name': '组合尾v1'},
      activityId: 'r8-m02-t-v1',
    );
    final xId = resX['tailStyleId'] as String;
    final packImg = await _makeSolidImage(24, 24, color: const Color(0xff22aa55));
    addTearDown(packImg.image.dispose);
    final packJson = jsonEncode({
      'format': 'langbai-custom-bubble-pack',
      'schemaVersion': 1,
      'styles': [
        {
          'id': 'cb-r8-combo',
          'name': '组合包框',
          'imageBase64': base64Encode(packImg.bytes),
          'imageWidth': 24,
          'imageHeight': 24,
          'supportsTail': true,
          'defaultTailStyle': 'custom',
          'defaultCustomTailStyleId': xId,
        },
      ],
      'bundledTails': [
        {
          ...tailLib.styleFor(xId)!.toJson(),
          'name': '组合尾v2',
        },
      ],
    });
    await bridge.executeCommand(
      'import_custom_bubble_pack',
      {'packJson': packJson},
      activityId: 'r8-m02-combo-v2',
    );
    expect(tailLib.styleFor(xId)?.name, '组合尾v2');
    await bridge.executeCommand(
      'update_custom_tail',
      {'tailStyleId': xId, 'name': '组合尾v3'},
      activityId: 'r8-m02-t-v3',
    );
    expect(tailLib.styleFor(xId)?.name, '组合尾v3');
    await bridge.restoreActivity('r8-m02-t-v1');
    expect(tailLib.styleFor(xId)?.name, '组合尾v1');
    // Forward replay back to v3 MUST cleanly include combo-pack v1->v2 with ZERO false conflict!
    await bridge.restoreActivity('r8-m02-t-v3');
    expect(tailLib.styleFor(xId)?.name, '组合尾v3');

    // === M8-09: Preview & export frozen scope revisions never collide ===
    final previewRev = CustomTailLibrary.runWithFrozenStyles(
      styles: const {},
      images: const {},
      action: () => CustomTailLibrary.instance.activeRevision,
    );
    final exportSnap = await FrozenCustomStyleSnapshot.capture(const []);
    addTearDown(exportSnap.dispose);
    final exportRev = exportSnap.run(() => CustomTailLibrary.instance.activeRevision);
    expect(previewRev, isNegative);
    expect(exportRev, isNegative);
    expect(exportRev, isNot(previewRev));
  });

  testWidgets(
      'Round 8 (L8-02, M8-03): retired bubbleId cannot be explicitly reused, and rearrange layout dialog pins original pageId across MCP select_page',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r8_ws_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    CustomBubbleLibrary.instance.debugSaveOverride = (_) async {};
    CustomTailLibrary.instance.debugSaveOverride = (_) async {};
    McpBridgeController.instance.debugClearCheckpoints();
    addTearDown(() {
      CustomBubbleLibrary.instance.debugSaveOverride = null;
      CustomTailLibrary.instance.debugSaveOverride = null;
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      McpBridgeController.instance.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pageBg = await tester.runAsync(
      () => _makeSolidImage(400, 400, color: const Color(0xffffffff)),
    );
    addTearDown(() => pageBg!.image.dispose());

    late String projId;
    await tester.runAsync(() async {
      final created = await store_io.createLocalProject('第8轮工作区回归');
      projId = created.id;
      await store_io.saveLocalProjectImage(projId, 'pA', pageBg!.bytes);
      await store_io.saveLocalProjectImage(projId, 'pB', pageBg.bytes);
      const bA = BubblePlacement(
        caption: CaptionLine(speaker: '', text: 'A页气泡', bubbleId: 'pA-b1'),
        x: 20,
        y: 20,
        width: 120,
        height: 70,
      );
      const bB = BubblePlacement(
        caption: CaptionLine(speaker: '', text: 'B页气泡', bubbleId: 'pB-b1'),
        x: 215,
        y: 265,
        width: 120,
        height: 70,
      );
      final pA = ImagePage(
        pageId: 'pA',
        name: '01_A.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 400,
        originalHeight: 400,
      )
        ..captions = [bA.caption]
        ..placements = [bA];
      final pB = ImagePage(
        pageId: 'pB',
        name: '02_B.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 400,
        originalHeight: 400,
      )
        ..captions = [bB.caption]
        ..placements = [bB];
      final manifest = encodeProjectManifest([pA, pB], buildBcsScript([pA, pB]), revision: 1);
      pA.dispose();
      pB.dispose();
      await store_io.saveLocalProjectManifest(projId, '第8轮工作区回归', manifest, revision: 1);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: WorkspaceScreen(
          projectId: projId,
          projectName: '第8轮工作区回归',
          onExitToProjects: () {},
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 25));
      if (find.text('调整排版').evaluate().isNotEmpty &&
          find.byKey(const ValueKey('page-menu-0')).evaluate().isNotEmpty) {
        break;
      }
    }

    // === L8-02: Delete pA-b1 -> explicitly adding bubbleId='pA-b1' MUST throw ArgumentError ===
    await tester.runAsync(
      () => McpBridgeController.instance
          .executeCommand('delete_bubble', {'bubbleId': 'pA-b1'}),
    );
    Object? explicitReuseError;
    await tester.runAsync(() async {
      try {
        await McpBridgeController.instance.executeCommand(
          'add_bubble',
          {'pageIndex': 0, 'bubbleId': 'pA-b1', 'text': '禁止复用'},
        );
      } catch (e) {
        explicitReuseError = e;
      }
    });
    expect(explicitReuseError, isA<ArgumentError>());
    // Re-add a fresh bubble on page A so page A has a bubble for rearrange test
    await tester.runAsync(
      () => McpBridgeController.instance
          .executeCommand('add_bubble', {'pageIndex': 0, 'text': 'A页新气泡'}),
    );
    await tester.pump();

    // === M8-03: On Page A, open "调整排版" (scope='当前图片'), MCP switches to Page B, confirm -> B MUST NOT change! ===
    await tester.tap(find.text('调整排版'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('重新自动排版'), findsOneWidget);

    await tester.runAsync(
      () => McpBridgeController.instance
          .executeCommand('select_page', {'pageIndex': 1}),
    );
    await tester.pump();

    await tester.tap(find.text('开始排版'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump();

    final listB = await tester.runAsync(
      () => McpBridgeController.instance
          .executeCommand('list_bubbles', {'pageIndex': 1}),
    );
    final bBubbles = (listB?['bubbles'] as List).cast<Map<String, dynamic>>();
    expect(bBubbles.single['x'], closeTo(215, 0.5));
    expect(bBubbles.single['y'], closeTo(265, 0.5));
  });

  test(
      'Round 9 (H9-01, M9-01, L9-02): caption/placement mismatch rejected, combo-pack fork & multi-bubble roundtrip succeed, and empty thumbnailBase64 clears cover',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r9_core_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bridge = McpBridgeController.instance;
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    bubbleLib.debugReset();
    tailLib.debugClear();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};
    bridge.debugClearCheckpoints();
    addTearDown(() {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      tailLib.debugClear();
      bridge.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    // === H9-01 & L9-02 ===
    final p1 = await store_io.createLocalProject('工程R9校验');
    final healthy7 = Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-manifest',
      'schemaVersion': 3,
      'revision': 7,
      'allowEmptyPages': true,
      'pages': <Object>[],
    })));
    await store_io.saveLocalProjectManifest(
      p1.id,
      '工程R9校验',
      healthy7,
      revision: 7,
      thumbnailBase64: base64Encode([1, 2, 3, 4]),
    );
    await store_io.saveLocalProjectManifest(p1.id, '工程R9校验', healthy7, revision: 7);
    expect(await store_io.loadLocalProjectThumbnail(p1.id), isNotNull);
    // L9-02: Clearing thumbnail with '' removes thumbnail.bin and clears catalog thumbnailBase64
    await store_io.saveLocalProjectManifest(
      p1.id,
      '工程R9校验',
      healthy7,
      revision: 8,
      thumbnailBase64: '',
    );
    expect(await store_io.loadLocalProjectThumbnail(p1.id), isNull);

    final badPayloads = [
      {
        'format': 'bubble-caption-studio-manifest',
        'schemaVersion': 3,
        'revision': 9,
        'pages': [
          {'pageId': 'p1', 'captions': [{'text': 'A'}], 'placements': <Object>[]},
        ],
      },
      {
        'format': 'bubble-caption-studio-manifest',
        'schemaVersion': 3,
        'revision': 9,
        'pages': [
          {'pageId': 'p1', 'captions': [{'text': 'A'}]},
        ],
      },
      {
        'format': 'bubble-caption-studio-manifest',
        'schemaVersion': 3,
        'revision': 9,
        'pages': [
          {'pageId': 'p1', 'placements': [<String, Object?>{}]},
        ],
      },
      {
        'format': 'bubble-caption-studio-manifest',
        'schemaVersion': 3,
        'revision': 9,
        'pages': [
          {'pageId': 'p1', 'captions': <Object>[], 'placements': <Object>[], 'placedImages': [{'id': ''}]},
        ],
      },
    ];
    for (final bad in badPayloads) {
      await expectLater(
        store_io.saveLocalProjectManifest(
          p1.id,
          '工程R9校验',
          Uint8List.fromList(utf8.encode(jsonEncode(bad))),
        ),
        throwsFormatException,
      );
    }

    // === M9-01 Scenario A (History Fork): X=v1 -> combo(B, X=v2) -> restore(v1) -> update(X=v3) -> restore(v3) ===
    final resX1 = await bridge.executeCommand(
      'create_custom_tail',
      {'name': '分叉尾v1'},
      activityId: 'r9-fork-v1',
    );
    final xId = resX1['tailStyleId'] as String;
    final packImg = await _makeSolidImage(24, 24, color: const Color(0xff3366cc));
    addTearDown(packImg.image.dispose);
    final comboJson = jsonEncode({
      'format': 'langbai-custom-bubble-pack',
      'schemaVersion': 1,
      'styles': [
        {
          'id': 'cb-r9-fork-b',
          'name': '被放弃的组合框B',
          'imageBase64': base64Encode(packImg.bytes),
          'imageWidth': 24,
          'imageHeight': 24,
          'supportsTail': true,
          'defaultTailStyle': 'custom',
          'defaultCustomTailStyleId': xId,
        },
      ],
      'bundledTails': [
        {...tailLib.styleFor(xId)!.toJson(), 'name': '分叉尾v2'},
      ],
    });
    await bridge.executeCommand('import_custom_bubble_pack', {'packJson': comboJson}, activityId: 'r9-fork-combo');
    expect(tailLib.styleFor(xId)?.name, '分叉尾v2');
    expect(bubbleLib.styleFor('cb-r9-fork-b'), isNotNull);
    await bridge.restoreActivity('r9-fork-v1');
    expect(tailLib.styleFor(xId)?.name, '分叉尾v1');
    expect(bubbleLib.styleFor('cb-r9-fork-b'), isNull);
    // Starting new branch update(X=v3) MUST prune abandoned combo(B, X=v2)!
    await bridge.executeCommand('update_custom_tail', {'tailStyleId': xId, 'name': '分叉尾v3'}, activityId: 'r9-fork-v3');
    expect(tailLib.styleFor(xId)?.name, '分叉尾v3');
    // Restoring v3 MUST keep v3 and NEVER resurrect abandoned B or v2!
    await bridge.restoreActivity('r9-fork-v3');
    expect(tailLib.styleFor(xId)?.name, '分叉尾v3');
    expect(bubbleLib.styleFor('cb-r9-fork-b'), isNull);

    // === M9-01 Scenario B (Multi-bubble linear): X=v1 -> create D(ref X) -> combo(B, X=v2) -> update(X=v3) -> restore(v1) -> restore(v3) ===
    bridge.debugClearCheckpoints();
    bubbleLib.debugReset();
    tailLib.debugClear();
    final resX2 = await bridge.executeCommand('create_custom_tail', {'name': '多泡尾v1'}, activityId: 'r9-lin-v1');
    final x2Id = resX2['tailStyleId'] as String;
    final resD = await bridge.executeCommand(
      'create_custom_bubble_from_recipe',
      {
        'name': '独立气泡D',
        'supportsTail': true,
        'defaultTailStyle': 'custom',
        'defaultCustomTailStyleId': x2Id,
      },
      activityId: 'r9-lin-d',
    );
    final dId = resD['styleId'] as String;
    final combo2Json = jsonEncode({
      'format': 'langbai-custom-bubble-pack',
      'schemaVersion': 1,
      'styles': [
        {
          'id': 'cb-r9-lin-b',
          'name': '组合框B',
          'imageBase64': base64Encode(packImg.bytes),
          'imageWidth': 24,
          'imageHeight': 24,
          'supportsTail': true,
          'defaultTailStyle': 'custom',
          'defaultCustomTailStyleId': x2Id,
        },
      ],
      'bundledTails': [
        {...tailLib.styleFor(x2Id)!.toJson(), 'name': '多泡尾v2'},
      ],
    });
    await bridge.executeCommand('import_custom_bubble_pack', {'packJson': combo2Json}, activityId: 'r9-lin-combo');
    await bridge.executeCommand('update_custom_tail', {'tailStyleId': x2Id, 'name': '多泡尾v3'}, activityId: 'r9-lin-v3');
    await bridge.restoreActivity('r9-lin-v1');
    expect(tailLib.styleFor(x2Id)?.name, '多泡尾v1');
    expect(bubbleLib.styleFor('cb-r9-lin-b'), isNull);
    expect(bubbleLib.styleFor(dId), isNull);
    // Forward replay back to v3 MUST restore BOTH B AND independent bubble D!
    await bridge.restoreActivity('r9-lin-v3');
    expect(tailLib.styleFor(x2Id)?.name, '多泡尾v3');
    expect(bubbleLib.styleFor('cb-r9-lin-b'), isNotNull);
    expect(bubbleLib.styleFor(dId), isNotNull);
  });

  testWidgets(
      'Round 9 (H9-03, M9-02): history recovery bumps revision above surviving edits rev 42 so stale edits.bak cannot overwrite restored H, and delete_page retires its bubbleIds',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r9_ws_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    CustomBubbleLibrary.instance.debugSaveOverride = (_) async {};
    CustomTailLibrary.instance.debugSaveOverride = (_) async {};
    McpBridgeController.instance.debugClearCheckpoints();
    addTearDown(() {
      CustomBubbleLibrary.instance.debugSaveOverride = null;
      CustomTailLibrary.instance.debugSaveOverride = null;
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      McpBridgeController.instance.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pageBg = await tester.runAsync(
      () => _makeSolidImage(300, 300, color: const Color(0xffffffff)),
    );
    addTearDown(() => pageBg!.image.dispose());

    late String projId;
    await tester.runAsync(() async {
      final created = await store_io.createLocalProject('第9轮代际恢复');
      projId = created.id;
      await store_io.saveLocalProjectImage(projId, 'p1', pageBg!.bytes);
      await store_io.saveLocalProjectImage(projId, 'p2', pageBg.bytes);
      const bH = BubblePlacement(
        caption: CaptionLine(speaker: '', text: '健康历史H', bubbleId: 'p1-b1'),
        x: 20,
        y: 20,
        width: 120,
        height: 70,
      );
      final pH1 = ImagePage(
        pageId: 'p1',
        name: '01.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 300,
        originalHeight: 300,
      )
        ..captions = [bH.caption]
        ..placements = [bH];
      final pH2 = ImagePage(
        pageId: 'p2',
        name: '02.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 300,
        originalHeight: 300,
      );
      final manifestH = encodeProjectManifest(
        [pH1, pH2],
        buildBcsScript([pH1, pH2]),
        revision: 1,
      );
      await store_io.saveLocalProjectManifest(projId, '第9轮代际恢复', manifestH, revision: 1, recordHistory: true);

      // Seed surviving edits.json at revision 42 with DIFFERENT stale text
      const bOld42 = BubblePlacement(
        caption: CaptionLine(speaker: '', text: '旧编辑层42', bubbleId: 'p1-b1'),
        x: 20,
        y: 20,
        width: 120,
        height: 70,
      );
      pH1
        ..captions = [bOld42.caption]
        ..placements = [bOld42];
      final edits42 = encodeProjectEdits(
        [pH1, pH2],
        buildBcsScript([pH1, pH2]),
        revision: 42,
      );
      pH1.dispose();
      pH2.dispose();
      await store_io.saveLocalProjectEdits(projId, '第9轮代际恢复', edits42);

      // Corrupt BOTH manifest primary and .bak so opening enters loadFailed
      final projectsDir = Directory('${tempDir.path}${Platform.pathSeparator}projects');
      final mf = File('${projectsDir.path}${Platform.pathSeparator}$projId${Platform.pathSeparator}manifest.json');
      mf.writeAsStringSync('{BROKEN_PRIMARY');
      File('${mf.path}.bak').writeAsStringSync('{BROKEN_BAK');
    });

    await tester.pumpWidget(
      MaterialApp(
        home: WorkspaceScreen(
          projectId: projId,
          projectName: '第9轮代际恢复',
          onExitToProjects: () {},
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 25));
      if (find.text('项目无法打开').evaluate().isNotEmpty) break;
    }
    expect(find.text('项目无法打开'), findsOneWidget);
    await tester.tap(find.text('恢复历史版本'));
    await tester.pump();
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 25));
      if (find.text('保存版本历史').evaluate().isNotEmpty) break;
    }
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(ListTile)).first);
    await tester.pump();
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
      final st = await tester.runAsync(
        () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
      );
      if ((st?['pageCount'] as int? ?? 0) == 2 && st?['dirty'] == false && st?['switching'] == false) {
        break;
      }
    }

    // Verify restored manifest has revision STRICTLY > 42 (H9-03)!
    final persistedMfBytes = await tester.runAsync(() => store_io.loadLocalProjectManifest(projId));
    final persistedMf = jsonDecode(utf8.decode(persistedMfBytes!)) as Map<String, dynamic>;
    expect(
      persistedMf['revision'] as int,
      greaterThan(42),
      reason: 'H9-03: 恢复健康历史后的新 manifest revision 必须严格高于旧 edits 修订 42',
    );

    Future<void> runMcpWithPump(String tool, Map<String, dynamic> args) async {
      var done = false;
      final fut = McpBridgeController.instance.executeCommand(tool, args);
      unawaited(fut.whenComplete(() => done = true));
      for (var i = 0; i < 200 && !done; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump(const Duration(milliseconds: 25));
      }
      expect(done, isTrue, reason: '$tool should complete promptly');
      await fut;
      await tester.pump();
    }

    // M9-02: Deleting the whole page MUST retire `p1-b1` so explicit reuse on
    // the remaining page `p2` (now index 0) is rejected!
    await runMcpWithPump('delete_page', {'pageIndex': 0});
    Object? reuseAfterPageDeleteErr;
    await tester.runAsync(() async {
      try {
        await McpBridgeController.instance.executeCommand(
          'add_bubble',
          {'pageIndex': 0, 'bubbleId': 'p1-b1', 'text': '禁止复用删页旧ID'},
        );
      } catch (e) {
        reuseAfterPageDeleteErr = e;
      }
    });
    expect(reuseAfterPageDeleteErr, isA<ArgumentError>());
  });

  test(
      'Round 10 (H9-01, H9-03, M9-01): edits placedImages:null rejected without corrupting backup, inspectMaxPersistedRevision reads both primary+bak & propagates locks, and dual-library multi-tail/delete replay is symmetric',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r10_core_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final bridge = McpBridgeController.instance;
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    bubbleLib.debugReset();
    tailLib.debugClear();
    bubbleLib.debugSaveOverride = (_) async {};
    tailLib.debugSaveOverride = (_) async {};
    bridge.debugClearCheckpoints();
    addTearDown(() {
      bubbleLib.debugSaveOverride = null;
      tailLib.debugSaveOverride = null;
      bubbleLib.debugReset();
      tailLib.debugClear();
      bridge.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    // 1. H9-01: edits with explicit `placedImages: null` rejected & never overwrites healthy .bak
    final proj = await store_io.createLocalProject('r10-h901');
    Uint8List makeEdits(int rev, {bool nullPlaced = false}) =>
        Uint8List.fromList(utf8.encode(jsonEncode({
          'format': 'bubble-caption-studio-edits',
          'schemaVersion': 3,
          'revision': rev,
          'pages': [
            {
              'pageId': 'p1',
              'captions': <Object>[],
              'placements': <Object>[],
              'placedImages': nullPlaced ? null : <Object>[],
            }
          ],
        })));
    final editsFile = File(
        '${tempDir.path}${Platform.pathSeparator}projects${Platform.pathSeparator}${proj.id}.edits.json');
    final editsBak = File('${editsFile.path}.bak');
    editsFile.writeAsBytesSync(makeEdits(8, nullPlaced: true));
    editsBak.writeAsBytesSync(makeEdits(7));
    final loaded = await store_io.loadLocalProjectEdits(proj.id);
    expect((jsonDecode(utf8.decode(loaded!)) as Map)['revision'], 7);
    await store_io.saveLocalProjectEdits(proj.id, 'r10-h901', makeEdits(9));
    expect(
      (jsonDecode(editsBak.readAsStringSync()) as Map)['revision'],
      7,
      reason: 'H9-01: explicit placedImages:null primary must NOT overwrite healthy .bak rev 7',
    );

    // 2. H9-03: inspectLocalProjectMaxPersistedRevision inspects BOTH primary (7) AND .bak (42) -> 42,
    // and propagates real OS read locks instead of swallowing them!
    editsFile.writeAsBytesSync(makeEdits(7));
    editsBak.writeAsBytesSync(makeEdits(42));
    expect(
      await store_io.inspectLocalProjectMaxPersistedRevision(proj.id),
      42,
      reason: 'H9-03: must inspect .bak rev 42 even when primary rev 7 is valid',
    );
    if (Platform.isWindows) {
      final lock = editsFile.openSync(mode: FileMode.append);
      lock.lockSync(FileLock.exclusive, 0, 4);
      try {
        await expectLater(
          store_io.inspectLocalProjectMaxPersistedRevision(proj.id),
          throwsA(isA<FileSystemException>()),
        );
      } finally {
        lock.unlockSync(0, 4);
        lock.closeSync();
      }
    }

    // 3. M9-01: Multi-tail combo pack replay & delete-bubble replay symmetry (force=false and force=true)
    final packImg =
        await _makeSolidImage(24, 24, color: const Color(0xff3366cc));
    addTearDown(packImg.image.dispose);
    for (final force in [false, true]) {
      for (final multi in [true, false]) {
        bubbleLib.debugReset();
        tailLib.debugClear();
        bridge.debugClearCheckpoints();
        Future<String> newTail(String name) async {
          final r = await bridge.executeCommand(
            'create_custom_tail',
            {'name': name},
            activityId: name,
          );
          return r['tailStyleId'] as String;
        }

        final yId = multi ? await newTail('y1') : '';
        final xId = await newTail('x1');
        final ref = multi ? yId : xId;
        final dRes = await bridge.executeCommand(
          'create_custom_bubble_from_recipe',
          {
            'name': 'Independent D',
            'supportsTail': true,
            'defaultTailStyle': 'custom',
            'defaultCustomTailStyleId': ref,
          },
          activityId: 'd',
        );
        final dId = dRes['styleId'] as String;
        if (multi) {
          Map<String, Object?> mkB(String id, String tail) => {
                'id': id,
                'name': id,
                'imageBase64': base64Encode(packImg.bytes),
                'imageWidth': 24,
                'imageHeight': 24,
                'supportsTail': true,
                'defaultTailStyle': 'custom',
                'defaultCustomTailStyleId': tail,
              };
          final combo = jsonEncode({
            'format': 'langbai-custom-bubble-pack',
            'schemaVersion': 1,
            'styles': [mkB('cb-r10-b', xId), mkB('cb-r10-c', yId)],
            'bundledTails': [
              {...tailLib.styleFor(xId)!.toJson(), 'name': 'x2'},
              {...tailLib.styleFor(yId)!.toJson(), 'name': 'y2'},
            ],
          });
          await bridge.executeCommand(
            'import_custom_bubble_pack',
            {'packJson': combo},
            activityId: 'combo',
          );
        } else {
          await bridge.executeCommand(
            'update_custom_tail',
            {'tailStyleId': xId, 'name': 'x2'},
            activityId: 'x2',
          );
          await bridge.executeCommand(
            'delete_custom_bubble',
            {'styleId': dId},
            activityId: 'del_d',
          );
        }
        await bridge.executeCommand(
          'update_custom_tail',
          {'tailStyleId': xId, 'name': 'x3'},
          activityId: 'x3',
        );
        await bridge.restoreActivity(multi ? 'x1' : 'x2', forceOverwrite: force);
        expect(tailLib.styleFor(xId)?.name, multi ? 'x1' : 'x2');
        expect(bubbleLib.styleFor(dId) != null, !multi);
        await bridge.restoreActivity('x3', forceOverwrite: force);
        expect(tailLib.styleFor(xId)?.name, 'x3');
        if (multi) {
          expect(tailLib.styleFor(yId)?.name, 'y2');
          expect(bubbleLib.styleFor('cb-r10-b')?.defaultCustomTailStyleId, xId);
          expect(bubbleLib.styleFor('cb-r10-c')?.defaultCustomTailStyleId, yId);
        }
        expect(
          bubbleLib.styleFor(dId) != null,
          multi,
          reason: 'M9-01 (multi=$multi, force=$force): D must match original x3 state',
        );
      }
    }
  });

  testWidgets(
      'Round 10 (H9-03 locked abort + unlock recovery, M9-02 replace_all retirement, M9-03 pending-drag & same-id isolation)',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r10_ws_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    CustomBubbleLibrary.instance.debugSaveOverride = (_) async {};
    CustomTailLibrary.instance.debugSaveOverride = (_) async {};
    McpBridgeController.instance.debugClearCheckpoints();
    addTearDown(() {
      debugPickImageFilesOverride = null;
      CustomBubbleLibrary.instance.debugSaveOverride = null;
      CustomTailLibrary.instance.debugSaveOverride = null;
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      McpBridgeController.instance.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pageBg = await tester.runAsync(
      () => _makeSolidImage(400, 400, color: const Color(0xffffffff)),
    );
    addTearDown(() => pageBg!.image.dispose());

    // Part A: H9-03 locked edits 42 MUST abort recovery without touching manifest,
    // and once unlocked, recovery MUST publish revision > 42 so stale edits.bak 42 is ignored!
    late String projId;
    await tester.runAsync(() async {
      final created = await store_io.createLocalProject('R10恢复锁');
      projId = created.id;
      await store_io.saveLocalProjectImage(projId, 'pA', pageBg!.bytes);
      await store_io.saveLocalProjectImage(projId, 'pB', pageBg.bytes);
      const bA = BubblePlacement(
        caption: CaptionLine(speaker: '', text: '健康历史H', bubbleId: 'pA-b1'),
        x: 20,
        y: 20,
        width: 120,
        height: 70,
      );
      const bB = BubblePlacement(
        caption: CaptionLine(speaker: '', text: 'B页气泡', bubbleId: 'pB-b1'),
        x: 20,
        y: 20,
        width: 120,
        height: 70,
      );
      final pA = ImagePage(
        pageId: 'pA',
        name: '01_A.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 400,
        originalHeight: 400,
      )
        ..captions = [bA.caption]
        ..placements = [bA];
      final pB = ImagePage(
        pageId: 'pB',
        name: '02_B.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 400,
        originalHeight: 400,
      )
        ..captions = [bB.caption]
        ..placements = [bB];
      final mf = encodeProjectManifest([pA, pB], buildBcsScript([pA, pB]), revision: 1);
      await store_io.saveLocalProjectManifest(projId, 'R10恢复锁', mf, revision: 1, recordHistory: true);
      pA
        ..captions = const [CaptionLine(speaker: '', text: '旧编辑层42', bubbleId: 'pA-b1')]
        ..placements = const [
          BubblePlacement(
            caption: CaptionLine(speaker: '', text: '旧编辑层42', bubbleId: 'pA-b1'),
            x: 20,
            y: 20,
            width: 120,
            height: 70,
          )
        ];
      final edits42 = encodeProjectEdits([pA, pB], buildBcsScript([pA, pB]), revision: 42);
      pA.dispose();
      pB.dispose();
      await store_io.saveLocalProjectEdits(projId, 'R10恢复锁', edits42);
      final mfFile = File('${tempDir.path}/projects/$projId/manifest.json');
      mfFile.writeAsStringSync('{BROKEN_PRIMARY');
      File('${mfFile.path}.bak').writeAsStringSync('{BROKEN_BAK');
    });

    await tester.pumpWidget(
      MaterialApp(
        home: WorkspaceScreen(
          projectId: projId,
          projectName: 'R10恢复锁',
          onExitToProjects: () {},
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 25));
      if (find.text('项目无法打开').evaluate().isNotEmpty) break;
    }
    expect(find.text('项目无法打开'), findsOneWidget);

    final diskEdits = File('${tempDir.path}/projects/$projId.edits.json');
    final diskMan = File('${tempDir.path}/projects/$projId/manifest.json');
    if (Platform.isWindows) {
      await tester.tap(find.text('恢复历史版本'));
      await tester.pump();
      for (var i = 0; i < 80; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
        await tester.pump(const Duration(milliseconds: 25));
        if (find.text('保存版本历史').evaluate().isNotEmpty) break;
      }
      final lock = diskEdits.openSync(mode: FileMode.append);
      lock.lockSync(FileLock.exclusive, 0, 4);
      try {
        await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(ListTile)).first);
        await tester.pump();
        var sawAbortSnack = false;
        for (var i = 0; i < 120; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump(const Duration(milliseconds: 80));
          if (find.textContaining('版本恢复失败').evaluate().isNotEmpty) {
            sawAbortSnack = true;
            break;
          }
        }
        expect(sawAbortSnack, isTrue,
            reason: 'H9-03: locked edits must surface recovery failure error before unlock');
        expect(
          find.byKey(const ValueKey('workspace-readonly-protection-banner')),
          findsOneWidget,
          reason: 'H9-03: workspace must keep readonly protection banner visible after aborted restore',
        );
        expect(diskMan.readAsStringSync(), '{BROKEN_PRIMARY',
            reason: 'H9-03: locked edits must abort recovery before writing manifest');
      } finally {
        lock.unlockSync(0, 4);
        lock.closeSync();
      }
    }

    // Now unlock & recover cleanly -> manifest revision MUST be > 42!
    await tester.tap(find.text('恢复历史版本').first);
    await tester.pump();
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 25));
      if (find.text('保存版本历史').evaluate().isNotEmpty) break;
    }
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(ListTile)).first);
    await tester.pump();
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
      final st = await tester.runAsync(
        () => McpBridgeController.instance.executeCommand('get_app_state', const {}),
      );
      if ((st?['pageCount'] as int? ?? 0) == 2 && st?['dirty'] == false && st?['switching'] == false) {
        break;
      }
    }
    final persistedMfBytesR10 = await tester.runAsync<Uint8List?>(
      () => store_io.loadLocalProjectManifest(projId),
    );
    final persistedMf =
        jsonDecode(utf8.decode(persistedMfBytesR10!)) as Map<String, dynamic>;
    expect(persistedMf['revision'] as int, greaterThan(42));
    // Simulate new primary edits corruption -> fallback to .bak (rev 42) MUST be ignored!
    final savedGoodEdits = diskEdits.readAsBytesSync();
    diskEdits.writeAsStringSync('{corrupt');
    await tester.runAsync(() async {
      final reopened = await decodeProjectManifest(
        (await store_io.loadLocalProjectManifest(projId))!,
        (id) => store_io.loadLocalProjectImage(projId, id),
        (id) => store_io.loadLocalProjectAsset(projId, id),
      );
      final fallbackEdits = await store_io.loadLocalProjectEdits(projId);
      final applied = await applyProjectEdits(
        fallbackEdits!,
        reopened.pages,
        projectRevision: reopened.revision,
      );
      expect(applied.ignoredStaleEdits, isTrue);
      expect(reopened.pages.first.captions.first.text, '健康历史H');
      for (final p in reopened.pages) {
        p.dispose();
      }
    });
    diskEdits.writeAsBytesSync(savedGoodEdits);

    // Part B: M9-03 pending-drag before panStart across MCP select_page MUST NOT mutate page B,
    // and dragging a sticker then adding a same-ID bubble MUST NOT mutate the new bubble!
    final bridge = McpBridgeController.instance;
    Future<Map<String, dynamic>> mcp(String cmd, Map<String, dynamic> args) async {
      final f = bridge.executeCommand(cmd, args);
      var done = false;
      unawaited(f.then<void>((_) => done = true, onError: (_) => done = true));
      for (var i = 0; !done && i < 150; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(done, isTrue, reason: 'MCP timed out: $cmd');
      return f;
    }

    final canvas = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is PagePainter);
    expect(canvas, findsOneWidget);
    ImagePage activePage() => (tester.widget<CustomPaint>(canvas).painter! as PagePainter).page;
    final box = tester.renderObject<RenderBox>(canvas);
    final start = box.localToGlobal(Offset(80 * box.size.width / 400, 55 * box.size.height / 400));

    // Pending-drag case (down on A, switch to B BEFORE moving)
    final gPending = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 16));
    await mcp('select_page', {'pageIndex': 1});
    await tester.pump();
    expect(activePage().pageId, 'pB');
    await gPending.moveBy(const Offset(48, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await gPending.moveBy(const Offset(24, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await gPending.up();
    await tester.pump();
    expect(activePage().placements.single.x, 20.0,
        reason: 'M9-03: pointer downed on A before select_page(B) must not drag B');

    // Same-ID sticker drag vs newly added bubble case
    await mcp('select_page', {'pageIndex': 0});
    await tester.pump();
    final stickerRes = await mcp('add_sticker_from_file', {
      'pageIndex': 0,
      'file': {'name': 's.png', 'base64': base64Encode(pageBg!.bytes)},
      'x': 20,
      'y': 20,
      'width': 120,
      'height': 70,
    });
    await tester.pump();
    final sameId = stickerRes['stickerId'] as String;
    final gSame = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 16));
    await gSame.moveBy(const Offset(48, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await mcp('add_bubble', {
      'pageIndex': 0,
      'bubbleId': sameId,
      'text': 'same-id',
      'x': 80,
      'y': 200,
    });
    await tester.pump();
    await gSame.moveBy(const Offset(48, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await gSame.up();
    await tester.pump();
    expect(activePage().placements.last.x, 80.0,
        reason: 'M9-03: dragging sticker must not mutate a newly selected same-ID bubble');

    // Part C: M9-02 "清空图片并重新导入" (replace_all) MUST retire old `pA-b1`!
    ScaffoldMessenger.of(tester.element(canvas)).clearSnackBars();
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    debugPickImageFilesOverride = ({bool allowMultiple = true}) async => [
          OpenedBinaryFile(name: 'Fresh.png', bytes: pageBg.bytes),
        ];
    await tester.tap(find.byTooltip('更多图片选项'));
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.text('清空图片并重新导入'));
    await tester.pump();
    for (var i = 0; i < 120; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
      final st = await mcp('get_app_state', {});
      if (st['pageCount'] == 1 && st['dirty'] == false) break;
    }
    Object? reuseAfterReplaceAll;
    try {
      await mcp('add_bubble', {'pageIndex': 0, 'bubbleId': 'pA-b1', 'text': '禁止复用'});
    } catch (e) {
      reuseAfterReplaceAll = e;
    }
    expect(reuseAfterReplaceAll, isA<ArgumentError>(),
        reason: 'M9-02: replace_all must retire old page bubbleIds');
  });

  test('Round 11 (H9-02, Obs 1, Obs 2): cross-isolate real Windows lock, .bak preservation on locked temp rename, transient/persistent catalog lock, and concurrent immutable image race',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r11_io_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    addTearDown(() {
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    Uint8List makeEdits(int rev) => Uint8List.fromList(utf8.encode(jsonEncode({
          'format': 'bubble-caption-studio-edits',
          'schemaVersion': 3,
          'revision': rev,
          'pages': const [
            {'pageId': 'p1', 'captions': [], 'placements': [], 'placedImages': []},
          ],
        })));
    int readRev(File f) =>
        (jsonDecode(f.readAsStringSync()) as Map<String, dynamic>)['revision'] as int;

    // 1. Obs 2: Concurrent distinct-bytes first-write on same image key -> 0/10 double-success.
    final raceProjId = (await store_io.createLocalProject('obs2-race')).id;
    var bothSucceeded = 0;
    for (var i = 0; i < 10; i++) {
      final bytesA = Uint8List.fromList(utf8.encode('R11-IMG-A-$i'));
      final bytesB = Uint8List.fromList(utf8.encode('R11-IMG-B-$i'));
      final key = 'race-p-$i';
      var okA = false;
      var okB = false;
      await Future.wait([
        store_io.saveLocalProjectImage(raceProjId, key, bytesA).then((_) => okA = true).catchError((_) => false),
        store_io.saveLocalProjectImage(raceProjId, key, bytesB).then((_) => okB = true).catchError((_) => false),
      ]);
      if (okA && okB) bothSucceeded++;
      expect(okA != okB, isTrue, reason: 'Obs 2 (#$i): exactly one concurrent distinct writer must succeed');
      final stored = await store_io.loadLocalProjectImage(raceProjId, key);
      expect(stored, okA ? bytesA : bytesB);
    }
    expect(bothSucceeded, 0);

    if (Platform.isWindows) {
      // 2. H9-02: Cross-isolate real Windows lock preserves BOTH rev 10 & rev 42 across [primary, bak].
      final lockProjId = (await store_io.createLocalProject('h902-lock')).id;
      final primary = File('${tempDir.path}/projects/$lockProjId.edits.json');
      final bak = File('${primary.path}.bak');
      primary.writeAsBytesSync(makeEdits(9), flush: true);
      bak.writeAsBytesSync(makeEdits(7), flush: true);
      final holdPrimary = primary.openSync(mode: FileMode.append);
      holdPrimary.lockSync(FileLock.exclusive, 0, 4);
      RandomAccessFile? holdTmp;
      final writerA = store_io.saveLocalProjectEdits(lockProjId, 'writer-10', makeEdits(10));
      final sw = Stopwatch()..start();
      try {
        try {
          while (holdTmp == null) {
            final matches = primary.parent
                .listSync()
                .whereType<File>()
                .where((f) => f.path.contains('$lockProjId.edits.json.tmp-'))
                .toList();
            if (matches.isNotEmpty && matches.first.lengthSync() == makeEdits(10).length) {
              holdTmp = matches.first.openSync(mode: FileMode.append);
              holdTmp.lockSync(FileLock.exclusive, 0, 4);
              break;
            }
            if (sw.elapsedMilliseconds > 400) fail('Writer A temp file did not appear');
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
        } finally {
          holdPrimary.unlockSync(0, 4);
          holdPrimary.closeSync();
        }
        // H9-02-B (Round 12): Staging must NOT prematurely overwrite `.bak`
        // before holding the commit lock! Allow Writer A to settle onto its
        // locked `.tmp-` staging step and verify `.bak` stays untouched at 7.
        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(readRev(bak), 7);
        final bRev = await _r11CrossIsolateWriteEdits(tempDir.path, lockProjId, 42);
        expect(bRev, 42);
        expect(readRev(primary), 42);
      } finally {
        holdTmp?.unlockSync(0, 4);
        holdTmp?.closeSync();
      }
      await writerA;
      expect([readRev(primary), readRev(bak)], containsAll([10, 42]),
          reason: 'H9-02: cross-isolate commit must preserve rev 42 in .bak instead of clobbering it');

      // 3. H9-02: Healthy .bak survives locked .btmp source AND destination rename failures.
      for (final lockSource in [true, false]) {
        final bkProjId = (await store_io.createLocalProject('h902-bak-$lockSource')).id;
        final pFile = File('${tempDir.path}/projects/$bkProjId.edits.json');
        final bFile = File('${pFile.path}.bak');
        pFile.writeAsBytesSync(makeEdits(9), flush: true);
        bFile.writeAsBytesSync(makeEdits(7), flush: true);
        final outer = Zone.current;
        var attempts = 0;
        RandomAccessFile? bLock;
        Object? err;
        try {
          await IOOverrides.runZoned(
            () => store_io.saveLocalProjectEdits(bkProjId, 'book', makeEdits(10)),
            createFile: (path) {
              final real = outer.run(() => File(path));
              if (!path.contains('$bkProjId.edits.json.bak.btmp-')) return real;
              return _R11ObserveTmpFile(real, () async {
                attempts++;
                if (attempts == 1) {
                  bLock = (lockSource ? real : bFile).openSync(mode: FileMode.append);
                  bLock!.lockSync(FileLock.exclusive, 0, 4);
                }
              });
            },
          );
        } on FileSystemException catch (e) {
          err = e;
        } finally {
          bLock?.unlockSync(0, 4);
          bLock?.closeSync();
        }
        expect(err, isA<FileSystemException>());
        expect(readRev(pFile), 9);
        expect(bFile.existsSync(), isTrue);
        expect(readRev(bFile), 7);
      }

      // 4. Obs 1: Transient 70ms Windows lock on catalog.json retries cleanly without losing projects;
      //    persistent lock throws FileSystemException instead of returning stale .bak!
      final catDir = Directory.systemTemp.createTempSync('bcs_r11_cat_');
      PathProviderPlatform.instance = _TestAppPaths(catDir.path);
      addTearDown(() {
        try {
          if (catDir.existsSync()) catDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      await store_io.createLocalProject('first');
      await store_io.createLocalProject('second');
      final catFile = File('${catDir.path}/projects/catalog.json');
      final transientHandle = catFile.openSync(mode: FileMode.append);
      transientHandle.lockSync(FileLock.exclusive, 0, 4);
      final releaseTransient = Future<void>.delayed(const Duration(milliseconds: 70), () {
        transientHandle.unlockSync(0, 4);
        transientHandle.closeSync();
      });
      try {
        await store_io.createLocalProject('third');
      } finally {
        await releaseTransient;
      }
      await store_io.createLocalProject('fourth');
      final listedNames = (await store_io.listLocalProjects()).map((e) => e.name).toList();
      expect(listedNames, ['fourth', 'third', 'second', 'first']);

      final persistHandle = catFile.openSync(mode: FileMode.append);
      persistHandle.lockSync(FileLock.exclusive, 0, 4);
      try {
        await expectLater(
          store_io.listLocalProjects(),
          throwsA(isA<FileSystemException>()),
        );
      } finally {
        persistHandle.unlockSync(0, 4);
        persistHandle.closeSync();
      }
    }
  });

  test('Round 11 (M9-01): via-combo checkpoint restore replays sibling bubble delete/edit/unbind symmetrically for force=false and force=true',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r11_m901_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final mcp = McpBridgeController.instance;
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    final sample = await _makeSolidImage(24, 24, color: const Color(0xffaabbcc));
    final pngB64 = base64Encode(sample.bytes);
    addTearDown(() {
      sample.image.dispose();
      bubbleLib.debugReset();
      tailLib.debugClear();
      mcp.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    for (final force in [false, true]) {
      for (final op in ['delete', 'edit', 'unbind']) {
        final iterDir = Directory('${tempDir.path}/iter_${force}_$op')
          ..createSync(recursive: true);
        PathProviderPlatform.instance = _TestAppPaths(iterDir.path);
        bubbleLib.debugReset();
        tailLib.debugClear();
        mcp.debugClearCheckpoints();
        const tailY = 'ct-r11-y';
        const bubbleC = 'cb-r11-c';
        final tailX = (await mcp.executeCommand(
          'create_custom_tail',
          {'name': 'X1'},
          activityId: 'x1',
        ))['tailStyleId'] as String;
        Map<String, Object?> styleJson(String id, String tailId) => {
              'id': id,
              'name': id,
              'imageBase64': pngB64,
              'imageWidth': 24,
              'imageHeight': 24,
              'supportsTail': true,
              'defaultTailStyle': 'custom',
              'defaultCustomTailStyleId': tailId,
            };
        final packJson = jsonEncode({
          'format': customBubblePackFormat,
          'schemaVersion': 1,
          'styles': [styleJson('cb-r11-b', tailX), styleJson(bubbleC, tailY)],
          'bundledTails': [
            {...tailLib.styleFor(tailX)!.toJson(), 'name': 'X2'},
            {...tailLib.styleFor(tailX)!.toJson(), 'id': tailY, 'name': 'Y'},
          ],
        });
        await mcp.executeCommand('import_custom_bubble_pack', {'packJson': packJson}, activityId: 'combo');
        await mcp.executeCommand(
          op == 'delete' ? 'delete_custom_bubble' : 'update_custom_bubble',
          {
            'styleId': bubbleC,
            if (op == 'edit') 'name': 'modified-C',
            if (op == 'unbind') 'supportsTail': false,
          },
          activityId: 'change',
        );
        await mcp.executeCommand('update_custom_tail', {'tailStyleId': tailX, 'name': 'X3'}, activityId: 'x3');

        Future<Map<String, dynamic>> snapshotDisk() async {
          final bs = await bubble_io.loadCustomBubbleLibrary();
          final ts = await tail_io.loadCustomTailLibrary();
          return {
            'bubbles': {for (final s in bs) s.id: s.toJson()},
            'tails': {for (final s in ts) s.id: s.toJson()},
          };
        }

        final target = await snapshotDisk();
        await mcp.restoreActivity('x1', forceOverwrite: force);
        await mcp.restoreActivity('combo', forceOverwrite: force);
        expect(bubbleLib.styleFor(bubbleC)?.defaultCustomTailStyleId, tailY);
        await mcp.restoreActivity('x3', forceOverwrite: force);
        final actual = await snapshotDisk();
        expect(actual, target, reason: 'M9-01 ($op, force=$force): via-combo restore must match target X3');
        expect(mcp.checkpointFor('change')?.reverted, isFalse);
      }
    }
  });

  testWidgets('Round 11 (M9-02 & M9-03): BCS script retired-ID rejection, revertActivity(import_images) retirement, multi-pointer/cancel-touch/post-delete alias drag isolation',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r11_ws_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    CustomBubbleLibrary.instance.debugSaveOverride = (_) async {};
    CustomTailLibrary.instance.debugSaveOverride = (_) async {};
    McpBridgeController.instance.debugClearCheckpoints();
    addTearDown(() {
      debugPickImageFilesOverride = null;
      CustomBubbleLibrary.instance.debugSaveOverride = null;
      CustomTailLibrary.instance.debugSaveOverride = null;
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      McpBridgeController.instance.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pageBg = await tester.runAsync(
      () => _makeSolidImage(400, 400, color: const Color(0xffffffff)),
    );
    addTearDown(() => pageBg!.image.dispose());

    late String projId;
    await tester.runAsync(() async {
      final created = await store_io.createLocalProject('第11轮工作区回归');
      projId = created.id;
      await store_io.saveLocalProjectImage(projId, 'pA', pageBg!.bytes);
      await store_io.saveLocalProjectImage(projId, 'pB', pageBg.bytes);
      const bA = BubblePlacement(
        caption: CaptionLine(speaker: '', text: 'A页气泡', bubbleId: 'pA-b1'),
        x: 20,
        y: 20,
        width: 120,
        height: 70,
      );
      const bB = BubblePlacement(
        caption: CaptionLine(speaker: '', text: 'B页气泡', bubbleId: 'pB-b1'),
        x: 20,
        y: 20,
        width: 120,
        height: 70,
      );
      final pA = ImagePage(
        pageId: 'pA',
        name: '01_A.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 400,
        originalHeight: 400,
      )
        ..captions = [bA.caption]
        ..placements = [bA];
      final pB = ImagePage(
        pageId: 'pB',
        name: '02_B.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 400,
        originalHeight: 400,
      )
        ..captions = [bB.caption]
        ..placements = [bB];
      final manifest = encodeProjectManifest([pA, pB], buildBcsScript([pA, pB]), revision: 1);
      pA.dispose();
      pB.dispose();
      await store_io.saveLocalProjectManifest(projId, '第11轮工作区回归', manifest, revision: 1);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: WorkspaceScreen(
          projectId: projId,
          projectName: '第11轮工作区回归',
          onExitToProjects: () {},
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 25));
      if (find.text('调整排版').evaluate().isNotEmpty &&
          find.byKey(const ValueKey('page-menu-0')).evaluate().isNotEmpty) {
        break;
      }
    }

    final bridge = McpBridgeController.instance;
    final canvas = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is PagePainter);
    expect(canvas, findsOneWidget);
    ImagePage activePage() => (tester.widget<CustomPaint>(canvas).painter! as PagePainter).page;
    Future<Map<String, dynamic>> mcp(String cmd, Map<String, dynamic> args, {String? activityId}) async {
      final f = bridge.executeCommand(cmd, args, activityId: activityId);
      var done = false;
      unawaited(f.then<void>((_) => done = true, onError: (_) => done = true));
      for (var i = 0; !done && i < 150; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(done, isTrue, reason: 'MCP timed out: $cmd');
      return f;
    }

    final box = tester.renderObject<RenderBox>(canvas);
    final start = box.localToGlobal(Offset(80 * box.size.width / 400, 55 * box.size.height / 400));

    // 1. M9-03 multi-pointer pending (pointer 14 on A -> select_page(1) -> pointer 15 on B -> move 14)
    final g1 = await tester.startGesture(start, pointer: 14, kind: PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 16));
    await mcp('select_page', {'pageIndex': 1});
    await tester.pump();
    expect(activePage().pageId, 'pB');
    final g2 = await tester.startGesture(start + const Offset(28, 0), pointer: 15);
    await tester.pump(const Duration(milliseconds: 16));
    final bInitialX = activePage().placements.single.x;
    await g1.moveBy(const Offset(48, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await g1.up();
    await g2.up();
    await tester.pump();
    expect(activePage().placements.single.x, bInitialX,
        reason: 'M9-03: stale pointer 14 from page A must not drag page B even after pointer 15 down');

    // 2. M9-03 cancel-touch (pointer 14 on A -> select_page(1) -> pointer 15 down + move + cancel -> move 14)
    await mcp('select_page', {'pageIndex': 0});
    await tester.pump();
    final g3 = await tester.startGesture(start, pointer: 16, kind: PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 16));
    await mcp('select_page', {'pageIndex': 1});
    await tester.pump();
    final g4 = await tester.startGesture(start + const Offset(28, 0), pointer: 17);
    await tester.pump(const Duration(milliseconds: 16));
    await g4.moveBy(const Offset(48, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await g4.cancel();
    await tester.pump(const Duration(milliseconds: 16));
    final bAfterCancelX = activePage().placements.single.x;
    await g3.moveBy(const Offset(48, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await g3.up();
    await tester.pump();
    expect(activePage().placements.single.x, bAfterCancelX,
        reason: 'M9-03: stale pointer 16 must stay invalidated after pointer 17 cancel');

    // 3. M9-03 single-drag post-delete alias + M9-02 BCS retired-ID rejection
    await mcp('select_page', {'pageIndex': 0});
    await tester.pump();
    final exportedScript = (await mcp('export_bcs_script', {}))['script'] as String;
    final gAlias = await tester.startGesture(start, pointer: 18);
    await tester.pump(const Duration(milliseconds: 16));
    await mcp('delete_bubble', {'bubbleId': 'pA-b1'});
    expect(activePage().placements, isEmpty);
    await mcp('import_bcs_script', {'script': exportedScript.replaceFirst('A页气泡', '新气泡')});
    await tester.pump();
    final reimported = activePage().placements.single;
    expect(reimported.caption.bubbleId, isNot('pA-b1'),
        reason: 'M9-02: import_bcs_script must NOT reuse retired bubbleId pA-b1');
    final beforeAliasX = reimported.x;
    await gAlias.moveBy(const Offset(48, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await gAlias.up();
    await tester.pump();
    expect(activePage().placements.single.x, beforeAliasX,
        reason: 'M9-03: pointer downed before delete_bubble must not drag reimported bubble');

    // 4. M9-02 revertActivity('import_images') must retire bubbles created on the reverted page
    await mcp(
      'import_images',
      {
        'files': [
          {'name': 'temp_new.png', 'base64': base64Encode(pageBg!.bytes)},
        ],
      },
      activityId: 'r11-imp-1',
    );
    await mcp('add_bubble', {'text': 'temp-page-bubble'}, activityId: 'r11-add-1');
    final removedBubbleId = activePage().placements.single.caption.bubbleId;
    await bridge.revertActivity('r11-imp-1', forceOverwrite: true);
    await tester.pump();
    Object? reuseRemovedErr;
    try {
      await mcp('add_bubble', {'pageId': 'pA', 'bubbleId': removedBubbleId, 'text': 'forbidden reuse'});
    } catch (e) {
      reuseRemovedErr = e;
    }
    expect(reuseRemovedErr, isA<ArgumentError>(),
        reason: 'M9-02: reverting import_images must retire bubbleIds from the removed page');

    await mcp('save_project', {});
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('Round 12 (H9-02-A/B & R12-CAT): concurrent isolate temp uniqueness, failed save preserves healthy .bak, and cross-isolate project/history catalog merge',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    addTearDown(() => PathProviderPlatform.instance = originalProvider);

    // 1. H9-02-A: 15 pairs of fresh isolates concurrently saving same edits -> 0 rename errors, 0 lost acks.
    var collision = 0;
    var falseSuccess = 0;
    var otherErr = 0;
    for (var r = 0; r < 15; r++) {
      final root = Directory.systemTemp.createTempSync('bcs_r12_col_');
      Directory('${root.path}/projects').createSync(recursive: true);
      try {
        final res = await Future.wait([
          _r12CrossIsolateEditReturn(root.path, 'book', 10),
          _r12CrossIsolateEditReturn(root.path, 'book', 42),
        ]);
        final primary = File('${root.path}/projects/book.edits.json');
        final bak = File('${primary.path}.bak');
        final revs = [
          for (final f in [primary, bak])
            if (f.existsSync())
              (jsonDecode(f.readAsStringSync()) as Map<String, dynamic>)['revision'] as int,
        ];
        final ack = [if (res[0] == 'ok') 10, if (res[1] == 'ok') 42];
        if (ack.any((v) => !revs.contains(v))) falseSuccess++;
        if (res.any((e) => e.contains('errno = 2'))) {
          collision++;
        } else if (ack.length != 2) {
          otherErr++;
        }
      } finally {
        if (root.existsSync()) root.deleteSync(recursive: true);
      }
    }
    expect([collision, otherErr, falseSuccess], [0, 0, 0]);

    // 2. H9-02-B: Failed save with locked .tmp- MUST preserve preexisting primary=10 / bak=42 / max=42!
    if (Platform.isWindows) {
      final root = Directory.systemTemp.createTempSync('bcs_r12_h902b_');
      PathProviderPlatform.instance = _TestAppPaths(root.path);
      try {
        Uint8List mkEdits(int rev) => Uint8List.fromList(utf8.encode(jsonEncode({
              'format': 'bubble-caption-studio-edits',
              'schemaVersion': 3,
              'revision': rev,
              'pages': const [
                {'pageId': 'p1', 'captions': [], 'placements': [], 'placedImages': []},
              ],
            })));
        int readRev(File f) =>
            (jsonDecode(f.readAsStringSync()) as Map<String, dynamic>)['revision'] as int;
        final id = (await store_io.createLocalProject('seed')).id;
        final f = File('${root.path}/projects/$id.edits.json');
        final b = File('${f.path}.bak');
        f.writeAsBytesSync(mkEdits(10), flush: true);
        b.writeAsBytesSync(mkEdits(42), flush: true);
        final holdPrimary = f.openSync(mode: FileMode.append);
        holdPrimary.lockSync(FileLock.exclusive, 0, 4);
        final save = store_io.saveLocalProjectEdits(id, 'A', mkEdits(11));
        RandomAccessFile? holdTmp;
        Object? failure;
        try {
          try {
            final sw = Stopwatch()..start();
            while (holdTmp == null) {
              final temp = f.parent
                  .listSync()
                  .whereType<File>()
                  .where((file) => file.path.contains('$id.edits.json.tmp-'))
                  .firstOrNull;
              if (temp != null && temp.lengthSync() == mkEdits(11).length) {
                holdTmp = temp.openSync(mode: FileMode.append);
                holdTmp.lockSync(FileLock.exclusive, 0, 4);
                break;
              }
              if (sw.elapsedMilliseconds > 500) fail('tmp file did not appear');
              await Future<void>.delayed(const Duration(milliseconds: 1));
            }
          } finally {
            holdPrimary.unlockSync(0, 4);
            holdPrimary.closeSync();
          }
          await save;
        } on FileSystemException catch (e) {
          failure = e;
        } finally {
          holdTmp?.unlockSync(0, 4);
          holdTmp?.closeSync();
        }
        expect(failure, isA<FileSystemException>());
        expect(readRev(f), 10);
        expect(readRev(b), 42);
        expect(await store_io.inspectLocalProjectMaxPersistedRevision(id), 42);
      } finally {
        if (root.existsSync()) root.deleteSync(recursive: true);
      }
    }

    // 3. R12-CAT: Deterministic cross-isolate project catalog & history catalog RMW merge + natural overlap.
    for (final history in [false, true]) {
      final root = Directory.systemTemp.createTempSync('bcs_r12_cat_');
      PathProviderPlatform.instance = _TestAppPaths(root.path);
      try {
        Uint8List pack(int rev) => Uint8List.fromList(utf8.encode(jsonEncode({
              'format': 'bubble-caption-studio',
              'schemaVersion': 3,
              'allowEmptyPages': true,
              'pages': const [],
              'revision': rev,
              'script': 'rev $rev',
            })));
        final id = (await store_io.createLocalProject('seed')).id;
        if (history) {
          await store_io.saveLocalProject(id, 'book', pack(1), revision: 1);
        }
        final started = Completer<void>();
        final resume = Completer<void>();
        final outer = Zone.current;
        final writerA = IOOverrides.runZoned(
          () async {
            if (history) {
              await store_io.saveLocalProject(id, 'book', pack(2), revision: 2);
            } else {
              await store_io.createLocalProject('A');
            }
          },
          createFile: (path) {
            final f = outer.run(() => File(path));
            if (path.replaceAll('\\', '/').contains(
                  history ? '/history/catalog.json.tmp-' : '/projects/catalog.json.tmp-',
                )) {
              return _R11ObserveTmpFile(f, () async {
                if (!started.isCompleted) started.complete();
                await resume.future;
              });
            }
            return f;
          },
        );
        await started.future.timeout(const Duration(seconds: 5));
        try {
          if (history) {
            await _r12CrossIsolateSavePacked(root.path, id, 3);
          } else {
            await _r12CrossIsolateCreate(root.path, 'B');
          }
        } finally {
          resume.complete();
        }
        await writerA;
        if (history) {
          final revs = (await store_io.listLocalProjectVersions(id))
              .map((v) => v.revision)
              .toList();
          expect(revs, unorderedEquals([1, 2, 3]));
        } else {
          final names = (await store_io.listLocalProjects())
              .map((p) => p.name)
              .toList();
          expect(names, unorderedEquals(['seed', 'A', 'B']));
        }
      } finally {
        if (root.existsSync()) root.deleteSync(recursive: true);
      }
    }

    // Simultaneous natural create overlap (6 rounds)
    for (var r = 0; r < 6; r++) {
      final root = Directory.systemTemp.createTempSync('bcs_r12_nat_');
      PathProviderPlatform.instance = _TestAppPaths(root.path);
      try {
        await store_io.createLocalProject('seed');
        final ids = await Future.wait([
          _r12CrossIsolateCreate(root.path, 'A'),
          _r12CrossIsolateCreate(root.path, 'B'),
        ]);
        final live = await store_io.listLocalProjects();
        expect(ids.toSet().length, 2);
        expect(live.length, 3);
      } finally {
        if (root.existsSync()) root.deleteSync(recursive: true);
      }
    }
  });

  test('Round 12 (M9-01-A & M9-01-B): full 36-case combo pack closure (pure-frame, reused-tail, unbind, reverse sibling, cross-combo rebind)',
      () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r12_m901_');
    final mcp = McpBridgeController.instance;
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    final sample = await _makeSolidImage(24, 24, color: const Color(0xffaabbcc));
    final pngB64 = base64Encode(sample.bytes);
    addTearDown(() {
      sample.image.dispose();
      bubbleLib.debugReset();
      tailLib.debugClear();
      mcp.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    Future<Map<String, dynamic>> snapshotDisk() async {
      final bs = await bubble_io.loadCustomBubbleLibrary();
      final ts = await tail_io.loadCustomTailLibrary();
      return {
        'bubbles': {for (final s in bs) s.id: s.toJson()},
        'tails': {for (final s in ts) s.id: s.toJson()},
      };
    }

    Map<String, Object?> styleJson(String id, String? tailId) => {
          'id': id,
          'name': id,
          'imageBase64': pngB64,
          'imageWidth': 24,
          'imageHeight': 24,
          'supportsTail': tailId != null,
          if (tailId != null) 'defaultTailStyle': 'custom',
          if (tailId != null) 'defaultCustomTailStyleId': tailId,
        };

    Future<void> resetIter(String label) async {
      final iterDir = Directory('${tempDir.path}/iter_$label')..createSync(recursive: true);
      PathProviderPlatform.instance = _TestAppPaths(iterDir.path);
      bubbleLib.debugReset();
      tailLib.debugClear();
      mcp.debugClearCheckpoints();
    }

    Future<void> importPack(String aid, List<dynamic> styles, List<dynamic> tails) =>
        mcp.executeCommand(
          'import_custom_bubble_pack',
          {
            'packJson': jsonEncode({
              'format': customBubblePackFormat,
              'schemaVersion': 1,
              'styles': styles,
              'bundledTails': tails,
            }),
          },
          activityId: aid,
        );

    const bId = 'cb-r12-b';
    const cId = 'cb-r12-c';

    // Part A: Forward via-combo across pure-frame, reused-tail, and unbind->change
    for (final force in [false, true]) {
      for (final mode in ['frame', 'reuse', 'unbind']) {
        for (final op in ['delete', 'edit']) {
          await resetIter('a-$mode-$op-$force');
          final y = mode == 'reuse'
              ? (await mcp.executeCommand('create_custom_tail', {'name': 'y1'}, activityId: 'y1'))['tailStyleId']
                  as String
              : 'ct-r12-y';
          final x = (await mcp.executeCommand('create_custom_tail', {'name': 'x1'}, activityId: 'x1'))['tailStyleId']
              as String;
          await importPack('combo', [styleJson(bId, x), styleJson(cId, mode == 'frame' ? null : y)], [
            {...tailLib.styleFor(x)!.toJson(), 'name': 'x2'},
            if (mode == 'reuse')
              tailLib.styleFor(y)!.toJson()
            else if (mode != 'frame')
              {...tailLib.styleFor(x)!.toJson(), 'id': y, 'name': 'y1'},
          ]);
          if (mode == 'unbind') {
            await mcp.executeCommand('update_custom_bubble', {'styleId': cId, 'supportsTail': false},
                activityId: 'unbind');
          }
          await mcp.executeCommand(
            op == 'delete' ? 'delete_custom_bubble' : 'update_custom_bubble',
            {'styleId': cId, if (op == 'edit') 'name': 'modified-C'},
            activityId: 'change',
          );
          await mcp.executeCommand('update_custom_tail', {'tailStyleId': x, 'name': 'x3'}, activityId: 'x3');
          final target = await snapshotDisk();
          await mcp.restoreActivity('x1', forceOverwrite: force);
          await mcp.restoreActivity(mode == 'unbind' ? 'unbind' : 'combo', forceOverwrite: force);
          await mcp.restoreActivity('x3', forceOverwrite: force);
          expect(await snapshotDisk(), target, reason: 'M9-01-A forward $mode/$op force=$force');
          expect(mcp.checkpointFor('change')?.reverted, isFalse);
        }
      }
    }

    // Part B: Reverse sibling bubble edit/delete/unbind (X4 -> X3)
    for (final force in [false, true]) {
      for (final op in ['delete', 'edit', 'unbind']) {
        await resetIter('b-sib-$op-$force');
        const y = 'ct-r12-y';
        final x = (await mcp.executeCommand('create_custom_tail', {'name': 'x1'}, activityId: 'x1'))['tailStyleId']
            as String;
        await importPack('combo', [styleJson(bId, x), styleJson(cId, y)], [
          {...tailLib.styleFor(x)!.toJson(), 'name': 'x2'},
          {...tailLib.styleFor(x)!.toJson(), 'id': y, 'name': 'y1'},
        ]);
        await mcp.executeCommand('update_custom_tail', {'tailStyleId': x, 'name': 'x3'}, activityId: 'x3');
        final target3 = await snapshotDisk();
        await mcp.executeCommand(
          op == 'delete' ? 'delete_custom_bubble' : 'update_custom_bubble',
          {'styleId': cId, if (op == 'edit') 'name': 'mod', if (op == 'unbind') 'supportsTail': false},
          activityId: 'change',
        );
        await mcp.executeCommand('update_custom_tail', {'tailStyleId': x, 'name': 'x4'}, activityId: 'x4');
        final target4 = await snapshotDisk();
        await mcp.restoreActivity('x1', forceOverwrite: force);
        await mcp.restoreActivity('x3', forceOverwrite: force);
        expect(await snapshotDisk(), target3);
        await mcp.restoreActivity('x4', forceOverwrite: force);
        expect(await snapshotDisk(), target4);
        await mcp.restoreActivity('x3', forceOverwrite: force);
        expect(await snapshotDisk(), target3, reason: 'M9-01-A reverse sibling $op force=$force');
        expect(mcp.checkpointFor('change')?.reverted, isTrue);
      }
    }

    // Part C: M9-01-B cross-combo rebind (`combo1 -> combo2(D->Z) -> rebind(B/C -> Z) -> X3 -> restore(combo1) -> restore(X3)`)
    for (final force in [false, true]) {
      for (final targetBubble in [bId, cId]) {
        await resetIter('c-$targetBubble-$force');
        const y = 'ct-r12-y';
        const z = 'ct-r12-z';
        final x = (await mcp.executeCommand('create_custom_tail', {'name': 'x1'}, activityId: 'x1'))['tailStyleId']
            as String;
        await importPack('combo1', [styleJson(bId, x), styleJson(cId, y)], [
          {...tailLib.styleFor(x)!.toJson(), 'name': 'x2'},
          {...tailLib.styleFor(x)!.toJson(), 'id': y, 'name': 'y1'},
        ]);
        await importPack('combo2', [styleJson('cb-r12-d', z)], [
          {...tailLib.styleFor(x)!.toJson(), 'id': z, 'name': 'z1'},
        ]);
        await mcp.executeCommand('update_custom_bubble', {'styleId': targetBubble, 'defaultCustomTailStyleId': z},
            activityId: 'rebind');
        await mcp.executeCommand('update_custom_tail', {'tailStyleId': x, 'name': 'x3'}, activityId: 'x3');
        final target = await snapshotDisk();
        await mcp.restoreActivity('combo1', forceOverwrite: force);
        expect(mcp.checkpointFor('combo2')?.reverted, isTrue);
        await mcp.restoreActivity('x3', forceOverwrite: force);
        expect(await snapshotDisk(), target, reason: 'M9-01-B cross-combo rebind $targetBubble force=$force');
        expect(mcp.checkpointFor('combo2')?.reverted, isFalse);
      }
    }
  });

  testWidgets('Round 12 (M9-02, M9-03-A, M9-03-B, zoom-alias, JS suffix cap): cross-project retirement isolation, tail-cancel/other-page safety, slider target pinning, zoomed stale pan block, and large suffix safety',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    FilePicker? originalPicker;
    try {
      originalPicker = FilePicker.platform;
    } catch (_) {
      originalPicker = null;
    }
    final tempDir = Directory.systemTemp.createTempSync('bcs_r12_ws_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    CustomBubbleLibrary.instance.debugSaveOverride = (_) async {};
    CustomTailLibrary.instance.debugSaveOverride = (_) async {};
    McpBridgeController.instance.debugClearCheckpoints();
    addTearDown(() {
      if (originalPicker != null) {
        FilePicker.platform = originalPicker;
      }
      CustomBubbleLibrary.instance.debugSaveOverride = null;
      CustomTailLibrary.instance.debugSaveOverride = null;
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      McpBridgeController.instance.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pageBg = await tester.runAsync(
      () => _makeSolidImage(400, 400, color: const Color(0xffffffff)),
    );
    addTearDown(() => pageBg!.image.dispose());

    late String projId;
    await tester.runAsync(() async {
      final created = await store_io.createLocalProject('第12轮工作区回归');
      projId = created.id;
      await store_io.saveLocalProjectImage(projId, 'pA', pageBg!.bytes);
      await store_io.saveLocalProjectImage(projId, 'pB', pageBg.bytes);
      const bA = BubblePlacement(
        caption: CaptionLine(speaker: '', text: 'A页气泡', bubbleId: 'pA-b1'),
        x: 20,
        y: 20,
        width: 120,
        height: 70,
        tailTipOffsetX: 0.8,
        tailTipOffsetY: 1.15,
      );
      const bB = BubblePlacement(
        caption: CaptionLine(speaker: '', text: 'B页气泡', bubbleId: 'pB-b1'),
        x: 20,
        y: 20,
        width: 120,
        height: 70,
        tailTipOffsetX: 0.8,
        tailTipOffsetY: 1.15,
      );
      final pA = ImagePage(
        pageId: 'pA',
        name: '01_A.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 400,
        originalHeight: 400,
      )
        ..captions = [bA.caption]
        ..placements = [bA];
      final pB = ImagePage(
        pageId: 'pB',
        name: '02_B.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 400,
        originalHeight: 400,
      )
        ..captions = [bB.caption]
        ..placements = [bB];
      final manifest = encodeProjectManifest([pA, pB], buildBcsScript([pA, pB]), revision: 1);
      pA.dispose();
      pB.dispose();
      await store_io.saveLocalProjectManifest(projId, '第12轮工作区回归', manifest, revision: 1);
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: WorkspaceScreen(
          projectId: projId,
          projectName: '第12轮工作区回归',
          onExitToProjects: () {},
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 25));
      if (find.text('调整排版').evaluate().isNotEmpty &&
          find.byKey(const ValueKey('page-menu-0')).evaluate().isNotEmpty) {
        break;
      }
    }

    final bridge = McpBridgeController.instance;
    final canvas = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is PagePainter);
    expect(canvas, findsOneWidget);
    ImagePage activePage() => (tester.widget<CustomPaint>(canvas).painter! as PagePainter).page;
    Future<Map<String, dynamic>> mcp(String cmd, Map<String, dynamic> args) async {
      final f = bridge.executeCommand(cmd, args);
      var done = false;
      unawaited(f.then<void>((_) => done = true, onError: (_) => done = true));
      for (var i = 0; !done && i < 150; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(done, isTrue, reason: 'MCP timed out: $cmd');
      return f;
    }

    Offset relative(double x, double y) {
      final box = tester.renderObject<RenderBox>(canvas);
      return box.localToGlobal(Offset(x * box.size.width / 400, y * box.size.height / 400));
    }

    Future<Offset> enterTailAndLocateTip() async {
      await tester.tapAt(relative(80, 55));
      await tester.pump();
      final btn = find.byKey(const ValueKey('canvas-toggle-tail-edit-mode'));
      await tester.tap(btn.first);
      await tester.pump();
      final b = activePage().placements.single;
      final tip = bubbleTailControlGeometry(Rect.fromLTWH(b.x, b.y, b.width, b.height), b).tip;
      return relative(tip.dx, tip.dy);
    }

    // 1. M9-03-A: Tail cancel + other-page first tap MUST NOT reset tailTipOffsetX!
    final tipA = await enterTailAndLocateTip();
    final gCancel = await tester.startGesture(tipA, pointer: 201);
    await tester.pump();
    await gCancel.cancel();
    await tester.pump();
    await tester.tapAt(tipA, pointer: 202);
    await tester.pump();
    expect(activePage().placements.single.tailTipOffsetX, 0.8,
        reason: 'M9-03-A: cancelled tail press followed by single tap must not reset tail');

    await mcp('select_page', {'pageIndex': 1});
    await tester.pump();
    final tipB = await enterTailAndLocateTip();
    await tester.tapAt(tipB, pointer: 203);
    await tester.pump();
    expect(activePage().placements.single.tailTipOffsetX, 0.8,
        reason: 'M9-03-A: first tail tap on page B after tapping page A must not reset tail');
    // Exit tail edit mode for subsequent tests
    await tester.tap(find.byKey(const ValueKey('canvas-toggle-tail-edit-mode')).first);
    await tester.pump();

    // 2. M9-03-B: Sidebar Slider drag interrupted by select_page & update_bubble MUST NOT mutate new target!
    await mcp('select_page', {'pageIndex': 0});
    await tester.pump();
    await tester.tapAt(relative(80, 55));
    await tester.pump();
    await tester.tap(find.text('文字排版'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    final sf = find.byType(Slider).first;
    await tester.ensureVisible(sf);
    await tester.pump(const Duration(milliseconds: 80));
    final gSlider = await tester.startGesture(tester.getCenter(sf), pointer: 204);
    await tester.pump();
    await gSlider.moveBy(const Offset(22, 0));
    await tester.pump();
    await mcp('select_page', {'pageIndex': 1});
    await tester.pump();
    final bLineBefore = activePage().placements.first.lineHeight;
    await gSlider.moveBy(const Offset(46, 0));
    await tester.pump();
    await gSlider.up();
    await tester.pump();
    expect(activePage().placements.first.lineHeight, bLineBefore,
        reason: 'M9-03-B: slider drag started on page A must not mutate page B after select_page');

    // 3. Zoomed canvas stale pointer MUST NOT pan viewport!
    await mcp('select_page', {'pageIndex': 0});
    await tester.pump();
    final ctr = tester
        .widget<InteractiveViewer>(find.ancestor(of: canvas, matching: find.byType(InteractiveViewer)))
        .transformationController!;
    ctr.value = Matrix4.identity()..scale(1.15);
    await tester.pump();
    final gZoom = await tester.startGesture(relative(80, 55), pointer: 205);
    await tester.pump();
    final scriptSnap = (await mcp('export_bcs_script', {}))['script'] as String;
    await mcp('delete_bubble', {'bubbleId': 'pA-b1'});
    await mcp('import_bcs_script', {'script': scriptSnap});
    await tester.pump();
    final txBefore = ctr.value.storage[12];
    await gZoom.moveBy(const Offset(46, 0));
    await tester.pump();
    await gZoom.up();
    await tester.pump();
    expect(ctr.value.storage[12], txBefore,
        reason: 'Round 12: stale pointer downed on deleted bubble must not pan zoomed canvas');
    ctr.value = Matrix4.identity();
    await tester.pump();

    // 4. JS safe integer suffix cap: pA-b9007199254740992 accepted & duplicated safely!
    final curId = activePage().placements.single.caption.bubbleId;
    final curScript = (await mcp('export_bcs_script', {}))['script'] as String;
    await mcp('import_bcs_script', {'script': curScript.replaceAll(curId, 'pA-b9007199254740992')});
    await tester.pump();
    expect(activePage().placements.single.caption.bubbleId, 'pA-b9007199254740992');
    final dup = await mcp('duplicate_bubble', {'bubbleId': 'pA-b9007199254740992'});
    expect((dup['bubble'] as Map)['bubbleId'], isNot('pA-b9007199254740992'));

    // 5. M9-02: Deleting pB-b1 in old project then opening independent project via Ctrl+O MUST allow pB-b1!
    await mcp('delete_bubble', {'bubbleId': 'pB-b1'});
    final packedCopy = encodeProject([activePage()], buildBcsScript([activePage()]));
    final picker = _R12TempProjectPicker(packedCopy);
    FilePicker.platform = picker;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    for (var i = 0; i < 90; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 20));
      if (picker.fired && i > 12 && (await mcp('get_app_state', {}))['switching'] == false) {
        break;
      }
    }
    expect(picker.fired, isTrue);
    final newState = await mcp('get_app_state', {});
    expect(newState['projectId'], isNot(projId));
    // Must allow BOTH explicit add_bubble AND import_bcs_script using pB-b1 in the new project!
    final addedInNew = await mcp('add_bubble', {'bubbleId': 'pB-b1', 'text': '新工程允许同名ID'});
    expect((addedInNew['bubble'] as Map)['bubbleId'], 'pB-b1');

    await mcp('save_project', {});
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('R13-01/R13-02/R13-03/R13-05: native IO save/delete isolation, history trim re-record, catalog lock rollback & dual-lock max stability', () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r13_io_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    addTearDown(() {
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    Uint8List editsJson(int rev) => Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': rev,
      'pages': const [
        {'pageId': 'p1', 'captions': [], 'placements': [], 'placedImages': []},
      ],
    })));

    Uint8List packedJson(int rev) => Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio',
      'schemaVersion': 3,
      'revision': rev,
      'allowEmptyPages': true,
      'pages': const [],
      'script': 'script $rev',
    })));

    // 1. R13-01: Concurrent edits save vs delete across isolates never leaves orphan hasData=true index
    final edits2Bytes = editsJson(2);
    for (var i = 0; i < 12; i++) {
      final pid = 'r13-race-$i';
      await store_io.saveLocalProjectEdits(pid, 'seed', editsJson(1));
      final rootPath = tempDir.path;
      final fSave = _r13RemoteSaveEdits(rootPath, pid, 'updated', edits2Bytes);
      final fDel = _r13RemoteDelete(rootPath, pid);
      await Future.wait([
        fSave.then<void>((_) {}, onError: (_) {}),
        fDel.then<void>((_) {}, onError: (_) {}),
      ]);
      final summary = (await store_io.listLocalProjects()).where((p) => p.id == pid).firstOrNull;
      final loaded = await store_io.loadLocalProjectEdits(pid);
      expect(summary?.hasData == true && loaded == null, isFalse,
          reason: 'R13-01 round $i: must never leave hasData=true catalog entry with deleted edits');
      expect(summary == null && loaded != null, isFalse,
          reason: 'R13-01 round $i: must never leave hidden unindexed edits file after delete');
    }

    // 2. R13-02: History trim vs re-recording a version kept only by previous backup
    const histId = 'r13-hist';
    for (var n = 1; n <= 21; n++) {
      await store_io.saveLocalProject(histId, 'p-$n', packedJson(n), revision: n);
    }
    final v1Id = projectVersionIdForBytes(packedJson(1), revision: 1);
    final histDir = Directory('${tempDir.path}${Platform.pathSeparator}projects${Platform.pathSeparator}$histId${Platform.pathSeparator}history');
    final v1Snap = File('${histDir.path}${Platform.pathSeparator}$v1Id.json');
    expect(v1Snap.existsSync(), isTrue);
    final paused = Completer<void>();
    final resume = Completer<void>();
    var intercepted = false;
    final zone = Zone.current;
    final reRecord = IOOverrides.runZoned(
      () => store_io.saveLocalProject(histId, 'p-1', packedJson(1), revision: 1),
      createFile: (path) {
        final raw = zone.run(() => File(path));
        if (!intercepted && path.replaceAll('\\', '/').contains('/history/catalog.json.tmp-')) {
          intercepted = true;
          return _R11ObserveTmpFile(raw, () async {
            paused.complete();
            await resume.future;
          });
        }
        return raw;
      },
    );
    await paused.future;
    final rootPath = tempDir.path;
    final packed22Bytes = packedJson(22);
    await _r13RemoteSavePacked(rootPath, histId, 'p-22', packed22Bytes, 22);
    resume.complete();
    await reRecord;
    final loadedV1 = await store_io.loadLocalProjectVersion(histId, v1Id);
    expect(loadedV1, packedJson(1),
        reason: 'R13-02: re-recorded version snapshot pruned during staging must be re-persisted and readable');

    // 3. R13-03 & R13-05 (Windows real file locks): locked catalog rolls back edits,
    // locked .commit preserves .bak rev42 & concurrent reader stays at 42, locked delete propagates error
    if (Platform.isWindows) {
      const lockId = 'r13-locks';
      await store_io.saveLocalProjectEdits(lockId, 'edits-42', editsJson(42));
      await store_io.saveLocalProjectEdits(lockId, 'edits-10', editsJson(10));
      final projDir = Directory('${tempDir.path}${Platform.pathSeparator}projects');
      final editsFile = File('${projDir.path}${Platform.pathSeparator}$lockId.edits.json');
      final editsBak = File('${editsFile.path}.bak');
      final catFile = File('${projDir.path}${Platform.pathSeparator}catalog.json');

      // 3a. Locked catalog during save -> fails cleanly AND primary/bak remain 10/42!
      final catLock = catFile.openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
      Object? catErr;
      try {
        await store_io.saveLocalProjectEdits(lockId, 'edits-11', editsJson(11));
      } catch (e) {
        catErr = e;
      } finally {
        catLock.unlockSync();
        catLock.closeSync();
      }
      expect(catErr, isA<FileSystemException>());
      expect((jsonDecode(editsFile.readAsStringSync()) as Map)['revision'], 10);
      expect((jsonDecode(editsBak.readAsStringSync()) as Map)['revision'], 42);
      expect(await store_io.inspectLocalProjectMaxPersistedRevision(lockId), 42);

      // 3b. Locked .commit + concurrent reader -> max never drops below 42!
      final normPath = editsFile.path.replaceAll('\\', '/').toLowerCase();
      final digest = sha256.convert(utf8.encode('write:$normPath')).toString();
      final lockHandleFile = File('${tempDir.path}${Platform.pathSeparator}.bcs-io-locks${Platform.pathSeparator}$digest.lock');
      final blocker = lockHandleFile.openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
      Object? commitErr;
      final commitWrite = store_io.saveLocalProjectEdits(lockId, 'edits-11', editsJson(11))
          .then<void>((_) {}, onError: (Object e) => commitErr = e);
      RandomAccessFile? commitLock;
      try {
        final deadline = DateTime.now().add(const Duration(seconds: 4));
        File? foundCommit;
        while (foundCommit == null && DateTime.now().isBefore(deadline)) {
          foundCommit = projDir
              .listSync()
              .whereType<File>()
              .where((f) => f.path.contains('$lockId.edits.json.commit-'))
              .firstOrNull;
          if (foundCommit == null) await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(foundCommit, isNotNull);
        commitLock = foundCommit!.openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
      } finally {
        blocker.unlockSync();
        blocker.closeSync();
      }
      final duringMax = await _r13RemoteInspectMax(rootPath, lockId);
      await commitWrite;
      commitLock.unlockSync();
      commitLock.closeSync();
      expect(commitErr, isA<FileSystemException>());
      expect(duringMax, 42, reason: 'R13-05: concurrent reader must never observe 42 -> 10 downgrade');
      expect((jsonDecode(editsFile.readAsStringSync()) as Map)['revision'], 10);
      expect((jsonDecode(editsBak.readAsStringSync()) as Map)['revision'], 42);

      // 3c. Locked delete must propagate error instead of swallowing
      final editsLock = editsFile.openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
      Object? delErr;
      try {
        await store_io.deleteLocalProject(lockId);
      } catch (e) {
        delErr = e;
      } finally {
        editsLock.unlockSync();
        editsLock.closeSync();
      }
      expect(delErr, isA<FileSystemException>(),
          reason: 'R13-01: deleteLocalProject must propagate persistent Windows file lock errors');
    }
  });

  test('R13-08 & R13-09: combo restore handles independent sibling bubbles, active combo2 chains, and prior same-ID tail versions (Z0->Z1)', () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r13_combo_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    final mcp = McpBridgeController.instance;
    final bubbleLib = CustomBubbleLibrary.instance;
    final tailLib = CustomTailLibrary.instance;
    final sample = await _makeSolidImage(24, 24, color: const Color(0xffaabbcc));
    final pngB64 = base64Encode(sample.bytes);
    addTearDown(() {
      sample.image.dispose();
      bubbleLib.debugReset();
      tailLib.debugClear();
      mcp.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    Future<Map<String, dynamic>> checkedDisk() async {
      final bs = await bubble_io.loadCustomBubbleLibrary();
      final ts = await tail_io.loadCustomTailLibrary();
      final disk = {
        'bubbles': {for (final s in bs) s.id: s.toJson()},
        'tails': {for (final s in ts) s.id: s.toJson()},
      };
      final mem = {
        'bubbles': {for (final s in bubbleLib.styles) s.id: s.toJson()},
        'tails': {for (final s in tailLib.styles) s.id: s.toJson()},
      };
      expect(mem, disk);
      for (final b in bubbleLib.styles) {
        if (b.supportsTail && b.resolvedDefaultTailStyle == TailStyle.custom) {
          expect((disk['tails'] as Map)[b.defaultCustomTailStyleId], isNotNull);
        }
      }
      return disk;
    }

    Map<String, Object?> styleJson(String id, String? tailId) => {
      'id': id,
      'name': id,
      'imageBase64': pngB64,
      'imageWidth': 24,
      'imageHeight': 24,
      'supportsTail': tailId != null,
      if (tailId != null) 'defaultTailStyle': 'custom',
      if (tailId != null) 'defaultCustomTailStyleId': tailId,
    };

    Future<void> resetIter(String label) async {
      final iterDir = Directory('${tempDir.path}/iter_$label')..createSync(recursive: true);
      PathProviderPlatform.instance = _TestAppPaths(iterDir.path);
      bubbleLib.debugReset();
      tailLib.debugClear();
      mcp.debugClearCheckpoints();
    }

    Future<void> pack(String aid, List<dynamic> styles, List<dynamic> tails) =>
        mcp.executeCommand(
          'import_custom_bubble_pack',
          {
            'packJson': jsonEncode({
              'format': customBubblePackFormat,
              'schemaVersion': 1,
              'styles': styles,
              'bundledTails': tails,
            }),
          },
          activityId: aid,
        );

    const bId = 'cb-r13-b';
    const cId = 'cb-r13-c';
    const dId = 'cb-r13-d';
    const yId = 'ct-r13-y';

    // 1. R13-08: Independent sibling bubble D -> Y survives reverse restore X4 -> X3
    for (final op in ['delete', 'edit', 'unbind']) {
      await resetIter('ind-$op');
      final x = (await mcp.executeCommand('create_custom_tail', {'name': 'x1'}, activityId: 'x1'))['tailStyleId']
          as String;
      await pack('combo1', [styleJson(bId, x), styleJson(cId, yId)], [
        {...tailLib.styleFor(x)!.toJson(), 'name': 'x2'},
        {...tailLib.styleFor(x)!.toJson(), 'id': yId, 'name': 'y1'},
      ]);
      final d = (await mcp.executeCommand('create_custom_bubble_from_recipe', {
        'name': 'Independent D',
        'supportsTail': true,
        'defaultTailStyle': 'custom',
        'defaultCustomTailStyleId': yId,
      }, activityId: 'D'))['styleId'] as String;
      await mcp.executeCommand('update_custom_tail', {'tailStyleId': x, 'name': 'x3'}, activityId: 'x3');
      final target3 = await checkedDisk();
      await mcp.executeCommand(
        op == 'delete' ? 'delete_custom_bubble' : 'update_custom_bubble',
        {'styleId': d, if (op == 'edit') 'name': 'mod-D', if (op == 'unbind') 'supportsTail': false},
        activityId: 'change',
      );
      await mcp.executeCommand('update_custom_tail', {'tailStyleId': x, 'name': 'x4'}, activityId: 'x4');
      final target4 = await checkedDisk();
      await mcp.restoreActivity('x1', forceOverwrite: false);
      await mcp.restoreActivity('x3', forceOverwrite: false);
      expect(await checkedDisk(), target3, reason: 'R13-08 $op X1->X3');
      expect(mcp.checkpointFor('change')!.reverted, isTrue);
      await mcp.restoreActivity('x4', forceOverwrite: false);
      expect(await checkedDisk(), target4, reason: 'R13-08 $op X3->X4');
      expect(mcp.checkpointFor('change')!.reverted, isFalse);
      await mcp.restoreActivity('x3', forceOverwrite: false);
      expect(await checkedDisk(), target3, reason: 'R13-08 $op X4->X3');
      expect(mcp.checkpointFor('change')!.reverted, isTrue);
    }

    // 2. R13-09 (prior version Z0 -> Z1): restoring combo1 then X3 restores Z1 (not stale Z0)
    for (final targetBubble in [bId, cId]) {
      await resetIter('ver-$targetBubble');
      final x = (await mcp.executeCommand('create_custom_tail', {'name': 'x1'}, activityId: 'x1'))['tailStyleId']
          as String;
      final z = (await mcp.executeCommand('create_custom_tail', {'name': 'z0'}, activityId: 'z0'))['tailStyleId']
          as String;
      await pack('combo1', [styleJson(bId, x), styleJson(cId, yId)], [
        {...tailLib.styleFor(x)!.toJson(), 'name': 'x2'},
        {...tailLib.styleFor(x)!.toJson(), 'id': yId, 'name': 'y1'},
      ]);
      final target1 = await checkedDisk();
      await pack('combo2', [styleJson(dId, z)], [
        {
          ...tailLib.styleFor(x)!.toJson(),
          'id': z,
          'name': 'z1',
          'recipe': {...tailLib.styleFor(x)!.recipe.toJson(), 'smoothCurve': false, 'beadCount': 7},
        },
      ]);
      await mcp.executeCommand('update_custom_bubble', {'styleId': targetBubble, 'defaultCustomTailStyleId': z},
          activityId: 'rebind');
      await mcp.executeCommand('update_custom_tail', {'tailStyleId': x, 'name': 'x3'}, activityId: 'x3');
      final target3 = await checkedDisk();
      await mcp.restoreActivity('combo1', forceOverwrite: false);
      expect(await checkedDisk(), target1);
      expect(mcp.checkpointFor('combo2')!.reverted, isTrue);
      await mcp.restoreActivity('x3', forceOverwrite: false);
      expect(await checkedDisk(), target3, reason: 'R13-09 prior Z0->Z1 on $targetBubble');
      expect(tailLib.styleFor(z)?.name, 'z1');
      expect(mcp.checkpointFor('combo2')!.reverted, isFalse);
      expect(mcp.checkpointFor('rebind')!.reverted, isFalse);
    }
  });

  testWidgets('R13-10, R13-11, R13-12: normal tail double-tap works while cancel/drag/shield/toggle do not; A->B->A slider stays dead; zoomed canvas blocks stale sticker/bubble pan', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r13_ws_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    CustomBubbleLibrary.instance.debugReset();
    CustomTailLibrary.instance.debugClear();
    CustomBubbleLibrary.instance.debugSaveOverride = (_) async {};
    CustomTailLibrary.instance.debugSaveOverride = (_) async {};
    McpBridgeController.instance.debugClearCheckpoints();
    addTearDown(() {
      CustomBubbleLibrary.instance.debugSaveOverride = null;
      CustomTailLibrary.instance.debugSaveOverride = null;
      CustomBubbleLibrary.instance.debugReset();
      CustomTailLibrary.instance.debugClear();
      McpBridgeController.instance.debugClearCheckpoints();
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pageBg = await tester.runAsync(
      () => _makeSolidImage(400, 400, color: const Color(0xffffffff)),
    );
    addTearDown(() => pageBg!.image.dispose());

    late String projId;
    await tester.runAsync(() async {
      final created = await store_io.createLocalProject('第13轮手势回归');
      projId = created.id;
      await store_io.saveLocalProjectImage(projId, 'pA', pageBg!.bytes);
      await store_io.saveLocalProjectImage(projId, 'pB', pageBg.bytes);
      const bA = BubblePlacement(
        caption: CaptionLine(speaker: '', text: 'A页气泡', bubbleId: 'pA-b1'),
        x: 20,
        y: 20,
        width: 120,
        height: 70,
        tailTipOffsetX: 0.8,
        tailTipOffsetY: 1.15,
      );
      const bB = BubblePlacement(
        caption: CaptionLine(speaker: '', text: 'B页气泡', bubbleId: 'pB-b1'),
        x: 20,
        y: 20,
        width: 120,
        height: 70,
        tailTipOffsetX: 0.8,
        tailTipOffsetY: 1.15,
      );
      final pA = ImagePage(
        pageId: 'pA',
        name: '01_A.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 400,
        originalHeight: 400,
      )
        ..captions = [bA.caption]
        ..placements = [bA];
      final pB = ImagePage(
        pageId: 'pB',
        name: '02_B.png',
        bytes: pageBg.bytes,
        image: pageBg.image.clone(),
        originalWidth: 400,
        originalHeight: 400,
      )
        ..captions = [bB.caption]
        ..placements = [bB];
      final manifest = encodeProjectManifest([pA, pB], buildBcsScript([pA, pB]), revision: 1);
      pA.dispose();
      pB.dispose();
      await store_io.saveLocalProjectManifest(projId, '第13轮手势回归', manifest, revision: 1);
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: WorkspaceScreen(
          projectId: projId,
          projectName: '第13轮手势回归',
          onExitToProjects: () {},
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 25));
      if (find.text('调整排版').evaluate().isNotEmpty &&
          find.byKey(const ValueKey('page-menu-0')).evaluate().isNotEmpty) {
        break;
      }
    }

    final bridge = McpBridgeController.instance;
    final canvas = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is PagePainter);
    ImagePage activePage() => (tester.widget<CustomPaint>(canvas).painter! as PagePainter).page;
    Future<Map<String, dynamic>> mcp(String cmd, Map<String, dynamic> args) async {
      final f = bridge.executeCommand(cmd, args);
      var done = false;
      unawaited(f.then<void>((_) => done = true, onError: (_) => done = true));
      for (var i = 0; !done && i < 150; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(done, isTrue);
      return f;
    }

    Offset relative(double x, double y) {
      final box = tester.renderObject<RenderBox>(canvas);
      return box.localToGlobal(Offset(x * box.size.width / 400, y * box.size.height / 400));
    }

    Future<Offset> enterTail() async {
      await tester.tapAt(relative(80, 55));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('canvas-toggle-tail-edit-mode')).first);
      await tester.pump();
      final b = activePage().placements.single;
      final tip = bubbleTailControlGeometry(Rect.fromLTWH(b.x, b.y, b.width, b.height), b).tip;
      return relative(tip.dx, tip.dy);
    }

    // 1. R13-10: tail-second-cancel, tail-shield, tail-mode-off-on must NOT reset,
    // while genuine touch & mouse double-tap MUST reset!
    final tip = await enterTail();
    await tester.tapAt(tip, pointer: 301);
    await tester.pump();
    final gSecCancel = await tester.startGesture(tip, pointer: 302);
    await tester.pump();
    expect(activePage().placements.single.tailTipOffsetX, 0.8);
    await gSecCancel.cancel();
    await tester.pump();
    expect(activePage().placements.single.tailTipOffsetX, 0.8);

    // shield tap between taps
    await tester.tapAt(tip, pointer: 303);
    await tester.pump();
    await tester.tapAt(relative(80, 55), pointer: 304);
    await tester.pump();
    await tester.tapAt(tip, pointer: 305);
    await tester.pump();
    expect(activePage().placements.single.tailTipOffsetX, 0.8);

    // mode off/on between taps
    final toggleBtn = find.byKey(const ValueKey('canvas-toggle-tail-edit-mode')).first;
    await tester.tap(toggleBtn);
    await tester.pump();
    await tester.tap(toggleBtn);
    await tester.pump();
    await tester.tapAt(tip, pointer: 306, kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(activePage().placements.single.tailTipOffsetX, 0.8);

    // genuine mouse double-tap (Tap 2 immediately after Tap 1 above) resets!
    await tester.tapAt(tip, pointer: 307, kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(activePage().placements.single.tailTipOffsetX, isNull,
        reason: 'R13-10: genuine double-tap on tail tip must reset tail');

    // Exit tail edit mode
    await tester.tap(find.byKey(const ValueKey('canvas-toggle-tail-edit-mode')).first);
    await tester.pump();

    // 2. R13-11: Bubble slider A -> B -> A must stay dead and preserve MCP A=1.6
    await tester.tapAt(relative(80, 55));
    await tester.pump();
    await tester.tap(find.text('文字排版'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    final sf = find.byType(Slider).first;
    await tester.ensureVisible(sf);
    await tester.pump(const Duration(milliseconds: 80));
    final gAba = await tester.startGesture(tester.getCenter(sf), pointer: 310);
    await tester.pump();
    await gAba.moveBy(const Offset(22, 0));
    await tester.pump();
    await mcp('update_bubble', {'bubbleId': 'pB-b1', 'lineHeight': 1.4});
    await tester.pump();
    await mcp('update_bubble', {'bubbleId': 'pA-b1', 'lineHeight': 1.6});
    await tester.pump();
    await gAba.moveBy(const Offset(46, 0));
    await tester.pump();
    await gAba.up();
    await tester.pump();
    expect(activePage().placements.single.lineHeight, 1.6,
        reason: 'R13-11: A->B->A return must not resurrect stale bubble slider drag');

    // 3. R13-11 & R13-12: Sticker A->B->A slider & zoomed canvas after sticker move/delete
    final sA = (await mcp('add_sticker_from_file', {
      'pageIndex': 0,
      'x': 140,
      'y': 158,
      'width': 70,
      'height': 73,
      'opacity': 0.33,
      'file': {'name': 'a.png', 'base64': base64Encode(pageBg!.bytes)},
    }))['stickerId'] as String;
    await mcp('add_sticker_from_file', {
      'pageIndex': 0,
      'x': 260,
      'y': 158,
      'width': 70,
      'height': 73,
      'opacity': 0.28,
      'file': {'name': 'b.png', 'base64': base64Encode(pageBg.bytes)},
    });
    await tester.pump();
    await tester.tapAt(relative(175, 195));
    await tester.pump();
    final sfSticker = find.byType(Slider).first;
    await tester.ensureVisible(sfSticker);
    await tester.pump(const Duration(milliseconds: 80));
    final gStickerAba = await tester.startGesture(tester.getCenter(sfSticker), pointer: 311);
    await tester.pump();
    await gStickerAba.moveBy(const Offset(22, 0));
    await tester.pump();
    await tester.tapAt(relative(295, 195));
    await tester.pump();
    await tester.tapAt(relative(175, 195));
    await tester.pump();
    final opBefore = activePage().placedImages.firstWhere((s) => s.id == sA).opacity;
    await gStickerAba.moveBy(const Offset(46, 0));
    await tester.pump();
    await gStickerAba.up();
    await tester.pump();
    expect(activePage().placedImages.firstWhere((s) => s.id == sA).opacity, opBefore,
        reason: 'R13-11: A->B->A sticker tap return must not resurrect stale slider drag');

    // R13-12: Zoomed canvas blocks stale pan after sticker move & delete, allows fresh empty pan
    final ctr = tester
        .widget<InteractiveViewer>(find.ancestor(of: canvas, matching: find.byType(InteractiveViewer)))
        .transformationController!;
    ctr.value = Matrix4.identity()..scaleByDouble(1.15, 1.15, 1.15, 1.0);
    await tester.pump();
    final gZoomStale = await tester.startGesture(relative(175, 195), pointer: 312);
    await tester.pump();
    await mcp('delete_sticker', {'stickerId': sA});
    await tester.pump();
    final txBefore = ctr.value.storage[12];
    await gZoomStale.moveBy(const Offset(46, 0));
    await tester.pump();
    await gZoomStale.up();
    await tester.pump();
    expect(ctr.value.storage[12], txBefore,
        reason: 'R13-12: pointer downed on deleted sticker must not pan zoomed canvas');
    final gZoomFresh = await tester.startGesture(relative(165, 250), pointer: 313);
    await tester.pump();
    await gZoomFresh.moveBy(const Offset(46, 0));
    await tester.pump();
    await gZoomFresh.up();
    await tester.pump();
    expect(ctr.value.storage[12], isNot(txBefore),
        reason: 'R13-12: fresh empty-canvas pointer must still pan zoomed canvas');

    await mcp('save_project', {});
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('R14-01..07: catalog-bak rollback preserves rev42 across concurrent saves & read-locked bak; incomplete 2-page save & ABA edits rejected; failed delete stays writable; thumbnail restored; locks anchored in storage root', () async {
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r14_io_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    addTearDown(() {
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final imgRed = await _makeSolidImage(2, 2, color: const Color(0xffff0000));
    final imgBlue = await _makeSolidImage(2, 2, color: const Color(0xff0000ff));
    addTearDown(() {
      imgRed.image.dispose();
      imgBlue.image.dispose();
    });

    Uint8List makeManifest(List<String> pageIds, int rev) => Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-manifest',
      'schemaVersion': 3,
      'revision': rev,
      'pages': [
        for (final pid in pageIds)
          {
            'pageId': pid,
            'name': '$pid.png',
            'originalWidth': 2,
            'originalHeight': 2,
            'captions': [{'speaker': '', 'text': 'rv$rev', 'bubbleId': '$pid-b1'}],
            'placements': [
              {
                'caption': {'speaker': '', 'text': 'rv$rev', 'bubbleId': '$pid-b1'},
                'x': 0,
                'y': 0,
                'width': 2,
                'height': 2,
              },
            ],
            'placedImages': const [],
          },
      ],
      'script': '',
    })));

    Uint8List makeEdits(List<String> pageIds, int rev) => Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-edits',
      'schemaVersion': 3,
      'revision': rev,
      'pages': [
        for (final pid in pageIds)
          {
            'pageId': pid,
            'captions': [{'speaker': '', 'text': 'rv$rev', 'bubbleId': '$pid-b1'}],
            'placements': [
              {
                'caption': {'speaker': '', 'text': 'rv$rev', 'bubbleId': '$pid-b1'},
                'x': 0,
                'y': 0,
                'width': 2,
                'height': 2,
              },
            ],
            'placedImages': const [],
          },
      ],
    })));

    // 1. R14-07: Lockfiles & ledger live inside `<supportDir>/.bcs-io-locks`,
    // never inside `projects/` and never in `Directory.systemTemp`! Even when project ID == 'projects'!
    await store_io.saveLocalProjectEdits('projects', 'proj-named-projects', makeEdits(['p1'], 1));
    expect(Directory('${tempDir.path}${Platform.pathSeparator}.bcs-io-locks').existsSync(), isTrue);
    expect(Directory('${tempDir.path}${Platform.pathSeparator}projects${Platform.pathSeparator}.bcs-io-locks').existsSync(), isFalse);

    // 2. R14-03: Two-page structural save interleaved with delete rejects incomplete manifest missing p1
    const splitId = 'r14-split';
    await store_io.saveLocalProjectImage(splitId, 'p1', imgRed.bytes);
    await store_io.saveLocalProjectManifest(splitId, 'old', makeManifest(['p1'], 1), revision: 1);
    await _r13RemoteDelete(tempDir.path, splitId);
    await store_io.saveLocalProjectImage(splitId, 'p2', imgBlue.bytes);
    Object? splitErr;
    try {
      await store_io.saveLocalProjectManifest(splitId, 'two', makeManifest(['p1', 'p2'], 2), revision: 2);
    } catch (e) {
      splitErr = e;
    }
    expect(splitErr, isA<StateError>(),
        reason: 'R14-03: manifest referencing deleted p1 must be rejected');
    expect((await store_io.listLocalProjects()).where((p) => p.id == splitId), isEmpty);

    // 3. R14-04: Stale edits staged before delete + same-ID recreation is rejected (ABA)
    const abaId = 'r14-aba';
    await store_io.saveLocalProjectImage(abaId, 'p1', imgRed.bytes);
    await store_io.saveLocalProjectManifest(abaId, 'old', makeManifest(['p1'], 1), revision: 1);
    await store_io.saveLocalProjectEdits(abaId, 'old', makeEdits(['p1'], 1));
    final paused = Completer<void>();
    final resume = Completer<void>();
    var hit = false;
    final zone = Zone.current;
    Object? abaErr;
    final staleWrite = IOOverrides.runZoned(
      () => store_io.saveLocalProjectEdits(abaId, 'stale', makeEdits(['p1'], 2)),
      createFile: (path) {
        final raw = zone.run(() => File(path));
        if (!hit && path.replaceAll('\\', '/').contains('/$abaId.edits.json.tmp-')) {
          hit = true;
          return _R11ObserveTmpFile(raw, () async {
            paused.complete();
            await resume.future;
          });
        }
        return raw;
      },
    ).then<void>((_) {}, onError: (Object e) => abaErr = e);
    await paused.future;
    final rootPath = tempDir.path;
    final newImg = imgBlue.bytes;
    final newMan = makeManifest(['p1'], 1);
    final newEd = makeEdits(['p1'], 1);
    await _r14RemoteRecreateProject(rootPath, abaId, 'p1', newImg, 'new', newMan, newEd);
    resume.complete();
    await staleWrite;
    expect(abaErr, isA<StateError>(),
        reason: 'R14-04: stale pre-delete edits must be rejected across delete+recreate');
    expect((await store_io.listLocalProjects()).firstWhere((p) => p.id == abaId).name, 'new');
    expect(jsonDecode(utf8.decode((await store_io.loadLocalProjectEdits(abaId))!))['revision'], 1);

    // 4. R14-01, R14-05, R14-06 (Windows real file locks)
    if (Platform.isWindows) {
      final projDir = Directory('${tempDir.path}${Platform.pathSeparator}projects');
      final catFile = File('${projDir.path}${Platform.pathSeparator}catalog.json');
      final catBak = File('${catFile.path}.bak');

      // 4a. R14-05: Failed delete on read-locked catalog leaves project writable after unlock
      const delFailId = 'r14-delfail';
      await store_io.saveLocalProjectImage(delFailId, 'p1', imgRed.bytes);
      await store_io.saveLocalProjectManifest(delFailId, 'old', makeManifest(['p1'], 1),
          revision: 1, thumbnailBase64: base64Encode(imgRed.bytes));
      await store_io.saveLocalProjectEdits(delFailId, 'old', makeEdits(['p1'], 1));
      final readHold = catFile.openSync(mode: FileMode.read);
      Object? delErr;
      try {
        await store_io.deleteLocalProject(delFailId);
      } catch (e) {
        delErr = e;
      } finally {
        readHold.closeSync();
      }
      expect(delErr, isA<FileSystemException>());
      await store_io.saveLocalProjectEdits(delFailId, 'after', makeEdits(['p1'], 2));
      await store_io.saveLocalProjectManifest(delFailId, 'after', makeManifest(['p1'], 2), revision: 2);

      // 4b. R14-06: Failed catalog publish with blue thumbnail restores prior red thumbnail
      final readHold2 = catFile.openSync(mode: FileMode.read);
      Object? thumbErr;
      try {
        await store_io.saveLocalProjectManifest(delFailId, 'blue', makeManifest(['p1'], 3),
            revision: 3, thumbnailBase64: base64Encode(imgBlue.bytes));
      } catch (e) {
        thumbErr = e;
      } finally {
        readHold2.closeSync();
      }
      expect(thumbErr, isA<FileSystemException>());
      expect((await store_io.listLocalProjects()).firstWhere((p) => p.id == delFailId).name, 'after');
      expect(await store_io.loadLocalProjectThumbnail(delFailId), imgRed.bytes,
          reason: 'R14-06: failed catalog publish must preserve prior thumbnail bytes');

      // 4c. R14-01: Locked catalog.json.bak + read-locked edits.bak + 2 concurrent saves (11 & 12)
      const bakLockId = 'r14-baklock';
      await store_io.saveLocalProjectEdits(bakLockId, 'e-42', makeEdits(['p1'], 42));
      await store_io.saveLocalProjectEdits(bakLockId, 'e-10', makeEdits(['p1'], 10));
      final edFile = File('${projDir.path}${Platform.pathSeparator}$bakLockId.edits.json');
      final edBak = File('${edFile.path}.bak');
      final catBakHold = catBak.openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
      final edBakReadHold = edBak.openSync(mode: FileMode.read)..lockSync(FileLock.shared, 0, 4);
      Object? err11, err12;
      try {
        await Future.wait([
          store_io.saveLocalProjectEdits(bakLockId, 'e-11', makeEdits(['p1'], 11))
              .then<void>((_) {}, onError: (Object e) => err11 = e),
          store_io.saveLocalProjectEdits(bakLockId, 'e-12', makeEdits(['p1'], 12))
              .then<void>((_) {}, onError: (Object e) => err12 = e),
        ]);
      } finally {
        try {
          edBakReadHold.unlockSync(0, 4);
        } catch (_) {}
        edBakReadHold.closeSync();
        try {
          catBakHold.unlockSync();
        } catch (_) {}
        catBakHold.closeSync();
      }
      expect(err11, isA<FileSystemException>());
      expect(err12, isA<FileSystemException>());
      expect((jsonDecode(edFile.readAsStringSync()) as Map)['revision'], 10);
      expect((jsonDecode(edBak.readAsStringSync()) as Map)['revision'], 42);
      expect(await store_io.inspectLocalProjectMaxPersistedRevision(bakLockId), 42,
          reason: 'R14-01: failed catalog.bak saves must never erase rev 42');
    }
  });

  test('R15-B6/B1: locked generation ledger keeps a failed delete listed and writable', () async {
    if (!Platform.isWindows) return;
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r15_io_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    addTearDown(() {
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    Uint8List edits(int rev) => Uint8List.fromList(utf8.encode(jsonEncode({
          'format': 'bubble-caption-studio-edits',
          'schemaVersion': 3,
          'revision': rev,
          'pages': [
            {'pageId': 'p1', 'captions': [], 'placements': [], 'placedImages': []},
          ],
        })));
    const id = 'r15-ledger';
    await store_io.saveLocalProjectEdits(id, 'old', edits(1));
    final ledgerFile = Directory('${tempDir.path}${Platform.pathSeparator}.bcs-io-locks')
        .listSync()
        .whereType<File>()
        .singleWhere((f) =>
            f.path.split(Platform.pathSeparator).last.startsWith('ledger-') &&
            f.path.endsWith('.json'));
    final hold = ledgerFile.openSync(mode: FileMode.read);
    Object? err;
    try {
      await store_io.deleteLocalProject(id);
    } catch (e) {
      err = e;
    } finally {
      hold.closeSync();
    }
    expect(err, isA<FileSystemException>());
    expect((await store_io.listLocalProjects()).where((p) => p.id == id), isNotEmpty,
        reason: 'R15-B6: ledger failure must not hide the still-alive project');
    await store_io.saveLocalProjectEdits(id, 'after', edits(2));
    expect(
        (jsonDecode(utf8.decode((await store_io.loadLocalProjectEdits(id))!))
            as Map)['revision'],
        2);
  });

  test('R16-B1: a blocked backup rejects the save before any candidate generation is readable', () async {
    if (!Platform.isWindows) return;
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r16_io_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    addTearDown(() {
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    Uint8List edits(int rev) => Uint8List.fromList(utf8.encode(jsonEncode({
          'format': 'bubble-caption-studio-edits',
          'schemaVersion': 3,
          'revision': rev,
          'pages': [
            {'pageId': 'p1', 'captions': [], 'placements': [], 'placedImages': []},
          ],
        })));
    int revOf(Uint8List b) => (jsonDecode(utf8.decode(b)) as Map)['revision'] as int;
    const id = 'r16-bak';
    await store_io.saveLocalProjectEdits(id, 'e42', edits(42));
    await store_io.saveLocalProjectEdits(id, 'e10', edits(10));
    final bak = File('${tempDir.path}${Platform.pathSeparator}projects${Platform.pathSeparator}$id.edits.json.bak');
    final hold = bak.openSync(mode: FileMode.read);
    final seen = <int>{};
    var running = true;
    final reader = () async {
      while (running) {
        seen.add(revOf((await store_io.loadLocalProjectEdits(id))!));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
    }();
    Object? err;
    try {
      await store_io.saveLocalProjectEdits(id, 'e11', edits(11));
    } catch (e) {
      err = e;
    } finally {
      running = false;
      await reader;
      hold.closeSync();
    }
    expect(err, isA<FileSystemException>());
    expect(seen, {10}, reason: 'R16-B1: the failed generation must never be readable');
    expect(await store_io.inspectLocalProjectMaxPersistedRevision(id), 42);
    expect((await store_io.listLocalProjects()).firstWhere((p) => p.id == id).name, 'e10');
  });

  test('R17-B5/B6: staging preserves legacy migration backup and locked ledger never wipes other tombstones', () async {
    if (!Platform.isWindows) return;
    final originalProvider = PathProviderPlatform.instance;
    final tempDir = Directory.systemTemp.createTempSync('bcs_r17_io_');
    PathProviderPlatform.instance = _TestAppPaths(tempDir.path);
    addTearDown(() {
      PathProviderPlatform.instance = originalProvider;
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    Uint8List manifest(int rev, {int schema = 3}) => Uint8List.fromList(utf8.encode(jsonEncode({
          'format': 'bubble-caption-studio-manifest',
          'schemaVersion': schema,
          'revision': rev,
          'allowEmptyPages': true,
          'pages': [],
        })));
    Uint8List edits(int rev) => Uint8List.fromList(utf8.encode(jsonEncode({
          'format': 'bubble-caption-studio-edits',
          'schemaVersion': 3,
          'revision': rev,
          'pages': [
            {'pageId': 'p1', 'captions': [], 'placements': [], 'placedImages': []},
          ],
        })));
    // 1. R17-B5: schema 2 project enters `staging/1` via asset save, then
    //    upgrades without explicit expectedGeneration -> rev1 permanent backup survives.
    const legacyId = 'r17-legacy';
    final legacyFile = File(
      '${tempDir.path}${Platform.pathSeparator}projects${Platform.pathSeparator}$legacyId${Platform.pathSeparator}manifest.json',
    );
    legacyFile.parent.createSync(recursive: true);
    final legacyBytes = manifest(1, schema: 2);
    legacyFile.writeAsBytesSync(legacyBytes);
    await store_io.saveLocalProjectAsset(legacyId, 'stamp', Uint8List.fromList([1, 2, 3]));
    await store_io.saveLocalProjectManifest(legacyId, 'm2', manifest(2), revision: 2);
    await store_io.saveLocalProjectManifest(legacyId, 'm3', manifest(3), revision: 3);
    final versions = await store_io.listLocalProjectVersions(legacyId);
    final legacyVerId = projectVersionIdForBytes(legacyBytes);
    expect(versions.any((v) => v.id == legacyVerId && v.isMigrationBackup), isTrue,
        reason: 'R17-B5: staging save must preserve permanent schema 2 migration backup');
    expect(await store_io.loadLocalProjectVersion(legacyId, legacyVerId), legacyBytes);

    // 2. R17-B6: byte-range lock on ledger must NEVER be treated as empty map
    //    or wipe another deleted project's tombstone.
    const delId = 'r17-deleted';
    await store_io.saveLocalProjectManifest(delId, 'old', manifest(1), revision: 1);
    await store_io.deleteLocalProject(delId);
    expect(await store_io.readLocalProjectGeneration(delId), -1);
    final ledgerFile = Directory('${tempDir.path}${Platform.pathSeparator}.bcs-io-locks')
        .listSync()
        .whereType<File>()
        .singleWhere((f) =>
            f.path.split(Platform.pathSeparator).last.startsWith('ledger-') &&
            f.path.endsWith('.json'));
    final raf = ledgerFile.openSync(mode: FileMode.append);
    raf.lockSync(FileLock.exclusive, 0, 4);
    Object? lockErr;
    try {
      await store_io.saveLocalProjectAsset('r17-other', 'a1', Uint8List.fromList([9]));
    } catch (e) {
      lockErr = e;
    } finally {
      raf.unlockSync(0, 4);
      raf.closeSync();
    }
    expect(lockErr, isA<FileSystemException>());
    expect(await store_io.readLocalProjectGeneration(delId), -1,
        reason: 'R17-B6: locked ledger must never wipe another project tombstone');
    await expectLater(
      store_io.saveLocalProjectEdits(delId, 'stale', edits(9)),
      throwsStateError,
    );
  });
}
