import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_models.dart';
import '../messaging_controller.dart';
import '../views/media_viewers.dart';

bool get _isMobile {
  try {
    return Platform.isAndroid || Platform.isIOS;
  } catch (_) {
    return false;
  }
}

/// Opens a downloaded document: the share sheet on phones (where "Open with"
/// lives), the desktop's default app elsewhere.
Future<void> openDocument(BuildContext context, File file, String name) async {
  if (_isMobile) {
    await SharePlus.instance.share(ShareParams(files: [XFile(file.path, name: name)], fileNameOverrides: [name]));
  } else if (!await launchUrl(Uri.file(file.path))) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No app can open this file.')));
    }
  }
}

void _snack(BuildContext context, Object e) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))));
}

/// Circular progress with the percentage, used over uploads and downloads.
class _Progress extends StatelessWidget {
  const _Progress({required this.value, this.color = Colors.white});

  final double? value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 44,
      height: 44,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CircularProgressIndicator(value: value, strokeWidth: 3, color: color, backgroundColor: color.withValues(alpha: 0.25)),
          if (value != null)
            Text('${(value! * 100).round()}%',
                style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ photo

class ImageContent extends StatefulWidget {
  const ImageContent({super.key, required this.message, required this.controller});

  final ChatMessage message;
  final MessagingController controller;

  @override
  State<ImageContent> createState() => _ImageContentState();
}

class _ImageContentState extends State<ImageContent> {
  File? _file;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ImageContent old) {
    super.didUpdateWidget(old);
    if (old.message.attachment?.id != widget.message.attachment?.id && _file == null) _load();
  }

  Future<void> _load() async {
    final m = widget.message;
    if (m.localPath != null && File(m.localPath!).existsSync()) {
      setState(() => _file = File(m.localPath!));
      return;
    }
    final a = m.attachment;
    if (a == null) return;
    try {
      // Photos are small (resized before sending), so they download on sight.
      final f = await widget.controller.fileFor(a);
      if (mounted) setState(() => _file = f);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final m = widget.message;
    final a = m.attachment;
    final ratio = a?.aspectRatio ?? 4 / 3;
    final upload = widget.controller.uploadProgress(m.clientId);
    final download = a == null ? null : widget.controller.downloadProgress(a.id);
    final file = _file;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: AspectRatio(
        aspectRatio: ratio,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (file != null)
              GestureDetector(
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => ImageViewerPage(file: file, caption: m.text),
                )),
                child: Semantics(
                  label: m.text.isEmpty ? 'Photo' : 'Photo: ${m.text}',
                  image: true,
                  child: Image.file(file, fit: BoxFit.cover, cacheWidth: 900, gaplessPlayback: true),
                ),
              )
            else
              Container(
                color: c.inset,
                alignment: Alignment.center,
                child: _error != null
                    ? IconButton(
                        tooltip: 'Try downloading again',
                        icon: Icon(Icons.refresh, color: c.textSecondary),
                        onPressed: () {
                          setState(() => _error = null);
                          _load();
                        },
                      )
                    : _Progress(value: download, color: c.textSecondary),
              ),
            if (upload != null)
              Container(
                color: Colors.black.withValues(alpha: 0.35),
                alignment: Alignment.center,
                child: _Progress(value: upload),
              ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ video

class VideoContent extends StatefulWidget {
  const VideoContent({super.key, required this.message, required this.controller});

  final ChatMessage message;
  final MessagingController controller;

  @override
  State<VideoContent> createState() => _VideoContentState();
}

class _VideoContentState extends State<VideoContent> {
  bool _opening = false;

  Future<void> _open() async {
    final m = widget.message;
    File? file;
    if (m.localPath != null && File(m.localPath!).existsSync()) {
      file = File(m.localPath!);
    } else if (m.attachment != null) {
      setState(() => _opening = true);
      try {
        file = await widget.controller.fileFor(m.attachment!);
      } catch (e) {
        if (mounted) _snack(context, e);
      } finally {
        if (mounted) setState(() => _opening = false);
      }
    }
    if (file == null || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => VideoPlayerPage(file: file!)));
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.message;
    final a = m.attachment;
    final upload = widget.controller.uploadProgress(m.clientId);
    final download = a == null ? null : widget.controller.downloadProgress(a.id);
    final busy = upload != null || _opening;
    final duration = a?.durationMs ?? m.localDurationMs;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: AspectRatio(
        aspectRatio: a?.aspectRatio ?? 16 / 9,
        child: Material(
          color: const Color(0xFF15121C),
          child: InkWell(
            onTap: busy ? null : _open,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Center(
                  child: busy
                      ? _Progress(value: upload ?? download)
                      : Container(
                          width: 52,
                          height: 52,
                          decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.18), shape: BoxShape.circle),
                          child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 34, semanticLabel: 'Play video'),
                        ),
                ),
                Positioned(
                  left: 10,
                  bottom: 8,
                  child: Row(
                    children: [
                      const Icon(Icons.videocam_outlined, color: Colors.white70, size: 16),
                      const SizedBox(width: 4),
                      Text(
                        [if (duration != null) formatDuration(duration), if (a != null) formatBytes(a.size)].join(' · '),
                        style: const TextStyle(color: Colors.white70, fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ voice

/// Only one voice message plays at a time across the app.
class _VoiceHub {
  static _VoiceContentState? playing;
}

class VoiceContent extends StatefulWidget {
  const VoiceContent({super.key, required this.message, required this.controller, required this.mine});

  final ChatMessage message;
  final MessagingController controller;
  final bool mine;

  @override
  State<VoiceContent> createState() => _VoiceContentState();
}

class _VoiceContentState extends State<VoiceContent> {
  final _player = AudioPlayer();
  final _subs = <StreamSubscription<Object?>>[];
  PlayerState _state = PlayerState.stopped;
  Duration _position = Duration.zero;
  Duration? _duration;
  double _rate = 1;
  bool _loading = false;
  bool _sourceSet = false;

  @override
  void initState() {
    super.initState();
    _subs.add(_player.onPlayerStateChanged.listen((s) {
      if (mounted) setState(() => _state = s);
    }));
    _subs.add(_player.onPositionChanged.listen((p) {
      if (mounted) setState(() => _position = p);
    }));
    _subs.add(_player.onDurationChanged.listen((d) {
      if (mounted && d > Duration.zero) setState(() => _duration = d);
    }));
    _subs.add(_player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _position = Duration.zero);
    }));
  }

  @override
  void dispose() {
    if (_VoiceHub.playing == this) _VoiceHub.playing = null;
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    super.dispose();
  }

  int? get _knownMs => _duration?.inMilliseconds ?? widget.message.attachment?.durationMs ?? widget.message.localDurationMs;

  Future<void> _toggle() async {
    if (_state == PlayerState.playing) {
      await _player.pause();
      return;
    }
    final other = _VoiceHub.playing;
    if (other != null && other != this && other.mounted) await other._player.pause();
    _VoiceHub.playing = this;
    if (!_sourceSet) {
      final m = widget.message;
      File? file;
      if (m.localPath != null && File(m.localPath!).existsSync()) {
        file = File(m.localPath!);
      } else if (m.attachment != null) {
        setState(() => _loading = true);
        try {
          file = await widget.controller.fileFor(m.attachment!);
        } catch (e) {
          if (mounted) _snack(context, e);
        } finally {
          if (mounted) setState(() => _loading = false);
        }
      }
      if (file == null) return;
      await _player.setSource(DeviceFileSource(file.path));
      _sourceSet = true;
    }
    await _player.setPlaybackRate(_rate);
    await _player.resume();
  }

  Future<void> _cycleRate() async {
    final next = _rate == 1 ? 1.5 : (_rate == 1.5 ? 2.0 : 1.0);
    setState(() => _rate = next);
    if (_state == PlayerState.playing) await _player.setPlaybackRate(next);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final mine = widget.mine;
    final fg = mine ? c.onBrandFill : c.brand;
    final track = mine ? c.onBrandFill.withValues(alpha: 0.3) : c.border;
    final upload = widget.controller.uploadProgress(widget.message.clientId);
    final total = _knownMs ?? 0;
    final progress = total > 0 ? (_position.inMilliseconds / total).clamp(0.0, 1.0) : 0.0;
    final playing = _state == PlayerState.playing;
    final shown = playing || _position > Duration.zero ? _position.inMilliseconds : total;

    return SizedBox(
      width: 240,
      child: Row(
        children: [
          SizedBox(
            width: 44,
            height: 44,
            child: upload != null || _loading
                ? Padding(
                    padding: const EdgeInsets.all(6),
                    child: CircularProgressIndicator(
                      value: upload ?? (widget.message.attachment == null ? null : widget.controller.downloadProgress(widget.message.attachment!.id)),
                      strokeWidth: 2.5,
                      color: fg,
                    ),
                  )
                : IconButton(
                    tooltip: playing ? 'Pause' : 'Play voice message',
                    onPressed: _toggle,
                    icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: fg, size: 30),
                  ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                    activeTrackColor: fg,
                    inactiveTrackColor: track,
                    thumbColor: fg,
                  ),
                  child: Slider(
                    value: progress,
                    onChanged: total > 0 && _sourceSet
                        ? (v) => _player.seek(Duration(milliseconds: (v * total).round()))
                        : null,
                    semanticFormatterCallback: (_) => '${formatDuration(_position.inMilliseconds)} of ${formatDuration(total)}',
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(formatDuration(shown),
                      style: TextStyle(fontSize: 12, color: mine ? c.onBrandFill.withValues(alpha: 0.8) : c.textMuted, fontFeatures: const [FontFeature.tabularFigures()])),
                ),
              ],
            ),
          ),
          Semantics(
            button: true,
            label: 'Playback speed ${_rate == 1 ? 1 : _rate}x',
            child: InkWell(
              onTap: _cycleRate,
              borderRadius: BorderRadius.circular(6),
              child: Container(
                constraints: const BoxConstraints(minWidth: 40, minHeight: 32),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: track),
                ),
                child: Text('${_rate == 1 ? '1' : _rate}×',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ document

class FileContent extends StatefulWidget {
  const FileContent({super.key, required this.message, required this.controller, required this.mine});

  final ChatMessage message;
  final MessagingController controller;
  final bool mine;

  @override
  State<FileContent> createState() => _FileContentState();
}

class _FileContentState extends State<FileContent> {
  bool _busy = false;

  String get _name => widget.message.attachment?.name ?? widget.message.localName ?? 'File';

  Future<void> _open() async {
    final m = widget.message;
    File? file;
    if (m.localPath != null && File(m.localPath!).existsSync()) {
      file = File(m.localPath!);
    } else if (m.attachment != null) {
      setState(() => _busy = true);
      try {
        file = await widget.controller.fileFor(m.attachment!);
      } catch (e) {
        if (mounted) _snack(context, e);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
    if (file != null && mounted) await openDocument(context, file, _name);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final mine = widget.mine;
    final m = widget.message;
    final a = m.attachment;
    final fg = mine ? c.onBrandFill : c.text;
    final sub = mine ? c.onBrandFill.withValues(alpha: 0.75) : c.textSecondary;
    final upload = widget.controller.uploadProgress(m.clientId);
    final download = a == null ? null : widget.controller.downloadProgress(a.id);
    final ext = RegExp(r'\.([A-Za-z0-9]{1,6})$').firstMatch(_name)?.group(1)?.toUpperCase() ?? 'FILE';
    final size = a?.size ?? (m.localPath != null && File(m.localPath!).existsSync() ? File(m.localPath!).lengthSync() : null);
    return Material(
      color: mine ? Colors.white.withValues(alpha: 0.12) : c.inset,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: _busy || upload != null ? null : _open,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 40,
                height: 40,
                child: upload != null || _busy
                    ? Padding(
                        padding: const EdgeInsets.all(6),
                        child: CircularProgressIndicator(value: upload ?? download, strokeWidth: 2.5, color: fg),
                      )
                    : Icon(ext == 'PDF' ? Icons.picture_as_pdf_outlined : Icons.description_outlined, color: fg, size: 32),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_name, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: fg)),
                    const SizedBox(height: 2),
                    Text([ext, if (size != null) formatBytes(size)].join(' · '),
                        style: TextStyle(fontSize: 12, color: sub, fontFeatures: const [FontFeature.tabularFigures()])),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
