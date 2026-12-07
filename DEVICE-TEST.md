# Frame for iPhone

Open **Frame.xcodeproj** on a Mac with Xcode 27 or later and the iOS 27 SDK. Select the **Frame** scheme. In **Frame → Signing & Capabilities**, select your personal or developer team. If the bundle ID is unavailable to that team, change it to one you own. Select your iPhone running iOS 27, enable Developer Mode if prompted, then press Run. For the simulator, select an iOS 27 iPhone destination and press Run. The project uses only Apple frameworks and has no package downloads or code generation step.

Choose **Explore the demo** on the welcome screen. Open **Open Film Sessions** on Home and download the season. Its two trailer episodes are real HTTPS MP4 downloads. **Big Buck Bunny** uses adaptive HLS and offers a 480p rendition. The demo keeps each profile on this iPhone. To use the household service, sign out of the demo, open the welcome screen’s gear, enter the HTTPS Worker and relay origins, then connect. The live service uses its existing Cloudflare Access, Frame account, profile and playback-ticket flows.

## Two-episode device check

1. On Wi-Fi, open the demo anthology and download the season. In Downloads, wait for **Watch offline** on both episodes. Check the storage total. Open the avatar menu, switch profiles, and check that those episodes are visible only in the original profile.
2. Enable airplane mode and turn Wi-Fi off. Fully close Frame and open it again. Play episode 1 from Downloads, scrub halfway, pause, and note the elapsed time. Close the player and tap the same episode. Playback should resume within a few seconds of that time.
3. Close the player and reconnect. On Home, tap the episode in **Continue Watching**. Check the episode and time, then open Downloads and play episode 2 offline. Marking episode 1 watched should remove it from Continue Watching.
4. With a live account and two provider-authorised episodes, repeat steps 1–3. In the avatar menu, check that pending changes reach zero. On a second signed-in client, select the same profile and compare the saved position. Demo mode has no remote account to sync against.
5. On hardware, also test locking the screen and returning, rotation, Picture in Picture and its restore button, AirPlay routing, Wi-Fi-only transfers on cellular, and background completion after iOS suspends the app. Force-quitting during a background transfer may require a retry. Repeat with VoiceOver, a large text size and Reduce Motion.

## Playback and offline contracts

The device target uses SwiftUI screens and controls over AVPlayerLayer. Apple supplies the system AirPlay route picker, Picture in Picture window, and external identity-provider sign-in surface. Download records associate the server, account, profile and episode. A ready local copy takes priority across playback entry points. A protected profile still requires its PIN after a cold start.

The live playback ticket retains its existing stream, variant, subtitle and URL expiry fields. Optional `intro` and `recap` intervals use numeric `start` and `end` in seconds. Clear offline media requires a provider grant in the ticket, for example `"download":{"allowed":true,"expiresAt":1800000000,"requiresPersistentKey":false}`. The offline expiry is Unix seconds, independent of the streaming URL expiry. Omit the offline expiry only for perpetual rights. The existing Worker can stream without any of these optional fields. The client declines downloads when a grant is absent, denied, expired, or requires a persistent DRM key. FairPlay offline titles require a provider licence-server integration. No licence server or account credentials are bundled.

## Verified build

[Run 47754199257](https://github.com/realgorgan/frameios/actions/runs/47754199257) built the Release iPhone app at 0bb13ded and passed 17 core tests. The iPhone simulator downloaded both MP4 trailers, reopened the app with demo connectivity set to offline, resumed the first episode near its saved time from Downloads and Home, and played the second local episode after another offline relaunch. The delivered binary is ARM64 with a minimum deployment target of iOS 27.0. Physical radio transitions, HLS background completion, AirPlay, Picture in Picture, and household-server sync still require a device or live credentials.

## Automated checks

`swift test` runs core tests on macOS. To build an unsigned device binary, run:

```sh
xcodebuild -project Frame.xcodeproj -scheme Frame -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

With an iOS 27 iPhone simulator installed, run `bash scripts/test-iphone.sh`. The UI test downloads two real episodes, relaunches with the demo's connectivity state forced offline in Debug, seeks, resumes and reopens Home online. It leaves the simulator's network interface enabled. The physical-device checklist covers the actual radio transition.

## Sample credits

* **Sintel trailer** — Blender Foundation / [Sintel](https://durian.blender.org/sharing/), CC BY 3.0. Served by W3C.
* **Big Buck Bunny trailer and film** — © 2008 Blender Foundation / [Big Buck Bunny](https://peach.blender.org/about/), CC BY 3.0. Trailer served by W3C, HLS film by [Mux](https://test-streams.mux.dev/).
* [Creative Commons Attribution 3.0](https://creativecommons.org/licenses/by/3.0/). The original video credits are retained. Frame groups the trailers into a demo season and creates its own abstract poster artwork.
