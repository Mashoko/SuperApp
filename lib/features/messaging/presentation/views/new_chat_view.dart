import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_api.dart';
import '../../data/messaging_models.dart';
import '../messaging_controller.dart';
import '../widgets/messaging_widgets.dart';

/// A person picked for a group: their number and the name to show.
typedef PickedPerson = ({String phone, String name});

/// Pick who to message: phone contacts who use the app, or any number typed in.
/// Pops with the opened [ChatConversation].
///
/// With [pickMany] it picks several people instead (for a new group, or to add
/// to one) and pops with a `List<PickedPerson>`. People whose number is in
/// [excludePhones] are already in the group and are not offered.
class NewChatView extends StatefulWidget {
  const NewChatView({
    super.key,
    required this.controller,
    this.pickMany = false,
    this.title,
    this.doneLabel = 'Next',
    this.excludePhones = const {},
    this.maxPicks = 255,
  });

  final MessagingController controller;
  final bool pickMany;
  final String? title;
  final String doneLabel;
  final Set<String> excludePhones;
  final int maxPicks;

  @override
  State<NewChatView> createState() => _NewChatViewState();
}

enum _ContactsState { loading, ready, denied, unavailable, error }

class _NewChatViewState extends State<NewChatView> {
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  _ContactsState _state = _ContactsState.loading;
  List<({ChatUser user, String name})> _onApp = [];
  bool _opening = false;
  String? _error;
  final List<PickedPerson> _picked = [];

  bool get _isMobile {
    try {
      return Platform.isAndroid || Platform.isIOS;
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    _query.addListener(() => setState(() => _error = null));
    _loadContacts();
  }

  @override
  void dispose() {
    _query.dispose();
    _queryFocus.dispose();
    super.dispose();
  }

  static String _digits(String s) => s.replaceAll(RegExp(r'[^\d]'), '');

  Future<void> _loadContacts({bool ask = false}) async {
    if (!_isMobile) {
      setState(() => _state = _ContactsState.unavailable);
      return;
    }
    setState(() => _state = _ContactsState.loading);
    var status = await Permission.contacts.status;
    if (!status.isGranted && ask) status = await Permission.contacts.request();
    if (!status.isGranted) {
      if (mounted) setState(() => _state = _ContactsState.denied);
      return;
    }
    try {
      final contacts = await FlutterContacts.getContacts(withProperties: true);
      // Map each number (by its last 9 digits, which ignores 0 / +263 prefixes)
      // to a contact name, then ask the server which numbers use the app.
      final nameByTail = <String, String>{};
      final phones = <String>[];
      for (final contact in contacts) {
        for (final p in contact.phones) {
          final d = _digits(p.number);
          if (d.length < 9) continue;
          nameByTail[d.substring(d.length - 9)] = contact.displayName;
          // Local numbers (07...) are sent in international form.
          phones.add(d.startsWith('0') ? '+263${d.substring(1)}' : '+$d');
        }
      }
      final users = <ChatUser>[];
      for (var i = 0; i < phones.length; i += 500) {
        final end = i + 500 > phones.length ? phones.length : i + 500;
        users.addAll(await widget.controller.matchContacts(phones.sublist(i, end)));
      }
      final list = [
        for (final u in users) (user: u, name: nameByTail[_tail(u.phone)] ?? u.name),
      ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (!mounted) return;
      setState(() {
        _onApp = list;
        _state = _ContactsState.ready;
      });
    } catch (_) {
      if (mounted) setState(() => _state = _ContactsState.error);
    }
  }

  static String _tail(String phone) {
    final d = _digits(phone);
    return d.length >= 9 ? d.substring(d.length - 9) : d;
  }

  Future<void> _open(String phone) async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _error = null;
    });
    try {
      final conv = await widget.controller.startDirect(phone);
      if (mounted) Navigator.of(context).pop(conv);
    } on MessagingApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not reach Messages. Check your connection.');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  bool _isPicked(String phone) => _picked.any((p) => _tail(p.phone) == _tail(phone));

  bool _excluded(String phone) => widget.excludePhones.any((p) => _tail(p) == _tail(phone));

  void _toggle(String phone, String name) {
    setState(() {
      _error = null;
      if (_isPicked(phone)) {
        _picked.removeWhere((p) => _tail(p.phone) == _tail(phone));
      } else if (_excluded(phone)) {
        _error = 'Already in this group.';
      } else if (_picked.length >= widget.maxPicks) {
        _error = 'A group can have up to 256 people.';
      } else {
        _picked.add((phone: phone, name: name));
      }
    });
  }

  Future<void> _newGroup() async {
    final people = await Navigator.of(context).push<List<PickedPerson>>(MaterialPageRoute(
      builder: (_) => NewChatView(controller: widget.controller, pickMany: true, title: 'New group'),
    ));
    if (people == null || people.isEmpty || !mounted) return;
    final conv = await Navigator.of(context).push<ChatConversation>(MaterialPageRoute(
      builder: (_) => NewGroupView(controller: widget.controller, people: people),
    ));
    if (conv != null && mounted) Navigator.of(context).pop(conv);
  }

  /// The typed text as a number to message, or null when it is not one.
  String? _typedNumber() {
    final raw = _query.text.trim();
    final d = _digits(raw);
    if (d.length < 9 || d.length > 15) return null;
    if (raw.startsWith('+')) return '+$d';
    if (d.startsWith('0')) return '+263${d.substring(1)}';
    return '+$d';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final q = _query.text.trim().toLowerCase();
    final qDigits = _digits(q);
    final candidates = widget.pickMany ? _onApp.where((e) => !_excluded(e.user.phone)).toList() : _onApp;
    final filtered = q.isEmpty
        ? candidates
        : candidates
            .where((e) => e.name.toLowerCase().contains(q) || (qDigits.isNotEmpty && _digits(e.user.phone).contains(qDigits)))
            .toList();
    final typed = _typedNumber();
    final typedPicked = typed != null && _isPicked(typed);

    return Scaffold(
      backgroundColor: c.page,
      appBar: AppBar(
        backgroundColor: c.page,
        surfaceTintColor: Colors.transparent,
        foregroundColor: c.text,
        elevation: 0,
        title: Text(widget.title ?? 'New chat', style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
        actions: [
          if (widget.pickMany)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: TextButton(
                onPressed: _picked.isEmpty ? null : () => Navigator.of(context).pop(List<PickedPerson>.of(_picked)),
                style: TextButton.styleFrom(
                  foregroundColor: c.brand,
                  minimumSize: const Size(64, 44),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                child: Text(widget.doneLabel, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _query,
              focusNode: _queryFocus,
              autofocus: !_isMobile,
              keyboardType: TextInputType.text,
              style: TextStyle(fontSize: 16, color: c.text),
              onSubmitted: (_) {
                if (typed == null) return;
                if (widget.pickMany) {
                  // Clear first: clearing resets the error that _toggle may set.
                  _query.clear();
                  if (!typedPicked) _toggle(typed, typed);
                  // Keep typing the next number.
                  _queryFocus.requestFocus();
                } else {
                  _open(typed);
                }
              },
              decoration: InputDecoration(
                hintText: 'Name or phone number',
                hintStyle: TextStyle(color: c.textMuted),
                prefixIcon: Icon(Icons.search, color: c.textMuted),
                isDense: true,
                filled: true,
                fillColor: c.surface,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                enabledBorder:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                focusedBorder:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.brand)),
              ),
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 18, color: c.error),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_error!, style: TextStyle(color: c.error, fontSize: 14))),
                ],
              ),
            ),
          if (widget.pickMany && _picked.isNotEmpty) _pickedRow(),
          if (!widget.pickMany && q.isEmpty)
            ListTile(
              leading: CircleAvatar(
                backgroundColor: c.brandSoft,
                foregroundColor: c.brand,
                child: const Icon(Icons.group_add_outlined, size: 20),
              ),
              title: Text('New group', style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
              onTap: _opening ? null : _newGroup,
            ),
          if (typed != null && widget.pickMany)
            ListTile(
              leading: CircleAvatar(
                backgroundColor: typedPicked ? c.brandFill : c.brandSoft,
                foregroundColor: typedPicked ? c.onBrandFill : c.brand,
                child: Icon(typedPicked ? Icons.check : Icons.person_add_alt, size: 20),
              ),
              title:
                  Text(typedPicked ? '$typed added' : 'Add $typed', style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
              subtitle: Text('Works if they use the app', style: TextStyle(color: c.textSecondary)),
              onTap: () {
                _query.clear();
                _toggle(typed, typed);
              },
            ),
          if (typed != null && !widget.pickMany)
            ListTile(
              leading: CircleAvatar(
                backgroundColor: c.brandFill,
                foregroundColor: c.onBrandFill,
                child: _opening
                    ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrandFill))
                    : const Icon(Icons.chat_outlined, size: 20),
              ),
              title: Text('Message $typed', style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
              subtitle: Text('Works if they use the app', style: TextStyle(color: c.textSecondary)),
              onTap: _opening ? null : () => _open(typed),
            ),
          Expanded(child: _contactsBody(filtered)),
        ],
      ),
    );
  }

  /// The people picked so far; tap one to take them off.
  Widget _pickedRow() {
    final c = context.colors;
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          for (final p in _picked)
            Padding(
              padding: const EdgeInsets.only(right: 8, bottom: 8),
              child: InputChip(
                label: Text(p.name, style: TextStyle(color: c.text)),
                backgroundColor: c.surface,
                side: BorderSide(color: c.border),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                deleteIcon: Icon(Icons.close, size: 16, color: c.textSecondary),
                deleteButtonTooltipMessage: 'Remove ${p.name}',
                onDeleted: () => _toggle(p.phone, p.name),
              ),
            ),
        ],
      ),
    );
  }

  Widget _contactsBody(List<({ChatUser user, String name})> list) {
    final c = context.colors;
    Widget note(String title, String body, {String? action, VoidCallback? onAction}) => Padding(
          padding: const EdgeInsets.fromLTRB(32, 32, 32, 0),
          child: Column(
            children: [
              Text(title,
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: c.text)),
              const SizedBox(height: 6),
              Text(body, textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: c.textSecondary, height: 1.4)),
              if (action != null) ...[
                const SizedBox(height: 14),
                OutlinedButton(
                  onPressed: onAction,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.brand,
                    side: BorderSide(color: c.border),
                    minimumSize: const Size(0, 44),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  child: Text(action),
                ),
              ],
            ],
          ),
        );

    switch (_state) {
      case _ContactsState.loading:
        return Center(child: CircularProgressIndicator(color: c.brand));
      case _ContactsState.unavailable:
        return note(
          'Type a phone number',
          widget.pickMany
              ? 'Enter the number of each person to add. They need to use the app.'
              : 'Enter the number of someone who uses the app to start a chat.',
        );
      case _ContactsState.denied:
        return note(
          'See who is on the app',
          'Allow contacts access to find people you know. Numbers are checked against app accounts and are not stored.',
          action: 'Allow contacts',
          onAction: () async {
            final status = await Permission.contacts.status;
            if (status.isPermanentlyDenied) {
              await openAppSettings();
            } else {
              await _loadContacts(ask: true);
            }
          },
        );
      case _ContactsState.error:
        return note('Could not check your contacts', 'You can still type a number above.',
            action: 'Try again', onAction: _loadContacts);
      case _ContactsState.ready:
        if (_onApp.isEmpty) {
          return note('None of your contacts use the app yet', 'You can still type a number above.');
        }
        return ListView.builder(
          itemCount: list.length + 1,
          itemBuilder: (_, i) {
            if (i == 0) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Text('ON THE APP',
                    style: TextStyle(fontSize: 12, letterSpacing: 0.6, fontWeight: FontWeight.w600, color: c.textMuted)),
              );
            }
            final e = list[i - 1];
            final picked = widget.pickMany && _isPicked(e.user.phone);
            return ListTile(
              leading: ChatAvatar(name: e.name, size: 40),
              title: Text(e.name, style: TextStyle(color: c.text, fontWeight: FontWeight.w500)),
              subtitle: Text(e.user.phone,
                  style: TextStyle(color: c.textSecondary, fontFeatures: const [FontFeature.tabularFigures()])),
              trailing: widget.pickMany
                  ? Icon(picked ? Icons.check_circle : Icons.radio_button_unchecked, color: picked ? c.brand : c.textMuted)
                  : null,
              onTap: _opening
                  ? null
                  : widget.pickMany
                      ? () => _toggle(e.user.phone, e.name)
                      : () => _open(e.user.phone),
            );
          },
        );
    }
  }
}

/// Second step of a new group: name it and create it. Pops with the group.
class NewGroupView extends StatefulWidget {
  const NewGroupView({super.key, required this.controller, required this.people});

  final MessagingController controller;
  final List<PickedPerson> people;

  @override
  State<NewGroupView> createState() => _NewGroupViewState();
}

class _NewGroupViewState extends State<NewGroupView> {
  final _name = TextEditingController();
  bool _creating = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() => _error = null));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final title = _name.text.trim();
    if (title.isEmpty || _creating) return;
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      final conv = await widget.controller.createGroup(title, [for (final p in widget.people) p.phone]);
      if (mounted) Navigator.of(context).pop(conv);
    } on MessagingApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not reach Messages. Check your connection.');
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final ready = _name.text.trim().isNotEmpty && !_creating;
    final count = widget.people.length;
    return Scaffold(
      backgroundColor: c.page,
      appBar: AppBar(
        backgroundColor: c.page,
        surfaceTintColor: Colors.transparent,
        foregroundColor: c.text,
        elevation: 0,
        title: Text('Name the group', style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            maxLength: 64,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(fontSize: 16, color: c.text),
            onSubmitted: (_) => _create(),
            decoration: InputDecoration(
              labelText: 'Group name',
              labelStyle: TextStyle(color: c.textSecondary),
              filled: true,
              fillColor: c.surface,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.brand)),
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 18, color: c.error),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_error!, style: TextStyle(color: c.error, fontSize: 14))),
                ],
              ),
            ),
          const SizedBox(height: 8),
          SizedBox(
            height: 48,
            child: FilledButton(
              onPressed: ready ? _create : null,
              style: FilledButton.styleFrom(
                backgroundColor: c.brandFill,
                foregroundColor: c.onBrandFill,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              child: _creating
                  ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrandFill))
                  : const Text('Create group', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
          ),
          const SizedBox(height: 24),
          Text(count == 1 ? '1 PERSON AND YOU' : '$count PEOPLE AND YOU',
              style: TextStyle(fontSize: 12, letterSpacing: 0.6, fontWeight: FontWeight.w600, color: c.textMuted)),
          const SizedBox(height: 4),
          for (final p in widget.people)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: ChatAvatar(name: p.name, size: 40),
              title: Text(p.name, style: TextStyle(color: c.text, fontWeight: FontWeight.w500)),
              subtitle: p.name == p.phone
                  ? null
                  : Text(p.phone, style: TextStyle(color: c.textSecondary, fontFeatures: const [FontFeature.tabularFigures()])),
            ),
        ],
      ),
    );
  }
}
