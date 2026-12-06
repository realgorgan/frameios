# Frame iOS development build status

This project remains an uncompiled development build. No IPA has been generated. No source has been uploaded to GitHub: the connected integration rejected writes to `realgorgan/frameios` with HTTP 403, including a retry after the user requested continuation. A local Git push also failed because the execution environment could not resolve github.com.

## Implemented in source, awaiting compiler and device verification

- Native dark SwiftUI interface with Home, Browse, Search, Downloads and My Frame.
- Cinematic featured artwork and horizontal title rows, movie/TV/anime catalogue requests, genre browsing and incremental scrolling.
- Title details, cast, available trailer links, TV season selection, episode playback, anime episodes, and related-title rows.
- Cloudflare Access login, Frame password derivation, cookie persistence in Keychain, reconnect and sign-out.
- Account-scoped cached household state, profile selection, existing profile PIN verification, profile creation/editing, Kids browsing filters and local preference controls.
- My List, likes/dislikes/more-like feedback persistence, recent viewing and profile-specific playback history.
- Optimistic revision-based sync with conflict retries and a persistent local outbox. Sync attempts stop in offline mode.
- Native AVKit playback, relay quality selection, alternate audio/subtitles, external WebVTT rendering, caption size, speed, local resume, intro skipping when saved markers exist, next-episode controls and within-season autoplay.
- HLS aggregate and MP4 background downloads; a two-transfer queue; saved external subtitles and poster artwork; Wi-Fi-only sessions; season downloads; pause/resume/delete/retry.
- Downloaded-file validation and local playback without requesting a stream ticket.
- GitHub Actions workflow for core tests, an unsigned iPhone IPA, a simulator build and a simulator launch check.

## Still required before the agreed complete first release

- A successful real compiler run, core test run, simulator launch and real-device test pass.
- Verification of the configured Cloudflare identity provider in the embedded authentication sheet.
- User-selectable audio/subtitle download bundles, accurate disk-use reporting and more complete offline title browsing.
- Recommendation ranking that actually uses the saved feedback; current rows use catalogue popular/top-rated and related-title candidates.
- Reliable source-backed intro/credit markers, cross-season next-episode transitions, and configurable streaming/download quality defaults.
- Confirmation of sync conflict behavior across real web and iOS sessions, offline profile isolation, and background transfers across app termination.
- Full iPhone/iPad layout and accessibility verification, remote-output caption behavior, codec coverage and expired-ticket recovery testing.

These are release gates, not changes to the agreed launch scope. The first test IPA, once compiled, will be a development test build rather than a claim that every release feature has passed.
