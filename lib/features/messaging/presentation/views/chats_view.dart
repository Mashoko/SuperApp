import 'package:flutter/material.dart';

import '../../../../core/app_colors.dart';
import '../../../../core/di/inject.dart';
import '../../data/messaging_models.dart';
import '../messaging_controller.dart';
import '../widgets/messaging_widgets.dart';
import 'conversation_view.dart';
import 'new_chat_view.dart';

enum _Filter { all, unread }

/// Messages home: every conversation, newest first, with search and an
/// unread filter. Updates live from [MessagingController].
class ChatsView extends StatefulWidget {
  const ChatsView({super.key, this.controller});

  /// Injected in tests; the app uses the registered controller.
  final MessagingController? controller;

  @override
  State<ChatsView> createState() => _ChatsViewState();
}

class _ChatsViewState extends State<ChatsView> {
  late final MessagingController _ctrl = widget.controller ?? getIt<MessagingController>();
  final _search = TextEditingController();
  _Filter _filter = _Filter.all;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _ctrl.start();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<ChatConversation> _visible() {
    final q = _query.trim().toLowerCase();
    return _ctrl.conversations.where((c) {
      if (_filter == _Filter.unread && c.unread == 0) return false;
      if (q.isEmpty) return true;
      final peer = c.peer;
      return c.title.toLowerCase().contains(q) ||
          (peer?.phone.contains(q) ?? false) ||
          (c.lastMessage?.preview.toLowerCase().contains(q) ?? false);
    }).toList();
  }

  void _open(ChatConversation c) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ConversationView(conversationId: c.id, controller: _ctrl),
    ));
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
        title: Text('Messages', style: TextStyle(color: c.text, fontWeight: FontWeight.w700, fontSize: 22)),
        actions: [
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
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: TextField(
                  controller: _search,
                  onChanged: (v) => setState(() => _query = v),
                  style: TextStyle(fontSize: 16, color: c.text),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Search chats',
                    hintStyle: TextStyle(color: c.textMuted),
                    prefixIcon: Icon(Icons.search, color: c.textMuted),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: Icon(Icons.close, color: c.textMuted),
                            onPressed: () {
                              _search.clear();
                              setState(() => _query = '');
                            },
                          ),
                    isDense: true,
                    filled: true,
                    fillColor: c.surface,
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.brand)),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                child: Row(
                  children: [
                    _FilterChip(label: 'All', selected: _filter == _Filter.all, onTap: () => setState(() => _filter = _Filter.all)),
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
      floatingActionButton: FloatingActionButton(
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
    if (_ctrl.conversations.isEmpty) {
      return _CenteredMessage(
        icon: Icons.forum_outlined,
        title: 'No chats yet',
        body: 'Message anyone who uses the app. Pick someone from your contacts or type their number.',
        action: 'Start a chat',
        onAction: _newChat,
      );
    }
    if (list.isEmpty) {
      return _CenteredMessage(
        icon: Icons.search_off,
        title: _filter == _Filter.unread && _query.isEmpty ? 'You are all caught up' : 'No matching chats',
        body: _filter == _Filter.unread && _query.isEmpty ? 'Chats with new messages show up here.' : 'Try a different name or number.',
      );
    }
    return RefreshIndicator(
      color: c.brand,
      onRefresh: _ctrl.refreshConversations,
      child: ListView.separated(
        padding: const EdgeInsets.only(bottom: 96),
        itemCount: list.length,
        separatorBuilder: (_, __) => Padding(
          padding: const EdgeInsets.only(left: 80),
          child: Divider(height: 1, thickness: 0.5, color: c.border),
        ),
        itemBuilder: (_, i) => _ConversationRow(
          conversation: list[i],
          myId: _ctrl.myId,
          typing: _ctrl.isTyping(list[i].id),
          onTap: () => _open(list[i]),
        ),
      ),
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
  const _ConversationRow({required this.conversation, required this.myId, required this.typing, required this.onTap});

  final ChatConversation conversation;
  final String? myId;
  final bool typing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final conv = conversation;
    final last = conv.lastMessage;
    final mine = last != null && last.senderId == myId;
    final unread = conv.unread > 0;
    DeliveryState? state;
    if (mine) {
      state = last.seq <= conv.peerReadSeq
          ? DeliveryState.read
          : last.seq <= conv.peerDeliveredSeq
              ? DeliveryState.delivered
              : DeliveryState.sent;
    }
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            ChatAvatar(name: conv.title, online: conv.peer?.online ?? false),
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
                          color: unread ? c.brand : c.textMuted,
                          fontWeight: unread ? FontWeight.w600 : FontWeight.w400,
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
                      if (!typing && last != null && _typeIcons[last.type] != null) ...[
                        Icon(_typeIcons[last.type], size: 16, color: c.textSecondary),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          typing ? 'typing…' : (last?.preview ?? 'No messages yet'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            color: typing ? c.brand : (unread ? c.text : c.textSecondary),
                            fontStyle: last == null && !typing ? FontStyle.italic : FontStyle.normal,
                          ),
                        ),
                      ),
                      if (unread) ...[
                        const SizedBox(width: 8),
                        Container(
                          constraints: const BoxConstraints(minWidth: 22),
                          height: 22,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(color: c.brandFill, borderRadius: BorderRadius.circular(11)),
                          child: Text(
                            conv.unread > 99 ? '99+' : '${conv.unread}',
                            semanticsLabel: '${conv.unread} unread',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: c.onBrandFill,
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
      child: Padding(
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
