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

/// App lifecycle events: `app_installed` / `app_updated` (from `host.appVersion` and `appBuild`), `app_opened`
/// (cold on creation, then on each resume), `app_backgrounded` plus a flush when the app is paused or
/// detached. With `autoLifecycle: false` on the client only the screen size is set and no event is sent.
class BivrothaLifecycle with WidgetsBindingObserver {
  BivrothaLifecycle(this.client) {
    WidgetsBinding.instance.addObserver(this);
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isNotEmpty) {
      final v = views.first, r = v.devicePixelRatio;
      client.setScreenMetrics((v.physicalSize.width / r).round(), (v.physicalSize.height / r).round(), r);
    }
    if (client.autoLifecycle) {
      client.trackInstallOrUpdate().then((_) => client.track('app_opened', {'cold': true}));
    }
  }
  final Bivrotha client;
  bool _foreground = true;

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (!client.autoLifecycle) return;
    if (s == AppLifecycleState.resumed && !_foreground) {
      _foreground = true;
      client.track('app_opened', {'cold': false});
    } else if ((s == AppLifecycleState.paused || s == AppLifecycleState.detached) && _foreground) {
      _foreground = false;
      client.track('app_backgrounded').then((_) => client.flush());
    }
  }

  void dispose() => WidgetsBinding.instance.removeObserver(this);
}

/// Screen tracking: `MaterialApp(navigatorObservers: [BivrothaScreenObserver(bvr)])`.
/// Emits screen_view for named routes as they are pushed, replaced or revealed by a pop.
class BivrothaScreenObserver extends NavigatorObserver {
  BivrothaScreenObserver(this.client);
  final Bivrotha client;

  void _show(Route<dynamic>? r) {
    final name = r?.settings.name;
    if (name != null && name.isNotEmpty) client.screen(name);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _show(route);
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _show(newRoute);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _show(previousRoute);
}
