# Readme for Android: a prototype

One book open on a phone or tablet, to try what's risky on Android before the real app is planned:

- the web layer the Mac and Windows apps share (`Readme/Web/`) running in Android's WebView, for an
  EPUB and a PDF;
- one finger that turns pages, taps, and selects words to highlight, without the three getting in
  each other's way;
- pictures of pages taken quickly enough for a page to roll over under the finger. The line under the
  page says how long the last turn's took.

There's no library, and nothing is remembered once it closes: not the place, nor the highlights. A
PDF doesn't zoom yet. With two pages across, the whole spread rolls over rather than one page
turning at the spine. It needs Android 11 or later.

It asks for no permissions, not even the internet, so a book can't load anything from the web.

## Build and test

Needs JDK 17 or later and the Android SDK (Android Studio brings both).

```
cd android
./gradlew assembleDebug                # app/build/outputs/apk/debug/app-debug.apk
./gradlew testDebugUnitTest            # the logic
./gradlew connectedDebugAndroidTest    # reads a book by touch, on a device or emulator
```

The Android workflow (`.github/workflows/android.yml`) does all of it on a phone and a tablet
emulator when a pull request is given the `run-android` label, and keeps the APK as an artifact.
