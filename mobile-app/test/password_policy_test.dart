import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/system/domain/password_policy.dart';

void main() {
  test('matches the server rules and says what to fix', () {
    expect(passwordProblem('ali', 'short'), isNotNull);
    expect(passwordProblem('ali', '12345678901234'), contains('digits'));
    expect(passwordProblem('ali', 'aaaaaaaaaaaaaaaa'), contains('different'));
    expect(passwordProblem('ali', 'xx-ALI-xx-wonderful-9'), contains('username'));
    expect(passwordProblem('ali', ' Strong-Pass-2026-xyz'), contains('space'));
    expect(passwordProblem('ali', 'Strong-Pass-2026-xyz'), isNull);
    expect(passwordProblem('', 'correct horse battery staple'), isNull);
  });
}
