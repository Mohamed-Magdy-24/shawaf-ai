import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../theme/app_theme.dart';
import '../widgets/empty_state_view.dart';

/// Detail pages receive their record through the router when opened from a list. After a
/// reload or a pasted link that record is gone, so this resolves it again from real data:
/// first the router extra, then the already loaded cubit, then [fetch] (if given).
class DeepLink<T> extends StatefulWidget {
  final T? extra;
  final T? Function(BuildContext context) fromState;
  final Future<T?> Function(BuildContext context)? fetch;
  final bool Function(BuildContext context) stillLoading;
  final String notFoundTitle;
  final Widget Function(T value) builder;
  const DeepLink({
    super.key,
    required this.extra,
    required this.fromState,
    required this.stillLoading,
    required this.notFoundTitle,
    required this.builder,
    this.fetch,
  });

  @override
  State<DeepLink<T>> createState() => _DeepLinkState<T>();
}

class _DeepLinkState<T> extends State<DeepLink<T>> {
  Future<T?>? _fetched;

  @override
  void initState() {
    super.initState();
    if (widget.extra == null && widget.fetch != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(
              () => _fetched = widget.fetch!(context).catchError((_) => null));
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.extra != null) return widget.builder(widget.extra as T);
    final local = widget.fromState(context);
    if (local != null) return widget.builder(local);
    Widget body;
    if (_fetched != null) {
      body = FutureBuilder<T?>(
        future: _fetched,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final v = snap.data;
          return v != null ? widget.builder(v) : _missing(context);
        },
      );
    } else if (widget.stillLoading(context)) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      body = _missing(context);
    }
    return Scaffold(backgroundColor: AppColors.canvas, body: body);
  }

  Widget _missing(BuildContext context) => Scaffold(
        backgroundColor: AppColors.canvas,
        body: EmptyStateView(
          icon: Icons.search_off_rounded,
          title: widget.notFoundTitle,
          description: 'It may belong to another site or no longer exist.',
          actionLabel: 'Back to overview',
          onAction: () => context.go('/overview'),
        ),
      );
}

/// Rebuilds [child] whenever cubit [C] changes, so [DeepLink] re-reads loaded data.
class DeepLinkScope<C extends StateStreamable<Object?>>
    extends StatelessWidget {
  final Widget child;
  const DeepLinkScope({super.key, required this.child});

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<C, Object?>(builder: (_, __) => child);
}
