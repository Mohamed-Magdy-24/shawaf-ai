/// Typed exceptions thrown at data and network layers.
class ServerException implements Exception {
  final String message;
  final int? statusCode;
  const ServerException(this.message, [this.statusCode]);

  @override
  String toString() => 'ServerException($statusCode): $message';
}

class NetworkException implements Exception {
  final String message;
  const NetworkException(this.message);

  @override
  String toString() => 'NetworkException: $message';
}

class AuthException implements Exception {
  final String message;
  const AuthException(this.message);

  @override
  String toString() => 'AuthException: $message';
}

class ForbiddenException implements Exception {
  final String message;
  const ForbiddenException(this.message);

  @override
  String toString() => 'ForbiddenException: $message';
}

class ValidationException implements Exception {
  final String message;
  const ValidationException(this.message);

  @override
  String toString() => 'ValidationException: $message';
}

String friendlyHttpError(int status) {
 switch(status){case 400:return 'Check the entered details and try again.';case 401:return 'Session expired. Sign in again.';case 403:return 'Access denied. Contact your IT admin.';case 404:return 'This record is no longer available.';case 409:return 'This record already exists or has changed. Refresh and try again.';case 429:return 'Too many attempts. Wait 15 minutes before trying again.';default:return 'The server could not complete this request. Try again.';}
}
