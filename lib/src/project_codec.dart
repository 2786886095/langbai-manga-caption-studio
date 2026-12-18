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
  final int schemaVersion;
  final int? revision;
}

/// Captures an immutable snapshot of all custom bubbles and custom tails
/// referenced by [document] BEFORE any async save queue runs or workspace
/// `dispose()` clears global embedded libraries.
({Map<String, CustomBubbleStyle> bubbles, Map<String, CustomTailStyle> tails})
    snapshotReferencedCustomStyles(ProjectDocument document) {
  final bubbles = <String, CustomBubbleStyle>{};
  final tails = <String, CustomTailStyle>{};
  for (final page in document.pages) {
    for (final element in page.elements) {
      final bubble = element.placement;
      final styleId = bubble.customBubbleStyleId;
      if (styleId != null &&
          styleId.isNotEmpty &&
          !bubbles.containsKey(styleId)) {
        final style = CustomBubbleLibrary.instance.styleFor(styleId);
        if (style != null) {
          bubbles[styleId] = style;
          final comboTailId = style.defaultCustomTailStyleId;
          if (style.supportsTail &&
              style.resolvedDefaultTailStyle == TailStyle.custom &&
              comboTailId != null &&
              comboTailId.isNotEmpty &&
              !tails.containsKey(comboTailId)) {
            final comboTail = CustomTailLibrary.instance.styleFor(comboTailId);
            if (comboTail != null) tails[comboTailId] = comboTail;
          }
        }
      }
      final tailId = bubble.customTailStyleId;
      if (tailId != null &&
          tailId.isNotEmpty &&
          !tails.containsKey(tailId)) {
        final tail = CustomTailLibrary.instance.styleFor(tailId);
        if (tail != null) tails[tailId] = tail;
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
  });

  final String script;
  final int preservedManifestPages;
  final bool ignoredStaleEdits;
  final int? revision;

  bool get recoveredLegacyData => preservedManifestPages > 0;
}

Future<ProjectEditApplyResult> applyProjectEdits(
  Uint8List bytes,
  List<ImagePage> pages, {
  Map<String, String> fontAliases = const {},
  int? projectRevision,
  Future<Uint8List> Function(String assetId)? loadPlacedImage,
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
  final seenEditPageIds = <String>{};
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
    for (final raw in (rawPages as List? ?? const [])) {
      if (raw is! Map<String, dynamic>) {
        throw const FormatException('编辑层包含无效页面记录');
      }
      final pageId = raw['pageId']?.toString() ?? '';
      if (pageId.isEmpty) {
        throw const FormatException('编辑层页面缺少 pageId');
      }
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
        // Legacy edit layers were frequently created before the manifest was
        // saved and could therefore contain an accidental empty page. Preserve
        // the richer manifest page instead of treating that absence as a delete.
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
      // Old edit overlays have no image-element field; absence is not deletion.
      List<PlacedImage>? decodedImages;
      if (raw.containsKey('placedImages')) {
        final rawPlacedList = raw['placedImages'];
        if (rawPlacedList is! List) {
          throw FormatException('编辑层页面 $pageId 的贴图列表格式无效');
        }
        final previousImages = {
          for (final image in page.placedImages) image.id: image
        };
        final seenImageIds = <String>{};
        decodedImages = <PlacedImage>[];
        for (final item in rawPlacedList.whereType<Map<String, dynamic>>()) {
          final id = item['id']?.toString() ?? '';
          if (id.isNotEmpty && !seenImageIds.add(id)) {
            throw FormatException('编辑层页面 $pageId 包含重复贴图 ID：$id');
          }
          final prev = previousImages[id];
          ui.Image? tempDecoded;
          try {
            PlacedImage? source = prev;
            if (source == null &&
                !item.containsKey('bytes') &&
                loadPlacedImage != null &&
                id.isNotEmpty) {
              final assetBytes = await loadPlacedImage(id);
              tempDecoded = await decodeOriginalImage(assetBytes);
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
            final decoded = await _decodePlacedImage(item, source: source);
            if (prev == null || !identical(decoded.image, prev.image)) {
              newlyDecodedImages.add(decoded.image);
            }
            decodedImages.add(decoded);
            tempDecoded = null;
          } catch (_) {
            tempDecoded?.dispose();
            if (prev != null) decodedImages.add(prev);
          }
        }
      }
      staged.add((
        page: page,
        captions: captions,
        placements: placements,
        approved: raw['approved'] == true,
        placedImages: decodedImages,
      ));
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
  );
}

Future<PlacedImage> _decodePlacedImage(
  Map<String, dynamic> item, {
  PlacedImage? source,
}) async {
  final encodedBytes = item['bytes']?.toString();
  final bytes =
      encodedBytes == null ? source?.bytes : base64Decode(encodedBytes);
  final raster = encodedBytes == null ? source?.image : null;
  if (bytes == null || raster == null && bytes.isEmpty) {
    throw const FormatException('图片元素缺少数据');
  }
  return PlacedImage(
    id: item['id']?.toString() ?? newPlacedImageId(),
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
    Uint8List bytes, Future<Uint8List> Function(String pageId) loadImage,
    [Future<Uint8List> Function(String assetId)? loadPlacedImage]) async {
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
  if (registerEmbedded && embeddedCustomStyles.isNotEmpty) {
    await CustomBubbleLibrary.instance
        .registerEmbeddedStyles(embeddedCustomStyles);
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
  if (registerEmbedded && embeddedCustomTails.isNotEmpty) {
    await CustomTailLibrary.instance.registerEmbedded(embeddedCustomTails);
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
  final seenPlacedBytesById = <String, Uint8List>{};
  try {
    for (final raw in rawPages) {
      if (raw is! Map<String, dynamic>) continue;
      final pageId = raw['pageId']?.toString();
      if (pageId == null || pageId.isEmpty) {
        throw const FormatException('工程图片缺少 pageId');
      }
      if (!seenPageIds.add(pageId)) {
        throw FormatException('工程中存在重复的图片页 ID：$pageId');
      }
      final rawSourceImage = raw['sourceImage'];
      if (loadImage == null && rawSourceImage is! String) {
        throw const FormatException('工程图片缺少源图像数据');
      }
      final imageBytes = loadImage == null
          ? base64Decode(rawSourceImage as String)
          : await loadImage(pageId);
      final preview = await decodeImagePreview(
        imageBytes,
        maxDimension: previewDimension,
      );
      final rawName = raw['name'];
      final pageName = (rawName is String && rawName.isNotEmpty)
          ? rawName
          : '$pageId.png';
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
      final rawCaptions = raw['captions'] as List? ?? const [];
      page.captions = [
        for (final item in rawCaptions.whereType<Map<String, dynamic>>())
          CaptionLine(
            speaker: item['speaker']?.toString() ?? '',
            text: item['text']?.toString() ?? '',
            bubbleId: item['bubbleId']?.toString() ?? '',
          ),
      ];
      final rawPlacements = raw['placements'] as List? ?? const [];
      for (var i = 0;
          i < rawPlacements.length && i < page.captions.length;
          i++) {
        final item = rawPlacements[i];
        if (item is! Map<String, dynamic>) continue;
        page.placements.add(
          _decodePlacement(item, page.captions[i], fontAliases: fontAliases),
        );
      }
      if (page.captions.length != page.placements.length) {
        throw FormatException('${page.name} 的字幕与气泡数量不一致');
      }
      final seenPageImageIds = <String>{};
      for (final item in (raw['placedImages'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()) {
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
          final prevGlobalBytes = seenPlacedBytesById[decodedImage.id];
          final hasDuplicateInPage = !seenPageImageIds.add(decodedImage.id);
          final hasConflictingBytes = prevGlobalBytes != null &&
              !_sameByteList(prevGlobalBytes, decodedImage.bytes);
          if (hasDuplicateInPage || hasConflictingBytes) {
            final remappedId = newPlacedImageId();
            seenPageImageIds.add(remappedId);
            decodedImage = decodedImage.copyWith(id: remappedId);
          }
          seenPlacedBytesById[decodedImage.id] = decodedImage.bytes;
          page.placedImages.add(decodedImage);
          tempDecoded = null;
        } catch (_) {
          tempDecoded?.dispose();
          // Preserve the rest of an older or partially damaged project.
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
  return ProjectData(
    pages: pages,
    script: root['script']?.toString() ?? '',
    fonts: fonts,
    fontWarnings: fontWarnings,
    fontAliases: fontAliases,
    fontAssetReferences: fontAssetReferences,
    customBubbleStyles: embeddedCustomStyles,
    customTailStyles: embeddedCustomTails,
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
