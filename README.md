# Bivrotha Flutter SDK

Consent-gated, privacy-first event collection for Flutter apps, with an offline disk queue that batches events to the Bivrotha edge.

## Install

```
flutter pub add bivrotha
```

## Usage

```dart
import 'package:bivrotha/bivrotha.dart';

final bvr = Bivrotha(propertyKey: 'pk_...', storage: await FileStorage.appSupport());
BivrothaLifecycle(bvr); // app_opened, app_backgrounded (+ flush)
// MaterialApp(navigatorObservers: [BivrothaScreenObserver(bvr)]) for screen_view on named routes

await bvr.track('app.open');                 // held in memory until consent is known
await bvr.setConsent(ConsentStatus.granted); // persists and sends; denied drops, revoking purges
await bvr.setPersonalization(true);          // flags, features, recommendations
await bvr.identify('account-123');
await bvr.openUri(uri);                      // deep link: utm_* attribution only
await bvr.setPushToken(fcmToken);

final v = await bvr.variant('checkout_v2', fallback: 'control');
final interests = await bvr.features(['interest.*']);
final ranked = await bvr.recommend(['l_1', 'l_2'], limit: 2);
```

Personalization calls fail closed (fallback / empty) with no network call unless analytics consent
is granted and personalization is on. Delivery is at least once; event ids are UUIDv7.

The core (`package:bivrotha/bivrotha_core.dart`) has no Flutter imports; supply any `Storage` implementation.

## Compatibility and support

- Feature support across every SDK: [SDK support matrix](SUPPORT-MATRIX.md). Every mobile SDK passes the same conformance suite (`mobile-conformance.json`: consent gating, batching, retries, UUIDv7 ids, purposes); every server SDK passes `conformance.json`.
- Versioning: semver. Before 1.0 a minor release may change the API and says so in `CHANGELOG.md`; see the [stability promise](STABILITY.md).
- This repository is a read-only mirror of the SDK in the Bivrotha monorepo. Open issues here; changes land upstream and sync automatically.
