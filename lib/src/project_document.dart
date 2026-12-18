import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'models.dart';

/// Shared, retained source assets. Editing/history never owns or modifies pixels.
class DocumentAssetPool {
  final Map<String, ui.Image> _images = {};
  final Map<String, Uint8List> _bytes = {};
  Uint8List retainPageBytes(ImagePage page) =>
      _bytes.putIfAbsent('page:${page.pageId}', () => page.bytes);
  Uint8List retainPlacedBytes(PlacedImage image) =>
      _bytes.putIfAbsent('asset:${image.id}', () => image.bytes);
  ui.Image retain(ImagePage page) =>
      _images.putIfAbsent('page:${page.pageId}', () => page.image.clone());
  ui.Image retainPlacedImage(PlacedImage image) =>
      _images.putIfAbsent('asset:${image.id}', () => image.image.clone());
  void pruneUnreferenced(
      Set<String> retainedPageIds, Set<String> retainedAssetIds) {
    final staleKeys = <String>[];
    for (final key in _images.keys) {
      if (key.startsWith('page:')) {
        if (!retainedPageIds.contains(key.substring(5))) staleKeys.add(key);
      } else if (key.startsWith('asset:')) {
        if (!retainedAssetIds.contains(key.substring(6))) staleKeys.add(key);
      }
    }
    for (final key in staleKeys) {
      _images.remove(key)?.dispose();
      _bytes.remove(key);
    }
  }

  void dispose() {
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _bytes.clear();
  }
}

@immutable
class TextElement {
  const TextElement(this.placement);
  final BubblePlacement placement;
  String get id => placement.caption.bubbleId;
  String get text => placement.caption.text;
}

@immutable
class DocumentPage {
  DocumentPage.capture(ImagePage page, DocumentAssetPool pool)
      : id = page.pageId,
        name = page.name,
        bytes = pool.retainPageBytes(page),
        image = pool.retain(page),
        width = page.originalWidth,
        height = page.originalHeight,
        orderRank = page.orderRank,
        approved = page.approved,
        elements = List.unmodifiable(page.placements.map(TextElement.new)),
        images = List.unmodifiable(page.placedImages.map((i) => i.copyWith(
            image: pool.retainPlacedImage(i),
            bytes: pool.retainPlacedBytes(i))));
  final String id, name;
  final Uint8List bytes;
  final ui.Image image;
  final int width, height, orderRank;
  final bool approved;
  final List<TextElement> elements;
  final List<PlacedImage> images;

  const DocumentPage._raw({
    required this.id,
    required this.name,
    required this.bytes,
    required this.image,
    required this.width,
    required this.height,
    required this.orderRank,
    required this.approved,
    required this.elements,
    required this.images,
  });

  DocumentPage copyWith({
    bool? approved,
    List<TextElement>? elements,
    List<PlacedImage>? images,
  }) =>
      DocumentPage._raw(
        id: id,
        name: name,
        bytes: bytes,
        image: image,
        width: width,
        height: height,
        orderRank: orderRank,
        approved: approved ?? this.approved,
        elements: elements == null ? this.elements : List.unmodifiable(elements),
        images: images == null ? this.images : List.unmodifiable(images),
      );

  ImagePage toPage() {
    final page = ImagePage(
        pageId: id,
        orderRank: orderRank,
        name: name,
        bytes: bytes,
        image: image.clone(),
        originalWidth: width,
        originalHeight: height);
    page.placements = elements.map((e) => e.placement.copyWith()).toList();
    page.captions = page.placements.map((e) => e.caption).toList();
    page.placedImages =
        images.map((e) => e.copyWith(image: e.image.clone())).toList();
    page.approved = approved;
    return page;
  }
}

/// The authoritative immutable revision. UI pages are a disposable projection.
@immutable
class ProjectDocument {
  ProjectDocument.capture(List<ImagePage> source, DocumentAssetPool pool,
      {required this.revision,
      required this.script,
      required this.selectedPage,
      required this.selectedBubble,
      Map<String, Uint8List> fonts = const {},
      ProjectDocument? previous,
      int? dirtyPageIndex})
      : pages = List.unmodifiable([
          for (var i = 0; i < source.length; i++)
            if (previous != null &&
                dirtyPageIndex != null &&
                i != dirtyPageIndex &&
                i < previous.pages.length &&
                _canReuseCapturedPage(previous.pages[i], source[i]))
              previous.pages[i]
            else
              DocumentPage.capture(source[i], pool),
        ]),
        fonts = Map.unmodifiable(fonts);
  const ProjectDocument._({
    required this.pages,
    required this.revision,
    required this.script,
    required this.selectedPage,
    required this.selectedBubble,
    required this.fonts,
  });

  ProjectDocument withSelection({
    required int selectedPage,
    required int selectedBubble,
  }) =>
      (this.selectedPage == selectedPage &&
              this.selectedBubble == selectedBubble)
          ? this
          : ProjectDocument._(
              pages: pages,
              revision: revision,
              script: script,
              selectedPage: selectedPage,
              selectedBubble: selectedBubble,
              fonts: fonts,
            );

  final int revision, selectedPage, selectedBubble;
  final String script;
  final List<DocumentPage> pages;
  final Map<String, Uint8List> fonts;
  List<ImagePage> toPages() => pages.map((p) => p.toPage()).toList();

  static bool _canReuseCapturedPage(DocumentPage prev, ImagePage curr) {
    if (prev.id != curr.pageId ||
        prev.name != curr.name ||
        prev.width != curr.originalWidth ||
        prev.height != curr.originalHeight ||
        prev.orderRank != curr.orderRank ||
        prev.approved != curr.approved ||
        prev.elements.length != curr.placements.length ||
        prev.images.length != curr.placedImages.length) {
      return false;
    }
    for (var j = 0; j < prev.elements.length; j++) {
      if (!identical(prev.elements[j].placement, curr.placements[j]) &&
          !_samePlacement(prev.elements[j].placement, curr.placements[j])) {
        return false;
      }
    }
    for (var j = 0; j < prev.images.length; j++) {
      if (!identical(prev.images[j], curr.placedImages[j]) &&
          !_sameImage(prev.images[j], curr.placedImages[j])) {
        return false;
      }
    }
    return true;
  }

  bool sameContent(ProjectDocument other) =>
      script == other.script &&
      mapEquals(fonts, other.fonts) &&
      _samePages(pages, other.pages);

  /// Structural equality ignoring derived [script] so multi-step three-way
  /// merge chains do not falsely conflict when script rebuild happens on commit.
  bool sameSemanticContent(ProjectDocument other) =>
      mapEquals(fonts, other.fonts) && _samePages(pages, other.pages);

  static bool _samePages(List<DocumentPage> a, List<DocumentPage> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final pa = a[i];
      final pb = b[i];
      if (identical(pa, pb)) continue;
      if (pa.id != pb.id ||
          pa.name != pb.name ||
          pa.width != pb.width ||
          pa.height != pb.height ||
          pa.orderRank != pb.orderRank ||
          pa.approved != pb.approved ||
          pa.elements.length != pb.elements.length ||
          pa.images.length != pb.images.length) {
        return false;
      }
      for (var j = 0; j < pa.elements.length; j++) {
        if (!_sameElement(pa.elements[j], pb.elements[j])) return false;
      }
      for (var j = 0; j < pa.images.length; j++) {
        if (!_sameImage(pa.images[j], pb.images[j])) return false;
      }
    }
    return true;
  }

  static bool _sameImage(PlacedImage a, PlacedImage b) =>
      identical(a, b) ||
      (a.id == b.id &&
          a.name == b.name &&
          a.bubbleId == b.bubbleId &&
          a.x == b.x &&
          a.y == b.y &&
          a.width == b.width &&
          a.height == b.height &&
          a.rotation == b.rotation &&
          a.opacity == b.opacity &&
          a.fit == b.fit &&
          a.cropX == b.cropX &&
          a.cropY == b.cropY &&
          a.layer == b.layer);

  static bool _sameElement(TextElement ea, TextElement eb) {
    if (identical(ea, eb)) return true;
    return _samePlacement(ea.placement, eb.placement);
  }

  static bool _samePlacement(BubblePlacement a, BubblePlacement b) {
    if (identical(a, b)) return true;
    return a.caption.bubbleId == b.caption.bubbleId &&
        a.caption.text == b.caption.text &&
        a.caption.speaker == b.caption.speaker &&
        a.x == b.x &&
        a.y == b.y &&
        a.width == b.width &&
        a.height == b.height &&
        a.shape == b.shape &&
        a.tailDirection == b.tailDirection &&
        a.tailStyle == b.tailStyle &&
        a.customTailStyleId == b.customTailStyleId &&
        a.tailLength == b.tailLength &&
        a.tailTipOffsetX == b.tailTipOffsetX &&
        a.tailTipOffsetY == b.tailTipOffsetY &&
        a.tailBaseAngle == b.tailBaseAngle &&
        a.tailBend == b.tailBend &&
        a.tailWidth == b.tailWidth &&
        a.customBubbleStyleId == b.customBubbleStyleId &&
        a.fontFamily == b.fontFamily &&
        a.fontAssetId == b.fontAssetId &&
        a.fontDisplayName == b.fontDisplayName &&
        a.fontSize == b.fontSize &&
        a.fontColorValue == b.fontColorValue &&
        a.lineHeight == b.lineHeight &&
        a.strokeWidth == b.strokeWidth &&
        a.fillOpacity == b.fillOpacity &&
        a.textSizeMode == b.textSizeMode &&
        a.textStrokeWidth == b.textStrokeWidth &&
        a.textStrokeColorValue == b.textStrokeColorValue &&
        a.letterSpacing == b.letterSpacing &&
        a.textAlign == b.textAlign &&
        a.styleId == b.styleId;
  }

  /// Applies the diff `(base -> target)` onto [current] via three-way merge so
  /// reverting or redoing an AI mutation preserves unrelated manual user edits.
  static ThreeWayDocumentMergeResult mergeThreeWay({
    required ProjectDocument base,
    required ProjectDocument target,
    required ProjectDocument current,
  }) {
    if (current.sameSemanticContent(base)) {
      return ThreeWayDocumentMergeResult(document: target);
    }
    if (base.sameSemanticContent(target)) {
      return ThreeWayDocumentMergeResult(document: current);
    }
    final conflicts = <String>[];

    // Check whether the AI step itself changed page structure (add/delete/reorder/replace).
    var aiChangedPageStructure = base.pages.length != target.pages.length;
    if (!aiChangedPageStructure) {
      for (var i = 0; i < base.pages.length; i++) {
        final bp = base.pages[i];
        final tp = target.pages[i];
        if (bp.id != tp.id ||
            bp.name != tp.name ||
            bp.width != tp.width ||
            bp.height != tp.height ||
            bp.orderRank != tp.orderRank ||
            !identical(bp.bytes, tp.bytes)) {
          aiChangedPageStructure = true;
          break;
        }
      }
    }
    if (aiChangedPageStructure) {
      return const ThreeWayDocumentMergeResult(
        conflicts: ['该 AI 操作涉及页面增删、替换或重排，且之后已有人工修改'],
      );
    }

    final basePagesById = {for (final p in base.pages) p.id: p};
    final targetPagesById = {for (final p in target.pages) p.id: p};
    final currentPagesById = {for (final p in current.pages) p.id: p};

    // If AI edited a page that the user later deleted or replaced, flag conflict.
    for (final bp in base.pages) {
      final tp = targetPagesById[bp.id]!;
      if (_samePage(bp, tp)) continue;
      final cp = currentPagesById[bp.id];
      if (cp == null ||
          cp.width != bp.width ||
          cp.height != bp.height ||
          !identical(cp.bytes, bp.bytes)) {
        conflicts.add('页面「${bp.name}」在 AI 操作后被删除或替换');
      }
    }
    if (conflicts.isNotEmpty) {
      return ThreeWayDocumentMergeResult(conflicts: conflicts);
    }

    final mergedPages = <DocumentPage>[];
    for (var pIdx = 0; pIdx < current.pages.length; pIdx++) {
      final cp = current.pages[pIdx];
      final bp = basePagesById[cp.id];
      final tp = targetPagesById[cp.id];
      if (bp == null || tp == null || _samePage(bp, tp)) {
        mergedPages.add(cp);
        continue;
      }

      // 1. Page approved flag
      var nextApproved = cp.approved;
      if (bp.approved != tp.approved) {
        if (cp.approved == bp.approved || cp.approved == tp.approved) {
          nextApproved = tp.approved;
        } else {
          conflicts.add('第 ${pIdx + 1} 页的核对状态存在人工修改冲突');
        }
      }

      // 2. Bubbles (TextElement) three-way merge by bubbleId
      final nextElements = _mergePageElements(
        pageLabel: '第 ${pIdx + 1} 页',
        base: bp.elements,
        target: tp.elements,
        current: cp.elements,
        conflicts: conflicts,
      );

      // 3. Placed images (stickers) three-way merge by image id
      var nextImages = _mergePageImages(
        pageLabel: '第 ${pIdx + 1} 页',
        base: bp.images,
        target: tp.images,
        current: cp.images,
        conflicts: conflicts,
      );

      // Unbind any sticker whose host bubble was removed during merge so a
      // user-added sticker never becomes an invisible orphan.
      if (nextImages.isNotEmpty) {
        final survivingBubbleIds = {for (final e in nextElements) e.id};
        nextImages = [
          for (final img in nextImages)
            if (img.bubbleId != null && !survivingBubbleIds.contains(img.bubbleId))
              img.copyWith(bubbleId: null)
            else
              img,
        ];
      }

      mergedPages.add(
        cp.copyWith(
          approved: nextApproved,
          elements: nextElements,
          images: nextImages,
        ),
      );
    }

    // 3b. Global cross-page ID uniqueness check (D16).
    final globalPageIds = <String>{};
    final globalBubbleIds = <String>{};
    for (var i = 0; i < mergedPages.length; i++) {
      final page = mergedPages[i];
      if (!globalPageIds.add(page.id)) {
        conflicts.add('合并结果出现重复页面 ID「${page.id}」');
      }
      final pageImageIds = <String>{};
      for (final e in page.elements) {
        if (e.id.isNotEmpty && !globalBubbleIds.add(e.id)) {
          conflicts.add('合并结果出现跨页重复气泡 ID「${e.id}」');
        }
      }
      for (final img in page.images) {
        if (img.id.isNotEmpty && !pageImageIds.add(img.id)) {
          conflicts.add('第 ${i + 1} 页合并结果出现重复贴图 ID「${img.id}」');
        }
      }
    }

    // 4. Fonts map three-way merge
    Map<String, Uint8List> nextFonts;
    if (mapEquals(base.fonts, target.fonts)) {
      nextFonts = current.fonts;
    } else if (mapEquals(current.fonts, base.fonts)) {
      nextFonts = target.fonts;
    } else {
      final merged = Map<String, Uint8List>.of(current.fonts);
      final allKeys = <String>{...base.fonts.keys, ...target.fonts.keys};
      for (final key in allKeys) {
        final bf = base.fonts[key];
        final tf = target.fonts[key];
        if (identical(bf, tf)) continue;
        final cf = current.fonts[key];
        if (identical(cf, bf) || identical(cf, tf)) {
          if (tf == null) {
            merged.remove(key);
          } else {
            merged[key] = tf;
          }
        } else {
          conflicts.add('字体资源「$key」存在人工修改冲突');
        }
      }
      nextFonts = Map.unmodifiable(merged);
    }

    if (conflicts.isNotEmpty) {
      return ThreeWayDocumentMergeResult(conflicts: conflicts);
    }

    return ThreeWayDocumentMergeResult(
      document: ProjectDocument._(
        pages: List.unmodifiable(mergedPages),
        revision: current.revision,
        script: current.script,
        selectedPage: current.selectedPage,
        selectedBubble: current.selectedBubble,
        fonts: nextFonts,
      ),
    );
  }

  static bool _samePage(DocumentPage pa, DocumentPage pb) {
    if (identical(pa, pb)) return true;
    if (pa.id != pb.id ||
        pa.name != pb.name ||
        pa.width != pb.width ||
        pa.height != pb.height ||
        pa.orderRank != pb.orderRank ||
        pa.approved != pb.approved ||
        pa.elements.length != pb.elements.length ||
        pa.images.length != pb.images.length) {
      return false;
    }
    for (var j = 0; j < pa.elements.length; j++) {
      if (!_sameElement(pa.elements[j], pb.elements[j])) return false;
    }
    for (var j = 0; j < pa.images.length; j++) {
      if (!_sameImage(pa.images[j], pb.images[j])) return false;
    }
    return true;
  }

  static List<TextElement> _mergePageElements({
    required String pageLabel,
    required List<TextElement> base,
    required List<TextElement> target,
    required List<TextElement> current,
    required List<String> conflicts,
  }) {
    final baseById = {for (final e in base) e.id: e.placement};
    final targetById = {for (final e in target) e.id: e.placement};
    final currById = {for (final e in current) e.id: e.placement};

    // Reject duplicate/empty IDs in diff safely.
    if (baseById.length != base.length ||
        targetById.length != target.length ||
        currById.length != current.length ||
        baseById.containsKey('') ||
        targetById.containsKey('') ||
        currById.containsKey('')) {
      conflicts.add('$pageLabel 存在未编号或重复气泡 ID，无法精准局部合并');
      return current;
    }

    final mergedById = <String, BubblePlacement>{};
    // Keep all current bubbles unless deleted or updated by (base -> target).
    for (final e in current) {
      final id = e.id;
      final bp = baseById[id];
      final tp = targetById[id];
      final cp = e.placement;
      if (bp == null && tp == null) {
        // User added this bubble after AI step -> always preserve!
        mergedById[id] = cp;
      } else if (bp != null && tp == null) {
        // AI added it (so reverting deletes it). Only delete if user didn't edit it.
        if (_samePlacement(cp, bp)) {
          // Delete it.
        } else {
          conflicts.add('$pageLabel 气泡「${_shortText(cp.caption.text)}」在 AI 操作后被人工修改过');
          mergedById[id] = cp;
        }
      } else if (bp == null && tp != null) {
        // Target wants to re-add an ID that user already recreated.
        if (_samePlacement(cp, tp)) {
          mergedById[id] = tp;
        } else {
          conflicts.add('$pageLabel 气泡 ID「$id」与人工新建内容冲突');
          mergedById[id] = cp;
        }
      } else {
        // Present in base, target, and current.
        if (_samePlacement(bp!, tp!)) {
          // AI did not touch this bubble -> preserve all user edits!
          mergedById[id] = cp;
        } else if (_samePlacement(cp, bp)) {
          mergedById[id] = tp;
        } else if (_samePlacement(cp, tp)) {
          mergedById[id] = tp;
        } else {
          final fieldMerged = _mergePlacementFields(
            pageLabel: pageLabel,
            base: bp,
            target: tp,
            current: cp,
            conflicts: conflicts,
          );
          mergedById[id] = fieldMerged;
        }
      }
    }

    // Handle bubbles present in base or target that are missing from current.
    for (final e in base) {
      final id = e.id;
      if (currById.containsKey(id)) continue;
      final tp = targetById[id];
      if (tp != null && !_samePlacement(e.placement, tp)) {
        conflicts.add('$pageLabel 气泡「${_shortText(e.placement.caption.text)}」在 AI 操作后已被人工删除');
      }
    }
    for (final e in target) {
      final id = e.id;
      if (baseById.containsKey(id) || currById.containsKey(id)) continue;
      // AI deleted this bubble originally -> restore it!
      mergedById[id] = e.placement;
    }

    // Check relative ordering of bubbles shared by base & target.
    final baseCommonOrder = [
      for (final e in base)
        if (targetById.containsKey(e.id) && mergedById.containsKey(e.id)) e.id,
    ];
    final targetCommonOrder = [
      for (final e in target)
        if (baseById.containsKey(e.id) && mergedById.containsKey(e.id)) e.id,
    ];
    final currCommonOrder = [
      for (final e in current)
        if (baseById.containsKey(e.id) &&
            targetById.containsKey(e.id) &&
            mergedById.containsKey(e.id))
          e.id,
    ];
    final aiReordered = !listEquals(baseCommonOrder, targetCommonOrder);
    if (aiReordered &&
        !listEquals(currCommonOrder, baseCommonOrder) &&
        !listEquals(currCommonOrder, targetCommonOrder)) {
      conflicts.add('$pageLabel 气泡层级顺序同时被 AI 与人工调整');
    }

    final orderedIds = <String>[];
    if (aiReordered) {
      for (final e in target) {
        if (mergedById.containsKey(e.id)) orderedIds.add(e.id);
      }
      for (final e in current) {
        if (mergedById.containsKey(e.id) && !orderedIds.contains(e.id)) {
          orderedIds.add(e.id);
        }
      }
    } else {
      for (final e in current) {
        if (mergedById.containsKey(e.id)) orderedIds.add(e.id);
      }
      // Insert restored bubbles near their original target index.
      for (var i = 0; i < target.length; i++) {
        final id = target[i].id;
        if (!mergedById.containsKey(id) || orderedIds.contains(id)) continue;
        final insertAt = i.clamp(0, orderedIds.length);
        orderedIds.insert(insertAt, id);
      }
    }
    return [for (final id in orderedIds) TextElement(mergedById[id]!)];
  }

  static BubblePlacement _mergePlacementFields({
    required String pageLabel,
    required BubblePlacement base,
    required BubblePlacement target,
    required BubblePlacement current,
    required List<String> conflicts,
  }) {
    var hadConflict = false;
    T pick<T>(T b, T t, T c) {
      if (b == t) return c;
      if (c == b || c == t) return t;
      hadConflict = true;
      return c;
    }

    final merged = BubblePlacement(
      caption: CaptionLine(
        speaker: pick(base.caption.speaker, target.caption.speaker, current.caption.speaker),
        text: pick(base.caption.text, target.caption.text, current.caption.text),
        bubbleId: current.caption.bubbleId,
        layout: current.caption.layout,
      ),
      x: pick(base.x, target.x, current.x),
      y: pick(base.y, target.y, current.y),
      width: pick(base.width, target.width, current.width),
      height: pick(base.height, target.height, current.height),
      shape: pick(base.shape, target.shape, current.shape),
      tailDirection: pick(base.tailDirection, target.tailDirection, current.tailDirection),
      tailStyle: pick(base.tailStyle, target.tailStyle, current.tailStyle),
      customTailStyleId: pick(base.customTailStyleId, target.customTailStyleId, current.customTailStyleId),
      tailLength: pick(base.tailLength, target.tailLength, current.tailLength),
      tailTipOffsetX: pick(base.tailTipOffsetX, target.tailTipOffsetX, current.tailTipOffsetX),
      tailTipOffsetY: pick(base.tailTipOffsetY, target.tailTipOffsetY, current.tailTipOffsetY),
      tailBaseAngle: pick(base.tailBaseAngle, target.tailBaseAngle, current.tailBaseAngle),
      tailBend: pick(base.tailBend, target.tailBend, current.tailBend),
      tailWidth: pick(base.tailWidth, target.tailWidth, current.tailWidth),
      customBubbleStyleId: pick(base.customBubbleStyleId, target.customBubbleStyleId, current.customBubbleStyleId),
      fontFamily: pick(base.fontFamily, target.fontFamily, current.fontFamily),
      fontAssetId: pick(base.fontAssetId, target.fontAssetId, current.fontAssetId),
      fontDisplayName: pick(base.fontDisplayName, target.fontDisplayName, current.fontDisplayName),
      fontSize: pick(base.fontSize, target.fontSize, current.fontSize),
      fontColorValue: pick(base.fontColorValue, target.fontColorValue, current.fontColorValue),
      lineHeight: pick(base.lineHeight, target.lineHeight, current.lineHeight),
      strokeWidth: pick(base.strokeWidth, target.strokeWidth, current.strokeWidth),
      fillOpacity: pick(base.fillOpacity, target.fillOpacity, current.fillOpacity),
      textSizeMode: pick(base.textSizeMode, target.textSizeMode, current.textSizeMode),
      textStrokeWidth: pick(base.textStrokeWidth, target.textStrokeWidth, current.textStrokeWidth),
      textStrokeColorValue: pick(base.textStrokeColorValue, target.textStrokeColorValue, current.textStrokeColorValue),
      letterSpacing: pick(base.letterSpacing, target.letterSpacing, current.letterSpacing),
      textAlign: pick(base.textAlign, target.textAlign, current.textAlign),
      styleId: pick(base.styleId, target.styleId, current.styleId),
    );
    if (hadConflict) {
      conflicts.add('$pageLabel 气泡「${_shortText(current.caption.text)}」的相同属性同时被 AI 与人工修改');
    }
    return merged;
  }

  static List<PlacedImage> _mergePageImages({
    required String pageLabel,
    required List<PlacedImage> base,
    required List<PlacedImage> target,
    required List<PlacedImage> current,
    required List<String> conflicts,
  }) {
    final baseById = {for (final img in base) img.id: img};
    final targetById = {for (final img in target) img.id: img};
    final currById = {for (final img in current) img.id: img};

    final merged = <PlacedImage>[];
    for (final ci in current) {
      final bi = baseById[ci.id];
      final ti = targetById[ci.id];
      if (bi == null && ti == null) {
        merged.add(ci);
      } else if (bi != null && ti == null) {
        if (!_sameImage(ci, bi)) {
          conflicts.add('$pageLabel 贴图「${ci.name}」在 AI 操作后被人工修改过');
          merged.add(ci);
        }
      } else if (bi == null && ti != null) {
        if (_sameImage(ci, ti)) {
          merged.add(ti);
        } else {
          conflicts.add('$pageLabel 贴图「${ci.name}」与人工修改冲突');
          merged.add(ci);
        }
      } else {
        if (_sameImage(bi!, ti!)) {
          merged.add(ci);
        } else if (_sameImage(ci, bi) || _sameImage(ci, ti)) {
          merged.add(ti);
        } else {
          conflicts.add('$pageLabel 贴图「${ci.name}」同时被 AI 与人工修改');
          merged.add(ci);
        }
      }
    }
    for (final bi in base) {
      if (currById.containsKey(bi.id)) continue;
      final ti = targetById[bi.id];
      if (ti != null && !_sameImage(bi, ti)) {
        conflicts.add('$pageLabel 贴图「${bi.name}」在 AI 操作后已被人工删除');
      }
    }
    for (final ti in target) {
      if (baseById.containsKey(ti.id) || currById.containsKey(ti.id)) continue;
      merged.add(ti);
    }
    return merged;
  }

  static String _shortText(String text) {
    final clean = text.replaceAll('\n', ' ').trim();
    if (clean.isEmpty) return '空白气泡';
    return clean.length > 14 ? '${clean.substring(0, 14)}…' : clean;
  }
}

@immutable
class ThreeWayDocumentMergeResult {
  const ThreeWayDocumentMergeResult({
    this.document,
    this.conflicts = const [],
  });

  final ProjectDocument? document;
  final List<String> conflicts;
  bool get hasConflict => conflicts.isNotEmpty || document == null;
}

class DocumentCommand {
  DocumentCommand(
    this.before,
    this.after,
    this.label,
    this.group, {
    this.beforeAiCheckpointStates,
    this.afterAiCheckpointStates,
  });
  final ProjectDocument before;
  ProjectDocument after;
  final String label;
  final String? group;
  Map<String, bool>? beforeAiCheckpointStates;
  Map<String, bool>? afterAiCheckpointStates;
}

class EditorHistory {
  final List<DocumentCommand> undoEntries = [];
  final List<DocumentCommand> redoEntries = [];
  String? _openGroup;
  bool record(
    ProjectDocument before,
    ProjectDocument after,
    String label, {
    String? group,
    Map<String, bool>? beforeAiCheckpointStates,
    Map<String, bool>? afterAiCheckpointStates,
  }) {
    if (before.sameContent(after)) return false;
    if (group != null &&
        group == _openGroup &&
        undoEntries.isNotEmpty &&
        undoEntries.last.group == group) {
      undoEntries.last.after = after;
      if (afterAiCheckpointStates != null) {
        undoEntries.last.afterAiCheckpointStates = afterAiCheckpointStates;
      }
    } else {
      undoEntries.add(DocumentCommand(
        before,
        after,
        label,
        group,
        beforeAiCheckpointStates: beforeAiCheckpointStates,
        afterAiCheckpointStates: afterAiCheckpointStates,
      ));
      if (undoEntries.length > 100) undoEntries.removeAt(0);
    }
    _openGroup = group;
    redoEntries.clear();
    return true;
  }

  void finishGroup() => _openGroup = null;
  DocumentCommand? undoCommand() {
    finishGroup();
    if (undoEntries.isEmpty) return null;
    final command = undoEntries.removeLast();
    redoEntries.add(command);
    return command;
  }

  DocumentCommand? redoCommand() {
    finishGroup();
    if (redoEntries.isEmpty) return null;
    final command = redoEntries.removeLast();
    undoEntries.add(command);
    return command;
  }

  ProjectDocument? undo() => undoCommand()?.before;

  ProjectDocument? redo() => redoCommand()?.after;

  void clear() {
    undoEntries.clear();
    redoEntries.clear();
    finishGroup();
  }
}
