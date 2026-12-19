import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'sticker_library_io.dart'
    if (dart.library.js_interop) 'sticker_library_web.dart' as implementation;

class StickerAsset {
  const StickerAsset({
    required this.id,
    required this.name,
    required this.category,
    required this.bytes,
    required this.createdAt,
    this.favorite = false,
    this.lastUsedAt,
  });

  final String id;
  final String name;
  final String category;
  final Uint8List bytes;
  final DateTime createdAt;
  final bool favorite;
  final DateTime? lastUsedAt;

  StickerAsset copyWith({
    String? name,
    String? category,
    bool? favorite,
    DateTime? lastUsedAt,
  }) =>
      StickerAsset(
        id: id,
        name: name ?? this.name,
        category: category ?? this.category,
        bytes: bytes,
        createdAt: createdAt,
        favorite: favorite ?? this.favorite,
        lastUsedAt: lastUsedAt ?? this.lastUsedAt,
      );

  Map<String, Object?> toJson({bool includeBytes = true}) => {
        'id': id,
        'name': name,
        'category': category,
        'favorite': favorite,
        'createdAt': createdAt.toUtc().toIso8601String(),
        if (lastUsedAt != null)
          'lastUsedAt': lastUsedAt!.toUtc().toIso8601String(),
        if (includeBytes) 'bytes': implementation.encodeStickerBytes(bytes),
      };

  static StickerAsset fromJson(Map<String, dynamic> json) => StickerAsset(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '表情包',
        category: json['category']?.toString() ?? '未分类',
        bytes: implementation.decodeStickerBytes(json['bytes']?.toString()),
        favorite: json['favorite'] == true,
        createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        lastUsedAt: DateTime.tryParse(json['lastUsedAt']?.toString() ?? ''),
      );
}

@visibleForTesting
Future<void> Function(List<StickerAsset> assets)? debugSaveStickerLibraryOverride;

Future<void>? _activeStickerMutation;
Object? _lastUnresolvedStickerSaveError;
bool _rejectStickerWritesForClose = false;
int _stickerLibraryMutationSeq = 0;
final List<({Future<void> done, Object? Function() error})> _activeStickerJobs =
    [];

void setRejectStickerWritesForClose(bool reject) {
  _rejectStickerWritesForClose = reject;
}

bool get isStickerLibraryClosing => _rejectStickerWritesForClose;

bool get hasPendingStickerMutations =>
    _activeStickerJobs.isNotEmpty || _activeStickerMutation != null;

int get stickerLibraryMutationSeq => _stickerLibraryMutationSeq;

@visibleForTesting
void debugClearStickerSaveError() {
  _lastUnresolvedStickerSaveError = null;
  _rejectStickerWritesForClose = false;
}

/// Clears a sticky sticker-save error once the caller has explicitly rolled back
/// its in-memory sticker list back to the last persisted state.
void clearUnresolvedStickerSaveErrorAfterRollback() {
  _lastUnresolvedStickerSaveError = null;
}

Future<List<StickerAsset>> loadStickerLibrary() =>
    implementation.loadStickerLibrary();

Future<void> saveStickerLibrary(List<StickerAsset> assets) async {
  // M6-13: Reject brand-new sticker writes once window close begins so no new
  // write can slip in during multi-pass close draining.
  if (_rejectStickerWritesForClose) {
    throw StateError('窗口正在保存并关闭，已拒绝新的表情包库写入');
  }
  // R4-M09A & M-12: Serialize and track sticker-library writes AND retain the
  // last unresolved write failure until a later save succeeds (or caller rolls
  // back), so failures happening before or between close attempts still block close.
  final snapshot = List<StickerAsset>.unmodifiable(assets);
  final completer = Completer<void>();
  Object? jobError;
  final job = (done: completer.future, error: () => jobError);
  _activeStickerJobs.add(job);
  final previous = _activeStickerMutation;
  final current = () async {
    if (previous != null) {
      try {
        await previous;
      } catch (_) {}
    }
    try {
      final override = debugSaveStickerLibraryOverride;
      if (override != null) {
        await override(snapshot);
      } else {
        await implementation.saveStickerLibrary(snapshot);
      }
      _lastUnresolvedStickerSaveError = null;
      _stickerLibraryMutationSeq++;
    } catch (error) {
      jobError = error;
      _lastUnresolvedStickerSaveError = error;
      rethrow;
    } finally {
      if (!completer.isCompleted) {
        completer.complete();
      }
      _activeStickerJobs.remove(job);
    }
  }();
  final tail = current.then<void>((_) {}, onError: (_) {});
  _activeStickerMutation = tail;
  try {
    await current;
  } finally {
    if (identical(_activeStickerMutation, tail)) {
      _activeStickerMutation = null;
    }
  }
}

Future<void> waitForPendingStickerMutations({bool propagateError = false}) async {
  Object? firstError;
  while (_activeStickerJobs.isNotEmpty) {
    final snapshot = List.of(_activeStickerJobs);
    for (final job in snapshot) {
      await job.done;
      firstError ??= job.error();
    }
  }
  firstError ??= _lastUnresolvedStickerSaveError;
  if (propagateError && firstError != null) {
    throw firstError;
  }
}
