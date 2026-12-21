import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/services.dart';

import 'models.dart';
import 'project_document.dart';
import 'image_decoder.dart';
import 'font_library.dart';
import 'custom_bubble_library.dart';
import 'custom_tail_library.dart';
import 'bcs_script_exporter.dart';

class ProjectData {
  const ProjectData({
    required this.pages,
    required this.script,
    this.fonts = const {},
    this.fontWarnings = const [],
    this.fontAliases = const {},
    this.fontAssetReferences = const {},
    this.customBubbleStyles = const [],
    this.customTailStyles = const [],
    this.unpersistedPlacedImageIds = const {},
    this.unpersistedPageIds = const {},
    this.placedImageIdRemap = const {},
    this.placedImageIdRemapByPage = const {},
    this.ambiguousPlacedImageIds = const {},
    this.pageIdRemap = const {},
    this.failedPlacedImageWarnings = const [],
    this.schemaVersion = 3,
    this.revision,
  });

  final List<ImagePage> pages;
  final String script;
  final Map<String, Uint8List> fonts;
  final List<String> fontWarnings;
  final Map<String, String> fontAliases;
  final Map<String, String> fontAssetReferences;
  final List<CustomBubbleStyle> customBubbleStyles;
  final List<CustomTailStyle> customTailStyles;
  /// Placed image IDs that were remapped or newly split during decode and MUST
  /// be written to local asset storage on next save instead of treated as cached.
  final Set<String> unpersistedPlacedImageIds;
  /// M04: Page IDs remapped due to storage-key collision or invalid filename.
  final Set<String> unpersistedPageIds;
  /// H06: Unambiguous legacy -> remapped placed-image ID map shared with edits.
  final Map<String, String> placedImageIdRemap;
  /// R3-H03: Exact per-page `(pageId -> (rawId -> resolvedId))` remap table so
  /// duplicate or conflicting legacy IDs across pages never cross-wire.
  final Map<String, Map<String, String>> placedImageIdRemapByPage;
  /// R4-M04: Raw placed-image IDs that appeared with conflicting bytes across
  /// different pages in the manifest; cross-page external edit references to
  /// these IDs on a 3rd page are ambiguous and must be rejected rather than
  /// silently reusing page 1's pixels.
  final Set<String> ambiguousPlacedImageIds;
  /// M04: Legacy -> remapped page ID map shared with edits.
  final Map<String, String> pageIdRemap;
  /// R3-H09: Non-empty when one or more placed-image assets failed to load/decode;
  /// prevents automatic destructive overwrite saving of an incomplete project.
  final List<String> failedPlacedImageWarnings;
  bool get hasIncompleteAssets => failedPlacedImageWarnings.isNotEmpty;
  final int schemaVersion;
  final int? revision;
}

bool _isMissingAssetError(Object error) {
  if (error is StateError && error.message.startsWith('项目图片元素不存在')) {
    return true;
  }
  final text = error.toString();
  return text.contains('PathNotFoundException') ||
      text.contains('ENOENT') ||
      text.contains('No such file');
}

final RegExp _reservedStorageKeyRe = RegExp(
  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)',
  caseSensitive: false,
);

/// Normalizes an asset/page ID the same way Electron desktop `storageName()`
/// maps IDs onto filesystem filenames (case-insensitive for Windows NTFS).
/// Returns `null` if the ID cannot map to a safe filename.
String? normalizeAssetStorageKey(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '');
  if (cleaned.isEmpty ||
      cleaned == '.' ||
      cleaned == '..' ||
      cleaned.contains('..') ||
      _reservedStorageKeyRe.hasMatch(cleaned)) {
    return null;
  }
  return cleaned.toLowerCase();
}

/// F10: Storage keys reserved for rolling/migration history snapshots & catalogs.
/// User stickers/fonts must never occupy these filenames so housekeeping cannot
/// confuse user assets with history payloads.
bool isReservedHistoryStorageKey(String storageKey) {
  final lower = storageKey.toLowerCase();
  return lower == 'history-catalog' ||
      lower == 'history-catalog-backup' ||
      lower == 'migration-history-catalog' ||
      lower == 'migration-history-catalog-backup' ||
      lower.startsWith('history-version-') ||
      lower.startsWith('migration-history-version-');
}

/// Captures an immutable snapshot of all custom bubbles and custom tails
/// referenced by [document] BEFORE any async save queue runs or workspace
/// `dispose()` clears global embedded libraries.
({Map<String, CustomBubbleStyle> bubbles, Map<String, CustomTailStyle> tails})
    snapshotReferencedCustomStyles(
  ProjectDocument document, {
  Map<String, CustomBubbleStyle>? fallbackBubbles,
  Map<String, CustomTailStyle>? fallbackTails,
  Set<String>? requireKnownIds,
}) {
  final bubbles = <String, CustomBubbleStyle>{};
  final tails = <String, CustomTailStyle>{};
  for (final page in document.pages) {
    for (final element in page.elements) {
      final bubble = element.placement;
      final styleId = bubble.customBubbleStyleId;
      if (styleId != null &&
          styleId.isNotEmpty &&
          !bubbles.containsKey(styleId)) {
        final style = CustomBubbleLibrary.instance.styleFor(styleId) ??
            fallbackBubbles?[styleId];
        if (style != null) {
          bubbles[styleId] = style;
          final comboTailId = style.defaultCustomTailStyleId;
          if (style.supportsTail &&
              style.resolvedDefaultTailStyle == TailStyle.custom &&
              comboTailId != null &&
              comboTailId.isNotEmpty &&
              !tails.containsKey(comboTailId)) {
            final comboTail = CustomTailLibrary.instance.styleFor(comboTailId) ??
                fallbackTails?[comboTailId];
            if (comboTail != null) {
              tails[comboTailId] = comboTail;
            } else if (requireKnownIds?.contains(comboTailId) == true) {
              throw StateError('工程引用的自定义尾巴样式 $comboTailId 缺失定义，已阻止静默覆盖保存');
            }
          }
        } else if (requireKnownIds?.contains(styleId) == true) {
          throw StateError('工程引用的自定义气泡样式 $styleId 缺失定义，已阻止静默覆盖保存');
        }
      }
      final tailId = bubble.customTailStyleId;
      if (tailId != null &&
          tailId.isNotEmpty &&
          !tails.containsKey(tailId)) {
        final tail = CustomTailLibrary.instance.styleFor(tailId) ??
            fallbackTails?[tailId];
        if (tail != null) {
          tails[tailId] = tail;
        } else if (requireKnownIds?.contains(tailId) == true) {
          throw StateError('工程引用的自定义尾巴样式 $tailId 缺失定义，已阻止静默覆盖保存');
        }
      }
    }
  }
  return (bubbles: Map.unmodifiable(bubbles), tails: Map.unmodifiable(tails));
}

Uint8List encodeProject(
  List<ImagePage> pages,
  String script, {
  Map<String, Uint8List> fonts = const {},
  int? revision,
  Map<String, CustomBubbleStyle>? embeddedBubbleStylesOverride,
  Map<String, CustomTailStyle>? embeddedTailStylesOverride,
}) {
  return _encodeProjectDocument(
    pages,
    script,
    fonts: fonts,
    format: 'bubble-caption-studio',
    includeImages: true,
    revision: revision,
    embeddedBubbleStylesOverride: embeddedBubbleStylesOverride,
    embeddedTailStylesOverride: embeddedTailStylesOverride,
  );
}

Uint8List encodeProjectManifest(
  List<ImagePage> pages,
  String script, {
  Map<String, Uint8List> fonts = const {},
  Map<String, String> fontAssetReferences = const {},
  int? revision,
}) =>
    _encodeProjectDocument(
      pages,
      script,
      fonts: fonts,
      format: 'bubble-caption-studio-manifest',
      includeImages: false,
      includePlacedImageBytes: false,
      fontAssetReferences: fontAssetReferences,
      revision: revision,
    );

/// Encodes a manifest directly from an immutable [ProjectDocument] without
/// cloning or disposing `ui.Image` handles across every page.
Uint8List encodeProjectManifestFromDocument(
  ProjectDocument document, {
  Map<String, String> fontAssetReferences = const {},
  int? revision,
  Map<String, CustomBubbleStyle>? embeddedBubbleStylesOverride,
  Map<String, CustomTailStyle>? embeddedTailStylesOverride,
}) {
  final effectiveRevision = revision ?? document.revision;
  _validateRevision(effectiveRevision);
  final embeddedCustomStyles = <String, CustomBubbleStyle>{};
  final embeddedCustomTails = <String, CustomTailStyle>{};
  for (final page in document.pages) {
    for (final element in page.elements) {
      final bubble = element.placement;
      final styleId = bubble.customBubbleStyleId;
      if (styleId != null &&
          styleId.isNotEmpty &&
          !embeddedCustomStyles.containsKey(styleId)) {
        final style = embeddedBubbleStylesOverride?[styleId] ??
            CustomBubbleLibrary.instance.styleFor(styleId);
        if (style != null) {
          embeddedCustomStyles[styleId] = style;
          final comboTailId = style.defaultCustomTailStyleId;
          if (style.supportsTail &&
              style.resolvedDefaultTailStyle == TailStyle.custom &&
              comboTailId != null &&
              comboTailId.isNotEmpty &&
              !embeddedCustomTails.containsKey(comboTailId)) {
            final comboTail = embeddedTailStylesOverride?[comboTailId] ??
                CustomTailLibrary.instance.styleFor(comboTailId);
            if (comboTail != null) embeddedCustomTails[comboTailId] = comboTail;
          }
        }
      }
      final tailId = bubble.customTailStyleId;
      if (tailId != null &&
          tailId.isNotEmpty &&
          !embeddedCustomTails.containsKey(tailId)) {
        final tail = embeddedTailStylesOverride?[tailId] ??
            CustomTailLibrary.instance.styleFor(tailId);
        if (tail != null) embeddedCustomTails[tailId] = tail;
      }
    }
  }
  final json = <String, Object?>{
    'format': 'bubble-caption-studio-manifest',
    'schemaVersion': 3,
    if (document.pages.isEmpty) 'allowEmptyPages': true,
    'revision': effectiveRevision,
    'savedAt': DateTime.now().toUtc().toIso8601String(),
    'script': document.script,
    if (embeddedCustomStyles.isNotEmpty)
      'customBubbleStyles': [
        for (final style in embeddedCustomStyles.values) style.toJson(),
      ],
    if (embeddedCustomTails.isNotEmpty)
      'customTailStyles': [
        for (final tail in embeddedCustomTails.values) tail.toJson(),
      ],
    'fonts': {
      for (final entry in document.fonts.entries)
        if (!fontAssetReferences.containsKey(entry.key))
          entry.key: base64Encode(entry.value),
    },
    if (fontAssetReferences.isNotEmpty) 'fontAssets': fontAssetReferences,
    'fontMetadata': {
      for (final entry in document.fonts.entries)
        entry.key: {
          'id': FontLibrary.instance.recordFor(entry.key)?.id ??
              fontAssetIdForBytes(entry.value),
          'displayName':
              FontLibrary.instance.recordFor(entry.key)?.displayName ??
                  entry.key,
          'runtimeFamily': entry.key,
        },
      for (final entry in fontAssetReferences.entries)
        if (!document.fonts.containsKey(entry.key))
          entry.key: _referencedFontMetadata(entry.key),
    },
    'pages': [
      for (final page in document.pages)
        {
          'pageId': page.id,
          'orderRank': page.orderRank,
          'name': page.name,
          'originalWidth': page.width,
          'originalHeight': page.height,
          'approved': page.approved,
          'captions': [
            for (final element in page.elements)
              {
                'speaker': element.placement.caption.speaker,
                'text': element.placement.caption.text,
                'bubbleId': element.placement.caption.bubbleId,
              },
          ],
          'placements': [
            for (final element in page.elements)
              _encodePlacement(element.placement),
          ],
          'placedImages': [
            for (final image in page.images)
              _encodePlacedImage(image, includeBytes: false),
          ],
        },
    ],
  };
  return Uint8List.fromList(utf8.encode(jsonEncode(json)));
}

Uint8List encodeProjectEditsFromDocument(
  ProjectDocument document, {
  int? revision,
}) {
  final effectiveRevision = revision ?? document.revision;
  _validateRevision(effectiveRevision);
  final json = <String, Object?>{
    'format': 'bubble-caption-studio-edits',
    'schemaVersion': 3,
    'revision': effectiveRevision,
    'savedAt': DateTime.now().toUtc().toIso8601String(),
    'script': document.script,
    'pages': [
      for (final page in document.pages)
        {
          'pageId': page.id,
          'approved': page.approved,
          'captions': [
            for (final element in page.elements)
              {
                'speaker': element.placement.caption.speaker,
                'text': element.placement.caption.text,
                'bubbleId': element.placement.caption.bubbleId,
              },
          ],
          'placements': [
            for (final element in page.elements)
              _encodePlacement(element.placement),
          ],
          'placedImages': [
            for (final image in page.images)
              _encodePlacedImage(image, includeBytes: false),
          ],
        },
    ],
  };
  return Uint8List.fromList(utf8.encode(jsonEncode(json)));
}

Uint8List _encodeProjectDocument(
  List<ImagePage> pages,
  String script, {
  required Map<String, Uint8List> fonts,
  required String format,
  required bool includeImages,
  bool includePlacedImageBytes = true,
  Map<String, String> fontAssetReferences = const {},
  int? revision,
  Map<String, CustomBubbleStyle>? embeddedBubbleStylesOverride,
  Map<String, CustomTailStyle>? embeddedTailStylesOverride,
}) {
  _validateRevision(revision);
  final embeddedCustomStyles = <String, CustomBubbleStyle>{};
  final embeddedCustomTails = <String, CustomTailStyle>{};
  for (final page in pages) {
    for (final bubble in page.placements) {
      final styleId = bubble.customBubbleStyleId;
      if (styleId != null &&
          styleId.isNotEmpty &&
          !embeddedCustomStyles.containsKey(styleId)) {
        final style = embeddedBubbleStylesOverride?[styleId] ??
            CustomBubbleLibrary.instance.styleFor(styleId);
        if (style != null) {
          embeddedCustomStyles[styleId] = style;
          final comboTailId = style.defaultCustomTailStyleId;
          if (style.supportsTail &&
              style.resolvedDefaultTailStyle == TailStyle.custom &&
              comboTailId != null &&
              comboTailId.isNotEmpty &&
              !embeddedCustomTails.containsKey(comboTailId)) {
            final comboTail = embeddedTailStylesOverride?[comboTailId] ??
                CustomTailLibrary.instance.styleFor(comboTailId);
            if (comboTail != null) embeddedCustomTails[comboTailId] = comboTail;
          }
        }
      }
      final tailId = bubble.customTailStyleId;
      if (tailId != null &&
          tailId.isNotEmpty &&
          !embeddedCustomTails.containsKey(tailId)) {
        final tail = embeddedTailStylesOverride?[tailId] ??
            CustomTailLibrary.instance.styleFor(tailId);
        if (tail != null) embeddedCustomTails[tailId] = tail;
      }
    }
  }
  final json = <String, Object?>{
    'format': format,
    'schemaVersion': 3,
    if (pages.isEmpty) 'allowEmptyPages': true,
    if (revision != null) 'revision': revision,
    'savedAt': DateTime.now().toUtc().toIso8601String(),
    'script': script,
    if (embeddedCustomStyles.isNotEmpty)
      'customBubbleStyles': [
        for (final style in embeddedCustomStyles.values) style.toJson(),
      ],
    if (embeddedCustomTails.isNotEmpty)
      'customTailStyles': [
        for (final tail in embeddedCustomTails.values) tail.toJson(),
      ],
    'fonts': {
      for (final entry in fonts.entries)
        if (!fontAssetReferences.containsKey(entry.key))
          entry.key: base64Encode(entry.value),
    },
    if (fontAssetReferences.isNotEmpty) 'fontAssets': fontAssetReferences,
    'fontMetadata': {
      for (final entry in fonts.entries)
        entry.key: {
          'id': FontLibrary.instance.recordFor(entry.key)?.id ??
              fontAssetIdForBytes(entry.value),
          'displayName':
              FontLibrary.instance.recordFor(entry.key)?.displayName ??
                  entry.key,
          'runtimeFamily': entry.key,
        },
      for (final entry in fontAssetReferences.entries)
        if (!fonts.containsKey(entry.key))
          entry.key: _referencedFontMetadata(entry.key),
    },
    'pages': [
      for (final page in pages)
        _encodePage(
          page,
          includeImage: includeImages,
          includePlacedImageBytes: includePlacedImageBytes,
        ),
    ],
  };
  return Uint8List.fromList(utf8.encode(jsonEncode(json)));
}

Uint8List encodeProjectEdits(List<ImagePage> pages, String script,
    {int? revision}) {
  _validateRevision(revision);
  final json = <String, Object?>{
    'format': 'bubble-caption-studio-edits',
    // Version 2 makes an intentionally empty page authoritative. Version 1
    // did not record that intent, so an old/stale empty edit page must never
    // erase bubbles that are still present in the project manifest.
    'schemaVersion': 3,
    if (revision != null) 'revision': revision,
    'savedAt': DateTime.now().toUtc().toIso8601String(),
    'script': script,
    'pages': [for (final page in pages) _encodeEditablePage(page)],
  };
  return Uint8List.fromList(utf8.encode(jsonEncode(json)));
}

Map<String, Object?> _encodeEditablePage(ImagePage page) => {
      'pageId': page.pageId,
      'approved': page.approved,
      'captions': [
        for (final caption in page.captions)
          {
            'speaker': caption.speaker,
            'text': caption.text,
            'bubbleId': caption.bubbleId,
          },
      ],
      'placements': [
        for (final bubble in page.placements) _encodePlacement(bubble),
      ],
      'placedImages': [
        for (final image in page.placedImages)
          _encodePlacedImage(image, includeBytes: false),
      ],
    };

Map<String, Object?> _encodePlacedImage(
  PlacedImage image, {
  bool includeBytes = true,
}) =>
    {
      'id': image.id,
      'name': image.name,
      if (includeBytes) 'bytes': base64Encode(image.bytes),
      'x': image.x,
      'y': image.y,
      'width': image.width,
      'height': image.height,
      'rotation': image.rotation,
      'opacity': image.opacity,
      'fit': image.fit.name,
      'cropX': image.cropX,
      'cropY': image.cropY,
      'layer': image.layer.name,
      if (image.bubbleId != null) 'bubbleId': image.bubbleId,
    };

Map<String, Object?> _encodePlacement(BubblePlacement bubble) => {
      'x': bubble.x,
      'y': bubble.y,
      'width': bubble.width,
      'height': bubble.height,
      'shape': bubble.shape.name,
      'tailX': bubble.tailX,
      'tailY': bubble.tailY,
      'tailDirection': bubble.tailDirection.name,
      'tailStyle': bubble.tailStyle.name,
      if (bubble.customTailStyleId != null)
        'customTailStyleId': bubble.customTailStyleId,
      'tailLength': bubble.tailLength,
      if (bubble.hasCustomTailTip) 'tailTipOffsetX': bubble.tailTipOffsetX,
      if (bubble.hasCustomTailTip) 'tailTipOffsetY': bubble.tailTipOffsetY,
      if (bubble.tailBaseAngle != null) 'tailBaseAngle': bubble.tailBaseAngle,
      if (bubble.tailBend.abs() > 0.0001) 'tailBend': bubble.tailBend,
      if ((bubble.tailWidth - TextStyleLimits.defaultTailWidth).abs() > 0.0001)
        'tailWidth': bubble.tailWidth,
      if (bubble.hasExplicitTailLength) 'hasExplicitTailLength': true,
      if (bubble.hasExplicitTailBend) 'hasExplicitTailBend': true,
      if (bubble.hasExplicitTailWidth) 'hasExplicitTailWidth': true,
      if (bubble.customBubbleStyleId != null)
        'customBubbleStyleId': bubble.customBubbleStyleId,
      'fontSize': bubble.fontSize,
      'textSizeMode': bubble.textSizeMode.name,
      'textStrokeWidth': bubble.textStrokeWidth,
      'textStrokeColorValue': bubble.textStrokeColorValue,
      'letterSpacing': bubble.letterSpacing,
      'textAlign': bubble.textAlign.name,
      if (bubble.fontAssetId != null) 'fontAssetId': bubble.fontAssetId,
      if (bubble.fontDisplayName != null)
        'fontDisplayName': bubble.fontDisplayName,
      if (bubble.styleId != null) 'styleId': bubble.styleId,
      'lineHeight': bubble.lineHeight,
      'strokeWidth': bubble.strokeWidth,
      'fillOpacity': bubble.fillOpacity,
      'fontFamily': bubble.fontFamily,
      'fontColorValue': bubble.fontColorValue,
    };

Map<String, Object?> _encodePage(
  ImagePage page, {
  bool includeImage = true,
  bool includePlacedImageBytes = true,
}) =>
    {
      'pageId': page.pageId,
      'orderRank': page.orderRank,
      'name': page.name,
      'originalWidth': page.originalWidth,
      'originalHeight': page.originalHeight,
      if (includeImage) 'sourceImage': base64Encode(page.bytes),
      'approved': page.approved,
      'captions': [
        for (final caption in page.captions)
          {
            'speaker': caption.speaker,
            'text': caption.text,
            'bubbleId': caption.bubbleId,
          },
      ],
      'placements': [
        for (final bubble in page.placements) _encodePlacement(bubble),
      ],
      'placedImages': [
        for (final image in page.placedImages)
          _encodePlacedImage(image, includeBytes: includePlacedImageBytes),
      ],
    };

class ProjectEditApplyResult {
  const ProjectEditApplyResult({
    required this.script,
    required this.preservedManifestPages,
    this.ignoredStaleEdits = false,
    this.revision,
    this.unpersistedPlacedImageIds = const {},
  });

  final String script;
  final int preservedManifestPages;
  final bool ignoredStaleEdits;
  final int? revision;

  /// F08: Placed image IDs decoded from inline edit-layer base64 bytes that may
  /// not yet exist as separate `.bin` assets on disk.
  final Set<String> unpersistedPlacedImageIds;

  bool get recoveredLegacyData => preservedManifestPages > 0;
}

Future<ProjectEditApplyResult> applyProjectEdits(
  Uint8List bytes,
  List<ImagePage> pages, {
  Map<String, String> fontAliases = const {},
  int? projectRevision,
  Future<Uint8List> Function(String assetId)? loadPlacedImage,
  Map<String, String> placedImageIdRemap = const {},
  Map<String, Map<String, String>> placedImageIdRemapByPage = const {},
  Set<String> ambiguousPlacedImageIds = const {},
  Map<String, String> pageIdRemap = const {},
}) async {
  final root = jsonDecode(utf8.decode(bytes));
  final schemaVersion = root is Map<String, dynamic>
      ? (root['schemaVersion'] as num?)?.toInt()
      : null;
  if (root is! Map<String, dynamic> ||
      root['format'] != 'bubble-caption-studio-edits' ||
      (schemaVersion != 1 && schemaVersion != 2 && schemaVersion != 3)) {
    throw const FormatException('Unsupported project edit data');
  }
  final editRevision = _decodeRevision(root);
  if (projectRevision != null &&
      (editRevision == null || editRevision < projectRevision)) {
    return ProjectEditApplyResult(
      script: buildBcsScript(pages),
      preservedManifestPages: 0,
      ignoredStaleEdits: true,
      revision: projectRevision,
    );
  }
  final byId = {for (final page in pages) page.pageId: page};
  // R3-H03: Index already-decoded manifest images across all pages so cross-page
  // moves of remapped/unpersisted assets can reuse decoded bytes before disk I/O.
  final allExistingImagesById = <String, PlacedImage>{};
  for (final page in pages) {
    for (final img in page.placedImages) {
      if (img.id.trim().isNotEmpty) {
        allExistingImagesById.putIfAbsent(img.id, () => img);
      }
    }
  }
  final seenEditPageIds = <String>{};
  final unpersistedPlacedImageIds = <String>{};
  var preservedManifestPages = 0;
  final staged = <({
    ImagePage page,
    List<CaptionLine> captions,
    List<BubblePlacement> placements,
    bool approved,
    List<PlacedImage>? placedImages,
  })>[];
  final newlyDecodedImages = <ui.Image>[];
  try {
    final rawPages = root['pages'];
    if (rawPages != null && rawPages is! List) {
      throw const FormatException('编辑层 pages 字段格式无效');
    }

    // Pass 0: Validate page records, captions/placements, and gather raw placedImages.
    final parsedPages = <({
      ImagePage page,
      String pageId,
      String rawPageId,
      List<CaptionLine> captions,
      List<BubblePlacement> placements,
      bool approved,
      List<Map<String, dynamic>>? rawPlacedItems,
    })>[];
    final editedPlacedImagePageIds = <String>{};
    for (final raw in (rawPages as List? ?? const [])) {
      if (raw is! Map<String, dynamic>) {
        throw const FormatException('编辑层包含无效页面记录');
      }
      final rawPageId = raw['pageId']?.toString() ?? '';
      if (rawPageId.isEmpty) {
        throw const FormatException('编辑层页面缺少 pageId');
      }
      final pageId = pageIdRemap[rawPageId] ?? rawPageId;
      if (!seenEditPageIds.add(pageId)) {
        throw FormatException('编辑层包含重复页面记录：$pageId');
      }
      final page = byId[pageId];
      if (page == null) continue;
      final rawCaptions = raw['captions'];
      final rawPlacements = raw['placements'];
      if (rawCaptions is! List || rawPlacements is! List) {
        throw FormatException('编辑层页面 $pageId 缺少必需的字幕或布局列表');
      }
      final captions = [
        for (final item in rawCaptions.whereType<Map<String, dynamic>>())
          CaptionLine(
            speaker: item['speaker']?.toString() ?? '',
            text: item['text']?.toString() ?? '',
            bubbleId: item['bubbleId']?.toString() ?? '',
          ),
      ];
      if (captions.length != rawCaptions.length ||
          captions.length != rawPlacements.length) {
        throw FormatException('编辑层页面 $pageId 的字幕与布局数量不一致');
      }
      if (schemaVersion == 1 && captions.isEmpty && page.captions.isNotEmpty) {
        preservedManifestPages++;
        continue;
      }
      final placements = <BubblePlacement>[];
      for (var i = 0; i < captions.length; i++) {
        final item = rawPlacements[i];
        if (item is! Map<String, dynamic>) {
          throw FormatException('编辑层页面 $pageId 包含无效布局项');
        }
        placements
            .add(_decodePlacement(item, captions[i], fontAliases: fontAliases));
      }
      List<Map<String, dynamic>>? rawPlacedItems;
      if (raw.containsKey('placedImages')) {
        final rawPlacedList = raw['placedImages'];
        if (rawPlacedList is! List) {
          throw FormatException('编辑层页面 $pageId 的贴图列表格式无效');
        }
        rawPlacedItems = <Map<String, dynamic>>[];
        for (final rawItem in rawPlacedList) {
          // R09: Never silently skip null/malformed sticker entries.
          if (rawItem is! Map<String, dynamic>) {
            throw FormatException('编辑层页面 $pageId 包含损坏的贴图项');
          }
          final rawId = rawItem['id']?.toString() ?? '';
          if (rawId.trim().isEmpty) {
            throw FormatException('编辑层页面 $pageId 包含缺少有效 ID 的贴图');
          }
          rawPlacedItems.add(rawItem);
        }
        editedPlacedImagePageIds.add(pageId);
      }
      parsedPages.add((
        page: page,
        pageId: pageId,
        rawPageId: rawPageId,
        captions: captions,
        placements: placements,
        approved: raw['approved'] == true,
        rawPlacedItems: rawPlacedItems,
      ));
    }

    // R3-M03 Two-pass asset resolution:
    // Pass 1: Index untouched manifest pages AND resolve all non-inline (external)
    // edit-layer sticker references FIRST so traversal order never causes a
    // spurious storage-key collision with inline base64 assets.
    final fixedBytesByStorageKey = <String, Uint8List>{};
    final fixedRawIdByStorageKey = <String, String>{};
    for (final page in pages) {
      if (editedPlacedImagePageIds.contains(page.pageId)) continue;
      for (final img in page.placedImages) {
        final key = normalizeAssetStorageKey(img.id);
        if (key == null) continue;
        fixedBytesByStorageKey.putIfAbsent(key, () => img.bytes);
        fixedRawIdByStorageKey.putIfAbsent(key, () => img.id);
      }
    }

    final pageDecodedSlots = <String, List<PlacedImage?>>{};
    final pageSeenImageIds = <String, Set<String>>{};
    final pagePreviousImages = <String, Map<String, PlacedImage>>{};

    String resolveMappedId(String pageId, String rawPageId, String rawId) {
      final pageMap = placedImageIdRemapByPage[pageId] ??
          placedImageIdRemapByPage[rawPageId];
      return pageMap?[rawId] ?? placedImageIdRemap[rawId] ?? rawId;
    }

    for (final entry in parsedPages) {
      final rawItems = entry.rawPlacedItems;
      if (rawItems == null) continue;
      final slots = List<PlacedImage?>.filled(rawItems.length, null);
      pageDecodedSlots[entry.pageId] = slots;
      final seenImageIds = <String>{};
      pageSeenImageIds[entry.pageId] = seenImageIds;
      final previousImages = {
        for (final image in entry.page.placedImages)
          if (image.id.trim().isNotEmpty) image.id: image,
      };
      pagePreviousImages[entry.pageId] = previousImages;

      for (var i = 0; i < rawItems.length; i++) {
        final item = rawItems[i];
        if (item.containsKey('bytes')) continue;
        final rawId = item['id']!.toString();
        final mappedId = resolveMappedId(entry.pageId, entry.rawPageId, rawId);
        final storageKey = normalizeAssetStorageKey(mappedId);
        if (storageKey == null || isReservedHistoryStorageKey(storageKey)) {
          throw FormatException('编辑层页面 ${entry.pageId} 包含非法或保留贴图 ID：$rawId');
        }
        if (!seenImageIds.add(mappedId)) {
          throw FormatException('编辑层页面 ${entry.pageId} 包含重复贴图 ID：$rawId');
        }
        final prev = previousImages[mappedId] ?? previousImages[rawId];
        final pageHadRemap = (placedImageIdRemapByPage[entry.pageId] ??
                placedImageIdRemapByPage[entry.rawPageId])
            ?.containsKey(rawId) ==
            true;
        // R4-M04: Reject ambiguous cross-page external references when rawId
        // maps to conflicting pixels across earlier pages and this target page
        // had neither a per-page remap nor an existing local sticker.
        if (prev == null &&
            !pageHadRemap &&
            ambiguousPlacedImageIds.contains(rawId)) {
          throw FormatException(
            '编辑层页面 ${entry.pageId} 跨页引用了存在多图歧义的贴图 ID：$rawId，无法安全确定像素来源',
          );
        }
        ui.Image? tempDecoded;
        try {
          PlacedImage? source = prev;
          if (source == null) {
            final crossPageExisting = allExistingImagesById[mappedId];
            if (crossPageExisting != null) {
              tempDecoded = crossPageExisting.image.clone();
              source = crossPageExisting.copyWith(
                id: mappedId,
                image: tempDecoded,
              );
            } else if (loadPlacedImage != null) {
              final assetBytes = await loadPlacedImage(mappedId);
              tempDecoded = await decodeOriginalImage(assetBytes);
              source = PlacedImage(
                id: mappedId,
                name: item['name']?.toString() ?? '图片元素',
                bytes: assetBytes,
                image: tempDecoded,
                x: 0,
                y: 0,
                width: 1,
                height: 1,
              );
            }
          }
          final decoded = await _decodePlacedImage(
            item,
            source: source,
            idOverride: mappedId,
          );
          final decodedKey = normalizeAssetStorageKey(decoded.id);
          if (decodedKey != null) {
            fixedBytesByStorageKey.putIfAbsent(decodedKey, () => decoded.bytes);
            fixedRawIdByStorageKey.putIfAbsent(decodedKey, () => decoded.id);
          }
          if (mappedId != rawId ||
              placedImageIdRemap.containsKey(rawId) ||
              (placedImageIdRemapByPage[entry.pageId] ??
                      placedImageIdRemapByPage[entry.rawPageId])
                  ?.containsKey(rawId) ==
                  true) {
            unpersistedPlacedImageIds.add(decoded.id);
          }
          if (prev == null || !identical(decoded.image, prev.image)) {
            newlyDecodedImages.add(decoded.image);
          }
          slots[i] = decoded;
          tempDecoded = null;
        } catch (_) {
          tempDecoded?.dispose();
          rethrow;
        }
      }
    }

    // Pass 2: Process all inline `'bytes'` items against Pass-1 fixed assets,
    // prior inline assets, and unconditional disk bytes verification.
    final inlineBytesByStorageKey = <String, Uint8List>{};
    final inlineRawIdByStorageKey = <String, String>{};
    final diskBytesCache = <String, Uint8List?>{};

    for (final entry in parsedPages) {
      final rawItems = entry.rawPlacedItems;
      if (rawItems == null) {
        staged.add((
          page: entry.page,
          captions: entry.captions,
          placements: entry.placements,
          approved: entry.approved,
          placedImages: null,
        ));
        continue;
      }
      final slots = pageDecodedSlots[entry.pageId]!;
      final seenImageIds = pageSeenImageIds[entry.pageId]!;
      final previousImages = pagePreviousImages[entry.pageId]!;
      for (var i = 0; i < rawItems.length; i++) {
        final item = rawItems[i];
        if (!item.containsKey('bytes')) continue;
        final rawId = item['id']!.toString();
        final mappedId = resolveMappedId(entry.pageId, entry.rawPageId, rawId);
        final storageKey = normalizeAssetStorageKey(mappedId);
        if (storageKey == null || isReservedHistoryStorageKey(storageKey)) {
          throw FormatException('编辑层页面 ${entry.pageId} 包含非法或保留贴图 ID：$rawId');
        }
        if (!seenImageIds.add(mappedId)) {
          throw FormatException('编辑层页面 ${entry.pageId} 包含重复贴图 ID：$rawId');
        }
        final prev = previousImages[mappedId] ?? previousImages[rawId];
        final inlineBytes = base64Decode(item['bytes']!.toString());
        final fixedBytes = fixedBytesByStorageKey[storageKey];
        final fixedRawId = fixedRawIdByStorageKey[storageKey];
        final priorInlineBytes = inlineBytesByStorageKey[storageKey];
        final priorInlineRawId = inlineRawIdByStorageKey[storageKey];
        var contentDiffersFromExisting =
            (prev != null && !_sameByteList(prev.bytes, inlineBytes)) ||
                (fixedRawId != null && fixedRawId != mappedId) ||
                (fixedBytes != null && !_sameByteList(fixedBytes, inlineBytes)) ||
                (priorInlineRawId != null && priorInlineRawId != mappedId) ||
                (priorInlineBytes != null &&
                    !_sameByteList(priorInlineBytes, inlineBytes));
        // R3-M03 & R4-L02: Always check disk bytes when `loadPlacedImage != null`
        // unconditionally (even when memory already sees a conflict) so real
        // non-missing disk I/O errors are never hidden by an early short-circuit.
        if (loadPlacedImage != null) {
          Uint8List? existingDiskBytes;
          if (diskBytesCache.containsKey(storageKey)) {
            existingDiskBytes = diskBytesCache[storageKey];
          } else {
            try {
              existingDiskBytes = await loadPlacedImage(mappedId);
              diskBytesCache[storageKey] = existingDiskBytes;
            } catch (error) {
              if (_isMissingAssetError(error)) {
                diskBytesCache[storageKey] = null;
              } else {
                rethrow;
              }
            }
          }
          if (existingDiskBytes != null &&
              !_sameByteList(existingDiskBytes, inlineBytes)) {
            contentDiffersFromExisting = true;
          }
        }
        var resolvedId = mappedId;
        if (contentDiffersFromExisting) {
          resolvedId = newPlacedImageId();
          seenImageIds.add(resolvedId);
        }
        final decoded = await _decodePlacedImage(
          item,
          source: prev,
          idOverride: resolvedId,
        );
        final decodedKey = normalizeAssetStorageKey(decoded.id);
        if (decodedKey != null) {
          inlineBytesByStorageKey.putIfAbsent(decodedKey, () => decoded.bytes);
          inlineRawIdByStorageKey.putIfAbsent(decodedKey, () => decoded.id);
        }
        unpersistedPlacedImageIds.add(decoded.id);
        if (prev == null || !identical(decoded.image, prev.image)) {
          newlyDecodedImages.add(decoded.image);
        }
        slots[i] = decoded;
      }
      staged.add((
        page: entry.page,
        captions: entry.captions,
        placements: entry.placements,
        approved: entry.approved,
        placedImages: [for (final s in slots) s!],
      ));
    }
    // R08 & F09: Verify cross-page storage-key uniqueness & byte consistency
    // across the full merged page set (staged overrides + untouched manifest pages).
    final stagedImagesByPageId = <String, List<PlacedImage>>{
      for (final entry in staged)
        if (entry.placedImages != null) entry.page.pageId: entry.placedImages!,
    };
    final seenBytesByStorageKey = <String, Uint8List>{};
    final seenRawIdByStorageKey = <String, String>{};
    for (final page in pages) {
      final finalImages =
          stagedImagesByPageId[page.pageId] ?? page.placedImages;
      for (final image in finalImages) {
        final storageKey = normalizeAssetStorageKey(image.id);
        if (storageKey == null || isReservedHistoryStorageKey(storageKey)) {
          throw FormatException(
            '编辑层合并后页面 ${page.pageId} 包含非法或保留贴图 ID：${image.id}',
          );
        }
        final prevRawId = seenRawIdByStorageKey[storageKey];
        if (prevRawId != null && prevRawId != image.id) {
          throw FormatException(
            '编辑层贴图 ${image.id} 与 $prevRawId 映射到相同存储键 $storageKey',
          );
        }
        final prevBytes = seenBytesByStorageKey[storageKey];
        if (prevBytes != null && !_sameByteList(prevBytes, image.bytes)) {
          throw FormatException(
            '编辑层页面 ${page.pageId} 的贴图 ${image.id} 与其他页面素材键冲突且内容不一致',
          );
        }
        seenRawIdByStorageKey[storageKey] = image.id;
        seenBytesByStorageKey[storageKey] = image.bytes;
      }
    }
  } catch (_) {
    for (final img in newlyDecodedImages) {
      img.dispose();
    }
    rethrow;
  }
  final obsoleteImages = <ui.Image>[];
  final retainedImages = <ui.Image>{};
  for (final entry in staged) {
    final page = entry.page;
    page
      ..captions = entry.captions
      ..placements = entry.placements
      ..approved = entry.approved;
    final nextImages = entry.placedImages;
    if (nextImages != null) {
      for (final item in nextImages) {
        retainedImages.add(item.image);
      }
      for (final image in page.placedImages) {
        obsoleteImages.add(image.image);
      }
      page.placedImages = nextImages;
    } else {
      for (final image in page.placedImages) {
        retainedImages.add(image.image);
      }
    }
  }
  for (final page in pages) {
    for (final image in page.placedImages) {
      retainedImages.add(image.image);
    }
  }
  final disposed = <ui.Image>{};
  for (final img in obsoleteImages) {
    if (!retainedImages.contains(img) && disposed.add(img)) {
      img.dispose();
    }
  }
  return ProjectEditApplyResult(
    script: root['script']?.toString() ?? '',
    preservedManifestPages: preservedManifestPages,
    revision: editRevision,
    unpersistedPlacedImageIds:
        Set<String>.unmodifiable(unpersistedPlacedImageIds),
  );
}

Future<PlacedImage> _decodePlacedImage(
  Map<String, dynamic> item, {
  PlacedImage? source,
  String? idOverride,
}) async {
  final encodedBytes = item['bytes']?.toString();
  final bytes =
      encodedBytes == null ? source?.bytes : base64Decode(encodedBytes);
  final raster = encodedBytes == null ? source?.image : null;
  if (bytes == null || raster == null && bytes.isEmpty) {
    throw const FormatException('图片元素缺少数据');
  }
  return PlacedImage(
    id: idOverride ?? item['id']?.toString() ?? newPlacedImageId(),
    name: item['name']?.toString() ?? '图片元素',
    bytes: bytes,
    image: raster ?? await decodeOriginalImage(bytes),
    x: _number(item, 'x'),
    y: _number(item, 'y'),
    width: _number(item, 'width', 160),
    height: _number(item, 'height', 160),
    rotation: _number(item, 'rotation'),
    opacity: _number(item, 'opacity', 1).clamp(0, 1),
    fit: _enumValue(
      PlacedImageFit.values,
      item['fit'],
      PlacedImageFit.contain,
    ),
    cropX: _number(item, 'cropX', .5).clamp(0, 1),
    cropY: _number(item, 'cropY', .5).clamp(0, 1),
    layer: _enumValue(
      PlacedImageLayer.values,
      item['layer'],
      PlacedImageLayer.aboveBubbles,
    ),
    bubbleId: item['bubbleId']?.toString(),
  );
}

String? _nonEmptyCodecString(Object? value) {
  final text = value?.toString().trim();
  return (text == null || text.isEmpty) ? null : text;
}

BubblePlacement _decodePlacement(
  Map<String, dynamic> item,
  CaptionLine caption, {
  Map<String, String> fontAliases = const {},
}) {
  final storedFamily =
      normalizeBubbleFontFamily(item['fontFamily']?.toString());
  final assetId = _nonEmptyCodecString(item['fontAssetId']);
  final record = FontLibrary.instance.recordFor(assetId ?? storedFamily);
  final family =
      fontAliases[storedFamily] ?? record?.runtimeFamily ?? storedFamily;
  return BubblePlacement(
    caption: caption,
    x: _number(item, 'x'),
    y: _number(item, 'y'),
    width: _number(item, 'width'),
    height: _number(item, 'height'),
    shape: _enumValue(BubbleShape.values, item['shape'], BubbleShape.ellipse),
    tailX: .5,
    tailY: _number(item, 'tailY', 1.15),
    tailDirection: _decodeTailDirection(item['tailDirection']),
    tailStyle: _enumValue(TailStyle.values, item['tailStyle'], TailStyle.auto),
    customTailStyleId: _nonEmptyCodecString(item['customTailStyleId']),
    tailLength: _number(
      item,
      'tailLength',
      TextStyleLimits.defaultTailLength,
    ).clamp(TextStyleLimits.minTailLength, TextStyleLimits.maxTailLength),
    tailTipOffsetX: item['tailTipOffsetX'] is num &&
            (item['tailTipOffsetX'] as num).toDouble().isFinite
        ? (item['tailTipOffsetX'] as num).toDouble().clamp(
              -TextStyleLimits.maxTailTipOffset,
              TextStyleLimits.maxTailTipOffset,
            )
        : null,
    tailTipOffsetY: item['tailTipOffsetY'] is num &&
            (item['tailTipOffsetY'] as num).toDouble().isFinite
        ? (item['tailTipOffsetY'] as num).toDouble().clamp(
              -TextStyleLimits.maxTailTipOffset,
              TextStyleLimits.maxTailTipOffset,
            )
        : null,
    tailBaseAngle: item['tailBaseAngle'] is num &&
            (item['tailBaseAngle'] as num).toDouble().isFinite
        ? (item['tailBaseAngle'] as num).toDouble()
        : null,
    tailBend: _number(
      item,
      'tailBend',
      TextStyleLimits.defaultTailBend,
    ).clamp(TextStyleLimits.minTailBend, TextStyleLimits.maxTailBend),
    tailWidth: _number(
      item,
      'tailWidth',
      TextStyleLimits.defaultTailWidth,
    ).clamp(TextStyleLimits.minTailWidth, TextStyleLimits.maxTailWidth),
    hasExplicitTailLength: item['hasExplicitTailLength'] == true,
    hasExplicitTailBend: item['hasExplicitTailBend'] == true,
    hasExplicitTailWidth: item['hasExplicitTailWidth'] == true,
    customBubbleStyleId: _nonEmptyCodecString(item['customBubbleStyleId']),
    fontSize: _number(item, 'fontSize', TextStyleLimits.maxFontSize),
    textSizeMode:
        _enumValue(TextSizeMode.values, item['textSizeMode'], TextSizeMode.fit),
    textStrokeWidth: _number(item, 'textStrokeWidth'),
    textStrokeColorValue:
        (item['textStrokeColorValue'] as num?)?.toInt() ?? 0xff000000,
    letterSpacing: _number(item, 'letterSpacing'),
    textAlign: _decodeTextAlign(item['textAlign']),
    fontAssetId: assetId ?? FontLibrary.instance.recordFor(family)?.id,
    fontDisplayName: _nonEmptyCodecString(item['fontDisplayName']) ??
        FontLibrary.instance.recordFor(family)?.displayName,
    styleId: _nonEmptyCodecString(item['styleId']),
    lineHeight: _number(item, 'lineHeight', 1.25),
    strokeWidth: _number(item, 'strokeWidth', 3),
    fillOpacity: _number(item, 'fillOpacity', 1).clamp(0, 1),
    fontFamily: family,
    fontColorValue: (item['fontColorValue'] as num?)?.toInt() ?? 0xff141518,
  );
}

Future<ProjectData> decodeProject(
  Uint8List bytes, {
  bool registerEmbedded = true,
}) async {
  final root = jsonDecode(utf8.decode(bytes));
  if (root is! Map<String, dynamic> ||
      root['format'] != 'bubble-caption-studio' ||
      (root['schemaVersion'] != 1 &&
          root['schemaVersion'] != 2 &&
          root['schemaVersion'] != 3)) {
    throw const FormatException('不是受支持的气泡字幕工程文件');
  }
  return _decodeProjectRoot(root, registerEmbedded: registerEmbedded);
}

Future<ProjectData> decodeProjectManifest(
  Uint8List bytes,
  Future<Uint8List> Function(String pageId) loadImage, [
  Future<Uint8List> Function(String assetId)? loadPlacedImage,
  bool registerEmbedded = true,
]) async {
  final root = jsonDecode(utf8.decode(bytes));
  if (root is! Map<String, dynamic> ||
      root['format'] != 'bubble-caption-studio-manifest' ||
      (root['schemaVersion'] != 2 && root['schemaVersion'] != 3)) {
    throw const FormatException('不是受支持的增量工程清单');
  }
  return _decodeProjectRoot(
    root,
    loadImage: loadImage,
    loadPlacedImage: loadPlacedImage,
    registerEmbedded: registerEmbedded,
  );
}

Future<ProjectData> _decodeProjectRoot(
  Map<String, dynamic> root, {
  Future<Uint8List> Function(String pageId)? loadImage,
  Future<Uint8List> Function(String assetId)? loadPlacedImage,
  bool registerEmbedded = true,
}) async {
  final revision = _decodeRevision(root);
  final rawPages = root['pages'];
  if (rawPages is! List ||
      (rawPages.isEmpty && root['allowEmptyPages'] != true)) {
    throw const FormatException('工程中没有图片页面');
  }
  final pages = <ImagePage>[];
  final embeddedCustomStyles = <CustomBubbleStyle>[];
  final rawCustomStyles = root['customBubbleStyles'];
  if (rawCustomStyles is List) {
    for (final item in rawCustomStyles.whereType<Map<String, dynamic>>()) {
      try {
        embeddedCustomStyles.add(CustomBubbleStyle.fromJson(item));
      } catch (_) {
        // Damaged optional custom bubble metadata must not block loading.
      }
    }
  }
  final embeddedCustomTails = <CustomTailStyle>[];
  final rawCustomTails = root['customTailStyles'];
  if (rawCustomTails is List) {
    for (final item in rawCustomTails.whereType<Map<String, dynamic>>()) {
      try {
        embeddedCustomTails.add(CustomTailStyle.fromJson(item));
      } catch (_) {
        // Damaged optional custom tail metadata must not block loading.
      }
    }
  }
  final previewDimension = previewDimensionForPageCount(rawPages.length);
  final fonts = <String, Uint8List>{};
  final fontWarnings = <String>[];
  final fontAliases = <String, String>{};
  final fontMetadata = root['fontMetadata'] is Map<String, dynamic>
      ? root['fontMetadata'] as Map<String, dynamic>
      : const <String, dynamic>{};
  final fontPayloads = <String, Uint8List>{};
  final fontAssetReferences = <String, String>{};
  final rawFonts = root['fonts'];
  if (rawFonts is Map<String, dynamic>) {
    for (final entry in rawFonts.entries) {
      try {
        fontPayloads[entry.key] = base64Decode(entry.value.toString());
      } catch (error) {
        fontWarnings.add('字体“${entry.key}”数据损坏：$error');
      }
    }
  }
  final externalFonts = root['fontAssets'];
  if (externalFonts is Map<String, dynamic>) {
    for (final entry in externalFonts.entries) {
      fontAssetReferences[entry.key] = entry.value.toString();
      try {
        if (loadPlacedImage == null) {
          throw const FormatException('工程没有字体素材读取器');
        }
        fontPayloads[entry.key] = await loadPlacedImage(entry.value.toString());
      } catch (error) {
        fontWarnings.add('字体素材“${entry.key}”无法读取，使用替代字体：$error');
      }
    }
  }
  for (final entry in fontPayloads.entries) {
    try {
      final fontBytes = entry.value;
      final metadata = fontMetadata[entry.key] is Map<String, dynamic>
          ? fontMetadata[entry.key] as Map<String, dynamic>
          : null;
      final expectedId = metadata?['id']?.toString();
      if (expectedId != null && expectedId != fontAssetIdForBytes(fontBytes)) {
        // Do not promote substituted bytes on the next autosave. The original
        // reference/identity remains available for recovery from storage/backup.
        throw const FormatException('字体素材 SHA256 与工程记录不一致，已拒绝。');
      }
      // Keep original bytes if registration fails, so a repair/retry is
      // possible; failed assets are never marked successfully registered.
      fonts[entry.key] = fontBytes;
      final asset = await FontLibrary.instance.ensureRegisteredAsset(
        fontBytes,
        expectedId: expectedId,
        // A schema2 font key is a loader alias, not the user's font name.
        // Without stored human metadata, inspectFont supplies the real family.
        displayName: metadata?['displayName']?.toString(),
      );
      fonts.remove(entry.key);
      fonts[asset.runtimeFamily] = fontBytes;
      fontAliases[entry.key] = asset.runtimeFamily;
    } catch (error) {
      fontWarnings.add('字体“${entry.key}”无法加载，使用替代字体：$error');
    }
  }
  final seenPageIds = <String>{};
  final seenPageStorageKeys = <String>{};
  final unpersistedPageIds = <String>{};
  final pageIdRemap = <String, String>{};
  final seenPlacedBytesById = <String, Uint8List>{};
  final seenPlacedBytesByStorageKey = <String, Uint8List>{};
  final seenRawIdByStorageKey = <String, String>{};
  final unpersistedPlacedImageIds = <String>{};
  final placedImageIdRemap = <String, String>{};
  final placedImageIdRemapByPage = <String, Map<String, String>>{};
  final remappedByRawIdAndBytes =
      <String, List<({String id, Uint8List bytes})>>{};
  final ambiguousLegacyImageIds = <String>{};
  final conflictingRawImageIds = <String>{};
  final failedPlacedImageWarnings = <String>[];
  try {
    for (final raw in rawPages) {
      if (raw is! Map<String, dynamic>) {
        throw const FormatException('工程页面列表包含无效页面数据');
      }
      final rawPageId = raw['pageId']?.toString();
      if (rawPageId == null || rawPageId.isEmpty) {
        throw const FormatException('工程图片缺少 pageId');
      }
      if (!seenPageIds.add(rawPageId)) {
        throw FormatException('工程中存在重复的图片页 ID：$rawPageId');
      }
      final rawSourceImage = raw['sourceImage'];
      if (loadImage == null && rawSourceImage is! String) {
        throw const FormatException('工程图片缺少源图像数据');
      }
      final imageBytes = loadImage == null
          ? base64Decode(rawSourceImage as String)
          : await loadImage(rawPageId);
      // M04: Remap pages whose normalized filename collides or is invalid so
      // distinct source images (e.g. `p甲` vs `p乙`) never overwrite `p_.bin`.
      final pageStorageKey = normalizeAssetStorageKey(rawPageId);
      String pageId = rawPageId;
      if (pageStorageKey == null ||
          isReservedHistoryStorageKey(pageStorageKey) ||
          !seenPageStorageKeys.add(pageStorageKey)) {
        pageId = newPageId();
        seenPageStorageKeys.add(normalizeAssetStorageKey(pageId)!);
        unpersistedPageIds.add(pageId);
        pageIdRemap[rawPageId] = pageId;
      }
      final preview = await decodeImagePreview(
        imageBytes,
        maxDimension: previewDimension,
      );
      final rawName = raw['name'];
      final pageName = (rawName is String && rawName.isNotEmpty)
          ? rawName
          : '$rawPageId.png';
      final page = ImagePage(
        name: pageName,
        bytes: imageBytes,
        image: preview.image,
        originalWidth: preview.originalWidth,
        originalHeight: preview.originalHeight,
        pageId: pageId,
        orderRank: (raw['orderRank'] as num?)?.toInt() ?? pages.length,
      )..approved = raw['approved'] == true;
      pages.add(page);
      final declaredWidth = (raw['originalWidth'] as num?)?.toInt();
      final declaredHeight = (raw['originalHeight'] as num?)?.toInt();
      if ((declaredWidth != null && declaredWidth != page.originalWidth) ||
          (declaredHeight != null && declaredHeight != page.originalHeight)) {
        throw FormatException('${page.name} 的原图尺寸记录与图片数据不一致');
      }
      final rawCaptions = raw['captions'];
      if (rawCaptions != null && rawCaptions is! List) {
        throw FormatException('${page.name} 的字幕列表格式无效');
      }
      final captionList = rawCaptions as List? ?? const [];
      page.captions = [
        for (final item in captionList)
          if (item is Map<String, dynamic>)
            CaptionLine(
              speaker: item['speaker']?.toString() ?? '',
              text: item['text']?.toString() ?? '',
              bubbleId: item['bubbleId']?.toString() ?? '',
            )
          else
            throw FormatException('${page.name} 的字幕条目格式无效'),
      ];
      final rawPlacements = raw['placements'];
      if (rawPlacements != null && rawPlacements is! List) {
        throw FormatException('${page.name} 的气泡列表格式无效');
      }
      final placementList = rawPlacements as List? ?? const [];
      for (var i = 0;
          i < placementList.length && i < page.captions.length;
          i++) {
        final item = placementList[i];
        if (item is! Map<String, dynamic>) {
          throw FormatException('${page.name} 的气泡条目格式无效');
        }
        page.placements.add(
          _decodePlacement(item, page.captions[i], fontAliases: fontAliases),
        );
      }
      if (page.captions.length != page.placements.length ||
          placementList.length != page.captions.length) {
        throw FormatException('${page.name} 的字幕与气泡数量不一致');
      }
      final seenPageImageIds = <String>{};
      final rawPlacedImages = raw['placedImages'];
      if (rawPlacedImages != null && rawPlacedImages is! List) {
        failedPlacedImageWarnings.add('${page.name} 的贴图列表格式无效');
      }
      for (final rawItem in (rawPlacedImages is List ? rawPlacedImages : const [])) {
        if (rawItem is! Map<String, dynamic>) {
          failedPlacedImageWarnings.add('${page.name} 存在格式损坏的贴图条目');
          continue;
        }
        final item = rawItem;
        ui.Image? tempDecoded;
        try {
          final id = item['id']?.toString() ?? '';
          final assetBytes =
              item.containsKey('bytes') || loadPlacedImage == null
                  ? null
                  : await loadPlacedImage(id);
          PlacedImage? source;
          if (!item.containsKey('bytes') && loadPlacedImage != null) {
            tempDecoded = await decodeOriginalImage(assetBytes!);
            source = PlacedImage(
              id: id,
              name: item['name']?.toString() ?? '图片元素',
              bytes: assetBytes,
              image: tempDecoded,
              x: 0,
              y: 0,
              width: 1,
              height: 1,
            );
          }
          var decodedImage = await _decodePlacedImage(item, source: source);
          // F09 & F10: Normalize the exact raw ID (same as Electron storageName)
          // and isolate reserved history filenames from user assets.
          final rawId = decodedImage.id;
          final hasNonWhitespaceId = rawId.trim().isNotEmpty;
          final storageKey =
              hasNonWhitespaceId ? normalizeAssetStorageKey(rawId) : null;
          final isReservedKey =
              storageKey != null && isReservedHistoryStorageKey(storageKey);
          final prevGlobalBytes =
              hasNonWhitespaceId ? seenPlacedBytesById[rawId] : null;
          final prevStorageBytes = storageKey == null
              ? null
              : seenPlacedBytesByStorageKey[storageKey];
          final prevRawIdForKey =
              storageKey == null ? null : seenRawIdByStorageKey[storageKey];
          final hasStorageAliasCollision =
              prevRawIdForKey != null && prevRawIdForKey != rawId;
          final hasDuplicateInPage =
              !hasNonWhitespaceId || !seenPageImageIds.add(rawId);
          final hasConflictingBytes = (prevGlobalBytes != null &&
                  !_sameByteList(prevGlobalBytes, decodedImage.bytes)) ||
              (prevStorageBytes != null &&
                  !_sameByteList(prevStorageBytes, decodedImage.bytes));
          if (hasNonWhitespaceId && hasConflictingBytes) {
            conflictingRawImageIds.add(rawId);
          }
          final needsRemap = storageKey == null ||
              isReservedKey ||
              hasDuplicateInPage ||
              hasStorageAliasCollision ||
              hasConflictingBytes;
          if (needsRemap) {
            String? reusedId;
            if (hasNonWhitespaceId && !hasDuplicateInPage) {
              final priorRemaps = remappedByRawIdAndBytes[rawId];
              if (priorRemaps != null) {
                for (final candidate in priorRemaps) {
                  if (_sameByteList(candidate.bytes, decodedImage.bytes) &&
                      !seenPageImageIds.contains(candidate.id)) {
                    reusedId = candidate.id;
                    break;
                  }
                }
              }
            }
            final remappedId = reusedId ?? newPlacedImageId();
            seenPageImageIds.add(remappedId);
            decodedImage = decodedImage.copyWith(id: remappedId);
            // R07: Remapped IDs do NOT exist on disk yet; force persistence.
            unpersistedPlacedImageIds.add(remappedId);
            if (hasNonWhitespaceId && !hasDuplicateInPage) {
              if (reusedId == null) {
                remappedByRawIdAndBytes
                    .putIfAbsent(rawId, () => [])
                    .add((id: remappedId, bytes: decodedImage.bytes));
              }
              // R3-H03: Always record exact per-page remap `(pageId, rawId) -> remappedId`
              // so edits on page 2 with same rawId / different bytes or duplicate
              // reserved IDs across pages never cross-wire or get rejected.
              placedImageIdRemapByPage.putIfAbsent(
                pageId,
                () => <String, String>{},
              )[rawId] = remappedId;
              if (rawPageId != pageId) {
                placedImageIdRemapByPage.putIfAbsent(
                  rawPageId,
                  () => <String, String>{},
                )[rawId] = remappedId;
              }
              if ((isReservedKey || storageKey == null) &&
                  !seenPlacedBytesById.containsKey(rawId) &&
                  !ambiguousLegacyImageIds.contains(rawId)) {
                final existingGlobal = placedImageIdRemap[rawId];
                if (existingGlobal == null) {
                  placedImageIdRemap[rawId] = remappedId;
                } else if (existingGlobal != remappedId) {
                  placedImageIdRemap.remove(rawId);
                  ambiguousLegacyImageIds.add(rawId);
                }
              }
            }
          } else {
            // Kept unremapped on this page -> rawId cannot be globally remapped.
            placedImageIdRemap.remove(rawId);
            ambiguousLegacyImageIds.add(rawId);
            if (item.containsKey('bytes')) {
              // Embedded base64 bytes in a manifest may not yet have a split .bin asset.
              unpersistedPlacedImageIds.add(decodedImage.id);
            }
          }
          seenPlacedBytesById[decodedImage.id] = decodedImage.bytes;
          final finalKey = normalizeAssetStorageKey(decodedImage.id);
          if (finalKey != null) {
            seenPlacedBytesByStorageKey[finalKey] = decodedImage.bytes;
            seenRawIdByStorageKey[finalKey] = decodedImage.id;
          }
          page.placedImages.add(decodedImage);
          tempDecoded = null;
        } catch (error) {
          tempDecoded?.dispose();
          // R3-H09: Record failed user sticker load explicitly so workspace
          // blocks destructive auto-overwrite saving of an incomplete project.
          failedPlacedImageWarnings.add(
            '页面 ${page.name} 贴图 ${item['id'] ?? ''} 读取失败：$error',
          );
        }
      }
    }
  } catch (_) {
    for (final page in pages) {
      page.dispose();
    }
    rethrow;
  }
  if (pages.isEmpty && root['allowEmptyPages'] != true) {
    throw const FormatException('工程中没有可读取的页面');
  }
  pages.sort((a, b) => a.orderRank.compareTo(b.orderRank));
  for (var i = 0; i < pages.length; i++) {
    pages[i].orderRank = i;
  }
  // F20: Only publish embedded styles to global libraries AFTER the full
  // project candidate has been decoded and validated.
  if (registerEmbedded && embeddedCustomStyles.isNotEmpty) {
    await CustomBubbleLibrary.instance
        .registerEmbeddedStyles(embeddedCustomStyles);
  }
  if (registerEmbedded && embeddedCustomTails.isNotEmpty) {
    await CustomTailLibrary.instance.registerEmbedded(embeddedCustomTails);
  }
  if (registerEmbedded) {
    final referencedCustomStyleIds = <String>{
      for (final s in embeddedCustomStyles) s.id,
      for (final p in pages)
        for (final b in p.placements)
          if (b.customBubbleStyleId?.isNotEmpty == true) b.customBubbleStyleId!,
    };
    if (referencedCustomStyleIds.isNotEmpty) {
      try {
        await CustomBubbleLibrary.instance.ensureLoaded();
        await CustomBubbleLibrary.instance
            .ensureDecodedIds(referencedCustomStyleIds);
      } catch (_) {
        // Decoding failure falls back to placeholder frame without breaking open.
      }
    }
    final referencedCustomTailIds = <String>{
      for (final t in embeddedCustomTails) t.id,
      for (final p in pages)
        for (final b in p.placements) ...[
          if (b.customTailStyleId?.isNotEmpty == true) b.customTailStyleId!,
          if (b.shape == BubbleShape.custom &&
              b.customBubbleStyleId?.isNotEmpty == true)
            if (CustomBubbleLibrary.instance
                    .styleFor(b.customBubbleStyleId)
                    ?.defaultCustomTailStyleId
                case final tid?)
              if (tid.isNotEmpty) tid,
        ],
    };
    if (referencedCustomTailIds.isNotEmpty) {
      try {
        await CustomTailLibrary.instance
            .ensureDecodedIds(referencedCustomTailIds);
      } catch (_) {
        // Tail image decoding fallback must not break project open.
      }
    }
  }
  return ProjectData(
    pages: pages,
    script: root['script']?.toString() ?? '',
    fonts: fonts,
    fontWarnings: fontWarnings,
    fontAliases: fontAliases,
    fontAssetReferences: fontAssetReferences,
    customBubbleStyles: embeddedCustomStyles,
    customTailStyles: embeddedCustomTails,
    unpersistedPlacedImageIds: Set<String>.unmodifiable(unpersistedPlacedImageIds),
    unpersistedPageIds: Set<String>.unmodifiable(unpersistedPageIds),
    placedImageIdRemap: Map<String, String>.unmodifiable(placedImageIdRemap),
    placedImageIdRemapByPage: Map<String, Map<String, String>>.unmodifiable({
      for (final e in placedImageIdRemapByPage.entries)
        e.key: Map<String, String>.unmodifiable(e.value),
    }),
    ambiguousPlacedImageIds: Set<String>.unmodifiable(conflictingRawImageIds),
    pageIdRemap: Map<String, String>.unmodifiable(pageIdRemap),
    failedPlacedImageWarnings: List<String>.unmodifiable(failedPlacedImageWarnings),
    schemaVersion: (root['schemaVersion'] as num?)?.toInt() ?? 1,
    revision: revision,
  );
}

void _validateRevision(int? revision) {
  if (revision != null && revision < 0) {
    throw ArgumentError.value(
        revision, 'revision', 'Revision cannot be negative');
  }
}

int? _decodeRevision(Map<String, dynamic> root) {
  final revision = root['revision'];
  if (revision == null) return null;
  if (revision is! int || revision < 0) {
    throw const FormatException('工程 revision 必须是非负整数。');
  }
  return revision;
}

Map<String, String> _referencedFontMetadata(String family) {
  final record = FontLibrary.instance.recordFor(family);
  final hash = RegExp(r'^BCS_Font_([0-9a-f]{64})_face0$').firstMatch(family);
  return {
    if (record != null || hash != null)
      'id': record?.id ?? 'sha256:${hash!.group(1)}:face0',
    'displayName': record?.displayName ?? '导入字体',
    'runtimeFamily': family,
  };
}

double _number(Map<String, dynamic> map, String key, [double fallback = 0]) =>
    (map[key] is num && (map[key] as num).isFinite)
        ? (map[key] as num).toDouble()
        : fallback;

ui.TextAlign _decodeTextAlign(Object? value) => switch (value) {
      'left' || 'start' => ui.TextAlign.left,
      'right' || 'end' => ui.TextAlign.right,
      _ => ui.TextAlign.center,
    };

T _enumValue<T extends Enum>(List<T> values, Object? raw, T fallback) {
  for (final value in values) {
    if (value.name == raw) return value;
  }
  return fallback;
}

TailDirection _decodeTailDirection(Object? raw) => switch (raw) {
      'upLeft' => TailDirection.upLeft,
      'upRight' => TailDirection.upRight,
      'downLeft' => TailDirection.downLeft,
      'downRight' => TailDirection.downRight,
      'up' => TailDirection.upRight,
      'down' => TailDirection.downRight,
      'left' => TailDirection.downLeft,
      'right' => TailDirection.downRight,
      _ => TailDirection.downRight,
    };

bool _sameByteList(Uint8List a, Uint8List b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
