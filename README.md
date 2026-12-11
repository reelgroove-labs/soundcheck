# Soundcheck

<img src="Artwork/Soundcheck.png" width="96" alt="Soundcheck icon: an analog VU meter on a burgundy background">

Soundcheck is a macOS toolkit for lossless audio. Convert recordings, check their
integrity, create checksums and fingerprints, and prepare audio folders for sharing.

**[Download Soundcheck for Mac](https://github.com/reelgroove-labs/soundcheck/releases/latest/download/Soundcheck.zip)** ·
[Release notes](https://github.com/reelgroove-labs/soundcheck/releases/latest)

Apple Silicon · macOS 14 or later · Uses Homebrew audio tools

![Soundcheck showing successful integrity checks for three example WAV tracks](Artwork/Workspace.jpg)

## Install

1. Install the audio and torrent tools with [Homebrew](https://brew.sh/):

   ```sh
   brew install flac lame shntool mktorrent mac
   ```

2. Unzip `Soundcheck.zip` and move **Soundcheck.app** to **Applications**.
3. Open Soundcheck. The release is locally signed and has no Apple notarization.
   If macOS blocks the first launch, follow [Apple’s instructions for opening an
   app you trust](https://support.apple.com/en-us/102445).

Soundcheck checks for signed app updates with [Sparkle](https://sparkle-project.org/).
To check now, choose **Soundcheck → Check for Updates…**. If you have version
1.1.1 or earlier, install the current download once to enable in-app updates.

## Use Soundcheck

Drop audio files into the window or choose **Add…**. Tick individual files to
limit an action to those files. When no files are ticked, actions on the file list
apply to the whole list.

- **Convert** encodes to FLAC, APE or MP3, decodes to WAV, and re-encodes FLAC.
- **Check** tests file integrity, shows audio properties, checks CD sector
  boundaries, and looks for spectral signs of an MP3 or other lossy source.
  Narrow-band audio can return an inconclusive result.
- **More Actions** creates or verifies MD5, SFV, FFP, ST5 and CFP files, repairs
  WAV sector boundaries and headers, and creates, inspects or verifies torrents.
  It also compares files against a dataset.
- **Stop** interrupts a batch. **Retry remaining** picks up the unfinished files.
  **Show in Finder** reveals the files produced by the operation.

## Privacy and files

Soundcheck processes the files you select on your Mac and uses local working
copies for audio edits. It keeps your originals and writes new audio files into
**Soundcheck Output** beside each source by default. You can also choose an output
folder. GitHub hosts the downloads and update feed.

## Development

[Build, test and release Soundcheck](DEVELOPMENT.md).

Soundcheck is a [ReelGroove Labs](https://github.com/reelgroove-labs) project alongside
[Reprise](https://github.com/reelgroove-labs/reprise) and
[Sleeve](https://github.com/reelgroove-labs/sleeve).
