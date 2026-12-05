import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kintura/api.dart';
import 'package:kintura/photo_cache.dart';

class _MemoryStore implements PhotoStore {
  final files = <String, Uint8List>{};

  @override
  Future<Uint8List?> read(String key) async => files[key];

  @override
  Future<void> write(String key, Uint8List bytes) async => files[key] = bytes;

  @override
  Future<void> clear() async => files.clear();
}

void main() {
  late List<String> asked;
  late bool failing;
  late ApiClient api;

  setUp(() {
    asked = [];
    failing = false;
    api = ApiClient(
      baseUrl: 'http://test',
      client: MockClient((request) async {
        asked.add(request.url.path);
        if (failing) return http.Response('kaputt', 500);
        return http.Response.bytes(Uint8List(100), 200);
      }),
    );
  });

  test('loads each photo once, and from the device after a restart', () async {
    final store = _MemoryStore();
    final cache = PhotoCache(store: store);
    await cache.load(api, 'a', '/a');
    await cache.load(api, 'a', '/a');
    expect(asked, ['/a']);
    expect(store.files.keys, ['a']);

    final restarted = PhotoCache(store: store);
    expect((await restarted.load(api, 'a', '/a')).length, 100);
    expect(asked, ['/a']);

    await restarted.clear();
    expect(store.files, isEmpty);
  });

  test('keeps only the latest in memory', () async {
    final cache = PhotoCache(store: null, memoryBytes: 250);
    for (final key in ['a', 'b', 'c']) {
      await cache.load(api, key, '/$key');
    }
    // a went for c; b, used again, stays before it.
    await cache.load(api, 'b', '/b');
    await cache.load(api, 'a', '/a');
    expect(asked, ['/a', '/b', '/c', '/a']);
    await cache.load(api, 'b', '/b');
    expect(asked.last, '/a');
  });

  test('asks again for what did not load', () async {
    final cache = PhotoCache(store: _MemoryStore());
    failing = true;
    await expectLater(cache.load(api, 'a', '/a'), throwsA(isA<ApiException>()));
    failing = false;
    expect((await cache.load(api, 'a', '/a')).length, 100);
    expect(asked, ['/a', '/a']);
  });
}
