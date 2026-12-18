import '../../../../core/network/api_client.dart';
import '../../domain/entities/agent_answer.dart';
import '../../domain/repositories/agent_chat_repository.dart';

class AgentChatRepositoryImpl implements IAgentChatRepository {
  final IApiClient _api;
  AgentChatRepositoryImpl({required IApiClient apiClient}) : _api = apiClient;

  @override
  Future<AgentAnswer> ask(String siteId, String question) async {
    final res = await _api.post('/api/v1/sites/$siteId/agent/query',
        body: {'question': question});
    final map = Map<String, dynamic>.from(res as Map);
    // Server wraps in {data: ...}; tolerate a bare answer too.
    return AgentAnswer.fromJson(
        Map<String, dynamic>.from((map['data'] ?? map) as Map));
  }
}
