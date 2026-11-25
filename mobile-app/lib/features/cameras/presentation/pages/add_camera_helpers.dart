part of 'add_camera_page.dart';

/// Pure helpers for the add-camera form: URL building and save error text.
extension _AddCameraHelpers on _AddCameraPageState {
  void _applyVendorPath() {
    final built = vendorStreamPath(
        _brand, int.tryParse(_channelController.text.trim()), _stream);
    if (built != null) _pathController.text = built;
  }

  String _rtspUrl() {
    final host = _hostIpController.text.trim();
    final user = _usernameController.text;
    final pass = _passwordController.text;
    final auth = user.isEmpty
        ? ''
        : '${Uri.encodeComponent(user)}:${Uri.encodeComponent(pass)}@';
    final port = int.tryParse(_portController.text.trim()) ?? 554;
    return 'rtsp://$auth$host:$port${_pathController.text.trim().startsWith('/') ? '' : '/'}${_pathController.text.trim()}';
  }

  String _saveErrorText(Object e) {
    if (e is ServerException) {
      return 'Camera was not saved: ${e.message}';
    }
    if (e is ForbiddenException) {
      return 'Camera was not saved: your account is not allowed to add cameras.';
    }
    if (e is AuthException) {
      return 'Camera was not saved: your session expired. Sign in again.';
    }
    if (e is NetworkException) {
      return 'No confirmation from the server (${e.message}). The camera may already be saved: check the Cameras list before saving again, or you will create a duplicate.';
    }
    return 'Camera was not saved. Check that the server is running and try again.';
  }
}
