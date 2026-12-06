# Frame iOS test build

Tested source revision: `820c4e346cda1fd8ba461cb221ae09f0fd68c1bd`.

[Successful GitHub Actions run #2](https://github.com/realgorgan/frameios/actions/runs/47657116363)

[Download unsigned iPhone IPA artifact](https://github.com/realgorgan/frameios/actions/runs/47657116363/artifacts/15990457692). Extract Frame-unsigned.ipa from the ZIP, sign it with your sideloading tool and install on iOS 17 or later. Build 1.0.0 (1), bundle ID au.com.jordanlindsay.frame. The artifact is retained until 20 December 2026 UTC.

| Check | Result |
| --- | --- |
| Swift core tests | Passed: 16 tests, zero failures |
| arm64 iPhone compilation with xtool | Passed; unsigned Frame.ipa produced |
| iPhone simulator compilation with xtool | Passed |
| Simulator installation and launch | Passed; process au.com.jordanlindsay.frame launched |
| Simulator screenshot | Captured in the build diagnostics artifact |
| Artifact upload | Passed |
| Physical iPhone signing/installation | User sideloading required; not tested here |
| Live Cloudflare and Frame sign-in | Not tested |
| Live media playback and offline download | Not tested |
| Cross-device sync and accessibility | Not tested |

Toolchain: Apple Swift 6.3.3, Xcode 26.6 SDKs; compilation performed with xtool. The first workflow was superseded after a slow simulator startup delayed artifact publication. The updated workflow publishes the IPA before simulator checks and limits the launch check to five minutes; run #2 completed successfully.

Artifact ZIP SHA-256: `e016d9fabd7ac591f87c5607e863e279bcc09f91e84abc86f1d9c6c36eaf3ec7`.

See FEATURE-STATUS.md for release gates and features still requiring implementation or verification. This is a development test build, not the complete production release.
