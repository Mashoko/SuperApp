import 'package:flutter/material.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_api.dart';
import '../../data/messaging_models.dart';
import '../messaging_controller.dart';
import '../widgets/messaging_widgets.dart';
import '../widgets/report_sheet.dart';
import 'conversation_view.dart';
import 'new_chat_view.dart';
import 'privacy_view.dart';

/// A group's name and members. Admins rename it, add and remove people and
/// choose other admins; anyone can leave. Pops with `true` when the chat was
/// deleted from this phone, so the conversation screen closes too.
class GroupInfoView extends StatefulWidget {
  const GroupInfoView({super.key, required this.conversationId, required this.controller});

  final String conversationId;
  final MessagingController controller;

  @override
  State<GroupInfoView> createState() => _GroupInfoViewState();
}

class _GroupInfoViewState extends State<GroupInfoView> {
  MessagingController get _ctrl => widget.controller;
  String get _id => widget.conversationId;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // Needed for Block or Unblock on each member.
    if (_ctrl.privacy == null) _ctrl.loadPrivacy().catchError((_) => const ChatPrivacy());
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// Runs a group change, showing the server's reason when it is refused.
  Future<bool> _run(Future<void> Function() action) async {
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      await action();
      return true;
    } on MessagingApiException catch (e) {
      if (mounted) _toast(e.message);
    } catch (_) {
      if (mounted) _toast('Could not reach Messages. Check your connection.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    return false;
  }

  Future<void> _rename(ChatConversation conv) async {
    final title = await showDialog<String>(context: context, builder: (_) => _RenameDialog(initial: conv.title));
    final name = title?.trim() ?? '';
    if (name.isEmpty || name == conv.title) return;
    await _run(() => _ctrl.renameGroup(_id, name));
  }

  Future<void> _add(ChatConversation conv) async {
    final people = await Navigator.of(context).push<List<PickedPerson>>(MaterialPageRoute(
      builder: (_) => NewChatView(
        controller: _ctrl,
        pickMany: true,
        title: 'Add members',
        doneLabel: 'Add',
        excludePhones: {for (final m in conv.members) m.user.phone},
        maxPicks: MessagingController.maxGroupMembers - conv.members.length,
      ),
    ));
    if (people == null || people.isEmpty || !mounted) return;
    if (await _run(() => _ctrl.addMembers(_id, [for (final p in people) p.phone])) && mounted) {
      _toast(people.length == 1 ? '${people.single.name} added' : '${people.length} people added');
    }
  }

  Future<bool> _confirm(String title, String body, String action) async {
    final c = context.colors;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: c.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: Text(title, style: TextStyle(color: c.text)),
        content: Text(body, style: TextStyle(color: c.textSecondary, height: 1.4)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            style: TextButton.styleFrom(foregroundColor: c.error),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _memberOptions(ChatConversation conv, ChatMember m) async {
    final c = context.colors;
    final name = m.user.name;
    final admin = conv.isAdmin && !conv.left;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            ListTile(
              leading: Icon(Icons.chat_outlined, color: c.text),
              title: Text('Message $name', style: TextStyle(color: c.text)),
              onTap: () {
                Navigator.pop(sheet);
                _message(m.user.phone);
              },
            ),
            if (_ctrl.privacy != null)
              _ctrl.privacy!.isBlocked(m.user.id)
                  ? ListTile(
                      leading: Icon(Icons.lock_open_outlined, color: c.text),
                      title: Text('Unblock $name', style: TextStyle(color: c.text)),
                      onTap: () {
                        Navigator.pop(sheet);
                        setBlockedWithToast(context, _ctrl, m.user, false);
                      },
                    )
                  : ListTile(
                      leading: Icon(Icons.block, color: c.text),
                      title: Text('Block $name', style: TextStyle(color: c.text)),
                      onTap: () {
                        Navigator.pop(sheet);
                        confirmBlock(context, _ctrl, m.user);
                      },
                    ),
            if (admin)
              ListTile(
                leading: Icon(m.isAdmin ? Icons.remove_moderator_outlined : Icons.admin_panel_settings_outlined, color: c.text),
                title: Text(m.isAdmin ? 'Dismiss as admin' : 'Make group admin', style: TextStyle(color: c.text)),
                onTap: () {
                  Navigator.pop(sheet);
                  _run(() => _ctrl.setAdmin(_id, m.user.id, !m.isAdmin));
                },
              ),
            if (!conv.left)
              ListTile(
                leading: Icon(Icons.flag_outlined, color: c.text),
                title: Text('Report $name', style: TextStyle(color: c.text)),
                onTap: () {
                  Navigator.pop(sheet);
                  showReportSheet(context, _ctrl, ReportTarget.person(conversationId: _id, userId: m.user.id, name: name));
                },
              ),
            if (admin)
              ListTile(
                leading: Icon(Icons.person_remove_outlined, color: c.error),
                title: Text('Remove $name', style: TextStyle(color: c.error)),
                onTap: () async {
                  Navigator.pop(sheet);
                  if (await _confirm('Remove $name?', '$name will no longer get messages from this group.', 'Remove')) {
                    await _run(() => _ctrl.removeMember(_id, m.user.id));
                  }
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _message(String phone) async {
    ChatConversation? conv;
    await _run(() async => conv = await _ctrl.startDirect(phone));
    if (conv == null || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ConversationView(conversationId: conv!.id, controller: _ctrl),
    ));
  }

  Future<void> _leave(ChatConversation conv) async {
    final ok = await _confirm(
      'Leave "${conv.title}"?',
      'You will stop getting its messages. The messages already on this phone stay until you delete the chat.',
      'Leave',
    );
    if (ok) await _run(() => _ctrl.leaveGroup(_id));
  }

  Future<void> _delete(ChatConversation conv) async {
    final ok = await _confirm('Delete this chat?', 'Its messages will be removed from this phone.', 'Delete');
    if (!ok) return;
    await _ctrl.deleteLeftChat(_id);
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ListenableBuilder(
      listenable: _ctrl,
      builder: (context, _) {
        final conv = _ctrl.conversation(_id);
        if (conv == null) return Scaffold(backgroundColor: c.page, appBar: AppBar());
        final myId = _ctrl.myId;
        final admin = conv.isAdmin && !conv.left;
        // You first, then admins, then everyone else by name.
        final members = [...conv.members]..sort((a, b) {
            if (a.user.id == myId) return -1;
            if (b.user.id == myId) return 1;
            if (a.isAdmin != b.isAdmin) return a.isAdmin ? -1 : 1;
            return a.user.name.toLowerCase().compareTo(b.user.name.toLowerCase());
          });
        final count = conv.members.length;
        Widget label(String text) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
              child:
                  Text(text, style: TextStyle(fontSize: 12, letterSpacing: 0.6, fontWeight: FontWeight.w600, color: c.textMuted)),
            );
        return Scaffold(
          backgroundColor: c.page,
          appBar: AppBar(
            backgroundColor: c.page,
            surfaceTintColor: Colors.transparent,
            foregroundColor: c.text,
            elevation: 0,
            title: Text('Group info', style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
            bottom: _busy
                ? PreferredSize(
                    preferredSize: const Size.fromHeight(2),
                    child: LinearProgressIndicator(minHeight: 2, color: c.brand, backgroundColor: c.border),
                  )
                : null,
          ),
          body: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              const SizedBox(height: 8),
              Center(child: ChatAvatar(name: conv.title, size: 88, group: true)),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(conv.title,
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: c.text)),
                    ),
                    if (admin)
                      IconButton(
                        tooltip: 'Rename group',
                        icon: Icon(Icons.edit_outlined, size: 20, color: c.textSecondary),
                        onPressed: _busy ? null : () => _rename(conv),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 2),
              Text(
                conv.left ? 'You are no longer in this group' : 'Group · ${count == 1 ? '1 member' : '$count members'}',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: c.textSecondary, fontFeatures: const [FontFeature.tabularFigures()]),
              ),
              if (!conv.left) ...[
                label(count == 1 ? '1 MEMBER' : '$count MEMBERS'),
                if (admin && count < MessagingController.maxGroupMembers)
                  ListTile(
                    leading: CircleAvatar(
                      backgroundColor: c.brandSoft,
                      foregroundColor: c.brand,
                      child: const Icon(Icons.person_add_alt, size: 20),
                    ),
                    title: Text('Add members', style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
                    onTap: _busy ? null : () => _add(conv),
                  ),
                for (final m in members)
                  ListTile(
                    leading: ChatAvatar(name: m.user.name, size: 40),
                    title: Text(m.user.id == myId ? 'You' : m.user.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.text, fontWeight: FontWeight.w500)),
                    subtitle: Text(m.user.phone,
                        style: TextStyle(color: c.textSecondary, fontFeatures: const [FontFeature.tabularFigures()])),
                    trailing: m.isAdmin
                        ? Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              border: Border.all(color: c.border),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text('Admin', style: TextStyle(fontSize: 12, color: c.textSecondary)),
                          )
                        : null,
                    onTap: m.user.id == myId || _busy ? null : () => _memberOptions(conv, m),
                  ),
              ],
              const SizedBox(height: 16),
              Divider(height: 1, color: c.border),
              if (conv.left)
                ListTile(
                  leading: Icon(Icons.delete_outline, color: c.error),
                  title: Text('Delete chat', style: TextStyle(color: c.error, fontWeight: FontWeight.w600)),
                  onTap: () => _delete(conv),
                )
              else ...[
                ListTile(
                  leading: Icon(Icons.flag_outlined, color: c.error),
                  title: Text('Report group', style: TextStyle(color: c.error, fontWeight: FontWeight.w600)),
                  onTap: () => showReportSheet(context, _ctrl, ReportTarget.group(conversationId: _id, groupTitle: conv.title)),
                ),
                ListTile(
                  leading: Icon(Icons.logout, color: c.error),
                  title: Text('Leave group', style: TextStyle(color: c.error, fontWeight: FontWeight.w600)),
                  onTap: _busy ? null : () => _leave(conv),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Owns its text controller, so the field is never left holding a disposed
/// one while the dialog animates closed.
class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initial});

  final String initial;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _field = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AlertDialog(
      backgroundColor: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      title: Text('Group name', style: TextStyle(color: c.text)),
      content: TextField(
        controller: _field,
        autofocus: true,
        maxLength: 64,
        textCapitalization: TextCapitalization.sentences,
        style: TextStyle(fontSize: 16, color: c.text),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(context, _field.text), child: const Text('Save')),
      ],
    );
  }
}
