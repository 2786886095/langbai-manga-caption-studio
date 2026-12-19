import 'dart:async';

typedef RevisionWriter = Future<void> Function();

/// Serializes durable writes and merges only writes that have not started.
/// Awaiting enqueue/flush never acknowledges a revision before its write commits.
class RevisionSaveQueue {
  RevisionSaveQueue({int persistedRevision = -1, this.onStateChanged})
      : _persistedRevision = persistedRevision,
        _requestedRevision = persistedRevision;

  final void Function()? onStateChanged;
  int _persistedRevision;
  int _requestedRevision;
  _PendingWrite? _pending;
  bool _writing = false;
  bool _scheduled = false;
  int? _activeRevision;
  Object? _lastError;
  StackTrace? _lastErrorStack;
  final _waiters = <_RevisionWaiter>[];

  int get persistedRevision => _persistedRevision;
  int get requestedRevision => _requestedRevision;
  int? get pendingRevision => _pending?.revision;
  bool get isWriting => _writing || _scheduled;
  bool get isDirty => _persistedRevision < _requestedRevision;
  Object? get lastError => _lastError;

  int _forceSeq = 0;
  int _completedForceSeq = 0;
  int _pendingForceRevision = -1;

  Future<int> enqueue(
    int revision,
    RevisionWriter write, {
    bool force = false,
  }) {
    if (revision < 0) throw ArgumentError.value(revision, 'revision');
    if (!force && revision <= _persistedRevision) {
      return Future.value(_persistedRevision);
    }
    if (revision > _requestedRevision) _requestedRevision = revision;
    final token = force ? ++_forceSeq : 0;
    if (force && revision > _pendingForceRevision) {
      _pendingForceRevision = revision;
    }
    final waiter = _RevisionWaiter(revision, forceToken: token);
    _waiters.add(waiter);
    final shouldReplacePending = force ||
        ((_activeRevision == null || revision > _activeRevision!) &&
            (_pending == null ||
                (!_pending!.force && revision >= _pending!.revision) ||
                revision > _pending!.revision));
    if (shouldReplacePending) {
      final prev = _pending;
      final effectiveForce = force || (prev?.force ?? false);
      final effectiveForceToken =
          prev != null && prev.forceToken > token ? prev.forceToken : token;
      _pending = _PendingWrite(
        revision,
        write,
        force: effectiveForce,
        forceToken: effectiveForceToken,
      );
    }
    _schedule();
    onStateChanged?.call();
    return waiter.completer.future;
  }

  Future<int> flush() {
    if (!isDirty && _completedForceSeq >= _forceSeq && !_writing && !_scheduled && _pending == null) {
      return Future.value(_persistedRevision);
    }
    if (!_writing && !_scheduled && _pending == null) {
      return Future<int>.error(
        _lastError ?? StateError('Requested revision has not been persisted'),
        _lastErrorStack,
      );
    }
    final waiter = _RevisionWaiter(_requestedRevision, forceToken: _forceSeq);
    _waiters.add(waiter);
    _schedule();
    return waiter.completer.future;
  }

  void _schedule() {
    if (_writing || _scheduled || _pending == null) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      unawaited(_drain());
    });
  }

  Future<void> _drain() async {
    if (_writing) return;
    _writing = true;
    onStateChanged?.call();
    try {
      while (_pending != null) {
        final task = _pending!;
        _pending = null;
        _activeRevision = task.revision;
        try {
          await task.write();
          if (task.revision > _persistedRevision) {
            _persistedRevision = task.revision;
          }
          if (task.forceToken > _completedForceSeq) {
            _completedForceSeq = task.forceToken;
          }
          // R24: If a previous forced write failed and completed its attempt,
          // and a subsequent higher/equal revision write succeeds with no
          // newer forced task pending, advance _completedForceSeq so flush()
          // recovers cleanly instead of remaining permanently wedged.
          if (_completedForceSeq < _forceSeq &&
              _pending == null &&
              _pendingForceRevision >= 0 &&
              task.revision >= _pendingForceRevision) {
            _completedForceSeq = _forceSeq;
          }
          if (_completedForceSeq >= _forceSeq) {
            _pendingForceRevision = -1;
          }
          _lastError = null;
          _lastErrorStack = null;
          _completeThrough(_persistedRevision, _completedForceSeq);
        } catch (error, stack) {
          _lastError = error;
          _lastErrorStack = stack;
          _failThrough(task.revision, task.forceToken, error, stack);
        }
        _activeRevision = null;
        onStateChanged?.call();
      }
    } finally {
      _writing = false;
      _activeRevision = null;
      if (_pending == null && _waiters.isNotEmpty) {
        final orphaned = List<_RevisionWaiter>.of(_waiters);
        _waiters.clear();
        final err = _lastError ??
            StateError('Requested revision has not been persisted');
        final stack = _lastErrorStack ?? StackTrace.current;
        for (final waiter in orphaned) {
          if (waiter.revision <= _persistedRevision &&
              waiter.forceToken <= _completedForceSeq) {
            waiter.completer.complete(_persistedRevision);
          } else {
            waiter.completer.completeError(err, stack);
          }
        }
      }
      onStateChanged?.call();
      _schedule();
    }
  }

  void _completeThrough(int revision, int completedForceSeq) {
    final completed = _waiters
        .where((w) =>
            w.revision <= revision && w.forceToken <= completedForceSeq)
        .toList();
    _waiters.removeWhere(
        (w) => w.revision <= revision && w.forceToken <= completedForceSeq);
    for (final waiter in completed) {
      waiter.completer.complete(revision);
    }
  }

  void _failThrough(
    int revision,
    int forceToken,
    Object error,
    StackTrace stack,
  ) {
    final failed = _waiters
        .where((w) =>
            w.revision <= revision &&
            (w.forceToken == 0 || w.forceToken <= forceToken))
        .toList();
    _waiters.removeWhere((w) =>
        w.revision <= revision &&
        (w.forceToken == 0 || w.forceToken <= forceToken));
    for (final waiter in failed) {
      waiter.completer.completeError(error, stack);
    }
  }
}

class _PendingWrite {
  const _PendingWrite(
    this.revision,
    this.write, {
    this.force = false,
    this.forceToken = 0,
  });
  final int revision;
  final RevisionWriter write;
  final bool force;
  final int forceToken;
}

class _RevisionWaiter {
  _RevisionWaiter(this.revision, {this.forceToken = 0});
  final int revision;
  final int forceToken;
  final completer = Completer<int>();
}
