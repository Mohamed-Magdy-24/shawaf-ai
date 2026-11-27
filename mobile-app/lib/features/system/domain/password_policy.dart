/// Mirrors the server's account password rules so the person sees exactly what to fix.
/// The server stays the authority and checks again.
String? passwordProblem(String username, String password) {
  if (password.trim() != password) return 'The password cannot start or end with a space.';
  if (password.length < 14 || password.length > 256) return 'Use a password of 14 to 256 characters.';
  if (RegExp(r'^[0-9]+$').hasMatch(password)) return 'The password cannot be only digits.';
  if (password.runes.toSet().length < 6) return 'Use at least 6 different characters.';
  if (username.isNotEmpty && password.toLowerCase().contains(username.toLowerCase())) return 'The password cannot contain the username.';
  return null;
}
