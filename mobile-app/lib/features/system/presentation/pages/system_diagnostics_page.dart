import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/sparkline_widget.dart';
import '../../../overview/presentation/widgets/kpi_card_widget.dart';

/// System Diagnostics & Service Topology Page: Light B2B SaaS Planner design language.
/// - 4-card KPI strip with first card dark inverted (#1C1D1F) with sparkline.
/// - One dark charcoal filled card: "Next audit check / Primary Edge Daemon Health".
/// - Service tiles with pill badges (black pills for active services, muted gray for standby).
class SystemDiagnosticsPage extends StatelessWidget {
  const SystemDiagnosticsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SingleChildScrollView(
        padding: AppSpacing.p20,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(context),
            AppSpacing.vGap20,
            _buildKpiStrip(context),
            AppSpacing.vGap20,
            _buildNextAuditCard(context),
            AppSpacing.vGap20,
            _buildServicesBento(context),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text('System Diagnostics & Service Topology', style: AppTypography.titleLarge),
                  AppSpacing.hGap8,
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: const BoxDecoration(
                      color: AppColors.pillActiveBg,
                      borderRadius: AppSpacing.roundedFull,
                    ),
                    child: Text(
                      '5 SERVICES ONLINE',
                      style: AppTypography.tabularMonoSmall.copyWith(
                        color: AppColors.pillActiveFg,
                        fontWeight: FontWeight.bold,
                        fontSize: 9.5,
                      ),
                    ),
                  ),
                ],
              ),
              AppSpacing.vGap4,
              const Text(
                'Real-time edge daemon service health, container processes, memory RSS growth, and connection latencies.',
                style: AppTypography.bodySmall,
              ),
            ],
          ),
        ),
        Row(
          children: [
            AppButton(
              label: 'SECURITY AUDIT',
              variant: ButtonVariant.outlined,
              icon: Icons.shield_outlined,
              onPressed: () => context.go('/security'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildKpiStrip(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth > 800;
        return GridView.count(
          crossAxisCount: isWide ? 4 : 2,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          childAspectRatio: isWide ? 2.4 : 1.7,
          children: const [
            // Card 1: Inverted dark charcoal card (#1C1D1F) with sparkline
            KpiCardWidget(
              title: 'Edge Daemon Latency',
              value: '3.6 ms',
              subtitle: 'TARGET <=10ms (p95)',
              subtitleColor: Color(0xFF34D399),
              isDark: true,
              sparkline: MiniSparkline(
                data: [3.8, 3.6, 3.7, 3.5, 3.6, 3.6, 3.5, 3.6],
                lineColor: Color(0xFF34D399),
              ),
            ),
            // Card 2: Pale card
            KpiCardWidget(
              title: 'Container Health',
              value: '5 / 5',
              subtitle: '100% OPERATIONAL',
              subtitleColor: AppColors.emerald,
            ),
            // Card 3: Pale card
            KpiCardWidget(
              title: 'Memory RSS Footprint',
              value: '86.0 MB',
              subtitle: '+5.99% (LIMIT <10%)',
              subtitleColor: AppColors.emerald,
            ),
            // Card 4: Pale card
            KpiCardWidget(
              title: 'RLS Security Vectors',
              value: '8 / 8',
              subtitle: 'ZERO DATA LEAKS',
              subtitleColor: AppColors.emerald,
            ),
          ],
        );
      },
    );
  }

  Widget _buildNextAuditCard(BuildContext context) {
    return AppCard(
      isDark: true,
      padding: AppSpacing.p20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: const BoxDecoration(
                      color: Color(0xFF2563EB),
                      borderRadius: AppSpacing.roundedFull,
                    ),
                    child: Text(
                      'PRIMARY SERVICE DAEMON',
                      style: AppTypography.tabularMonoSmall.copyWith(
                        color: Colors.white,
                        fontSize: 9.5,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                  AppSpacing.hGap8,
                  Text(
                    'Go Edge Daemon (edged) · Port 8080',
                    style: AppTypography.tabularMonoSmall.copyWith(
                      color: AppColors.textOnDarkMuted,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF27272A),
                  borderRadius: AppSpacing.roundedXs,
                  border: Border.all(color: const Color(0xFF3F3F46)),
                ),
                child: Text(
                  'HEALTHY 100%',
                  style: AppTypography.tabularMonoSmall.copyWith(
                    color: const Color(0xFF34D399),
                    fontWeight: FontWeight.bold,
                    fontSize: 9.5,
                  ),
                ),
              ),
            ],
          ),
          AppSpacing.vGap12,
          Text(
            'Core Daemon Watchdog & Microservice Ingest Pipeline',
            style: AppTypography.titleLarge.copyWith(
              color: AppColors.textOnDark,
              fontWeight: FontWeight.bold,
            ),
          ),
          AppSpacing.vGap6,
          Text(
            'High-concurrency Go runtime routing REST, WebSocket telemetry, and gRPC event streaming. PostgreSQL 16 connection pool verified with NOBYPASSRLS. go2rtc video bridge active with zero raw video leaks.',
            style: AppTypography.bodySmall.copyWith(
              color: const Color(0xFFD4D4D8),
              height: 1.4,
            ),
          ),
          AppSpacing.vGap16,
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                icon: const Icon(Icons.refresh, size: 16, color: Color(0xFF1C1D1F)),
                label: const Text('TRIGGER SYSTEM DIAGNOSTIC SNAPSHOT'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: const Color(0xFF1C1D1F),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  textStyle: AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.bold,
                    fontSize: 11.5,
                  ),
                  shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                  elevation: 0,
                ),
                onPressed: () {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Harness diagnostic snapshot executed: all 5 microservices verified healthy.'),
                      backgroundColor: AppColors.primary,
                    ),
                  );
                },
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.shield_outlined, size: 16, color: Colors.white),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Color(0xFF3F3F46)),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  textStyle: AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.bold,
                    fontSize: 11.5,
                  ),
                  shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                ),
                onPressed: () => context.go('/security'),
                label: const Text('SECURITY AUDIT CONTROLS'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildServicesBento(BuildContext context) {
    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          _buildServiceTile('Go Edge Daemon (edged)', 'Port 8080 · REST / WebSocket / gRPC', 'HEALTHY (3.6ms)', AppColors.emerald, true),
          const Divider(height: 1, color: AppColors.borderline),
          _buildServiceTile('PostgreSQL 16 (surv_postgres)', 'Port 5432 · FORCE RLS Active', 'CONNECTED · Site Isolated', AppColors.emerald, true),
          const Divider(height: 1, color: AppColors.borderline),
          _buildServiceTile('go2rtc Video Gateway (surv_go2rtc)', 'Port 1984 / 8554 · Internal RTSP Proxy', 'ACTIVE · Zero Leaks', AppColors.emerald, true),
          const Divider(height: 1, color: AppColors.borderline),
          _buildServiceTile('Python AI Worker (surv_ai_worker)', 'Inference Engine · YOLOv8 + ONNX', 'RUNNING · 15.0 FPS', AppColors.emerald, true),
          const Divider(height: 1, color: AppColors.borderline),
          _buildServiceTile('MediaMTX RTSP Simulator (surv_mediamtx)', 'Port 8554 · Synthetic RTSP Feeds', 'BROADCASTING', AppColors.emerald, true),
        ],
      ),
    );
  }

  Widget _buildServiceTile(String name, String details, String status, Color statusColor, bool isActive) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
              ),
              AppSpacing.hGap12,
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: AppTypography.titleSmall),
                  Text(details, style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.muted, fontSize: 11)),
                ],
              ),
            ],
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: isActive ? AppColors.pillActiveBg : AppColors.pillInactiveBg,
              borderRadius: AppSpacing.roundedFull,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
                ),
                AppSpacing.hGap6,
                Text(
                  status,
                  style: TextStyle(
                    color: isActive ? AppColors.pillActiveFg : AppColors.pillInactiveFg,
                    fontSize: 9.5,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'JetBrains Mono',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
