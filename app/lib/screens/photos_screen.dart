import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../circle_filter.dart';
import '../common.dart';
import '../live_updates.dart';
import '../photo_cache.dart';
import '../session.dart';
import 'chat_picker_screen.dart';
import 'event_edit_screen.dart' show PickedFile;
import 'photo_album_form_screen.dart';
import 'photo_info_screen.dart';

/// The key under which a photo or an album carries the circle it belongs to; the server
/// does not send it, as each comes from the routes of its circle.
const _familyKey = '_family';

String _photosPath(String familyId) => '/api/families/$familyId/photos';

/// A photo from the cache or the server: the thumbnail, or [full] the version for whole
/// screens, which the server makes once, its long side 1600 pixels. With [chatId] it is
/// a picture of that chat. Only the download gives the photo itself. Throws
/// [PhotoPending] while the server has yet to make it.
Future<Uint8List> _loadPhoto(ApiClient api, String familyId, String photoId, {bool full = false, String? chatId}) {
  final path = chatId == null
      ? '${_photosPath(familyId)}/images/$photoId'
      : '/api/families/$familyId/chats/$chatId/attachments/$photoId';
  return full
      ? photoCache.load(api, '${familyId}_${photoId}_display', '$path/display')
      : photoCache.load(api, '${familyId}_${photoId}_thumb', '$path/thumb');
}

/// When a photo was taken, as it shows: the camera's own clock, or when it came in.
DateTime? _takenAt(Map<String, dynamic> photo) {
  final taken = DateTime.tryParse(photo['taken_at'] as String? ?? '');
  return taken != null && taken.isUtc ? taken.toLocal() : taken;
}

/// The photo of a circle, small for grids or, [full], as large as the screen; with
/// [chatId] a picture of that chat.
class PhotoImage extends StatefulWidget {
  const PhotoImage({
    super.key,
    required this.familyId,
    required this.photoId,
    this.chatId,
    this.full = false,
    this.fit = BoxFit.cover,
    this.placeholderSize,
  });

  final String familyId;
  final String photoId;
  final String? chatId;
  final bool full;
  final BoxFit fit;

  /// How large the thumbnail is while it is not there yet; else as large as it may be.
  final Size? placeholderSize;

  @override
  State<PhotoImage> createState() => _PhotoImageState();
}

class _PhotoImageState extends State<PhotoImage> {
  Future<Uint8List>? _bytes;

  /// While the server makes the version: its message that it is there, and asking
  /// again now and then in case the message does not come.
  StreamSubscription<LiveEvent>? _ready;
  Timer? _retry;
  int _tries = 0;

  static const _retryAfter = [5, 10, 20, 30, 60];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_bytes == null) _load();
  }

  void _load() {
    final loading = _loadPhoto(
      SessionScope.of(context).api,
      widget.familyId,
      widget.photoId,
      full: widget.full,
      chatId: widget.chatId,
    );
    _bytes = loading;
    loading.then(
      (_) => _stopWaiting(),
      onError: (Object error) {
        if (error is PhotoPending && mounted) _wait();
      },
    );
  }

  void _wait() {
    _ready ??= SessionScope.of(context).live.events
        .where((e) => e.isResync || (e.topic == 'photo-view' && e.photo == widget.photoId))
        .listen((_) => _again());
    _retry?.cancel();
    _retry = Timer(Duration(seconds: _retryAfter[_tries.clamp(0, _retryAfter.length - 1)]), _again);
    _tries++;
  }

  void _again() {
    _retry?.cancel();
    if (mounted) setState(_load);
  }

  void _stopWaiting() {
    _ready?.cancel();
    _ready = null;
    _retry?.cancel();
  }

  @override
  void dispose() {
    _stopWaiting();
    super.dispose();
  }

  /// Until the large one is there, the thumbnail, mostly at hand already.
  Widget _waiting() {
    if (!widget.full) {
      final box = ColoredBox(color: Theme.of(context).colorScheme.surfaceContainerHighest);
      final size = widget.placeholderSize;
      return size == null ? box : SizedBox.fromSize(size: size, child: box);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        PhotoImage(familyId: widget.familyId, photoId: widget.photoId, chatId: widget.chatId, fit: widget.fit),
        const Center(child: CircularProgressIndicator()),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: _bytes,
    builder: (context, snapshot) {
      if (snapshot.error is PhotoPending) return _waiting();
      if (snapshot.hasError) return const Center(child: Icon(Icons.broken_image_outlined));
      final bytes = snapshot.data;
      if (bytes == null) return _waiting();
      return Image.memory(
        bytes,
        fit: widget.fit,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => const Center(child: Icon(Icons.broken_image_outlined)),
      );
    },
  );
}

/// Asks for photos; replaced in tests.
Future<List<PickedFile>> Function() pickPhotos = _pickPhotos;

Future<List<PickedFile>> _pickPhotos() async {
  final files = await FilePicker.pickFiles(type: FileType.image);
  return [for (final file in files) PickedFile(file.name, await file.readAsBytes())];
}

/// Asks for photos and uploads them into Meine Fotos of [familyId], and with [albumId]
/// also into that album, one after the other in a dialog. True if any came in.
Future<bool> uploadPhotos(BuildContext context, String familyId, {String? albumId}) async {
  final files = await pickPhotos();
  if (files.isEmpty || !context.mounted) return false;
  final done = await showDialog<int>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UploadDialog(familyId: familyId, albumId: albumId, files: files),
  );
  return (done ?? 0) > 0;
}

class _UploadDialog extends StatefulWidget {
  const _UploadDialog({required this.familyId, required this.albumId, required this.files});

  final String familyId;
  final String? albumId;
  final List<PickedFile> files;

  @override
  State<_UploadDialog> createState() => _UploadDialogState();
}

class _UploadDialogState extends State<_UploadDialog> {
  int _done = 0;
  int _uploaded = 0;
  final _errors = <String>[];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_done == 0 && _errors.isEmpty) _run();
  }

  Future<void> _run() async {
    final api = SessionScope.of(context).api;
    final album = widget.albumId;
    final path = '${_photosPath(widget.familyId)}/mine${album == null ? '' : '?album=$album'}';
    for (final file in widget.files) {
      if (!mounted) return;
      if (file.bytes.length > maxUploadBytes) {
        _errors.add('${file.name}: größer als 25 MB');
      } else {
        try {
          await api.upload(path, file.name, file.bytes);
          _uploaded++;
        } on ApiException catch (e) {
          _errors.add('${file.name}: ${e.message}');
        }
      }
      if (mounted) setState(() => _done++);
    }
    // All went well: nothing more to say.
    if (mounted && _errors.isEmpty) Navigator.of(context).pop(_uploaded);
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.files.length;
    final finished = _done == total;
    return AlertDialog(
      key: const Key('photo-upload-dialog'),
      title: Text(total == 1 ? 'Foto hochladen' : 'Fotos hochladen'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(finished ? '$_uploaded von $total hochgeladen' : '${_done + 1} von $total …'),
          const SizedBox(height: 12),
          LinearProgressIndicator(value: total == 0 ? null : _done / total),
          for (final error in _errors)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ],
      ),
      actions: [
        if (finished)
          TextButton(
            key: const Key('photo-upload-done'),
            onPressed: () => Navigator.of(context).pop(_uploaded),
            child: const Text('Fertig'),
          ),
      ],
    );
  }
}

/// Downloads a photo through a short-lived link in the system browser.
Future<void> _download(BuildContext context, String familyId, String photoId) => guarded(context, () async {
  final api = SessionScope.of(context).api;
  final result = await api.post('${_photosPath(familyId)}/images/$photoId/link');
  await launchUrl(Uri.parse(result['url'] as String), mode: LaunchMode.externalApplication);
});

/// What one circle has: one's own photos and the albums one sees.
typedef _Circle = ({String family, List<Map<String, dynamic>> photos, List<Map<String, dynamic>> albums});

/// Fotos: Meine Fotos and the albums, of the circle in view or of all, as the filter says.
class PhotosScreen extends StatefulWidget {
  const PhotosScreen({super.key});

  @override
  State<PhotosScreen> createState() => _PhotosScreenState();
}

class _PhotosScreenState extends State<PhotosScreen> with LiveReload, SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 2, vsync: this)..addListener(_tabChanged);
  final _view = GlobalKey<AsyncViewState<List<_Circle>>>();
  bool _started = false;
  String? _familyInView;

  @override
  void initState() {
    super.initState();
    allCircles.addListener(_scopeChanged);
  }

  @override
  void dispose() {
    allCircles.removeListener(_scopeChanged);
    _tabs.dispose();
    super.dispose();
  }

  void _tabChanged() {
    if (!_tabs.indexIsChanging) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final family = SessionScope.of(context).current?.id;
    if (!_started) {
      _started = true;
      _familyInView = family;
      _listen();
      readAllCircles().then((_) => _scopeChanged());
      return;
    }
    if (family != _familyInView) {
      _familyInView = family;
      _scopeChanged();
    }
  }

  void _listen() => listenLive(const {'photos'}, _reload, everyFamily: allCircles.value);

  void _reload() => _view.currentState?.reload();

  void _scopeChanged() {
    if (!mounted) return;
    _listen();
    _reload();
  }

  /// Of every circle in view, the one in view first. Another circle that does not load
  /// is left out.
  Future<List<_Circle>> _load(AppSession session) async {
    final current = session.current!;
    final circles = [
      current,
      if (allCircles.value)
        for (final family in session.families)
          if (family.id != current.id) family,
    ];
    Future<_Circle?> load(Family family) async {
      final base = _photosPath(family.id);
      try {
        final results = await Future.wait([session.api.get('$base/mine'), session.api.get('$base/albums')]);
        List<Map<String, dynamic>> tagged(Object? rows) => [
          for (final row in (rows as List).cast<Map<String, dynamic>>()) {...row, _familyKey: family.id},
        ];
        return (family: family.id, photos: tagged(results[0]), albums: tagged(results[1]));
      } on ApiException {
        if (family.id == current.id) rethrow;
        return null;
      }
    }

    return (await Future.wait(circles.map(load))).nonNulls.toList();
  }

  Future<void> _upload() async {
    final family = SessionScope.of(context).current!.id;
    if (await uploadPhotos(context, family)) _reload();
  }

  Future<void> _newAlbum() async {
    final family = SessionScope.of(context).current!.id;
    final id = await Navigator.of(
      context,
    ).push<String>(MaterialPageRoute(builder: (_) => PhotoAlbumFormScreen(familyId: family)));
    if (id == null || !mounted) return;
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    final onAlbums = _tabs.index == 1;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Fotos'),
        actions: const [
          CircleFilter(buttonKey: Key('photos-filter')),
          SizedBox(width: 8),
        ],
        bottom: TabBar(
          controller: _tabs,
          tabs: const [
            Tab(key: Key('photos-tab-mine'), text: 'Meine Fotos'),
            Tab(key: Key('photos-tab-albums'), text: 'Alben'),
          ],
        ),
      ),
      floatingActionButton: onAlbums
          ? FloatingActionButton.extended(
              key: const Key('photos-new-album'),
              onPressed: _newAlbum,
              icon: const Icon(Icons.add),
              label: const Text('Neues Album'),
            )
          : FloatingActionButton(
              key: const Key('photos-upload'),
              tooltip: 'Fotos hochladen',
              onPressed: _upload,
              child: const Icon(Icons.add_a_photo_outlined),
            ),
      body: AsyncView<List<_Circle>>(
        key: _view,
        load: () => _load(session),
        builder: (context, circles) {
          final several = allCircles.value && session.families.length > 1;
          final photos = [for (final c in circles) ...c.photos]
            ..sort((a, b) => (b['taken_at'] as String).compareTo(a['taken_at'] as String));
          final albums = [for (final c in circles) ...c.albums];
          return TabBarView(
            controller: _tabs,
            children: [
              RefreshIndicator(
                onRefresh: () async => _reload(),
                child: photos.isEmpty
                    ? ListView(
                        children: const [
                          SizedBox(height: 48),
                          EmptyHint(icon: Icons.photo_outlined, text: 'Noch keine Fotos. Lade die ersten hoch.'),
                        ],
                      )
                    : PhotoGrid(photos: photos, showCircle: several, onTap: (index) => _open(photos, index)),
              ),
              RefreshIndicator(
                onRefresh: () async => _reload(),
                child: albums.isEmpty
                    ? ListView(
                        children: const [
                          SizedBox(height: 48),
                          EmptyHint(icon: Icons.photo_album_outlined, text: 'Noch kein Album. Lege das erste an.'),
                        ],
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 220,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 0.8,
                        ),
                        itemCount: albums.length,
                        itemBuilder: (context, index) => _AlbumTile(
                          album: albums[index],
                          showCircle: several,
                          onTap: () => _openAlbum(albums[index]),
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _open(List<Map<String, dynamic>> photos, int index) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => PhotoViewer(photos: photos, initial: index),
      ),
    );
    if (changed == true) _reload();
  }

  Future<void> _openAlbum(Map<String, dynamic> album) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PhotoAlbumScreen(familyId: album[_familyKey] as String, album: album),
      ),
    );
    _reload();
  }
}

/// Photos as tiles, each with its circle or who added it if asked.
class PhotoGrid extends StatelessWidget {
  const PhotoGrid({
    super.key,
    required this.photos,
    required this.onTap,
    this.showCircle = false,
    this.showOwner = false,
    this.selected,
    this.padding = const EdgeInsets.fromLTRB(4, 4, 4, 96),
  });

  final List<Map<String, dynamic>> photos;
  final void Function(int index) onTap;
  final bool showCircle;

  /// Shows who added each photo, as in an album, where only one's own can be added.
  final bool showOwner;

  /// With it, every tile shows whether it is chosen.
  final Set<String>? selected;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GridView.builder(
      padding: padding,
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 140,
        mainAxisSpacing: 4,
        crossAxisSpacing: 4,
      ),
      itemCount: photos.length,
      itemBuilder: (context, index) {
        final photo = photos[index];
        final id = photo['id'] as String;
        final chosen = selected?.contains(id);
        final owner = showOwner ? photo['owner_name'] as String? ?? '' : '';
        return InkWell(
          key: ValueKey('photo-$id'),
          onTap: () => onTap(index),
          child: Stack(
            fit: StackFit.expand,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: PhotoImage(familyId: photo[_familyKey] as String, photoId: id),
              ),
              if (chosen == true)
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: scheme.primary, width: 4),
                  ),
                ),
              if (owner.isNotEmpty)
                Positioned(
                  left: 4,
                  right: 4,
                  bottom: 4,
                  child: Align(
                    alignment: Alignment.bottomLeft,
                    child: Container(
                      key: ValueKey('photo-owner-$id'),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(4)),
                      child: Text(
                        owner,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ),
                  ),
                ),
              if (showCircle) Positioned(left: 4, bottom: 4, child: CircleLabel(photo[_familyKey] as String)),
              if (chosen != null)
                Positioned(
                  right: 4,
                  top: 4,
                  child: Icon(
                    chosen ? Icons.check_circle : Icons.radio_button_unchecked,
                    key: ValueKey('photo-check-$id-$chosen'),
                    color: chosen ? scheme.primary : Colors.white,
                    shadows: const [Shadow(blurRadius: 4)],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _AlbumTile extends StatelessWidget {
  const _AlbumTile({required this.album, required this.showCircle, required this.onTap});

  final Map<String, dynamic> album;
  final bool showCircle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final cover = album['cover_id'] as String? ?? '';
    final count = (album['photo_count'] as num?)?.toInt() ?? 0;
    final family = album[_familyKey] as String;
    return Card(
      key: ValueKey('album-${album['id']}'),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      color: scheme.surfaceContainerHighest,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: cover.isEmpty
                  ? Icon(Icons.photo_album_outlined, size: 48, color: scheme.onSurfaceVariant)
                  : PhotoImage(key: ValueKey('cover-$cover'), familyId: family, photoId: cover),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    album['name'] as String,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          count == 1 ? '1 Foto' : '$count Fotos',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                      if (showCircle) CircleLabel(family),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// An album: its photos, sorted as it says, and for those who may, more to add.
class PhotoAlbumScreen extends StatefulWidget {
  const PhotoAlbumScreen({super.key, required this.familyId, required this.album});

  final String familyId;
  final Map<String, dynamic> album;

  @override
  State<PhotoAlbumScreen> createState() => _PhotoAlbumScreenState();
}

class _PhotoAlbumScreenState extends State<PhotoAlbumScreen> with LiveReload {
  final _view = GlobalKey<AsyncViewState<List<Map<String, dynamic>>>>();
  late Map<String, dynamic> _album = widget.album;
  bool _started = false;

  String get _base => '${_photosPath(widget.familyId)}/albums/${_album['id']}';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    listenLive(const {'photos'}, _reload, everyFamily: true);
  }

  Future<void> _reload() async {
    // The album itself may have changed too: its name, its order, who may add.
    try {
      final albums = (await SessionScope.of(context).api.get('${_photosPath(widget.familyId)}/albums') as List)
          .cast<Map<String, dynamic>>();
      final album = albums.where((a) => a['id'] == _album['id']).firstOrNull;
      if (!mounted) return;
      if (album == null) {
        Navigator.of(context).pop();
        return;
      }
      setState(() => _album = {...album, _familyKey: widget.familyId});
    } on ApiException {
      // The photos still show as they were.
    }
    _view.currentState?.reload();
  }

  Future<void> _edit() async {
    final id = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => PhotoAlbumFormScreen(familyId: widget.familyId, album: _album),
      ),
    );
    if (!mounted || id == null) return;
    if (id.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    await _reload();
  }

  Future<void> _add(String how) async {
    final changed = how == 'upload'
        ? await uploadPhotos(context, widget.familyId, albumId: _album['id'] as String)
        : await Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (_) => _ChooseMyPhotosScreen(familyId: widget.familyId, album: _album),
                ),
              ) ??
              false;
    if (changed) await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    final canWrite = _album['can_write'] == true;
    return Scaffold(
      appBar: AppBar(
        title: Text(_album['name'] as String),
        actions: [
          if (_album['can_edit'] == true)
            IconButton(
              key: const Key('album-edit'),
              tooltip: 'Album bearbeiten',
              icon: const Icon(Icons.edit_outlined),
              onPressed: _edit,
            ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: canWrite
          ? PopupMenuButton<String>(
              key: const Key('album-add'),
              tooltip: 'Fotos hinzufügen',
              position: PopupMenuPosition.over,
              onSelected: _add,
              itemBuilder: (context) => const [
                PopupMenuItem(
                  value: 'mine',
                  child: ListTile(leading: Icon(Icons.photo_library_outlined), title: Text('Aus meinen Fotos')),
                ),
                PopupMenuItem(
                  value: 'upload',
                  child: ListTile(leading: Icon(Icons.upload_outlined), title: Text('Fotos hochladen')),
                ),
              ],
              child: const FloatingActionButton(onPressed: null, child: Icon(Icons.add)),
            )
          : null,
      body: AsyncView<List<Map<String, dynamic>>>(
        key: _view,
        load: () async => [
          for (final row in (await session.api.get('$_base/photos') as List).cast<Map<String, dynamic>>())
            {...row, _familyKey: widget.familyId},
        ],
        builder: (context, photos) => RefreshIndicator(
          onRefresh: _reload,
          child: photos.isEmpty
              ? ListView(
                  children: [
                    const SizedBox(height: 48),
                    EmptyHint(
                      icon: Icons.photo_album_outlined,
                      text: canWrite ? 'Noch keine Fotos. Füge mit + welche hinzu.' : 'Noch keine Fotos im Album.',
                    ),
                  ],
                )
              : PhotoGrid(
                  photos: photos,
                  showOwner: true,
                  onTap: (index) async {
                    final changed = await Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => PhotoViewer(photos: photos, initial: index, album: _album),
                      ),
                    );
                    if (changed == true) await _reload();
                  },
                ),
        ),
      ),
    );
  }
}

/// Meine Fotos of the album's circle to tick: the ticked ones are in the album.
class _ChooseMyPhotosScreen extends StatefulWidget {
  const _ChooseMyPhotosScreen({required this.familyId, required this.album});

  final String familyId;
  final Map<String, dynamic> album;

  @override
  State<_ChooseMyPhotosScreen> createState() => _ChooseMyPhotosScreenState();
}

class _ChooseMyPhotosScreenState extends State<_ChooseMyPhotosScreen> {
  Set<String>? _selected;
  bool _saving = false;

  String get _base => _photosPath(widget.familyId);

  Future<List<Map<String, dynamic>>> _load() async {
    final session = SessionScope.of(context);
    final results = await Future.wait([
      session.api.get('$_base/mine'),
      session.api.get('$_base/albums/${widget.album['id']}/photos'),
    ]);
    final inAlbum = {
      for (final row in (results[1] as List).cast<Map<String, dynamic>>())
        if (row['user_id'] == session.userId) row['id'] as String,
    };
    _selected ??= inAlbum;
    return [
      for (final row in (results[0] as List).cast<Map<String, dynamic>>()) {...row, _familyKey: widget.familyId},
    ];
  }

  Future<void> _save() async {
    final session = SessionScope.of(context);
    final navigator = Navigator.of(context);
    setState(() => _saving = true);
    final ok = await guarded(
      context,
      () => session.api.put('$_base/albums/${widget.album['id']}/mine', {'photo_ids': _selected!.toList()}),
    );
    if (mounted) setState(() => _saving = false);
    if (ok) navigator.pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final count = _selected?.length;
    return Scaffold(
      appBar: AppBar(
        title: Text(count == null ? 'Meine Fotos' : '$count ausgewählt'),
        actions: [
          TextButton(
            key: const Key('choose-photos-save'),
            onPressed: _saving || _selected == null ? null : _save,
            child: const Text('Übernehmen'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: AsyncView<List<Map<String, dynamic>>>(
        load: _load,
        builder: (context, photos) => photos.isEmpty
            ? const EmptyHint(icon: Icons.photo_outlined, text: 'Du hast hier noch keine Fotos.')
            : PhotoGrid(
                photos: photos,
                selected: _selected,
                padding: const EdgeInsets.all(4),
                onTap: (index) => setState(() {
                  final id = photos[index]['id'] as String;
                  if (!_selected!.remove(id)) _selected!.add(id);
                }),
              ),
      ),
    );
  }
}

/// Photos one by one, to swipe through, or on a computer to go through with the arrows
/// (on screen or the keys). The menu shows what is known about a photo; from Meine Fotos
/// one may delete them, from an [album] take them out or make one its cover. Pops true if
/// anything changed.
class PhotoViewer extends StatefulWidget {
  const PhotoViewer({super.key, required this.photos, required this.initial, this.album});

  final List<Map<String, dynamic>> photos;
  final int initial;
  final Map<String, dynamic>? album;

  @override
  State<PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<PhotoViewer> {
  late final _pages = PageController(initialPage: widget.initial);
  late final List<Map<String, dynamic>> _photos = [...widget.photos];
  late int _index = widget.initial;
  bool _changed = false;

  /// Photos around the one shown, nearest first, still to be loaded ahead.
  var _ahead = <Map<String, dynamic>>[];
  int _loadingAhead = 0;

  /// How far ahead and back photos are loaded, and how many at once.
  static const _aheadRange = 5, _aheadAtOnce = 3;

  @override
  void initState() {
    super.initState();
    // After the photo shown has asked for itself.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadAround(_index);
    });
  }

  @override
  void dispose() {
    _ahead = [];
    _pages.dispose();
    super.dispose();
  }

  /// Loads the photos around [index] in the background, so that leafing through them
  /// waits for none; the next and the previous are made ready to show as well.
  void _loadAround(int index) {
    _ahead = [
      for (var step = 1; step <= _aheadRange; step++)
        for (final i in [index + step, index - step])
          if (i >= 0 && i < _photos.length) _photos[i],
    ];
    while (_loadingAhead < _aheadAtOnce && _ahead.isNotEmpty) {
      _loadNext();
    }
  }

  void _loadNext() {
    final photo = _ahead.removeAt(0);
    final neighbour = (_photos.indexOf(photo) - _index).abs() == 1;
    _loadingAhead++;
    _loadPhoto(SessionScope.of(context).api, photo[_familyKey] as String, photo['id'] as String, full: true)
        .then((bytes) {
          if (neighbour && mounted) return precacheImage(MemoryImage(bytes), context);
        })
        .catchError((Object _) {})
        .whenComplete(() {
          _loadingAhead--;
          if (mounted && _ahead.isNotEmpty) _loadNext();
        });
  }

  Map<String, dynamic> get _photo => _photos[_index];
  String get _family => _photo[_familyKey] as String;

  void _drop() {
    _changed = true;
    if (_photos.length == 1) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _photos.removeAt(_index);
      _index = _index.clamp(0, _photos.length - 1);
    });
  }

  Future<void> _delete() async {
    final api = SessionScope.of(context).api;
    final albums = (_photo['album_count'] as num?)?.toInt() ?? 0;
    if (!await confirm(
          context,
          'Foto löschen?',
          message: albums == 0
              ? null
              : albums == 1
              ? 'Es ist in einem Album und verschwindet auch dort.'
              : 'Es ist in $albums Alben und verschwindet auch dort.',
        ) ||
        !mounted) {
      return;
    }
    if (await guarded(context, () => api.delete('${_photosPath(_family)}/mine/${_photo['id']}'))) _drop();
  }

  void _go(int step) {
    final to = _index + step;
    if (to < 0 || to >= _photos.length) return;
    _pages.animateToPage(to, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  Future<void> _info() async {
    final photo = _photo;
    final changed = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (_) => PhotoInfoScreen(familyId: _family, photoId: photo['id'] as String),
      ),
    );
    if (changed == null || !mounted) return;
    _changed = true;
    setState(() => photo.addAll(changed));
  }

  Future<void> _remove() async {
    final api = SessionScope.of(context).api;
    if (!await confirm(context, 'Aus dem Album nehmen?', action: 'Entfernen', message: 'In Meine Fotos bleibt es.') ||
        !mounted) {
      return;
    }
    final path = '${_photosPath(_family)}/albums/${widget.album!['id']}/photos/${_photo['id']}';
    if (await guarded(context, () => api.delete(path))) _drop();
  }

  Future<void> _cover() async {
    final api = SessionScope.of(context).api;
    final messenger = ScaffoldMessenger.of(context);
    final ok = await guarded(
      context,
      () => api.put('${_photosPath(_family)}/albums/${widget.album!['id']}/cover', {'photo_id': _photo['id']}),
    );
    if (!ok) return;
    _changed = true;
    messenger.showSnackBar(const SnackBar(content: Text('Ist jetzt das Titelbild.')));
  }

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    final taken = _takenAt(_photo);
    final owner = _photo['owner_name'] as String? ?? '';
    final description = _photo['description'] as String? ?? '';
    // Phones swipe; elsewhere there are arrows to click.
    final touch =
        !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(taken == null ? '' : '${dateFormat.format(taken)}, ${timeFormat.format(taken)}'),
              if (album != null && owner.isNotEmpty) Text(owner, style: const TextStyle(fontSize: 13)),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'Herunterladen',
              icon: const Icon(Icons.download),
              onPressed: () => _download(context, _family, _photo['id'] as String),
            ),
            SendPictureButton(
              key: ValueKey('send-${_photo['id']}'),
              name: _photo['name'] as String? ?? 'foto.jpg',
              preview: PhotoImage(familyId: _family, photoId: _photo['id'] as String),
              source: {'photo_id': _photo['id'], 'family_id': _family},
              load: (api) => api.getBytes('${_photosPath(_family)}/images/${_photo['id']}'),
            ),
            PopupMenuButton<String>(
              key: const Key('photo-menu'),
              onSelected: (value) => switch (value) {
                'info' => _info(),
                'delete' => _delete(),
                'cover' => _cover(),
                _ => _remove(),
              },
              itemBuilder: (context) => [
                const PopupMenuItem(
                  key: Key('photo-info'),
                  value: 'info',
                  child: ListTile(leading: Icon(Icons.info_outline), title: Text('Infos')),
                ),
                if (album == null)
                  const PopupMenuItem(
                    key: Key('photo-delete'),
                    value: 'delete',
                    child: ListTile(leading: Icon(Icons.delete_outline), title: Text('Löschen')),
                  ),
                if (album != null && album['can_edit'] == true)
                  const PopupMenuItem(
                    value: 'cover',
                    child: ListTile(leading: Icon(Icons.image_outlined), title: Text('Als Titelbild')),
                  ),
                if (album != null && _photo['can_remove'] == true)
                  const PopupMenuItem(
                    value: 'remove',
                    child: ListTile(leading: Icon(Icons.remove_circle_outline), title: Text('Aus dem Album nehmen')),
                  ),
              ],
            ),
          ],
        ),
        body: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _go(-1),
            const SingleActivator(LogicalKeyboardKey.arrowRight): () => _go(1),
          },
          child: Focus(
            autofocus: true,
            child: Stack(
              children: [
                _pageView(),
                if (description.isNotEmpty)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: Container(
                        key: const Key('photo-description'),
                        color: Colors.black54,
                        padding: EdgeInsets.fromLTRB(16, 10, 16, 10 + MediaQuery.paddingOf(context).bottom),
                        child: Text(description, style: const TextStyle(color: Colors.white)),
                      ),
                    ),
                  ),
                if (!touch && _index > 0)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: _arrow(const Key('photo-previous'), Icons.chevron_left, 'Vorheriges Foto', () => _go(-1)),
                  ),
                if (!touch && _index < _photos.length - 1)
                  Align(
                    alignment: Alignment.centerRight,
                    child: _arrow(const Key('photo-next'), Icons.chevron_right, 'Nächstes Foto', () => _go(1)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _arrow(Key key, IconData icon, String tooltip, VoidCallback onPressed) => Padding(
    padding: const EdgeInsets.all(8),
    child: IconButton.filled(
      key: key,
      tooltip: tooltip,
      style: IconButton.styleFrom(backgroundColor: Colors.black45, foregroundColor: Colors.white),
      iconSize: 32,
      icon: Icon(icon),
      onPressed: onPressed,
    ),
  );

  Widget _pageView() => PageView.builder(
    controller: _pages,
    itemCount: _photos.length,
    onPageChanged: (index) {
      setState(() => _index = index);
      _loadAround(index);
    },
    itemBuilder: (context, index) {
      final photo = _photos[index];
      return InteractiveViewer(
        key: ValueKey('viewer-${photo['id']}'),
        maxScale: 5,
        child: Center(
          child: PhotoImage(
            familyId: photo[_familyKey] as String,
            photoId: photo['id'] as String,
            full: true,
            fit: BoxFit.contain,
          ),
        ),
      );
    },
  );
}
