/// FACTS (ADDENDUM Q1): search (English, Telugu script, transliteration,
/// aliases), group chips (one sideways row, the shared HChips helper) and a
/// list of fact cards. A card opens the detail: names, group, origin and
/// availability (labelled 'draft' unless verified), the IFCT row and a
/// 'Sources' link at the bottom that opens the cited URL in the browser.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../food/food_facade.dart';
import '../h_chips.dart';
import '../workout_widgets.dart' show snack;
import 'food_ui_common.dart';

class FactsScreen extends StatefulWidget {
  const FactsScreen({super.key, this.food});
  final FoodKnowledge? food;

  @override
  State<FactsScreen> createState() => _FactsScreenState();
}

class _FactsScreenState extends State<FactsScreen> {
  FoodKnowledge get _food => widget.food ?? FoodKnowledge.instance;
  final _search = TextEditingController();
  List<String> _groups = const [];
  String? _group;
  List<Ingredient>? _items;

  @override
  void initState() {
    super.initState();
    _food.groups().then((g) {
      if (mounted) setState(() => _groups = g);
    });
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final l = await _food.facts(query: _search.text, group: _group);
    if (mounted) setState(() => _items = l);
  }

  void _setGroup(String? g) {
    setState(() => _group = g);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Facts')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              key: const ValueKey('facts-search'),
              controller: _search,
              onChanged: (_) => _load(),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'Search: rice, బియ్యం or biyyam',
                border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(28))),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear',
                        onPressed: () {
                          _search.clear();
                          _load();
                        },
                        icon: const Icon(Icons.close),
                      ),
              ),
            ),
          ),
          SizedBox(
            height: 48,
            child: HChips(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                ChoiceChip(
                  key: const ValueKey('facts-group-all'),
                  label: const Text('All'),
                  selected: _group == null,
                  onSelected: (_) => _setGroup(null),
                ),
                for (final g in _groups)
                  ChoiceChip(
                    key: ValueKey('facts-group-$g'),
                    label: Text(groupLabel(g)),
                    selected: _group == g,
                    onSelected: (_) => _setGroup(_group == g ? null : g),
                  ),
              ],
            ),
          ),
          Expanded(
            child: items == null
                ? const Center(child: CircularProgressIndicator())
                : items.isEmpty
                ? Center(
                    key: const ValueKey('facts-empty'),
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text('No food matches. Try English, Telugu or the transliteration.', textAlign: TextAlign.center, style: t.bodyLarge),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                    itemCount: items.length + 1,
                    itemBuilder: (context, n) {
                      if (n == 0) {
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                          child: Text(
                            items.length == 1 ? '1 food' : '${items.length} foods',
                            style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                          ),
                        );
                      }
                      return _FactTile(
                        ingredient: items[n - 1],
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => FactDetailScreen(ingredient: items[n - 1])),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _FactTile extends StatelessWidget {
  const _FactTile({required this.ingredient, required this.onTap});
  final Ingredient ingredient;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final i = ingredient;
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Card(
      key: ValueKey('fact-${i.id}'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 72),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(i.nameEn, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      if (i.hasTelugu)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Flexible(child: TeluguText(i.nameTe, size: 24, weight: FontWeight.w600, color: cs.primary)),
                            if (i.transliteration.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  i.transliteration,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.bodyMedium?.copyWith(fontStyle: FontStyle.italic, color: cs.onSurfaceVariant),
                                ),
                              ),
                            ],
                          ],
                        )
                      else
                        Text('Telugu name not known yet', style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
                      const SizedBox(height: 2),
                      Text(groupLabel(i.group), style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                    ],
                  ),
                ),
                // The list flags only the doubtful names; the detail labels every draft.
                if (i.uncertain) const Padding(padding: EdgeInsets.only(left: 4), child: DraftBadge()),
                const Icon(Icons.chevron_right),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens [url] in the browser; when that fails, copies it and says so.
Future<void> openSource(BuildContext context, String url, {Future<bool> Function(Uri)? launch}) async {
  final uri = Uri.tryParse(url);
  var ok = false;
  if (uri != null && (uri.scheme == 'https' || uri.scheme == 'http')) {
    try {
      ok = await (launch ?? (u) => launchUrl(u, mode: LaunchMode.externalApplication))(uri);
    } catch (_) {
      ok = false;
    }
  }
  if (ok || !context.mounted) return;
  await Clipboard.setData(ClipboardData(text: url));
  if (context.mounted) snack(context, 'Could not open the browser. The link is copied.');
}

class FactDetailScreen extends StatelessWidget {
  const FactDetailScreen({super.key, required this.ingredient, this.open = openSource});
  final Ingredient ingredient;

  /// Opens the Sources link (tests record it).
  final Future<void> Function(BuildContext, String) open;

  @override
  Widget build(BuildContext context) {
    final i = ingredient;
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;

    Widget row(String label, String value, {bool draft = false, Key? key}) => Padding(
      key: key,
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 104,
            child: Text(label, style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant, fontWeight: FontWeight.w600)),
          ),
          Expanded(child: Text(value, style: t.bodyLarge)),
          if (draft) const Padding(padding: EdgeInsets.only(left: 6), child: DraftBadge()),
        ],
      ),
    );

    final factsDraft = !i.verified;
    final ifct = !i.hasIfct
        ? 'No IFCT match'
        : [
            i.ifctCode,
            if (i.ifctName.isNotEmpty) i.ifctName,
            if (i.ifctMatch.isNotEmpty) '(match: ${i.ifctMatch})',
          ].join(' ');

    return Scaffold(
      appBar: AppBar(title: Text(i.nameEn)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          Card(
            margin: EdgeInsets.zero,
            color: cs.primaryContainer,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
              child: Column(
                children: [
                  Row(
                    children: [
                      GroupPill(i.group),
                      const Spacer(),
                      if (!i.verified) const DraftBadge(key: ValueKey('fact-name-draft'), text: 'name: draft'),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (i.hasTelugu)
                    TeluguText(i.nameTe, key: const ValueKey('fact-telugu'), size: 52, align: TextAlign.center, color: cs.onPrimaryContainer)
                  else
                    Text('Telugu name not known yet', style: t.titleMedium?.copyWith(color: cs.onPrimaryContainer)),
                  if (i.transliteration.isNotEmpty)
                    Text(
                      i.transliteration,
                      style: TextStyle(fontSize: 20, fontStyle: FontStyle.italic, color: cs.onPrimaryContainer),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    i.nameEn,
                    textAlign: TextAlign.center,
                    style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700, color: cs.onPrimaryContainer),
                  ),
                  if (i.scientificName.isNotEmpty)
                    Text(
                      i.scientificName,
                      style: t.bodyMedium?.copyWith(fontStyle: FontStyle.italic, color: cs.onPrimaryContainer),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          if (i.aliases.isNotEmpty) row('Also called', i.aliases.join(', ')),
          row('Group', groupLabel(i.group)),
          row('Origin', i.originText.isEmpty ? 'Not known' : i.originText, draft: factsDraft, key: const ValueKey('fact-origin')),
          if (i.availability.isNotEmpty) row('Availability', i.availability, draft: factsDraft),
          row('IFCT 2017', ifct, key: const ValueKey('fact-ifct')),
          row('Name status', confidenceLabel(i.confidence)),
          if (i.notes.isNotEmpty) row('Notes', i.notes),
          const Divider(height: 32),
          Text(
            'Names and facts are drafts until checked. Wrong? Use Check names to send a correction.',
            style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          if (i.ifctUrl.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('fact-sources'),
                style: TextButton.styleFrom(minimumSize: const Size(48, 52)),
                onPressed: () => open(context, i.ifctUrl),
                icon: const Icon(Icons.open_in_new),
                label: const Text('Sources', style: TextStyle(fontSize: 16, decoration: TextDecoration.underline)),
              ),
            )
          else
            Text('Sources: no link yet', style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
        ],
      ),
    );
  }
}
