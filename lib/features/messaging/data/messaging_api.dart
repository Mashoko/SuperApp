import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'messaging_models.dart';
import 'story_models.dart';

/// Thrown for any non-2xx answer. [code] is the backend's error code
/// (NOT_FOUND, USER_NOT_FOUND, TOO_LONG, ...) when it sent one.
class MessagingApiException implements Exception {
  MessagingApiException(this.status, this.message, [this.code]);

  final int status;
  final String message;
  final String? code;

  /// Errors a retry cannot fix (bad input, no access). 429 and 5xx can.
  bool get isPermanent => status >= 400 && status < 500 && status != 408 && status != 429;

  @override
  String toString() => message;
}

/// REST client for `/api/messaging`. [client] adds the app-user token.
class MessagingApi {
  MessagingApi({
    required http.Client client,
    required String baseUrl,
    Future<String?> Function()? token,
    Future<String?> Function()? refreshToken,
  })  : _client = client,
        _host = baseUrl,
        _base = '$baseUrl/api/messaging',
        _token = token,
        _refreshToken = refreshToken;

  final http.Client _client;
  final String _host;
  final String _base;
  final Future<String?> Function()? _token;
  final Future<String?> Function()? _refreshToken;

  /// Full URL for a signed path the server returned (`/api/messaging/files/...`).
  Uri absolute(String path) => Uri.parse(path.startsWith('http') ? path : '$_host$path');
  static const _timeout = Duration(seconds: 20);
  static const _json = {'Content-Type': 'application/json'};

  Future<Map<String, dynamic>> _get(String path) async {
    final res = await _client.get(Uri.parse('$_base$path')).timeout(_timeout);
    return _decode(res);
  }

  Future<Map<String, dynamic>> _post(String path, Object body) async {
    final res = await _client
        .post(Uri.parse('$_base$path'), headers: _json, body: jsonEncode(body))
        .timeout(_timeout);
    return _decode(res);
  }

  Future<Map<String, dynamic>> _send(String method, String path, [Object? body]) async {
    final req = http.Request(method, Uri.parse('$_base$path'));
    if (body != null) {
      req.headers.addAll(_json);
      req.body = jsonEncode(body);
    }
    final streamed = await _client.send(req).timeout(_timeout);
    return _decode(await http.Response.fromStream(streamed).timeout(_timeout));
  }

  String _conv(String id) => '/conversations/${Uri.encodeComponent(id)}';

  Map<String, dynamic> _decode(http.Response res) {
    Object? body;
    try {
      body = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {
      body = null;
    }
    if (res.statusCode >= 200 && res.statusCode < 300 && body is Map) {
      return Map<String, dynamic>.from(body);
    }
    if (res.statusCode == 204) return {};
    final map = body is Map ? body : const {};
    throw MessagingApiException(
      res.statusCode,
      map['message'] is String ? map['message'] as String : 'Something went wrong (${res.statusCode}).',
      map['code'] as String?,
    );
  }

  List<Map<String, dynamic>> _list(Object? v) =>
      v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];

  Future<List<ChatConversation>> conversations() async {
    final body = await _get('/conversations');
    return _list(body['conversations']).map(ChatConversation.fromJson).toList();
  }

  Future<ChatConversation> conversation(String id) async {
    final body = await _get('/conversations/${Uri.encodeComponent(id)}');
    return ChatConversation.fromJson(Map<String, dynamic>.from(body['conversation'] as Map));
  }

  Future<ChatConversation> openDirect(String phone) async {
    final body = await _post('/conversations/direct', {'phone': phone});
    return ChatConversation.fromJson(Map<String, dynamic>.from(body['conversation'] as Map));
  }

  /// Newest page, or older than [before], or newer than [after] (for sync).
  /// [rev] is the chat's change counter when the page was read.
  Future<({List<ChatMessage> messages, bool hasMore, int rev})> messages(String conversationId,
      {int? before, int? after, int limit = 50}) async {
    final q = <String, String>{
      'limit': '$limit',
      if (before != null) 'before': '$before',
      if (after != null) 'after': '$after',
    };
    final body = await _get(
        '/conversations/${Uri.encodeComponent(conversationId)}/messages?${Uri(queryParameters: q).query}');
    return (
      messages: _list(body['messages']).map(ChatMessage.fromJson).toList(),
      hasMore: body['hasMore'] == true,
      rev: (body['rev'] as num?)?.toInt() ?? 0,
    );
  }

  /// Messages edited, deleted, reacted to or hidden after change [since].
  Future<({List<ChatMessage> messages, bool hasMore, int rev})> changes(String conversationId, int since) async {
    final body = await _get('${_conv(conversationId)}/changes?since=$since');
    return (
      messages: _list(body['messages']).map(ChatMessage.fromJson).toList(),
      hasMore: body['hasMore'] == true,
      rev: (body['rev'] as num?)?.toInt() ?? since,
    );
  }

  ChatMessage _message(Map<String, dynamic> body) => ChatMessage.fromJson(Map<String, dynamic>.from(body['message'] as Map));

  Future<ChatMessage> edit(String conversationId, int seq, String text) async =>
      _message(await _send('PATCH', '${_conv(conversationId)}/messages/$seq', {'text': text}));

  /// Deletes for everyone (sender only) or hides for this user.
  Future<ChatMessage> delete(String conversationId, int seq, {required bool forEveryone}) async =>
      _message(await _send('DELETE', '${_conv(conversationId)}/messages/$seq${forEveryone ? '?for=everyone' : ''}'));

  /// Sets this user's reaction; null removes it.
  Future<ChatMessage> react(String conversationId, int seq, String? emoji) async =>
      _message(await _send('PUT', '${_conv(conversationId)}/messages/$seq/reaction', {'emoji': emoji}));

  Future<List<ChatMessage>> forward(
      String conversationId, int seq, List<({String conversationId, String clientId})> targets) async {
    final body = await _post('${_conv(conversationId)}/messages/$seq/forward', {
      'targets': [for (final t in targets) {'conversationId': t.conversationId, 'clientId': t.clientId}],
    });
    return _list(body['messages']).map(ChatMessage.fromJson).toList();
  }

  /// Pin, archive or mute. [mutedUntil] is an ISO time, 'always', or null to unmute;
  /// leave [mute] false to keep the current mute.
  Future<ChatConversation> settings(String conversationId,
      {bool? pinned, bool? archived, bool mute = false, String? mutedUntil}) async {
    final body = await _send('PATCH', '${_conv(conversationId)}/settings', {
      if (pinned != null) 'pinned': pinned,
      if (archived != null) 'archived': archived,
      if (mute) 'mutedUntil': mutedUntil,
    });
    return ChatConversation.fromJson(Map<String, dynamic>.from(body['conversation'] as Map));
  }

  ChatConversation? _conversationOf(Map<String, dynamic> body) =>
      body['conversation'] is Map ? ChatConversation.fromJson(Map<String, dynamic>.from(body['conversation'] as Map)) : null;

  Future<ChatConversation> createGroup(String title, List<String> phones) async =>
      _conversationOf(await _post('/conversations/group', {'title': title, 'phones': phones}))!;

  Future<ChatConversation> renameGroup(String conversationId, String title) async =>
      _conversationOf(await _send('PATCH', '${_conv(conversationId)}/group', {'title': title}))!;

  Future<ChatConversation> addMembers(String conversationId, List<String> phones) async =>
      _conversationOf(await _post('${_conv(conversationId)}/members', {'phones': phones}))!;

  /// Removes [userId] (admins only), or leaves when it is the caller (returns null).
  Future<ChatConversation?> removeMember(String conversationId, String userId) async =>
      _conversationOf(await _send('DELETE', '${_conv(conversationId)}/members/${Uri.encodeComponent(userId)}'));

  Future<ChatConversation> setRole(String conversationId, String userId, String role) async =>
      _conversationOf(await _send('PATCH', '${_conv(conversationId)}/members/${Uri.encodeComponent(userId)}', {'role': role}))!;

  Future<ChatPrivacy> privacy() async => ChatPrivacy.fromJson(await _get('/privacy'));

  /// Lets the server wake this phone with a push. [platform]: android or ios.
  Future<void> registerDevice(String token, String platform) async {
    await _send('PUT', '/devices', {'token': token, 'platform': platform});
  }

  /// Stops pushes to this phone (sign-out).
  Future<void> unregisterDevice(String token) async {
    await _send('DELETE', '/devices', {'token': token});
  }

  /// Sends a report to staff. kind: message (with seq), person (with userId)
  /// or group. reason: spam, abuse, scam or other.
  Future<void> report({
    required String kind,
    required String conversationId,
    required String reason,
    int? seq,
    String? userId,
    String? note,
  }) async {
    await _post('/reports', {
      'kind': kind,
      'conversationId': conversationId,
      'reason': reason,
      if (seq != null) 'seq': seq,
      if (userId != null) 'userId': userId,
      if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
    });
  }

  /// Changes only the settings given.
  Future<ChatPrivacy> updatePrivacy({String? lastSeen, bool? readReceipts, String? groupAdd}) async =>
      ChatPrivacy.fromJson(await _send('PATCH', '/privacy', {
        if (lastSeen != null) 'lastSeen': lastSeen,
        if (readReceipts != null) 'readReceipts': readReceipts,
        if (groupAdd != null) 'groupAdd': groupAdd,
      }));

  Future<ChatPrivacy> setBlocked(String userId, bool blocked) async =>
      ChatPrivacy.fromJson(await _send(blocked ? 'PUT' : 'DELETE', '/blocked/${Uri.encodeComponent(userId)}'));

  Future<List<ChatMessage>> search(String query) async {
    final body = await _get('/search?${Uri(queryParameters: {'q': query}).query}');
    return _list(body['messages']).map(ChatMessage.fromJson).toList();
  }

  Future<ChatMessage> send(ChatMessage m) async {
    final body = await _post('/conversations/${Uri.encodeComponent(m.conversationId)}/messages', {
      'clientId': m.clientId,
      'text': m.text,
      'type': m.type,
      if (m.attachment != null) 'attachmentId': m.attachment!.id,
      if (m.replyToSeq != null) 'replyToSeq': m.replyToSeq,
    });
    return ChatMessage.fromJson(Map<String, dynamic>.from(body['message'] as Map));
  }

  Future<void> receipt(String conversationId, String kind, int seq) async {
    await _post('/conversations/${Uri.encodeComponent(conversationId)}/receipts', {'kind': kind, 'seq': seq});
  }

  /// A fresh signed URL for a file in one of the caller's conversations.
  Future<ChatAttachment> attachmentUrl(String attachmentId) async {
    final body = await _get('/attachments/${Uri.encodeComponent(attachmentId)}/url');
    return ChatAttachment.fromJson(Map<String, dynamic>.from(body['attachment'] as Map));
  }

  /// Uploads [file] as [kind] (image, video, voice, file) for a conversation,
  /// streaming it and reporting progress from 0 to 1. On a 401 the session is
  /// refreshed once and the upload restarted.
  Future<ChatAttachment> upload(String conversationId, String kind, File file,
      {String? fileName, void Function(double progress)? onProgress}) async {
    final body = await _multipart('${_conv(conversationId)}/attachments?kind=$kind', file,
        fileName: fileName, onProgress: onProgress);
    return ChatAttachment.fromJson(Map<String, dynamic>.from(body['attachment'] as Map));
  }

  Future<Map<String, dynamic>> _multipart(String path, File file,
      {String? fileName, Map<String, String> fields = const {}, void Function(double progress)? onProgress}) async {
    var token = await _token?.call();
    for (var attempt = 0; attempt < 2; attempt++) {
      final res = await _uploadOnce(path, file, fileName, fields, token, onProgress);
      final refresh = _refreshToken;
      if (res.status == 401 && attempt == 0 && refresh != null) {
        token = await refresh();
        if (token != null) continue;
      }
      Object? decoded;
      try {
        decoded = jsonDecode(res.body);
      } catch (_) {}
      if ((res.status == 200 || res.status == 201) && decoded is Map) return Map<String, dynamic>.from(decoded);
      final map = decoded is Map ? decoded : const {};
      throw MessagingApiException(
        res.status,
        map['message'] is String ? map['message'] as String : 'Upload failed (${res.status}).',
        map['code'] as String?,
      );
    }
    throw MessagingApiException(401, 'Sign in again to send files.');
  }

  Future<({int status, String body})> _uploadOnce(String path, File file, String? fileName,
      Map<String, String> fields, String? token, void Function(double)? onProgress) async {
    final uri = Uri.parse('$_base$path');
    final boundary = 'msg${Random.secure().nextInt(1 << 32)}${DateTime.now().microsecondsSinceEpoch}';
    final name = (fileName ?? file.uri.pathSegments.last).replaceAll(RegExp(r'["\r\n]'), '_');
    // Field values are sent as they are: inside a multipart part only the
    // random boundary is special.
    final form = [
      for (final e in fields.entries)
        '--$boundary\r\nContent-Disposition: form-data; name="${e.key}"\r\n\r\n${e.value}\r\n',
    ].join();
    final head = utf8.encode('$form--$boundary\r\n'
        'Content-Disposition: form-data; name="file"; filename="$name"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n');
    final tail = utf8.encode('\r\n--$boundary--\r\n');
    final length = await file.length();
    final total = head.length + length + tail.length;

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.postUrl(uri);
      req.headers.set(HttpHeaders.contentTypeHeader, 'multipart/form-data; boundary=$boundary');
      if (token != null) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      req.contentLength = total;
      var sent = 0;
      void progress(int n) {
        sent += n;
        onProgress?.call(total == 0 ? 1 : sent / total);
      }

      req.add(head);
      progress(head.length);
      await for (final chunk in file.openRead()) {
        req.add(chunk);
        progress(chunk.length);
      }
      req.add(tail);
      progress(tail.length);
      final res = await req.close().timeout(const Duration(minutes: 5));
      final body = await res.transform(utf8.decoder).join();
      return (status: res.statusCode, body: body);
    } finally {
      client.close(force: true);
    }
  }

  /// Downloads a signed [path] to [dest] (written to a temp file, then renamed).
  Future<void> download(String path, File dest, {void Function(double progress)? onProgress}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    final tmp = File('${dest.path}.part');
    try {
      final req = await client.getUrl(absolute(path));
      final res = await req.close();
      if (res.statusCode != 200) {
        await res.drain<void>();
        throw MessagingApiException(res.statusCode,
            res.statusCode == 403 ? 'The download link expired.' : 'Could not download the file (${res.statusCode}).');
      }
      final total = res.contentLength;
      var got = 0;
      await tmp.parent.create(recursive: true);
      final sink = tmp.openWrite();
      try {
        await for (final chunk in res) {
          sink.add(chunk);
          got += chunk.length;
          if (total > 0) onProgress?.call(got / total);
        }
      } finally {
        await sink.close();
      }
      await tmp.rename(dest.path);
    } catch (e) {
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  // ---- stories

  Future<StoryFeed> stories() async => StoryFeed.fromJson(await _get('/stories'));

  String _story(String id) => '/stories/${Uri.encodeComponent(id)}';

  /// [clientId] makes a retry safe: the server stores the story once.
  Future<void> postTextStory({required String clientId, required String text, required String color}) =>
      _post('/stories', {'clientId': clientId, 'text': text, 'color': color});

  Future<void> postStoryFile(File file,
          {required String clientId, required bool video, String caption = '', void Function(double progress)? onProgress}) =>
      _multipart('/stories/media?kind=${video ? 'video' : 'image'}', file,
          fields: {'clientId': clientId, if (caption.trim().isNotEmpty) 'text': caption.trim()}, onProgress: onProgress);

  Future<void> deleteStory(String id) => _send('DELETE', _story(id));

  Future<void> viewStory(String id) => _send('PUT', '${_story(id)}/view');

  Future<StoryViewers> storyViewers(String id) async => StoryViewers.fromJson(await _get('${_story(id)}/viewers'));

  Future<ChatMessage> replyToStory(String id, {required String clientId, String? text, String? emoji}) async =>
      _message(await _post('${_story(id)}/reply', {
        'clientId': clientId,
        if (text != null) 'text': text,
        if (emoji != null) 'emoji': emoji,
      }));

  Future<void> reportStory(String id, {required String reason, String? note}) => _post('${_story(id)}/report', {
        'reason': reason,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      });

  Future<StoryAudience> storyAudience() async => StoryAudience.fromJson(await _get('/stories/settings'));

  Future<StoryAudience> setStoryAudience(String mode, Set<String> userIds) async => StoryAudience.fromJson(
      await _send('PUT', '/stories/settings', {'mode': mode, if (mode != 'chats') 'userIds': userIds.toList()}));

  /// The app users among [phones] (any format; the server normalises them).
  Future<List<ChatUser>> matchContacts(List<String> phones) async {
    final body = await _post('/contacts/match', {'phones': phones});
    return _list(body['users']).map(ChatUser.fromJson).toList();
  }
}
