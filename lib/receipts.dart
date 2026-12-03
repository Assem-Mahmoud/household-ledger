// Receipt scanning: a photo of a bill is read by Gemini (through Firebase AI Logic) into items with
// prices, each put in one of the user's categories and, for groceries, a sub-category.
// The request carries an App Check token, so only this app can use the project's AI quota.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart' hide Category;

import 'cloud.dart';
import 'i18n.dart';
import 'models.dart';
import 'native.dart';
import 'state.dart';

/// Groceries sub-categories. Only items in the Groceries category carry one.
class SubCat {
  final String key;
  final String label;
  final IconData icon;
  final Color color;
  const SubCat(this.key, this.label, this.icon, this.color);
  String get display => tr(label);
}

const subCats = <SubCat>[
  SubCat('meat', 'Meat & fish', Icons.set_meal_outlined, Color(0xFFC9574A)),
  SubCat('veg', 'Vegetables & fruit', Icons.eco_outlined, Color(0xFF43A047)),
  SubCat('dairy', 'Dairy & eggs', Icons.egg_outlined, Color(0xFF4A86C5)),
  SubCat('pantry', 'Pantry', Icons.kitchen_outlined, Color(0xFFC9962E)),
  SubCat('household', 'Household', Icons.cleaning_services_outlined, Color(0xFF2F96A3)),
  SubCat('snacks', 'Drinks & snacks', Icons.local_drink_outlined, Color(0xFFC2508A)),
  SubCat('bakery', 'Bakery', Icons.bakery_dining_outlined, Color(0xFFB97A3A)),
  SubCat('other', 'Other groceries', Icons.shopping_basket_outlined, Color(0xFF7A8A84)),
];

SubCat subCat(String key) => subCats.firstWhere((s) => s.key == key, orElse: () => subCats.last);

/// The user's Groceries category (by its built-in name), if they still have it.
Category? get groceriesCategory => app.catByName('Groceries');

bool hasSubs(int categoryId) => groceriesCategory?.id == categoryId;

/// What came back from reading a receipt.
class ReceiptResult {
  final String merchant;
  final String? date; // yyyy-MM-dd when readable
  final double total; // the receipt's own total (0 if not printed)
  final List<TxnItem> items;
  ReceiptResult(this.merchant, this.date, this.total, this.items);

  double get sum => items.fold(0.0, (s, i) => s + i.price);
  int get doubts => items.where((i) => i.doubt).length;

  /// How far the reading is from adding up: 0 is a clean read.
  double get miss => (total > 0 ? (sum - total).abs() : 0) + doubts * 5;
}

class ReceiptError implements Exception {
  /// 'setup' (App Check / AI not switched on), 'offline', 'unreadable', 'busy' or 'failed'.
  final String kind;
  final String detail;
  ReceiptError(this.kind, [this.detail = '']);
  @override
  String toString() => 'ReceiptError($kind): $detail';

  String get message => switch (kind) {
        'setup' => tr('Receipt scanning isn\'t switched on for this phone yet.'),
        'offline' => tr('No internet connection. Try again when you\'re online.'),
        'unreadable' => tr('Couldn\'t find a receipt in this photo. Try again with the whole receipt flat and in good light.'),
        'busy' => tr('Too many scans right now. Try again in a minute.'),
        _ => tr('Couldn\'t read the receipt. Try again.'),
      };
}

class ReceiptAI {
  /// Newest model first; the next one is tried if a model isn't available to the project.
  /// Fast lite model first (receipts are mostly reading text); the bigger model if it fails.
  static const _models = ['gemini-3.5-flash-lite', 'gemini-3.8-flash', 'gemini-3.1-flash-lite'];

  /// The bigger model thinks before answering: give it longer.
  static Duration _wait(String model) => Duration(seconds: model.contains('lite') ? 90 : 150);

  /// A tester secret registered once in Firebase (App Check → Manage debug tokens), set at build time.
  static const _sharedDebugToken = String.fromEnvironment('APPCHECK_DEBUG_TOKEN');

  static bool _started = false;
  static bool fromPlay = false;

  /// Starts App Check. Installed from Google Play: Play Integrity. Otherwise (test builds): the debug provider.
  static Future<void> init() async {
    if (!Cloud.ready || _started) return;
    try {
      fromPlay = await Native.installedFromPlay();
      if (!fromPlay && _sharedDebugToken.isNotEmpty) {
        await Native.seedAppCheckToken(Firebase.app().options.appId, _sharedDebugToken);
      }
      await FirebaseAppCheck.instance.activate(
        androidProvider: fromPlay ? AndroidProvider.playIntegrity : AndroidProvider.debug,
      );
      _started = true;
    } catch (_) {}
  }

  /// This phone's App Check code, to register in the Firebase console (test builds only).
  static Future<String?> deviceCode() async {
    if (!Cloud.ready) return null;
    await init();
    try {
      await FirebaseAppCheck.instance.getToken(); // makes Firebase create the code if it hasn't yet
    } catch (_) {}
    return Native.appCheckToken(Firebase.app().options.appId);
  }

  static bool get usesSharedCode => _sharedDebugToken.isNotEmpty;

  /// Reads one receipt from one or more photos / PDF pages of it.
  /// [mainCategoryId] is where items go when the AI isn't sure (the entry's own category).
  static Future<ReceiptResult> read(List<(String, Uint8List)> pages, {required int mainCategoryId}) async {
    if (!Cloud.ready) throw ReceiptError('setup', 'no Firebase config');
    await init();
    String? appCheck;
    try {
      appCheck = await FirebaseAppCheck.instance.getToken();
    } on FirebaseException catch (e) {
      if ((e.message ?? '').toLowerCase().contains('network')) throw ReceiptError('offline', e.message ?? '');
      throw ReceiptError('setup', e.message ?? e.code);
    } catch (e) {
      throw ReceiptError('setup', '$e');
    }
    if (appCheck == null || appCheck.isEmpty) throw ReceiptError('setup', 'no App Check token');

    final cats = app.active('expense').where((c) => !c.isSaving).toList();
    final names = cats.map((c) => c.name).toList();
    final main = app.cat(mainCategoryId);
    final body = {
      'contents': [
        {
          'role': 'user',
          'parts': [
            for (final p in pages) {'inlineData': {'mimeType': p.$1, 'data': base64Encode(p.$2)}},
            {'text': _prompt(names, main?.name ?? 'Groceries')},
          ],
        }
      ],
      'generationConfig': {
        'temperature': 0,
        'responseMimeType': 'application/json',
        'responseSchema': _schema(names),
      },
    };

    final (pkg, sha1) = await Native.appSignature();
    final opts = Firebase.app().options;
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'x-goog-api-key': opts.apiKey,
      'x-goog-api-client': 'gl-dart/3 fire/3',
      'X-Firebase-AppCheck': appCheck,
      'X-Firebase-AppId': opts.appId,
      if (pkg.isNotEmpty) 'X-Android-Package': pkg,
      if (sha1.isNotEmpty) 'X-Android-Cert': sha1,
    };
    try {
      final idToken = await FirebaseAuth.instance.currentUser?.getIdToken();
      if (idToken != null) headers['Authorization'] = 'Firebase $idToken';
    } catch (_) {}

    final payload = jsonEncode(body);
    final problems = <String>[];
    ReceiptResult? best;
    for (final model in _models) {
      final uri = Uri.https('firebasevertexai.googleapis.com', 'v1beta/projects/${opts.projectId}/models/$model:generateContent');
      final started = DateTime.now();
      try {
        var (code, text) = await _post(uri, headers, payload, _wait(model));
        // "high demand" and similar hiccups are usually gone a few seconds later: one more try
        if (code == 500 || code == 503) {
          debugPrint('Receipt AI $model: $code, retrying');
          await Future<void>.delayed(const Duration(seconds: 3));
          (code, text) = await _post(uri, headers, payload, _wait(model));
        }
        final secs = DateTime.now().difference(started).inSeconds;
        if (code == 200) {
          final r = _parse(jsonDecode(text) as Map<String, dynamic>, mainCategoryId, cats);
          debugPrint('Receipt AI $model: ${r.items.length} items, sum ${r.sum}, total ${r.total}, doubts ${r.doubts} (${secs}s)');
          final prev = best;
          final chosen = (prev == null || r.miss < prev.miss) ? r : prev;
          best = chosen;
          // a clean read (items add up to the printed total, every line checks out) needs no second opinion
          if (chosen.miss < 0.05) return chosen;
          continue; // let the stronger model read it too, keep the better reading
        }
        debugPrint('Receipt AI $model: $code $text');
        if (code == 401 || code == 403) throw ReceiptError('setup', '$code ${_errText(text)}');
        if (code == 429) throw ReceiptError('busy', _errText(text));
        problems.add('$model: $code ${_errText(text)} (${secs}s)');
      } on ReceiptError catch (e) {
        if (e.kind == 'setup' || e.kind == 'busy' || e.kind == 'unreadable') rethrow;
        problems.add('$model: ${e.detail} (${DateTime.now().difference(started).inSeconds}s)');
      } on FormatException catch (e) {
        problems.add('$model: bad reply ${e.message}');
      }
    }
    if (best != null) return best;
    final offline = problems.isNotEmpty && problems.every((p) => p.contains('[offline]'));
    throw ReceiptError(offline ? 'offline' : 'failed', problems.join('\n').replaceAll('[offline] ', ''));
  }

  static Future<(int, String)> _post(Uri uri, Map<String, String> headers, String body, Duration wait) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.postUrl(uri);
      headers.forEach(req.headers.set);
      req.add(utf8.encode(body));
      final res = await req.close().timeout(wait);
      final text = await res.transform(utf8.decoder).join();
      return (res.statusCode, text);
    } on SocketException catch (e) {
      throw ReceiptError('failed', '[offline] ${e.message}');
    } on HandshakeException catch (e) {
      throw ReceiptError('failed', '[offline] ${e.message}');
    } on HttpException catch (e) {
      throw ReceiptError('failed', '[offline] ${e.message}');
    } on TimeoutException {
      throw ReceiptError('failed', 'no answer within ${wait.inSeconds} s');
    } on Exception catch (e) {
      throw ReceiptError('failed', '$e');
    } finally {
      client.close(force: true);
    }
  }

  static String _errText(String body) {
    try {
      final m = jsonDecode(body);
      return (m['error']?['message'] as String?) ?? body;
    } catch (_) {
      return body.length > 300 ? body.substring(0, 300) : body;
    }
  }

  static String _prompt(List<String> categories, String main) => '''
You read shop receipts for a household budget app (Saudi Arabia and other Arab countries; receipts may be in Arabic, English or both).
Read every purchased line item on the receipt in the images (several images are parts of the same long receipt, in order; don't repeat lines that appear in two images).

Be careful to keep each price with its own item. On many Saudi supermarket receipts (LULU, Panda, Othaim, Danube, Carrefour) one item is a block of lines in this order:
  1. a code line: barcode, then "N x" and the unit price (weighed items have no "x" and no unit price), then a tax code like S6
  2. the Arabic name
  3. the English name, with the LINE TOTAL at the right end of the same line
  4. optional promotion lines under it, e.g. "1.*HAPPINESS PROMO  -9.96": a discount for THIS item
The code line that comes AFTER an item's names starts the NEXT item; never take a price from it. The line total of an item is the number on its own English name line.
Check each item: N × unit price must equal the line total. And all item prices together must equal the receipt's grand total; if they don't, re-read the receipt before answering.

First, in "lines", copy the receipt's printed text line by line from top to bottom, exactly as printed: one string per printed line, Arabic lines too, numbers as printed (barcode lines with "N x price" and tax code, name lines with their amount at the end, promotion lines with their negative amount, and the Total line). Keep a weighed item's code line even if it has no price. When the receipt is in several photos, give the overlapping lines only once.

Then for each item give, in this order:
- count: the N before "x" on its code line (1 if there is none).
- unit_price: the price after "x" on its code line, or 0 if there is none.
- raw: the item name as printed (the English name line if there is one, else the Arabic).
- name_en: a short, clear English name a person would say (e.g. "Chicken breast", "Basmati rice 5kg"). Expand abbreviations.
- name_ar: the same short name in Modern Standard Arabic.
- qty: quantity or weight in words, only when it isn't 1 (e.g. "3", "1.2 kg"), else "".
- line_total: the amount at the end of the item's name line.
- promo: the total of the discount lines under this item, as a positive number, else 0.
- category: one of these budget categories, exactly as written: ${categories.join(' | ')}. Food, drinks and household cleaning/paper supplies from a supermarket go to "Groceries". Shampoo, soap, cosmetics, razors go to "Personal care" when it exists. Medicine goes to "Health". Clothes, electronics, toys and other non-food goods go to "Shopping". When unsure, use "$main".
- sub: only for category "Groceries": meat (meat, chicken, fish, seafood), veg (vegetables, fruit, herbs), dairy (milk, cheese, yogurt, laban, eggs, butter), pantry (rice, flour, oil, sugar, pasta, canned food, spices, tea, coffee, dates), household (detergent, tissues, cleaning, bags, foil), snacks (soft drinks, water, juice, chips, chocolate, sweets, biscuits, ice cream), bakery (bread, cakes, pastries), other. For every other category use "none".

Also give: is_receipt (false if the image is not a purchase receipt or bill), merchant (store name), date (yyyy-mm-dd if printed, else ""), total (the grand total paid), prices_include_vat (true if line prices already include VAT, which is normal in Saudi Arabia), vat (VAT amount added on top of the lines when prices_include_vat is false, else 0), discount (any discount taken off the total that is NOT already in the line prices, as a positive number, else 0).
Skip lines that are not items: subtotals, VAT lines, payment, change, card numbers, loyalty points.
''';

  static Map<String, dynamic> _schema(List<String> categories) => {
        'type': 'OBJECT',
        'properties': {
          'is_receipt': {'type': 'BOOLEAN'},
          'lines': {'type': 'ARRAY', 'items': {'type': 'STRING'}},
          'merchant': {'type': 'STRING'},
          'date': {'type': 'STRING'},
          'total': {'type': 'NUMBER'},
          'prices_include_vat': {'type': 'BOOLEAN'},
          'vat': {'type': 'NUMBER'},
          'discount': {'type': 'NUMBER'},
          'items': {
            'type': 'ARRAY',
            'items': {
              'type': 'OBJECT',
              'properties': {
                'count': {'type': 'NUMBER'},
                'unit_price': {'type': 'NUMBER'},
                'raw': {'type': 'STRING'},
                'name_en': {'type': 'STRING'},
                'name_ar': {'type': 'STRING'},
                'qty': {'type': 'STRING'},
                'line_total': {'type': 'NUMBER'},
                'promo': {'type': 'NUMBER'},
                'category': {'type': 'STRING', 'format': 'enum', 'enum': categories},
                'sub': {'type': 'STRING', 'format': 'enum', 'enum': [...subCats.map((s) => s.key), 'none']},
              },
              'required': ['count', 'unit_price', 'raw', 'name_en', 'name_ar', 'qty', 'line_total', 'promo', 'category', 'sub'],
              'propertyOrdering': ['count', 'unit_price', 'raw', 'name_en', 'name_ar', 'qty', 'line_total', 'promo', 'category', 'sub'],
            },
          },
        },
        'required': ['is_receipt', 'lines', 'merchant', 'date', 'total', 'prices_include_vat', 'vat', 'discount', 'items'],
        'propertyOrdering': ['is_receipt', 'lines', 'merchant', 'date', 'items', 'total', 'prices_include_vat', 'vat', 'discount'],
      };

  static double _num(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

  static ReceiptResult _parse(Map<String, dynamic> res, int mainCategoryId, List<Category> cats) {
    String text = '';
    try {
      final parts = (res['candidates'] as List).first['content']['parts'] as List;
      text = parts.map((p) => (p['text'] as String?) ?? '').join();
    } catch (_) {
      throw ReceiptError('unreadable', 'no candidates');
    }
    final Map<String, dynamic> d;
    try {
      d = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      throw ReceiptError('failed', 'bad JSON');
    }
    final raw = (d['items'] as List?) ?? const [];
    if (d['is_receipt'] == false || raw.isEmpty) throw ReceiptError('unreadable');

    final byName = {for (final c in cats) c.name.toLowerCase(): c.id};
    final ai = <_AiItem>[];
    for (final r in raw.whereType<Map>()) {
      final count = _num(r['count']);
      final unit = _num(r['unit_price']);
      final lineTotal = _num(r['line_total']);
      if (lineTotal == 0) continue;
      var sub = '${r['sub'] ?? ''}';
      if (sub == 'none') sub = '';
      ai.add(_AiItem(
        raw: '${r['raw'] ?? ''}'.trim(),
        en: '${r['name_en'] ?? ''}'.trim(),
        ar: '${r['name_ar'] ?? ''}'.trim(),
        qty: '${r['qty'] ?? ''}'.trim(),
        price: lineTotal - _num(r['promo']).abs(),
        catId: byName['${r['category'] ?? ''}'.toLowerCase()] ?? mainCategoryId,
        sub: sub,
        // the code line and the name line disagree: a price was probably taken from the next item
        doubt: unit > 0 && count > 0 && (count * unit - lineTotal).abs() > 0.05,
      ));
    }
    if (ai.isEmpty) throw ReceiptError('unreadable');

    var total = _num(d['total']);
    // The printed lines, read top to bottom. Where the layout is the usual code line / names / total /
    // promotions block (LULU and most Saudi supermarkets), prices are taken from the lines themselves:
    // that keeps every price with its own item. The AI's reading still gives names and categories.
    final lines = ((d['lines'] as List?) ?? const []).map((l) => '$l').toList();
    final parsed = parseReceiptLines(lines);
    if (parsed.total != null && parsed.total! > 0) total = parsed.total!;
    List<TxnItem> items = [for (final a in ai) _item(a, mainCategoryId)];
    if (parsed.blocks.isNotEmpty && total > 0) {
      final fromLines = _fromBlocks(parsed.blocks, ai, mainCategoryId);
      double miss(List<TxnItem> l) => (l.fold(0.0, (s, i) => s + i.price) - total).abs() + l.where((i) => i.doubt).length * 5;
      if (miss(fromLines) <= miss(items)) items = fromLines;
    }

    // prices printed before VAT: spread the VAT over the lines so they add up to what was paid
    final vat = _num(d['vat']);
    if (d['prices_include_vat'] == false && vat > 0) {
      final sum = items.fold(0.0, (s, i) => s + i.price);
      if (sum > 0 && (sum - total).abs() > 0.05) {
        for (final i in items) {
          i.price = ((i.price * (1 + vat / sum)) * 100).round() / 100;
        }
      }
    }
    // a discount on the whole bill: shared out over the lines
    final discount = _num(d['discount']).abs();
    if (discount > 0) {
      final sum = items.fold(0.0, (s, i) => s + i.price);
      if (sum > discount && (sum - total).abs() > 0.05) {
        for (final i in items) {
          i.price = ((i.price * (1 - discount / sum)) * 100).round() / 100;
        }
      }
    }
    var date = '${d['date'] ?? ''}';
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date) || DateTime.tryParse(date) == null) date = '';
    return ReceiptResult('${d['merchant'] ?? ''}'.trim(), date.isEmpty ? null : date, total, items);
  }

  static TxnItem _item(_AiItem a, int mainCategoryId, {String? raw, double? price, String? qty, bool? doubt}) {
    final printed = raw ?? (a.raw.isNotEmpty ? a.raw : a.en);
    var catId = a.catId;
    var sub = a.sub;
    // what the user chose for this item before wins over the AI's guess
    final known = app.itemRules[AppState.itemKey(printed)] ?? app.itemRules[AppState.itemKey(a.raw)];
    if (known != null && app.cat(known.$1) != null && !(app.cat(known.$1)!.archived)) {
      catId = known.$1;
      sub = known.$2;
    }
    if (!hasSubs(catId)) {
      sub = '';
    } else if (!subCats.any((s) => s.key == sub)) {
      sub = 'other';
    }
    final en = a.en.isNotEmpty ? a.en : printed;
    return TxnItem(
      name: isAr ? (a.ar.isNotEmpty ? a.ar : en) : en,
      raw: printed,
      qty: qty ?? a.qty,
      price: ((price ?? a.price) * 100).round() / 100,
      categoryId: catId,
      sub: sub,
    )..doubt = doubt ?? a.doubt;
  }

  static String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9؀-ۿ]'), '');

  /// Items from the printed blocks, each matched to the AI's item of the same name (or position).
  static List<TxnItem> _fromBlocks(List<ReceiptBlock> blocks, List<_AiItem> ai, int mainCategoryId) {
    final used = <int>{};
    final match = List<int?>.filled(blocks.length, null);
    for (var b = 0; b < blocks.length; b++) {
      final n = _norm(blocks[b].name);
      if (n.isEmpty) continue;
      for (var i = 0; i < ai.length; i++) {
        if (used.contains(i)) continue;
        final r = _norm(ai[i].raw);
        if (r.isNotEmpty && (r == n || r.contains(n) || n.contains(r))) {
          match[b] = i;
          used.add(i);
          break;
        }
      }
    }
    // the rest in order
    var next = 0;
    for (var b = 0; b < blocks.length; b++) {
      if (match[b] != null) continue;
      while (next < ai.length && used.contains(next)) {
        next++;
      }
      if (next < ai.length) {
        match[b] = next;
        used.add(next);
      }
    }
    final out = <TxnItem>[];
    for (var b = 0; b < blocks.length; b++) {
      final bl = blocks[b];
      final name = bl.name.isNotEmpty ? bl.name : bl.ar;
      final a = match[b] != null
          ? ai[match[b]!]
          : _AiItem(raw: name, en: bl.name, ar: bl.ar, qty: '', price: bl.price, catId: mainCategoryId, sub: '', doubt: false);
      final count = bl.count == bl.count.roundToDouble() ? bl.count.toInt().toString() : bl.count.toString();
      out.add(_item(a, mainCategoryId, raw: name, price: bl.price, qty: bl.count > 1 ? count : '', doubt: false));
    }
    return out;
  }
}

class _AiItem {
  final String raw, en, ar, qty, sub;
  final double price;
  final int catId;
  final bool doubt;
  _AiItem({required this.raw, required this.en, required this.ar, required this.qty, required this.price,
      required this.catId, required this.sub, required this.doubt});
}

/// One item block of a printed receipt.
class ReceiptBlock {
  double count;
  double unit;
  String name = ''; // the line carrying the line total (English name on LULU)
  String ar = '';
  double? lineTotal;
  double promo = 0;
  ReceiptBlock(this.count, this.unit);
  double get price => (lineTotal ?? 0) - promo;
}

class ParsedReceipt {
  final List<ReceiptBlock> blocks;
  final double? total;
  ParsedReceipt(this.blocks, this.total);
}

final _amt = r'(-?\d{1,6}[.,]\d{2})';
final _codeLine = RegExp(r'^\*?\d{6,14}\s+(\d+(?:\.\d+)?)?\s*(?:[xX×]\s*' + _amt + r')?\s*(?:[A-Z]\d{0,2})?\s*$');
final _endsWithAmount = RegExp(r'^(.*?)\s*' + _amt + r'\s*$');
final _totalLine = RegExp(r'^(?:grand\s+total|net\s+total|total|الإجمالي|المجموع)\b[^0-9-]*' + _amt + r'\s*$', caseSensitive: false);
final _latin = RegExp(r'[A-Za-z]');

double _d(String s) => double.parse(s.replaceAll(',', '.'));

/// Reads receipts laid out as blocks: a code line (barcode, "N x unit price", tax code), the names
/// with the line total at the end of a name line, then promotion lines with negative amounts.
ParsedReceipt parseReceiptLines(List<String> lines) {
  final blocks = <ReceiptBlock>[];
  ReceiptBlock? cur;
  double? total;
  for (final raw in lines) {
    final l = raw.trim();
    if (l.isEmpty) continue;
    final code = _codeLine.firstMatch(l);
    if (code != null) {
      cur = ReceiptBlock(double.tryParse(code.group(1) ?? '') ?? 1, code.group(2) != null ? _d(code.group(2)!) : 0);
      blocks.add(cur);
      continue;
    }
    final t = _totalLine.firstMatch(l);
    if (t != null) {
      total ??= _d(t.group(1)!);
      cur = null;
      continue;
    }
    final b = cur;
    if (b == null) continue;
    if (RegExp(r'^[A-Z]\d{1,2}$').hasMatch(l)) continue; // tax code on its own line
    final e = _endsWithAmount.firstMatch(l);
    if (e != null) {
      final v = _d(e.group(2)!);
      if (v < 0) {
        if (b.lineTotal != null) b.promo += -v;
        continue;
      }
      // the name line with the line total; an English line wins over an Arabic one
      if (b.lineTotal == null || (!_latin.hasMatch(b.name) && _latin.hasMatch(e.group(1)!))) {
        if (b.lineTotal != null && b.ar.isEmpty) b.ar = b.name;
        b.name = e.group(1)!.trim();
        b.lineTotal = v;
        continue;
      }
    }
    if (b.lineTotal == null && b.ar.isEmpty) b.ar = l;
  }
  blocks.removeWhere((b) => b.lineTotal == null);
  return ParsedReceipt(blocks, total);
}

