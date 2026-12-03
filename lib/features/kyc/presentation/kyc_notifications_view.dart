import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/di/inject.dart';
import '../data/kyc_models.dart';
import '../data/kyc_service.dart';
import 'kyc_theme.dart';
import 'widgets/kyc_notification_card.dart';

const _fallbackMessage = 'Something went wrong. Please try again.';

String _messageFor(Object e) =>
    e is KycApiException && e.message.isNotEmpty ? e.message : _fallbackMessage;

KycNotification _withReadAt(KycNotification n, DateTime? readAt) =>
    KycNotification(
      id: n.id,
      kind: n.kind,
      title: n.title,
      body: n.body,
      createdAt: n.createdAt,
      readAt: readAt,
    );

/// Paginated KYC updates, shown as compact cards with a two-line preview.
/// Tapping a card opens the whole message and marks it read.
class KycNotificationsView extends StatefulWidget {
  const KycNotificationsView({super.key, this.service, this.clock});

  /// For tests. Defaults to the registered [KycService].
  final KycService? service;

  /// For tests. Defaults to [DateTime.now]; used for "Yesterday" and the like.
  final DateTime Function()? clock;

  @override
  State<KycNotificationsView> createState() => _KycNotificationsViewState();
}

class _KycNotificationsViewState extends State<KycNotificationsView> {
  late final KycService _service = widget.service ?? getIt<KycService>();

  List<KycNotification> _items = const [];
  int _page = 0;
  int _totalPages = 0;
  bool _loading = true;
  String? _error;
  bool _loadingMore = false;
  String? _moreError;
  int _generation = 0;

  bool get _hasMore => _page < _totalPages;

  @override
  void initState() {
    super.initState();
    unawaited(_loadFirst());
  }

  Future<void> _loadFirst({bool spinner = true}) async {
    final gen = ++_generation;
    if (spinner) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final page = await _service.listNotifications(page: 1);
      if (!mounted || gen != _generation) return;
      setState(() {
        _items = [...page.items];
        _page = 1;
        _totalPages = page.totalPages;
        _loading = false;
        _error = null;
        _loadingMore = false;
        _moreError = null;
      });
    } catch (e) {
      if (!mounted || gen != _generation) return;
      final message = _messageFor(e);
      setState(() {
        _loading = false;
        // A load-more dropped by this refresh must not leave the footer
        // spinning; the footer starts it again.
        _loadingMore = false;
        if (_items.isEmpty) _error = message;
      });
      if (_items.isNotEmpty) _showSnack(message);
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _moreError != null || !_hasMore) return;
    final gen = _generation;
    final next = _page + 1;
    setState(() => _loadingMore = true);
    try {
      final page = await _service.listNotifications(page: next);
      if (!mounted || gen != _generation) return;
      final known = {for (final n in _items) n.id};
      setState(() {
        _items = [
          ..._items,
          for (final n in page.items)
            if (!known.contains(n.id)) n,
        ];
        _page = next;
        _totalPages = page.totalPages;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _loadingMore = false;
        _moreError = _messageFor(e);
      });
    }
  }

  void _retryMore() {
    setState(() => _moreError = null);
    unawaited(_loadMore());
  }

  void _replace(String id, KycNotification Function(KycNotification) change) {
    setState(() {
      _items = [for (final n in _items) n.id == id ? change(n) : n];
    });
  }

  Future<void> _markRead(KycNotification n) async {
    if (n.isRead) return;
    _replace(n.id, (cur) => _withReadAt(cur, DateTime.now().toUtc()));
    try {
      await _service.markRead(n.id);
    } catch (_) {
      if (!mounted) return;
      _replace(n.id, (cur) => _withReadAt(cur, null));
      _showSnack('Could not mark this update as read. Please try again.');
    }
  }

  void _showSnack(String text) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = kycTheme(Theme.of(context));
    return Theme(
      data: theme,
      child: Scaffold(
        backgroundColor: theme.scaffoldBackgroundColor,
        appBar: AppBar(title: const Text('Updates')),
        body: Builder(builder: _body),
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return KycMessage(
        icon: Icons.cloud_off_outlined,
        text: _error!,
        action: FilledButton(
          onPressed: () => unawaited(_loadFirst()),
          child: const Text('Try again'),
        ),
      );
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return RefreshIndicator(
      onRefresh: () => _loadFirst(spinner: false),
      child: LayoutBuilder(builder: (context, constraints) {
        final side = ((constraints.maxWidth - kycMaxContentWidth) / 2)
            .clamp(0.0, double.infinity);
        if (_items.isEmpty) {
          return ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(side + 24, 96, side + 24, 32),
            children: [
              Center(
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.08),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.notifications_none_rounded,
                      size: 36, color: scheme.primary),
                ),
              ),
              const SizedBox(height: 20),
              Text("You're all caught up",
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text('No new updates at the moment. Pull down to check again.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge
                      ?.copyWith(fontSize: 16, color: scheme.onSurfaceVariant)),
            ],
          );
        }
        final now = (widget.clock ?? DateTime.now)();
        return ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(side + 12, 12, side + 12, 32),
          itemCount: _items.length + (_hasMore ? 1 : 0),
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (context, i) {
            if (i < _items.length) {
              final n = _items[i];
              return KycNotificationCard(
                key: ValueKey(n.id),
                notification: n,
                now: now,
                onRead: () => unawaited(_markRead(n)),
              );
            }
            return _footer(context);
          },
        );
      }),
    );
  }

  Widget _footer(BuildContext context) {
    final theme = Theme.of(context);
    if (_moreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Text(_moreError!,
                  style: theme.textTheme.bodyLarge?.copyWith(
                      fontSize: 16, color: theme.colorScheme.onSurfaceVariant)),
            ),
            const SizedBox(width: 8),
            TextButton(onPressed: _retryMore, child: const Text('Try again')),
          ],
        ),
      );
    }
    if (!_loadingMore) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadMore());
      });
    }
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 16),
      child: Center(child: CircularProgressIndicator()),
    );
  }
}
