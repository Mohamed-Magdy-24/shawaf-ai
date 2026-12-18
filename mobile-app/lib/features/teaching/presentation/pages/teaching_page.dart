import 'package:file_picker/file_picker.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/network/media_api.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../../sites/presentation/cubit/site_state.dart';
import '../../domain/entities/teaching.dart';
import '../cubit/teaching_cubit.dart';

/// Teach Shawaf anything: define a class in your own words, upload example
/// photos, assign each example to train or gold, assign the class to zones
/// or cameras with an action, and request a governed retrain when the
/// readiness counts say there is enough evidence.
class TeachingPage extends StatefulWidget {
  const TeachingPage({super.key});

  @override
  State<TeachingPage> createState() => _TeachingPageState();
}

class _TeachingPageState extends State<TeachingPage> {
  String? _loadedFor;
  String? _expandedClassId;

  @override
  Widget build(BuildContext context) {
    return BlocListener<SiteCubit, SiteState>(
      listener: (context, siteState) {
        if (siteState is SiteLoaded &&
            _loadedFor != siteState.selectedSite.id) {
          _loadedFor = siteState.selectedSite.id;
          context.read<TeachingCubit>().load(siteState.selectedSite.id);
        }
      },
      child: BlocConsumer<TeachingCubit, TeachingState>(
        listenWhen: (a, b) => b.notice != null && b.notice != a.notice,
        listener: (context, state) {
          if (state.notice != null) {
            AppToast.show(context, state.notice!, icon: AppIcons.success);
          }
        },
        builder: (context, state) {
          final siteState = context.watch<SiteCubit>().state;
          if (siteState is SiteLoaded &&
              _loadedFor != siteState.selectedSite.id) {
            _loadedFor = siteState.selectedSite.id;
            WidgetsBinding.instance.addPostFrameCallback(
              (_) =>
                  context.read<TeachingCubit>().load(siteState.selectedSite.id),
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Teach Shawaf',
                      style: AppTypography.displayLarge.copyWith(fontSize: 34),
                    ),
                  ),
                  FilledButton.icon(
                    key: const Key('teaching-new-class'),
                    onPressed: () => _classDialog(context),
                    icon: const Icon(AppIcons.add),
                    label: const Text('New class'),
                  ),
                  AppSpacing.hGap8,
                  OutlinedButton.icon(
                    key: const Key('teaching-retrain'),
                    onPressed: state.loading
                        ? null
                        : () => context.read<TeachingCubit>().requestRetrain(),
                    icon: const Icon(AppIcons.modelLearning),
                    label: const Text('Request retrain'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Define anything — a damaged pallet, a new carton, a forbidden state — '
                'add example photos, assign them to train or gold, then assign the class '
                'to a zone or camera. Gold examples only judge the model; they never train it. '
                'A candidate still has to pass the gold gate before it replaces production.',
                style: AppTypography.bodyMedium.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              AppSpacing.vGap16,
              if (state.error != null)
                SoftCard(
                  padding: const EdgeInsets.all(AppSpacing.xl),
                  child: Text(
                    state.error!,
                    key: const Key('teaching-error'),
                    style: AppTypography.bodyMedium.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                )
              else if (state.loading && state.classes.isEmpty)
                const LinearProgressIndicator()
              else if (state.classes.isEmpty)
                SoftCard(
                  padding: const EdgeInsets.all(AppSpacing.xl),
                  child: Text(
                    'No taught classes yet. Create the first one, or ask the assistant: '
                    '"teach a class called damaged pallet".',
                    style: AppTypography.bodyMedium.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              for (final cls in state.classes) ...[
                _classCard(context, state, cls),
                AppSpacing.vGap16,
              ],
              if (state.classes.isNotEmpty) _assignmentsCard(context, state),
            ],
          );
        },
      ),
    );
  }

  Widget _classCard(
    BuildContext context,
    TeachingState state,
    TeachingClass cls,
  ) {
    final r = state.readiness[cls.id];
    final expanded = _expandedClassId == cls.id;
    final examples = state.examples[cls.id] ?? const <TeachingExample>[];
    return SoftCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(cls.displayName, style: AppTypography.titleLarge),
              ),
              _pill(cls.kind),
              AppSpacing.hGap8,
              _pill(cls.status),
              if (cls.safety) ...[AppSpacing.hGap8, _pill('safety')],
              IconButton(
                tooltip: 'Edit class',
                icon: const Icon(AppIcons.edit),
                onPressed: () => _classDialog(context, existing: cls),
              ),
              IconButton(
                tooltip: expanded ? 'Hide examples' : 'Examples and assignment',
                icon: Icon(expanded ? AppIcons.close : AppIcons.add),
                onPressed: () {
                  setState(() => _expandedClassId = expanded ? null : cls.id);
                  if (!expanded) {
                    context.read<TeachingCubit>().loadExamples(cls.id);
                  }
                },
              ),
            ],
          ),
          Text(
            'slug: ${cls.slug}',
            style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
          ),
          if (cls.definition.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(cls.definition, style: AppTypography.bodyMedium),
          ],
          if (cls.countsWhen.isNotEmpty)
            Text(
              'Counts when: ${cls.countsWhen}',
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          if (cls.doesNotCount.isNotEmpty)
            Text(
              'Does not count: ${cls.doesNotCount}',
              style: AppTypography.bodySmall.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          const SizedBox(height: 10),
          Text(
            r == null
                ? 'Readiness unavailable.'
                : '${r.approvedTrain} approved train · ${r.approvedGold} gold · '
                      '${r.pending} pending'
                      '${r.ready ? ' · ready for retrain' : ' · needs ${r.trainNeeded} more train, ${r.goldNeeded} more gold'}',
            key: Key('teaching-readiness-${cls.slug}'),
            style: AppTypography.bodyMedium,
          ),
          if (expanded) ...[
            AppSpacing.vGap16,
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: Key('teaching-upload-${cls.slug}'),
                  onPressed: () => _upload(context, cls),
                  icon: const Icon(AppIcons.uploadFile),
                  label: const Text('Add example photos'),
                ),
                OutlinedButton(
                  onPressed: examples.isEmpty
                      ? null
                      : () => context.read<TeachingCubit>().bulkAssign(
                          cls.id,
                          'train',
                          'approved',
                        ),
                  child: const Text('Approve all as train'),
                ),
                OutlinedButton(
                  onPressed: examples.isEmpty
                      ? null
                      : () => context.read<TeachingCubit>().bulkAssign(
                          cls.id,
                          'gold',
                          'approved',
                        ),
                  child: const Text('Approve all as gold'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (examples.isEmpty)
              Text(
                'No examples yet. Upload clear photos of exactly this thing, '
                'from the angles your cameras see.',
                style: AppTypography.bodySmall.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            for (final ex in examples)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${ex.source} · ${ex.boxCount} box(es)${ex.note.isEmpty ? '' : ' · ${ex.note}'}',
                        style: AppTypography.bodySmall,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    _choice(
                      value: ex.split,
                      options: const ['unassigned', 'train', 'gold'],
                      onChanged: (v) => context
                          .read<TeachingCubit>()
                          .assignExample(cls.id, ex, v, ex.status),
                    ),
                    AppSpacing.hGap8,
                    _choice(
                      value: ex.status,
                      options: const ['pending', 'approved', 'rejected'],
                      onChanged: (v) => context
                          .read<TeachingCubit>()
                          .assignExample(cls.id, ex, ex.split, v),
                    ),
                    IconButton(
                      tooltip: 'Delete example',
                      icon: const Icon(AppIcons.delete),
                      onPressed: () => context
                          .read<TeachingCubit>()
                          .deleteExample(cls.id, ex.id),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _assignmentsCard(BuildContext context, TeachingState state) {
    String className(String id) => state.classes
        .firstWhere(
          (c) => c.id == id,
          orElse: () => const TeachingClass(
            id: '',
            slug: '',
            displayName: 'Unknown class',
          ),
        )
        .displayName;
    String targetName(ClassAssignment a) {
      if (a.targetKind == 'site') return 'whole site';
      if (a.targetKind == 'zone') {
        for (final z in state.zones) {
          if (z.id == a.targetId) return 'zone ${z.name}';
        }
        return 'zone ${a.targetId}';
      }
      return 'camera ${a.targetId}';
    }

    return SoftCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Assignments', style: AppTypography.titleLarge),
              ),
              FilledButton.icon(
                key: const Key('teaching-new-assignment'),
                onPressed: () => _assignmentDialog(context, state),
                icon: const Icon(AppIcons.add),
                label: const Text('Assign class'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Where each taught class applies, and what happens when it is seen.',
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
          if (state.assignments.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                'Nothing assigned yet.',
                style: AppTypography.bodyMedium.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          for (final a in state.assignments)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${className(a.classId)} → ${targetName(a)} · ${a.action}'
                      '${a.action == 'violation' ? ' (${a.severity})' : ''}'
                      '${a.enabled ? '' : ' · disabled'}',
                      style: AppTypography.bodyMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Delete assignment',
                    icon: const Icon(AppIcons.delete),
                    onPressed: () =>
                        context.read<TeachingCubit>().deleteAssignment(a.id),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _pill(String label) => Container(
    padding: AppSpacing.badgePadding,
    decoration: BoxDecoration(
      color: AppColors.pillInactiveBg,
      borderRadius: AppRadius.pillAll,
    ),
    child: Text(
      label,
      style: AppTypography.bodySmall.copyWith(color: AppColors.pillInactiveFg),
    ),
  );

  Widget _choice({
    required String value,
    required List<String> options,
    required ValueChanged<String> onChanged,
  }) => DropdownButton<String>(
    value: options.contains(value) ? value : options.first,
    items: [
      for (final o in options) DropdownMenuItem(value: o, child: Text(o)),
    ],
    onChanged: (v) {
      if (v != null) onChanged(v);
    },
  );

  Future<void> _upload(BuildContext context, TeachingClass cls) async {
    final picked = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.image,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty || !context.mounted) return;
    final files = [
      for (final f in picked.files)
        if (f.bytes != null) UploadFile(f.name, f.bytes!),
    ];
    if (files.isEmpty) return;
    await context.read<TeachingCubit>().uploadExamples(
      cls.id,
      files,
      'unassigned',
    );
  }

  Future<void> _classDialog(
    BuildContext context, {
    TeachingClass? existing,
  }) async {
    final name = TextEditingController(text: existing?.displayName ?? '');
    final slug = TextEditingController(text: existing?.slug ?? '');
    final definition = TextEditingController(text: existing?.definition ?? '');
    final counts = TextEditingController(text: existing?.countsWhen ?? '');
    final doesNot = TextEditingController(text: existing?.doesNotCount ?? '');
    final synonyms = TextEditingController(
      text: existing?.synonyms.join(', ') ?? '',
    );
    var kind = existing?.kind ?? 'object';
    var status = existing?.status ?? 'draft';
    var safety = existing?.safety ?? false;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(existing == null ? 'Teach a new class' : 'Edit class'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(
                    labelText: 'Name (what you call it)',
                  ),
                ),
                TextField(
                  controller: slug,
                  decoration: const InputDecoration(
                    labelText:
                        'Slug (machine name; required if name is Arabic)',
                  ),
                ),
                TextField(
                  controller: definition,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Definition — what exactly is it?',
                  ),
                ),
                TextField(
                  controller: counts,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'Counts when'),
                ),
                TextField(
                  controller: doesNot,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Does not count',
                  ),
                ),
                TextField(
                  controller: synonyms,
                  decoration: const InputDecoration(
                    labelText:
                        'Other names chat should understand (comma separated)',
                  ),
                ),
                Row(
                  children: [
                    const Text('Kind'),
                    AppSpacing.hGap8,
                    _choice(
                      value: kind,
                      options: const ['object', 'violation', 'count'],
                      onChanged: (v) => setLocal(() => kind = v),
                    ),
                    AppSpacing.hGap8,
                    const Text('Status'),
                    AppSpacing.hGap8,
                    _choice(
                      value: status,
                      options: const ['draft', 'active', 'archived'],
                      onChanged: (v) => setLocal(() => status = v),
                    ),
                  ],
                ),
                SwitchListTile(
                  title: const Text('Safety class (must pass the gold gate)'),
                  value: safety,
                  onChanged: (v) => setLocal(() => safety = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (saved != true || !context.mounted || name.text.trim().isEmpty) return;
    await context.read<TeachingCubit>().saveClass(
      TeachingClass(
        id: existing?.id ?? '',
        slug: slug.text.trim(),
        displayName: name.text.trim(),
        kind: kind,
        definition: definition.text.trim(),
        countsWhen: counts.text.trim(),
        doesNotCount: doesNot.text.trim(),
        synonyms: [
          for (final s in synonyms.text.split(','))
            if (s.trim().isNotEmpty) s.trim(),
        ],
        safety: safety,
        status: status,
      ),
    );
  }

  Future<void> _assignmentDialog(
    BuildContext context,
    TeachingState state,
  ) async {
    var classId = state.classes.first.id;
    var targetKind = state.zones.isEmpty ? 'site' : 'zone';
    var targetId = state.zones.isEmpty ? '' : state.zones.first.id;
    var action = 'watch';
    var severity = 'routine';
    final camera = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Assign class'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButton<String>(
                isExpanded: true,
                value: classId,
                items: [
                  for (final c in state.classes)
                    DropdownMenuItem(value: c.id, child: Text(c.displayName)),
                ],
                onChanged: (v) => setLocal(() => classId = v ?? classId),
              ),
              Row(
                children: [
                  _choice(
                    value: targetKind,
                    options: const ['zone', 'camera', 'site'],
                    onChanged: (v) => setLocal(() => targetKind = v),
                  ),
                  AppSpacing.hGap8,
                  _choice(
                    value: action,
                    options: const ['watch', 'count', 'violation', 'ignore'],
                    onChanged: (v) => setLocal(() => action = v),
                  ),
                ],
              ),
              if (targetKind == 'zone' && state.zones.isNotEmpty)
                DropdownButton<String>(
                  isExpanded: true,
                  value: state.zones.any((z) => z.id == targetId)
                      ? targetId
                      : state.zones.first.id,
                  items: [
                    for (final z in state.zones)
                      DropdownMenuItem(value: z.id, child: Text(z.name)),
                  ],
                  onChanged: (v) => setLocal(() => targetId = v ?? targetId),
                ),
              if (targetKind == 'camera')
                TextField(
                  controller: camera,
                  decoration: const InputDecoration(labelText: 'Camera id'),
                ),
              if (action == 'violation')
                Row(
                  children: [
                    const Text('Severity'),
                    AppSpacing.hGap8,
                    _choice(
                      value: severity,
                      options: const ['routine', 'elevated', 'critical'],
                      onChanged: (v) => setLocal(() => severity = v),
                    ),
                  ],
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Assign'),
            ),
          ],
        ),
      ),
    );
    if (saved != true || !context.mounted) return;
    await context.read<TeachingCubit>().putAssignment(
      ClassAssignment(
        id: '',
        classId: classId,
        targetKind: targetKind,
        targetId: targetKind == 'camera' ? camera.text.trim() : targetId,
        action: action,
        severity: severity,
      ),
    );
  }
}
