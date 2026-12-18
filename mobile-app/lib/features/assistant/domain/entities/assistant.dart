import 'package:equatable/equatable.dart';

/// A write the assistant proposed from chat. Nothing has happened yet:
/// confirming is a second, explicit request (admin, single-use, expiring).
class ProposedAction extends Equatable {
  final String id;
  final String intent;
  final String summary;
  final String expiresAt;

  const ProposedAction({
    required this.id,
    required this.intent,
    required this.summary,
    this.expiresAt = '',
  });

  factory ProposedAction.fromJson(Map<String, dynamic> j) => ProposedAction(
    id: '${j['id'] ?? ''}',
    intent: '${j['intent'] ?? ''}',
    summary: '${j['summary'] ?? ''}',
    expiresAt: '${j['expires_at'] ?? ''}',
  );

  @override
  List<Object?> get props => [id, intent, summary];
}

/// One chat turn. Answers come from live server data; the client never
/// computes counts itself.
class ChatMessage extends Equatable {
  final bool fromOperator;
  final String text;
  final String intent;
  final ProposedAction? proposal;
  final bool proposalResolved;

  const ChatMessage({
    required this.fromOperator,
    required this.text,
    this.intent = '',
    this.proposal,
    this.proposalResolved = false,
  });

  ChatMessage resolved() => ChatMessage(
    fromOperator: fromOperator,
    text: text,
    intent: intent,
    proposal: proposal,
    proposalResolved: true,
  );

  @override
  List<Object?> get props => [
    fromOperator,
    text,
    intent,
    proposal,
    proposalResolved,
  ];
}

class ChatReply extends Equatable {
  final String intent;
  final String answer;
  final ProposedAction? proposal;

  const ChatReply({required this.intent, required this.answer, this.proposal});

  factory ChatReply.fromJson(Map<String, dynamic> j) => ChatReply(
    intent: '${j['intent'] ?? ''}',
    answer: '${j['answer'] ?? ''}',
    proposal: j['proposed_action'] is Map
        ? ProposedAction.fromJson(
            (j['proposed_action'] as Map).cast<String, dynamic>(),
          )
        : null,
  );

  @override
  List<Object?> get props => [intent, answer, proposal];
}
