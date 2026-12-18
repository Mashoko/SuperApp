import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';
import 'package:video_player/video_player.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_api.dart';
import '../../data/story_models.dart';
import '../messaging_controller.dart';
import '../widgets/story_widgets.dart';
import 'story_audience_view.dart';

/// Asks what to post, then opens the page for it.
Future<void> addStory(BuildContext context, MessagingController controller, {ImagePicker? picker}) async {
  final c = context.colors;
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  void toast(String text) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
  if (controller.stories.own.length >= maxActiveStories) {
    toast('You can have up to $maxActiveStories stories at a time. Delete one to post another.');
    return;
  }
  final choice = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: c.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
    builder: (sheet) {
      Widget tile(String value, IconData icon, String label) => ListTile(
            minTileHeight: 52,
            leading: Icon(icon, color: c.text),
            title: Text(label, style: TextStyle(fontSize: 16, color: c.text)),
            onTap: () => Navigator.pop(sheet, value),
          );
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 2),
              child: Text('Add a story', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: c.text)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('It disappears after 24 hours.', style: TextStyle(fontSize: 14, color: c.textSecondary)),
            ),
            tile('text', Icons.notes_rounded, 'Write text'),
            tile('gallery', Icons.photo_library_outlined, 'Choose a photo or video'),
            tile('photo', Icons.photo_camera_outlined, 'Take a photo'),
            tile('video', Icons.videocam_outlined, 'Record a video (30 seconds)'),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
  if (choice == null) return;

  Widget page;
  if (choice == 'text') {
    page = StoryComposeView.text(controller: controller);
  } else {
    final p = picker ?? ImagePicker();
    final XFile? x;
    try {
      x = switch (choice) {
        'photo' => await p.pickImage(source: ImageSource.camera, maxWidth: 1600, maxHeight: 1600, imageQuality: 80),
        'video' => await p.pickVideo(source: ImageSource.camera, maxDuration: maxStoryVideo),
        _ => await p.pickMedia(maxWidth: 1600, maxHeight: 1600, imageQuality: 80),
      };
    } catch (_) {
      toast(choice == 'gallery' ? 'Your photos could not be opened.' : 'The camera could not be opened.');
      return;
    }
    if (x == null) return;
    final video = choice == 'video' || const {'mp4', 'mov', 'm4v', '3gp'}.contains(x.name.split('.').last.toLowerCase());
    page = StoryComposeView.file(controller: controller, file: File(x.path), video: video);
  }
  if (!navigator.mounted) return;
  final posted = await navigator.push<bool>(MaterialPageRoute(builder: (_) => page));
  if (posted == true) toast('Story posted');
}

/// Writes a text story, or previews a photo or video with a caption. Stays
/// open with the reason when posting fails, so nothing typed is lost.
/// Pops with true once posted.
class StoryComposeView extends StatefulWidget {
  const StoryComposeView.text({super.key, required this.controller})
      : file = null,
        video = false;
  const StoryComposeView.file({super.key, required this.controller, required File this.file, required this.video});

  final MessagingController controller;
  final File? file;
  final bool video;

  @override
  State<StoryComposeView> createState() => _StoryComposeViewState();
}

class _StoryComposeViewState extends State<StoryComposeView> {
  // One id for every attempt: a retry after a lost answer cannot post twice.
  final String _clientId = const Uuid().v4();
  final _text = TextEditingController();
  String _color = 'purple';
  StoryAudience? _audience;
  bool _posting = false;
  double _progress = 0;
  String? _error;

  VideoPlayerController? _video;
  bool _videoReady = false;

  /// Why this video cannot be posted at all.
  String? _videoProblem;

  bool get _isText => widget.file == null;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
    widget.controller.stories.audience().then((a) {
      if (mounted) setState(() => _audience = a);
    }, onError: (Object _) {});
    if (widget.video) unawaited(_openVideo());
  }

  Future<void> _openVideo() async {
    final file = widget.file!;
    if (await file.length() > maxStoryVideoBytes) {
      if (mounted) setState(() => _videoProblem = 'This video is too large. Stories can be at most 20 MB.');
      return;
    }
    final v = VideoPlayerController.file(file);
    _video = v;
    try {
      await v.initialize();
      if (!mounted) return;
      setState(() {
        _videoReady = true;
        if (v.value.duration > maxStoryVideo + const Duration(seconds: 1)) {
          _videoProblem = 'This video is too long. Stories can be at most 30 seconds.';
        }
      });
      await v.setLooping(true);
      await v.play();
    } catch (_) {
      // No preview on this phone; the server still checks the video.
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _video?.dispose();
    super.dispose();
  }

  bool get _canPost => !_posting && _videoProblem == null && (!_isText || _text.text.trim().isNotEmpty);

  Future<void> _post() async {
    FocusScope.of(context).unfocus();
    unawaited(_video?.pause());
    setState(() {
      _posting = true;
      _progress = 0;
      _error = null;
    });
    String problem;
    try {
      final stories = widget.controller.stories;
      if (_isText) {
        await stories.postText(_clientId, _text.text.trim(), _color);
      } else {
        await stories.postFile(_clientId, widget.file!, video: widget.video, caption: _text.text, onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        });
      }
      if (mounted) Navigator.of(context).pop(true);
      return;
    } on MessagingApiException catch (e) {
      problem = e.status == 429 ? 'You have posted a lot of stories. Try again later.' : e.message;
    } catch (_) {
      problem = 'Could not post. Check your connection and try again.';
    }
    if (mounted) {
      setState(() {
        _posting = false;
        _error = problem;
      });
    }
  }

  Future<void> _chooseAudience() async {
    final a = await Navigator.of(context).push<StoryAudience>(
      MaterialPageRoute(builder: (_) => StoryAudienceView(controller: widget.controller)),
    );
    if (a != null && mounted) setState(() => _audience = a);
  }

  @override
  Widget build(BuildContext context) {
    final bg = _isText ? storyColor(_color) : Colors.black;
    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        surfaceTintColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text('New story', style: TextStyle(fontSize: 17)),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(child: _isText ? _textEditor() : _preview()),
            if (_isText) _swatches() else _caption(),
            _audienceRow(),
            if (_videoProblem ?? _error case final String message)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Semantics(
                  liveRegion: true,
                  child: Row(
                    children: [
                      const Icon(Icons.error_outline, color: Colors.white, size: 18),
                      const SizedBox(width: 8),
                      Expanded(child: Text(message, style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.35))),
                    ],
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  onPressed: _canPost ? _post : null,
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: const Color(0xFF1B1B1F),
                    disabledBackgroundColor: Colors.white24,
                    disabledForegroundColor: Colors.white70,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  child: Text(
                    !_posting
                        ? 'Post story'
                        : _isText
                            ? 'Posting…'
                            : 'Posting ${(_progress * 100).clamp(0, 100).round()}%',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()]),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _textEditor() => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          child: TextField(
            controller: _text,
            autofocus: true,
            enabled: !_posting,
            maxLines: null,
            maxLength: maxStoryText,
            textAlign: TextAlign.center,
            textCapitalization: TextCapitalization.sentences,
            cursorColor: Colors.white,
            style: TextStyle(
                color: Colors.white, fontSize: storyTextSize(_text.text), height: 1.3, fontWeight: FontWeight.w600),
            decoration: const InputDecoration(
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
              hintText: 'Write something',
              hintStyle: TextStyle(color: Colors.white70),
              counterStyle: TextStyle(color: Colors.white70),
            ),
          ),
        ),
      );

  Widget _swatches() => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (final MapEntry(:key, :value) in storyColors.entries)
            Semantics(
              button: true,
              selected: key == _color,
              label: '${value.label} background',
              child: InkResponse(
                radius: 24,
                onTap: _posting ? null : () => setState(() => _color = key),
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: Center(
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: value.color,
                        border: Border.all(color: Colors.white, width: key == _color ? 3 : 1),
                      ),
                      child: key == _color ? const Icon(Icons.check, size: 16, color: Colors.white) : null,
                    ),
                  ),
                ),
              ),
            ),
        ],
      );

  Widget _preview() {
    if (!widget.video) return Center(child: Image.file(widget.file!, fit: BoxFit.contain));
    final v = _video;
    if (_videoReady && v != null) {
      return Center(child: AspectRatio(aspectRatio: v.value.aspectRatio, child: VideoPlayer(v)));
    }
    return const Center(child: Icon(Icons.videocam_outlined, color: Colors.white70, size: 56));
  }

  Widget _caption() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: TextField(
          controller: _text,
          enabled: !_posting,
          minLines: 1,
          maxLines: 4,
          maxLength: maxStoryText,
          textCapitalization: TextCapitalization.sentences,
          style: const TextStyle(fontSize: 16, color: Colors.white),
          decoration: InputDecoration(
            hintText: 'Add a caption',
            hintStyle: const TextStyle(color: Colors.white70),
            counterText: '',
            filled: true,
            fillColor: Colors.white.withValues(alpha: 0.12),
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
          ),
        ),
      );

  Widget _audienceRow() {
    final a = _audience;
    final nobody = a != null && a.people.isEmpty;
    return Material(
      color: Colors.transparent,
      child: ListTile(
        minTileHeight: 52,
        enabled: !_posting,
        leading: const Icon(Icons.visibility_outlined, color: Colors.white),
        title: Text(a?.label ?? 'Who can see this', style: const TextStyle(fontSize: 15, color: Colors.white)),
        subtitle: nobody
            ? const Text('Nobody yet. People see your stories once you have both messaged each other.',
                style: TextStyle(fontSize: 13, color: Colors.white, height: 1.35))
            : null,
        trailing: const Icon(Icons.chevron_right, color: Colors.white),
        onTap: _chooseAudience,
      ),
    );
  }
}
