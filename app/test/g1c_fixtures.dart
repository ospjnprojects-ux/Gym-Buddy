// Shared sample diaries for the G1-C tests (nutrition dashboard + food widget).
import 'package:gymbuddy/food_model.dart';

FoodEntry food(
  String name, {
  String date = '2026-11-05',
  String time = '12:00',
  String meal = 'lunch',
  double kcal = 0,
  double? p,
  double? c,
  double? f,
  String? quantity,
  Map<String, dynamic>? extra,
}) => FoodEntry(
  id: '$date-$time-$name',
  date: date,
  time: time,
  meal: meal,
  name: name,
  calories: kcal,
  proteinG: p,
  carbsG: c,
  fatG: f,
  quantity: quantity,
  extra: extra,
);

/// A full day (Thu 5 Nov 2026): new G1-B keys, an approximate ml drink, half
/// a pack of unknown size, and two old entries (one without any macros).
List<FoodEntry> fullDay({String date = '2026-11-05'}) => [
  food('Chapati and dal', date: date, time: '20:10', meal: 'dinner', kcal: 430),
  food(
    'Masala oats',
    date: date,
    time: '07:45',
    meal: 'breakfast',
    kcal: 320,
    p: 11,
    c: 52,
    f: 7,
    quantity: '80 g',
    extra: {
      'sugars_g': 4,
      'fiber_g': 6,
      'salt_g': 1.1,
      'sat_fat_g': 1.5,
      'grams': 80,
      'portion': {'kind': 'pack', 'value': 1, 'pack_g': 80, 'basis': 'per100'},
    },
  ),
  food(
    'Aavin milk',
    date: date,
    time: '10:30',
    meal: 'snack',
    kcal: 116,
    p: 6.4,
    c: 9.4,
    f: 6,
    quantity: '200 ml',
    extra: {'sugars_g': 9.4, 'salt_g': 0.2, 'sat_fat_g': 3.8, 'grams': 200},
  ),
  food('Rice with pachipulusu', date: date, time: '13:15', meal: 'lunch', kcal: 540, p: 12, c: 98, f: 9),
  food(
    'Act II popcorn',
    date: date,
    time: '16:40',
    meal: 'snack',
    kcal: 190,
    p: 3,
    c: 22,
    f: 10,
    extra: {
      'sugars_g': '0,5',
      'fiber_g': 2.5,
      'salt_g': 0.6,
      'sat_fat_g': 4.6,
      'portion': {'kind': 'fraction', 'value': 0.5, 'pack_g': null, 'basis': 'per100'},
    },
  ),
];

/// The rest of that week (Mon 2 .. Sun 8 Nov 2026), Thursday excluded.
List<FoodEntry> weekRest() => [
  food('Idli', date: '2026-11-02', time: '08:00', meal: 'breakfast', kcal: 280, p: 8, c: 56, f: 2),
  food('Curd rice', date: '2026-11-02', time: '13:00', kcal: 610, p: 15, c: 95, f: 18, extra: {'sugars_g': 7}),
  food('Biryani', date: '2026-11-03', time: '14:00', kcal: 900, p: 30, c: 110, f: 35),
  food('Upma', date: '2026-11-06', time: '09:00', meal: 'breakfast', kcal: 350, p: 9, c: 50, f: 12),
  food('Paneer roll', date: '2026-11-07', time: '19:30', meal: 'dinner', kcal: 520, p: 22, c: 48, f: 26),
];
