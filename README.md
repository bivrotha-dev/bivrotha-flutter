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
BivrothaLifecycle(bvr); // app_opened, app_backgrounded (+ flush)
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
| `getPreferences()`, `setPreferences(values)`, `clearPreferences()` | `/v1/profiles/{subject}/preferences`     | analytics consent is enough                                                                   |
| `messages(limit:)`, `markRead(ids)`                                | `/v1/profiles/{subject}/messages[/read]` | in-app journey messages; analytics consent is enough                                          |
| `maxAccountsPerDevice` (default 3)                                 |                                          | shared devices: an account past the cap gets a fresh anonymous id                             |
| `appId` (bundle id or package name)                                |                                          | sent as `X-Bivrotha-App` on every request; a public source that lists app ids accepts the app |

The iOS build bundles the App Store privacy manifest (`ios/Resources/PrivacyInfo.xcprivacy`).

## Lookalikes

```dart
final out = await bv.lookalike({'localHour': 21});               // anonymous, context-only
bv.setVisitorToken(tokenFromYourServer);                          // rides in X-Bivrotha-Visitor
final s = await bv.lookalikeScore('best_customers', {'subject': {'accountId': 'u_9'}});
```

A public key naming a known user without a valid visitor token throws `BivrothaException` with
`status == 403` and `code == 'server_only'`.

## Compatibility and support

- Feature support across every SDK: [SDK support matrix](SUPPORT-MATRIX.md). Every SDK runs the one shared conformance file (`sdk/conformance.json`, `testdata/conformance.json` in this repo): consent gating, batching, retries, UUIDv7 ids, purposes.
- Versioning: semver. Before 1.0 a minor release may change the API and says so in `CHANGELOG.md`; see the [stability promise](STABILITY.md).
- This repository is a read-only mirror of the SDK in the Bivrotha monorepo. Open issues here; changes land upstream and sync automatically.
