import '../../../../core/config/app_config.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/errors/exceptions.dart';
import '../../domain/repositories/auth_repository.dart';
import 'auth_state.dart';

export 'auth_state.dart';

class AuthCubit extends Cubit<AuthState> {
  final IAuthRepository _repository;

  AuthCubit({required IAuthRepository repository})
      : _repository = repository,
        super(const AuthInitial());

  Future<bool> login(String username, String password) async {
    final cleanUser = username.trim();
    final cleanPass = password;

    if (cleanUser.isEmpty || cleanPass.isEmpty) {
      emit(const AuthUnauthenticated('Username and password are required.'));
      return false;
    }

    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{2,63}$').hasMatch(cleanUser)) { emit(const AuthUnauthenticated('Username must be 3-64 letters, numbers, dots, underscores or hyphens.')); return false; }
    emit(const AuthLoading());
    try {
      final data = await _repository.login(cleanUser, cleanPass);
      final token = data['token'] as String? ?? '';
      final role = data['role'] as String? ?? 'operator';
      final siteId = data['site_id'] as String?;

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
    emit(AuthUnauthenticated(notice));
  }
}
