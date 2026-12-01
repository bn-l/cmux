# cmux iOS (personal build, no servers)

The cmux iPhone app, changed to talk only to your own Mac. There is no cmux
account, no cmux.com server, no push service and no telemetry. The phone pairs
with the Mac once with a one-time code and then connects straight to it over
Tailscale. The design and its history are in `PLAN_ios_app_without_servers.md`
in the project root.

## What you need

- The Mac running a cmux build from this branch, with Settings > Mobile >
  iOS Pairing on. The Mac listens only on its Tailscale address.
- Tailscale on the Mac and on the phone, both in the same tailnet.
- Xcode signed in to your Apple ID (Xcode > Settings > Accounts). A free Apple
  ID works; the team is set in `Config/Shared.xcconfig`.
- On the phone: Developer Mode on, and your developer certificate trusted
  (Settings > General > VPN & Device Management) after the first install.
- Allow cmux when macOS asks whether it may accept incoming connections. An
  ad-hoc-signed build asks again after every rebuild; until you allow it, the
  phone can't connect.

## Install on the iPhone

```bash
ios/scripts/reload.sh                 # first paired iPhone devicectl lists
ios/scripts/reload.sh --device "iPhone 12 mini"
ios/scripts/reload.sh --simulator     # "iPhone 17", or --simulator "<name>"
```

The script builds Debug with automatic signing, installs over the existing app
(its pairings survive) and launches it. The phone has to be unlocked for the
launch. A free Apple ID's install expires after 7 days: run the script again.

## Pair

On the Mac: Settings > Mobile > Pair… shows a QR code. Scan it with the
phone's Camera or with Scan QR Code in the app. Or type the Mac's Tailscale
address, port and code in the app's Add Computer form. The code works once and
for five minutes.

To remove a phone, use Remove next to it in the Mac's Settings > Mobile. Its
connections close at once and it has to pair again.

Development shortcut: `ios/scripts/reload.sh --pair-mac-tag <tag>` takes a
fresh code from a tagged Mac build (`./scripts/reload.sh --tag <tag>`) and
opens it at launch.

## Notifications

There is no push. The Mac sends its notifications over the open connection
and the app shows them as local notifications, so they arrive while the app is
running (and for the short time iOS lets it run after you leave it). Turn them
on in the app's Settings > Notifications; the Mac decides when to send them
(Settings > Mobile > Notify iPhones: When away, Always or Never).

## Dictation

- **On My Mac:** the phone records and sends the clip to the Mac, which
  transcribes it with the OpenAI-compatible speech-to-text server set in the
  Mac's Settings > Mobile > Dictation Server (for example a local Whisper
  server on `http://127.0.0.1:9477/v1`). The phone never contacts that server.
- **On This iPhone:** Apple's on-device recognizer only. Audio never goes to
  Apple's servers.

Pick one in the app's Settings > Dictation. Until you pick, the Mac is used
whenever it has a server set.

## Tests

- Package tests: `cd Packages/iOS/<Package> && xcodebuild -scheme <Package>
  -destination 'platform=iOS Simulator,name=iPhone 17' 'OTHER_LDFLAGS=$(inherited) -lc++' test`.
  The `-lc++` is needed because GhosttyKit carries C++ and the package
  manifests don't link it.
- UI tests against a scripted fake Mac: the `cmuxUITests` target.
- End to end against a real Mac build: `ios/scripts/run_e2e.sh`. It starts
  the tagged Mac build on loopback, pairs a fresh simulator install, runs a
  command in a Mac terminal, dictates through the Mac's speech server, gets a
  Mac notification and checks that the phone loses access once the Mac
  removes it. It needs the speech server running.
- Guards in `tests/`: `test_no_telemetry.py`, `test_mobile_no_keychain.py`,
  `test_mobile_no_external_hosts.py`.
