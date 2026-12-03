import 'package:flutter/material.dart' hide Category;

import '../format.dart';
import '../i18n.dart';
import '../models.dart';
import '../periods.dart';
import '../receipts.dart';
import '../state.dart';
import '../stats.dart';
import '../theme.dart';
import '../widgets.dart';
import 'entry_form.dart';

/// One category for one period: what the receipts say the money went on
/// (groceries by sub-category), the most bought items and the entries.
class CategoryDetailScreen extends StatelessWidget {
  final int categoryId;
  final Period period;
  const CategoryDetailScreen({super.key, required this.categoryId, required this.period});

  /// Receipt items in this category bought during [per].
  List<TxnItem> _items(Period per) {
    final out = <TxnItem>[];
    final seen = <int>{};
    for (final t in app.txns) {
      if (!per.contains(t.date) || t.categoryId != categoryId) continue;
      final root = app.rootOf(t);
      if (root.id == null || !seen.add(root.id!)) continue;
      out.addAll(app.itemsOf(root).where((i) => i.categoryId == categoryId));
    }
    return out;
  }

  Map<String, double> _bySub(List<TxnItem> items) {
    final m = <String, double>{};
    for (final i in items) {
      final k = i.sub.isEmpty ? 'other' : i.sub;
      m[k] = (m[k] ?? 0) + i.price;
    }
    return m;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final c = lc;
        final cat = app.cat(categoryId);
        final s = statsFor(period);
        final spent = s.byCat[categoryId] ?? 0;
        final budget = app.budgetFor(period, categoryId);
        final entries = s.list.where((t) => t.categoryId == categoryId).toList()
          ..sort((a, b) => b.date.compareTo(a.date));
        final items = _items(period);
        final withItems = items.fold(0.0, (a, i) => a + i.price);
        final notSplit = spent - withItems;
        final notSplitCount = entries.where((t) => app.itemsOf(t).isEmpty).length;
        final subs = hasSubs(categoryId) && items.isNotEmpty;
        final bySub = _bySub(items);
        final prevBySub = subs ? _bySub(_items(period.prev)) : const <String, double>{};
        final subKeys = bySub.keys.toList()..sort((a, b) => bySub[b]!.compareTo(bySub[a]!));
        final maxSub = subKeys.isEmpty ? 1.0 : bySub[subKeys.first]!;

        // most bought: same item name added up
        final totals = <String, double>{};
        final counts = <String, int>{};
        final names = <String, String>{};
        for (final i in items) {
          if (i.raw.startsWith('#')) continue;
          final k = AppState.itemKey(i.raw.isNotEmpty ? i.raw : i.name);
          totals[k] = (totals[k] ?? 0) + i.price;
          counts[k] = (counts[k] ?? 0) + 1;
          names[k] = i.name;
        }
        final top = totals.keys.toList()..sort((a, b) => totals[b]!.compareTo(totals[a]!));

        return Scaffold(
          appBar: AppBar(
            title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(cat?.display ?? tr('Other')),
              Text(period.label, style: TextStyle(fontSize: 12.5, color: c.muted)),
            ]),
          ),
          body: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
            SectionCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                  Text(fmt(spent), style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700, color: c.text, fontFeatures: tabular)),
                  const SizedBox(width: 8),
                  if (budget > 0) Text(tr('of {b} budget', {'b': fmt(budget)}), style: TextStyle(color: c.muted)),
                ]),
                if (budget > 0) ...[
                  const SizedBox(height: 8),
                  BudgetBar(spent: spent, budget: budget),
                ],
                if (items.isNotEmpty && spent > 0) ...[
                  const SizedBox(height: 8),
                  Text(tr('{p}% of this comes from scanned receipts', {'p': (withItems / spent * 100).clamp(0, 100).round()}),
                      style: TextStyle(fontSize: 12.5, color: c.muted)),
                ],
              ]),
            ),
            if (subs)
              SectionCard(
                title: 'Where it went',
                child: Column(children: [
                  for (final k in subKeys) _subRow(context, subCat(k), bySub[k]!, prevBySub[k] ?? 0, bySub[k]! / maxSub),
                  if (notSplit > 0.5)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Row(children: [
                        Expanded(child: Text(trn(notSplitCount, 'Not split yet · {n} entry', 'Not split yet · {n} entries'), style: TextStyle(color: c.muted))),
                        Text(fmt(notSplit, decimals: 2), style: TextStyle(color: c.muted, fontWeight: FontWeight.w600, fontFeatures: tabular)),
                      ]),
                    ),
                ]),
              ),
            if (top.isNotEmpty)
              SectionCard(
                title: 'Most bought',
                child: Column(children: [
                  for (final k in top.take(6))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(children: [
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(names[k]!, style: TextStyle(fontWeight: FontWeight.w600, color: c.text)),
                            Text(trn(counts[k]!, 'Bought once', 'Bought {n} times'), style: TextStyle(fontSize: 12, color: c.muted)),
                          ]),
                        ),
                        Text(fmt(totals[k]!, decimals: 2), style: TextStyle(fontWeight: FontWeight.w700, fontFeatures: tabular, color: c.text)),
                      ]),
                    ),
                ]),
              ),
            if (items.isEmpty && entries.isNotEmpty && (cat?.isExpense ?? false))
              SectionCard(
                child: Row(children: [
                  Icon(Icons.receipt_long_outlined, color: c.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: T('Scan a receipt from an entry\'s details to see what you bought, item by item.',
                        style: TextStyle(fontSize: 13, color: c.muted)),
                  ),
                ]),
              ),
            SectionCard(
              title: 'Entries',
              padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
              child: entries.isEmpty
                  ? Padding(padding: const EdgeInsets.all(8), child: T('No entries for this period yet.', style: TextStyle(color: c.muted)))
                  : Column(children: [
                      for (final t in entries)
                        ListTile(
                          dense: true,
                          title: Text(t.label.isEmpty ? (cat?.display ?? '') : t.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text([
                            shortDate(parseIso(t.date)),
                            if (app.itemsOf(t).isNotEmpty) trn(app.itemsOf(t).length, '{n} item', '{n} items'),
                          ].join(' · ')),
                          trailing: Text(fmtAuto(t.amount), style: const TextStyle(fontWeight: FontWeight.w600, fontFeatures: tabular)),
                          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => EntryForm(existing: t))),
                        ),
                    ]),
            ),
          ]),
        );
      },
    );
  }

  Widget _subRow(BuildContext context, SubCat sub, double v, double prev, double share) {
    final c = lc;
    String delta = '';
    Color dc = c.muted;
    if (prev > 0) {
      final d = (v - prev) / prev;
      if (d.abs() < 0.03) {
        delta = tr('≈ same');
      } else {
        delta = '${d > 0 ? '▲' : '▼'} ${(d.abs() * 100).round()}%';
        dc = d > 0 ? badColor : goodColor;
      }
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(sub.icon, size: 18, color: sub.color),
          const SizedBox(width: 8),
          Expanded(child: Text(sub.display, style: TextStyle(fontWeight: FontWeight.w600, color: c.text))),
          if (delta.isNotEmpty) Text('$delta  ', style: TextStyle(fontSize: 12, color: dc)),
          Text(fmt(v, decimals: 2), style: TextStyle(fontWeight: FontWeight.w700, fontFeatures: tabular, color: c.text)),
        ]),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(value: share.clamp(0, 1).toDouble(), minHeight: 7, backgroundColor: c.raised, color: sub.color),
        ),
      ]),
    );
  }
}
