import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/errors/error_message.dart';
import 'package:shawaf_ai_mobile/core/errors/exceptions.dart';

void main() {
  const generic = 'The server could not complete this request. Try again.';

  group('typed exceptions contribute their own message', () {
    test('ServerException keeps the server message, drops the wrapper', () {
      expect(
        errorMessage(const ServerException('That name is taken', 409)),
        'That name is taken',
      );
    });

    test('ServerException without a status code still unwraps', () {
      expect(
        errorMessage(const ServerException('The disk is full')),
        'The disk is full',
      );
    });

    test('a message containing colons is kept whole', () {
      expect(
        errorMessage(const ServerException(
            'fps_target is required: a whole number from 1 to 60', 400)),
        'fps_target is required: a whole number from 1 to 60',
      );
    });

    test('AuthException, ForbiddenException and ValidationException unwrap',
        () {
      expect(
        errorMessage(
            const AuthException('Session expired or unauthorized credentials')),
        'Session expired or unauthorized credentials',
      );
      expect(
        errorMessage(
            const ForbiddenException('Only an administrator can do this.')),
        'Only an administrator can do this.',
      );
      expect(
        errorMessage(const ValidationException('Name: too short')),
        'Name: too short',
      );
    });
  });

  group('fallbacks', () {
    test('a ServerException with no message uses its status copy', () {
      expect(
        errorMessage(const ServerException('', 409)),
        'This record already exists or has changed. Refresh and try again.',
      );
      expect(
        errorMessage(const ServerException('   ', 404)),
        'This record is no longer available.',
      );
    });

    test('a ServerException with neither message nor status is generic', () {
      expect(errorMessage(const ServerException('')), generic);
    });

    test('a typed exception with an empty message is generic', () {
      expect(errorMessage(const AuthException('')), generic);
      expect(errorMessage(const ForbiddenException('  ')), generic);
      expect(errorMessage(const ValidationException('')), generic);
    });

    test('a network failure is the generic fallback, never its raw text',
        () {
      // Regression pin: the old replaceAll('Exception: ', '') strip turned
      // this into 'NetworkNetwork error connecting to ...'.
      expect(
        errorMessage(const NetworkException(
            'Network error connecting to http://192.168.1.10:8080: Connection failed')),
        generic,
      );
      expect(
        errorMessage(const NetworkException(
            'Request timed out connecting to backend server')),
        generic,
      );
    });

    test('developer-facing error types are the generic fallback', () {
      expect(errorMessage(const FormatException('Unexpected character')),
          generic);
      expect(
        errorMessage(TimeoutException('slow', const Duration(seconds: 8))),
        generic,
      );
      expect(errorMessage(ArgumentError('Audit note is too short')), generic);
      expect(errorMessage(Object()), generic);
    });
  });

  group('flattened text has its wrappers stripped', () {
    test('a plain Exception keeps its authored message', () {
      expect(
        errorMessage(Exception('Snapshot unavailable (HTTP 404)')),
        'Snapshot unavailable (HTTP 404)',
      );
      expect(errorMessage(Exception('a: b: c')), 'a: b: c');
    });

    test('a plain Exception with no message is generic', () {
      expect(errorMessage(Exception('')), generic);
      expect(errorMessage(Exception()), generic);
    });

    test('nested wrappers strip repeatedly', () {
      expect(
        errorMessage(Exception('ServerException(409): Name already taken')),
        'Name already taken',
      );
      expect(
        errorMessage(Exception('Exception: ServerException(500): It broke')),
        'It broke',
      );
      expect(
        errorMessage(Exception(
            'NetworkException: Request timed out connecting to backend server')),
        'Request timed out connecting to backend server',
      );
    });

    test('a StateError keeps its message without the Bad state wrapper', () {
      expect(
        errorMessage(StateError(
            'Person tracking is not connected yet: the server has no track endpoints')),
        'Person tracking is not connected yet: the server has no track endpoints',
      );
      expect(errorMessage(StateError('')), generic);
    });

    test('a wrapper around nothing is generic', () {
      expect(errorMessage(Exception('ServerException(500): ')), generic);
    });
  });
}
