part of 'alert_detail_page.dart';

class ViolationSnapshot extends StatefulWidget {
  final SurveillanceEvent event;
  const ViolationSnapshot({super.key, required this.event});
  @override
  State<ViolationSnapshot> createState() => _ViolationSnapshotState();
}
class _ViolationSnapshotState extends State<ViolationSnapshot> {
  Future<List<int>>? _image;
  @override
  void initState() {
    super.initState();
    if ((widget.event.snapshotUrl ?? '').isNotEmpty && sl.isRegistered<ApiService>()) {
      _image = sl<ApiService>().getViolationSnapshot(widget.event.id);
    }
  }
  @override
  Widget build(BuildContext context) => SizedBox(height: 220, width: double.infinity,
    child: _image == null ? const Center(child: Text('No snapshot available for this violation'))
      : FutureBuilder<List<int>>(future: _image, builder: (context, state) {
        if (state.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        if (state.hasError || state.data == null) return const Center(child: Text('Snapshot unavailable. Check the evidence file and connection.'));
        return Image.memory(Uint8List.fromList(state.data!), fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => const Center(child: Text('Snapshot could not be decoded')));
      }));
}

/// Loads the recorded clip for a violation through the authenticated API and plays it.
class ViolationClip extends StatefulWidget {
  final String eventId;
  const ViolationClip({super.key, required this.eventId});
  @override
  State<ViolationClip> createState() => _ViolationClipState();
}

class _ViolationClipState extends State<ViolationClip> {
  Future<List<int>?>? _clip;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _clip = sl.isRegistered<ApiService>() ? sl<ApiService>().getViolationClip(widget.eventId) : null;
  }

  @override
  Widget build(BuildContext context) {
    final clip = _clip;
    return SizedBox(
      height: 320,
      width: double.infinity,
      child: clip == null
          ? const Center(child: Text('Clip service not available'))
          : FutureBuilder<List<int>?>(
              future: clip,
              builder: (context, state) {
                if (state.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                Widget retry(String msg) => Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(msg, textAlign: TextAlign.center),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () => setState(_load),
                          icon: const Icon(Icons.refresh, size: 14),
                          label: const Text('CHECK AGAIN'),
                        ),
                      ]),
                    );
                if (state.hasError) return retry('Clip could not be loaded. Check the connection.');
                final data = state.data;
                if (data == null) {
                  return retry('No clip yet. It is saved when the person leaves the zone (up to 90 s), '
                      'and older alerts have none.');
                }
                return buildClipPlayer(Uint8List.fromList(data), widget.eventId);
              }),
    );
  }
}
