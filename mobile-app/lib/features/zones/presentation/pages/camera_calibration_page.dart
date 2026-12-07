import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/network/media_api.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/soft_card.dart';
import '../../domain/entities/camera_calibration.dart';
import '../../domain/entities/floor_point.dart';
import '../../domain/entities/zone.dart';
import '../cubit/camera_calibration_cubit.dart';
import '../cubit/zones_cubit.dart';
import '../widgets/floor_map_canvas.dart';

/// The minimum correspondences a homography needs (geometry.py).
const int kMinCalibrationPoints = 4;

class _CalRow {
  final int id;
  final TextEditingController imgX = TextEditingController();
  final TextEditingController imgY = TextEditingController();
  final TextEditingController floorX = TextEditingController();
  final TextEditingController floorY = TextEditingController();

  _CalRow(this.id);

  double? get imageXValue => double.tryParse(imgX.text.trim());
  double? get imageYValue => double.tryParse(imgY.text.trim());
  double? get floorXValue => double.tryParse(floorX.text.trim());
  double? get floorYValue => double.tryParse(floorY.text.trim());

  bool get isComplete =>
      imageXValue != null &&
      imageYValue != null &&
      floorXValue != null &&
      floorYValue != null;

  CalibrationPoint? toPoint() => isComplete
      ? CalibrationPoint(
          imageX: imageXValue!,
          imageY: imageYValue!,
          floor: FloorPoint(floorXValue!, floorYValue!),
        )
      : null;

  void dispose() {
    imgX.dispose();
    imgY.dispose();
    floorX.dispose();
    floorY.dispose();
  }
}

/// Per-camera floor calibration: the operator pairs points in the camera
/// image with the floor positions they show (at least 4), and the server
/// computes the homography and reports its reprojection error. Points can
/// be picked by tapping the camera frame and the floor plan, or typed.
class CameraCalibrationPage extends StatefulWidget {
  final String cameraId;
  final String siteId;
  final String cameraName;

  const CameraCalibrationPage({
    super.key,
    required this.cameraId,
    required this.siteId,
    required this.cameraName,
  });

  @override
  State<CameraCalibrationPage> createState() => _CameraCalibrationPageState();
}

class _CameraCalibrationPageState extends State<CameraCalibrationPage> {
  final List<_CalRow> _rows = [];
  int _nextRowId = 1;
  int? _selectedRowId;
  bool _rowsSeeded = false;
  String? _requestedFor;
  String? _frameEndpointRequested;
  Uint8List? _frameBytes;
  Size? _frameSize;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final row in _rows) {
      row.dispose();
    }
    super.dispose();
  }

  _CalRow _addRow() {
    final row = _CalRow(_nextRowId++);
    _rows.add(row);
    _selectedRowId = row.id;
    return row;
  }

  _CalRow get _selectedRow {
    for (final row in _rows) {
      if (row.id == _selectedRowId) return row;
    }
    return _addRow();
  }

  void _seedRows(CameraCalibration calibration) {
    if (_rowsSeeded) return;
    _rowsSeeded = true;
    for (final p in calibration.points) {
      final row = _addRow();
      row.imgX.text = _fmt(p.imageX, 1);
      row.imgY.text = _fmt(p.imageY, 1);
      row.floorX.text = _fmt(p.floor.x, 2);
      row.floorY.text = _fmt(p.floor.y, 2);
    }
    if (_rows.isEmpty) _addRow();
  }

  static String _fmt(double v, int decimals) =>
      v.toStringAsFixed(decimals).replaceFirst(RegExp(r'\.?0+$'), '');

  Future<void> _loadFrame(String endpoint) async {
    if (_frameEndpointRequested == endpoint) return;
    _frameEndpointRequested = endpoint;
    try {
      final bytes = await MediaApi(sl<IApiClient>()).getBytes(endpoint);
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      if (!mounted) return;
      setState(() {
        _frameBytes = bytes;
        _frameSize =
            Size(frame.image.width.toDouble(), frame.image.height.toDouble());
      });
    } catch (_) {
      // No frame to pick from: numeric entry still works, and the page
      // says the frame is unavailable instead of pretending otherwise.
      if (!mounted) return;
      setState(() {
        _frameBytes = null;
        _frameSize = null;
      });
    }
  }

  void _onFrameTap(Offset local, double scale) {
    final row = _selectedRow;
    setState(() {
      row.imgX.text = _fmt(local.dx / scale, 1);
      row.imgY.text = _fmt(local.dy / scale, 1);
      _error = null;
    });
  }

  void _onFloorTap(FloorPoint p) {
    final row = _selectedRow;
    setState(() {
      row.floorX.text = _fmt(p.x, 2);
      row.floorY.text = _fmt(p.y, 2);
      _error = null;
    });
  }

  Future<void> _save() async {
    final incomplete = _rows.where((r) => !r.isComplete).length;
    final points = [
      for (final r in _rows)
        if (r.toPoint() != null) r.toPoint()!
    ];
    String? error;
    if (points.length < kMinCalibrationPoints) {
      error =
          'المعايرة تحتاج $kMinCalibrationPoints نقاط مطابقة مكتملة على الأقل (لديك ${points.length}).';
    } else if (incomplete > 0) {
      error = 'توجد صفوف ناقصة — أكملها أو احذفها قبل الحفظ.';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final message =
        await context.read<CameraCalibrationCubit>().save(points);
    if (!mounted) return;
    setState(() => _saving = false);
    if (message != null) {
      setState(() => _error = message);
      return;
    }
    AppToast.show(context, 'حُفظت المعايرة وحُسبت مصفوفة التحويل.',
        icon: Icons.check_circle_outline);
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<CameraCalibrationCubit>();
    final state = cubit.state;
    final requestKey = '${widget.siteId}/${widget.cameraId}';
    if (_requestedFor != requestKey) {
      // A different camera than the one this state was built for (the
      // router reuses the page state across cameras): start over cleanly.
      _requestedFor = requestKey;
      _rowsSeeded = false;
      for (final row in _rows) {
        row.dispose();
      }
      _rows.clear();
      _selectedRowId = null;
      _frameEndpointRequested = null;
      _frameBytes = null;
      _frameSize = null;
      _error = null;
      cubit.load(widget.siteId, widget.cameraId);
    }
    CameraCalibration? calibration;
    if (state is CameraCalibrationLoaded) calibration = state.calibration;
    if (state is CameraCalibrationLoading) {
      calibration = state.calibration;
    }
    final error = state is CameraCalibrationError ? state.message : null;
    if (calibration != null) {
      _seedRows(calibration);
      final endpoint = calibration.frameEndpoint;
      if (endpoint != null) _loadFrame(endpoint);
    }
    final zonesState = context.watch<ZonesCubit>().state;
    final contextZones = zonesState is ZonesLoaded
        ? zonesState.data.zones
        : const <Zone>[];
    final completeCount = _rows.where((r) => r.isComplete).length;
    final draftFloorPoints = [
      for (final r in _rows)
        if (r.floorXValue != null && r.floorYValue != null)
          FloorPoint(r.floorXValue!, r.floorYValue!)
    ];

    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
      children: [
        Row(children: [
          IconButton(
            tooltip: 'عودة إلى الخريطة',
            onPressed: () => context.go('/zones-v2'),
            icon: const Icon(Icons.arrow_back),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              'معايرة كاميرا${widget.cameraName.isEmpty ? '' : ' — ${widget.cameraName}'}',
              style: AppTypography.displayLarge.copyWith(fontSize: 34),
            ),
          ),
        ]),
        const SizedBox(height: AppSpacing.sm),
        Text(
          'اربط $kMinCalibrationPoints نقاط على الأقل بين صورة الكاميرا وخريطة الأرضية: اضغط على اللقطة لاختيار نقطة الصورة، ثم على الخريطة لاختيار موضعها الأرضي بالمتر — أو اكتب الإحداثيات يدويًا من قياساتك في الموقع.',
          style: AppTypography.bodyMedium
              .copyWith(color: AppColors.textSecondary),
        ),
        const SizedBox(height: 16),
        if (error != null)
          SoftCard(
            padding: AppSpacing.p20,
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(error,
                      key: const Key('calibration-error'),
                      style: AppTypography.bodyMedium
                          .copyWith(color: AppColors.textSecondary)),
                  const SizedBox(height: AppSpacing.sm),
                  OutlinedButton(
                    onPressed: () =>
                        cubit.load(widget.siteId, widget.cameraId),
                    child: const Text('حاول مرة أخرى'),
                  ),
                ]),
          )
        else if (calibration == null)
          const LinearProgressIndicator()
        else ...[
          if (calibration.isCalibrated) _ResultCard(calibration: calibration),
          if (calibration.isCalibrated) const SizedBox(height: 16),
          Text('لقطة الكاميرا', style: AppTypography.titleSmall),
          const SizedBox(height: AppSpacing.sm),
          _framePanel(calibration),
          const SizedBox(height: 16),
          Text('خريطة الأرضية', style: AppTypography.titleSmall),
          const SizedBox(height: AppSpacing.sm),
          SoftCard(
            padding: AppSpacing.p16,
            child: FloorMapCanvas(
              zones: contextZones,
              draftPoints: draftFloorPoints,
              draftAsMarkers: true,
              onTapFloor: _onFloorTap,
            ),
          ),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(
              child: Text('نقاط المطابقة ($completeCount مكتملة)',
                  style: AppTypography.titleSmall),
            ),
            OutlinedButton.icon(
              onPressed: () => setState(() => _addRow()),
              icon: const Icon(Icons.add),
              label: const Text('إضافة نقطة'),
            ),
          ]),
          const SizedBox(height: AppSpacing.sm),
          for (var i = 0; i < _rows.length; i++) ...[
            _rowCard(i, _rows[i]),
            const SizedBox(height: AppSpacing.sm),
          ],
          if (_error != null) ...[
            Row(children: [
              Icon(Icons.info_outline, color: AppColors.crimson),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(_error!,
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppColors.crimson)),
              ),
            ]),
            const SizedBox(height: AppSpacing.sm),
          ],
          Row(children: [
            FilledButton.icon(
              key: const Key('calibration-save'),
              onPressed: _saving ? null : _save,
              icon: const Icon(Icons.save_outlined),
              label: Text(_saving ? 'جارٍ الحفظ…' : 'حفظ المعايرة وحساب التحويل'),
            ),
            const SizedBox(width: AppSpacing.sm),
            OutlinedButton(
              onPressed: () => context.go('/zones-v2'),
              child: const Text('إلغاء'),
            ),
          ]),
        ],
      ],
    );
  }

  Widget _framePanel(CameraCalibration calibration) {
    final bytes = _frameBytes;
    final frameSize = _frameSize;
    if (calibration.frameEndpoint == null) {
      return SoftCard(
        padding: AppSpacing.p16,
        child: Text(
          'الخادم لا يوفّر لقطة إطار لهذه الكاميرا بعد — إدخال إحداثيات الصورة يدويًا من قياساتك يعمل كما هو.',
          style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted),
        ),
      );
    }
    if (bytes == null || frameSize == null) {
      return SoftCard(
        padding: AppSpacing.p16,
        child: Text(
          'تعذّر جلب لقطة الكاميرا الآن — إدخال الإحداثيات يدويًا يعمل كما هو.',
          style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted),
        ),
      );
    }
    return SoftCard(
      padding: AppSpacing.p16,
      child: LayoutBuilder(builder: (context, constraints) {
        final displayW = constraints.maxWidth;
        final scale = displayW / frameSize.width;
        final displayH = frameSize.height * scale;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            'اضغط على اللقطة لضبط نقطة الصورة للصف المحدد.',
            style:
                AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
          ),
          const SizedBox(height: AppSpacing.sm),
          SizedBox(
            width: displayW,
            height: displayH,
            child: Stack(children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (details) => _onFrameTap(details.localPosition, scale),
                  child: Image.memory(bytes,
                      width: displayW, height: displayH, fit: BoxFit.fill),
                ),
              ),
              for (var i = 0; i < _rows.length; i++)
                if (_rows[i].imageXValue != null &&
                    _rows[i].imageYValue != null)
                  Positioned(
                    left: _rows[i].imageXValue! * scale - 11,
                    top: _rows[i].imageYValue! * scale - 11,
                    child: _FrameMarker(
                        index: i + 1, selected: _rows[i].id == _selectedRowId),
                  ),
            ]),
          ),
        ]);
      }),
    );
  }

  Widget _rowCard(int index, _CalRow row) {
    final selected = row.id == _selectedRowId;
    return SoftCard(
      padding: AppSpacing.p12,
      onTap: () => setState(() => _selectedRowId = row.id),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(selected
              ? Icons.radio_button_checked
              : Icons.radio_button_unchecked),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
              child:
                  Text('نقطة ${index + 1}', style: AppTypography.titleSmall)),
          if (row.isComplete)
            Icon(Icons.check_circle_outline, color: AppColors.textSecondary),
          IconButton(
            tooltip: 'حذف النقطة',
            onPressed: () => setState(() {
              _rows.remove(row);
              row.dispose();
              if (_selectedRowId == row.id) {
                _selectedRowId = _rows.isEmpty ? null : _rows.first.id;
              }
            }),
            icon: const Icon(Icons.delete_outline),
          ),
        ]),
        Row(children: [
          Expanded(
            child: TextField(
              controller: row.imgX,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                  labelText: 'صورة — س (px)', isDense: true),
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: TextField(
              controller: row.imgY,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                  labelText: 'صورة — ص (px)', isDense: true),
              onChanged: (_) => setState(() {}),
            ),
          ),
        ]),
        const SizedBox(height: AppSpacing.sm),
        Row(children: [
          Expanded(
            child: TextField(
              controller: row.floorX,
              keyboardType: const TextInputType.numberWithOptions(
                  decimal: true, signed: true),
              decoration: const InputDecoration(
                  labelText: 'أرضية — س (م)', isDense: true),
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: TextField(
              controller: row.floorY,
              keyboardType: const TextInputType.numberWithOptions(
                  decimal: true, signed: true),
              decoration: const InputDecoration(
                  labelText: 'أرضية — ص (م)', isDense: true),
              onChanged: (_) => setState(() {}),
            ),
          ),
        ]),
      ]),
    );
  }
}

class _FrameMarker extends StatelessWidget {
  final int index;
  final bool selected;

  const _FrameMarker({required this.index, required this.selected});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 22,
      height: 22,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: selected ? AppColors.ink : AppColors.pillInactiveBg,
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.panel, width: 1.5),
      ),
      child: Text(
        '$index',
        style: AppTypography.labelSmall.copyWith(
            color: selected ? AppColors.onInk : AppColors.textPrimary),
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  final CameraCalibration calibration;

  const _ResultCard({required this.calibration});

  @override
  Widget build(BuildContext context) {
    final repro = calibration.reprojection;
    return SoftCard(
      padding: AppSpacing.p16,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.check_circle_outline, color: AppColors.textSecondary),
          const SizedBox(width: AppSpacing.sm),
          Text('هذه الكاميرا مُعايرة', style: AppTypography.titleSmall),
        ]),
        const SizedBox(height: AppSpacing.sm),
        if (repro != null)
          Text(
            'خطأ إعادة الإسقاط: RMS ${repro.rmsM} م · أقصى خطأ ${repro.maxM} م · عبر ${repro.points} نقاط.',
            style: AppTypography.bodyMedium
                .copyWith(color: AppColors.textSecondary),
          ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          'خطأ إعادة الإسقاط هو بُعد المواضع الأرضية التي أدخلتها عن المواضع التي تحسبها المعايرة من نقاط الصورة — كلما صغُر الرقم كان تطابق الكاميرا مع الخريطة أدقّ.',
          style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
        ),
      ]),
    );
  }
}
