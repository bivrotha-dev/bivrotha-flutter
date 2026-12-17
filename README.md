# Bivrotha Flutter SDK

Flutter and Dart client for Bivrotha: consent-gated events with an offline disk queue. The core library has no Flutter imports.

## Install

Not on pub.dev yet. In `pubspec.yaml`:

```yaml
dependencies:
  bivrotha:
    git: https://github.com/bivrotha-dev/bivrotha-flutter
```

## Known issue in 0.1.0

Events are built without a `purposes` field and the edge rejects them with `400 invalid_envelope` ([K7](https://bivrotha.com/docs/known-issues#k7)). The consent handling below is correct; until a release lists the fix in the changelog, send events through your backend (see the [React Native quickstart](https://bivrotha.com/docs/quickstarts/react-native) for the pattern).

## Usage

```dart
import 'package:bivrotha/bivrotha.dart';

final bvr = Bivrotha(propertyKey: 'bvp_...', storage: await FileStorage.appSupport());
BivrothaLifecycle(bvr); // flushes when the app goes to background

await bvr.track('app_open');
await bvr.setConsent(ConsentStatus.granted);
await bvr.identify('account-123');
```

`package:bivrotha/bivrotha_core.dart` is pure Dart (servers, CLI tools); supply any `Storage` (a `MemoryStorage` is included for tests).

## Consent lifecycle

- Starts `unknown`: events wait in memory only; nothing touches disk or network.
- `denied`: queued events are dropped.
- `granted`: the queue is persisted (it survives restarts) and sent in batches to `https://edge.bivrotha.com/v1/batch?k=<key>`.
- Leaving `granted`: storage and the anonymous id are purged, and only a `consent.revoke` notice is sent.

Feed your consent screen's result (and the platform's tracking-permission result) into `setConsent`. The public `bvp_` key needs no verified domain from a native app.

## Documentation

- [React Native quickstart](https://bivrotha.com/docs/quickstarts/react-native)
- [Purposes and consent](https://bivrotha.com/docs/concepts/purposes)
- [SDK matrix](https://bivrotha.com/docs/sdks)
- [Known issues](https://bivrotha.com/docs/known-issues)
- Changelog: https://bivrotha.com/docs/changelog

## License

Apache-2.0.

This repository is a read-only mirror of the package in the Bivrotha monorepo. Open issues here; changes land upstream and sync automatically.
