import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'drag_delete.dart';
import 'edge_swipe.dart';
import 'food_flow/food_flow.dart' show openAddFood, openScanFlow;
import 'food_model.dart';
import 'food_sheet.dart';
import 'food_ui/knowledge_home.dart';
import 'label_ui/product_image.dart';
import 'nutrition_dash/nutrition_dashboard.dart';
import 'workout_widgets.dart' show snack;

const kKcalGoal = 'diet_kcal_goal';

Future<int> kcalGoal() async {
  try {
    return (await SharedPreferences.getInstance()).getInt(kKcalGoal) ?? 0;
  } catch (_) {
    return 0;
  }
}

Future<void> setKcalGoal(int v) async =>
    (await SharedPreferences.getInstance()).setInt(kKcalGoal, v.clamp(0, 10000));

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "Today", "Yesterday", "Mon 5 Oct".
String dayLabel(DateTime d, [DateTime? now]) {
  final n = now ?? DateTime.now();
  final a = DateTime(d.year, d.month, d.day), b = DateTime(n.year, n.month, n.day);
  final diff = b.difference(a).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  if (diff == -1) return 'Tomorrow';
  return '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';
}

/// Diet tab (ADDENDUM I-D): date strip, day summary, entries by meal, big
/// "+" at the bottom. Swipe right on an entry = eat again today; tap = edit;
/// delete only by hold-drag to the top bin.
class DietScreen extends StatefulWidget {
  const DietScreen({super.key, this.openAdd = false});

  /// Opens the add-food sheet for today once the page is shown (the 0.12.3
  /// daily check notification: "a meal" is still missing).
  final bool openAdd;

  @override
  State<DietScreen> createState() => _DietScreenState();
}

class _DietScreenState extends State<DietScreen> {
  DateTime _day = DateTime.now();
  List<FoodEntry> _entries = [];
  int _goal = 0;
  bool _edge = false;

  String get _date => ymd(_day);

  @override
  void initState() {
    super.initState();
    FoodDb.instance.changes.addListener(_load);
    ProductImages.changes.addListener(_load); // 0.15.0 clean product photos
    _load();
    if (widget.openAdd) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _add();
      });
    }
  }


  @override
  void dispose() {
    FoodDb.instance.changes.removeListener(_load);
    ProductImages.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    List<FoodEntry> l;
    try {
      l = await FoodDb.instance.onDate(_date);
    } catch (_) {
      l = []; // no DB (tests)
    }
    try {
      await ProductImages.preload(l.map((e) => e.barcode));
    } catch (_) {}
    final g = await kcalGoal();
    if (mounted) {
      setState(() {
        _entries = l;
        _goal = g;
      });
    }
  }

  void _shift(int days) {
    setState(() => _day = _day.add(Duration(days: days)));
    _load();
  }

  Future<void> _pickDay() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _day,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (d == null) return;
    setState(() => _day = d);
    _load();
  }

  /// G1-B: the add-food sheet (search + Menu + recents, scanner inside the
  /// search field) -> portion step; [scan] goes straight to the camera.
  Future<void> _add({bool scan = false}) async {
    final e = scan ? await openScanFlow(context, date: _date) : await openAddFood(context, date: _date);
    if (e == null) return;
    e.date = _date;
    await FoodDb.instance.save(e);
  }

  Future<void> _edit(FoodEntry f) async {
    final e = await showFoodSheet(context, initial: f, date: _date);
    if (e != null) await FoodDb.instance.save(e);
  }

  Future<void> _eatAgain(FoodEntry f) async {
    final now = DateTime.now();
    await FoodDb.instance.save(f.copyTo(now));
    if (mounted) snack(context, '${f.name} added to today');
  }

  Future<void> _delete(FoodEntry f) async {
    await FoodDb.instance.softDelete(f);
    if (!mounted) return;
    snack(
      context,
      'Deleted ${f.name}',
      action: SnackBarAction(
        label: 'UNDO',
        onPressed: () {
          f.deleted = false;
          FoodDb.instance.save(f);
        },
      ),
    );
  }

  Widget _strip() => GestureDetector(
    dragStartBehavior: DragStartBehavior.down,
    onHorizontalDragStart: (d) => _edge = dragStartsAtEdge(context, d), // back gesture
    onHorizontalDragEnd: (d) {
      final v = d.primaryVelocity ?? 0;
      if (!_edge && v.abs() > 300) _shift(v > 0 ? -1 : 1);
    },
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Previous day',
            iconSize: 32,
            onPressed: () => _shift(-1),
            icon: const Icon(Icons.chevron_left),
          ),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: _pickDay,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  dayLabel(_day),
                  key: const ValueKey('diet-day'),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Next day',
            iconSize: 32,
            onPressed: () => _shift(1),
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
    ),
  );

  Widget _tile(FoodEntry f) {
    final scheme = Theme.of(context).colorScheme;
    Widget bg(Color c, IconData icon, String text, Alignment a) => Container(
      color: c,
      alignment: a,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white),
          const SizedBox(width: 8),
          Text(text, style: const TextStyle(color: Colors.white)),
        ],
      ),
    );
    return SwipeActions(
      key: ValueKey(f.id),
      rightBackground: bg(Colors.green.shade700, Icons.restaurant, 'Eat again', Alignment.centerLeft),
      leftBackground: bg(scheme.primary, Icons.edit, 'Edit', Alignment.centerRight),
      onRight: () => _eatAgain(f),
      onLeft: () => _edit(f),
      child: DeleteDraggable(
        intent: DeleteIntent(f.name, () => _delete(f)),
        isCard: true,
        child: Card(
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
          child: ListTile(
            minTileHeight: 56,
            leading: productThumb(f.barcode),
            title: Text(f.name, style: const TextStyle(fontSize: 17)),
            subtitle: f.subtitle.isEmpty ? null : Text(f.subtitle),
            trailing: Text(
              '${fmtNum(f.calories, 0)} kcal',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: scheme.primary,
              ),
            ),
            onTap: () => _edit(f),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final groups = groupByMeal(_entries);
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Diet'),
        actions: [
          // ADDENDUM Q1: Food > Quiz & Knowledge (name check, quiz, facts).
          TextButton.icon(
            key: const ValueKey('diet-knowledge'),
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const QuizKnowledgeScreen())),
            icon: const Icon(Icons.quiz_outlined),
            label: const Text('Quiz & Knowledge'),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          _strip(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 88), // room for the round + button
              children: [
                // G1-C: the nutrition dashboard (replaces the old summary card).
                NutritionDashboard(day: _day, entries: _entries, kcalGoal: _goal),
                if (groups.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      children: [
                        Icon(Icons.restaurant_menu, size: 56, color: Theme.of(context).colorScheme.outline),
                        const SizedBox(height: 8),
                        const Text('Nothing logged for this day', textAlign: TextAlign.center),
                      ],
                    ),
                  ),
                for (final g in groups.entries) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                    child: Row(
                      children: [
                        Expanded(child: Text(mealLabels[g.key]!, style: t.titleMedium)),
                        Text('${fmtNum(dayTotals(g.value).kcal, 0)} kcal', style: t.titleSmall),
                      ],
                    ),
                  ),
                  for (final f in g.value) _tile(f),
                ],
              ],
            ),
          ),
        ],
      ),
      // G1-B: a small round + at the bottom right opens the add-food sheet
      // (the scanner is inside its search field).
      floatingActionButton: FloatingActionButton(
        key: const ValueKey('diet-add'),
        tooltip: 'Add food',
        shape: const CircleBorder(),
        onPressed: _add,
        child: const Icon(Icons.add, size: 30),
      ),
    );
  }
}
