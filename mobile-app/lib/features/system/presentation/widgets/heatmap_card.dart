import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';

typedef HeatmapLoader = Future<Map<String, dynamic>> Function(
    String siteId, String cameraId, int days);
typedef CameraListLoader = Future<List<Map<String, dynamic>>> Function(
    String siteId);

/// Grid of counts to opacity steps 0..1 (sqrt keeps a few busy cells from hiding the rest). Empty when nothing was counted.
List<List<double>> heatLevels(Map<String, dynamic> data) {
  final w = (data['grid_w'] as num?)?.toInt() ?? 0,
      h = (data['grid_h'] as num?)?.toInt() ?? 0;
  final peak = ((data['peak_hits'] as num?) ?? 0).toDouble();
  final g = List.generate(h, (_) => List<double>.filled(w, 0));
  if (peak <= 0) return g;
  for (final c in (data['cells'] as List? ?? const []).whereType<Map>()) {
    final x = (c['x'] as num?)?.toInt() ?? -1,
        y = (c['y'] as num?)?.toInt() ?? -1;
    if (x < 0 || y < 0 || x >= w || y >= h) continue;
    final v = ((c['hits'] as num?) ?? 0).toDouble() / peak;
    g[y][x] = v <= 0 ? 0 : (v > 1 ? 1 : v);
  }
  return g;
}

class _HeatPainter extends CustomPainter {
  final List<List<double>> levels;
  final Color color;
  final Color lines;
  _HeatPainter(this.levels, this.color, this.lines);
  @override
  void paint(Canvas canvas, Size size) {
    final h = levels.length;
    if (h == 0) return;
    final w = levels[0].length;
    final cw = size.width / w, ch = size.height / h;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final v = levels[y][x];
        if (v <= 0) continue;
        // Square root so a quiet corner still shows next to a busy aisle.
        final a = 0.12 + 0.88 * (v <= 0 ? 0 : math.sqrt(v));
        canvas.drawRect(Rect.fromLTWH(x * cw, y * ch, cw + 0.5, ch + 0.5),
            Paint()..color = color.withValues(alpha: a));
      }
    }
    canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..color = lines
          ..style = PaintingStyle.stroke);
  }

  @override
  bool shouldRepaint(covariant _HeatPainter old) => old.levels != levels;
}

/// Where people stand in a camera's picture over the last days. Counts of places only: no person, no identity.
class HeatmapCard extends StatefulWidget {
  final String? siteId;
  final HeatmapLoader? loader;
  final CameraListLoader? camerasLoader;
  const HeatmapCard(
      {super.key, required this.siteId, this.loader, this.camerasLoader});
  @override
  State<HeatmapCard> createState() => _HeatmapCardState();
}

class _HeatmapCardState extends State<HeatmapCard> {
  static const _spans = [1, 7, 30];
  int _days = 7;
  bool _loading = true;
  String? _error, _camera;
  List<Map<String, dynamic>> _cameras = const [];
  Map<String, dynamic>? _data;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load(reloadCameras: true);
  }

  @override
  void didUpdateWidget(covariant HeatmapCard old) {
    super.didUpdateWidget(old);
    if (old.siteId != widget.siteId) _load(reloadCameras: true);
  }

  Future<List<Map<String, dynamic>>> _listCameras(String id) async {
    if (widget.camerasLoader != null) return widget.camerasLoader!(id);
    final r = await sl<IApiClient>().get('/api/v1/sites/$id/cameras');
    return [
      for (final c in ((r is Map ? r['cameras'] : null) as List? ?? const []))
        if (c is Map) Map<String, dynamic>.from(c)
    ];
  }

  Future<void> _load({bool reloadCameras = false}) async {
    final id = widget.siteId;
    if (id == null) return;
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (reloadCameras) {
        _cameras = await _listCameras(id);
        if (_camera == null || !_cameras.any((c) => c['camera_id'] == _camera))
          _camera = _cameras.isEmpty ? null : '${_cameras.first['camera_id']}';
      }
      Map<String, dynamic>? res;
      if (_camera != null) {
        res = widget.loader != null
            ? await widget.loader!(id, _camera!, _days)
            : Map<String, dynamic>.from(await sl<IApiClient>().get(
                '/api/v1/sites/$id/cameras/$_camera/heatmap',
                queryParams: {'days': '$_days'}) as Map);
      }
      if (mounted && seq == _seq)
        setState(() {
          _data = res;
          _loading = false;
        });
    } catch (_) {
      if (mounted && seq == _seq)
        setState(() {
          _error = 'Could not load the heatmap.';
          _loading = false;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final levels = _data == null ? <List<double>>[] : heatLevels(_data!);
    final total = ((_data?['total_hits'] as num?) ?? 0).toInt();
    final gw = (_data?['grid_w'] as num?)?.toInt() ?? 32,
        gh = (_data?['grid_h'] as num?)?.toInt() ?? 18;
    return SoftCard(
      key: const ValueKey('heatmap-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Where people stand', style: AppTypography.titleLarge),
              for (final d in _spans)
                ChoiceChip(
                  key: ValueKey('heat-days-$d'),
                  label: Text(d == 1 ? 'Last 24 h' : '$d days'),
                  selected: _days == d,
                  onSelected: (_) {
                    if (_days == d) return;
                    setState(() => _days = d);
                    _load();
                  },
                ),
              if (_cameras.length > 1)
                DropdownButton<String>(
                  key: const ValueKey('heat-camera'),
                  value: _camera,
                  items: [
                    for (final c in _cameras)
                      DropdownMenuItem(
                          value: '${c['camera_id']}',
                          child: Text('${c['name'] ?? c['camera_id']}'))
                  ],
                  onChanged: (v) {
                    if (v == null || v == _camera) return;
                    setState(() => _camera = v);
                    _load();
                  },
                ),
            ]),
        const SizedBox(height: 4),
        Text(
            'Darker areas are where people stood more often in the camera picture. Places only, never who.',
            style:
                AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
        const SizedBox(height: 14),
        if (_loading && _data == null)
          const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                  child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))))
        else if (_error != null)
          Row(children: [
            Expanded(
                child: Text(_error!,
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppColors.textMuted))),
            TextButton(
                key: const ValueKey('heat-retry'),
                onPressed: () => _load(reloadCameras: true),
                child: const Text('RETRY')),
          ])
        else if (_camera == null)
          Text(
              'No camera yet. Add a camera and run inference to see where people stand.',
              key: const ValueKey('heat-no-camera'),
              style:
                  AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))
        else if (total <= 0)
          Text('Nobody has been counted on this camera in this period yet.',
              key: const ValueKey('heat-empty'),
              style:
                  AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))
        else
          AspectRatio(
            aspectRatio: gw / gh,
            child: CustomPaint(
                key: const ValueKey('heat-grid'),
                painter:
                    _HeatPainter(levels, AppColors.ink, AppColors.borderline)),
          ),
      ]),
    );
  }
}
