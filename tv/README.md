# Churn for Apple TV

For the standalone prototype, open **Churn Direct** on the TV, allow local network access, and choose **Churn Direct** in the iPhone's audio AirPlay picker. Both devices need to be on the same trusted local network. The original **Churn** app uses a separately paired Linux bridge and advertises as **Churn**. No AirPlay code is required. Anyone who can reach the receiver on the home network can play to it while the app is open. Control playback and volume from the phone. When Churn leaves the foreground, the destination disappears.

Now Playing fades in at the start of each track and fades out after eight seconds. The title, artist, album art, progress bar and times depend on what the sender supplies.

| Apple TV remote | Action |
| --- | --- |
| Center (Select) | Show Now Playing again |
| Down | Switch between always visible and automatic fade. Churn remembers this choice. |
| Left or Right | Go back or advance immediately |
| Up | Lock the current preset or resume automatic changes |
| Play/Pause | Toggle shuffle. Playback stays under phone control. |

The TV app uses projectM 4.1.8 and 51 original MilkDrop presets. Shuffle starts on, plays each preset once per cycle, and remembers your preference. Turning shuffle off restores alphabetical order without changing the current preset. Add more self-contained `.milk` files to `Presets/` and rebuild. The web app's converted Butterchurn presets are a different format.

After 40 seconds, Churn starts a two-second blend on the next strong bass attack. It measures bass energy from the same audio blocks that drive the visualizer. If there’s no clear beat within three seconds, it starts the blend anyway. The idle preview rotates every 40 seconds.

## Build Churn Direct without a server

On an Apple Silicon Mac with Xcode, the tvOS SDK, XcodeGen, Git and CMake 3.31, run these commands from `tv/`.

```sh
./build-engine.sh appletvos
swift Icon.swift
./prepare-direct.sh
open ChurnDirect.xcodeproj
```

Select your development team and a paired Apple TV, then Run. Churn Direct has its own bundle ID. It can coexist with Churn and excludes the bridge client and `Bridge.plist`. There is no companion app or server to install.

The foreground app advertises a Classic audio receiver over Bonjour. It accepts one sender, decodes 44.1 kHz stereo Apple Lossless or PCM, and feeds the audio player and projectM from the same buffers. It uses a short local playback buffer. It does not synchronize clocks across speakers, support AirPlay 2, or handle video or FairPlay. Anyone on the LAN can send audio while the app is open. Leave the app to stop the receiver.

Use this build for private development only. The preparation script pins [Shairplay](https://github.com/juhovh/shairplay/tree/096b61ad14c90169f438e690d096e3fcf87e504e) and the app bundles its Classic interoperability resource. Review distribution rights and Apple requirements before considering TestFlight or the App Store.

### Check the standalone receiver in the simulator

Build the engine with `./build-engine.sh appletvsimulator` and run the ChurnDirect scheme on a tvOS simulator. The simulator listens only on `127.0.0.1:15683` and does not advertise. For the integration check, install FFmpeg and Python's `cryptography` package. With the app installed, run the first command in one terminal and the second in another from `tv/`. This plays a quiet six-second synthetic tone and verifies the Classic handshake, encrypted ALAC stream and audio mixer output.

```sh
xcrun simctl launch --terminate-running-process --console booted com.leyanlo.churn.direct --audio-diagnostics >.build/direct-run.log 2>&1
python3 Tests/direct_stream.py .build/direct-run.log
```

## Pair the original Churn build with a server

Use an Apple Silicon Mac with Xcode, the tvOS SDK, CMake 3.31, XcodeGen, Git, Python 3, and OpenSSL. The Linux host needs Python 3.11 or later, Docker, and a systemd user session. Run these commands from `tv/`, substituting the server's reserved LAN address, interface, and SSH alias.

```sh
./Receiver/setup.sh 192.168.1.100 eth0
./Receiver/install.sh churn-host
./build-engine.sh appletvos
swift Icon.swift
xcodegen generate
open Churn.xcodeproj
```

Choose your development team and a paired Apple TV in Xcode, then Run. For the simulator, also run `./build-engine.sh appletvsimulator`. A local CMake installed at `.build/tools/bin/cmake` takes priority over the system version. Regenerate the project after adding source files.

Keep `.build/private` and `.build/Bridge.plist` private. Setup reuses the existing key and token. A new pairing requires reinstalling the bridge and rebuilding the TV app together. The app contains a LAN credential and is for personal development use. Do not distribute the paired app or expose the service to the internet.

## How the original bridge works

The app pins the bridge certificate and authenticates over TLS on TCP 15682. A single connected client starts a temporary Shairport Sync Classic container with password-free AirPlay. Track information travels over a private named pipe to the bridge, then over the same authenticated TLS connection as the audio. The bridge forwards artwork up to 2 MiB and converts AirPlay timestamps into seconds. The TV decodes a thumbnail in memory and advances the progress bar during playback. Update the app and receiver together when moving to the CHN4 protocol. The TV sends a heartbeat every three seconds. The bridge releases a lost connection after 12 seconds without a heartbeat.

The server requires LAN multicast discovery, TCP 15681 and the negotiated UDP audio and timing ports. It pipes uncompressed stereo audio to the app in 20 ms blocks without recording it. A short playback buffer absorbs network jitter. The app feeds projectM from the same samples according to the local audio player clock. Multiroom synchronization and AirPlay 2 are outside this prototype.

The pinned projectM patch selects the Apple OpenGL ES 3 framework and restores GLKView's drawable before projectM composites each frame. Apple deprecated OpenGL ES in tvOS 12. The library and headers are built locally. See the [projectM license](https://github.com/projectM-visualizer/projectm/blob/v4.1.8/LICENSE.txt) and the source in `.build/projectm/` for the LGPL terms and dependency notices.

## Playback troubleshooting

Choose the destination matching the open app, **Churn Direct** or **Churn**, in the iPhone audio picker. Choosing the Apple TV itself routes music through the tvOS player and bypasses the visualizer. The animated background is a preview until the AirPlay instructions disappear. If audio is very quiet, check both the TV's volume and the iPhone's AirPlay slider. The bridge uses a 36 dB volume range with a flat profile to preserve usable levels near the bottom of the slider.

For playback diagnostics, launch the app from Xcode with the argument `--audio-diagnostics`. Every two seconds of streaming the console reports the output route, input and mixer peak levels, player position, queued samples and buffer restarts. No song audio is logged. A normal launch omits the diagnostic mixer tap.

## Checks and operations

```sh
(cd Receiver && python3 -B -m unittest -v)
swiftc Churn/PresetRotation.swift Tests/main.swift -o .build/rotation-check && .build/rotation-check
ssh churn-host 'systemctl --user status churn.service'
ssh churn-host 'journalctl --user -u churn.service -n 30'
```

Use `systemctl --user disable --now churn.service` on the server to stop the service and disable startup. To restore it, use `systemctl --user enable --now churn.service` on the server. Enable user lingering there if the bridge should start before login.
