import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_theme.dart';
import '../../domain/repositories/learning_repository.dart';

/// The evidence frame for one queued detection, resize-decoded to the size it
/// is actually shown at, the same discipline as the violation snapshot.
class LearningSnapshot extends StatefulWidget {
  final String itemId;

  const LearningSnapshot({super.key, required this.itemId});

  @override
  State<LearningSnapshot> createState() => _LearningSnapshotState();
}

class _LearningSnapshotState extends State<LearningSnapshot> {
  Future<Uint8List>? _image;

  @override
  void initState() {
    super.initState();
    if (sl.isRegistered<ILearningRepository>()) {
      _image = sl<ILearningRepository>().getReviewSnapshot(widget.itemId);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 168,
      width: double.infinity,
      child: _image == null
          ? Center(
              child: Text('No snapshot available for this detection',
                  style: AppTypography.bodySmall))
          : FutureBuilder<Uint8List>(
              future: _image,
              builder: (context, state) {
                if (state.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (state.hasError || state.data == null) {
                  return Center(
                      child: Text(
                          'Snapshot unavailable. Check the evidence file and connection.',
                          style: AppTypography.bodySmall));
                }
                return LayoutBuilder(builder: (context, constraints) {
                  final density = MediaQuery.devicePixelRatioOf(context);
                  final w = constraints.maxWidth;
                  final h = constraints.maxHeight;
                  return Image.memory(
                    state.data!,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                    cacheWidth:
                        w.isFinite && w > 0 ? (w * density).round() : null,
                    cacheHeight:
                        h.isFinite && h > 0 ? (h * density).round() : null,
                    errorBuilder: (_, __, ___) => Center(
                        child: Text('Snapshot could not be decoded',
                            style: AppTypography.bodySmall)),
                  );
                });
              },
            ),
    );
  }
}
