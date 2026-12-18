import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/app_colors.dart';
import '../../../../core/di/inject.dart';
import '../../data/messaging_api.dart';
import '../../data/messaging_models.dart';
import '../../push/messaging_push.dart';
import '../messaging_controller.dart';
import '../widgets/messaging_widgets.dart';
import '../widgets/story_widgets.dart';
import 'conversation_view.dart';
import 'new_chat_view.dart';
import 'privacy_view.dart';
import 'story_compose_view.dart';
import 'story_viewer.dart';

enum _Filter { all, unread }

/// Messages home: every conversation, newest first, with search and an
/// unread filter. Updates live from [MessagingController].
class ChatsView extends StatefulWidget {
  const ChatsView({super.key, this.controller, this.archived = false});

  /// Injected in tests; the app uses the registered controller.
  final MessagingController? controller;

  /// Shows the archived chats instead of the main list.
  final bool archived;

  @override
  State<ChatsView> createState() => _ChatsViewState();
}

class _ChatsViewState extends State<ChatsView> {
  late final MessagingController _ctrl = widget.controller ?? getIt<MessagingController>();
  final _search = TextEditingController();
  _Filter _filter = _Filter.all;
  String _query = '';

  // Message search: this phone's matches at once, then the server's.
  List<ChatMessage> _found = const [];
  bool _searchingServer = false;
  Timer? _searchDebounce;
  int _searchToken = 0;

  @override
  void initState() {
    super.initState();
    if (!widget.archived) {
      _ctrl.start();
      // First visit: ask to show message notifications (Android 13+).
      if (getIt.isRegistered<MessagingPush>()) unawaited(getIt<MessagingPush>().askPermissionOnce());
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onQuery(String v) {
    setState(() => _query = v);
    _searchDebounce?.cancel();
    final q = v.trim();
    final token = ++_searchToken;
    if (q.length < 2) {
      setState(() {
        _found = const [];
        _searchingServer = false;
      });
      return;
    }
    _ctrl.searchLocal(q).then((local) {
      if (mounted && token == _searchToken) setState(() => _found = local);
    });
    _searchDebounce = Timer(const Duration(milliseconds: 400), () async {
      setState(() => _searchingServer = true);
      try {
        final remote = await _ctrl.searchServer(q);
        if (!mounted || token != _searchToken) return;
        final seen = {for (final m in _found) '${m.conversationId}:${m.seq}'};
        final merged = [
          ..._found,
          for (final m in remote)
            if (seen.add('${m.conversationId}:${m.seq}')) m
        ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        setState(() => _found = merged);
      } catch (_) {
        // Offline: the matches on this phone stay.
      } finally {
        if (mounted && token == _searchToken) setState(() => _searchingServer = false);
      }
    });
  }

  void _clearSearch() {
    _search.clear();
    _onQuery('');
  }

  List<ChatConversation> _visible() {
    final q = _query.trim().toLowerCase();
    return _ctrl.conversations.where((c) {
      if (c.archived != widget.archived) return false;
      if (_filter == _Filter.unread && c.unread == 0) return false;
      if (q.isEmpty) return true;
      final peer = c.peer;
      return c.title.toLowerCase().contains(q) ||
          (peer?.phone.contains(q) ?? false) ||
          (c.lastMessage?.preview.toLowerCase().contains(q) ?? false);
    }).toList();
  }

  void _open(ChatConversation c, {int? focusSeq}) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ConversationView(conversationId: c.id, controller: _ctrl, focusSeq: focusSeq),
    ));
  }

  void _openArchived() {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ChatsView(controller: _ctrl, archived: true),
    ));
  }

  void _toast(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } on MessagingApiException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast('Could not update the chat. Check your connection and try again.');
    }
  }

  void _chatOptions(ChatConversation conv) {
    final c = context.colors;
    Widget tile(IconData icon, String label, Future<void> Function() action) => ListTile(
          leading: Icon(icon, color: c.text),
          title: Text(label, style: TextStyle(color: c.text)),
          minTileHeight: 52,
          onTap: () {
            Navigator.pop(context);
            _run(action);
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
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Text(conv.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: c.text)),
            ),
            // A group this user left: the server keeps no settings for them.
            if (conv.left)
              ListTile(
                leading: Icon(Icons.delete_outline, color: c.error),
                title: Text('Delete chat', style: TextStyle(color: c.error)),
                minTileHeight: 52,
                onTap: () {
                  Navigator.pop(context);
                  _ctrl.deleteLeftChat(conv.id);
                },
              )
            else ...[
              if (!conv.archived)
                conv.pinned
                    ? tile(Icons.push_pin_outlined, 'Unpin', () => _ctrl.setPinned(conv.id, false))
                    : tile(Icons.push_pin_outlined, 'Pin to top', () => _ctrl.setPinned(conv.id, true)),
              if (conv.muted)
                tile(Icons.volume_up_outlined, 'Unmute', () => _ctrl.setMuted(conv.id))
              else ...[
                tile(Icons.volume_off_outlined, 'Mute for 8 hours',
                    () => _ctrl.setMuted(conv.id, duration: const Duration(hours: 8))),
                tile(Icons.volume_off_outlined, 'Mute for 1 week',
                    () => _ctrl.setMuted(conv.id, duration: const Duration(days: 7))),
                tile(Icons.volume_off_outlined, 'Mute always', () => _ctrl.setMuted(conv.id, forever: true)),
              ],
              conv.archived
                  ? tile(Icons.unarchive_outlined, 'Unarchive', () => _ctrl.setArchived(conv.id, false))
                  : tile(Icons.archive_outlined, 'Archive', () async {
                      if (conv.pinned) await _ctrl.setPinned(conv.id, false);
                      await _ctrl.setArchived(conv.id, true);
                    }),
            ],
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _newChat() async {
    final conv = await Navigator.of(context).push<ChatConversation>(
      MaterialPageRoute(builder: (_) => NewChatView(controller: _ctrl)),
    );
    if (conv != null && mounted) _open(conv);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.page,
      appBar: AppBar(
        backgroundColor: c.page,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        foregroundColor: c.text,
        title: Text(widget.archived ? 'Archived' : 'Messages',
            style: TextStyle(color: c.text, fontWeight: FontWeight.w700, fontSize: 22)),
        actions: [
          if (!widget.archived)
            IconButton(
              tooltip: 'Privacy',
              icon: Icon(Icons.shield_outlined, color: c.textSecondary),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => PrivacyView(controller: _ctrl)),
              ),
            ),
          if (!widget.archived)
            IconButton(
              tooltip: 'New chat',
              icon: Icon(Icons.edit_square, color: c.brand),
              onPressed: _newChat,
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: ListenableBuilder(
        listenable: _ctrl,
        builder: (context, _) {
          final list = _visible();
          return Column(
            children: [
              ConnectionStrip(status: _ctrl.connection),
              // Not while searching, and only once there is someone to share with.
              if (!widget.archived && _query.isEmpty && _ctrl.conversations.isNotEmpty)
                StoriesRow(
                  controller: _ctrl,
                  onAdd: () => addStory(context, _ctrl),
                  onOpenOwn: () => openOwnStories(context, _ctrl),
                  onOpen: (people, i) => openStories(context, _ctrl, people, i),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: TextField(
                  controller: _search,
                  onChanged: _onQuery,
                  style: TextStyle(fontSize: 16, color: c.text),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: widget.archived ? 'Search archived chats' : 'Search chats and messages',
                    hintStyle: TextStyle(color: c.textMuted),
                    prefixIcon: Icon(Icons.search, color: c.textMuted),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: Icon(Icons.close, color: c.textMuted),
                            onPressed: _clearSearch,
                          ),
                    isDense: true,
                    filled: true,
                    fillColor: c.surface,
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                    enabledBorder:
                        OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                    focusedBorder:
                        OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.brand)),
                  ),
                ),
              ),
              if (!widget.archived)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                  child: Row(
                    children: [
                      _FilterChip(
                          label: 'All', selected: _filter == _Filter.all, onTap: () => setState(() => _filter = _Filter.all)),
                      const SizedBox(width: 8),
                      _FilterChip(
                        label: _ctrl.totalUnread > 0 ? 'Unread ${_ctrl.totalUnread}' : 'Unread',
                        selected: _filter == _Filter.unread,
                        onTap: () => setState(() => _filter = _Filter.unread),
                      ),
                    ],
                  ),
                ),
              Expanded(child: _body(list)),
            ],
          );
        },
      ),
      floatingActionButton: widget.archived
          ? null
          : FloatingActionButton(
              tooltip: 'New chat',
              onPressed: _newChat,
              backgroundColor: c.brandFill,
              foregroundColor: c.onBrandFill,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              child: const Icon(Icons.chat_outlined),
            ),
    );
  }

  Widget _body(List<ChatConversation> list) {
    final c = context.colors;
    if (!_ctrl.conversationsLoaded) {
      if (_ctrl.conversationsError != null) {
        return _CenteredMessage(
          icon: Icons.cloud_off_outlined,
          title: 'Could not load your chats',
          body: _ctrl.conversationsError!,
          action: 'Try again',
          onAction: _ctrl.refreshConversations,
        );
      }
      return Center(child: CircularProgressIndicator(color: c.brand));
    }
    final searching = _query.trim().length >= 2;
    if (searching) return _searchResults(list);
    final archivedCount = widget.archived ? 0 : _ctrl.archivedCount;
    if (widget.archived && list.isEmpty) {
      return const _CenteredMessage(
        icon: Icons.archive_outlined,
        title: 'No archived chats',
        body: 'Archived chats stay here until you unarchive them or a new message arrives.',
      );
    }
    if (_ctrl.conversations.isEmpty) {
      return _CenteredMessage(
        icon: Icons.forum_outlined,
        title: 'No chats yet',
        body: 'Message anyone who uses the app. Pick someone from your contacts or type their number.',
        action: 'Start a chat',
        onAction: _newChat,
      );
    }
    if (list.isEmpty && archivedCount == 0) {
      return _CenteredMessage(
        icon: Icons.search_off,
        title: _filter == _Filter.unread && _query.isEmpty ? 'You are all caught up' : 'No matching chats',
        body: _filter == _Filter.unread && _query.isEmpty
            ? 'Chats with new messages show up here.'
            : 'Try a different name or number.',
      );
    }
    return RefreshIndicator(
      color: c.brand,
      onRefresh: _ctrl.refreshConversations,
      child: ListView.separated(
        padding: const EdgeInsets.only(bottom: 96),
        itemCount: list.length + (archivedCount > 0 ? 1 : 0),
        separatorBuilder: (_, __) => Padding(
          padding: const EdgeInsets.only(left: 80),
          child: Divider(height: 1, thickness: 0.5, color: c.border),
        ),
        itemBuilder: (_, i) {
          if (archivedCount > 0) {
            if (i == 0) return _ArchivedRow(count: archivedCount, onTap: _openArchived);
            i -= 1;
          }
          return _ConversationRow(
            conversation: list[i],
            myId: _ctrl.myId,
            typing: _ctrl.typingLine(list[i].id),
            onTap: () => _open(list[i]),
            onLongPress: () => _chatOptions(list[i]),
          );
        },
      ),
    );
  }

  Widget _searchResults(List<ChatConversation> chats) {
    final c = context.colors;
    final byId = {for (final x in _ctrl.conversations) x.id: x};
    final messages = [
      for (final m in _found)
        if (byId[m.conversationId] != null && byId[m.conversationId]!.archived == widget.archived) m,
    ];
    Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
          child: Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.textSecondary)),
        );
    if (chats.isEmpty && messages.isEmpty && !_searchingServer) {
      return const _CenteredMessage(
        icon: Icons.search_off,
        title: 'Nothing found',
        body: 'No chat or message matches. Try another word, name or number.',
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 96),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        if (chats.isNotEmpty) header('Chats'),
        for (final chat in chats)
          _ConversationRow(
            conversation: chat,
            myId: _ctrl.myId,
            typing: null,
            onTap: () => _open(chat),
            onLongPress: () => _chatOptions(chat),
          ),
        if (messages.isNotEmpty || _searchingServer)
          Row(
            children: [
              Expanded(child: header('Messages')),
              if (_searchingServer)
                Padding(
                  padding: const EdgeInsets.only(right: 16, top: 8),
                  child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
                ),
            ],
          ),
        for (final m in messages)
          _MessageResult(
            message: m,
            chat: byId[m.conversationId]!,
            mine: m.senderId == _ctrl.myId,
            query: _query.trim(),
            onTap: () => _open(byId[m.conversationId]!, focusSeq: m.seq),
          ),
      ],
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? c.brandFill : c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: selected ? c.brandFill : c.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: selected ? c.onBrandFill : c.textSecondary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const _typeIcons = {
  'image': Icons.photo_outlined,
  'video': Icons.videocam_outlined,
  'voice': Icons.mic_none_rounded,
  'file': Icons.description_outlined,
};

class _ConversationRow extends StatelessWidget {
  const _ConversationRow({
    required this.conversation,
    required this.myId,
    required this.typing,
    required this.onTap,
    required this.onLongPress,
  });

  final ChatConversation conversation;
  final String? myId;

  /// "typing…" / "Rudo is typing…" while someone types, else null.
  final String? typing;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final conv = conversation;
    final last = conv.lastMessage;
    final mine = last != null && last.senderId == myId;
    final unread = conv.unread > 0;
    final deleted = last?.preview == deletedPreview;
    final typing = this.typing != null;
    final system = last?.type == 'system';
    // In groups, other people's messages say who sent them.
    final sender = conv.isGroup && last != null && !mine && !system && !deleted
        ? '${conv.nameOf(last.senderId, myId).split(' ').first}: '
        : '';
    DeliveryState? state;
    if (mine && !deleted && !system) {
      state = last.seq <= conv.peerReadSeq
          ? DeliveryState.read
          : last.seq <= conv.peerDeliveredSeq
              ? DeliveryState.delivered
              : DeliveryState.sent;
    }
    final muted = conv.muted;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            ChatAvatar(name: conv.title, online: conv.peer?.online ?? false, group: conv.isGroup),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          conv.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: c.text),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        chatListTime(last?.at ?? conv.lastActivityAt),
                        style: TextStyle(
                          fontSize: 12,
                          color: unread && !muted ? c.brand : c.textMuted,
                          fontWeight: unread && !muted ? FontWeight.w600 : FontWeight.w400,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      if (state != null && !typing) ...[
                        DeliveryTicks(state: state, size: 16),
                        const SizedBox(width: 4),
                      ],
                      if (!typing && !deleted && last != null && _typeIcons[last.type] != null) ...[
                        Icon(_typeIcons[last.type], size: 16, color: c.textSecondary),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          typing ? this.typing! : (last == null ? 'No messages yet' : '$sender${last.textFor(conv, myId)}'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            color: typing ? c.brand : (unread ? c.text : c.textSecondary),
                            fontStyle: (last == null || deleted) && !typing ? FontStyle.italic : FontStyle.normal,
                          ),
                        ),
                      ),
                      if (muted) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.volume_off_outlined, size: 16, color: c.textMuted, semanticLabel: 'Muted'),
                      ],
                      if (conv.pinned) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.push_pin_outlined, size: 16, color: c.textMuted, semanticLabel: 'Pinned'),
                      ],
                      if (unread) ...[
                        const SizedBox(width: 8),
                        Container(
                          constraints: const BoxConstraints(minWidth: 22),
                          height: 22,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: muted ? c.textMuted : c.brandFill,
                            borderRadius: BorderRadius.circular(11),
                          ),
                          child: Text(
                            conv.unread > 99 ? '99+' : '${conv.unread}',
                            semanticsLabel: '${conv.unread} unread',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: muted ? c.surface : c.onBrandFill,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ArchivedRow extends StatelessWidget {
  const _ArchivedRow({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            SizedBox(width: 48, child: Icon(Icons.archive_outlined, color: c.textSecondary)),
            const SizedBox(width: 16),
            Expanded(child: Text('Archived', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: c.text))),
            Text('$count',
                style: TextStyle(fontSize: 13, color: c.textSecondary, fontFeatures: const [FontFeature.tabularFigures()])),
          ],
        ),
      ),
    );
  }
}

/// A message found by search: the chat, the date, and the text around the match.
class _MessageResult extends StatelessWidget {
  const _MessageResult({required this.message, required this.chat, required this.mine, required this.query, required this.onTap});

  final ChatMessage message;
  final ChatConversation chat;
  final bool mine;
  final String query;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = message.text.replaceAll('\n', ' ');
    final at = text.toLowerCase().indexOf(query.toLowerCase());
    // Start shortly before the match so it is visible in one line.
    var start = at > 24 ? at - 20 : 0;
    if (start > 0) {
      final space = text.indexOf(' ', start);
      if (space >= 0 && space < at) start = space + 1;
    }
    final shown = '${start > 0 ? '…' : ''}${text.substring(start)}';
    final hit = at < 0 ? -1 : at - start + (start > 0 ? 1 : 0);
    final now = DateTime.now();
    final date = message.createdAt;
    final when = date.year == now.year && date.month == now.month && date.day == now.day
        ? DateFormat.Hm().format(date)
        : DateFormat('d MMM yyyy').format(date);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ChatAvatar(name: chat.title, size: 40, group: chat.isGroup),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(chat.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: c.text)),
                      ),
                      Text(when,
                          style: TextStyle(fontSize: 12, color: c.textMuted, fontFeatures: const [FontFeature.tabularFigures()])),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text.rich(
                    TextSpan(
                      style: TextStyle(fontSize: 14, color: c.textSecondary),
                      children: [
                        if (mine) const TextSpan(text: 'You: '),
                        if (hit < 0)
                          TextSpan(text: shown)
                        else ...[
                          TextSpan(text: shown.substring(0, hit)),
                          TextSpan(
                            text: shown.substring(hit, (hit + query.length).clamp(0, shown.length)),
                            style: TextStyle(color: c.text, fontWeight: FontWeight.w700),
                          ),
                          TextSpan(text: shown.substring((hit + query.length).clamp(0, shown.length))),
                        ],
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CenteredMessage extends StatelessWidget {
  const _CenteredMessage({required this.icon, required this.title, required this.body, this.action, this.onAction});

  final IconData icon;
  final String title;
  final String body;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      // Scrolls when large text does not fit above the keyboard.
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: c.textMuted),
            const SizedBox(height: 16),
            Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: c.text)),
            const SizedBox(height: 8),
            Text(body, textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: c.textSecondary, height: 1.4)),
            if (action != null) ...[
              const SizedBox(height: 20),
              FilledButton(
                onPressed: onAction,
                style: FilledButton.styleFrom(
                  backgroundColor: c.brandFill,
                  foregroundColor: c.onBrandFill,
                  minimumSize: const Size(0, 44),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                child: Text(action!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
