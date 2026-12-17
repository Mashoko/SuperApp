import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_models.dart';
import '../../data/messaging_socket.dart';

/// Initials on a flat tinted circle. No photos until profile pictures exist.
class ChatAvatar extends StatelessWidget {
  const ChatAvatar({super.key, required this.name, this.size = 48, this.online = false, this.group = false});

  final String name;
  final double size;
  final bool online;

  /// Shows a group icon instead of initials.
  final bool group;

  static String initialsOf(String name) {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return '?';
    final first = words.first;
    if (RegExp(r'^\+?\d').hasMatch(first)) return '#';
    if (words.length == 1) return first.characters.first.toUpperCase();
    return (words.first.characters.first + words.last.characters.first).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(shape: BoxShape.circle, color: c.brandSoft),
            child: group
                ? Icon(Icons.group_outlined, color: c.brand, size: size * 0.5)
                : Text(
                    initialsOf(name),
                    style: TextStyle(color: c.brand, fontWeight: FontWeight.w600, fontSize: size * 0.36),
                  ),
          ),
          if (online)
            Positioned(
              right: 0,
              bottom: 0,
              child: Semantics(
                label: 'Online',
                child: Container(
                  width: size * 0.28,
                  height: size * 0.28,
                  decoration: BoxDecoration(
                    color: c.success,
                    shape: BoxShape.circle,
                    border: Border.all(color: c.page, width: 2),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Pending clock, one tick (sent), two ticks (delivered), two brand-coloured
/// ticks (read), or a red alert (failed).
class DeliveryTicks extends StatelessWidget {
  const DeliveryTicks({super.key, required this.state, this.size = 16, this.color, this.readColor});

  final DeliveryState state;
  final double size;

  /// Colour for pending/sent/delivered.
  final Color? color;

  /// Colour for read. Defaults to a blue that reads on the page; bubbles on
  /// a dark fill pass a lighter one.
  final Color? readColor;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final base = color ?? c.textMuted;
    final (IconData icon, Color tint, String label) = switch (state) {
      DeliveryState.pending => (Icons.schedule, base, 'Sending'),
      DeliveryState.sent => (Icons.done, base, 'Sent'),
      DeliveryState.delivered => (Icons.done_all, base, 'Delivered'),
      DeliveryState.read => (Icons.done_all, readColor ?? (context.isDark ? const Color(0xFF7CC4FF) : const Color(0xFF1E88E5)), 'Read'),
      DeliveryState.failed => (Icons.error_outline, c.error, 'Not sent'),
    };
    return Semantics(label: label, child: Icon(icon, size: size, color: tint));
  }
}

/// "14:05" today, "Yesterday", the weekday within a week, else a date.
String chatListTime(DateTime? t, {DateTime? now}) {
  if (t == null) return '';
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(t.year, t.month, t.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return DateFormat.Hm().format(t);
  if (diff == 1) return 'Yesterday';
  if (diff < 7) return DateFormat.EEEE().format(t);
  return DateFormat('d/M/yy').format(t);
}

/// Label for a date separator in a chat.
String dateSeparator(DateTime t, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(t.year, t.month, t.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  if (diff < 7) return DateFormat.EEEE().format(t);
  if (t.year == n.year) return DateFormat('d MMMM').format(t);
  return DateFormat('d MMMM y').format(t);
}

/// "online", or "last seen today at 14:02" and similar.
String presenceLine(ChatUser? u, {DateTime? now}) {
  if (u == null) return '';
  if (u.online) return 'online';
  final t = u.lastSeenAt;
  if (t == null) return '';
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(t.year, t.month, t.day);
  final diff = today.difference(day).inDays;
  final time = DateFormat.Hm().format(t);
  if (diff == 0) return 'last seen today at $time';
  if (diff == 1) return 'last seen yesterday at $time';
  return 'last seen ${DateFormat('d MMM').format(t)} at $time';
}

/// Thin strip under the app bar while the live connection is down.
class ConnectionStrip extends StatelessWidget {
  const ConnectionStrip({super.key, required this.status});

  final SocketStatus status;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final visible = status != SocketStatus.online;
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      child: visible
          ? Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              decoration: BoxDecoration(
                color: c.warningSurface,
                border: Border(bottom: BorderSide(color: c.warningBorder)),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 1.5, color: c.warning),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      status == SocketStatus.connecting ? 'Connecting…' : 'Not connected. Messages will send when the connection is back.',
                      style: TextStyle(fontSize: 13, color: c.warning),
                    ),
                  ),
                ],
              ),
            )
          : const SizedBox(width: double.infinity),
    );
  }
}
