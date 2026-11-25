import 'package:go_router/go_router.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/reveal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/errors/exceptions.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../auth/presentation/cubit/auth_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/vendor_stream_path.dart';
import '../cubit/camera_management_cubit.dart';
import '../cubit/camera_stream_cubit.dart';

class AddCameraPage extends StatefulWidget {
  const AddCameraPage({super.key});

  @override
  State<AddCameraPage> createState() => _AddCameraPageState();
}

class _AddCameraPageState extends State<AddCameraPage> {
  final _nameController = TextEditingController();
  final _hostIpController = TextEditingController();
  final _portController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _fpsController = TextEditingController();

  final _pathController = TextEditingController();
  bool _isSaving = false;
  final _scrollController = ScrollController();
  // Nothing is preselected. Brand, channel and stream only build the path text below;
  // that text stays editable and is the single value that is tested and saved.
  String? _brand;
  String? _stream; // 'main' or 'sub'
  final _channelController = TextEditingController(text: '1');

  void _applyVendorPath() {
    final built = vendorStreamPath(
        _brand, int.tryParse(_channelController.text.trim()), _stream);
    if (built != null) _pathController.text = built;
  }

  String? _nameError, _hostError, _pathError, _fpsError;
  void _clearFieldErrors() {
    _nameError = _hostError = _pathError = _fpsError = null;
  }

  String _rtspUrl() {
    final host = _hostIpController.text.trim();
    final user = _usernameController.text;
    final pass = _passwordController.text;
    final auth = user.isEmpty
        ? ''
        : '${Uri.encodeComponent(user)}:${Uri.encodeComponent(pass)}@';
    final port = int.tryParse(_portController.text.trim()) ?? 554;
    return 'rtsp://$auth$host:$port${_pathController.text.trim().startsWith('/') ? '' : '/'}${_pathController.text.trim()}';
  }

  @override
  void initState() {
    super.initState();
    for (final controller in [
      _nameController,
      _fpsController,
      _hostIpController,
      _portController,
      _usernameController,
      _passwordController,
      _pathController
    ]) {
      controller.addListener(() {
        if (mounted &&
            (_probeResult != null ||
                _nameError != null ||
                _hostError != null ||
                _pathError != null ||
                _fpsError != null)) {
          setState(() {
            _probeResult = null;
            _clearFieldErrors();
          });
        }
      });
    }
  }

  @override
  void dispose() {
    for (final c in [
      _nameController,
      _hostIpController,
      _portController,
      _usernameController,
      _passwordController,
      _fpsController,
      _channelController,
      _pathController
    ]) {
      c.dispose();
    }
    _scrollController.dispose();
    super.dispose();
  }

  bool _isProbing = false;
  Map<String, dynamic>? _probeResult;
  String? _errorMessage;

  void _probeConnection() async {
    final siteCubit = context.read<SiteCubit>();
    if (siteCubit.state is! SiteLoaded) return;
    final siteId = (siteCubit.state as SiteLoaded).selectedSite.id;

    final ip = _hostIpController.text.trim();
    if (ip.isEmpty) {
      setState(() {
        _clearFieldErrors();
        _hostError = 'Required';
        _errorMessage = 'Please enter an IP address or hostname.';
      });
      return;
    }

    if (_pathController.text.trim().replaceAll('/', '').isEmpty) {
      setState(() {
        _clearFieldErrors();
        _pathError = 'Required';
        _errorMessage = 'Enter the RTSP stream path first.';
      });
      return;
    }

    setState(() {
      _isProbing = true;
      _errorMessage = null;
      _probeResult = null;
    });

    final testedUrl = _rtspUrl();
    final payload = {'rtsp_url': testedUrl};

    final res = await context
        .read<CameraManagementCubit>()
        .testConnection(siteId, payload);

    if (mounted) {
      setState(() {
        _isProbing = false;
        _probeResult = testedUrl == _rtspUrl()
            ? res
            : {
                'error':
                    'Inputs changed during probe. Test the current values again.'
              };
      });
    }
  }

  String _saveErrorText(Object e) {
    if (e is ServerException) {
      return 'Camera was not saved: ${e.message}';
    }
    if (e is ForbiddenException) {
      return 'Camera was not saved: your account is not allowed to add cameras.';
    }
    if (e is AuthException) {
      return 'Camera was not saved: your session expired. Sign in again.';
    }
    if (e is NetworkException) {
      return 'No confirmation from the server (${e.message}). The camera may already be saved: check the Cameras list before saving again, or you will create a duplicate.';
    }
    return 'Camera was not saved. Check that the server is running and try again.';
  }

  void _saveCamera() async {
    if (_isSaving) return; // one save at a time
    final siteCubit = context.read<SiteCubit>();
    if (siteCubit.state is! SiteLoaded) return;
    final siteId = (siteCubit.state as SiteLoaded).selectedSite.id;

    final name = _nameController.text.trim();
    final ip = _hostIpController.text.trim();
    if (name.isEmpty || ip.isEmpty) {
      setState(() {
        _clearFieldErrors();
        if (name.isEmpty) _nameError = 'Required';
        if (ip.isEmpty) _hostError = 'Required';
        _errorMessage = 'Camera Name and IP are required.';
      });
      return;
    }
    if (_pathController.text.trim().replaceAll('/', '').isEmpty) {
      setState(() {
        _clearFieldErrors();
        _pathError = 'Required';
        _errorMessage = 'The RTSP stream path is required.';
      });
      return;
    }
    final fps = int.tryParse(_fpsController.text.trim());
    if (fps == null || fps < 1 || fps > 60) {
      setState(() {
        _clearFieldErrors();
        _fpsError = 'Whole number 1 to 60';
        _errorMessage = 'FPS target is required (whole number 1 to 60).';
      });
      return;
    }

    final rtspUrl = _rtspUrl();
    setState(() {
      _clearFieldErrors();
      _errorMessage = null;
      _isSaving = true;
    });
    try {
      final camera = await context.read<CameraManagementCubit>().addCamera(
            siteId,
            name: name,
            rtspUrl: rtspUrl,
            fpsTarget: fps,
          );
      if (mounted) {
        // The Camera Wall and Cameras list read a separate cubit; refresh it so
        // the new camera shows up without a manual reload.
        context.read<CameraStreamCubit>().loadCameras(siteId);
        await showAppDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
                  title: const Text('Camera saved to database'),
                  content: Text(
                      'Camera ID: ${camera.id}\nInference: ${camera.inferenceStatus ?? 'not verified'}\n${camera.inferenceMessage ?? 'Check worker runtime for actual status.'}\nOpen Worker runtime zones to confirm the active polygon. A started pipeline is not proof that a frame or event was processed.'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(dialogContext),
                        child: const Text('OK'))
                  ],
                ));
        if (!mounted) return;
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        if (e is NetworkException) {
          context.read<CameraStreamCubit>().loadCameras(siteId);
        }
        setState(() => _errorMessage = _saveErrorText(e));
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        title: const Text('Add camera'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/cameras'),
        ),
      ),
      body: SingleChildScrollView(
        controller: _scrollController,
        padding: AppSpacing.p24,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: AppCard(
              padding: AppSpacing.p24,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: Reveal.stagger([
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppColors.elevated,
                          borderRadius: AppSpacing.roundedXs,
                          border: Border.all(color: AppColors.borderline),
                        ),
                        child: Icon(Icons.videocam_outlined,
                            color: AppColors.cobalt, size: 20),
                      ),
                      AppSpacing.hGap12,
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Network Camera Configuration',
                                style: AppTypography.titleMedium),
                            Text(
                                'Camera URLs are encrypted before database storage. Keep this deployment private and back up the encryption key separately.',
                                style: AppTypography.bodySmall),
                          ],
                        ),
                      ),
                    ],
                  ),
                  AppSpacing.vGap24,
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: _nameController,
                          style: AppTypography.bodySmall
                              .copyWith(color: AppColors.ink),
                          decoration: InputDecoration(
                            errorText: _nameError,
                            labelText: 'Camera Name *',
                            hintText: 'e.g. Gate 1 Entry',
                          ),
                        ),
                      ),
                    ],
                  ),
                  AppSpacing.vGap16,
                  LayoutBuilder(builder: (context, c) {
                    // On a phone the host gets its own row so no label is cut off.
                    final host = TextField(
                          controller: _hostIpController,
                          style: AppTypography.tabularMonoSmall
                              .copyWith(color: AppColors.ink),
                          decoration: InputDecoration(
                            errorText: _hostError,
                            labelText: 'Device IP / Host *',
                            hintText: 'e.g. 192.168.1.100',
                          ),
                        );
                    final port = TextField(
                          controller: _portController,
                          style: AppTypography.tabularMonoSmall
                              .copyWith(color: AppColors.ink),
                          decoration: const InputDecoration(
                            labelText: 'RTSP Port',
                            hintText: '554',
                          ),
                        );
                    final fps = TextField(
                          controller: _fpsController,
                          style: AppTypography.tabularMonoSmall
                              .copyWith(color: AppColors.ink),
                          decoration: InputDecoration(
                            errorText: _fpsError,
                            labelText: 'FPS Target *',
                            hintText: '1 to 60',
                          ),
                        );
                    if (c.maxWidth < 520) {
                      return Column(children: [
                        host,
                        AppSpacing.vGap16,
                        Row(children: [
                          Expanded(child: port),
                          AppSpacing.hGap12,
                          Expanded(child: fps),
                        ]),
                      ]);
                    }
                    return Row(children: [
                      Expanded(flex: 3, child: host),
                      AppSpacing.hGap12,
                      Expanded(child: port),
                      AppSpacing.hGap12,
                      Expanded(child: fps),
                    ]);
                  }),
                  AppSpacing.vGap16,
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _usernameController,
                          style: AppTypography.bodySmall
                              .copyWith(color: AppColors.ink),
                          decoration: const InputDecoration(
                            labelText: 'RTSP Username',
                            hintText: 'admin',
                          ),
                        ),
                      ),
                      AppSpacing.hGap12,
                      Expanded(
                        child: TextField(
                          controller: _passwordController,
                          obscureText: true,
                          style: AppTypography.bodySmall
                              .copyWith(color: AppColors.ink),
                          decoration: const InputDecoration(
                            labelText: 'RTSP Password',
                            hintText: 'Enter locally; never paste in chat',
                          ),
                        ),
                      ),
                    ],
                  ),
                  AppSpacing.vGap24,
                  DropdownButtonFormField<String>(
                    value: _brand, // ignore: deprecated_member_use
                    hint: const Text('Select brand'),
                    decoration: const InputDecoration(
                        labelText: 'Camera brand',
                        helperText:
                            'Pick a brand to build the stream path automatically. Custom / Other: type the path yourself.',
                        helperMaxLines: 3),
                    items: [
                      for (final b in kCameraBrands)
                        DropdownMenuItem(value: b, child: Text(b)),
                    ],
                    onChanged: (b) => setState(() {
                      _brand = b;
                      _errorMessage = null;
                      _applyVendorPath();
                    }),
                  ),
                  if (_brand != null && _brand != 'Custom / Other') ...[
                    AppSpacing.vGap16,
                    Row(children: [
                      Expanded(
                        child: TextField(
                          controller: _channelController,
                          keyboardType: TextInputType.number,
                          onChanged: (_) => setState(_applyVendorPath),
                          decoration: const InputDecoration(
                              labelText: 'Camera number',
                              helperText:
                                  'Number on the recorder. 1 for a single camera'),
                        ),
                      ),
                      AppSpacing.hGap12,
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _stream, // ignore: deprecated_member_use
                          hint: const Text('Select stream'),
                          decoration: const InputDecoration(
                              labelText: 'Stream',
                              helperText:
                                  'Sub is lighter, Main is full quality'),
                          items: const [
                            DropdownMenuItem(
                                value: 'main', child: Text('Main stream')),
                            DropdownMenuItem(
                                value: 'sub', child: Text('Sub stream')),
                          ],
                          onChanged: (v) => setState(() {
                            _stream = v;
                            _applyVendorPath();
                          }),
                        ),
                      ),
                    ]),
                  ],
                  AppSpacing.vGap16,
                  TextField(
                      controller: _pathController,
                      decoration: InputDecoration(
                          errorText: _pathError,
                          labelText:
                              'RTSP stream path * (used for BOTH test and save)',
                          hintText:
                              'Built from the brand above, or paste it from the camera or NVR manual',
                          helperText:
                              'Required. Editable. This exact value is tested and saved.',
                          helperMaxLines: 4)),
                  AppSpacing.vGap16,
                  BlocBuilder<AuthCubit, AuthState>(
                    builder: (context, auth) => auth is AuthAuthenticated &&
                            auth.role == 'admin'
                        ? _buildDiagnosticProbeSection()
                        : const Text(
                            'Only an administrator can test the connection. You can still save the camera; ask an administrator to test it.'),
                  ),
                  AppSpacing.vGap16,
                  if (_errorMessage != null) ...[
                    Container(
                      padding: AppSpacing.p12,
                      decoration: BoxDecoration(
                        color: AppColors.crimson.withValues(alpha: 0.15),
                        borderRadius: AppSpacing.roundedSm,
                        border: Border.all(color: AppColors.crimson),
                      ),
                      child: Text(_errorMessage!,
                          style: AppTypography.bodySmall
                              .copyWith(color: AppColors.crimson)),
                    ),
                    AppSpacing.vGap16,
                  ],
                  AppSpacing.vGap24,
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text('Cancel',
                            style: AppTypography.bodySmall
                                .copyWith(color: AppColors.muted)),
                      ),
                      AppSpacing.hGap12,
                      AppButton(
                        label: _isSaving
                            ? 'SAVING...'
                            : 'SAVE CAMERA (NO AUTO-START)',
                        variant: ButtonVariant.primary,
                        onPressed: _isSaving ? null : _saveCamera,
                      ),
                    ],
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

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
                    Text('Multi-Stage Diagnostic Probe',
                        style: AppTypography.titleSmall),
                    Text(
                        'Verifies DNS, TCP 554, RTSP handshake, SDP and frame decoding.',
                        style: AppTypography.tabularMonoSmall
                            .copyWith(fontSize: 10, color: AppColors.muted)),
                  ],
                ),
              ),
              AppSpacing.hGap12,
              AppButton(
                label: _isProbing ? 'PROBING...' : 'TEST CONNECTION',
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
                  ? 'ALL STAGES VERIFIED'
                  : failedStage == null
                      ? 'NOT VERIFIED'
                      : 'FAILED AT: $failedStage',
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
