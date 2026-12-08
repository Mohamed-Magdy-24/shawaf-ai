import 'dart:typed_data';
import 'package:equatable/equatable.dart';

abstract class ViolationClipState extends Equatable {
  const ViolationClipState();

  @override
  List<Object?> get props => [];
}

class ViolationClipLoading extends ViolationClipState {
  const ViolationClipLoading();
}

/// The clip streams from a ticketed URL; no bytes pass through Dart.
class ViolationClipStreaming extends ViolationClipState {
  final String url;

  const ViolationClipStreaming(this.url);

  @override
  List<Object?> get props => [url];
}

/// Ticketed streaming was not possible, so the clip plays from the
/// authenticated byte download, as it did before media tickets.
class ViolationClipBytes extends ViolationClipState {
  final Uint8List bytes;

  const ViolationClipBytes(this.bytes);

  @override
  List<Object?> get props => [bytes];
}

/// No clip exists for this violation yet.
class ViolationClipUnavailable extends ViolationClipState {
  const ViolationClipUnavailable();
}

class ViolationClipError extends ViolationClipState {
  final String message;

  const ViolationClipError(this.message);

  @override
  List<Object?> get props => [message];
}
