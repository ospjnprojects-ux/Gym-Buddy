/// The 'Menu' card of the Settings list (ADDENDUM F2). Kept here so the
/// Settings screen needs only one line (+ the import).
library;

import 'package:flutter/material.dart';

import 'menu_screen.dart';

class MenuSettingsEntry extends StatelessWidget {
  const MenuSettingsEntry({super.key});

  @override
  Widget build(BuildContext context) => Card(
    key: const ValueKey('settings-menu'),
    margin: const EdgeInsets.only(top: 8),
    child: ListTile(
      minTileHeight: 64,
      leading: const Icon(Icons.restaurant_menu),
      title: const Text('Menu'),
      subtitle: const Text('Every food the app knows, in English and Telugu, by group'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const MenuScreen())),
    ),
  );
}
