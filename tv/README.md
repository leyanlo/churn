# Churn for Apple TV

Open **Churn** on Apple TV, allow local network access and choose **Churn** in the iPhone’s AirPlay audio picker. Both devices need to be on the same trusted network. Anyone on that network can play to Churn without a code while the app is open. Control playback and volume from the phone. The destination disappears when you leave the app.

Now Playing fades in at the start of each track and fades out after eight seconds. It shows the album art, title and artist when the sender provides them.

| Apple TV remote | Action |
| --- | --- |
| Center (Select) | Show Now Playing again |
| Down | Switch between always visible and automatic fade. Churn remembers this choice. |
| Left or Right | Go back or advance immediately |
| Up | Lock the current preset or resume automatic changes |
| Play/Pause | Toggle shuffle. Playback stays under phone control. |

The TV app uses projectM 4.1.8 and 51 original MilkDrop presets. Shuffle starts on, plays each preset once per cycle, and remembers your preference. Turning shuffle off restores alphabetical order without changing the current preset. Add more self-contained `.milk` files to `Presets/` and rebuild. The web app's converted Butterchurn presets are a different format.

After 40 seconds, Churn starts a two-second blend on the next strong bass attack. It measures bass energy from the same audio blocks that drive the visualizer. If there’s no clear beat within three seconds, it starts the blend anyway. The idle preview rotates every 40 seconds.

## Add 100 community presets

For a private build, run `./prepare-presets.sh` from `tv/`, then rebuild in Xcode. The 100 additions join the original 51 in the same shuffle cycle, giving you about 100 minutes of visuals before the next cycle. They include fractals, particle trails, rotating wireframes and tunnels.

The script fetches a pinned revision of projectM’s [Cream of the Crop](https://github.com/projectM-visualizer/presets-cream-of-the-crop/tree/0180df21f5e0bd39b9060cc5de420ed2f1f9e509) collection, curated by ISOSCELES. It copies the [selected presets](community-presets.txt) with their original filenames and credits into `Presets/Community/`. The app works offline after installation. Most authors didn’t specify a license, so the downloaded files stay out of Git. See the [collection’s license notes](https://github.com/projectM-visualizer/presets-cream-of-the-crop/blob/0180df21f5e0bd39b9060cc5de420ed2f1f9e509/LICENSE.md) before redistributing them.

Keep your own presets directly in `Presets/`. To return to the original collection, move `Presets/Community/` outside `Presets/` and rebuild.

## Build Churn without a server

On an Apple Silicon Mac with Xcode, the tvOS SDK, XcodeGen, Git and CMake 3.31, run these commands from `tv/`.

```sh
./build-engine.sh appletvos
swift Icon.swift
./prepare-direct.sh
open Churn.xcodeproj
```

Select your development team and a paired Apple TV, then Run. Churn receives audio directly on Apple TV. The standalone build excludes the bridge client and `Bridge.plist`. Keep the bundle ID `com.leyanlo.churn.direct` to update an existing installation in place.

The foreground app advertises a Classic audio receiver over Bonjour. It accepts one sender, decodes 44.1 kHz stereo Apple Lossless or PCM, and feeds the audio player and projectM from the same buffers. It uses a short local playback buffer. It does not synchronize clocks across speakers, support AirPlay 2, or handle video or FairPlay. Anyone on the LAN can send audio while the app is open. Leave the app to stop the receiver.

### Standalone release notes

Keep this build private pending distribution review. The app bundles `airport.key` from [Shairplay](https://github.com/juhovh/shairplay/tree/096b61ad14c90169f438e690d096e3fcf87e504e). Its [license list](https://github.com/juhovh/shairplay/blob/096b61ad14c90169f438e690d096e3fcf87e504e/LICENSE) does not identify rights for that file. The key-free experiment accepted an unencrypted software sender, but the tested iPhone stopped before audio setup. Resolve receiver licensing and confirm the distribution terms for statically linked projectM before uploading to TestFlight.

The standalone app uses preferences for the local receiver ID, shuffle and Now Playing. These preferences are declared in [PrivacyInfo.xcprivacy](PrivacyInfo.xcprivacy). Audio and artwork stay in memory on the local network. The app has no analytics or account service.

`prepare-direct.sh` assembles the bundled notices from the renderer checkout and [additional notices](Notices). The GLM text comes from the [0.9.9.0 manual](https://github.com/g-truc/glm/blob/0.9.9.0/manual.md#section0) and the ETC1 license from [Apache](https://www.apache.org/licenses/LICENSE-2.0.txt). Regenerate the project after changing these inputs. For a local Release archive, select the Churn scheme and a generic tvOS device, then choose Product → Archive. Check that the app contains `PrivacyInfo.xcprivacy`, `ThirdPartyNotices.txt` and the presets, and excludes `Bridge.plist`.

### Check the standalone receiver in the simulator

Build the engine with `./build-engine.sh appletvsimulator` and run the Churn scheme on a tvOS simulator. The simulator listens only on `127.0.0.1:15683` and does not advertise. For the integration check, install FFmpeg and Python's `cryptography` package. With the app installed, run the first command in one terminal and the second in another from `tv/`. This plays a quiet six-second synthetic tone and verifies the Classic handshake, encrypted ALAC stream and audio mixer output.

```sh
xcrun simctl launch --terminate-running-process --console booted com.leyanlo.churn.direct --audio-diagnostics >.build/direct-run.log 2>&1
python3 Tests/direct_stream.py .build/direct-run.log
```

## Optional legacy build with a server

The retired **Churn Bridge** client uses a separate Xcode project and bundle ID. Its Linux receiver also advertises as **Churn**, so run only one receiver at a time.

Use an Apple Silicon Mac with Xcode, the tvOS SDK, CMake 3.31, XcodeGen, Git, Python 3, and OpenSSL. The Linux host needs Python 3.11 or later, Docker, and a systemd user session. Run these commands from `tv/`, substituting the server's reserved LAN address, interface, and SSH alias.

```sh
./Receiver/setup.sh 192.168.1.100 eth0
./Receiver/install.sh churn-host
./build-engine.sh appletvos
swift Icon.swift
xcodegen generate --spec bridge.yml
open ChurnBridge.xcodeproj
```

Choose your development team and a paired Apple TV in Xcode, then Run. For the simulator, also run `./build-engine.sh appletvsimulator`. A local CMake installed at `.build/tools/bin/cmake` takes priority over the system version. Regenerate the project after adding source files.

Keep `.build/private` and `.build/Bridge.plist` private. Setup reuses the existing key and token. A new pairing requires reinstalling the bridge and rebuilding the TV app together. The app contains a LAN credential and is for personal development use. Do not distribute the paired app or expose the service to the internet.

## How the original bridge works

The app pins the bridge certificate and authenticates over TLS on TCP 15682. A single connected client starts a temporary Shairport Sync Classic container with password-free AirPlay. Track information travels over a private named pipe to the bridge, then over the same authenticated TLS connection as the audio. The bridge forwards artwork up to 2 MiB. The TV decodes a thumbnail in memory. Update the app and receiver together when moving to the CHN4 protocol. The TV sends a heartbeat every three seconds. The bridge releases a lost connection after 12 seconds without a heartbeat.

The server requires LAN multicast discovery, TCP 15681 and the negotiated UDP audio and timing ports. It pipes uncompressed stereo audio to the app in 20 ms blocks without recording it. A short playback buffer absorbs network jitter. The app feeds projectM from the same samples according to the local audio player clock. Multiroom synchronization and AirPlay 2 are outside this prototype.

The pinned projectM patch selects the Apple OpenGL ES 3 framework and restores GLKView's drawable before projectM composites each frame. Apple deprecated OpenGL ES in tvOS 12. The library and headers are built locally. See the [projectM license](https://github.com/projectM-visualizer/projectm/blob/v4.1.8/LICENSE.txt) and the source in `.build/projectm/` for the LGPL terms and dependency notices.

## Playback troubleshooting

Choose **Churn** in the iPhone audio picker. Choosing the Apple TV itself routes music through the tvOS player and bypasses the visualizer. The animated background is a preview until the AirPlay instructions disappear. If audio is very quiet, check both the TV's volume and the iPhone's AirPlay slider. The bridge uses a 36 dB volume range with a flat profile to preserve usable levels near the bottom of the slider.

For playback diagnostics, launch the app from Xcode with the argument `--audio-diagnostics`. Every two seconds of streaming the console reports the output route, input and mixer peak levels, player position, queued samples and buffer restarts. No song audio is logged. A normal launch omits the diagnostic mixer tap.

## Checks and operations

```sh
(cd Receiver && python3 -B -m unittest -v)
swiftc Churn/PresetRotation.swift Tests/main.swift -o .build/rotation-check && .build/rotation-check
ssh churn-host 'systemctl --user status churn.service'
ssh churn-host 'journalctl --user -u churn.service -n 30'
```

Use `systemctl --user disable --now churn.service` on the server to stop the service and disable startup. To restore it, use `systemctl --user enable --now churn.service` on the server. Enable user lingering there if the bridge should start before login.
