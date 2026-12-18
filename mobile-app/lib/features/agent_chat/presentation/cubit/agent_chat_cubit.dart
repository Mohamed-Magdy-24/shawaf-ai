import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/entities/agent_answer.dart';
import '../../domain/repositories/agent_chat_repository.dart';

class AgentTurn {
  final String question;
  final AgentAnswer? answer;
  final String? error;
  const AgentTurn({required this.question, this.answer, this.error});
  bool get pending => answer == null && error == null;
}

class AgentChatState {
  final List<AgentTurn> turns;
  const AgentChatState({this.turns = const []});
}

/// Ask-anything monitoring agent. One in-flight question at a time;
/// a failure becomes an honest error turn, never a fabricated answer.
class AgentChatCubit extends Cubit<AgentChatState> {
  final IAgentChatRepository _repo;
  String _siteId = '';
  AgentChatCubit({required IAgentChatRepository repository, String siteId = ''})
      : _repo = repository, _siteId = siteId, super(const AgentChatState());

  void bindSite(String siteId) => _siteId = siteId;

  Future<void> ask(String question) async {
    final q = question.trim();
    if (q.isEmpty || _siteId.isEmpty || state.turns.any((t) => t.pending)) return;
    emit(AgentChatState(turns: [...state.turns, AgentTurn(question: q)]));
    try {
      final a = await _repo.ask(_siteId, q);
      emit(AgentChatState(turns: [
        ...state.turns.take(state.turns.length - 1),
        AgentTurn(question: q, answer: a),
      ]));
    } catch (e) {
      emit(AgentChatState(turns: [
        ...state.turns.take(state.turns.length - 1),
        AgentTurn(question: q, error: 'Could not reach the monitoring agent. Check the connection and try again.'),
      ]));
    }
  }
}
