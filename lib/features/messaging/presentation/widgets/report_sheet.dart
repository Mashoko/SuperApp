import 'package:flutter/material.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_api.dart';
import '../messaging_controller.dart';

/// What is being reported, and the words that go with it.
class ReportTarget {
  const ReportTarget.message(
      {required this.conversationId, required int this.seq, required String this.userId, required String this.name})
      : kind = 'message',
        storyId = null,
        groupTitle = null;
  const ReportTarget.person({required this.conversationId, required String this.userId, required String this.name})
      : kind = 'person',
        storyId = null,
        seq = null,
        groupTitle = null;
  const ReportTarget.group({required this.conversationId, required String this.groupTitle})
      : kind = 'group',
        storyId = null,
        seq = null,
        userId = null,
        name = null;
  const ReportTarget.story({required String this.storyId, required String this.userId, required String this.name})
      : kind = 'story',
        conversationId = '',
        seq = null,
        groupTitle = null;

  final String kind;

  /// Empty for a story, which belongs to no chat.
  final String conversationId;
  final String? storyId;
  final int? seq;
  final String? userId;
  final String? name;
  final String? groupTitle;

  String get title => switch (kind) {
        'message' => 'Report message',
        'person' => 'Report $name',
        'story' => "Report $name's story",
        _ => 'Report "$groupTitle"',
      };

  /// Exactly what staff will see.
  String get shares => switch (kind) {
        'message' => 'Staff will see this message and nothing else from your chats.',
        'story' => 'Staff will see this story and nothing else.',
        'person' => "Staff will see $name's last 5 messages in this chat and nothing else from your chats.",
        _ => "Staff will see this group's last 5 messages from other people and nothing else from your chats.",
      };
}

const _reasons = [
  ('spam', 'Spam'),
  ('abuse', 'Harassment or abuse'),
  ('scam', 'Scam or fraud'),
  ('other', 'Something else'),
];

/// Opens the report sheet. Shows a note once sent.
Future<void> showReportSheet(BuildContext context, MessagingController controller, ReportTarget target) async {
  final sent = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.colors.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
    builder: (_) => _ReportSheet(controller: controller, target: target),
  );
  if (sent == true && context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Report sent. Thank you.')));
  }
}

class _ReportSheet extends StatefulWidget {
  const _ReportSheet({required this.controller, required this.target});

  final MessagingController controller;
  final ReportTarget target;

  @override
  State<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<_ReportSheet> {
  final _note = TextEditingController();
  String? _reason;
  bool _block = false;
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final t = widget.target;
    if (_reason == null || _sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      if (t.storyId != null) {
        await widget.controller
            .reportStory(t.storyId!, authorId: t.userId!, reason: _reason!, note: _note.text, block: _block);
      } else {
        await widget.controller.report(
          conversationId: t.conversationId,
          kind: t.kind,
          reason: _reason!,
          seq: t.seq,
          userId: t.kind == 'group' ? null : t.userId,
          note: _note.text,
          block: _block,
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } on MessagingApiException catch (e) {
      if (mounted) {
        setState(() => _error = e.status == 429 ? 'You have sent a lot of reports today. Try again tomorrow.' : e.message);
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not send the report. Check your connection.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = widget.target;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(t.title, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: c.text)),
              const SizedBox(height: 4),
              Text(t.shares, style: TextStyle(fontSize: 14, color: c.textSecondary, height: 1.4)),
              const SizedBox(height: 8),
              for (final (value, label) in _reasons)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  minTileHeight: 48,
                  leading: Icon(_reason == value ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      color: _reason == value ? c.brand : c.textMuted),
                  title: Text(label, style: TextStyle(fontSize: 16, color: c.text)),
                  onTap: _sending ? null : () => setState(() => _reason = value),
                ),
              const SizedBox(height: 4),
              TextField(
                controller: _note,
                maxLength: 500,
                maxLines: 3,
                minLines: 1,
                enabled: !_sending,
                textCapitalization: TextCapitalization.sentences,
                style: TextStyle(fontSize: 16, color: c.text),
                decoration: InputDecoration(
                  labelText: 'Anything staff should know (optional)',
                  labelStyle: TextStyle(color: c.textSecondary),
                  filled: true,
                  fillColor: c.page,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                  enabledBorder:
                      OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                  focusedBorder:
                      OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.brand)),
                ),
              ),
              if (t.kind != 'group' && !widget.controller.isBlocked(t.userId))
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _block,
                  activeColor: c.brand,
                  title: Text('Also block ${t.name}', style: TextStyle(fontSize: 16, color: c.text)),
                  onChanged: _sending ? null : (v) => setState(() => _block = v ?? false),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 4),
                  child: Text(_error!, style: TextStyle(fontSize: 14, color: c.error)),
                ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  onPressed: _reason == null || _sending ? null : _send,
                  style: FilledButton.styleFrom(
                    backgroundColor: c.error,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  child: _sending
                      ? const SizedBox(
                          width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Text('Report', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
