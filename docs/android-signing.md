# Android release signing

CloudShelf release APKs use a project-specific RSA-4096 signing key. The keystore and passwords are never committed.

Create `android/signing.properties` (gitignored):

```properties
storeFile=/absolute/path/to/release.keystore
storePassword=...
keyAlias=cloudshelf
keyPassword=...
```

Without that file, Gradle reads the same values from `ANDROID_UPLOAD_STORE_FILE`, `ANDROID_UPLOAD_STORE_PASSWORD`, `ANDROID_UPLOAD_KEY_ALIAS` and `ANDROID_UPLOAD_KEY_PASSWORD`. A CI build passes them this way.

Build and verify:

```sh
gradle -p android clean :app:assembleRelease
$ANDROID_HOME/build-tools/35.0.0/apksigner verify --verbose --print-certs \
  android/app/build/outputs/apk/release/app-release.apk
```

Back up the keystore and credentials securely. Every future update to `com.sblock.cloudshelf` must use the same key.

Current release certificate SHA-256:

`400061000ce2b6c34c186aa2d021a714a34c7054daf88e4fb10ca890d8b26db7`

## Fast build for slow devices

Android never compiles a debuggable app to native code, so a debug build drops frames on a slow device (a budget tablet: 11% of frames late, the worst 1% at 450 ms). The `fast` build type is the release build (R8, not debuggable) under the debug app's package `com.sblock.cloudshelf.debug` and the debug key, so it installs over a debug build and keeps the device's token, downloads and places.

```sh
./android/gradlew -p android :app:assembleFast
adb install -r android/app/build/outputs/apk/fast/app-fast.apk
adb shell cmd package compile -m speed -f com.sblock.cloudshelf.debug
```

`run-as` does not work on it. The app has no screen for the access token, so a new device gets a debug build first, the token written to `shared_prefs/cloudshelf_settings.xml` through `run-as`, and then the fast build on top. It is signed with the debug key of the Mac that builds it: build both on the same Mac.
