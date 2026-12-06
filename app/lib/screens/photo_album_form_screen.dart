import 'package:flutter/material.dart';

import '../common.dart';
import '../session.dart';

/// A new album, or the settings of one: title, order, the people it concerns, who of
/// them may add photos, a category and who may see it, as for groups but without a
/// color. Pops with the id of the album, or an empty one once it was deleted.
class PhotoAlbumFormScreen extends StatefulWidget {
  const PhotoAlbumFormScreen({super.key, required this.familyId, this.album});

  final String familyId;
  final Map<String, dynamic>? album;

  @override
  State<PhotoAlbumFormScreen> createState() => _PhotoAlbumFormScreenState();
}

class _PhotoAlbumFormScreenState extends State<PhotoAlbumFormScreen> {
  late final _name = TextEditingController(text: widget.album?['name'] as String? ?? '');
  late String _sort = widget.album?['sort_order'] as String? ?? 'asc';
  late bool _everyone = widget.album?['assignees_all'] as bool? ?? true;
  late final Set<String> _assignees = {...(widget.album?['assignee_ids'] as List? ?? const []).cast<String>()};
  late bool _allWrite = widget.album?['writers_all'] as bool? ?? true;
  late final Set<String> _writers = {...(widget.album?['writer_ids'] as List? ?? const []).cast<String>()};
  late String _visibility = widget.album?['visibility'] as String? ?? 'participants';
  late String _category = widget.album?['category_id'] as String? ?? '';
  bool _saving = false;

  bool get _isNew => widget.album == null;

  String get _base => '/api/families/${widget.familyId}/photos/albums';

  /// Who created it: always in, never to choose.
  String? _creator(AppSession session) => _isNew ? session.userId : widget.album!['created_by'] as String?;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _toggleAssignee(String id) => setState(() {
    if (_everyone) {
      _everyone = false;
      _assignees
        ..clear()
        ..add(id);
    } else if (!_assignees.remove(id)) {
      _assignees.add(id);
    }
    // Only those it concerns may add.
    if (!_everyone) _writers.retainAll(_assignees);
  });

  void _toggleWriter(String id) => setState(() {
    if (_allWrite) {
      _allWrite = false;
      _writers
        ..clear()
        ..add(id);
    } else if (!_writers.remove(id)) {
      _writers.add(id);
    }
  });

  Future<void> _save() async {
    final session = SessionScope.of(context);
    final navigator = Navigator.of(context);
    final body = {
      'name': _name.text.trim(),
      'sort_order': _sort,
      'assignees_all': _everyone,
      'assignee_ids': _everyone ? <String>[] : _assignees.toList(),
      'writers_all': _allWrite,
      'writer_ids': _allWrite ? <String>[] : _writers.toList(),
      'visibility': _visibility,
      'category_id': _category,
    };
    setState(() => _saving = true);
    String? id;
    final ok = await guarded(context, () async {
      if (_isNew) {
        id = ((await session.api.post(_base, body)) as Map<String, dynamic>)['id'] as String;
      } else {
        await session.api.put('$_base/${widget.album!['id']}', body);
        id = widget.album!['id'] as String;
      }
    });
    if (mounted) setState(() => _saving = false);
    if (ok) navigator.pop(id);
  }

  Future<void> _delete() async {
    final session = SessionScope.of(context);
    final navigator = Navigator.of(context);
    if (!await confirm(
      context,
      '„${widget.album!['name']}“ löschen?',
      message: 'Die Fotos bleiben bei denen, die sie hochgeladen haben, in Meine Fotos.',
    )) {
      return;
    }
    if (!mounted) return;
    final ok = await guarded(context, () => session.api.delete('$_base/${widget.album!['id']}'));
    if (ok) navigator.pop('');
  }

  Widget _section(String title, Widget child) => Padding(
    padding: const EdgeInsets.only(top: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        child,
      ],
    ),
  );

  Widget _personTile(String label, Widget avatar, bool selected, VoidCallback onTap, {Key? key}) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: SizedBox(
          width: 64,
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: selected ? scheme.primary : Colors.transparent, width: 3),
                ),
                child: Opacity(opacity: selected ? 1 : 0.45, child: avatar),
              ),
              const SizedBox(height: 4),
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelSmall),
            ],
          ),
        ),
      ),
    );
  }

  Widget _avatar(Map<String, dynamic> m) =>
      UserAvatar(m['name'] as String, color: m['color'] as String? ?? '', photo: m['avatar'] as String? ?? '');

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    final hint = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final creator = _creator(session);
    return Scaffold(
      appBar: AppBar(
        title: Text(_isNew ? 'Neues Album' : 'Album bearbeiten'),
        actions: [
          if (!_isNew) IconButton(tooltip: 'Album löschen', icon: const Icon(Icons.delete_outline), onPressed: _delete),
          TextButton(
            key: const Key('album-form-save'),
            onPressed: _saving ? null : _save,
            child: const Text('Speichern'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: AsyncView<(List<dynamic>, List<dynamic>)>(
        load: () async {
          final path = '/api/families/${widget.familyId}';
          final results = await Future.wait([session.api.get('$path/members'), session.api.get('$path/categories')]);
          return (
            (results[0] as Map<String, dynamic>)['members'] as List,
            (results[1] as Map<String, dynamic>)['categories'] as List,
          );
        },
        builder: (context, data) {
          final (members, categories) = data;
          final own = members.cast<Map<String, dynamic>>().where((m) => m['id'] == creator).firstOrNull;
          final others = members.cast<Map<String, dynamic>>().where((m) => m['id'] != creator).toList();
          final onlyCreator = !_everyone && _assignees.isEmpty && _visibility == 'participants';
          final concerned = _everyone ? others : others.where((m) => _assignees.contains(m['id'])).toList();
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        key: const Key('album-form-name'),
                        controller: _name,
                        autofocus: _isNew,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: const InputDecoration(labelText: 'Titel', hintText: 'z. B. Sommerurlaub'),
                      ),
                      _section(
                        'Sortierung',
                        SegmentedButton<String>(
                          key: const Key('album-form-sort'),
                          segments: const [
                            ButtonSegment(value: 'asc', icon: Icon(Icons.arrow_upward), label: Text('Aufsteigend')),
                            ButtonSegment(value: 'desc', icon: Icon(Icons.arrow_downward), label: Text('Absteigend')),
                          ],
                          selected: {_sort},
                          onSelectionChanged: (value) => setState(() => _sort = value.first),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          _sort == 'asc'
                              ? 'Nach Aufnahmedatum, die ältesten zuerst.'
                              : 'Nach Aufnahmedatum, die neuesten zuerst.',
                          style: hint,
                        ),
                      ),
                      _section(
                        'Betrifft',
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              children: [
                                _personTile(
                                  'Alle',
                                  const CircleAvatar(radius: 18, child: Icon(Icons.groups)),
                                  _everyone,
                                  () => setState(() {
                                    _everyone = true;
                                    _assignees.clear();
                                  }),
                                  key: const Key('album-form-everyone'),
                                ),
                                // Who created it is always in; alone, the album is theirs only.
                                if (own != null)
                                  _personTile(
                                    own['name'] as String,
                                    _avatar(own),
                                    !_everyone,
                                    () => setState(() {
                                      if (!_everyone) return;
                                      _everyone = false;
                                      _assignees.clear();
                                      _writers.clear();
                                    }),
                                    key: ValueKey('album-form-member-${own['id']}'),
                                  ),
                                for (final m in others)
                                  _personTile(
                                    m['name'] as String,
                                    _avatar(m),
                                    !_everyone && _assignees.contains(m['id']),
                                    () => _toggleAssignee(m['id'] as String),
                                    key: ValueKey('album-form-member-${m['id']}'),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              onlyCreator
                                  ? (creator == session.userId
                                        ? 'Nur für dich: andere sehen das Album nicht.'
                                        : 'Nur für ${own?['name'] ?? 'wer es angelegt hat'}: andere sehen das Album nicht.')
                                  : 'Wer das Album anlegt, gehört immer dazu.',
                              style: hint,
                            ),
                          ],
                        ),
                      ),
                      _section(
                        'Hinzufügen dürfen',
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              children: [
                                _personTile(
                                  'Alle',
                                  const CircleAvatar(radius: 18, child: Icon(Icons.groups)),
                                  _allWrite,
                                  () => setState(() {
                                    _allWrite = true;
                                    _writers.clear();
                                  }),
                                  key: const Key('album-form-writers-all'),
                                ),
                                for (final m in concerned)
                                  _personTile(
                                    m['name'] as String,
                                    _avatar(m),
                                    !_allWrite && _writers.contains(m['id']),
                                    () => _toggleWriter(m['id'] as String),
                                    key: ValueKey('album-form-writer-${m['id']}'),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _allWrite
                                  ? 'Alle, die das Album betrifft, können Fotos hinzufügen.'
                                  : 'Nur die Ausgewählten und wer das Album anlegt, können Fotos hinzufügen.',
                              style: hint,
                            ),
                          ],
                        ),
                      ),
                      _section(
                        'Kategorie',
                        DropdownButtonFormField<String>(
                          key: const Key('album-form-category'),
                          initialValue: categories.any((k) => k['id'] == _category) ? _category : '',
                          items: [
                            const DropdownMenuItem(value: '', child: Text('Keine')),
                            for (final k in categories.cast<Map<String, dynamic>>())
                              DropdownMenuItem(
                                value: k['id'] as String,
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.circle,
                                      size: 14,
                                      color: (k['color'] as String? ?? '').isEmpty
                                          ? Theme.of(context).colorScheme.primary
                                          : parseHexColor(k['color'] as String),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(k['name'] as String),
                                  ],
                                ),
                              ),
                          ],
                          onChanged: (value) => setState(() => _category = value ?? ''),
                        ),
                      ),
                      _section(
                        'Sichtbar für',
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SegmentedButton<String>(
                              segments: const [
                                ButtonSegment(value: 'participants', label: Text('Zugeteilte und Ersteller')),
                                ButtonSegment(value: 'all', label: Text('Jeden (lesend)')),
                              ],
                              selected: {_visibility},
                              onSelectionChanged: (value) => setState(() => _visibility = value.first),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _visibility == 'all'
                                  ? 'Alle im Kreis können das Album ansehen. Hinzufügen können nur die oben Gewählten.'
                                  : 'Nur die Personen, die es betrifft, und wer es angelegt hat, sehen das Album.',
                              style: hint,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
