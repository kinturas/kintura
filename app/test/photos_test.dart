import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kintura/circle_filter.dart';
import 'package:kintura/live_updates.dart';
import 'package:kintura/photo_cache.dart';
import 'package:kintura/screens/event_edit_screen.dart' show PickedFile;
import 'package:kintura/screens/chat_picker_screen.dart';
import 'package:kintura/screens/photos_screen.dart';
import 'package:share_plus/share_plus.dart';

import 'widget_test.dart' show FakeBackend, MemoryTokens, disposeApp, pumpApp;

Map<String, Object?> _photo(String id, String taken, {int albums = 0}) => {
  'id': id,
  'name': '$id.jpg',
  'taken_at': taken,
  'width': 40,
  'height': 30,
  'album_count': albums,
};

Map<String, Object?> _album(String id, String name, {bool canWrite = true, bool canEdit = true, String cover = ''}) => {
  'id': id,
  'name': name,
  'created_by': 'u1',
  'assignees_all': true,
  'writers_all': true,
  'assignee_ids': <String>[],
  'writer_ids': <String>[],
  'visibility': 'participants',
  'sort_order': 'asc',
  'category_id': '',
  'photo_count': cover.isEmpty ? 0 : 1,
  'cover_id': cover,
  'can_edit': canEdit,
  'can_write': canWrite,
};

Future<void> _openPhotos(WidgetTester tester, FakeBackend backend) async {
  await pumpApp(tester, backend, MemoryTokens()..token = 't1');
  await tester.tap(find.text('Fotos'));
  await tester.pumpAndSettle();
}

Future<void> _openAlbums(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('photos-tab-albums')));
  await tester.pumpAndSettle();
}

void main() {
  tearDown(() => pickPhotos = () async => const []);
  // Photos loaded in one test belong to its clock, which is gone in the next.
  setUp(photoCache.clear);

  testWidgets('die Kachel steht gleich nach Einkaufen', (tester) async {
    await pumpApp(tester, FakeBackend(), MemoryTokens()..token = 't1');
    final cards = tester.widgetList<Card>(find.byType(Card)).toList();
    int indexOf(String title) => cards.indexWhere(
      (card) => find.descendant(of: find.byWidget(card), matching: find.text(title)).evaluate().isNotEmpty,
    );
    expect(indexOf('Fotos'), indexOf('Einkaufen') + 1);
    expect(
      find.descendant(of: find.byWidget(cards[indexOf('Fotos')]), matching: find.text('Kommt bald')),
      findsNothing,
    );
    await disposeApp(tester);
  });

  testWidgets('Meine Fotos, die neuesten oben, hochladen über den Dialog', (tester) async {
    final backend = FakeBackend()
      ..myPhotos = [_photo('p2', '2024-07-20T10:00:00'), _photo('p1', '2019-05-01T10:00:00')];
    await _openPhotos(tester, backend);
    expect(find.text('Meine Fotos'), findsOneWidget);
    expect(find.text('Alben'), findsOneWidget);
    final first = tester.getTopLeft(find.byKey(const ValueKey('photo-p2')));
    final second = tester.getTopLeft(find.byKey(const ValueKey('photo-p1')));
    expect(first.dx, lessThan(second.dx));

    pickPhotos = () async => [PickedFile('a.jpg', Uint8List(10)), PickedFile('b.jpg', Uint8List(10))];
    await tester.tap(find.byKey(const Key('photos-upload')));
    await tester.pumpAndSettle();
    // All went well: the dialog closes by itself.
    expect(find.byKey(const Key('photo-upload-dialog')), findsNothing);
    expect(backend.myPhotos, hasLength(4));
    expect(find.byKey(const ValueKey('photo-p10')), findsOneWidget);
    expect(find.byKey(const ValueKey('photo-p20')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('ein Foto in Alben warnt vor dem Löschen', (tester) async {
    final backend = FakeBackend()..myPhotos = [_photo('p1', '2024-07-20T10:00:00', albums: 2)];
    await _openPhotos(tester, backend);
    await tester.tap(find.byKey(const ValueKey('photo-p1')));
    await tester.pumpAndSettle();
    expect(find.text('20.07.2024, 10:00'), findsOneWidget);
    await tester.tap(find.byKey(const Key('photo-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('photo-delete')));
    await tester.pumpAndSettle();
    expect(find.text('Es ist in 2 Alben und verschwindet auch dort.'), findsOneWidget);
    await tester.tap(find.text('Löschen').last);
    await tester.pumpAndSettle();
    expect(backend.photoWrites.containsKey('DELETE /mine/p1'), isTrue);
    expect(find.byKey(const ValueKey('photo-p1')), findsNothing);
    await disposeApp(tester);
  });

  testWidgets('Infos zeigen Kamera, Datei und Ort; Beschreibung und Datum lassen sich ändern', (tester) async {
    final backend = FakeBackend()
      ..myPhotos = [_photo('p1', '2024-07-14T18:30:05')]
      ..photoInfo = {
        'p1': {
          'camera': 'Canon EOS R6',
          'lens': 'RF50mm F1.8 STM',
          'f_number': 2.8,
          'exposure': 0.004,
          'iso': 400,
          'focal_length': 50,
          'latitude': 48.14,
          'longitude': 11.575,
          'altitude': 519.0,
        },
      };
    await _openPhotos(tester, backend);
    await tester.tap(find.byKey(const ValueKey('photo-p1')));
    await tester.pumpAndSettle();
    // The download stays outside the menu.
    expect(find.byTooltip('Herunterladen'), findsOneWidget);
    await tester.tap(find.byKey(const Key('photo-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('photo-info')));
    await tester.pumpAndSettle();

    expect(find.text('Canon EOS R6'), findsOneWidget);
    expect(find.text('RF50mm F1.8 STM'), findsOneWidget);
    expect(find.text('f/2,8 · 1/250 s · ISO 400 · 50 mm'), findsOneWidget);
    expect(find.text('p1.jpg'), findsOneWidget);
    expect(find.text('2,4 MB · 4032 × 3024 (12,2 MP) · JPEG'), findsOneWidget);
    expect(find.text('48,14000° N, 11,57500° O'), findsOneWidget);
    expect(find.text('Ort · 519 m über dem Meer'), findsOneWidget);
    expect(find.byKey(const Key('place-map')), findsOneWidget);
    expect(find.text('14.07.2024, 18:30'), findsOneWidget);
    // Nothing changed, nothing to save.
    expect(tester.widget<TextButton>(find.byKey(const Key('photo-info-save'))).onPressed, isNull);

    await tester.enterText(find.byKey(const Key('photo-info-description')), 'Am See');
    await tester.tap(find.byKey(const Key('photo-info-taken')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('20'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('20.07.2024, 18:30'), findsOneWidget);
    await tester.tap(find.byKey(const Key('photo-info-save')));
    await tester.pumpAndSettle();
    expect(backend.photoWrites['PUT /images/p1'], {'description': 'Am See', 'taken_at': '2024-07-20T18:30:05'});
    // Back in the viewer, with the new description and date.
    expect(find.text('Am See'), findsOneWidget);
    expect(find.text('20.07.2024, 18:30'), findsOneWidget);
    await disposeApp(tester);
  });

  testWidgets('im geöffneten Foto mit Pfeiltasten und Pfeilen blättern', (tester) async {
    final backend = FakeBackend()
      ..myPhotos = [_photo('p2', '2024-07-21T10:00:00'), _photo('p1', '2024-07-20T10:00:00')];
    await _openPhotos(tester, backend);
    await tester.tap(find.byKey(const ValueKey('photo-p2')));
    await tester.pumpAndSettle();
    expect(find.text('21.07.2024, 10:00'), findsOneWidget);
    // Phones swipe; there are no arrows.
    expect(find.byKey(const Key('photo-next')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('20.07.2024, 10:00'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('21.07.2024, 10:00'), findsOneWidget);
    await tester.fling(find.byKey(const ValueKey('viewer-p2')), const Offset(-400, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.text('20.07.2024, 10:00'), findsOneWidget);
    await disposeApp(tester);
  });

  testWidgets('ein Foto kommt so groß wie der Bildschirm, die nächsten 5 im Voraus', (tester) async {
    final backend = FakeBackend()
      ..myPhotos = [
        for (var i = 0; i < 30; i++) _photo('q$i', '2024-07-${(30 - i).toString().padLeft(2, '0')}T10:00:00'),
      ];
    await _openPhotos(tester, backend);
    await tester.tap(find.byKey(const ValueKey('photo-q0')));
    await tester.pumpAndSettle();
    final views = {
      for (final read in backend.photoReads)
        if (RegExp(r'^/images/(\w+)/display$').firstMatch(read) case final m?) m.group(1),
    };
    expect(views, {for (var i = 0; i <= 5; i++) 'q$i'});
    // The photo itself only through the download.
    expect(backend.photoReads.where((read) => RegExp(r'^/images/\w+$').hasMatch(read)), isEmpty);
    await disposeApp(tester);
  });

  testWidgets('ohne großes Bild das Vorschaubild, bis der Server meldet, dass es da ist', (tester) async {
    final backend = FakeBackend()
      ..myPhotos = [_photo('p1', '2024-07-20T10:00:00')]
      ..pendingDisplays.add('p1');
    final session = await pumpApp(tester, backend, MemoryTokens()..token = 't1');
    await tester.tap(find.text('Fotos'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photo-p1')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
    final asked = backend.photoReads.where((read) => read == '/images/p1/display').length;
    expect(asked, 1);

    backend.pendingDisplays.clear();
    // Another photo's news changes nothing.
    session.live.emit(const LiveEvent('f1', 'photo-view', photo: 'p9'));
    await tester.pump();
    expect(backend.photoReads.where((read) => read == '/images/p1/display').length, asked);
    session.live.emit(const LiveEvent('f1', 'photo-view', photo: 'p1'));
    await tester.pump();
    await tester.pump();
    expect(backend.photoReads.where((read) => read == '/images/p1/display').length, asked + 1);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await disposeApp(tester);
  });

  testWidgets('Senden: als Kopie in einen Chat, oder teilen mit anderen Apps', (tester) async {
    final backend = FakeBackend()
      ..myPhotos = [_photo('p1', '2024-07-20T10:00:00')]
      ..chats = [
        {'id': 'c1', 'family_id': 'f1', 'kind': 'group', 'name': 'Urlaub', 'color': '', 'can_write': true},
        {'id': 'c2', 'family_id': 'f1', 'kind': 'group', 'name': 'Nur lesen', 'color': '', 'can_write': false},
      ];
    final shared = <ShareParams>[];
    final realShare = sharePicture;
    sharePicture = (params) async => shared.add(params);
    addTearDown(() => sharePicture = realShare);
    await _openPhotos(tester, backend);
    await tester.tap(find.byKey(const ValueKey('photo-p1')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('photo-send')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('photo-send-chat')));
    await tester.pumpAndSettle();
    expect(find.text('Foto senden an'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-pick-c2')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('chat-pick-c1')));
    await tester.pumpAndSettle();
    expect(find.text('Foto an „Urlaub“ senden?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Senden'));
    await tester.pumpAndSettle();
    expect(backend.writes['POST photos'], {'photo_id': 'p1', 'family_id': 'f1'});
    expect(find.text('An „Urlaub“ gesendet.'), findsOneWidget);
    expect(find.text('Foto senden an'), findsNothing);
    // The chat opens; back leads to the photo.
    expect(find.byKey(const Key('chat-input')), findsOneWidget);
    Navigator.of(tester.element(find.byKey(const Key('chat-input')))).pop();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('photo-send')), findsOneWidget);

    // Shared is the photo itself, not the version for the screen.
    backend.photoReads.clear();
    await tester.tap(find.byKey(const Key('photo-send')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('photo-share')));
    await tester.pumpAndSettle();
    expect(backend.photoReads, ['/images/p1']);
    expect(shared.single.fileNameOverrides, ['p1.jpg']);
    expect(shared.single.files!.single.mimeType, 'image/jpeg');
    await disposeApp(tester);
  });

  testWidgets('am Computer Pfeile links und rechts', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final backend = FakeBackend()
      ..myPhotos = [_photo('p2', '2024-07-21T10:00:00'), _photo('p1', '2024-07-20T10:00:00')];
    await _openPhotos(tester, backend);
    await tester.tap(find.byKey(const ValueKey('photo-p2')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('photo-previous')), findsNothing);
    await tester.tap(find.byKey(const Key('photo-next')));
    await tester.pumpAndSettle();
    expect(find.text('20.07.2024, 10:00'), findsOneWidget);
    expect(find.byKey(const Key('photo-next')), findsNothing);
    await tester.tap(find.byKey(const Key('photo-previous')));
    await tester.pumpAndSettle();
    expect(find.text('21.07.2024, 10:00'), findsOneWidget);
    await disposeApp(tester);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Alben als Kacheln, ein neues mit Titel, Sortierung und Schreibrechten', (tester) async {
    final backend = FakeBackend()
      ..myPhotos = [_photo('p1', '2024-07-20T10:00:00')]
      ..albums = [_album('al1', 'Urlaub', cover: 'p1')];
    await _openPhotos(tester, backend);
    await _openAlbums(tester);
    expect(find.descendant(of: find.byKey(const ValueKey('album-al1')), matching: find.text('Urlaub')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('album-al1')), matching: find.text('1 Foto')), findsOneWidget);
    expect(find.byKey(const ValueKey('cover-p1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('photos-new-album')));
    await tester.pumpAndSettle();
    expect(find.text('Farbe'), findsNothing);
    await tester.enterText(find.byKey(const Key('album-form-name')), 'Sommer');
    await tester.tap(find.text('Absteigend'));
    await tester.tap(find.byKey(const ValueKey('album-form-member-u3')));
    await tester.pumpAndSettle();
    // Only who it concerns may be chosen to add.
    expect(find.byKey(const ValueKey('album-form-writer-u2')), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('album-form-writer-u3')));
    await tester.tap(find.byKey(const ValueKey('album-form-writer-u3')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('album-form-writer-u3')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('album-form-save')));
    await tester.pumpAndSettle();
    expect(backend.photoWrites['POST /albums'], {
      'name': 'Sommer',
      'sort_order': 'desc',
      'assignees_all': false,
      'assignee_ids': ['u3'],
      'writers_all': false,
      'writer_ids': <String>[],
      'visibility': 'participants',
      'category_id': '',
    });
    await disposeApp(tester);
  });

  testWidgets('ein Album nur für mich: unter Betrifft nur mich wählen', (tester) async {
    final backend = FakeBackend();
    await _openPhotos(tester, backend);
    await _openAlbums(tester);
    await tester.tap(find.byKey(const Key('photos-new-album')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('album-form-name')), 'Privat');
    await tester.tap(find.byKey(const ValueKey('album-form-member-u1')));
    await tester.pumpAndSettle();
    expect(find.text('Nur für dich: andere sehen das Album nicht.'), findsOneWidget);
    // Always in: tapped again, it stays.
    await tester.tap(find.byKey(const ValueKey('album-form-member-u1')));
    await tester.pumpAndSettle();
    expect(find.text('Nur für dich: andere sehen das Album nicht.'), findsOneWidget);
    // With someone else, it is no longer one's own only.
    await tester.tap(find.byKey(const ValueKey('album-form-member-u3')));
    await tester.pumpAndSettle();
    expect(find.text('Wer das Album anlegt, gehört immer dazu.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('album-form-member-u3')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('album-form-save')));
    await tester.pumpAndSettle();
    final body = backend.photoWrites['POST /albums'] as Map;
    expect(body['assignees_all'], false);
    expect(body['assignee_ids'], <String>[]);
    await disposeApp(tester);
  });

  testWidgets('im Album mit + aus meinen Fotos wählen oder hochladen', (tester) async {
    final backend = FakeBackend()
      ..myPhotos = [_photo('p2', '2024-07-21T10:00:00'), _photo('p1', '2024-07-20T10:00:00')]
      ..albums = [_album('al1', 'Urlaub')]
      ..albumPhotos = {
        'al1': [
          {..._photo('p1', '2024-07-20T10:00:00'), 'user_id': 'u1', 'owner_name': 'Anna', 'can_remove': true},
        ],
      };
    await _openPhotos(tester, backend);
    await _openAlbums(tester);
    await tester.tap(find.byKey(const ValueKey('album-al1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('photo-p1')), findsOneWidget);
    // Who added it, on the tile.
    expect(
      find.descendant(of: find.byKey(const ValueKey('photo-owner-p1')), matching: find.text('Anna')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('album-add')));
    await tester.pumpAndSettle();
    expect(find.text('Fotos hochladen'), findsOneWidget);
    await tester.tap(find.text('Aus meinen Fotos'));
    await tester.pumpAndSettle();
    // Among one's own photos, no names.
    expect(find.byKey(const ValueKey('photo-owner-p1')), findsNothing);
    // What is in the album is ticked; tapping toggles.
    expect(find.byKey(const ValueKey('photo-check-p1-true')), findsOneWidget);
    expect(find.byKey(const ValueKey('photo-check-p2-false')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo-p2')));
    await tester.tap(find.byKey(const ValueKey('photo-p1')));
    await tester.pumpAndSettle();
    expect(find.text('1 ausgewählt'), findsOneWidget);
    await tester.tap(find.byKey(const Key('choose-photos-save')));
    await tester.pumpAndSettle();
    expect(backend.photoWrites['PUT /albums/al1/mine'], {
      'photo_ids': ['p2'],
    });

    pickPhotos = () async => [PickedFile('c.jpg', Uint8List(10))];
    await tester.tap(find.byKey(const Key('album-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fotos hochladen'));
    await tester.pumpAndSettle();
    expect(backend.photoWrites.containsKey('POST /mine?album=al1'), isTrue);
    await disposeApp(tester);
  });

  testWidgets('ohne Schreibrecht kein +, ohne Bearbeitungsrecht kein Stift', (tester) async {
    final backend = FakeBackend()..albums = [_album('al1', 'Urlaub', canWrite: false, canEdit: false)];
    await _openPhotos(tester, backend);
    await _openAlbums(tester);
    await tester.tap(find.byKey(const ValueKey('album-al1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('album-add')), findsNothing);
    expect(find.byKey(const Key('album-edit')), findsNothing);
    await disposeApp(tester);
  });

  testWidgets('mit mehreren Kreisen der gemeinsame Kreisfilter', (tester) async {
    addTearDown(() => allCircles.value = true);
    final backend = FakeBackend()
      ..extraFamilies.add({
        'id': 'f2',
        'name': 'Kegelclub',
        'type': 'friends',
        'role': 'user',
        'is_admin': false,
        'color': '',
        'family_color': '#7B4FB0',
      })
      ..myPhotos = [_photo('p1', '2024-07-20T10:00:00')];
    await _openPhotos(tester, backend);
    expect(find.byKey(const Key('photos-filter')), findsOneWidget);
    // f2 does not load here: the circle in view still shows, with its label.
    expect(find.byKey(const ValueKey('photo-p1')), findsOneWidget);
    expect(find.byKey(const ValueKey('circle-f1')), findsOneWidget);
    await tester.tap(find.byKey(const Key('photos-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<bool>, 'Nur Müller'));
    await tester.pumpAndSettle();
    expect(allCircles.value, isFalse);
    expect(find.byKey(const ValueKey('circle-f1')), findsNothing);
    await disposeApp(tester);
  });
}
