# Changelog

All notable changes to this SDK. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow [semver](https://semver.org/) (see STABILITY.md).

## [0.2.0] - 2026-12-17

### Added
- `screen`, `openUri` (utm attribution), `setPushToken`, `setPersonalization`, `variant`, `features`, `recommend`, `refreshFlags`, `subjectId`, `bucket`, `evaluate`, `globMatch`, `attributionFromUri`.
- `BivrothaLifecycle` now emits `app_opened` / `app_backgrounded`; new `BivrothaScreenObserver` for named routes.

### Fixed
- Events now carry `purposes: ["PURPOSE_ANALYTICS"]`. Without it the edge rejected every event with `400 invalid_envelope`, and because 4xx is permanent the queue dropped them: 0.1.0 delivered nothing.
- Concurrent `track()` calls could lose events.

## [0.1.0]

First release.
