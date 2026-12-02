# lib/game (parked)

The XP / level / badges / daily quests / celebration engine from 0.7.0. Since
0.7.3 (ADDENDUM M) it is **compiled and tested but unwired from the UI**:
no quests card, Achievements screen, XP history, level ring or finish
celebration, and no Gamification switch.

Still used by the app:
- `GameState` (streak + weekly goal) through `game_service.dart` (`Game`) for
  the streak flame and weekly goal ring (`lib/today/game_strip.dart`) and the
  weekly goal stepper in Settings.
- `ProgressRing` and `showRecordToast` from `game_widgets.dart`.

To bring XP back later: wire `GameHeader`, `DailyQuestsCard`,
`AchievementsScreen`, `XpHistoryScreen` and `celebrateFinish` into the screens
again and re-add a Settings switch. Tests: `test/game_test.dart` (engine) and
`test/game_ui_test.dart` (widgets).
