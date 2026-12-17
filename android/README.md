# Android client

This native Android client is beta **0.1.0** and includes:

- discovery via mDNS, bounded local-subnet probing, SSDP, and manual IP entry, with drivers for Android TV Remote v1/v2, Samsung Tizen, LG webOS, and UPnP/DLNA;
- pairing for Android TV, Samsung, and LG, with certificate pinning where applicable;
- Android TV/Samsung/webOS credentials encrypted with Android Keystore and a saved device/favorites list;
- core remote commands, supported text input, v2 voice-to-text, pointer controls, app shortcuts, and DLNA playback commands.

This remains a beta port. Its Android diagnostics screen and log export are available, but full iOS UI/feature parity and compatibility with TV models have not been established. The existing project has manually verified only a Thomson Android TV 9, and that does not verify this Android client. Pointer TLS behavior and vendor-specific protocol differences also require real-device checks.

## Build

Requirements: JDK 17, Gradle 8.9, and Android SDK Platform 35. From the repository root:

```sh
gradle :android:assembleDebug
```

Run the available Android checks with:

```sh
gradle :android:assembleDebug :android:lintDebug :android:testDebugUnitTest
```

The Android module includes protocol utility and subnet-boundary unit tests.

The debug APK is written to `android/build/outputs/apk/debug/android-debug.apk`.
The beta APK is signed with the Android debug key for sideload testing; it is not a Play Store build.

The phone and TV must be on a reachable local network. Android TV v2 uses a six-character code and legacy v1 a four-character code; Samsung and LG use on-TV approval prompts.

## Security and compatibility

The TV certificate is checked against the certificate received during pairing. Android TV v1/v2 credentials, Samsung tokens/certificate pins, and webOS client keys/certificate pins are encrypted at rest with AES-GCM keys held by Android Keystore and are isolated by protocol and TV host. Existing Samsung/webOS plaintext preferences are encrypted in place the first time each value is read. Android backup is disabled so credentials are not copied without their Keystore keys. Removing app data removes those credentials and requires pairing again. Pairing and remote commands are sent directly over the local network.

The project has no license file yet. The Android code remains part of the same repository and inherits that status.
