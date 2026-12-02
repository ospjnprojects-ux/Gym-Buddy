/// FROST (0.9.2): the small snowflake badge next to the streak flame with
/// the month's rest budget ("1/6") and a tiny meter of the budget, in the
/// same ice colours as the rest days on the week row, the month calendar and
/// the Timeline.
library;

import 'package:flutter/material.dart';

import 'week_row.dart' show IceStyle;

class FrostBadge extends StatelessWidget {
  const FrostBadge({super.key, required this.used, required this.budget});

  /// Rest days used this month / allowed per month.
  final int used, budget;

  @override
  Widget build(BuildContext context) {
    final ice = IceStyle.of(context);
    final cells = budget.clamp(0, 10);
    return Semantics(
      container: true,
      label: '$used of $budget rest days used this month',
      excludeSemantics: true,
      child: Container(
        key: const ValueKey('frost-badge'),
        padding: const EdgeInsets.fromLTRB(6, 3, 8, 3),
        decoration: BoxDecoration(
          color: ice.fill,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: ice.border.withValues(alpha: 0.8), width: 1.2),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.ac_unit, size: 15, color: ice.border),
            const SizedBox(width: 4),
            Text(
              '$used/$budget',
              style: TextStyle(color: ice.ink, fontWeight: FontWeight.w800, fontSize: 12.5, height: 1.1),
            ),
            if (cells > 0) ...[
              const SizedBox(width: 6),
              // The rest-budget meter: one tick per allowed rest day.
              Row(
                key: const ValueKey('frost-meter'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < cells; i++)
                    Container(
                      width: 4,
                      height: 10,
                      margin: const EdgeInsets.only(left: 1.5),
                      decoration: BoxDecoration(
                        color: i < used ? ice.border : ice.border.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
