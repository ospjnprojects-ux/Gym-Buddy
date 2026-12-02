// ADDENDUM F2 "Products tab": state of the server's label reading (F1.2) for the panel. It talks only to
// /control/labels (WATCH reads, CONTROL queues). Photos: the server has NO /control route for product photos,
// so they are shown only on THIS PC, through the same admin-key routes the Products tab already uses
// (/admin/products/{barcode}/photo/{role} and /admin/labels/{barcode}/image/{cutout|clean}).
import 'package:flutter/foundation.dart';

import 'api.dart';
import 'control_api.dart';
import 'controller.dart';
import 'labels_model.dart';

/// A barcode the panel accepts for a lookup: 8-14 digits (server labels.valid_barcode).
bool validLabelBarcode(String s) => RegExp(r'^[0-9]{8,14}$').hasMatch(s);

class LabelsController extends ChangeNotifier {
  final ControlAdminApi api;
  LabelsController(this.api);

  LabelStatus? status;
  String? statusError;
  bool statusLoaded = false;

  /// Per barcode: the last answer, or why it failed.
  final Map<String, LabelResult> results = {};
  final Map<String, String> resultErrors = {};
  final Set<String> _loading = {}, _again = {}, _sending = {};

  /// The barcode on screen (its result is kept fresh by [poll]).
  String? focus;

  /// The Products detail panel shows the label reading (true) or the product form (false); kept while
  /// another product is chosen.
  bool detailShowsLabel = false;
  int _polls = 0;
  bool _polling = false;

  bool get remote => api.isRemote;

  /// null = this panel may queue label jobs; otherwise the plain reason (WATCH).
  String? get jobBlockReason => labelJobBlockReason(api.level);
  bool isLoading(String barcode) => _loading.contains(barcode);
  bool isSending(String kind, String barcode) => _sending.contains('$kind:$barcode');

  Future<void> refreshStatus() async {
    try {
      status = LabelStatus.fromJson(await api.labelsStatus());
      statusError = null;
    } on ApiException catch (e) {
      statusError = labelsError(e).message;
    } finally {
      statusLoaded = true;
      notifyListeners();
    }
  }

  Future<void> loadResult(String barcode) async {
    if (_loading.contains(barcode)) {
      _again.add(barcode); // an answer already on its way may be older than what changed: ask once more after it
      return;
    }
    _loading.add(barcode);
    notifyListeners();
    try {
      results[barcode] = LabelResult.fromJson(await api.labelResult(barcode), barcode: barcode);
      resultErrors.remove(barcode);
    } on ApiException catch (e) {
      final err = labelsError(e, barcode: barcode);
      if (err.status == 404) results.remove(barcode); // the product is gone (or never had photos)
      resultErrors[barcode] = err.message;
    } finally {
      _loading.remove(barcode);
      notifyListeners();
    }
    if (_again.remove(barcode)) await loadResult(barcode);
  }

  /// Shows [barcode] (null = nothing): loads its result if it is not here yet.
  Future<void> setFocus(String? barcode) async {
    if (focus == barcode && (barcode == null || results.containsKey(barcode) || _loading.contains(barcode))) return;
    focus = barcode;
    notifyListeners();
    if (barcode != null) await loadResult(barcode);
  }

  /// One refresh while the Products tab is visible: the queue, and the barcode on screen when one of its jobs
  /// is waiting or running (otherwise every 4th time, so a job queued elsewhere still shows up).
  Future<void> poll() async {
    if (_polling) return;
    _polling = true;
    try {
      await refreshStatus();
      final f = focus;
      if (f == null) return;
      final r = results[f];
      final busy = (status?.activeFor(f).isNotEmpty ?? false) || (r?.activeJobs.isNotEmpty ?? false);
      if (busy || r == null || _polls % 4 == 0) await loadResult(f);
    } finally {
      _polls++;
      _polling = false;
    }
  }

  /// Queues 'read' or 'cutout' for [barcode]; returns the sentence to show. Throws [ApiException] (plain).
  Future<String> queue(String kind, String barcode) async {
    final key = '$kind:$barcode';
    if (_sending.contains(key)) return 'Already sent.';
    _sending.add(key);
    notifyListeners();
    try {
      final answer = await api.queueLabelJob(kind, barcode);
      return queueAnswerText(kind, answer);
    } on ApiException catch (e) {
      throw labelsError(e, barcode: barcode, kind: kind);
    } finally {
      _sending.remove(key);
      notifyListeners();
      await Future.wait([loadResult(barcode), refreshStatus()]);
    }
  }

  // ------------------------------------------------------------ photos
  /// Only the server's own PC can show photos (admin key); another server has no /control photo route.
  bool get canShowPhotos => api.local != null;

  /// [which]: an original (nutrition | ingredients | product) or a server-made one (cutout | clean). null = none.
  String? photoUrl(String barcode, String which) {
    final l = api.local;
    if (l == null) return null;
    final bc = Uri.encodeComponent(barcode);
    if (which == 'cutout' || which == 'clean') {
      // the file is replaced in place by a new job: its time busts the image cache
      final at = results[barcode]?.label?.cutout.at ?? '';
      return '${l.baseUrl}/admin/labels/$bc/image/$which${at.isEmpty ? '' : '?v=${Uri.encodeQueryComponent(at)}'}';
    }
    return l.productPhotoUrl(barcode, which);
  }

  Map<String, String> get photoHeaders => api.local?.authHeaders ?? const {};
}

final _byController = Expando<LabelsController>('labels');

/// The label state of a signed-in panel (kept while the panel lives, so switching tabs keeps it).
/// null = no server login (the old admin-key window): the label views are not shown.
LabelsController? labelsFor(ServerController c) {
  final a = c.api;
  if (a is! ControlAdminApi) return null;
  return _byController[c] ??= LabelsController(a);
}
