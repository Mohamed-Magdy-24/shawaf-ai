import '../entities/agent_answer.dart';

abstract interface class IAgentChatRepository {
  Future<AgentAnswer> ask(String siteId, String question);
}
