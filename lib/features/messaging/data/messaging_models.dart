/// Data types for the Messages feature. Field names match the backend's
/// `/api/messaging` JSON so the same shapes are used for the network and the
/// on-device cache.
library;

DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;
int _int(Object? v) => v is num ? v.toInt() : 0;

class ChatUser {
  const ChatUser({
    required this.id,
    required this.phone,
    this.displayName,
    this.online = false,
    this.lastSeenAt,
  });

  final String id;
  final String phone;
  final String? displayName;
  final bool online;
  final DateTime? lastSeenAt;

  /// Name to show: the display name, or the phone number when there is none.
  String get name =>
      (displayName != null && displayName!.trim().isNotEmpty) ? displayName!.trim() : phone;

  ChatUser copyWith({bool? online, DateTime? lastSeenAt}) => ChatUser(
        id: id,
        phone: phone,
        displayName: displayName,
        online: online ?? this.online,
        lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      );

  factory ChatUser.fromJson(Map<String, dynamic> j) => ChatUser(
        id: j['id'] as String,
        phone: j['phone'] as String? ?? '',
        displayName: j['displayName'] as String?,
        online: j['online'] == true,
        lastSeenAt: _date(j['lastSeenAt']),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'phone': phone,
        'displayName': displayName,
        'online': online,
        'lastSeenAt': lastSeenAt?.toUtc().toIso8601String(),
      };
}

class LastMessage {
  const LastMessage({required this.seq, required this.senderId, required this.preview, required this.at});

  final int seq;
  final String senderId;
  final String preview;
  final DateTime? at;

  factory LastMessage.fromJson(Map<String, dynamic> j) => LastMessage(
        seq: _int(j['seq']),
        senderId: j['senderId'] as String? ?? '',
        preview: j['preview'] as String? ?? '',
        at: _date(j['at']),
      );

  Map<String, dynamic> toJson() => {
        'seq': seq,
        'senderId': senderId,
        'preview': preview,
        'at': at?.toUtc().toIso8601String(),
      };
}

class ChatConversation {
  const ChatConversation({
    required this.id,
    required this.peer,
    required this.lastSeq,
    required this.lastMessage,
    required this.unread,
    required this.readSeq,
    required this.peerDeliveredSeq,
    required this.peerReadSeq,
    required this.lastActivityAt,
  });

  final String id;
  final ChatUser? peer;
  final int lastSeq;
  final LastMessage? lastMessage;
  final int unread;
  final int readSeq;
  final int peerDeliveredSeq;
  final int peerReadSeq;
  final DateTime? lastActivityAt;

  String get title => peer?.name ?? 'Chat';

  ChatConversation copyWith({
    ChatUser? peer,
    int? lastSeq,
    LastMessage? lastMessage,
    int? unread,
    int? readSeq,
    int? peerDeliveredSeq,
    int? peerReadSeq,
    DateTime? lastActivityAt,
  }) =>
      ChatConversation(
        id: id,
        peer: peer ?? this.peer,
        lastSeq: lastSeq ?? this.lastSeq,
        lastMessage: lastMessage ?? this.lastMessage,
        unread: unread ?? this.unread,
        readSeq: readSeq ?? this.readSeq,
        peerDeliveredSeq: peerDeliveredSeq ?? this.peerDeliveredSeq,
        peerReadSeq: peerReadSeq ?? this.peerReadSeq,
        lastActivityAt: lastActivityAt ?? this.lastActivityAt,
      );

  factory ChatConversation.fromJson(Map<String, dynamic> j) => ChatConversation(
        id: j['id'] as String,
        peer: j['peer'] is Map ? ChatUser.fromJson(Map<String, dynamic>.from(j['peer'] as Map)) : null,
        lastSeq: _int(j['lastSeq']),
        lastMessage: j['lastMessage'] is Map
            ? LastMessage.fromJson(Map<String, dynamic>.from(j['lastMessage'] as Map))
            : null,
        unread: _int(j['unread']),
        readSeq: _int(j['readSeq']),
        peerDeliveredSeq: _int(j['peerDeliveredSeq']),
        peerReadSeq: _int(j['peerReadSeq']),
        lastActivityAt: _date(j['lastActivityAt']),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'peer': peer?.toJson(),
        'lastSeq': lastSeq,
        'lastMessage': lastMessage?.toJson(),
        'unread': unread,
        'readSeq': readSeq,
        'peerDeliveredSeq': peerDeliveredSeq,
        'peerReadSeq': peerReadSeq,
        'lastActivityAt': lastActivityAt?.toUtc().toIso8601String(),
      };
}

/// Where an outgoing message is on its way to the other person.
enum DeliveryState { pending, sent, delivered, read, failed }

class ChatMessage {
  const ChatMessage({
    required this.conversationId,
    required this.senderId,
    required this.clientId,
    required this.text,
    required this.createdAt,
    this.id,
    this.seq,
    this.replyToSeq,
    this.failed = false,
    this.error,
  });

  /// Server id; null until the server has stored the message.
  final String? id;
  final String conversationId;

  /// Position in the conversation; null while the message is pending.
  final int? seq;
  final String senderId;
  final String clientId;
  final String text;
  final int? replyToSeq;
  final DateTime createdAt;

  /// The server refused the message (it will not be retried automatically).
  final bool failed;
  final String? error;

  bool get isPending => seq == null && !failed;

  ChatMessage asFailed(String message) => ChatMessage(
        conversationId: conversationId,
        senderId: senderId,
        clientId: clientId,
        text: text,
        createdAt: createdAt,
        replyToSeq: replyToSeq,
        failed: true,
        error: message,
      );

  ChatMessage asPending() => ChatMessage(
        conversationId: conversationId,
        senderId: senderId,
        clientId: clientId,
        text: text,
        createdAt: createdAt,
        replyToSeq: replyToSeq,
      );

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        id: j['id'] as String?,
        conversationId: j['conversationId'] as String,
        seq: j['seq'] is num ? (j['seq'] as num).toInt() : null,
        senderId: j['senderId'] as String,
        clientId: j['clientId'] as String,
        text: j['text'] as String? ?? '',
        replyToSeq: j['replyToSeq'] is num ? (j['replyToSeq'] as num).toInt() : null,
        createdAt: _date(j['createdAt']) ?? DateTime.now(),
        failed: j['failed'] == true,
        error: j['error'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'conversationId': conversationId,
        'seq': seq,
        'senderId': senderId,
        'clientId': clientId,
        'text': text,
        'replyToSeq': replyToSeq,
        'createdAt': createdAt.toUtc().toIso8601String(),
        if (failed) 'failed': true,
        if (error != null) 'error': error,
      };
}

/// Delivery state of [m] as its sender sees it in [c].
DeliveryState deliveryStateOf(ChatMessage m, ChatConversation? c) {
  if (m.failed) return DeliveryState.failed;
  final seq = m.seq;
  if (seq == null) return DeliveryState.pending;
  if (c != null && seq <= c.peerReadSeq) return DeliveryState.read;
  if (c != null && seq <= c.peerDeliveredSeq) return DeliveryState.delivered;
  return DeliveryState.sent;
}
