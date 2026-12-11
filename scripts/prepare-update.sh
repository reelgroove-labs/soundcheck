#!/bin/sh
set -eu

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 <output-directory> <release-notes-file>" >&2
    exit 1
fi
mkdir -p "$1"
output=$(cd "$1" && pwd)
notes="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"

cd "$(dirname "$0")/.."
app="$PWD/build/Soundcheck.app"
plist="$app/Contents/Info.plist"
tools="$PWD/.build/artifacts/sparkle/Sparkle/bin"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
public_key=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$plist")
[ "$version" = "$(cat Resources/VERSION)" ]
[ "$public_key" = "$("$tools/generate_keys" --account soundcheck -p)" ]
codesign --verify --deep --strict "$app"

archive="$output/Soundcheck.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$archive"

# Keychain grants unattended access to generate_keys. Keep its temporary
# export private and remove it before producing the public feed.
key_dir=$(mktemp -d "${TMPDIR:-/tmp}/soundcheck-signing.XXXXXX")
trap '[ ! -f "$key_dir/key" ] || unlink "$key_dir/key"; rmdir "$key_dir"' EXIT
(umask 077; "$tools/generate_keys" --account soundcheck -x "$key_dir/key" >/dev/null)
signature=$("$tools/sign_update" --ed-key-file "$key_dir/key" -p "$archive")
"$tools/sign_update" --ed-key-file "$key_dir/key" --verify "$archive" "$signature"
unlink "$key_dir/key"

python3 - "$output" "$notes" "$archive" "$signature" "$plist" <<'PY'
from datetime import datetime, timezone
from email.utils import format_datetime
from html import escape
from pathlib import Path
import plistlib
import sys
import xml.etree.ElementTree as ET

output, notes, archive, signature, plist = sys.argv[1:]
with Path(plist).open("rb") as file:
    info = plistlib.load(file)
version = info["CFBundleShortVersionString"]
build = info["CFBundleVersion"]
namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", namespace)
feed = Path("appcast.xml")
if feed.exists():
    rss = ET.parse(feed).getroot()
    channel = rss.find("channel")
else:
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Soundcheck updates"
    ET.SubElement(channel, "link").text = "https://github.com/reelgroove-labs/soundcheck"
    ET.SubElement(channel, "description").text = "Signed releases of Soundcheck for macOS."

def version_parts(value):
    return tuple(map(int, value.split(".")))

if any(version_parts(item.findtext(f"{{{namespace}}}version")) >= version_parts(build)
       for item in channel.findall("item")):
    raise SystemExit("The version must be newer than every existing update.")
item = ET.Element("item")
channel.insert(3, item)
ET.SubElement(item, "title").text = f"Soundcheck {version}"
release = "https://github.com/reelgroove-labs/soundcheck/releases"
ET.SubElement(item, "link").text = f"{release}/tag/{version}"
changes = [f"<li>{escape(line[2:])}</li>" for line in Path(notes).read_text().splitlines() if line.startswith("- ")]
if changes:
    ET.SubElement(item, "description").text = "<ul>" + "".join(changes) + "</ul>"
ET.SubElement(item, "pubDate").text = format_datetime(datetime.now(timezone.utc))
for field, value in [("version", build), ("shortVersionString", version),
                     ("minimumSystemVersion", info["LSMinimumSystemVersion"])]:
    ET.SubElement(item, f"{{{namespace}}}{field}").text = value
ET.SubElement(item, "enclosure", {
    "url": f"{release}/download/{version}/Soundcheck.zip",
    "type": "application/octet-stream",
    "length": str(Path(archive).stat().st_size),
    f"{{{namespace}}}edSignature": signature,
})
ET.indent(rss, space="  ")
ET.ElementTree(rss).write(Path(output) / "appcast.xml", encoding="utf-8", xml_declaration=True)
PY
