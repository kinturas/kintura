import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kintura/circle_filter.dart';
import 'package:kintura/shopping/shopping_catalog.dart';
import 'package:kintura/offline_cache.dart';
import 'package:kintura/shopping/shopping_icons.dart';
import 'package:kintura/shopping/shopping_outbox.dart';

import 'widget_test.dart' show FakeBackend, MemoryTokens, disposeApp, pumpApp;

Future<void> _openList(WidgetTester tester) async {
  await tester.tap(find.text('Einkaufen'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Wocheneinkauf'));
  await tester.pumpAndSettle();
}

Finder _tile(String name) => find.byKey(ValueKey('article-$name'));

Finder get _list => find.descendant(of: find.byType(RefreshIndicator), matching: find.byType(Scrollable)).first;

void main() {
  group('Katalog', () {
    test('jedes Symbol lässt sich zeichnen und jeder Artikel hat eins', () {
      for (final entry in shoppingIcons.entries) {
        expect(() => parseIconPath(entry.value), returnsNormally, reason: entry.key);
        expect(parseIconPath(entry.value).getBounds().isEmpty, isFalse, reason: entry.key);
      }
      for (final article in catalogArticles.values) {
        expect(shoppingIcons, contains(article.icon), reason: article.name);
        expect(shoppingCategories.map((c) => c.key), contains(article.category), reason: article.name);
      }
    });

    test('die Suche findet den Text überall im Namen, Anfänge zuerst', () {
      final names = searchArticles(catalogArticles.values, 'Bi').map((a) => a.name).toList();
      expect(names.take(3), ['Bier', 'Binden', 'Birnen']);
      expect(names, containsAll(['Kohlrabi', 'Kürbis', 'Glühbirne']));
      expect(searchArticles(catalogArticles.values, 'strasse'), isEmpty);
      expect(searchArticles(catalogArticles.values, 'süssk').single.name, 'Süßkartoffeln');
    });

    test('eigene Artikel beginnen groß und überschreiben den Katalog nicht', () {
      expect(capitalizedName('  bi  saft '), 'Bi saft');
      expect(capitalizedName('übertopf'), 'Übertopf');
      final articles = mergeArticles([
        {'name': 'Milch', 'custom': false, 'icon': 'water', 'category': ''},
        {'name': 'Übertopf', 'custom': true, 'icon': '', 'category': 'eigene'},
      ]);
      expect(articles['Milch']!.icon, 'water');
      expect(articles['Milch']!.category, 'milch_kaese');
      expect(articles['Übertopf']!.custom, isTrue);
    });
  });

  group('Einkaufen', () {
    testWidgets('zeigt die Listen mit einem Knopf für eine neue am Ende', (tester) async {
      final backend = FakeBackend();
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      expect(find.text('Wocheneinkauf'), findsOneWidget);
      expect(find.text('1 Artikel offen · für alle sichtbar'), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(const Key('shopping-new-list'))).dy,
        greaterThan(tester.getBottomLeft(find.text('Wocheneinkauf')).dy),
      );

      await tester.tap(find.byKey(const Key('shopping-new-list')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('shopping-list-name')), 'Baumarkt');
      await tester.tap(find.text('Ben'));
      // For the people it concerns unless chosen otherwise.
      expect(find.text('Betrifft'), findsOneWidget);
      expect(find.text('Jeden (lesend)'), findsOneWidget);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      expect(backend.writes['POST lists'], {
        'name': 'Baumarkt',
        'color': '',
        'assignees_all': false,
        'assignee_ids': ['u2'],
        'visibility': 'participants',
        'category_id': '',
        'due_date': '',
      });
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    });

    testWidgets('Tippen hakt ab, legt wieder auf die Liste und legt aus der Suche eigene Artikel an', (tester) async {
      final backend = FakeBackend();
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await _openList(tester);

      // Open on the list, done among the recent ones.
      expect(find.text('Zuletzt verwendet'), findsOneWidget);
      expect(find.descendant(of: _tile('Milch'), matching: find.text('2 l')), findsOneWidget);
      expect(find.descendant(of: _tile('Milch'), matching: find.byIcon(Icons.priority_high)), findsOneWidget);
      await tester.tap(_tile('Milch'));
      await tester.pumpAndSettle();
      // Checked off by name, which touches nothing else others may have noted.
      expect(backend.writes['POST lists/s1/items/check'], {'name': 'Milch'});
      expect(backend.writes.containsKey('PUT items/i1'), isFalse);
      await tester.tap(_tile('Brot').first);
      await tester.pumpAndSettle();
      expect(backend.writes['POST lists/s1/items'], {'name': 'Brot'});

      await tester.enterText(find.byKey(const Key('shopping-search')), 'Bi');
      await tester.pumpAndSettle();
      for (final name in ['Birnen', 'Bier', 'Binden', 'Kohlrabi', 'Kürbis', 'Glühbirne']) {
        expect(_tile(name), findsOneWidget, reason: name);
      }
      expect(
        find.descendant(of: find.byKey(const Key('shopping-own-article')), matching: find.text('Bi')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('shopping-own-article')));
      await tester.pumpAndSettle();
      expect(backend.writes['POST articles'], {'name': 'Bi'});
      expect(backend.writes['POST lists/s1/items'], {'name': 'Bi'});
      expect(find.byKey(const Key('shopping-search')), findsOneWidget);
      expect(_tile('Bi'), findsOneWidget);

      // Typed in small letters, an own article starts with a capital.
      await tester.enterText(find.byKey(const Key('shopping-search')), 'übertopf');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(backend.writes['POST articles'], {'name': 'Übertopf'});
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    });

    testWidgets('die Kategorien klappen auf und legen Artikel auf die Liste', (tester) async {
      final backend = FakeBackend();
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await _openList(tester);
      expect(_tile('Bananen'), findsNothing);
      await tester.scrollUntilVisible(find.text('Obst & Gemüse'), 200, scrollable: _list);
      await tester.tap(find.text('Obst & Gemüse'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(_tile('Bananen'), 200, scrollable: _list);
      await tester.tap(_tile('Bananen'));
      await tester.pumpAndSettle();
      expect(backend.writes['POST lists/s1/items'], {'name': 'Bananen'});
      await disposeApp(tester);
    });

    testWidgets('langes Drücken öffnet den Artikel mit einem Feld für Menge und Beschreibung', (tester) async {
      final backend = FakeBackend();
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await _openList(tester);
      await tester.longPress(_tile('Milch'));
      await tester.pumpAndSettle();
      expect(find.text('Auf „Wocheneinkauf“'), findsOneWidget);
      expect(find.byTooltip('Artikel löschen'), findsNothing);
      // The icon of an article from the catalog stays as it is.
      expect(find.byKey(const Key('article-icon')), findsNothing);
      expect(find.text('Symbol ändern'), findsNothing);

      await tester.enterText(find.byKey(const Key('article-detail')), '3 l, laktosefrei');
      await tester.tap(find.byKey(const Key('urgency-offer')));
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();

      expect(backend.writes['PUT articles'], isNull);
      expect(backend.writes['PUT items/i1'], {
        'amount': '3 l, laktosefrei',
        'note': '',
        'urgency': 'offer',
        'done': false,
        'list_id': 's1',
      });
      expect(find.byKey(const Key('shopping-search')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    });

    testWidgets('zurück mit Änderungen fragt nach', (tester) async {
      final backend = FakeBackend();
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await _openList(tester);

      // Without changes it just goes back.
      await tester.longPress(_tile('Milch'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Änderungen speichern?'), findsNothing);
      expect(find.byKey(const Key('shopping-search')), findsOneWidget);

      await tester.longPress(_tile('Milch'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('article-detail')), '1 l');
      await tester.pump();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Änderungen speichern?'), findsOneWidget);
      await tester.tap(find.text('Weiter bearbeiten'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('article-detail')), findsOneWidget);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Verwerfen'));
      await tester.pumpAndSettle();
      expect(backend.writes['PUT items/i1'], isNull);
      expect(find.byKey(const Key('shopping-search')), findsOneWidget);

      await tester.longPress(_tile('Milch'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('article-detail')), '1 l');
      await tester.pump();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
      await tester.pumpAndSettle();
      expect((backend.writes['PUT items/i1'] as Map)['amount'], '1 l');
      expect(find.byKey(const Key('shopping-search')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    });

    testWidgets('eigene Artikel bekommen ein Symbol aus der Suche nach Artikelnamen', (tester) async {
      final backend = FakeBackend()
        ..shoppingArticles = [
          {'name': 'Übertopf', 'custom': true, 'icon': '', 'category': 'eigene'},
        ];
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await _openList(tester);
      await tester.enterText(find.byKey(const Key('shopping-search')), 'Übert');
      await tester.pumpAndSettle();
      await tester.longPress(_tile('Übertopf'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('article-icon')));
      await tester.pumpAndSettle();
      expect(find.text('Symbol wählen'), findsOneWidget);
      expect(find.byKey(const Key('icon-letter')), findsOneWidget);

      await tester.enterText(find.byKey(const Key('icon-search')), 'milc');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('icon-milk')), findsOneWidget);
      expect(find.byKey(const Key('icon-apple')), findsNothing);
      await tester.enterText(find.byKey(const Key('icon-search')), 'xyzq');
      await tester.pumpAndSettle();
      expect(find.text('Kein Symbol gefunden. Versuche ein anderes Wort.'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('icon-search')), 'milc');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('icon-milk')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      expect(backend.writes['PUT articles'], {'name': 'Übertopf', 'icon': 'milk', 'category': 'eigene'});
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    });

    testWidgets('eigene Artikel lassen sich löschen', (tester) async {
      final backend = FakeBackend()
        ..shoppingArticles = [
          {'name': 'Übertopf', 'custom': true, 'icon': '', 'category': 'eigene'},
        ];
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await _openList(tester);
      await tester.scrollUntilVisible(find.text('Eigene Artikel'), 200, scrollable: _list);
      await tester.tap(find.text('Eigene Artikel'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(_tile('Übertopf'), 200, scrollable: _list);
      await tester.longPress(_tile('Übertopf'));
      await tester.pumpAndSettle();
      expect(find.text('Nicht auf der Liste'), findsOneWidget);
      await tester.tap(find.byTooltip('Artikel löschen'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Löschen'));
      await tester.pumpAndSettle();
      expect(backend.writes['DELETE articles'], {'name': 'Übertopf'});
      await disposeApp(tester);
    });

    testWidgets('Reste gelöschter Artikel sind eigene Artikel, auf der Liste lassen sie sich nicht löschen', (
      tester,
    ) async {
      final backend = FakeBackend();
      // Deleted before deleting took its entries along: only "Zuletzt verwendet" knows it.
      backend.shoppingItems.add({
        'id': 'i9',
        'name': 'Gartenschlauch',
        'amount': '',
        'note': '',
        'urgency': '',
        'done': true,
        'photo_ids': <String>[],
      });
      backend.shoppingItems.add({
        'id': 'i10',
        'name': 'Blumenerde extra',
        'amount': '',
        'note': '',
        'urgency': '',
        'done': false,
        'photo_ids': <String>[],
      });
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await _openList(tester);
      await tester.scrollUntilVisible(find.text('Eigene Artikel'), 200, scrollable: _list);
      // The last category.
      expect(shoppingCategories.last.label, 'Eigene Artikel');
      await tester.tap(find.text('Eigene Artikel'));
      await tester.pumpAndSettle();

      // Open on the list: it stays.
      await tester.longPress(_tile('Blumenerde extra').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Artikel löschen'));
      await tester.pumpAndSettle();
      expect(find.textContaining('steht auf der Liste'), findsOneWidget);
      expect(backend.writes.containsKey('DELETE articles'), isFalse);
      await tester.state<NavigatorState>(find.byType(Navigator).last).maybePop();
      await tester.pumpAndSettle();

      await tester.longPress(_tile('Gartenschlauch').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Artikel löschen'));
      await tester.pumpAndSettle();
      expect(find.textContaining('ganz gelöscht'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Löschen'));
      await tester.pumpAndSettle();
      expect(backend.writes['DELETE articles'], {'name': 'Gartenschlauch'});
      await disposeApp(tester);
    });

    testWidgets('eine Liste, die einen nicht betrifft, ist nur zum Ansehen', (tester) async {
      final backend = FakeBackend();
      backend.shoppingLists.first
        ..['can_write'] = false
        ..['can_edit'] = false
        ..['visibility'] = 'all';
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      expect(find.textContaining('nur lesend'), findsOneWidget);
      expect(find.byTooltip('Liste bearbeiten'), findsNothing);
      await tester.tap(find.text('Wocheneinkauf'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shopping-read-only')), findsOneWidget);
      expect(find.byKey(const Key('shopping-search')), findsNothing);
      expect(find.text('Zuletzt verwendet'), findsNothing);
      expect(find.text('Obst & Gemüse'), findsNothing);
      await tester.tap(_tile('Milch'));
      await tester.longPress(_tile('Milch'));
      await tester.pumpAndSettle();
      expect(backend.writes, isEmpty);
      expect(find.byKey(const Key('article-detail')), findsNothing);
      expect(find.textContaining('Diese Liste kannst du nur ansehen.'), findsWidgets);
      await disposeApp(tester);
    });

    testWidgets('zurück: aus der Liste aufs Dashboard, aus allen Listen in die Liste', (tester) async {
      final backend = FakeBackend();
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      // Never chosen one: all lists, and back from there is the dashboard.
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shopping-new-list')), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Hallo Anna'), findsOneWidget);

      // Chosen from all lists: back from the list is the dashboard, not all lists.
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Wocheneinkauf'));
      await tester.pumpAndSettle();
      expect(backend.shoppingLast, 's1');
      expect(find.byKey(const Key('shopping-search')), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Hallo Anna'), findsOneWidget);

      // From now on straight into the list; all lists and back is the list again.
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shopping-search')), findsOneWidget);
      await tester.tap(find.byKey(const Key('shopping-all-lists')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shopping-new-list')), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shopping-search')), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Hallo Anna'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    });

    testWidgets('in der Liste lässt sie sich bearbeiten, mit Kategorie und Fälligkeit', (tester) async {
      final backend = FakeBackend()..shoppingLast = 's1';
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      final edit = find.byKey(const Key('shopping-edit-list'));
      final all = find.byKey(const Key('shopping-all-lists'));
      // Edit left of the button for all lists.
      expect(tester.getCenter(edit).dx, lessThan(tester.getCenter(all).dx));

      await tester.tap(edit);
      await tester.pumpAndSettle();
      expect(find.text('Kategorie'), findsOneWidget);
      expect(find.text('Fällig am'), findsOneWidget);
      await tester.tap(find.byKey(const Key('shopping-list-category')));
      await tester.pumpAndSettle();
      final category = find.byType(DropdownMenuItem<String>).last;
      final name = tester.widget<Text>(find.descendant(of: category, matching: find.byType(Text)).last).data;
      await tester.tap(category);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      final body = backend.writes['PUT lists/s1'] as Map;
      expect(body['category_id'], isNotEmpty, reason: name);
      expect(body['due_date'], '');
      // Back in the list.
      expect(find.byKey(const Key('shopping-search')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    });

    testWidgets('ohne Bearbeitungsrecht kein Stift', (tester) async {
      final backend = FakeBackend()..shoppingLast = 's1';
      backend.shoppingLists.first['can_edit'] = false;
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shopping-edit-list')), findsNothing);
      expect(find.byKey(const Key('shopping-all-lists')), findsOneWidget);
      await disposeApp(tester);
    });

    testWidgets('mit mehreren Kreisen alle Listen mit ihrem Kreis, der Filter gilt auch in Aktuelles und Nachrichten', (
      tester,
    ) async {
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
        ..otherShoppingLists = {
          'f2': [
            {...FakeBackend().shoppingLists.first, 'id': 's9', 'name': 'Vereinsheim'},
          ],
        };
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      expect(find.text('Wocheneinkauf'), findsOneWidget);
      expect(find.text('Vereinsheim'), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(const ValueKey('shopping-card-f2-s9')), matching: find.text('Kegelclub')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(const ValueKey('shopping-card-f1-s1')), matching: find.text('Müller')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('shopping-filter')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckedPopupMenuItem<bool>, 'Nur Müller'));
      await tester.pumpAndSettle();
      expect(allCircles.value, isFalse);
      expect(find.text('Vereinsheim'), findsNothing);
      expect(find.text('Wocheneinkauf'), findsOneWidget);
      expect(find.byKey(const ValueKey('circle-f1')), findsNothing);

      // The same choice in Aktuelles.
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Aktuelles'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('activities-filter')));
      await tester.pumpAndSettle();
      final checked = tester.widget<CheckedPopupMenuItem<bool>>(
        find.widgetWithText(CheckedPopupMenuItem<bool>, 'Nur Müller'),
      );
      expect(checked.checked, isTrue);
      await disposeApp(tester);
    });
  });

  group('Einkaufen offline', () {
    test('Änderungen bleiben gespeichert, je Artikel nur die letzte', () async {
      final store = MemoryOutboxStore();
      final outbox = ShoppingOutbox(store);
      await outbox.put(const ShoppingChange(family: 'f1', list: 's1', name: 'Milch', done: true));
      await outbox.put(const ShoppingChange(family: 'f1', list: 's1', name: 'Brot', done: false));
      await outbox.put(const ShoppingChange(family: 'f1', list: 's1', name: 'Milch', done: false));

      // As after closing the app.
      final again = ShoppingOutbox(store);
      expect([for (final c in again.changes.value) '${c.name} ${c.done}'], ['Brot false', 'Milch false']);
      expect(again.waitingFor('f1', 's1'), 2);
      expect(again.waitingFor('f1', 's2'), 0);

      final items = again.apply('f1', 's1', [
        {'id': 'i1', 'name': 'Milch', 'done': true},
      ]);
      expect([for (final i in items) '${i['name']} ${i['done']} ${i['id']}'], ['Milch false i1', 'Brot false ']);

      await again.clear();
      expect(ShoppingOutbox(store).changes.value, isEmpty);

      // A new article checked off again offline is still to be made.
      await again.put(const ShoppingChange(family: 'f1', list: 's1', name: 'Übertopf', done: false, newArticle: true));
      await again.put(const ShoppingChange(family: 'f1', list: 's1', name: 'Übertopf', done: true));
      final change = ShoppingOutbox(store).changes.value.single;
      expect((change.done, change.newArticle), (true, true));
      expect(again.newArticles('f1'), ['Übertopf']);
    });

    testWidgets('ohne Verbindung einen eigenen Artikel anlegen, mit Verbindung wird er gemacht', (tester) async {
      final backend = FakeBackend()..shoppingLast = 's1';
      final session = await pumpApp(tester, backend, MemoryTokens()..token = 't1', cache: MemoryResponseCache());
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();

      backend.down = true;
      await tester.enterText(find.byKey(const Key('shopping-search')), 'übertopf');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.textContaining('Speichern geht erst wieder'), findsNothing);
      expect(_tile('Übertopf'), findsOneWidget);
      expect(find.text('1 Änderung ist auf dem Gerät gespeichert und wartet auf Verbindung.'), findsOneWidget);

      // Loaded again from the device, it is still there.
      await tester.drag(_list, const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(_tile('Übertopf'), findsOneWidget);

      backend.down = false;
      await session.sync();
      await tester.pumpAndSettle();
      expect(backend.writes['POST articles'], {'name': 'Übertopf'});
      expect(backend.writes['POST lists/s1/items'], {'name': 'Übertopf'});
      expect(backend.shoppingArticles.map((a) => a['name']), ['Übertopf']);
      expect(find.byKey(const Key('shopping-waiting')), findsNothing);
      await disposeApp(tester);
    });

    testWidgets('Kommentare zur Liste: links neben Bearbeiten, eigene Seite, schreiben', (tester) async {
      final backend = FakeBackend()
        ..shoppingLast = 's1'
        ..shoppingComments.add({
          'id': 'c0',
          'body': 'Bitte den guten Käse',
          'created_at': '2026-11-22T09:00:00Z',
          'author_id': 'u2',
          'author_name': 'Ben',
        });
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      final comments = find.byKey(const Key('shopping-comments'));
      expect(tester.getCenter(comments).dx, lessThan(tester.getCenter(find.byKey(const Key('shopping-edit-list'))).dx));

      await tester.tap(comments);
      await tester.pumpAndSettle();
      expect(find.text('Kommentare: Wocheneinkauf'), findsOneWidget);
      expect(find.text('Bitte den guten Käse'), findsOneWidget);
      expect(find.textContaining('Ben · '), findsOneWidget);

      await tester.enterText(find.byKey(const Key('shopping-comment')), '  Mache ich  ');
      await tester.tap(find.byKey(const Key('shopping-comment-send')));
      await tester.pumpAndSettle();
      expect(backend.shoppingComments.last['body'], 'Mache ich');
      expect(find.text('Mache ich'), findsOneWidget);
      expect(find.textContaining('Anna · '), findsOneWidget);

      // Ben's has no menu here; one's own can be changed and deleted.
      expect(find.byKey(const ValueKey('comment-menu-c0')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('comment-menu-c2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bearbeiten').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('comment-edit')), 'Mache ich morgen');
      await tester.tap(find.byKey(const Key('comment-edit-save')));
      await tester.pumpAndSettle();
      expect(find.text('Mache ich morgen'), findsOneWidget);
      expect(find.textContaining('· bearbeitet'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('comment-menu-c2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Löschen').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Löschen'));
      await tester.pumpAndSettle();
      expect(find.text('Mache ich morgen'), findsNothing);
      expect(find.text('Kommentar wurde von Anna gelöscht.'), findsOneWidget);
      expect(find.byKey(const ValueKey('comment-menu-c2')), findsNothing);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shopping-search')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    });

    testWidgets('mit Verbindung kein Hinweis zwischendurch, die Suche steht unten', (tester) async {
      final backend = FakeBackend()..shoppingLast = 's1';
      await pumpApp(tester, backend, MemoryTokens()..token = 't1');
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byKey(const Key('shopping-search'))).dy,
        greaterThan(tester.getBottomLeft(_list).dy - 1),
      );

      // While it is on its way, nothing comes and goes above the list.
      await tester.tap(_tile('Milch'));
      for (var i = 0; i < 5; i++) {
        await tester.pump();
        expect(find.byKey(const Key('shopping-waiting')), findsNothing);
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shopping-waiting')), findsNothing);
      expect(backend.writes['POST lists/s1/items/check'], {'name': 'Milch'});
      await disposeApp(tester);
    });

    testWidgets('ohne Verbindung abhaken und hinzufügen, mit Verbindung geht es raus', (tester) async {
      final backend = FakeBackend()..shoppingLast = 's1';
      final session = await pumpApp(tester, backend, MemoryTokens()..token = 't1', cache: MemoryResponseCache());
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shopping-waiting')), findsNothing);

      backend.down = true;
      await tester.tap(_tile('Milch'));
      await tester.pumpAndSettle();
      await tester.tap(_tile('Brot').first);
      await tester.pumpAndSettle();
      // Counted on the device: no message that saving failed, Brot open and Milch done.
      expect(find.textContaining('Speichern geht erst wieder'), findsNothing);
      expect(find.text('2 Änderungen sind auf dem Gerät gespeichert und warten auf Verbindung.'), findsOneWidget);
      expect(find.descendant(of: _tile('Milch'), matching: find.text('2 l')), findsNothing);
      expect(backend.writes.containsKey('POST lists/s1/items/check'), isFalse);
      expect(backend.writes.containsKey('POST lists/s1/items'), isFalse);

      // Loaded again from the device, it still shows what waits.
      await tester.drag(_list, const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shopping-waiting')), findsOneWidget);
      expect(_tile('Brot'), findsOneWidget);

      // The first answer from the server sends what waited.
      backend.down = false;
      await session.sync();
      await tester.pumpAndSettle();
      expect(backend.writes['POST lists/s1/items/check'], {'name': 'Milch'});
      expect(backend.writes['POST lists/s1/items'], {'name': 'Brot'});
      expect(find.byKey(const Key('shopping-waiting')), findsNothing);
      expect(session.shopping.changes.value, isEmpty);
      expect([for (final i in backend.shoppingItems) '${i['name']} ${i['done']}'], ['Milch true', 'Brot false']);
      await disposeApp(tester);
    });

    testWidgets('alle Listen sind auf dem Gerät, auch die nie geöffneten', (tester) async {
      final backend = FakeBackend();
      await pumpApp(tester, backend, MemoryTokens()..token = 't1', cache: MemoryResponseCache());
      // All lists only, Wocheneinkauf itself never opened.
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      backend.down = true;
      await tester.tap(find.text('Einkaufen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Wocheneinkauf'));
      await tester.pumpAndSettle();
      expect(find.descendant(of: _tile('Milch'), matching: find.text('2 l')), findsOneWidget);
      expect(find.byKey(const Key('shopping-search')), findsOneWidget);
      await disposeApp(tester);
    });
  });
}
