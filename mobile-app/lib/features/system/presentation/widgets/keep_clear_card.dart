import 'package:flutter/material.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';
import 'heatmap_card.dart' show CameraListLoader;

typedef KeepClearLoader = Future<List<Offset>?> Function(
    String siteId, String cameraId);
typedef KeepClearSaver = Future<void> Function(
    String siteId, String cameraId, List<Offset>? area);

const int maxKeepClearCorners = 12;

/// Parses the area the server sends (a list of [x, y] corners, or null).
List<Offset>? parseKeepClear(dynamic raw) {
  if (raw is! List) return null;
  final out = <Offset>[];
  for (final p in raw) {
    if (p is List && p.length == 2 && p[0] is num && p[1] is num) {
      out.add(Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()));
    }
  }
  return out.length >= 3 ? out : null;
}

class _AreaPainter extends CustomPainter {
  final List<Offset> pts;
  final Color color, grid;
  _AreaPainter(this.pts, this.color, this.grid);
  @override
  void paint(Canvas canvas, Size size) {
    final border = Paint()
      ..color = grid
      ..style = PaintingStyle.stroke;
    canvas.drawRect(Offset.zero & size, border);
    for (var i = 1; i < 4; i++) {
      canvas.drawLine(Offset(size.width * i / 4, 0),
          Offset(size.width * i / 4, size.height), border);
      canvas.drawLine(Offset(0, size.height * i / 4),
          Offset(size.width, size.height * i / 4), border);
    }
    Offset px(Offset o) => Offset(o.dx * size.width, o.dy * size.height);
    if (pts.length >= 3) {
      final path = Path()..moveTo(px(pts[0]).dx, px(pts[0]).dy);
      for (final o in pts.skip(1)) {
        path.lineTo(px(o).dx, px(o).dy);
      }
      path.close();
      canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.18));
      canvas.drawPath(
          path,
          Paint()
            ..color = color
            ..strokeWidth = 2
            ..style = PaintingStyle.stroke);
    } else if (pts.length == 2) {
      canvas.drawLine(
          px(pts[0]),
          px(pts[1]),
          Paint()
            ..color = color
            ..strokeWidth = 2);
    }
    for (final o in pts) {
      canvas.drawCircle(px(o), 5, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(covariant _AreaPainter old) => old.pts != pts;
}

/// Draw the walkway or exit that must stay free, per camera. Standing there too long raises a "blocked walkway" signal
/// once that rule is switched on in the safety card. The area is a drawing only; it stores no person.
class KeepClearCard extends StatefulWidget {
  final String? siteId;
  final CameraListLoader? camerasLoader;
  final KeepClearLoader? areaLoader;
  final KeepClearSaver? areaSaver;
  const KeepClearCard(
      {super.key,
      required this.siteId,
      this.camerasLoader,
      this.areaLoader,
      this.areaSaver});
  @override
  State<KeepClearCard> createState() => _KeepClearCardState();
}

class _KeepClearCardState extends State<KeepClearCard> {
  bool _loading = true, _saving = false;
  String? _error, _note, _camera;
  List<Map<String, dynamic>> _cameras = [];
  List<Offset> _pts = [];
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void didUpdateWidget(covariant KeepClearCard old) {
    super.didUpdateWidget(old);
    if (old.siteId != widget.siteId) {
      _camera = null;
      _init();
    }
  }

  Future<void> _init() async {
    final id = widget.siteId;
    if (id == null) return;
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
      _note = null;
    });
    try {
      final cams = widget.camerasLoader != null
          ? await widget.camerasLoader!(id)
          : [
              for (final c
                  in ((await sl<IApiClient>().get('/api/v1/sites/$id/cameras')
                          as Map)['cameras'] as List? ??
                      const []))
                if (c is Map) Map<String, dynamic>.from(c)
            ];
      if (!mounted || seq != _seq) return;
      _cameras = cams;
      _camera ??= cams.isEmpty ? null : '${cams.first['camera_id']}';
      await _loadArea(seq);
    } catch (_) {
      if (mounted && seq == _seq) {
        setState(() {
          _error = 'Could not load the cameras.';
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadArea(int seq) async {
    final id = widget.siteId, cam = _camera;
    if (id == null || cam == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final area = widget.areaLoader != null
          ? await widget.areaLoader!(id, cam)
          : parseKeepClear((await sl<IApiClient>()
                  .get('/api/v1/sites/$id/cameras/$cam/keep-clear')
              as Map)['area']);
      if (mounted && seq == _seq) {
        setState(() {
          _pts = area ?? [];
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted && seq == _seq) {
        setState(() {
          _error = 'Could not load the area.';
          _loading = false;
        });
      }
    }
  }

  Future<void> _save(List<Offset>? area) async {
    final id = widget.siteId, cam = _camera;
    if (id == null || cam == null) return;
    setState(() {
      _saving = true;
      _error = null;
      _note = null;
    });
    try {
      if (widget.areaSaver != null) {
        await widget.areaSaver!(id, cam, area);
      } else if (area == null) {
        await sl<IApiClient>()
            .delete('/api/v1/sites/$id/cameras/$cam/keep-clear');
      } else {
        await sl<IApiClient>()
            .put('/api/v1/sites/$id/cameras/$cam/keep-clear', body: {
          'area': [
            for (final o in area) [o.dx, o.dy]
          ]
        });
      }
      if (mounted) {
        setState(() {
          _saving = false;
          if (area == null) _pts = [];
          _note = area == null
              ? 'Area cleared. The camera stops watching it within a minute.'
              : 'Area saved. The camera watches it within a minute, once the rule is on.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Could not save. Only an admin can draw the area.';
        });
      }
    }
  }

  Widget _muted(String t, {Key? key}) => Text(t,
      key: key,
      style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted));

  @override
  Widget build(BuildContext context) {
    final ready = _pts.length >= 3;
    return SoftCard(
      key: const ValueKey('keepclear-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Keep-clear areas', style: AppTypography.titleLarge),
        const SizedBox(height: 4),
        Text(
            'Mark a walkway or exit that must stay free. Tap its corners on the picture grid (3 to $maxKeepClearCorners).',
            style:
                AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
        const SizedBox(height: 14),
        if (_loading)
          const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                  child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))))
        else if (_camera == null)
          _muted('No camera yet. Add a camera to draw a keep-clear area.',
              key: const ValueKey('keepclear-no-camera'))
        else ...[
          if (_cameras.length > 1)
            DropdownButton<String>(
              key: const ValueKey('keepclear-camera'),
              value: _camera,
              items: [
                for (final c in _cameras)
                  DropdownMenuItem(
                      value: '${c['camera_id']}',
                      child: Text('${c['name'] ?? c['camera_id']}'))
              ],
              onChanged: (v) {
                if (v == null || v == _camera) return;
                setState(() {
                  _camera = v;
                  _loading = true;
                });
                _loadArea(++_seq);
              },
            ),
          AspectRatio(
            aspectRatio: 16 / 9,
            child: LayoutBuilder(
                builder: (context, c) => GestureDetector(
                      key: const ValueKey('keepclear-canvas'),
                      onTapDown: (d) {
                        if (_pts.length >= maxKeepClearCorners) return;
                        final o = Offset(
                            (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0),
                            (d.localPosition.dy / c.maxHeight).clamp(0.0, 1.0));
                        setState(() => _pts = [..._pts, o]);
                      },
                      child: CustomPaint(
                          painter: _AreaPainter(
                              _pts,
                              Theme.of(context).colorScheme.onSurface,
                              AppColors.borderline)),
                    )),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton(
              key: const ValueKey('keepclear-save'),
              onPressed: ready && !_saving ? () => _save(_pts) : null,
              child: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('SAVE AREA'),
            ),
            OutlinedButton(
                key: const ValueKey('keepclear-undo'),
                onPressed: _pts.isNotEmpty && !_saving
                    ? () =>
                        setState(() => _pts = _pts.sublist(0, _pts.length - 1))
                    : null,
                child: const Text('UNDO CORNER')),
            TextButton(
                key: const ValueKey('keepclear-clear'),
                onPressed: _saving ? null : () => _save(null),
                child: const Text('CLEAR AREA')),
          ]),
          if (_error != null) ...[
            const SizedBox(height: 6),
            _muted(_error!, key: const ValueKey('keepclear-error')),
          ],
          if (_note != null) ...[
            const SizedBox(height: 6),
            _muted(_note!, key: const ValueKey('keepclear-note')),
          ],
        ],
        if (_camera == null && _error != null) ...[
          const SizedBox(height: 6),
          _muted(_error!, key: const ValueKey('keepclear-error')),
          TextButton(
              key: const ValueKey('keepclear-retry'),
              onPressed: _init,
              child: const Text('RETRY')),
        ],
      ]),
    );
  }
}
