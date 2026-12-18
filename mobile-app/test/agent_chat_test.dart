import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/agent_chat/domain/entities/agent_answer.dart';
import 'package:shawaf_ai_mobile/features/agent_chat/domain/repositories/agent_chat_repository.dart';
import 'package:shawaf_ai_mobile/features/agent_chat/presentation/cubit/agent_chat_cubit.dart';

class _FakeRepo implements IAgentChatRepository {
  @override
  Future<AgentAnswer> ask(String siteId, String q) async =>
      AgentAnswer.fromJson({
        'intent': 'where_person', 'known': false,
        'answer': 'Unknown: no record.', 'citations': [],
      });
}

void main() {
  test('unknown answer parses honestly', () async {
    final cubit = AgentChatCubit(repository: _FakeRepo(), siteId: 's1');
    await cubit.ask('Where is Nobody?');
    final turn = cubit.state.turns.single;
    expect(turn.answer!.known, isFalse);
    expect(turn.answer!.citations, isEmpty);
  });
}
