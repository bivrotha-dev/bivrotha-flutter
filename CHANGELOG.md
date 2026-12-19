# Changelog

All notable changes to this SDK. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow [semver](https://semver.org/) (see STABILITY.md).

## [Unreleased]

### Added

- `recommendations(request)` is the documented name of the full-response call (`recommendWith` stays as a deprecated alias); `recommend(candidateIds)` returns `recommendations(...).items`.
- `Recommendations` carries `variant` and `personalized`.
- `appId` option on `Bivrotha`. Every request to the edge carries it as `X-Bivrotha-App`, so a public source that lists app ids accepts the app (EV-70). Pass the bundle id or package name (for example from `package_info_plus`).

### Changed

- A secret key (`bvk_`) or management token (`bvpat_`) passed as the property key throws `BivrothaException` with code `secret_key_in_client`; a key that does not start with `bvp_` logs one warning, `propertyKey should start with bvp_`. The key is never printed. Docs and examples spell the keys `bvp_...` (public), `bvk_...` (secret) and `bvpat_...` (management).
- Feature-key examples use `features(["affinity:*", "intent"])` and a result like `{ "affinity:commerce.fashion": 0.7, intent: 2 }` instead of `interest.*`, which the edge never served. Glob rule: `*` matches any run of characters, including `/`, `.` and `:`.
## [0.4.1] - 2026-12-19

## [0.4.0] - 2026-12-18

### Added

- Lookalikes: `lookalike(context, options)` (`POST /v1/lookalike`) and `lookalikeScore(seed)`
  (`POST /v1/lookalike/score`). Answers are aggregates over at least 50 neighbours; see
  docs/lookalikes.md. Scoring a known user (`accountId`/`userId`) needs a server secret key.
- `lookalike` / `lookalikeScore` send the visitor token (`setVisitorToken`) as `X-Bivrotha-Visitor`.
- `BivrothaException.code` carries the edge's error code, e.g. 403 `server_only` when a public key
  names a known user without a visitor token.
- `RecommendRequest.candidates` and `Recommendations.removed` are covered by the shared conformance file.

## [0.3.0] - 2026-12-18

### Added

- `alias`, `group` (`$group_id` on later events), `refreshConfig` with the remote kill switch, `profile`, `getPreferences` / `setPreferences` / `clearPreferences`, and `maxAccountsPerDevice` (shared-device cap, default 3). The iOS build bundles the App Store privacy manifest (`ios/Resources/PrivacyInfo.xcprivacy`).
- `recommendWith(RecommendRequest)` sends the one recommend body and returns `Recommendations` (`recId`, `strategy`, `fallback`, items with `reasonCode`, `reasonText` and catalog `fields`).
- Flags ruleset v2: `decision`, `value` and `traits` on `variant` (typed values, ordered rules, environments, schedules); `evaluateWith`, `matches`, `FlagRule`, `FlagDecision`. Variant records gain `value`. Exposure is deduped per flag, variant and subject. Pinned to the engine by `sdk/flags-v2-vectors.json`.

### Changed

- `recommend(candidateIds)` sends `subject` (not `subjectId`) and the edge's default purpose. The new body call works with consent but without personalization: it sends no subject and gets a non-personal answer (trending, then popular).

## [0.2.0] - 2026-12-17

### Added

- `screen`, `openUri` (utm attribution), `setPushToken`, `setPersonalization`, `variant`, `features`, `recommend`, `refreshFlags`, `subjectId`, `bucket`, `evaluate`, `globMatch`, `attributionFromUri`.
- `BivrothaLifecycle` now emits `app_opened` / `app_backgrounded`; new `BivrothaScreenObserver` for named routes.

### Fixed

- Events now carry `purposes: ["PURPOSE_ANALYTICS"]`. Without it the edge rejected every event with `400 invalid_envelope`, and because 4xx is permanent the queue dropped them: 0.1.0 delivered nothing.
- Concurrent `track()` calls could lose events.

## [0.1.0]

First release.
