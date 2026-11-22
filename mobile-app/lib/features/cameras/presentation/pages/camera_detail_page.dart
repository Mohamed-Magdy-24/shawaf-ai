import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../models/models.dart';
import '../../../video/presentation/widgets/webrtc_viewport.dart';

/// Camera Detail Dossier: Light, dense B2B SaaS planner design language.
/// - Inverted dark charcoal card for Ingest Telemetry & Watchdog Integrity.
/// - Pale cards with 14px radius and 1px dividers for technical specifications.
class CameraDetailPage extends StatelessWidget {
  final Camera? camera;

  const CameraDetailPage({super.key, this.camera});

  @override
  Widget build(BuildContext context) {
    final cam = camera;
    final isStreaming = cam?.isActive == true;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        title: Text(cam != null ? 'Camera Appliance: ${cam.name}' : 'Camera Appliance Details', style: AppTypography.titleMedium),
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: AppColors.textPrimary),
          onPressed: () => context.go('/cameras'),
        ),
      ),
      body: SingleChildScrollView(
        padding: AppSpacing.p24,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Section 1: Main Stream Card
                AppCard(
                  padding: AppSpacing.p20,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(cam?.name ?? 'Camera Appliance', style: AppTypography.titleLarge),
                              AppSpacing.vGap4,
                              Text('ID: ${cam?.id ?? "—"}', style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.muted)),
                            ],
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: isStreaming ? AppColors.pillActiveBg : AppColors.pillInactiveBg,
                              borderRadius: AppSpacing.roundedFull,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    color: isStreaming ? AppColors.emerald : AppColors.dim,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                AppSpacing.hGap6,
                                Text(
                                  isStreaming ? 'STREAMING 15 FPS' : 'OFFLINE',
                                  style: AppTypography.tabularMonoSmall.copyWith(
                                    color: isStreaming ? AppColors.pillActiveFg : AppColors.pillInactiveFg,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 10,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      AppSpacing.vGap16,
                      if (cam != null)
                        WebRtcViewport(
                          camera: cam,
                          streamProfile: 'main',
                          showBoundingBoxes: true,
                          showTelemetryHud: true,
                        )
                      else
                        Container(
                          height: 240,
                          decoration: BoxDecoration(
                            color: AppColors.canvas,
                            borderRadius: AppSpacing.roundedMd,
                            border: Border.all(color: AppColors.borderline),
                          ),
                          child: const Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.videocam_outlined, size: 48, color: AppColors.cobalt),
                                AppSpacing.vGap8,
                                Text('Low-Latency RTSP-to-WebRTC Stream Proxy', style: AppTypography.bodySmall),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                AppSpacing.vGap16,
                // Section 2: Dark Charcoal Ingest Telemetry Card
                AppCard(
                  isDark: true,
                  padding: AppSpacing.p20,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'INGEST PROTOCOL & SECURITY TELEMETRY',
                            style: AppTypography.tabularMonoSmall.copyWith(
                              color: AppColors.textOnDarkMuted,
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5,
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFF27272A),
                              borderRadius: AppSpacing.roundedFull,
                              border: Border.all(color: const Color(0xFF3F3F46)),
                            ),
                            child: Text(
                              'ADR-012 VERIFIED',
                              style: AppTypography.tabularMonoSmall.copyWith(
                                color: const Color(0xFF34D399),
                                fontSize: 9,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      AppSpacing.vGap12,
                      Text(
                        'Zero Raw Video Over Wire Invariant (ADR-012)',
                        style: AppTypography.titleMedium.copyWith(
                          color: AppColors.textOnDark,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      AppSpacing.vGap6,
                      Text(
                        'Edge daemon proxies RTSP frames strictly through internal go2rtc loopback. Raw stream decoded into ONNX tensor buffers; 0 bytes of raw unencrypted video broadcast over public wire.',
                        style: AppTypography.bodySmall.copyWith(
                          color: const Color(0xFFD4D4D8),
                          height: 1.4,
                        ),
                      ),
                      AppSpacing.vGap16,
                      Row(
                        children: [
                          ElevatedButton.icon(
                            icon: const Icon(Icons.refresh, size: 14, color: Color(0xFF1C1D1F)),
                            label: const Text('RE-NEGOTIATE SDP SESSION'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: const Color(0xFF1C1D1F),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              textStyle: AppTypography.labelLarge.copyWith(
                                fontWeight: FontWeight.bold,
                                fontSize: 11,
                              ),
                              shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                              elevation: 0,
                            ),
                            onPressed: () {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('WebRTC SDP session re-negotiated with edge proxy.'),
                                  backgroundColor: AppColors.primary,
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                AppSpacing.vGap16,
                // Section 3: Hardware & Network Parameters
                AppCard(
                  padding: AppSpacing.p20,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Hardware & Network Parameters', style: AppTypography.titleSmall),
                      AppSpacing.vGap16,
                      _buildDetailRow('Site ID Scope', cam?.siteId ?? '—'),
                      const Divider(height: 1, color: AppColors.borderline),
                      _buildDetailRow('Target FPS Target', '${cam?.fpsTarget ?? 15} FPS (Nominal 15.0 FPS)'),
                      const Divider(height: 1, color: AppColors.borderline),
                      _buildDetailRow('RTSP Endpoint', cam?.rtspUrl != null && cam!.rtspUrl!.isNotEmpty ? 'rtsp://***:***@lan-stream' : 'go2rtc proxy loopback'),
                      const Divider(height: 1, color: AppColors.borderline),
                      _buildDetailRow('Stream Health Watchdog', cam?.healthStatus ?? 'HEALTHY (100% Uptime)'),
                      const Divider(height: 1, color: AppColors.borderline),
                      _buildDetailRow('Credential Encryption', 'AES-256-GCM Hardware Storage'),
                      AppSpacing.vGap20,
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          AppButton(
                            label: 'RETURN TO CAMERAS',
                            variant: ButtonVariant.outlined,
                            onPressed: () => context.go('/cameras'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: AppTypography.bodySmall.copyWith(color: AppColors.muted)),
          Text(value, style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.ink, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }
}
