import 'package:flutter/material.dart' show Color;

import '../../core/dates/local_date.dart';
import '../../core/money/money.dart';

/// Display-only chart coordinate in rupees (design §7): never summed, compared, stored or converted back.
double chartAmount(Money m) => m.paise / 100;

/// `MM/yy` axis label of [m]: 2026-04 → `04/26`.
String monthTick(YearMonth m) =>
    '${m.month.toString().padLeft(2, '0')}/'
    '${(m.year % 100).toString().padLeft(2, '0')}';

/// The [count] months ending at [last], ascending; fewer when that would go
/// before year 1. Throws [ArgumentError] when [count] < 1.
List<YearMonth> trailingMonths(YearMonth last, int count) {
  if (count < 1) throw ArgumentError.value(count, 'count', 'Must be positive');
  final available = (last.year - 1) * 12 + last.month;
  final length = count < available ? count : available;
  return [for (var i = length - 1; i >= 0; i--) last.addMonths(-i)];
}

/// Series colours, in the order tabs assign them.
const List<Color> chartPalette = [
  Color(0xff246b61),
  Color(0xff4e79a7),
  Color(0xfff28e2b),
  Color(0xffe15759),
  Color(0xff76b7b2),
  Color(0xff59a14f),
  Color(0xffedc948),
  Color(0xffb07aa1),
];

/// The palette colour of series [index], wrapping around.
Color paletteColor(int index) => chartPalette[index % chartPalette.length];
