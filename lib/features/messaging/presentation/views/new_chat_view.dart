import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../../core/app_colors.dart';
import '../../data/messaging_api.dart';
import '../../data/messaging_models.dart';
import '../messaging_controller.dart';
import '../widgets/messaging_widgets.dart';

/// Pick who to message: phone contacts who use the app, or any number typed in.
/// Pops with the opened [ChatConversation].
class NewChatView extends StatefulWidget {
  const NewChatView({super.key, required this.controller});

  final MessagingController controller;

  @override
  State<NewChatView> createState() => _NewChatViewState();
}

enum _ContactsState { loading, ready, denied, unavailable, error }

class _NewChatViewState extends State<NewChatView> {
  final _query = TextEditingController();
  _ContactsState _state = _ContactsState.loading;
  List<({ChatUser user, String name})> _onApp = [];
  bool _opening = false;
  String? _error;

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
        for (final u in users)
          (user: u, name: nameByTail[_tail(u.phone)] ?? u.name),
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
    final filtered = q.isEmpty
        ? _onApp
        : _onApp
            .where((e) =>
                e.name.toLowerCase().contains(q) || (qDigits.isNotEmpty && _digits(e.user.phone).contains(qDigits)))
            .toList();
    final typed = _typedNumber();

    return Scaffold(
      backgroundColor: c.page,
      appBar: AppBar(
        backgroundColor: c.page,
        surfaceTintColor: Colors.transparent,
        foregroundColor: c.text,
        elevation: 0,
        title: Text('New chat', style: TextStyle(color: c.text, fontWeight: FontWeight.w600)),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _query,
              autofocus: !_isMobile,
              keyboardType: TextInputType.text,
              style: TextStyle(fontSize: 16, color: c.text),
              onSubmitted: (_) {
                if (typed != null) _open(typed);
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
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.brand)),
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
          if (typed != null)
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

  Widget _contactsBody(List<({ChatUser user, String name})> list) {
    final c = context.colors;
    Widget note(String title, String body, {String? action, VoidCallback? onAction}) => Padding(
          padding: const EdgeInsets.fromLTRB(32, 32, 32, 0),
          child: Column(
            children: [
              Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: c.text)),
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
        return note('Type a phone number', 'Enter the number of someone who uses the app to start a chat.');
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
        return note('Could not check your contacts', 'You can still type a number above.', action: 'Try again', onAction: _loadContacts);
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
                child: Text('ON THE APP', style: TextStyle(fontSize: 12, letterSpacing: 0.6, fontWeight: FontWeight.w600, color: c.textMuted)),
              );
            }
            final e = list[i - 1];
            return ListTile(
              leading: ChatAvatar(name: e.name, size: 40),
              title: Text(e.name, style: TextStyle(color: c.text, fontWeight: FontWeight.w500)),
              subtitle: Text(e.user.phone, style: TextStyle(color: c.textSecondary, fontFeatures: const [FontFeature.tabularFigures()])),
              onTap: _opening ? null : () => _open(e.user.phone),
            );
          },
        );
    }
  }
}
