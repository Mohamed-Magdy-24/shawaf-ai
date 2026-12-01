import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_colors.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';

double _ratio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

/// Label colour over the fill it really sits on (a translucent fill is composited over the page).
double _contrast(ButtonStyle style, Set<WidgetState> states, Color page) {
  final fg = style.foregroundColor!.resolve(states)!;
  final fill = style.backgroundColor!.resolve(states)!;
  return _ratio(fg, Color.alphaBlend(fill, page));
}

void main() {
  for (final dark in [false, true]) {
    group(dark ? 'dark theme' : 'light theme', () {
      setUp(() => AppColors.dark = dark);
      tearDown(() => AppColors.dark = false);

      for (final entry in {
        'elevated': () => AppTheme.current.elevatedButtonTheme.style!,
        'outlined': () => AppTheme.current.outlinedButtonTheme.style!,
      }.entries) {
        for (final states in [<WidgetState>{}, {WidgetState.disabled}]) {
          test('${entry.key} button label is readable ${states.isEmpty ? "enabled" : "disabled"}', () {
            expect(_contrast(entry.value(), states, AppColors.background), greaterThanOrEqualTo(4.5));
          });
        }
      }
    });
  }
}
