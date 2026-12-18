import 'package:flutter/material.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_api.dart';
import '../../data/messaging_models.dart';
import '../messaging_controller.dart';
import '../widgets/messaging_widgets.dart';
import 'story_audience_view.dart';

/// Messages privacy: who sees your online status and last seen, read
/// receipts, who can add you to groups, and the people you blocked.
class PrivacyView extends StatefulWidget {
  const PrivacyView({super.key, required this.controller});

  final MessagingController controller;

  @override
  State<PrivacyView> createState() => _PrivacyViewState();
}

/// Labels for the server's values.
const _audience = {'everyone': 'Everyone', 'chats': "People I've messaged", 'nobody': 'Nobody'};

class _PrivacyViewState extends State<PrivacyView> {
  MessagingController get _ctrl => widget.controller;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _ctrl.loadPrivacy();
    } catch (_) {
      _error = 'Could not load your privacy settings. Check your connection.';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save(Future<void> Function() change) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await change();
    } on MessagingApiException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast('Could not save. Check your connection.');
    }
    if (mounted) setState(() => _saving = false);
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// A sheet of choices; returns the value picked.
  Future<String?> _choose(String title, String note, List<String> values, String current) {
    final c = context.colors;
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(title, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: c.text)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(note, style: TextStyle(fontSize: 14, color: c.textSecondary, height: 1.4)),
            ),
            for (final v in values)
              ListTile(
                minTileHeight: 52,
                leading: Icon(v == current ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    color: v == current ? c.brand : c.textMuted),
                title: Text(_audience[v] ?? v, style: TextStyle(color: c.text)),
                onTap: () => Navigator.pop(sheet, v),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.page,
      appBar: AppBar(
        backgroundColor: c.page,
        surfaceTintColor: Colors.transparent,
        foregroundColor: c.text,
        elevation: 0,
        title: Text('Privacy', style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
        bottom: _saving
            ? PreferredSize(
                preferredSize: const Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2, color: c.brand, backgroundColor: c.border),
              )
            : null,
      ),
      body: ListenableBuilder(
        listenable: _ctrl,
        builder: (context, _) {
          final p = _ctrl.privacy;
          if (_loading && p == null) return Center(child: CircularProgressIndicator(color: c.brand));
          if (p == null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error ?? 'Could not load your privacy settings.',
                        textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: c.textSecondary, height: 1.4)),
                    const SizedBox(height: 14),
                    OutlinedButton(
                      onPressed: _load,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: c.brand,
                        side: BorderSide(color: c.border),
                        minimumSize: const Size(0, 44),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      child: const Text('Try again'),
                    ),
                  ],
                ),
              ),
            );
          }
          Widget label(String text) => Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
                child: Text(text,
                    style: TextStyle(fontSize: 12, letterSpacing: 0.6, fontWeight: FontWeight.w600, color: c.textMuted)),
              );
          Widget row(String title, String value, VoidCallback onTap) => ListTile(
                minTileHeight: 56,
                title: Text(title, style: TextStyle(fontSize: 16, color: c.text)),
                subtitle: Text(value, style: TextStyle(fontSize: 14, color: c.textSecondary)),
                trailing: Icon(Icons.chevron_right, color: c.textMuted),
                onTap: _saving ? null : onTap,
              );
          return ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              label('WHO CAN SEE MY INFO'),
              row('Last seen and online', _audience[p.lastSeen] ?? p.lastSeen, () async {
                final v = await _choose(
                  'Last seen and online',
                  "If you don't share yours, you won't see other people's.",
                  const ['everyone', 'chats', 'nobody'],
                  p.lastSeen,
                );
                if (v != null && v != p.lastSeen) await _save(() => _ctrl.updatePrivacy(lastSeen: v));
              }),
              SwitchListTile(
                value: p.readReceipts,
                activeThumbColor: c.brand,
                title: Text('Read receipts', style: TextStyle(fontSize: 16, color: c.text)),
                subtitle: Text(
                  "When off, people won't see when you've read their messages or viewed their stories, and you won't see theirs. "
                  'Groups always show read receipts.',
                  style: TextStyle(fontSize: 14, color: c.textSecondary, height: 1.35),
                ),
                onChanged: _saving ? null : (v) => _save(() => _ctrl.updatePrivacy(readReceipts: v)),
              ),
              row('Groups', 'Who can add me: ${_audience[p.groupAdd] ?? p.groupAdd}', () async {
                final v = await _choose(
                  'Who can add me to groups',
                  "Anyone else will be asked to message you first.",
                  const ['everyone', 'chats'],
                  p.groupAdd,
                );
                if (v != null && v != p.groupAdd) await _save(() => _ctrl.updatePrivacy(groupAdd: v));
              }),
              if (_ctrl.stories.loaded)
                row('Stories', 'Who can see my stories', () {
                  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => StoryAudienceView(controller: _ctrl)));
                }),
              label('BLOCKED'),
              ListTile(
                minTileHeight: 56,
                title: Text('Blocked people', style: TextStyle(fontSize: 16, color: c.text)),
                subtitle: Text(p.blocked.isEmpty ? 'None' : '${p.blocked.length}',
                    style: TextStyle(fontSize: 14, color: c.textSecondary, fontFeatures: const [FontFeature.tabularFigures()])),
                trailing: Icon(Icons.chevron_right, color: c.textMuted),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BlockedView(controller: _ctrl))),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Text(
                  "\"People I've messaged\" means people you have sent a message to in a one-to-one chat.",
                  style: TextStyle(fontSize: 13, color: c.textMuted, height: 1.4),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The people this user blocked, each with Unblock.
class BlockedView extends StatefulWidget {
  const BlockedView({super.key, required this.controller});

  final MessagingController controller;

  @override
  State<BlockedView> createState() => _BlockedViewState();
}

class _BlockedViewState extends State<BlockedView> {
  final Set<String> _busy = {};

  Future<void> _unblock(ChatUser u) async {
    setState(() => _busy.add(u.id));
    try {
      await widget.controller.setBlocked(u.id, false);
    } on MessagingApiException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast('Could not unblock. Check your connection.');
    }
    if (mounted) setState(() => _busy.remove(u.id));
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.page,
      appBar: AppBar(
        backgroundColor: c.page,
        surfaceTintColor: Colors.transparent,
        foregroundColor: c.text,
        elevation: 0,
        title: Text('Blocked people', style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
      ),
      body: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final blocked = widget.controller.privacy?.blocked ?? const <ChatUser>[];
          if (blocked.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  "You haven't blocked anyone. To block someone, open your chat with them and use the menu.",
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 15, color: c.textSecondary, height: 1.4),
                ),
              ),
            );
          }
          return ListView(
            children: [
              for (final u in blocked)
                ListTile(
                  leading: ChatAvatar(name: u.name, size: 40),
                  title: Text(u.name, style: TextStyle(color: c.text, fontWeight: FontWeight.w500)),
                  subtitle: u.name == u.phone
                      ? null
                      : Text(u.phone, style: TextStyle(color: c.textSecondary, fontFeatures: const [FontFeature.tabularFigures()])),
                  trailing: TextButton(
                    onPressed: _busy.contains(u.id) ? null : () => _unblock(u),
                    style: TextButton.styleFrom(
                      foregroundColor: c.brand,
                      minimumSize: const Size(0, 44),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    child: const Text('Unblock'),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Asks, then blocks [user]. Returns true once blocked.
Future<bool> confirmBlock(BuildContext context, MessagingController controller, ChatUser user) async {
  final c = context.colors;
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      backgroundColor: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      title: Text('Block ${user.name}?', style: TextStyle(color: c.text)),
      content: Text(
        "They won't be able to message you, see when you're online or add you to groups. They won't be told.",
        style: TextStyle(color: c.textSecondary, height: 1.4),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
        TextButton(
          onPressed: () => Navigator.pop(dialog, true),
          style: TextButton.styleFrom(foregroundColor: c.error),
          child: const Text('Block'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return false;
  return setBlockedWithToast(context, controller, user, true);
}

/// Blocks or unblocks [user], showing a short note either way.
Future<bool> setBlockedWithToast(BuildContext context, MessagingController controller, ChatUser user, bool block) async {
  final messenger = ScaffoldMessenger.of(context);
  void toast(String text) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
  try {
    await controller.setBlocked(user.id, block);
    toast(block ? '${user.name} blocked' : '${user.name} unblocked');
    return true;
  } on MessagingApiException catch (e) {
    toast(e.message);
  } catch (_) {
    toast('Could not reach Messages. Check your connection.');
  }
  return false;
}
