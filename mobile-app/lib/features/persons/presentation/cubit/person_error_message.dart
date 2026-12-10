import '../../../../core/errors/exceptions.dart';

/// The operator-facing message for a failed persons action.
///
/// The repository layer throws the app's typed exceptions, whose
/// `toString()`s are prefixed for logs — `ServerException(409): …`,
/// `NetworkException: …` — and the tracking repository throws
/// [StateError], whose `toString()` prefixes the designed message with
/// `Bad state: `. Neither may reach the operator verbatim, and the old
/// `replaceAll('Exception: ', '')` strip both leaked the server prefix
/// and mangled the others (`NetworkException: offline` became
/// `Networkoffline`). Typed errors therefore surface their curated
/// [message] only; anything else falls back to the house strip.
String personErrorMessage(Object error) {
  if (error is ServerException) return error.message;
  if (error is NetworkException) return error.message;
  if (error is AuthException) return error.message;
  if (error is ForbiddenException) return error.message;
  if (error is ValidationException) return error.message;
  if (error is StateError) return error.message;
  if (error is FormatException) return error.message;
  return error.toString().replaceAll('Exception: ', '');
}
