import 'package:flutter/material.dart';

import '../../data/kyc_models.dart';
import '../kyc_card_content.dart';
import '../kyc_labels.dart';
import 'kyc_status_card.dart';

/// Icon and colour for each kind the backend sends (backend/kyc/notifications.js).
({IconData icon, KycTone tone}) kycNotificationStyle(String kind) {
  switch (kind) {
    case 'APPROVED':
      return (icon: Icons.verified_user_outlined, tone: KycTone.success);
    case 'SUBMITTED':
      return (icon: Icons.hourglass_top_rounded, tone: KycTone.info);
    case 'CORRECTION_REQUESTED':
      return (icon: Icons.edit_note_rounded, tone: KycTone.action);
    case 'WARNING':
      return (icon: Icons.warning_amber_rounded, tone: KycTone.action);
    case 'EXPIRED':
      return (icon: Icons.event_busy_outlined, tone: KycTone.action);
    case 'REJECTED':
      return (icon: Icons.gpp_bad_outlined, tone: KycTone.danger);
    case 'RESTRICTED':
      return (icon: Icons.block_rounded, tone: KycTone.danger);
    case 'NUDGE_1':
    case 'NUDGE_2':
    case 'REMINDER':
      return (icon: Icons.shield_outlined, tone: KycTone.neutral);
    default:
      return (icon: Icons.notifications_none_rounded, tone: KycTone.neutral);
  }
}

/// One update in the list. Collapsed it shows two lines of the message;
/// tapping it opens the whole message in place (and marks it read). Each card
/// keeps its own open/closed state, so opening one rebuilds only that card.
class KycNotificationCard extends StatefulWidget {
  const KycNotificationCard({
    super.key,
    required this.notification,
    required this.now,
    required this.onRead,
  });

  final KycNotification notification;
  final DateTime now;

  /// Called when an unread update is opened or tapped.
  final VoidCallback onRead;

  static const previewLines = 2;

  @override
  State<KycNotificationCard> createState() => _KycNotificationCardState();
}

class _KycNotificationCardState extends State<KycNotificationCard> {
  bool _expanded = false;

  // Kept in PageStorage so a card stays open when it scrolls out of view and
  // back, or when the list reloads with new updates on top.
  String get _storageId => 'kyc-note-${widget.notification.id}';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final saved = PageStorage.maybeOf(context)
        ?.readState(context, identifier: _storageId);
    if (saved is bool) _expanded = saved;
  }

  void _toggle(bool expandable) {
    if (!widget.notification.isRead) widget.onRead();
    if (!expandable) return;
    setState(() => _expanded = !_expanded);
    PageStorage.maybeOf(context)
        ?.writeState(context, _expanded, identifier: _storageId);
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.notification;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final unread = !n.isRead;
    final style = kycNotificationStyle(n.kind);
    final tone = kycToneColor(style.tone, theme.brightness);
    final created = n.createdAt;
    final localizations = MaterialLocalizations.of(context);
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    String time(DateTime d) =>
        localizations.formatTimeOfDay(TimeOfDay.fromDateTime(d),
            alwaysUse24HourFormat: use24h);

    final titleStyle = theme.textTheme.bodyLarge?.copyWith(
        fontSize: 16,
        fontWeight: unread ? FontWeight.w700 : FontWeight.w600,
        color: scheme.onSurface);
    final bodyStyle = theme.textTheme.bodyLarge
        ?.copyWith(fontSize: 15, height: 1.4, color: scheme.onSurfaceVariant);
    final metaStyle = theme.textTheme.bodySmall?.copyWith(
        fontSize: 13,
        fontWeight: unread ? FontWeight.w600 : FontWeight.w400,
        color: unread ? scheme.primary : scheme.onSurfaceVariant,
        fontFeatures: const [FontFeature.tabularFigures()]);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);

    return LayoutBuilder(builder: (context, constraints) {
      // Width left for the message: card padding, avatar, gaps and the
      // trailing column.
      final textWidth = (constraints.maxWidth - 16 * 2 - 40 - 12 - 28)
          .clamp(0.0, double.infinity);
      final painter = TextPainter(
        text: TextSpan(text: n.body, style: bodyStyle),
        maxLines: KycNotificationCard.previewLines,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: textWidth);
      final expandable = n.body.isNotEmpty && painter.didExceedMaxLines;
      painter.dispose();
      final open = expandable && _expanded;

      return Semantics(
        button: true,
        expanded: expandable ? open : null,
        onTapHint: expandable
            ? (open ? 'Show less' : 'Show the whole message')
            : (unread ? 'Mark as read' : null),
        child: Material(
          color: unread
              ? Color.alphaBlend(
                  scheme.primary.withValues(alpha: 0.05), scheme.surface)
              : scheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
                color: unread
                    ? scheme.primary.withValues(alpha: 0.25)
                    : scheme.outlineVariant),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('kyc-note-${n.id}'),
            onTap: () => _toggle(expandable),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: tone.withValues(alpha: 0.12),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(style.icon, size: 22, color: tone),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(n.title,
                                  maxLines: open ? null : 1,
                                  overflow: open
                                      ? TextOverflow.visible
                                      : TextOverflow.ellipsis,
                                  style: titleStyle),
                            ),
                            if (created != null) ...[
                              const SizedBox(width: 8),
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                    kycWhenShort(created, widget.now, time),
                                    style: metaStyle),
                              ),
                            ],
                          ],
                        ),
                        if (n.body.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(
                                child: AnimatedSize(
                                  duration: duration,
                                  curve: Curves.easeOutCubic,
                                  alignment: Alignment.topCenter,
                                  child: Text(
                                    n.body,
                                    key: ValueKey('kyc-note-body-${n.id}'),
                                    maxLines: open
                                        ? null
                                        : KycNotificationCard.previewLines,
                                    overflow: open
                                        ? TextOverflow.visible
                                        : TextOverflow.ellipsis,
                                    style: bodyStyle,
                                  ),
                                ),
                              ),
                              _Trailing(
                                unread: unread,
                                expandable: expandable,
                                open: open,
                                duration: duration,
                              ),
                            ],
                          ),
                        ] else
                          Align(
                            alignment: Alignment.centerRight,
                            child: _Trailing(
                              unread: unread,
                              expandable: false,
                              open: false,
                              duration: duration,
                            ),
                          ),
                        if (open && created != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            '${kycLocalDate(created)}, ${time(created.toLocal())}',
                            style: theme.textTheme.bodySmall?.copyWith(
                                fontSize: 13, color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }
}

/// The unread dot and the open/close chevron, right of the message.
class _Trailing extends StatelessWidget {
  const _Trailing({
    required this.unread,
    required this.expandable,
    required this.open,
    required this.duration,
  });

  final bool unread;
  final bool expandable;
  final bool open;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!unread && !expandable) return const SizedBox(width: 28);
    return SizedBox(
      width: 28,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (unread)
            Semantics(
              label: 'Unread',
              child: Container(
                key: const ValueKey('kyc-unread-dot'),
                width: 10,
                height: 10,
                margin: const EdgeInsets.only(bottom: 4, right: 4),
                decoration: BoxDecoration(
                    color: scheme.primary, shape: BoxShape.circle),
              ),
            ),
          if (expandable)
            AnimatedRotation(
              key: const ValueKey('kyc-note-chevron'),
              turns: open ? 0.5 : 0,
              duration: duration,
              child: Icon(Icons.keyboard_arrow_down_rounded,
                  size: 24, color: scheme.onSurfaceVariant),
            ),
        ],
      ),
    );
  }
}
