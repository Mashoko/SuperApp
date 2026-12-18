import 'package:flutter/material.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_api.dart';
import '../../data/story_models.dart';
import '../messaging_controller.dart';
import '../widgets/messaging_widgets.dart';

/// Who sees the stories posted from now on. Pops with the saved choice.
class StoryAudienceView extends StatefulWidget {
  const StoryAudienceView({super.key, required this.controller});

  final MessagingController controller;

  @override
  State<StoryAudienceView> createState() => _StoryAudienceViewState();
}

class _StoryAudienceViewState extends State<StoryAudienceView> {
  StoryAudience? _audience;
  String _mode = 'chats';
  Set<String> _except = {};
  Set<String> _only = {};
  bool _failed = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _failed = false);
    try {
      final a = await widget.controller.stories.audience();
      if (!mounted) return;
      setState(() {
        _audience = a;
        _mode = a.mode;
        _except = {...a.except};
        _only = {...a.only};
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Set<String> get _chosen => _mode == 'only' ? _only : _except;

  bool get _canSave => !_saving && (_mode == 'chats' || _chosen.isNotEmpty);

  Future<void> _save() async {
    setState(() => _saving = true);
    String? problem;
    try {
      final saved = await widget.controller.stories.setAudience(_mode, _mode == 'chats' ? const {} : _chosen);
      if (mounted) Navigator.of(context).pop(saved);
      return;
    } on MessagingApiException catch (e) {
      problem = e.message;
    } catch (_) {
      problem = 'Could not save. Check your connection.';
    }
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(problem)));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final a = _audience;
    return Scaffold(
      backgroundColor: c.page,
      appBar: AppBar(
        backgroundColor: c.page,
        surfaceTintColor: Colors.transparent,
        foregroundColor: c.text,
        elevation: 0,
        title: Text('Who can see my stories', style: TextStyle(color: c.text, fontWeight: FontWeight.w600, fontSize: 18)),
      ),
      body: a == null
          ? Center(
              child: _failed
                  ? Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('Could not load this setting. Check your connection.',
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
                    )
                  : CircularProgressIndicator(color: c.brand),
            )
          : _content(a),
    );
  }

  Widget _content(StoryAudience a) {
    final c = context.colors;
    Widget option(String mode, String title, String note) => ListTile(
          minTileHeight: 60,
          enabled: !_saving,
          selected: _mode == mode,
          leading: Icon(_mode == mode ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: _mode == mode ? c.brand : c.textMuted),
          title: Text(title, style: TextStyle(fontSize: 16, color: c.text)),
          subtitle: Text(note, style: TextStyle(fontSize: 14, color: c.textSecondary)),
          onTap: () => setState(() => _mode = mode),
        );
    final picking = _mode != 'chats';
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 16),
            children: [
              option('chats', 'People I chat with', 'You have both sent each other a message'),
              option('except', 'People I chat with, except', 'Everyone but the people you choose'),
              option('only', 'Only share with', 'Just the people you choose'),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Text(
                  'This applies to stories you post from now on. People you block never see your stories.',
                  style: TextStyle(fontSize: 13, color: c.textMuted, height: 1.4),
                ),
              ),
              if (picking) ...[
                Divider(height: 1, thickness: 0.5, color: c.border),
                if (a.people.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'There is nobody to choose yet. People appear here once you have both messaged each other.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 15, color: c.textSecondary, height: 1.4),
                    ),
                  ),
                for (final p in a.people)
                  CheckboxListTile(
                    value: _chosen.contains(p.id),
                    activeColor: c.brand,
                    enabled: !_saving,
                    secondary: ChatAvatar(name: p.name, size: 40),
                    title: Text(p.name, style: TextStyle(fontSize: 16, color: c.text)),
                    onChanged: (v) => setState(() => v == true ? _chosen.add(p.id) : _chosen.remove(p.id)),
                  ),
              ],
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton(
                onPressed: _canSave ? _save : null,
                style: FilledButton.styleFrom(
                  backgroundColor: c.brandFill,
                  foregroundColor: c.onBrandFill,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                child: Text(
                  !picking || _chosen.isNotEmpty ? 'Save' : 'Choose at least one person',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
