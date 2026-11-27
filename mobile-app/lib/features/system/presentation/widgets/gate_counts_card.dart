import 'package:flutter/material.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';
import 'heatmap_card.dart' show CameraListLoader;

typedef GateCountsLoader = Future<Map<String, dynamic>> Function(
    String siteId, int days);
typedef GateLineLoader = Future<List<double>?> Function(
    String siteId, String cameraId);
typedef GateLineSaver = Future<void> Function(
    String siteId, String cameraId, List<double>? line);

/// Parses the line the server sends ([x1, y1, x2, y2] or null).
List<double>? parseGateLine(dynamic raw) {
  if (raw is! List || raw.length != 4) return null;
  final v = [
    for (final n in raw)
      if (n is num) n.toDouble()
  ];
  return v.length == 4 ? v : null;
}

/// The normal pointing to the "in" side: the left-hand side on screen when walking from point 1 to point 2.
Offset gateInNormal(List<double> l) {
  final dx = l[2] - l[0], dy = l[3] - l[1];
  final len = Offset(dx, dy).distance;
  if (len == 0) return Offset.zero;
  return Offset(dy / len, -dx / len);
}

class _LinePainter extends CustomPainter {
  final List<Offset> points;
  final Color color;
  final Color grid;
  _LinePainter(this.points, this.color, this.grid);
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
    final p = Paint()
      ..color = color
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke;
    Offset px(Offset o) => Offset(o.dx * size.width, o.dy * size.height);
    for (final o in points) {
      canvas.drawCircle(px(o), 6, Paint()..color = color);
    }
    if (points.length == 2) {
      final a = px(points[0]), b = px(points[1]);
      canvas.drawLine(a, b, p);
      final n = gateInNormal(
          [points[0].dx, points[0].dy, points[1].dx, points[1].dy]);
      final mid = Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
      final tip = mid + Offset(n.dx, n.dy) * 28;
      canvas.drawLine(mid, tip, p);
      final back = Offset(n.dx, n.dy) * 8, side = Offset(-n.dy, n.dx) * 6;
      canvas.drawLine(tip, tip - back + side, p);
      canvas.drawLine(tip, tip - back - side, p);
    }
  }

  @override
  bool shouldRepaint(covariant _LinePainter old) => old.points != points;
}

/// People through the gate: in and out per shift and per camera, and the counting line editor.
/// Counts only: no person, no identity. Net is in minus out, the change in people inside, not a headcount.
class GateCountsCard extends StatefulWidget {
  final String? siteId;
  final GateCountsLoader? loader;
  final CameraListLoader? camerasLoader;
  final GateLineLoader? lineLoader;
  final GateLineSaver? lineSaver;
  const GateCountsCard(
      {super.key,
      required this.siteId,
      this.loader,
      this.camerasLoader,
      this.lineLoader,
      this.lineSaver});
  @override
  State<GateCountsCard> createState() => _GateCountsCardState();
}

class _GateCountsCardState extends State<GateCountsCard> {
  static const _spans = [1, 7, 30];
  int _days = 7;
  bool _loading = true, _editing = false, _saving = false, _lineLoading = false;
  String? _error, _lineError, _camera, _note;
  Map<String, dynamic>? _data;
  List<Map<String, dynamic>> _cameras = const [];
  List<Offset> _points = [];
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant GateCountsCard old) {
    super.didUpdateWidget(old);
    if (old.siteId != widget.siteId) _load();
  }

  Future<void> _load() async {
    final id = widget.siteId;
    if (id == null) return;
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = widget.loader != null
          ? await widget.loader!(id, _days)
          : Map<String, dynamic>.from(await sl<IApiClient>().get(
              '/api/v1/sites/$id/gate-counts',
              queryParams: {'days': '$_days'}) as Map);
      try {
        _cameras = await _listCameras(id); // names for the table; the ids still show if this fails
      } catch (_) {}
      if (mounted && seq == _seq) {
        setState(() {
          _data = res;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted && seq == _seq) {
        setState(() {
          _error = 'Could not load the gate counts.';
          _loading = false;
        });
      }
    }
  }

  Future<List<Map<String, dynamic>>> _listCameras(String id) async {
    if (widget.camerasLoader != null) return widget.camerasLoader!(id);
    final r = await sl<IApiClient>().get('/api/v1/sites/$id/cameras');
    return [
      for (final c in ((r is Map ? r['cameras'] : null) as List? ?? const []))
        if (c is Map) Map<String, dynamic>.from(c)
    ];
  }

  Future<void> _openEditor() async {
    final id = widget.siteId;
    if (id == null) return;
    setState(() {
      _editing = true;
      _lineLoading = true;
      _lineError = null;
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
      _cameras = cams;
      _camera ??= cams.isEmpty ? null : '${cams.first['camera_id']}';
      await _loadLine();
    } catch (_) {
      if (mounted) {
        setState(() {
          _lineError = 'Could not load the cameras.';
          _lineLoading = false;
        });
      }
    }
  }

  Future<void> _loadLine() async {
    final id = widget.siteId, cam = _camera;
    if (id == null || cam == null) {
      if (mounted) setState(() => _lineLoading = false);
      return;
    }
    setState(() {
      _lineLoading = true;
      _lineError = null;
    });
    try {
      final List<double>? line = widget.lineLoader != null
          ? await widget.lineLoader!(id, cam)
          : parseGateLine((await sl<IApiClient>()
              .get('/api/v1/sites/$id/cameras/$cam/gate-line') as Map)['line']);
      if (mounted) {
        setState(() {
          _points = line == null
              ? []
              : [Offset(line[0], line[1]), Offset(line[2], line[3])];
          _lineLoading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _lineError = 'Could not load the line.';
          _lineLoading = false;
        });
      }
    }
  }

  Future<void> _save(List<double>? line) async {
    final id = widget.siteId, cam = _camera;
    if (id == null || cam == null) return;
    setState(() {
      _saving = true;
      _lineError = null;
      _note = null;
    });
    try {
      if (widget.lineSaver != null) {
        await widget.lineSaver!(id, cam, line);
      } else if (line == null) {
        await sl<IApiClient>()
            .delete('/api/v1/sites/$id/cameras/$cam/gate-line');
      } else {
        await sl<IApiClient>().put('/api/v1/sites/$id/cameras/$cam/gate-line',
            body: {'line': line});
      }
      if (mounted) {
        setState(() {
          _saving = false;
          if (line == null) _points = [];
          _note = line == null
              ? 'Line cleared. The camera stops counting within a minute.'
              : 'Line saved. The camera starts counting within a minute.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _lineError = 'Could not save. Only an admin can set the line.';
        });
      }
    }
  }

  String _camName(String id) {
    for (final c in _cameras) {
      if ('${c['camera_id']}' == id) return '${c['name'] ?? id}';
    }
    return id;
  }

  Widget _muted(String t, {Key? key}) => Text(t,
      key: key,
      style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted));

  Widget _row(String name, int inn, int out, {Key? key}) => Padding(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Expanded(child: Text(name, style: AppTypography.bodyMedium)),
          SizedBox(
              width: 64,
              child: Text('$inn in',
                  textAlign: TextAlign.right, style: AppTypography.bodyMedium)),
          SizedBox(
              width: 70,
              child: Text('$out out',
                  textAlign: TextAlign.right, style: AppTypography.bodyMedium)),
          SizedBox(
              width: 64,
              child: Text('${inn - out >= 0 ? '+' : ''}${inn - out}',
                  textAlign: TextAlign.right,
                  style: AppTypography.bodyMedium
                      .copyWith(color: AppColors.textMuted))),
        ]),
      );

  Widget _editor() {
    if (_lineLoading) {
      return const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Center(
              child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2))));
    }
    if (_camera == null) {
      return _muted('No camera yet. Add a camera to set a counting line.',
          key: const ValueKey('gate-no-camera'));
    }
    final ready = _points.length == 2;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (_cameras.length > 1)
        DropdownButton<String>(
          key: const ValueKey('gate-camera'),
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
            _loadLine();
          },
        ),
      Text(
          'Tap two points across the doorway or gate. The arrow shows which way counts as "in".',
          style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
      const SizedBox(height: 8),
      AspectRatio(
        aspectRatio: 16 / 9,
        child: LayoutBuilder(
            builder: (context, c) => GestureDetector(
                  key: const ValueKey('gate-canvas'),
                  onTapDown: (d) {
                    final o = Offset(
                        (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0),
                        (d.localPosition.dy / c.maxHeight).clamp(0.0, 1.0));
                    setState(() =>
                        _points = _points.length >= 2 ? [o] : [..._points, o]);
                  },
                  child: CustomPaint(
                      painter: _LinePainter(
                          _points, AppColors.ink, AppColors.borderline)),
                )),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton(
          key: const ValueKey('gate-save'),
          onPressed: ready && !_saving
              ? () => _save(
                  [_points[0].dx, _points[0].dy, _points[1].dx, _points[1].dy])
              : null,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('SAVE LINE'),
        ),
        OutlinedButton(
            key: const ValueKey('gate-flip'),
            onPressed: ready && !_saving
                ? () => setState(() => _points = [_points[1], _points[0]])
                : null,
            child: const Text('SWAP IN / OUT')),
        TextButton(
            key: const ValueKey('gate-clear'),
            onPressed: _saving ? null : () => _save(null),
            child: const Text('CLEAR LINE')),
      ]),
      if (_lineError != null) ...[
        const SizedBox(height: 6),
        _muted(_lineError!, key: const ValueKey('gate-line-error')),
      ],
      if (_note != null) ...[
        const SizedBox(height: 6),
        _muted(_note!, key: const ValueKey('gate-note')),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final shifts = (_data?['shifts'] as List? ?? const []).whereType<Map>();
    final cams = (_data?['cameras'] as List? ?? const []).whereType<Map>();
    return SoftCard(
      key: const ValueKey('gate-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Gate counts', style: AppTypography.titleLarge),
              for (final d in _spans)
                ChoiceChip(
                  key: ValueKey('gate-days-$d'),
                  label: Text(d == 1 ? 'Last 24 h' : '$d days'),
                  selected: _days == d,
                  onSelected: (_) {
                    if (_days == d) return;
                    setState(() => _days = d);
                    _load();
                  },
                ),
            ]),
        const SizedBox(height: 4),
        Text(
            'People walking through the counting line of a camera. Net is in minus out: the change in people inside, not a headcount.',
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
            Expanded(child: _muted(_error!)),
            TextButton(
                key: const ValueKey('gate-retry'),
                onPressed: _load,
                child: const Text('RETRY')),
          ])
        else if (cams.isEmpty)
          _muted(
              'Nobody has been counted at a gate in this period. Set a counting line below, then people walking through it are counted.',
              key: const ValueKey('gate-empty'))
        else ...[
          if (shifts.isNotEmpty) ...[
            Text('By shift', style: AppTypography.labelLarge),
            for (final s in shifts)
              _row(
                  '${s['name']}  ${s['start']}-${s['end']}',
                  ((s['in'] as num?) ?? 0).toInt(),
                  ((s['out'] as num?) ?? 0).toInt(),
                  key: ValueKey('gate-shift-${s['shift_id']}')),
            const SizedBox(height: 10),
          ],
          Text('By camera', style: AppTypography.labelLarge),
          for (final c in cams)
            _row(
                _camName('${c['camera_id']}'),
                ((c['in'] as num?) ?? 0).toInt(),
                ((c['out'] as num?) ?? 0).toInt(),
                key: ValueKey('gate-cam-${c['camera_id']}')),
        ],
        const SizedBox(height: 12),
        if (!_editing)
          OutlinedButton(
              key: const ValueKey('gate-edit'),
              onPressed: _openEditor,
              child: const Text('SET COUNTING LINE'))
        else
          _editor(),
      ]),
    );
  }
}
