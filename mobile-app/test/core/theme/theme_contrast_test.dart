import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_colors.dart';

double _ratio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

Color _flat(Color c, Color over) => Color.alphaBlend(c, over);

void main() {
  tearDown(() => AppColors.dark = false);

  // (name, foreground, background, minimum contrast)
  List<(String, Color, Color, double)> pairs() => [
        ('textPrimary on canvas', AppColors.textPrimary, AppColors.canvas, 7),
        ('textPrimary on panel', AppColors.textPrimary, AppColors.panel, 7),
        (
          'textPrimary on elevated',
          AppColors.textPrimary,
          AppColors.elevated,
          7
        ),
        (
          'textSecondary on canvas',
          AppColors.textSecondary,
          AppColors.canvas,
          4.5
        ),
        (
          'textSecondary on panel',
          AppColors.textSecondary,
          AppColors.panel,
          4.5
        ),
        ('textMuted on canvas', AppColors.textMuted, AppColors.canvas, 4.5),
        ('textMuted on panel', AppColors.textMuted, AppColors.panel, 4.5),
        ('dim on canvas', AppColors.dim, AppColors.canvas, 4.5),
        ('dim on panel', AppColors.dim, AppColors.panel, 4.5),
        ('onInk54 on surfaceDark', _flat(AppColors.onInk54, AppColors.surfaceDark), AppColors.surfaceDark, 4.5),
        ('pillInactiveFg on pillInactiveBg', AppColors.pillInactiveFg, AppColors.pillInactiveBg, 4.5),
        ('violationMark on canvas (non-text)', AppColors.violationMark, AppColors.canvas, 3),
        ('onInk on surfaceDark', AppColors.onInk, AppColors.surfaceDark, 7),
        ('onInk on fixedInk', AppColors.onInk, AppColors.fixedInk, 7),
        (
          'onInk70 on surfaceDark',
          _flat(AppColors.onInk70, AppColors.surfaceDark),
          AppColors.surfaceDark,
          4.5
        ),
        (
          'primaryTextOn on primary',
          AppColors.primaryTextOn,
          AppColors.primary,
          7
        ),
        ('onInk on pillActiveBg', AppColors.onInk, AppColors.pillActiveBg, 7),
      ];

  for (final dark in [false, true]) {
    test(
        'text/background pairs meet contrast in ${dark ? 'dark' : 'light'} mode',
        () {
      AppColors.dark = dark;
      for (final p in pairs()) {
        expect(_ratio(p.$2, p.$3), greaterThanOrEqualTo(p.$4),
            reason: '${p.$1} (${dark ? 'dark' : 'light'})');
      }
    });
  }

  test('every surface and ink token inverts between light and dark', () {
    Map<String, Color> snap() => {
          'canvas': AppColors.canvas,
          'panel': AppColors.panel,
          'ink': AppColors.ink,
          'textPrimary': AppColors.textPrimary,
          'surfaceDark': AppColors.surfaceDark,
          'fixedInk': AppColors.fixedInk,
          'onInk': AppColors.onInk,
          'primary': AppColors.primary,
          'primaryTextOn': AppColors.primaryTextOn,
          'pillActiveBg': AppColors.pillActiveBg,
        };
    AppColors.dark = false;
    final light = snap();
    AppColors.dark = true;
    final dark = snap();
    for (final k in light.keys) {
      final l = light[k]!.computeLuminance() > 0.35;
      final d = dark[k]!.computeLuminance() > 0.35;
      expect(l != d, isTrue,
          reason: '$k keeps the same polarity in both themes');
    }
  });

  test('no raw Colors.white / Colors.black outside media-overlay files', () {
    const allowed = {'app_colors.dart'};
    final bad = <String>[];
    for (final f
        in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      if (allowed.contains(f.uri.pathSegments.last)) continue;
      final s = f.readAsStringSync();
      if (RegExp(r'Colors\.(white|black)\b').hasMatch(s)) bad.add(f.path);
    }
    expect(bad, isEmpty,
        reason: 'use AppColors tokens so the colour inverts in dark mode');
  });
}
