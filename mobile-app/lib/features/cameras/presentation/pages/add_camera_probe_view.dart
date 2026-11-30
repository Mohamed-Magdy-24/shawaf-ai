part of 'add_camera_page.dart';

/// Read-only probe result views for the add-camera form.
extension _AddCameraProbeView on _AddCameraPageState {
  Widget _buildDiagnosticProbeSection() {
    return Container(
      padding: AppSpacing.p16,
      decoration: BoxDecoration(
        color: AppColors.canvas,
        borderRadius: AppSpacing.roundedSm,
        border: Border.all(color: AppColors.borderline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Connection test',
                        style: AppTypography.titleSmall),
                    Text(
                        'Checks the address, port, stream handshake and that frames decode.',
                        style: AppTypography.tabularMonoSmall
                            .copyWith(fontSize: 10, color: AppColors.muted)),
                  ],
                ),
              ),
              AppSpacing.hGap12,
              AppButton(
                label: _isProbing ? 'Testing...' : 'Test connection',
                isLoading: _isProbing,
                variant: ButtonVariant.outlined,
                onPressed: _isProbing ? null : _probeConnection,
              ),
            ],
          ),
          if (_probeResult != null) ...[
            AppSpacing.vGap16,
            _buildProbeStagesTable(_probeResult!),
          ],
        ],
      ),
    );
  }

  Widget _buildProbeStagesTable(Map<String, dynamic> result) {
    final stages = result['stages'] as Map<String, dynamic>? ?? {};
    final failedStage = result['failed_stage'];
    final timings = result['stage_latency_ms'] as Map<String, dynamic>? ?? {};
    final errorMsg = result['error_message'] ?? result['error'];
    final latency = result['probe_latency_ms'];
    final allPassed = [
      'dns_resolved',
      'tcp_connected',
      'rtsp_auth_ok',
      'stream_described',
      'frame_decoded'
    ].every((k) => stages[k] == true);

    final stageList = [
      {'key': 'dns_resolved', 'label': 'Stage 1: DNS Resolution'},
      {'key': 'tcp_connected', 'label': 'Stage 2: TCP port connection'},
      {'key': 'rtsp_auth_ok', 'label': 'Stage 3: RTSP Authentication'},
      {'key': 'stream_described', 'label': 'Stage 4: SDP Stream Description'},
      {'key': 'frame_decoded', 'label': 'Stage 5: First Video Frame Decoded'},
    ];
    final failedLabel = stageList.firstWhere(
      (s) => s['key'] == failedStage,
      orElse: () => {'label': failedStage?.toString() ?? ''},
    )['label'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
                'Probe Latency: ${latency == null ? 'Unknown' : '${latency}ms'}',
                style: AppTypography.tabularMonoSmall
                    .copyWith(color: AppColors.cobalt)),
            Text(
              allPassed
                  ? 'All stages verified'
                  : failedStage == null
                      ? 'Not verified'
                      : 'Failed at: $failedLabel',
              style: AppTypography.tabularMonoSmall.copyWith(
                color: allPassed ? AppColors.emerald : AppColors.crimson,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        AppSpacing.vGap8,
        ...stageList.map((s) {
          final isOk = stages[s['key']] == true;
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Icon(
                  isOk ? Icons.check_circle_outline : Icons.cancel_outlined,
                  size: 14,
                  color: isOk ? AppColors.emerald : AppColors.crimson,
                ),
                AppSpacing.hGap8,
                Expanded(
                    child: Text(
                        '${s['label']!}${timings[s['key']] == null ? '' : ' (${(timings[s['key']] as num).toStringAsFixed(1)}ms)'}',
                        style: AppTypography.tabularMonoSmall
                            .copyWith(fontSize: 11))),
              ],
            ),
          );
        }),
        if (result['stream_info'] is Map)
          Text(
              'Decoded: ${(result['stream_info'] as Map)['codec']} ${(result['stream_info'] as Map)['width']} x ${(result['stream_info'] as Map)['height']} | Transport: TCP',
              style: AppTypography.tabularMonoSmall),
        if (errorMsg != null && errorMsg.toString().isNotEmpty) ...[
          AppSpacing.vGap8,
          Text('Error: $errorMsg',
              style: AppTypography.tabularMonoSmall
                  .copyWith(color: AppColors.crimson, fontSize: 11)),
        ],
      ],
    );
  }
}
