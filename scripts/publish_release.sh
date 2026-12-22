#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
version="${1:?usage: publish_release.sh X.Y.Z [--check]}"
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && $# -le 2 && "${2:-}" == (""|--check) ]] || {
  print -u2 "usage: publish_release.sh X.Y.Z [--check]"
  exit 1
}
dmg="build/AntiAway-$version.dmg"
notes="docs/release-notes/AntiAway-$version.md"
[[ -s "$dmg" && -s "$notes" ]] || { print -u2 "Missing $dmg or $notes"; exit 1; }

tool="${SPARKLE_SIGN_UPDATE:-build/ReleaseDerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update}"
if [[ ! -x "$tool" && -z "${SPARKLE_SIGN_UPDATE:-}" ]]; then
  for candidate in "$HOME"/Library/Developer/Xcode/DerivedData/AntiAway-*/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update(N); do
    tool="$candidate"
    break
  done
fi
[[ -x "$tool" ]] || { print -u2 "Set SPARKLE_SIGN_UPDATE to Sparkle's sign_update executable"; exit 1; }

xcrun stapler validate "$dmg"
spctl -a -t open --context context:primary-signature -v "$dmg"
signature=$("$tool" --account com.fizzsoftware.AntiAway -p "$dmg")
print -r -- "$signature" > "$dmg.sig"
python3 scripts/sparkle.py --check "$version"
[[ "${2:-}" == --check ]] && exit 0

revision=$(git rev-parse HEAD)
[[ -z "$(git status --porcelain)" && "$revision" == "$(gh api repos/Andrescmm/anti-away/commits/main --jq .sha)" ]] || {
  print -u2 "Commit and push the release sources and notes to main before publishing."
  exit 1
}
gh release create "v$version" "$dmg" "$dmg.sig" --repo Andrescmm/anti-away \
  --target "$revision" --latest --title "AntiAway $version" --notes-file "$notes"
