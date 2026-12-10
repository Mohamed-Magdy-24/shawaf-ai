import '../../../../core/errors/error_message.dart';

/// The operator-facing message for a failed persons action.
///
/// Delegates to the shared [errorMessage] sanitizer: there is one
/// message policy for the whole app, not a persons-local one. The
/// persons cubits keep this entry point (added with their error-handling
/// pass) so their call sites read in domain terms, but the mapping —
/// typed exceptions unwrapped to their curated message, network and
/// other developer-text failures mapped to the generic fallback,
/// flattened wrappers stripped — is owned by the core sanitizer.
String personErrorMessage(Object error) => errorMessage(error);
