/// Models of the food name check and quiz (ADDENDUM Q1). Pure Dart.
library;

/// Where an ingredient comes from, normalised from the asset's free text
/// ("native to India (Western Ghats)", "introduced (Americas, 16th c.)",
/// "unsure ...").
enum Origin {
  native,
  introduced,
  unsure;

  static Origin parse(Object? raw) {
    final s = '${raw ?? ''}'.trim().toLowerCase();
    if (s.startsWith('native')) return native;
    if (s.startsWith('introduced')) return introduced;
    return unsure;
  }
}

/// One ingredient of the bundled reference (assets/food/ingredients.json).
class Ingredient {
  const Ingredient({
    required this.id,
    required this.nameEn,
    this.nameTe = '',
    this.transliteration = '',
    this.aliases = const [],
    this.group = '',
    this.origin = Origin.unsure,
    this.originText = '',
    this.availability = '',
    this.scientificName = '',
    this.ifctCode = '',
    this.ifctName = '',
    this.ifctMatch = '',
    this.ifctUrl = '',
    this.confidence = '',
    this.notes = '',
    this.uncertain = false,
  });

  final String id, nameEn;

  /// The Telugu name (a DRAFT until [verified]).
  final String nameTe;
  final String transliteration;
  final List<String> aliases;
  final String group;
  final Origin origin;

  /// The asset's original origin text (shown on the fact card).
  final String originText;
  final String availability, scientificName;
  final String ifctCode, ifctName, ifctMatch, ifctUrl;

  /// e.g. verified-by-source, verified-by-owner, draft, unsure.
  final String confidence;
  final String notes;

  /// Needs a name check first (the asset's uncertain flag or a weak confidence).
  final bool uncertain;

  bool get hasTelugu => nameTe.trim().isNotEmpty;
  bool get hasIfct => ifctCode.isNotEmpty;

  /// Confirmed by the owner (only then is a name no longer a draft).
  bool get verified => confidence == 'verified-by-owner';

  /// Is the origin a fact worth asking about (not 'unsure')?
  bool get hasOrigin => origin != Origin.unsure;

  /// Lower-case text searched by the facts page.
  String get searchText => [nameEn, nameTe, transliteration, ...aliases, scientificName].join(' ').toLowerCase();

  static String _s(Object? v) => v == null ? '' : '$v'.trim();

  /// Never throws on odd values; null when there is no id or English name.
  static Ingredient? tryJson(Object? raw) {
    if (raw is! Map) return null;
    final id = _s(raw['id']), en = _s(raw['name_en']);
    if (id.isEmpty || en.isEmpty) return null;
    final conf = _s(raw['confidence']).toLowerCase();
    final flag = raw['notes_uncertain'] ?? raw['uncertain'];
    final weak = conf.isNotEmpty && !conf.startsWith('verified');
    return Ingredient(
      id: id,
      nameEn: en,
      nameTe: _s(raw['name_te_draft'] ?? raw['name_te']),
      transliteration: _s(raw['te_transliteration']),
      aliases: [
        if (raw['aliases'] is List)
          for (final a in raw['aliases'] as List)
            if (_s(a).isNotEmpty) _s(a),
      ],
      group: _s(raw['group']),
      origin: Origin.parse(_s(raw['origin']).isNotEmpty ? raw['origin'] : raw['native_or_introduced']),
      originText: _s(raw['native_or_introduced']),
      availability: _s(raw['availability']),
      scientificName: _s(raw['scientific_name']),
      ifctCode: _s(raw['ifct_code']),
      ifctName: _s(raw['ifct_name']),
      ifctMatch: _s(raw['ifct_match']),
      ifctUrl: _s(raw['ifct_url']),
      confidence: conf,
      notes: _s(raw['notes']),
      uncertain: flag is bool ? flag : weak,
    );
  }
}

/// What the user says about a name.
enum Verdict {
  correct,
  wrong,
  unsure;

  static Verdict? parse(Object? v) {
    for (final e in values) {
      if (e.name == v) return e;
    }
    return null;
  }
}

/// What was checked: the Telugu name, or a fact (origin, group...).
const reviewFieldName = 'name_te', reviewFieldFact = 'fact';

/// Server limits (the server truncates/rejects longer text).
const reviewMaxSuggestion = 200, reviewMaxNote = 500;

/// One answer of the name check (a row of food_review).
class ReviewAnswer {
  const ReviewAnswer({
    required this.clientId,
    required this.ingredientId,
    required this.field,
    required this.verdict,
    required this.at,
    this.suggestion,
    this.note,
    this.sentAt,
  });

  /// Random uuid: the server de-duplicates on (user, client id).
  final String clientId, ingredientId, field;
  final Verdict verdict;
  final String? suggestion, note;

  /// UTC instants.
  final DateTime at;
  final DateTime? sentAt;

  bool get sent => sentAt != null;

  ReviewAnswer markSent(DateTime when) => ReviewAnswer(
    clientId: clientId,
    ingredientId: ingredientId,
    field: field,
    verdict: verdict,
    at: at,
    suggestion: suggestion,
    note: note,
    sentAt: when.toUtc(),
  );

  /// The body item of POST /api/food/review.
  Map<String, Object?> toWire() => {
    'client_id': clientId,
    'item_id': ingredientId,
    'field': field,
    'verdict': verdict.name,
    if (suggestion != null) 'suggestion': suggestion,
    if (note != null) 'note': note,
    'at': at.toUtc().toIso8601String(),
  };

  Map<String, Object?> toRow(String userId, {required DateTime updatedAt, bool deleted = false}) => {
    'user_id': userId,
    'id': clientId,
    'ingredient_id': ingredientId,
    'field': field,
    'verdict': verdict.name,
    'suggestion': suggestion,
    'note': note,
    'at': at.toUtc().toIso8601String(),
    'sent_at': sentAt?.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
    'deleted': deleted ? 1 : 0,
  };

  static ReviewAnswer? tryRow(Map<String, Object?> r) {
    final id = r['id'], ing = r['ingredient_id'], field = r['field'];
    final v = Verdict.parse(r['verdict']), at = DateTime.tryParse('${r['at']}');
    if (id is! String || ing is! String || field is! String || v == null || at == null) return null;
    return ReviewAnswer(
      clientId: id,
      ingredientId: ing,
      field: field,
      verdict: v,
      at: at.toUtc(),
      suggestion: r['suggestion'] as String?,
      note: r['note'] as String?,
      sentAt: DateTime.tryParse('${r['sent_at'] ?? ''}')?.toUtc(),
    );
  }
}

/// Trims [s]; null when empty; cut to [max] characters.
String? cleanText(String? s, int max) {
  final t = (s ?? '').trim();
  if (t.isEmpty) return null;
  return t.length <= max ? t : t.substring(0, max);
}

/// Totals shown on the check page and the send button.
class ReviewCounts {
  const ReviewCounts({
    this.total = 0,
    this.unsent = 0,
    this.correct = 0,
    this.wrong = 0,
    this.unsure = 0,
    this.ingredientsChecked = 0,
  });

  /// Live (not undone) answers.
  final int total, unsent, correct, wrong, unsure;

  /// Distinct ingredients with a settled (correct or wrong) name answer.
  final int ingredientsChecked;
}

// ---- quiz ----

enum QuizKind {
  /// English name shown, pick the Telugu name.
  enToTe,

  /// Telugu name shown, pick the English name.
  teToEn,

  /// Which food group?
  group,

  /// Native to India or introduced? (a DRAFT fact)
  origin,
}

class QuizOption {
  const QuizOption(this.text, {this.sub = ''});

  /// The answer text (Telugu script, English, a group...).
  final String text;

  /// Small extra line (a transliteration), may be empty.
  final String sub;

  @override
  String toString() => text;
}

class QuizQuestion {
  const QuizQuestion({
    required this.id,
    required this.kind,
    required this.ingredientId,
    required this.prompt,
    required this.options,
    required this.correctIndex,
    this.promptSub = '',
    this.draftFact = false,
    this.explanation = '',
  });

  /// Stable per kind and ingredient ("en_to_te:rice"): the gem key part.
  final String id;
  final QuizKind kind;
  final String ingredientId;

  /// The thing asked about (a name, a food).
  final String prompt;

  /// A transliteration under the prompt, may be empty.
  final String promptSub;
  final List<QuizOption> options;
  final int correctIndex;

  /// The answer is not verified yet: the UI marks it 'draft fact'.
  final bool draftFact;

  /// Shown with the right answer after a wrong pick.
  final String explanation;

  QuizOption get correct => options[correctIndex];
  bool isCorrect(int index) => index == correctIndex;

  /// A name question (a flag becomes a name_te answer).
  bool get isNameQuestion => kind == QuizKind.enToTe || kind == QuizKind.teToEn;
}

String quizKindCode(QuizKind k) => switch (k) {
  QuizKind.enToTe => 'en_to_te',
  QuizKind.teToEn => 'te_to_en',
  QuizKind.group => 'group',
  QuizKind.origin => 'origin',
};
