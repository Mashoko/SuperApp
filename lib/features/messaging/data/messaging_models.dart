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

  /// This user as a presence event describes them. A null [lastSeenAt] clears
  /// it: the server sends none when privacy settings hide it.
  ChatUser withPresence({required bool online, required DateTime? lastSeenAt}) =>
      ChatUser(id: id, phone: phone, displayName: displayName, online: online, lastSeenAt: lastSeenAt);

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
    this.system,
  });

  final int seq;
  final String senderId;
  final String preview;
  final DateTime? at;
  final String type;

  /// Group events: what happened, to word it for this user ("You added Rudo").
  final ChatSystemEvent? system;

  /// What the chat list shows: group events worded for [myId], else [preview].
  String textFor(ChatConversation c, String? myId) => system == null ? preview : systemText(system!, c, myId);

  factory LastMessage.fromJson(Map<String, dynamic> j) => LastMessage(
        seq: _int(j['seq']),
        senderId: j['senderId'] as String? ?? '',
        preview: j['preview'] as String? ?? '',
        at: _date(j['at']),
        type: j['type'] as String? ?? 'text',
        system: j['system'] is Map ? ChatSystemEvent.fromJson(Map<String, dynamic>.from(j['system'] as Map)) : null,
      );

  Map<String, dynamic> toJson() => {
        'seq': seq,
        'senderId': senderId,
        'preview': preview,
        'at': at?.toUtc().toIso8601String(),
        'type': type,
        if (system != null) 'system': system!.toJson(),
      };
}

const deletedPreview = 'This message was deleted';

/// The chat-list preview for a message, matching the server's wording.
String previewFor(ChatMessage m, {ChatConversation? conversation, String? myId}) {
  if (m.deleted) return deletedPreview;
  if (m.system != null) return systemText(m.system!, conversation, myId);
  if (m.story?.reaction ?? false) return 'Reacted ${m.text} to a story';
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

/// Someone in a group, with how far their phones have received and read.
class ChatMember {
  const ChatMember({required this.user, this.role = 'member', this.deliveredSeq = 0, this.readSeq = 0});

  final ChatUser user;

  /// admin or member.
  final String role;
  final int deliveredSeq;
  final int readSeq;

  bool get isAdmin => role == 'admin';

  ChatMember copyWith({ChatUser? user, int? deliveredSeq, int? readSeq}) => ChatMember(
        user: user ?? this.user,
        role: role,
        deliveredSeq: deliveredSeq ?? this.deliveredSeq,
        readSeq: readSeq ?? this.readSeq,
      );

  factory ChatMember.fromJson(Map<String, dynamic> j) => ChatMember(
        user: ChatUser.fromJson(j),
        role: j['role'] as String? ?? 'member',
        deliveredSeq: _int(j['deliveredSeq']),
        readSeq: _int(j['readSeq']),
      );

  Map<String, dynamic> toJson() => {...user.toJson(), 'role': role, 'deliveredSeq': deliveredSeq, 'readSeq': readSeq};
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
    this.type = 'direct',
    this.groupTitle,
    this.members = const [],
    this.myRole,
    this.left = false,
    this.blocked = false,
  });

  final String id;

  /// direct or group.
  final String type;

  /// The other person in a direct chat; null in a group.
  final ChatUser? peer;
  final String? groupTitle;

  /// Groups only: everyone in the group, this user included.
  final List<ChatMember> members;

  /// Groups only: admin or member.
  final String? myRole;

  /// Groups only, kept on this phone: this user was removed or left. The
  /// messages already here stay readable; nothing new arrives.
  final bool left;

  /// One-to-one chats: this user blocked the other person.
  final bool blocked;

  final int lastSeq;
  final LastMessage? lastMessage;
  final int unread;
  final int readSeq;

  /// Direct chats: the other person's receipts. Groups: the lowest of the
  /// other members', so ticks mean "everyone".
  final int peerDeliveredSeq;
  final int peerReadSeq;
  final DateTime? lastActivityAt;

  /// Server change counter for edits, deletes and reactions in this chat.
  final int lastRev;

  /// This member's own settings for the chat.
  final bool archived;
  final DateTime? pinnedAt;
  final DateTime? mutedUntil;

  bool get isGroup => type == 'group';
  bool get isAdmin => myRole == 'admin';
  bool get pinned => pinnedAt != null;
  bool get muted => mutedUntil != null && mutedUntil!.isAfter(DateTime.now());

  /// Muted with no end ("Always").
  bool get mutedForever => mutedUntil != null && mutedUntil!.year >= 9999;

  String get title => isGroup ? (groupTitle ?? 'Group') : (peer?.name ?? 'Chat');

  ChatMember? member(String? userId) {
    for (final m in members) {
      if (m.user.id == userId) return m;
    }
    return null;
  }

  /// A group member's name, "You" for [myId], or "Someone" for a person who is
  /// no longer in the group.
  String nameOf(String? userId, String? myId) {
    if (userId != null && userId == myId) return 'You';
    if (!isGroup && peer?.id == userId) return peer!.name;
    return member(userId)?.user.name ?? 'Someone';
  }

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
    List<ChatMember>? members,
    bool? left,
    bool? blocked,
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
        type: type,
        groupTitle: groupTitle,
        members: members ?? this.members,
        myRole: myRole,
        left: left ?? this.left,
        blocked: blocked ?? this.blocked,
      );

  /// This chat with [from]'s per-member settings and group details (name,
  /// members, role), keeping this copy's messages, unread count and receipts.
  ChatConversation withSettingsOf(ChatConversation from) => ChatConversation(
        id: id,
        peer: from.peer ?? peer,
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
        type: from.type,
        groupTitle: from.groupTitle,
        members: from.members,
        myRole: from.myRole,
        left: from.left,
        blocked: from.blocked,
      );

  factory ChatConversation.fromJson(Map<String, dynamic> j) => ChatConversation(
        id: j['id'] as String,
        type: j['type'] as String? ?? 'direct',
        peer: j['peer'] is Map ? ChatUser.fromJson(Map<String, dynamic>.from(j['peer'] as Map)) : null,
        groupTitle: j['title'] as String?,
        members: j['members'] is List
            ? (j['members'] as List).whereType<Map>().map((m) => ChatMember.fromJson(Map<String, dynamic>.from(m))).toList()
            : const [],
        myRole: j['myRole'] as String?,
        left: j['left'] == true,
        blocked: j['blocked'] == true,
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
        'type': type,
        'peer': peer?.toJson(),
        if (groupTitle != null) 'title': groupTitle,
        if (members.isNotEmpty) 'members': [for (final m in members) m.toJson()],
        if (myRole != null) 'myRole': myRole,
        if (left) 'left': true,
        if (blocked) 'blocked': true,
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

/// A group event shown as a line in the chat: who did what to whom.
class ChatSystemEvent {
  const ChatSystemEvent({required this.action, this.actorId, this.targetIds = const [], this.title});

  /// created, added, removed, left, renamed, promoted or demoted.
  final String action;
  final String? actorId;
  final List<String> targetIds;
  final String? title;

  factory ChatSystemEvent.fromJson(Map<String, dynamic> j) => ChatSystemEvent(
        action: j['action'] as String? ?? '',
        actorId: j['actorId'] as String?,
        targetIds: j['targetIds'] is List ? (j['targetIds'] as List).whereType<String>().toList() : const [],
        title: j['title'] as String?,
      );

  Map<String, dynamic> toJson() => {'action': action, 'actorId': actorId, 'targetIds': targetIds, 'title': title};
}

/// The words for a group event, with names from [c] ("You" for [myId]).
String systemText(ChatSystemEvent e, ChatConversation? c, String? myId) {
  String name(String? id) => c?.nameOf(id, myId) ?? (id == myId ? 'You' : 'Someone');
  final actor = name(e.actorId);
  final targets = e.targetIds.map((id) => id == myId ? 'you' : name(id)).join(', ');
  return switch (e.action) {
    'created' => '$actor created the group "${e.title ?? ''}"',
    'added' => '$actor added $targets',
    'removed' => '$actor removed $targets',
    'left' => '$actor left',
    'renamed' => '$actor renamed the group to "${e.title ?? ''}"',
    'promoted' => '$actor made $targets an admin',
    'demoted' => '$actor removed $targets as admin',
    _ => 'Group updated',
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

/// Marks a message as a reply or reaction to a story. It holds nothing of the
/// story itself, which is gone after a day.
class StoryReply {
  const StoryReply({required this.id, required this.type, required this.reaction});

  final String id;

  /// What the story was: text, image or video.
  final String type;
  final bool reaction;

  factory StoryReply.fromJson(Map<String, dynamic> j) =>
      StoryReply(id: j['id'] as String? ?? '', type: j['type'] as String? ?? 'text', reaction: j['reaction'] == true);

  Map<String, dynamic> toJson() => {'id': id, 'type': type, 'reaction': reaction};
}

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
    this.system,
    this.story,
  });

  /// Set when this message answers a story.
  final StoryReply? story;

  /// Group events only (type "system").
  final ChatSystemEvent? system;
  bool get isSystem => type == 'system';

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

  bool get hasMedia => type != 'text' && type != 'system' && !deleted;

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
        system: j['system'] is Map ? ChatSystemEvent.fromJson(Map<String, dynamic>.from(j['system'] as Map)) : null,
        story: j['story'] is Map ? StoryReply.fromJson(Map<String, dynamic>.from(j['story'] as Map)) : null,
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
        if (story != null) 'story': story!.toJson(),
        if (reactions.isNotEmpty) 'reactions': [for (final r in reactions) r.toJson()],
        if (system != null) 'system': system!.toJson(),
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

/// Who sees this user's online status and last seen, and the rest of their
/// Messages privacy settings. Field values match the backend.
class ChatPrivacy {
  const ChatPrivacy({this.lastSeen = 'everyone', this.readReceipts = true, this.groupAdd = 'everyone', this.blocked = const []});

  /// everyone, chats (people this user has messaged) or nobody.
  final String lastSeen;
  final bool readReceipts;

  /// everyone or chats.
  final String groupAdd;
  final List<ChatUser> blocked;

  bool isBlocked(String? userId) => blocked.any((u) => u.id == userId);

  factory ChatPrivacy.fromJson(Map<String, dynamic> j) {
    final s = j['settings'] is Map ? Map<String, dynamic>.from(j['settings'] as Map) : const <String, dynamic>{};
    return ChatPrivacy(
      lastSeen: s['lastSeen'] as String? ?? 'everyone',
      readReceipts: s['readReceipts'] as bool? ?? true,
      groupAdd: s['groupAdd'] as String? ?? 'everyone',
      blocked: j['blocked'] is List
          ? (j['blocked'] as List).whereType<Map>().map((u) => ChatUser.fromJson(Map<String, dynamic>.from(u))).toList()
          : const [],
    );
  }
}
