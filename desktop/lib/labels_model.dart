// ADDENDUM F2 "Products tab": the server's label reading (F1.2, server\labels.py) as the panel shows it.
// Pure Dart (no Flutter): models of GET /control/labels and GET /control/labels/{barcode}, the plain-language
// texts, the level rule (WATCH sees, CONTROL queues a job) and the error sentences. Lenient parsing: a missing or
// odd field never throws, it just shows as unknown.
import 'api.dart';
import 'control_api.dart';

String _s(Object? v) => v == null ? '' : '$v';
int _i(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
int? _iOrNull(Object? v) => v == null ? null : (v is num ? v.toInt() : int.tryParse('$v'));
bool _b(Object? v) => v == true || v == 1 || v == 'true';
double? _d(Object? v) {
  if (v is num) return v.isFinite ? v.toDouble() : null;
  final d = double.tryParse('${v ?? ''}'.trim());
  return d != null && d.isFinite ? d : null;
}

Map<String, dynamic> _m(Object? v) => v is Map ? v.cast<String, dynamic>() : {};
List<Map<String, dynamic>> _l(Object? v) =>
    v is List ? v.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList() : [];
List<String> _sl(Object? v) => v is List ? v.where((e) => e != null).map((e) => '$e').toList() : [];

// ------------------------------------------------------------- level rule
/// Reading a label and making a clean photo queue a job on the server: CONTROL or FULL. null = allowed.
String? labelJobBlockReason(ControlLevel? level) => levelNeedReason(ControlLevel.control, level);

// ------------------------------------------------------------------ jobs
class LabelJob {
  final String id, barcode, kind, state, source, createdAt, startedAt, finishedAt, waitingUntil, note, reason;
  final int attempts, ramWaits;
  const LabelJob({
    this.id = '',
    this.barcode = '',
    this.kind = 'read',
    this.state = 'queued',
    this.source = '',
    this.createdAt = '',
    this.startedAt = '',
    this.finishedAt = '',
    this.waitingUntil = '',
    this.note = '',
    this.reason = '',
    this.attempts = 0,
    this.ramWaits = 0,
  });

  bool get active => state == 'queued' || state == 'running';
  bool get failed => state == 'failed';

  factory LabelJob.fromJson(Map<String, dynamic> m) => LabelJob(
    id: _s(m['id']),
    barcode: _s(m['barcode']),
    kind: _s(m['kind']).isEmpty ? 'read' : _s(m['kind']),
    state: _s(m['state']).isEmpty ? 'queued' : _s(m['state']),
    source: _s(m['source']),
    createdAt: _s(m['created_at']),
    startedAt: _s(m['started_at']),
    finishedAt: _s(m['finished_at']),
    waitingUntil: _s(m['waiting_until']),
    note: _s(m['note']),
    reason: _s(m['reason']),
    attempts: _i(m['attempts']),
    ramWaits: _i(m['ram_waits']),
  );

  /// "Read the label", "Clean photo".
  String get kindLabel => kind == 'cutout' ? 'Clean photo' : 'Read the label';

  /// One plain line: "Waiting in the queue", "Running now", "Done (6.1 s)", "Failed: the label engine crashed".
  String get stateText => switch (state) {
    'queued' => note.isEmpty
        ? 'Waiting in the queue'
        : (note.toLowerCase().startsWith('waiting') ? _upperFirst(note) : 'Waiting: $note'),
    'running' => 'Running now',
    'done' => note.isNotEmpty ? 'Done ($note)' : 'Done',
    'failed' => reason.isNotEmpty ? 'Failed: $reason' : 'Failed',
    _ => state,
  };
}

String _upperFirst(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

// ---------------------------------------------------------------- status
class LabelStatus {
  /// "running", "stopped", or "unknown (read from files)".
  final String runner;
  final bool engineFound;
  final String engineOcr, engineCutout;
  final int? freeRamMb;
  final int minFreeRead, minFreeCutout;
  final bool autoQueue;
  final int queued, running, doneRecent, failedRecent;
  final List<LabelJob> queue, recent;
  final int withLabelPhotos, withProductPhoto, readReady, readFailed, cutoutReady;
  final List<String> barcodeMismatch;

  const LabelStatus({
    this.runner = 'unknown',
    this.engineFound = false,
    this.engineOcr = '',
    this.engineCutout = '',
    this.freeRamMb,
    this.minFreeRead = 1500,
    this.minFreeCutout = 1200,
    this.autoQueue = false,
    this.queued = 0,
    this.running = 0,
    this.doneRecent = 0,
    this.failedRecent = 0,
    this.queue = const [],
    this.recent = const [],
    this.withLabelPhotos = 0,
    this.withProductPhoto = 0,
    this.readReady = 0,
    this.readFailed = 0,
    this.cutoutReady = 0,
    this.barcodeMismatch = const [],
  });

  factory LabelStatus.fromJson(Object? j) {
    final m = _m(j), eng = _m(m['engine']), set = _m(m['settings']), cnt = _m(m['counts']), p = _m(m['products']);
    return LabelStatus(
      runner: _s(m['runner']).isEmpty ? 'unknown' : _s(m['runner']),
      engineFound: _b(eng['found']),
      engineOcr: _s(eng['ocr']),
      engineCutout: _s(eng['cutout']),
      freeRamMb: _iOrNull(m['free_ram_mb']),
      minFreeRead: _iOrNull(set['min_free_mb_read']) ?? 1500,
      minFreeCutout: _iOrNull(set['min_free_mb_cutout']) ?? 1200,
      autoQueue: _b(set['auto_queue']),
      queued: _i(cnt['queued']),
      running: _i(cnt['running']),
      doneRecent: _i(cnt['done_recent']),
      failedRecent: _i(cnt['failed_recent']),
      queue: _l(m['queue']).map(LabelJob.fromJson).toList(),
      recent: _l(m['recent']).map(LabelJob.fromJson).toList(),
      withLabelPhotos: _i(p['with_label_photos']),
      withProductPhoto: _i(p['with_product_photo']),
      readReady: _i(p['read_ready']),
      readFailed: _i(p['read_failed']),
      cutoutReady: _i(p['cutout_ready']),
      barcodeMismatch: _sl(p['barcode_mismatch']),
    );
  }

  bool get runnerRunning => runner == 'running';

  /// Jobs of [barcode] still waiting or running.
  List<LabelJob> activeFor(String barcode) => queue.where((j) => j.barcode == barcode && j.active).toList();

  /// Every barcode the status mentions (queue, recent jobs, barcode warnings), newest work first, no repeats.
  List<String> get knownBarcodes {
    final out = <String>[];
    for (final b in [...queue.map((j) => j.barcode), ...recent.map((j) => j.barcode), ...barcodeMismatch]) {
      if (b.isNotEmpty && !out.contains(b)) out.add(b);
    }
    return out;
  }

  /// "Label reader running · 1 waiting, 1 running · 2 done and 1 failed recently".
  String get summary {
    final parts = <String>[
      switch (runner) {
        'running' => 'Label reader running',
        'stopped' => 'Label reader stopped',
        _ => 'Label reader state unknown',
      },
    ];
    if (queued == 0 && running == 0) {
      parts.add('nothing in the queue');
    } else {
      parts.add([if (queued > 0) '$queued waiting', if (running > 0) '$running running'].join(', '));
    }
    if (doneRecent > 0 || failedRecent > 0) {
      parts.add('${[if (doneRecent > 0) '$doneRecent done', if (failedRecent > 0) '$failedRecent failed'].join(' and ')} recently');
    }
    return parts.join(' · ');
  }

  /// A plain warning about the engine or memory, or null.
  String? get warning {
    if (!engineFound) {
      return 'The label engine is not installed on the server (its separate Python environment was not found). '
          'Jobs wait and then fail until it is set up; see docs\\SETUP.md, "labels".';
    }
    if (runner == 'stopped') return 'The label reader is not running on the server. Restart the server to start it.';
    final free = freeRamMb;
    if ((queued > 0) && free != null && free < minFreeCutout) {
      return 'Only $free MB of memory is free on the server; jobs wait until at least $minFreeCutout MB '
          '($minFreeRead MB to read a label) is free.';
    }
    return null;
  }
}

// ------------------------------------------------------------- the reading
/// Label fields in the order of a printed table, with name and unit.
const labelFieldOrder = [
  'energy_kcal',
  'fat_g',
  'saturated_fat_g',
  'trans_fat_g',
  'cholesterol_mg',
  'sodium_mg',
  'carbohydrate_g',
  'total_sugars_g',
  'added_sugars_g',
  'fibre_g',
  'protein_g',
  'calcium_mg',
];

String labelFieldName(String f) => switch (f) {
  'energy_kcal' => 'Energy',
  'fat_g' => 'Fat',
  'saturated_fat_g' => 'Saturated fat',
  'trans_fat_g' => 'Trans fat',
  'cholesterol_mg' => 'Cholesterol',
  'sodium_mg' => 'Sodium',
  'carbohydrate_g' => 'Carbohydrate',
  'total_sugars_g' => 'Sugars',
  'added_sugars_g' => 'Added sugars',
  'fibre_g' => 'Fibre',
  'protein_g' => 'Protein',
  'calcium_mg' => 'Calcium',
  _ => f.replaceAll('_', ' '),
};

String labelFieldUnit(String f) => f.endsWith('_kcal') ? 'kcal' : (f.endsWith('_mg') ? 'mg' : 'g');

/// 40.8 -> "40.8", 10.0 -> "10", 0.00585 -> "0.0059".
String fmtNum(double? v) {
  if (v == null) return '-';
  if (v == v.roundToDouble()) return v.toStringAsFixed(0);
  final digits = v.abs() < 0.1 ? 4 : 2;
  return v.toStringAsFixed(digits).replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
}

String fmtValue(String field, double? v) => v == null ? '-' : '${fmtNum(v)} ${labelFieldUnit(field)}';

/// One self-check of the reading (server label_parse.self_checks). ok: true pass, false suspect, null not checked.
class LabelCheck {
  final String check, detail;
  final bool? ok;
  const LabelCheck({required this.check, this.ok, this.detail = ''});
  factory LabelCheck.fromJson(Map<String, dynamic> m) =>
      LabelCheck(check: _s(m['check']), ok: m['ok'] is bool ? m['ok'] as bool : null, detail: _s(m['detail']));

  String get title {
    if (check.startsWith('range_')) return '${labelFieldName(check.substring(6))} is in a believable range';
    return switch (check) {
      'energy_vs_macros' => 'Energy fits protein, carbohydrate and fat',
      'sugars<=carbohydrate' => 'Sugars are not more than carbohydrate',
      'added<=total_sugars' => 'Added sugars are not more than total sugars',
      'saturated<=fat' => 'Saturated fat is not more than fat',
      _ => check,
    };
  }

  /// "Passed", "Suspect: energy 408 vs 4P+4C+9F = 40.8", "Not checked: a value is missing".
  String get resultText => switch (ok) {
    true => detail.isEmpty ? 'Passed' : 'Passed ($detail)',
    false => detail.isEmpty ? 'Suspect value' : 'Suspect value: $detail',
    null => 'Not checked: a value it needs was not read',
  };
}

/// Two label photos read different values and neither could be preferred: left EMPTY (never guessed).
class LabelConflict {
  final String field;
  final Map<String, double?> values; // photo role -> value
  const LabelConflict(this.field, this.values);
  factory LabelConflict.fromJson(Map<String, dynamic> m) =>
      LabelConflict(_s(m['field']), {for (final e in _m(m['values']).entries) e.key: _d(e.value)});
  String get text =>
      '${labelFieldName(field)}: the photos disagree (${values.entries.map((e) => '${fmtValue(field, e.value)} on the ${_roleWord(e.key)} photo').join(', ')}), so it was left empty.';
}

String _roleWord(String role) => switch (role) {
  'nutrition' => 'nutrition table',
  'ingredients' => 'ingredients',
  'product' => 'product',
  _ => role,
};

/// "the nutrition table photo", "both label photos".
String sourcesText(List<String> roles) {
  if (roles.isEmpty) return '';
  if (roles.length > 1) return 'both label photos';
  return 'the ${_roleWord(roles.first)} photo';
}

/// The printed number under the bars vs the stored barcode (F1.0: an EAN-13 once mis-scanned as UPC-A).
class BarcodeCheck {
  final String barcode, note;
  final bool checkDigitOk, mismatch;
  final bool? matchesLabel;
  final List<String> printed;
  const BarcodeCheck({
    this.barcode = '',
    this.checkDigitOk = true,
    this.printed = const [],
    this.matchesLabel,
    this.mismatch = false,
    this.note = '',
  });
  factory BarcodeCheck.fromJson(Object? j) {
    final m = _m(j);
    return BarcodeCheck(
      barcode: _s(m['barcode']),
      checkDigitOk: m['check_digit_ok'] == null ? true : _b(m['check_digit_ok']),
      printed: _sl(m['printed']),
      matchesLabel: m['matches_label'] is bool ? m['matches_label'] as bool : null,
      mismatch: _b(m['mismatch']),
      note: _s(m['note']),
    );
  }

  /// The number on the label that differs from the stored one (when [mismatch]).
  String get labelShows => printed.firstWhere((p) => p != barcode, orElse: () => printed.isEmpty ? '' : printed.first);

  /// A plain warning, or null when there is nothing to warn about.
  String? get warning {
    if (mismatch) {
      return 'The label shows barcode ${labelShows.isEmpty ? '(another number)' : labelShows}, but this product is stored '
          'as $barcode. The phone probably mis-scanned it. Nothing was renamed.';
    }
    if (!checkDigitOk) return 'The stored barcode $barcode fails the barcode check digit (a mis-scan or a shop code).';
    return null;
  }
}

/// User-confirmed (phone / products table) vs server reading, per products-table key (server label_parse.compare).
class LabelComparison {
  final String key, verdict; // agree | differ | only_stored | only_server
  final double? stored, server;
  const LabelComparison({required this.key, required this.verdict, this.stored, this.server});
  factory LabelComparison.fromJson(String key, Map<String, dynamic> m) =>
      LabelComparison(key: key, verdict: _s(m['verdict']), stored: _d(m['stored']), server: _d(m['server']));

  bool get differs => verdict == 'differ';
  String get verdictText => switch (verdict) {
    'agree' => 'Agree',
    'differ' => 'Differ',
    'only_stored' => 'Not read by the server',
    'only_server' => 'Only the server read it',
    _ => verdict,
  };
}

/// Products-table keys in the order of the Products form.
const comparisonOrder = ['kcal', 'protein', 'carbs', 'fat', 'sugars', 'fiber', 'salt', 'sat_fat'];

/// "typed on a phone", "from Open Food Facts".
String confirmedSourceText(String source) {
  final s = source.startsWith('products_table:') ? source.substring('products_table:'.length) : source;
  return switch (s) {
    'user' || '' => 'the values typed on a phone',
    'openfoodfacts' => 'the values from Open Food Facts',
    'phone' || 'phone_confirmed' => 'the values confirmed on the phone',
    _ => 'the stored values ($s)',
  };
}

class CutoutInfo {
  final String state, reason, at;
  final List<String> files;
  const CutoutInfo({this.state = 'none', this.reason = '', this.at = '', this.files = const []});
  factory CutoutInfo.fromJson(Object? j) {
    final m = _m(j);
    return CutoutInfo(
      state: _s(m['state']).isEmpty ? 'none' : _s(m['state']),
      reason: _s(m['reason']),
      at: _s(m['at']).isNotEmpty ? _s(m['at']) : _s(m['failed_at']),
      files: _sl(m['files']),
    );
  }
}

/// label.json as the server wrote it (F1.2 NOTE). Every part optional.
class LabelReading {
  /// processing | ready | failed | none (only a cut-out ran) | '' (never read).
  final String state, reason, readAt, updatedAt, parser;
  final String engineName, engineVersion, engineModel;
  final double? totalSeconds;

  /// primary (nothing stored before) or second_opinion (compared with [userConfirmed]).
  final String result;
  final Map<String, double?> nutrition;
  final Map<String, List<String>> sources;
  final List<LabelConflict> conflicts;
  final double? servingSize;
  final String servingUnit, basis;
  final int? servingsPerPack;
  final String ingredientsRaw;
  final List<String> ingredients, additives, allergens, repairs;
  final List<LabelCheck> checks;
  final BarcodeCheck? barcodeCheck;
  final String confirmedSource;
  final Map<String, double?> confirmed;
  final List<LabelComparison> comparison;
  final CutoutInfo cutout;

  const LabelReading({
    this.state = '',
    this.reason = '',
    this.readAt = '',
    this.updatedAt = '',
    this.parser = '',
    this.engineName = '',
    this.engineVersion = '',
    this.engineModel = '',
    this.totalSeconds,
    this.result = 'primary',
    this.nutrition = const {},
    this.sources = const {},
    this.conflicts = const [],
    this.servingSize,
    this.servingUnit = '',
    this.basis = '',
    this.servingsPerPack,
    this.ingredientsRaw = '',
    this.ingredients = const [],
    this.additives = const [],
    this.allergens = const [],
    this.repairs = const [],
    this.checks = const [],
    this.barcodeCheck,
    this.confirmedSource = '',
    this.confirmed = const {},
    this.comparison = const [],
    this.cutout = const CutoutInfo(),
  });

  factory LabelReading.fromJson(Object? j) {
    final m = _m(j), merged = _m(m['merged']), eng = _m(m['engine']), tim = _m(m['timings']);
    final serving = _m(merged['serving']), user = _m(m['user_confirmed']), cmp = _m(m['comparison']);
    final nut = <String, double?>{for (final e in _m(merged['nutrition']).entries) e.key: _d(e.value)};
    final repairs = <String>[
      for (final ph in _m(m['photos']).values)
        for (final r in _sl(_m(ph)['repairs'])) r,
    ];
    final cmpList = [
      for (final k in [...comparisonOrder, ...cmp.keys.where((k) => !comparisonOrder.contains(k))])
        if (cmp[k] is Map) LabelComparison.fromJson(k, _m(cmp[k])),
    ];
    return LabelReading(
      state: _s(m['state']),
      reason: _s(m['reason']),
      readAt: _s(m['read_at']),
      updatedAt: _s(m['updated_at']),
      parser: _s(m['parser']),
      engineName: _s(eng['name']),
      engineVersion: _s(eng['version']),
      engineModel: _s(eng['model']),
      totalSeconds: _d(tim['total_s']),
      result: _s(m['result']).isEmpty ? 'primary' : _s(m['result']),
      nutrition: nut,
      sources: {for (final e in _m(merged['sources']).entries) e.key: _sl(e.value)},
      conflicts: _l(merged['conflicts']).map(LabelConflict.fromJson).toList(),
      servingSize: _d(serving['serving_size']),
      servingUnit: _s(serving['serving_unit']),
      basis: _s(serving['basis']),
      servingsPerPack: _iOrNull(serving['servings_per_pack']),
      ingredientsRaw: _s(merged['ingredients_raw']),
      ingredients: _sl(merged['ingredients']),
      additives: _sl(merged['additives']),
      allergens: _sl(merged['allergens']),
      repairs: repairs,
      checks: _l(merged['checks']).map(LabelCheck.fromJson).toList(),
      barcodeCheck: m['barcode_check'] is Map ? BarcodeCheck.fromJson(m['barcode_check']) : null,
      confirmedSource: _s(user['source']),
      confirmed: {for (final e in _m(user['nutrients']).entries) e.key: _d(e.value)},
      comparison: cmpList,
      cutout: CutoutInfo.fromJson(m['cutout']),
    );
  }

  bool get ready => state == 'ready';
  bool get processing => state == 'processing';
  bool get failed => state == 'failed';
  bool get secondOpinion => result == 'second_opinion' && comparison.isNotEmpty;
  bool get hasNutrition => nutrition.values.any((v) => v != null);
  int get suspectChecks => checks.where((c) => c.ok == false).length;
  int get differences => comparison.where((c) => c.differs).length;

  /// The table rows: printed order first, then anything unexpected the server sent.
  List<String> get nutritionFields => [
    ...labelFieldOrder.where(nutrition.containsKey),
    ...nutrition.keys.where((k) => !labelFieldOrder.contains(k)),
  ];

  /// "Serving 330 ml · 3 servings per pack · values per 100 ml", or ''.
  String get servingText => [
    if (servingSize != null) 'Serving ${fmtNum(servingSize)} ${servingUnit.isEmpty ? 'g' : servingUnit}',
    if (servingsPerPack != null) '$servingsPerPack servings per pack',
    if (basis.isNotEmpty) 'values $basis',
  ].join(' · ');

  /// "RapidOCR 3.10 (PP-OCRv6 small) · 6.2 s".
  String get engineText => [
    [engineName, engineVersion].where((s) => s.isNotEmpty).join(' '),
    if (engineModel.isNotEmpty) '($engineModel)',
    if (totalSeconds != null) '· ${fmtNum(totalSeconds)} s',
  ].where((s) => s.isNotEmpty).join(' ');
}

/// GET /control/labels/{barcode}.
class LabelResult {
  final String barcode;

  /// null = the server has never read this product.
  final LabelReading? label;
  final bool hasCutout, hasClean;
  final Map<String, bool> photos;
  final List<LabelJob> jobs;
  const LabelResult({
    required this.barcode,
    this.label,
    this.hasCutout = false,
    this.hasClean = false,
    this.photos = const {},
    this.jobs = const [],
  });

  factory LabelResult.fromJson(Object? j, {String barcode = ''}) {
    final m = _m(j);
    return LabelResult(
      barcode: _s(m['barcode']).isEmpty ? barcode : _s(m['barcode']),
      label: m['label'] is Map ? LabelReading.fromJson(m['label']) : null,
      hasCutout: _b(m['has_cutout']),
      hasClean: _b(m['has_clean']),
      photos: {for (final e in _m(m['photos']).entries) e.key: _b(e.value)},
      jobs: _l(m['jobs']).map(LabelJob.fromJson).toList(),
    );
  }

  bool get hasLabelPhoto => photos['nutrition'] == true || photos['ingredients'] == true;
  bool get hasProductPhoto => photos['product'] == true;
  List<LabelJob> get activeJobs => jobs.where((j) => j.active).toList();
  LabelJob? activeJob(String kind) => jobs.where((j) => j.active && j.kind == kind).lastOrNull;

  /// The newest finished job of [kind] (the server lists them oldest first).
  LabelJob? lastFinished(String kind) => jobs.where((j) => !j.active && j.kind == kind).lastOrNull;

  /// "Read", "Reading now", "Waiting to be read", "Read failed", "Not read yet".
  String get readStateText {
    final a = activeJob('read');
    if (a != null) return a.state == 'running' ? 'Reading now' : 'Waiting to be read';
    final l = label;
    if (l == null || l.state.isEmpty || l.state == 'none') return 'Not read yet';
    return switch (l.state) {
      'ready' => l.secondOpinion ? (l.differences > 0 ? 'Read: differs from the stored values' : 'Read: agrees with the stored values') : 'Read',
      'processing' => 'Reading now',
      'failed' => 'Read failed',
      _ => l.state,
    };
  }

  /// Why Read cannot be pressed for this product (photos / a job already waiting), or null.
  String? readBlocked() {
    if (!hasLabelPhoto) return 'No label photo of this product on the server yet, so there is nothing to read.';
    final a = activeJob('read');
    if (a != null) return a.state == 'running' ? 'The label is being read right now.' : 'Already waiting in the queue.';
    return null;
  }

  String? cutoutBlocked() {
    if (!hasProductPhoto) return 'No product photo on the server yet, so there is nothing to cut out.';
    final a = activeJob('cutout');
    if (a != null) return a.state == 'running' ? 'The clean photo is being made right now.' : 'Already waiting in the queue.';
    return null;
  }
}

/// POST answer: {queued, already_queued, skipped[{barcode, reason}]} -> one plain sentence.
String queueAnswerText(String kind, Object? answer) {
  final m = _m(answer);
  final what = kind == 'cutout' ? 'Making the clean photo' : 'Reading the label';
  if (_sl(m['queued']).isNotEmpty) {
    return '$what is queued. The server runs one job at a time, when it is idle and has enough free memory.';
  }
  if (_sl(m['already_queued']).isNotEmpty) return '$what is already in the queue.';
  final skipped = _l(m['skipped']);
  if (skipped.isNotEmpty) return 'Not queued: ${_s(skipped.first['reason'])}.';
  return 'The server did not queue anything.';
}

// ---------------------------------------------------------------- errors
/// Turns a failed label call into a sentence for this screen (the control layer's own sentence otherwise).
ApiException labelsError(ApiException e, {String? barcode, String? kind}) {
  if (e is ControlException) {
    switch (e.kind) {
      case ControlFailure.tooOld:
        return ApiException(
          'This server has no label reading yet (it came with the F1.2 server update). Update the server and restart it.',
          e.status,
        );
      case ControlFailure.invalid when e.status == 404:
        final t = e.message.toLowerCase();
        if (t.contains('no label photo')) {
          return ApiException('This product has no label photo on the server, so there is nothing to read.', 404);
        }
        if (t.contains('no product photo')) {
          return ApiException('This product has no product photo on the server, so there is nothing to cut out.', 404);
        }
        if (t.contains('no such product')) {
          return ApiException(
            'The server has no photos or label reading for ${barcode == null ? 'this barcode' : 'barcode $barcode'}.',
            404,
          );
        }
      case ControlFailure.unreachable || ControlFailure.timeout:
        return ApiException("Can't reach the server right now. The label information comes back by itself.", e.status);
      default:
        break;
    }
  }
  return e;
}
