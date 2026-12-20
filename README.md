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
BivrothaLifecycle(bvr); // app_installed / app_updated (host.appVersion, appBuild), app_opened, app_backgrounded (+ flush)
                        // Bivrotha(autoLifecycle: false) turns all of them off
await bvr.pushReceived(message.data);              // push_received
await bvr.pushOpened(message.data, action: null);  // push_opened, then app_opened {from: push}
// MaterialApp(navigatorObservers: [BivrothaScreenObserver(bvr)]) for screen_view on named routes

await bvr.track('app.open');                 // held in memory until consent is known
await bvr.setConsent(ConsentStatus.granted); // persists and sends; denied drops, revoking purges
await bvr.setPersonalization(true);          // flags, features, recommendations
await bvr.identify('account-123');
await bvr.openUri(uri);                      // deep link: utm_* attribution only
await bvr.setPushToken(fcmToken);

final v = await bvr.variant('checkout_v2', fallback: 'control');
final interests = await bvr.features(['affinity:*', 'intent']);
final ranked = await bvr.recommend(['l_1', 'l_2'], limit: 2);
// The one recommend body (docs/recommendations.md). Non-personal until personalization is on.
final recs = await bvr.recommendations(const RecommendRequest(slot: 'home'));
// One list in pages (up to 1000 items), or 2 to 5 strategies blended; item.strategy names the component:
await for (final page in bvr.recommendationPages(const RecommendRequest(slot: 'grid', limit: 20))) { render(page.items); }
await bvr.recommendations(const RecommendRequest(slot: 'home', mix: [RecommendMixEntry('for_you', 3), RecommendMixEntry('newest', 1)]));
// recs.recId goes on recommendation_shown / clicked; recs.strategy, variant, fallback, personalized
// and removed describe the answer; items carry id, score, reasonCode, fields. recommend(ids) returns
// recommendations(...).items only.
```

Personalization calls fail closed (fallback / empty) with no network call unless analytics consent
is granted and personalization is on. Delivery is at least once; event ids are UUIDv7.

The core (`package:bivrotha/bivrotha_core.dart`) has no Flutter imports; supply any `Storage` implementation.

## Identity, remote config, profile and preferences

| Call                                                               | Edge route                               | Notes                                                                                         |
| ------------------------------------------------------------------ | ---------------------------------------- | --------------------------------------------------------------------------------------------- |
| `alias(previousId)`, `group(id, traits)`                           | `POST /v1/batch`                         | later events carry `$group_id`                                                                |
| `refreshConfig()`, `config`                                        | `GET /v1/sdk-config`                     | `enabled: false` is the kill switch: the queue is purged, nothing is tracked                  |
| `profile(include:, keys:, explain:)`                               | `GET /v1/profiles/{subject}`             | null without personalization consent                                                          |
| `getPreferences()`, `setPreferences(values)`, `setSizes(sizes)`, `clearPreferences()` | `/v1/profiles/{subject}/preferences`     | analytics consent is enough                                                                   |
| `savedSearches()`, `saveSearch(id, search)`, `removeSearch(id)` | `/v1/profiles/{subject}/standing-queries` | saved searches (MK-43); analytics consent is enough |
| `messages(limit:)`, `markRead(ids)`                                | `/v1/profiles/{subject}/messages[/read]` | in-app journey messages; analytics consent is enough                                          |
| `maxAccountsPerDevice` (default 3)                                 |                                          | shared devices: an account past the cap gets a fresh anonymous id                             |
| `appId` (bundle id or package name)                                |                                          | sent as `X-Bivrotha-App` on every request; a public source that lists app ids accepts the app |

## Event ids, batches, trace context, typed context and sessions

| API                                                                                                         | What it does                                                                                                                                                                                                                 |
| ----------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `eventIdFrom('orders', ['shop-1', 'o-1'])`                                                                  | A deterministic UUIDv5 event id (EV-18): the same facts give the same id in every SDK, so a fact reported twice is one event. Parts must not contain U+001F.                                                                 |
| `toWireBatch(events, sentAt)`                                                                               | The body of one `POST /v1/batch` (EV-20): fields shared by every event are sent once in `defaults`, with one `sentAt` stamped when the batch is sent. The client uses it on every flush; the disk queue keeps the long form. |
| `traceparent: () => '00-...'`, `trackWith(name, attrs:, traceparent:)`                                      | Attach a W3C `traceparent` to an event (DX-107), from your tracer's active span. `validTraceparent(value)` returns it when valid, else null; an invalid or throwing one is not sent.                                         |
| `host: HostInfo(appName:, appVersion:, appBuild:, appNamespace:, installSource:, deviceModel:, osVersion:)` | Typed context (EV-21): `context.surface`, `app`, `os`, `device`. The OS comes from `dart:io`; the rest only when you give it (for example from `package_info_plus`). Never an identifier.                                    |
| `setScreenMetrics(w, h, density)`, `setNetworkType('wifi')`, `setCampaign(utm)`                             | `context.screen`, `network` and `campaign`. `BivrothaLifecycle` sets the screen size and `openUri` the campaign; feed the network type from `connectivity_plus`.                                                             |
| `sessionTimeoutMs` (default 30 min), `sessionId: () => id`                                                  | `context.sessionId` on every event (EV-22), rolled after the timeout; `sessionTimeoutSeconds` in `GET /v1/sdk-config` wins. `sessionId` hands in your own id. The session is held in memory, so an app restart starts one.   |

The iOS build bundles the App Store privacy manifest (`ios/Resources/PrivacyInfo.xcprivacy`).

## Lookalikes

```dart
final out = await bv.lookalike({'localHour': 21});               // anonymous, context-only
bv.setVisitorToken(tokenFromYourServer);                          // rides in X-Bivrotha-Visitor
final s = await bv.lookalikeScore('best_customers', {'subject': {'accountId': 'u_9'}});
```

A public key naming a known user without a valid visitor token throws `BivrothaException` with
`status == 403` and `code == 'server_only'`.

A 429 `quota_exceeded` is a `QuotaExceededException` (a `BivrothaException`, never retried) with `meter`,
`scope` (`plan` or `dev_allowance`), `limit`, `used`, `resetsAt` and `upgradeUrl`. The queue is kept and
nothing is sent until `resetsAt`.

## Compatibility and support

- Feature support across every SDK: [SDK support matrix](SUPPORT-MATRIX.md). Every SDK runs the one shared conformance file (`sdk/conformance.json`, `testdata/conformance.json` in this repo): consent gating, batching, retries, UUIDv7 ids, purposes.
- Versioning: semver. Before 1.0 a minor release may change the API and says so in `CHANGELOG.md`; see the [stability promise](STABILITY.md).
- This repository is a read-only mirror of the SDK in the Bivrotha monorepo. Open issues [here](https://github.com/bivrotha-dev/bivrotha-flutter/issues/new?template=sdk.yml); changes land upstream and sync automatically.
