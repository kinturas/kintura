import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'photo_store_io.dart' if (dart.library.js_interop) 'photo_store_web.dart';

/// Keeps photos of Fotos, which never change, so they come from the server only once:
/// the latest in memory, all of them on the device until [PhotoStore] makes room. In
/// the browser there is no store; it keeps them in its own cache.
class PhotoCache {
  PhotoCache({PhotoStore? store, this.memoryBytes = 120 << 20}) : _store = store ?? platformPhotoStore();

  final PhotoStore? _store;

  /// How much stays in memory, of the photos used last.
  final int memoryBytes;

  /// In the order of use, the last used last.
  final _memory = <String, Future<Uint8List>>{};
  final _sizes = <String, int>{};
  int _used = 0;

  /// Loads the photo at [path] of the server once: kept under [key], which must name
  /// the photo and its size and belong to it alone.
  Future<Uint8List> load(ApiClient api, String key, String path) {
    final kept = _memory.remove(key);
    if (kept != null) return _memory[key] = kept;
    final loading = _fetch(api, key, path);
    _memory[key] = loading;
    loading.then(
      (bytes) {
        if (!identical(_memory[key], loading)) return;
        _sizes[key] = bytes.length;
        _used += bytes.length;
        _makeRoom();
      },
      // What did not load is asked for again next time.
      onError: (Object _) {
        if (identical(_memory[key], loading)) _memory.remove(key);
      },
    );
    return loading;
  }

  void _makeRoom() {
    while (_used > memoryBytes && _memory.length > 1) {
      final oldest = _memory.keys.first;
      _memory.remove(oldest);
      _used -= _sizes.remove(oldest) ?? 0;
    }
  }

  Future<Uint8List> _fetch(ApiClient api, String key, String path) async {
    final stored = await _store?.read(key);
    if (stored != null) return stored;
    final bytes = await api.getBytes(path);
    unawaited(_store?.write(key, bytes));
    return bytes;
  }

  /// Forgets everything, as when someone else signs in.
  Future<void> clear() async {
    _memory.clear();
    _sizes.clear();
    _used = 0;
    await _store?.clear();
  }
}

/// Photos on the device.
abstract class PhotoStore {
  /// Null if it is not there or cannot be read.
  Future<Uint8List?> read(String key);

  /// Never fails; a photo that cannot be kept is loaded again.
  Future<void> write(String key, Uint8List bytes);

  Future<void> clear();
}

/// The photos of the app.
final photoCache = PhotoCache();
