part of 'alert_detail_page.dart';

class ViolationSnapshot extends StatefulWidget {
  final SurveillanceEvent event;
  const ViolationSnapshot({super.key, required this.event});
  @override
  State<ViolationSnapshot> createState() => _ViolationSnapshotState();
}

/// Keeps the last few snapshots in memory so reopening a violation shows its image at once.
/// Newest last; the oldest is dropped when the limit is reached. Cleared with the process, never saved to disk.
class SnapshotMemory {
  static const int capacity = 24;
  static final Map<String, Future<Uint8List>> _byViolation = {};

  static Future<Uint8List> load(String violationId, Future<List<int>> Function() fetch) {
    final hit = _byViolation.remove(violationId);
    if (hit != null) {
      _byViolation[violationId] = hit;
      return hit;
    }
    final pending = fetch().then(Uint8List.fromList);
    _byViolation[violationId] = pending;
    pending.catchError((_) {
      _byViolation.remove(violationId);
      return Uint8List(0);
    });
    while (_byViolation.length > capacity) {
      _byViolation.remove(_byViolation.keys.first);
    }
    return pending;
  }

  static void clear() => _byViolation.clear();
}

class _ViolationSnapshotState extends State<ViolationSnapshot> {
  Future<Uint8List>? _image;
  @override
  void initState() {
    super.initState();
    if ((widget.event.snapshotUrl ?? '').isNotEmpty &&
        sl.isRegistered<ApiService>()) {
      _image = SnapshotMemory.load(widget.event.id,
          () => sl<ApiService>().getViolationSnapshot(widget.event.id));
    }
  }

  Uint8List? _bytes;

  Future<void> _download() async {
    final api = sl<ApiService>();
    final data =
        await api.getViolationSnapshot(widget.event.id, download: true);
    final name = 'violation-${widget.event.id}-snapshot.jpg';
    final where = await api.saveExportFile(name, data);
    if (mounted) {
      AppToast.show(context, 'Snapshot downloaded: $where',
          icon: Icons.check_circle_outline);
    }
  }

  void _enlarge() {
    final data = _bytes;
    if (data == null) return;
    showAppDialog<void>(
      context: context,
      builder: (ctx) => SnapshotLightbox(
          bytes: data, onDownload: _download),
    );
  }

  @override
  Widget build(BuildContext context) => SizedBox(
      height: _image == null ? 96 : 220,
      width: double.infinity,
      child: _image == null
          ? const Center(
              child: Text('No snapshot available for this violation'))
          : FutureBuilder<Uint8List>(
              future: _image,
              builder: (context, state) {
                if (state.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (state.hasError || state.data == null) {
                  return const Center(
                      child: Text(
                          'Snapshot unavailable. Check the evidence file and connection.'));
                }
                _bytes = state.data;
                return Stack(children: [
                  Positioned.fill(
                      child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _enlarge,
                    child: LayoutBuilder(builder: (context, constraints) {
                      // Resize-decode to the size the preview actually shows
                      // (layout size x pixel density), like the employee
                      // photo — not the camera's full resolution. The
                      // lightbox keeps the full-res decode for pinch zoom.
                      final density = MediaQuery.devicePixelRatioOf(context);
                      final w = constraints.maxWidth;
                      final h = constraints.maxHeight;
                      return Image.memory(state.data!,
                          fit: BoxFit.contain,
                          gaplessPlayback: true,
                          cacheWidth: w.isFinite && w > 0
                              ? (w * density).round()
                              : null,
                          cacheHeight: h.isFinite && h > 0
                              ? (h * density).round()
                              : null,
                          errorBuilder: (_, __, ___) => const Center(
                              child: Text('Snapshot could not be decoded')));
                    }),
                  )),
                  Positioned(
                      top: 6,
                      right: 6,
                      child: Row(children: [
                        _EvidenceButton(
                            key: const Key('snapshot-enlarge'),
                            icon: Icons.open_in_full,
                            label: 'ENLARGE',
                            onPressed: () async => _enlarge()),
                        const SizedBox(width: 6),
                        _EvidenceButton(
                            key: const Key('snapshot-download'),
                            icon: Icons.download,
                            label: 'Download',
                            onPressed: _download),
                      ])),
                ]);
              }));
}

/// Small outlined action with a busy state. Black and white only.
class _EvidenceButton extends StatefulWidget {
  final IconData icon;
  final String label;
  final Future<void> Function() onPressed;
  const _EvidenceButton(
      {super.key,
      required this.icon,
      required this.label,
      required this.onPressed});
  @override
  State<_EvidenceButton> createState() => _EvidenceButtonState();
}

class _EvidenceButtonState extends State<_EvidenceButton> {
  bool _busy = false;
  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      await widget.onPressed();
    } catch (_) {
      if (mounted) {
        AppToast.show(context,
            '${widget.label[0]}${widget.label.substring(1).toLowerCase()} failed. Check the connection and try again.',
            icon: Icons.error_outline);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
        onPressed: _busy ? null : _run,
        style: OutlinedButton.styleFrom(
            visualDensity: VisualDensity.compact,
            backgroundColor: Theme.of(context).colorScheme.surface),
        icon: _busy
            ? const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 2))
            : Icon(widget.icon, size: 14),
        label: Text(widget.label),
      );
}

/// Full-window view of the snapshot: pinch or scroll to zoom, Esc or the close button to leave.
class SnapshotLightbox extends StatelessWidget {
  final Uint8List bytes;
  final Future<void> Function() onDownload;
  const SnapshotLightbox({super.key, required this.bytes, required this.onDownload});
  @override
  Widget build(BuildContext context) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.of(context).pop()
        },
        child: Focus(
          autofocus: true,
          child: Material(
            color: Colors.black,
            child: Stack(children: [
              Positioned.fill(
                  child: InteractiveViewer(
                      maxScale: 6,
                      child: Center(
                          child: Image.memory(bytes, fit: BoxFit.contain)))),
              Positioned(
                  top: 12,
                  right: 12,
                  child: Row(children: [
                    _EvidenceButton(
                        key: const Key('lightbox-download'),
                        icon: Icons.download,
                        label: 'Download',
                        onPressed: onDownload),
                    const SizedBox(width: 6),
                    OutlinedButton.icon(
                      key: const Key('lightbox-close'),
                      onPressed: () => Navigator.of(context).pop(),
                      style: OutlinedButton.styleFrom(
                          backgroundColor: Colors.black,
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white)),
                      icon: const Icon(Icons.close, size: 14),
                      label: const Text('Close (Esc)'),
                    ),
                  ])),
            ]),
          ),
        ),
      );
}

/// Loads the recorded clip for a violation through the authenticated API and plays it.
class ViolationClip extends StatefulWidget {
  final String eventId;
  const ViolationClip({super.key, required this.eventId});
  @override
  State<ViolationClip> createState() => _ViolationClipState();
}

const double _clipPlayerHeight = 366;
const double _emptyClipHeight = 120;
const EdgeInsets _emptyClipPadding = EdgeInsets.symmetric(vertical: 32);

class _ViolationClipState extends State<ViolationClip> {
  Future<List<int>?>? _clip;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _clip = sl.isRegistered<ApiService>()
        ? sl<ApiService>().getViolationClip(widget.eventId)
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final clip = _clip;
    return SizedBox(
      width: double.infinity,
      child: clip == null
          ? const Padding(padding: _emptyClipPadding, child: Center(child: Text('Clip service not available')))
          : FutureBuilder<List<int>?>(
              future: clip,
              builder: (context, state) {
                if (state.connectionState != ConnectionState.done) {
                  return const SizedBox(height: _emptyClipHeight, child: Center(child: CircularProgressIndicator()));
                }
                Widget retry(String msg) => Padding(
                    padding: _emptyClipPadding,
                    child: Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(msg, textAlign: TextAlign.center),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () => setState(_load),
                          icon: const Icon(Icons.refresh, size: 14),
                          label: const Text('Check again'),
                        ),
                      ]),
                    ));
                if (state.hasError) {
                  return retry(
                      'Clip could not be loaded. Check the connection.');
                }
                final data = state.data;
                if (data == null) {
                  return retry(
                      'No clip yet. It is saved when the person leaves the zone (up to 90 s), '
                      'and older alerts have none.');
                }
                return SizedBox(height: _clipPlayerHeight, child: Column(children: [
                  Expanded(
                      child: buildClipPlayer(
                          Uint8List.fromList(data), widget.eventId,
                          background: AppColors.surface)),
                  const SizedBox(height: 8),
                  Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                    _EvidenceButton(
                      key: const Key('clip-fullscreen'),
                      icon: Icons.fullscreen,
                      label: 'Full screen',
                      onPressed: () async {
                        if (!enterClipFullscreen(widget.eventId) && mounted) {
                          AppToast.show(
                              context, 'Full screen needs the web app.',
                              icon: Icons.info_outline);
                        }
                      },
                    ),
                    const SizedBox(width: 6),
                    _EvidenceButton(
                      key: const Key('clip-download'),
                      icon: Icons.download,
                      label: 'Download',
                      onPressed: () async {
                        final api = sl<ApiService>();
                        final bytes = await api.getViolationClip(widget.eventId,
                            download: true);
                        if (bytes == null) throw Exception('clip missing');
                        final where = await api.saveExportFile(
                            'violation-${widget.eventId}-clip.mp4', bytes);
                        if (context.mounted) {
                          AppToast.show(context, 'Clip downloaded: $where',
                              icon: Icons.check_circle_outline);
                        }
                      },
                    ),
                  ]),
                ]));
              }),
    );
  }
}
