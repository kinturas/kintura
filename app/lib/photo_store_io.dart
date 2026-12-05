import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'photo_cache.dart';

/// None in widget tests, where the disk never answers within the test's clock.
PhotoStore? platformPhotoStore() => Platform.environment.containsKey('FLUTTER_TEST') ? null : _DiskPhotoStore();

/// Keeps photos in the app's cache folder, which the system may also empty. Past
/// [maxBytes] the ones not used for the longest make room.
class _DiskPhotoStore implements PhotoStore {
  static const maxBytes = 500 << 20;

  /// Null where there is no such folder, as in tests.
  late final Future<Directory?> _dir = _open();
  int _writes = 0;

  Future<Directory?> _open() async {
    try {
      final dir = Directory('${(await getApplicationCacheDirectory()).path}${Platform.pathSeparator}photos');
      await dir.create(recursive: true);
      unawaited(_makeRoom(dir));
      return dir;
    } catch (e) {
      debugPrint('Fotos werden nicht auf dem Gerät gehalten: $e');
      return null;
    }
  }

  Future<File?> _file(String key) async {
    final dir = await _dir;
    if (dir == null) return null;
    return File('${dir.path}${Platform.pathSeparator}${key.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}');
  }

  @override
  Future<Uint8List?> read(String key) async {
    try {
      final file = await _file(key);
      if (file == null || !await file.exists()) return null;
      final bytes = await file.readAsBytes();
      // Used now, so it stays longer.
      unawaited(file.setLastModified(DateTime.now()).catchError((Object _) {}));
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String key, Uint8List bytes) async {
    try {
      final file = await _file(key);
      if (file == null) return;
      // Whole or not at all, also if the app ends meanwhile.
      final part = File('${file.path}.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
      if (++_writes % 50 == 0) await _makeRoom(file.parent);
    } catch (_) {}
  }

  Future<void> _makeRoom(Directory dir) async {
    try {
      final files = <(File, FileStat)>[];
      var total = 0;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final stat = await entity.stat();
        files.add((entity, stat));
        total += stat.size;
      }
      if (total <= maxBytes) return;
      files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
      // Down to some below the limit, so that this is not needed again right away.
      for (final (file, stat) in files) {
        if (total <= maxBytes * 0.8) break;
        await file.delete();
        total -= stat.size;
      }
    } catch (_) {}
  }

  @override
  Future<void> clear() async {
    try {
      final dir = await _dir;
      if (dir == null) return;
      await for (final entity in dir.list()) {
        await entity.delete(recursive: true);
      }
    } catch (_) {}
  }
}
