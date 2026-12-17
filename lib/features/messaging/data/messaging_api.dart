import 'dart:convert';

import 'package:http/http.dart' as http;

import 'messaging_models.dart';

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
  MessagingApi({required http.Client client, required String baseUrl})
      : _client = client,
        _base = '$baseUrl/api/messaging';

  final http.Client _client;
  final String _base;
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
  Future<({List<ChatMessage> messages, bool hasMore})> messages(String conversationId,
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
    );
  }

  Future<ChatMessage> send(ChatMessage m) async {
    final body = await _post('/conversations/${Uri.encodeComponent(m.conversationId)}/messages', {
      'clientId': m.clientId,
      'text': m.text,
      if (m.replyToSeq != null) 'replyToSeq': m.replyToSeq,
    });
    return ChatMessage.fromJson(Map<String, dynamic>.from(body['message'] as Map));
  }

  Future<void> receipt(String conversationId, String kind, int seq) async {
    await _post('/conversations/${Uri.encodeComponent(conversationId)}/receipts', {'kind': kind, 'seq': seq});
  }

  /// The app users among [phones] (any format; the server normalises them).
  Future<List<ChatUser>> matchContacts(List<String> phones) async {
    final body = await _post('/contacts/match', {'phones': phones});
    return _list(body['users']).map(ChatUser.fromJson).toList();
  }
}
