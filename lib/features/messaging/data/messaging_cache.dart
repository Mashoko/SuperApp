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

  Future<List<ChatMessage>> outbox() async =>
      _maps(await _read('outbox.json')).map(ChatMessage.fromJson).toList();

  void saveOutbox(List<ChatMessage> list) => _write('outbox.json', list.map((m) => m.toJson()).toList());
}
