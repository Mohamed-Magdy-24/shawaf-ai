import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';

/// Owns the light/dark choice. The palette tokens read [AppColors.dark], so flipping it and
/// notifying listeners repaints the whole app from the one theme layer.
class ThemeController extends ChangeNotifier {
  ThemeController._();
  static final ThemeController instance = ThemeController._();
  static const String _key = 'shawaf.theme.dark';

  bool get isDark => AppColors.dark;

  /// Restores the saved choice. A missing or unreadable preference leaves the light theme.
  Future<void> restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getBool(_key);
      if (saved != null && saved != AppColors.dark) {
        AppColors.dark = saved;
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> toggle() async {
    AppColors.dark = !AppColors.dark;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key, AppColors.dark);
    } catch (_) {}
  }
}
