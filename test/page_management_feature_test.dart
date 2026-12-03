import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bubble_caption_studio/src/app_theme.dart';
import 'package:bubble_caption_studio/src/file_gateway.dart';
import 'package:bubble_caption_studio/src/models.dart';
import 'package:bubble_caption_studio/src/page_collection.dart';
import 'package:bubble_caption_studio/src/project_codec.dart';
import 'package:bubble_caption_studio/src/project_store.dart';
import 'package:bubble_caption_studio/src/workspace_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

Future<({ui.Image image, Uint8List bytes})> _makeSolidImage(
  int width,
  int height,
  Color color,
) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return (image: image, bytes: data!.buffer.asUint8List());
}

Future<ImagePage> _makePage(
  String name, {
  int width = 400,
  int height = 300,
  Color color = const Color(0xff607080),
  String? captionText,
  String? bubbleId,
  TextSizeMode textSizeMode = TextSizeMode.fit,
  double fontSize = 200,
  bool withPlacedImage = false,
}) async {
  final created = await _makeSolidImage(width, height, color);
  final page = ImagePage(
    name: name,
    bytes: created.bytes,
    image: created.image,
    originalWidth: width,
    originalHeight: height,
  );
  if (captionText != null) {
    final caption = CaptionLine(
      speaker: '',
      text: captionText,
      bubbleId: bubbleId ?? '${page.pageId}-b1',
    );
    page.captions = [caption];
    page.placements = [
      BubblePlacement(
        caption: caption,
        x: width * 0.1,
        y: height * 0.1,
        width: width * 0.4,
        height: height * 0.3,
        textSizeMode: textSizeMode,
        fontSize: fontSize,
      ),
    ];
  }
  if (withPlacedImage) {
    final sticker = await _makeSolidImage(40, 40, const Color(0xffff8800));
    page.placedImages = [
      PlacedImage(
        id: newPlacedImageId(),
        name: 'sticker.png',
        bytes: sticker.bytes,
        image: sticker.image,
        x: width * 0.5,
        y: height * 0.5,
        width: width * 0.2,
        height: height * 0.2,
      ),
    ];
  }
  return page;
}

class _PageMgmtHarness {
  _PageMgmtHarness(this.tester, this.size);
  final WidgetTester tester;
  final Size size;
  static const projectId = 'page-mgmt-feature';

  Future<void> pumpUi([int rounds = 4]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<Directory> initialize(List<ImagePage> initialPages) async {
    await tester.binding.setSurfaceSize(size);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => debugPickImageFilesOverride = null);

    final previousPaths = PathProviderPlatform.instance;
    final temp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('bcs-page-mgmt-'),
    ))!;
    PathProviderPlatform.instance = _TestPaths(temp.path);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      PathProviderPlatform.instance = previousPaths;
      try {
        if (temp.existsSync()) {
          temp.deleteSync(recursive: true);
        }
      } catch (_) {
        // Ignore transient Windows file handle locks during test teardown.
      }
    });

    await tester.runAsync(() async {
      for (var i = 0; i < initialPages.length; i++) {
        initialPages[i].orderRank = i;
        await saveLocalProjectImage(
          projectId,
          initialPages[i].pageId,
          initialPages[i].bytes,
        );
        for (final asset in initialPages[i].placedImages) {
          await saveLocalProjectAsset(projectId, asset.id, asset.bytes);
        }
      }
      await saveLocalProjectManifest(
        projectId,
        '页面管理测试',
        encodeProjectManifest(initialPages, '', revision: 1),
        revision: 1,
      );
      await saveLocalProjectEdits(
        projectId,
        '页面管理测试',
        encodeProjectEdits(initialPages, '', revision: 1),
      );
      for (final page in initialPages) {
        page.dispose();
      }
    });

    await reopen();
    return temp;
  }

  Future<void> reopen({bool expectEmpty = false}) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpUi(3);
    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: WorkspaceScreen(
            projectId: projectId,
            projectName: '页面管理测试',
            onExitToProjects: () {},
          ),
        ),
      ),
    );
    final deadline = Stopwatch()..start();
    while (deadline.elapsed < const Duration(seconds: 12)) {
      await pumpUi(2);
      if (expectEmpty) {
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      } else if (find.text('P01.png').evaluate().isNotEmpty ||
          find.text('P01_fixed.png').evaluate().isNotEmpty ||
          find.text('图片').evaluate().isNotEmpty) {
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      }
    }
    await pumpUi(2);
  }

  Future<List<Map<String, dynamic>>> waitForManifestPageNames(
    List<String> expectedNames,
  ) async {
    final deadline = Stopwatch()..start();
    List<Map<String, dynamic>> latest = const [];
    while (deadline.elapsed < const Duration(seconds: 8)) {
      await pumpUi(2);
      latest = await readManifestPages();
      final actualNames = latest.map((p) => p['name']?.toString()).toList();
      if (actualNames.length == expectedNames.length &&
          List.generate(
            actualNames.length,
            (i) => actualNames[i] == expectedNames[i],
          ).every((ok) => ok)) {
        return latest;
      }
    }
    return latest;
  }

  Future<List<Map<String, dynamic>>> readManifestPages() async {
    return (await tester.runAsync(() async {
      final raw = await loadLocalProjectManifest(projectId);
      final root = jsonDecode(utf8.decode(raw!)) as Map<String, dynamic>;
      return (root['pages'] as List).cast<Map<String, dynamic>>();
    }))!;
  }
}

void main() {
  group('page_collection pure operations', () {
    test('insertImagePages inserts cleanly between pages and updates orderRank',
        () async {
      final p1 = await _makePage('P1.png', captionText: '第一页');
      final p2 = await _makePage('P2.png', captionText: '第二页');
      final mid1 = await _makePage('P1_5.png');
      final mid2 = await _makePage('P1_6.png');

      final inserted = insertImagePages([p1, p2], [mid1, mid2], insertAt: 1);
      expect(inserted.map((p) => p.name).toList(), [
        'P1.png',
        'P1_5.png',
        'P1_6.png',
        'P2.png',
      ]);
      expect(inserted.map((p) => p.orderRank).toList(), [0, 1, 2, 3]);
      expect(inserted[0].pageId, p1.pageId);
      expect(inserted[3].pageId, p2.pageId);
      expect(inserted[0].captions.single.text, '第一页');
      expect(inserted[3].captions.single.text, '第二页');

      for (final p in inserted) {
        p.dispose();
      }
    });

    test('removeImagePageAt updates orderRank and nextSelectedPage accurately',
        () async {
      final p1 = await _makePage('P1.png');
      final p2 = await _makePage('P2.png');
      final p3 = await _makePage('P3.png');

      // Delete before selected (selected 2 -> becomes 1)
      final r1 = removeImagePageAt([p1, p2, p3], 0, selectedPage: 2);
      expect(r1.pages.map((p) => p.name).toList(), ['P2.png', 'P3.png']);
      expect(r1.pages.map((p) => p.orderRank).toList(), [0, 1]);
      expect(r1.nextSelectedPage, 1);

      // Delete last selected (selected 1 of 2 -> becomes 0)
      final r2 = removeImagePageAt(r1.pages, 1, selectedPage: 1);
      expect(r2.pages.map((p) => p.name).toList(), ['P2.png']);
      expect(r2.nextSelectedPage, 0);

      // Delete the only remaining page
      final r3 = removeImagePageAt(r2.pages, 0, selectedPage: 0);
      expect(r3.pages, isEmpty);
      expect(r3.nextSelectedPage, 0);

      p1.dispose();
      p2.dispose();
      p3.dispose();
    });

    test(
        'replaceImagePageAt uses fresh pageId and proportionally scales annotations',
        () async {
      final oldPage = await _makePage(
        'old.png',
        width: 400,
        height: 200,
        captionText: '台词保留',
        bubbleId: 'b-keep',
        textSizeMode: TextSizeMode.fixed,
        fontSize: 40,
        withPlacedImage: true,
      )..approved = true;
      final newPage = await _makePage('new.png', width: 800, height: 600);
      final newPageId = newPage.pageId;

      final updated = replaceImagePageAt(
        [oldPage],
        0,
        newPage,
        keepAnnotations: true,
      );
      final replaced = updated.single;
      // Must preserve newPage's fresh pageId so immutable asset storage never collides.
      expect(replaced.pageId, newPageId);
      expect(replaced.pageId, isNot(oldPage.pageId));
      expect(replaced.approved, isTrue);
      expect(replaced.captions.single.text, '台词保留');
      expect(replaced.captions.single.bubbleId, 'b-keep');

      // Scaled from 400x200 -> 800x600 (sx=2, sy=3)
      final bubble = replaced.placements.single;
      expect(bubble.x, closeTo(80, 0.01));
      expect(bubble.y, closeTo(60, 0.01));
      expect(bubble.width, closeTo(320, 0.01));
      expect(bubble.height, closeTo(180, 0.01));
      expect(bubble.fontSize, closeTo(80, 0.01));

      final sticker = replaced.placedImages.single;
      expect(sticker.x, closeTo(400, 0.01));
      expect(sticker.y, closeTo(300, 0.01));
      expect(sticker.width, closeTo(160, 0.01));
      expect(sticker.height, closeTo(120, 0.01));

      // Disposing oldPage must NOT invalidate the cloned sticker image on replaced.
      oldPage.dispose();
      expect(replaced.placedImages.single.image.width, 40);
      replaced.dispose();
    });

    test('replaceImagePageAt with keepAnnotations=false clears page annotations',
        () async {
      final oldPage = await _makePage(
        'old.png',
        captionText: '要清空的字幕',
        withPlacedImage: true,
      );
      final newPage = await _makePage('blank.png');

      final updated = replaceImagePageAt(
        [oldPage],
        0,
        newPage,
        keepAnnotations: false,
      );
      expect(updated.single.captions, isEmpty);
      expect(updated.single.placements, isEmpty);
      expect(updated.single.placedImages, isEmpty);
      expect(updated.single.name, 'blank.png');

      oldPage.dispose();
      updated.single.dispose();
    });

    test('empty project manifest round-trips only when intentionally emptied',
        () async {
      // Corrupt empty manifest without allowEmptyPages still throws.
      final corrupt = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'format': 'bubble-caption-studio-manifest',
            'schemaVersion': 3,
            'script': '',
            'pages': <Object>[],
          }),
        ),
      );
      await expectLater(
        decodeProjectManifest(corrupt, (_) async => Uint8List(0)),
        throwsA(isA<FormatException>()),
      );

      // Intentionally emptied manifest round-trips cleanly.
      final validEmpty = encodeProjectManifest(const [], '', revision: 5);
      final decoded = await decodeProjectManifest(
        validEmpty,
        (_) async => Uint8List(0),
      );
      expect(decoded.pages, isEmpty);
      expect(decoded.revision, 5);
    });
  });

  group('WorkspaceScreen page management workflows', () {
    testWidgets(
      'insert between images, replace image with annotations, delete image, undo/redo and reopen on desktop',
      (tester) async {
        final harness = _PageMgmtHarness(tester, const Size(1440, 1000));
        final initial = await tester.runAsync(() async => [
              await _makePage('P01.png', captionText: '第一页对白'),
              await _makePage('P02.png', captionText: '第二页对白'),
            ]);
        await harness.initialize(initial!);

        expect(find.text('P01.png'), findsWidgets);
        expect(find.text('P02.png'), findsWidgets);

        // 1. Insert 1 image strictly between P01.png and P02.png via the inter-page divider.
        final midImage = (await tester.runAsync(
          () => _makeSolidImage(500, 350, const Color(0xff22aa88)),
        ))!;
        debugPickImageFilesOverride = ({bool allowMultiple = true}) async {
          expect(allowMultiple, isTrue);
          return [OpenedBinaryFile(name: 'P01_mid.png', bytes: midImage.bytes)];
        };
        midImage.image.dispose();

        await tester.tap(find.byKey(const ValueKey('insert-between-0-1')));
        var savedPages = await harness.waitForManifestPageNames(
          ['P01.png', 'P01_mid.png', 'P02.png'],
        );
        expect(
          savedPages.map((p) => p['name']).toList(),
          ['P01.png', 'P01_mid.png', 'P02.png'],
        );
        expect(find.text('P01_mid.png'), findsWidgets);

        // 2. Replace P01.png (which has a caption) with a different-sized image, keeping captions.
        final replImage = (await tester.runAsync(
          () => _makeSolidImage(800, 600, const Color(0xffaa3355)),
        ))!;
        debugPickImageFilesOverride = ({bool allowMultiple = true}) async {
          expect(allowMultiple, isFalse);
          return [
            OpenedBinaryFile(name: 'P01_fixed.png', bytes: replImage.bytes),
          ];
        };
        replImage.image.dispose();

        await tester.tap(find.byKey(const ValueKey('page-menu-0')));
        await harness.pumpUi(4);
        await tester.tap(find.text('替换此图片'));
        await harness.pumpUi(4);

        expect(find.text('替换并保留现有字幕'), findsOneWidget);
        await tester.tap(find.text('替换并保留现有字幕'));
        savedPages = await harness.waitForManifestPageNames(
          ['P01_fixed.png', 'P01_mid.png', 'P02.png'],
        );
        expect(
          savedPages.map((p) => p['name']).toList(),
          ['P01_fixed.png', 'P01_mid.png', 'P02.png'],
        );
        expect(savedPages[0]['originalWidth'], 800);
        expect(savedPages[0]['originalHeight'], 600);
        expect((savedPages[0]['captions'] as List).length, 1);
        expect(
          ((savedPages[0]['captions'] as List).first as Map)['text'],
          '第一页对白',
        );

        // 3. Undo replace -> restores P01.png (400x300), then Redo -> restores P01_fixed.png.
        await tester.tap(find.byIcon(Icons.undo).first);
        await harness.pumpUi(6);
        expect(find.text('P01.png'), findsWidgets);

        await tester.tap(find.byIcon(Icons.redo).first);
        await harness.pumpUi(6);
        expect(find.text('P01_fixed.png'), findsWidgets);

        // 4. Delete middle empty page (P01_mid.png) -> deletes immediately without modal.
        await tester.tap(find.byKey(const ValueKey('page-menu-1')));
        await harness.pumpUi(4);
        await tester.tap(find.text('删除此图片'));
        savedPages = await harness.waitForManifestPageNames(
          ['P01_fixed.png', 'P02.png'],
        );
        expect(
          savedPages.map((p) => p['name']).toList(),
          ['P01_fixed.png', 'P02.png'],
        );

        // 5. Delete P02.png (has caption) -> shows confirmation dialog.
        await tester.tap(find.byKey(const ValueKey('page-menu-1')));
        await harness.pumpUi(4);
        await tester.tap(find.text('删除此图片'));
        await harness.pumpUi(4);

        expect(find.text('删除图片'), findsOneWidget);
        await tester.tap(find.text('删除图片'));
        savedPages = await harness.waitForManifestPageNames(['P01_fixed.png']);
        expect(savedPages.map((p) => p['name']).toList(), ['P01_fixed.png']);

        // 6. Delete the final remaining page -> persists empty state cleanly across reopen.
        await tester.tap(find.byKey(const ValueKey('page-menu-0')));
        await harness.pumpUi(4);
        await tester.tap(find.text('删除此图片'));
        await harness.pumpUi(4);
        await tester.tap(find.text('删除图片'));
        savedPages = await harness.waitForManifestPageNames(const []);
        expect(savedPages, isEmpty);

        // Reopen from disk -> stays empty with zero corruption dialog!
        await harness.reopen(expectEmpty: true);
        expect(find.text('项目无法打开'), findsNothing);
        expect(find.text('P01_fixed.png'), findsNothing);
      },
    );

    testWidgets(
      'insert multiple images via page menu confirms order and works on compact mobile viewport',
      (tester) async {
        final harness = _PageMgmtHarness(tester, const Size(390, 844));
        final initial = await tester.runAsync(() async => [
              await _makePage('P01.png'),
              await _makePage('P02.png'),
            ]);
        await harness.initialize(initial!);

        // Switch to mobile "图片" tab (index 0 in bottom NavigationBar).
        await tester.tap(find.text('图片').last);
        await harness.pumpUi(4);

        final extra1 = (await tester.runAsync(
          () => _makeSolidImage(320, 240, const Color(0xff1155aa)),
        ))!;
        final extra2 = (await tester.runAsync(
          () => _makeSolidImage(320, 240, const Color(0xff33aa55)),
        ))!;
        debugPickImageFilesOverride = ({bool allowMultiple = true}) async => [
              OpenedBinaryFile(name: 'B_ins.png', bytes: extra2.bytes),
              OpenedBinaryFile(name: 'A_ins.png', bytes: extra1.bytes),
            ];
        extra1.image.dispose();
        extra2.image.dispose();

        // Tap compact menu on page 0 -> "在此后插入图片" (between page 0 and page 1).
        await tester.tap(find.byKey(const ValueKey('compact-page-menu-0')));
        await harness.pumpUi(2);
        await tester.tap(find.text('在此后插入图片'));
        await harness.pumpUi(4);

        // Multi-image insert opens order confirmation dialog (sorted naturally: A_ins, B_ins).
        expect(find.text('确认插入图片顺序'), findsOneWidget);
        await tester.tap(find.text('确认插入'));
        final savedPages = await harness.waitForManifestPageNames(
          ['P01.png', 'A_ins.png', 'B_ins.png', 'P02.png'],
        );
        expect(
          savedPages.map((p) => p['name']).toList(),
          ['P01.png', 'A_ins.png', 'B_ins.png', 'P02.png'],
        );
      },
    );
  });
}
