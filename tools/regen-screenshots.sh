#!/bin/bash
set -e
cd "$(dirname "$0")/.."
DD="com.local.DisplayDeck"
TMP=$(mktemp -d)

echo "building the capture tool…"
clang -fobjc-arc -O2 -framework Cocoa -framework ApplicationServices tools/ddshot.m -o "$TMP/ddshot"

relaunch(){ osascript -e 'quit app "DisplayDeck"' 2>/dev/null || true; sleep 2; open -a DisplayDeck; sleep 3; }

echo "capturing main menu + submenus…"
relaunch
"$TMP/ddshot" "$TMP/menu.png" > "$TMP/rows.tsv"
"$TMP/ddshot" "$TMP/windowsnap.png" "Snap Window"
"$TMP/ddshot" "$TMP/arrange.png"    "Arrange Windows"
"$TMP/ddshot" "$TMP/keepawake.png"  "Keep Awake"
"$TMP/ddshot" "$TMP/resolution.png" "Resolution"
"$TMP/ddshot" "$TMP/settings.png"   "Settings"

echo "cropping Brightness/Warmth + Transparency sections from the menu…"
W=$(sips -g pixelWidth "$TMP/menu.png" | awk '/pixelWidth/{print $2}')
BW=$(awk -F'\t' '$3=="Keep Awake" {top=$1+$2} index($3,"Resolution")==1 && top!="" {print top, $1-top; exit}' "$TMP/rows.tsv")
TR=$(awk -F'\t' '$3=="Transparency" {top=$1} $3=="All Apps" && top!="" {print top, $1+$2-top; exit}' "$TMP/rows.tsv")
[ -n "$BW" ] && [ -n "$TR" ] || { echo "couldn't find the Brightness or Transparency rows in the menu" >&2; exit 1; }
crop(){ sips -c "$2" "$W" --cropOffset "$1" 0 "$TMP/menu.png" --out "$3" >/dev/null; }
crop "${BW% *}" "${BW#* }" "$TMP/brightness-warmth.png"
crop "${TR% *}" "${TR#* }" "$TMP/transparency.png"

echo "capturing Remote Access with the relay IP masked…"
RELAY=(RemoteRelayHost RemoteRelayUser RemoteRelayPort)
PLACEHOLDER=(relay.example.com tunnel 22)
SAVED=(); for key in "${RELAY[@]}"; do SAVED+=("$(defaults read "$DD" "$key" 2>/dev/null || true)"); done
# Saves the given values, removing the settings whose value is empty.
save_relay(){ for key in "${RELAY[@]}"; do
  if [ -n "$1" ]; then defaults write "$DD" "$key" -string "$1"; else defaults delete "$DD" "$key" 2>/dev/null || true; fi; shift
done; }
trap 'save_relay "${SAVED[@]}"' EXIT
save_relay "${PLACEHOLDER[@]}"
relaunch
"$TMP/ddshot" "$TMP/remote.png" "Remote Access"
save_relay "${SAVED[@]}"; trap - EXIT
relaunch

cp "$TMP"/{menu,windowsnap,arrange,keepawake,resolution,settings,remote,brightness-warmth,transparency}.png docs/assets/screenshots/
rm -rf "$TMP"
echo "done - review with: git diff --stat docs/assets"
