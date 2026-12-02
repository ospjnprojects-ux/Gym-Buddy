import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'api.dart';
import 'checkin_model.dart';
import 'db.dart';

/// Upload state of a local media file.
const mediaPending = 'pending', mediaUploaded = 'uploaded', mediaDelete = 'delete';

/// Check-in media (photo, voice, video) lives on this phone only and is
/// never queued for upload (ADDENDUM M). Only feedback voice notes are
/// [mediaPending] and uploaded.
const mediaLocal = 'local';
const mediaFailed = 'failed'; // too large / file gone: never retried

/// Deleted on the server (or confirmed absent): the row stays as a marker so
/// the tombstone sweep does not DELETE it again at every sync.
const mediaGone = 'gone';

/// Pending/local media never referenced by a saved check-in or feedback (the
/// app was killed mid check-in / compose): older than [minAge] it is dropped. Young rows may belong to a sheet that
/// is still open.
List<MediaRow> orphanedMedia(
  Iterable<MediaRow> rows,
  Set<String> referenced, {
  DateTime? now,
  Duration minAge = const Duration(hours: 6),
}) {
  final cutoff = (now ?? DateTime.now()).toUtc().subtract(minAge);
  return [
    for (final r in rows)
      if ((r.state == mediaPending || r.state == mediaLocal) &&
          !referenced.contains(r.ref.id) &&
          (DateTime.tryParse(r.ref.createdAt)?.toUtc() ?? DateTime.utc(1970)).isBefore(cutoff))
        r,
  ];
}

/// Something that owns media: a session's check-in, a feedback message.
typedef MediaOwner = ({bool deleted, Iterable<MediaRef> media});

/// Ids used by live owners, and the refs held only by deleted ones.
({Set<String> referenced, List<MediaRef> fromDeleted}) mediaUsage(Iterable<MediaOwner> owners) {
  final referenced = <String>{
    for (final o in owners)
      if (!o.deleted) ...o.media.map((m) => m.id),
  };
  return (
    referenced: referenced,
    fromDeleted: [
      for (final o in owners)
        if (o.deleted) ...o.media.where((m) => !referenced.contains(m.id)),
    ],
  );
}

/// Media of deleted sessions/feedback that still has to be deleted on the
/// server: not referenced by anything live, and not already queued/gone.
List<MediaRef> tombstonedMedia(
  Iterable<MediaRef> fromDeleted,
  Set<String> referenced,
  Map<String, String> stateById,
) => [
  for (final m in fromDeleted)
    if (!referenced.contains(m.id) &&
        stateById[m.id] != mediaDelete &&
        stateById[m.id] != mediaGone)
      m,
];

/// What one PUT/DELETE answer means for the queue.
enum UploadOutcome { done, retry, tooLarge, quota, stop }

UploadOutcome classifyUpload(int status) => switch (status) {
  200 || 201 || 204 => UploadOutcome.done,
  413 => UploadOutcome.tooLarge,
  507 => UploadOutcome.quota,
  401 || 403 || 426 => UploadOutcome.stop, // logged out / must update: try next sync
  _ => UploadOutcome.retry,
};

/// One row of the local media table.
class MediaRow {
  MediaRow(this.ref, {this.state = mediaPending, this.attempts = 0, this.lastError});
  final MediaRef ref;
  String state;
  int attempts;
  String? lastError;

  factory MediaRow.fromRow(Map<String, Object?> r) => MediaRow(
    MediaRef(
      id: r['id'] as String,
      kind: r['kind'] as String,
      mime: r['mime'] as String?,
      bytes: (r['bytes'] as int?) ?? 0,
      durationS: r['duration_s'] as int?,
      createdAt: r['created_at'] as String?,
    ),
    state: r['state'] as String? ?? mediaPending,
    attempts: (r['attempts'] as int?) ?? 0,
    lastError: r['last_error'] as String?,
  );

  Map<String, Object?> toRow() => {
    'id': ref.id,
    'kind': ref.kind,
    'mime': ref.mime,
    'bytes': ref.bytes,
    'duration_s': ref.durationS,
    'created_at': ref.createdAt,
    'state': state,
    'attempts': attempts,
    'last_error': lastError,
  };
}

/// Upload order for a sync run: pending only, fewest failed attempts first
/// (a file that keeps failing never blocks fresh ones), then oldest, small
/// kinds (photos, voice) before videos.
List<MediaRow> planUploads(Iterable<MediaRow> rows) {
  int rank(String k) => k == kindVideo ? 1 : 0;
  return rows.where((r) => r.state == mediaPending).toList()..sort((a, b) {
    final c = a.attempts.compareTo(b.attempts);
    if (c != 0) return c;
    final k = rank(a.ref.kind).compareTo(rank(b.ref.kind));
    return k != 0 ? k : a.ref.createdAt.compareTo(b.ref.createdAt);
  });
}

/// Progress of the media part of a sync (null when idle).
typedef MediaProgress = ({int done, int total, String kind});

/// Private media files (`documents/media/<id>.<ext>`, never the gallery) and
/// the upload queue of FEEDBACK voice notes (check-in media never uploads).
class MediaStore with UserTable {
  MediaStore._();
  static final MediaStore instance = MediaStore._();

  @override
  String get table => 'media';

  /// Tests point this at a temp dir.
  static String? dirOverride;

  final progress = ValueNotifier<MediaProgress?>(null);
  final _downloads = <String, Future<File?>>{};

  Future<Directory> dir() async {
    final base = dirOverride ?? p.join((await getApplicationDocumentsDirectory()).path, 'media');
    final d = Directory(base);
    if (!d.existsSync()) await d.create(recursive: true);
    return d;
  }

  Future<File> fileFor(MediaRef m) async => File(p.join((await dir()).path, m.fileName));

  Future<MediaRow?> row(String id) async {
    final l = await rows(where: 'id = ?', args: [id]);
    return l.isEmpty ? null : MediaRow.fromRow(l.first);
  }

  Future<void> _save(MediaRow r) => put(r.toRow());

  /// Moves a captured/recorded file into private storage. Local only, unless
  /// [forFeedback] (a feedback voice note, the only media that uploads).
  Future<MediaRef> adopt(
    String srcPath,
    String kind, {
    int? durationS,
    String? mime,
    bool forFeedback = false,
  }) async {
    final src = File(srcPath);
    final ref = MediaRef(kind: kind, mime: mime, bytes: await src.length(), durationS: durationS);
    final dst = await fileFor(ref);
    try {
      await src.rename(dst.path);
    } on FileSystemException {
      await src.copy(dst.path); // other volume (cache dir): copy, then clean up
      try {
        await src.delete();
      } catch (_) {}
    }
    await _save(MediaRow(ref, state: forFeedback ? mediaPending : mediaLocal));
    return ref;
  }

  /// Never left the phone (check-in cancelled): drop file and row.
  Future<void> discard(MediaRef m) async {
    try {
      final f = await fileFor(m);
      if (f.existsSync()) await f.delete();
    } catch (_) {}
    await (await db).delete(table, where: 'user_id = ? AND id = ?', whereArgs: [Scope.uid, m.id]);
  }

  /// Removed by the user: the local file goes at the next sync (it stays until
  /// then so Undo works). A server DELETE is only sent for media that was
  /// uploaded before (older versions uploaded check-ins) or whose history is
  /// unknown (a tombstone from an older app).
  Future<void> markDeleted(MediaRef m) async {
    final existing = await row(m.id);
    final r = existing ?? MediaRow(m);
    if (r.state == mediaDelete) return;
    // Remember the previous state, so Undo does not queue the file again.
    r
      ..lastError = existing == null ? _undoUnknown : 'undo:${r.state}'
      ..state = mediaDelete;
    await _save(r);
  }

  static const _undoUnknown = 'undo:unknown';
  static const _wasUploaded = 'undo:uploaded';

  /// [markDeleted] for every ref (a whole session / feedback). Never throws.
  Future<void> markAllDeleted(Iterable<MediaRef> refs) async {
    for (final m in refs) {
      try {
        await markDeleted(m);
      } catch (_) {}
    }
  }

  /// Undo of [markDeleted]: back to the state it had before.
  Future<void> restore(MediaRef m) async {
    final r = await row(m.id) ?? MediaRow(m, state: mediaLocal);
    if (r.state == mediaDelete) {
      final was = (r.lastError ?? '').startsWith('undo:') ? r.lastError!.substring(5) : '';
      r.state = const {mediaUploaded, mediaPending, mediaLocal}.contains(was) ? was : mediaLocal;
    }
    r.lastError = null;
    await _save(r);
  }

  /// [restore] for every ref. Never throws.
  Future<void> restoreAll(Iterable<MediaRef> refs) async {
    for (final m in refs) {
      try {
        await restore(m);
      } catch (_) {}
    }
  }

  Future<void> _deleteFile(MediaRef m) async {
    try {
      final f = await fileFor(m);
      if (f.existsSync()) await f.delete();
    } catch (_) {}
  }

  /// The local file of [m]; null when it is not on this phone. Check-in media
  /// is never downloaded. Only with [download] (feedback voice notes) a missing
  /// file is fetched once from GET /api/media/{id} (e.g. after a reinstall).
  Future<File?> local(MediaRef m, {bool download = false}) async {
    final f = await fileFor(m);
    if (f.existsSync()) return f;
    if (!download) return null;
    return _downloads[m.id] ??= _download(m, f).whenComplete(() => _downloads.remove(m.id));
  }

  Future<File?> _download(MediaRef m, File f) async {
    if (!validMediaId(m.id)) return null;
    try {
      final req = http.Request('GET', await Api.uri('/api/media/${m.id}'))
        ..headers.addAll(await Api.authHeaders());
      final res = await req.send().timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return null;
      final tmp = File('${f.path}.part');
      final sink = tmp.openWrite();
      await res.stream.pipe(sink).timeout(const Duration(minutes: 5));
      await tmp.rename(f.path);
      if (await row(m.id) == null) await _save(MediaRow(m, state: mediaUploaded));
      return f;
    } catch (_) {
      return null;
    }
  }

  /// After the JSON sync: server DELETEs for media that was uploaded before
  /// and has been removed, then uploads of pending FEEDBACK voice notes (one
  /// by one, with a progress value). Failures are skipped (retried at the next
  /// sync) and never throw.
  ///
  /// [feedbackIds] are the ids of live feedback voice notes: the only media
  /// that may upload. Every other pending row (check-in media queued by an
  /// older version) is switched to [mediaLocal]; its file is kept.
  ///
  /// With [referenced] (ids used by live check-ins / feedback) old orphans are
  /// dropped, and media of deleted sessions/feedback ([fromDeleted]) is marked
  /// removed when nothing live uses it. A removed file is deleted locally
  /// first; a needed server DELETE is retried at every sync until it answers
  /// 200/204/404 (404 = already gone = success).
  Future<String> run({
    http.Client? client,
    Set<String>? referenced,
    Iterable<MediaRef> fromDeleted = const [],
    Set<String> feedbackIds = const {},
  }) async {
    final c = client ?? http.Client();
    var up = 0, del = 0, failed = 0;
    try {
      var all = (await rows()).map(MediaRow.fromRow).toList();
      if (referenced != null) {
        for (final r in orphanedMedia(all, referenced)) {
          await discard(r.ref);
        }
        final states = {for (final r in all) r.ref.id: r.state};
        for (final m in tombstonedMedia(fromDeleted, referenced, states)) {
          await markDeleted(m);
        }
        all = (await rows()).map(MediaRow.fromRow).toList();
      }
      // Drop upload queue entries of everything that is not feedback.
      for (final r in all) {
        if (r.state == mediaPending && !feedbackIds.contains(r.ref.id)) {
          r.state = mediaLocal;
          await _save(r);
        }
      }
      for (final r in all.where((r) => r.state == mediaDelete)) {
        await _deleteFile(r.ref); // the Undo window is long over
        final needsServer = r.lastError == _wasUploaded || r.lastError == _undoUnknown;
        final s = needsServer ? await _send(c, 'DELETE', r.ref) : 200;
        if (s == 200 || s == 204 || s == 404) {
          r
            ..state = mediaGone
            ..lastError = null;
          await _save(r);
          if (needsServer) del++;
        } else {
          failed++;
        }
      }
      final queue = planUploads(all.where((r) => feedbackIds.contains(r.ref.id)));
      for (final (i, r) in queue.indexed) {
        progress.value = (done: i, total: queue.length, kind: r.ref.kind);
        final o = await _upload(c, r);
        if (o == UploadOutcome.done) {
          up++;
        } else {
          failed++;
          if (o == UploadOutcome.quota || o == UploadOutcome.stop) break;
        }
      }
    } catch (_) {
      failed++;
    } finally {
      progress.value = null;
      if (client == null) c.close();
    }
    if (up + del + failed == 0) return '';
    return 'voice notes: $up uploaded${del > 0 ? ', $del removed' : ''}'
        '${failed > 0 ? ', $failed waiting' : ''}';
  }

  Future<int> _send(http.Client c, String method, MediaRef m, [File? body]) async {
    try {
      final uri = await Api.uri('/api/media/${m.id}${body == null ? '' : '?kind=${m.kind}&purpose=feedback'}');
      if (body == null) {
        final req = http.Request(method, uri)..headers.addAll(await Api.authHeaders());
        return (await c.send(req).timeout(const Duration(seconds: 20))).statusCode;
      }
      final len = await body.length();
      final req = http.StreamedRequest(method, uri)
        ..headers.addAll(await Api.authHeaders({'Content-Type': m.mime}))
        ..contentLength = len;
      final sent = c.send(req);
      await body.openRead().pipe(req.sink);
      // Generous: up to 80 MB over Wi-Fi.
      final res = await sent.timeout(Duration(seconds: 30 + len ~/ (100 * 1024)));
      await res.stream.drain<void>();
      return res.statusCode;
    } catch (_) {
      return -1;
    }
  }

  Future<UploadOutcome> _upload(http.Client c, MediaRow r) async {
    final f = await fileFor(r.ref);
    if (!f.existsSync()) {
      r
        ..state = mediaFailed
        ..lastError = 'file missing';
      await _save(r);
      return UploadOutcome.tooLarge;
    }
    var o = UploadOutcome.retry;
    for (var attempt = 0; attempt < 2 && o == UploadOutcome.retry; attempt++) {
      o = classifyUpload(await _send(c, 'PUT', r.ref, f));
    }
    switch (o) {
      case UploadOutcome.done:
        r
          ..state = mediaUploaded
          ..lastError = null;
      case UploadOutcome.tooLarge:
        r
          ..state = mediaFailed
          ..lastError = 'too large for the server';
      default:
        r
          ..attempts += 1
          ..lastError = o.name;
    }
    await _save(r);
    return o;
  }

  /// Media still waiting to upload (Settings line).
  Future<int> pendingCount() async => (await rows(where: 'state = ?', args: [mediaPending])).length;
}
