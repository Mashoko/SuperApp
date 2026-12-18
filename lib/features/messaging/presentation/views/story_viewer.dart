import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'package:video_player/video_player.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_api.dart';
import '../../data/story_models.dart';
import '../messaging_controller.dart';
import '../widgets/message_extras.dart' show quickReactions;
import '../widgets/messaging_widgets.dart';
import '../widgets/report_sheet.dart';
import '../widgets/story_widgets.dart';

/// Opens one's own stories at [storyId], or the first.
Future<void> openOwnStories(BuildContext context, MessagingController controller, {String? storyId}) {
  final own = controller.stories.own;
  if (own.isEmpty) return Future.value();
  final at = own.indexWhere((s) => s.id == storyId);
  return Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => StoryViewer(controller: controller, groups: [(person: null, stories: own)], story: at < 0 ? 0 : at),
  ));
}

/// Opens [people]'s stories at person [index], carrying on to the next person.
Future<void> openStories(BuildContext context, MessagingController controller, List<PersonStories> people, int index,
        {String? storyId}) =>
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => StoryViewer(
        controller: controller,
        groups: [for (final p in people) (person: p, stories: p.stories)],
        group: index,
        story: storyId == null ? null : people[index].stories.indexWhere((s) => s.id == storyId),
      ),
    ));

/// person is null for one's own stories.
typedef StoryGroup = ({PersonStories? person, List<Story> stories});

/// Full-screen stories: tap right for the next one, left to go back, hold to
/// pause. Text and photos show for a few seconds, videos for their length.
class StoryViewer extends StatefulWidget {
  const StoryViewer({super.key, required this.controller, required this.groups, this.group = 0, this.story});

  final MessagingController controller;

  /// Fixed while watching, so a refresh does not move things around.
  final List<StoryGroup> groups;
  final int group;

  /// Where to start; null starts at the first unseen one.
  final int? story;

  @override
  State<StoryViewer> createState() => _StoryViewerState();
}

class _StoryViewerState extends State<StoryViewer> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final List<List<Story>> _stories = [for (final g in widget.groups) List.of(g.stories)];
  late int _g = widget.group;
  late int _s = widget.story ?? widget.groups[_g].person?.startIndex ?? 0;
  late final AnimationController _progress = AnimationController(vsync: this)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) _next();
    });

  final _reply = TextEditingController();
  final _replyFocus = FocusNode();
  final Set<String> _holds = {}; // Why it is paused: touch, typing, sheet, app.
  int _token = 0;
  File? _file;
  VideoPlayerController? _video;
  bool _ready = false;
  String? _problem;
  bool _sending = false;

  // Kept until sent, so trying again cannot send a reply twice.
  String? _replyId;
  String? _replyIdText;

  PersonStories? get _person => widget.groups[_g].person;
  bool get _own => _person == null;
  Story get _story => _stories[_g][_s];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _replyFocus.addListener(() => _hold('typing', _replyFocus.hasFocus));
    // After the first frame: marking it seen redraws the list underneath.
    WidgetsBinding.instance.addPostFrameCallback((_) => _show());
    // Views are not announced, so the count may be from a while ago.
    if (_own) unawaited(widget.controller.stories.refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _progress.dispose();
    _video?.dispose();
    _reply.dispose();
    _replyFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _hold('app', state != AppLifecycleState.resumed);

  void _hold(String reason, bool on) {
    if (!mounted) return;
    final changed = on ? _holds.add(reason) : _holds.remove(reason);
    if (changed) _run();
  }

  /// Moves or pauses the progress bar and the video together.
  void _run() {
    // With a screen reader the person moves on when they are ready.
    final auto = !MediaQuery.of(context).accessibleNavigation;
    if (_ready && _holds.isEmpty) {
      if (auto) _progress.forward();
      _video?.play();
    } else {
      _progress.stop();
      _video?.pause();
    }
  }

  Future<void> _show() async {
    if (!mounted) return;
    final token = ++_token;
    final story = _story;
    final old = _video;
    _progress.stop();
    _progress.value = 0;
    setState(() {
      _file = null;
      _video = null;
      _ready = false;
      _problem = null;
    });
    unawaited(old?.dispose());

    var length = const Duration(seconds: 6);
    if (story.type == 'text') {
      // About 15 characters a second to read, between 5 and 20 seconds.
      length = Duration(milliseconds: (story.text.length * 65).clamp(5000, 20000));
    } else {
      VideoPlayerController? video;
      try {
        final file = await widget.controller.stories.fileFor(story);
        if (!mounted || token != _token) return;
        if (story.type == 'video') {
          video = VideoPlayerController.file(file);
          await video.initialize();
          if (!mounted || token != _token) {
            unawaited(video.dispose());
            return;
          }
          length = video.value.duration;
          _video = video;
        }
        _file = file;
      } catch (e) {
        if (video != null) unawaited(video.dispose().catchError((Object _) {}));
        if (!mounted || token != _token) return;
        setState(() => _problem = switch (e) {
              MessagingApiException(status: 403 || 404) => 'This story is no longer available.',
              _ when video != null => 'This video cannot be played on this phone.',
              _ => 'Could not load this story. Check your connection.',
            });
        return;
      }
    }
    _progress.duration = length > Duration.zero ? length : const Duration(seconds: 6);
    setState(() => _ready = true);
    if (!_own) widget.controller.stories.markViewed(story);
    _run();
    _prefetch();
  }

  void _prefetch() {
    final list = _stories[_g];
    final next = _s + 1 < list.length
        ? list[_s + 1]
        : _g + 1 < _stories.length
            ? _stories[_g + 1][widget.groups[_g + 1].person?.startIndex ?? 0]
            : null;
    if (next?.file != null) unawaited(widget.controller.stories.fileFor(next!).then((_) {}, onError: (Object _) {}));
  }

  void _next() {
    if (!mounted) return;
    if (_s + 1 < _stories[_g].length) {
      _s++;
    } else if (_g + 1 < _stories.length) {
      _g++;
      _s = widget.groups[_g].person?.startIndex ?? 0;
      _reply.clear();
    } else {
      Navigator.of(context).maybePop();
      return;
    }
    _show();
  }

  void _back() {
    if (_s > 0) {
      _s--;
    } else if (_g > 0) {
      _g--;
      _s = _stories[_g].length - 1;
      _reply.clear();
    }
    _show();
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(text),
        duration: const Duration(seconds: 2),
        // Above the reply bar, so trying again is not blocked.
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 124),
      ));
  }

  /// Runs [action] with the story paused.
  Future<T?> _paused<T>(Future<T?> Function() action) async {
    _hold('sheet', true);
    try {
      return await action();
    } finally {
      _hold('sheet', false);
    }
  }

  Future<void> _send({String? emoji}) async {
    final text = _reply.text.trim();
    if (_sending || (emoji == null && text.isEmpty)) return;
    final story = _story;
    final what = '${story.id} ${emoji ?? text}';
    if (_replyIdText != what) {
      _replyId = const Uuid().v4();
      _replyIdText = what;
    }
    setState(() => _sending = true);
    try {
      await widget.controller.stories
          .reply(story, clientId: _replyId!, text: emoji == null ? text : null, emoji: emoji);
      _replyIdText = null;
      if (!mounted) return;
      if (emoji == null) _reply.clear();
      _replyFocus.unfocus();
      _toast(emoji == null ? 'Reply sent' : 'Reaction sent');
    } on MessagingApiException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast('Not sent. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _report() async {
    final p = _person!;
    await _paused(() => showReportSheet(
        context, widget.controller, ReportTarget.story(storyId: _story.id, userId: p.user.id, name: p.user.name)));
    // Blocked from the sheet: their stories are not for this user any more.
    if (mounted && widget.controller.isBlocked(p.user.id)) Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final c = context.colors;
    final story = _story;
    await _paused(() async {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          backgroundColor: c.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: Text('Delete this story?', style: TextStyle(color: c.text)),
          content: Text('It disappears for everyone now.', style: TextStyle(color: c.textSecondary)),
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
      if (ok != true) return;
      try {
        await widget.controller.stories.delete(story);
      } on MessagingApiException catch (e) {
        return _toast(e.message);
      } catch (_) {
        return _toast('Could not delete. Check your connection.');
      }
      if (!mounted) return;
      final list = _stories[_g]..removeWhere((s) => s.id == story.id);
      if (list.isEmpty) {
        Navigator.of(context).pop();
        return;
      }
      if (_s >= list.length) _s = list.length - 1;
      unawaited(_show());
    });
  }

  Future<void> _viewers() => _paused(() => showModalBottomSheet<void>(
        context: context,
        backgroundColor: context.colors.surface,
        isScrollControlled: true,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
        builder: (_) => _ViewersSheet(load: () => widget.controller.stories.viewers(_story)),
      ));

  @override
  Widget build(BuildContext context) {
    final story = _story;
    final bg = story.type == 'text' ? storyColor(story.color) : Colors.black;
    return Scaffold(
      backgroundColor: bg,
      body: SafeArea(
        child: Column(
          children: [
            _bars(),
            _header(story),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _content(story),
                  _touch(),
                ],
              ),
            ),
            if (story.type != 'text' && story.text.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 140),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                  child: Text(story.text,
                      textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 16, height: 1.4)),
                ),
              ),
            if (_own) _ownBar(story) else _replyBar(),
          ],
        ),
      ),
    );
  }

  Widget _bars() => Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
        child: Semantics(
          label: 'Story ${_s + 1} of ${_stories[_g].length}',
          child: AnimatedBuilder(
            animation: _progress,
            builder: (_, __) => Row(
              children: [
                for (var i = 0; i < _stories[_g].length; i++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: LinearProgressIndicator(
                        minHeight: 3,
                        borderRadius: BorderRadius.circular(2),
                        value: i < _s
                            ? 1
                            : i > _s
                                ? 0
                                : _progress.value,
                        color: Colors.white,
                        backgroundColor: Colors.white30,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );

  Widget _header(Story story) {
    final name = _person?.user.name ?? 'Your story';
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      child: Row(
        children: [
          if (!_own) ...[ChatAvatar(name: name, size: 36), const SizedBox(width: 10)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600)),
                Text(storyAge(story.createdAt), style: const TextStyle(color: Colors.white, fontSize: 13)),
              ],
            ),
          ),
          if (_own)
            IconButton(
              tooltip: 'Delete story',
              color: Colors.white,
              icon: const Icon(Icons.delete_outline),
              onPressed: _delete,
            )
          else
            IconButton(
              tooltip: 'Report story',
              color: Colors.white,
              icon: const Icon(Icons.flag_outlined),
              onPressed: _report,
            ),
          IconButton(
            tooltip: 'Close',
            color: Colors.white,
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _content(Story story) {
    if (_problem != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(_problem!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 16, height: 1.4)),
        ),
      );
    }
    if (story.type == 'text') {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          child: Text(
            story.text,
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white, fontSize: storyTextSize(story.text), height: 1.3, fontWeight: FontWeight.w600),
          ),
        ),
      );
    }
    final video = _video;
    if (video != null && _ready) {
      return Center(child: AspectRatio(aspectRatio: video.value.aspectRatio, child: VideoPlayer(video)));
    }
    final file = _file;
    if (file == null || story.type == 'video') return const Center(child: CircularProgressIndicator(color: Colors.white));
    return Image.file(
      file,
      fit: BoxFit.contain,
      semanticLabel: story.text.isEmpty ? 'Photo' : story.text,
      errorBuilder: (_, __, ___) =>
          const Center(child: Text('This photo cannot be shown on this phone.', style: TextStyle(color: Colors.white))),
    );
  }

  Widget _touch() {
    Widget zone(String label, int flex, VoidCallback onTap) => Expanded(
          flex: flex,
          child: Semantics(
            button: true,
            label: label,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _replyFocus.hasFocus ? _replyFocus.unfocus() : onTap(),
              onLongPressStart: (_) => _hold('touch', true),
              onLongPressEnd: (_) => _hold('touch', false),
              onLongPressCancel: () => _hold('touch', false),
            ),
          ),
        );
    return Row(children: [zone('Previous story', 1, _back), zone('Next story', 2, _next)]);
  }

  Widget _ownBar(Story story) => ListenableBuilder(
        listenable: widget.controller.stories,
        builder: (_, __) {
          final n = widget.controller.stories.find(story.id)?.viewCount ?? story.viewCount;
          return Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: TextButton.icon(
              onPressed: _viewers,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                minimumSize: const Size(88, 48),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              icon: const Icon(Icons.visibility_outlined, size: 20),
              label: Text(n == 1 ? '1 view' : '$n views',
                  style: const TextStyle(fontSize: 15, fontFeatures: [FontFeature.tabularFigures()])),
            ),
          );
        },
      );

  Widget _replyBar() => Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final e in quickReactions)
                  Semantics(
                    button: true,
                    label: 'React with $e',
                    excludeSemantics: true,
                    child: InkResponse(
                      radius: 24,
                      onTap: _sending ? null : () => _send(emoji: e),
                      child: SizedBox(
                        width: 48,
                        height: 44,
                        // White shows only where the phone has no colour emoji.
                        child: Center(child: Text(e, style: const TextStyle(fontSize: 26, color: Colors.white))),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: _reply,
                    focusNode: _replyFocus,
                    minLines: 1,
                    maxLines: 4,
                    maxLength: 4096,
                    textCapitalization: TextCapitalization.sentences,
                    style: const TextStyle(fontSize: 16, color: Colors.white),
                    cursorColor: Colors.white,
                    decoration: InputDecoration(
                      hintText: 'Reply to ${_person!.user.name.split(' ').first}',
                      hintStyle: const TextStyle(color: Colors.white),
                      counterText: '',
                      filled: true,
                      fillColor: Colors.black26,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Colors.white70)),
                      enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Colors.white70)),
                      focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: Colors.white, width: 2)),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Send reply',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  color: Colors.white,
                  icon: const Icon(Icons.send_rounded),
                  onPressed: _sending ? null : _send,
                ),
              ],
            ),
          ],
        ),
      );
}

class _ViewersSheet extends StatefulWidget {
  const _ViewersSheet({required this.load});

  final Future<StoryViewers> Function() load;

  @override
  State<_ViewersSheet> createState() => _ViewersSheetState();
}

class _ViewersSheetState extends State<_ViewersSheet> {
  late Future<StoryViewers> _viewers = widget.load();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget note(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          child: Text(text, style: TextStyle(fontSize: 15, color: c.textSecondary, height: 1.4)),
        );
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text('Viewed by', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: c.text)),
            ),
            Flexible(
              child: FutureBuilder(
                future: _viewers,
                builder: (context, snap) {
                  if (snap.connectionState != ConnectionState.done) {
                    return Padding(
                      padding: const EdgeInsets.all(24),
                      child: Center(heightFactor: 1, child: CircularProgressIndicator(color: c.brand)),
                    );
                  }
                  final data = snap.data;
                  if (data == null) {
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        note('Could not load who viewed this. Check your connection.'),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                          child: TextButton(
                            style: TextButton.styleFrom(foregroundColor: c.brand, minimumSize: const Size(0, 44)),
                            onPressed: () => setState(() => _viewers = widget.load()),
                            child: const Text('Try again'),
                          ),
                        ),
                      ],
                    );
                  }
                  if (!data.readReceipts) return note("Your read receipts are off, so you can't see who viewed your stories.");
                  if (data.viewers.isEmpty) return note('No views yet. People who turned off read receipts are not shown.');
                  return ListView(
                    shrinkWrap: true,
                    children: [
                      for (final v in data.viewers)
                        ListTile(
                          leading: ChatAvatar(name: v.user.name, size: 40),
                          title: Text(v.user.name, style: TextStyle(fontSize: 16, color: c.text)),
                          trailing: Text(chatListTime(v.at),
                              style: TextStyle(
                                  fontSize: 13, color: c.textSecondary, fontFeatures: const [FontFeature.tabularFigures()])),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
