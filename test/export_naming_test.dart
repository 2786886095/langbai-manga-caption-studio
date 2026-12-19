import 'dart:async';
import 'dart:ui' as ui;

import 'package:bubble_caption_studio/src/app_settings.dart';
import 'package:bubble_caption_studio/src/export_batch_dialog.dart';
import 'package:bubble_caption_studio/src/export_naming.dart';
import 'package:bubble_caption_studio/src/exporter.dart';
import 'package:bubble_caption_studio/src/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ImagePage> _makePage(String id, String name) async {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawRect(
    const ui.Rect.fromLTWH(0, 0, 32, 32),
    ui.Paint()..color = const ui.Color(0xffffffff),
  );
  final img = await rec.endRecording().toImage(32, 32);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  return ImagePage(
    pageId: id,
    name: name,
    bytes: data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    image: img,
    originalWidth: 32,
    originalHeight: 32,
  );
}

void main() {
  test('ExportNamingRule formats 1-n, padded, auto-zN, project, date and find/replace',
      () async {
    final pages = [
      await _makePage('p1', 'raw_P01.png'),
      await _makePage('p2', 'raw_P02.png'),
      await _makePage('p3', 'raw_P03.png'),
    ];
    addTearDown(() {
      for (final p in pages) {
        p.dispose();
      }
    });

    // 1-n pure number matching "{1}{S}"
    final plan1n = buildExportNamePlan(
      pages: pages,
      selectedIndexes: {0, 1, 2},
      rule: const ExportNamingRule(template: '{1}{S}'),
      projectName: '下克上',
      now: DateTime(2026, 12, 18),
    );
    expect(plan1n.hasBlockingIssues, isFalse);
    expect(
      plan1n.selectedFileNameMap(),
      {0: '1.png', 1: '2.png', 2: '3.png'},
    );

    // Custom startNumber + reverseOrder + zero-padding
    final planStartRev = buildExportNamePlan(
      pages: pages,
      selectedIndexes: {0, 1, 2},
      rule: const ExportNamingRule(
        template: '{P}_{001}_{T}',
        startNumber: 29,
        reverseOrder: true,
      ),
      projectName: '下克上',
      now: DateTime(2026, 12, 18),
    );
    expect(planStartRev.hasBlockingIssues, isFalse);
    expect(
      planStartRev.selectedFileNameMap(),
      {
        0: '下克上_031_20261218.png',
        1: '下克上_030_20261218.png',
        2: '下克上_029_20261218.png',
      },
    );

    // Regex find/replace on {N} + {zN}
    final planRegex = buildExportNamePlan(
      pages: pages,
      selectedIndexes: {0, 2},
      rule: const ExportNamingRule(
        template: '{zN}-{N}{S}',
        findText: r'^raw_P(\d+)$',
        replaceText: 'Page',
        useRegex: true,
      ),
      projectName: '下克上',
    );
    expect(planRegex.hasBlockingIssues, isFalse);
    expect(
      planRegex.selectedFileNameMap(),
      {0: '01-Page.png', 2: '02-Page.png'},
    );
  });

  test('buildExportNamePlan detects duplicate conflicts, invalid regex and reserved names',
      () async {
    final pages = [
      await _makePage('p1', 'A.png'),
      await _makePage('p2', 'B.png'),
    ];
    addTearDown(() {
      for (final p in pages) {
        p.dispose();
      }
    });

    // Duplicate target filenames across selected items
    final conflict = buildExportNamePlan(
      pages: pages,
      selectedIndexes: {0, 1},
      rule: const ExportNamingRule(template: '{P}{S}'),
      projectName: '漫画',
    );
    expect(conflict.hasBlockingIssues, isTrue);
    expect(conflict.conflictCount, 2);

    // Manual override on item 1 resolves the duplicate conflict
    final resolved = buildExportNamePlan(
      pages: pages,
      selectedIndexes: {0, 1},
      rule: const ExportNamingRule(template: '{P}{S}'),
      projectName: '漫画',
      manualOverrides: {1: '漫画_尾页'},
    );
    expect(resolved.hasBlockingIssues, isFalse);
    expect(resolved.selectedFileNameMap(), {0: '漫画.png', 1: '漫画_尾页.png'});

    // Invalid regex does not throw
    final badRegex = buildExportNamePlan(
      pages: pages,
      selectedIndexes: {0},
      rule: const ExportNamingRule(
        template: '{N}{S}',
        findText: '[unclosed',
        useRegex: true,
      ),
      projectName: '漫画',
    );
    expect(badRegex.hasBlockingIssues, isTrue);
    expect(badRegex.ruleError, contains('正则表达式'));

    // Windows reserved device name rejected
    final reserved = buildExportNamePlan(
      pages: pages,
      selectedIndexes: {0},
      rule: const ExportNamingRule(template: 'CON{S}'),
      projectName: '漫画',
    );
    expect(reserved.hasBlockingIssues, isTrue);
    expect(reserved.invalidCount, 1);
  });

  test('AppSettings persists user export naming presets and active rule cleanly',
      () {
    const customPreset = ExportNamingPreset(
      id: 'user-my-1n',
      name: '我的1-n预设',
      rule: ExportNamingRule(
        template: '{1}{S}',
        startNumber: 5,
      ),
    );
    const settings = AppSettings(
      exportNaming: ExportNamingSettings(
        activePresetId: 'user-my-1n',
        activeRule: ExportNamingRule(template: '{1}{S}', startNumber: 5),
        presets: [customPreset],
      ),
    );
    final decoded = AppSettings.fromJson(settings.toJson());
    expect(decoded.exportNaming.activePresetId, 'user-my-1n');
    expect(decoded.exportNaming.presets, hasLength(1));
    expect(decoded.exportNaming.presets.first.name, '我的1-n预设');
    expect(
      decoded.exportNaming.effectiveRule(fallbackNumbered: true),
      const ExportNamingRule(template: '{1}{S}', startNumber: 5),
    );
  });

  testWidgets(
      'showBatchExportDialog previews custom template, saves reusable preset, and returns resolved filenames',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final pages = (await tester.runAsync(() async => [
          await _makePage('p1', 'P01.png'),
          await _makePage('p2', 'P02.png'),
        ]))!;
    addTearDown(() {
      for (final p in pages) {
        p.dispose();
      }
    });

    ExportNamingSettings? persisted;
    BatchExportSelection? result;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showBatchExportDialog(
                  context: context,
                  pages: pages,
                  currentPageIndex: 0,
                  projectName: '下克上',
                  settings: const AppSettings(),
                  onPersistNamingSettings: (updated) async {
                    persisted = updated;
                  },
                );
              },
              child: const Text('打开导出'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开导出'));
    await tester.pumpAndSettle();

    // Default shows numbered preview
    expect(find.text('0001-captioned-P01.png'), findsOneWidget);
    expect(find.text('0002-captioned-P02.png'), findsOneWidget);

    // Edit template to "{1}{S}" and verify live preview updates immediately
    await tester.enterText(
      find.byKey(const ValueKey('export-naming-template-field')),
      '{1}{S}',
    );
    await tester.pumpAndSettle();
    expect(find.text('1.png'), findsOneWidget);
    expect(find.text('2.png'), findsOneWidget);

    // Save as custom preset "我的1-n"
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '我的1-n');
    await tester.tap(find.text('保存预设'));
    await tester.pumpAndSettle();

    expect(persisted, isNotNull);
    expect(persisted!.presets.map((p) => p.name), contains('我的1-n'));

    // Confirm export and verify resolved custom filenames
    await tester.tap(find.text('选择目录并导出 2 张'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.selectedIndexes, [0, 1]);
    expect(result!.fileNamesByIndex, {0: '1.png', 1: '2.png'});
  });

  test(
      'buildExportNamePlan handles regex backreferences, zN with high startNumber, ellipsis, literal tokens, length limits, and unchecked rows',
      () async {
    final pages = [
      await _makePage('p1', 'raw_P01.png'),
      await _makePage('p2', 'scene..02.png'),
      await _makePage('p3', 'frame_{01}_{T}.png'),
      await _makePage('p4', 'raw_P04.png'),
      await _makePage('p5', 'raw_P05.png'),
    ];
    addTearDown(() {
      for (final p in pages) {
        p.dispose();
      }
    });

    // 1. Regex capture group expansion ($1, ${1}, $$, $&)
    final planBackref = buildExportNamePlan(
      pages: pages,
      selectedIndexes: {0, 3},
      rule: const ExportNamingRule(
        template: '{N}{S}',
        findText: r'^raw_P(\d+)$',
        replaceText: r'Page_$1_$$',
        useRegex: true,
      ),
      projectName: '第01话...初遇',
    );
    expect(planBackref.hasBlockingIssues, isFalse);
    expect(
      planBackref.selectedFileNameMap(),
      {0: 'Page_01_\$.png', 3: 'Page_04_\$.png'},
    );

    // 2. {zN} with <10 selected items but startNumber=98 pads to 3 digits (098..102)
    final planHighStart = buildExportNamePlan(
      pages: pages,
      selectedIndexes: {0, 1, 2, 3, 4},
      rule: const ExportNamingRule(template: '{zN}{S}', startNumber: 98),
      projectName: '第01话...初遇',
    );
    expect(planHighStart.hasBlockingIssues, isFalse);
    expect(
      planHighStart.selectedFileNameMap(),
      {
        0: '098.png',
        1: '099.png',
        2: '100.png',
        3: '101.png',
        4: '102.png',
      },
    );

    // 3. Ellipsis in project/page name preserved; literal "{01}"/"{T}" in page name NOT re-expanded
    final planSafeLiteral = buildExportNamePlan(
      pages: pages,
      selectedIndexes: {1, 2},
      rule: const ExportNamingRule(template: '{P}_{N}{S}'),
      projectName: '第01话...初遇',
      now: DateTime(2026, 12, 18),
    );
    expect(planSafeLiteral.hasBlockingIssues, isFalse);
    expect(
      planSafeLiteral.selectedFileNameMap(),
      {
        1: '第01话...初遇_scene..02.png',
        2: '第01话...初遇_frame_{01}_{T}.png',
      },
    );
    // Unchecked rows do not synthesize conflicting sequence names.
    expect(planSafeLiteral.items[0].selected, isFalse);
    expect(planSafeLiteral.items[0].outputName, isEmpty);

    // 4. Windows reserved name with trailing space before dot & overlong names rejected
    final planReservedSpaced = buildExportNamePlan(
      pages: pages,
      selectedIndexes: {0},
      rule: const ExportNamingRule(template: 'CON .png'),
      projectName: '漫画',
    );
    expect(planReservedSpaced.hasBlockingIssues, isTrue);
    expect(planReservedSpaced.invalidCount, 1);

    final planTooLong = buildExportNamePlan(
      pages: pages,
      selectedIndexes: {0},
      rule: ExportNamingRule(template: '${'a' * 170}{S}'),
      projectName: '漫画',
    );
    expect(planTooLong.hasBlockingIssues, isTrue);
    expect(planTooLong.invalidCount, 1);
  });

  testWidgets('showBatchExportDialog renders cleanly at narrow 360px width without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final pages = (await tester.runAsync(() async => [
          await _makePage('p1', 'very_long_manga_page_filename_001.png'),
          await _makePage('p2', 'very_long_manga_page_filename_002.png'),
        ]))!;
    addTearDown(() {
      for (final p in pages) {
        p.dispose();
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showBatchExportDialog(
                context: context,
                pages: pages,
                currentPageIndex: 0,
                projectName: '测试项目',
                settings: const AppSettings(),
                onPersistNamingSettings: (_) async {},
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  test('D07: legacy exportImageName truncates base stem before unique hash suffix so long names stay <=160 chars and never collide',
      () async {
    final p1 = await _makePage('page-id-1', '${'a' * 176}X.png');
    final p2 = await _makePage('page-id-2', '${'a' * 176}Y.png');
    addTearDown(() {
      p1.dispose();
      p2.dispose();
    });
    final name1 = exportImageName(p1, 0, numbered: false);
    final name2 = exportImageName(p2, 1, numbered: false);
    expect(name1.length, lessThanOrEqualTo(160));
    expect(name2.length, lessThanOrEqualTo(160));
    expect(name1, endsWith('.png'));
    expect(name2, endsWith('.png'));
    expect(name1, contains('-captioned-'));
    expect(name2, contains('-captioned-'));
    expect(name1, isNot(equals(name2)));
  });

  testWidgets('D33/D35/D36 & soft-keyboard 360px layout: freeze selection during async persist, untouched unchecked edit never freezes override, built-in preset name blocked, zero keyboard overflow',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewInsets = const FakeViewPadding(bottom: 420);
    addTearDown(tester.view.reset);

    final pages = (await tester.runAsync(() async => [
          await _makePage('p1', 'alpha.jpg'),
          await _makePage('p2', 'beta.jpg'),
        ]))!;
    addTearDown(() {
      for (final p in pages) {
        p.dispose();
      }
    });

    final persistGate = Completer<void>();
    BatchExportSelection? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showBatchExportDialog(
                  context: context,
                  pages: pages,
                  currentPageIndex: 0,
                  projectName: '测试',
                  settings: const AppSettings(),
                  onPersistNamingSettings: (_) => persistGate.future,
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    // Soft-keyboard constrained 360px layout must NOT overflow!
    expect(tester.takeException(), isNull);

    // Clear soft keyboard inset for interaction checks.
    tester.view.viewInsets = FakeViewPadding.zero;
    tester.view.physicalSize = const Size(1280, 900);
    await tester.pumpAndSettle();

    // D36: Attempting to save a preset with built-in name must be blocked.
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '仅保留原文件名');
    await tester.tap(find.text('保存预设'));
    await tester.pumpAndSettle();
    expect(find.textContaining('与内置预设重名'), findsOneWidget);

    // D35: Uncheck first page, open its rename dialog, click Apply without
    // editing -> re-checking must NOT freeze alpha.jpg as a manual override.
    final pageCheckboxes = find.descendant(
      of: find.byType(ListView),
      matching: find.byType(Checkbox),
    );
    expect(pageCheckboxes, findsNWidgets(2));
    expect(tester.widget<Checkbox>(pageCheckboxes.first).value, isTrue);
    await tester.tap(pageCheckboxes.first);
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(pageCheckboxes.first).value, isFalse);
    final editButtons = find.byIcon(Icons.edit_outlined);
    expect(editButtons, findsNWidgets(2));
    await tester.tap(editButtons.first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(find.text('应用'), findsNothing);
    // Re-check first page -> must follow rule (0001-captioned-alpha.png), not alpha.jpg.png!
    await tester.tap(pageCheckboxes.first);
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(pageCheckboxes.first).value, isTrue);
    expect(find.text('0001-captioned-alpha.png'), findsOneWidget);

    // D33: Uncheck second page so only page 0 is selected, click submit while
    // persistGate is pending, attempt to tap checkbox 1 during save -> frozen
    // selection must remain [0] with matching filename map!
    await tester.tap(pageCheckboxes.at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('选择目录并导出'));
    await tester.pump();
    await tester.tap(pageCheckboxes.at(1), warnIfMissed: false);
    await tester.pump();
    persistGate.complete();
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.selectedIndexes, [0]);
    expect(result!.fileNamesByIndex.keys.toList(), [0]);
  });

  test('R13: leading dot + full-width U+3000 space normalizes identically during planning and rendering so collisions are caught before export',
      () async {
    final p1 = await _makePage('p1', 'A.jpg');
    final p2 = await _makePage('p2', '\u3000A.jpg');
    addTearDown(() {
      p1.dispose();
      p2.dispose();
    });
    final plan = buildExportNamePlan(
      pages: [p1, p2],
      selectedIndexes: {0, 1},
      rule: const ExportNamingRule(template: '.{N}{S}'),
      projectName: '测试',
    );
    expect(plan.conflictCount, 2);
    expect(plan.hasBlockingIssues, isTrue);
    expect(plan.items[0].outputName, 'A.png');
    expect(plan.items[1].outputName, 'A.png');
    expect(plan.items[1].outputName.trim(), plan.items[1].outputName);
  });
}
