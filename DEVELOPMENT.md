# Soundcheck development

## Build and test

Use an Apple Silicon Mac with macOS 14 or later and the Xcode Command Line Tools.
Install the Homebrew tools from the [README](README.md) to exercise the audio and
torrent integration tests.

```sh
swift test
./scripts/build-app.sh
```

The build produces `build/Soundcheck.app`. To install it into **Applications**
and restart Soundcheck on the build Mac, run `./install.sh` after any active
batch has finished.

## Publish an update

1. Bump `Resources/VERSION`, run `swift test`, and build with `./scripts/build-app.sh`.
2. Run `sh scripts/prepare-update.sh <output-directory> <release-notes-file>` on
   the release Mac. This uses the Sparkle signing key in Keychain under
   account `soundcheck`.
3. Publish `Soundcheck.zip` at the matching version tag on GitHub and confirm the
   download matches the signed ZIP. Then commit the generated `appcast.xml` to
   the repository root and push it to `main`.
