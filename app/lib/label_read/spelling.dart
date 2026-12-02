import 'dart:math' as math;

import 'model.dart';
import 'ocr_box.dart';

// D2-C 5: spelling repair of nutrient names and ingredient words by edit
// distance against vocabularies, using the neighbouring words to decide.
// No language model. Hard rules: a repair is always recorded (WordRepair +
// FieldFlag.spellingRepaired), never goes far (1 edit for words of 4-7
// letters, 2 for 8+, same first letter), never touches a known word, and an
// ambiguous repair (two equally close words, no context to choose) is not
// made.

/// Words of nutrition tables (lower case).
const nutrientVocabulary = <String>[
  'energy',
  'calories',
  'calorie',
  'kcal',
  'protein',
  'proteins',
  'carbohydrate',
  'carbohydrates',
  'carbs',
  'total',
  'sugar',
  'sugars',
  'added',
  'fat',
  'fats',
  'saturated',
  'saturates',
  'trans',
  'cholesterol',
  'sodium',
  'salt',
  'fibre',
  'fiber',
  'dietary',
  'calcium',
  'nutrition',
  'nutritional',
  'information',
  'serving',
  'servings',
  'serve',
  'per',
  'values',
  'value',
  'approx',
  'approximate',
  'typical',
  'which',
  'monounsaturated',
  'polyunsaturated',
  'iron',
  'potassium',
  'vitamin',
];

/// Two-word phrases of nutrition tables: the context that decides between
/// two equally close repairs.
const nutrientPhrases = <String>[
  'total fat',
  'saturated fat',
  'trans fat',
  'total sugars',
  'total sugar',
  'added sugars',
  'added sugar',
  'dietary fibre',
  'dietary fiber',
  'nutrition information',
  'nutritional information',
  'serving size',
  'total carbohydrate',
  'of which',
  'which sugars',
  'which saturates',
  'servings per',
  'per serving',
  'per serve',
  'approximate values',
  'typical values',
];

/// Common label words that are NOT ingredients (built in).
const ingredientLabelWords = <String>[
  'water',
  'carbonated',
  'sugar',
  'salt',
  'milk',
  'wheat',
  'flour',
  'malt',
  'barley',
  'extract',
  'extracts',
  'acidity',
  'regulator',
  'regulators',
  'permitted',
  'natural',
  'artificial',
  'flavour',
  'flavours',
  'flavor',
  'flavors',
  'flavouring',
  'flavoring',
  'substances',
  'substance',
  'colour',
  'colours',
  'color',
  'colors',
  'preservative',
  'preservatives',
  'class',
  'emulsifier',
  'emulsifiers',
  'stabiliser',
  'stabilisers',
  'stabilizer',
  'stabilizers',
  'thickener',
  'thickeners',
  'antioxidant',
  'antioxidants',
  'raising',
  'agent',
  'agents',
  'edible',
  'vegetable',
  'oil',
  'oils',
  'palm',
  'palmolein',
  'sunflower',
  'soybean',
  'soya',
  'refined',
  'iodised',
  'iodized',
  'pasteurized',
  'pasteurised',
  'toned',
  'double',
  'active',
  'lactic',
  'cultures',
  'culture',
  'mint',
  'cranberry',
  'quillaia',
  'spices',
  'spice',
  'condiments',
  'cocoa',
  'solids',
  'powder',
  'starch',
  'maize',
  'corn',
  'glucose',
  'syrup',
  'fructose',
  'dextrose',
  'invert',
  'butter',
  'cream',
  'ghee',
  'whey',
  'skimmed',
  'yeast',
  'gluten',
  'nuts',
  'peanut',
  'peanuts',
  'cashew',
  'almond',
  'almonds',
  'sesame',
  'mustard',
  'celery',
  'egg',
  'eggs',
  'fish',
  'lecithin',
  'citric',
  'acid',
  'ascorbic',
  'sodium',
  'bicarbonate',
  'ammonium',
  'benzoate',
  'sorbate',
  'caramel',
  'dried',
  'dehydrated',
  'concentrate',
  'juice',
  'fruit',
  'pulp',
  'honey',
  'jaggery',
  'chocolate',
  'vanilla',
  'vanillin',
  'identical',
  'nature',
  'food',
  'foods',
  'added',
  'contains',
  'liquid',
  'glucose',
  'maltodextrin',
  'sucralose',
  'aspartame',
  'acesulfame',
  'potassium',
  'calcium',
  'carbonate',
  'phosphate',
  'citrate',
  'xanthan',
  'guar',
  'gum',
  'gums',
  'pectin',
  'carrageenan',
  'monosodium',
  'glutamate',
  'tartrazine',
  'sunset',
  'yellow',
  'carmine',
  'mono',
  'diglycerides',
  'fatty',
  'acids',
  'esters',
  'hydrogenated',
  'interesterified',
  'fat',
  'fats',
  'vitamins',
  'minerals',
  'protein',
  'isolate',
  'hydrolysed',
  'wholegrain',
  'whole',
  'grain',
  'oats',
  'rye',
  'semolina',
  'gram',
  'pulses',
  'lentils',
  'beans',
  'tomato',
  'onion',
  'garlic',
  'ginger',
  'chilli',
  'pepper',
  'turmeric',
  'coriander',
  'cumin',
  'cardamom',
  'cinnamon',
  'clove',
  'nutmeg',
  'saffron',
  'coconut',
  'groundnut',
  'cottonseed',
  'rapeseed',
  'canola',
  'olive',
  'rice',
  'sulphite',
  'sulphites',
  'traces',
  'nitrogen',
  'carbon',
  'dioxide',
  'beer',
  'based',
  'alcoholic',
  'non',
  'diet',
  'lime',
  'lemon',
  'orange',
  'mango',
  'apple',
  'strawberry',
  'banana',
  'pineapple',
  'grape',
];

/// Ordinary words seen on labels: never repaired into something else.
const generalLabelWords = <String>[
  'store',
  'cool',
  'dry',
  'place',
  'best',
  'before',
  'months',
  'month',
  'from',
  'date',
  'manufacture',
  'manufactured',
  'marketed',
  'packed',
  'for',
  'unit',
  'sale',
  'price',
  'inclusive',
  'taxes',
  'not',
  'expose',
  'direct',
  'heat',
  'sunlight',
  'allergen',
  'declaration',
  'made',
  'may',
  'serve',
  'chilled',
  'follow',
  'the',
  'and',
  'used',
  'general',
  'advice',
  'adults',
  'daily',
  'contribution',
  'tells',
  'you',
  'how',
  'much',
  'nutrient',
  'recommended',
  'percentage',
  'content',
  'less',
  'than',
  'more',
  'ingredients',
  'ingredient',
  'batch',
  'code',
  'scan',
  'see',
  'license',
  'licence',
  'lic',
  'address',
  'phone',
  'website',
  'email',
  'consumer',
  'care',
  'please',
  'contact',
  'net',
  'quantity',
  'weight',
  'pack',
  'packet',
  'bottle',
  'pouch',
  'with',
  'without',
  'and',
  'or',
  'of',
  'in',
  'to',
  'is',
  'are',
  'this',
  'that',
  'use',
  'by',
  'keep',
  'away',
  'refrigerate',
  'refrigerated',
  'after',
  'opening',
  'once',
  'opened',
  'days',
  'shake',
  'well',
  'veg',
  'vegetarian',
  'lower',
  'higher',
  'needs',
  'calculated',
  'basis',
  'allowance',
  'mrp',
  'expiry',
  'exp',
  'mfg',
  'lot',
  'only',
  'other',
  'also',
  'free',
  'low',
  'high',
  'rich',
  'source',
  'good',
  'india',
  'made',
  'country',
  'origin',
  'storage',
  'directions',
  'instructions',
  'strictly',
  'avoid',
  'littering',
  'dispose',
  'local',
  'waste',
  'guidelines',
  'reg',
  'regd',
  'office',
  'factory',
  'plot',
  'road',
  'hills',
  'customer',
  'toll',
  'brand',
  'trade',
  'mark',
  'proprietary',
  'product',
  'products',
  'dates',
  'day',
  'buy',
  'if',
  'seal',
  'broken',
  'tampered',
  'sold',
  'loose',
  'size',
  'number',
  'times',
];

/// Small list of additive names (words) seen in ingredient lists.
const additiveWords = <String>[
  'quillaia',
  'benzoate',
  'sorbate',
  'metabisulphite',
  'sulphite',
  'citric',
  'malic',
  'tartaric',
  'lactic',
  'acetic',
  'phosphoric',
  'ascorbic',
  'tocopherol',
  'tocopherols',
  'lecithin',
  'lecithins',
  'carrageenan',
  'pectin',
  'xanthan',
  'guar',
  'agar',
  'gelatin',
  'gelatine',
  'caramel',
  'annatto',
  'curcumin',
  'tartrazine',
  'carmine',
  'erythrosine',
  'beetroot',
  'paprika',
  'carotene',
  'chlorophyll',
  'aspartame',
  'acesulfame',
  'sucralose',
  'saccharin',
  'stevia',
  'steviol',
  'glycosides',
  'sorbitol',
  'maltitol',
  'xylitol',
  'polydextrose',
  'maltodextrin',
  'glutamate',
  'inosinate',
  'guanylate',
  'bicarbonate',
  'carbonate',
  'phosphate',
  'phosphates',
  'diphosphate',
  'triphosphate',
  'polyphosphate',
  'citrate',
  'citrates',
  'propionate',
  'nitrite',
  'nitrate',
  'silicon',
  'dioxide',
  'cellulose',
  'methylcellulose',
  'carboxymethyl',
  'diglycerides',
  'monoglycerides',
  'polysorbate',
  'sucrose',
  'esters',
  'regulator',
  'emulsifier',
  'stabiliser',
  'stabilizer',
  'thickener',
  'humectant',
  'glazing',
  'anticaking',
  'antioxidant',
  'preservative',
  'sweetener',
  'enhancer',
  'leavening',
];

/// The vocabularies the repair works with (lower case).
class LabelVocabulary {
  LabelVocabulary({
    Iterable<String> nutrientWords = nutrientVocabulary,
    Iterable<String> ingredientWords = const [],
    Iterable<String> phrases = nutrientPhrases,
    Iterable<String> generalWords = generalLabelWords,
  }) : nutrient = {for (final w in nutrientWords) w.toLowerCase()},
       ingredient = {
         for (final w in [
           ...ingredientLabelWords,
           ...additiveWords,
           ...ingredientWords,
         ])
           w.toLowerCase(),
       },
       phrases = {for (final p in phrases) p.toLowerCase()},
       general = {for (final w in generalWords) w.toLowerCase()} {
    known = {...nutrient, ...ingredient, ...general};
  }

  /// Built-in vocabulary plus the names and aliases of
  /// `app/assets/food/ingredients.json` (the decoded JSON: `{items: [{name_en,
  /// aliases}]}`). Bad input is ignored.
  factory LabelVocabulary.withIngredientsJson(Object? json) {
    final words = <String>{};
    final phrases = <String>{...nutrientPhrases};
    final items = json is Map ? json['items'] : null;
    if (items is List) {
      for (final it in items) {
        if (it is! Map) continue;
        final names = <String>[
          if (it['name_en'] is String) it['name_en'] as String,
          if (it['aliases'] is List)
            for (final a in it['aliases'] as List)
              if (a is String) a,
        ];
        for (final name in names) {
          final ws = RegExp(r'[a-z]+')
              .allMatches(name.toLowerCase().replaceAll(RegExp(r'\(.*?\)'), ''))
              .map((m) => m.group(0)!)
              .toList();
          for (final w in ws) {
            if (w.length >= 3) words.add(w);
          }
          for (var i = 0; i + 1 < ws.length; i++) {
            phrases.add('${ws[i]} ${ws[i + 1]}');
          }
        }
      }
    }
    return LabelVocabulary(ingredientWords: words, phrases: phrases);
  }

  final Set<String> nutrient;
  final Set<String> ingredient;
  final Set<String> phrases;
  final Set<String> general;
  late final Set<String> known;
}

final LabelVocabulary _builtIn = LabelVocabulary();

/// The built-in vocabulary (nutrient words, common ingredient and additive
/// words, ordinary label words).
LabelVocabulary get builtInVocabulary => _builtIn;

/// Optimal string alignment distance (a swap of two neighbours = 1 edit).
int editDistance(String a, String b) {
  final n = a.length, m = b.length;
  final d = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (var i = 0; i <= n; i++) {
    d[i][0] = i;
  }
  for (var j = 0; j <= m; j++) {
    d[0][j] = j;
  }
  for (var i = 1; i <= n; i++) {
    for (var j = 1; j <= m; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      var v = math.min(
        math.min(d[i - 1][j] + 1, d[i][j - 1] + 1),
        d[i - 1][j - 1] + cost,
      );
      if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) {
        v = math.min(v, d[i - 2][j - 2] + 1);
      }
      d[i][j] = v;
    }
  }
  return d[n][m];
}

/// Digits OCR reads for letters inside words.
const _digitAsLetter = {'0': 'o', '1': 'l', '5': 's'};

/// The most edits a repair may make for a word of [len] letters.
int maxRepairDistance(int len) => len >= 8 ? 2 : (len >= 4 ? 1 : 0);

/// Repairs one word against [vocab] (lower case). [left]/[right]: the
/// neighbouring words (lower case, may be empty) used to choose between two
/// equally close words. [nextChar]: the character right after the word in
/// the text ('' at the end). Returns (repaired lower-case word, reason) or
/// null when the word stays as read.
(String, String)? repairWord(
  String word,
  Set<String> vocab,
  LabelVocabulary v, {
  String left = '',
  String right = '',
  String nextChar = '',
}) {
  final low = word.toLowerCase();
  final letters = RegExp('[a-z]').allMatches(low).length;
  if (letters < 3) return null;
  if (v.known.contains(low)) return null;
  if (RegExp(r'\d').hasMatch(low)) {
    // a digit read for a letter: only inside the word, or a final 0/1 that
    // is not the start of a number ("Tota1 Fat", "Cho1estero1"); the result
    // must be a vocabulary word exactly
    if (RegExp(r'^\d').hasMatch(low)) return null;
    final sb = StringBuffer();
    for (var i = 0; i < low.length; i++) {
      final ch = low[i];
      final m = _digitAsLetter[ch];
      if (m == null) {
        if (RegExp(r'\d').hasMatch(ch)) return null;
        sb.write(ch);
        continue;
      }
      final last = i == low.length - 1;
      if (last) {
        if (ch == '5') return null; // "Sugar5" may be sugar 5 g
        if (RegExp(r'[\d.,]').hasMatch(nextChar)) return null;
      }
      sb.write(m);
    }
    final mapped = sb.toString();
    if (!vocab.contains(mapped)) {
      // "Ca1ium" -> "calium": one more edit to a long vocabulary word, same
      // first letter, and only one such word
      if (mapped.length < 6) return null;
      final near = [
        for (final w in vocab)
          if (w.length >= 6 &&
              w[0] == mapped[0] &&
              (w.length - mapped.length).abs() <= 1 &&
              editDistance(mapped, w) == 1)
            w,
      ];
      if (near.length != 1) return null;
      return (near.single, 'a digit was read for a letter, and 1 edit');
    }
    // "Fat1" -> "fatl"? not a word; but "Sugar1" -> "sugarl" is not either.
    // A final digit whose removal leaves a vocabulary word may be a value.
    if (RegExp(r'[015]$').hasMatch(low) &&
        vocab.contains(mapped.substring(0, mapped.length - 1))) {
      return null;
    }
    return (mapped, 'a digit was read for a letter');
  }
  final maxD = maxRepairDistance(low.length);
  if (maxD == 0) return null;
  var best = <String>[];
  var bestD = maxD + 1;
  for (final w in vocab) {
    if (w.length < 4 || w[0] != low[0]) continue;
    if ((w.length - low.length).abs() > maxD) continue;
    final d = editDistance(low, w);
    if (d > maxD) continue;
    // a 2-edit repair only into a long word
    if (d == 2 && w.length < 8) continue;
    if (d < bestD) {
      bestD = d;
      best = [w];
    } else if (d == bestD) {
      best.add(w);
    }
  }
  if (best.isEmpty) return null;
  if (best.length == 1) {
    return (
      best.single,
      '$bestD edit${bestD == 1 ? '' : 's'} from "${best.single}"',
    );
  }
  // two equally close words: the neighbours decide ("total sugars")
  final ctx = [
    for (final w in best)
      if (v.phrases.contains('$left $w') || v.phrases.contains('$w $right')) w,
  ];
  if (ctx.length == 1) {
    return (
      ctx.single,
      '$bestD edit from "${ctx.single}", chosen by the next word',
    );
  }
  return null;
}

String _matchCase(String original, String repaired) {
  if (original == original.toUpperCase()) return repaired.toUpperCase();
  if (original[0] == original[0].toUpperCase()) {
    return repaired[0].toUpperCase() + repaired.substring(1);
  }
  return repaired;
}

final _wordRx = RegExp(r'[A-Za-z][A-Za-z015]*');

/// Repairs the words of [text] against [vocab]. Returns the new text and the
/// repairs (with [boxId] and [where]).
(String, List<WordRepair>) repairText(
  String text,
  Set<String> vocab,
  LabelVocabulary v, {
  int boxId = -1,
  String where = 'ingredient',
}) {
  final ms = _wordRx.allMatches(text).toList();
  if (ms.isEmpty) return (text, const []);
  final words = [for (final m in ms) m.group(0)!.toLowerCase()];
  final repaired = [...words];
  final repairs = <WordRepair>[];
  final sb = StringBuffer();
  var pos = 0;
  for (var i = 0; i < ms.length; i++) {
    final m = ms[i];
    final next = m.end < text.length ? text[m.end] : '';
    final r = repairWord(
      m.group(0)!,
      vocab,
      v,
      left: i > 0 ? repaired[i - 1] : '',
      right: i + 1 < words.length ? words[i + 1] : '',
      nextChar: next,
    );
    sb.write(text.substring(pos, m.start));
    if (r == null) {
      sb.write(m.group(0));
    } else {
      final out = _matchCase(m.group(0)!, r.$1);
      repaired[i] = r.$1;
      sb.write(out);
      repairs.add(WordRepair(boxId, m.group(0)!, out, where, r.$2));
    }
    pos = m.end;
  }
  sb.write(text.substring(pos));
  return (sb.toString(), repairs);
}

final _unitNumber = RegExp(r'\d\s*(?:g|mg|kcal|kj)\b', caseSensitive: false);

/// A box that looks like part of a nutrition table (a label cell or a row
/// with values), not an ingredient list.
bool looksLikeNutritionBox(String text) {
  final low = text.toLowerCase();
  if (low.contains('ingred')) return false;
  final words = RegExp('[a-z]+').allMatches(low).length;
  final commas = ','.allMatches(low).length;
  if (commas >= 2 && !_unitNumber.hasMatch(low)) return false;
  return words <= 5 || RegExp(r'\d').hasMatch(low);
}

/// Repairs nutrient words in the boxes that look like nutrition-table cells
/// ("Cho1estero1 (mg)" -> "Cholesterol (mg)", "Sturated Fat" -> "Saturated
/// Fat"). Boxes keep their id and corners.
(List<OcrBox>, List<WordRepair>) repairNutrientBoxes(
  List<OcrBox> boxes,
  LabelVocabulary v,
) {
  final out = <OcrBox>[];
  final repairs = <WordRepair>[];
  for (final b in boxes) {
    if (!looksLikeNutritionBox(b.text)) {
      out.add(b);
      continue;
    }
    final (t, rs) = repairText(
      b.text,
      v.nutrient,
      v,
      boxId: b.id,
      where: 'nutrient',
    );
    out.add(rs.isEmpty ? b : b.withText(t));
    repairs.addAll(rs);
  }
  return (out, repairs);
}
