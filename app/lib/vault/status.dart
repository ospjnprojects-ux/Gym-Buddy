// What the header indicator and the Data activity screen show.
import 'dart:async';

enum VaultState {
  /// Backup is off: nothing is sent ("Nothing leaves this phone").
  off,

  /// Backed up (or nothing to do); [VaultStatus.lastBackupAt] and [VaultStatus.pending].
  idle,

  /// A send/receive is running: done / total items, bytes so far.
  sending,

  /// Waiting, nothing lost: see [VaultStatus.pause].
  paused,

  /// Something failed: see [VaultStatus.error]; the queue is kept.
  error,

  /// The server signed this phone out: sync stopped, local data kept.
  revoked,
}

enum PauseReason {
  /// The user pressed Pause.
  user,
  noWifi,
  notCharging,
  offline,

  /// "Ask me before each send" and the user said Not now.
  askDeclined,
}

enum ErrorReason { quota, server, noKey, unauthorized, rejected }

class VaultStatus {
  const VaultStatus._(
    this.state, {
    this.lastBackupAt,
    this.pending = 0,
    this.done = 0,
    this.total = 0,
    this.bytes = 0,
    this.pause,
    this.error,
  });

  const VaultStatus.off() : this._(VaultState.off);
  const VaultStatus.idle({DateTime? lastBackupAt, int pending = 0})
    : this._(VaultState.idle, lastBackupAt: lastBackupAt, pending: pending);
  const VaultStatus.sending({required int done, required int total, int bytes = 0})
    : this._(VaultState.sending, done: done, total: total, bytes: bytes);
  const VaultStatus.paused(PauseReason reason, {int pending = 0, DateTime? lastBackupAt})
    : this._(VaultState.paused, pause: reason, pending: pending, lastBackupAt: lastBackupAt);
  const VaultStatus.error(ErrorReason reason, {int pending = 0, DateTime? lastBackupAt})
    : this._(VaultState.error, error: reason, pending: pending, lastBackupAt: lastBackupAt);
  const VaultStatus.revoked() : this._(VaultState.revoked);

  final VaultState state;
  final DateTime? lastBackupAt;
  final int pending, done, total, bytes;
  final PauseReason? pause;
  final ErrorReason? error;

  bool get isSending => state == VaultState.sending;

  @override
  bool operator ==(Object other) =>
      other is VaultStatus &&
      other.state == state &&
      other.lastBackupAt == lastBackupAt &&
      other.pending == pending &&
      other.done == done &&
      other.total == total &&
      other.bytes == bytes &&
      other.pause == pause &&
      other.error == error;

  @override
  int get hashCode => Object.hash(state, lastBackupAt, pending, done, total, bytes, pause, error);

  @override
  String toString() =>
      'VaultStatus(${state.name}${pause != null ? ' ${pause!.name}' : ''}${error != null ? ' ${error!.name}' : ''}'
      '${state == VaultState.sending ? ' $done/$total' : ''}${pending > 0 ? ' pending $pending' : ''})';
}

/// Current value plus a broadcast stream of changes (no duplicates).
class StatusHub {
  VaultStatus _current = const VaultStatus.off();
  final _c = StreamController<VaultStatus>.broadcast();

  VaultStatus get current => _current;
  Stream<VaultStatus> get stream => _c.stream;

  void set(VaultStatus s) {
    if (s == _current) return;
    _current = s;
    if (!_c.isClosed) _c.add(s);
  }

  Future<void> close() => _c.close();
}
