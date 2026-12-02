#!/usr/bin/env bash
# Private test builds only: give the built .app its own name and bundle identifier so a
# sideloaded copy installs alongside the App Store SmartTube instead of replacing it.
# The source code is untouched; only the unsigned .app inside the IPA is edited, before
# ATVloadly/Sideloadly signs it.
#
# usage: rebrand-private-build.sh <path/to/App.app> <display name> <bundle id>
set -euo pipefail
app="$1"; name="$2"; new_id="$3"
plist() { /usr/libexec/PlistBuddy "$@"; }
set_key() {  # file key value — add the key if it is missing
  plist -c "Set :$2 $3" "$1" 2>/dev/null || plist -c "Add :$2 string $3" "$1"
}

old_id="$(plist -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
echo "Rebranding $app: $old_id → $new_id, name → $name"
set_key "$app/Info.plist" CFBundleIdentifier "$new_id"
set_key "$app/Info.plist" CFBundleDisplayName "$name"
set_key "$app/Info.plist" CFBundleName "$name"

# Extensions must keep the parent's identifier as their prefix.
for ext in "$app"/PlugIns/*.appex "$app"/Extensions/*.appex; do
  [ -e "$ext" ] || continue
  ext_id="$(plist -c 'Print :CFBundleIdentifier' "$ext/Info.plist")"
  set_key "$ext/Info.plist" CFBundleIdentifier "${new_id}${ext_id#"$old_id"}"
  echo "  extension $ext_id → ${new_id}${ext_id#"$old_id"}"
done
