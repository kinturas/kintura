import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../api.dart';
import '../circle_filter.dart';
import '../common.dart';
import '../session.dart';
import 'chat_screen.dart';
import 'messages_screen.dart' show ChatAvatar;

/// Picks a chat the user writes in, from all circles or, with the circle filter, the one
/// in view, and sends something there after asking, then opens that chat in its place,
/// popping with the chat's name. Used to forward messages and to send photos.
class ChatPickerScreen extends StatefulWidget {
  const ChatPickerScreen({
    super.key,
    required this.title,
    required this.preview,
    required this.question,
    required this.action,
    required this.send,
  });

  /// As 'Weiterleiten an'.
  final String title;

  /// What is sent, above the list.
  final Widget preview;

  /// The question before sending, for the chat of that name.
  final String Function(String name) question;

  /// The button that sends.
  final String action;

  /// Sends into the chat, a row of GET /api/chats.
  final Future<void> Function(ApiClient api, Map<String, dynamic> chat) send;

  @override
  State<ChatPickerScreen> createState() => _ChatPickerScreenState();
}

class _ChatPickerScreenState extends State<ChatPickerScreen> {
  final _search = TextEditingController();
  List<Map<String, dynamic>>? _chats;
  String? _error;
  bool _sending = false;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));
    readAllCircles();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final session = SessionScope.of(context);
    try {
      final rows = (await session.api.get('/api/chats') as List).cast<Map<String, dynamic>>();
      if (mounted) setState(() => _chats = rows.where((c) => c['can_write'] == true).toList());
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _send(Map<String, dynamic> chat) async {
    if (_sending) return;
    final name = chat['name'] as String? ?? '';
    if (!await confirm(context, widget.question(name), action: widget.action) || !mounted) return;
    final api = SessionScope.of(context).api;
    final navigator = Navigator.of(context);
    setState(() => _sending = true);
    final ok = await guarded(context, () => widget.send(api, chat));
    if (!mounted) return;
    setState(() => _sending = false);
    if (!ok) return;
    // Into the chat, to see it arrived; back from there leads to where it came from.
    navigator.pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(familyId: chat['family_id'] as String, chatId: chat['id'] as String, chat: chat),
      ),
      result: name,
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    final key = _search.text.trim().toLowerCase();
    final several = session.families.length > 1;
    return ValueListenableBuilder(
      valueListenable: allCircles,
      builder: (context, all, _) {
        final chats = _chats
            ?.where(
              (c) =>
                  (all || !several || c['family_id'] == session.current?.id) &&
                  (c['name'] as String? ?? '').toLowerCase().contains(key),
            )
            .toList();
        return Scaffold(
          appBar: AppBar(
            title: Text(widget.title),
            actions: const [CircleFilter(buttonKey: Key('chat-pick-circles'))],
          ),
          body: Column(
            children: [
              if (_sending) const LinearProgressIndicator(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Align(alignment: Alignment.centerLeft, child: widget.preview),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: TextField(
                  key: const Key('chat-pick-search'),
                  controller: _search,
                  decoration: const InputDecoration(
                    hintText: 'Chat suchen',
                    prefixIcon: Icon(Icons.search),
                    isDense: true,
                  ),
                ),
              ),
              Expanded(
                child: chats == null
                    ? Center(child: _error == null ? const CircularProgressIndicator() : Text(_error!))
                    : chats.isEmpty
                    ? const EmptyHint(icon: Icons.chat_bubble_outline, text: 'Kein Chat gefunden.')
                    : ListView(
                        padding: scrollPadding(context, EdgeInsets.zero),
                        children: [
                          for (final chat in chats)
                            ListTile(
                              key: ValueKey('chat-pick-${chat['id']}'),
                              leading: ChatAvatar(chat, radius: 20),
                              title: Text(chat['name'] as String? ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
                              trailing: several && all ? CircleLabel(chat['family_id'] as String) : null,
                              onTap: () => _send(chat),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Hands pictures to the system's sharing; replaced in tests.
Future<void> Function(ShareParams params) sharePicture = (params) => SharePlus.instance.share(params);

String _mimeOf(String name) => switch (name.split('.').last.toLowerCase()) {
  'png' => 'image/png',
  'gif' => 'image/gif',
  'webp' => 'image/webp',
  _ => 'image/jpeg',
};

/// The send button of a picture shown large, a photo or a picture of a chat: a copy into
/// a chat of any circle of the user, then opened, or the picture itself to the system's
/// sharing, as to other apps on a phone.
class SendPictureButton extends StatelessWidget {
  const SendPictureButton({super.key, required this.name, required this.preview, required this.source, required this.load});

  /// The file name, also for sharing.
  final String name;

  /// The picture, small, above the list of chats.
  final Widget preview;

  /// What POST .../chats/{id}/photos takes to find the picture.
  final Map<String, dynamic> source;

  /// The picture itself, in full size.
  final Future<Uint8List> Function(ApiClient api) load;

  Future<void> _toChat(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final to = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => ChatPickerScreen(
          title: 'Foto senden an',
          preview: SizedBox(
            height: 72,
            width: 72,
            child: ClipRRect(borderRadius: BorderRadius.circular(4), child: preview),
          ),
          question: (name) => 'Foto an „$name“ senden?',
          action: 'Senden',
          send: (api, chat) => api.post('/api/families/${chat['family_id']}/chats/${chat['id']}/photos', source),
        ),
      ),
    );
    if (to != null) messenger.showSnackBar(SnackBar(content: Text('An „$to“ gesendet.')));
  }

  Future<void> _share(BuildContext context) async {
    final api = SessionScope.of(context).api;
    final box = context.findRenderObject() as RenderBox?;
    await guarded(context, () async {
      final bytes = await load(api);
      await sharePicture(
        ShareParams(
          files: [XFile.fromData(bytes, mimeType: _mimeOf(name), name: name)],
          fileNameOverrides: [name],
          sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    key: const Key('photo-send'),
    tooltip: 'Senden',
    icon: const Icon(Icons.send),
    onSelected: (value) => value == 'chat' ? _toChat(context) : _share(context),
    itemBuilder: (context) => const [
      PopupMenuItem(
        key: Key('photo-send-chat'),
        value: 'chat',
        child: ListTile(leading: Icon(Icons.chat_bubble_outline), title: Text('An Chat')),
      ),
      PopupMenuItem(
        key: Key('photo-share'),
        value: 'share',
        child: ListTile(leading: Icon(Icons.share), title: Text('Teilen')),
      ),
    ],
  );
}
