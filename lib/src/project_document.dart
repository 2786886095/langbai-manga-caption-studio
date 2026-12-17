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
}

class DocumentCommand {
  DocumentCommand(this.before, this.after, this.label, this.group);
  final ProjectDocument before;
  ProjectDocument after;
  final String label;
  final String? group;
}

class EditorHistory {
  final List<DocumentCommand> undoEntries = [];
  final List<DocumentCommand> redoEntries = [];
  String? _openGroup;
  bool record(ProjectDocument before, ProjectDocument after, String label,
      {String? group}) {
    if (before.sameContent(after)) return false;
    if (group != null &&
        group == _openGroup &&
        undoEntries.isNotEmpty &&
        undoEntries.last.group == group) {
      undoEntries.last.after = after;
    } else {
      undoEntries.add(DocumentCommand(before, after, label, group));
      if (undoEntries.length > 100) undoEntries.removeAt(0);
    }
    _openGroup = group;
    redoEntries.clear();
    return true;
  }

  void finishGroup() => _openGroup = null;
  ProjectDocument? undo() {
    finishGroup();
    if (undoEntries.isEmpty) return null;
    final command = undoEntries.removeLast();
    redoEntries.add(command);
    return command.before;
  }

  ProjectDocument? redo() {
    finishGroup();
    if (redoEntries.isEmpty) return null;
    final command = redoEntries.removeLast();
    undoEntries.add(command);
    return command.after;
  }

  void clear() {
    undoEntries.clear();
    redoEntries.clear();
    finishGroup();
  }
}
