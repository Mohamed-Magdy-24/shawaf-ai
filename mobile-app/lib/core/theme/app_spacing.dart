import 'package:material_ui/material_ui.dart';

/// 8px Grid Constants and Radius values for Shawaf AI B2B SaaS Planner.
class AppSpacing {
  const AppSpacing._();

  // Spacing values
  static const double xxs = 2.0;
  static const double xs = 4.0;
  static const double sm = 8.0;
  static const double md = 12.0;
  static const double lg = 16.0;
  static const double xl = 24.0;
  static const double xxl = 32.0;
  static const double xxxl = 48.0;

  // Touch Target minimums (WCAG 2.1 AAA)
  static const double minTouchTarget = 44.0;

  // Layout Dimensions
  static const double topBarHeight = 54.0;
  static const double sidebarWidthExpanded = 224.0;
  static const double sidebarWidthCollapsed = 64.0;
  static const double contentPaddingDesktop = 20.0;
  static const double contentPaddingMobile = 12.0;
  static const double tableRowHeight = 44.0;

  /// Narrowest width a data table lays out at. Below it the table keeps this
  /// width and scrolls horizontally instead of squeezing its columns (the
  /// TimelineBoard treatment).
  static const double tableMinWidth = 600.0;

  // Radius values (12-16px rounded corners for cards)
  static const double radiusXs = 4.0;
  static const double radiusSm = 6.0;
  static const double radiusMd = 10.0;
  static const double radiusLg = 14.0; // B2B SaaS Planner Card standard
  static const double radiusXl = 16.0;
  static const double radiusFull = 999.0;

  // BorderRadius objects
  static const BorderRadius roundedXs = BorderRadius.all(Radius.circular(radiusXs));
  static const BorderRadius roundedSm = BorderRadius.all(Radius.circular(radiusSm));
  static const BorderRadius roundedMd = BorderRadius.all(Radius.circular(radiusMd));
  static const BorderRadius roundedLg = BorderRadius.all(Radius.circular(radiusLg));
  static const BorderRadius roundedXl = BorderRadius.all(Radius.circular(radiusXl));
  static const BorderRadius roundedFull = BorderRadius.all(Radius.circular(radiusFull));

  // EdgeInsets presets
  static const EdgeInsets p4 = EdgeInsets.all(xs);
  static const EdgeInsets p8 = EdgeInsets.all(sm);
  static const EdgeInsets p12 = EdgeInsets.all(md);
  static const EdgeInsets p16 = EdgeInsets.all(lg);
  static const EdgeInsets p20 = EdgeInsets.all(contentPaddingDesktop);
  static const EdgeInsets p24 = EdgeInsets.all(xl);
  static const EdgeInsets p32 = EdgeInsets.all(xxl);

  static const EdgeInsets px8 = EdgeInsets.symmetric(horizontal: sm);
  static const EdgeInsets px12 = EdgeInsets.symmetric(horizontal: md);
  static const EdgeInsets px16 = EdgeInsets.symmetric(horizontal: lg);
  static const EdgeInsets px20 = EdgeInsets.symmetric(horizontal: contentPaddingDesktop);
  static const EdgeInsets px24 = EdgeInsets.symmetric(horizontal: xl);

  static const EdgeInsets py4 = EdgeInsets.symmetric(vertical: xs);
  static const EdgeInsets py6 = EdgeInsets.symmetric(vertical: radiusSm);
  static const EdgeInsets py8 = EdgeInsets.symmetric(vertical: sm);
  static const EdgeInsets py12 = EdgeInsets.symmetric(vertical: md);
  static const EdgeInsets py16 = EdgeInsets.symmetric(vertical: lg);

  static const EdgeInsets badgePadding = EdgeInsets.symmetric(horizontal: 8.0, vertical: 3.0);
  static const EdgeInsets pillPadding = EdgeInsets.symmetric(horizontal: 12.0, vertical: 6.0);

  // SizedBox spacing widgets
  static const Widget vGap2 = SizedBox(height: xxs);
  static const Widget vGap4 = SizedBox(height: xs);
  static const Widget vGap6 = SizedBox(height: radiusSm);
  static const Widget vGap8 = SizedBox(height: sm);
  static const Widget vGap12 = SizedBox(height: md);
  static const Widget vGap16 = SizedBox(height: lg);
  static const Widget vGap20 = SizedBox(height: contentPaddingDesktop);
  static const Widget vGap24 = SizedBox(height: xl);
  static const Widget vGap32 = SizedBox(height: xxl);

  static const Widget hGap4 = SizedBox(width: xs);
  static const Widget hGap6 = SizedBox(width: radiusSm);
  static const Widget hGap8 = SizedBox(width: sm);
  static const Widget hGap12 = SizedBox(width: md);
  static const Widget hGap16 = SizedBox(width: lg);
  static const Widget hGap20 = SizedBox(width: contentPaddingDesktop);
  static const Widget hGap24 = SizedBox(width: xl);
  static const Widget hGap32 = SizedBox(width: xxl);
}
