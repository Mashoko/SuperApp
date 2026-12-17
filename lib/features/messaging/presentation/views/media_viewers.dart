import 'dart:io';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_models.dart';

/// Full-screen photo with pinch-zoom and share.
class ImageViewerPage extends StatelessWidget {
  const ImageViewerPage({super.key, required this.file, this.caption = ''});

  final File file;
  final String caption;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        actions: [
          IconButton(
            tooltip: 'Share',
            icon: const Icon(Icons.share_outlined),
            onPressed: () => SharePlus.instance.share(ShareParams(files: [XFile(file.path)])),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: InteractiveViewer(
              minScale: 1,
              maxScale: 5,
              child: Center(child: Image.file(file, fit: BoxFit.contain)),
            ),
          ),
          if (caption.trim().isNotEmpty)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Text(caption, style: const TextStyle(color: Colors.white, fontSize: 16, height: 1.4)),
              ),
            ),
        ],
      ),
    );
  }
}

/// Plays a downloaded video with play/pause and a scrubber.
class VideoPlayerPage extends StatefulWidget {
  const VideoPlayerPage({super.key, required this.file});

  final File file;

  @override
  State<VideoPlayerPage> createState() => _VideoPlayerPageState();
}

class _VideoPlayerPageState extends State<VideoPlayerPage> {
  late final VideoPlayerController _video = VideoPlayerController.file(widget.file);
  Object? _error;

  @override
  void initState() {
    super.initState();
    _video.addListener(_tick);
    _video.initialize().then((_) {
      if (mounted) {
        setState(() {});
        _video.play();
      }
    }, onError: (Object e) {
      if (mounted) setState(() => _error = e);
    });
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _video.removeListener(_tick);
    _video.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = _video.value;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white, elevation: 0),
      body: SafeArea(
        child: _error != null
            ? const Center(child: Text('This video cannot be played on this phone.', style: TextStyle(color: Colors.white70)))
            : !v.isInitialized
                ? const Center(child: CircularProgressIndicator(color: Colors.white))
                : Column(
                    children: [
                      Expanded(
                        child: GestureDetector(
                          onTap: () => v.isPlaying ? _video.pause() : _video.play(),
                          child: Center(child: AspectRatio(aspectRatio: v.aspectRatio, child: VideoPlayer(_video))),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 4, 16, 12),
                        child: Row(
                          children: [
                            IconButton(
                              tooltip: v.isPlaying ? 'Pause' : 'Play',
                              color: Colors.white,
                              icon: Icon(v.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 32),
                              onPressed: () => v.isPlaying ? _video.pause() : _video.play(),
                            ),
                            Expanded(
                              child: VideoProgressIndicator(
                                _video,
                                allowScrubbing: true,
                                colors: const VideoProgressColors(playedColor: Colors.white, bufferedColor: Colors.white24, backgroundColor: Colors.white12),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Text(
                              '${formatDuration(v.position.inMilliseconds)} / ${formatDuration(v.duration.inMilliseconds)}',
                              style: const TextStyle(color: Colors.white70, fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]),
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

/// A photo or video picked to send.
class PickedMedia {
  const PickedMedia({required this.file, required this.isVideo, required this.name});

  final File file;
  final bool isVideo;
  final String name;
}

/// Shows what is about to be sent and takes one caption (applied to the first
/// item, as in most chat apps). Pops with the caption, or null if cancelled.
class SendPreviewPage extends StatefulWidget {
  const SendPreviewPage({super.key, required this.items, required this.recipient});

  final List<PickedMedia> items;
  final String recipient;

  @override
  State<SendPreviewPage> createState() => _SendPreviewPageState();
}

class _SendPreviewPageState extends State<SendPreviewPage> {
  final _caption = TextEditingController();
  int _index = 0;

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final items = widget.items;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(items.length == 1 ? 'Send to ${widget.recipient}' : '${_index + 1} of ${items.length}',
            style: const TextStyle(fontSize: 17)),
      ),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              itemCount: items.length,
              onPageChanged: (i) => setState(() => _index = i),
              itemBuilder: (_, i) {
                final item = items[i];
                if (!item.isVideo) {
                  return InteractiveViewer(child: Center(child: Image.file(item.file, fit: BoxFit.contain)));
                }
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.videocam_outlined, color: Colors.white70, size: 56),
                      const SizedBox(height: 12),
                      Text(item.name, style: const TextStyle(color: Colors.white70)),
                      const SizedBox(height: 4),
                      Text(formatBytes(item.file.lengthSync()), style: const TextStyle(color: Colors.white54, fontSize: 13)),
                    ],
                  ),
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _caption,
                      minLines: 1,
                      maxLines: 4,
                      maxLength: 1024,
                      style: const TextStyle(fontSize: 16, color: Colors.white),
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(
                        hintText: 'Add a caption',
                        hintStyle: const TextStyle(color: Colors.white54),
                        counterText: '',
                        filled: true,
                        fillColor: Colors.white.withValues(alpha: 0.1),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 48,
                    height: 48,
                    child: IconButton.filled(
                      tooltip: 'Send',
                      style: IconButton.styleFrom(backgroundColor: c.brandFill, foregroundColor: c.onBrandFill),
                      onPressed: () => Navigator.of(context).pop(_caption.text),
                      icon: const Icon(Icons.send_rounded),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
