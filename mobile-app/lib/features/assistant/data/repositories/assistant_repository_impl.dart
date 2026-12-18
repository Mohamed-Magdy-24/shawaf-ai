import '../../../../core/network/api_client.dart';
import '../../domain/entities/assistant.dart';
import '../../domain/repositories/assistant_repository.dart';

class AssistantRepositoryImpl implements IAssistantRepository {
  final IApiClient _api;
  AssistantRepositoryImpl({required IApiClient apiClient}) : _api = apiClient;

  static String _base(String siteId) => '/api/v1/sites/$siteId/assistant';

  @override
  Future<ChatReply> chat(String siteId, String message) async {
    final body = await _api.post(
      '${_base(siteId)}/chat',
      body: {'message': message},
    );
    if (body is Map) return ChatReply.fromJson(body.cast<String, dynamic>());
    throw Exception('Invalid server response for assistant chat');
  }

  @override
  Future<String> confirm(String siteId, String actionId) async {
    final body = await _api.post('${_base(siteId)}/actions/$actionId/confirm');
    if (body is Map) return '${body['answer'] ?? 'Done.'}';
    return 'Done.';
  }

  @override
  Future<void> reject(String siteId, String actionId) =>
      _api.post('${_base(siteId)}/actions/$actionId/reject');
}
