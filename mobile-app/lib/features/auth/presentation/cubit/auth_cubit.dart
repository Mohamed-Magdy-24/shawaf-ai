import '../../../../core/config/app_config.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/errors/exceptions.dart';
import '../../domain/repositories/auth_repository.dart';
import 'auth_state.dart';
import '../../../../core/storage/remembered_login.dart';
import '../../../../core/storage/session_caches.dart';

export 'auth_state.dart';

class AuthCubit extends Cubit<AuthState> {
  final IAuthRepository _repository;

  AuthCubit({required IAuthRepository repository})
      : _repository = repository,
        super(const AuthInitial());

  /// Signs in again from a remembered session, if the person ticked Remember me and it is still valid.
  Future<void> restore() async {
    try {
      if (!await RememberedLogin.isOn()) return;
      final user = await RememberedLogin.username();
      final role = await RememberedLogin.role();
      if (user.isEmpty || role.isEmpty) return;
      final token = await _repository.restoreSession();
      if (token == null || token.isEmpty) return;
      emit(AuthAuthenticated(token: token, username: user, role: role));
    } catch (_) {
      // A remembered session that cannot be restored leaves the app
      // signed out: the defined end state, not a silent swallow.
      emit(const AuthUnauthenticated());
    }
  }

  Future<bool> login(String username, String password, {bool remember = false}) async {
    final cleanUser = username.trim();
    final cleanPass = password;

    if (cleanUser.isEmpty || cleanPass.isEmpty) {
      emit(const AuthUnauthenticated('Username and password are required.'));
      return false;
    }

    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{2,63}$').hasMatch(cleanUser)) { emit(const AuthUnauthenticated('Username must be 3-64 letters, numbers, dots, underscores or hyphens.')); return false; }
    emit(const AuthLoading());
    await RememberedLogin.setOn(remember);
    try {
      final data = await _repository.login(cleanUser, cleanPass);
      final token = data['token'] as String? ?? '';
      final role = data['role'] as String? ?? 'operator';
      final siteId = data['site_id'] as String?;

      if (remember) {
        await RememberedLogin.saveIdentity(cleanUser, role);
      }
      emit(AuthAuthenticated(
        token: token,
        username: cleanUser,
        role: role,
        siteId: siteId,
      ));
      return true;
    } catch (e) {
      final msg = e is AuthException ? e.message : 'Cannot reach the server at ${AppConfig.apiBaseUrl}. Check the address, that this device is on the same network as the PC, and that LAN access is on. For https, install the PC certificate from the Server address screen.';
      emit(AuthUnauthenticated(msg));
      return false;
    }
  }

  void logout({String? notice}) {
    _repository.logout();
    SessionCaches.clearAll();
    emit(AuthUnauthenticated(notice));
  }
}
