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
BivrothaLifecycle(bvr); // flush when the app goes to background

await bvr.track('app.open');                 // held in memory until consent is known
await bvr.setConsent(ConsentStatus.granted); // persists and sends; denied drops, revoking purges
await bvr.identify('account-123');
```

The core (`package:bivrotha/bivrotha_core.dart`) has no Flutter imports; supply any `Storage` implementation.

Docs: https://bivrotha.com/docs

This repository is a read-only mirror of the SDK in the Bivrotha monorepo. Open issues here; changes land upstream and sync automatically.
