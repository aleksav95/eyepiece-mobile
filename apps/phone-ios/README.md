# eyepiece-mobile: tinkerglass on an iPhone

An iPhone app for goggles with [tinkerglass](https://github.com/tinkerglass-org/tinkerglass): a draft,
to discuss. It lives in a fork of tinkerglass because it is built from the same web app; everything
it adds is in this folder, `host/web/src/lib/native.ts` and small changes next to it in `host/`.

## v2 draft: the web app on an iPhone

The app shows tinkerglass' own web app (`host/web`, built into it) in a web view, so it looks and
behaves like the site, the mods' own settings panels included. Native code adds what iOS gives no
web page (`App/Sources/NativeBridge.swift`, `host/web/src/lib/native.ts`):

| | How | Works with released goggles |
|---|---|---|
| Watch | Screen Cast over TCP, v1's player (PiP, recording, Fill, Landscape) | yes |
| Set up Wi-Fi | Network's Set up from phone | with a Network mod that has it (no release yet) |
| Mods catalogue | the site | yes (needs internet) |
| Status, settings, panels, logs, restart | the control protocol over Wi-Fi, port 47805 | **no: nothing serves it yet** |
| Install, update, stop, start at power-on, uninstall | need ADB, so a computer | no |

Open before the goggles can serve the control link over Wi-Fi:

- **Pairing.** The protocol has no authentication, because USB needs none, and it can read and write
  files as root. Proposal: a code shown on the goggles once, the CPace exchange Set up from phone
  already uses, then a key each side keeps and an encrypted channel.
- **What a phone may do.** Status, settings, logs and restart are enough for this app; not the root
  shell of control protocol 2.
- **Control protocol 2** (pull requests 150 and 151) moves install, start and stop to the link. With
  it they could work here too; an install over Wi-Fi needs an answer to a connection that drops.

How to build it is [below](#build-the-ios-app). Without goggles:

```sh
node apps/phone-ios/tools/fake-goggles.ts --bundle=out/tinkerglass-<version>.zip [mod.zip ...]
node apps/phone-ios/tools/fake-bridge.mjs --file=lv.h264     # the picture, and what Connect finds
xcrun simctl launch booted org.tinkerglass.viewer -findHost 127.0.0.1
```

Tried in the simulator against these stand-ins. On Goggles 3, finding them and
the picture work; nothing there serves the control link yet, so the rest is simulator only.

A native iPhone and iPad viewer for the goggles' **Screen Cast** over Wi-Fi: the drone's video
with the OSD, as DJI's goggles encode it (H.264), with the lowest delay iOS offers. It speaks the
Screen Cast protocol of `main` (`mods/screencast/bridge/bridge.h`, protocol 5) and needs nothing
new on the goggles: Network and Screen Cast as they are.

No ADB, no root, no account. iOS 17 or newer.

## Use

1. On the goggles: More → tinkerglass → Mods → **Network** on (hotspot, or join a network), then
   **Screen Cast** on.
2. Join the iPhone to the goggles' Wi-Fi. iOS may say it has no internet: stay on it.
3. Open the app, tap **Find goggles** (or type `192.168.4.1`, or `host:port`), and allow Local
   Network when iOS asks.

**On your own Wi-Fi instead of the hotspot**, set up from the phone (needs a Network mod
change that is not published yet): on
the goggles choose **Set up from phone** (same Network page; they show a 6-digit code), join the
iPhone to their hotspot, and in the app tap **Put the goggles on your Wi-Fi…**: the network's name,
its password, the code. The goggles join it; put the iPhone on the same network, switch Screen Cast
on again and tap Find goggles. If they cannot join, their hotspot comes back and the app says why.
The password travels encrypted with a key made from the code, and the app does not keep it. You type
the name yourself: iOS gives ordinary apps no list of networks.

Tap the picture for the panel: size, frame rate, bitrate, latency p50/p95 (bridge stamp to the
display layer, from PING/PONG clock sync), round trip, drops here and at the goggles, reconnects,
**Disconnect**, **Record**, **Picture in Picture**, **Fill** and **Landscape**. Swiping home while
watching goes to PiP. When the panel hides, so do the status bar and the home indicator. **Fill**
crops the picture to fill the screen; **Landscape** turns the app sideways while watching (for a
phone on a stand) and frees it again on the connect screen. Both are remembered. Held upright,
the buttons after Disconnect show only their icons.

**Record** saves the stream as an MP4 in Photos (iOS asks once for permission to add to Photos;
the app cannot see your library). The clip is the goggles' own H.264, written as it arrives with no
re-encoding, so recording costs no quality or battery to speak of. It starts at the next key frame
(within about a second), shows a red dot and the running time, and is saved when you press Stop,
Disconnect, or the stream drops; it keeps recording in PiP. If the picture changes size the clip so
far is saved and a new one starts. Without Photos access clips go to Files → On My iPhone →
tinkerglass.

Screen Cast streams to **one viewer at a time**; a second one is told so. The stream has no
password or encryption: anyone on that network can watch, so change the hotspot's default password.

## How it works

| Piece | What |
|---|---|
| `Sources/TinkerglassCore` | Foundation only. `Wire` (HELO, PING, QUIT; the record reader that skips an earlier session's bytes up to the INFO with our nonce, and takes a refusal DONE that comes before any INFO), `H264` (Annex-B units, parameter sets, AVCC), `AuQueue` (at most 4 units, drop to the next key frame when behind), `ClockSync` (shortest round trip wins), `LatencyStats`, `RateMeter`, `Discovery` (reply parsing, sweep order), `ReconnectPolicy` and `Problem` (what to tell the user) |
| `Sources/TinkerglassNet` | `ScreenCastClient`: Network.framework TCP to port 47800, never over cellular, PING once a second, silence timeout 3 s, QUIT on leaving. `Discoverer`: UDP `TGD?` to 47801 at the hotspot address and each broadcast address every 250 ms, then to every address of the phone's network (up to a /22), 32 every 200 ms; `SetupExchange` and `NetworkSetup` (tell the goggles which Wi-Fi to join: CPace with the code; the goggles' side is a change to the [Network mod](https://github.com/tinkerglass-org/tinkerglass-mod-network) that is not published yet) |
| `Sources/TinkerglassVideo` | `SampleBufferFactory` (format description from SPS/PPS, AVCC sample buffers marked display-immediately), `DisplayRenderer` (`AVSampleBufferDisplayLayer`; recovers from a failed decoder at the next key frame), `FrameDecoder` (VideoToolbox, for tests and `tgcast-check`), `ClipRecorder` (MP4 by `AVAssetWriter` passthrough: starts at a key frame, waits for the next one after a gap, reports a format change) |
| `Sources/TinkerglassViewer` | `ViewerModel` (phases, retries: 3 attempts after 1, 2, 4 s, counted again after a session that delivered video; leave in the background, come back when active; recording, handing finished clips to a `ClipSaver`) and the SwiftUI screens, `SetupModel` and its sheet; shared with the macOS harness |
| `App/` | The iOS app: entry point, picture-in-picture, screen kept on while watching, `PhotosClipSaver` (recordings to Photos, or to Documents without access), `ViewOptions` (fill, landscape lock); `project.yml` for XcodeGen, `Config/Signing.xcconfig` |
| `tools/make-icon.swift` | Draws the app icon (`App/Resources/Assets.xcassets`) from the tinkerglass mark, `docs/images/mark.svg`: `swift tools/make-icon.swift App/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png` |
| `tools/fake-bridge.mjs` | A stand-in for the goggles' bridge that plays a recorded H.264 file, for testing without goggles |

Discovery without Apple's multicast entitlement: sending to a broadcast address needs it on iOS,
unicast does not. On the goggles' hotspot the address is always 192.168.4.1 (asked directly); on a
joined network the sweep finds them (their Wi-Fi chip sleeps and misses broadcasts anyway).

## Build the iOS app

Needs a Mac with Xcode 16 or newer, and what tinkerglass itself needs to build its web app
(Node.js, pnpm and the Android NDK: [docs/dev.md](../../docs/dev.md)).

```sh
brew install xcodegen
pnpm install                  # in the repository's root
apps/phone-ios/tools/embed-web.sh   # builds the web app into the iPhone app; again after every change of it
cd apps/phone-ios/App
xcodegen                      # writes Tinkerglass.xcodeproj
open Tinkerglass.xcodeproj
```

Put your team in `App/Config/Local.xcconfig` (copy `Local.xcconfig.example` there; it is not committed,
so running `xcodegen` again keeps it). A free Apple ID works; its builds expire after 7 days. If
Apple says the bundle ID is taken, set your own `PRODUCT_BUNDLE_IDENTIFIER` there too. A team picked
in Xcode under Signing & Capabilities works as well, until the next `xcodegen`. Choose your
iPhone, Run. Without XcodeGen: File → New → Project → iOS App, add
`App/Sources/*.swift`, add the local package `apps/phone-ios` and its `TinkerglassViewer` product,
and copy the Info.plist keys from `project.yml` (`NSLocalNetworkUsageDescription`,
`UIBackgroundModes: audio`).

## Test without Xcode or goggles

The libraries also build for macOS with the Command Line Tools.

```sh
cd apps/phone-ios
swift test                                   # wire format, H.264, queue, clock, discovery, decoding
node tools/fake-bridge.mjs --file=lv.h264    # a fake goggles bridge on 127.0.0.1:47800
swift run tgcast-check --host=127.0.0.1      # connect, decode, report (as the app does)
swift run tgcast-check --discover --extra=127.0.0.1
swift run tgcast-check --model --host=127.0.0.1 --seconds=20   # the app's model: phases and retries
swift run tgcast-check --model --host=127.0.0.1 --seconds=10 --record=/tmp/clips   # …recording too
swift run TinkerglassViewerMac --address=127.0.0.1 --connect   # the app's screens in a Mac window
```

A recording to play: `tg screencast --out=lv.h264` with goggles, or any H.264 without B-frames
and with SPS/PPS before each key frame, e.g.
`ffmpeg -f lavfi -i testsrc2=size=1920x1080:rate=30 -t 10 -c:v libx264 -x264-params keyint=30:bframes=0:repeat-headers=1 -f h264 lv.h264`.
`fake-bridge.mjs` options: `--garbage=N` (stale bytes and a stale INFO first), `--drop-after=S`
(lose the link), `--stop-after=S` (DONE "the bridge was stopped"), `--port`, `--fps`, `--size`.

Against real goggles from a Mac: put the goggles in join mode on your network (or join the Mac to
their hotspot) and run `swift run tgcast-check --discover`.

In a sandboxed shell, Swift's macro plugins may fail to write to the system temp folder (`plugin
for module 'TestingMacros' not found`): set `TMPDIR` to a writable folder.

## Not done

- HEVC, frame-rate and bitrate control, `/status`: these come with the `feat/phone-app` branch's
  bridge (HTTP on 47802), not in `main`. The client is built so a second transport can be added.
- Raw NV12 (the drone camera without OSD): over the network the bridge allows only 360x270;
  not offered.
- The simulator's decoder smears High-profile H.264 (wrong colours, with 0 drops and 0 decoder
  resets), and Picture in Picture is not offered there. Test video on a device.

## Tested

- iPhone with DJI Goggles 3 (firmware 01.00.1600, tinkerglass 0.3.0-dev-f5042f0) over the goggles'
  hotspot: the picture is clean, Picture in Picture works, and the delay looks acceptable.
  Recording to Photos, Fill, and Landscape (turning back upright on Disconnect) work too.
- iOS 27.2 simulator (Xcode 27.2) against the fake bridge: connecting, 1080p30 playback, the stats
  panel, Disconnect, the saved address, and leaving in the background (QUIT) then reconnecting on
  return. Recording: the Photos prompt, the red dot and timer, Stop and Disconnect each saving a
  clip to Photos (1920x1080 High profile, every frame decodes with ffmpeg). Fill, and Landscape
  turning the app sideways on connect and releasing it on Disconnect (both remembered across
  launches).
- Putting the goggles on your Wi-Fi: in the simulator against the Network mod's own programs with a
  simulated radio: a short password, a wrong code, a join that failed (the hotspot and the reason came
  back) and one that worked. On an iPhone with DJI Goggles 3: the goggles joined a home network, and
  the picture of a flying Avata 2 came over it. The app's `-setupAddress host:port`
  launch argument points it at such a stand-in.
