part of 'add_camera_page.dart';

/// ONVIF detection for the add-camera form: asks the camera which streams it offers and fills the
/// brand and the stream path from the one the admin picks. The path stays editable afterwards.
extension _AddCameraOnvif on _AddCameraPageState {
  Future<void> _detectOnvif() async {
    final siteCubit = context.read<SiteCubit>();
    if (siteCubit.state is! SiteLoaded) {
      refresh(() => _onvifError = 'Create a site first. A camera belongs to a site.');
      return;
    }
    final host = _hostIpController.text.trim();
    if (host.isEmpty) {
      refresh(() {
        _clearFieldErrors();
        _hostError = 'Required';
        _onvifError = 'Enter the camera address first.';
      });
      return;
    }
    final siteId = (siteCubit.state as SiteLoaded).selectedSite.id;
    final cubit = context.read<CameraManagementCubit>();
    refresh(() {
      _isDetecting = true;
      _onvifError = null;
      _onvif = null;
      _onvifStream = null;
    });
    try {
      final found = await cubit.discoverOnvif(siteId, {
        'host_ip': host,
        'username': _usernameController.text,
        'password': _passwordController.text,
      });
      if (!mounted) return;
      refresh(() {
        _onvif = found;
        _onvifError = found.streams.isEmpty ? 'The camera answered but lists no video streams.' : null;
        if (found.streams.length == 1) _chooseOnvifStream(found.streams.first);
      });
    } catch (e) {
      if (!mounted) return;
      refresh(() => _onvifError = e is ServerException ? e.message : 'Could not reach the camera over ONVIF.');
    } finally {
      if (mounted) refresh(() => _isDetecting = false);
    }
  }

  void _chooseOnvifStream(OnvifStream stream) {
    _onvifStream = stream;
    final brand = _onvif?.brand;
    if (brand != null) _brand = brand;
    _pathController.text = stream.rtspPath;
    if (stream.rtspPort != 554 && _portController.text.trim().isEmpty) {
      _portController.text = '${stream.rtspPort}';
    }
  }

  Widget _buildOnvifSection() {
    final found = _onvif;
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
                    Text('Detect streams (ONVIF)', style: AppTypography.titleSmall),
                    Text(
                        'Asks the camera for its brand, stream path and codec. Uses the address, user and password above.',
                        style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.muted)),
                  ],
                ),
              ),
              AppSpacing.hGap12,
              AppButton(
                label: _isDetecting ? 'Detecting...' : 'Detect',
                isLoading: _isDetecting,
                variant: ButtonVariant.outlined,
                onPressed: _isDetecting ? null : _detectOnvif,
              ),
            ],
          ),
          if (_onvifError != null) ...[
            AppSpacing.vGap8,
            Text(_onvifError!, style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.crimson, fontSize: 11)),
          ],
          if (found != null && found.streams.isNotEmpty) ...[
            AppSpacing.vGap12,
            Text('${found.manufacturer} ${found.model}'.trim(), style: AppTypography.tabularMonoSmall),
            AppSpacing.vGap8,
            DropdownButtonFormField<OnvifStream>(
              value: _onvifStream, // ignore: deprecated_member_use
              hint: const Text('Select a stream'),
              decoration: const InputDecoration(labelText: 'Streams found'),
              items: [for (final s in found.streams) DropdownMenuItem(value: s, child: Text(s.label))],
              onChanged: (s) => refresh(() {
                if (s != null) _chooseOnvifStream(s);
              }),
            ),
            if (_onvifStream?.isH265 == true) ...[
              AppSpacing.vGap8,
              Text(
                  'This stream is H.265. Live view needs the server converter to be on. Otherwise pick the H.264 stream or set the camera to H.264.',
                  style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.muted)),
            ],
          ],
        ],
      ),
    );
  }
}
