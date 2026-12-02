/// DATA PRIORITY (0.9.2): the Progress tab highlights where the data is.
/// Everything gets a RICHNESS score 0..1 from how much data it has
/// (log-scaled, saturating), is RANKED by the amount of data (most first),
/// and is sized between a compact and a large size by that score. Pure Dart.
library;

import 'dart:math' as math;

/// Richness of [count] data points: 0 for none, 1 at [full] or more,
/// log-scaled in between (the first entries matter most; 10 vs 12 hardly).
double richness(int count, {int full = 40}) {
  if (count <= 0) return 0;
  if (full <= 1) return 1;
  return math.min(1.0, math.log(1 + count) / math.log(1 + full));
}

/// How prominent an item is.
enum Prominence {
  /// The richest item of its section: the large hero graph.
  hero,

  /// Enough data for its own (smaller) graph.
  standard,

  /// About 1-3 entries: a compact one-line row ("Just getting started").
  sparse,
}

/// At most this many entries count as sparse.
const sparseMax = 3;

bool isSparse(int count) => count <= sparseMax;

/// Items sorted by [count] (most first). Ties: the higher [tie] first (e.g.
/// the most recent), then the original order (stable). Zero counts stay in
/// (at the end) unless [dropEmpty].
List<T> rankByData<T>(
  Iterable<T> items,
  int Function(T) count, {
  Comparable<Object?> Function(T)? tie,
  bool dropEmpty = false,
}) {
  final l = [
    for (final (i, x) in items.indexed)
      if (!dropEmpty || count(x) > 0) (i: i, x: x, n: count(x)),
  ];
  l.sort((a, b) {
    final c = b.n.compareTo(a.n);
    if (c != 0) return c;
    if (tie != null) {
      final t = tie(b.x).compareTo(tie(a.x));
      if (t != 0) return t;
    }
    return a.i.compareTo(b.i);
  });
  return [for (final e in l) e.x];
}

/// Prominence of the item at [rank] (0 = richest) with [count] entries.
Prominence prominenceOf(int rank, int count) {
  if (count <= 0) return Prominence.sparse;
  if (rank == 0 && count > sparseMax) return Prominence.hero;
  return isSparse(count) ? Prominence.sparse : Prominence.standard;
}

/// A size between [compact] and [large] that grows smoothly with
/// [richness] (smoothstep: thin data stays near compact, rich data near
/// large, so the richest clearly dominate).
double emphasisSize(double richness, {required double compact, required double large}) {
  final r = richness.clamp(0.0, 1.0);
  final eased = r * r * (3 - 2 * r);
  return compact + (large - compact) * eased;
}

/// The visual weight of the section at [rank] (0 = richest) with
/// [richness]: only the top section can reach hero level; every later one
/// is capped below it and a little quieter per rank, so data-rich and
/// data-thin sections never look the same.
double sectionEmphasis(int rank, double richness) {
  final r = richness.clamp(0.0, 1.0);
  if (rank <= 0) return r;
  return math.max(0.05, math.min(r, heroCap) * 0.8 - 0.05 * (rank - 1));
}

/// The highest emphasis a section below the top one can get (below the
/// hero frame threshold of the cards, 0.75).
const heroCap = 0.68;

/// The Progress sections that can move (the streak row always stays first).
enum ProgressSection { sessionTime, bodyWeight, exercises, nutrition, photos, gymTime }

/// Data counts of each section and the count that makes it "full".
const sectionFull = {
  ProgressSection.sessionTime: 40, // finished workouts
  ProgressSection.bodyWeight: 30, // check-in weights
  ProgressSection.exercises: 80, // exercise entries
  ProgressSection.nutrition: 30, // logged days (last month)
  ProgressSection.photos: 20, // photo days
  ProgressSection.gymTime: 30, // scored workouts (0.11.0)
};

/// Sections ordered by richness (most data first; ties keep the default
/// order above), with their score. Empty sections come last with 0.
List<({ProgressSection section, double richness, int count})> rankSections(Map<ProgressSection, int> counts) {
  final scored = [
    for (final s in ProgressSection.values)
      (section: s, count: counts[s] ?? 0, richness: richness(counts[s] ?? 0, full: sectionFull[s]!)),
  ];
  final ranked = rankByData(
    scored,
    (e) => (e.richness * 1000000).round(),
  );
  return ranked;
}
