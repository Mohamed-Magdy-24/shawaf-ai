import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../models/models.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../auth/presentation/cubit/auth_cubit.dart';
import '../../../video/presentation/widgets/detection_overlay.dart';
import '../../../video/presentation/widgets/webrtc_viewport.dart';
import '../../domain/zone_rule.dart';
import 'zone_rule_form.dart';

/// Converts a tap inside [box] to 0..1 coordinates of the real video frame, or null when the
/// tap landed on the black letterbox bars outside the video.
Offset? tapToNormalized(Offset tap, Size box, Size video) {
  final r = containedVideoRect(box, video.width.round(), video.height.round());
  if (!r.contains(tap)) return null;
  return Offset(((tap.dx - r.left) / r.width).clamp(0.0, 1.0),
      ((tap.dy - r.top) / r.height).clamp(0.0, 1.0));
}

class _ZonePainter extends CustomPainter {
  final List<Offset> saved, draft;
  final Size video;
  const _ZonePainter(this.saved, this.draft, this.video);

  void _draw(Canvas canvas, Rect r, List<Offset> pts, Color color, bool close) {
    if (pts.isEmpty) return;
    Offset m(Offset p) =>
        Offset(r.left + p.dx * r.width, r.top + p.dy * r.height);
    final path = Path()..moveTo(m(pts[0]).dx, m(pts[0]).dy);
    for (final p in pts.skip(1)) {
      path.lineTo(m(p).dx, m(p).dy);
    }
    if (close && pts.length >= 3) {
      path.close();
      canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.18));
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    for (final p in pts) {
      canvas.drawCircle(m(p), 5, Paint()..color = color);
      canvas.drawCircle(
          m(p),
          5,
          Paint()
            ..color = AppColors.mediaForeground
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final r =
        containedVideoRect(size, video.width.round(), video.height.round());
    _draw(canvas, r, saved, AppColors.mediaForeground, true);
    _draw(canvas, r, draft, AppColors.mediaForeground.withValues(alpha: 0.65),
        draft.length >= 3);
  }

  @override
  bool shouldRepaint(covariant _ZonePainter old) => true;
}

/// Draw, save and clear the restricted zone of one camera on the live video. The zone is stored
/// per camera in the database and pushed to the running worker. No zone = no intrusion alerts.
class ZoneEditor extends StatefulWidget {
  final Camera camera;

  /// Replaces the live player (tests only). Must report the video size through the notifier.
  final Widget Function(BuildContext, ValueNotifier<Size?>)? playerBuilder;

  /// Reports how many corners are drawn but not saved yet, so the page can warn before leaving.
  final ValueNotifier<int>? unsavedPoints;
  /// Whether video really plays. Created by the editor when null (tests pass their own).
  final ValueNotifier<bool>? liveState;
  const ZoneEditor(
      {super.key,
      required this.camera,
      this.playerBuilder,
      this.unsavedPoints,
      this.liveState});
  @override
  State<ZoneEditor> createState() => _ZoneEditorState();
}

class _ZoneEditorState extends State<ZoneEditor> {
  final ValueNotifier<Size?> _video = ValueNotifier<Size?>(null);
  /// Drawing needs a live picture: false while the video is connecting or down.
  late final ValueNotifier<bool> _live = widget.liveState ?? ValueNotifier<bool>(widget.playerBuilder != null);
  List<Offset> _saved = [];
  final List<Offset> _draft = [];
  ZoneRule _rule = const ZoneRule();
  int _formVersion = 0;
  bool _loading = true, _busy = false;
  String? _message;

  String get _path =>
      '/api/v1/sites/${widget.camera.siteId}/cameras/${widget.camera.id}/zone';

  @override
  void initState() {
    super.initState();
    _video.addListener(() => mounted ? setState(() {}) : null);
    _live.addListener(_onLive);
    _load();
    widget.unsavedPoints?.value = 0;
  }

  void _onLive() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _live.removeListener(_onLive);
    widget.unsavedPoints?.value = 0;
    _video.dispose();
    if (widget.liveState == null) _live.dispose();
    super.dispose();
  }

  List<Offset> _parse(dynamic res) => [
        if (res is Map)
          for (final p in (res['polygon'] as List? ?? const []))
            if (p is List && p.length == 2)
              Offset((p[0] as num).toDouble(), (p[1] as num).toDouble())
      ];

  Future<void> _load() async {
    try {
      final res = await sl<IApiClient>().get(_path);
      if (mounted) {
        setState(() {
          _saved = _parse(res);
          if (_saved.isNotEmpty && res is Map) {
            _rule = ZoneRule.fromJson(res['rule']);
            _formVersion++;
          }
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted)
        setState(() {
          _loading = false;
          _message = 'Could not load the saved zone: $e';
        });
    }
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final res = await sl<IApiClient>().put(_path, body: {
        'polygon': [
          for (final p in _draft) [p.dx, p.dy]
        ],
        ..._rule.toJson(),
      });
      final worker = res is Map ? res['worker'] : null;
      if (!mounted) return;
      setState(() {
        _saved = List.of(_draft);
        _draft.clear();
        widget.unsavedPoints?.value = 0;
        _message = worker == 'applied_to_running_camera'
            ? 'Zone saved and applied to the running camera.'
            : 'Zone saved. It applies when inference is started for this camera.';
      });
    } catch (e) {
      if (mounted) setState(() => _message = 'Zone was NOT saved: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await sl<IApiClient>().delete(_path);
      if (mounted)
        setState(() {
          _saved = [];
          _draft.clear();
          _message =
              'Zone removed. No intrusion alerts will be raised for this camera.';
        });
    } catch (e) {
      if (mounted) setState(() => _message = 'Zone was NOT removed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<AuthCubit, AuthState>(builder: (context, auth) {
      final canEdit = auth is AuthAuthenticated &&
          (auth.role == 'admin' || auth.role == 'operator');
      final video = _video.value;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Restricted zone',
            style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Text(_loading
            ? 'Loading saved zone...'
            : _saved.isEmpty
                ? 'No zone drawn: NO intrusion alerts are raised for this camera. ${canEdit ? 'Click on the video to place the corners of the area, then SAVE ZONE.' : 'An admin or operator can draw one.'}'
                : 'A zone is saved (white outline on the video). Anyone whose feet are inside it raises an intrusion alert.'),
        const SizedBox(height: 8),
        AspectRatio(
          aspectRatio: 16 / 9,
          child: LayoutBuilder(builder: (context, c) {
            final box = Size(c.maxWidth, c.maxHeight);
            return Stack(fit: StackFit.expand, children: [
              widget.playerBuilder != null
                  ? widget.playerBuilder!(context, _video)
                  : WebRtcViewport(
                      key: ValueKey('zone-${widget.camera.id}'),
                      camera: widget.camera,
                      streamProfile: 'sub',
                      showBoundingBoxes: false,
                      showTelemetryHud: false,
                      videoSize: _video,
                      liveState: _live),
              if (video != null)
                IgnorePointer(
                    child: CustomPaint(
                        painter: _ZonePainter(_saved, _draft, video))),
              if (canEdit && !_live.value)
                IgnorePointer(
                    child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Container(
                            key: const ValueKey('zone-draw-paused'),
                            margin: const EdgeInsets.all(8),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            color: AppColors.mediaScrim,
                            child: Text('Video is not playing. Drawing is paused until it is back.',
                                style: AppTypography.overlayTag)))),
              if (canEdit && _live.value)
                GestureDetector(
                  key: const ValueKey('zone-draw-surface'),
                  behavior: HitTestBehavior.translucent,
                  onTapUp: (d) {
                    final v = _video.value;
                    if (v == null) return;
                    final p = tapToNormalized(d.localPosition, box, v);
                    if (p != null && _draft.length < 64) {
                      setState(() => _draft.add(p));
                      widget.unsavedPoints?.value = _draft.length;
                    }
                  },
                ),
            ]);
          }),
        ),
        const SizedBox(height: 8),
        if (canEdit && (_draft.isNotEmpty || _saved.isNotEmpty))
          Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ZoneRuleForm(
                  key: ValueKey('rule-form-$_formVersion'),
                  initial: _rule,
                  onChanged: (r) => setState(() => _rule = r))),
        if (canEdit)
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton(
                onPressed: _busy || _draft.isEmpty
                    ? null
                    : () {
                        setState(() => _draft.removeLast());
                        widget.unsavedPoints?.value = _draft.length;
                      },
                child: const Text('Undo point')),
            OutlinedButton(
                onPressed: _busy || _draft.isEmpty
                    ? null
                    : () {
                        setState(_draft.clear);
                        widget.unsavedPoints?.value = 0;
                      },
                child: const Text('Clear drawing')),
            ElevatedButton(
                onPressed:
                    _busy || _draft.length < 3 || !_rule.isValid ? null : _save,
                child: Text(_busy
                    ? 'SAVING...'
                    : 'SAVE ZONE (${_draft.length} points)')),
            OutlinedButton(
                onPressed: _busy || _saved.isEmpty ? null : _remove,
                child: const Text('Remove saved zone')),
          ]),
        if (canEdit && _draft.length >= 3 && !_rule.isValid)
          const Text(
              'Give the zone a name and at least one active day to save it.'),
        if (canEdit && video == null)
          const Text('Waiting for the video before points can be placed.'),
        if (_draft.isNotEmpty)
          const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                  'NOT SAVED YET. No alerts are raised until you press SAVE ZONE.',
                  style: TextStyle(fontWeight: FontWeight.bold))),
        if (_message != null)
          Padding(
              padding: const EdgeInsets.only(top: 6), child: Text(_message!)),
      ]);
    });
  }
}
