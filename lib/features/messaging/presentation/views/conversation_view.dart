import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../../../../core/app_colors.dart';
import '../../../../core/di/inject.dart';
import '../../../call/presentation/viewmodels/call_viewmodel.dart';
import '../../data/messaging_api.dart';
import '../../data/messaging_models.dart';
import '../messaging_controller.dart';
import '../widgets/media_content.dart';
import '../widgets/message_extras.dart';
import '../widgets/messaging_widgets.dart';
import '../widgets/report_sheet.dart';
import '../widgets/voice_recorder_bar.dart';
import 'forward_view.dart';
import 'group_info_view.dart';
import 'privacy_view.dart';
import 'media_viewers.dart';
import 'story_viewer.dart';

/// One chat: messages newest at the bottom, a composer that stays above the
/// keyboard, and a header with presence, typing and a voice-call button.
class ConversationView extends StatefulWidget {
  const ConversationView({super.key, required this.conversationId, required this.controller, this.focusSeq});

  final String conversationId;
  final MessagingController controller;

  /// Scroll to and briefly highlight this message (from search).
  final int? focusSeq;

  @override
  State<ConversationView> createState() => _ConversationViewState();
}

class _ConversationViewState extends State<ConversationView> {
  MessagingController get _ctrl => widget.controller;
  String get _id => widget.conversationId;

  final _text = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  ChatMessage? _replyTo;
  ChatMessage? _editing;
  int? _highlightSeq;
  final Map<int, GlobalKey> _keys = {};
  bool _loadingOlder = false;
  bool _recording = false;

  /// First unread seq when the chat was opened, for the "Unread messages" divider.
  int? _firstUnreadSeq;

  @override
  void initState() {
    super.initState();
    final conv = _ctrl.conversation(_id);
    if (conv != null && conv.unread > 0) _firstUnreadSeq = conv.readSeq + 1;
    final opened = _ctrl.openConversation(_id);
    final focus = widget.focusSeq;
    if (focus != null) opened.then((_) => _jumpTo(focus));
    _scroll.addListener(_onScroll);
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _ctrl.setTyping(_id, false);
    _ctrl.closeConversation(_id);
    _text.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    // The list is reversed: the oldest messages are at maxScrollExtent.
    if (_loadingOlder || !_scroll.hasClients) return;
    if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 400 && _ctrl.hasOlder(_id)) {
      setState(() => _loadingOlder = true);
      _ctrl.loadOlder(_id).catchError((_) {}).whenComplete(() {
        if (mounted) setState(() => _loadingOlder = false);
      });
    }
  }

  /// Brings message [seq] on screen (loading older pages if needed) and
  /// highlights it for a moment.
  Future<void> _jumpTo(int seq) async {
    if (!await _ctrl.ensureLoaded(_id, seq)) {
      _toast('That message is no longer in this chat.');
      return;
    }
    if (!mounted) return;
    setState(() => _highlightSeq = seq);
    // The list builds lazily: move towards older messages until the bubble exists.
    for (var i = 0; i < 60 && mounted; i++) {
      await WidgetsBinding.instance.endOfFrame;
      final ctx = _keys[seq]?.currentContext;
      if (ctx != null && ctx.mounted) {
        await Scrollable.ensureVisible(ctx, alignment: 0.5, duration: const Duration(milliseconds: 250));
        break;
      }
      if (!_scroll.hasClients) break;
      final pos = _scroll.position;
      if (pos.pixels >= pos.maxScrollExtent) break;
      _scroll.jumpTo((pos.pixels + pos.viewportDimension * 0.8).clamp(0.0, pos.maxScrollExtent));
    }
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    if (mounted && _highlightSeq == seq) setState(() => _highlightSeq = null);
  }

  /// Set by a sheet action that needs the keyboard. Focus is requested once
  /// the sheet has closed: asked for earlier, closing the sheet takes it back.
  bool _focusAfterSheet = false;

  void _startReply(ChatMessage m, {bool fromSheet = false}) {
    setState(() {
      _editing = null;
      _replyTo = m;
    });
    if (fromSheet) {
      _focusAfterSheet = true;
    } else {
      _focus.requestFocus();
    }
  }

  void _startEdit(ChatMessage m) {
    setState(() {
      _replyTo = null;
      _editing = m;
      _text.text = m.text;
      _text.selection = TextSelection.collapsed(offset: _text.text.length);
    });
    _focusAfterSheet = true;
  }

  void _cancelEdit() {
    setState(() => _editing = null);
    _text.clear();
  }

  Future<void> _saveEdit() async {
    final m = _editing!;
    final text = _text.text;
    if (m.type == 'text' && text.trim().isEmpty) return;
    if (text.trim() == m.text.trim()) {
      _cancelEdit();
      return;
    }
    try {
      await _ctrl.editMessage(_id, m.seq!, text.trim());
      if (mounted) _cancelEdit();
    } on MessagingApiException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast('Could not edit. Check your connection and try again.');
    }
  }

  Future<void> _react(ChatMessage m, String? emoji) async {
    try {
      await _ctrl.react(_id, m.seq!, emoji);
    } on MessagingApiException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast('Could not react. Check your connection and try again.');
    }
  }

  Future<void> _forward(ChatMessage m) async {
    final sent = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ForwardView(controller: _ctrl, message: m)),
    );
    if (sent == true) _toast('Forwarded');
  }

  Future<void> _confirmDelete(ChatMessage m) async {
    final c = context.colors;
    final everyone = _ctrl.canDeleteForEveryone(m);
    final choice = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Delete message?'),
        content: Text(everyone
            ? 'Delete for everyone removes it from this chat on every phone, including the file.'
            : 'It will be removed from your phones only.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(d, 'me'), child: const Text('Delete for me')),
          if (everyone)
            TextButton(
              onPressed: () => Navigator.pop(d, 'everyone'),
              style: TextButton.styleFrom(foregroundColor: c.error),
              child: const Text('Delete for everyone'),
            ),
        ],
      ),
    );
    if (choice == null) return;
    try {
      await _ctrl.deleteMessage(_id, m.seq!, forEveryone: choice == 'everyone');
      if (_replyTo?.seq == m.seq) setState(() => _replyTo = null);
    } on MessagingApiException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast('Could not delete. Check your connection and try again.');
    }
  }

  void _send() {
    if (_editing != null) {
      _saveEdit();
      return;
    }
    final text = _text.text;
    if (text.trim().isEmpty) return;
    _ctrl.sendText(_id, text, replyToSeq: _replyTo?.seq);
    _ctrl.setTyping(_id, false);
    _text.clear();
    setState(() => _replyTo = null);
    if (_scroll.hasClients) {
      _scroll.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    }
  }

  Future<void> _call(ChatUser peer) async {
    final error = await getIt<CallViewModel>().makeCall(peer.phone, voiceOnly: true);
    if (!mounted || error == null) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
  }

  Future<void> _showActions(ChatMessage m) async {
    final c = context.colors;
    if (m.isSystem) return;
    final open = _ctrl.canAct(_id);
    final conv = _ctrl.conversation(_id);
    _focusAfterSheet = false;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              if (open && m.seq != null && !m.deleted)
                ReactionPicker(
                  current: m.reactionOf(_ctrl.myId),
                  onPick: (e) {
                    Navigator.pop(sheet);
                    _react(m, e);
                  },
                ),
              if (m.failed) ...[
                if (m.error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.info_outline, size: 18, color: c.error),
                        const SizedBox(width: 8),
                        Expanded(child: Text(m.error!, style: TextStyle(fontSize: 14, color: c.text, height: 1.35))),
                      ],
                    ),
                  ),
                ListTile(
                  leading: Icon(Icons.refresh, color: c.text),
                  title: Text('Try sending again', style: TextStyle(color: c.text)),
                  onTap: () {
                    Navigator.pop(sheet);
                    _ctrl.retry(m.clientId);
                  },
                ),
                ListTile(
                  leading: Icon(Icons.delete_outline, color: c.error),
                  title: Text('Delete', style: TextStyle(color: c.error)),
                  onTap: () {
                    Navigator.pop(sheet);
                    _ctrl.discardFailed(m.clientId);
                  },
                ),
              ],
              if (open && m.seq != null && !m.deleted)
                ListTile(
                  leading: Icon(Icons.reply, color: c.text),
                  title: Text('Reply', style: TextStyle(color: c.text)),
                  onTap: () {
                    Navigator.pop(sheet);
                    _startReply(m, fromSheet: true);
                  },
                ),
              if (_ctrl.canEdit(m))
                ListTile(
                  leading: Icon(Icons.edit_outlined, color: c.text),
                  title: Text(m.type == 'text' ? 'Edit' : 'Edit caption', style: TextStyle(color: c.text)),
                  onTap: () {
                    Navigator.pop(sheet);
                    _startEdit(m);
                  },
                ),
              if (open && m.seq != null && !m.deleted)
                ListTile(
                  leading: Icon(Icons.shortcut, color: c.text),
                  title: Text('Forward', style: TextStyle(color: c.text)),
                  onTap: () {
                    Navigator.pop(sheet);
                    _forward(m);
                  },
                ),
              if (m.text.trim().isNotEmpty && !m.deleted)
                ListTile(
                  leading: Icon(Icons.copy, color: c.text),
                  title: Text('Copy text', style: TextStyle(color: c.text)),
                  onTap: () {
                    Navigator.pop(sheet);
                    Clipboard.setData(ClipboardData(text: m.text));
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
                  },
                ),
              if (m.hasMedia && (m.attachment != null || m.localPath != null))
                ListTile(
                  leading: Icon(Icons.share_outlined, color: c.text),
                  title: Text('Share', style: TextStyle(color: c.text)),
                  onTap: () async {
                    Navigator.pop(sheet);
                    try {
                      final file = m.localPath != null && File(m.localPath!).existsSync()
                          ? File(m.localPath!)
                          : await _ctrl.fileFor(m.attachment!);
                      await SharePlus.instance.share(ShareParams(files: [XFile(file.path)]));
                    } catch (e) {
                      _toast('Could not share this file.');
                    }
                  },
                ),
              if (conv != null && conv.isGroup && m.seq != null && !m.deleted && m.senderId == _ctrl.myId)
                ListTile(
                  leading: Icon(Icons.info_outline, color: c.text),
                  title: Text('Info', style: TextStyle(color: c.text)),
                  onTap: () {
                    Navigator.pop(sheet);
                    _messageInfo(m);
                  },
                ),
              if (conv != null && !conv.left && m.seq != null && !m.deleted && m.senderId != _ctrl.myId)
                ListTile(
                  leading: Icon(Icons.flag_outlined, color: c.text),
                  title: Text('Report', style: TextStyle(color: c.text)),
                  onTap: () {
                    Navigator.pop(sheet);
                    showReportSheet(
                      context,
                      _ctrl,
                      ReportTarget.message(
                        conversationId: _id,
                        seq: m.seq!,
                        userId: m.senderId,
                        name: conv.nameOf(m.senderId, _ctrl.myId),
                      ),
                    );
                  },
                ),
              if (open && m.seq != null)
                ListTile(
                  leading: Icon(Icons.delete_outline, color: c.error),
                  title: Text('Delete', style: TextStyle(color: c.error)),
                  onTap: () {
                    Navigator.pop(sheet);
                    _confirmDelete(m);
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (_focusAfterSheet && mounted) {
      _focusAfterSheet = false;
      // The sheet's future completes when it starts closing; focus taken
      // before its exit animation ends is handed back to the page.
      await Future<void>.delayed(const Duration(milliseconds: 320));
      if (mounted) _focus.requestFocus();
    }
  }

  /// Who in the group has read this message, who has it, and who is waiting.
  Future<void> _messageInfo(ChatMessage m) async {
    final c = context.colors;
    final seq = m.seq!;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: c.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (sheet) => ListenableBuilder(
        listenable: _ctrl,
        builder: (context, _) {
          final conv = _ctrl.conversation(_id);
          final others = [
            for (final mem in conv?.members ?? const <ChatMember>[])
              if (mem.user.id != _ctrl.myId) mem
          ]..sort((a, b) => a.user.name.toLowerCase().compareTo(b.user.name.toLowerCase()));
          final read = others.where((x) => x.readSeq >= seq).toList();
          final delivered = others.where((x) => x.readSeq < seq && x.deliveredSeq >= seq).toList();
          final waiting = others.where((x) => x.deliveredSeq < seq).toList();
          Widget section(String title, IconData icon, List<ChatMember> people, {Color? iconColor}) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: Row(
                      children: [
                        Icon(icon, size: 18, color: iconColor ?? c.textSecondary),
                        const SizedBox(width: 8),
                        Text('$title (${people.length})',
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: c.text,
                                fontFeatures: const [FontFeature.tabularFigures()])),
                      ],
                    ),
                  ),
                  if (people.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(42, 2, 16, 4),
                      child: Text('No one', style: TextStyle(fontSize: 14, color: c.textMuted)),
                    ),
                  for (final p in people)
                    ListTile(
                      dense: true,
                      leading: ChatAvatar(name: p.user.name, size: 32),
                      title: Text(p.user.name, style: TextStyle(fontSize: 15, color: c.text)),
                    ),
                ],
              );
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.75),
              child: ListView(
                shrinkWrap: true,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                    child: Text('Message info', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: c.text)),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: Text(previewFor(m),
                        maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: c.textSecondary)),
                  ),
                  section('Read by', Icons.done_all, read, iconColor: c.brand),
                  section('Delivered to', Icons.done_all, delivered),
                  section('Waiting', Icons.schedule, waiting),
                  const SizedBox(height: 12),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _openGroupInfo() async {
    final deleted = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => GroupInfoView(conversationId: _id, controller: _ctrl),
    ));
    if (deleted == true && mounted) Navigator.of(context).pop();
  }

  Future<void> _deleteLeftChat() async {
    final c = context.colors;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: c.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: Text('Delete this chat?', style: TextStyle(color: c.text)),
        content: Text('Its messages will be removed from this phone.', style: TextStyle(color: c.textSecondary)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            style: TextButton.styleFrom(foregroundColor: c.error),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _ctrl.deleteLeftChat(_id);
    if (mounted) Navigator.of(context).pop();
  }

  /// "You, Rudo, Chipo": who is in the group, for the header.
  String _memberNames(ChatConversation conv) {
    final myId = _ctrl.myId;
    final names = [
      for (final m in conv.members)
        if (m.user.id != myId) m.user.name
    ]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return ['You', ...names].join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ListenableBuilder(
      listenable: _ctrl,
      builder: (context, _) {
        final conv = _ctrl.conversation(_id);
        final peer = conv?.peer;
        final group = conv?.isGroup ?? false;
        final typingLine = _ctrl.typingLine(_id);
        final typing = typingLine != null;
        final subtitle = typingLine ??
            (!group
                ? presenceLine(peer)
                : conv!.left
                    ? 'You are no longer in this group'
                    : _memberNames(conv));
        final messages = _ctrl.messagesFor(_id);
        return Scaffold(
          backgroundColor: c.page,
          appBar: AppBar(
            backgroundColor: c.surface,
            surfaceTintColor: Colors.transparent,
            foregroundColor: c.text,
            elevation: 0,
            shape: Border(bottom: BorderSide(color: c.border, width: 0.5)),
            titleSpacing: 0,
            title: InkWell(
              onTap: group ? _openGroupInfo : null,
              child: SizedBox(
                height: kToolbarHeight,
                child: Row(
                  children: [
                    ChatAvatar(name: conv?.title ?? '', size: 38, online: peer?.online ?? false, group: group),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(conv?.title ?? 'Chat',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: c.text)),
                          if (subtitle.isNotEmpty)
                            Text(subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13, color: typing || (peer?.online ?? false) ? c.brand : c.textSecondary)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              if (peer != null && !group && !(conv?.blocked ?? false))
                IconButton(
                  tooltip: 'Voice call',
                  icon: Icon(Icons.call_outlined, color: c.brand),
                  onPressed: () => _call(peer),
                ),
              if (peer != null && !group)
                PopupMenuButton<String>(
                  tooltip: 'More',
                  icon: Icon(Icons.more_vert, color: c.textSecondary),
                  color: c.surface,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  onSelected: (v) {
                    if (v == 'block') confirmBlock(context, _ctrl, peer);
                    if (v == 'unblock') setBlockedWithToast(context, _ctrl, peer, false);
                    if (v == 'report') {
                      showReportSheet(context, _ctrl, ReportTarget.person(conversationId: _id, userId: peer.id, name: peer.name));
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'report', child: Text('Report ${peer.name}', style: TextStyle(color: c.text))),
                    (conv?.blocked ?? false)
                        ? PopupMenuItem(value: 'unblock', child: Text('Unblock ${peer.name}', style: TextStyle(color: c.text)))
                        : PopupMenuItem(value: 'block', child: Text('Block ${peer.name}', style: TextStyle(color: c.error))),
                  ],
                ),
              const SizedBox(width: 4),
            ],
          ),
          body: Column(
            children: [
              ConnectionStrip(status: _ctrl.connection),
              Expanded(child: _messageList(conv, messages)),
              if (conv != null && conv.left)
                _leftBar()
              else if (conv != null && conv.blocked && peer != null)
                _blockedBar(peer)
              else ...[
                if (_editing != null) _editBar() else if (_replyTo != null) _replyBar(conv),
                _composer(),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _messageList(ChatConversation? conv, List<ChatMessage> messages) {
    final c = context.colors;
    final myId = _ctrl.myId;
    final bySeq = {
      for (final m in messages)
        if (m.seq != null) m.seq!: m
    };

    // Build oldest-first with separators, then reverse for a bottom-anchored list.
    final items = <Widget>[];
    if (!_ctrl.hasOlder(_id) || messages.isEmpty) items.add(const _EncryptionNote());
    DateTime? lastDay;
    var dividerShown = false;
    final group = conv?.isGroup ?? false;
    final canAct = _ctrl.canAct(_id);
    String? previousSender;
    for (final m in messages) {
      final day = DateTime(m.createdAt.year, m.createdAt.month, m.createdAt.day);
      if (lastDay == null || day != lastDay) {
        items.add(_DayChip(label: dateSeparator(m.createdAt)));
        lastDay = day;
        previousSender = null;
      }
      if (m.isSystem) {
        items.add(_DayChip(label: m.system == null ? 'Group updated' : systemText(m.system!, conv, myId)));
        previousSender = null;
        continue;
      }
      final first = _firstUnreadSeq;
      if (!dividerShown && first != null && m.seq != null && m.seq! >= first && m.senderId != myId) {
        items.add(const _UnreadDivider());
        dividerShown = true;
      }
      final mine = m.senderId == myId;
      final seq = m.seq;
      // In groups, a run of messages from one person starts with their name.
      final senderName = group && !mine && m.senderId != previousSender ? conv!.nameOf(m.senderId, myId) : null;
      previousSender = m.senderId;
      final quoted = m.replyToSeq == null ? null : bySeq[m.replyToSeq!];
      items.add(SwipeToReply(
        key: seq != null ? (_keys[seq] ??= GlobalKey()) : ValueKey(m.clientId),
        enabled: canAct && seq != null && !m.deleted,
        onReply: () => _startReply(m),
        child: _Bubble(
          message: m,
          mine: mine,
          myId: myId,
          state: mine ? deliveryStateOf(m, conv) : null,
          replied: m.replyToSeq == null ? null : (bySeq[m.replyToSeq!], m.replyToSeq!),
          repliedIsMine: m.replyToSeq != null && bySeq[m.replyToSeq!]?.senderId == myId,
          peerName: group ? conv!.nameOf(quoted?.senderId, myId) : (conv?.title ?? ''),
          senderName: senderName,
          highlighted: seq != null && seq == _highlightSeq,
          onLongPress: () => _showActions(m),
          onTapFailed: m.failed ? () => _showActions(m) : null,
          onStoryTap: m.story == null ? null : () => _openStory(m.story!),
          onQuoteTap: m.replyToSeq == null ? null : () => _jumpTo(m.replyToSeq!),
          onReactionTap: canAct ? (emoji) => _react(m, m.reactionOf(myId) == emoji ? null : emoji) : null,
          controller: _ctrl,
        ),
      ));
    }
    if (_loadingOlder) {
      items.insert(
          0,
          Padding(
            padding: const EdgeInsets.all(12),
            child:
                Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand))),
          ));
    }
    final reversed = items.reversed.toList();
    return ListView.builder(
      controller: _scroll,
      reverse: true,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      itemCount: reversed.length,
      itemBuilder: (_, i) => reversed[i],
    );
  }

  Widget _editBar() {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
      decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.border, width: 0.5))),
      child: Row(
        children: [
          Icon(Icons.edit_outlined, size: 20, color: c.brand),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Editing message', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.brand)),
                Text(previewFor(_editing!),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: c.textSecondary)),
              ],
            ),
          ),
          IconButton(tooltip: 'Cancel editing', icon: Icon(Icons.close, color: c.textMuted), onPressed: _cancelEdit),
        ],
      ),
    );
  }

  Widget _replyBar(ChatConversation? conv) {
    final c = context.colors;
    final r = _replyTo!;
    final who = r.senderId == _ctrl.myId
        ? 'You'
        : (conv?.isGroup ?? false)
            ? conv!.nameOf(r.senderId, _ctrl.myId)
            : (conv?.title ?? '');
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
      decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.border, width: 0.5))),
      child: Row(
        children: [
          Container(width: 3, height: 36, decoration: BoxDecoration(color: c.brand, borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Replying to $who', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.brand)),
                Text(previewFor(r),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: c.textSecondary)),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Cancel reply',
            icon: Icon(Icons.close, color: c.textMuted),
            onPressed: () => setState(() => _replyTo = null),
          ),
        ],
      ),
    );
  }

  /// Shown instead of the composer in a chat with someone this user blocked.
  Widget _blockedBar(ChatUser peer) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.border, width: 0.5))),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
          child: Row(
            children: [
              Expanded(
                child: Text('You blocked ${peer.name}. Unblock them to send a message.',
                    style: TextStyle(fontSize: 14, color: c.textSecondary, height: 1.35)),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: () => setBlockedWithToast(context, _ctrl, peer, false),
                style: TextButton.styleFrom(
                  foregroundColor: c.brand,
                  minimumSize: const Size(0, 44),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                child: const Text('Unblock'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Shown instead of the composer in a group this user is no longer in.
  Widget _leftBar() {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.border, width: 0.5))),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
          child: Row(
            children: [
              Expanded(
                child: Text("You can't send messages to this group because you're no longer a member.",
                    style: TextStyle(fontSize: 14, color: c.textSecondary, height: 1.35)),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: _deleteLeftChat,
                style: TextButton.styleFrom(
                  foregroundColor: c.error,
                  minimumSize: const Size(0, 44),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                child: const Text('Delete chat'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _composer() {
    final c = context.colors;
    if (_recording) {
      return VoiceRecorderBar(
        onCancel: () => setState(() => _recording = false),
        onSend: (file, ms) {
          setState(() => _recording = false);
          _sendFile('voice', file, name: file.uri.pathSegments.last, durationMs: ms, deleteAfter: true);
        },
      );
    }
    final editing = _editing != null;
    final canSend = _text.text.trim().isNotEmpty || (editing && _editing!.type != 'text');
    return Container(
      decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.border, width: 0.5))),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 8, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              SizedBox(
                width: 44,
                height: 46,
                child: editing
                    ? null
                    : IconButton(
                        tooltip: 'Attach',
                        icon: Icon(Icons.add_circle_outline, color: c.brand, size: 26),
                        onPressed: _showAttachSheet,
                      ),
              ),
              Expanded(
                child: TextField(
                  controller: _text,
                  focusNode: _focus,
                  minLines: 1,
                  maxLines: 5,
                  maxLength: 4096,
                  keyboardType: TextInputType.multiline,
                  textCapitalization: TextCapitalization.sentences,
                  style: TextStyle(fontSize: 16, color: c.text),
                  onChanged: (v) => _ctrl.setTyping(_id, !editing && v.trim().isNotEmpty),
                  decoration: InputDecoration(
                    hintText: 'Message',
                    hintStyle: TextStyle(color: c.textMuted),
                    counterText: '',
                    isDense: true,
                    filled: true,
                    fillColor: c.page,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide(color: c.border)),
                    enabledBorder:
                        OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide(color: c.border)),
                    focusedBorder:
                        OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide(color: c.brand)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 46,
                height: 46,
                child: canSend
                    ? IconButton.filled(
                        tooltip: editing ? 'Save edit' : 'Send',
                        onPressed: _send,
                        style: IconButton.styleFrom(backgroundColor: c.brandFill, foregroundColor: c.onBrandFill),
                        icon: Icon(editing ? Icons.check_rounded : Icons.send_rounded, size: 22),
                      )
                    : IconButton.filled(
                        tooltip: 'Record a voice message',
                        onPressed: () {
                          _ctrl.setTyping(_id, false);
                          setState(() => _recording = true);
                        },
                        style: IconButton.styleFrom(backgroundColor: c.brandFill, foregroundColor: c.onBrandFill),
                        icon: const Icon(Icons.mic_none_rounded, size: 24),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---- attachments

  static const _maxBytes = {'image': 10 << 20, 'video': 50 << 20, 'voice': 10 << 20, 'file': 25 << 20};
  static const _docExtensions = ['pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'odt', 'ods', 'txt', 'csv', 'zip'];
  static const _videoExtensions = {'mp4', 'mov', 'm4v', '3gp'};

  bool get _hasCamera {
    try {
      return Platform.isAndroid || Platform.isIOS;
    } catch (_) {
      return false;
    }
  }

  void _toast(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Checks the size limit, then queues the file. [deleteAfter] removes the
  /// original (a temp recording) once the controller has its own copy.
  Future<void> _sendFile(String kind, File file,
      {required String name, String caption = '', int? durationMs, bool deleteAfter = false}) async {
    final size = await file.length();
    if (size > _maxBytes[kind]!) {
      final limit = _maxBytes[kind]! >> 20;
      _toast(kind == 'image'
          ? 'This photo is larger than $limit MB.'
          : kind == 'video'
              ? 'Videos can be at most $limit MB. Trim it and try again.'
              : 'Files can be at most $limit MB.');
      return;
    }
    await _ctrl.sendFile(_id, kind, file, name: name, caption: caption, durationMs: durationMs, replyToSeq: _replyTo?.seq);
    if (deleteAfter) {
      try {
        await file.delete();
      } catch (_) {}
    }
    if (mounted) setState(() => _replyTo = null);
    if (_scroll.hasClients) {
      _scroll.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    }
  }

  void _showAttachSheet() {
    final c = context.colors;
    Widget tile(IconData icon, String label, Future<void> Function() onTap) => ListTile(
          leading: CircleAvatar(backgroundColor: c.brandSoft, foregroundColor: c.brand, child: Icon(icon, size: 22)),
          title: Text(label, style: TextStyle(color: c.text, fontWeight: FontWeight.w500)),
          minTileHeight: 56,
          onTap: () {
            Navigator.pop(context);
            onTap();
          },
        );
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            if (_hasCamera) tile(Icons.photo_camera_outlined, 'Camera', _pickCameraPhoto),
            if (_hasCamera) tile(Icons.videocam_outlined, 'Record video', _pickCameraVideo),
            tile(Icons.photo_library_outlined, 'Photos and videos', _pickGallery),
            tile(Icons.description_outlined, 'Document', _pickDocument),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// Shows the story a message answered, while it is still there.
  void _openStory(StoryReply reply) {
    final stories = _ctrl.stories;
    final person = stories.personOf(reply.id);
    if (person != null) {
      openStories(context, _ctrl, [person], 0, storyId: reply.id);
    } else if (stories.own.any((s) => s.id == reply.id)) {
      openOwnStories(context, _ctrl, storyId: reply.id);
    } else {
      _toast('This story is no longer available.');
    }
  }

  final _picker = ImagePicker();

  Future<void> _pickCameraPhoto() async {
    try {
      final x = await _picker.pickImage(source: ImageSource.camera, maxWidth: 1600, maxHeight: 1600, imageQuality: 80);
      if (x != null) await _previewAndSend([PickedMedia(file: File(x.path), isVideo: false, name: x.name)]);
    } catch (_) {
      _toast('The camera could not be opened.');
    }
  }

  Future<void> _pickCameraVideo() async {
    try {
      final x = await _picker.pickVideo(source: ImageSource.camera, maxDuration: const Duration(minutes: 3));
      if (x != null) await _previewAndSend([PickedMedia(file: File(x.path), isVideo: true, name: x.name)]);
    } catch (_) {
      _toast('The camera could not be opened.');
    }
  }

  Future<void> _pickGallery() async {
    try {
      // Photos are resized and re-compressed here; the server also strips their metadata.
      final picked = await _picker.pickMultipleMedia(maxWidth: 1600, maxHeight: 1600, imageQuality: 80, limit: 10);
      if (picked.isEmpty) return;
      final items = [
        for (final x in picked.take(10))
          PickedMedia(
            file: File(x.path),
            isVideo: _videoExtensions.contains(x.name.split('.').last.toLowerCase()),
            name: x.name,
          ),
      ];
      await _previewAndSend(items);
    } catch (_) {
      _toast('Your photos could not be opened.');
    }
  }

  Future<void> _previewAndSend(List<PickedMedia> items) async {
    final conv = _ctrl.conversation(_id);
    final caption = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => SendPreviewPage(items: items, recipient: conv?.title ?? 'chat')),
    );
    if (caption == null) return;
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      await _sendFile(it.isVideo ? 'video' : 'image', it.file, name: it.name, caption: i == 0 ? caption : '');
    }
  }

  Future<void> _pickDocument() async {
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: _docExtensions);
      final f = result?.files.single;
      if (f == null || f.path == null) return;
      if (!mounted) return;
      final c = context.colors;
      final conv = _ctrl.conversation(_id);
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('Send to ${conv?.title ?? 'this chat'}?'),
          content: Text('${f.name}\n${formatBytes(f.size)}'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: c.brandFill, foregroundColor: c.onBrandFill),
              onPressed: () => Navigator.pop(d, true),
              child: const Text('Send'),
            ),
          ],
        ),
      );
      if (ok == true) await _sendFile('file', File(f.path!), name: f.name);
    } catch (_) {
      _toast('The file could not be opened.');
    }
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.message,
    required this.mine,
    required this.myId,
    required this.state,
    required this.replied,
    required this.repliedIsMine,
    required this.peerName,
    required this.onLongPress,
    required this.controller,
    required this.onReactionTap,
    this.senderName,
    this.highlighted = false,
    this.onTapFailed,
    this.onQuoteTap,
    this.onStoryTap,
  });

  final VoidCallback? onStoryTap;
  final MessagingController controller;
  final ChatMessage message;
  final bool mine;
  final String? myId;
  final bool highlighted;
  final VoidCallback? onQuoteTap;
  final ValueChanged<String>? onReactionTap;

  /// Groups: the sender's name above the first of their messages in a run.
  final String? senderName;
  final DeliveryState? state;
  final (ChatMessage?, int)? replied;
  final bool repliedIsMine;
  final String peerName;
  final VoidCallback onLongPress;
  final VoidCallback? onTapFailed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final bg = mine ? c.brandFill : c.surface;
    final fg = mine ? c.onBrandFill : c.text;
    final meta = mine ? c.onBrandFill.withValues(alpha: 0.75) : c.textMuted;
    const r = Radius.circular(16);
    const tail = Radius.circular(4);
    final time = DateFormat.Hm().format(message.createdAt);
    if (message.deleted) return _deletedBubble(context, time);
    final visual = message.type == 'image' || message.type == 'video';
    final mediaWidth = (MediaQuery.of(context).size.width * 0.68).clamp(180.0, 280.0);
    final hasText = message.text.trim().isNotEmpty;
    final meta0 = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (message.editedAt != null) ...[
          Text('Edited', style: TextStyle(fontSize: 11, color: meta, fontStyle: FontStyle.italic)),
          const SizedBox(width: 4),
        ],
        Text(time, style: TextStyle(fontSize: 11, color: meta, fontFeatures: const [FontFeature.tabularFigures()])),
        if (state != null) ...[
          const SizedBox(width: 3),
          DeliveryTicks(state: state!, size: 15, color: meta, readColor: mine ? const Color(0xFF9EE7FF) : null),
        ],
      ],
    );

    Widget? media;
    switch (message.type) {
      case 'image':
        media = SizedBox(width: mediaWidth, child: ImageContent(message: message, controller: controller));
      case 'video':
        media = SizedBox(width: mediaWidth, child: VideoContent(message: message, controller: controller));
      case 'voice':
        media = VoiceContent(message: message, controller: controller, mine: mine);
      case 'file':
        media = ConstrainedBox(
          constraints: BoxConstraints(maxWidth: mediaWidth),
          child: FileContent(message: message, controller: controller, mine: mine),
        );
    }

    return _frame(
      context,
      ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
        child: GestureDetector(
          onLongPress: onLongPress,
          onTap: onTapFailed,
          child: Container(
            padding: visual ? const EdgeInsets.fromLTRB(4, 4, 4, 6) : const EdgeInsets.fromLTRB(12, 8, 10, 6),
            decoration: BoxDecoration(
              color: bg,
              border: mine ? null : Border.all(color: c.border, width: 0.5),
              borderRadius: BorderRadius.only(
                topLeft: r,
                topRight: r,
                bottomLeft: mine ? r : tail,
                bottomRight: mine ? tail : r,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (senderName != null)
                  Padding(
                    padding: visual ? const EdgeInsets.fromLTRB(8, 2, 8, 4) : const EdgeInsets.only(bottom: 2),
                    child: Text(senderName!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.brand)),
                  ),
                if (message.forwarded)
                  Padding(
                    padding: visual ? const EdgeInsets.fromLTRB(6, 2, 6, 4) : const EdgeInsets.only(bottom: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.shortcut, size: 14, color: meta),
                        const SizedBox(width: 4),
                        Text('Forwarded', style: TextStyle(fontSize: 12, color: meta, fontStyle: FontStyle.italic)),
                      ],
                    ),
                  ),
                if (message.story != null)
                  InkWell(
                    onTap: onStoryTap,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.amp_stories_outlined, size: 16, color: meta),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              switch ((mine, message.story!.reaction)) {
                                (true, true) => 'You reacted to their story',
                                (true, false) => 'You replied to their story',
                                (false, true) => 'Reacted to your story',
                                (false, false) => 'Replied to your story',
                              },
                              style: TextStyle(fontSize: 13, color: meta),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (replied != null)
                  Padding(
                    padding: visual ? const EdgeInsets.fromLTRB(4, 4, 4, 0) : EdgeInsets.zero,
                    child: GestureDetector(onTap: onQuoteTap, child: _quote(context, fg)),
                  ),
                if (media != null) media,
                if (hasText || media == null)
                  Padding(
                    padding: visual
                        ? const EdgeInsets.fromLTRB(8, 6, 6, 0)
                        : (media != null ? const EdgeInsets.only(top: 6) : EdgeInsets.zero),
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.end,
                      spacing: 8,
                      children: [
                        // Plain text: selectable text takes long presses and
                        // drags on touch screens, which would block the actions
                        // menu and swipe-to-reply. "Copy text" is in the menu.
                        Text(message.text, style: TextStyle(fontSize: 16, color: fg, height: 1.35)),
                        Padding(padding: const EdgeInsets.only(top: 4), child: meta0),
                      ],
                    ),
                  )
                else
                  Padding(
                    padding: EdgeInsets.only(top: 4, right: visual ? 6 : 0),
                    child: SizedBox(
                        width: visual ? mediaWidth - 6 : null, child: Align(alignment: Alignment.centerRight, child: meta0)),
                  ),
                if (message.failed)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('Not sent. Tap for options.',
                        style: TextStyle(fontSize: 12, color: mine ? c.onBrandFill : c.error, fontWeight: FontWeight.w600)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Aligns the bubble, adds its reactions underneath and the search highlight.
  Widget _frame(BuildContext context, Widget bubble) {
    final c = context.colors;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      color: highlighted ? c.brandSoft : Colors.transparent,
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Column(
        crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
            children: [Flexible(child: bubble)],
          ),
          if (message.reactions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: ReactionChips(message: message, myId: myId, onTap: onReactionTap),
            ),
        ],
      ),
    );
  }

  Widget _deletedBubble(BuildContext context, String time) {
    final c = context.colors;
    return _frame(
      context,
      GestureDetector(
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 10, 6),
          decoration: BoxDecoration(
            color: c.surface,
            border: Border.all(color: c.border, width: 0.5),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.block, size: 16, color: c.textMuted),
              const SizedBox(width: 6),
              Flexible(
                child: Text(mine ? 'You deleted this message' : deletedPreview,
                    style: TextStyle(fontSize: 15, color: c.textSecondary, fontStyle: FontStyle.italic)),
              ),
              const SizedBox(width: 8),
              Text(time, style: TextStyle(fontSize: 11, color: c.textMuted, fontFeatures: const [FontFeature.tabularFigures()])),
            ],
          ),
        ),
      ),
    );
  }

  Widget _quote(BuildContext context, Color fg) {
    final c = context.colors;
    final (msg, _) = replied!;
    final who = repliedIsMine ? 'You' : peerName;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border(left: BorderSide(color: mine ? c.onBrandFill : c.brand, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(who, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: mine ? c.onBrandFill : c.brand)),
          Text(msg == null ? 'Earlier message' : previewFor(msg),
              maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: fg.withValues(alpha: 0.8))),
        ],
      ),
    );
  }
}

class _DayChip extends StatelessWidget {
  const _DayChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 10),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: c.border, width: 0.5),
        ),
        child: Text(label, style: TextStyle(fontSize: 12, color: c.textSecondary, fontWeight: FontWeight.w500)),
      ),
    );
  }
}

class _UnreadDivider extends StatelessWidget {
  const _UnreadDivider();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(child: Divider(color: c.brand.withValues(alpha: 0.4), thickness: 0.5)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Text('Unread messages', style: TextStyle(fontSize: 12, color: c.brand, fontWeight: FontWeight.w600)),
          ),
          Expanded(child: Divider(color: c.brand.withValues(alpha: 0.4), thickness: 0.5)),
        ],
      ),
    );
  }
}

/// States plainly what protects these messages today.
class _EncryptionNote extends StatelessWidget {
  const _EncryptionNote();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      child: Container(
        margin: const EdgeInsets.fromLTRB(24, 12, 24, 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: c.warningSurface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.warningBorder, width: 0.5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_outline, size: 14, color: c.warning),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                'Messages are encrypted between your phone and our server. They are not end-to-end encrypted.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: c.warning, height: 1.35),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
