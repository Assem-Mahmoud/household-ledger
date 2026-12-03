import 'dart:typed_data';

import 'package:flutter/material.dart' hide Category;
import 'package:flutter/services.dart';

import '../format.dart';
import '../i18n.dart';
import '../models.dart';
import '../native.dart';
import '../receipts.dart';
import '../state.dart';
import '../theme.dart';
import '../widgets.dart';
import 'review.dart' show pickCategory;

/// Photographs (or picks) a receipt, has the AI read it, then lets the user check the items.
/// [expected] is what the bank charged, when known: the items must add up to it.
/// [onSave] stores the checked items. Returns true when saved.
Future<bool> scanReceipt(
  BuildContext context, {
  required int mainCategoryId,
  double? expected,
  String merchant = '',
  required Future<void> Function(List<TxnItem> lines, ReceiptResult result) onSave,
}) async {
  final camera = await _chooseSource(context);
  if (camera == null || !context.mounted) return false;
  final pages = <(String, Uint8List)>[];
  while (true) {
    (String, Uint8List)? got;
    try {
      got = await Native.receipt(camera: camera);
    } on PlatformException {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: T(camera ? 'No camera app found on this phone.' : 'Couldn\'t open the file.')));
      }
      return false;
    }
    if (!context.mounted) return false;
    if (got == null) {
      if (pages.isEmpty) return false;
      break;
    }
    pages.add(got);
    if (got.$1 == 'application/pdf' || pages.length >= 4) break;
    final more = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(trn(pages.length, '{n} photo ready', '{n} photos ready')),
        content: const T('Long receipt? Add a photo of the next part, so every item is read.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, true), child: const T('Add another photo')),
          FilledButton(onPressed: () => Navigator.pop(c, false), child: const T('Read receipt')),
        ],
      ),
    );
    if (!context.mounted || more == null) return false;
    if (!more) break;
  }

  final outcome = await showDialog<Object>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _Reading(pages: pages, mainCategoryId: mainCategoryId),
  );
  if (!context.mounted || outcome == null) return false;
  if (outcome is ReceiptError) {
    await showReceiptError(context, outcome);
    return false;
  }
  final result = outcome as ReceiptResult;
  final saved = await Navigator.push<bool>(
    context,
    MaterialPageRoute(
      builder: (_) => ReceiptItemsScreen(
        lines: result.items,
        expected: expected,
        receiptTotal: result.total,
        merchant: merchant.isNotEmpty ? merchant : result.merchant,
        mainCategoryId: mainCategoryId,
        onSave: (lines) => onSave(lines, result),
      ),
    ),
  );
  return saved == true;
}

/// true = camera, false = a photo or PDF already on the phone.
Future<bool?> _chooseSource(BuildContext context) => showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: T('Scan receipt', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: lc.text)),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const T('Take a photo'),
              subtitle: const T('Lay the receipt flat, in good light'),
              onTap: () => Navigator.pop(c, true),
            ),
            ListTile(
              leading: const Icon(Icons.image_outlined),
              title: const T('Choose a photo or PDF'),
              subtitle: const T('A screenshot or an e-receipt works too'),
              onTap: () => Navigator.pop(c, false),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: T('The photo is sent to Google Gemini only to read the items. It isn\'t kept on the phone. Card numbers on it are ignored.',
                  style: TextStyle(fontSize: 12, color: lc.muted)),
            ),
          ]),
        ),
      ),
    );

class _Reading extends StatefulWidget {
  final List<(String, Uint8List)> pages;
  final int mainCategoryId;
  const _Reading({required this.pages, required this.mainCategoryId});
  @override
  State<_Reading> createState() => _ReadingState();
}

class _ReadingState extends State<_Reading> {
  bool slow = false;

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(seconds: 20), () {
      if (mounted) setState(() => slow = true);
    });
    ReceiptAI.read(widget.pages, mainCategoryId: widget.mainCategoryId).then<Object>((r) => r, onError: (Object e) {
      return e is ReceiptError ? e : ReceiptError('failed', '$e');
    }).then((v) {
      if (mounted) Navigator.pop(context, v);
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        content: Row(children: [
          const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3)),
          const SizedBox(width: 18),
          Expanded(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              T('Reading the receipt…', style: TextStyle(fontWeight: FontWeight.w700, color: lc.text)),
              const SizedBox(height: 4),
              T(slow ? 'Long receipts can take a minute or two. Keep the app open.' : 'Sorting the items into categories',
                  style: TextStyle(fontSize: 12.5, color: lc.muted)),
            ]),
          ),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const T('Cancel'))],
      );
}

/// Explains a failed scan. When scanning isn't switched on for this phone, shows the code to register.
Future<void> showReceiptError(BuildContext context, ReceiptError e) async {
  if (e.kind != 'setup') {
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const T('Couldn\'t read the receipt'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(e.message),
          if (e.detail.isNotEmpty) ...[
            const SizedBox(height: 12),
            SelectableText(e.detail, style: TextStyle(fontSize: 11.5, color: lc.muted)),
          ],
        ]),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const T('OK'))],
      ),
    );
    return;
  }
  await showReceiptSetup(context, problem: e.message);
}

/// The phone's code for the Firebase console (App Check → Manage debug tokens).
Future<void> showReceiptSetup(BuildContext context, {String? problem}) async {
  final code = await ReceiptAI.deviceCode();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const T('Receipt scanning'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (problem != null) ...[Text(problem), const SizedBox(height: 12)],
        if (ReceiptAI.fromPlay)
          const T('This copy is from Google Play, so it is checked automatically. If scanning still fails, try again later.')
        else ...[
          const T('Test copies of Shahri must be approved once in the Firebase console (App Check → Manage debug tokens). Send this phone\'s code to the person who set up Shahri:'),
          const SizedBox(height: 10),
          SelectableText(code ?? tr('(not found)'), style: TextStyle(fontFamily: 'monospace', fontSize: 13, color: lc.text)),
        ],
      ]),
      actions: [
        if (!ReceiptAI.fromPlay && code != null)
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: code));
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: T('Copied')));
            },
            child: const T('Copy code'),
          ),
        FilledButton(onPressed: () => Navigator.pop(c), child: const T('OK')),
      ],
    ),
  );
}

/// The items read from a receipt, grouped by category (and groceries sub-category), to check and save.
class ReceiptItemsScreen extends StatefulWidget {
  final List<TxnItem> lines;
  final double? expected;
  final double receiptTotal;
  final String merchant;
  final int mainCategoryId;
  final Future<void> Function(List<TxnItem> lines) onSave;
  const ReceiptItemsScreen({
    super.key,
    required this.lines,
    this.expected,
    this.receiptTotal = 0,
    this.merchant = '',
    required this.mainCategoryId,
    required this.onSave,
  });

  @override
  State<ReceiptItemsScreen> createState() => _ReceiptItemsScreenState();
}

const _adjustKey = '#adjust';

class _ReceiptItemsScreenState extends State<ReceiptItemsScreen> {
  late List<TxnItem> lines;
  final open = <String>{};
  bool saving = false;
  bool _opened = false;

  double? get target => widget.expected ?? (widget.receiptTotal > 0 ? widget.receiptTotal : null);

  @override
  void initState() {
    super.initState();
    lines = widget.lines.map((l) => l.copy()).toList();
    _balance();
  }

  double get sum => (lines.fold(0.0, (s, l) => s + l.price) * 100).round() / 100;

  /// Keeps an "Adjustment" line for whatever the items don't explain (discounts, rounding,
  /// a receipt total that differs from what the bank charged).
  void _balance() {
    final t = target;
    lines.removeWhere((l) => l.raw == _adjustKey);
    if (t == null) return;
    final diff = ((t - sum) * 100).round() / 100;
    if (diff.abs() < 0.01) return;
    lines.add(TxnItem(
      name: tr('Adjustment'),
      raw: _adjustKey,
      price: diff,
      categoryId: widget.mainCategoryId,
      sub: hasSubs(widget.mainCategoryId) ? 'other' : '',
    ));
  }

  String _groupKey(TxnItem l) => '${l.categoryId}|${l.sub}';

  Future<void> _edit(TxnItem? item) async {
    final isNew = item == null;
    final it = item?.copy() ?? TxnItem(name: '', price: 0, categoryId: widget.mainCategoryId, sub: hasSubs(widget.mainCategoryId) ? 'other' : '');
    final nameCtl = TextEditingController(text: it.name);
    final priceCtl = TextEditingController(text: isNew ? '' : fmtAuto(it.price).replaceAll(',', ''));
    final r = await showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setD) => AlertDialog(
          title: Text(tr(isNew ? 'Add item' : 'Edit item')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(controller: nameCtl, decoration: InputDecoration(labelText: tr('Item'))),
              const SizedBox(height: 8),
              TextField(
                controller: priceCtl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                decoration: InputDecoration(labelText: tr('Price'), suffixText: app.currency),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                icon: CategoryTile(app.cat(it.categoryId), size: 24),
                label: Text(app.cat(it.categoryId)?.display ?? tr('Pick a category')),
                onPressed: () async {
                  final id = await pickCategory(c, 'expense', selected: it.categoryId);
                  if (id != null) {
                    setD(() {
                      it.categoryId = id;
                      it.sub = hasSubs(id) ? (it.sub.isEmpty ? 'other' : it.sub) : '';
                    });
                  }
                },
              ),
              if (hasSubs(it.categoryId)) ...[
                const SizedBox(height: 10),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final s in subCats)
                    ChoiceChip(
                      showCheckmark: false,
                      avatar: Icon(s.icon, size: 16, color: s.color),
                      label: Text(s.display, style: const TextStyle(fontSize: 12.5)),
                      selected: it.sub == s.key,
                      onSelected: (_) => setD(() => it.sub = s.key),
                    ),
                ]),
              ],
            ]),
          ),
          actions: [
            if (!isNew) TextButton(onPressed: () => Navigator.pop(c, 'delete'), child: Text(tr('Delete'), style: TextStyle(color: badColor))),
            TextButton(onPressed: () => Navigator.pop(c), child: const T('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, 'save'), child: const T('Save')),
          ],
        ),
      ),
    );
    if (r == null) return;
    setState(() {
      if (r == 'delete') {
        lines.remove(item);
      } else {
        final price = parseAmount(priceCtl.text.replaceAll('−', '-'));
        if (price == null || price == 0 || nameCtl.text.trim().isEmpty) return;
        it
          ..name = nameCtl.text.trim()
          ..price = (price * 100).round() / 100
          ..doubt = false;
        if (it.raw.isEmpty && isNew) it.raw = it.name;
        if (isNew) {
          lines.add(it);
        } else {
          lines[lines.indexOf(item)] = it;
        }
        open.add(_groupKey(it));
      }
      if (item?.raw != _adjustKey) _balance();
    });
  }

  Future<void> _save() async {
    final t = widget.expected;
    if (t != null && (sum - t).abs() >= 0.01) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('The items must add up to {a} {cur}, what the bank charged.', {'a': fmt(t, decimals: 2), 'cur': app.currency}))));
      return;
    }
    final byCat = <int, double>{};
    for (final l in lines) {
      byCat[l.categoryId] = (byCat[l.categoryId] ?? 0) + l.price;
    }
    if (lines.isEmpty || byCat.values.any((v) => v <= 0)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: T('Each category must add up to more than zero.')));
      return;
    }
    setState(() => saving = true);
    try {
      await widget.onSave(lines);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => saving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = lc;
    // groups: the entry's own category first, biggest first
    final groups = <String, List<TxnItem>>{};
    for (final l in lines) {
      groups.putIfAbsent(_groupKey(l), () => []).add(l);
    }
    double total(List<TxnItem> g) => g.fold(0.0, (s, l) => s + l.price);
    final keys = groups.keys.toList()
      ..sort((a, b) {
        final ma = groups[a]!.first.categoryId == widget.mainCategoryId;
        final mb = groups[b]!.first.categoryId == widget.mainCategoryId;
        if (ma != mb) return ma ? -1 : 1;
        return total(groups[b]!).compareTo(total(groups[a]!));
      });
    if (!_opened && keys.isNotEmpty) {
      open.add(keys.first);
      for (final k in keys) {
        if (groups[k]!.any((l) => l.doubt)) open.add(k);
      }
      _opened = true;
    }
    final byCat = <int, double>{};
    for (final l in lines) {
      byCat[l.categoryId] = (byCat[l.categoryId] ?? 0) + l.price;
    }
    final itemCount = lines.where((l) => l.raw != _adjustKey).length;
    final t = widget.expected;
    final matches = t == null || (sum - t).abs() < 0.01;
    final hasAdjust = lines.any((l) => l.raw == _adjustKey);
    final itemsSum = lines.where((l) => l.raw != _adjustKey).fold(0.0, (s, l) => s + l.price);
    final adjust = sum - itemsSum;
    final doubts = lines.where((l) => l.doubt).length;
    final ok = matches && !hasAdjust && doubts == 0;

    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const T('Receipt items'),
          if (widget.merchant.isNotEmpty) Text(widget.merchant, style: TextStyle(fontSize: 12.5, color: c.muted)),
        ]),
      ),
      body: Column(children: [
        Container(
          margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(color: ok ? c.primarySoft : c.attnBg, borderRadius: BorderRadius.circular(16)),
          child: Row(children: [
            Icon(ok ? Icons.check_circle : Icons.info_outline, color: ok ? c.primary : c.attnText),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(trn(itemCount, '{n} item adds up to {a}', '{n} items add up to {a}', {'a': fmt(itemsSum, decimals: 2)}),
                    style: TextStyle(fontWeight: FontWeight.w700, color: ok ? c.onPrimarySoft : c.attnText)),
                Text(
                  !matches
                      ? tr('The bank charged {a}. Edit an item or the Adjustment so they match.', {'a': fmt(t ?? 0, decimals: 2)})
                      : doubts > 0
                          ? trn(doubts, 'Check the item marked ⚠: its price may be misread.', 'Check the {n} items marked ⚠: their prices may be misread.')
                          : hasAdjust && adjust.abs() >= 1
                          ? tr('That is {d} different from the total. Some prices may be misread: check them against the receipt. What is left is in "Adjustment".', {'d': fmt(adjust.abs(), decimals: 2)})
                          : hasAdjust
                          ? tr('The difference from the total is in "Adjustment" (discount, VAT or rounding). Tap to change it.')
                          : t != null
                              ? tr('Same as the bank SMS')
                              : tr('Check the items, then save'),
                  style: TextStyle(fontSize: 12.5, color: ok ? c.onPrimarySoft : c.attnText),
                ),
              ]),
            ),
          ]),
        ),
        Expanded(
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), children: [
            for (final k in keys) _group(k, groups[k]!, total(groups[k]!)),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(onPressed: () => _edit(null), icon: const Icon(Icons.add), label: const T('Add item')),
            ),
          ]),
        ),
        Container(
          decoration: BoxDecoration(color: c.card, border: Border(top: BorderSide(color: c.divider))),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: SafeArea(
            top: false,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(5),
                child: SizedBox(
                  height: 10,
                  child: Row(children: [
                    for (final k in keys)
                      if (total(groups[k]!) > 0)
                        Expanded(
                          flex: (total(groups[k]!) * 100).round().clamp(1, 100000000).toInt(),
                          child: Container(color: _groupColor(groups[k]!.first)),
                        ),
                  ]),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                [for (final e in byCat.entries) '${app.cat(e.key)?.display ?? ''} ${fmt(e.value, decimals: 2)}'].join(' · '),
                style: TextStyle(fontSize: 12.5, color: c.muted),
              ),
              Text(tr('Tap any item to move it'), style: TextStyle(fontSize: 12, color: c.muted)),
              const SizedBox(height: 10),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(0, 52), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                onPressed: saving ? null : _save,
                child: Text(tr('Save split · {a} {cur}', {'a': fmt(sum, decimals: 2), 'cur': app.currency})),
              ),
            ]),
          ),
        ),
      ]),
    );
  }

  Color _groupColor(TxnItem l) => hasSubs(l.categoryId) ? subCat(l.sub).color : categoryColor(app.cat(l.categoryId));

  Widget _group(String key, List<TxnItem> g, double amount) {
    final c = lc;
    final first = g.first;
    final cat = app.cat(first.categoryId);
    final sub = hasSubs(first.categoryId) ? subCat(first.sub) : null;
    final elsewhere = first.categoryId != widget.mainCategoryId;
    final isOpen = open.contains(key);
    final n = g.where((l) => l.raw != _adjustKey).length;
    final caption = elsewhere
        ? tr('{cat} · a separate entry', {'cat': cat?.display ?? ''})
        : sub != null
            ? '${cat?.display ?? ''} · ${trn(n, '{n} item', '{n} items')}'
            : trn(n, '{n} item', '{n} items');
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: elsewhere ? c.attnBg : c.card,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(children: [
        InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => setState(() => isOpen ? open.remove(key) : open.add(key)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
            child: Row(children: [
              sub != null
                  ? Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(color: sub.color.withOpacity(0.15), borderRadius: BorderRadius.circular(11)),
                      child: Icon(sub.icon, size: 19, color: sub.color),
                    )
                  : CategoryTile(cat, size: 36),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(sub?.display ?? cat?.display ?? tr('Other'), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.text)),
                  Text(caption, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: elsewhere ? c.attnText : c.muted)),
                ]),
              ),
              Text(fmt(amount, decimals: 2), style: TextStyle(fontWeight: FontWeight.w700, fontFeatures: tabular, color: c.text)),
              Icon(isOpen ? Icons.expand_less : Icons.expand_more, color: c.muted),
            ]),
          ),
        ),
        if (isOpen)
          for (final l in g)
            InkWell(
              onTap: () => _edit(l),
              child: Container(
                constraints: const BoxConstraints(minHeight: 46),
                padding: const EdgeInsetsDirectional.fromSTEB(60, 6, 38, 6),
                decoration: BoxDecoration(border: Border(top: BorderSide(color: c.divider))),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(l.name, style: TextStyle(fontSize: 14, color: c.text, fontStyle: l.raw == _adjustKey ? FontStyle.italic : null)),
                      if (l.qty.isNotEmpty && l.qty != '1') Text(l.qty, style: TextStyle(fontSize: 11.5, color: c.muted)),
                    ]),
                  ),
                  if (l.doubt) ...[Icon(Icons.warning_amber_rounded, size: 18, color: c.attnText), const SizedBox(width: 4)],
                  Text(fmt(l.price, decimals: 2),
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, fontFeatures: tabular, color: l.doubt ? c.attnText : c.text)),
                ]),
              ),
            ),
      ]),
    );
  }
}
