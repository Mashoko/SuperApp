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
  const LastMessage({
    required this.seq,
    required this.senderId,
    required this.preview,
    required this.at,
    this.type = 'text',
  });

  final int seq;
  final String senderId;
  final String preview;
  final DateTime? at;
  final String type;

  factory LastMessage.fromJson(Map<String, dynamic> j) => LastMessage(
        seq: _int(j['seq']),
        senderId: j['senderId'] as String? ?? '',
        preview: j['preview'] as String? ?? '',
        at: _date(j['at']),
        type: j['type'] as String? ?? 'text',
      );

  Map<String, dynamic> toJson() => {
        'seq': seq,
        'senderId': senderId,
        'preview': preview,
        'at': at?.toUtc().toIso8601String(),
        'type': type,
      };
}

const deletedPreview = 'This message was deleted';

/// The chat-list preview for a message, matching the server's wording.
String previewFor(ChatMessage m) {
  if (m.deleted) return deletedPreview;
  final caption = m.text.trim();
  String clip(String s) => s.length > 120 ? '${s.substring(0, 119)}…' : s;
  switch (m.type) {
    case 'text':
      return clip(caption);
    case 'file':
      final name = m.attachment?.name ?? m.localName ?? 'File';
      return clip(caption.isEmpty ? name : '$name: $caption');
    default:
      const labels = {'image': 'Photo', 'video': 'Video', 'voice': 'Voice message'};
      final label = labels[m.type] ?? 'File';
      return clip(caption.isEmpty ? label : '$label: $caption');
  }
}

/// "2.4 MB", "830 KB".
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// "0:07", "12:45".
String formatDuration(int? ms) {
  if (ms == null || ms < 0) return '0:00';
  final s = (ms / 1000).round();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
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
    this.lastRev = 0,
    this.archived = false,
    this.pinnedAt,
    this.mutedUntil,
  });

  final String id;
  final ChatUser? peer;

  /// Server change counter for edits, deletes and reactions in this chat.
  final int lastRev;

  /// This member's own settings for the chat.
  final bool archived;
  final DateTime? pinnedAt;
  final DateTime? mutedUntil;

  bool get pinned => pinnedAt != null;
  bool get muted => mutedUntil != null && mutedUntil!.isAfter(DateTime.now());

  /// Muted with no end ("Always").
  bool get mutedForever => mutedUntil != null && mutedUntil!.year >= 9999;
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
    int? lastRev,
    bool? archived,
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
        lastRev: lastRev ?? this.lastRev,
        archived: archived ?? this.archived,
        pinnedAt: pinnedAt,
        mutedUntil: mutedUntil,
      );

  /// The same chat with this member's settings from [from].
  ChatConversation withSettingsOf(ChatConversation from) => ChatConversation(
        id: id,
        peer: peer,
        lastSeq: lastSeq,
        lastMessage: lastMessage,
        unread: unread,
        readSeq: readSeq,
        peerDeliveredSeq: peerDeliveredSeq,
        peerReadSeq: peerReadSeq,
        lastActivityAt: lastActivityAt,
        lastRev: lastRev,
        archived: from.archived,
        pinnedAt: from.pinnedAt,
        mutedUntil: from.mutedUntil,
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
        lastRev: _int(j['lastRev']),
        archived: j['archived'] == true,
        pinnedAt: _date(j['pinnedAt']),
        mutedUntil: _date(j['mutedUntil']),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'peer': peer?.toJson(),
        'lastRev': lastRev,
        'archived': archived,
        'pinnedAt': pinnedAt?.toUtc().toIso8601String(),
        'mutedUntil': mutedUntil?.toUtc().toIso8601String(),
        'lastSeq': lastSeq,
        'lastMessage': lastMessage?.toJson(),
        'unread': unread,
        'readSeq': readSeq,
        'peerDeliveredSeq': peerDeliveredSeq,
        'peerReadSeq': peerReadSeq,
        'lastActivityAt': lastActivityAt?.toUtc().toIso8601String(),
      };
}

/// A photo, video, voice message or document on a message.
class ChatAttachment {
  const ChatAttachment({
    required this.id,
    required this.kind,
    required this.mime,
    required this.size,
    this.name,
    this.width,
    this.height,
    this.durationMs,
    this.url,
    this.urlExpiresAt,
  });

  final String id;

  /// image, video, voice or file.
  final String kind;
  final String mime;
  final int size;
  final String? name;
  final int? width;
  final int? height;
  final int? durationMs;

  /// Signed download path on the messaging server; expires at [urlExpiresAt].
  final String? url;
  final DateTime? urlExpiresAt;

  bool get urlUsable =>
      url != null && urlExpiresAt != null && urlExpiresAt!.isAfter(DateTime.now().add(const Duration(minutes: 2)));

  /// Width / height for laying out a preview before the file is loaded.
  double get aspectRatio {
    final w = width, h = height;
    if (w == null || h == null || w <= 0 || h <= 0) return kind == 'video' ? 16 / 9 : 4 / 3;
    return (w / h).clamp(0.5, 2.0);
  }

  factory ChatAttachment.fromJson(Map<String, dynamic> j) => ChatAttachment(
        id: j['id'] as String,
        kind: j['kind'] as String? ?? 'file',
        mime: j['mime'] as String? ?? 'application/octet-stream',
        size: _int(j['size']),
        name: j['name'] as String?,
        width: j['width'] is num ? (j['width'] as num).toInt() : null,
        height: j['height'] is num ? (j['height'] as num).toInt() : null,
        durationMs: j['durationMs'] is num ? (j['durationMs'] as num).toInt() : null,
        url: j['url'] as String?,
        urlExpiresAt: _date(j['urlExpiresAt']),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind,
        'mime': mime,
        'size': size,
        'name': name,
        'width': width,
        'height': height,
        'durationMs': durationMs,
        'url': url,
        'urlExpiresAt': urlExpiresAt?.toUtc().toIso8601String(),
      };
}

class ChatReaction {
  const ChatReaction({required this.userId, required this.emoji});

  final String userId;
  final String emoji;

  factory ChatReaction.fromJson(Map<String, dynamic> j) =>
      ChatReaction(userId: j['userId'] as String? ?? '', emoji: j['emoji'] as String? ?? '');

  Map<String, dynamic> toJson() => {'userId': userId, 'emoji': emoji};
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
    this.type = 'text',
    this.attachment,
    this.localPath,
    this.localName,
    this.localDurationMs,
    this.failed = false,
    this.error,
    this.rev = 0,
    this.forwarded = false,
    this.editedAt,
    this.deleted = false,
    this.hidden = false,
    this.reactions = const [],
  });

  /// Server change counter at this message's last change.
  final int rev;
  final bool forwarded;
  final DateTime? editedAt;

  /// Deleted for everyone by its sender: no text or file any more.
  final bool deleted;

  /// Deleted by this user for themselves: never shown.
  final bool hidden;
  final List<ChatReaction> reactions;

  /// text, image, video, voice or file.
  final String type;

  /// The stored file. For a pending message: set once its upload finished.
  final ChatAttachment? attachment;

  /// Pending messages only: this device's copy of the file being sent, and
  /// the details shown until the server has stored it.
  final String? localPath;
  final String? localName;
  final int? localDurationMs;

  bool get hasMedia => type != 'text' && !deleted;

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

  ChatMessage _pendingCopy({bool failed = false, String? error, ChatAttachment? attachment}) => ChatMessage(
        conversationId: conversationId,
        senderId: senderId,
        clientId: clientId,
        text: text,
        createdAt: createdAt,
        replyToSeq: replyToSeq,
        type: type,
        attachment: attachment ?? this.attachment,
        localPath: localPath,
        localName: localName,
        localDurationMs: localDurationMs,
        failed: failed,
        error: error,
      );

  ChatMessage asFailed(String message) => _pendingCopy(failed: true, error: message);

  ChatMessage asPending() => _pendingCopy();

  /// The pending message once its file is on the server.
  ChatMessage withUploaded(ChatAttachment a) => _pendingCopy(attachment: a);

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        id: j['id'] as String?,
        conversationId: j['conversationId'] as String,
        seq: j['seq'] is num ? (j['seq'] as num).toInt() : null,
        // A message hidden for this user arrives as a stub without these.
        senderId: j['senderId'] as String? ?? '',
        clientId: j['clientId'] as String? ?? '',
        rev: _int(j['rev']),
        forwarded: j['forwarded'] == true,
        editedAt: _date(j['editedAt']),
        deleted: j['deleted'] == true,
        hidden: j['hidden'] == true,
        reactions: j['reactions'] is List
            ? (j['reactions'] as List).whereType<Map>().map((r) => ChatReaction.fromJson(Map<String, dynamic>.from(r))).toList()
            : const [],
        text: j['text'] as String? ?? '',
        replyToSeq: j['replyToSeq'] is num ? (j['replyToSeq'] as num).toInt() : null,
        type: j['type'] as String? ?? 'text',
        attachment: j['attachment'] is Map
            ? ChatAttachment.fromJson(Map<String, dynamic>.from(j['attachment'] as Map))
            : null,
        localPath: j['localPath'] as String?,
        localName: j['localName'] as String?,
        localDurationMs: j['localDurationMs'] is num ? (j['localDurationMs'] as num).toInt() : null,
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
        'type': type,
        if (attachment != null) 'attachment': attachment!.toJson(),
        if (localPath != null) 'localPath': localPath,
        if (localName != null) 'localName': localName,
        if (localDurationMs != null) 'localDurationMs': localDurationMs,
        'createdAt': createdAt.toUtc().toIso8601String(),
        if (failed) 'failed': true,
        if (error != null) 'error': error,
        if (rev != 0) 'rev': rev,
        if (forwarded) 'forwarded': true,
        if (editedAt != null) 'editedAt': editedAt!.toUtc().toIso8601String(),
        if (deleted) 'deleted': true,
        if (hidden) 'hidden': true,
        if (reactions.isNotEmpty) 'reactions': [for (final r in reactions) r.toJson()],
      };

  /// Reactions grouped by emoji, most used first, with whether [myId] chose it.
  List<({String emoji, int count, bool mine})> reactionSummary(String? myId) {
    final counts = <String, int>{};
    final mineSet = <String>{};
    for (final r in reactions) {
      counts[r.emoji] = (counts[r.emoji] ?? 0) + 1;
      if (r.userId == myId) mineSet.add(r.emoji);
    }
    final list = [for (final e in counts.entries) (emoji: e.key, count: e.value, mine: mineSet.contains(e.key))];
    list.sort((a, b) => b.count.compareTo(a.count));
    return list;
  }

  /// The emoji [userId] reacted with, if any.
  String? reactionOf(String? userId) {
    for (final r in reactions) {
      if (r.userId == userId) return r.emoji;
    }
    return null;
  }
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
