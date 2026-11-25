part of 'person_profile_page.dart';

/// Deployment locations and incident timeline sections of the profile page.
extension _PersonProfileSections on _PersonProfilePageState {
  Widget _buildDeploymentLocations() {
    return AppCard(
      padding: AppSpacing.p20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Surveillance Coverage & Presence Locations',
              style: AppTypography.titleSmall),
          AppSpacing.vGap12,
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Facilities Observed',
                        style: AppTypography.bodySmall
                            .copyWith(color: AppColors.textMuted)),
                    AppSpacing.vGap8,
                    Wrap(
                      spacing: 8,
                      children: _sitesSeen
                          .map((s) => Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: AppColors.canvas,
                                  borderRadius: AppSpacing.roundedFull,
                                  border:
                                      Border.all(color: AppColors.borderline),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.location_on_outlined,
                                        size: 12, color: AppColors.cobalt),
                                    AppSpacing.hGap4,
                                    Text(s,
                                        style: AppTypography.bodySmall
                                            .copyWith(fontSize: 11)),
                                  ],
                                ),
                              ))
                          .toList(),
                    ),
                  ],
                ),
              ),
              AppSpacing.hGap16,
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Associated Cameras',
                        style: AppTypography.bodySmall
                            .copyWith(color: AppColors.textMuted)),
                    AppSpacing.vGap8,
                    Wrap(
                      spacing: 8,
                      children: _camerasSeen
                          .map((c) => Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: AppColors.canvas,
                                  borderRadius: AppSpacing.roundedFull,
                                  border:
                                      Border.all(color: AppColors.borderline),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.videocam_outlined,
                                        size: 12, color: AppColors.emerald),
                                    AppSpacing.hGap4,
                                    Text(c,
                                        style: AppTypography.bodySmall
                                            .copyWith(fontSize: 11)),
                                  ],
                                ),
                              ))
                          .toList(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildIncidentTimelineSection() {
    final list = _incidents;

    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: AppSpacing.p16,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Historical Safety Incident Records',
                    style: AppTypography.titleSmall),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.canvas,
                    borderRadius: AppSpacing.roundedFull,
                    border: Border.all(color: AppColors.borderline),
                  ),
                  child: Text(
                    '${list.length} INCIDENTS RECORDED',
                    style: AppTypography.tabularMonoSmall
                        .copyWith(fontSize: 9.5, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: AppColors.borderline),
          if (list.isEmpty)
            Padding(
              padding: AppSpacing.p24,
              child: Center(
                child: Text(
                  'No recorded safety incidents for this individual.',
                  style: AppTypography.bodySmall
                      .copyWith(color: AppColors.textMuted),
                ),
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: list.length,
              separatorBuilder: (_, __) =>
                  Divider(height: 1, color: AppColors.borderline),
              itemBuilder: (context, index) {
                final inc = list[index];
                final type = ((inc['type'] as String?) ?? 'SAFETY_VIOLATION')
                    .replaceAll('_', ' ');
                final sev = (inc['severity'] as String?) ?? 'UNKNOWN';
                final status =
                    ((inc['status'] as String?) ?? 'NEW').toUpperCase();
                final isNew = status == 'NEW';
                final time = (inc['occurred_at'] as String?) ??
                    (inc['created_at'] as String?) ??
                    '';
                final camera = (inc['camera_name'] as String?) ??
                    (inc['camera'] as String?) ??
                    (inc['camera_id'] as String?) ??
                    'Floor Camera';
                final notes = (inc['notes'] as String?) ??
                    'Logged via edge surveillance node.';

                return Padding(
                  padding: AppSpacing.p16,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SeverityBadge(severity: sev),
                      AppSpacing.hGap16,
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(type, style: AppTypography.titleSmall),
                                // Status pill: Black pill for NEW, muted for acknowledged/resolved
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: isNew
                                        ? AppColors.pillActiveBg
                                        : AppColors.pillInactiveBg,
                                    borderRadius: AppSpacing.roundedFull,
                                    border: Border.all(
                                      color: isNew
                                          ? AppColors.pillActiveBg
                                          : AppColors.border,
                                    ),
                                  ),
                                  child: Text(
                                    status,
                                    style:
                                        AppTypography.tabularMonoSmall.copyWith(
                                      fontSize: 9.5,
                                      color: isNew
                                          ? AppColors.pillActiveFg
                                          : AppColors.pillInactiveFg,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            AppSpacing.vGap4,
                            Text('Camera: $camera · Time: $time',
                                style: AppTypography.tabularMonoSmall
                                    .copyWith(color: AppColors.textMuted)),
                            AppSpacing.vGap6,
                            Text(notes, style: AppTypography.bodySmall),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}
