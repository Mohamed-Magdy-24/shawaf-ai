import '../entities/assistant.dart';

abstract class IAssistantRepository {
  Future<ChatReply> chat(String siteId, String message);
  Future<String> confirm(String siteId, String actionId);
  Future<void> reject(String siteId, String actionId);
}
