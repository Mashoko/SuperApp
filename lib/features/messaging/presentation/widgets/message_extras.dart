import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_models.dart';

/// The quick reactions offered on a message.
const quickReactions = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

/// Drag a message sideways to reply to it. Only the drag towards the middle of
/// the screen counts, and it springs back when let go.
class SwipeToReply extends StatefulWidget {
  const SwipeToReply({super.key, required this.child, required this.onReply, this.enabled = true});

  final Widget child;
  final VoidCallback onReply;
  final bool enabled;

  @override
  State<SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<SwipeToReply> with SingleTickerProviderStateMixin {
  static const _trigger = 56.0;
  static const _max = 72.0;
  double _dx = 0;
  bool _armed = false;
  late final AnimationController _back;
  double _from = 0;

  @override
  void initState() {
    super.initState();
    _back = AnimationController(vsync: this, duration: const Duration(milliseconds: 160))
      ..addListener(() => setState(() => _dx = _from * (1 - _back.value)));
  }

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  void _update(DragUpdateDetails d) {
    final next = (_dx + d.delta.dx).clamp(0.0, _max);
    final armed = next >= _trigger;
    if (armed && !_armed) HapticFeedback.selectionClick();
    setState(() {
      _dx = next;
      _armed = armed;
    });
  }

  void _end(DragEndDetails _) {
    if (_armed) widget.onReply();
    _armed = false;
    _from = _dx;
    _back.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final c = context.colors;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: _end,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          if (_dx > 4)
            Positioned(
              left: 4,
              child: Opacity(
                opacity: (_dx / _trigger).clamp(0.0, 1.0),
                child: Icon(Icons.reply, size: 22, color: _armed ? c.brand : c.textMuted),
              ),
            ),
          Transform.translate(offset: Offset(_dx, 0), child: widget.child),
        ],
      ),
    );
  }
}

/// The row of quick reactions at the top of the message actions sheet.
class ReactionPicker extends StatelessWidget {
  const ReactionPicker({super.key, required this.current, required this.onPick});

  /// This user's reaction now, shown selected; picking it again removes it.
  final String? current;
  final ValueChanged<String?> onPick;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (final e in quickReactions)
            Semantics(
              button: true,
              selected: e == current,
              label: e == current ? 'Remove reaction $e' : 'React with $e',
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => onPick(e == current ? null : e),
                child: Container(
                  width: 48,
                  height: 48,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: e == current ? c.brandSoft : null,
                    borderRadius: BorderRadius.circular(8),
                    border: e == current ? Border.all(color: c.brand, width: 1) : null,
                  ),
                  child: Text(e, style: const TextStyle(fontSize: 26)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Reactions under a bubble: each emoji with its count; the user's own is outlined.
class ReactionChips extends StatelessWidget {
  const ReactionChips({super.key, required this.message, required this.myId, required this.onTap});

  final ChatMessage message;
  final String? myId;
  /// Null when reacting is not possible (a group this user has left).
  final ValueChanged<String>? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final summary = message.reactionSummary(myId);
    if (summary.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 2),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final r in summary)
            Semantics(
              button: true,
              label: '${r.emoji} ${r.count}${r.mine ? ', yours. Tap to remove' : ''}',
              excludeSemantics: true,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: onTap == null ? null : () => onTap!(r.emoji),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 28),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: r.mine ? c.brandSoft : c.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: r.mine ? c.brand : c.border, width: r.mine ? 1 : 0.5),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(r.emoji, style: const TextStyle(fontSize: 15)),
                      if (r.count > 1) ...[
                        const SizedBox(width: 4),
                        Text('${r.count}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: c.textSecondary,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            )),
                      ],
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
