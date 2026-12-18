import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'messaging_models.dart';

/// Keeps chats on the device so the Messages screen opens instantly and works
/// offline. One folder per account (by app-user id), so switching accounts on
/// a phone never shows the previous account's chats.
///
/// Files: conversations.json, outbox.json (messages not yet stored by the
/// server) and one messages file per conversation holding its newest
/// [keepPerConversation] messages. Writes are coalesced per file.
class MessagingCache {
  MessagingCache({Future<Directory> Function()? root}) : _root = root ?? getApplicationSupportDirectory;

  static const keepPerConversation = 200;

  final Future<Directory> Function() _root;
  Directory? _dir;
  final _pending = <String, String>{};
  Timer? _flushTimer;

  Future<void> open(String userId) async {
    await flush();
    final safe = userId.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    final root = await _root();
    final dir = Directory('${root.path}/messaging/$safe');
    await dir.create(recursive: true);
    _dir = dir;
  }

  void close() {
    _flushTimer?.cancel();
    _pending.clear();
    _dir = null;
  }

  Future<Object?> _read(String name) async {
    final dir = _dir;
    if (dir == null) return null;
    final f = File('${dir.path}/$name');
    try {
      if (!await f.exists()) return null;
      return jsonDecode(await f.readAsString());
    } catch (_) {
      return null; // Corrupt or half-written file: start that part afresh.
    }
  }

  void _write(String name, Object data) {
    if (_dir == null) return;
    _pending[name] = jsonEncode(data);
    _flushTimer ??= Timer(const Duration(milliseconds: 400), () => flush());
  }

  Future<void> flush() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    final dir = _dir;
    if (dir == null || _pending.isEmpty) return;
    final batch = Map<String, String>.from(_pending);
    _pending.clear();
    for (final e in batch.entries) {
      try {
        // Write then rename, so a crash mid-write never leaves a broken file.
        final tmp = File('${dir.path}/${e.key}.tmp');
        await tmp.writeAsString(e.value, flush: true);
        await tmp.rename('${dir.path}/${e.key}');
      } catch (_) {}
    }
  }

  List<Map<String, dynamic>> _maps(Object? v) =>
      v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];

  Future<List<ChatConversation>> conversations() async =>
      _maps(await _read('conversations.json')).map(ChatConversation.fromJson).toList();

  void saveConversations(List<ChatConversation> list) =>
      _write('conversations.json', list.map((c) => c.toJson()).toList());

  /// Per conversation: the change counter this device has caught up to.
  Future<Map<String, int>> revs() async {
    final v = await _read('revs.json');
    if (v is! Map) return {};
    return {for (final e in v.entries) if (e.key is String && e.value is num) e.key as String: (e.value as num).toInt()};
  }

  void saveRevs(Map<String, int> revs) => _write('revs.json', revs);

  String _messagesFile(String conversationId) =>
      'messages_${conversationId.replaceAll(RegExp(r'[^A-Za-z0-9]'), '')}.json';

  Future<List<ChatMessage>> messages(String conversationId) async =>
      _maps(await _read(_messagesFile(conversationId))).map(ChatMessage.fromJson).toList();

  /// Stores the newest stored (non-pending) messages; pending ones live in the outbox.
  void saveMessages(String conversationId, List<ChatMessage> list) {
    final stored = list.where((m) => m.seq != null).toList();
    final keep = stored.length > keepPerConversation
        ? stored.sublist(stored.length - keepPerConversation)
        : stored;
    _write(_messagesFile(conversationId), keep.map((m) => m.toJson()).toList());
  }

  // ---- files

  static String _ext(String name) {
    final m = RegExp(r'\.([A-Za-z0-9]{1,8})$').firstMatch(name);
    return m == null ? '' : '.${m.group(1)!.toLowerCase()}';
  }

  Future<Directory> _sub(String name) async {
    final dir = _dir;
    if (dir == null) throw StateError('Messaging cache is not open');
    final d = Directory('${dir.path}/$name');
    await d.create(recursive: true);
    return d;
  }

  /// Copies a file the user picked into this account's outbox folder, so a
  /// pending upload survives the picker deleting its temp file or a restart.
  Future<File> keepForUpload(String clientId, File source, String name) async {
    final dir = await _sub('outbox_files');
    return source.copy('${dir.path}/${clientId.replaceAll(RegExp(r'[^A-Za-z0-9-]'), '')}${_ext(name)}');
  }

  /// Where the downloaded (or sent) copy of attachment [id] is kept.
  Future<File> mediaFile(String id, {String name = '', String mime = ''}) async {
    final dir = await _sub('media');
    var ext = _ext(name);
    if (ext.isEmpty) ext = _extForMime(mime);
    return File('${dir.path}/${id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '')}$ext');
  }

  /// Where the photo or video of story [id] is kept while it is live.
  Future<File> storyFile(String id, {String mime = ''}) async {
    final dir = await _sub('stories');
    return File('${dir.path}/${id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '')}${_extForMime(mime)}');
  }

  /// Deletes story files not in [keep]. With null (the list could not be
  /// loaded), deletes those downloaded over a day ago: no story lasts longer.
  Future<void> pruneStories(Set<String>? keep) async {
    try {
      final dir = _dir;
      if (dir == null) return;
      final folder = Directory('${dir.path}/stories');
      if (!await folder.exists()) return;
      final dayAgo = DateTime.now().subtract(const Duration(days: 1));
      await for (final f in folder.list()) {
        if (f is! File) continue;
        final id = f.uri.pathSegments.last.split('.').first;
        final gone = keep == null ? (await f.lastModified()).isBefore(dayAgo) : !keep.contains(id);
        if (gone) await f.delete();
      }
    } catch (_) {}
  }

  static String _extForMime(String mime) => switch (mime.split(';').first) {
        'image/jpeg' => '.jpg',
        'image/png' => '.png',
        'video/mp4' => '.mp4',
        'video/quicktime' => '.mov',
        'audio/mp4' => '.m4a',
        'audio/ogg' => '.ogg',
        'audio/wav' => '.wav',
        'application/pdf' => '.pdf',
        _ => '',
      };

  /// Moves a sent file from the outbox to the media folder under its new id,
  /// so the sender never downloads their own photo again.
  Future<void> adoptSent(String localPath, String id, {String name = '', String mime = ''}) async {
    try {
      final src = File(localPath);
      if (!await src.exists()) return;
      final dest = await mediaFile(id, name: name, mime: mime);
      if (await dest.exists()) {
        await src.delete();
      } else {
        await src.rename(dest.path);
      }
    } catch (_) {}
  }

  Future<void> deleteFile(String? path) async {
    if (path == null) return;
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<List<ChatMessage>> outbox() async =>
      _maps(await _read('outbox.json')).map(ChatMessage.fromJson).toList();

  void saveOutbox(List<ChatMessage> list) => _write('outbox.json', list.map((m) => m.toJson()).toList());
}
