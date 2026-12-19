import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'project_store.dart'
    show LocalProjectSummary, LocalProjectVersion, projectVersionIdForBytes;

bool get supportsIncrementalProjectStorage => true;

int _atomicTempSeq = 0;
final math.Random _secureRandom = math.Random.secure();
final Map<String, Future<void>> _catalogWriteQueues = <String, Future<void>>{};
final Map<String, Future<void>> _fileWriteQueues = <String, Future<void>>{};

String _uniqueNonce() {
  _atomicTempSeq = (_atomicTempSeq + 1) % 100000000;
  final r1 = _secureRandom.nextInt(0x7fffffff).toRadixString(16).padLeft(8, '0');
  final r2 = _secureRandom.nextInt(0x7fffffff).toRadixString(16).padLeft(8, '0');
  return '$pid-${DateTime.now().microsecondsSinceEpoch}-$_atomicTempSeq-$r1$r2';
}

String _uniqueTempPath(String prefix) => '$prefix-${_uniqueNonce()}';

File _createExclusiveTempFileSync(String prefix) {
  for (var attempt = 0; attempt < 32; attempt++) {
    final candidate = File(_uniqueTempPath(prefix));
    try {
      candidate.createSync(exclusive: true);
      return candidate;
    } on PathExistsException {
      continue;
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      if (code == 80 || code == 17) continue;
      rethrow;
    }
  }
  throw FileSystemException('无法独占创建临时文件', prefix);
}

Future<File> _createExclusiveTempFile(String prefix) async {
  if (IOOverrides.current == null) {
    return _createExclusiveTempFileSync(prefix);
  }
  for (var attempt = 0; attempt < 32; attempt++) {
    final candidate = File(_uniqueTempPath(prefix));
    try {
      await candidate.create(exclusive: true);
      return candidate;
    } on NoSuchMethodError {
      // Test IOOverrides mocks may wrap File without implementing `create()`.
      // The 62-bit CSPRNG + PID + seq nonce still prevents collisions.
      return candidate;
    } on PathExistsException {
      continue;
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      if (code == 80 || code == 17) continue;
      rethrow;
    }
  }
  throw FileSystemException('无法独占创建临时文件', prefix);
}

String _fileQueueKey(String path) {
  final normalized = p.normalize(path).replaceAll('\\', '/');
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

Future<T> _serializeFileWrite<T>(
  String filePath,
  Future<T> Function() action,
) {
  final key = _fileQueueKey(filePath);
  final previous = _fileWriteQueues[key] ?? Future<void>.value();
  final completer = Completer<T>();
  late final Future<void> current;
  current = previous.then((_) async {
    try {
      completer.complete(await action());
    } catch (error, stack) {
      completer.completeError(error, stack);
    } finally {
      if (identical(_fileWriteQueues[key], current)) {
        _fileWriteQueues.remove(key);
      }
    }
  });
  _fileWriteQueues[key] = current;
  return completer.future;
}

String? _cachedPosixProcessTag;
String _posixProcessTag() {
  final cached = _cachedPosixProcessTag;
  if (cached != null) return cached;
  var tag = '$pid';
  if (Platform.isLinux) {
    try {
      final stat = File('/proc/self/stat').readAsStringSync();
      final rparen = stat.lastIndexOf(')');
      if (rparen > 0 && rparen + 2 < stat.length) {
        final fields = stat.substring(rparen + 2).trim().split(RegExp(r'\s+'));
        // Field 22 in /proc/self/stat (index 19 after comm) is process starttime.
        if (fields.length > 19 && fields[19].isNotEmpty) {
          tag = '$pid-${fields[19]}';
        }
      }
    } catch (_) {}
  }
  _cachedPosixProcessTag = tag;
  return tag;
}

// R14-07: Anchor lockfiles and per-project generation ledgers inside the shared
// persistent storage root (alongside `projects/`, NEVER in per-process `TMPDIR`)
// so independent processes with distinct `TMPDIR`s share the exact same mutex
// and deletion ledger while keeping `projects/` itself 100% clean.
Directory _sharedLockDirectoryFor(
  String pathHint, {
  String? projectsRootPath,
}) {
  String lockParent;
  if (projectsRootPath != null && projectsRootPath.isNotEmpty) {
    lockParent = p.dirname(p.normalize(projectsRootPath));
  } else {
    final normalized = p.normalize(pathHint).replaceAll('\\', '/');
    final lower = Platform.isWindows ? normalized.toLowerCase() : normalized;
    const marker = '/projects';
    final idx = lower.lastIndexOf(marker);
    if (idx >= 0 &&
        (idx + marker.length == normalized.length ||
            normalized[idx + marker.length] == '/')) {
      lockParent = normalized.substring(0, idx);
      if (lockParent.isEmpty) lockParent = '/';
    } else {
      lockParent = p.dirname(pathHint);
    }
  }
  final lockDir = Directory('$lockParent${Platform.pathSeparator}.bcs-io-locks');
  if (!lockDir.existsSync()) {
    lockDir.createSync(recursive: true);
  }
  return lockDir;
}

Future<T> _withCrossProcessFileLock<T>(
  String lockKeySource,
  Future<T> Function() action, {
  String namespace = 'write',
  String? projectsRootPath,
}) async {
  final normalizedKey = '$namespace:${_fileQueueKey(lockKeySource)}';
  final digest = sha256.convert(utf8.encode(normalizedKey)).toString();
  final lockDir = _sharedLockDirectoryFor(
    lockKeySource,
    projectsRootPath: projectsRootPath,
  );
  if (Platform.isWindows) {
    final lockFile = File('${lockDir.path}${Platform.pathSeparator}$digest.lock');
    RandomAccessFile? raf;
    try {
      final deadline = DateTime.now().add(const Duration(seconds: 60));
      for (var attempt = 1; ; attempt++) {
        try {
          raf ??= lockFile.openSync(mode: FileMode.append);
          raf.lockSync(FileLock.exclusive);
          break;
        } on FileSystemException {
          if (DateTime.now().isAfter(deadline)) rethrow;
          await Future<void>.delayed(
            Duration(milliseconds: math.min(40, 5 * attempt)),
          );
        }
      }
      return await action();
    } finally {
      if (raf != null) {
        try {
          raf.unlockSync();
        } catch (_) {}
        try {
          raf.closeSync();
        } catch (_) {}
      }
    }
  }
  // On POSIX (Linux/macOS), `fcntl` FileLock is process-wide (so two isolates
  // in the SAME process can both acquire it, and closing ANY fd to the inode
  // releases locks for the entire process). Therefore we layer TWO strict locks:
  //   1. Per-process-instance cross-isolate `O_CREAT | O_EXCL` lock
  //      (`iso-<pid[-starttime]>.excl`) — never stolen on mtime! Scoped to THIS
  //      live OS process instance so a crashed old process's leftover lockfile
  //      can never block a new process (even under PID reuse on Linux).
  //   2. OS kernel cross-process `FileLock.exclusive` (`pidlock`) — blocks
  //      other OS processes for arbitrarily long critical sections (38s+) and
  //      is auto-released instantaneously by the kernel on process crash.
  final isoFile = File(
    '${lockDir.path}${Platform.pathSeparator}$digest.iso-${_posixProcessTag()}.excl',
  );
  final pidLockFile =
      File('${lockDir.path}${Platform.pathSeparator}$digest.pidlock');
  final ownerToken = _uniqueNonce();
  var isoAcquired = false;
  RandomAccessFile? pidRaf;
  try {
    final deadline = DateTime.now().add(const Duration(minutes: 2));
    for (var attempt = 1; ; attempt++) {
      try {
        isoFile.createSync(exclusive: true);
        try {
          isoFile.writeAsStringSync(ownerToken, flush: true);
        } catch (_) {}
        isoAcquired = true;
        break;
      } on PathExistsException {
        if (DateTime.now().isAfter(deadline)) {
          throw FileSystemException('同进程跨 Isolate 排他锁超时', isoFile.path);
        }
        await Future<void>.delayed(
          Duration(milliseconds: math.min(40, 5 * attempt)),
        );
      } on FileSystemException catch (e) {
        final code = e.osError?.errorCode;
        if (code != 17 && code != 80) rethrow;
        if (DateTime.now().isAfter(deadline)) rethrow;
        await Future<void>.delayed(
          Duration(milliseconds: math.min(40, 5 * attempt)),
        );
      }
    }
    for (var attempt = 1; ; attempt++) {
      try {
        pidRaf ??= pidLockFile.openSync(mode: FileMode.append);
        pidRaf.lockSync(FileLock.exclusive);
        break;
      } on FileSystemException {
        if (DateTime.now().isAfter(deadline)) rethrow;
        await Future<void>.delayed(
          Duration(milliseconds: math.min(40, 5 * attempt)),
        );
      }
    }
    return await action();
  } finally {
    if (pidRaf != null) {
      try {
        pidRaf.unlockSync();
      } catch (_) {}
      try {
        pidRaf.closeSync();
      } catch (_) {}
    }
    if (isoAcquired) {
      try {
        if (isoFile.existsSync() &&
            isoFile.readAsStringSync() == ownerToken) {
          isoFile.deleteSync();
        }
      } catch (_) {}
    }
  }
}

// Strict leaf ledger tracking per-project deletion tombstones and recreation
// generations across isolates and processes (`R13-01`, `R14-04`, `R14-07`),
// co-located inside the shared storage root's `.bcs-io-locks` so `projects/`
// stays spotless AND processes with distinct `TMPDIR`s see the exact same ledger.
File _projectLedgerFile(String rootPath) {
  final lockDir = _sharedLockDirectoryFor(rootPath, projectsRootPath: rootPath);
  final digest = sha256.convert(utf8.encode(_fileQueueKey(rootPath))).toString();
  return File('${lockDir.path}${Platform.pathSeparator}ledger-$digest.json');
}

Future<T> _withLedgerLock<T>(
  String rootPath,
  Future<T> Function() action,
) =>
    _serializeFileWrite(
      'ledger:$rootPath',
      () => _withCrossProcessFileLock(
        rootPath,
        namespace: 'ledger',
        projectsRootPath: rootPath,
        action,
      ),
    );

// R17-B6/R13-03: Never swallow FileSystemException (such as Windows sharing or
// byte-range lock violations) as an empty ledger map, which could wipe other
// projects' deletion tombstones or falsely reject concurrent same-generation writes.
Future<Map<String, dynamic>> _readLedgerMapLocked(File file) async {
  final Uint8List bytes;
  try {
    bytes = await _readBytesWithWindowsRetry(file);
  } on PathNotFoundException {
    return <String, dynamic>{};
  }
  final decoded = jsonDecode(utf8.decode(bytes));
  if (decoded is! Map<String, dynamic>) {
    throw FormatException('项目世代账本格式无效：${file.path}');
  }
  return Map<String, dynamic>.from(decoded);
}

Future<({String state, int gen})?> _readProjectLedgerEntry(
  String rootPath,
  String projectId,
) =>
    _withLedgerLock(
      rootPath,
      () async {
        final file = _projectLedgerFile(rootPath);
        final map = await _readLedgerMapLocked(file);
        final raw = map[projectId];
        if (raw is! Map) return null;
        final state = raw['state'];
        final gen = raw['gen'];
        if (state is String && gen is int) {
          return (state: state, gen: gen);
        }
        return null;
      },
    );

Future<int> _updateProjectLedgerEntry(
  String rootPath,
  String projectId, {
  required String state,
  bool preserveGen = false,
  bool needsPurge = false,
}) =>
    _withLedgerLock(
      rootPath,
      () async {
        final file = _projectLedgerFile(rootPath);
        final map = await _readLedgerMapLocked(file);
        final prev = map[projectId];
        final prevGen =
            (prev is Map && prev['gen'] is int) ? prev['gen'] as int : 0;
        final nextGen = (preserveGen && prevGen > 0) ? prevGen : (prevGen + 1);
        map[projectId] = {
          'state': state,
          'gen': nextGen,
          if (needsPurge) 'needsPurge': true,
        };
        final tmp = _createExclusiveTempFileSync('${file.path}.tmp');
        try {
          tmp.writeAsStringSync(jsonEncode(map), flush: true);
          try {
            tmp.renameSync(file.path);
          } on FileSystemException {
            await _renameReplacingPreservingTarget(tmp, file);
          }
        } catch (_) {
          try {
            if (tmp.existsSync()) tmp.deleteSync();
          } catch (cleanupError) {
            _deferredCleanup(cleanupError);
          }
          rethrow;
        }
        return nextGen;
      },
    );

// R19-①-B: Track active in-flight `.commit-*` files staged inside a project's
// directory so post-delete purging during direct manifest recreation never
// deletes the caller's own staged commit file.
final Map<String, Set<String>> _activeCommitFiles = <String, Set<String>>{};

void _registerActiveCommitFile(File commitFile) {
  final parentKey = _fileQueueKey(commitFile.parent.path);
  _activeCommitFiles
      .putIfAbsent(parentKey, () => <String>{})
      .add(_fileQueueKey(commitFile.path));
}

void _unregisterActiveCommitFile(File commitFile) {
  final parentKey = _fileQueueKey(commitFile.parent.path);
  final set = _activeCommitFiles[parentKey];
  if (set == null) return;
  set.remove(_fileQueueKey(commitFile.path));
  if (set.isEmpty) _activeCommitFiles.remove(parentKey);
}

// R18-①: Track incomplete post-delete file cleanup on the deleted tombstone
// without adding extra keys to clean `deleted` entries.
Future<bool> _isProjectLedgerNeedsPurge(
  String rootPath,
  String projectId,
) =>
    _withLedgerLock(
      rootPath,
      () async {
        final file = _projectLedgerFile(rootPath);
        final map = await _readLedgerMapLocked(file);
        final raw = map[projectId];
        return raw is Map && raw['needsPurge'] == true;
      },
    );

Future<void> _setProjectLedgerNeedsPurge(
  String rootPath,
  String projectId,
  bool needsPurge,
) =>
    _withLedgerLock(
      rootPath,
      () async {
        final file = _projectLedgerFile(rootPath);
        final map = await _readLedgerMapLocked(file);
        final raw = map[projectId];
        if (raw is! Map) return;
        final updated = Map<String, dynamic>.from(raw);
        if (needsPurge) {
          updated['needsPurge'] = true;
        } else {
          updated.remove('needsPurge');
        }
        map[projectId] = updated;
        final tmp = _createExclusiveTempFileSync('${file.path}.tmp');
        try {
          tmp.writeAsStringSync(jsonEncode(map), flush: true);
          try {
            tmp.renameSync(file.path);
          } on FileSystemException {
            await _renameReplacingPreservingTarget(tmp, file);
          }
        } catch (_) {
          try {
            if (tmp.existsSync()) tmp.deleteSync();
          } catch (cleanupError) {
            _deferredCleanup(cleanupError);
          }
          rethrow;
        }
      },
    );

Future<FileSystemException?> _purgeProjectArtifacts(
  Directory root,
  String id, {
  bool includeIncrementalDir = true,
  bool includePacked = true,
  bool includeManifest = true,
}) async {
  FileSystemException? firstError;
  final targets = <File>[
    if (includePacked) File('${root.path}${Platform.pathSeparator}$id.bcs.json'),
    if (includePacked)
      File('${root.path}${Platform.pathSeparator}$id.bcs.json.bak'),
    File('${root.path}${Platform.pathSeparator}$id.edits.json'),
    File('${root.path}${Platform.pathSeparator}$id.edits.json.bak'),
  ];
  for (final target in targets) {
    try {
      await _deleteFileWithWindowsRetry(target);
    } on FileSystemException catch (e) {
      firstError ??= e;
    }
  }
  final incremental = await _incrementalDirectory(id, root: root);
  if (includeIncrementalDir) {
    final preserved = _activeCommitFiles[_fileQueueKey(incremental.path)];
    if (preserved == null || preserved.isEmpty) {
      try {
        await _deleteDirectoryWithWindowsRetry(incremental);
      } on FileSystemException catch (e) {
        firstError ??= e;
      }
    } else if (incremental.existsSync()) {
      List<FileSystemEntity> children;
      try {
        children = incremental.listSync();
      } on PathNotFoundException {
        children = const [];
      } on FileSystemException catch (e) {
        firstError ??= e;
        children = const [];
      }
      for (final child in children) {
        try {
          if (child is Directory) {
            await _deleteDirectoryWithWindowsRetry(child);
          } else if (child is File) {
            if (preserved.contains(_fileQueueKey(child.path))) continue;
            await _deleteFileWithWindowsRetry(child);
          }
        } on FileSystemException catch (e) {
          firstError ??= e;
        }
      }
    }
  } else if (includeManifest) {
    for (final mf in [
      File('${incremental.path}${Platform.pathSeparator}manifest.json'),
      File('${incremental.path}${Platform.pathSeparator}manifest.json.bak'),
      File('${incremental.path}${Platform.pathSeparator}thumbnail.bin'),
      File('${incremental.path}${Platform.pathSeparator}thumbnail.bin.bak'),
      File(
          '${incremental.path}${Platform.pathSeparator}.thumbnail-recovery.json'),
    ]) {
      try {
        await _deleteFileWithWindowsRetry(mf);
      } on FileSystemException catch (e) {
        firstError ??= e;
      }
    }
    for (final subDir in [
      Directory('${incremental.path}${Platform.pathSeparator}history'),
      Directory(
          '${incremental.path}${Platform.pathSeparator}migration-history'),
    ]) {
      try {
        await _deleteDirectoryWithWindowsRetry(subDir);
      } on FileSystemException catch (e) {
        firstError ??= e;
      }
    }
  }
  // R18-⑥, R18-④, R19-⑤-B, R20-B1 & R20-B6: Only remove recovery / pending-
  // cleanup markers (`catrec-*`, `migrec-*`, `datarec-*`, `txnsnap-*.bin`)
  // AFTER project artifacts have been cleanly deleted (`firstError == null`),
  // so an interrupted delete never drops pending orphan reclamation records.
  if (firstError == null) {
    final lockDir =
        _sharedLockDirectoryFor(root.path, projectsRootPath: root.path);
    final rHash = _txnSnapRootPrefix(root.path);
    final pHash = sha256.convert(utf8.encode(id)).toString().substring(0, 16);
    final snapPrefix = 'txnsnap-$rHash-$pHash';
    final catRecPrefix = 'catrec-$rHash-$pHash';
    final migRecPrefix = 'migrec-$rHash-$pHash';
    final dataRecPrefix = 'datarec-$rHash-$pHash';
    try {
      // Remove records before pre-images, never the reverse, even on delete.
      final images = <File>[];
      for (final entity in lockDir.listSync()) {
        if (entity is! File) continue;
        final base = p.basename(entity.path);
        if (base.startsWith(dataRecPrefix) && base.endsWith('.bin')) {
          images.add(entity);
          continue;
        }
        if ((base.startsWith(catRecPrefix) && base.endsWith('.rec')) ||
            (base.startsWith(migRecPrefix) && base.endsWith('.rec')) ||
            (base.startsWith(dataRecPrefix) && base.endsWith('.rec')) ||
            (base.startsWith(snapPrefix) && base.endsWith('.bin'))) {
          try {
            await _deleteFileWithWindowsRetry(entity);
          } on FileSystemException catch (e) {
            firstError ??= e;
          }
        }
      }
      if (firstError == null) {
        for (final image in images) {
          await _deleteFileWithWindowsRetry(image);
        }
      }
    } on FileSystemException catch (e) {
      firstError ??= e;
    }
  }
  return firstError;
}

Future<void> _ensureDeletedProjectPurged(
  Directory root,
  String id, {
  bool clearStaleEditsAndSiblings = false,
  bool includeIncrementalDirOnStale = false,
  bool includePacked = true,
  bool includeManifest = true,
}) async {
  final pending = await _isProjectLedgerNeedsPurge(root.path, id);
  if (pending) {
    final err = await _purgeProjectArtifacts(
      root,
      id,
      includeIncrementalDir: true,
    );
    if (err != null) throw err;
    await _setProjectLedgerNeedsPurge(root.path, id, false);
    return;
  }
  if (clearStaleEditsAndSiblings) {
    final err = await _purgeProjectArtifacts(
      root,
      id,
      includeIncrementalDir: includeIncrementalDirOnStale,
      includePacked: includePacked,
      includeManifest: includeManifest,
    );
    if (err != null) throw err;
  }
}

// R16-B1 & R16-B6: Probe that an existing file can actually be replaced BEFORE
// publishing any dependent artifact. Self-rename fails with a sharing violation
// on Windows whenever a foreign handle lacks FILE_SHARE_DELETE, and is a no-op
// otherwise (zero dirty-read window). Retries briefly for transient AV scans.
Future<void> _probeReplaceable(File target) async {
  if (IOOverrides.current != null) return;
  for (var attempt = 1; ; attempt++) {
    try {
      target.renameSync(target.path);
      return;
    } on PathNotFoundException {
      return;
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      if (!Platform.isWindows || (code != 32 && code != 33) || attempt >= 3) {
        rethrow;
      }
      await Future<void>.delayed(Duration(milliseconds: 10 * attempt));
    }
  }
}

// R17-R13-03: Serialize ledger probing with `_withLedgerLock` so concurrent
// same-generation saves never collide between self-rename probes and reads.
Future<void> _probeLedgerWritable(String rootPath) => _withLedgerLock(
      rootPath,
      () async {
        final file = _projectLedgerFile(rootPath);
        if (!file.existsSync()) return;
        await _readLedgerMapLocked(file);
        await _probeReplaceable(file);
      },
    );

Future<int?> readLocalProjectGeneration(String id) async {
  _validateProjectId(id);
  final root = await _projectDirectory();
  final entry = await _readProjectLedgerEntry(root.path, id);
  if (entry == null) return 0;
  if (entry.state == 'deleted') return -1;
  return entry.gen;
}

// R16-B4: Cross-call generation memory. Once this process has committed or
// observed a live generation of a project, any later save that finds a DIFFERENT
// alive generation (deleted + recreated by another flow) is rejected, even when
// the late call captured the new ledger itself.
final Map<String, int> _knownProjectGen = <String, int>{};

String _knownGenKey(String rootPath, String id) =>
    '${_fileQueueKey(rootPath)}|$id';

void _assertKnownGeneration(
  String rootPath,
  String id,
  ({String state, int gen})? live, {
  int? expectedGeneration,
  required String actionLabel,
}) {
  if (expectedGeneration != null) {
    if (expectedGeneration < 0) {
      throw StateError('项目已被删除，旧保存快照$actionLabel已拒绝：$id');
    }
    if (expectedGeneration == 0) {
      if (live != null && (live.state == 'deleted' || live.gen > 1)) {
        throw StateError('项目已重建，旧保存快照$actionLabel已拒绝：$id');
      }
      return;
    }
    if (live == null ||
        live.state == 'deleted' ||
        live.gen != expectedGeneration) {
      throw StateError('项目世代已变更，旧保存快照$actionLabel已拒绝：$id');
    }
    return;
  }
  if (live == null || live.state == 'deleted') return;
  final known = _knownProjectGen[_knownGenKey(rootPath, id)];
  if (known != null && known != live.gen) {
    throw StateError('项目已被其他流程删除重建，旧流程写入已拒绝：$id');
  }
}

void _rememberGeneration(String rootPath, String id, int gen) {
  _knownProjectGen[_knownGenKey(rootPath, id)] = gen;
}

// R16-B6 & R17-B6: Exact ledger restore (no generation increment) preserving
// every untouched project entry even under transient read contention.
Future<void> _restoreProjectLedger(
  String rootPath,
  String projectId,
  ({String state, int gen})? prior,
) =>
    _withLedgerLock(
      rootPath,
      () async {
        final file = _projectLedgerFile(rootPath);
        final map = await _readLedgerMapLocked(file);
        if (prior == null) {
          map.remove(projectId);
        } else {
          map[projectId] = {'state': prior.state, 'gen': prior.gen};
        }
        final tmp = _createExclusiveTempFileSync('${file.path}.tmp');
        try {
          tmp.writeAsStringSync(jsonEncode(map), flush: true);
          try {
            tmp.renameSync(file.path);
          } on FileSystemException {
            await _renameReplacingPreservingTarget(tmp, file);
          }
        } catch (_) {
          try {
            if (tmp.existsSync()) tmp.deleteSync();
          } catch (cleanupError) {
            _deferredCleanup(cleanupError);
          }
          rethrow;
        }
      },
    );

// R17-B1: Lock-free SeqLock + pre-commit snapshot isolation inside
// `.bcs-io-locks/` so concurrent isolates/processes never observe uncommitted
// revisions, names, or covers (even on late-arriving backup locks), without
// taking locks on readers or breaking FakeAsync widget tests.
class _TxnSnapHeader {
  const _TxnSnapHeader({
    required this.state,
    required this.seq,
    required this.pid,
    required this.lockFile,
    required this.isoFile,
    required this.id,
    required this.kind,
    required this.primaryPresent,
    required this.primaryCorrupt,
    required this.primaryFile,
    required this.maxRevision,
    required this.hasThumbnailUpdate,
    required this.thumbPresent,
    required this.thumbFile,
    required this.catalogPresent,
    required this.catalogEntry,
  });

  final String state;
  final int seq;
  final int pid;
  final String lockFile;
  final String? isoFile;
  final String id;
  final String kind;
  final bool primaryPresent;
  final bool primaryCorrupt;
  final String? primaryFile;
  final int? maxRevision;
  final bool hasThumbnailUpdate;
  final bool thumbPresent;
  final String? thumbFile;
  final bool catalogPresent;
  final LocalProjectSummary? catalogEntry;

  bool get isActive => state == 'active';
}

String _txnSnapRootPrefix(String rootPath) =>
    sha256.convert(utf8.encode(_fileQueueKey(rootPath))).toString().substring(0, 16);

File _txnSnapFile(String rootPath, String projectId) {
  final lockDir = _sharedLockDirectoryFor(rootPath, projectsRootPath: rootPath);
  final rHash = _txnSnapRootPrefix(rootPath);
  final pHash = sha256.convert(utf8.encode(projectId)).toString().substring(0, 16);
  return File('${lockDir.path}${Platform.pathSeparator}txnsnap-$rHash-$pHash.snap');
}

({String lockFile, String? isoFile}) _projectOpLockPaths(
  String rootPath,
  String projectId,
) {
  final normalizedKey = 'proj-op:${_fileQueueKey('$rootPath/$projectId')}';
  final digest = sha256.convert(utf8.encode(normalizedKey)).toString();
  final lockDir = _sharedLockDirectoryFor(
    '$rootPath/$projectId',
    projectsRootPath: rootPath,
  );
  if (Platform.isWindows) {
    return (
      lockFile: '${lockDir.path}${Platform.pathSeparator}$digest.lock',
      isoFile: null,
    );
  }
  return (
    lockFile: '${lockDir.path}${Platform.pathSeparator}$digest.pidlock',
    isoFile:
        '${lockDir.path}${Platform.pathSeparator}$digest.iso-${_posixProcessTag()}.excl',
  );
}

Future<void> _writeTxnSnapFile(
  File snapFile,
  Map<String, dynamic> payload,
) async {
  final encoded = utf8.encode(jsonEncode(payload));
  final tmp = await _createExclusiveTempFile('${snapFile.path}.tmp');
  try {
    if (IOOverrides.current == null) {
      tmp.writeAsBytesSync(encoded, flush: true);
      try {
        tmp.renameSync(snapFile.path);
        return;
      } on FileSystemException {
        await _renameReplacingPreservingTarget(tmp, snapFile);
        return;
      }
    } else {
      await tmp.writeAsBytes(encoded, flush: true);
      await _renameReplacingPreservingTarget(tmp, snapFile);
    }
  } catch (_) {
    try {
      if (await tmp.exists()) await tmp.delete();
    } catch (cleanupError) {
      _deferredCleanup(cleanupError);
    }
    rethrow;
  }
}

Future<_TxnSnapHeader?> _readTxnSnapHeader(File snapFile) async {
  final Uint8List raw;
  try {
    raw = await _readBytesWithWindowsRetry(snapFile);
  } on PathNotFoundException {
    return null;
  }
  // R18-③: Never swallow non-ENOENT FileSystemException (e.g. exclusive lock
  // on `.snap`) as absent, which would fall through and expose uncommitted data!
  try {
    final decoded = jsonDecode(utf8.decode(raw));
    if (decoded is! Map<String, dynamic>) return null;
    final state = decoded['state'];
    final seq = decoded['seq'];
    final id = decoded['id'];
    if (state is! String || seq is! int || id is! String) return null;
    LocalProjectSummary? entry;
    final rawEntry = decoded['catalogEntry'];
    if (rawEntry is Map<String, dynamic> && _isValidProjectId(rawEntry['id'])) {
      entry = LocalProjectSummary.fromJson(rawEntry);
    }
    return _TxnSnapHeader(
      state: state,
      seq: seq,
      pid: decoded['pid'] is int ? decoded['pid'] as int : -1,
      lockFile: decoded['lockFile'] is String ? decoded['lockFile'] as String : '',
      isoFile: decoded['isoFile'] is String ? decoded['isoFile'] as String : null,
      id: id,
      kind: decoded['kind'] is String ? decoded['kind'] as String : '',
      primaryPresent: decoded['primaryPresent'] == true,
      primaryCorrupt: decoded['primaryCorrupt'] == true,
      primaryFile:
          decoded['primaryFile'] is String ? decoded['primaryFile'] as String : null,
      maxRevision:
          decoded['maxRevision'] is int ? decoded['maxRevision'] as int : null,
      hasThumbnailUpdate: decoded['hasThumbnailUpdate'] == true,
      thumbPresent: decoded['thumbPresent'] == true,
      thumbFile:
          decoded['thumbFile'] is String ? decoded['thumbFile'] as String : null,
      catalogPresent: decoded['catalogPresent'] == true,
      catalogEntry: entry,
    );
  } catch (_) {
    return null;
  }
}

bool _isTxnOwnerAlive(_TxnSnapHeader header) {
  if (!header.isActive) return false;
  if (IOOverrides.current != null) return true;
  if (Platform.isWindows) {
    if (header.lockFile.isEmpty) return false;
    final lockFile = File(header.lockFile);
    if (!lockFile.existsSync()) return false;
    RandomAccessFile? probe;
    try {
      probe = lockFile.openSync(mode: FileMode.append);
      probe.lockSync(FileLock.exclusive);
      try {
        probe.unlockSync();
      } catch (_) {}
      return false;
    } on FileSystemException {
      return true;
    } finally {
      try {
        probe?.closeSync();
      } catch (_) {}
    }
  }
  if (header.pid == pid) {
    return header.isoFile != null && File(header.isoFile!).existsSync();
  }
  if (header.lockFile.isEmpty) return false;
  final pidLockFile = File(header.lockFile);
  if (!pidLockFile.existsSync()) return false;
  RandomAccessFile? probe;
  try {
    probe = pidLockFile.openSync(mode: FileMode.append);
    probe.lockSync(FileLock.exclusive);
    try {
      probe.unlockSync();
    } catch (_) {}
    return false;
  } on FileSystemException {
    return true;
  } finally {
    try {
      probe?.closeSync();
    } catch (_) {}
  }
}

Future<Map<String, _TxnSnapHeader>> _readAllRootTxnHeaders(
  String rootPath,
) async {
  final lockDir = _sharedLockDirectoryFor(rootPath, projectsRootPath: rootPath);
  final prefix = 'txnsnap-${_txnSnapRootPrefix(rootPath)}-';
  final result = <String, _TxnSnapHeader>{};
  List<FileSystemEntity> entries;
  try {
    entries = lockDir.listSync();
  } on PathNotFoundException {
    return result;
  }
  for (final entity in entries) {
    if (entity is! File) continue;
    final name = p.basename(entity.path);
    if (!name.startsWith(prefix) || !name.endsWith('.snap')) continue;
    final header = await _readTxnSnapHeader(entity);
    if (header != null) {
      result[header.id] = header;
    }
  }
  return result;
}

Future<T> _readWithTxnSnapshot<T>({
  required String rootPath,
  required String projectId,
  required Future<({bool handled, T? value})> Function(_TxnSnapHeader active)
      fromSnapshot,
  required Future<T> Function() fromDisk,
}) async {
  final snapFile = _txnSnapFile(rootPath, projectId);
  for (var attempt = 0; attempt < 24; attempt++) {
    final before = await _readTxnSnapHeader(snapFile);
    if (before != null && _isTxnOwnerAlive(before)) {
      try {
        final res = await fromSnapshot(before);
        if (res.handled) return res.value as T;
      } on PathNotFoundException {
        continue;
      }
    }
    final diskValue = await fromDisk();
    final after = await _readTxnSnapHeader(snapFile);
    if (after != null && _isTxnOwnerAlive(after)) {
      try {
        final res = await fromSnapshot(after);
        if (res.handled) return res.value as T;
      } on PathNotFoundException {
        continue;
      }
    }
    if ((before?.seq ?? 0) == (after?.seq ?? 0)) {
      return diskValue;
    }
  }
  throw FileSystemException('项目事务快照持续竞争，未能取得一致读取视图', snapFile.path);
}

Future<void> _withProjectReadSnapshot({
  required Directory root,
  required String id,
  required String kind,
  File? targetFile,
  String? expectedFormat,
  bool updatesThumbnail = false,
  required Future<void> Function() action,
}) async {
  final snapFile = _txnSnapFile(root.path, id);
  final lockDir = _sharedLockDirectoryFor(root.path, projectsRootPath: root.path);
  final rHash = _txnSnapRootPrefix(root.path);
  final pHash = sha256.convert(utf8.encode(id)).toString().substring(0, 16);
  final nonce = _uniqueNonce();
  File? primaryPreFile;
  File? thumbPreFile;
  var snapActivated = false;
  var activeSeq = 1;
  // R18-⑥: Enter try/finally BEFORE creating any pre-image `.bin` file so an
  // exception during snapshot capture (e.g. locked `.thumbnail-recovery.json`)
  // ALWAYS cleans up `primaryPreFile` and `thumbPreFile`. Also reclaim any
  // orphaned pre-image `.bin` files for this project left behind by an earlier
  // interrupted process (safe because we hold `proj-op(id)` right now).
  try {
    final prevHeader = await _readTxnSnapHeader(snapFile);
    final snapPrefix = 'txnsnap-$rHash-$pHash-';
    try {
      for (final entity in lockDir.listSync()) {
        if (entity is! File) continue;
        final base = p.basename(entity.path);
        if (base.startsWith(snapPrefix) && base.endsWith('.bin')) {
          try {
            await _deleteFileWithWindowsRetry(entity);
          } catch (cleanupError) {
            _deferredCleanup(cleanupError);
          }
        }
      }
    } catch (cleanupError) {
      _deferredCleanup(cleanupError);
    }
    final prevSeq = prevHeader?.seq ?? 0;
    final baseEven = prevSeq.isOdd ? prevSeq + 1 : prevSeq;
    activeSeq = baseEven + 1;

    var primaryPresent = false;
    var primaryCorrupt = false;
    if (targetFile != null && expectedFormat != null) {
      try {
        final existing = await _readProjectPrimaryDisk(
          root,
          id,
          kind,
          targetFile,
          expectedFormat,
          alreadyLocked: true,
        );
        if (existing != null) {
          final pre = File(
            '${lockDir.path}${Platform.pathSeparator}txnsnap-$rHash-$pHash-$nonce-p.bin',
          );
          primaryPreFile = pre;
          if (IOOverrides.current == null) {
            pre.writeAsBytesSync(existing, flush: true);
          } else {
            await pre.writeAsBytes(existing, flush: true);
          }
          primaryPresent = true;
        }
      } on FormatException {
        primaryCorrupt = true;
      }
    }

    int? maxRevision;
    if (kind != 'delete') {
      maxRevision = await _inspectLocalProjectMaxPersistedRevisionDisk(
        root,
        id,
        alreadyLocked: true,
      );
    }

    var thumbPresent = false;
    if (updatesThumbnail) {
      final thumbBytes = await _loadLocalProjectThumbnailDisk(root, id);
      if (thumbBytes != null) {
        final pre = File(
          '${lockDir.path}${Platform.pathSeparator}txnsnap-$rHash-$pHash-$nonce-t.bin',
        );
        thumbPreFile = pre;
        if (IOOverrides.current == null) {
          pre.writeAsBytesSync(thumbBytes, flush: true);
        } else {
          await pre.writeAsBytes(thumbBytes, flush: true);
        }
        thumbPresent = true;
      }
    }

    LocalProjectSummary? catalogEntry;
    try {
      final summaries = await _listLocalProjectsDisk(root);
      catalogEntry = summaries.where((p) => p.id == id).firstOrNull;
    } on FormatException {
      catalogEntry = null;
    }

    final lockPaths = _projectOpLockPaths(root.path, id);
    await _writeTxnSnapFile(snapFile, {
      'state': 'active',
      'seq': activeSeq,
      'pid': pid,
      'lockFile': lockPaths.lockFile,
      'isoFile': lockPaths.isoFile,
      'id': id,
      'kind': kind,
      'primaryPresent': primaryPresent,
      'primaryCorrupt': primaryCorrupt,
      'primaryFile': primaryPreFile?.path,
      'maxRevision': maxRevision,
      'hasThumbnailUpdate': updatesThumbnail,
      'thumbPresent': thumbPresent,
      'thumbFile': thumbPreFile?.path,
      'catalogPresent': catalogEntry != null,
      'catalogEntry': catalogEntry?.toJson(),
    });
    snapActivated = true;
    await action();
  } finally {
    if (snapActivated) {
      try {
        await _writeTxnSnapFile(snapFile, {
          'state': 'idle',
          'seq': activeSeq + 1,
          'id': id,
        });
      } catch (cleanupError) {
        _deferredCleanup(cleanupError);
      }
    }
    for (final tmpBin in [
      if (primaryPreFile != null) primaryPreFile,
      if (thumbPreFile != null) thumbPreFile,
    ]) {
      try {
        await _deleteFileWithWindowsRetry(tmpBin);
      } catch (cleanupError) {
        _deferredCleanup(cleanupError);
      }
    }
  }
}

// R18-④ & R19-④-A: Durable per-incident cross-process recovery marker for
// `catalog.json` written ONLY when `restoreCatalog()` fails under a dual-lock
// compensation rollback. Uses a unique nonce filename so a read-locked older
// marker can NEVER block writing a newer incident's recovery record.
class _CatalogRecovery {
  const _CatalogRecovery({
    required this.file,
    required this.id,
    required this.unconfirmedName,
    required this.unconfirmedUpdatedAt,
    required this.hadPrevious,
    required this.previous,
    this.unconfirmedCatalogSha256,
    this.restoreIfMissing = false,
  });

  final File file;
  final String id;
  final String unconfirmedName;
  final String unconfirmedUpdatedAt;
  final bool hadPrevious;
  final LocalProjectSummary? previous;
  final String? unconfirmedCatalogSha256;
  final bool restoreIfMissing;
}

File _newCatalogRecoveryFile(String rootPath, String id) {
  final lockDir = _sharedLockDirectoryFor(rootPath, projectsRootPath: rootPath);
  final rHash = _txnSnapRootPrefix(rootPath);
  final pHash = sha256.convert(utf8.encode(id)).toString().substring(0, 16);
  return File(
    '${lockDir.path}${Platform.pathSeparator}catrec-$rHash-$pHash-${_uniqueNonce()}.rec',
  );
}

Future<void> _writeCatalogRecovery(
  String rootPath, {
  required String id,
  required String unconfirmedName,
  required DateTime unconfirmedUpdatedAt,
  required LocalProjectSummary? previous,
  String? unconfirmedCatalogSha256,
  bool restoreIfMissing = false,
}) async {
  final recFile = _newCatalogRecoveryFile(rootPath, id);
  await _writeBackupBytes(
      recFile,
      _recoveryBytes(recFile, {
        'id': id,
        'unconfirmedName': unconfirmedName,
        'unconfirmedUpdatedAt': unconfirmedUpdatedAt.toUtc().toIso8601String(),
        'hadPrevious': previous != null,
        'previous': previous?.toJson(),
        if (unconfirmedCatalogSha256 != null)
          'unconfirmedCatalogSha256': unconfirmedCatalogSha256,
        if (restoreIfMissing) 'restoreIfMissing': true,
      }));
}

Future<_CatalogRecovery?> _readCatalogRecovery(
    String rootPath, File recFile) async {
  final Uint8List raw;
  try {
    raw = await _readBytesWithWindowsRetry(recFile);
  } on PathNotFoundException {
    return null;
  }
  final decoded = _decodeRecovery(recFile, raw);
  final id = decoded['id'];
  final name = decoded['unconfirmedName'];
  final updatedAt = decoded['unconfirmedUpdatedAt'];
  final previous = decoded['previous'];
  if (id is! String ||
      !_isValidProjectId(id) ||
      !p
          .basename(recFile.path)
          .startsWith('catrec-${_recoveryPrefix(rootPath, id)}') ||
      name is! String ||
      updatedAt is! String ||
      decoded['hadPrevious'] != (previous != null) ||
      (previous != null &&
          (previous is! Map<String, dynamic> || previous['id'] != id))) {
    throw FileSystemException('目录恢复记录身份不匹配', recFile.path);
  }
  return _CatalogRecovery(
    file: recFile,
    id: id,
    unconfirmedName: name,
    unconfirmedUpdatedAt: updatedAt,
    hadPrevious: previous != null,
    previous: previous == null ? null : LocalProjectSummary.fromJson(previous),
    unconfirmedCatalogSha256: decoded['unconfirmedCatalogSha256'] as String?,
    restoreIfMissing: decoded['restoreIfMissing'] == true,
  );
}

Future<List<_CatalogRecovery>> _readAllCatalogRecoveries(
  String rootPath,
) async {
  final lockDir = _sharedLockDirectoryFor(rootPath, projectsRootPath: rootPath);
  final prefix = 'catrec-${_txnSnapRootPrefix(rootPath)}-';
  final result = <_CatalogRecovery>[];
  List<FileSystemEntity> entries;
  try {
    entries = lockDir.listSync();
  } on PathNotFoundException {
    return result;
  }
  for (final entity in entries) {
    if (entity is! File) continue;
    final base = p.basename(entity.path);
    if (!base.startsWith(prefix) || !base.endsWith('.rec')) continue;
    final rec = await _readCatalogRecovery(rootPath, entity);
    if (rec != null) {
      result.add(rec);
    }
  }
  return result;
}

({List<LocalProjectSummary> projects, bool changed})
    _applyCatalogRecoveriesDetailed(
  List<LocalProjectSummary> projects,
  List<_CatalogRecovery> recoveries, {
  Uint8List? rawCatalogBytes,
}) {
  if (recoveries.isEmpty) return (projects: projects, changed: false);
  final out = <LocalProjectSummary>[];
  var changed = false;
  final presentIds = <String>{};
  for (final item in projects) {
    presentIds.add(item.id);
    final itemIso = item.updatedAt.toUtc().toIso8601String();
    _CatalogRecovery? matched;
    for (final rec in recoveries) {
      if (!rec.restoreIfMissing &&
          rec.id == item.id &&
          rec.unconfirmedName == item.name &&
          rec.unconfirmedUpdatedAt == itemIso) {
        matched = rec;
        break;
      }
    }
    if (matched != null) {
      changed = true;
      if (matched.hadPrevious && matched.previous != null) {
        out.add(matched.previous!);
      }
      continue;
    }
    out.add(item);
  }
  if (rawCatalogBytes != null) {
    String? rawSha;
    for (final rec in recoveries) {
      if (!rec.restoreIfMissing ||
          rec.previous == null ||
          presentIds.contains(rec.id)) {
        continue;
      }
      rawSha ??= sha256.convert(rawCatalogBytes).toString();
      if (rec.unconfirmedCatalogSha256 == rawSha) {
        changed = true;
        presentIds.add(rec.id);
        out.add(rec.previous!);
      }
    }
  }
  if (!changed) return (projects: projects, changed: false);
  out.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  return (projects: out, changed: true);
}

List<LocalProjectSummary> _applyCatalogRecoveries(
  List<LocalProjectSummary> projects,
  List<_CatalogRecovery> recoveries, {
  Uint8List? rawCatalogBytes,
}) =>
    _applyCatalogRecoveriesDetailed(
      projects,
      recoveries,
      rawCatalogBytes: rawCatalogBytes,
    ).projects;

// A unique record is a pending transaction, not a list of rejected hashes.
// Bind the record to its file (root, project, kind and incident) and its fields.
// Retirement, not a different payload digest, permits the next publication.
Uint8List _recoveryBytes(File file, Map<String, dynamic> fields) {
  final digest =
      sha256.convert(utf8.encode(jsonEncode([p.basename(file.path), fields])));
  return utf8
      .encode(jsonEncode({...fields, 'recordSha256': digest.toString()}));
}

Map<String, dynamic> _decodeRecovery(File file, Uint8List bytes) {
  try {
    final fields = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final digest = fields.remove('recordSha256');
    final expected = sha256
        .convert(utf8.encode(jsonEncode([p.basename(file.path), fields])));
    if (digest == expected.toString()) return fields;
  } on Object {
    // Corrupt recovery evidence must never be treated as ENOENT.
  }
  throw FileSystemException('恢复记录损坏或与事务不匹配', file.path);
}

void _deferredCleanup(Object error) {
  developer.log('文件清理受阻，保留现场', name: 'project_store_io', error: error);
}

String _recoveryPrefix(String rootPath, String id) {
  final project = sha256.convert(utf8.encode(id)).toString().substring(0, 16);
  return '${_txnSnapRootPrefix(rootPath)}-$project-';
}

Future<void> _writePrimaryDataRecovery(
  String rootPath, {
  required String id,
  required String kind,
  required Uint8List unconfirmedBytes,
  required Uint8List? confirmedPrimaryBytes,
}) async {
  // Only a valid previous primary triggers backup rotation.
  if (confirmedPrimaryBytes == null) {
    throw StateError('主数据回滚缺少预映像');
  }
  final dir = _sharedLockDirectoryFor(rootPath, projectsRootPath: rootPath);
  final base = p.join(dir.path,
      'datarec-${_recoveryPrefix(rootPath, id)}$kind-${_uniqueNonce()}');
  final prev = File('$base.bin');
  final rec = File('$base.rec');
  await _writeBackupBytes(prev, confirmedPrimaryBytes);
  await _writeBackupBytes(
      rec,
      _recoveryBytes(rec, {
        'id': id,
        'kind': kind,
        'unconfirmedSha256': sha256.convert(unconfirmedBytes).toString(),
        'hadPrevious': true,
        'previousFile': prev.path,
        'previousSha256': sha256.convert(confirmedPrimaryBytes).toString(),
      }));
}

List<File> _primaryRecoveryFiles(String rootPath, String id, String kind) {
  final dir = _sharedLockDirectoryFor(rootPath, projectsRootPath: rootPath);
  final prefix = 'datarec-${_recoveryPrefix(rootPath, id)}$kind-';
  return dir.listSync().whereType<File>().where((file) {
    final name = p.basename(file.path);
    return name.startsWith(prefix) &&
        (name.endsWith('.rec') || name.endsWith('.bin'));
  }).toList();
}

// Called under proj-op only. A pending pair always means "restore previous".
// A reader may use the verified bytes while replacement/retirement is blocked;
// a writer must finish BOTH steps before publishing even a different revision.
Future<Uint8List?> _healPrimaryDataRecoveryLocked(
  Directory root,
  String id,
  String kind,
  File file, {
  bool forRead = false,
}) async {
  final files = _primaryRecoveryFiles(root.path, id, kind);
  if (files.isEmpty) return null;
  if (forRead &&
      (await _readProjectLedgerEntry(root.path, id))?.state == 'deleted') {
    // Do not recreate a physical file during a pending tombstone purge.
    return null;
  }
  final records = files.where((f) => f.path.endsWith('.rec'));
  if (records.length > 1) {
    throw FileSystemException('存在冲突的主数据恢复记录', file.path);
  }
  final rec = records.firstOrNull;
  Uint8List? current;
  try {
    current = await _readBytesWithWindowsRetry(file);
  } on PathNotFoundException {
    current = null;
  }
  final format = kind == 'packed'
      ? 'bubble-caption-studio'
      : 'bubble-caption-studio-$kind';
  if (rec == null) {
    // Interrupted retirement after unlinking .rec. Never discard a lone
    // pre-image if the primary differs (the record itself may have been lost).
    for (final orphan in files) {
      if (current == null ||
          !_isValidJsonFormatBytes(current, format) ||
          !_sameBytes(current, await _readBytesWithWindowsRetry(orphan))) {
        throw FileSystemException('预映像缺少可验证的恢复记录', orphan.path);
      }
      try {
        await _deleteFileWithWindowsRetry(orphan);
      } on FileSystemException catch (error) {
        if (!forRead) rethrow;
        _deferredCleanup(error);
      }
    }
    return current;
  }
  final fields = _decodeRecovery(rec, await _readBytesWithWindowsRetry(rec));
  final prev = File(p.setExtension(rec.path, '.bin'));
  if (fields['id'] != id ||
      fields['kind'] != kind ||
      fields['hadPrevious'] != true ||
      fields['previousFile'] != prev.path ||
      files.any((f) => f.path != rec.path && f.path != prev.path)) {
    throw FileSystemException('项目恢复记录身份不匹配', rec.path);
  }
  final confirmed = await _readBytesWithWindowsRetry(prev);
  if (sha256.convert(confirmed).toString() != fields['previousSha256'] ||
      !_isValidJsonFormatBytes(confirmed, format)) {
    throw FileSystemException('项目主数据恢复预映像校验失败', prev.path);
  }
  final restored = current != null && _sameBytes(current, confirmed);
  if (!restored &&
      current != null &&
      sha256.convert(current).toString() != fields['unconfirmedSha256'] &&
      _isValidJsonFormatBytes(current, format)) {
    throw FileSystemException('主数据与待恢复事务不匹配', file.path);
  }
  try {
    if (!restored) {
      if (!file.parent.existsSync()) file.parent.createSync(recursive: true);
      await _writeBackupBytes(file, confirmed);
    }
    await _probeReplaceable(prev);
    await _deleteFileWithWindowsRetry(rec);
    await _deleteFileWithWindowsRetry(prev);
  } on FileSystemException catch (error) {
    if (!forRead) rethrow;
    _deferredCleanup(error);
  }
  return confirmed;
}

Future<Uint8List?> _readProjectPrimaryDisk(
  Directory root,
  String id,
  String kind,
  File file,
  String expectedFormat, {
  bool alreadyLocked = false,
}) async {
  // Normal reads are protected by the surrounding transaction sequence check.
  // If there is recovery work, resolve it and take the view under one lock so
  // another healer can never unlink a pre-image between lookup and use.
  Future<Uint8List?> readLocked() async {
    if (_primaryRecoveryFiles(root.path, id, kind).isEmpty) {
      return _readJsonArtifact(file, expectedFormat);
    }
    return _healPrimaryDataRecoveryLocked(root, id, kind, file, forRead: true);
  }

  if (alreadyLocked) return readLocked();
  if (_primaryRecoveryFiles(root.path, id, kind).isNotEmpty) {
    return _withProjectOpLock(root.path, id, readLocked);
  }
  return _readJsonArtifact(file, expectedFormat);
}

// R19-⑤-B: Durable pending orphan cleanup markers for failed migration rollback
// when a newly created `migration-history/version-*.json` could not be deleted
// immediately due to a concurrent Windows handle. Reclaimed on first cold read.
Future<void> _writeMigrationCleanupRecord(
  String rootPath, {
  required String id,
  required bool hadHistoryDir,
  required List<String> orphanFiles,
}) async {
  if (orphanFiles.isEmpty) return;
  final lockDir = _sharedLockDirectoryFor(rootPath, projectsRootPath: rootPath);
  final rHash = _txnSnapRootPrefix(rootPath);
  final pHash = sha256.convert(utf8.encode(id)).toString().substring(0, 16);
  final recFile = File(
    '${lockDir.path}${Platform.pathSeparator}migrec-$rHash-$pHash-${_uniqueNonce()}.rec',
  );
  await _writeBackupBytes(
      recFile,
      _recoveryBytes(recFile, {
        'id': id,
        'hadHistoryDir': hadHistoryDir,
        'orphanFiles': orphanFiles,
      }));
}

Future<Set<String>> _migrationReferences(File catalog) async {
  final ids = <String>{};
  for (final file in [catalog, File('${catalog.path}.bak')]) {
    final Uint8List raw;
    try {
      raw = await _readBytesWithWindowsRetry(file);
    } on PathNotFoundException {
      continue;
    }
    final versions = _tryParseVersionCatalogBytes(raw);
    if (versions == null) {
      throw FileSystemException('无法确认迁移目录引用，已保留原快照', file.path);
    }
    ids.addAll(versions.map((v) => v.id));
  }
  return ids;
}

Future<void> _reclaimPendingMigrationOrphans(
  Directory root,
  String id, {
  bool alreadyHoldingProjectOpLock = false,
}) async {
  final lockDir = _sharedLockDirectoryFor(root.path, projectsRootPath: root.path);
  final rHash = _txnSnapRootPrefix(root.path);
  final pHash = sha256.convert(utf8.encode(id)).toString().substring(0, 16);
  final prefix = 'migrec-$rHash-$pHash-';
  List<FileSystemEntity> entries;
  try {
    entries = lockDir.listSync();
  } on PathNotFoundException {
    return;
  }
  final recFiles = <File>[
    for (final entity in entries)
      if (entity is File &&
          p.basename(entity.path).startsWith(prefix) &&
          p.basename(entity.path).endsWith('.rec'))
        entity,
  ];
  if (recFiles.isEmpty) return;

  Future<void> reclaimBody() async {
    final historyDir = await _historyDirectory(id, permanent: true);
    final catFile =
        File('${historyDir.path}${Platform.pathSeparator}catalog.json');
    final referencedIds = await _migrationReferences(catFile);
    for (final recFile in recFiles) {
      final Uint8List raw;
      try {
        raw = await _readBytesWithWindowsRetry(recFile);
      } on PathNotFoundException {
        continue;
      }
      final decoded = _decodeRecovery(recFile, raw);
      final hadHistoryDir = decoded['hadHistoryDir'] == true;
      final rawFiles = decoded['orphanFiles'];
      final snapshotName =
          RegExp(r'^version-(?:\d+-)?[a-f0-9]{64}\.json(?:\.bak)?$');
      if (decoded['id'] != id ||
          decoded['hadHistoryDir'] is! bool ||
          rawFiles is! List ||
          rawFiles.isEmpty ||
          rawFiles.any((f) => f is! String || !snapshotName.hasMatch(f))) {
        throw FileSystemException('迁移待清理记录损坏', recFile.path);
      }
      var allCleared = true;
      for (final item in rawFiles.cast<String>()) {
        final versionId = item
            .replaceFirst(RegExp(r'\.json\.bak$'), '')
            .replaceFirst(RegExp(r'\.json$'), '');
        if (referencedIds.contains(versionId)) continue;
        final target = File('${historyDir.path}${Platform.pathSeparator}$item');
        try {
          await _deleteFileWithWindowsRetry(target);
        } on FileSystemException catch (error) {
          _deferredCleanup(error);
          allCleared = false;
        }
      }
      if (allCleared) {
        try {
          if (!hadHistoryDir &&
              historyDir.existsSync() &&
              historyDir.listSync().isEmpty) {
            historyDir.deleteSync();
          }
          final parentDir = historyDir.parent;
          if (parentDir.existsSync() && parentDir.listSync().isEmpty) {
            final ledgerEntry = await _readProjectLedgerEntry(root.path, id);
            if (ledgerEntry?.state == 'deleted') parentDir.deleteSync();
          }
          await _deleteFileWithWindowsRetry(recFile);
        } on FileSystemException catch (error) {
          _deferredCleanup(error);
        }
      }
    }
  }

  if (alreadyHoldingProjectOpLock) {
    await reclaimBody();
  } else {
    await _withProjectOpLock(root.path, id, reclaimBody);
  }
}

Future<void> _reclaimAllPendingMigrationOrphans(Directory root) async {
  final lockDir = _sharedLockDirectoryFor(root.path, projectsRootPath: root.path);
  final prefix = 'migrec-${_txnSnapRootPrefix(root.path)}-';
  List<FileSystemEntity> entries;
  try {
    entries = lockDir.listSync();
  } on PathNotFoundException {
    return;
  }
  final ids = <String>{};
  for (final entity in entries) {
    if (entity is! File) continue;
    final base = p.basename(entity.path);
    if (!base.startsWith(prefix) || !base.endsWith('.rec')) continue;
    final Uint8List raw;
    try {
      raw = await _readBytesWithWindowsRetry(entity);
    } on PathNotFoundException {
      continue;
    }
    final id = _decodeRecovery(entity, raw)['id'];
    if (!_isValidProjectId(id) ||
        !base
            .startsWith('migrec-${_recoveryPrefix(root.path, id as String)}')) {
      throw FileSystemException('迁移待清理记录身份不匹配', entity.path);
    }
    ids.add(id);
  }
  for (final id in ids) {
    await _reclaimPendingMigrationOrphans(root, id);
  }
}

File _thumbnailRecoveryFile(Directory thumbDir) =>
    File('${thumbDir.path}${Platform.pathSeparator}.thumbnail-recovery.json');

Future<Map<String, dynamic>?> _readThumbnailRecovery(Directory thumbDir) async {
  final recFile = _thumbnailRecoveryFile(thumbDir);
  final Uint8List raw;
  try {
    raw = await _readBytesWithWindowsRetry(recFile);
  } on PathNotFoundException {
    return null;
  }
  // R18-B7: Propagate non-ENOENT FileSystemException (e.g. Windows exclusive
  // byte-range lock errno 33) instead of treating the marker as absent and
  // exposing/rotating an unconfirmed failed thumbnail.
  try {
    final decoded = jsonDecode(utf8.decode(raw));
    if (decoded is Map<String, dynamic>) return decoded;
  } catch (_) {
    // Confirmed corrupt JSON marker falls back safely.
  }
  return null;
}

Future<void> _writeThumbnailRecovery(
  Directory thumbDir, {
  required String? unconfirmedSha256,
  required bool unconfirmedCleared,
  required Uint8List? confirmedPrimary,
  required Uint8List? confirmedBackup,
}) async {
  if (!thumbDir.existsSync()) thumbDir.createSync(recursive: true);
  final recFile = _thumbnailRecoveryFile(thumbDir);
  final payload = Uint8List.fromList(utf8.encode(jsonEncode({
    'unconfirmedSha256': unconfirmedSha256,
    'unconfirmedCleared': unconfirmedCleared,
    'confirmedBase64':
        confirmedPrimary != null ? base64Encode(confirmedPrimary) : null,
    'confirmedBackupBase64':
        confirmedBackup != null ? base64Encode(confirmedBackup) : null,
  })));
  await _writeBackupBytes(recFile, payload);
}

// R17-B7: Before reading or rotating a thumbnail after a previous compound
// rollback failure, heal any unconfirmed cover left on disk back to its last
// confirmed state so a failed cover can NEVER rotate into `thumbnail.bin.bak`.
Future<void> _healUnconfirmedThumbnailIfNeeded(
  Directory root,
  String id,
) async {
  final thumbDir = Directory('${root.path}${Platform.pathSeparator}$id');
  final rec = await _readThumbnailRecovery(thumbDir);
  if (rec == null) return;
  final thumbFile = File('${thumbDir.path}${Platform.pathSeparator}thumbnail.bin');
  final thumbBakFile = File('${thumbFile.path}.bak');
  final unconfirmedSha = rec['unconfirmedSha256'] as String?;
  final unconfirmedCleared = rec['unconfirmedCleared'] == true;
  final confirmedB64 = rec['confirmedBase64'] as String?;
  final confirmedBakB64 = rec['confirmedBackupBase64'] as String?;
  Uint8List? current;
  try {
    current = await _readBytesWithWindowsRetry(thumbFile);
  } on PathNotFoundException {
    current = null;
  }
  final primaryNeedsHeal = (unconfirmedSha != null &&
          current != null &&
          sha256.convert(current).toString() == unconfirmedSha) ||
      (unconfirmedCleared && current == null && confirmedB64 != null);
  if (primaryNeedsHeal) {
    if (confirmedB64 != null) {
      if (!thumbDir.existsSync()) thumbDir.createSync(recursive: true);
      await _writeBackupBytes(thumbFile, base64Decode(confirmedB64));
    } else if (current != null) {
      await _deleteFileWithWindowsRetry(thumbFile);
    }
  }
  Uint8List? currentBak;
  try {
    currentBak = await _readBytesWithWindowsRetry(thumbBakFile);
  } on PathNotFoundException {
    currentBak = null;
  }
  final bakNeedsHeal = (unconfirmedSha != null &&
          currentBak != null &&
          sha256.convert(currentBak).toString() == unconfirmedSha) ||
      (unconfirmedCleared && currentBak == null && confirmedBakB64 != null);
  if (bakNeedsHeal) {
    if (confirmedBakB64 != null) {
      if (!thumbDir.existsSync()) thumbDir.createSync(recursive: true);
      await _writeBackupBytes(thumbBakFile, base64Decode(confirmedBakB64));
    } else if (currentBak != null) {
      await _deleteFileWithWindowsRetry(thumbBakFile);
    }
  }
  await _deleteFileWithWindowsRetry(_thumbnailRecoveryFile(thumbDir));
}

// Runs [commitBody]; if it fails after the ledger was published, restore the
// prior ledger (aggregating any restore failure) so a failed recreate never
// leaves an "alive" project without data.
Future<void> _commitWithLedgerRollback({
  required String rootPath,
  required String id,
  required ({String state, int gen})? priorLedger,
  required bool ledgerBumped,
  required int gen,
  required Future<void> Function() commitBody,
}) async {
  try {
    await commitBody();
  } catch (commitError) {
    if (ledgerBumped) {
      try {
        await _restoreProjectLedger(rootPath, id, priorLedger);
      } catch (restoreError) {
        throw FileSystemException(
          '保存失败且世代账本回滚受阻：$commitError / $restoreError',
          rootPath,
        );
      }
    }
    rethrow;
  }
  _rememberGeneration(rootPath, id, gen);
}

Future<T> _withProjectOpLock<T>(
  String rootPath,
  String projectId,
  Future<T> Function() action,
) =>
    _serializeFileWrite(
      'proj-op:$rootPath:$projectId',
      () => _withCrossProcessFileLock(
        '$rootPath/$projectId',
        namespace: 'proj-op',
        projectsRootPath: rootPath,
        action,
      ),
    );

Future<void> _preflightCatalogReadable(Directory root) async {
  final catalogFile = File('${root.path}${Platform.pathSeparator}catalog.json');
  try {
    await _readBytesWithWindowsRetry(catalogFile);
  } on PathNotFoundException {
    // Absent catalog is valid for first write.
  }
}

Future<void> _deleteFileWithWindowsRetry(
  File target, {
  int maxAttempts = 8,
}) async {
  for (var attempt = 1; ; attempt++) {
    try {
      await target.delete();
      return;
    } on PathNotFoundException {
      return;
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      if (!Platform.isWindows ||
          (code != 32 && code != 33) ||
          attempt >= maxAttempts) {
        rethrow;
      }
      await Future<void>.delayed(Duration(milliseconds: 15 * attempt));
    }
  }
}

Future<void> _deleteDirectoryWithWindowsRetry(Directory target) async {
  for (var attempt = 1; ; attempt++) {
    try {
      await target.delete(recursive: true);
      if (FileSystemEntity.typeSync(target.path) ==
          FileSystemEntityType.notFound) {
        return;
      }
      if (attempt >= 12) {
        throw FileSystemException('递归删除后目录仍存在', target.path);
      }
      await Future<void>.delayed(Duration(milliseconds: 15 * attempt));
    } on PathNotFoundException {
      // R16-B5: A recursive delete can surface ENOENT when a child vanishes or
      // is renamed concurrently while the directory itself still exists. Only
      // treat it as success when the directory is verifiably gone.
      if (FileSystemEntity.typeSync(target.path) ==
          FileSystemEntityType.notFound) {
        return;
      }
      if (attempt >= 12) {
        throw FileSystemException('递归删除后目录仍存在', target.path);
      }
      await Future<void>.delayed(Duration(milliseconds: 15 * attempt));
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      final retryable = Platform.isWindows
          ? (code == 32 || code == 33 || code == 145)
          : (code == 39 || code == 66);
      if (!retryable || attempt >= 12) {
        rethrow;
      }
      await Future<void>.delayed(Duration(milliseconds: 15 * attempt));
    }
  }
}

List<String> _extractManifestReferencedPageIds(Uint8List manifestBytes) {
  try {
    final decoded = jsonDecode(utf8.decode(manifestBytes));
    if (decoded is! Map<String, dynamic>) return const [];
    final pages = decoded['pages'];
    if (pages is! List) return const [];
    final ids = <String>[];
    for (final p in pages) {
      if (p is Map<String, dynamic> && p['pageId'] is String) {
        final pid = p['pageId'] as String;
        if (pid.isNotEmpty) ids.add(pid);
      }
    }
    return ids;
  } catch (_) {
    return const [];
  }
}

List<String> _extractManifestReferencedAssetIds(Uint8List manifestBytes) {
  try {
    final decoded = jsonDecode(utf8.decode(manifestBytes));
    if (decoded is! Map<String, dynamic>) return const [];
    final ids = <String>{};
    final fontAssets = decoded['fontAssets'];
    if (fontAssets is Map) {
      for (final value in fontAssets.values) {
        if (value is String && value.isNotEmpty) ids.add(value);
      }
    }
    final pages = decoded['pages'];
    if (pages is List) {
      for (final page in pages) {
        if (page is! Map<String, dynamic>) continue;
        final placedImages = page['placedImages'];
        if (placedImages is! List) continue;
        for (final item in placedImages) {
          if (item is! Map<String, dynamic>) continue;
          final inlineBytes = item['bytes'];
          if (inlineBytes is String && inlineBytes.isNotEmpty) continue;
          final assetId = item['id'];
          if (assetId is String && assetId.isNotEmpty) ids.add(assetId);
        }
      }
    }
    return ids.toList(growable: false);
  } catch (_) {
    return const [];
  }
}

Future<T> _serializeCatalogOp<T>(
  Future<T> Function() action, {
  Directory? root,
}) async {
  final rootPath = (root ?? await _projectDirectory()).path;
  final previous = _catalogWriteQueues[rootPath] ?? Future<void>.value();
  final completer = Completer<T>();
  late final Future<void> current;
  current = previous.then((_) async {
    try {
      completer.complete(await action());
    } catch (error, stack) {
      completer.completeError(error, stack);
    } finally {
      if (identical(_catalogWriteQueues[rootPath], current)) {
        _catalogWriteQueues.remove(rootPath);
      }
    }
  });
  _catalogWriteQueues[rootPath] = current;
  return completer.future;
}

String _storageName(String value) {
  if (value.isEmpty || value == '.' || value == '..') {
    throw ArgumentError.value(value, 'storage identifier');
  }
  return value.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
}

final RegExp _strictProjectIdRe = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]*$');
final RegExp _windowsReservedNameRe =
    RegExp(r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)', caseSensitive: false);

bool _isValidProjectId(Object? value) =>
    value is String &&
    _strictProjectIdRe.hasMatch(value) &&
    !value.contains('..') &&
    !value.endsWith('.') &&
    !_windowsReservedNameRe.hasMatch(value);

void _validateProjectId(String id) {
  if (!_isValidProjectId(id)) {
    throw ArgumentError.value(
        id, 'project id', 'Unsafe project storage identifier');
  }
}

Future<Directory> _incrementalDirectory(String id, {Directory? root}) async {
  _validateProjectId(id);
  final base = root ?? await _projectDirectory();
  return Directory(
    '${base.path}${Platform.pathSeparator}${_storageName(id)}',
  );
}

Future<Uint8List?> loadLocalProjectManifest(String id) async {
  _validateProjectId(id);
  final root = await _projectDirectory();
  final directory = await _incrementalDirectory(id, root: root);
  final file = File('${directory.path}${Platform.pathSeparator}manifest.json');
  return _readWithTxnSnapshot<Uint8List?>(
    rootPath: root.path,
    projectId: id,
    fromSnapshot: (active) async {
      if (active.kind != 'manifest') return (handled: false, value: null);
      if (active.primaryCorrupt) {
        throw FormatException('项目主数据及备份无法通过格式校验：${file.path}');
      }
      if (!active.primaryPresent || active.primaryFile == null) {
        return (handled: true, value: null);
      }
      final bytes = await _readBytesWithWindowsRetry(File(active.primaryFile!));
      return (handled: true, value: bytes);
    },
    fromDisk: () => _readProjectPrimaryDisk(
      root,
      id,
      'manifest',
      file,
      'bubble-caption-studio-manifest',
    ),
  );
}

Future<Uint8List> loadLocalProjectImage(String id, String pageId) async {
  final directory = await _incrementalDirectory(id);
  return File(
    '${directory.path}${Platform.pathSeparator}images${Platform.pathSeparator}${_storageName(pageId)}.bin',
  ).readAsBytes();
}

Future<Uint8List> loadLocalProjectAsset(String id, String assetId) async {
  final directory = await _incrementalDirectory(id);
  return File(
    '${directory.path}${Platform.pathSeparator}assets${Platform.pathSeparator}${_storageName(assetId)}.bin',
  ).readAsBytes();
}

Future<void> saveLocalProjectImage(
  String id,
  String pageId,
  Uint8List bytes, {
  int? expectedGeneration,
}) async {
  final root = await _projectDirectory();
  final entryLedger = await _readProjectLedgerEntry(root.path, id);
  final directory = await _incrementalDirectory(id, root: root);
  final images = Directory(
    '${directory.path}${Platform.pathSeparator}images',
  );
  final targetFile = File(
    '${images.path}${Platform.pathSeparator}${_storageName(pageId)}.bin',
  );
  await _withProjectOpLock(root.path, id, () async {
    final liveLedger = await _readProjectLedgerEntry(root.path, id);
    if (entryLedger?.state != 'deleted' || expectedGeneration != null) {
      if (liveLedger != null && liveLedger.state == 'deleted') {
        throw StateError('项目已被删除，已拒绝写入图片：$id');
      }
      if (expectedGeneration == null) {
        if (entryLedger != null &&
            (liveLedger == null || liveLedger.gen != entryLedger.gen)) {
          throw StateError('项目已重建，旧世代图片写入已拒绝：$id');
        }
        if (entryLedger == null && liveLedger != null && liveLedger.gen > 1) {
          throw StateError('项目已重建，旧世代图片写入已拒绝：$id');
        }
      }
      _assertKnownGeneration(
        root.path,
        id,
        liveLedger,
        expectedGeneration: expectedGeneration,
        actionLabel: '图片写入',
      );
    } else {
      // Explicit post-delete staging write for recreating an ID (`R14-03`/`R14-04`):
      // allow writing the image ONLY if still at the exact same deleted generation,
      // and NEVER unilaterally flip `deleted` -> `alive` (only a complete manifest
      // or packed save may publish the new generation!).
      if (liveLedger == null ||
          liveLedger.state != 'deleted' ||
          liveLedger.gen != entryLedger!.gen) {
        throw StateError('项目世代已变更，旧图片写入已拒绝：$id');
      }
      await _ensureDeletedProjectPurged(root, id);
    }
    final imageBumped = entryLedger?.state != 'deleted' && liveLedger == null;
    int? imageGen = liveLedger?.gen;
    // R16-B6: publish ledger (`staging`) BEFORE creating dirs or writing bytes
    // so a locked ledger leaves zero files/folders AND an orphan edits call
    // cannot publish an empty project before manifest/packed succeeds.
    if (imageBumped) {
      imageGen = await _updateProjectLedgerEntry(
        root.path,
        id,
        state: 'staging',
      );
    }
    final createdDir = !images.existsSync();
    try {
      if (createdDir) images.createSync(recursive: true);
      await _writeAsset(targetFile, bytes, projectsRootPath: root.path);
    } catch (writeErr) {
      if (createdDir) {
        try {
          if (images.existsSync() && images.listSync().isEmpty) {
            images.deleteSync();
          }
          if (directory.existsSync() && directory.listSync().isEmpty) {
            directory.deleteSync();
          }
        } catch (cleanupError) {
          _deferredCleanup(cleanupError);
        }
      }
      if (imageBumped) {
        try {
          await _restoreProjectLedger(root.path, id, null);
        } catch (restoreErr) {
          throw FileSystemException(
            '原图写入失败且世代账本回滚受阻：$writeErr / $restoreErr',
            targetFile.path,
          );
        }
      }
      rethrow;
    }
    if (imageGen != null && liveLedger?.state != 'deleted') {
      _rememberGeneration(root.path, id, imageGen);
    }
  });
}

Future<void> saveLocalProjectAsset(
  String id,
  String assetId,
  Uint8List bytes, {
  int? expectedGeneration,
}) async {
  final root = await _projectDirectory();
  final entryLedger = await _readProjectLedgerEntry(root.path, id);
  final directory = await _incrementalDirectory(id, root: root);
  final assets = Directory(
    '${directory.path}${Platform.pathSeparator}assets',
  );
  final targetFile = File(
    '${assets.path}${Platform.pathSeparator}${_storageName(assetId)}.bin',
  );
  await _withProjectOpLock(root.path, id, () async {
    final liveLedger = await _readProjectLedgerEntry(root.path, id);
    if (entryLedger?.state != 'deleted' || expectedGeneration != null) {
      if (liveLedger != null && liveLedger.state == 'deleted') {
        throw StateError('项目已被删除，已拒绝写入素材：$id');
      }
      if (expectedGeneration == null) {
        if (entryLedger != null &&
            (liveLedger == null || liveLedger.gen != entryLedger.gen)) {
          throw StateError('项目已重建，旧世代素材写入已拒绝：$id');
        }
        if (entryLedger == null && liveLedger != null && liveLedger.gen > 1) {
          throw StateError('项目已重建，旧世代素材写入已拒绝：$id');
        }
      }
      _assertKnownGeneration(
        root.path,
        id,
        liveLedger,
        expectedGeneration: expectedGeneration,
        actionLabel: '素材写入',
      );
    } else {
      if (liveLedger == null ||
          liveLedger.state != 'deleted' ||
          liveLedger.gen != entryLedger!.gen) {
        throw StateError('项目世代已变更，旧素材写入已拒绝：$id');
      }
      await _ensureDeletedProjectPurged(root, id);
    }
    final assetBumped = entryLedger?.state != 'deleted' && liveLedger == null;
    int? assetGen = liveLedger?.gen;
    if (assetBumped) {
      assetGen = await _updateProjectLedgerEntry(
        root.path,
        id,
        state: 'staging',
      );
    }
    final createdDir = !assets.existsSync();
    try {
      if (createdDir) assets.createSync(recursive: true);
      await _writeAsset(targetFile, bytes, projectsRootPath: root.path);
    } catch (writeErr) {
      if (createdDir) {
        try {
          if (assets.existsSync() && assets.listSync().isEmpty) {
            assets.deleteSync();
          }
          if (directory.existsSync() && directory.listSync().isEmpty) {
            directory.deleteSync();
          }
        } catch (cleanupError) {
          _deferredCleanup(cleanupError);
        }
      }
      if (assetBumped) {
        try {
          await _restoreProjectLedger(root.path, id, null);
        } catch (restoreErr) {
          throw FileSystemException(
            '素材写入失败且世代账本回滚受阻：$writeErr / $restoreErr',
            targetFile.path,
          );
        }
      }
      rethrow;
    }
    if (assetGen != null && liveLedger?.state != 'deleted') {
      _rememberGeneration(root.path, id, assetGen);
    }
  });
}

Future<Uint8List?> _loadLocalProjectThumbnailDisk(
  Directory root,
  String id,
) async {
  final directory = await _incrementalDirectory(id, root: root);
  final thumbFile =
      File('${directory.path}${Platform.pathSeparator}thumbnail.bin');
  final rec = await _readThumbnailRecovery(directory);
  Uint8List? diskBytes;
  try {
    diskBytes = await _readBytesWithWindowsRetry(thumbFile);
  } on PathNotFoundException {
    diskBytes = null;
  }
  if (rec != null) {
    final unconfirmedSha = rec['unconfirmedSha256'] as String?;
    final unconfirmedCleared = rec['unconfirmedCleared'] == true;
    final confirmedB64 = rec['confirmedBase64'] as String?;
    final matchesUnconfirmed = (unconfirmedSha != null &&
            diskBytes != null &&
            sha256.convert(diskBytes).toString() == unconfirmedSha) ||
        (unconfirmedCleared && diskBytes == null);
    if (matchesUnconfirmed) {
      return confirmedB64 != null ? base64Decode(confirmedB64) : null;
    }
  }
  if (diskBytes != null) {
    return diskBytes;
  }
  final projects = await _listLocalProjectsDisk(root);
  final match = projects.where((p) => p.id == id).firstOrNull;
  if (match?.thumbnailBase64 != null && match!.thumbnailBase64!.isNotEmpty) {
    try {
      return base64Decode(match.thumbnailBase64!);
    } catch (_) {
      return null;
    }
  }
  return null;
}

Future<Uint8List?> loadLocalProjectThumbnail(String id) async {
  _validateProjectId(id);
  final root = await _projectDirectory();
  return _readWithTxnSnapshot<Uint8List?>(
    rootPath: root.path,
    projectId: id,
    fromSnapshot: (active) async {
      if (!active.hasThumbnailUpdate) return (handled: false, value: null);
      if (!active.thumbPresent || active.thumbFile == null) {
        return (handled: true, value: null);
      }
      final bytes = await _readBytesWithWindowsRetry(File(active.thumbFile!));
      return (handled: true, value: bytes);
    },
    fromDisk: () => _loadLocalProjectThumbnailDisk(root, id),
  );
}

Future<void> deleteLocalProjectAsset(String id, String assetId) async {
  final directory = await _incrementalDirectory(id);
  final file = File(
    '${directory.path}${Platform.pathSeparator}assets${Platform.pathSeparator}${_storageName(assetId)}.bin',
  );
  if (await file.exists()) await file.delete();
  final bak = File('${file.path}.bak');
  if (await bak.exists()) await bak.delete();
}

// R14-01 & R14-06: Atomically publish catalog entry + thumbnail while the
// caller holds `proj-op(id)` and `write(primaryFile)` and BEFORE rotating
// `primary.bak`. Returns a compensation rollback callback invoked if rotating
// `primary.bak` subsequently fails.
Future<Future<void> Function()> _publishCatalogAndThumbnailLocked({
  required Directory root,
  required String id,
  required String name,
  required String? thumbnailBase64,
}) async {
  Uint8List? decodedThumb;
  if (thumbnailBase64 != null && thumbnailBase64.isNotEmpty) {
    decodedThumb = base64Decode(thumbnailBase64);
  }
  final thumbDir = Directory('${root.path}${Platform.pathSeparator}$id');
  final thumbFile = File('${thumbDir.path}${Platform.pathSeparator}thumbnail.bin');
  final thumbBakFile = File('${thumbFile.path}.bak');
  final catalogFile = File('${root.path}${Platform.pathSeparator}catalog.json');
  final catalogBakFile = File('${catalogFile.path}.bak');
  Uint8List? prevThumbBytes;
  Uint8List? prevThumbBakBytes;
  if (thumbnailBase64 != null) {
    // R17-B7: Heal any unconfirmed cover left by a previous compound rollback
    // failure BEFORE snapshotting `prevThumbBytes` or rotating `.bak`.
    await _healUnconfirmedThumbnailIfNeeded(root, id);
    try {
      prevThumbBytes = await _readBytesWithWindowsRetry(thumbFile);
    } on PathNotFoundException {
      prevThumbBytes = null;
    }
    try {
      prevThumbBakBytes = await _readBytesWithWindowsRetry(thumbBakFile);
    } on PathNotFoundException {
      prevThumbBakBytes = null;
    }
    // R16-B1/B2: Probe cover & catalog replaceability BEFORE mutating either,
    // preventing dirty cover/catalog visibility on locked handles.
    await _probeReplaceable(thumbFile);
    await _probeReplaceable(thumbBakFile);
  }
  await _probeReplaceable(catalogFile);
  await _probeReplaceable(catalogBakFile);
  LocalProjectSummary? previousSummary;
  final publishedUpdatedAt = DateTime.now().toUtc();
  await _mutateProjectCatalog(
    (projects) {
      previousSummary = projects.where((project) => project.id == id).firstOrNull;
      return [
        LocalProjectSummary(
          id: id,
          name: name,
          updatedAt: publishedUpdatedAt,
          hasData: true,
          thumbnailBase64: thumbnailBase64 == ''
              ? null
              : (thumbnailBase64 ?? previousSummary?.thumbnailBase64),
        ),
        for (final project in projects)
          if (project.id != id) project,
      ];
    },
    root: root,
  );
  Future<void> restoreCatalog() async {
    await _mutateProjectCatalog(
      (projects) => [
        if (previousSummary != null) previousSummary!,
        for (final project in projects)
          if (project.id != id) project,
      ],
      root: root,
      syncBackup: true,
      compensating: true,
    );
  }

  Future<void> restoreThumb() async {
    if (thumbnailBase64 == null) return;
    final thumbErrors = <String>[];
    var primaryFailed = false;
    var bakFailed = false;
    try {
      Uint8List? current;
      try {
        current = await _readBytesWithWindowsRetry(thumbFile);
      } on PathNotFoundException {
        current = null;
      }
      if (prevThumbBytes != null) {
        if (current == null || !_sameBytes(current, prevThumbBytes)) {
          if (!thumbDir.existsSync()) thumbDir.createSync(recursive: true);
          await _writeBackupBytes(thumbFile, prevThumbBytes);
        }
      } else if (current != null) {
        await _deleteFileWithWindowsRetry(thumbFile);
      }
    } catch (e) {
      primaryFailed = true;
      thumbErrors.add('主封面 ${thumbFile.path}：$e');
    }
    try {
      Uint8List? currentBak;
      try {
        currentBak = await _readBytesWithWindowsRetry(thumbBakFile);
      } on PathNotFoundException {
        currentBak = null;
      }
      if (prevThumbBakBytes != null) {
        if (currentBak == null || !_sameBytes(currentBak, prevThumbBakBytes)) {
          if (!thumbDir.existsSync()) thumbDir.createSync(recursive: true);
          await _writeBackupBytes(thumbBakFile, prevThumbBakBytes);
        }
      } else if (currentBak != null) {
        await _deleteFileWithWindowsRetry(thumbBakFile);
      }
    } catch (e) {
      bakFailed = true;
      thumbErrors.add('封面备份 ${thumbBakFile.path}：$e');
    }
    if (primaryFailed || bakFailed) {
      try {
        await _writeThumbnailRecovery(
          thumbDir,
          unconfirmedSha256:
              decodedThumb != null ? sha256.convert(decodedThumb).toString() : null,
          unconfirmedCleared: thumbnailBase64.isEmpty,
          confirmedPrimary: prevThumbBytes,
          confirmedBackup: prevThumbBakBytes,
        );
      } catch (recErr) {
        thumbErrors.add('恢复标记：$recErr');
      }
      throw FileSystemException(thumbErrors.join('; '), thumbFile.path);
    }
  }

  // R15-B2 & R18-④: Run every compensation step independently and never swallow.
  // If `catalog.json` rollback itself fails (dual-lock), persist a durable
  // cross-process catalog recovery record so cold readers never see the
  // unconfirmed candidate name or inline thumbnail.
  Future<List<String>> compensateAll() async {
    final errors = <String>[];
    try {
      await restoreCatalog();
    } catch (e) {
      try {
        await _withCrossProcessFileLock(
          catalogFile.path,
          projectsRootPath: root.path,
          () => _writeCatalogRecovery(
            root.path,
            id: id,
            unconfirmedName: name,
            unconfirmedUpdatedAt: publishedUpdatedAt,
            previous: previousSummary,
          ),
        );
      } catch (recErr) {
        errors.add('目录恢复标记：$recErr');
      }
      errors.add('目录 catalog.json：$e');
    }
    try {
      await restoreThumb();
    } catch (e) {
      errors.add('缩略图：$e');
    }
    return errors;
  }

  if (thumbnailBase64 != null) {
    try {
      if (thumbnailBase64.isEmpty) {
        await _deleteFileWithWindowsRetry(thumbFile);
        await _deleteFileWithWindowsRetry(File('${thumbFile.path}.bak'));
        await _deleteFileWithWindowsRetry(_thumbnailRecoveryFile(thumbDir));
      } else {
        if (!thumbDir.existsSync()) thumbDir.createSync(recursive: true);
        await _atomicWriteBytes(
          thumbFile,
          decodedThumb!,
          projectsRootPath: root.path,
        );
      }
    } catch (thumbErr) {
      final errors = await compensateAll();
      if (errors.isNotEmpty) {
        throw FileSystemException(
          '$thumbErr（补偿回滚异常：${errors.join('; ')}）',
          thumbFile.path,
        );
      }
      rethrow;
    }
  }

  return () async {
    final errors = await compensateAll();
    if (errors.isNotEmpty) {
      throw FileSystemException(
        '补偿回滚异常：${errors.join('; ')}',
        thumbFile.path,
      );
    }
  };
}

Future<void> saveLocalProjectManifest(
  String id,
  String name,
  Uint8List bytes, {
  String? thumbnailBase64,
  int? revision,
  bool recordHistory = true,
  bool preValidated = false,
  int? expectedGeneration,
}) async {
  // H8-02: Always structurally validate incoming bytes before writing/rotating
  // `.bak` so an invalid payload can never overwrite a healthy backup.
  bytes = Uint8List.fromList(bytes);
  _validateJsonBytes(bytes, 'bubble-caption-studio-manifest');
  final root = await _projectDirectory();
  // R15-B4: Bind the project generation BEFORE any retryable preflight read.
  final entryLedger = await _readProjectLedgerEntry(root.path, id);
  await _preflightCatalogReadable(root);
  // R17-B6: Probe ledger writability AFTER preflight reads so a ledger locked
  // during catalog preflight fails before any migration history is written.
  await _probeLedgerWritable(root.path);
  final directory = await _incrementalDirectory(id, root: root);
  final manifestFile =
      File('${directory.path}${Platform.pathSeparator}manifest.json');
  final referencedPageIds = _extractManifestReferencedPageIds(bytes);
  final referencedAssetIds = _extractManifestReferencedAssetIds(bytes);
  final preflight = entryLedger?.state == 'deleted' || _isLegacySchema(bytes)
      ? null
      : await _preserveLegacyVersions(root, id, includeManifest: true);

  int? committedGen;
  var ledgerBumped = false;
  Future<void> Function()? rollbackCatalogAndThumb;
  await _atomicWriteBytes(
    manifestFile,
    bytes,
    recoverPurgedStage: entryLedger?.state == 'deleted',
    projectsRootPath: root.path,
    primaryBackupValidator: (raw) =>
        _isValidJsonFormatBytes(raw, 'bubble-caption-studio-manifest'),
    wrapCommitLock: (commitBody) => _withProjectOpLock(root.path, id, () async {
      final liveLedger = await _readProjectLedgerEntry(root.path, id);
      final imagesDir =
          Directory('${directory.path}${Platform.pathSeparator}images');
      final assetsDir =
          Directory('${directory.path}${Platform.pathSeparator}assets');
      if (entryLedger?.state != 'deleted' || expectedGeneration != null) {
        if (liveLedger != null && liveLedger.state == 'deleted') {
          throw StateError('项目已被删除，已拒绝保存清单：$id');
        }
        if (expectedGeneration == null) {
          if (entryLedger != null &&
              (liveLedger == null || liveLedger.gen != entryLedger.gen)) {
            throw StateError('项目已重建，旧世代清单写入已拒绝：$id');
          }
          if (entryLedger == null && liveLedger != null && liveLedger.gen > 1) {
            throw StateError('项目已重建，旧世代清单写入已拒绝：$id');
          }
        }
        _assertKnownGeneration(
          root.path,
          id,
          liveLedger,
          expectedGeneration: expectedGeneration,
          actionLabel: '清单写入',
        );
        // R16-B4: A project that was ever deleted (gen > 1) or staged must
        // verify referenced images even when `images/` is absent after blank recreate.
        if ((imagesDir.existsSync() ||
                (liveLedger != null &&
                    (liveLedger.gen > 1 || liveLedger.state == 'staging'))) &&
            referencedPageIds.isNotEmpty) {
          for (final pid in referencedPageIds) {
            final imgFile = File(
              '${imagesDir.path}${Platform.pathSeparator}${_storageName(pid)}.bin',
            );
            if (!imgFile.existsSync()) {
              throw StateError('项目原图缺失或项目已被删除，已拒绝保存清单：$id ($pid)');
            }
          }
        }
        // R15-B6 & R16-B6: Publish the generation ledger BEFORE file commit,
        // transitioning `null`/`staging` -> `alive` (preserving gen 1 for staging)
        // and rolling back if commit fails.
        ledgerBumped = liveLedger == null || liveLedger.state == 'staging';
        committedGen = ledgerBumped
            ? await _updateProjectLedgerEntry(
                root.path,
                id,
                state: 'alive',
                preserveGen: liveLedger?.state == 'staging',
              )
            : liveLedger!.gen;
      } else {
        // Explicit recreation after deletion (`R14-03` & `R14-04`): allow ONLY
        // when still at the exact deleted generation AND either empty manifest
        // (`allowEmptyPages: true`) or ALL referenced page images & assets exist!
        if (liveLedger == null ||
            liveLedger.state != 'deleted' ||
            liveLedger.gen != entryLedger!.gen) {
          throw StateError('项目世代已变更，清单写入已拒绝：$id');
        }
        await _ensureDeletedProjectPurged(
          root,
          id,
          clearStaleEditsAndSiblings: true,
          includePacked: true,
          includeManifest: true,
        );
        for (final pid in referencedPageIds) {
          final imgFile = File(
            '${imagesDir.path}${Platform.pathSeparator}${_storageName(pid)}.bin',
          );
          if (!imgFile.existsSync()) {
            throw StateError('项目原图缺失或项目已被删除，已拒绝保存清单：$id ($pid)');
          }
        }
        for (final aid in referencedAssetIds) {
          final assetFile = File(
            '${assetsDir.path}${Platform.pathSeparator}${_storageName(aid)}.bin',
          );
          if (!assetFile.existsSync()) {
            throw StateError('项目素材缺失或项目已被删除，已拒绝保存清单：$id ($aid)');
          }
        }
        ledgerBumped = true;
        committedGen =
            await _updateProjectLedgerEntry(root.path, id, state: 'alive');
      }
      await _commitWithLedgerRollback(
        rootPath: root.path,
        id: id,
        priorLedger: liveLedger,
        ledgerBumped: ledgerBumped,
        gen: committedGen!,
        commitBody: () => _withLegacyMigrationRollback(
          root: root,
          id: id,
          name: name,
          includeManifest: true,
          preflight: preflight,
          expectedGen: committedGen!,
          action: () => _withProjectReadSnapshot(
            root: root,
            id: id,
            kind: 'manifest',
            targetFile: manifestFile,
            expectedFormat: 'bubble-caption-studio-manifest',
            updatesThumbnail: thumbnailBase64 != null,
            action: commitBody,
          ),
        ),
      );
    }),
    afterPrimaryBeforeBackup: (_, __, ___) async {
      rollbackCatalogAndThumb = await _publishCatalogAndThumbnailLocked(
        root: root,
        id: id,
        name: name,
        thumbnailBase64: thumbnailBase64,
      );
    },
    onBackupPublishFailed: () async {
      if (rollbackCatalogAndThumb != null) {
        await rollbackCatalogAndThumb!();
      }
    },
    onPrimaryRollbackFailed: (unconfirmedBytes, confirmedPrimaryBytes) =>
        _writePrimaryDataRecovery(
      root.path,
      id: id,
      kind: 'manifest',
      unconfirmedBytes: unconfirmedBytes,
      confirmedPrimaryBytes: confirmedPrimaryBytes,
    ),
  );
  if (recordHistory && committedGen != null) {
    await _recordVersion(id, name, bytes, 'manifest', revision,
        expectedGen: committedGen);
  }
}

Future<Directory> _projectDirectory() async {
  final root = await getApplicationSupportDirectory();
  final directory = Directory('${root.path}${Platform.pathSeparator}projects');
  if (!directory.existsSync()) directory.createSync(recursive: true);
  return directory;
}

Future<List<LocalProjectSummary>> _listLocalProjectsDisk(Directory root) async {
  final file = File('${root.path}${Platform.pathSeparator}catalog.json');
  // R20-B3: Read `catrec` BEFORE and AFTER reading `catalog.json` (SeqLock
  // double-check) so a concurrent catalog heal that removes `catrec` right
  // after replacing `catalog.json` can NEVER pair stale pre-heal catalog bytes
  // with an empty post-heal recovery set!
  for (var attempt = 0; attempt < 24; attempt++) {
    final beforeRecs = await _readAllCatalogRecoveries(root.path);
    final beforeSig = beforeRecs.map((r) => r.file.path).toList()..sort();
    List<LocalProjectSummary>? parsedProjects;
    Uint8List? matchedRawBytes;
    var foundCatalog = false;
    for (final candidate in [file, File('${file.path}.bak')]) {
      final Uint8List rawBytes;
      try {
        // Round 11 Storage Obs 1: Retry transient Windows sharing/lock errors
        // and propagate persistent real I/O errors instead of silently falling
        // back to stale `.bak` and dropping recently created projects!
        rawBytes = await _readBytesWithWindowsRetry(candidate);
      } on PathNotFoundException {
        continue;
      }
      foundCatalog = true;
      try {
        final decoded = jsonDecode(utf8.decode(rawBytes));
        if (decoded is! List) continue;
        // M6-09, M7-05 & L8-01: Strictly validate every catalog entry's `id` is
        // a legal storage-safe String matching `_isValidProjectId` (rejecting
        // non-strings, whitespace, `..`, trailing `.`, and Windows device names)
        // so damaged entries fall back to healthy `.bak`.
        final parsed = <LocalProjectSummary>[];
        var allValid = true;
        for (final item in decoded) {
          if (item is! Map<String, dynamic>) {
            allValid = false;
            break;
          }
          if (!_isValidProjectId(item['id'])) {
            allValid = false;
            break;
          }
          final summary = LocalProjectSummary.fromJson(item);
          parsed.add(summary);
        }
        if (allValid) {
          parsedProjects = parsed;
          matchedRawBytes = rawBytes;
          break;
        }
      } catch (_) {
        // Confirmed JSON/format corruption falls back to `.bak`.
      }
    }
    final afterRecs = await _readAllCatalogRecoveries(root.path);
    final afterSig = afterRecs.map((r) => r.file.path).toList()..sort();
    if (beforeSig.length != afterSig.length ||
        !List.generate(beforeSig.length, (i) => beforeSig[i] == afterSig[i])
            .every((eq) => eq)) {
      continue;
    }
    if (parsedProjects == null) {
      if (foundCatalog) {
        throw const FormatException('项目目录和备份均损坏，未创建空目录覆盖原数据');
      }
      return const [];
    }
    final healedProjects = _applyCatalogRecoveries(
      parsedProjects,
      afterRecs,
      rawCatalogBytes: matchedRawBytes,
    );
    healedProjects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return healedProjects;
  }
  throw FileSystemException('目录恢复标记持续变更，未能取得一致项目列表', root.path);
}

Future<List<LocalProjectSummary>> listLocalProjects() async {
  final root = await _projectDirectory();
  await _reclaimAllPendingMigrationOrphans(root);
  for (var attempt = 0; attempt < 24; attempt++) {
    final before = await _readAllRootTxnHeaders(root.path);
    final diskProjects = await _listLocalProjectsDisk(root);
    final after = await _readAllRootTxnHeaders(root.path);
    var retry = false;
    final allIds = <String>{...before.keys, ...after.keys};
    final activeOverrides = <String, _TxnSnapHeader>{};
    for (final id in allIds) {
      final b = before[id];
      final a = after[id];
      if (a != null && _isTxnOwnerAlive(a)) {
        activeOverrides[id] = a;
        continue;
      }
      if (b != null && _isTxnOwnerAlive(b)) {
        retry = true;
        break;
      }
      if ((b?.seq ?? 0) != (a?.seq ?? 0)) {
        retry = true;
        break;
      }
    }
    if (retry) continue;
    if (activeOverrides.isEmpty) return diskProjects;
    final merged = <LocalProjectSummary>[
      for (final p in diskProjects)
        if (!activeOverrides.containsKey(p.id)) p,
      for (final snap in activeOverrides.values)
        if (snap.catalogPresent && snap.catalogEntry != null) snap.catalogEntry!,
    ];
    merged.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return merged;
  }
  throw FileSystemException('目录事务快照持续竞争，未能取得一致项目列表', root.path);
}

bool _isValidProjectCatalogBytes(Uint8List rawBytes) {
  try {
    final decoded = jsonDecode(utf8.decode(rawBytes));
    if (decoded is! List) return false;
    for (final item in decoded) {
      if (item is! Map<String, dynamic>) return false;
      if (!_isValidProjectId(item['id'])) return false;
      LocalProjectSummary.fromJson(item);
    }
    return true;
  } catch (_) {
    return false;
  }
}

bool _isValidJsonFormatBytes(Uint8List rawBytes, String expectedFormat) {
  try {
    final decoded = jsonDecode(utf8.decode(rawBytes));
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != expectedFormat) {
      return false;
    }
    if (expectedFormat == 'bubble-caption-studio-history') {
      final versions = decoded['versions'];
      if (versions is! List) return false;
      final strictIdRe = RegExp(r'^version-(?:\d+-)?[a-f0-9]{64}$');
      for (final item in versions) {
        if (item is! Map<String, dynamic>) return false;
        final v = LocalProjectVersion.fromJson(item);
        if (!strictIdRe.hasMatch(v.id)) return false;
      }
    } else if (expectedFormat == 'bubble-caption-studio-manifest' ||
        expectedFormat == 'bubble-caption-studio' ||
        expectedFormat == 'bubble-caption-studio-edits') {
      // M-10, M6-08 & H8-02: Align structural validation with `project_codec.dart`:
      // check `schemaVersion`, non-negative integer `revision`, `pages` List,
      // `allowEmptyPages == true` for empty manifest/packed projects, unique
      // non-empty string `pageId`, and page caption/placement/placedImages shape.
      final sv = decoded['schemaVersion'];
      if (expectedFormat == 'bubble-caption-studio-manifest') {
        if (sv != 2 && sv != 3) return false;
      } else if (sv != 1 && sv != 2 && sv != 3) {
        return false;
      }
      final rev = decoded['revision'];
      if (rev != null && (rev is! int || rev < 0)) return false;
      final pages = decoded['pages'];
      if (pages is! List) return false;
      if (pages.isEmpty &&
          expectedFormat != 'bubble-caption-studio-edits' &&
          decoded['allowEmptyPages'] != true) {
        return false;
      }
      final seenPageIds = <String>{};
      for (final p in pages) {
        if (p is! Map<String, dynamic>) return false;
        final pageId = p['pageId'];
        if (pageId is! String || pageId.isEmpty) return false;
        if (!seenPageIds.add(pageId)) return false;
        // H9-01: Align 1:1 with `project_codec.dart` (`P:685–699,714–727,1375,1391,1403–1405`).
        final captions = p['captions'];
        final placements = p['placements'];
        if (expectedFormat == 'bubble-caption-studio-edits') {
          if (captions is! List || placements is! List) return false;
        }
        if (captions != null &&
            (captions is! List ||
                captions.any((c) => c is! Map<String, dynamic>))) {
          return false;
        }
        if (placements != null &&
            (placements is! List ||
                placements.any((b) => b is! Map<String, dynamic>))) {
          return false;
        }
        final capLen = captions is List ? captions.length : 0;
        final plcLen = placements is List ? placements.length : 0;
        if (capLen != plcLen) return false;
        final hasPlacedImages = p.containsKey('placedImages');
        final placedImages = p['placedImages'];
        // H9-01 (Round 10): For `edits`, distinguish key absence vs explicit
        // `placedImages: null` 1:1 with `project_codec.dart:714-718`.
        if ((expectedFormat == 'bubble-caption-studio-edits' &&
                hasPlacedImages) ||
            placedImages != null) {
          if (placedImages is! List ||
              placedImages.any((img) =>
                  img is! Map<String, dynamic> ||
                  img['id'] is! String ||
                  (img['id'] as String).trim().isEmpty)) {
            return false;
          }
        }
      }
    }
    return true;
  } catch (_) {
    return false;
  }
}

List<LocalProjectSummary>? _tryParseProjectCatalogBytes(Uint8List rawBytes) {
  try {
    final decoded = jsonDecode(utf8.decode(rawBytes));
    if (decoded is! List) return null;
    final parsed = <LocalProjectSummary>[];
    for (final item in decoded) {
      if (item is! Map<String, dynamic>) return null;
      if (!_isValidProjectId(item['id'])) return null;
      parsed.add(LocalProjectSummary.fromJson(item));
    }
    return parsed;
  } catch (_) {
    return null;
  }
}

Uint8List _encodeProjectCatalog(List<LocalProjectSummary> projects) =>
    Uint8List.fromList(
      utf8.encode(
        jsonEncode(projects.map((project) => project.toJson()).toList()),
      ),
    );

Future<void> _mutateProjectCatalog(
  List<LocalProjectSummary> Function(List<LocalProjectSummary> current) mutator, {
  Directory? root,
  bool syncBackup = false,
  bool compensating = false,
  Future<bool> Function()? beforeCommitCheck,
  FutureOr<void> Function(
    Uint8List committedBytes,
    bool rotatedBackup,
    Uint8List? livePrimaryBytes,
    Uint8List? prevBackupBytes,
  )? onCommittedInsideLock,
}) =>
    _serializeCatalogOp(() async {
      final resolvedRoot = root ?? await _projectDirectory();
      final file = File('${resolvedRoot.path}${Platform.pathSeparator}catalog.json');
      Uint8List? initialPrimaryBytes;
      List<LocalProjectSummary>? initialProjects;
      var foundCatalog = false;
      try {
        initialPrimaryBytes = await _readBytesWithWindowsRetry(file);
        foundCatalog = true;
        initialProjects = _tryParseProjectCatalogBytes(initialPrimaryBytes);
      } on PathNotFoundException {
        initialPrimaryBytes = null;
      }
      if (initialProjects == null) {
        try {
          final bakBytes = await _readBytesWithWindowsRetry(File('${file.path}.bak'));
          foundCatalog = true;
          initialProjects = _tryParseProjectCatalogBytes(bakBytes);
        } on PathNotFoundException {
          // No backup exists.
        }
      }
      if (initialProjects == null) {
        if (foundCatalog) {
          throw const FormatException('项目目录和备份均损坏，未创建空目录覆盖原数据');
        }
        initialProjects = <LocalProjectSummary>[];
      }
      final initialRecoveries =
          await _readAllCatalogRecoveries(resolvedRoot.path);
      initialProjects =
          _applyCatalogRecoveries(initialProjects, initialRecoveries);
      initialProjects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      var healedRecoveries = initialRecoveries;
      Uint8List? healedBackupBytes;
      Uint8List? confirmedCatalog;
      final initialPayload = _encodeProjectCatalog(mutator(initialProjects));
      await _atomicWriteBytes(
        file,
        initialPayload,
        projectsRootPath: resolvedRoot.path,
        primaryBackupValidator: _isValidProjectCatalogBytes,
        syncBackup: syncBackup,
        shouldCommitInsideLock: beforeCommitCheck,
        resolveRotatedBackupBytes: () => healedBackupBytes,
        onPrimaryRollbackFailed: (unconfirmedCatalogBytes, rawLiveBytes) async {
          // Compensation is already publishing the confirmed value. Only
          // its outer owner may record the original candidate -> confirmed
          // mapping. Inverting that edge would re-publish the failed save.
          if (compensating) return;
          // R20-B2: Catalog's own primary+backup dual-lock failed BEFORE
          // returning to `_publishCatalogAndThumbnailLocked`. Persist durable
          // `catrec` markers directly inside the catalog commit lock so cold
          // readers and later saves NEVER expose the unconfirmed catalog entries!
          final confirmedSourceBytes = confirmedCatalog ?? rawLiveBytes;
          final unconfirmedList =
              _tryParseProjectCatalogBytes(unconfirmedCatalogBytes) ?? const [];
          final confirmedList = confirmedSourceBytes != null
              ? (_tryParseProjectCatalogBytes(confirmedSourceBytes) ?? const [])
              : const <LocalProjectSummary>[];
          final confirmedById = <String, LocalProjectSummary>{
            for (final item in confirmedList) item.id: item,
          };
          final unconfirmedIds = <String>{};
          for (final u in unconfirmedList) {
            unconfirmedIds.add(u.id);
            final prev = confirmedById[u.id];
            final differed = prev == null ||
                prev.name != u.name ||
                prev.updatedAt.toUtc().toIso8601String() !=
                    u.updatedAt.toUtc().toIso8601String() ||
                prev.thumbnailBase64 != u.thumbnailBase64 ||
                prev.hasData != u.hasData;
            if (differed) {
              await _writeCatalogRecovery(
                resolvedRoot.path,
                id: u.id,
                unconfirmedName: u.name,
                unconfirmedUpdatedAt: u.updatedAt,
                previous: prev,
              );
            }
          }
          String? unconfirmedSha;
          for (final prev in confirmedList) {
            if (unconfirmedIds.contains(prev.id)) continue;
            unconfirmedSha ??=
                sha256.convert(unconfirmedCatalogBytes).toString();
            await _writeCatalogRecovery(
              resolvedRoot.path,
              id: prev.id,
              unconfirmedName: '',
              unconfirmedUpdatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
              previous: prev,
              unconfirmedCatalogSha256: unconfirmedSha,
              restoreIfMissing: true,
            );
          }
        },
        onCommittedInsideLock:
            (committedBytes, rotatedBackup, liveBytes, prevBakBytes) async {
          for (final rec in healedRecoveries) {
            try {
              await _deleteFileWithWindowsRetry(rec.file);
            } on FileSystemException catch (error) {
              // The merge below rejects collisions with live markers. A
              // non-colliding retired marker can be collected by the next writer.
              _deferredCleanup(error);
            }
          }
          if (onCommittedInsideLock != null) {
            await onCommittedInsideLock(
              committedBytes,
              rotatedBackup,
              liveBytes,
              prevBakBytes,
            );
          }
        },
        resolveOnCommit: (liveBytes, prevBakBytes) async {
          final liveRecoveries =
              await _readAllCatalogRecoveries(resolvedRoot.path);
          healedRecoveries = liveRecoveries;
          healedBackupBytes = null;
          final unchanged =
              (liveBytes == null && initialPrimaryBytes == null) ||
                  (liveBytes != null &&
                      initialPrimaryBytes != null &&
                      _sameBytes(liveBytes, initialPrimaryBytes));
          if (unchanged &&
              liveBytes != null &&
              _isValidProjectCatalogBytes(liveBytes) &&
              liveRecoveries.isEmpty &&
              initialRecoveries.isEmpty) {
            return null;
          }
          // R12-CAT, R18-④ & R19-④-B: Re-read the live catalog & any pending
          // catalog recovery records inside the commit lock. When any recovery
          // healed an unconfirmed entry in `liveBytes` or `prevBakBytes`, emit
          // `healedBackupBytes` so `catalog.json.bak` NEVER rotates in
          // unconfirmed data before recovery markers are removed!
          List<LocalProjectSummary>? liveProjects;
          var source = liveBytes;
          if (liveBytes != null) {
            liveProjects = _tryParseProjectCatalogBytes(liveBytes);
          }
          if (liveProjects == null && prevBakBytes != null) {
            source = prevBakBytes;
            liveProjects = _tryParseProjectCatalogBytes(prevBakBytes);
          }
          if (liveProjects == null) {
            if (liveBytes != null || prevBakBytes != null) {
              throw const FormatException('项目目录和备份均损坏，未创建空目录覆盖原数据');
            }
            liveProjects = <LocalProjectSummary>[];
          }
          final liveDetailed = _applyCatalogRecoveriesDetailed(
            liveProjects,
            liveRecoveries,
            rawCatalogBytes: source,
          );
          var prevBakChanged = false;
          if (prevBakBytes != null && liveRecoveries.isNotEmpty) {
            final parsedBak = _tryParseProjectCatalogBytes(prevBakBytes);
            if (parsedBak != null) {
              prevBakChanged = _applyCatalogRecoveriesDetailed(
                parsedBak,
                liveRecoveries,
                rawCatalogBytes: prevBakBytes,
              ).changed;
            }
          }
          liveProjects = List<LocalProjectSummary>.of(liveDetailed.projects)
            ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
          confirmedCatalog = _encodeProjectCatalog(liveProjects);
          if (liveDetailed.changed || prevBakChanged) {
            healedBackupBytes = confirmedCatalog;
          }
          final next = mutator(liveProjects);
          final encoded = _encodeProjectCatalog(next);
          if (_applyCatalogRecoveriesDetailed(
            next,
            liveRecoveries,
            rawCatalogBytes: encoded,
          ).changed) {
            // An exact retry (notably a repeated delete) may reproduce the
            // same digest. Make the confirmed view durable on BOTH sides
            // before retiring any colliding marker. Abort if it is pinned.
            await _writeBackupBytes(file, confirmedCatalog!);
            await _writeBackupBytes(
                File('${file.path}.bak'), confirmedCatalog!);
            healedBackupBytes = confirmedCatalog;
            for (final rec in liveRecoveries) {
              await _deleteFileWithWindowsRetry(rec.file);
            }
            healedRecoveries = const [];
          }
          return _sameBytes(initialPayload, encoded) ? null : encoded;
        },
      );
    }, root: root);

Future<Uint8List> _readBytesWithWindowsRetry(File file) async {
  if (IOOverrides.current == null) {
    try {
      return file.readAsBytesSync();
    } on PathNotFoundException {
      rethrow;
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      if (!Platform.isWindows || (code != 32 && code != 33)) {
        rethrow;
      }
      // Fall through to async retry loop for transient Windows sharing/lock errors.
    }
  }
  for (var attempt = 1; ; attempt++) {
    try {
      return await file.readAsBytes();
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      // On Windows, concurrent atomic rename/copy/antivirus scanning can briefly
      // surface ERROR_SHARING_VIOLATION (32) or ERROR_LOCK_VIOLATION (33).
      // Retry transiently, while STILL propagating persistent/non-sharing I/O
      // errors (EACCES=5, EIO, etc.) immediately without falling back to `.bak`.
      if (!Platform.isWindows || (code != 32 && code != 33) || attempt >= 8) {
        rethrow;
      }
      await Future<void>.delayed(Duration(milliseconds: 15 * attempt));
    }
  }
}

Future<void> _renameReplacingPreservingTarget(
  File sourceFile,
  File targetFile, {
  int maxRetries = 6,
  int baseDelayMs = 10,
}) async {
  try {
    for (var attempt = 1; ; attempt++) {
      try {
        await sourceFile.rename(targetFile.path);
        return;
      } on FileSystemException catch (e) {
        final code = e.osError?.errorCode;
        if (!Platform.isWindows ||
            (code != 32 && code != 33) ||
            attempt >= maxRetries) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: baseDelayMs * attempt));
      }
    }
  } on FileSystemException {
    if (!await sourceFile.exists()) rethrow;
    // H9-02 (Round 11/12): NEVER delete `targetFile` before `sourceFile.rename`
    // succeeds! Instead move `targetFile` to a unique `.prev-*` safe harbor
    // and restore it immediately if `sourceFile.rename(targetFile.path)` fails
    // (e.g. when `sourceFile` itself is locked), so a healthy `.bak` or live
    // primary can NEVER be lost on a failed replacement.
    final prevTarget = File(_uniqueTempPath('${targetFile.path}.prev'));
    var movedTarget = false;
    try {
      await targetFile.rename(prevTarget.path);
      movedTarget = true;
    } on PathNotFoundException {
      movedTarget = false;
    }
    try {
      await sourceFile.rename(targetFile.path);
    } catch (_) {
      if (movedTarget) {
        try {
          await prevTarget.rename(targetFile.path);
        } catch (cleanupError) {
          _deferredCleanup(cleanupError);
        }
      }
      rethrow;
    }
    if (movedTarget) {
      try {
        await prevTarget.delete();
      } catch (cleanupError) {
        _deferredCleanup(cleanupError);
      }
    }
  }
}

Future<void> _writeBackupBytes(File backupFile, Uint8List backupBytes) async {
  final tmpBak = await _createExclusiveTempFile('${backupFile.path}.btmp');
  if (IOOverrides.current == null) {
    tmpBak.writeAsBytesSync(backupBytes, flush: true);
    try {
      tmpBak.renameSync(backupFile.path);
      return;
    } on FileSystemException {
      // Fall through to full async retry + safe `.prev` preservation.
    }
  } else {
    await tmpBak.writeAsBytes(backupBytes, flush: true);
  }
  try {
    await _renameReplacingPreservingTarget(tmpBak, backupFile);
  } catch (_) {
    try {
      if (await tmpBak.exists()) await tmpBak.delete();
    } catch (cleanupError) {
      _deferredCleanup(cleanupError);
    }
    rethrow;
  }
}

bool _validatePrimaryCandidate(
  Uint8List bytes,
  bool Function(Uint8List existingBytes)? validator,
) {
  if (validator == null) return true;
  try {
    return validator(bytes);
  } catch (_) {
    return false;
  }
}

Future<bool> _atomicWriteBytes(
  File file,
  Uint8List bytes, {
  String? projectsRootPath,
  bool Function(Uint8List existingBytes)? primaryBackupValidator,
  bool syncBackup = false,
  bool recoverPurgedStage = false,
  Future<void> Function(Future<void> Function() commitBody)? wrapCommitLock,
  Future<bool> Function()? shouldCommitInsideLock,
  FutureOr<void> Function()? beforeCommitInsideLock,
  FutureOr<Uint8List?> Function(
    Uint8List? livePrimaryBytes,
    Uint8List? prevBackupBytes,
  )? resolveOnCommit,
  Uint8List? Function()? resolveRotatedBackupBytes,
  Future<void> Function(
    Uint8List committedBytes,
    Uint8List? livePrimaryBytes,
    Uint8List? prevBackupBytes,
  )? afterPrimaryBeforeBackup,
  Future<void> Function()? onBackupPublishFailed,
  Future<void> Function(
    Uint8List unconfirmedBytes,
    Uint8List? confirmedPrimaryBytes,
  )? onPrimaryRollbackFailed,
  FutureOr<void> Function(
    Uint8List committedBytes,
    bool rotatedBackup,
    Uint8List? livePrimaryBytes,
    Uint8List? prevBackupBytes,
  )? onCommittedInsideLock,
}) =>
    _serializeFileWrite(file.path, () async {
      var createdParent = false;
      FileSystemException? stageFailure;
      // H9-02-A: Always create uniquely named, exclusively owned temp files
      // (CSPRNG + PID + seq + O_EXCL) so concurrent isolates/processes can
      // NEVER collide on `.tmp`, `.commit`, `.merge`, `.btmp`, or `.prev`.
      File? temporary;
      final commitFile = File(_uniqueTempPath('${file.path}.commit'));
      File? mergedFile;
      File? rebuiltCommitFile;
      File? stagedTmpBak;
      try {
        try {
          if (!file.parent.existsSync()) {
            await file.parent.create(recursive: true);
            createdParent = true;
          }
          temporary = await _createExclusiveTempFile('${file.path}.tmp');
          await temporary.writeAsBytes(bytes, flush: true);
          // Phase 1 (H9-02-B): Read-only primary preflight ONLY — NEVER write or
          // overwrite `.bak` before holding the commit lock, so any staging or
          // `.tmp` lock failure leaves preexisting healthy primary & `.bak`
          // completely untouched!
          try {
            await _readBytesWithWindowsRetry(file);
          } on PathNotFoundException {
            // Primary absent; safe to proceed.
          }
          // Phase 2: Freeze staged `.tmp-*` into `.commit-*` WITHOUT holding the
          // cross-process commit lock so concurrent isolates/writers are never
          // blocked if `.tmp-*` is transiently scanned/locked on Windows.
          for (var attempt = 1;; attempt++) {
            try {
              await temporary.rename(commitFile.path);
              break;
            } on FileSystemException catch (e) {
              final code = e.osError?.errorCode;
              if (!Platform.isWindows ||
                  (code != 32 && code != 33) ||
                  attempt >= 30) {
                rethrow;
              }
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
          }
        } on FileSystemException catch (error) {
          // NTFS may report ACCESS_DENIED instead of ENOENT while the purge
          // has the directory delete-pending. Defer the decision, not the
          // generation checks. Never bypass a read failure on the live file.
          final deleting = Platform.isWindows && error.osError?.errorCode == 5;
          if (!recoverPurgedStage ||
              error.path == file.path ||
              (error is! PathNotFoundException && !deleting)) {
            rethrow;
          }
          stageFailure = error;
        }
        // Phase 3 (H9-02-A/B, R12-CAT & R13-05): Acquire locks in strict order
        // (optional Level-1 proj-op -> Level-2 file write). Inside the lock:
        //   1. Re-read live primary & `.bak`
        //   2. Run optional guard/merge/pre-commit hooks
        //   3. Stage `.btmp` WITHOUT touching existing `.bak`!
        //   4. Commit `.commit -> primary` FIRST! (If commit fails — even if
        //      `.bak` is simultaneously locked — existing `.bak` was NEVER
        //      touched and concurrent readers NEVER observe a max downgrade!)
        //   5. ONLY AFTER primary succeeds, publish `.btmp -> .bak` (if `.bak`
        //      publish fails, roll primary back to `liveBytes` and rethrow!).
        var rotatedBackup = false;
        Future<void> runLockedCommit() => _withCrossProcessFileLock(
              file.path,
              projectsRootPath: projectsRootPath,
              () async {
              if (shouldCommitInsideLock != null) {
                final proceed = await shouldCommitInsideLock();
                if (!proceed) {
                  try {
                    if (await commitFile.exists()) await commitFile.delete();
                  } catch (cleanupError) {
                    _deferredCleanup(cleanupError);
                  }
                  return;
                }
              }
              if (beforeCommitInsideLock != null) {
                await beforeCommitInsideLock();
              }
              final backupFile = File('${file.path}.bak');
              Uint8List? liveBytes;
              try {
                liveBytes = await _readBytesWithWindowsRetry(file);
              } on PathNotFoundException {
                liveBytes = null;
              }
              Uint8List? prevBakBytes;
              if (resolveOnCommit != null || onCommittedInsideLock != null) {
                try {
                  prevBakBytes = await _readBytesWithWindowsRetry(backupFile);
                } on PathNotFoundException {
                  prevBakBytes = null;
                }
              }
              var effectiveCommitFile = commitFile;
              var effectiveBytes = bytes;
              if (resolveOnCommit != null) {
                final mergedBytes = await resolveOnCommit(liveBytes, prevBakBytes);
                if (mergedBytes != null) {
                  mergedFile = await _createExclusiveTempFile('${file.path}.merge');
                  if (IOOverrides.current == null) {
                    mergedFile!.writeAsBytesSync(mergedBytes, flush: true);
                  } else {
                    await mergedFile!.writeAsBytes(mergedBytes, flush: true);
                  }
                  effectiveCommitFile = mergedFile!;
                  effectiveBytes = mergedBytes;
                  try {
                    if (await commitFile.exists()) await commitFile.delete();
                  } catch (cleanupError) {
                    _deferredCleanup(cleanupError);
                  }
                }
              }
              final customBackupBytes = resolveRotatedBackupBytes?.call();
              final shouldRotate = !syncBackup &&
                  ((liveBytes != null &&
                          _validatePrimaryCandidate(
                              liveBytes, primaryBackupValidator)) ||
                      customBackupBytes != null);
              // R13-05 & R19-④-B: Stage `.btmp` BEFORE primary commit, using
              // healed backup bytes when provided so unconfirmed entries are
              // never rotated into `.bak`, and DO NOT overwrite `.bak` until
              // primary commit succeeds!
              if (shouldRotate) {
                final backupBytesToStage = customBackupBytes ?? liveBytes!;
                stagedTmpBak = await _createExclusiveTempFile('${backupFile.path}.btmp');
                if (IOOverrides.current == null) {
                  stagedTmpBak!.writeAsBytesSync(backupBytesToStage, flush: true);
                } else {
                  await stagedTmpBak!.writeAsBytes(backupBytesToStage, flush: true);
                }
              }
              Future<void> restorePrimaryOnFailure() async {
                // A catalog heal may already have retired the recovery
                // record. Never roll back into its unconfirmed raw primary.
                final rollbackBytes = customBackupBytes ?? liveBytes;
                if (rollbackBytes != null) {
                  final rb = await _createExclusiveTempFile('${file.path}.rb');
                  try {
                    if (IOOverrides.current == null) {
                      rb.writeAsBytesSync(rollbackBytes, flush: true);
                    } else {
                      await rb.writeAsBytes(rollbackBytes, flush: true);
                    }
                    await _renameReplacingPreservingTarget(rb, file);
                  } catch (_) {
                    try {
                      if (await rb.exists()) await rb.delete();
                    } catch (cleanupError) {
                      _deferredCleanup(cleanupError);
                    }
                    rethrow;
                  }
                } else {
                  await _deleteFileWithWindowsRetry(file);
                }
              }

              // R16-B1: Probe that both primary (when preexisting) and `.bak`
              // can actually be replaced BEFORE anything becomes visible.
              if (liveBytes != null) {
                await _probeReplaceable(file);
              }
              if (shouldRotate || syncBackup) {
                await _probeReplaceable(backupFile);
              }
              // R20-B4: If another process purged `file.parent` while we waited
              // for `proj-op` (e.g. concurrent post-delete image/asset staging),
              // cleanly rebuild the staged commit file right inside the lock so
              // the first valid manifest commit succeeds without ENOENT.
              if (stageFailure != null) {
                // We now own proj-op and the manifest lock. Confirm absence
                // by listing the accessible parent: existsSync alone can
                // also return false for an inaccessible but surviving file.
                final owned = {temporary?.path, commitFile.path};
                if (file.parent.listSync().any((f) => owned.contains(f.path))) {
                  throw stageFailure;
                }
              }
              if (!effectiveCommitFile.existsSync()) {
                if (!file.parent.existsSync()) {
                  await file.parent.create(recursive: true);
                }
                final rebuilt =
                    await _createExclusiveTempFile('${file.path}.commit');
                rebuiltCommitFile = rebuilt;
                if (IOOverrides.current == null) {
                  rebuilt.writeAsBytesSync(effectiveBytes, flush: true);
                } else {
                  await rebuilt.writeAsBytes(effectiveBytes, flush: true);
                }
                effectiveCommitFile = rebuilt;
              }
              // R15-B1: Publish dependent metadata (e.g. `catalog.json` +
              // thumbnail) BEFORE the primary becomes visible. A failing metadata
              // commit can therefore never expose an uncommitted primary
              // generation to concurrent readers, and `.bak` is untouched.
              if (afterPrimaryBeforeBackup != null) {
                await afterPrimaryBeforeBackup(
                  effectiveBytes,
                  liveBytes,
                  prevBakBytes,
                );
              }
              // Commit primary BEFORE rotating `.bak` so a failed primary commit
              // NEVER degrades the preexisting healthy `.bak` (even under dual
              // `.commit`+`.bak` lock!). If the primary cannot be committed,
              // metadata is compensated.
              try {
                if (IOOverrides.current == null) {
                  try {
                    effectiveCommitFile.renameSync(file.path);
                  } on FileSystemException {
                    await _renameReplacingPreservingTarget(
                        effectiveCommitFile, file);
                  }
                } else {
                  await _renameReplacingPreservingTarget(effectiveCommitFile, file);
                }
              } catch (primaryErr) {
                if (onBackupPublishFailed != null) {
                  try {
                    await onBackupPublishFailed();
                  } catch (metaErr) {
                    throw FileSystemException(
                      '主档提交失败且元数据补偿回滚受阻：$primaryErr / $metaErr',
                      file.path,
                    );
                  }
                }
                rethrow;
              }
              // Publish `.bak` ONLY AFTER primary AND metadata both succeeded;
              // if `.bak` publish fails, roll primary + metadata back without
              // swallowing compensation errors!
              try {
                if (shouldRotate && stagedTmpBak != null) {
                  final tmpBak = stagedTmpBak!;
                  if (IOOverrides.current == null) {
                    try {
                      tmpBak.renameSync(backupFile.path);
                    } on FileSystemException {
                      await _renameReplacingPreservingTarget(tmpBak, backupFile);
                    }
                  } else {
                    await _renameReplacingPreservingTarget(tmpBak, backupFile);
                  }
                  stagedTmpBak = null;
                  rotatedBackup = true;
                } else if (syncBackup) {
                  await _writeBackupBytes(backupFile, effectiveBytes);
                  rotatedBackup = false;
                }
              } catch (bakErr) {
                final rbErrors = <String>[];
                try {
                  await restorePrimaryOnFailure();
                } catch (e) {
                  if (onPrimaryRollbackFailed != null) {
                    try {
                      await onPrimaryRollbackFailed(effectiveBytes, liveBytes);
                    } catch (recErr) {
                      rbErrors.add('primaryRec:$recErr');
                    }
                  }
                  rbErrors.add('primary:$e');
                }
                if (onBackupPublishFailed != null) {
                  try {
                    await onBackupPublishFailed();
                  } catch (e) {
                    rbErrors.add('meta:$e');
                  }
                }
                if (rbErrors.isNotEmpty) {
                  throw FileSystemException(
                    '备份轮换失败且补偿回滚受阻：$bakErr (${rbErrors.join('; ')})',
                    backupFile.path,
                  );
                }
                rethrow;
              }
              if (onCommittedInsideLock != null) {
                await onCommittedInsideLock(
                  effectiveBytes,
                  rotatedBackup,
                  liveBytes,
                  prevBakBytes,
                );
              }
            });

        _registerActiveCommitFile(commitFile);
        try {
          if (wrapCommitLock != null) {
            await wrapCommitLock(runLockedCommit);
          } else {
            await runLockedCommit();
          }
        } finally {
          _unregisterActiveCommitFile(commitFile);
        }
        return rotatedBackup;
      } catch (_) {
        for (final stray in [
          if (temporary != null) temporary,
          commitFile,
          if (mergedFile != null) mergedFile!,
          if (rebuiltCommitFile != null) rebuiltCommitFile!,
          if (stagedTmpBak != null) stagedTmpBak!,
        ]) {
          try {
            if (await stray.exists()) await stray.delete();
          } catch (cleanupError) {
            _deferredCleanup(cleanupError);
          }
        }
        if (createdParent) {
          try {
            if (file.parent.existsSync() && file.parent.listSync().isEmpty) {
              await file.parent.delete();
            }
          } catch (cleanupError) {
            _deferredCleanup(cleanupError);
          }
        }
        rethrow;
      }
    });

bool _sameBytes(Uint8List first, Uint8List second) {
  if (first.length != second.length) return false;
  for (var i = 0; i < first.length; i++) {
    if (first[i] != second[i]) return false;
  }
  return true;
}

// Round 11 Storage Obs 2: Perform immutable existence/equality check AND initial
// atomic write inside the SAME serialized + cross-process locked critical section
// so concurrent distinct payloads for the same new asset key can NEVER both succeed.
Future<void> _writeAsset(
  File file,
  Uint8List bytes, {
  required String projectsRootPath,
}) =>
    _serializeFileWrite(
      file.path,
      () => _withCrossProcessFileLock(
        file.path,
        projectsRootPath: projectsRootPath,
        () async {
        if (!file.parent.existsSync()) {
          await file.parent.create(recursive: true);
        }
        Uint8List? existing;
        try {
          existing = await _readBytesWithWindowsRetry(file);
        } on PathNotFoundException {
          existing = null;
        }
        if (existing != null) {
          if (_sameBytes(existing, bytes)) return;
          throw StateError('同一个图片标识对应不同数据，原图片未覆盖：${file.path}');
        }
        final temp = await _createExclusiveTempFile('${file.path}.tmp');
        try {
          await temp.writeAsBytes(bytes, flush: true);
          try {
            temp.renameSync(file.path);
          } on FileSystemException {
            await _renameReplacingPreservingTarget(temp, file);
          }
        } catch (_) {
          try {
            if (await temp.exists()) await temp.delete();
          } catch (cleanupError) {
            _deferredCleanup(cleanupError);
          }
          rethrow;
        }
      }),
    );

void _validateJsonBytes(Uint8List bytes, String expectedFormat) {
  if (!_isValidJsonFormatBytes(bytes, expectedFormat)) {
    throw FormatException('待保存项目数据格式无效：$expectedFormat');
  }
}

Future<Uint8List?> _readJsonArtifact(
  File file,
  String expectedFormat, {
  bool Function(Uint8List bytes)? extraValidator,
}) async {
  var foundData = false;
  for (final candidate in [file, File('${file.path}.bak')]) {
    final Uint8List bytes;
    try {
      // H9-02: Propagate genuine FileSystemException when reading an existing
      // primary file instead of silently falling back to an older `.bak`.
      // Only `PathNotFoundException` (ENOENT) indicates the file is absent.
      bytes = await _readBytesWithWindowsRetry(candidate);
    } on PathNotFoundException {
      continue;
    }
    foundData = true;
    if (_isValidJsonFormatBytes(bytes, expectedFormat) &&
        (extraValidator == null || extraValidator(bytes))) {
      return bytes;
    }
  }
  if (foundData) throw FormatException('项目主数据及备份无法通过格式校验：${file.path}');
  return null;
}

Future<LocalProjectSummary> createLocalProject(String name) async {
  final now = DateTime.now().toUtc();
  final salt1 = _secureRandom.nextInt(0x7fffffff).toRadixString(16).padLeft(8, '0');
  final salt2 = _secureRandom.nextInt(0x7fffffff).toRadixString(16).padLeft(8, '0');
  final project = LocalProjectSummary(
    id: 'project-${now.microsecondsSinceEpoch}-$salt1$salt2',
    name: name,
    updatedAt: now,
    hasData: false,
  );
  await _mutateProjectCatalog((projects) => [
        project,
        for (final existing in projects)
          if (existing.id != project.id) existing,
      ]);
  return project;
}

Future<Uint8List?> loadLocalProject(String id) async {
  _validateProjectId(id);
  final root = await _projectDirectory();
  final file = File(
    '${root.path}${Platform.pathSeparator}$id.bcs.json',
  );
  return _readWithTxnSnapshot<Uint8List?>(
    rootPath: root.path,
    projectId: id,
    fromSnapshot: (active) async {
      if (active.kind != 'packed') return (handled: false, value: null);
      if (active.primaryCorrupt) {
        throw FormatException('项目主数据及备份无法通过格式校验：${file.path}');
      }
      if (!active.primaryPresent || active.primaryFile == null) {
        return (handled: true, value: null);
      }
      final bytes = await _readBytesWithWindowsRetry(File(active.primaryFile!));
      return (handled: true, value: bytes);
    },
    fromDisk: () => _readProjectPrimaryDisk(
      root,
      id,
      'packed',
      file,
      'bubble-caption-studio',
    ),
  );
}

Future<void> saveLocalProject(
  String id,
  String name,
  Uint8List bytes, {
  String? thumbnailBase64,
  int? revision,
  bool recordHistory = true,
  bool preValidated = false,
  int? expectedGeneration,
}) async {
  _validateProjectId(id);
  // H8-02: Always structurally validate incoming bytes before writing/rotating.
  bytes = Uint8List.fromList(bytes);
  _validateJsonBytes(bytes, 'bubble-caption-studio');
  final directory = await _projectDirectory();
  final entryLedger = await _readProjectLedgerEntry(directory.path, id);
  await _preflightCatalogReadable(directory);
  await _probeLedgerWritable(directory.path);
  final preflight = entryLedger?.state == 'deleted' || _isLegacySchema(bytes)
      ? null
      : await _preserveLegacyVersions(directory, id, includeManifest: false);
  final bcsFile =
      File('${directory.path}${Platform.pathSeparator}$id.bcs.json');
  int? committedGen;
  var packedLedgerBumped = false;
  Future<void> Function()? rollbackCatalogAndThumb;
  await _atomicWriteBytes(
    bcsFile,
    bytes,
    projectsRootPath: directory.path,
    primaryBackupValidator: (raw) =>
        _isValidJsonFormatBytes(raw, 'bubble-caption-studio'),
    wrapCommitLock: (commitBody) => _withProjectOpLock(directory.path, id, () async {
      final liveLedger = await _readProjectLedgerEntry(directory.path, id);
      if (entryLedger?.state != 'deleted' || expectedGeneration != null) {
        if (liveLedger != null && liveLedger.state == 'deleted') {
          throw StateError('项目已被删除，已拒绝保存主档：$id');
        }
        if (expectedGeneration == null) {
          if (entryLedger != null &&
              (liveLedger == null || liveLedger.gen != entryLedger.gen)) {
            throw StateError('项目已重建，旧世代主档写入已拒绝：$id');
          }
          if (entryLedger == null && liveLedger != null && liveLedger.gen > 1) {
            throw StateError('项目已重建，旧世代主档写入已拒绝：$id');
          }
        }
        _assertKnownGeneration(
          directory.path,
          id,
          liveLedger,
          expectedGeneration: expectedGeneration,
          actionLabel: '主档写入',
        );
        packedLedgerBumped = liveLedger == null || liveLedger.state == 'staging';
        committedGen = packedLedgerBumped
            ? await _updateProjectLedgerEntry(
                directory.path,
                id,
                state: 'alive',
                preserveGen: liveLedger?.state == 'staging',
              )
            : liveLedger!.gen;
      } else {
        if (liveLedger == null ||
            liveLedger.state != 'deleted' ||
            liveLedger.gen != entryLedger!.gen) {
          throw StateError('项目世代已变更，主档写入已拒绝：$id');
        }
        await _ensureDeletedProjectPurged(
          directory,
          id,
          clearStaleEditsAndSiblings: true,
          includeIncrementalDirOnStale: true,
          includePacked: true,
          includeManifest: true,
        );
        packedLedgerBumped = true;
        committedGen =
            await _updateProjectLedgerEntry(directory.path, id, state: 'alive');
      }
      await _commitWithLedgerRollback(
        rootPath: directory.path,
        id: id,
        priorLedger: liveLedger,
        ledgerBumped: packedLedgerBumped,
        gen: committedGen!,
        commitBody: () => _withLegacyMigrationRollback(
          root: directory,
          id: id,
          name: name,
          includeManifest: false,
          preflight: preflight,
          expectedGen: committedGen!,
          action: () => _withProjectReadSnapshot(
            root: directory,
            id: id,
            kind: 'packed',
            targetFile: bcsFile,
            expectedFormat: 'bubble-caption-studio',
            updatesThumbnail: thumbnailBase64 != null,
            action: commitBody,
          ),
        ),
      );
    }),
    afterPrimaryBeforeBackup: (_, __, ___) async {
      rollbackCatalogAndThumb = await _publishCatalogAndThumbnailLocked(
        root: directory,
        id: id,
        name: name,
        thumbnailBase64: thumbnailBase64,
      );
    },
    onBackupPublishFailed: () async {
      if (rollbackCatalogAndThumb != null) {
        await rollbackCatalogAndThumb!();
      }
    },
    onPrimaryRollbackFailed: (unconfirmedBytes, confirmedPrimaryBytes) =>
        _writePrimaryDataRecovery(
      directory.path,
      id: id,
      kind: 'packed',
      unconfirmedBytes: unconfirmedBytes,
      confirmedPrimaryBytes: confirmedPrimaryBytes,
    ),
  );
  if (recordHistory && committedGen != null) {
    await _recordVersion(id, name, bytes, 'packed', revision,
        expectedGen: committedGen);
  }
}

Future<List<LocalProjectVersion>> listLocalProjectVersions(String id) async {
  final recent = await _readVersionCatalog(id, permanent: false);
  final migration = await _readVersionCatalog(id, permanent: true);
  final migrationIds = migration.map((version) => version.id).toSet();
  return [
    ...recent.where((version) => !migrationIds.contains(version.id)),
    ...migration,
  ];
}

Future<Directory> _historyDirectory(String id,
    {required bool permanent}) async {
  final directory = await _incrementalDirectory(id);
  return Directory(
      '${directory.path}${Platform.pathSeparator}${permanent ? 'migration-history' : 'history'}');
}

Future<List<LocalProjectVersion>> _readVersionCatalog(
  String id, {
  required bool permanent,
  bool alreadyHoldingProjectOpLock = false,
  bool reclaimOrphans = true,
}) async {
  if (permanent && reclaimOrphans) {
    final root = await _projectDirectory();
    await _reclaimPendingMigrationOrphans(
      root,
      id,
      alreadyHoldingProjectOpLock: alreadyHoldingProjectOpLock,
    );
  }
  final directory = await _historyDirectory(id, permanent: permanent);
  final file = File('${directory.path}${Platform.pathSeparator}catalog.json');
  final bytes = await _readJsonArtifact(file, 'bubble-caption-studio-history');
  if (bytes == null) return const [];
  final root = jsonDecode(utf8.decode(bytes));
  if (root is! Map<String, dynamic> || root['versions'] is! List) {
    throw const FormatException('保存历史目录无法通过格式校验');
  }
  final versions = root['versions'] as List;
  final strictIdRe = RegExp(r'^version-(?:\d+-)?[a-f0-9]{64}$');
  final parsed = <LocalProjectVersion>[];
  for (final item in versions) {
    if (item is! Map<String, dynamic>) {
      throw const FormatException('保存历史目录包含无效条目');
    }
    final v = LocalProjectVersion.fromJson(item);
    if (!strictIdRe.hasMatch(v.id)) {
      throw const FormatException('保存历史目录包含非法版本 ID');
    }
    parsed.add(v);
  }
  return parsed;
}

Future<Uint8List?> loadLocalProjectVersion(String id, String versionId) async {
  _validateProjectId(id);
  if (!RegExp(r'^version-(?:\d+-)?[a-f0-9]{64}$').hasMatch(versionId)) {
    throw ArgumentError.value(versionId, 'versionId');
  }
  final versions = await listLocalProjectVersions(id);
  var version = versions.where((item) => item.id == versionId).firstOrNull;
  if (version == null) {
    // A valid backup index can be newer than a valid primary. Honor its
    // permanent IDs even before the next migration merges the two roots.
    final history = await _historyDirectory(id, permanent: true);
    try {
      final raw = await _readBytesWithWindowsRetry(
        File(p.join(history.path, 'catalog.json.bak')),
      );
      version = _tryParseVersionCatalogBytes(raw)
          ?.where((item) => item.isMigrationBackup && item.id == versionId)
          .firstOrNull;
    } on PathNotFoundException {
      return null;
    }
    if (version == null) return null;
  }
  final selected = version;
  final directory =
      await _historyDirectory(id, permanent: selected.isMigrationBackup);
  final expectedFormat = selected.kind == 'manifest'
      ? 'bubble-caption-studio-manifest'
      : 'bubble-caption-studio';
  // R20-B7: Verify content version ID on BOTH primary and `.bak` fallback reads
  // so a misplaced snapshot can NEVER silently return a different version!
  return _readJsonArtifact(
    File('${directory.path}${Platform.pathSeparator}$versionId.json'),
    expectedFormat,
    extraValidator: (raw) =>
        projectVersionIdForBytes(
          raw,
          revision: selected.isMigrationBackup ? null : selected.revision,
        ) ==
        versionId,
  );
}

List<LocalProjectVersion>? _tryParseVersionCatalogBytes(Uint8List bytes) {
  try {
    final root = jsonDecode(utf8.decode(bytes));
    if (root is! Map<String, dynamic> ||
        root['format'] != 'bubble-caption-studio-history' ||
        root['versions'] is! List) {
      return null;
    }
    final strictIdRe = RegExp(r'^version-(?:\d+-)?[a-f0-9]{64}$');
    final parsed = <LocalProjectVersion>[];
    for (final item in root['versions'] as List) {
      if (item is! Map<String, dynamic>) return null;
      final v = LocalProjectVersion.fromJson(item);
      if (!strictIdRe.hasMatch(v.id)) return null;
      parsed.add(v);
    }
    return parsed;
  } catch (_) {
    return null;
  }
}

Uint8List _encodeVersionCatalog(List<LocalProjectVersion> versions) =>
    Uint8List.fromList(utf8.encode(jsonEncode({
      'format': 'bubble-caption-studio-history',
      'schemaVersion': 1,
      'versions': versions.map((version) => version.toJson()).toList(),
    })));

Future<void> _recordVersion(
    String id, String name, Uint8List bytes, String kind, int? revision,
    {bool permanent = false,
    int? expectedGen,
    bool alreadyHoldingProjectOpLock = false}) async {
  final versionId = projectVersionIdForBytes(bytes, revision: revision);
  final history = await _historyDirectory(id, permanent: permanent);
  final catalogFile = File('${history.path}${Platform.pathSeparator}catalog.json');
  Uint8List? initialCatalogPrimaryBytes;
  List<LocalProjectVersion>? parsedInitialVersions;
  var foundHistoryCatalog = false;
  try {
    initialCatalogPrimaryBytes = await _readBytesWithWindowsRetry(catalogFile);
    foundHistoryCatalog = true;
    parsedInitialVersions = _tryParseVersionCatalogBytes(initialCatalogPrimaryBytes);
  } on PathNotFoundException {
    initialCatalogPrimaryBytes = null;
  }
  if (parsedInitialVersions == null) {
    try {
      final bakBytes =
          await _readBytesWithWindowsRetry(File('${catalogFile.path}.bak'));
      foundHistoryCatalog = true;
      parsedInitialVersions = _tryParseVersionCatalogBytes(bakBytes);
    } on PathNotFoundException {
      // No backup exists.
    }
  }
  if (parsedInitialVersions == null && foundHistoryCatalog) {
    throw const FormatException('保存历史目录无法通过格式校验');
  }
  final versions = parsedInitialVersions ?? const <LocalProjectVersion>[];
  final file = File('${history.path}${Platform.pathSeparator}$versionId.json');
  final projectsRootPath = history.parent.parent.path;
  final expectedSnapFormat =
      kind == 'manifest' ? 'bubble-caption-studio-manifest' : 'bubble-caption-studio';
  // R15-B5/R16-B5: Snapshot payloads (including permanent migration repairs)
  // and the history index commit ONLY while the project is alive at the exact
  // generation that produced them. `expectedGen`: null = legacy (alive only),
  // 0 = no ledger existed when the flow began, -1 = never record.
  Future<bool> generationStillValid() async {
    if (expectedGen == -1) return false;
    final ledger = await _readProjectLedgerEntry(projectsRootPath, id);
    if (ledger == null) return expectedGen == null || expectedGen == 0;
    if (ledger.state == 'deleted') return false;
    if (expectedGen == null) return true;
    if (expectedGen == 0) return ledger.gen == 1;
    return ledger.gen == expectedGen;
  }

  final wrapOpLock = alreadyHoldingProjectOpLock
      ? null
      : (Future<void> Function() commitBody) =>
          _withProjectOpLock(projectsRootPath, id, commitBody);

  if (versions.any((version) => version.id == versionId)) {
    if (!permanent) return;
    if (!await file.exists() || !_sameBytes(await file.readAsBytes(), bytes)) {
      // A catalog entry alone is not proof that its recovery payload is durable.
      // Repair from the still-pristine source before permitting its replacement.
      await _atomicWriteBytes(
        file,
        bytes,
        projectsRootPath: projectsRootPath,
        primaryBackupValidator: (raw) =>
            _isValidJsonFormatBytes(raw, expectedSnapFormat) &&
            projectVersionIdForBytes(raw, revision: permanent ? null : revision) ==
                versionId,
        wrapCommitLock: wrapOpLock,
        shouldCommitInsideLock: generationStillValid,
      );
    }
    return;
  }

  await _atomicWriteBytes(
    file,
    bytes,
    projectsRootPath: projectsRootPath,
    primaryBackupValidator: (raw) =>
        _isValidJsonFormatBytes(raw, expectedSnapFormat) &&
        projectVersionIdForBytes(raw, revision: permanent ? null : revision) ==
            versionId,
    wrapCommitLock: wrapOpLock,
    shouldCommitInsideLock: generationStillValid,
  );
  if (!await generationStillValid()) return;
  final newEntry = LocalProjectVersion(
    id: versionId,
    name: name,
    kind: kind,
    createdAt: DateTime.now().toUtc(),
    revision: revision,
    isMigrationBackup: permanent,
  );
  List<LocalProjectVersion> mergeVersions(List<LocalProjectVersion> base) {
    if (base.any((v) => v.id == versionId)) return base;
    final next = [newEntry, ...base];
    return permanent ? next : next.take(20).toList();
  }

  final initialKept = mergeVersions(versions);
  final strictVersionIdRe = RegExp(r'^version-(?:\d+-)?[a-f0-9]{64}$');
  await _atomicWriteBytes(
    catalogFile,
    _encodeVersionCatalog(initialKept),
    projectsRootPath: projectsRootPath,
    primaryBackupValidator: (raw) =>
        _isValidJsonFormatBytes(raw, 'bubble-caption-studio-history'),
    wrapCommitLock: wrapOpLock,
    shouldCommitInsideLock: generationStillValid,
    beforeCommitInsideLock: () async {
      // R13-02: Re-verify inside the history catalog commit lock that our
      // snapshot payload STILL exists and matches `bytes`! If a concurrent
      // writer pruned it while we were staging `history/catalog.json.tmp-`,
      // immediately re-persist it BEFORE publishing the merged history catalog!
      var intact = false;
      try {
        final existingSnap = await _readBytesWithWindowsRetry(file);
        intact = _sameBytes(existingSnap, bytes);
      } on PathNotFoundException {
        intact = false;
      }
      if (!intact) {
        await _atomicWriteBytes(
          file,
          bytes,
          projectsRootPath: projectsRootPath,
          primaryBackupValidator: (raw) =>
              _isValidJsonFormatBytes(raw, expectedSnapFormat) &&
              projectVersionIdForBytes(raw,
                      revision: permanent ? null : revision) ==
                  versionId,
        );
      }
    },
    resolveOnCommit: (liveBytes, prevBakBytes) {
      final unchanged =
          (liveBytes == null && initialCatalogPrimaryBytes == null) ||
              (liveBytes != null &&
                  initialCatalogPrimaryBytes != null &&
                  _sameBytes(liveBytes, initialCatalogPrimaryBytes));
      if (unchanged) return null;
      // R12-CAT: Merge against the live history catalog inside the commit lock
      // so concurrent version recordings never overwrite each other!
      List<LocalProjectVersion>? liveVersions;
      if (liveBytes != null) {
        liveVersions = _tryParseVersionCatalogBytes(liveBytes);
      }
      if (liveVersions == null && prevBakBytes != null) {
        liveVersions = _tryParseVersionCatalogBytes(prevBakBytes);
      }
      if (liveVersions == null) {
        if (liveBytes != null || prevBakBytes != null) {
          throw const FormatException('保存历史目录和备份均损坏，未覆盖原数据');
        }
        liveVersions = const [];
      }
      return _encodeVersionCatalog(mergeVersions(liveVersions));
    },
    onCommittedInsideLock: (committedBytes, rotatedBackup, liveBytes, prevBakBytes) async {
      // H-04 & R12-CAT: Prune ONLY inside the commit lock based strictly on the
      // ACTUAL post-commit primary catalog AND the ACTUAL post-commit `.bak`!
      if (permanent) return;
      final committedVersions = _tryParseVersionCatalogBytes(committedBytes);
      if (committedVersions == null) return;
      List<LocalProjectVersion>? actualBackupVersions;
      if (rotatedBackup) {
        if (liveBytes == null) return;
        actualBackupVersions = _tryParseVersionCatalogBytes(liveBytes);
        if (actualBackupVersions == null) return;
      } else if (prevBakBytes != null) {
        actualBackupVersions = _tryParseVersionCatalogBytes(prevBakBytes);
        if (actualBackupVersions == null) return;
      }
      final prevBakVersions = prevBakBytes != null
          ? _tryParseVersionCatalogBytes(prevBakBytes)
          : const <LocalProjectVersion>[];
      if (prevBakBytes != null && prevBakVersions == null) return;
      final liveBeforeVersions = liveBytes != null
          ? _tryParseVersionCatalogBytes(liveBytes)
          : const <LocalProjectVersion>[];
      final retainedIds = <String>{
        for (final v in committedVersions) v.id,
        if (actualBackupVersions != null)
          for (final v in actualBackupVersions) v.id,
      };
      final candidateExpired = <String>{
        if (liveBeforeVersions != null)
          for (final v in liveBeforeVersions) v.id,
        if (prevBakVersions != null)
          for (final v in prevBakVersions) v.id,
      };
      for (final expiredId in candidateExpired) {
        if (!strictVersionIdRe.hasMatch(expiredId)) continue;
        if (retainedIds.contains(expiredId)) continue;
        final expired =
            File('${history.path}${Platform.pathSeparator}$expiredId.json');
        for (final obsolete in [expired, File('${expired.path}.bak')]) {
          try {
            await _deleteFileWithWindowsRetry(obsolete);
          } on FileSystemException catch (error) {
            // Both history indexes are already published. Failure to prune
            // an unreferenced file is not failure to save the new revision.
            _deferredCleanup(error);
          }
        }
      }
    },
  );
}

bool _isLegacySchema(Uint8List bytes) {
  final root = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  final schema = root['schemaVersion'];
  return schema == null || (schema is num && schema > 0 && schema < 3);
}

typedef _LegacySource = ({Uint8List bytes, String kind, String format});

// Preflight catches read errors outside proj-op and caches only validation
// results. Neither that sample nor a process-local "already migrated" flag
// proves anything about the bytes a later commit will displace.
Future<List<_LegacySource>> _preserveLegacyVersions(
  Directory root,
  String id, {
  required bool includeManifest,
  List<_LegacySource>? preflight,
}) async {
  final items = <_LegacySource>[];
  final sources = [
    if (includeManifest)
      (
        File(p.join((await _incrementalDirectory(id, root: root)).path,
            'manifest.json')),
        'manifest',
        'bubble-caption-studio-manifest'
      ),
    (
      File(p.join(root.path, '$id.bcs.json')),
      'packed',
      'bubble-caption-studio'
    ),
  ];
  for (final (primary, kind, format) in sources) {
    if (preflight == null) {
      if (_primaryRecoveryFiles(root.path, id, kind).isNotEmpty) continue;
    } else {
      // Also heal packed data when a manifest upgrade imports both formats.
      await _healPrimaryDataRecoveryLocked(root, id, kind, primary);
    }
    for (final source in [primary, File('${primary.path}.bak')]) {
      final Uint8List bytes;
      try {
        bytes = await _readBytesWithWindowsRetry(source);
      } on PathNotFoundException {
        continue;
      }
      final validated = preflight?.any(
            (item) => item.kind == kind && _sameBytes(item.bytes, bytes),
          ) ??
          false;
      if (validated ||
          (_isValidJsonFormatBytes(bytes, format) && _isLegacySchema(bytes))) {
        items.add((bytes: bytes, kind: kind, format: format));
      }
    }
  }
  return items;
}

// Only the locked sample, taken after generation checks and healing, can
// enter permanent history. Everything up to and including action is covered
// by the ledger rollback; housekeeping after that boundary must not undo it.
Future<void> _withLegacyMigrationRollback({
  required Directory root,
  required String id,
  required String name,
  required bool includeManifest,
  required List<_LegacySource>? preflight,
  required int expectedGen,
  required Future<void> Function() action,
}) async {
  if (includeManifest) {
    final directory = await _incrementalDirectory(id, root: root);
    if (!directory.existsSync()) directory.createSync(recursive: true);
  }
  if (preflight == null) {
    final file = includeManifest
        ? File(p.join((await _incrementalDirectory(id, root: root)).path,
            'manifest.json'))
        : File(p.join(root.path, '$id.bcs.json'));
    await _healPrimaryDataRecoveryLocked(
        root, id, includeManifest ? 'manifest' : 'packed', file);
    return action();
  }
  await _reclaimPendingMigrationOrphans(root, id,
      alreadyHoldingProjectOpLock: true);
  final legacyToPreserve = await _preserveLegacyVersions(
    root,
    id,
    includeManifest: includeManifest,
    preflight: preflight,
  );
  if (legacyToPreserve.isEmpty) return action();
  final historyDir = await _historyDirectory(id, permanent: true);
  final catalogFile =
      File('${historyDir.path}${Platform.pathSeparator}catalog.json');
  final catalogBakFile = File('${catalogFile.path}.bak');
  final hadHistoryDir = historyDir.existsSync();
  Uint8List? prevCatBytes;
  try {
    prevCatBytes = await _readBytesWithWindowsRetry(catalogFile);
  } on PathNotFoundException {
    prevCatBytes = null;
  }
  Uint8List? prevCatBakBytes;
  try {
    prevCatBakBytes = await _readBytesWithWindowsRetry(catalogBakFile);
  } on PathNotFoundException {
    prevCatBakBytes = null;
  }
  // Both indexes are live roots even when backup is the newer copy. Merge
  // missing IDs on successful migration; rollback restores the two raw copies.
  final primary =
      prevCatBytes == null ? null : _tryParseVersionCatalogBytes(prevCatBytes);
  final backup = prevCatBakBytes == null
      ? null
      : _tryParseVersionCatalogBytes(prevCatBakBytes);
  if ((prevCatBytes != null && primary == null) ||
      (prevCatBakBytes != null && backup == null)) {
    throw FileSystemException('无法确认迁移目录引用，已保留原快照', catalogFile.path);
  }
  final existingIds = <String>{};
  final existingVersions = [
    for (final version in [...?primary, ...?backup])
      if (existingIds.add(version.id)) version,
  ];
  final needsMerge = primary != null &&
      existingIds.length > primary.map((v) => v.id).toSet().length;
  final createdSnaps = <({String id, File file})>[];
  final repairedSnaps =
      <({File file, Uint8List? prevBytes, Uint8List? prevBakBytes})>[];
  Future<bool> generationStillValid() async {
    if (expectedGen == -1) return false;
    final ledger = await _readProjectLedgerEntry(root.path, id);
    if (ledger == null) return expectedGen == 0;
    if (ledger.state == 'deleted') return false;
    if (expectedGen == 0) return ledger.gen == 1;
    return ledger.gen == expectedGen;
  }

  try {
    // R18-⑤ & R19-⑤-A/B: Probe existing catalog replaceability BEFORE touching
    // any snapshot when a catalog update is needed; treat already-indexed valid
    // snapshots with matching content version ID as intact (ignoring `savedAt`
    // differences); back up any genuinely repaired snapshot; register every new
    // snapshot BEFORE writing it; verify payloads BEFORE publishing the index
    // in a SINGLE atomic write.
    final needsCatalogUpdate = needsMerge ||
        legacyToPreserve.any(
          (item) => !existingIds.contains(projectVersionIdForBytes(item.bytes)),
        );
    if (needsCatalogUpdate && catalogFile.existsSync()) {
      await _probeReplaceable(catalogFile);
      await _probeReplaceable(catalogBakFile);
    }
    final seenIds = <String>{};
    final newEntries = <LocalProjectVersion>[];
    final itemsToVerify = <({
      String versionId,
      File snapFile,
      Uint8List bytes,
      String format,
      bool exactBytes,
    })>[];
    for (final item in legacyToPreserve) {
      final versionId = projectVersionIdForBytes(item.bytes);
      if (!seenIds.add(versionId)) continue;
      final snapFile =
          File('${historyDir.path}${Platform.pathSeparator}$versionId.json');
      final alreadyIndexed = existingIds.contains(versionId);
      if (alreadyIndexed) {
        var intact = false;
        Uint8List? prevSnapBytes;
        try {
          prevSnapBytes = await _readBytesWithWindowsRetry(snapFile);
          intact = _isValidJsonFormatBytes(prevSnapBytes, item.format) &&
              projectVersionIdForBytes(prevSnapBytes) == versionId;
        } on PathNotFoundException {
          prevSnapBytes = null;
          intact = false;
        }
        if (!intact) {
          Uint8List? prevSnapBakBytes;
          try {
            prevSnapBakBytes =
                await _readBytesWithWindowsRetry(File('${snapFile.path}.bak'));
          } on PathNotFoundException {
            prevSnapBakBytes = null;
          }
          if (prevSnapBytes == null && !snapFile.existsSync()) {
            createdSnaps.add((id: versionId, file: snapFile));
          } else {
            repairedSnaps.add((
              file: snapFile,
              prevBytes: prevSnapBytes,
              prevBakBytes: prevSnapBakBytes,
            ));
          }
          await _atomicWriteBytes(
            snapFile,
            item.bytes,
            projectsRootPath: root.path,
            // R20-B7: Never rotate a wrong-ID primary snapshot over a valid `.bak`!
            primaryBackupValidator: (raw) =>
                _isValidJsonFormatBytes(raw, item.format) &&
                projectVersionIdForBytes(raw) == versionId,
            shouldCommitInsideLock: generationStillValid,
          );
        }
        itemsToVerify.add((
          versionId: versionId,
          snapFile: snapFile,
          bytes: item.bytes,
          format: item.format,
          exactBytes: !intact,
        ));
        continue;
      }
      // R20-B5: Unconditionally track every unindexed target snapshot in
      // `createdSnaps` (even if an unindexed orphan from an earlier failed
      // attempt already sat on disk), and never rotate an unindexed orphan
      // into `.bak`.
      createdSnaps.add((id: versionId, file: snapFile));
      await _atomicWriteBytes(
        snapFile,
        item.bytes,
        projectsRootPath: root.path,
        primaryBackupValidator: (_) => false,
        shouldCommitInsideLock: generationStillValid,
      );
      if (!await generationStillValid()) {
        throw StateError('项目世代已变更，无法完成旧版本迁移备份：$id');
      }
      newEntries.add(LocalProjectVersion(
        id: versionId,
        name: name,
        kind: item.kind,
        createdAt: DateTime.now().toUtc(),
        revision: null,
        isMigrationBackup: true,
      ));
      itemsToVerify.add((
        versionId: versionId,
        snapFile: snapFile,
        bytes: item.bytes,
        format: item.format,
        exactBytes: true,
      ));
    }
    // Verify all written payloads BEFORE publishing `migration-history/catalog.json`.
    for (final vItem in itemsToVerify) {
      final persistedBytes =
          await _readJsonArtifact(vItem.snapFile, vItem.format);
      final payloadOk = persistedBytes != null &&
          (vItem.exactBytes
              ? _sameBytes(persistedBytes, vItem.bytes)
              : (_isValidJsonFormatBytes(persistedBytes, vItem.format) &&
                  projectVersionIdForBytes(persistedBytes) == vItem.versionId));
      if (!payloadOk) {
        throw StateError('项目世代已变更，无法完成旧版本迁移备份：$id');
      }
    }
    if (needsMerge || newEntries.isNotEmpty) {
      final merged = <LocalProjectVersion>[
        ...newEntries.reversed,
        ...existingVersions,
      ];
      await _atomicWriteBytes(
        catalogFile,
        _encodeVersionCatalog(merged),
        projectsRootPath: root.path,
        primaryBackupValidator: (raw) =>
            _isValidJsonFormatBytes(raw, 'bubble-caption-studio-history'),
        shouldCommitInsideLock: generationStillValid,
      );
    }
    // R20-B5: Do NOT run `_reclaimPendingMigrationOrphans` against the
    // uncommitted temporary index BEFORE `await action()` succeeds!
    final verifiedCatalog = await _readVersionCatalog(
      id,
      permanent: true,
      alreadyHoldingProjectOpLock: true,
      reclaimOrphans: false,
    );
    for (final vItem in itemsToVerify) {
      if (!verifiedCatalog.any((v) => v.id == vItem.versionId)) {
        throw StateError('项目世代已变更，无法完成旧版本迁移备份：$id');
      }
    }
    await action();
  } catch (err) {
    final cleanupErrors = <String>[];
    final failedOrphanNames = <String>[];
    try {
      if (prevCatBytes != null) {
        Uint8List? currentCat;
        try {
          currentCat = await _readBytesWithWindowsRetry(catalogFile);
        } on PathNotFoundException {
          currentCat = null;
        }
        if (currentCat == null || !_sameBytes(currentCat, prevCatBytes)) {
          await _writeBackupBytes(catalogFile, prevCatBytes);
        }
      } else {
        await _deleteFileWithWindowsRetry(catalogFile);
      }
    } catch (e) {
      cleanupErrors.add('迁移目录 ${catalogFile.path}：$e');
    }
    try {
      if (prevCatBakBytes != null) {
        Uint8List? currentBak;
        try {
          currentBak = await _readBytesWithWindowsRetry(catalogBakFile);
        } on PathNotFoundException {
          currentBak = null;
        }
        if (currentBak == null || !_sameBytes(currentBak, prevCatBakBytes)) {
          await _writeBackupBytes(catalogBakFile, prevCatBakBytes);
        }
      } else {
        await _deleteFileWithWindowsRetry(catalogBakFile);
      }
    } catch (e) {
      cleanupErrors.add('迁移目录备份 ${catalogBakFile.path}：$e');
    }
    // Restore any genuinely repaired pre-existing snapshots to exact prior state.
    for (final rep in repairedSnaps) {
      final repBak = File('${rep.file.path}.bak');
      try {
        if (rep.prevBytes != null) {
          await _writeBackupBytes(rep.file, rep.prevBytes!);
        } else {
          await _deleteFileWithWindowsRetry(rep.file);
        }
      } catch (e) {
        cleanupErrors.add('还原旧快照 ${rep.file.path}：$e');
      }
      try {
        if (rep.prevBakBytes != null) {
          await _writeBackupBytes(repBak, rep.prevBakBytes!);
        } else {
          await _deleteFileWithWindowsRetry(repBak);
        }
      } catch (e) {
        cleanupErrors.add('还原旧快照备份 ${repBak.path}：$e');
      }
    }
    // Re-read BOTH surviving copies even if restoring an index failed.
    // Unknown references mean "defer", never "unreferenced".
    Set<String>? surviving;
    if (createdSnaps.isNotEmpty) {
      try {
        surviving = await _migrationReferences(catalogFile);
      } on FileSystemException catch (error) {
        cleanupErrors.add('迁移目录引用：$error');
      }
    }
    for (final snap in createdSnaps) {
      if (existingIds.contains(snap.id)) continue;
      if (surviving == null) {
        failedOrphanNames.addAll(
            [p.basename(snap.file.path), '${p.basename(snap.file.path)}.bak']);
        continue;
      }
      if (surviving.contains(snap.id)) continue;
      final snapBak = File('${snap.file.path}.bak');
      try {
        // A snapshot can still be open by the reader that blocked
        // verification. Use the directory purge retry budget before
        // deferring this rollback to durable migrec cleanup.
        await _deleteFileWithWindowsRetry(snap.file, maxAttempts: 12);
      } catch (e) {
        cleanupErrors.add('迁移快照 ${snap.file.path}：$e');
        failedOrphanNames.add(p.basename(snap.file.path));
      }
      try {
        await _deleteFileWithWindowsRetry(snapBak, maxAttempts: 12);
      } catch (e) {
        cleanupErrors.add('迁移快照备份 ${snapBak.path}：$e');
        failedOrphanNames.add(p.basename(snapBak.path));
      }
    }
    if (failedOrphanNames.isNotEmpty) {
      try {
        await _writeMigrationCleanupRecord(
          root.path,
          id: id,
          hadHistoryDir: hadHistoryDir,
          orphanFiles: failedOrphanNames,
        );
      } catch (recErr) {
        cleanupErrors.add('迁移待清理记录：$recErr');
      }
    }
    if (!hadHistoryDir && cleanupErrors.isEmpty) {
      try {
        if (historyDir.existsSync() && historyDir.listSync().isEmpty) {
          historyDir.deleteSync();
        }
      } catch (e) {
        cleanupErrors.add('迁移目录文件夹 ${historyDir.path}：$e');
      }
    }
    if (cleanupErrors.isNotEmpty) {
      throw FileSystemException(
        '$err（迁移历史回滚异常：${cleanupErrors.join('; ')}）',
        catalogFile.path,
      );
    }
    rethrow;
  }

  // The primary, its backup and metadata are committed. A late sharing
  // violation leaves migrec in place for cold recovery, not a failed save.
  try {
    await _reclaimPendingMigrationOrphans(root, id,
        alreadyHoldingProjectOpLock: true);
  } catch (error) {
    _deferredCleanup(error);
  }
}

Future<Uint8List?> loadLocalProjectEdits(String id) async {
  _validateProjectId(id);
  final root = await _projectDirectory();
  final file = File(
    '${root.path}${Platform.pathSeparator}$id.edits.json',
  );
  return _readWithTxnSnapshot<Uint8List?>(
    rootPath: root.path,
    projectId: id,
    fromSnapshot: (active) async {
      if (active.kind != 'edits') return (handled: false, value: null);
      if (active.primaryCorrupt) {
        throw FormatException('项目主数据及备份无法通过格式校验：${file.path}');
      }
      if (!active.primaryPresent || active.primaryFile == null) {
        return (handled: true, value: null);
      }
      final bytes = await _readBytesWithWindowsRetry(File(active.primaryFile!));
      return (handled: true, value: bytes);
    },
    fromDisk: () => _readProjectPrimaryDisk(
      root,
      id,
      'edits',
      file,
      'bubble-caption-studio-edits',
    ),
  );
}

// H9-03 & R20-B1: Inspect ALL surviving primary & backup project artifacts
// independently so history recovery establishes a strictly newer revision above
// BOTH primary and `.bak`, aborts immediately on genuine non-ENOENT read/lock
// errors, and applies any pending `datarec` primary recovery records via SeqLock!
Future<int?> _inspectLocalProjectMaxPersistedRevisionDisk(
  Directory root,
  String id, {
  bool alreadyLocked = false,
}) async {
  final directory = await _incrementalDirectory(id, root: root);
  final primaryKinds = <(String, File, String)>[
    (
      'edits',
      File('${root.path}${Platform.pathSeparator}$id.edits.json'),
      'bubble-caption-studio-edits',
    ),
    (
      'manifest',
      File('${directory.path}${Platform.pathSeparator}manifest.json'),
      'bubble-caption-studio-manifest',
    ),
    (
      'packed',
      File('${root.path}${Platform.pathSeparator}$id.bcs.json'),
      'bubble-caption-studio',
    ),
  ];
  int? maxRevision;
  void considerBytes(Uint8List bytes, String format) {
    if (!_isValidJsonFormatBytes(bytes, format)) return;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map<String, dynamic>) {
        final rev = decoded['revision'];
        if (rev is int && rev >= 0) {
          if (maxRevision == null || rev > maxRevision!) {
            maxRevision = rev;
          }
        }
      }
    } catch (_) {
      // Confirmed format/JSON corruption is safe to skip.
    }
  }

  for (final (kind, primaryFile, format) in primaryKinds) {
    try {
      final primary = await _readProjectPrimaryDisk(
        root,
        id,
        kind,
        primaryFile,
        format,
        alreadyLocked: alreadyLocked,
      );
      if (primary != null) considerBytes(primary, format);
    } on FormatException {
      // Ordinary malformed payloads do not contribute a revision. Recovery
      // integrity failures are FileSystemException and must propagate.
    }
    final bakFile = File('${primaryFile.path}.bak');
    try {
      final bakBytes = await _readBytesWithWindowsRetry(bakFile);
      considerBytes(bakBytes, format);
    } on PathNotFoundException {
      // No backup exists.
    }
  }
  return maxRevision;
}

Future<int?> inspectLocalProjectMaxPersistedRevision(String id) async {
  _validateProjectId(id);
  final root = await _projectDirectory();
  return _readWithTxnSnapshot<int?>(
    rootPath: root.path,
    projectId: id,
    fromSnapshot: (active) async {
      if (active.kind == 'delete') return (handled: false, value: null);
      return (handled: true, value: active.maxRevision);
    },
    fromDisk: () => _inspectLocalProjectMaxPersistedRevisionDisk(root, id),
  );
}

Future<void> saveLocalProjectEdits(
  String id,
  String name,
  Uint8List bytes, {
  String? thumbnailBase64,
  bool preValidated = false,
  int? expectedGeneration,
}) async {
  _validateProjectId(id);
  // H8-02: Always structurally validate incoming bytes before writing/rotating.
  bytes = Uint8List.fromList(bytes);
  _validateJsonBytes(bytes, 'bubble-caption-studio-edits');
  final directory = await _projectDirectory();
  final entryLedger = await _readProjectLedgerEntry(directory.path, id);
  await _preflightCatalogReadable(directory);
  await _probeLedgerWritable(directory.path);
  if (entryLedger != null && entryLedger.state == 'deleted') {
    throw StateError('项目已被删除，已拒绝写入编辑层：$id');
  }
  if (entryLedger != null && entryLedger.state == 'staging') {
    throw StateError('项目主清单尚未保存，已拒绝写入孤立编辑层：$id');
  }
  final editsFile =
      File('${directory.path}${Platform.pathSeparator}$id.edits.json');
  Future<void> Function()? rollbackCatalogAndThumb;
  await _atomicWriteBytes(
    editsFile,
    bytes,
    projectsRootPath: directory.path,
    primaryBackupValidator: (raw) =>
        _isValidJsonFormatBytes(raw, 'bubble-caption-studio-edits'),
    wrapCommitLock: (commitBody) => _withProjectOpLock(directory.path, id, () async {
      final liveLedger = await _readProjectLedgerEntry(directory.path, id);
      if (liveLedger != null && liveLedger.state == 'deleted') {
        throw StateError('项目已被删除，已拒绝写入编辑层：$id');
      }
      if (liveLedger != null && liveLedger.state == 'staging') {
        throw StateError('项目主清单尚未保存，已拒绝写入孤立编辑层：$id');
      }
      if (expectedGeneration == null) {
        if (entryLedger != null &&
            (liveLedger == null || liveLedger.gen != entryLedger.gen)) {
          throw StateError('项目已重建，旧世代编辑层写入已拒绝：$id');
        }
        if (entryLedger == null && liveLedger != null && liveLedger.gen > 1) {
          throw StateError('项目已重建，旧世代编辑层写入已拒绝：$id');
        }
      }
      _assertKnownGeneration(
        directory.path,
        id,
        liveLedger,
        expectedGeneration: expectedGeneration,
        actionLabel: '编辑层写入',
      );
      await _healPrimaryDataRecoveryLocked(directory, id, 'edits', editsFile);
      final editsBumped = liveLedger == null;
      final editsGen = liveLedger?.gen ??
          await _updateProjectLedgerEntry(directory.path, id, state: 'alive');
      await _commitWithLedgerRollback(
        rootPath: directory.path,
        id: id,
        priorLedger: liveLedger,
        ledgerBumped: editsBumped,
        gen: editsGen,
        commitBody: () => _withProjectReadSnapshot(
          root: directory,
          id: id,
          kind: 'edits',
          targetFile: editsFile,
          expectedFormat: 'bubble-caption-studio-edits',
          updatesThumbnail: thumbnailBase64 != null,
          action: commitBody,
        ),
      );
    }),
    afterPrimaryBeforeBackup: (_, __, ___) async {
      rollbackCatalogAndThumb = await _publishCatalogAndThumbnailLocked(
        root: directory,
        id: id,
        name: name,
        thumbnailBase64: thumbnailBase64,
      );
    },
    onBackupPublishFailed: () async {
      if (rollbackCatalogAndThumb != null) {
        await rollbackCatalogAndThumb!();
      }
    },
    onPrimaryRollbackFailed: (unconfirmedBytes, confirmedPrimaryBytes) =>
        _writePrimaryDataRecovery(
      directory.path,
      id: id,
      kind: 'edits',
      unconfirmedBytes: unconfirmedBytes,
      confirmedPrimaryBytes: confirmedPrimaryBytes,
    ),
  );
}

Future<void> deleteLocalProject(String id) async {
  _validateProjectId(id);
  final root = await _projectDirectory();
  // R13-01 & R14-05: Remove from catalog (`syncBackup: true`) under `proj-op`,
  // and record deletion tombstone ONLY in `onCommittedInsideLock` (AFTER both
  // `catalog.json` and `catalog.json.bak` committed!). If catalog commit fails,
  // the project stays listed AND writable (never poisoned as `deleted`)!
  await _withProjectOpLock(root.path, id, () async {
    await _withProjectReadSnapshot(
      root: root,
      id: id,
      kind: 'delete',
      action: () async {
        LocalProjectSummary? removedSummary;
        var ledgerFailed = false;
        try {
          await _mutateProjectCatalog(
            (projects) {
              removedSummary =
                  projects.where((project) => project.id == id).firstOrNull;
              return [
                for (final project in projects)
                  if (project.id != id) project,
              ];
            },
            root: root,
            syncBackup: true,
            onCommittedInsideLock: (deletedBytes, _, __, ___) async {
              try {
                // R19-①-A: Atomically persist `needsPurge: true` WITH the
                // deletion tombstone BEFORE physical file removal begins, and
                // clear it ONLY after `_purgeProjectArtifacts` succeeds cleanly.
                await _updateProjectLedgerEntry(
                  root.path,
                  id,
                  state: 'deleted',
                  needsPurge: true,
                );
              } catch (ledgerError) {
                ledgerFailed = true;
                // Publish the one-way undo before releasing the catalog
                // lock. This also covers a failed restore of a failed delete.
                if (removedSummary != null) {
                  try {
                    await _writeCatalogRecovery(
                      root.path,
                      id: id,
                      unconfirmedName: '',
                      unconfirmedUpdatedAt:
                          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
                      previous: removedSummary,
                      unconfirmedCatalogSha256:
                          sha256.convert(deletedBytes).toString(),
                      restoreIfMissing: true,
                    );
                  } catch (recError) {
                    throw FileSystemException(
                      '删除账本及目录恢复标记写入失败：$ledgerError / $recError',
                      root.path,
                    );
                  }
                }
                rethrow;
              }
            },
          );
        } catch (deleteError) {
          final restoreTarget = removedSummary;
          if (ledgerFailed && restoreTarget != null) {
            // R15-B6: Ledger could not be published; put the catalog entry back so
            // the still-alive project is neither hidden nor unwritable.
            try {
              await _mutateProjectCatalog(
                (projects) => [
                  restoreTarget,
                  for (final project in projects)
                    if (project.id != id) project,
                ],
                root: root,
                syncBackup: true,
                compensating: true,
              );
            } catch (restoreError) {
              throw FileSystemException(
                '删除账本更新失败且目录 catalog.json 回滚受阻：$deleteError / $restoreError',
                root.path,
              );
            }
          }
          rethrow;
        }
      },
    );
    _knownProjectGen.remove(_knownGenKey(root.path, id));
    final firstError = await _purgeProjectArtifacts(
      root,
      id,
      includeIncrementalDir: true,
    );
    if (firstError != null) {
      throw firstError;
    }
    await _setProjectLedgerNeedsPurge(root.path, id, false);
  });
}
