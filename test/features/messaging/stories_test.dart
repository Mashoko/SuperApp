import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_api.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_cache.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_models.dart';
import 'package:mvvm_sip_demo/features/messaging/data/messaging_socket.dart';
import 'package:mvvm_sip_demo/features/messaging/data/story_models.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/messaging_controller.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/views/chats_view.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/views/story_audience_view.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/views/story_compose_view.dart';
import 'package:mvvm_sip_demo/features/messaging/presentation/views/story_viewer.dart';

const me = 'aaaaaaaaaaaaaaaaaaaaaaaa';
const tendai = ChatUser(id: 'bbbbbbbbbbbbbbbbbbbbbbbb', phone: '+263770000002', displayName: 'Tendai Moyo');
const rudo = ChatUser(id: 'dddddddddddddddddddddddd', phone: '+263770000003', displayName: 'Rudo');
const convId = 'cccccccccccccccccccccccc';

String token() {
  String part(Object o) => base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${part({'alg': 'HS256'})}.${part({'sub': me})}.sig';
}

Story story(String id, {String type = 'text', String? text, bool viewed = false, Duration left = const Duration(hours: 20), int views = 0}) =>
    Story(
      id: id,
      type: type,
      text: text ?? 'Story $id',
      file: type == 'text' ? null : const StoryFile(mime: 'image/jpeg', size: 3, url: '/old'),
      createdAt: DateTime.now().subtract(const Duration(hours: 4)),
      expiresAt: DateTime.now().add(left),
      viewed: viewed,
      viewCount: views,
    );

ChatConversation conv() => ChatConversation(
      id: convId,
      peer: tendai,
      lastSeq: 1,
      lastMessage: LastMessage(seq: 1, senderId: tendai.id, preview: 'Hi', at: DateTime(2026, 12, 17)),
      unread: 0,
      readSeq: 1,
      peerDeliveredSeq: 0,
      peerReadSeq: 0,
      lastActivityAt: DateTime(2026, 12, 17),
    );

class FakeSocket implements MessagingSocket {
  @override
  final status = ValueNotifier<SocketStatus>(SocketStatus.offline);
  final controller = StreamController<Map<String, dynamic>>.broadcast();
  @override
  Stream<Map<String, dynamic>> get events => controller.stream;
  @override
  bool get isOnline => false;
  @override
  bool send(Map<String, dynamic> event) => false;
  @override
  void start() {}
  @override
  void stop() {}
  @override
  void reconnectNow() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeApi implements MessagingApi {
  StoryFeed feed = const StoryFeed();
  Object? feedError;
  Completer<void>? feedGate;
  int feedCalls = 0;
  final viewed = <String>[];
  final posts = <(String id, String text, String color)>[];
  final replies = <({String story, String clientId, String? text, String? emoji})>[];
  final reports = <(String, String)>[];
  final blocks = <String>[];
  final deleted = <String>[];
  Object? postError;
  Object? replyError;
  Object? downloadError;
  final downloads = <String>[];
  StoryAudience audience = const StoryAudience(people: [tendai, rudo]);
  (String, Set<String>)? savedAudience;
  StoryViewers viewers = const StoryViewers(readReceipts: true, viewers: []);

  @override
  Future<List<ChatConversation>> conversations() async => [conv()];

  @override
  Future<StoryFeed> stories() async {
    feedCalls++;
    final answer = feed;
    if (feedGate != null) await feedGate!.future;
    if (feedError != null) throw feedError!;
    return answer;
  }

  @override
  Future<void> viewStory(String id) async => viewed.add(id);

  @override
  Future<void> postTextStory({required String clientId, required String text, required String color}) async {
    posts.add((clientId, text, color));
    if (postError != null) throw postError!;
  }

  @override
  Future<void> deleteStory(String id) async => deleted.add(id);

  @override
  Future<StoryViewers> storyViewers(String id) async => viewers;

  @override
  Future<StoryAudience> storyAudience() async => audience;

  @override
  Future<StoryAudience> setStoryAudience(String mode, Set<String> userIds) async {
    savedAudience = (mode, {...userIds});
    return StoryAudience(mode: mode, except: userIds, only: userIds, people: audience.people);
  }

  @override
  Future<ChatMessage> replyToStory(String id, {required String clientId, String? text, String? emoji}) async {
    replies.add((story: id, clientId: clientId, text: text, emoji: emoji));
    if (replyError != null) throw replyError!;
    return ChatMessage(
      id: 'm2',
      conversationId: convId,
      seq: 2,
      senderId: me,
      clientId: clientId,
      text: emoji ?? text!,
      createdAt: DateTime.now(),
      story: StoryReply(id: id, type: 'text', reaction: emoji != null),
    );
  }

  @override
  Future<void> reportStory(String id, {required String reason, String? note}) async => reports.add((id, reason));

  @override
  Future<ChatPrivacy> setBlocked(String userId, bool blocked) async {
    blocks.add(userId);
    return const ChatPrivacy(blocked: [tendai]);
  }

  @override
  Future<void> download(String path, File dest, {void Function(double progress)? onProgress}) async {
    downloads.add(path);
    if (downloadError != null && path == '/old') throw downloadError!;
    await dest.writeAsString('jpg');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late FakeApi api;
  late FakeSocket socket;
  late MessagingController ctrl;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('stories-test-');
    api = FakeApi();
    socket = FakeSocket();
    ctrl = MessagingController(
        api: api, socket: socket, cache: MessagingCache(root: () async => tmp), token: () async => token());
  });

  tearDown(() async {
    await ctrl.stop();
    await tmp.delete(recursive: true);
  });

  Directory storyDir() => Directory('${tmp.path}/messaging/$me/stories');

  group('controller', () {
    test('loads stories on start and again when the server says they changed', () async {
      api.feed = StoryFeed(own: [story('o1')], people: [PersonStories(user: tendai, stories: [story('t1')])]);
      await ctrl.start();
      await settle();
      expect(ctrl.stories.own.single.id, 'o1');
      expect(ctrl.stories.people.single.user.name, 'Tendai Moyo');
      api.feed = const StoryFeed();
      socket.controller.add({'type': 'stories'});
      await settle();
      expect(ctrl.stories.own, isEmpty);
      expect(ctrl.stories.people, isEmpty);
    });

    test('a server without stories leaves the feature hidden', () async {
      api.feedError = MessagingApiException(404, 'Not found');
      await ctrl.start();
      await settle();
      expect(ctrl.stories.loaded, isFalse);
    });

    test('expired stories are never offered, even offline', () async {
      api.feed = StoryFeed(
        own: [story('gone', left: const Duration(seconds: -1))],
        people: [
          PersonStories(user: tendai, stories: [story('t1', left: const Duration(milliseconds: 80)), story('t2')]),
          PersonStories(user: rudo, stories: [story('r1', left: const Duration(milliseconds: 80))]),
        ],
      );
      await ctrl.start();
      await settle();
      expect(ctrl.stories.own, isEmpty);
      api.feedError = const SocketException('offline');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await ctrl.stories.refresh();
      expect(ctrl.stories.people.single.stories.single.id, 't2');
      expect(ctrl.stories.find('r1'), isNull);
    });

    test('a list already on its way does not bring back the unseen ring', () async {
      api.feed = StoryFeed(people: [PersonStories(user: tendai, stories: [story('t1')])]);
      await ctrl.start();
      await settle();
      api.feedGate = Completer();
      final late = ctrl.stories.refresh();
      ctrl.stories.markViewed(ctrl.stories.find('t1')!);
      ctrl.stories.markViewed(ctrl.stories.find('t1')!);
      api.feedGate!.complete();
      await late;
      expect(ctrl.stories.people.single.hasUnseen, isFalse);
      expect(api.viewed, ['t1']);
    });

    test('a file is downloaded once, an expired link is renewed, and the file goes with its story', () async {
      api.feed = StoryFeed(people: [PersonStories(user: tendai, stories: [story('a1', type: 'image')])]);
      await ctrl.start();
      await settle();
      final s = ctrl.stories.find('a1')!;
      api.downloadError = MessagingApiException(403, 'expired');
      api.feed = StoryFeed(people: [
        PersonStories(user: tendai, stories: [
          Story(
              id: 'a1',
              type: 'image',
              file: const StoryFile(mime: 'image/jpeg', size: 3, url: '/new'),
              createdAt: s.createdAt,
              expiresAt: s.expiresAt),
        ]),
      ]);
      final files = await Future.wait([ctrl.stories.fileFor(s), ctrl.stories.fileFor(s)]);
      expect(api.downloads, ['/old', '/new']);
      expect(files[0].path, files[1].path);
      await ctrl.stories.fileFor(s);
      expect(api.downloads, hasLength(2));
      expect(files[0].existsSync(), isTrue);

      api.feed = const StoryFeed();
      await ctrl.stories.refresh();
      await settle();
      expect(storyDir().listSync(), isEmpty);
    });

    test('offline, story files older than a day are deleted', () async {
      await ctrl.start();
      await settle();
      storyDir().createSync(recursive: true);
      final old = File('${storyDir().path}/old.jpg')..writeAsStringSync('x');
      old.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 25)));
      final recent = File('${storyDir().path}/recent.jpg')..writeAsStringSync('x');
      api.feedError = const SocketException('offline');
      await ctrl.stories.refresh();
      await settle();
      expect(old.existsSync(), isFalse);
      expect(recent.existsSync(), isTrue);
    });

    test('signing out forgets stories and ignores an answer still on its way', () async {
      api.feed = StoryFeed(own: [story('o1')]);
      await ctrl.start();
      await settle();
      api.feedGate = Completer();
      unawaited(ctrl.stories.refresh());
      await ctrl.stop();
      api.feedGate!.complete();
      await settle();
      expect(ctrl.stories.own, isEmpty);
      expect(ctrl.stories.loaded, isFalse);
    });

    test('a reply lands in the chat, marked as a story reply', () async {
      api.feed = StoryFeed(people: [PersonStories(user: tendai, stories: [story('t1')])]);
      await ctrl.start();
      await settle();
      await ctrl.stories.reply(ctrl.stories.find('t1')!, clientId: 'c1', emoji: '❤️');
      final last = ctrl.conversation(convId)!.lastMessage!;
      expect(last.preview, 'Reacted ❤️ to a story');
    });
  });

  test('a story reply survives the cache; a reaction cannot be edited', () async {
    await ctrl.start();
    await settle();
    ChatMessage m(bool reaction) => ChatMessage.fromJson(ChatMessage(
          id: 'x',
          conversationId: convId,
          seq: 2,
          senderId: me,
          clientId: 'c',
          text: 'hi',
          createdAt: DateTime.now(),
          story: StoryReply(id: 's', type: 'image', reaction: reaction),
        ).toJson());
    expect(m(true).story!.type, 'image');
    expect(ctrl.canEdit(m(true)), isFalse);
    expect(ctrl.canEdit(m(false)), isTrue);
  });

  test('a photo story is sent as a form with its id and caption', () async {
    // flutter_test answers every HttpClient with 400; this one is real.
    await HttpOverrides.runZoned(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      late String body;
      late Uri uri;
      server.listen((r) async {
        uri = r.uri;
        body = utf8.decode(await r.expand((b) => b).toList());
        r.response.statusCode = 201;
        r.response.write('{"story":{}}');
        await r.response.close();
      });
      final real = MessagingApi(
          client: MockClient((_) async => http.Response('', 500)), baseUrl: 'http://127.0.0.1:${server.port}');
      final f = File('${tmp.path}/a.jpg')..writeAsStringSync('FILEBYTES');
      await real.postStoryFile(f, clientId: 'client-1', video: false, caption: ' Café "sale"\r\nnow ');
      await server.close(force: true);
      expect(uri.toString(), '/api/messaging/stories/media?kind=image');
      expect(body, contains('name="clientId"\r\n\r\nclient-1\r\n'));
      expect(body, contains('name="text"\r\n\r\nCafé "sale"\r\nnow\r\n'));
      expect(body, contains('FILEBYTES'));
    }, createHttpClient: (c) => _RealHttp().createHttpClient(c));
  });

  group('screens', () {
    Future<void> pump(WidgetTester tester, Widget home, {double textScale = 1}) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await ctrl.start();
        await settle();
      });
      await tester.pumpWidget(MaterialApp(
        home: home,
        builder: (context, child) =>
            MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)), child: child!),
      ));
      await tester.pump();
    }

    Future<void> frames(WidgetTester tester, [int n = 10]) async {
      for (var i = 0; i < n; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    StoryViewer viewer({bool own = false}) => StoryViewer(
          controller: ctrl,
          groups: own
              ? [(person: null, stories: api.feed.own)]
              : [for (final p in api.feed.people) (person: p, stories: p.stories)],
        );

    testWidgets('the row shows Add, your story and people, and hides while searching', (tester) async {
      api.feed = StoryFeed(
        own: [story('o1')],
        people: [
          PersonStories(user: tendai, stories: [story('t1')]),
          PersonStories(user: rudo, stories: [story('r1', viewed: true)]),
        ],
      );
      final handle = tester.ensureSemantics();
      await pump(tester, ChatsView(controller: ctrl), textScale: 2);
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('Add a story'), findsOneWidget);
      expect(find.bySemanticsLabel('Your story, 1 post'), findsOneWidget);
      expect(find.bySemanticsLabel('Tendai Moyo, new story'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'x');
      await tester.pump();
      expect(find.text('Add story'), findsNothing);
      handle.dispose();
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('no row when the server has no stories', (tester) async {
      api.feedError = MessagingApiException(404, 'Not found');
      await pump(tester, ChatsView(controller: ctrl));
      expect(find.text('Add story'), findsNothing);
    });

    testWidgets('the viewer moves on by itself, marks each story seen, and closes at the end', (tester) async {
      api.feed = StoryFeed(people: [
        PersonStories(user: tendai, stories: [story('t1', viewed: true), story('t2'), story('t3')]),
        PersonStories(user: rudo, stories: [story('r1')]),
      ]);
      await pump(tester, Builder(
        builder: (context) => TextButton(
            onPressed: () => openStories(context, ctrl, ctrl.stories.people, 0), child: const Text('open')),
      ));
      await tester.tap(find.text('open'));
      await frames(tester);
      expect(find.text('Story t2'), findsOneWidget, reason: 'starts at the first unseen one');
      await frames(tester, 110);
      expect(find.text('Story t3'), findsOneWidget);
      await tester.tapAt(const Offset(300, 350));
      await frames(tester, 3);
      expect(find.text('Story r1'), findsOneWidget);
      await tester.tapAt(const Offset(40, 350));
      await frames(tester, 3);
      expect(find.text('Story t3'), findsOneWidget);
      await tester.tapAt(const Offset(300, 350));
      await frames(tester, 3);
      await tester.tapAt(const Offset(300, 350));
      await frames(tester, 12);
      expect(find.byType(StoryViewer), findsNothing);
      expect(api.viewed, ['t2', 't3', 'r1']);
    });

    testWidgets('holding a finger down or typing pauses the story', (tester) async {
      api.feed = StoryFeed(people: [PersonStories(user: tendai, stories: [story('t1'), story('t2')])]);
      await pump(tester, viewer());
      await frames(tester, 2);
      final g = await tester.startGesture(const Offset(300, 350));
      await frames(tester, 200);
      expect(find.text('Story t1'), findsOneWidget);
      await g.up();
      await tester.tap(find.byType(TextField));
      await frames(tester, 200);
      expect(find.text('Story t1'), findsOneWidget);
      // A tap outside closes the keyboard; it does not skip the story.
      await tester.tapAt(const Offset(300, 300));
      await frames(tester, 2);
      expect(find.text('Story t1'), findsOneWidget);
      await frames(tester, 120);
      expect(find.text('Story t2'), findsOneWidget);
    });

    testWidgets('with a screen reader on, stories wait for the person', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      api.feed = StoryFeed(people: [PersonStories(user: tendai, stories: [story('t1'), story('t2')])]);
      await pump(tester, viewer());
      await frames(tester, 300);
      expect(find.text('Story t1'), findsOneWidget);
    });

    testWidgets('a failed reply keeps the text, and trying again reuses its id', (tester) async {
      api.feed = StoryFeed(people: [PersonStories(user: tendai, stories: [story('t1')])]);
      await pump(tester, viewer());
      await frames(tester, 2);
      api.replyError = const SocketException('offline');
      await tester.enterText(find.byType(TextField), 'Still open?');
      await tester.tap(find.byTooltip('Send reply'));
      await frames(tester, 4);
      expect(find.text('Not sent. Check your connection and try again.'), findsOneWidget);
      expect(find.text('Still open?'), findsOneWidget);
      api.replyError = null;
      await tester.tap(find.byTooltip('Send reply'));
      await frames(tester, 20);
      expect(api.replies.map((r) => r.text), ['Still open?', 'Still open?']);
      expect(api.replies[0].clientId, api.replies[1].clientId);
      expect(find.text('Still open?'), findsNothing);
      await tester.tap(find.text('❤️'));
      await frames(tester, 4);
      expect(api.replies.last.emoji, '❤️');
      expect(api.replies.last.clientId, isNot(api.replies[0].clientId));
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('reporting with block closes their stories', (tester) async {
      api.feed = StoryFeed(people: [PersonStories(user: tendai, stories: [story('t1')])]);
      await pump(tester, Builder(
        builder: (context) => TextButton(
            onPressed: () => openStories(context, ctrl, ctrl.stories.people, 0), child: const Text('open')),
      ));
      await tester.tap(find.text('open'));
      await frames(tester);
      await tester.tap(find.byTooltip('Report story'));
      await frames(tester);
      expect(find.text('Staff will see this story and nothing else.'), findsOneWidget);
      await tester.tap(find.text('Scam or fraud'));
      await tester.tap(find.text('Also block Tendai Moyo'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Report'));
      await frames(tester, 30);
      expect(api.reports, [('t1', 'scam')]);
      expect(api.blocks, [tendai.id]);
      expect(find.byType(StoryViewer), findsNothing);
    });

    testWidgets('own stories: who viewed, and delete after asking', (tester) async {
      api.feed = StoryFeed(own: [story('o1', views: 1), story('o2')]);
      api.viewers = StoryViewers(readReceipts: true, viewers: [(user: rudo, at: DateTime.now())]);
      await pump(tester, viewer(own: true));
      await frames(tester, 2);
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.text('1 view'));
      await frames(tester);
      expect(find.text('Rudo'), findsOneWidget);
      await tester.tapAt(const Offset(180, 60));
      await frames(tester);
      await tester.tap(find.byTooltip('Delete story'));
      await frames(tester);
      expect(api.deleted, isEmpty);
      await tester.tap(find.text('Delete'));
      await frames(tester);
      expect(api.deleted, ['o1']);
      expect(find.text('Story o2'), findsOneWidget);
      expect(api.viewed, isEmpty);
      ctrl.stories.clear(); // Stops the expiry timer.
    });

    testWidgets('own stories: opening them fetches the count of views since the last look', (tester) async {
      api.feed = StoryFeed(own: [story('o1')]);
      final opened = viewer(own: true);
      await pump(tester, const SizedBox());
      api.feed = StoryFeed(own: [story('o1', views: 2)]);
      await tester.pumpWidget(MaterialApp(home: opened));
      await frames(tester, 2);
      expect(find.text('2 views'), findsOneWidget);
      ctrl.stories.clear(); // Stops the expiry timer.
    });

    testWidgets('own stories: the viewer list and the count under it agree', (tester) async {
      api.feed = StoryFeed(own: [story('o1')]);
      await pump(tester, viewer(own: true));
      await frames(tester, 2);
      // Someone looked while the story was already open.
      api.viewers = StoryViewers(readReceipts: true, viewers: [(user: rudo, at: DateTime.now())]);
      await tester.tap(find.text('0 views'));
      await frames(tester);
      expect(find.text('Rudo'), findsOneWidget);
      expect(find.text('1 view'), findsOneWidget);
      ctrl.stories.clear(); // Stops the expiry timer.
    });

    testWidgets('with read receipts off the viewer list says why it is empty', (tester) async {
      api.feed = StoryFeed(own: [story('o1')]);
      api.viewers = const StoryViewers(readReceipts: false, viewers: []);
      await pump(tester, viewer(own: true));
      await frames(tester, 2);
      await tester.tap(find.text('0 views'));
      await frames(tester);
      expect(find.textContaining('Your read receipts are off'), findsOneWidget);
      ctrl.stories.clear(); // Stops the expiry timer.
    });

    testWidgets('writing a story: a failure keeps it, and trying again cannot post twice', (tester) async {
      await pump(tester, StoryComposeView.text(controller: ctrl));
      await frames(tester, 2);
      FilledButton post() => tester.widget(find.byType(FilledButton));
      expect(post().onPressed, isNull);
      expect(find.text('People I chat with'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '  Open till 6  ');
      await tester.tap(find.bySemanticsLabel('Teal background'));
      await tester.pump();
      api.postError = MessagingApiException(409, 'You can have up to 10 stories at a time.', 'STORY_LIMIT');
      await tester.tap(find.byType(FilledButton));
      await frames(tester, 3);
      expect(find.text('You can have up to 10 stories at a time.'), findsOneWidget);
      api.postError = null;
      await tester.tap(find.byType(FilledButton));
      await frames(tester, 3);
      expect(api.posts.map((p) => (p.$2, p.$3)), [('Open till 6', 'teal'), ('Open till 6', 'teal')]);
      expect(api.posts[0].$1, api.posts[1].$1);
    });

    testWidgets('a story nobody can see yet says so before posting', (tester) async {
      api.audience = const StoryAudience();
      await pump(tester, StoryComposeView.text(controller: ctrl));
      await frames(tester, 2);
      expect(find.textContaining('Nobody yet'), findsOneWidget);
    });

    testWidgets('choosing who can see needs at least one person, and keeps the two lists apart', (tester) async {
      api.audience = StoryAudience(mode: 'except', except: {tendai.id}, people: const [tendai, rudo]);
      await pump(tester, StoryAudienceView(controller: ctrl));
      await frames(tester, 2);
      FilledButton save() => tester.widget(find.byType(FilledButton));
      expect(save().onPressed, isNotNull);
      await tester.tap(find.text('Only share with'));
      await tester.pump();
      expect(save().onPressed, isNull);
      await tester.tap(find.text('Rudo'));
      await tester.pump();
      await tester.tap(find.text('Save'));
      await frames(tester, 2);
      expect(api.savedAudience!.$1, 'only');
      expect(api.savedAudience!.$2, {rudo.id});
    });

    testWidgets('the viewer and composer fit a small phone with large text', (tester) async {
      api.feed = StoryFeed(people: [PersonStories(user: tendai, stories: [story('t1', text: 'Long words ' * 60)])]);
      await pump(tester, viewer(), textScale: 2);
      await frames(tester, 3);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await pump(tester, StoryComposeView.text(controller: ctrl), textScale: 2);
      await frames(tester, 3);
      expect(tester.takeException(), isNull);
    });
  });
}

class _RealHttp extends HttpOverrides {}
