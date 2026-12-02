/// FOOD FLOW (ADDENDUM G1-B): the entry points the Diet screen, the Menu and
/// (agent C) the home-screen camera widget use.
///  - [openAddFood]: the add-food sheet (search, recents, Menu, products;
///    scanner inside the search field) -> portion step, or the form last.
///  - [openScanFlow]: barcode camera -> KNOWN product: the scan tray (never
///    the edit form by itself); UNKNOWN: the guided label capture as before.
/// Both return the entry to save (the caller saves it) or null.
library;

import 'package:flutter/material.dart';

import '../food_model.dart';
import '../food_sheet.dart' show BarcodeScannerPage, showFoodSheet;
import '../guided_capture.dart' show runGuidedCapture;
import 'add_food_sheet.dart';
import 'portion_step.dart';
import 'scan_tray.dart';

export 'add_food_sheet.dart' show AddFoodData, choiceForMenuItem, showAddFoodSheet;
export 'portion.dart' show FoodChoice;
export 'portion_step.dart' show showPortionSheet;
export 'scan_tray.dart' show showScanTray;

/// Add food: the sheet, then the portion step (or the scanner, or the form).
Future<FoodEntry?> openAddFood(
  BuildContext context, {
  required String date,
  Future<AddFoodData> Function()? load,
}) async {
  final pick = await showAddFoodSheet(context, load: load);
  if (pick == null || !context.mounted) return null;
  return switch (pick) {
    AddPickChoice(:final choice) => showPortionSheet(context, choice, date: date),
    AddPickScan() => openScanFlow(context, date: date),
    AddPickNew(:final name) => showFoodSheet(context, date: date, name: name),
  };
}

/// Scan: [barcode] given (tests, deep link) or read with the camera.
Future<FoodEntry?> openScanFlow(BuildContext context, {required String date, String? barcode}) async {
  final code =
      barcode ??
      await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const BarcodeScannerPage()));
  if (code == null || !context.mounted) return null;
  final tray = await showScanTray(context, code, date: date);
  if (!context.mounted) return null;
  switch (tray) {
    case TrayLogged(:final entry):
      return entry;
    case TrayManual(:final draft):
      return showFoodSheet(context, date: date, template: draft);
    case TrayUnknown():
      // Unknown product: guided capture (lookup, label photos, confirm) as today.
      final r = await runGuidedCapture(context, code, date: date);
      if (r == null || !context.mounted) return null;
      if (r.entry != null && !r.manual) return r.entry;
      if (r.manual) {
        return showFoodSheet(context, date: date, template: r.entry ?? (FoodEntry.now(date: date)..barcode = code));
      }
      return null;
    case null:
      return null;
  }
}
