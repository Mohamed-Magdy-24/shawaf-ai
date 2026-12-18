import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/assistant/domain/entities/assistant.dart';
import 'package:shawaf_ai_mobile/features/assistant/domain/repositories/assistant_repository.dart';
import 'package:shawaf_ai_mobile/features/assistant/presentation/cubit/assistant_cubit.dart';
import 'package:shawaf_ai_mobile/features/teaching/domain/entities/teaching.dart';

class _FakeAssistant implements IAssistantRepository {
  int confirms = 0;

  @override
  Future<ChatReply> chat(String siteId, String message) async =>
      const ChatReply(
        intent: 'teaching.create_class',
        answer: 'Create taught class "damaged pallet". Confirm to apply it.',
        proposal: ProposedAction(
          id: 'a1',
          intent: 'teaching.create_class',
          summary: 'Create taught class "damaged pallet"',
        ),
      );

  @override
  Future<String> confirm(String siteId, String actionId) async {
    confirms++;
    return 'Class created as draft.';
  }

  @override
  Future<void> reject(String siteId, String actionId) async {}
}

void main() {
  test('teaching entities parse server JSON', () {
    final cls = TeachingClass.fromJson(const {
      'id': 'c1',
      'slug': 'damaged_pallet',
      'display_name': 'Damaged pallet',
      'kind': 'object',
      'synonyms': ['broken pallet'],
      'safety': false,
      'status': 'draft',
    });
    expect(cls.slug, 'damaged_pallet');
    expect(cls.synonyms, ['broken pallet']);
    final readiness = ClassReadiness.fromJson(const {
      'class_id': 'c1',
      'approved_train': 50,
      'approved_gold': 10,
      'ready': true,
    });
    expect(readiness.ready, isTrue);
  });

  test('chat proposal confirms once and resolves', () async {
    final repo = _FakeAssistant();
    final cubit = AssistantCubit(repository: repo)..bindSite('site-1');
    await cubit.send('teach a class called damaged pallet');
    final proposalMessage = cubit.state.messages.last;
    expect(proposalMessage.proposal?.id, 'a1');
    await cubit.confirm(proposalMessage);
    await cubit.confirm(proposalMessage);
    expect(repo.confirms, 1);
    expect(cubit.state.messages.last.text, 'Class created as draft.');
    await cubit.close();
  });
}
