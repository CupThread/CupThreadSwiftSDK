# AGENTS.md — CupThread Apple SDK

## Repository Purpose
`CupThreadSwiftSDK` is the official Apple SDK for [CupThread.com](https://cupthread.com) (iOS 17+, macOS 14+, visionOS 1.0+, tvOS 17+).

## Multi-Repo Ecosystem
- **CupThread Platform**: [`CupThread.com`](https://cupthread.com) (Main SaaS website & backend API)
- **Apple SDK**: [`CupThread/CupThreadSwiftSDK`](https://github.com/CupThread/CupThreadSwiftSDK) (SwiftUI / SPM / XCFramework)
- **Android SDK**: [`CupThread/CupThreadAndroidSDK`](https://github.com/CupThread/CupThreadAndroidSDK) (Kotlin + Jetpack Compose)
- **Agentic Coding & CLI**: [`CupThread/CupThreadAgenticCoding`](https://github.com/CupThread/CupThreadAgenticCoding) (AI Skills, CLI tools)

## Architecture & API Contract
- Public endpoints live under `/api/v1/public/*` and `/api/v1/*` on `https://api.cupthread.com`:
  - `GET /api/v1/public/config/:appKey` — App configuration, theme, allowed platforms, changelog copy.
  - `GET /api/v1/public/columns/:appKey` — Kanban board columns for roadmap.
  - `GET /api/v1/public/versions/:appKey` — App release versions.
  - `GET /api/v1/public/apps/:appKey/changelog` — Published release notes & changelog entries.
  - `POST /api/v1/public/apps/:appKey/changelog/subscribe` — Email subscription.
  - `POST /api/v1/public/apps/:appKey/changelog/unsubscribe` — Unsubscribe from updates.
  - `GET /api/v1/public/digest/unsubscribe?token={token}` — Weekly-digest unsubscribe confirmation page (non-destructive; JSON-only clients receive `405` with `Allow: POST`).
  - `POST /api/v1/public/digest/unsubscribe` — RFC 8058 one-click weekly-digest unsubscribe (token via query string, form field, or JSON body; idempotent replay).
  - `PUT /api/v1/public/apps/:appKey/user` — Report user attributes (paying status, MRR). Payment attributes are HMAC-SHA256 signed: the backend-delegated `userAttributesSigner` provider on `FeedbackClient` is the recommended integration (SEC-19) — the host's server holds the SDK signing secret and signs the canonical string the SDK builds; the embedded `FeedbackClientConfiguration.signingSecret` path is debug/internal-only (an extracted secret lets any user forge verified payment attributes). Each verified `(userToken, timestamp, signature)` signing tuple is single-use (`409 replayed_signature` → `FeedbackClientError.replayedSignature`, non-retryable automatically; because public overloads truncate corrected time to whole seconds, wait for the timestamp second to advance before retrying identical attributes, #663); signed and unsigned writes also surface a recoverable `409 user_token_identity_mismatch` (`FeedbackClientError.userTokenIdentityMismatch`, #653) resolved via `POST /api/v1/me/link` and retried for the same `(Clerk account, userToken)` cohort (re-evaluate instead of replaying if either identity changed).
  - `POST /api/v1/me/link` — Link anonymous `X-User-Token` profile to a Clerk session. Unclaimed anonymous profiles merge into the account's existing profile in one transaction and return `200` (multi-install recovery, #661); `409 already_linked` (`FeedbackClientError.alreadyLinked`) applies only when confirmed to a different account.
  - `POST /api/v1/me/erase` — Self-service GDPR erasure, including Clerk-verified email-keyed PII scoped to `appKey` (`endUserId` omitted on `200` when only profileless strands were scrubbed). Returns retryable `503` (`FeedbackClientError.serviceUnavailable` with `Retry-After`) before any mutation if verified-email lookup fails (#654).
  - `GET /api/v1/feature-requests` — Feature requests list and search with `q` query parameter.
  - `GET /api/v1/feature-requests/:id` and `GET /api/v1/feature-requests/:id/comments` — Single feature request details (optional `X-User-Token`) and paginated comments, both accepting an optional `appKey` query parameter (#662) so cross-app ids answer uniform `404`.
  - `POST /api/v1/feature-requests/:id/vote` — Cast vote on a feature request (insert-only; idempotent).
  - `DELETE /api/v1/feature-requests/:id/vote` — Remove vote on a feature request (idempotent).
  - `POST /api/v1/uploads/sessions` → `PUT /api/v1/uploads/{uploadId}` — Create an upload session, then stream attachment bytes into its pre-allocated slots (the legacy `POST /api/v1/uploads/r2` endpoint was retired to a `410 endpoint_removed` tombstone in the September 2026 API sync; the legacy `POST /api/v1/uploads/images` endpoint remains registered server-side — with optional pre-parse `X-App-Key` / `X-Upload-Session-Token` headers — but this SDK has no call site for it). Upload receipts decode the live `UploadedFileResponse` fields (`uploadId`, `status`, `stored`, `filename`, `mimeType`, `size`, `sha256`; #643); `downloadUrl` is legacy/not served by current deployments and falls back to the opaque slot upload URL while preserving the SEC-32 origin guard when present. Session contention and settle lease loss return retryable `409 upload_slot_busy` (`FeedbackClientError.uploadSlotBusy`, #645/#651), isolate parse pressure returns retryable `503 upload_isolate_busy` (`FeedbackClientError.uploadIsolateBusy` with `Retry-After`, #645), and settled/exhausted items return terminal `409 already_uploaded` / `upload_slots_exhausted` (`FeedbackClientError.uploadSessionInvalid`). Upload slot URLs are restricted to same-origin relative paths or same-host absolute `http`/`https` URLs matching `configuration.baseURL.host`; off-origin values are rejected (`FeedbackClientError.invalidResponse`) before any network write occurs.
  - **Clerk session liveness (SEC-94 / SEC-95, #652)**: Public roadmap, feature-request, comment, vote, changelog, columns, and versions surfaces enforce Clerk account liveness when a session bearer is presented — banned/locked/deleted accounts reject with `401` (`FeedbackClientError.authenticationRequired`; discard a stored Clerk session only when the request actually presented that session and the host's Clerk integration confirms it was rejected — otherwise treat as signed-out/retry), and server-side verification unavailability returns `503` with `Retry-After` (`FeedbackClientError.serviceUnavailable`; retry with backoff).
  - **Developer console endpoints (out of scope for this SDK, #655)**: `/api/v1/console/me` and `/api/v1/console/bootstrap` (including `removalConflicts` and `removalConflictNotice`) are developer-console / CLI endpoints and have no client or model surface in this end-user Apple SDK.
- **Request Headers & Metadata Correlation**:
  - Every API request carries `X-Request-Id` (session/per-request correlation) and `X-SDK-Version` (semver from `FeedbackClient.sdkVersion`, e.g. `0.1.0`).
  - Feedback submissions on `POST /api/v1/feedback` report `metadata.sdk` (`cupthread-apple/<semver>`) and `metadata.sdkVersion` (`<semver>`), distinct from the host application's own version (`appVersion`).

## Development & Testing
- Run test suite: `swift test`
- Run linter: `swiftlint lint --strict` (config in `.swiftlint.yml`; installed via `brew install swiftlint`, never as an SPM plugin — same zero-dependency rule as the doc pipeline)
- Release SDK: `node scripts/release.mjs --version <semver>` (preflighted, draft-release-first publication — see the runbook)
- Release runbook (preflight checks, publication order, per-stage failure recovery, rerun semantics): `docs/release-runbook.md`
- Release dry-run verification: `node scripts/release.mjs --version <semver> --dry-run`
- Release smoke test (after publishing a release): run the `Release Smoke Test` workflow (manual dispatch or automatic on release publish) — it proves the published tag resolves as a source package and the CDN artifact imports as a binary target with the advertised checksum
- Build docs site: `scripts/build-docs.sh docs-site` (DocC source of truth lives in `Sources/CupThreadFeedback/CupThreadFeedback.docc/`)
- Simulator testing: Use the `Demo/` project (`Demo/CupThreadDemo.xcodeproj`). Use the `axe` CLI for simulator automation.

### Testing Policy (local-first, CI as safety net)
Test locally before pushing; let CI do only what a Mac cannot. The repo is public, so Actions minutes are free — this policy exists for fast feedback and as insurance if the repo ever goes private (macOS runners bill at 10×).

1. **Local gate before every push (mandatory)**:
   - Small or targeted change: run the affected suites only, e.g. `swift test --filter FeedbackClient`, plus `swiftlint lint --strict`.
   - Large or cross-cutting change, and anything touching release scripts/packaging: full `swift test`.
2. **Platform scope**: iOS is the primary target; the other platforms only need to compile. Note that local `swift test` compiles for macOS only — it does **not** prove tvOS/visionOS slices compile. Cross-platform compile safety (`#if os(...)` branches, API availability) is CI's job (see CI layers below); don't assume a green local build covers it.
3. **CI layers** (`.github/workflows/ci.yml`):
   - Pull requests: `lint` + `swift test` + a single iOS archive slice (`build-ios`), whose job also compiles a Release iOS build with `SWIFT_TREAT_WARNINGS_AS_ERRORS=YES` as the Swift 6 diagnostics gate (a plain build, not the archive — see the note in `ci.yml`). Keep PRs under this cheap gate.
   - Push to `main`: full 7-platform archive matrix (`build-platforms`) + the Demo interactive UI test (`ui-tests`) + `release-dry-run`. This is the only place cross-platform compile regressions are caught, immediately after merge; the UI test is the safety net for first-render and navigation regressions in the SDK's SwiftUI surfaces. Run the same UI flow locally before pushing view changes, resolving the simulator exactly the way the `ui-tests` job does:
     ```sh
     SIM_UDID=$(xcrun simctl list devices available | awk -F '[()]' '/iPhone/ && /\(Shutdown\)|\(Booted\)/ {print $2; exit}')
     xcodebuild test \
       -project Demo/CupThreadDemo.xcodeproj \
       -scheme CupThreadDemo \
       -destination "id=$SIM_UDID" \
       -only-testing:CupThreadDemoUITests/CupThreadDemoUITests/testInteractiveNavigationAndVotingFlow
     ```

     Don't write the destination as a bare `name=` (`platform=iOS Simulator,name=iPhone 17 Pro`): xcodebuild normalizes it to `OS:latest`, so it stops matching as soon as the newest installed runtime drops that device (this silently broke `name=iPhone 16` once iOS 27 runtimes were installed). A hardcoded UDID only exists on one machine. The `id=` form above runs on any machine and any set of installed runtimes.
4. **Before cutting a release**: run the full `swift test` locally, then confirm the latest `main` CI run (matrix + dry-run) is green before invoking `scripts/release.mjs`.

### Supported Platform Matrix & Release Triage
The SDK targets four Apple operating systems across seven release archive slices:
| Platform Slice | Generic Xcodebuild Destination | Target OS Version | Architectures |
|---|---|---|---|
| `ios` | `generic/platform=iOS` | iOS 17.0+ | arm64 |
| `ios-simulator` | `generic/platform=iOS Simulator` | iOS 17.0+ | arm64, x86_64 |
| `macos` | `generic/platform=macOS` | macOS 14.0+ | arm64, x86_64 |
| `visionos` | `generic/platform=visionOS` | visionOS 1.0+ | arm64 |
| `visionos-simulator` | `generic/platform=visionOS Simulator` | visionOS 1.0+ | arm64, x86_64 |
| `tvos` | `generic/platform=tvOS` | tvOS 17.0+ | arm64 |
| `tvos-simulator` | `generic/platform=tvOS Simulator` | tvOS 17.0+ | arm64, x86_64 |

#### Failure Triage
- **Platform compilation errors**: If an archive slice fails with an unavailable API error (e.g. `RoundedBorderTextFieldStyle` is unavailable on tvOS; certain sheet or navigation styles differ between macOS and tvOS):
  1. Inspect the error output to identify the missing or unavailable symbol.
  2. Use `#if os(...)` conditional compilation to branch platform-specific presentation (e.g., `#if os(tvOS)` vs `#if os(iOS) || os(visionOS)`).
  3. Validate the single slice locally with:
     ```sh
     xcodebuild archive \
       -scheme CupThreadFeedback \
       -destination 'generic/platform=<Platform>' \
       -archivePath /tmp/<Platform>.xcarchive \
       SKIP_INSTALL=NO \
       BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
       -quiet
     ```
- **XCFramework assembly errors**: The SPM product is static, so each archive installs a bare `CupThreadFeedback.o` instead of a dylib framework. `scripts/release.mjs` wraps each slice's object into a static `.framework` (`libtool -static` plus the generated header and swiftmodule), verifies all seven static slices (archs via `lipo`, `FeedbackClient` symbols via `nm`, swiftmodule interfaces per arch) before invoking `xcodebuild -create-xcframework`, and finishes with a consumer-probe package that imports and statically links the assembled XCFramework. If a slice is missing or fails verification, check the preceding archive step logs for compiler or toolchain warnings and errors.
- **CI platform matrix**: The full 7-slice `build-platforms` matrix and `release-dry-run` run on every push to `main` (not on pull requests — see Testing Policy). A failure there means a cross-platform compile regression just merged: fix forward on a PR, validate the single failing slice locally with the `xcodebuild archive` command above, and merge again.

## Parallel-Build Compilation Cache (Xcode 26+)

When several agents build this repo in parallel (one Git worktree each), give every worktree its own DerivedData and share one compilation-cache (CAS) store so worktrees reuse each other's compiled artifacts. On Xcode 27+, prefix mapping keeps cache keys independent of each worktree's absolute path:

```bash
WORKTREE_ROOT="$(pwd)" xcodebuild <usual build arguments> \
  COMPILATION_CACHE_ENABLE_CACHING=YES \
  COMPILATION_CACHE_CAS_PATH="$HOME/Library/Developer/Xcode/DerivedData/CompilationCache.noindex" \
  SWIFT_ENABLE_PREFIX_MAPPING=YES SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES \
  CLANG_ENABLE_PREFIX_MAPPING=YES CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES \
  SWIFT_OTHER_PREFIX_MAPPINGS="$WORKTREE_ROOT=/^wt" \
  CLANG_OTHER_PREFIX_MAPPINGS="$WORKTREE_ROOT=/^wt" \
  COMPILER_INDEX_STORE_ENABLE=NO INDEX_ENABLE_DATA_STORE=NO
```

Rules:

- Never point two concurrent builds at one DerivedData; the CAS path above is the only shared location. A cold build in a new worktree should hit the shared cache for nearly everything.
- Enabling prefix mapping changes every cache key: the first build after enabling repopulates the cache once.
- Turn prefix mapping OFF for targets that resolve files through `#filePath` (snapshot/reference-image tests) and for builds that collect code coverage: `SWIFT_ENABLE_PREFIX_MAPPING=NO SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=NO CLANG_ENABLE_PREFIX_MAPPING=NO CLANG_ENABLE_PROJECT_PREFIX_MAPPING=NO`.
- Keep module caches per-DerivedData; never share or symlink a ModuleCache between worktrees.
- Quote any setting value containing `$(...)` on the xcodebuild command line, or the shell expands it to empty.
- `swift test` in local SwiftPM packages does not read these settings; run it as usual.

## Documentation Pipeline
- DocC site is published to GitHub Pages (`cupthread.github.io/CupThreadSwiftSDK`) by `.github/workflows/docs.yml` on every push to `main`.
- Documentation MUST be built via `xcodebuild docbuild` + `docc process-archive transform-for-static-hosting` (see `scripts/build-docs.sh`).
- Do NOT add `swift-docc-plugin` (or any doc plugin) to `Package.swift`. Package-level dependencies are resolved by every consumer of this SDK, so a plugin would force all source-package users to fetch it; the xcodebuild route keeps the manifest dependency-free. This is a deliberate, permanent decision — do not "simplify" to the plugin route later.

## Quality Rules
1. Keep the library zero-dependency outside Apple frameworks.
2. Maintain backward compatibility across iOS 17+, macOS 14+, visionOS 1+, and tvOS 17+.
3. Maintain type consistency with CupThread Public API schema.
