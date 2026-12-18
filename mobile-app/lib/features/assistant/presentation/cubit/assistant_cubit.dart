import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/errors/error_message.dart';
import '../../domain/entities/assistant.dart';
import '../../domain/repositories/assistant_repository.dart';

class AssistantState extends Equatable {
  final List<ChatMessage> messages;
  final bool sending;

  const AssistantState({this.messages = const [], this.sending = false});

  @override
  List<Object?> get props => [messages, sending];
}

/// Chat state. The server understands and answers; this cubit only keeps
/// the transcript and the confirm/reject of proposed writes.
class AssistantCubit extends Cubit<AssistantState> {
  final IAssistantRepository _repo;
  String _siteId = '';

  AssistantCubit({required IAssistantRepository repository})
    : _repo = repository,
      super(
        const AssistantState(
          messages: [
            ChatMessage(
              fromOperator: false,
              text:
                  'Ask me about live data — violations, production counts, zones, '
                  'roles, model learning — or teach me: "teach a class called damaged pallet". '
                  'Arabic works too: "كام مخالفة كمامة النهاردة؟"',
            ),
          ],
        ),
      );

  void bindSite(String siteId) => _siteId = siteId;

  Future<void> send(String message) async {
    final text = message.trim();
    if (text.isEmpty || _siteId.isEmpty || state.sending) return;
    emit(
      AssistantState(
        messages: [
          ...state.messages,
          ChatMessage(fromOperator: true, text: text),
        ],
        sending: true,
      ),
    );
    try {
      final reply = await _repo.chat(_siteId, text);
      emit(
        AssistantState(
          messages: [
            ...state.messages,
            ChatMessage(
              fromOperator: false,
              text: reply.answer,
              intent: reply.intent,
              proposal: reply.proposal,
            ),
          ],
        ),
      );
    } catch (e) {
      emit(
        AssistantState(
          messages: [
            ...state.messages,
            ChatMessage(fromOperator: false, text: errorMessage(e)),
          ],
        ),
      );
    }
  }

  Future<void> confirm(ChatMessage message) async {
    final proposal = message.proposal;
    if (proposal == null || message.proposalResolved) return;
    if (_alreadyResolved(proposal.id)) return;
    _resolve(message);
    try {
      final answer = await _repo.confirm(_siteId, proposal.id);
      emit(
        AssistantState(
          messages: [
            ...state.messages,
            ChatMessage(fromOperator: false, text: answer),
          ],
        ),
      );
    } catch (e) {
      emit(
        AssistantState(
          messages: [
            ...state.messages,
            ChatMessage(fromOperator: false, text: errorMessage(e)),
          ],
        ),
      );
    }
  }

  Future<void> reject(ChatMessage message) async {
    final proposal = message.proposal;
    if (proposal == null || message.proposalResolved) return;
    if (_alreadyResolved(proposal.id)) return;
    _resolve(message);
    try {
      await _repo.reject(_siteId, proposal.id);
      emit(
        AssistantState(
          messages: [
            ...state.messages,
            const ChatMessage(
              fromOperator: false,
              text: 'Proposal discarded. Nothing changed.',
            ),
          ],
        ),
      );
    } catch (e) {
      emit(
        AssistantState(
          messages: [
            ...state.messages,
            ChatMessage(fromOperator: false, text: errorMessage(e)),
          ],
        ),
      );
    }
  }

  /// The resolved flag lives on the copy in state, not on the message a
  /// caller may still hold, so a second confirm/reject of the same
  /// proposal must be stopped by id against state.
  bool _alreadyResolved(String proposalId) => state.messages.any(
    (m) => m.proposal?.id == proposalId && m.proposalResolved,
  );

  void _resolve(ChatMessage message) {
    emit(
      AssistantState(
        messages: [
          for (final m in state.messages) m == message ? m.resolved() : m,
        ],
        sending: state.sending,
      ),
    );
  }
}
