import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_models.dart';

/// Replaces the composer while a voice message is recorded, then previewed.
/// Recording starts as soon as the bar appears.
class VoiceRecorderBar extends StatefulWidget {
  const VoiceRecorderBar({super.key, required this.onCancel, required this.onSend});

  final VoidCallback onCancel;
  final void Function(File file, int durationMs) onSend;

  static const maxLength = Duration(minutes: 15);

  @override
  State<VoiceRecorderBar> createState() => _VoiceRecorderBarState();
}

enum _Stage { starting, recording, preview }

class _VoiceRecorderBarState extends State<VoiceRecorderBar> {
  final _recorder = AudioRecorder();
  final _player = AudioPlayer();
  final _subs = <StreamSubscription<Object?>>[];
  _Stage _stage = _Stage.starting;
  final _clock = Stopwatch();
  Timer? _ticker;
  String? _path;
  int _durationMs = 0;
  bool _playing = false;
  Duration _position = Duration.zero;

  @override
  void initState() {
    super.initState();
    _subs.add(_player.onPlayerStateChanged.listen((s) {
      if (mounted) setState(() => _playing = s == PlayerState.playing);
    }));
    _subs.add(_player.onPositionChanged.listen((p) {
      if (mounted) setState(() => _position = p);
    }));
    _subs.add(_player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _position = Duration.zero);
    }));
    _start();
  }

  Future<void> _start() async {
    try {
      if (!await _recorder.hasPermission()) {
        _fail('Allow microphone access to record voice messages.');
        return;
      }
      // AAC in an M4A file is small and plays everywhere; WAV is the fallback
      // for platforms without an AAC encoder.
      final aac = await _recorder.isEncoderSupported(AudioEncoder.aacLc);
      final dir = await getTemporaryDirectory();
      final path = '${dir.path}/voice-${DateTime.now().millisecondsSinceEpoch}.${aac ? 'm4a' : 'wav'}';
      await _recorder.start(
        RecordConfig(
          encoder: aac ? AudioEncoder.aacLc : AudioEncoder.wav,
          bitRate: 48000,
          sampleRate: aac ? 44100 : 16000,
          numChannels: 1,
        ),
        path: path,
      );
      _path = path;
      _clock.start();
      _ticker = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (_clock.elapsed >= VoiceRecorderBar.maxLength) _stop();
        if (mounted) setState(() {});
      });
      if (mounted) setState(() => _stage = _Stage.recording);
    } catch (_) {
      _fail('Recording is not available on this device.');
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    widget.onCancel();
  }

  Future<void> _stop() async {
    _ticker?.cancel();
    _clock.stop();
    final path = await _recorder.stop() ?? _path;
    _path = path;
    _durationMs = _clock.elapsedMilliseconds;
    if (path == null || _durationMs < 500) {
      _discard();
      return;
    }
    await _player.setSource(DeviceFileSource(path));
    if (mounted) setState(() => _stage = _Stage.preview);
  }

  Future<void> _discard() async {
    _ticker?.cancel();
    if (_stage == _Stage.recording) await _recorder.cancel();
    final p = _path;
    if (p != null) {
      try {
        await File(p).delete();
      } catch (_) {}
    }
    widget.onCancel();
  }

  void _send() {
    final p = _path;
    if (p == null) return;
    _player.stop();
    widget.onSend(File(p), _durationMs);
  }

  @override
  void dispose() {
    _ticker?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    _recorder.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.border, width: 0.5))),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 8, 6),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Delete recording',
                icon: Icon(Icons.delete_outline, color: c.error),
                onPressed: _discard,
              ),
              Expanded(child: _stage == _Stage.preview ? _previewRow(c) : _recordingRow(c)),
              const SizedBox(width: 8),
              SizedBox(
                width: 46,
                height: 46,
                child: _stage == _Stage.preview
                    ? IconButton.filled(
                        tooltip: 'Send voice message',
                        onPressed: _send,
                        style: IconButton.styleFrom(backgroundColor: c.brandFill, foregroundColor: c.onBrandFill),
                        icon: const Icon(Icons.send_rounded, size: 22),
                      )
                    : IconButton.filled(
                        tooltip: 'Stop recording',
                        onPressed: _stage == _Stage.recording ? _stop : null,
                        style: IconButton.styleFrom(backgroundColor: c.error, foregroundColor: Colors.white),
                        icon: const Icon(Icons.stop_rounded, size: 24),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _recordingRow(AppColors c) {
    final elapsed = _clock.elapsedMilliseconds;
    final blink = (elapsed ~/ 500).isEven;
    return Semantics(
      liveRegion: true,
      label: 'Recording ${formatDuration(elapsed)}',
      child: Row(
        children: [
          AnimatedOpacity(
            opacity: blink ? 1 : 0.3,
            duration: const Duration(milliseconds: 200),
            child: Container(width: 10, height: 10, decoration: BoxDecoration(color: c.error, shape: BoxShape.circle)),
          ),
          const SizedBox(width: 10),
          Text(formatDuration(elapsed),
              style: TextStyle(fontSize: 16, color: c.text, fontFeatures: const [FontFeature.tabularFigures()])),
          const SizedBox(width: 10),
          Flexible(
            child: Text(_stage == _Stage.starting ? 'Starting…' : 'Recording',
                overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: c.textSecondary)),
          ),
        ],
      ),
    );
  }

  Widget _previewRow(AppColors c) {
    final total = _durationMs;
    final progress = total > 0 ? (_position.inMilliseconds / total).clamp(0.0, 1.0) : 0.0;
    return Row(
      children: [
        IconButton(
          tooltip: _playing ? 'Pause' : 'Play recording',
          icon: Icon(_playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: c.brand, size: 28),
          onPressed: () => _playing ? _player.pause() : _player.resume(),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(value: progress, minHeight: 3, color: c.brand, backgroundColor: c.border),
          ),
        ),
        const SizedBox(width: 10),
        Text(formatDuration(_playing || _position > Duration.zero ? _position.inMilliseconds : total),
            style: TextStyle(fontSize: 13, color: c.textSecondary, fontFeatures: const [FontFeature.tabularFigures()])),
      ],
    );
  }
}
