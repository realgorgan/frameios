# Frame for iPhone

Open **Frame.xcodeproj** in Xcode 27, choose your signing team, select an iPhone running iOS 27, and press Run. Choose **Explore the demo** to stream and download without a Frame account. The **Frame iOS 27** workflow produces the unsigned iPhone IPA.

[Build instructions, provider contract, sample credits, and offline device checklist](DEVICE-TEST.md)

## Earlier xtool build

The following notes and the separate BUILD-STATUS and FEATURE-STATUS files describe the earlier xtool prototype.

## Build

Upload this directory's contents to the root of realgorgan/frameios, including .github/workflows/ios.yml. Push to main or manually run the Build Frame iOS workflow. It runs core tests, compiles an unsigned iPhone IPA with xtool, builds a simulator app, and checks simulator launch. Download Frame-unsigned-iphone from the successful Actions run. Sign the IPA using your sideloading tool before installation.

The macOS runner already provides the iOS SDK. No Apple password or certificate is needed to compile the unsigned package. GitHub Actions run #2 passed all 16 core tests, both device/simulator builds, and the iPhone simulator launch check. See BUILD-STATUS.md for the tested revision and download.

## App

Home, Browse, Search, Downloads and My Frame provide movie, TV and anime discovery, episodic playback and downloads. Accounts use Cloudflare Access followed by Frame authentication; saved cookies live in Keychain. Playback uses the relay exclusively. Native AVKit controls support quality, audio, subtitles, speed, AirPlay and Picture in Picture. Profiles, PIN verification, lists, feedback, preferences and progress use a locally cached household state with revision-based sync.

Downloads use native background HLS/MP4 sessions, local captions and artwork, a two-transfer queue, and Wi-Fi-only options. Offline mode does not request new playback tickets or sync profiles. iOS-compatible source codecs and the source's actual tracks determine playback availability. External caption overlays may not travel to AirPlay or Picture in Picture.

Default addresses are https://frame.jordanlindsay.com.au and https://relay.frame.jordanlindsay.com.au. Configure them on the sign-in screen if different. The Worker must be allowed to resolve relay sources through its server-side Access policy; a phone's Access cookie cannot repair a blocked Worker-to-relay request.

## Release gate

All agreed features remain in first-release scope. This development build still requires actual Cloudflare login, device streaming, background-download, offline, sync-conflict, and accessibility verification. Do not treat source preparation as successful validation. FEATURE-STATUS.md identifies remaining functional work as well as verification.
