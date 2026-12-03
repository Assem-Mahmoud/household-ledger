import 'package:flutter_test/flutter_test.dart';
import 'package:household_ledger/receipts.dart';

void main() {
  test('LULU receipt: each price stays with its own item', () {
    final lines = '''SIMPLIFIED TAX INVOICE
You have earned 526.97 Happiness Points
Customer: *******3245
6281018160267 1 x 23.95 S6
حليب ندى كامل الدسم طويل الأجل
Nd UHT Mlk VitD Enrch F/F1lt4s 23.95
1.*HAPPINESS PROMO -8.96
*6281057005093 3 x 3.33 S6
كريمة نادك
Nadec Cream 170g 9.99
*6281048104057 1 x 13.99 S6
كريمة بوك كثيفة 3 ح 250غرام
Puck Thick Cream 250ml 3s P/O 13.99
*9988702012839 1 S6
مانجو كيت
Mango Keit 12.83
9904732012328 1 S6
بطاطس
Potato 12.32
2.*HAPPINESS PROMO -8.28
*2733082010053 1
S6
جبنة رومي مصرية قديمة
Egyptian Old Roumy Cheese 10.05
6221134031508 1 x 109.95 S6
جالاكسي جويلز 850 جم
Galaxy Jewels 850g 109.95
1.*HAPPINESS PROMO -49.96
PETROMIN | LULU PROMO
Lulu Happiness
Total 134.87
Items : 9
You have earned 8.99 Happiness points for products worth 18.95 SAR'''
        .split('\n');
    final r = parseReceiptLines(lines);
    expect(r.total, 134.87);
    expect(r.blocks.map((b) => b.name).toList(), [
      'Nd UHT Mlk VitD Enrch F/F1lt4s',
      'Nadec Cream 170g',
      'Puck Thick Cream 250ml 3s P/O',
      'Mango Keit',
      'Potato',
      'Egyptian Old Roumy Cheese',
      'Galaxy Jewels 850g',
    ]);
    expect(r.blocks.map((b) => b.price.toStringAsFixed(2)).toList(),
        ['14.99', '9.99', '13.99', '12.83', '4.04', '10.05', '59.99']);
    expect(r.blocks[1].count, 3);
    expect(r.blocks[3].ar, 'مانجو كيت');
    final sum = r.blocks.fold(0.0, (s, b) => s + b.price);
    expect(sum.toStringAsFixed(2), '125.88');
  });
}
