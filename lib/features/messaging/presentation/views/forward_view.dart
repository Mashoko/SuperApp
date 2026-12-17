import 'package:flutter/material.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_api.dart';
import '../../data/messaging_models.dart';
import '../messaging_controller.dart';
import '../widgets/messaging_widgets.dart';

/// Pick up to [MessagingController.maxForward] chats to forward [message] to.
/// Pops with true once it was sent.
class ForwardView extends StatefulWidget {
  const ForwardView({super.key, required this.controller, required this.message});

  final MessagingController controller;
  final ChatMessage message;

  @override
  State<ForwardView> createState() => _ForwardViewState();
}

class _ForwardViewState extends State<ForwardView> {
  final _chosen = <String>[];
  String _query = '';
  bool _sending = false;
  String? _error;

  MessagingController get _ctrl => widget.controller;

  void _toggle(String id) {
    setState(() {
      _error = null;
      if (_chosen.remove(id)) return;
      if (_chosen.length >= MessagingController.maxForward) {
        _error = 'You can forward to up to ${MessagingController.maxForward} chats at a time.';
        return;
      }
      _chosen.add(id);
    });
  }

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await _ctrl.forward(widget.message.conversationId, widget.message.seq!, List.of(_chosen));
      if (mounted) Navigator.pop(context, true);
    } on MessagingApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = 'Could not forward. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final q = _query.trim().toLowerCase();
    final chats = _ctrl.conversations
        .where((x) => q.isEmpty || x.title.toLowerCase().contains(q) || (x.peer?.phone.contains(q) ?? false))
        .toList();
    return Scaffold(
      backgroundColor: c.page,
      appBar: AppBar(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: c.text,
        elevation: 0,
        shape: Border(bottom: BorderSide(color: c.border, width: 0.5)),
        title: Text('Forward to', style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: TextField(
              onChanged: (v) => setState(() => _query = v),
              style: TextStyle(fontSize: 16, color: c.text),
              decoration: InputDecoration(
                hintText: 'Search chats',
                hintStyle: TextStyle(color: c.textMuted),
                prefixIcon: Icon(Icons.search, color: c.textMuted),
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
          Expanded(
            child: ListView.builder(
              itemCount: chats.length,
              itemBuilder: (_, i) {
                final chat = chats[i];
                final selected = _chosen.contains(chat.id);
                return CheckboxListTile(
                  value: selected,
                  onChanged: _sending ? null : (_) => _toggle(chat.id),
                  activeColor: c.brandFill,
                  checkColor: c.onBrandFill,
                  controlAffinity: ListTileControlAffinity.trailing,
                  secondary: ChatAvatar(name: chat.title, size: 40),
                  title: Text(chat.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.text, fontSize: 16)),
                  subtitle: chat.peer == null || chat.peer!.name == chat.peer!.phone
                      ? null
                      : Text(chat.peer!.phone, style: TextStyle(color: c.textSecondary, fontSize: 13)),
                );
              },
            ),
          ),
          Container(
            decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.border, width: 0.5))),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(_error!, style: TextStyle(color: c.error, fontSize: 14)),
                      ),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _chosen.isEmpty ? 'Choose up to ${MessagingController.maxForward} chats' : '${_chosen.length} of ${MessagingController.maxForward} chosen',
                            style: TextStyle(color: c.textSecondary, fontSize: 14, fontFeatures: const [FontFeature.tabularFigures()]),
                          ),
                        ),
                        FilledButton.icon(
                          onPressed: _chosen.isEmpty || _sending ? null : _send,
                          style: FilledButton.styleFrom(
                            backgroundColor: c.brandFill,
                            foregroundColor: c.onBrandFill,
                            minimumSize: const Size(0, 44),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          icon: _sending
                              ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrandFill))
                              : const Icon(Icons.send_rounded, size: 18),
                          label: const Text('Forward'),
                        ),
                      ],
                    ),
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
