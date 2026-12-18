/// Data types for Stories. Field names match the backend's
/// `/api/messaging/stories` JSON.
library;

import 'messaging_models.dart';

DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;
int? _intOrNull(Object? v) => v is num ? v.toInt() : null;
List<Map<String, dynamic>> _maps(Object? v) =>
    v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];

/// The longest text or caption, in characters.
const maxStoryText = 700;
const maxStoryVideo = Duration(seconds: 30);
const maxStoryVideoBytes = 20 * 1024 * 1024;
const maxActiveStories = 10;

class StoryFile {
  const StoryFile({required this.mime, required this.size, required this.url, this.durationMs});

  final String mime;
  final int size;

  /// A signed path that works for an hour, and only while the story is live.
  final String url;
  final int? durationMs;

  factory StoryFile.fromJson(Map<String, dynamic> j) => StoryFile(
        mime: j['mime'] as String? ?? '',
        size: _intOrNull(j['size']) ?? 0,
        url: j['url'] as String? ?? '',
        durationMs: _intOrNull(j['durationMs']),
      );
}

class Story {
  const Story({
    required this.id,
    required this.type,
    required this.createdAt,
    required this.expiresAt,
    this.text = '',
    this.color = 'purple',
    this.file,
    this.viewed = false,
    this.viewCount = 0,
  });

  final String id;

  /// text, image or video.
  final String type;

  /// The text, or the caption of a photo or video.
  final String text;

  /// Background of a text story (see storyColors).
  final String color;
  final StoryFile? file;
  final DateTime createdAt;
  final DateTime expiresAt;

  /// Other people's stories: whether this user has seen it.
  final bool viewed;

  /// This user's own stories: how many people saw it, as far as they share that.
  final int viewCount;

  bool isLive([DateTime? now]) => expiresAt.isAfter(now ?? DateTime.now());

  Story asViewed() => _copy(viewed: true);

  Story withViewCount(int count) => _copy(viewCount: count);

  Story _copy({bool? viewed, int? viewCount}) => Story(
        id: id,
        type: type,
        text: text,
        color: color,
        file: file,
        createdAt: createdAt,
        expiresAt: expiresAt,
        viewed: viewed ?? this.viewed,
        viewCount: viewCount ?? this.viewCount,
      );

  factory Story.fromJson(Map<String, dynamic> j) => Story(
        id: j['id'] as String,
        type: j['type'] as String? ?? 'text',
        text: j['text'] as String? ?? '',
        color: j['color'] as String? ?? 'purple',
        file: j['file'] is Map ? StoryFile.fromJson(Map<String, dynamic>.from(j['file'] as Map)) : null,
        createdAt: _date(j['createdAt']) ?? DateTime.now(),
        // Without a readable end the story counts as over, never as endless.
        expiresAt: _date(j['expiresAt']) ?? DateTime.fromMillisecondsSinceEpoch(0),
        viewed: j['viewed'] == true,
        viewCount: _intOrNull(j['viewCount']) ?? 0,
      );
}

/// One person's live stories, oldest first.
class PersonStories {
  const PersonStories({required this.user, required this.stories});

  final ChatUser user;
  final List<Story> stories;

  bool get hasUnseen => stories.any((s) => !s.viewed);

  /// Where watching starts: the first unseen one, or the first.
  int get startIndex {
    final i = stories.indexWhere((s) => !s.viewed);
    return i < 0 ? 0 : i;
  }

  factory PersonStories.fromJson(Map<String, dynamic> j) => PersonStories(
        user: ChatUser.fromJson(Map<String, dynamic>.from(j['user'] as Map)),
        stories: _maps(j['stories']).map(Story.fromJson).toList(),
      );
}

class StoryFeed {
  const StoryFeed({this.own = const [], this.people = const []});

  final List<Story> own;
  final List<PersonStories> people;

  factory StoryFeed.fromJson(Map<String, dynamic> j) => StoryFeed(
        own: _maps(j['own']).map(Story.fromJson).toList(),
        people: _maps(j['people']).map(PersonStories.fromJson).where((p) => p.stories.isNotEmpty).toList(),
      );
}

/// Who saw one of this user's stories.
class StoryViewers {
  const StoryViewers({required this.readReceipts, required this.viewers});

  /// False: this user turned read receipts off, so nobody is listed.
  final bool readReceipts;
  final List<({ChatUser user, DateTime? at})> viewers;

  factory StoryViewers.fromJson(Map<String, dynamic> j) => StoryViewers(
        readReceipts: j['readReceipts'] != false,
        viewers: [
          for (final v in _maps(j['viewers']))
            if (v['user'] is Map) (user: ChatUser.fromJson(Map<String, dynamic>.from(v['user'] as Map)), at: _date(v['at'])),
        ],
      );
}

/// Who sees the stories this user posts next.
class StoryAudience {
  const StoryAudience({this.mode = 'chats', this.except = const {}, this.only = const {}, this.people = const []});

  /// chats (everyone they chat with), except or only.
  final String mode;
  final Set<String> except;
  final Set<String> only;

  /// Everyone who could be chosen.
  final List<ChatUser> people;

  factory StoryAudience.fromJson(Map<String, dynamic> j) {
    Set<String> ids(Object? v) => v is List ? v.whereType<String>().toSet() : {};
    return StoryAudience(
      mode: j['mode'] as String? ?? 'chats',
      except: ids(j['except']),
      only: ids(j['only']),
      people: _maps(j['people']).map(ChatUser.fromJson).toList(),
    );
  }

  String get label {
    String n(int count) => count == 1 ? '1 person' : '$count people';
    // Only people who can still be chosen count.
    int known(Set<String> ids) => people.where((p) => ids.contains(p.id)).length;
    return switch (mode) {
      'except' => 'People I chat with, except ${n(known(except))}',
      'only' => 'Only ${n(known(only))}',
      _ => 'People I chat with',
    };
  }
}
