import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/password_field.dart';
import '../../../../core/ui/app_dialog.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/errors/exceptions.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../models/models.dart';
import '../../../auth/presentation/cubit/auth_cubit.dart';
import '../cubit/camera_management_cubit.dart';

String cameraAdminErrorText(Object e) {
  if (e is ServerException) return e.message;
  if (e is ForbiddenException) return 'Only an administrator can do this.';
  if (e is AuthException) return 'Your session expired. Sign in again.';
  if (e is NetworkException) return 'The server could not be reached. ${e.message}';
  return 'The request failed. Check that the server is running and try again.';
}

/// Edit and Delete for one camera. Shown to administrators only; the server enforces it too.
class CameraAdminActions extends StatelessWidget {
  final Camera camera;

  /// Compact buttons for tiles and headers (no Expanded, small).
  final bool compact;

  /// Called after the camera was deleted on the server.
  final VoidCallback? onDeleted;
  const CameraAdminActions(
      {super.key, required this.camera, this.compact = false, this.onDeleted});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<AuthCubit, AuthState>(builder: (context, auth) {
      if (auth is! AuthAuthenticated || auth.role != 'admin') {
        return const SizedBox.shrink();
      }
      if (compact) {
        return Row(mainAxisSize: MainAxisSize.min, children: [
          OutlinedButton(
              key: const Key('camera-edit'),
              style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10)),
              onPressed: () => showAppDialog<void>(
                  context: context,
                  builder: (_) => _EditCameraDialog(camera: camera)),
              child: const Text('Edit')),
          const SizedBox(width: 8),
          OutlinedButton(
              key: const Key('camera-delete'),
              style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10)),
              onPressed: () => showAppDialog<void>(
                  context: context,
                  builder: (_) => _DeleteCameraDialog(
                      camera: camera, onDeleted: onDeleted)),
              child: const Text('Delete')),
        ]);
      }
      return Row(children: [
        Expanded(
            child: AppButton(
                label: 'Edit',
                variant: ButtonVariant.outlined,
                onPressed: () => showAppDialog<void>(
                    context: context,
                    builder: (_) => _EditCameraDialog(camera: camera)))),
        const SizedBox(width: 8),
        Expanded(
            child: AppButton(
                label: 'Delete',
                variant: ButtonVariant.outlined,
                onPressed: () => showAppDialog<void>(
                    context: context,
                    builder: (_) => _DeleteCameraDialog(
                        camera: camera, onDeleted: onDeleted)))),
      ]);
    });
  }
}

class _DeleteCameraDialog extends StatefulWidget {
  final Camera camera;
  final VoidCallback? onDeleted;
  const _DeleteCameraDialog({required this.camera, this.onDeleted});
  @override
  State<_DeleteCameraDialog> createState() => _DeleteCameraDialogState();
}

class _DeleteCameraDialogState extends State<_DeleteCameraDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _delete() async {
    final cubit = context.read<CameraManagementCubit>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await sl<IApiClient>().delete(
          '/api/v1/sites/${widget.camera.siteId}/cameras/${widget.camera.id}');
      cubit.loadCameras(widget.camera.siteId);
      final done = widget.onDeleted;
      if (mounted) Navigator.of(context).pop();
      done?.call();
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = cameraAdminErrorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Delete camera?'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('"${widget.camera.name}" (${widget.camera.id}) will be removed from the camera list, together with its zones and health record. Past events, violations and the audit trail are kept.'),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: TextStyle(color: AppColors.crimson)),
        ],
      ]),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(), child: const Text('Cancel')),
        TextButton(onPressed: _busy ? null : _delete, child: Text(_busy ? 'Deleting...' : 'Delete camera')),
      ],
    );
  }
}

class _EditCameraDialog extends StatefulWidget {
  final Camera camera;
  const _EditCameraDialog({required this.camera});
  @override
  State<_EditCameraDialog> createState() => _EditCameraDialogState();
}

class _EditCameraDialogState extends State<_EditCameraDialog> {
  late final TextEditingController _name = TextEditingController(text: widget.camera.name);
  late final TextEditingController _fps = TextEditingController(text: widget.camera.fpsTarget > 0 ? '${widget.camera.fpsTarget}' : '');
  final TextEditingController _url = TextEditingController();
  bool _busy = false;
  String? _error, _nameError, _fpsError;

  @override
  void dispose() {
    _name.dispose();
    _fps.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final fps = int.tryParse(_fps.text.trim());
    setState(() {
      _nameError = name.isEmpty ? 'Required' : null;
      _fpsError = (fps == null || fps < 1 || fps > 60) ? 'Whole number 1 to 60' : null;
      _error = null;
    });
    if (_nameError != null || _fpsError != null) return;
    final cubit = context.read<CameraManagementCubit>();
    setState(() => _busy = true);
    try {
      final body = <String, dynamic>{'name': name, 'fps_target': fps};
      if (_url.text.trim().isNotEmpty) body['rtsp_url'] = _url.text.trim();
      await sl<IApiClient>().put(
          '/api/v1/sites/${widget.camera.siteId}/cameras/${widget.camera.id}',
          body: body);
      cubit.loadCameras(widget.camera.siteId);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = cameraAdminErrorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Edit ${widget.camera.id}'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: _name, decoration: InputDecoration(labelText: 'Camera name', errorText: _nameError)),
            const SizedBox(height: 12),
            TextField(controller: _fps, decoration: InputDecoration(labelText: 'FPS target (1 to 60)', errorText: _fpsError)),
            const SizedBox(height: 12),
            PasswordField(
                controller: _url,
                decoration: const InputDecoration(
                    labelText: 'New stream URL (optional)',
                    helperText: 'Leave empty to keep the saved URL. The saved URL is encrypted and never shown. Stop inference before changing it.',
                    helperMaxLines: 3)),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: AppColors.crimson)),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(), child: const Text('Cancel')),
        TextButton(onPressed: _busy ? null : _save, child: Text(_busy ? 'Saving...' : 'Save changes')),
      ],
    );
  }
}
