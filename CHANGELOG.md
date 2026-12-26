# Changelog

All notable changes to this SDK. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow [semver](https://semver.org/) (see STABILITY.md).

## [Unreleased]

### Removed

- **Breaking:** feature flags and experiments: `Flag`, `FlagRule`, `FlagDecision`, `bucket`, `evaluate`, `evaluateWith`, `decision`, `variant`, `value` and `refreshFlags`. The SDK no longer calls `GET /v1/flags` or sends `$exposure` by itself.

### Migration

- Read flags with your flag service's SDK or OpenFeature, using the account id (else the anonymous id) as the distinct id. `track` still accepts `$exposure`.

## [0.5.0] - 2026-12-22

The deprecation-notice period and the release-candidate week were waived for this pre-1.0 release; see Migration.

### Added

- Identifier helpers (shared vectors, `identifierHelpers`): `normalizeEmail`, `normalizePhone`, `hashIdentifier`, `scrubPii` (own SHA-256).
- Flag rules: the `known` and `unknown` condition operators (MK-20) match like `exists` and `not_exists`; the shared vectors pin them.

- Exposure epoch (AJ-83): `Flag.epoch` (raised each time an experiment on the flag starts or resumes) is part of the exposure memory's key, so a new epoch sends each `$exposure` again.
- `savedSearches()`, `saveSearch(id, search)` and `removeSearch(id)` list, save and remove the visitor's saved searches (standing queries, MK-43, `/v1/profiles/{subject}/standing-queries`); alerts need consent.
- `SizeEntry` and `setSizes(sizes)` write the `sizes` preference (PF-72, PF-P40): an entry per garment domain and sizing system; unset `system`, `scale`, `width` and `length` are left out.
- Paging and blending (RC-50, RC-58): `RecommendRequest.paging`, `cursor` and `mix` (`RecommendMixEntry`: strategy, share, itemId, itemIds, segmentId); `Recommendations.nextCursor` and `mix` (`RecommendMixServed`), and `RecItem.strategy`. `recommendationPages(q)` is a `Stream` of every page of one list up to 1000 items. A request with a `cursor` leaves the subject out, as the cursor already belongs to one person.
- App life-cycle events (EV-48): `autoLifecycle` option (default true). `BivrothaLifecycle(bvr)` now sends `app_installed` on the first start of an install and `app_updated {previous_version, previous_build}` when `host.appVersion` / `host.appBuild` (from `package_info_plus`) changed (`trackInstallOrUpdate()`; kept in storage once consent is granted), then the cold `app_opened` as before. `autoLifecycle: false` sends none of the life-cycle events.
- `pushReceived(payload)` reports `push_received` and `pushOpened(payload, action:)` reports `push_opened` then `app_opened {from: push}`, with the message, campaign and journey ids read from the notification data.
- A 429 `quota_exceeded` is never retried (OP-45): `flush()` keeps the queue, logs one warning and sends nothing until `resetsAt`. Calls that throw raise `QuotaExceededException` (a `BivrothaException`, `retryable` false) with `meter`, `scope`, `limit`, `used`, `resetsAt` and `upgradeUrl`. `rate_limited` is still retried.
- `RecItem.reasonOwner`: the followed owner behind a `followed_owner` reason (the `from_followed` strategy). `RecommendRequest.filters` and `rules` are sent as given, so the typed filters (ranges, `excludeOwners`, `createdSince`, `hasImage`) and a rule with `preference` need no new type.
- `eventIdFrom(namespace, parts)`: deterministic event ids, a UUIDv5 every SDK derives the same way, so a fact reported twice is one event (EV-18).
- Batch-level defaults (EV-20): `toWireBatch(batch, sentAt)`. The fields every event of a flush shares (`purposes`, and the shared keys of `subject`, `context`, `provenance`) are sent once in `defaults`, with one `sentAt` stamped when the batch is sent, never when it was queued. The on-disk queue keeps the long form, so queues written by an older version still send.
- W3C trace context (DX-107): the `traceparent` option (a function, called once per event) and `trackWith(name, attrs:, traceparent:)`. A valid value is sent as the event's top-level `traceparent`; `validTraceparent(value)` is the check, and an invalid or throwing one sends none.
- Typed app context (EV-21): events carry `context.surface`, `app`, `os` and `device` from `dart:io` and the new `host: HostInfo(...)` option (app name, version, build, namespace, `installSource`, device model, OS version), plus `context.screen` (`setScreenMetrics`, set by `BivrothaLifecycle`), `context.network` (`setNetworkType`) and `context.campaign` (`setCampaign`, set by `openUri`). No identifiers.
- Session id (EV-22): `context.sessionId` on every event, one id for a burst of events, rolled after `sessionTimeoutMs` (default 30 minutes) of inactivity or the property's `sessionTimeoutSeconds` from `GET /v1/sdk-config`, which wins. `sessionId: () => id` hands in the host app's own.
- `appId` option on `Bivrotha`. Every request to the edge carries it as `X-Bivrotha-App`, so a public source that lists app ids accepts the app (EV-70). Pass the bundle id or package name (for example from `package_info_plus`).

### Changed

- A secret key (`bvk_`) or management token (`bvpat_`) passed as the property key throws `BivrothaException` with code `secret_key_in_client`; a key that does not start with `bvp_` logs one warning, `propertyKey should start with bvp_`. The key is never printed. Docs and examples spell the keys `bvp_...` (public), `bvk_...` (secret) and `bvpat_...` (management).
- Feature-key examples use `features(["affinity:*", "intent"])` and a result like `{ "affinity:commerce.fashion": 0.7, intent: 2 }` instead of `interest.*`, which the edge never served. Glob rule: `*` matches any run of characters, including `/`, `.` and `:`.

### Migration

- Nothing to change for correct keys: a public key (`bvp_...`) is accepted as before. If you pass a secret key (`bvk_`) or management token (`bvpat_`) as the property key, replace it with the public key.
- If you read feature keys by `interest.*`, use `affinity:*` (the edge never served `interest.*`).

## [0.4.1] - 2026-12-19

### Added

- `recommendations(request)` is the documented name of the full-response call (`recommendWith` stays as a deprecated alias); `recommend(candidateIds)` returns `recommendations(...).items`.
- `Recommendations` carries `variant` and `personalized`.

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
