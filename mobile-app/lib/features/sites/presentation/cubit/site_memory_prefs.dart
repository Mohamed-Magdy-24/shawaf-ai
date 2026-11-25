import 'package:shared_preferences/shared_preferences.dart';
import 'site_cubit.dart';

/// Keeps the selected site code in the browser's local storage.
class PrefsSiteMemory implements SiteMemory {
  static const key = 'selected_site_code';

  @override
  Future<String?> read() async => (await SharedPreferences.getInstance()).getString(key);

  @override
  Future<void> write(String code) async => (await SharedPreferences.getInstance()).setString(key, code);
}
