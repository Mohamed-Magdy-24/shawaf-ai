/// One cited record behind an agent answer. The UI renders these as
/// tappable evidence rows; an answer with no citations is either an
/// honest "unknown" or a zero-count, never a dressed-up guess.
class AgentCitation {
  final String kind, id, label, href;
  final DateTime? at;
  const AgentCitation({required this.kind, required this.id, required this.label, required this.href, this.at});
  factory AgentCitation.fromJson(Map<String, dynamic> j) => AgentCitation(
        kind: '${j['kind'] ?? ''}', id: '${j['id'] ?? ''}',
        label: '${j['label'] ?? ''}', href: '${j['href'] ?? ''}',
        at: DateTime.tryParse('${j['at'] ?? ''}'),
      );
}

class AgentAnswer {
  final String intent, answer;
  final bool known;
  final DateTime? asOf;
  final List<AgentCitation> citations;
  final List<String> suggestions;
  const AgentAnswer({required this.intent, required this.answer, required this.known,
      this.asOf, this.citations = const [], this.suggestions = const []});
  factory AgentAnswer.fromJson(Map<String, dynamic> j) => AgentAnswer(
        intent: '${j['intent'] ?? 'unknown'}', answer: '${j['answer'] ?? ''}',
        known: j['known'] == true, asOf: DateTime.tryParse('${j['as_of'] ?? ''}'),
        citations: [for (final c in (j['citations'] as List? ?? [])) AgentCitation.fromJson(Map<String, dynamic>.from(c as Map))],
        suggestions: [for (final s in (j['suggestions'] as List? ?? [])) '$s'],
      );
}
