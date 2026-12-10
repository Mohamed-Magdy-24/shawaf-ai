import 'exceptions.dart';

/// The operator-facing message for [error], wherever it was thrown.
///
/// The typed exceptions in `exceptions.dart` carry a human message in
/// their `message` field, but their `toString()` wraps it in the type
/// name (and, for [ServerException], the status code):
/// `ServerException(409): That name is taken`. Call sites used to strip
/// the wrapper by hand with `replaceAll('Exception: ', '')`, which never
/// matched those strings — so the wrapper reached the screen verbatim —
/// and even garbled the ones it half-matched (`NetworkException: ...`
/// became `Network...`). This is the one place that turns a thrown
/// object into copy an operator can read:
///
/// - a typed exception contributes its own `message`, unwrapped;
/// - a [ServerException] with no message falls back to the friendly
///   text for its status code;
/// - a network failure, or anything else with no operator message of
///   its own (a [FormatException], a timeout, a raw client error),
///   becomes the app's generic fallback copy;
/// - text that was already flattened to a string upstream (the legacy
///   services throw plain `Exception`s; a message may pass through
///   several layers) has any leading wrappers stripped, repeatedly, so
///   `Exception: ServerException(409): Conflict` still reads `Conflict`.
String errorMessage(Object error) {
  if (error is ServerException) {
    final message = error.message.trim();
    if (message.isNotEmpty) return message;
    final status = error.statusCode;
    return status != null ? friendlyHttpError(status) : _genericMessage;
  }
  if (error is AuthException) return _ownMessage(error.message);
  if (error is ForbiddenException) return _ownMessage(error.message);
  if (error is ValidationException) return _ownMessage(error.message);
  if (error is NetworkException) return _genericMessage;
  return _fromText(error);
}

/// The app's generic fallback copy — the default branch of
/// [friendlyHttpError] — for an error that carries no message an
/// operator can act on.
String get _genericMessage => friendlyHttpError(0);

String _ownMessage(String message) {
  final trimmed = message.trim();
  return trimmed.isNotEmpty ? trimmed : _genericMessage;
}

/// Wrappers a flattened error text can start with, longest first is not
/// required: each is checked against the current head of the text and
/// the loop in [_fromText] repeats until none matches.
const _plainWrappers = [
  'Exception: ',
  'NetworkException: ',
  'AuthException: ',
  'ForbiddenException: ',
  'ValidationException: ',
  'Bad state: ',
];

final _serverWrapper = RegExp(r'^ServerException(\([^)]*\))?:\s+');

String _fromText(Object error) {
  var text = error.toString();
  var stripped = false;
  for (;;) {
    final next = _stripOneWrapper(text);
    if (next == null) break;
    stripped = true;
    text = next;
  }
  text = text.trim();
  // Nothing stripped means the text is some other type's raw form
  // ('FormatException: ...', 'TimeoutException after ...', a socket
  // error): developer text, not operator copy.
  if (!stripped || text.isEmpty) return _genericMessage;
  return text;
}

String? _stripOneWrapper(String text) {
  for (final wrapper in _plainWrappers) {
    if (text.startsWith(wrapper)) return text.substring(wrapper.length);
    if (text.trim() == wrapper.trim()) return '';
  }
  final match = _serverWrapper.firstMatch(text);
  if (match != null) return text.substring(match.end);
  return null;
}
