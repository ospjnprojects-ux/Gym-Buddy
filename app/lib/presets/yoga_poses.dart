/// The yoga POSE DICTIONARY (ADDENDUM P): a vocabulary to pick from, with the
/// names in the three scripts - sa Devanagari Sanskrit (the original), te
/// Telugu, en English - plus a transliteration and a short description.
/// There are NO ready-made flows or sessions: the user defines their own.
///
/// Every entry is DRAFTED and marked reviewed = false until the user has
/// checked the spellings (docs/YOGA_NAMES_REVIEW.md lists the same table).
/// Descriptions are English only for now (sa/te left empty on purpose).
library;

import '../yoga_block.dart';

class PoseDef {
  const PoseDef(
    this.key,
    this.sa,
    this.te,
    this.en,
    this.translit,
    this.descEn, {
    this.holdS = 30,
    this.reviewed = false,
    this.flag = '',
  });

  /// Stable dictionary key (stored in YogaPose.key).
  final String key;

  /// Names: Devanagari, Telugu, English; [translit] is the Latin spelling
  /// of the Sanskrit name.
  final String sa, te, en, translit;

  /// Short how-to (English).
  final String descEn;

  /// Suggested hold, seconds.
  final int holdS;

  /// True only after the user reviewed the spellings.
  final bool reviewed;

  /// Why the spelling needs a close look (shown in the review table).
  final String flag;

  Map<String, String> get names => {'sa': sa, 'te': te, 'en': en};
  Map<String, String> get descriptions => {'sa': '', 'te': '', 'en': descEn};

  /// A pose of a block (copies the names; the description is the English
  /// how-to).
  YogaPose toPose({int? holdS}) =>
      YogaPose(key: key, names: names, holdS: holdS ?? this.holdS, description: descEn);
}

const yogaPoses = <PoseDef>[
  PoseDef('tadasana', 'ताडासन', 'తాడాసనం', 'Mountain pose', 'Tāḍāsana',
      'Stand tall, feet together, weight even, arms by the sides, crown of the head lifting.'),
  PoseDef('vrksasana', 'वृक्षासन', 'వృక్షాసనం', 'Tree pose', 'Vṛkṣāsana',
      'Stand on one leg, sole of the other foot on the calf or thigh, palms together at the chest.'),
  PoseDef('utkatasana', 'उत्कटासन', 'ఉత్కటాసనం', 'Chair pose', 'Utkaṭāsana',
      'Sit back as if into a chair, arms overhead, weight in the heels.'),
  PoseDef('ardha_chakrasana', 'अर्धचक्रासन', 'అర్ధచక్రాసనం', 'Half wheel pose', 'Ardhacakrāsana',
      'Stand, hands on the lower back, gently arch back lifting the chest.', holdS: 20),
  PoseDef('pada_hastasana', 'पादहस्तासन', 'పాదహస్తాసనం', 'Hand-to-foot pose', 'Pādahastāsana',
      'Fold forward from the hips and hold the feet or the floor beside them.'),
  PoseDef('uttanasana', 'उत्तानासन', 'ఉత్తానాసనం', 'Standing forward bend', 'Uttānāsana',
      'Hinge at the hips, let the head and arms hang, knees soft.'),
  PoseDef('trikonasana', 'त्रिकोणासन', 'త్రికోణాసనం', 'Triangle pose', 'Trikoṇāsana',
      'Feet wide, reach to the front shin, other arm up, chest open to the side.'),
  PoseDef('virabhadrasana_1', 'वीरभद्रासन १', 'వీరభద్రాసనం 1', 'Warrior I', 'Vīrabhadrāsana I',
      'Deep lunge, back foot angled, arms overhead, hips facing forward.',
      flag: 'Numeral: Devanagari digit / Latin digit in Telugu - confirm.'),
  PoseDef('virabhadrasana_2', 'वीरभद्रासन २', 'వీరభద్రాసనం 2', 'Warrior II', 'Vīrabhadrāsana II',
      'Deep lunge, arms stretched sideways, gaze over the front hand.',
      flag: 'Numeral: Devanagari digit / Latin digit in Telugu - confirm.'),
  PoseDef('virabhadrasana_3', 'वीरभद्रासन ३', 'వీరభద్రాసనం 3', 'Warrior III', 'Vīrabhadrāsana III',
      'Balance on one leg, torso and the other leg level with the floor, arms forward.',
      holdS: 20, flag: 'Numeral: Devanagari digit / Latin digit in Telugu - confirm.'),
  PoseDef('adho_mukha_svanasana', 'अधोमुखश्वानासन', 'అధోముఖశ్వానాసనం', 'Downward-facing dog',
      'Adho Mukha Śvānāsana',
      'Hands and feet down, hips lifted high, long spine, heels reaching to the floor.',
      holdS: 45),
  PoseDef('urdhva_mukha_svanasana', 'ऊर्ध्वमुखश्वानासन', 'ఊర్ధ్వముఖశ్వానాసనం', 'Upward-facing dog',
      'Ūrdhva Mukha Śvānāsana',
      'Thighs lifted, arms straight, chest open, tops of the feet on the floor.',
      holdS: 20),
  PoseDef('bhujangasana', 'भुजङ्गासन', 'భుజంగాసనం', 'Cobra pose', 'Bhujaṅgāsana',
      'Lie face down, hands under the shoulders, lift the chest with a long neck, hips on the floor.'),
  PoseDef('dhanurasana', 'धनुरासन', 'ధనురాసనం', 'Bow pose', 'Dhanurāsana',
      'Lie face down, hold the ankles, kick back and lift the chest and thighs.', holdS: 20),
  PoseDef('ustrasana', 'उष्ट्रासन', 'ఉష్ట్రాసనం', 'Camel pose', 'Uṣṭrāsana',
      'Kneel, hands to the heels or hips, lift the chest and arch back gently.', holdS: 20),
  PoseDef('setu_bandhasana', 'सेतुबन्धासन', 'సేతుబంధాసనం', 'Bridge pose', 'Setubandhāsana',
      'Lie on your back, knees bent, lift the hips, hands under the back or by the sides.',
      flag: 'Sanskrit often written सेतु बन्धासन (two words) - confirm.'),
  PoseDef('naukasana', 'नौकासन', 'నౌకాసనం', 'Boat pose', 'Naukāsana',
      'Sit, lean back, lift legs and arms parallel to the floor, spine long.', holdS: 20),
  PoseDef('paschimottanasana', 'पश्चिमोत्तानासन', 'పశ్చిమోత్తానాసనం', 'Seated forward bend',
      'Paścimottānāsana',
      'Sit with the legs straight, fold forward from the hips, reach for the feet.', holdS: 45),
  PoseDef('balasana', 'बालासन', 'బాలాసనం', "Child's pose", 'Bālāsana',
      'Kneel, sit back on the heels, fold forward with the arms extended or by the sides.',
      holdS: 60),
  PoseDef('marjaryasana', 'मार्जार्यासन', 'మార్జార్యాసనం', 'Cat pose', 'Mārjāryāsana',
      'On hands and knees, round the back and tuck the chin on the exhale.',
      holdS: 20, flag: 'Spelling varies: मार्जारासन / మార్జారాసనం - confirm.'),
  PoseDef('bitilasana', 'बिटिलासन', 'బిటిలాసనం', 'Cow pose', 'Bitilāsana',
      'On hands and knees, arch the back and lift the head and tailbone on the inhale.',
      holdS: 20, flag: 'Modern name, no classical spelling - Telugu form is a guess.'),
  PoseDef('ardha_matsyendrasana', 'अर्धमत्स्येन्द्रासन', 'అర్ధమత్స్యేంద్రాసనం', 'Half spinal twist',
      'Ardhamatsyendrāsana',
      'Sit, cross one foot over the opposite knee and twist toward the bent knee.'),
  PoseDef('halasana', 'हलासन', 'హలాసనం', 'Plow pose', 'Halāsana',
      'Lie on your back, swing the legs overhead until the toes touch the floor behind you.'),
  PoseDef('sarvangasana', 'सर्वाङ्गासन', 'సర్వాంగాసనం', 'Shoulder stand', 'Sarvāṅgāsana',
      'Lift hips and legs vertical, supported by the hands; weight on the shoulders, not the neck.'),
  PoseDef('phalakasana', 'फलकासन', 'ఫలకాసనం', 'Plank', 'Phalakāsana',
      'Hands under the shoulders, body in one straight line, core and legs strong.', holdS: 45),
  PoseDef('chaturanga_dandasana', 'चतुरङ्गदण्डासन', 'చతురంగదండాసనం', 'Four-limbed staff pose',
      'Caturaṅga Daṇḍāsana',
      'From plank lower the body halfway, elbows hugging the ribs, body straight.', holdS: 10),
  PoseDef('ashwa_sanchalanasana', 'अश्वसञ्चालनासन', 'అశ్వసంచాలనాసనం', 'Equestrian pose',
      'Aśvasañcālanāsana',
      'Lunge with the back knee down or lifted, hands beside the front foot, chest open.',
      holdS: 15, flag: 'Rare long name; English is the Surya Namaskar usage - confirm.'),
  PoseDef('padmasana', 'पद्मासन', 'పద్మాసనం', 'Lotus pose', 'Padmāsana',
      'Sit cross-legged with each foot on the opposite thigh, spine tall, hands on the knees.',
      holdS: 60),
  PoseDef('sukhasana', 'सुखासन', 'సుఖాసనం', 'Easy pose', 'Sukhāsana',
      'Sit comfortably cross-legged, spine tall, shoulders relaxed.', holdS: 60),
  PoseDef('vajrasana', 'वज्रासन', 'వజ్రాసనం', 'Thunderbolt pose', 'Vajrāsana',
      'Kneel and sit on the heels, spine tall, hands on the thighs, breathe slowly.', holdS: 60),
  PoseDef('savasana', 'शवासन', 'శవాసనం', 'Corpse pose', 'Śavāsana',
      'Lie on your back, arms and legs relaxed, eyes closed, breathe naturally.', holdS: 180),
  PoseDef('pranamasana', 'प्रणामासन', 'ప్రణామాసనం', 'Prayer pose', 'Praṇāmāsana',
      'Stand with the palms together at the chest, feet together, breathe calmly.', holdS: 10),
  PoseDef('hasta_uttanasana', 'हस्तोत्तानासन', 'హస్తోత్తానాసనం', 'Raised arms pose',
      'Hastottānāsana',
      'Stand, raise the arms overhead and stretch up, a gentle backbend if comfortable.',
      holdS: 10, flag: 'Also called Urdhva Hastasana (ऊर्ध्वहस्तासन) - confirm which you want.'),
  PoseDef('ashtanga_namaskara', 'अष्टाङ्गनमस्कार', 'అష్టాంగనమస్కారం', 'Eight-limbed salutation',
      'Aṣṭāṅga Namaskāra',
      'Lower knees, chest and chin to the floor, hips up; eight points touch the floor.',
      holdS: 10),
  PoseDef('parvatasana', 'पर्वतासन', 'పర్వతాసనం', 'Mountain peak pose', 'Parvatāsana',
      'Hips lifted high, arms and legs straight, body an inverted V (as in Surya Namaskar).',
      holdS: 10,
      flag: 'In Surya Namaskar it is the same shape as downward-facing dog; English name is ours.'),
  PoseDef('garudasana', 'गरुडासन', 'గరుడాసనం', 'Eagle pose', 'Garuḍāsana',
      'Wrap one leg and the opposite arm around the other, sit slightly down, balance.',
      holdS: 20),
  PoseDef('natarajasana', 'नटराजासन', 'నటరాజాసనం', "Dancer's pose", 'Naṭarājāsana',
      'Stand on one leg, hold the other foot behind, lean forward, reach the free arm forward.',
      holdS: 20),
  PoseDef('gomukhasana', 'गोमुखासन', 'గోముఖాసనం', 'Cow-face pose', 'Gomukhāsana',
      'Sit with the knees stacked, one arm over and one under the back, clasp the hands.'),
  PoseDef('supta_baddha_konasana', 'सुप्तबद्धकोणासन', 'సుప్తబద్ధకోణాసనం',
      'Reclined bound angle pose', 'Supta Baddhakoṇāsana',
      'Lie on your back with the soles of the feet together and the knees falling open.',
      holdS: 90),
  PoseDef('viparita_karani', 'विपरीतकरणी', 'విపరీతకరణి', 'Legs-up-the-wall pose',
      'Viparītakaraṇī',
      'Lie with the hips near a wall, legs resting up the wall, arms relaxed.', holdS: 120,
      flag: 'Strictly a mudra / asana name without -asana; English is the common usage.'),
  PoseDef('anjaneyasana', 'अञ्जनेयासन', 'అంజనేయాసనం', 'Low lunge', 'Añjaneyāsana',
      'Back knee down, front knee over the ankle, arms up, hips sinking.'),
  PoseDef('malasana', 'मालासन', 'మాలాసనం', 'Garland pose', 'Mālāsana',
      'Feet wide, squat deep, palms together at the chest, elbows pressing the knees.', holdS: 45),
  PoseDef('baddha_konasana', 'बद्धकोणासन', 'బద్ధకోణాసనం', 'Bound angle pose', 'Baddhakoṇāsana',
      'Sit with the soles of the feet together, knees falling out, spine long.', holdS: 60),
  PoseDef('mayurasana', 'मयूरासन', 'మయూరాసనం', 'Peacock pose', 'Mayūrāsana',
      'Balance on the hands with the elbows in the belly, body level with the floor.',
      holdS: 10, flag: 'Advanced pose, optional.'),
];

/// The dictionary entry for [key], or null.
PoseDef? poseDefByKey(String? key) {
  if (key == null) return null;
  for (final p in yogaPoses) {
    if (p.key == key) return p;
  }
  return null;
}

String _fold(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9ऀ-ॿఀ-౿]'), '');

String _ascii(String s) => _fold(
  s
      .replaceAll('ā', 'a').replaceAll('Ā', 'a').replaceAll('ī', 'i').replaceAll('ū', 'u')
      .replaceAll('Ū', 'u').replaceAll('ṛ', 'r').replaceAll('ṭ', 't').replaceAll('ḍ', 'd')
      .replaceAll('ṇ', 'n').replaceAll('ṅ', 'n').replaceAll('ñ', 'n').replaceAll('ś', 'sh')
      .replaceAll('Ś', 'sh').replaceAll('ṣ', 'sh').replaceAll('Ṣ', 'sh').replaceAll('ṃ', 'm'),
);

/// Dictionary poses matching [query] in any script, the transliteration
/// (with or without diacritics), the key or the English name. Empty query =
/// all. Exact name > prefix > contains.
List<PoseDef> searchYogaPoses(String query) {
  final q = _ascii(query.trim());
  final qs = _fold(query.trim());
  if (q.isEmpty && qs.isEmpty) return yogaPoses;
  final scored = <(int, int, PoseDef)>[];
  for (final p in yogaPoses) {
    var best = 0;
    for (final c in [
      _ascii(p.translit), _ascii(p.en), _fold(p.key), _fold(p.sa), _fold(p.te),
    ]) {
      if (c.isEmpty) continue;
      final hit = c == q || c == qs
          ? 3
          : c.startsWith(q) || c.startsWith(qs)
          ? 2
          : c.contains(q) || c.contains(qs)
          ? 1
          : 0;
      if (hit > best) best = hit;
    }
    if (best > 0) scored.add((best, scored.length, p));
  }
  scored.sort((a, b) {
    final c = b.$1.compareTo(a.$1);
    return c != 0 ? c : a.$2.compareTo(b.$2);
  });
  return [for (final s in scored) s.$3];
}
