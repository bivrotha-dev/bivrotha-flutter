import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import 'core.dart';

/// One file per key in the app support directory.
class FileStorage implements Storage {
  FileStorage(this.dir);
  final Directory dir;

  static Future<FileStorage> appSupport() async {
    final d = Directory('${(await getApplicationSupportDirectory()).path}/bivrotha');
    await d.create(recursive: true);
    return FileStorage(d);
  }

  File _f(String k) => File('${dir.path}/$k');
  @override
  Future<String?> getItem(String k) async {
    final f = _f(k);
    return await f.exists() ? f.readAsString() : null;
  }

  @override
  Future<void> setItem(String k, String v) async {
    // write-then-rename so a crash mid-write never corrupts the queue
    final tmp = File('${_f(k).path}.tmp');
    await tmp.writeAsString(v, flush: true);
    await tmp.rename(_f(k).path);
  }

  @override
  Future<void> removeItem(String k) async {
    final f = _f(k);
    if (await f.exists()) await f.delete();
  }
}

/// Flushes the queue when the app is paused or detached.
class BivrothaLifecycle with WidgetsBindingObserver {
  BivrothaLifecycle(this.client) {
    WidgetsBinding.instance.addObserver(this);
  }
  final Bivrotha client;

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused || s == AppLifecycleState.detached) client.flush();
  }

  void dispose() => WidgetsBinding.instance.removeObserver(this);
}
