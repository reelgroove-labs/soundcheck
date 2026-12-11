# Soundcheck

A macOS toolkit for lossless audio. Encode and verify recordings, create checksums
and fingerprints, fix WAV sector boundaries and check for signs of a lossy source.

![Soundcheck app icon, an analog VU meter on a burgundy background](Artwork/Soundcheck.png)

## Latest release

[Download Soundcheck and see what's new](https://github.com/reprise-labs/soundcheck/releases/latest).

Apple Silicon, macOS 14 or later. The app is signed locally and is not notarized by
Apple. Soundcheck uses standard command-line tools for audio processing.

## Installation

Download `Soundcheck.zip` from [Releases](https://github.com/reprise-labs/soundcheck/releases).

1. Install the tools with [Homebrew](https://brew.sh):
   `brew install flac lame shntool mktorrent mac` (`mac` is Monkey's Audio, for APE).
2. Unzip the file and move `Soundcheck.app` to your Applications folder.
3. Open Soundcheck the first time with **right-click → Open**. Because the app isn't
   notarized, a plain double-click refuses to open it.

Soundcheck 1.1.2 and later check for signed updates with
[Sparkle](https://sparkle-project.org/). Choose **Soundcheck → Check for Updates…**
to check manually. Install 1.1.2 or newer once from GitHub if you are upgrading
from an earlier version.

Soundcheck only touches files you pick yourself (drag and drop or *Add…*), so it doesn't
need Full Disk Access.

## Original files

Soundcheck edits local working copies and keeps your original audio files.
By default, new audio files go in a separate **Soundcheck Output** folder beside
each source. If an output filename already exists, Soundcheck leaves it in place.

## What it does

- **Encode** to FLAC (compression level of your choice), APE (Fast to Insane) or MP3
  (VBR V0/V2/V6 or CBR 320/128 kbps), next to the source or into a folder you choose.
- **Decode** back to WAV, and **re-encode FLAC** with the current encoder.
- **Test integrity** of FLAC files and **show properties** of every file.
- **Checksums and fingerprints:** create and verify FFP (FLAC), ST5 (SHN), CFP (APE),
  MD5 and SFV/CRC32 files.
- **WAV maintenance:** check and fix CD sector boundaries and rewrite non-canonical WAV
  headers (via shntool).
- **MP3-source detection:** a native spectral check in the spirit of auCDtect that looks
  for the low-pass cutoff a lossy codec leaves behind. It reports a cutoff estimate and a
  verdict; it's a heuristic, not proof, and can be fooled by genuinely band-limited
  masters.
- **Torrents:** create a torrent (announce URL, comment, private flag, piece size from
  256 KB to 16 MB or automatic), show torrent info, verify files against a torrent and
  hash against a dataset.
- **File list and log:** every file shows its status (pending, running, succeeded,
  skipped, failed) and every tool's output goes to the log.

## Building

Xcode Command Line Tools and an Apple Silicon Mac are required:

```sh
git clone https://github.com/reprise-labs/soundcheck.git
cd soundcheck
./install.sh
```

`install.sh` builds the app with `scripts/build-app.sh`, places it in
`/Applications/Soundcheck.app`, signs it and (re)starts it.

## Testing

```sh
swift test
```

The test suite covers the audio, checksum, torrent, WAV-maintenance and MP3-detection
services, the tool locator, drag and drop, and an end-to-end journey through the app state.

## Reprise Labs

Soundcheck is a separate project alongside [Reprise](https://github.com/reprise-labs/reprise)
and [Sleeve](https://github.com/reprise-labs/sleeve). Each app has its own versions and
downloads.


## Publishing an update

1. Bump `Resources/VERSION`, run `swift test`, and build with `./scripts/build-app.sh`.
2. Run `sh scripts/prepare-update.sh <output-directory> <release-notes-file>` on
   the release Mac. This uses the Sparkle signing key in Keychain under
   account `soundcheck`.
3. Publish `Soundcheck.zip` at the matching version tag on GitHub and confirm the
   download matches the signed ZIP. Then commit the generated `appcast.xml` to
   the repository root and push it to `main`.
