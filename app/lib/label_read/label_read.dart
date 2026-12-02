/// Label reading (ADDENDUM F1.1): pure-Dart parsers for OCR output of food
/// label photos. Feed it [OcrBox]es (from ML Kit on the phone, F1.3, or the
/// RapidOCR JSON of tools/label_bench), get a [LabelReading] back.
///
/// ```dart
/// final r = readLabel(boxes);
/// r.nutrition.value(Nutrient.protein);            // per 100 g/ml
/// r.nutrition.field(Nutrient.protein)?.sources;   // boxes to highlight
/// final both = mergeReadings(r, readLabel(boxes2)); // two photos
/// final live = voteReadings([r1, r2, r3]).reading;  // several live frames
/// r.nutrition.field(Nutrient.sodium)?.suggestion;   // one-tap fix, never applied
/// ```
///
/// D2-C number safeguards (no language model ever predicts a number): unit
/// sanity, physics checks, ranked look-alike-digit suggestions, multi-frame
/// voting, spelling repair, ingredient-list numbers kept out of nutrition.
library;

export 'checks.dart'
    show
        RdaResult,
        checkValues,
        confusableDigits,
        kjPerKcal,
        per100Max,
        rdaConsistency,
        rdaReference,
        saltPerSodium;
export 'ingredients_parser.dart'
    show additivesIn, allergenVocab, cleanIngredientText, splitTopLevel;
export 'label_reader.dart';
export 'merge.dart';
export 'model.dart';
export 'ocr_box.dart';
export 'spelling.dart'
    show
        LabelVocabulary,
        builtInVocabulary,
        editDistance,
        maxRepairDistance,
        repairWord;
export 'vote.dart';
