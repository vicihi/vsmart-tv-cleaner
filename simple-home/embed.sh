#!/usr/bin/env bash
# Puts the simple-home.apk made by build.sh into ../vsmart-tv.sh
set -euo pipefail
cd "$(dirname "$0")"
apk=simple-home.apk script=../vsmart-tv.sh
[[ -s $apk ]] || { echo "Run build.sh first." >&2; exit 1; }
start=$(grep -nx "  cat <<'APK'" "$script" | cut -d: -f1)
end=$(grep -nx 'APK' "$script" | cut -d: -f1)
[[ $start =~ ^[0-9]+$ && $end =~ ^[0-9]+$ ]] || { echo "Could not find the app data in $script" >&2; exit 1; }
new=$(mktemp)
{ head -n "$start" "$script"; base64 -w 120 "$apk"; tail -n +"$end" "$script"; } >"$new"
bash -n "$new"
cat "$new" >"$script"       # keeps the file's permissions
rm -f "$new"
echo "Updated vsmart-tv.sh"
