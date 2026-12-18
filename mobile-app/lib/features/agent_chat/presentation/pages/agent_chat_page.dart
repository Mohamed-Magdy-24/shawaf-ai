import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../cubit/agent_chat_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../../sites/presentation/cubit/site_state.dart';

/// "Ask Shawaf" — where is anyone, violations, production, cameras.
/// English UI copy (app law); questions may be English or Arabic.
/// Tokens only: ink/panel/canvas/textSecondary/textMuted read correctly
/// in both themes (contrast measured in NOTES.md); violationMark is
/// reserved for open violations on live video and is NOT used here.
class AgentChatPage extends StatefulWidget {
  /// Opens a citation href (evidence/person/camera) in the host app.
  final void Function(String href)? onOpenCitation;
  const AgentChatPage({super.key, this.onOpenCitation});
  @override
  State<AgentChatPage> createState() => _AgentChatPageState();
}

class _AgentChatPageState extends State<AgentChatPage> {
  final _controller = TextEditingController();
  static const _chips = [
    'Where is …?', 'Violations today', 'Production today',
    'Camera status', 'Unknown persons today',
  ];

  @override
  void dispose() { _controller.dispose(); super.dispose(); }

  void _send([String? preset]) {
    final q = (preset ?? _controller.text).trim();
    if (q.isEmpty || q.endsWith('…?')) {
      _controller.text = 'Where is ';
      return;
    }
    _controller.clear();
    context.read<AgentChatCubit>().ask(q);
  }

  @override
  Widget build(BuildContext context) {
    final siteState = context.watch<SiteCubit>().state;
    if (siteState is SiteLoaded) {
      context.read<AgentChatCubit>().bindSite(siteState.selectedSite.id);
    }
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: Column(children: [
        Padding(
          padding: AppSpacing.p24,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text('Monitoring Agent', style: AppTypography.displayLarge),
          ),
        ),
        Wrap(spacing: AppSpacing.sm, children: [
          for (final c in _chips)
            ActionChip(
              label: Text(c, style: AppTypography.bodySmall),
              backgroundColor: AppColors.pillInactiveBg,
              labelStyle: TextStyle(color: AppColors.pillInactiveFg),
              onPressed: () => _send(c),
            ),
        ]),
        Expanded(child: BlocBuilder<AgentChatCubit, AgentChatState>(
          builder: (context, state) => state.turns.isEmpty
              ? Center(child: Text(
                  'Ask where someone is, or about violations, production, or cameras. '
                  'Answers cite the record they came from — and say "unknown" when there is no record.',
                  style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
                  textAlign: TextAlign.center))
              : ListView.builder(
                  padding: AppSpacing.p16,
                  itemCount: state.turns.length,
                  itemBuilder: (context, i) => _TurnView(
                      turn: state.turns[i], onOpenCitation: widget.onOpenCitation),
                ),
        )),
        Padding(
          padding: AppSpacing.p16,
          child: Row(children: [
            Expanded(child: TextField(
              controller: _controller,
              style: AppTypography.bodyMedium.copyWith(color: AppColors.ink),
              decoration: InputDecoration(
                hintText: 'Where is …? / فين …؟',
                hintStyle: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted),
                filled: true, fillColor: AppColors.panel,
                border: OutlineInputBorder(
                    borderRadius: AppSpacing.roundedLg,
                    borderSide: BorderSide(color: AppColors.borderline)),
              ),
              onSubmitted: (_) => _send(),
            )),
            IconButton(
              icon: Icon(AppIcons.search, color: AppColors.ink),
              tooltip: 'Ask',
              onPressed: _send,
            ),
          ]),
        ),
      ]),
    );
  }
}

class _TurnView extends StatelessWidget {
  final AgentTurn turn;
  final void Function(String href)? onOpenCitation;
  const _TurnView({required this.turn, this.onOpenCitation});

  @override
  Widget build(BuildContext context) {
    final a = turn.answer;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Align(
        alignment: Alignment.centerRight,
        child: Container(
          padding: AppSpacing.p12,
          decoration: BoxDecoration(
              color: AppColors.pillActiveBg, borderRadius: AppSpacing.roundedLg),
          child: Text(turn.question,
              style: AppTypography.bodyMedium.copyWith(color: AppColors.pillActiveFg)),
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
      Container(
        padding: AppSpacing.p12,
        decoration: BoxDecoration(
            color: AppColors.panel, borderRadius: AppSpacing.roundedLg,
            border: Border.all(color: AppColors.borderline)),
        child: turn.pending
            ? Text('Checking the records…',
                style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary))
            : Text(turn.error ?? a!.answer,
                style: AppTypography.bodyMedium.copyWith(color: AppColors.ink)),
      ),
      if (a != null && a.citations.isNotEmpty) ...[
        const SizedBox(height: AppSpacing.xs),
        for (final c in a.citations)
          ListTile(
            dense: true,
            leading: Icon(AppIcons.search, color: AppColors.textSecondary),
            title: Text(c.label,
                style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary)),
            subtitle: c.at == null ? null : Text(c.at!.toLocal().toString(),
                style: AppTypography.metadata.copyWith(color: AppColors.textMuted)),
            onTap: c.href.isEmpty ? null : () => onOpenCitation?.call(c.href),
          ),
      ],
      const SizedBox(height: AppSpacing.lg),
    ]);
  }
}
