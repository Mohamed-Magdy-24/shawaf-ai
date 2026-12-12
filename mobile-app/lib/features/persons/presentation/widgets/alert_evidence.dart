import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../../core/di/service_locator.dart';
import '../../../../core/platform/clip_player.dart';
import '../../../../core/theme/app_theme.dart';
import '../../domain/entities/unknown_alert.dart';
import '../../domain/repositories/unknown_alert_repository.dart';

/// Evidence for one unknown alert: the snapshot photo, and the clip
/// behind a tap (a queue of autoplaying videos helps nobody). Bytes
/// come from the repository and live in memory only. When the server
/// cannot serve them yet, the state says so plainly.
class AlertEvidence extends StatefulWidget {
  final String siteId;
  final UnknownAlert alert;

  const AlertEvidence({super.key, required this.siteId, required this.alert});

  @override
  State<AlertEvidence> createState() => _AlertEvidenceState();
}

class _AlertEvidenceState extends State<AlertEvidence> {
  Future<Uint8List>? _photo;
  Future<Uint8List>? _clip;
  bool _clipRequested = false;

  IUnknownAlertRepository? get _repository =>
      sl.isRegistered<IUnknownAlertRepository>() ? sl<IUnknownAlertRepository>() : null;

  @override
  void initState() {
    super.initState();
    final repo = _repository;
    if (repo != null && widget.alert.hasSnapshot) {
      _photo = repo.getAlertSnapshot(widget.siteId, widget.alert.id);
    }
  }

  Widget _unavailable(String message) => Container(
        width: double.infinity,
        padding: AppSpacing.p16,
        decoration: BoxDecoration(
          color: AppColors.canvas,
          borderRadius: AppSpacing.roundedMd,
          border: Border.all(color: AppColors.borderline),
        ),
        child: Row(children: [
          Icon(AppIcons.faceOff, size: AppSpacing.lg, color: AppColors.textMuted),
          AppSpacing.hGap8,
          Expanded(
            child: Text(message,
                style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final alert = widget.alert;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (!alert.hasSnapshot)
        _unavailable('No photo was captured for this sighting.')
      else if (_photo == null)
        _unavailable('Photo service is not available here.')
      else
        FutureBuilder<Uint8List>(
          future: _photo,
          builder: (context, state) {
            if (state.connectionState != ConnectionState.done) {
              return const SizedBox(
                height: AppSpacing.xxxl,
                child: Center(child: CircularProgressIndicator()),
              );
            }
            if (state.hasError || state.data == null || state.data!.isEmpty) {
              return _unavailable(
                  'Photo unavailable. The sighting is recorded; check the evidence service and connection.');
            }
            return ClipRRect(
              borderRadius: AppSpacing.roundedMd,
              child: Image.memory(
                state.data!,
                key: Key('alert-photo-${alert.id}'),
                fit: BoxFit.contain,
                gaplessPlayback: true,
                errorBuilder: (_, __, ___) =>
                    _unavailable('Photo could not be decoded.'),
              ),
            );
          },
        ),
      if (alert.hasClip) ...[
        AppSpacing.vGap8,
        if (!_clipRequested)
          OutlinedButton.icon(
            key: Key('alert-clip-play-${alert.id}'),
            onPressed: () {
              final repo = _repository;
              if (repo == null) return;
              setState(() {
                _clipRequested = true;
                _clip = repo.getAlertClip(widget.siteId, alert.id);
              });
            },
            icon: const Icon(AppIcons.play),
            label: const Text('Play video clip'),
          )
        else
          FutureBuilder<Uint8List>(
            future: _clip,
            builder: (context, state) {
              if (state.connectionState != ConnectionState.done) {
                return const SizedBox(
                  height: AppSpacing.xxxl,
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              if (state.hasError || state.data == null || state.data!.isEmpty) {
                return _unavailable(
                    'Video clip unavailable. Check the evidence service and connection.');
              }
              return SizedBox(
                height: 220,
                child: buildClipPlayer(state.data!, 'unknown-alert-${alert.id}',
                    background: AppColors.surface),
              );
            },
          ),
      ],
    ]);
  }
}
