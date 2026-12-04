import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bubble_caption_studio/src/app_theme.dart';
import 'package:bubble_caption_studio/src/bubble_painter.dart';
import 'package:bubble_caption_studio/src/models.dart';
import 'package:bubble_caption_studio/src/project_codec.dart';
import 'package:bubble_caption_studio/src/project_store.dart';
import 'package:bubble_caption_studio/src/workspace_screen.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _DragTestPaths extends PathProviderPlatform {
  _DragTestPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

Future<({ui.Image image, Uint8List bytes})> _makeCanvasImage(
  int width,
  int height,
) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xff556070),
  );
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return (image: image, bytes: data!.buffer.asUint8List());
}

void main() {
  test('dragging all 11 bubble shapes reuses cached local geometry with 0 misses',
      () async {
    debugClearBubbleGeometryCache();
    final created = await _makeCanvasImage(1200, 900);
    final page = ImagePage(
      name: 'perf.png',
      bytes: created.bytes,
      image: created.image,
      originalWidth: 1200,
      originalHeight: 900,
    );
    addTearDown(page.dispose);

    final shapes = BubbleShape.values;
    page.placements = [
      for (var i = 0; i < shapes.length; i++)
        BubblePlacement(
          caption: CaptionLine(
            speaker: '',
            text: '性能测试气泡 ${i + 1}',
            bubbleId: 'perf-b-$i',
          ),
          x: 40.0 + (i % 4) * 280.0,
          y: 40.0 + (i ~/ 4) * 260.0,
          width: 240,
          height: 150,
          shape: shapes[i],
          strokeWidth: 2.8,
        ),
    ];
    page.captions = page.placements.map((b) => b.caption).toList();

    final painter = PagePainter(page: page, paintBackground: false);
    addTearDown(painter.releaseLayouts);

    void paintOnce() {
      final rec = ui.PictureRecorder();
      painter.paint(Canvas(rec), const Size(1200, 900));
      rec.endRecording().dispose();
    }

    // Warm frame builds geometry cache & text layout cache once.
    paintOnce();
    final cacheSizeAfterWarmup = debugBubbleGeometryCacheLength;
    expect(cacheSizeAfterWarmup, greaterThan(0));

    // Simulate 60 consecutive drag-move frames shifting x/y on every frame.
    final watch = Stopwatch()..start();
    for (var frame = 1; frame <= 60; frame++) {
      final b = page.placements[frame % page.placements.length];
      page.placements[frame % page.placements.length] = b.copyWith(
        x: b.x + 1.5,
        y: b.y + 1.0,
      );
      paintOnce();
    }
    watch.stop();

    // Pure (x, y) movement must never grow or miss the local geometry cache.
    expect(debugBubbleGeometryCacheLength, cacheSizeAfterWarmup);

    // Hit-testing far away or over bubbles must also stay fast and cached.
    for (var i = 0; i < 200; i++) {
      hitTestBubble(page.placements, Offset(i * 5.0, i * 4.0));
    }
    expect(debugBubbleGeometryCacheLength, lessThanOrEqualTo(cacheSizeAfterWarmup + 2));

    debugPrint(
      '60-frame drag move across all 11 shapes took ${watch.elapsedMilliseconds}ms '
      '(${(watch.elapsedMicroseconds / 60000).toStringAsFixed(2)}ms/frame)',
    );
  });

  testWidgets(
      'dragging a bubble commits once on release and supports clean undo/redo',
      (tester) async {
    const viewSize = Size(1440, 1000);
    await tester.binding.setSurfaceSize(viewSize);
    tester.view.physicalSize = viewSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final previousPaths = PathProviderPlatform.instance;
    final temp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('bcs-drag-perf-'),
    ))!;
    PathProviderPlatform.instance = _DragTestPaths(temp.path);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      PathProviderPlatform.instance = previousPaths;
      try {
        if (temp.existsSync()) temp.deleteSync(recursive: true);
      } catch (_) {}
    });

    const projectId = 'drag-perf-project';
    await tester.runAsync(() async {
      final img = await _makeCanvasImage(800, 600);
      final page = ImagePage(
        pageId: 'drag-p1',
        name: 'drag.png',
        bytes: img.bytes,
        image: img.image,
        originalWidth: 800,
        originalHeight: 600,
      );
      final caption = const CaptionLine(
        speaker: '',
        text: '拖动顺滑测试',
        bubbleId: 'drag-b1',
      );
      page.captions = [caption];
      page.placements = [
        BubblePlacement(
          caption: caption,
          x: 100,
          y: 100,
          width: 240,
          height: 140,
          shape: BubbleShape.shout,
        ),
      ];
      await saveLocalProjectImage(projectId, page.pageId, page.bytes);
      await saveLocalProjectManifest(
        projectId,
        '拖动测试',
        encodeProjectManifest([page], '', revision: 1),
        revision: 1,
      );
      page.dispose();
    });

    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: WorkspaceScreen(
            projectId: projectId,
            projectName: '拖动测试',
            onExitToProjects: () {},
          ),
        ),
      ),
    );
    final canvasFinder = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is PagePainter,
    );
    final deadline = Stopwatch()..start();
    while (canvasFinder.evaluate().isEmpty &&
        deadline.elapsed < const Duration(seconds: 12)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(canvasFinder, findsOneWidget);

    PagePainter currentPainter() =>
        tester.widget<CustomPaint>(canvasFinder.first).painter! as PagePainter;

    final startX = currentPainter().page.placements.single.x;
    final startY = currentPainter().page.placements.single.y;

    // Drag the bubble from inside its body by (+120, +90) screen pixels.
    final box = tester.renderObject<RenderBox>(canvasFinder.first);
    final sx = box.size.width / 800.0;
    final sy = box.size.height / 600.0;
    final bubbleCenterGlobal = box.localToGlobal(
      Offset((startX + 120) * sx, (startY + 70) * sy),
    );
    final gesture = await tester.startGesture(bubbleCenterGlobal);
    await tester.pump(const Duration(milliseconds: 16));
    for (var step = 1; step <= 10; step++) {
      await gesture.moveBy(const Offset(12, 9));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 80));

    final movedX = currentPainter().page.placements.single.x;
    final movedY = currentPainter().page.placements.single.y;
    expect(movedX, greaterThan(startX + 40));
    expect(movedY, greaterThan(startY + 30));

    // One single Undo must restore the exact pre-drag position.
    await tester.tap(find.byIcon(Icons.undo).first);
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(currentPainter().page.placements.single.x, closeTo(startX, 0.01));
    expect(currentPainter().page.placements.single.y, closeTo(startY, 0.01));

    // Redo restores the exact moved position and persists cleanly.
    await tester.tap(find.byIcon(Icons.redo).first);
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(currentPainter().page.placements.single.x, closeTo(movedX, 0.01));
    expect(currentPainter().page.placements.single.y, closeTo(movedY, 0.01));

    // Wait for autosave and verify moved coordinates persisted in manifest.
    final saveDeadline = Stopwatch()..start();
    var savedX = 0.0;
    while (saveDeadline.elapsed < const Duration(seconds: 6)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 120)),
      );
      await tester.pump(const Duration(milliseconds: 200));
      final raw = await tester.runAsync(() => loadLocalProjectManifest(projectId));
      final root = jsonDecode(utf8.decode(raw!)) as Map<String, dynamic>;
      final placements = ((root['pages'] as List).first as Map)['placements'] as List;
      savedX = ((placements.first as Map)['x'] as num).toDouble();
      if ((savedX - movedX).abs() < 0.5) break;
    }
    expect(savedX, closeTo(movedX, 0.5));
  });

  test('PagePainter.shouldRepaint distinguishes null and index 0 (dart2js hash parity)',
      () async {
    final img = await _makeCanvasImage(640, 480);
    final page = ImagePage(
      pageId: 'repaint-sel-p1',
      name: 'sel.png',
      bytes: img.bytes,
      image: img.image,
      originalWidth: 640,
      originalHeight: 480,
    );
    final c0 = const CaptionLine(speaker: '', text: '第一条', bubbleId: 'b0');
    final c1 = const CaptionLine(speaker: '', text: '第二条', bubbleId: 'b1');
    page.captions = [c0, c1];
    page.placements = [
      BubblePlacement(
        caption: c0,
        x: 60,
        y: 60,
        width: 220,
        height: 110,
        shape: BubbleShape.rounded,
      ),
      BubblePlacement(
        caption: c1,
        x: 320,
        y: 220,
        width: 220,
        height: 110,
        shape: BubbleShape.ellipse,
      ),
    ];

    final unselected = PagePainter(
      page: page,
      paintBackground: false,
      selectedIndex: null,
      selectedImageIndex: null,
    );
    final firstBubble = PagePainter(
      page: page,
      paintBackground: false,
      selectedIndex: 0,
      selectedImageIndex: null,
    );
    final secondBubble = PagePainter(
      page: page,
      paintBackground: false,
      selectedIndex: 1,
      selectedImageIndex: null,
    );
    final firstSticker = PagePainter(
      page: page,
      paintBackground: false,
      selectedIndex: null,
      selectedImageIndex: 0,
    );

    expect(firstBubble.shouldRepaint(unselected), isTrue);
    expect(unselected.shouldRepaint(firstBubble), isTrue);
    expect(firstBubble.debugPaintSignature, isNot(unselected.debugPaintSignature));
    expect(secondBubble.shouldRepaint(firstBubble), isTrue);
    expect(firstSticker.shouldRepaint(unselected), isTrue);
    expect(unselected.shouldRepaint(firstSticker), isTrue);
    expect(firstSticker.debugPaintSignature, isNot(unselected.debugPaintSignature));

    unselected.releaseLayouts();
    firstBubble.releaseLayouts();
    secondBubble.releaseLayouts();
    firstSticker.releaseLayouts();
    page.dispose();
  });

  testWidgets(
      'clicking a bubble immediately shows and clears selection handles without dragging',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final previousPaths = PathProviderPlatform.instance;
    final temp = await tester.runAsync(
      () => Directory.systemTemp.createTemp('bcs-click-select-'),
    );
    PathProviderPlatform.instance = _DragTestPaths(temp!.path);
    addTearDown(() {
      PathProviderPlatform.instance = previousPaths;
      try {
        if (temp.existsSync()) temp.deleteSync(recursive: true);
      } catch (_) {}
    });

    const projectId = 'click-select-project';
    await tester.runAsync(() async {
      final img = await _makeCanvasImage(800, 600);
      final page = ImagePage(
        pageId: 'click-p1',
        name: 'click.png',
        bytes: img.bytes,
        image: img.image,
        originalWidth: 800,
        originalHeight: 600,
      );
      final c0 = const CaptionLine(speaker: '', text: '旁白一', bubbleId: 'cb0');
      final c1 = const CaptionLine(speaker: '', text: '对话二', bubbleId: 'cb1');
      page.captions = [c0, c1];
      page.placements = [
        BubblePlacement(
          caption: c0,
          x: 80,
          y: 80,
          width: 260,
          height: 120,
          shape: BubbleShape.rounded,
        ),
        BubblePlacement(
          caption: c1,
          x: 420,
          y: 300,
          width: 240,
          height: 120,
          shape: BubbleShape.ellipse,
        ),
      ];
      await saveLocalProjectImage(projectId, page.pageId, page.bytes);
      await saveLocalProjectManifest(
        projectId,
        '点击选框测试',
        encodeProjectManifest([page], '', revision: 1),
        revision: 1,
      );
      page.dispose();
    });

    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: WorkspaceScreen(
            projectId: projectId,
            projectName: '点击选框测试',
            onExitToProjects: () {},
          ),
        ),
      ),
    );
    final canvasFinder = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is PagePainter,
    );
    final deadline = Stopwatch()..start();
    while (canvasFinder.evaluate().isEmpty &&
        deadline.elapsed < const Duration(seconds: 12)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(canvasFinder, findsOneWidget);

    PagePainter currentPainter() =>
        tester.widget<CustomPaint>(canvasFinder.first).painter! as PagePainter;

    Future<int> countSelectionPinkPixels() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find
            .ancestor(
              of: canvasFinder.first,
              matching: find.byType(RepaintBoundary),
            )
            .first,
      );
      final raster = await tester.runAsync(() => boundary.toImage(pixelRatio: 1));
      final bytes = (await tester.runAsync(
        () => raster!.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!
          .buffer
          .asUint8List();
      raster!.dispose();
      var pinkCount = 0;
      for (var i = 0; i < bytes.length; i += 4) {
        if ((bytes[i] - 0xe9).abs() <= 4 &&
            (bytes[i + 1] - 0x4d).abs() <= 4 &&
            (bytes[i + 2] - 0x72).abs() <= 4 &&
            bytes[i + 3] > 200) {
          pinkCount++;
        }
      }
      return pinkCount;
    }

    final box = tester.renderObject<RenderBox>(canvasFinder.first);
    final sx = box.size.width / 800.0;
    final sy = box.size.height / 600.0;
    final bubble0 = box.localToGlobal(Offset(210 * sx, 140 * sy));
    final bubble1 = box.localToGlobal(Offset(540 * sx, 360 * sy));
    final blank = box.localToGlobal(Offset(20 * sx, 20 * sy));

    expect(currentPainter().selectedIndex, isNull);
    expect(await countSelectionPinkPixels(), 0);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: blank);
    await tester.pump();

    // null -> 0
    await mouse.moveTo(bubble0);
    await tester.pump();
    await mouse.down(bubble0);
    await tester.pump();
    await mouse.up();
    await tester.pump();
    expect(currentPainter().selectedIndex, 0);
    expect(await countSelectionPinkPixels(), greaterThan(200));

    // 0 -> null
    await mouse.moveTo(blank);
    await tester.pump();
    await mouse.down(blank);
    await tester.pump();
    await mouse.up();
    await tester.pump();
    expect(currentPainter().selectedIndex, isNull);
    expect(await countSelectionPinkPixels(), 0);

    // null -> 1 -> null -> 0
    await mouse.moveTo(bubble1);
    await tester.pump();
    await mouse.down(bubble1);
    await tester.pump();
    await mouse.up();
    await tester.pump();
    expect(currentPainter().selectedIndex, 1);
    expect(await countSelectionPinkPixels(), greaterThan(200));

    await mouse.moveTo(blank);
    await tester.pump();
    await mouse.down(blank);
    await tester.pump();
    await mouse.up();
    await tester.pump();
    expect(currentPainter().selectedIndex, isNull);
    expect(await countSelectionPinkPixels(), 0);

    await mouse.moveTo(bubble0);
    await tester.pump();
    await mouse.down(bubble0);
    await tester.pump();
    await mouse.up();
    await tester.pump();
    expect(currentPainter().selectedIndex, 0);
    expect(await countSelectionPinkPixels(), greaterThan(200));
  });

  testWidgets(
      'deferred slider commit, oversized bubble drag clamp, and Delete key focus guard',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final previousPaths = PathProviderPlatform.instance;
    final temp = await tester.runAsync(
      () => Directory.systemTemp.createTemp('bcs-ux-guards-'),
    );
    PathProviderPlatform.instance = _DragTestPaths(temp!.path);
    addTearDown(() {
      PathProviderPlatform.instance = previousPaths;
      try {
        if (temp.existsSync()) temp.deleteSync(recursive: true);
      } catch (_) {}
    });

    const projectId = 'ux-guards-project';
    await tester.runAsync(() async {
      final img = await _makeCanvasImage(400, 300);
      final page = ImagePage(
        pageId: 'guard-p1',
        name: 'small.png',
        bytes: img.bytes,
        image: img.image,
        originalWidth: 400,
        originalHeight: 300,
      );
      // Intentionally wider than the 400px canvas to test safe move clamping.
      final c0 = const CaptionLine(speaker: '', text: '超宽气泡', bubbleId: 'gb0');
      page.captions = [c0];
      page.placements = [
        BubblePlacement(
          caption: c0,
          x: 0,
          y: 40,
          width: 460,
          height: 110,
          shape: BubbleShape.rounded,
          strokeWidth: 2.5,
        ),
      ];
      await saveLocalProjectImage(projectId, page.pageId, page.bytes);
      await saveLocalProjectManifest(
        projectId,
        '体验保护测试',
        encodeProjectManifest([page], '', revision: 1),
        revision: 1,
      );
      page.dispose();
    });

    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: WorkspaceScreen(
            projectId: projectId,
            projectName: '体验保护测试',
            onExitToProjects: () {},
          ),
        ),
      ),
    );
    final canvasFinder = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is PagePainter,
    );
    final deadline = Stopwatch()..start();
    while (canvasFinder.evaluate().isEmpty &&
        deadline.elapsed < const Duration(seconds: 12)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(canvasFinder, findsOneWidget);

    PagePainter currentPainter() =>
        tester.widget<CustomPaint>(canvasFinder.first).painter! as PagePainter;

    // 1. Dragging an oversized bubble (460px on a 400px canvas) must never throw.
    final box = tester.renderObject<RenderBox>(canvasFinder.first);
    final sx = box.size.width / 400.0;
    final sy = box.size.height / 300.0;
    final center = box.localToGlobal(Offset(200 * sx, 95 * sy));
    final drag = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 16));
    await drag.moveBy(const Offset(40, 20));
    await tester.pump(const Duration(milliseconds: 16));
    await drag.up();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.takeException(), isNull);
    expect(currentPainter().selectedIndex, 0);

    // 2. Slider deferred commit: multiple ticks commit cleanly on release and
    //    undo in a single step.
    final initialLineHeight = currentPainter().page.placements.single.lineHeight;
    final sliderFinder = find.byType(Slider);
    expect(sliderFinder, findsWidgets);
    final lineHeightSlider = tester.widget<Slider>(sliderFinder.first);
    lineHeightSlider.onChangeStart?.call(initialLineHeight);
    lineHeightSlider.onChanged?.call(1.55);
    await tester.pump();
    lineHeightSlider.onChanged?.call(1.8);
    await tester.pump();
    lineHeightSlider.onChangeEnd?.call(1.8);
    await tester.pump();
    expect(currentPainter().page.placements.single.lineHeight, closeTo(1.8, 0.01));

    await tester.tap(find.byIcon(Icons.undo).first);
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(
      currentPainter().page.placements.single.lineHeight,
      closeTo(initialLineHeight, 0.01),
    );

    // 3. Re-select bubble, focus TextFormField, press Delete -> bubble must NOT be deleted.
    await tester.tapAt(center);
    await tester.pump();
    expect(currentPainter().selectedIndex, 0);
    final textField = find.byType(TextFormField).first;
    await tester.tap(textField);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    expect(currentPainter().page.placements.length, 1);

    // 4. Click bubble on canvas to return focus to canvas, then press Delete -> deletes bubble.
    await tester.tapAt(center);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    expect(currentPainter().page.placements, isEmpty);
  });
}
