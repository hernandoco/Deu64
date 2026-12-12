# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Context

Deu64 is a Flutter app (package name `mobile`). After a user logs in, it loads a "topic" (tema) with illustrated scenes, then asks a quiz about it. Code comments and UI strings are in Spanish.

This directory (`mobile_Claude_Code`) is the canonical copy of the app: make changes and commits here, not in `../mobile` (an older working copy that git currently tracks). The parent `Deu64/` directory holds the Go backend (`../backend`), several dated backup copies (`Copia de mobile …`, `mobile_ver1`), and project docs (`Bitacora_Proyecto_Deu64.md`, `Documentacion/`, `Reglas_DeNegocio/`). Don't edit the backup copies unless asked.

## Commands

```bash
flutter clean && flutter pub get
flutter run -d <device-id>        # README uses a physical Android device: flutter run -d TITANNEA00013091
flutter analyze                   # lints: package:flutter_lints/flutter.yaml
flutter test                      # all tests
flutter test test/screens/quiz_carousel_screen_test.dart --plain-name "<test name>"   # single test
```

Backend (run it before the app, from `../backend`): `go run .` (not `go run main.go`: the backend has several files: `main.go`, `auth.go`, `db.go`, `perfil.go`). Tests: `go test ./...`; the SQL tests in `db_test.go` run only when `TEST_DATABASE_URL` points to a throwaway database with V1–V3 applied (never `deu64_bd`). Content endpoints (`/api/v1/leer_tema`, `/api/v1/preguntas_tema?topicId=…`, `/api/v1/ui`, …, `/static/`) read JSON files from `backend/data/<lang>/`. `GET/PUT /api/v1/perfil` (Bearer access token from Cognito, validated with the user pool JWKS; the email comes from `/oauth2/userInfo`) and `GET /api/v1/paises?lang=xx` use PostgreSQL: `DATABASE_URL`, by default `postgres://postgres@localhost:5432/deu64_bd`, password from `~/.pgpass`. If the database or Cognito's keys are unavailable, those routes answer 503 and the rest keeps working. SQL scripts: `../DataBase/script/files-3/` (V1) and `../DataBase/SQL_negocio_app/archivos generados sql/` (V2, V3).

Only Android is actively used and tested (physical device). The `ios/`, `linux/`, `macos/`, `windows/` and `web/` folders are default Flutter scaffolding; don't spend effort on them unless asked.

**Tests** (`test/`). In Flutter tests every HTTP request returns 400, so `ApiClient` always falls back to its `SharedPreferences` cache. Screen tests use this to inject data: `test/helpers.dart` has `seedCache(...)` plus the cache keys, `pumpScreen` (wraps the screen with `buildKidsTheme()`), and `waitForLoad` (use it instead of `pumpAndSettle` while a `CircularProgressIndicator` is spinning). The real image cache manager needs path_provider, which doesn't exist in widget tests, so `ScenesCarouselScreen` (`cacheManager`) and `HomeScreen` (`imageCacheManager`, passed on to its topic card and to the scenes screen) take an optional cache manager that defaults to `sceneImagesCacheManager`. Tests pass `FakeCacheManager` from `test/helpers.dart` (fails, or never finishes) and clear Flutter's in-memory `imageCache` in `setUp`, otherwise a test inherits the previous test's pending image load. Home tests seed the audio message with an empty `audio_url`, so neither the audio cache nor `just_audio` runs: actual playback is not tested. Login is tested without Cognito: `LoginPage` takes an optional `authService`, and `lib/services/auth_service.dart`'s `AuthService` takes an optional `appAuth` (`FlutterAppAuth`); both default to the real ones. `LoadingScreen` takes both (`authService` for the login it opens, `imageCacheManager` for the image prefetch and the Home); `test/helpers.dart` holds the shared fakes (`FakeAuthService`, `MemoryTokenStorage`, `FakeCacheManager`, `tokens()`, `fakeJwt`). `waitForLoad` takes an optional `step` to let time advance (needed when a page transition runs while a spinner is visible).

## Architecture

**Flow.** Each screen replaces the previous one with `pushReplacement`. The only exception is login, which is pushed and returns a result:
`LoadingScreen` → (push) `LoginPage` → pops `AuthorizationTokenResponse` → `ApiClient.fetchTopic()` → `ScenesCarouselScreen` → `StartQuestionsScreen` → `QuizCarouselScreen` (fetches questions) → `ResultScreen`.
`LoadingScreen._load()` starts from `addPostFrameCallback` in `initState`. This is on purpose: it fixes a black-screen bug. While it loads, it prefetches the questions and the scene images in the background without awaiting them.

**API / offline cache** (`lib/api.dart`). `ApiClient` uses plain `http` with a 6s timeout. Each successful response body is saved in `SharedPreferences` (`cache_topic_v1`, `cache_questions_v1_<topicId>`). If a request fails for any reason, the client falls back to the cached copy. Models are hand-written `fromJson` classes in `lib/models.dart`. The menu options Ayuda, Premios and Donación, and the Enseñanzas and Ministerio tabs of the bottom bar (Ministerio replaced Perfil) all use one generic `InfoScreen` (`lib/screens/info_screen.dart`). Its data is an `InfoContent` (title, subtitle, body, items), loaded by `fetchHelp`/`fetchAwards`/`fetchDonations`/`fetchTeachings`/`fetchMinistry` from `/api/v1/ayuda`, `premios`, `donations`, `ensenanzas` and `ministerio`. Each endpoint uses its own JSON keys (e.g. `awards[].award`, `teaching[].teach`, `verses[].verseMinistery`), and `ApiClient` passes those keys to `InfoContent.fromJson`. JSON keys are camelCase English (`topicId`, `scenes`, `imageUrl`, `isCorrect`).

**Backend URL.** `AppConfig.baseUrl` in `lib/config.dart` is the only place with the backend address: the LAN IP of the Mac running the backend (default value, overridable with `--dart-define=API_BASE_URL=http://<ip>:8080`). The `imageUrl` values in `../backend/data/<lang>/tema.json` and `audio_url` in `audio.json` are relative paths (`/static/...`, `/api/...`); `lib/models.dart` turns them into full URLs with `AppConfig.resolve` (a full URL is left as is). The IP is assigned by DHCP and changes: when it does, requests time out after 6s (or fail with `No route to host`) and only `config.dart` needs updating (check with `ipconfig getifaddr en0`; the backend also prints its IPs at startup). The phone must be on the same Wi-Fi network as the Mac: on mobile data (`ccmni*` interfaces, no `wlan0`) every request times out. Check from the Mac with `adb shell ip -4 addr show wlan0` and `adb shell ping -c 2 <mac-ip>`. A USB cable alone doesn't give the phone a route to the server, and USB must be set to file-transfer mode.

**Images.** Scene images go through a shared `sceneImagesCacheManager` (`lib/image_cache_manager.dart`: 30-day cache, 500 objects) together with `cached_network_image`. Use that manager instead of creating new caches.

**Auth (AWS Cognito via `flutter_appauth`)**
- Config lives in `lib/config/auth_config.dart`: client ID, user pool `us-east-2_RlzSOWfNF`, discovery URL, and the redirect `deu64://oauth2redirect` / logout `deu64://logout`. The redirect scheme `deu64` must match `appAuthRedirectScheme` in `android/app/build.gradle.kts` and the callback/sign-out URLs set in Cognito.
- There is one `AuthService` (`lib/services/auth_service.dart`; the old `lib/auth/auth_service.dart` was merged into it). It keeps the session: the refresh token is saved with `TokenStorage` (`lib/auth/auth_token.dart`, `flutter_secure_storage`), while the access and ID tokens stay in memory. `restoreSession()` renews the session at startup (`LoadingScreen` skips the login when it returns true), `validAccessToken()` gives a Bearer token for protected APIs and renews it a minute before it expires, `email`/`userId` read the ID token claims, and `logout()` clears the tokens and calls Cognito's `/logout` through `endSession` (with `client_id` and `logout_uri`). An `invalid_grant` on refresh deletes the saved token; other failures (e.g. no network) keep it. The Home has a "Cerrar sesión" button, and `LoadingScreen` passes the same `AuthService` instance to `LoginPage` and `HomeScreen`. In tests, `AuthService` takes `appAuth`, `tokenStorage` and `clock`; `test/helpers.dart` has `MemoryTokenStorage`, `fakeJwt` and `FakeAuthService(hasSession: ...)`.
- Background notes on the Cognito setup: `Development Coginito Flutter.md` and `Proceso_Cognito/`.

Many files also keep older versions of functions commented out above the active one, with dated notes from the author. Leave those notes alone unless asked to clean them up.
