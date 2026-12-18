import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/messaging_api.dart';
import '../data/messaging_cache.dart';
import '../data/messaging_models.dart';
import '../data/story_models.dart';

/// Stories this user can see, and their own. The list lives in memory only;
/// downloaded photos and videos are deleted from the phone once their story
/// is gone.
class StoriesController extends ChangeNotifier {
  StoriesController({required MessagingApi api, required MessagingCache cache, required void Function(ChatMessage) onReplied})
      : _api = api,
        _cache = cache,
        _onReplied = onReplied;

  final MessagingApi _api;
  final MessagingCache _cache;

  /// Puts a reply that the server stored into its chat.
  final void Function(ChatMessage) _onReplied;

  StoryFeed _feed = const StoryFeed();
  bool _loaded = false;
  int _refreshToken = 0;
  Timer? _expiry;
  final Map<String, Future<File>> _downloads = {};

  // Seen on this phone, so a list that was already on its way cannot bring
  // the unseen ring back.
  final Set<String> _seen = {};

  /// False until the server has answered once. A server without stories never
  /// does, and the app then shows none.
  bool get loaded => _loaded;

  List<Story> get own => [for (final s in _feed.own) if (s.isLive()) s];

  List<PersonStories> get people => [
        for (final p in _feed.people)
          if (p.stories.any((s) => s.isLive())) PersonStories(user: p.user, stories: [for (final s in p.stories) if (s.isLive()) s]),
      ];

  Future<void> refresh() async {
    final token = ++_refreshToken;
    final StoryFeed fresh;
    try {
      fresh = await _api.stories();
    } catch (_) {
      // Offline: what is already here stays until it expires.
      if (token == _refreshToken) unawaited(_cache.pruneStories(null));
      return;
    }
    if (token != _refreshToken) return; // A newer refresh, or sign-out.
    _feed = StoryFeed(
      own: fresh.own,
      people: [
        for (final p in fresh.people)
          PersonStories(user: p.user, stories: [for (final s in p.stories) _seen.contains(s.id) ? s.asViewed() : s]),
      ],
    );
    _loaded = true;
    _scheduleExpiry();
    notifyListeners();
    unawaited(_cache.pruneStories(_liveIds()));
  }

  Set<String> _liveIds() => {
        for (final s in own) s.id,
        for (final p in people)
          for (final s in p.stories) s.id,
      };

  /// Redraws when the next story runs out, so it leaves an open screen on time.
  void _scheduleExpiry() {
    _expiry?.cancel();
    final ends = [
      for (final s in own) s.expiresAt,
      for (final p in people)
        for (final s in p.stories) s.expiresAt,
    ]..sort();
    if (ends.isEmpty) return;
    _expiry = Timer(ends.first.difference(DateTime.now()) + const Duration(seconds: 1), () {
      notifyListeners();
      unawaited(_cache.pruneStories(_liveIds()));
      _scheduleExpiry();
    });
  }

  /// Sign-out or account switch.
  void clear() {
    _refreshToken++;
    _expiry?.cancel();
    _feed = const StoryFeed();
    _loaded = false;
    _seen.clear();
    _downloads.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  void markViewed(Story story) {
    if (story.viewed || !_seen.add(story.id)) return;
    _feed = StoryFeed(
      own: _feed.own,
      people: [
        for (final p in _feed.people)
          PersonStories(user: p.user, stories: [for (final s in p.stories) s.id == story.id ? s.asViewed() : s]),
      ],
    );
    notifyListeners();
    // Offline: the author is not told, and the story counts as unseen again
    // after a restart.
    unawaited(_api.viewStory(story.id).catchError((Object _) {}));
  }

  /// The story's photo or video on this phone, downloading it when needed.
  Future<File> fileFor(Story story) => _downloads[story.id] ??= _fetch(story).whenComplete(() {
        // A block, not =>: remove() returns this same future, and returning it
        // would make the download wait for itself.
        _downloads.remove(story.id);
      });

  Future<File> _fetch(Story story) async {
    final f = story.file!;
    final dest = await _cache.storyFile(story.id, mime: f.mime);
    if (await dest.exists()) return dest;
    try {
      await _api.download(f.url, dest);
    } on MessagingApiException catch (e) {
      if (e.status != 403) rethrow;
      // The link ran out: the list has a new one while the story is live.
      await refresh();
      final fresh = find(story.id)?.file;
      if (fresh == null) rethrow;
      await _api.download(fresh.url, dest);
    }
    return dest;
  }

  /// The live story with this id, or null when it is gone or not for this user.
  Story? find(String id) {
    for (final s in own) {
      if (s.id == id) return s;
    }
    return personOf(id)?.stories.firstWhere((s) => s.id == id);
  }

  PersonStories? personOf(String storyId) {
    for (final p in people) {
      if (p.stories.any((s) => s.id == storyId)) return p;
    }
    return null;
  }

  Future<void> postText(String clientId, String text, String color) async {
    await _api.postTextStory(clientId: clientId, text: text, color: color);
    await refresh();
  }

  Future<void> postFile(String clientId, File file, {required bool video, String caption = '', void Function(double)? onProgress}) async {
    await _api.postStoryFile(file, clientId: clientId, video: video, caption: caption, onProgress: onProgress);
    await refresh();
  }

  Future<void> delete(Story story) async {
    await _api.deleteStory(story.id);
    _feed = StoryFeed(own: [for (final s in _feed.own) if (s.id != story.id) s], people: _feed.people);
    notifyListeners();
    unawaited(refresh());
  }

  /// Sends a text reply, or a reaction when [emoji] is given, to the author.
  Future<void> reply(Story story, {required String clientId, String? text, String? emoji}) async =>
      _onReplied(await _api.replyToStory(story.id, clientId: clientId, text: text, emoji: emoji));

  /// Who saw this user's [story]. Corrects its count too, so the two agree.
  Future<StoryViewers> viewers(Story story) async {
    final result = await _api.storyViewers(story.id);
    final count = result.viewers.length;
    _feed = StoryFeed(own: [for (final s in _feed.own) s.id == story.id ? s.withViewCount(count) : s], people: _feed.people);
    notifyListeners();
    return result;
  }

  Future<StoryAudience> audience() => _api.storyAudience();

  Future<StoryAudience> setAudience(String mode, Set<String> userIds) => _api.setStoryAudience(mode, userIds);
}
