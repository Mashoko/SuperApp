import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../../../core/app_colors.dart';
import '../../../../core/di/inject.dart';
import '../../../call/presentation/viewmodels/call_viewmodel.dart';
import '../../data/messaging_models.dart';
import '../messaging_controller.dart';
import '../widgets/messaging_widgets.dart';

/// One chat: messages newest at the bottom, a composer that stays above the
/// keyboard, and a header with presence, typing and a voice-call button.
class ConversationView extends StatefulWidget {
  const ConversationView({super.key, required this.conversationId, required this.controller});

  final String conversationId;
  final MessagingController controller;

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
  bool _loadingOlder = false;

  /// First unread seq when the chat was opened, for the "Unread messages" divider.
  int? _firstUnreadSeq;

  @override
  void initState() {
    super.initState();
    final conv = _ctrl.conversation(_id);
    if (conv != null && conv.unread > 0) _firstUnreadSeq = conv.readSeq + 1;
    _ctrl.openConversation(_id);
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

  void _send() {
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

  void _showActions(ChatMessage m) {
    final c = context.colors;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            if (m.failed) ...[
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
            if (m.seq != null)
              ListTile(
                leading: Icon(Icons.reply, color: c.text),
                title: Text('Reply', style: TextStyle(color: c.text)),
                onTap: () {
                  Navigator.pop(sheet);
                  setState(() => _replyTo = m);
                  _focus.requestFocus();
                },
              ),
            ListTile(
              leading: Icon(Icons.copy, color: c.text),
              title: Text('Copy text', style: TextStyle(color: c.text)),
              onTap: () {
                Navigator.pop(sheet);
                Clipboard.setData(ClipboardData(text: m.text));
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
              },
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
    return ListenableBuilder(
      listenable: _ctrl,
      builder: (context, _) {
        final conv = _ctrl.conversation(_id);
        final peer = conv?.peer;
        final typing = _ctrl.isTyping(_id);
        final subtitle = typing ? 'typing…' : presenceLine(peer);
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
            title: Row(
              children: [
                ChatAvatar(name: conv?.title ?? '', size: 38, online: peer?.online ?? false),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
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
                            style: TextStyle(fontSize: 13, color: typing || (peer?.online ?? false) ? c.brand : c.textSecondary)),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              if (peer != null)
                IconButton(
                  tooltip: 'Voice call',
                  icon: Icon(Icons.call_outlined, color: c.brand),
                  onPressed: () => _call(peer),
                ),
              const SizedBox(width: 4),
            ],
          ),
          body: Column(
            children: [
              ConnectionStrip(status: _ctrl.connection),
              Expanded(child: _messageList(conv, messages)),
              if (_replyTo != null) _replyBar(conv),
              _composer(),
            ],
          ),
        );
      },
    );
  }

  Widget _messageList(ChatConversation? conv, List<ChatMessage> messages) {
    final c = context.colors;
    final myId = _ctrl.myId;
    final bySeq = {for (final m in messages) if (m.seq != null) m.seq!: m};

    // Build oldest-first with separators, then reverse for a bottom-anchored list.
    final items = <Widget>[];
    if (!_ctrl.hasOlder(_id) || messages.isEmpty) items.add(const _EncryptionNote());
    DateTime? lastDay;
    var dividerShown = false;
    for (final m in messages) {
      final day = DateTime(m.createdAt.year, m.createdAt.month, m.createdAt.day);
      if (lastDay == null || day != lastDay) {
        items.add(_DayChip(label: dateSeparator(m.createdAt)));
        lastDay = day;
      }
      final first = _firstUnreadSeq;
      if (!dividerShown && first != null && m.seq != null && m.seq! >= first && m.senderId != myId) {
        items.add(const _UnreadDivider());
        dividerShown = true;
      }
      final mine = m.senderId == myId;
      items.add(_Bubble(
        key: ValueKey(m.clientId),
        message: m,
        mine: mine,
        state: mine ? deliveryStateOf(m, conv) : null,
        replied: m.replyToSeq == null ? null : (bySeq[m.replyToSeq!], m.replyToSeq!),
        repliedIsMine: m.replyToSeq != null && bySeq[m.replyToSeq!]?.senderId == myId,
        peerName: conv?.title ?? '',
        onLongPress: () => _showActions(m),
        onTapFailed: m.failed ? () => _showActions(m) : null,
      ));
    }
    if (_loadingOlder) {
      items.insert(0, Padding(
        padding: const EdgeInsets.all(12),
        child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand))),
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

  Widget _replyBar(ChatConversation? conv) {
    final c = context.colors;
    final r = _replyTo!;
    final who = r.senderId == _ctrl.myId ? 'You' : (conv?.title ?? '');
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
                Text(r.text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: c.textSecondary)),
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

  Widget _composer() {
    final c = context.colors;
    final canSend = _text.text.trim().isNotEmpty;
    return Container(
      decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.border, width: 0.5))),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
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
                  onChanged: (v) => _ctrl.setTyping(_id, v.trim().isNotEmpty),
                  decoration: InputDecoration(
                    hintText: 'Message',
                    hintStyle: TextStyle(color: c.textMuted),
                    counterText: '',
                    isDense: true,
                    filled: true,
                    fillColor: c.page,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide(color: c.border)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide(color: c.border)),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide(color: c.brand)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 46,
                height: 46,
                child: IconButton.filled(
                  tooltip: 'Send',
                  onPressed: canSend ? _send : null,
                  style: IconButton.styleFrom(
                    backgroundColor: c.brandFill,
                    foregroundColor: c.onBrandFill,
                    disabledBackgroundColor: c.inset,
                    disabledForegroundColor: c.textMuted,
                  ),
                  icon: const Icon(Icons.send_rounded, size: 22),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    super.key,
    required this.message,
    required this.mine,
    required this.state,
    required this.replied,
    required this.repliedIsMine,
    required this.peerName,
    required this.onLongPress,
    this.onTapFailed,
  });

  final ChatMessage message;
  final bool mine;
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

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: [
          Flexible(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
              child: GestureDetector(
                onLongPress: onLongPress,
                onTap: onTapFailed,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 8, 10, 6),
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
                      if (replied != null) _quote(context, fg),
                      Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.end,
                        spacing: 8,
                        children: [
                          SelectableText.rich(
                            TextSpan(text: message.text),
                            style: TextStyle(fontSize: 16, color: fg, height: 1.35),
                            onTap: onTapFailed,
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(time,
                                    style: TextStyle(fontSize: 11, color: meta, fontFeatures: const [FontFeature.tabularFigures()])),
                                if (state != null) ...[
                                  const SizedBox(width: 3),
                                  DeliveryTicks(state: state!, size: 15, color: meta, readColor: mine ? const Color(0xFF9EE7FF) : null),
                                ],
                              ],
                            ),
                          ),
                        ],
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
          ),
        ],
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
          Text(msg?.text ?? 'Earlier message',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 14, color: fg.withValues(alpha: 0.8))),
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
