import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';

import '../data/messaging_api.dart';
import '../data/messaging_cache.dart';
import '../data/messaging_models.dart';
import '../data/messaging_socket.dart';
import 'stories_controller.dart';

/// State and actions for Messages.
///
/// The server is the source of truth: every message has a per-conversation
/// seq, and after any reconnect the controller fetches everything above the
/// highest seq it holds. Live socket events only make that faster.
///
/// Sending: a message is shown at once as pending, saved in the outbox, and
/// sent over the socket (or REST when the socket is down). The server dedupes
/// by clientId, so the outbox is resent after every reconnect until each
/// message is acknowledged. Only a permanent refusal (too long, no access)
/// marks a message failed; nothing is dropped silently.
class MessagingController extends ChangeNotifier with WidgetsBindingObserver {
  MessagingController({
    required MessagingApi api,
    required MessagingSocket socket,
    required MessagingCache cache,
    required Future<String?> Function() token,
  })  : _api = api,
        _socket = socket,
        _cache = cache,
        _token = token {
    _socket.status.addListener(_onSocketStatus);
  }

  final MessagingApi _api;
  final MessagingSocket _socket;
  final MessagingCache _cache;
  final Future<String?> Function() _token;
  static const _uuid = Uuid();

  String? _myId;
  bool _started = false;
  StreamSubscription<Map<String, dynamic>>? _sub;

  List<ChatConversation> _conversations = [];
  final Map<String, List<ChatMessage>> _messages = {};
  final Map<String, bool> _hasOlder = {};
  // conversationId -> change counter (edits, deletes, reactions) caught up to.
  final Map<String, int> _revs = {};
  final Set<String> _loadedFromCache = {};
  List<ChatMessage> _outbox = [];
  final Map<String, DateTime> _typingUntil = {}; // "conversationId userId" -> expiry
  Timer? _typingTimer;
  Timer? _outboxRetry;
  // Chats with an open screen, the visible one last (a chat can be opened from
  // another's notification or group page).
  final List<String> _openChats = [];
  bool _foreground = true;

  bool _loadingConversations = false;
  bool _conversationsLoaded = false;
  String? _conversationsError;

  String? get myId => _myId;

  late final StoriesController stories = StoriesController(api: _api, cache: _cache, onReplied: _onStored);

  /// Told when the chat on screen changes (null: none), so push can skip
  /// notifications for it and clear the ones it already showed.
  void Function(String? conversationId)? onActiveConversationChanged;

  /// The chat on screen, or null.
  String? get activeConversationId => _openChats.isEmpty ? null : _openChats.last;

  SocketStatus get connection => _socket.status.value;
  bool get loadingConversations => _loadingConversations;
  bool get conversationsLoaded => _conversationsLoaded;
  String? get conversationsError => _conversationsError;

  /// Newest activity first.
  List<ChatConversation> get conversations => List.unmodifiable(_conversations);

  /// Unread messages in chats that are neither muted nor archived.
  int get totalUnread =>
      _conversations.fold(0, (sum, c) => c.muted || c.archived ? sum : sum + c.unread);

  int get archivedCount => _conversations.where((c) => c.archived).length;

  ChatConversation? conversation(String id) {
    for (final c in _conversations) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// Stored messages in seq order, then this conversation's pending ones.
  List<ChatMessage> messagesFor(String conversationId) {
    final stored = _messages[conversationId] ?? const [];
    final pending = _outbox.where((m) => m.conversationId == conversationId);
    return [...stored, ...pending];
  }

  bool hasOlder(String conversationId) {
    final stored = _messages[conversationId];
    // Seqs start at 1, so holding seq 1 means the whole history is here.
    if (stored != null && stored.isNotEmpty && stored.first.seq == 1) return false;
    return _hasOlder[conversationId] ?? true;
  }

  bool isTyping(String conversationId) => typingUserIds(conversationId).isNotEmpty;

  /// Who is typing in this chat right now.
  List<String> typingUserIds(String conversationId) {
    final now = DateTime.now();
    return [
      for (final e in _typingUntil.entries)
        if (e.key.startsWith('$conversationId ') && e.value.isAfter(now)) e.key.substring(conversationId.length + 1),
    ];
  }

  /// "typing…", "Rudo is typing…", "3 people are typing…", or null.
  String? typingLine(String conversationId) {
    final ids = typingUserIds(conversationId);
    if (ids.isEmpty) return null;
    final c = conversation(conversationId);
    if (c == null || !c.isGroup) return 'typing…';
    if (ids.length == 1) return '${c.nameOf(ids.single, _myId)} is typing…';
    return '${ids.length} people are typing…';
  }

  // ---------------------------------------------------------------- lifecycle

  /// Opens this account's cache and connects. Safe to call more than once.
  Future<void> start() async {
    final token = await _token();
    final userId = token == null ? null : userIdFromToken(token);
    if (userId == null) return;
    if (_started && userId == _myId) {
      _socket.reconnectNow();
      return;
    }
    if (_started) await stop();
    _started = true;
    _myId = userId;
    WidgetsBinding.instance.addObserver(this);
    await _cache.open(userId);
    _conversations = _sorted(await _cache.conversations());
    _outbox = (await _cache.outbox()).map((m) => m.failed ? m : m.asPending()).toList();
    _revs
      ..clear()
      ..addAll(await _cache.revs());
    _conversationsLoaded = _conversations.isNotEmpty;
    notifyListeners();
    _sub = _socket.events.listen(_onEvent);
    _socket.start();
    // Resend what was queued before the restart now, over REST if the socket
    // is not up yet: never wait on a socket that may not connect at all.
    _flushOutbox();
    unawaited(refreshConversations());
    unawaited(stories.refresh());
  }

  /// Disconnects and forgets the in-memory state (sign-out or account switch).
  /// The account's cache stays on the device under its own folder.
  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    WidgetsBinding.instance.removeObserver(this);
    _socket.stop();
    await _sub?.cancel();
    _sub = null;
    await _cache.flush();
    _cache.close();
    _myId = null;
    stories.clear();
    _conversations = [];
    _messages.clear();
    _hasOlder.clear();
    _revs.clear();
    _searchCorpus.clear();
    _loadedFromCache.clear();
    _outbox = [];
    _typingUntil.clear();
    if (_openChats.isNotEmpty) {
      _openChats.clear();
      onActiveConversationChanged?.call(null);
    }
    _conversationsLoaded = false;
    _conversationsError = null;
    notifyListeners();
  }

  /// No live connection in the background: it would drain the battery and
  /// Android stops it anyway. Messages arrive by sync on resume (and by push
  /// once notifications are added).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_started) return;
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      _socket.start();
      _socket.reconnectNow();
      final active = activeConversationId;
      if (active != null) onActiveConversationChanged?.call(active);
      unawaited(refreshConversations().then((_) => _markActiveRead()));
      unawaited(stories.refresh());
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      _foreground = false;
      unawaited(_cache.flush());
      _socket.stop();
    }
  }

  /// The user id (JWT sub) in an app token, without checking the signature.
  static String? userIdFromToken(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return null;
      final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
      final sub = payload is Map ? payload['sub'] : null;
      return sub is String && sub.isNotEmpty ? sub : null;
    } catch (_) {
      return null;
    }
  }

  // --------------------------------------------------------------- loading

  Future<void> refreshConversations() async {
    if (!_started) return;
    _loadingConversations = true;
    notifyListeners();
    try {
      final fresh = await _api.conversations();
      final ids = {for (final c in fresh) c.id};
      // A live event can land while this request is in flight. Never let the
      // older server snapshot overwrite newer local state. Groups this user
      // was removed from (or left) stay on the phone, marked as left.
      _conversations = _sorted([
        // Listed by the server means this user is a member (again).
        for (final c in fresh) _newerOf(conversation(c.id), c).copyWith(left: false),
        for (final c in _conversations)
          if (c.isGroup && !ids.contains(c.id)) c.left ? c : c.copyWith(left: true),
      ]);
      _conversationsLoaded = true;
      _conversationsError = null;
      _cache.saveConversations(_conversations);
      // Anything that arrived while this device was away counts as delivered.
      for (final c in _conversations) {
        if (c.left) continue;
        final stored = _messages[c.id];
        if (stored != null && stored.isNotEmpty) unawaited(_catchUp(c.id).catchError((_) {}));
        _receiptIfNeeded(c, 'delivered');
      }
    } catch (e) {
      _conversationsError = _conversations.isEmpty ? _describe(e) : null;
    } finally {
      _loadingConversations = false;
      notifyListeners();
    }
  }

  /// Call when a chat screen opens. Shows cached messages first, then syncs.
  Future<void> openConversation(String conversationId) async {
    _openChats.add(conversationId);
    onActiveConversationChanged?.call(conversationId);
    if (!_loadedFromCache.contains(conversationId)) {
      _loadedFromCache.add(conversationId);
      final cached = await _cache.messages(conversationId);
      if (cached.isNotEmpty && (_messages[conversationId]?.isEmpty ?? true)) {
        _messages[conversationId] = cached;
        notifyListeners();
      }
    }
    final stored = _messages[conversationId];
    try {
      if (stored == null || stored.isEmpty) {
        final page = await _api.messages(conversationId);
        _mergeStored(conversationId, page.messages);
        _hasOlder[conversationId] = page.hasMore;
        // The page shows every message as of page.rev; older pages load fresh.
        _setRev(conversationId, page.rev);
      } else {
        await _syncAfter(conversationId);
        await _syncChanges(conversationId);
      }
    } catch (_) {
      // Offline: the cached messages stay on screen; the next reconnect syncs.
    }
    // From here on live messages for this chat are kept in memory.
    _messages[conversationId] ??= [];
    markRead(conversationId);
    notifyListeners();
  }

  void closeConversation(String conversationId) {
    final i = _openChats.lastIndexOf(conversationId);
    if (i < 0) return;
    final before = activeConversationId;
    _openChats.removeAt(i);
    if (activeConversationId == before) return;
    onActiveConversationChanged?.call(activeConversationId);
    // Later, because screens close while the widget tree is locked, and
    // several may close at once.
    scheduleMicrotask(_markActiveRead);
  }

  /// The chat on screen is being read, unless the app is in the background.
  void _markActiveRead() {
    final active = activeConversationId;
    if (active != null && _foreground) markRead(active);
  }

  Future<void> loadOlder(String conversationId) async {
    final stored = _messages[conversationId];
    if (stored == null || stored.isEmpty || !hasOlder(conversationId)) return;
    final oldest = stored.first.seq;
    if (oldest == null || oldest <= 1) {
      _hasOlder[conversationId] = false;
      return;
    }
    final page = await _api.messages(conversationId, before: oldest);
    _mergeStored(conversationId, page.messages, persist: false);
    _hasOlder[conversationId] = page.hasMore;
    notifyListeners();
  }

  /// New messages, then edits, deletes and reactions, for a chat whose
  /// messages are held.
  Future<void> _catchUp(String conversationId) async {
    final c = conversation(conversationId);
    final stored = _messages[conversationId];
    if (c == null || stored == null || stored.isEmpty) return;
    if (c.lastSeq > (stored.last.seq ?? 0)) await _syncAfter(conversationId);
    if (c.lastRev > (_revs[conversationId] ?? 0)) await _syncChanges(conversationId);
  }

  /// Applies every change since the last one this device saw.
  Future<void> _syncChanges(String conversationId) async {
    var since = _revs[conversationId] ?? 0;
    for (var i = 0; i < 20; i++) {
      final page = await _api.changes(conversationId, since);
      _applyChanges(conversationId, page.messages);
      _setRev(conversationId, page.rev);
      if (!page.hasMore || page.rev <= since) break;
      since = page.rev;
    }
    notifyListeners();
  }

  void _setRev(String conversationId, int rev) {
    if (rev <= (_revs[conversationId] ?? -1)) return;
    _revs[conversationId] = rev;
    _cache.saveRevs(_revs);
  }

  /// Moves the change counter on only when [rev] directly follows it, so a
  /// missed change is never skipped (the next catch-up fetches it).
  void _advanceRev(String conversationId, int rev) {
    final known = _revs[conversationId];
    if (known != null && rev == known + 1) _setRev(conversationId, rev);
  }

  /// Replaces held messages with their changed versions. Hidden ones go;
  /// changes to messages this device does not hold are not needed.
  void _applyChanges(String conversationId, List<ChatMessage> changed) {
    final stored = _messages[conversationId];
    if (changed.isEmpty) return;
    if (stored != null) {
      final bySeq = {for (final m in stored) if (m.seq != null) m.seq!: m};
      var dirty = false;
      for (final m in changed) {
        final seq = m.seq;
        if (seq == null || !bySeq.containsKey(seq)) continue;
        final old = bySeq[seq]!;
        if (m.hidden) {
          bySeq.remove(seq);
        } else {
          bySeq[seq] = m;
        }
        dirty = true;
        // Erased by its sender: drop this phone's copy of the file too.
        final a = old.attachment;
        if ((m.deleted || m.hidden) && a != null) {
          unawaited(_cache.mediaFile(a.id, name: a.name ?? '', mime: a.mime).then((f) => _cache.deleteFile(f.path)));
        }
      }
      if (dirty) {
        final list = bySeq.values.toList()..sort((a, b) => a.seq!.compareTo(b.seq!));
        _messages[conversationId] = list;
        _cache.saveMessages(conversationId, list);
      }
    }
    _searchCorpus.remove(conversationId);
    // Keep the chat-list preview in step with an edited or deleted last message.
    final c = conversation(conversationId);
    final last = c?.lastMessage;
    if (c != null && last != null) {
      for (final m in changed) {
        if (m.seq == last.seq && !m.hidden) {
          _upsertConversation(c.copyWith(
            lastMessage: LastMessage(seq: last.seq, senderId: last.senderId, preview: previewFor(m), at: last.at, type: last.type),
          ));
        }
      }
    }
  }

  /// Fetches every message newer than [from] (default: the newest one held),
  /// paging forward.
  Future<void> _syncAfter(String conversationId, {int? from}) async {
    final stored = _messages[conversationId] ?? const [];
    var after = from ?? (stored.isEmpty ? 0 : (stored.last.seq ?? 0));
    for (var i = 0; i < 20; i++) {
      final page = await _api.messages(conversationId, after: after, limit: 100);
      _mergeStored(conversationId, page.messages);
      if (!page.hasMore || page.messages.isEmpty) break;
      after = page.messages.last.seq ?? after;
    }
    notifyListeners();
  }

  /// Adds server messages, keeping seq order and dropping duplicates. A stored
  /// message replaces the pending outbox entry with the same clientId.
  void _mergeStored(String conversationId, List<ChatMessage> incoming, {bool persist = true}) {
    if (incoming.isEmpty) return;
    final bySeq = <int, ChatMessage>{};
    for (final m in _messages[conversationId] ?? const <ChatMessage>[]) {
      if (m.seq != null) bySeq[m.seq!] = m;
    }
    final acked = <String>{};
    for (final m in incoming) {
      if (m.seq == null) continue;
      if (m.hidden) {
        bySeq.remove(m.seq!);
        continue;
      }
      bySeq[m.seq!] = m;
      if (m.senderId == _myId) acked.add(m.clientId);
    }
    final list = bySeq.values.toList()..sort((a, b) => a.seq!.compareTo(b.seq!));
    _messages[conversationId] = list;
    if (acked.isNotEmpty) {
      _forgetSent(acked, incoming);
    }
    if (persist) _cache.saveMessages(conversationId, list);
    _searchCorpus.remove(conversationId);
  }

  // --------------------------------------------------------------- actions

  /// Finds or creates the chat with the app user who has [phone].
  Future<ChatConversation> startDirect(String phone) async {
    final conv = await _api.openDirect(phone);
    _upsertConversation(conv);
    return conv;
  }

  Future<List<ChatUser>> matchContacts(List<String> phones) => _api.matchContacts(phones);

  /// Removes acknowledged messages from the outbox, keeping each sent file
  /// as the cached copy of its attachment.
  void _forgetSent(Set<String> clientIds, List<ChatMessage> stored) {
    final byClient = {for (final m in stored) m.clientId: m};
    for (final o in _outbox) {
      if (!clientIds.contains(o.clientId)) continue;
      final a = byClient[o.clientId]?.attachment;
      if (o.localPath != null && a != null) {
        unawaited(_cache.adoptSent(o.localPath!, a.id, name: a.name ?? o.localName ?? '', mime: a.mime));
      }
    }
    final before = _outbox.length;
    _outbox = _outbox.where((m) => !clientIds.contains(m.clientId)).toList();
    if (_outbox.length != before) _cache.saveOutbox(_outbox);
  }

  // ---- files

  final Map<String, double> _uploadProgress = {}; // clientId -> 0..1
  final Map<String, double> _downloadProgress = {}; // attachmentId -> 0..1
  final Map<String, Future<File>> _downloads = {};
  final Set<String> _uploading = {};
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);

  double? uploadProgress(String clientId) => _uploadProgress[clientId];
  double? downloadProgress(String attachmentId) => _downloadProgress[attachmentId];

  void _progressChanged() {
    final now = DateTime.now();
    if (now.difference(_lastProgressNotify) < const Duration(milliseconds: 100)) return;
    _lastProgressNotify = now;
    notifyListeners();
  }

  /// Sends a photo, video, voice message or document. [kind] is image, video,
  /// voice or file. The file is copied first, so the original may be deleted.
  Future<void> sendFile(String conversationId, String kind, File file,
      {required String name, String caption = '', int? durationMs, int? replyToSeq}) async {
    final me = _myId;
    if (me == null) return;
    final clientId = _uuid.v4();
    final copy = await _cache.keepForUpload(clientId, file, name);
    final m = ChatMessage(
      conversationId: conversationId,
      senderId: me,
      clientId: clientId,
      text: caption.trim(),
      createdAt: DateTime.now(),
      replyToSeq: replyToSeq,
      type: kind,
      localPath: copy.path,
      localName: name,
      localDurationMs: durationMs,
    );
    _outbox = [..._outbox, m];
    _cache.saveOutbox(_outbox);
    notifyListeners();
    _deliver(m);
  }

  Future<void> _upload(ChatMessage m) async {
    if (!_uploading.add(m.clientId)) return;
    _uploadProgress[m.clientId] = 0;
    notifyListeners();
    try {
      final path = m.localPath;
      if (path == null || !await File(path).exists()) {
        _markFailed(m.clientId, 'The file is no longer on this phone.');
        return;
      }
      final a = await _api.upload(m.conversationId, m.type, File(path), fileName: m.localName, onProgress: (p) {
        _uploadProgress[m.clientId] = p;
        _progressChanged();
      });
      final i = _outbox.indexWhere((o) => o.clientId == m.clientId);
      if (i < 0) return; // discarded meanwhile
      final uploaded = _outbox[i].withUploaded(a);
      _outbox = [..._outbox]..[i] = uploaded;
      _cache.saveOutbox(_outbox);
      _uploading.remove(m.clientId);
      _uploadProgress.remove(m.clientId);
      notifyListeners();
      _deliver(uploaded);
    } catch (e) {
      _uploadProgress.remove(m.clientId);
      if (e is MessagingApiException && e.isPermanent) {
        _markFailed(m.clientId, e.message);
      } else {
        _scheduleOutboxRetry();
      }
      notifyListeners();
    } finally {
      _uploading.remove(m.clientId);
    }
  }

  /// The local copy of [a], downloading it first when needed. Concurrent
  /// calls for the same file share one download.
  Future<File> fileFor(ChatAttachment a) {
    final running = _downloads[a.id];
    if (running != null) return running;
    final f = _fetch(a).whenComplete(() {
      _downloads.remove(a.id);
      _downloadProgress.remove(a.id);
      notifyListeners();
    });
    _downloads[a.id] = f;
    return f;
  }

  /// The local copy of [a] if it is already on this phone.
  Future<File?> cachedFileFor(ChatAttachment a) async {
    final f = await _cache.mediaFile(a.id, name: a.name ?? '', mime: a.mime);
    return await f.exists() ? f : null;
  }

  Future<File> _fetch(ChatAttachment a) async {
    final dest = await _cache.mediaFile(a.id, name: a.name ?? '', mime: a.mime);
    if (await dest.exists()) return dest;
    var url = a.urlUsable ? a.url : null;
    url ??= (await _api.attachmentUrl(a.id)).url;
    if (url == null) throw MessagingApiException(404, 'File not found.');
    _downloadProgress[a.id] = 0;
    notifyListeners();
    try {
      await _api.download(url, dest, onProgress: (p) {
        _downloadProgress[a.id] = p;
        _progressChanged();
      });
    } on MessagingApiException catch (e) {
      if (e.status != 403) rethrow;
      // The link expired between listing and download: get a new one once.
      final fresh = await _api.attachmentUrl(a.id);
      await _api.download(fresh.url!, dest, onProgress: (p) {
        _downloadProgress[a.id] = p;
        _progressChanged();
      });
    }
    return dest;
  }

  void sendText(String conversationId, String text, {int? replyToSeq}) {
    final me = _myId;
    final trimmed = text.trim();
    if (me == null || trimmed.isEmpty) return;
    final m = ChatMessage(
      conversationId: conversationId,
      senderId: me,
      clientId: _uuid.v4(),
      text: trimmed,
      createdAt: DateTime.now(),
      replyToSeq: replyToSeq,
    );
    _outbox = [..._outbox, m];
    _cache.saveOutbox(_outbox);
    notifyListeners();
    _deliver(m);
  }

  /// Puts a failed message back in the queue.
  void retry(String clientId) {
    _outbox = [
      for (final m in _outbox) m.clientId == clientId ? m.asPending() : m,
    ];
    _cache.saveOutbox(_outbox);
    notifyListeners();
    for (final m in _outbox) {
      if (m.clientId == clientId) _deliver(m);
    }
  }

  void discardFailed(String clientId) {
    for (final m in _outbox) {
      if (m.clientId == clientId) unawaited(_cache.deleteFile(m.localPath));
    }
    _outbox = _outbox.where((m) => m.clientId != clientId).toList();
    _cache.saveOutbox(_outbox);
    notifyListeners();
  }

  void _deliver(ChatMessage m) {
    if (m.failed) return;
    // A file goes up first; the message follows once the server has it.
    if (m.hasMedia && m.attachment == null) {
      unawaited(_upload(m));
      return;
    }
    if (_socket.send({
      'type': 'send',
      'conversationId': m.conversationId,
      'clientId': m.clientId,
      'text': m.text,
      'messageType': m.type,
      if (m.attachment != null) 'attachmentId': m.attachment!.id,
      if (m.replyToSeq != null) 'replyToSeq': m.replyToSeq,
    })) {
      return;
    }
    // No socket (bad network, or a proxy that blocks WebSockets): try REST.
    unawaited(_api.send(m).then(_onStored, onError: (Object e) {
      if (e is MessagingApiException && e.isPermanent) {
        _markFailed(m.clientId, e.message);
      } else {
        _scheduleOutboxRetry();
      }
    }));
  }

  void _flushOutbox() {
    for (final m in List.of(_outbox)) {
      if (!m.failed) _deliver(m);
    }
  }

  void _scheduleOutboxRetry() {
    _outboxRetry ??= Timer(const Duration(seconds: 8), () {
      _outboxRetry = null;
      if (_started) _flushOutbox();
    });
  }

  void _markFailed(String clientId, String reason) {
    _outbox = [
      for (final m in _outbox) m.clientId == clientId ? m.asFailed(reason) : m,
    ];
    _cache.saveOutbox(_outbox);
    notifyListeners();
  }

  /// Tells the other person everything up to the conversation's last seq has been read.
  void markRead(String conversationId) {
    final c = conversation(conversationId);
    if (c == null || c.left) return;
    if (c.unread > 0 || c.readSeq < c.lastSeq) {
      _upsertConversation(c.copyWith(unread: 0, readSeq: c.lastSeq), notify: true);
      _sendReceipt(conversationId, 'read', c.lastSeq);
    }
  }

  void _receiptIfNeeded(ChatConversation c, String kind) {
    if (c.lastMessage == null || c.lastMessage!.senderId == _myId) return;
    if (kind == 'delivered' && c.unread > 0) _sendReceipt(c.id, 'delivered', c.lastSeq);
  }

  void _sendReceipt(String conversationId, String kind, int seq) {
    if (seq <= 0) return;
    final ev = {'type': 'receipt', 'conversationId': conversationId, 'kind': kind, 'seq': seq};
    if (!_socket.send(ev)) {
      unawaited(_api.receipt(conversationId, kind, seq).catchError((_) {}));
    }
  }

  DateTime? _typingSentAt;

  /// Call on every keystroke with typing=true and when the text is sent or
  /// cleared with typing=false. Sends at most one "typing" every 3 seconds.
  void setTyping(String conversationId, bool typing) {
    if (conversation(conversationId)?.left ?? false) return;
    final now = DateTime.now();
    if (typing) {
      if (_typingSentAt != null && now.difference(_typingSentAt!) < const Duration(seconds: 3)) return;
      _typingSentAt = now;
    } else {
      if (_typingSentAt == null) return;
      _typingSentAt = null;
    }
    _socket.send({'type': 'typing', 'conversationId': conversationId, 'typing': typing});
  }

  // ---- actions on stored messages and chats. These need the server; errors
  // (MessagingApiException) go to the caller to show.

  static const editWindow = Duration(minutes: 15);
  static const deleteWindow = Duration(hours: 48);

  /// Matches the server: a group holds at most this many people.
  static const maxGroupMembers = 256;
  static const maxForward = 5;
  static const maxPinned = 3;

  /// False for a group this user has left or was removed from: the messages
  /// stay readable, but the server refuses any change. Also false for a
  /// one-to-one chat with someone this user blocked.
  bool canAct(String conversationId) {
    final c = conversation(conversationId);
    return !(c?.left ?? false) && !(c?.blocked ?? false);
  }

  // ---- reports

  /// Reports a message (give [seq]), a person (give [userId]) or a group to
  /// staff. With [block], also blocks the person reported.
  Future<void> report({
    required String conversationId,
    required String kind,
    required String reason,
    int? seq,
    String? userId,
    String? note,
    bool block = false,
  }) async {
    await _api.report(
      kind: kind,
      conversationId: conversationId,
      seq: seq,
      userId: userId,
      reason: reason,
      note: note,
    );
    if (block && userId != null) await setBlocked(userId, true);
  }

  /// Reports a story to staff. With [block], also blocks [authorId].
  Future<void> reportStory(String storyId, {required String authorId, required String reason, String? note, bool block = false}) async {
    await _api.reportStory(storyId, reason: reason, note: note);
    if (block) await setBlocked(authorId, true);
  }

  // ---- privacy and blocking

  ChatPrivacy? _privacy;

  /// The last privacy settings loaded, or null before [loadPrivacy].
  ChatPrivacy? get privacy => _privacy;

  /// Whether this user blocked [userId], from the one-to-one chat or the
  /// loaded privacy settings.
  bool isBlocked(String? userId) {
    if (userId == null) return false;
    if (_privacy?.isBlocked(userId) ?? false) return true;
    return _conversations.any((c) => !c.isGroup && c.peer?.id == userId && c.blocked);
  }

  Future<ChatPrivacy> loadPrivacy() async {
    _privacy = await _api.privacy();
    notifyListeners();
    return _privacy!;
  }

  Future<void> updatePrivacy({String? lastSeen, bool? readReceipts, String? groupAdd}) async {
    _privacy = await _api.updatePrivacy(lastSeen: lastSeen, readReceipts: readReceipts, groupAdd: groupAdd);
    notifyListeners();
  }

  /// Blocks or unblocks [userId]; their one-to-one chat with this user, if
  /// any, updates at once.
  Future<void> setBlocked(String userId, bool blocked) async {
    _privacy = await _api.setBlocked(userId, blocked);
    for (final c in _conversations) {
      if (!c.isGroup && c.peer?.id == userId && c.blocked != blocked) {
        _upsertConversation(
          c.copyWith(blocked: blocked, peer: blocked ? c.peer!.withPresence(online: false, lastSeenAt: null) : null),
        );
      }
    }
    if (blocked) _typingUntil.removeWhere((k, _) => k.endsWith(' $userId'));
    notifyListeners();
  }

  bool canEdit(ChatMessage m) =>
      canAct(m.conversationId) &&
      !m.isSystem &&
      m.senderId == _myId &&
      m.seq != null &&
      !m.deleted &&
      !(m.story?.reaction ?? false) &&
      (m.type == 'text' || m.attachment != null) &&
      DateTime.now().difference(m.createdAt) < editWindow;

  bool canDeleteForEveryone(ChatMessage m) =>
      canAct(m.conversationId) &&
      !m.isSystem &&
      m.senderId == _myId && m.seq != null && !m.deleted && DateTime.now().difference(m.createdAt) < deleteWindow;

  Future<void> editMessage(String conversationId, int seq, String text) async {
    _onUpdate(await _api.edit(conversationId, seq, text));
  }

  Future<void> deleteMessage(String conversationId, int seq, {required bool forEveryone}) async {
    _onUpdate(await _api.delete(conversationId, seq, forEveryone: forEveryone));
  }

  /// Sets (or with null removes) this user's reaction. Shown at once and
  /// put back if the server refuses.
  Future<void> react(String conversationId, int seq, String? emoji) async {
    final me = _myId;
    final stored = _messages[conversationId];
    if (me == null || stored == null) return;
    final i = stored.indexWhere((m) => m.seq == seq);
    if (i < 0) return;
    final before = stored[i];
    final optimistic = ChatMessage.fromJson({
      ...before.toJson(),
      'reactions': [
        for (final r in before.reactions)
          if (r.userId != me) r.toJson(),
        if (emoji != null) {'userId': me, 'emoji': emoji},
      ],
    });
    _messages[conversationId] = [...stored]..[i] = optimistic;
    notifyListeners();
    try {
      _onUpdate(await _api.react(conversationId, seq, emoji));
    } catch (_) {
      final now = _messages[conversationId];
      final j = now?.indexWhere((m) => m.seq == seq) ?? -1;
      if (now != null && j >= 0) _messages[conversationId] = [...now]..[j] = before;
      notifyListeners();
      rethrow;
    }
  }

  /// Sends a copy of a stored message to up to [maxForward] chats.
  Future<void> forward(String conversationId, int seq, List<String> targetIds) async {
    final sent = await _api.forward(conversationId, seq, [
      for (final id in targetIds) (conversationId: id, clientId: _uuid.v4()),
    ]);
    for (final m in sent) {
      _onMessage(m);
    }
  }

  Future<void> setPinned(String conversationId, bool pinned) =>
      _settings(conversationId, () => _api.settings(conversationId, pinned: pinned));

  Future<void> setArchived(String conversationId, bool archived) =>
      _settings(conversationId, () => _api.settings(conversationId, archived: archived));

  /// Mutes for [duration], forever when [forever], or unmutes when both are unset.
  Future<void> setMuted(String conversationId, {Duration? duration, bool forever = false}) {
    final until = forever ? 'always' : (duration == null ? null : DateTime.now().add(duration).toUtc().toIso8601String());
    return _settings(conversationId, () => _api.settings(conversationId, mute: true, mutedUntil: until));
  }

  Future<void> _settings(String conversationId, Future<ChatConversation> Function() call) async {
    final fresh = await call();
    _upsertConversation(conversation(conversationId)?.withSettingsOf(fresh) ?? fresh, notify: true);
  }

  // ---- groups

  Future<ChatConversation> createGroup(String title, List<String> phones) async {
    final conv = await _api.createGroup(title.trim(), phones);
    _upsertConversation(_newerOf(conversation(conv.id), conv), notify: true);
    return conv;
  }

  Future<void> renameGroup(String conversationId, String title) => _group(() => _api.renameGroup(conversationId, title.trim()));

  Future<void> addMembers(String conversationId, List<String> phones) =>
      _group(() => _api.addMembers(conversationId, phones));

  Future<void> removeMember(String conversationId, String userId) async {
    final conv = await _api.removeMember(conversationId, userId);
    if (conv != null) _upsertConversation(_newerOf(conversation(conversationId), conv), notify: true);
  }

  Future<void> setAdmin(String conversationId, String userId, bool admin) =>
      _group(() => _api.setRole(conversationId, userId, admin ? 'admin' : 'member'));

  /// Leaves the group. Its messages stay on this phone until the chat is deleted.
  Future<void> leaveGroup(String conversationId) async {
    final me = _myId;
    if (me == null) return;
    await _api.removeMember(conversationId, me);
    _markLeft(conversationId);
  }

  /// Removes a group this user is no longer in from this phone.
  Future<void> deleteLeftChat(String conversationId) async {
    final c = conversation(conversationId);
    if (c == null || !c.left) return;
    _conversations = _conversations.where((x) => x.id != conversationId).toList();
    _messages.remove(conversationId);
    _searchCorpus.remove(conversationId);
    _revs.remove(conversationId);
    _cache.saveConversations(_conversations);
    _cache.saveMessages(conversationId, const []);
    _cache.saveRevs(_revs);
    notifyListeners();
  }

  Future<void> _group(Future<ChatConversation> Function() call) async {
    final fresh = await call();
    _upsertConversation(_newerOf(conversation(fresh.id), fresh), notify: true);
  }

  void _markLeft(String conversationId) {
    final c = conversation(conversationId);
    if (c == null || c.left) return;
    _typingUntil.removeWhere((k, _) => k.startsWith('$conversationId '));
    _upsertConversation(c.copyWith(left: true), notify: true);
  }

  // ---- search

  /// conversationId -> messages to search on this device (held or cached).
  final Map<String, List<ChatMessage>> _searchCorpus = {};

  /// Matches among the messages on this phone, newest first. Works offline.
  Future<List<ChatMessage>> searchLocal(String query) async {
    final q = query.trim().toLowerCase();
    if (q.length < 2) return const [];
    final out = <ChatMessage>[];
    for (final c in _conversations) {
      final corpus = _searchCorpus[c.id] ??= _messages[c.id] ?? await _cache.messages(c.id);
      for (final m in corpus) {
        if (!m.deleted && !m.hidden && m.text.toLowerCase().contains(q)) out.add(m);
      }
    }
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return out.take(60).toList();
  }

  /// Matches across the whole history on the server.
  Future<List<ChatMessage>> searchServer(String query) => _api.search(query.trim());

  /// Loads older pages until [seq] is held (or history runs out). For
  /// jumping to a search result or a quoted message.
  Future<bool> ensureLoaded(String conversationId, int seq) async {
    for (var i = 0; i < 40; i++) {
      final stored = _messages[conversationId];
      if (stored != null && stored.any((m) => m.seq == seq)) return true;
      if (stored == null || stored.isEmpty || !hasOlder(conversationId)) return false;
      if ((stored.first.seq ?? 0) < seq) return false; // hidden or missing
      await loadOlder(conversationId);
    }
    return false;
  }

  // ---------------------------------------------------------------- events

  void _onSocketStatus() {
    if (_socket.status.value == SocketStatus.offline) {
      // Without a connection nobody's presence is known: never show a stale "online".
      _conversations = [
        for (final c in _conversations)
          if (c.peer != null && c.peer!.online)
            c.copyWith(peer: c.peer!.copyWith(online: false))
          else if (c.isGroup && c.members.any((m) => m.user.online))
            c.copyWith(members: [for (final m in c.members) m.copyWith(user: m.user.copyWith(online: false))])
          else
            c,
      ];
      _typingUntil.clear();
    }
    if (_socket.status.value == SocketStatus.online) {
      _flushOutbox();
      unawaited(refreshConversations().then((_) => _markActiveRead()));
      unawaited(stories.refresh());
      final active = activeConversationId;
      if (active != null) {
        unawaited(_syncAfter(active).then((_) => _syncChanges(active)).catchError((_) {}));
      }
    }
    notifyListeners();
  }

  void _onEvent(Map<String, dynamic> ev) {
    switch (ev['type']) {
      case 'message':
        _onMessage(ChatMessage.fromJson(Map<String, dynamic>.from(ev['message'] as Map)));
      case 'ack':
        _onStored(ChatMessage.fromJson(Map<String, dynamic>.from(ev['message'] as Map)));
      case 'receipt':
        _onReceipt(ev);
      case 'typing':
        _onTyping(ev);
      case 'presence':
        _onPresence(ev);
      case 'update':
        _onUpdate(ChatMessage.fromJson(Map<String, dynamic>.from(ev['message'] as Map)));
      case 'conversation':
        final fresh = ChatConversation.fromJson(Map<String, dynamic>.from(ev['conversation'] as Map));
        _upsertConversation(_newerOf(conversation(fresh.id), fresh), notify: true);
      case 'stories':
        unawaited(stories.refresh());
      case 'removed':
        _markLeft(ev['conversationId'] as String? ?? '');
      case 'error':
        final clientId = ev['clientId'];
        if (clientId is String) {
          // Refusals a retry cannot fix: shown on the message instead.
          const permanent = {
            'BAD_INPUT',
            'TOO_LONG',
            'NOT_FOUND',
            'CLIENT_ID_REUSED',
            'SUSPENDED',
            'BLOCKED',
            'FORBIDDEN',
            'BAD_ATTACHMENT',
          };
          if (permanent.contains(ev['code'])) {
            _markFailed(clientId, ev['message'] as String? ?? 'Not sent.');
          } else {
            _scheduleOutboxRetry();
          }
        }
    }
  }

  void _onStored(ChatMessage m) => _onMessage(m);

  void _onUpdate(ChatMessage m) {
    _applyChanges(m.conversationId, [m]);
    // Only when this chat's messages are held: otherwise the cached copy has
    // not had the change, and opening the chat must still fetch it.
    if (_messages[m.conversationId] != null) _advanceRev(m.conversationId, m.rev);
    notifyListeners();
  }

  void _onMessage(ChatMessage m) {
    final convId = m.conversationId;
    final stored = _messages[convId];
    final highest = (stored == null || stored.isEmpty) ? null : stored.last.seq;
    if (stored != null) {
      _mergeStored(convId, [m]);
      _advanceRev(convId, m.rev);
    } else if (m.senderId == _myId) {
      // History not loaded yet: opening the chat fetches it. Holding only this
      // message would make that sync start above it and skip older ones.
      _forgetSent({m.clientId}, [m]);
    }
    // A gap means events were missed (reconnect race): fetch what is missing.
    if (highest != null && m.seq != null && m.seq! > highest + 1) {
      unawaited(_syncAfter(convId, from: highest).catchError((_) {}));
    }

    final c = conversation(convId);
    if (c == null) {
      unawaited(refreshConversations());
      return;
    }
    final mine = m.senderId == _myId;
    final seq = m.seq ?? c.lastSeq;
    final newer = seq > c.lastSeq;
    final active = activeConversationId == convId && _foreground;
    var updated = c;
    if (newer) {
      updated = c.copyWith(
        lastSeq: seq,
        lastMessage: LastMessage(
          seq: seq,
          senderId: m.senderId,
          preview: previewFor(m, conversation: c, myId: _myId),
          at: m.createdAt,
          type: m.type,
          system: m.system,
        ),
        lastActivityAt: m.createdAt,
        // Sending marks the chat read up to your message, as the server does.
        unread: mine || active ? 0 : c.unread + 1,
        readSeq: mine || active ? seq : c.readSeq,
        // A new message brings an archived chat back (the server does the same).
        archived: false,
      );
    }
    _upsertConversation(updated);
    if (!mine && newer) {
      _typingUntil.remove('$convId ${m.senderId}');
      _sendReceipt(convId, active ? 'read' : 'delivered', seq);
    }
    notifyListeners();
  }

  void _onReceipt(Map<String, dynamic> ev) {
    final c = conversation(ev['conversationId'] as String? ?? '');
    if (c == null) return;
    final delivered = (ev['deliveredSeq'] as num?)?.toInt() ?? 0;
    final read = (ev['readSeq'] as num?)?.toInt() ?? 0;
    if (ev['userId'] == _myId) {
      // Read on another of my devices.
      if (read > c.readSeq) {
        _upsertConversation(c.copyWith(readSeq: read, unread: (c.lastSeq - read).clamp(0, 1 << 30)));
      }
    } else if (c.isGroup) {
      // Track each member; the ticks show the lowest of everyone else's.
      final members = [
        for (final m in c.members)
          m.user.id == ev['userId']
              ? m.copyWith(
                  deliveredSeq: delivered > m.deliveredSeq ? delivered : null,
                  readSeq: read > m.readSeq ? read : null,
                )
              : m,
      ];
      final others = members.where((m) => m.user.id != _myId).toList();
      int lowest(int Function(ChatMember) f) => others.isEmpty ? 0 : others.map(f).reduce((a, b) => a < b ? a : b);
      final d = lowest((m) => m.deliveredSeq);
      final r = lowest((m) => m.readSeq);
      _upsertConversation(c.copyWith(
        members: members,
        peerDeliveredSeq: d > c.peerDeliveredSeq ? d : null,
        peerReadSeq: r > c.peerReadSeq ? r : null,
      ));
    } else {
      _upsertConversation(c.copyWith(
        peerDeliveredSeq: delivered > c.peerDeliveredSeq ? delivered : null,
        peerReadSeq: read > c.peerReadSeq ? read : null,
      ));
    }
    notifyListeners();
  }

  void _onTyping(Map<String, dynamic> ev) {
    final convId = ev['conversationId'] as String?;
    if (convId == null || ev['userId'] == _myId) return;
    final key = '$convId ${ev['userId']}';
    if (ev['typing'] == true) {
      final ttl = (ev['ttlMs'] as num?)?.toInt() ?? 6000;
      _typingUntil[key] = DateTime.now().add(Duration(milliseconds: ttl));
    } else {
      _typingUntil.remove(key);
    }
    _scheduleTypingExpiry();
    notifyListeners();
  }

  void _scheduleTypingExpiry() {
    _typingTimer?.cancel();
    final now = DateTime.now();
    _typingUntil.removeWhere((_, until) => !until.isAfter(now));
    if (_typingUntil.isEmpty) return;
    final next = _typingUntil.values.reduce((a, b) => a.isBefore(b) ? a : b);
    _typingTimer = Timer(next.difference(now) + const Duration(milliseconds: 50), () {
      _scheduleTypingExpiry();
      notifyListeners();
    });
  }

  void _onPresence(Map<String, dynamic> ev) {
    final userId = ev['userId'];
    final online = ev['online'] == true;
    final lastSeen = ev['lastSeenAt'] is String ? DateTime.tryParse(ev['lastSeenAt'] as String)?.toLocal() : null;
    var changed = false;
    if (!online) _typingUntil.removeWhere((k, _) => k.endsWith(' $userId'));
    _conversations = [
      for (final c in _conversations)
        if (c.isGroup && c.member(userId as String?) != null)
          (() {
            changed = true;
            return c.copyWith(members: [
              for (final m in c.members)
                m.user.id == userId ? m.copyWith(user: m.user.withPresence(online: online, lastSeenAt: lastSeen)) : m,
            ]);
          })()
        else if (c.peer?.id == userId)
          (() {
            changed = true;
            if (!online) _typingUntil.remove('${c.id} $userId');
            return c.copyWith(peer: c.peer!.withPresence(online: online, lastSeenAt: lastSeen));
          })()
        else
          c,
    ];
    if (changed) notifyListeners();
  }

  void _upsertConversation(ChatConversation c, {bool notify = false}) {
    final i = _conversations.indexWhere((x) => x.id == c.id);
    final list = List.of(_conversations);
    if (i >= 0) {
      list[i] = c;
    } else {
      list.add(c);
    }
    _conversations = _sorted(list);
    _cache.saveConversations(_conversations);
    if (notify) notifyListeners();
  }

  /// [fresh] from the server, unless [local] has already seen later messages
  /// or receipts; receipt seqs only ever move forward.
  static ChatConversation _newerOf(ChatConversation? local, ChatConversation fresh) {
    if (local == null) return fresh;
    final base = local.lastSeq > fresh.lastSeq ? local.withSettingsOf(fresh) : fresh;
    return base.copyWith(
      readSeq: local.readSeq > base.readSeq ? local.readSeq : null,
      unread: local.readSeq > base.readSeq ? (base.lastSeq - local.readSeq).clamp(0, 1 << 30) : null,
      peerDeliveredSeq: local.peerDeliveredSeq > base.peerDeliveredSeq ? local.peerDeliveredSeq : null,
      peerReadSeq: local.peerReadSeq > base.peerReadSeq ? local.peerReadSeq : null,
    );
  }

  /// Pinned chats first (most recently pinned on top), then newest activity.
  static List<ChatConversation> _sorted(List<ChatConversation> list) {
    final epoch = DateTime.fromMillisecondsSinceEpoch(0);
    return list
      ..sort((a, b) {
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        if (a.pinned) return b.pinnedAt!.compareTo(a.pinnedAt!);
        return (b.lastActivityAt ?? epoch).compareTo(a.lastActivityAt ?? epoch);
      });
  }

  static String _describe(Object e) {
    if (e is MessagingApiException) return e.message;
    return 'Could not reach Messages. Check your connection.';
  }

  @override
  void dispose() {
    _socket.status.removeListener(_onSocketStatus);
    _typingTimer?.cancel();
    _outboxRetry?.cancel();
    unawaited(stop());
    super.dispose();
  }
}
