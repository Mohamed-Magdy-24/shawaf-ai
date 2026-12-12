import 'dart:ui' show PlatformDispatcher;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'app.dart';
import 'core/ui/load_gate.dart';
import 'core/config/server_settings.dart';
import 'core/network/trust/local_ca.dart';
import 'core/di/service_locator.dart';
import 'features/auth/domain/repositories/auth_repository.dart';
import 'features/auth/presentation/cubit/auth_cubit.dart';
import 'features/sites/domain/repositories/site_repository.dart';
import 'features/sites/presentation/cubit/site_cubit.dart';
import 'features/sites/presentation/cubit/site_memory_prefs.dart';
import 'features/alerts/presentation/cubit/alert_inbox_cubit.dart';
import 'features/cameras/domain/repositories/camera_repository.dart';
import 'features/alerts/domain/repositories/alert_repository.dart';
import 'features/employees/domain/repositories/employee_repository.dart';
import 'features/cameras/presentation/cubit/camera_stream_cubit.dart';
import 'features/cameras/presentation/cubit/camera_management_cubit.dart';
import 'features/employees/presentation/cubit/employee_cubit.dart';
import 'features/overview/domain/repositories/overview_repository.dart';
import 'features/overview/presentation/cubit/overview_cubit.dart';
import 'features/persons/domain/repositories/person_repository.dart';
import 'features/persons/presentation/cubit/persons_cubit.dart';
import 'features/persons/presentation/cubit/person_reports_cubit.dart';
import 'features/persons/domain/repositories/person_role_repository.dart';
import 'features/persons/presentation/cubit/roles_cubit.dart';
import 'features/persons/presentation/cubit/role_matrix_cubit.dart';
import 'features/persons/domain/repositories/unknown_alert_repository.dart';
import 'features/persons/presentation/cubit/unknown_alerts_cubit.dart';
import 'features/operations/domain/repositories/operations_repository.dart';
import 'features/operations/presentation/cubit/operations_cubit.dart';
import 'features/timeline/domain/repositories/timeline_repository.dart';
import 'features/timeline/presentation/cubit/timeline_cubit.dart';
import 'features/security/domain/repositories/security_repository.dart';
import 'features/security/presentation/cubit/security_cubit.dart';
import 'features/learning/domain/repositories/learning_repository.dart';
import 'features/learning/presentation/cubit/learning_cubit.dart';
import 'features/production/domain/repositories/production_repository.dart';
import 'features/production/presentation/cubit/production_cubit.dart';
import 'features/zones/domain/repositories/zones_repository.dart';
import 'features/zones/presentation/cubit/zones_cubit.dart';
import 'features/zones/presentation/cubit/camera_calibration_cubit.dart';
import 'features/video/domain/repositories/video_repository.dart';
import 'features/video/presentation/cubit/video_cubit.dart';
import 'features/infrastructure/domain/repositories/infrastructure_repository.dart';
import 'features/infrastructure/presentation/cubit/infrastructure_sites_cubit.dart';
import 'features/infrastructure/presentation/cubit/infrastructure_zones_cubit.dart';
import 'features/infrastructure/presentation/cubit/infrastructure_nvrs_cubit.dart';
import 'features/system/domain/repositories/audit_repository.dart';
import 'features/system/domain/repositories/diagnostics_repository.dart';
import 'features/system/domain/repositories/settings_repository.dart';
import 'features/system/presentation/cubit/accounts_cubit.dart';
import 'features/system/presentation/cubit/audit_cubit.dart';
import 'features/system/presentation/cubit/diagnostics_cubit.dart';
import 'cubits/connectivity_cubit.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // A failure inside one widget (for example a camera player) shows a quiet grey box there
  // instead of blanking the whole app. Uncaught async errors are logged, not fatal.
  ErrorWidget.builder = (details) => Container(
        color: const Color(0xFFE6E6E6),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(12),
        child: const Text('This part could not be shown. Refresh the page or try again.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Color(0xFF555555), fontSize: 12, decoration: TextDecoration.none)),
      );
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('Uncaught error: $error');
    return true;
  };
  await installLocalCaTrust();
  await ServerSettings.load(caPinned: localCaFingerprint != null);
  setupServiceLocator();
  runApp(const ShawafAiApp());
}

class ShawafAiApp extends StatefulWidget {
  final Widget? homeOverride;

  const ShawafAiApp({
    super.key,
    this.homeOverride,
  });

  @override
  State<ShawafAiApp> createState() => _ShawafAiAppState();
}

class _ShawafAiAppState extends State<ShawafAiApp> {
  late final AuthCubit _auth;

  /// Completes when a remembered session has been restored or ruled out, so no screen is built before that.
  late final Future<void> _session;

  @override
  void initState() {
    super.initState();
    setupServiceLocator();
    _auth = AuthCubit(repository: sl<IAuthRepository>());
    _session = _auth.restore();
  }


  @override
  void dispose() {
    _auth.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocProvider(
      providers: [
        BlocProvider<AuthCubit>.value(value: _auth),
        BlocProvider<SiteCubit>(
            create: (_) =>
                SiteCubit(repository: sl<ISiteRepository>(), memory: PrefsSiteMemory())
                  ..loadSites()),
        BlocProvider<AlertInboxCubit>(
            create: (_) =>
                AlertInboxCubit(repository: sl<IAlertRepository>())),
        BlocProvider<CameraStreamCubit>(
            create: (_) =>
                CameraStreamCubit(repository: sl<ICameraRepository>())),
        BlocProvider<CameraManagementCubit>(
            create: (_) => CameraManagementCubit(repository: sl<ICameraRepository>())),
        BlocProvider<EmployeeCubit>(
            create: (_) =>
                EmployeeCubit(repository: sl<IEmployeeRepository>())),
        BlocProvider<OverviewCubit>(
            create: (_) => OverviewCubit(repository: sl<IOverviewRepository>())),
        BlocProvider<PersonsCubit>(
            create: (_) => PersonsCubit(repository: sl<IPersonRepository>())),
        BlocProvider<PersonReportsCubit>(
            create: (_) => PersonReportsCubit(repository: sl<IPersonRepository>())),
        BlocProvider<RolesCubit>(
            create: (_) => RolesCubit(repository: sl<IPersonRoleRepository>())),
        BlocProvider<RoleMatrixCubit>(
            create: (_) => RoleMatrixCubit(
                repository: sl<IPersonRoleRepository>(),
                zonesRepository: sl<IZonesRepository>())),
        BlocProvider<UnknownAlertsCubit>(
            create: (_) => UnknownAlertsCubit(
                repository: sl<IUnknownAlertRepository>(),
                zonesRepository: sl<IZonesRepository>())),
        BlocProvider<OperationsCubit>(
            create: (_) => OperationsCubit(repository: sl<IOperationsRepository>())),
        BlocProvider<TimelineCubit>(
            create: (_) => TimelineCubit(repository: sl<ITimelineRepository>())),
        BlocProvider<SecurityCubit>(
            create: (_) => SecurityCubit(repository: sl<ISecurityRepository>())),
        BlocProvider<LearningCubit>(
            create: (_) => LearningCubit(repository: sl<ILearningRepository>())),
        BlocProvider<ProductionCubit>(
            create: (_) => ProductionCubit(repository: sl<IProductionRepository>())),
        BlocProvider<ZonesCubit>(
            create: (_) => ZonesCubit(repository: sl<IZonesRepository>())),
        BlocProvider<CameraCalibrationCubit>(
            create: (_) => CameraCalibrationCubit(repository: sl<IZonesRepository>())),
        BlocProvider<VideoCubit>(
            create: (_) => VideoCubit(repository: sl<IVideoRepository>())),
        BlocProvider<InfrastructureSitesCubit>(
            create: (_) => InfrastructureSitesCubit(repository: sl<IInfrastructureRepository>())),
        BlocProvider<InfrastructureZonesCubit>(
            create: (_) => InfrastructureZonesCubit(repository: sl<IInfrastructureRepository>())),
        BlocProvider<InfrastructureNvrsCubit>(
            create: (_) => InfrastructureNvrsCubit(repository: sl<IInfrastructureRepository>())),
        BlocProvider<AccountsCubit>(
            create: (_) => AccountsCubit(repository: sl<ISettingsRepository>())),
        BlocProvider<AuditCubit>(
            create: (_) => AuditCubit(repository: sl<IAuditRepository>())),
        BlocProvider<DiagnosticsCubit>(
            create: (_) => DiagnosticsCubit(repository: sl<IDiagnosticsRepository>())),
        BlocProvider<ConnectivityCubit>(create: (_) => ConnectivityCubit()),
      ],
      child: widget.homeOverride != null
          ? MaterialApp(
                title: 'Shawaf AI',
                debugShowCheckedModeBanner: false,
                home: widget.homeOverride,
              )
            : FutureBuilder<void>(
                future: _session,
                builder: (context, snap) => Directionality(
                    textDirection: TextDirection.ltr,
                    child: LoadGate(ready: snap.connectionState == ConnectionState.done, child: const ShawafApp()))),
    );
  }
}
