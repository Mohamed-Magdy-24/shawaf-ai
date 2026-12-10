import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:get_it/get_it.dart';
import '../network/media_api.dart';
import '../network/api_client.dart';
import '../network/ws_client.dart';
import '../../features/auth/domain/repositories/auth_repository.dart';
import '../../features/auth/data/repositories/auth_repository_impl.dart';
import '../../features/auth/presentation/cubit/auth_cubit.dart';
import '../../features/sites/domain/repositories/site_repository.dart';
import '../../features/sites/data/repositories/site_repository_impl.dart';
import '../../features/sites/presentation/cubit/site_cubit.dart';
import '../../features/alerts/domain/repositories/alert_repository.dart';
import '../../features/alerts/data/repositories/alert_repository_impl.dart';
import '../../features/alerts/presentation/cubit/alert_inbox_cubit.dart';
import '../../features/cameras/domain/repositories/camera_repository.dart';
import '../../features/cameras/data/repositories/camera_repository_impl.dart';
import '../../features/cameras/presentation/cubit/camera_stream_cubit.dart';
import '../../features/cameras/presentation/cubit/camera_management_cubit.dart';
import '../../features/employees/domain/repositories/employee_repository.dart';
import '../../features/employees/data/repositories/employee_repository_impl.dart';
import '../../features/employees/presentation/cubit/employee_cubit.dart';
import '../../features/overview/domain/repositories/overview_repository.dart';
import '../../features/overview/data/repositories/overview_repository_impl.dart';
import '../../features/overview/presentation/cubit/overview_cubit.dart';
import '../../features/persons/domain/repositories/person_repository.dart';
import '../../features/persons/data/repositories/person_repository_impl.dart';
import '../../features/persons/presentation/cubit/persons_cubit.dart';
import '../../features/persons/presentation/cubit/person_reports_cubit.dart';
import '../../features/operations/domain/repositories/operations_repository.dart';
import '../../features/operations/data/repositories/operations_repository_impl.dart';
import '../../features/operations/presentation/cubit/operations_cubit.dart';
import '../../features/timeline/domain/repositories/timeline_repository.dart';
import '../../features/timeline/data/repositories/timeline_repository_impl.dart';
import '../../features/timeline/presentation/cubit/timeline_cubit.dart';
import '../../features/security/domain/repositories/security_repository.dart';
import '../../features/security/data/repositories/security_repository_impl.dart';
import '../../features/security/presentation/cubit/security_cubit.dart';
import '../../features/learning/domain/repositories/learning_repository.dart';
import '../../features/learning/data/repositories/learning_repository_impl.dart';
import '../../features/learning/presentation/cubit/learning_cubit.dart';
import '../../features/production/domain/repositories/production_repository.dart';
import '../../features/production/data/repositories/production_repository_impl.dart';
import '../../features/production/presentation/cubit/production_cubit.dart';
import '../../features/zones/domain/repositories/zones_repository.dart';
import '../../features/zones/data/repositories/zones_repository_impl.dart';
import '../../features/zones/presentation/cubit/zones_cubit.dart';
import '../../features/zones/presentation/cubit/camera_calibration_cubit.dart';
import '../../features/video/domain/repositories/video_repository.dart';
import '../../features/video/data/repositories/video_repository_impl.dart';
import '../../features/video/presentation/cubit/video_cubit.dart';
import '../../features/infrastructure/domain/repositories/infrastructure_repository.dart';
import '../../features/infrastructure/data/repositories/infrastructure_repository_impl.dart';
import '../../features/infrastructure/presentation/cubit/infrastructure_sites_cubit.dart';
import '../../features/infrastructure/presentation/cubit/infrastructure_zones_cubit.dart';
import '../../features/infrastructure/presentation/cubit/infrastructure_nvrs_cubit.dart';
import '../../features/system/domain/repositories/analytics_repository.dart';
import '../../features/system/data/repositories/analytics_repository_impl.dart';
import '../../features/system/domain/repositories/settings_repository.dart';
import '../../features/system/data/repositories/settings_repository_impl.dart';
import '../../features/system/domain/repositories/audit_repository.dart';
import '../../features/system/data/repositories/audit_repository_impl.dart';
import '../../features/system/domain/repositories/diagnostics_repository.dart';
import '../../features/system/data/repositories/diagnostics_repository_impl.dart';
import '../../features/system/presentation/cubit/accounts_cubit.dart';
import '../../features/system/presentation/cubit/audit_cubit.dart';
import '../../features/system/presentation/cubit/diagnostics_cubit.dart';
import '../../cubits/connectivity_cubit.dart';
import '../../repositories/surveillance_repository.dart';
import '../../services/api_service.dart';
import '../storage/token_storage.dart';
import '../storage/session_caches.dart';
import '../../features/alerts/presentation/pages/alert_detail_page.dart' show SnapshotMemory;
import '../../features/employees/presentation/widgets/employee_photo.dart' show EmployeePhotoCache;
import '../../features/persons/presentation/widgets/person_photo.dart' show PersonPhotoCache;

final sl = GetIt.instance;

void setupServiceLocator() {
  if (sl.isRegistered<IApiClient>()) return;
  SessionCaches.register(SnapshotMemory.clear);
  SessionCaches.register(EmployeePhotoCache.clear);
  SessionCaches.register(PersonPhotoCache.clear);

  // 1. Core Network, Storage & Clients
  final ITokenStorage tokenStorage = kIsWeb ? TokenStorage() : SecureTokenStorage();
  sl.registerSingleton<ITokenStorage>(tokenStorage);

  final apiClient = ApiClient(tokenStorage: tokenStorage);
  final wsClient = WsClient();
  sl.registerSingleton<IApiClient>(apiClient);
  sl.registerSingleton<IWsClient>(wsClient);

  // ApiService for backward compatibility
  final apiService = ApiService();
  sl.registerSingleton<ApiService>(apiService);

  // 2. Repositories
  final authRepo = AuthRepositoryImpl(apiClient: sl<IApiClient>(), tokenStorage: sl<ITokenStorage>());
  final siteRepo = SiteRepositoryImpl(apiClient: sl<IApiClient>());
  final alertRepo = AlertRepositoryImpl(apiService: sl<ApiService>());
  final cameraRepo = CameraRepositoryImpl(apiClient: sl<IApiClient>());
  final employeeRepo = EmployeeRepositoryImpl(apiClient: sl<IApiClient>(), media: MediaApi(sl<IApiClient>()));
  final overviewRepo = OverviewRepositoryImpl(apiClient: sl<IApiClient>());
  final personRepo = PersonRepositoryImpl(apiClient: sl<IApiClient>(), media: MediaApi(sl<IApiClient>()));
  final operationsRepo = OperationsRepositoryImpl(apiClient: sl<IApiClient>());
  final timelineRepo = TimelineRepositoryImpl(apiClient: sl<IApiClient>());
  final securityRepo = SecurityRepositoryImpl(apiClient: sl<IApiClient>());
  final learningRepo = LearningRepositoryImpl(apiClient: sl<IApiClient>(), media: MediaApi(sl<IApiClient>()));
  final productionRepo = ProductionRepositoryImpl(apiClient: sl<IApiClient>());
  final zonesRepo = ZonesRepositoryImpl(apiClient: sl<IApiClient>());
  final videoRepo = VideoRepositoryImpl(apiClient: sl<IApiClient>());
  final infrastructureRepo = InfrastructureRepositoryImpl(apiClient: sl<IApiClient>());
  final analyticsRepo = AnalyticsRepositoryImpl(apiClient: sl<IApiClient>(), apiService: sl<ApiService>());
  final settingsRepo = SettingsRepositoryImpl(apiClient: sl<IApiClient>());
  final auditRepo = AuditRepositoryImpl(apiClient: sl<IApiClient>());
  final diagnosticsRepo = DiagnosticsRepositoryImpl();

  sl.registerSingleton<IAuthRepository>(authRepo);
  sl.registerSingleton<ISiteRepository>(siteRepo);
  sl.registerSingleton<IAlertRepository>(alertRepo);
  sl.registerSingleton<ICameraRepository>(cameraRepo);
  sl.registerSingleton<IEmployeeRepository>(employeeRepo);
  sl.registerSingleton<IEmployeeProfileRepository>(employeeRepo);
  sl.registerSingleton<IOverviewRepository>(overviewRepo);
  sl.registerSingleton<IPersonRepository>(personRepo);
  sl.registerSingleton<IOperationsRepository>(operationsRepo);
  sl.registerSingleton<ITimelineRepository>(timelineRepo);
  sl.registerSingleton<ISecurityRepository>(securityRepo);
  sl.registerSingleton<ILearningRepository>(learningRepo);
  sl.registerSingleton<IProductionRepository>(productionRepo);
  sl.registerSingleton<IZonesRepository>(zonesRepo);
  sl.registerSingleton<IVideoRepository>(videoRepo);
  sl.registerSingleton<IInfrastructureRepository>(infrastructureRepo);
  sl.registerSingleton<IAnalyticsRepository>(analyticsRepo);
  sl.registerSingleton<ISettingsRepository>(settingsRepo);
  sl.registerSingleton<IAuditRepository>(auditRepo);
  sl.registerSingleton<IDiagnosticsRepository>(diagnosticsRepo);

  // Legacy unified repository
  final unifiedRepo = HttpSurveillanceRepository(apiService: sl<ApiService>());
  sl.registerSingleton<SurveillanceRepository>(unifiedRepo);

  // 3. Cubits / State Management
  sl.registerFactory<AuthCubit>(() => AuthCubit(repository: sl<IAuthRepository>()));
  sl.registerFactory<SiteCubit>(() => SiteCubit(repository: sl<ISiteRepository>()));
  sl.registerFactory<AlertInboxCubit>(() => AlertInboxCubit(repository: sl<IAlertRepository>()));
  sl.registerFactory<CameraStreamCubit>(() => CameraStreamCubit(repository: sl<ICameraRepository>()));
  sl.registerFactory<CameraManagementCubit>(() => CameraManagementCubit(repository: sl<ICameraRepository>()));
  sl.registerFactory<EmployeeCubit>(() => EmployeeCubit(repository: sl<IEmployeeRepository>()));
  sl.registerFactory<OverviewCubit>(() => OverviewCubit(repository: sl<IOverviewRepository>()));
  sl.registerFactory<PersonsCubit>(() => PersonsCubit(repository: sl<IPersonRepository>()));
  sl.registerFactory<PersonReportsCubit>(() => PersonReportsCubit(repository: sl<IPersonRepository>()));
  sl.registerFactory<OperationsCubit>(() => OperationsCubit(repository: sl<IOperationsRepository>()));
  sl.registerFactory<TimelineCubit>(() => TimelineCubit(repository: sl<ITimelineRepository>()));
  sl.registerFactory<SecurityCubit>(() => SecurityCubit(repository: sl<ISecurityRepository>()));
  sl.registerFactory<LearningCubit>(() => LearningCubit(repository: sl<ILearningRepository>()));
  sl.registerFactory<ProductionCubit>(() => ProductionCubit(repository: sl<IProductionRepository>()));
  sl.registerFactory<ZonesCubit>(() => ZonesCubit(repository: sl<IZonesRepository>()));
  sl.registerFactory<CameraCalibrationCubit>(() => CameraCalibrationCubit(repository: sl<IZonesRepository>()));
  sl.registerFactory<VideoCubit>(() => VideoCubit(repository: sl<IVideoRepository>()));
  sl.registerFactory<InfrastructureSitesCubit>(() => InfrastructureSitesCubit(repository: sl<IInfrastructureRepository>()));
  sl.registerFactory<InfrastructureZonesCubit>(() => InfrastructureZonesCubit(repository: sl<IInfrastructureRepository>()));
  sl.registerFactory<InfrastructureNvrsCubit>(() => InfrastructureNvrsCubit(repository: sl<IInfrastructureRepository>()));
  sl.registerFactory<AccountsCubit>(() => AccountsCubit(repository: sl<ISettingsRepository>()));
  sl.registerFactory<AuditCubit>(() => AuditCubit(repository: sl<IAuditRepository>()));
  sl.registerFactory<DiagnosticsCubit>(() => DiagnosticsCubit(repository: sl<IDiagnosticsRepository>()));
  sl.registerFactory<ConnectivityCubit>(() => ConnectivityCubit());
}
