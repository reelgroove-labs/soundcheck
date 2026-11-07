# Soundcheck

A lossless audio toolkit for macOS, the successor to Trader's Little Helper. Drop in your
audio files and encode, decode, verify, checksum and share them from one window: FLAC,
APE, MP3 and WAV, fingerprints and checksum files, WAV sector-boundary fixes, MP3-source
detection and torrent creation and verification.

![Soundcheck](Artwork/Soundcheck.png)

## Version 1.0.0

The first release under the Soundcheck name. Apple Silicon, macOS 14 or later. The app is
signed locally (ad hoc) and not notarized by Apple. Soundcheck uses the standard command
line tools for the actual audio work; you install those separately.

## Installation

Download `Soundcheck.zip` from [Releases](https://github.com/reprise-labs/soundcheck/releases).

1. Install the tools with [Homebrew](https://brew.sh):
   `brew install flac lame shntool mktorrent mac` (`mac` is Monkey's Audio, for APE).
2. Unzip the file and move `Soundcheck.app` to your Applications folder.
3. Open Soundcheck the first time with **right-click → Open**. Because the app isn't
   notarized, a plain double-click refuses to open it.

Soundcheck only touches files you pick yourself (drag and drop or *Add…*), so it doesn't
need Full Disk Access.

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
