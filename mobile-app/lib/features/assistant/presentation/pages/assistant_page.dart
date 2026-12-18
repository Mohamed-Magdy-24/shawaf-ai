import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../../sites/presentation/cubit/site_state.dart';
import '../../domain/entities/assistant.dart';
import '../cubit/assistant_cubit.dart';

/// Chat with Shawaf in English or Arabic. Reads are answered from live
/// data; writes arrive as proposals with Confirm / Discard, never as
/// silent actions.
class AssistantPage extends StatefulWidget {
  const AssistantPage({super.key});

  @override
  State<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends State<AssistantPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();

  static const _suggestions = [
    'How many mask violations today?',
    'كام مخالفة كمامة النهاردة؟',
    'Cartons this week',
    'List zones',
    'Model status',
    'Teaching readiness',
    'Teach a class called damaged pallet',
  ];

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _send(String text) {
    _input.clear();
    context.read<AssistantCubit>().send(text);
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<SiteCubit, SiteState>(
      listener: (context, siteState) {
        if (siteState is SiteLoaded) {
          context.read<AssistantCubit>().bindSite(siteState.selectedSite.id);
        }
      },
      child: BlocBuilder<AssistantCubit, AssistantState>(
        builder: (context, state) {
          final siteState = context.watch<SiteCubit>().state;
          if (siteState is SiteLoaded) {
            context.read<AssistantCubit>().bindSite(siteState.selectedSite.id);
          }
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_scroll.hasClients) {
              _scroll.jumpTo(_scroll.position.maxScrollExtent);
            }
          });
          return Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Ask Shawaf',
                  style: AppTypography.displayLarge.copyWith(fontSize: 34),
                ),
                const SizedBox(height: 6),
                Text(
                  'Answers come from live data only. Anything that changes teaching or '
                  'assignments is proposed first and needs your confirmation.',
                  style: AppTypography.bodyMedium.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                AppSpacing.vGap16,
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in _suggestions)
                      ActionChip(label: Text(s), onPressed: () => _send(s)),
                  ],
                ),
                AppSpacing.vGap16,
                Expanded(
                  child: ListView.builder(
                    controller: _scroll,
                    itemCount: state.messages.length,
                    itemBuilder: (context, i) =>
                        _bubble(context, state.messages[i]),
                  ),
                ),
                if (state.sending) const LinearProgressIndicator(),
                AppSpacing.vGap16,
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('assistant-input'),
                        controller: _input,
                        textInputAction: TextInputAction.send,
                        onSubmitted: _send,
                        decoration: const InputDecoration(
                          hintText:
                              'Ask, or teach: "assign damaged pallet to Warehouse"',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    AppSpacing.hGap8,
                    FilledButton.icon(
                      key: const Key('assistant-send'),
                      onPressed: state.sending
                          ? null
                          : () => _send(_input.text),
                      icon: const Icon(AppIcons.check),
                      label: const Text('Send'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _bubble(BuildContext context, ChatMessage message) {
    final mine = message.fromOperator;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 640),
        margin: const EdgeInsets.symmetric(vertical: 4),
        child: SoftCard(
          padding: const EdgeInsets.all(AppSpacing.lg),
          color: mine ? AppColors.pillInactiveBg : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(message.text, style: AppTypography.bodyMedium),
              if (message.proposal != null && !message.proposalResolved) ...[
                AppSpacing.vGap16,
                Row(
                  children: [
                    FilledButton.icon(
                      key: Key('assistant-confirm-${message.proposal!.id}'),
                      onPressed: () =>
                          context.read<AssistantCubit>().confirm(message),
                      icon: const Icon(AppIcons.check),
                      label: const Text('Confirm'),
                    ),
                    AppSpacing.hGap8,
                    OutlinedButton(
                      onPressed: () =>
                          context.read<AssistantCubit>().reject(message),
                      child: const Text('Discard'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
