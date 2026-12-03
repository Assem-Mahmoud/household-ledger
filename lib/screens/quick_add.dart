import 'package:flutter/material.dart' hide Category;

import '../format.dart';
import '../i18n.dart';
import '../models.dart';
import '../periods.dart';
import '../state.dart';
import '../theme.dart';
import '../tour.dart';
import '../widgets.dart';
import 'profile.dart' show accountIcon, editAccount;
import 'review.dart' show frequentCategories, pickCategory;
import '../receipts.dart' show groceriesCategory;
import 'receipt_scan.dart' show scanReceipt;

/// Calculator-style entry: amount on a number pad, one tap for the category, save.
class QuickAddScreen extends StatefulWidget {
  final String kind;
  const QuickAddScreen({super.key, this.kind = 'expense'});
  @override
  State<QuickAddScreen> createState() => _QuickAddScreenState();
}

class _QuickAddScreenState extends State<QuickAddScreen> {
  late String kind = widget.kind;
  String digits = '';
  int? categoryId;
  int? extraCategory; // picked from "More" when it isn't among the shortcuts
  int? accountId = app.lastAccountId;
  DateTime date = DateTime.now();
  final merchantCtl = TextEditingController();
  final merchantFocus = FocusNode();
  bool autoPicked = false; // category was filled in from the merchant, not tapped
  final noteCtl = TextEditingController();
  final noteFocus = FocusNode();
  String get note => noteCtl.text.trim();
  bool saving = false;
  bool padOpen = true; // number pad: open for the amount, folds away once you move on

  void _foldPad() => padOpen = false;

  String get merchant => merchantCtl.text.trim();

  /// A new entry straight from a receipt: its total, store and date, split into what was bought.
  Future<void> _scanNew() async {
    final main = categoryId ?? groceriesCategory?.id ?? frequentCategories('expense').first.id;
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final typed = merchant;
    final acc = accountId;
    final ok = await scanReceipt(context, mainCategoryId: main, merchant: typed, onSave: (lines, r) async {
      final total = (lines.fold(0.0, (s, l) => s + l.price) * 100).round() / 100;
      final today = isoDate(DateTime.now());
      final d = r.date != null && r.date!.compareTo(today) <= 0 ? r.date! : isoDate(date);
      final t = Txn(kind: 'expense', amount: total, categoryId: main, date: d,
          merchant: typed.isNotEmpty ? typed : r.merchant, accountId: acc);
      await app.saveTxn(t);
      await app.saveSplit(t, lines);
    });
    if (!ok) return;
    nav.pop();
    messenger.showSnackBar(const SnackBar(content: T('Receipt saved. Its items will be sorted automatically next time.')));
  }

  @override
  void initState() {
    super.initState();
    merchantFocus.addListener(() => setState(() {
          if (merchantFocus.hasFocus) _foldPad();
        }));
    noteFocus.addListener(() => setState(() {
          if (noteFocus.hasFocus) _foldPad();
        }));
  }

  @override
  void dispose() {
    merchantCtl.dispose();
    merchantFocus.dispose();
    noteCtl.dispose();
    noteFocus.dispose();
    super.dispose();
  }

  /// Merchants used recently for this kind, newest first.
  List<String> get recentMerchants {
    final seen = <String>{};
    final out = <String>[];
    for (final t in app.txns) {
      if (t.kind != kind || t.merchant.trim().isEmpty) continue;
      if (seen.add(t.merchant.trim().toLowerCase())) out.add(t.merchant.trim());
      if (out.length >= 8) break;
    }
    return out;
  }

  /// The category this merchant usually goes to: a learned rule, else its last entry.
  int? _categoryFor(String m) {
    final k = m.trim().toLowerCase();
    if (k.isEmpty) return null;
    final learned = app.learnedCategory(m, kind);
    if (learned != null) return learned;
    for (final t in app.txns) {
      if (t.kind == kind && t.merchant.trim().toLowerCase() == k) return t.categoryId;
    }
    return null;
  }

  void _merchantChanged(String m) {
    final id = _categoryFor(m);
    setState(() {
      if (id != null && (categoryId == null || autoPicked)) {
        categoryId = id;
        autoPicked = true;
        _foldPad();
        if (!frequentCategories(kind).take(7).any((x) => x.id == id)) extraCategory = id;
      }
    });
  }

  double get amount => double.tryParse(digits) ?? 0;

  String get shown {
    if (digits.isEmpty) return '0';
    final parts = digits.split('.');
    final whole = fmt(double.tryParse(parts[0]) ?? 0);
    return parts.length > 1 ? '$whole.${parts[1]}' : whole;
  }

  void _key(String k) {
    setState(() {
      if (k == '⌫') {
        if (digits.isNotEmpty) digits = digits.substring(0, digits.length - 1);
        return;
      }
      if (k == '.') {
        if (!digits.contains('.')) digits = digits.isEmpty ? '0.' : '$digits.';
        return;
      }
      if (digits.contains('.') && digits.split('.')[1].length >= 2) return;
      if (digits.replaceAll('.', '').length >= 9) return;
      digits = digits == '0' ? k : digits + k;
    });
  }

  Future<void> _save() async {
    if (amount <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: T('Enter an amount above zero.')));
      return;
    }
    if (categoryId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: T('Pick a category.')));
      return;
    }
    setState(() => saving = true);
    final t = Txn(
      kind: kind,
      amount: amount,
      categoryId: categoryId!,
      date: isoDate(date),
      merchant: merchant,
      note: note,
      accountId: accountId,
    );
    await app.saveTxn(t);
    if (merchant.isNotEmpty) await app.learnRule(merchant, categoryId!);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    Navigator.pop(context);
    messenger.showSnackBar(SnackBar(
        content: Text(tr('Saved {a} {cur}', {'a': fmtAuto(amount), 'cur': app.currency})), duration: const Duration(seconds: 2)));
  }

  @override
  Widget build(BuildContext context) {
    final c = lc;
    var shortcuts = frequentCategories(kind).take(7).toList();
    if (categoryId != null && app.cat(categoryId!)?.kind != kind) categoryId = null;
    if (extraCategory != null && !shortcuts.any((x) => x.id == extraCategory) && app.cat(extraCategory!) != null) {
      shortcuts = [...shortcuts.take(6), app.cat(extraCategory!)!];
    }
    final today = DateTime.now();
    final typing = merchantFocus.hasFocus || noteFocus.hasFocus;
    final recent = recentMerchants;
    final isToday = date.year == today.year && date.month == today.month && date.day == today.day;

    Widget pill(IconData icon, String label, VoidCallback onTap) => OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 36), padding: const EdgeInsets.symmetric(horizontal: 12), shape: const StadiumBorder()),
          onPressed: onTap,
          icon: Icon(icon, size: 16),
          label: Text(label, style: const TextStyle(fontSize: 13)),
        );

    return TourAutoStart(tour: 'quickadd', child: Scaffold(
      backgroundColor: c.card,
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
            child: Row(children: [
              IconButton(tooltip: tr('Close'), icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
              Expanded(
                child: Center(
                  child: SizedBox(
                    width: 220,
                    child: SegmentTabs(
                      selected: kind == 'expense' ? 0 : 1,
                      onSelect: (i) => setState(() {
                        kind = i == 0 ? 'expense' : 'income';
                        categoryId = null;
                        extraCategory = null;
                      }),
                      labels: [Text(tr('Expense')), Text(tr('Income'))],
                    ),
                  ),
                ),
              ),
              if (kind == 'expense')
                IconButton(tooltip: tr('Scan receipt'), icon: const Icon(Icons.receipt_long_outlined), onPressed: _scanNew),
              const TourButton(tour: 'quickadd', target: 'info.quickadd'),
            ]),
          ),
          Expanded(
            child: ListView(cacheExtent: 3000, padding: const EdgeInsets.fromLTRB(16, 12, 16, 8), children: [
              TourTarget(id: 'qa.amount', child: GestureDetector(
                onTap: () {
                  FocusScope.of(context).unfocus();
                  setState(() => padOpen = true);
                },
                child: Column(children: [Row(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(shown,
                        style: TextStyle(fontSize: 52, fontWeight: FontWeight.w700, letterSpacing: -1, color: digits.isEmpty ? c.muted : c.text, fontFeatures: tabular)),
                  ),
                ),
                const SizedBox(width: 8),
                Text(app.currency, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: c.muted)),
              ]),
                if (!padOpen || typing)
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(Icons.dialpad, size: 14, color: c.primary),
                    const SizedBox(width: 4),
                    Text(tr('Tap to edit the amount'), style: TextStyle(fontSize: 12, color: c.primary, fontWeight: FontWeight.w600)),
                  ]),
              ]),
              )),
              const SizedBox(height: 12),
              TourTarget(id: 'qa.merchant', child: TextField(
                controller: merchantCtl,
                focusNode: merchantFocus,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.done,
                onChanged: _merchantChanged,
                onSubmitted: (_) => merchantFocus.unfocus(),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.storefront_outlined),
                  hintText: tr(kind == 'income' ? 'From whom? (optional)' : 'Where? e.g. Lulu, Jahez (optional)'),
                  suffixIcon: merchant.isEmpty
                      ? null
                      : IconButton(
                          tooltip: tr('Clear'),
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => setState(() {
                            merchantCtl.clear();
                            if (autoPicked) categoryId = null;
                            autoPicked = false;
                          }),
                        ),
                ),
              )),
              if (recent.isNotEmpty && merchant.isEmpty) ...[
                const SizedBox(height: 8),
                SizedBox(
                  height: 36,
                  child: ListView(scrollDirection: Axis.horizontal, children: [
                    for (final m in recent)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 6),
                        child: ActionChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(m),
                          onPressed: () {
                            merchantCtl.text = m;
                            _merchantChanged(m);
                            merchantFocus.unfocus();
                          },
                        ),
                      ),
                  ]),
                ),
              ],
              const SizedBox(height: 8),
              WhatForField(controller: noteCtl, focusNode: noteFocus),
              const SizedBox(height: 10),
              Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
                pill(Icons.calendar_today_outlined, isToday ? tr('Today') : '${shortDate(date)} ${date.year}', () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: date,
                    firstDate: DateTime(2015),
                    lastDate: DateTime.now().add(const Duration(days: 365)),
                  );
                  if (d != null) {
                    setState(() {
                      date = d;
                      _foldPad();
                    });
                  }
                }),
              ]),
              const SizedBox(height: 18),
              Text(tr('Category'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.muted)),
              const SizedBox(height: 8),
              TourTarget(id: 'qa.cats', child: GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: 4,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 0.88,
                children: [
                  for (final cat in shortcuts)
                    _CatButton(
                        cat: cat,
                        selected: categoryId == cat.id,
                        onTap: () => setState(() {
                              categoryId = cat.id;
                              _foldPad();
                              autoPicked = false;
                            })),
                  _CatButton(
                    cat: null,
                    selected: false,
                    onTap: () async {
                      final id = await pickCategory(context, kind, selected: categoryId);
                      if (id != null) {
                        setState(() {
                          categoryId = id;
                          extraCategory = id;
                          _foldPad();
                          autoPicked = false;
                        });
                      }
                    },
                  ),
                ],
              )),
              const SizedBox(height: 14),
              Text(tr('Paid from'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.muted)),
              const SizedBox(height: 8),
              TourTarget(id: 'qa.paid', child: Wrap(spacing: 8, runSpacing: 8, children: [
                for (final a in app.activeAccounts)
                  ChoiceChip(
                    showCheckmark: false,
                    avatar: Icon(accountIcon(a.type), size: 16),
                    label: Text(a.name),
                    selected: accountId == a.id,
                    onSelected: (v) => setState(() {
                      accountId = v ? a.id : null;
                      _foldPad();
                    }),
                  ),
                ActionChip(
                  avatar: const Icon(Icons.add, size: 16),
                  label: Text(tr(app.activeAccounts.isEmpty ? 'Add account or card' : 'New')),
                  onPressed: () async {
                    final before = app.accounts.length;
                    await editAccount(context, null);
                    if (app.accounts.length > before) setState(() => accountId = app.accounts.last.id);
                  },
                ),
              ])),
            ]),
          ),
          Container(
            color: c.bg,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            child: Column(children: [
              if (padOpen && !typing)
              for (final row in const [['1', '2', '3'], ['4', '5', '6'], ['7', '8', '9'], ['.', '0', '⌫']])
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(children: [
                    for (final k in row)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Material(
                            color: c.card,
                            borderRadius: BorderRadius.circular(14),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: () => _key(k),
                              onLongPress: k == '⌫' ? () => setState(() => digits = '') : null,
                              child: SizedBox(
                                height: 50,
                                child: Center(
                                  child: k == '⌫'
                                      ? Icon(Icons.backspace_outlined, color: c.text, semanticLabel: tr('Delete'))
                                      : Text(k, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: c.text)),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: TourTarget(id: 'qa.save', child: FilledButton(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                  onPressed: saving ? null : _save,
                  child: Text(tr(kind == 'income' ? 'Save income' : 'Save expense'), style: const TextStyle(fontSize: 17)),
                )),
              ),
            ]),
          ),
        ]),
      ),
    ));
  }
}

class _CatButton extends StatelessWidget {
  final Category? cat; // null = "More"
  final bool selected;
  final VoidCallback onTap;
  const _CatButton({required this.cat, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = lc;
    final col = cat == null ? c.muted : categoryColor(cat);
    return Material(
      color: selected ? categoryTint(cat) : c.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: selected ? col : c.divider, width: selected ? 2 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 6),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(color: cat == null ? c.raised : categoryTint(cat), borderRadius: BorderRadius.circular(11)),
              child: Icon(cat == null ? Icons.more_horiz : categoryIcon(cat), size: 18, color: col),
            ),
            const SizedBox(height: 5),
            Text(cat?.display ?? tr('More'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11.5, height: 1.15, fontWeight: FontWeight.w600, color: c.text)),
          ]),
        ),
      ),
    );
  }
}
