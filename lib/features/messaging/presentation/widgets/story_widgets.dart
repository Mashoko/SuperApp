import 'package:flutter/material.dart';

import '../../../../core/app_colors.dart';
import '../../data/story_models.dart';
import '../messaging_controller.dart';
import 'messaging_widgets.dart';

/// Backgrounds of text stories, by the server's names. All flat, and dark
/// enough for white text (at least 5:1).
const storyColors = {
  'purple': (color: Color(0xFF5B2A9D), label: 'Purple'),
  'teal': (color: Color(0xFF00695C), label: 'Teal'),
  'blue': (color: Color(0xFF1F4E9E), label: 'Blue'),
  'green': (color: Color(0xFF2E6B34), label: 'Green'),
  'red': (color: Color(0xFFA3262A), label: 'Red'),
  'slate': (color: Color(0xFF37474F), label: 'Grey'),
};

Color storyColor(String name) => (storyColors[name] ?? storyColors['purple']!).color;

/// Shorter text shows larger.
double storyTextSize(String text) => switch (text.length) {
      < 80 => 30,
      < 200 => 24,
      < 400 => 20,
      _ => 17,
    };

/// "Just now", "12 min ago", "5 h ago": a story is never older than a day.
String storyAge(DateTime at, {DateTime? now}) {
  final d = (now ?? DateTime.now()).difference(at);
  if (d.inMinutes < 1) return 'Just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  return '${d.inHours} h ago';
}

/// The stories row above the chats: add one, your own, then other people.
class StoriesRow extends StatelessWidget {
  const StoriesRow({super.key, required this.controller, required this.onAdd, required this.onOpenOwn, required this.onOpen});

  final MessagingController controller;
  final VoidCallback onAdd;
  final VoidCallback onOpenOwn;
  final void Function(List<PersonStories> people, int index) onOpen;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller.stories,
      builder: (context, _) {
        final stories = controller.stories;
        if (!stories.loaded) return const SizedBox.shrink();
        final c = context.colors;
        final own = stories.own;
        final people = stories.people;
        // Room for the name to grow with the phone's text size.
        final height = 78 + MediaQuery.textScalerOf(context).scale(18);
        return Container(
          height: height,
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border, width: 0.5))),
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            children: [
              _StoryTile(
                label: 'Add story',
                semantics: 'Add a story',
                ring: null,
                onTap: onAdd,
                child: Container(
                  decoration: BoxDecoration(shape: BoxShape.circle, color: c.surface, border: Border.all(color: c.border)),
                  child: Icon(Icons.add, color: c.brand, size: 26),
                ),
              ),
              if (own.isNotEmpty)
                _StoryTile(
                  label: 'Your story',
                  semantics: 'Your story, ${own.length == 1 ? '1 post' : '${own.length} posts'}',
                  ring: c.border,
                  onTap: onOpenOwn,
                  child: _Cover(story: own.last),
                ),
              for (final (i, p) in people.indexed)
                _StoryTile(
                  label: p.user.name.split(' ').first,
                  semantics: p.hasUnseen ? '${p.user.name}, new story' : '${p.user.name}, story seen',
                  ring: p.hasUnseen ? c.brand : c.border,
                  bold: p.hasUnseen,
                  onTap: () => onOpen(people, i),
                  child: ChatAvatar(name: p.user.name, size: 54),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _StoryTile extends StatelessWidget {
  const _StoryTile({
    required this.label,
    required this.semantics,
    required this.ring,
    required this.onTap,
    required this.child,
    this.bold = false,
  });

  final String label;
  final String semantics;
  final Color? ring;
  final bool bold;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      label: semantics,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: 74,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 62,
                height: 62,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: ring == null ? null : Border.all(color: ring!, width: bold ? 2.5 : 1.5),
                ),
                child: SizedBox.expand(child: child),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
                  color: bold ? c.text : c.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A small round picture of one's own latest story.
class _Cover extends StatelessWidget {
  const _Cover({required this.story});

  final Story story;

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(shape: BoxShape.circle, color: storyColor(story.type == 'text' ? story.color : 'slate')),
      child: Icon(
        switch (story.type) {
          'image' => Icons.photo_outlined,
          'video' => Icons.videocam_outlined,
          _ => Icons.notes_rounded,
        },
        color: Colors.white,
        size: 24,
      ),
    );
  }
}
