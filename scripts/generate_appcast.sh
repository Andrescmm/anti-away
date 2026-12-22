#!/bin/zsh

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:?usage: generate_appcast.sh VERSION DMG_PATH [RELEASE_NOTES_PATH]}"
DMG_PATH="${2:?usage: generate_appcast.sh VERSION DMG_PATH [RELEASE_NOTES_PATH]}"
RELEASE_NOTES_PATH="${3:-}"
UPDATES_DIR="$PROJECT_DIR/build/sparkle-updates"
ARCHIVE_NAME="AntiAway-$VERSION.dmg"
DOWNLOAD_URL_PREFIX="https://github.com/Andrescmm/anti-away/releases/download/v$VERSION/"

if [[ ! -f "$DMG_PATH" ]]; then
  print -u2 "error: DMG not found at $DMG_PATH"
  exit 1
fi

SPARKLE_TOOL="${SPARKLE_GENERATE_APPCAST:-}"
if [[ -z "$SPARKLE_TOOL" ]]; then
  SPARKLE_TOOL="$(find "$HOME/Library/Developer/Xcode/DerivedData" \
    -path '*/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast' \
    -type f -print -quit)"
fi

if [[ -z "$SPARKLE_TOOL" || ! -x "$SPARKLE_TOOL" ]]; then
  print -u2 "error: Sparkle generate_appcast was not found. Resolve packages in Xcode first."
  exit 1
fi

mkdir -p "$UPDATES_DIR"
cp "$DMG_PATH" "$UPDATES_DIR/$ARCHIVE_NAME"

if [[ -f "$PROJECT_DIR/appcast.xml" ]]; then
  cp "$PROJECT_DIR/appcast.xml" "$UPDATES_DIR/appcast.xml"
fi

if [[ -n "$RELEASE_NOTES_PATH" ]]; then
  if [[ ! -f "$RELEASE_NOTES_PATH" ]]; then
    print -u2 "error: release notes not found at $RELEASE_NOTES_PATH"
    exit 1
  fi
  cp "$RELEASE_NOTES_PATH" "$UPDATES_DIR/AntiAway-$VERSION.md"
fi

# Without -o, Sparkle writes appcast.xml into the archives directory. Using a
# relative -o path writes elsewhere and can cause the generated feed to be
# overwritten by the previous copy.
"$SPARKLE_TOOL" \
  --account com.fizzsoftware.AntiAway \
  --maximum-deltas 0 \
  --download-url-prefix "$DOWNLOAD_URL_PREFIX" \
  --link "https://github.com/Andrescmm/anti-away" \
  --embed-release-notes \
  --maximum-versions 5 \
  "$UPDATES_DIR"

# generate_appcast applies the current release's download prefix to every
# archive in the directory, including older versions retained for delta
# generation. Restore each full DMG URL to the GitHub release that owns it.
for archive in "$UPDATES_DIR"/AntiAway-*.dmg; do
  [[ -e "$archive" ]] || continue
  archive_name="${archive:t}"
  archive_version="${archive_name#AntiAway-}"
  archive_version="${archive_version%.dmg}"
  /usr/bin/sed -E -i '' \
    "s#releases/download/v[^/]+/$archive_name#releases/download/v$archive_version/$archive_name#g" \
    "$UPDATES_DIR/appcast.xml"
done

if ! grep -q "<sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>" "$UPDATES_DIR/appcast.xml"; then
  print -u2 "error: generated appcast does not contain version $VERSION"
  exit 1
fi

cp "$UPDATES_DIR/appcast.xml" "$PROJECT_DIR/appcast.xml"

print "Generated signed update metadata:"
print "  Archive: $UPDATES_DIR/$ARCHIVE_NAME"
print "  Feed:    $PROJECT_DIR/appcast.xml"
print ""
print "Manual feed generated. For routine releases use scripts/publish_release.sh instead."
