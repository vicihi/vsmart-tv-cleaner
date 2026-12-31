#!/usr/bin/env bash
#
# vsmart-tv.sh - clean up a Vsmart (VinSmart) Android TV from a Linux PC, over Wi-Fi (no cable)
#
#   ./vsmart-tv.sh              open the menu
#   ./vsmart-tv.sh check        show memory, storage and the heaviest apps, and save a report
#   ./vsmart-tv.sh debloat      turn off background bloat
#   ./vsmart-tv.sh apps         choose apps you never use and turn them off
#   ./vsmart-tv.sh home         switch to Simple Home (apps, ports and settings only)
#   ./vsmart-tv.sh speed        shorter animations, no background running, clear old cache
#   ./vsmart-tv.sh restart      restart the TV and check the home screen
#   ./vsmart-tv.sh enable PKG   turn one app back on
#   ./vsmart-tv.sh undo         put everything back
#
# None of your apps are uninstalled and no root is needed. Apps are only switched off
# ("pm disable-user"), so every change here can be reversed.

set -uo pipefail

ADB=${ADB:-adb}
BASE=${VSMART_HOME:-$HOME/vsmart-tv-backup}
IP_FILE=$BASE/tv-ip.txt
REPORT=$BASE/tv-report.txt
LOST=$BASE/.connection-lost                 # exists while the TV cannot be reached

STOCK_HOME=com.google.android.tvlauncher
STOCK_HOME_ACT=$STOCK_HOME/.MainActivity
GOOGLE_TV_HOME=com.google.android.apps.tv.launcherx
SETUP_WRAITH=com.google.android.tungsten.setupwraith
NEW_HOME=home.simple.tv                    # Simple Home, stored at the end of this file
NEW_HOME_ACT=$NEW_HOME/.HomeActivity
PROJECTIVY=com.spocky.projengmenu          # used by the first version of this script
PROJECTIVY_ACT=$PROJECTIVY/.ui.home.MainActivity

ANIM_KEYS=(window_animation_scale transition_animation_scale animator_duration_scale)

# ---------------------------------------------------------------- package lists

# Background extras a TV works fine without. Packages your TV lacks are skipped.
SAFE=(
  "com.google.android.tvrecommendations|suggestion rows on the old home screen"
  "com.google.android.leanbacklauncher.recommendations|suggestion rows (older version)"
  "com.google.android.feedback|Google feedback reporter"
  "com.android.tv.feedbackconsent|feedback opt-in prompt"
  "com.google.android.tv.bugreportsender|bug report sender"
  "com.google.android.partnersetup|partner tracking setup"
  "com.google.android.onetimeinitializer|first-boot helper, already done"
  "com.google.android.syncadapters.calendar|calendar sync"
  "com.android.printspooler|printing"
  "com.google.android.music|Google Play Music (discontinued)"
  "fusion.android.tv.demo|shop demo mode"
)

# Useful to some people, so the script asks about each one: "package|name|effect|suggested answer".
ASK=(
  "com.google.android.play.games|Google Play Games|games cannot sign in or save progress online|y"
  "com.google.android.backdrop|Photo screensaver|the photo slideshow stops|y"
  "com.google.android.videos|Google TV / Play Movies|films bought there cannot be played on this TV|n"
  "com.google.android.youtube.tvmusic|YouTube Music|the YouTube Music app stops working|n"
  "com.google.android.katniss|Google Assistant|the mic button and voice search STOP working|n"
  "com.google.android.apps.mediashell|Chromecast|casting from your phone STOPS working|n"
)

# Installed apps that may need to run off screen (music, keyboards, button tools), so they are never limited.
BACKGROUND_OK='spotify|videolan|music|radio|keyboard|inputmethod|launcher|projengmenu|button|remote|vpn'

# The apps Simple Home shows, in order: "name|pattern in the package name".
WANTED=(
  "VTVgo|vtvgo"
  "MyTV|mytvnet"
  "YouTube|^com\.google\.android\.youtube\.tv$"
  "Spotify|spotify"
  "Crossy Road|crossyroad"
  "Google Play Store|^com\.android\.vending$"
  "VLC|^org\.videolan"
)

# Friendlier names for the app picker.
declare -A LABEL=(
  [net.fptplay.ottbox]="FPT Play"
  [com.google.android.youtube.tv]="YouTube"
  [com.google.android.youtube.tvkids]="YouTube Kids"
  [com.google.android.youtube.tvmusic]="YouTube Music"
  [com.google.android.videos]="Google TV / Play Movies"
  [com.google.android.play.games]="Google Play Games"
  [com.netflix.ninja]="Netflix"
)

# ---------------------------------------------------------------- small helpers

if [[ -t 1 ]]; then B=$'\e[1m'; G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; N=$'\e[0m'
else B=; G=; Y=; R=; N=; fi

say()   { printf '%s\n' "$*"; }
title() { printf '\n%s== %s ==%s\n' "$B" "$*" "$N"; }
ok()    { printf '  %s[ok]%s %s\n' "$G" "$N" "$*"; }
warn()  { printf '  %s[!]%s %s\n' "$Y" "$N" "$*"; }
die()   { printf '%s[stop]%s %s\n' "$R" "$N" "$*" >&2; exit 1; }

yes_no() {  # yes_no "Question" y|n
  local answer hint='[y/N]'
  [[ $2 == y ]] && hint='[Y/n]'
  read -r -p "  $1 $hint " answer || return 1
  answer=${answer:-$2}
  [[ $answer == [yY]* ]]
}

pause() { read -r -p "  $1 " _ || true; }

valid_pkg() { [[ $1 =~ ^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$ ]]; }

# Run one command on the TV and print its answer. If the Wi-Fi drops, reconnect and try once more.
# stdin is closed so adb cannot swallow our input.
tv() {
  local out rc try
  [[ -e $LOST ]] && return 1
  for try in 1 2; do
    out=$(timeout "${TV_TIMEOUT:-120}" "$ADB" -s "$TV" shell "$*" </dev/null 2>&1); rc=$?
    if ((rc == 0)) || { ((rc != 124)) && [[ $(adb_state) == device ]]; }; then
      [[ -z $out ]] || printf '%s\n' "${out//$'\r'/}"
      return 0
    fi
    ((try == 1)) || break
    warn "The connection dropped. Reconnecting ..." >&2
    "$ADB" disconnect "$TV" >/dev/null 2>&1
    try_connect "${RECONNECT_WAIT:-40}" >&2 || break
  done
  : >"$LOST"
  warn "Lost the TV. Make sure it is on, not in standby, then choose the same option again." >&2
  return 1
}

# Called before each option, because a TV can go to sleep or change Wi-Fi while the menu is open.
online() {
  rm -f "$LOST"
  [[ $(tv echo ready) == ready ]]
}

# ---------------------------------------------------------------- connection (Wi-Fi only)

adb_state() { "$ADB" devices 2>/dev/null | tr -d '\r' | awk -v s="$TV" '$1 == s { print $2 }'; }

try_connect() {  # try_connect SECONDS. When it fails, WHY says what went wrong.
  local out state asked='' refused=0 end=$((SECONDS + $1))
  WHY=unreachable
  while :; do
    state=$(adb_state)
    case $state in
      device) WHY=; return 0 ;;
      unauthorized|authorizing)
        if [[ -z $asked ]]; then
          warn "Look at the TV now: tick 'Always allow from this computer', then choose OK."
          WHY=unauthorized asked=$SECONDS end=$((SECONDS + ${ALLOW_WAIT:-90}))
        elif ((SECONDS - asked >= 30)); then    # missed it? make the TV ask again
          "$ADB" disconnect "$TV" >/dev/null 2>&1
          asked=$SECONDS
        fi ;;
      *)
        [[ $state == offline ]] && "$ADB" disconnect "$TV" >/dev/null 2>&1
        out=$(timeout 12 "$ADB" connect "$TV" </dev/null 2>&1)
        if [[ $out == *[Rr]efused* ]]; then
          WHY=refused
          ((++refused >= 3)) && return 1
        fi ;;
    esac
    if ((SECONDS >= end)); then
      [[ $(adb_state) == device ]]    # the last try may have worked
      return
    fi
    sleep "${POLL:-2}"
  done
}

# Prints the addresses on the home network that accept adb connections.
find_tv() {
  local me net i
  me=${PC_IP:-$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1)}
  [[ -n $me ]] || return 1
  net=${me%.*}
  for i in {1..254}; do
    [[ $net.$i == "$me" ]] && continue
    { timeout 3 bash -c ": </dev/tcp/$net.$i/5555" && echo "$net.$i"; } 2>/dev/null &
  done | sort -t. -k4,4n
}

ask_address() {  # sets ADDR, or leaves it empty
  local found=()
  say ""
  say "Type the TV's IP address. It is on the TV in Settings > Network & Internet > your Wi-Fi."
  read -r -p "TV IP address (or just press Enter to search for the TV): " ADDR || die "No IP address given."
  ADDR=${ADDR//[[:space:]]/}
  [[ -n $ADDR ]] && return
  say "  Searching your network ..."
  mapfile -t found < <(find_tv)
  case ${#found[@]} in
    0) warn "No TV answered. Is USB debugging on, and are the PC and TV on the same Wi-Fi or router?" ;;
    1) ADDR=${found[0]}; ok "Found a device at $ADDR" ;;
    *) warn "Found more than one device: ${found[*]}. Type the address that matches your TV." ;;
  esac
}

connect() {
  local cmd
  for cmd in "$ADB" timeout base64; do
    command -v "$cmd" >/dev/null || die "$cmd is not installed. Run: sudo apt install adb coreutils"
  done
  mkdir -p "$BASE"
  rm -f "$LOST"
  ADDR=${TV_IP:-}
  [[ -z $ADDR && -s $IP_FILE ]] && ADDR=$(<"$IP_FILE")
  "$ADB" start-server >/dev/null 2>&1
  while :; do
    [[ -n $ADDR ]] || ask_address
    [[ -n $ADDR ]] || continue
    if ! [[ $ADDR =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(:[0-9]{1,5})?$ ]]; then
      warn "'$ADDR' is not an IP address. It looks like 192.168.1.50"
      ADDR=
      continue
    fi
    TV=$ADDR
    [[ $TV == *:* ]] || TV=$TV:5555
    say "Connecting to $TV over the network ..."
    if try_connect "${CONNECT_WAIT:-25}"; then
      printf '%s\n' "$ADDR" >"$IP_FILE"
      return
    fi
    "$ADB" disconnect "$TV" >/dev/null 2>&1
    case $WHY in
      refused)
        warn "Something is at this address, but it does not allow debugging. On the TV, open Developer options,"
        say  "      turn USB debugging off and on again, and turn on Network debugging if it is listed." ;;
      unauthorized)
        warn "The TV did not get an answer. When it asks 'Allow USB debugging?', choose OK with the remote." ;;
      *)
        warn "No answer from $TV. Check that the TV is on, that its IP address has not changed,"
        say  "      and that the PC and the TV use the same router (not a guest Wi-Fi)." ;;
    esac
    ADDR=
  done
}

identify() {
  [[ $(tv pm list features) == *android.software.leanback* ]] || {
    [[ -e $LOST ]] && die "Nothing was changed."
    rm -f "$IP_FILE"
    die "The device at $TV is not an Android TV. Nothing was changed."
  }
  MODEL=$(tv getprop ro.product.model)
  BRAND=$(tv getprop ro.product.brand)
  ANDROID=$(tv getprop ro.build.version.release)
  local id
  id=$(tv getprop ro.serialno | tr -cd 'A-Za-z0-9_-')
  [[ -n $id && $id != unknown ]] || id=$(tv settings get secure android_id | tr -cd 'A-Za-z0-9_-')
  [[ $id == null ]] && id=
  DIR=$BASE/${id:-${TV%%:*}}
  DISABLED_LOG=$DIR/disabled-by-script.txt
  LIMITED_LOG=$DIR/background-limited.txt
  mkdir -p "$DIR"
  touch "$DISABLED_LOG" "$LIMITED_LOG"
  say "Connected: ${B}$BRAND $MODEL${N}, Android $ANDROID"
}

# Saved once, on the first run, so "undo" always returns to the true original.
backup() {
  [[ -s $DIR/enabled-before.txt ]] && return
  local list key
  list=$(tv pm list packages -e | sed -n 's/^package://p' | sort)
  grep -qx 'com.android.systemui' <<<"$list" || die "Could not read the app list from the TV. Nothing was changed."
  tv pm list packages -d | sed -n 's/^package://p' | sort >"$DIR/disabled-before.txt"
  for key in "${ANIM_KEYS[@]}"; do
    printf '%s=%s\n' "$key" "$(tv settings get global "$key")"
  done >"$DIR/settings-before.txt"
  tv getprop >"$DIR/getprop.txt"
  [[ -e $LOST ]] && die "Nothing was changed."
  printf '%s\n' "$list" >"$DIR/enabled-before.txt"
  ok "Original state saved in $DIR"
}

# ---------------------------------------------------------------- safety net

declare -A UID_OF=() KEEP=()

load_safety() {
  local pkg uid comp
  while read -r pkg uid; do
    [[ -n $pkg ]] && UID_OF[$pkg]=$uid
  done < <(tv pm list packages -U | sed -n 's/^package:\([^ ]*\) uid:\([0-9]*\).*/\1 \2/p')

  # The keyboard in use, HDMI/tuner inputs, and the app that shows live TV.
  comp=$(tv settings get secure default_input_method)
  [[ $comp == */* ]] && KEEP[${comp%%/*}]="current keyboard"
  while read -r pkg; do
    [[ -n $pkg ]] && KEEP[$pkg]="TV or HDMI input"
  done < <(tv dumpsys tv_input | grep -oE 'ComponentInfo\{[^/}]+' | cut -d'{' -f2 | sort -u)
  while read -r pkg; do
    [[ -n $pkg ]] && KEEP[$pkg]="live TV app"
  done < <(tv cmd package query-activities --brief -a android.intent.action.VIEW \
             -d content://android.media.tv/channel -t vnd.android.cursor.item/channel | components | cut -d/ -f1)
}

components() { grep -oE '[A-Za-z][A-Za-z0-9_.]*/[A-Za-z0-9_.$]+' | sort -u; }

# Prints the reason when a package must stay on.
why_protected() {
  local pkg=$1
  case $pkg in
    android|com.android.systemui|com.android.shell|com.android.tv|com.android.settings|com.android.tv.settings) echo "core system"; return 0 ;;
    com.google.android.gms|com.google.android.gsf|com.android.vending) echo "Google Play"; return 0 ;;
    com.google.android.tv.remote.service|com.google.android.tv.frameworkpackagestubs) echo "remote and TV framework"; return 0 ;;
    com.android.providers.*|com.android.location.*|com.google.android.ext.*|com.android.bluetooth*) echo "core system"; return 0 ;;
    *packageinstaller*|*permissioncontroller*|*webview*|*networkstack*|*captiveportal*|*certinstaller*) echo "core system"; return 0 ;;
    *inputmethod*|*tvinput*|*hdmi*|*livetv*) echo "keyboard, HDMI or live TV"; return 0 ;;
    *droidlogic*|*amlogic*|*mediatek*|*realtek*|*mstar*|*novatek*|*hisilicon*) echo "chip maker's app"; return 0 ;;
    *vinsmart*|*vsmart*) echo "Vsmart's own app"; return 0 ;;
    "$NEW_HOME") echo "your new home screen"; return 0 ;;
  esac
  [[ -n ${KEEP[$pkg]:-} ]] && { echo "${KEEP[$pkg]}"; return 0; }
  [[ -n ${UID_OF[$pkg]:-} && ${UID_OF[$pkg]} -lt 10000 ]] && { echo "runs as part of the system"; return 0; }
  return 1
}

# ---------------------------------------------------------------- app switches

enabled_list() { tv pm list packages -e | sed -n 's/^package://p' | sort; }
is_enabled()   { enabled_list | grep -cxF "$1" >/dev/null; }
is_disabled()  { tv pm list packages -d | sed -n 's/^package://p' | grep -cxF "$1" >/dev/null; }

in_log() { grep -qxF -- "$1" "$DISABLED_LOG"; }

unlog() {
  grep -vxF -- "$1" "$DISABLED_LOG" >"$DISABLED_LOG.new"
  mv "$DISABLED_LOG.new" "$DISABLED_LOG"
}

disable_pkg() {  # disable_pkg PKG "description"
  local pkg=$1 what=${2:-} reason out new=0
  valid_pkg "$pkg" || { warn "Not a package name: $pkg"; return 1; }
  if reason=$(why_protected "$pkg"); then
    warn "Kept $pkg ($reason)"; return 1
  fi
  # Record it first, so Undo knows about it even if the TV disappears halfway.
  in_log "$pkg" || { printf '%s\n' "$pkg" >>"$DISABLED_LOG"; new=1; }
  out=$(tv pm disable-user --user 0 "$pkg") || return 1
  if ! is_disabled "$pkg"; then   # trust the TV's own list, not the command's reply
    [[ -e $LOST ]] && return 1
    ((new)) && unlog "$pkg"
    warn "Could not turn off $pkg: ${out%%$'\n'*}"; return 1
  fi
  ok "Off: ${what:+$what  }($pkg)"
}

enable_pkg() {
  local pkg=$1
  valid_pkg "$pkg" || { warn "Not a package name: $pkg"; return 1; }
  tv pm enable --user 0 "$pkg" >/dev/null
  if is_enabled "$pkg"; then
    unlog "$pkg"
    ok "On: $pkg"
  else
    warn "Could not turn on $pkg"; return 1
  fi
}

# ---------------------------------------------------------------- measuring

MEM_CACHE=
load_mem() {  # lines of "KB process-name", biggest first
  MEM_CACHE=$(tv dumpsys meminfo | awk '
    /^Total PSS by process:/ { on = 1; next }
    on && !/K: /             { exit }
    on { kb = $1; gsub(/[^0-9]/, "", kb); print kb, $2 }')
}

mem_mb() {  # memory used by a package and its helper processes
  awk -v p="$1" '$2 == p || index($2, p ":") == 1 { s += $1 } END { printf "%d", s / 1024 }' <<<"$MEM_CACHE"
}

busiest() {  # processes using the most processor time, as "12% name"
  tv dumpsys cpuinfo | awk '$1 ~ /^[0-9.]+%$/ && $2 ~ /^[0-9]+\// {
    sub(/^[0-9]+\//, "", $2); sub(/:$/, "", $2); print $1, $2 }'
}

meminfo() { awk -v k="$1:" '$1 == k { printf "%d", $2 / 1024 }' <<<"$PROC_MEM"; }

check() {
  title "TV health"
  local PROC_MEM total avail swap free used home cpu
  PROC_MEM=$(tv cat /proc/meminfo) || return 1
  total=$(meminfo MemTotal) avail=$(meminfo MemAvailable)
  swap=$(($(meminfo SwapTotal) - $(meminfo SwapFree)))
  read -r used free < <(tv df -k /data | awk 'END { printf "%d %d\n", $3 / 1024, $4 / 1024 }')
  home=$(foreground)
  cpu=$(busiest)
  say "  Memory available : ${avail:-?} MB of ${total:-?} MB (plus $swap MB squeezed into swap)"
  say "  Storage free     : ${free:-?} MB (${used:-?} MB used)"
  say "  On screen now    : ${home:-unknown}"
  if [[ -n ${free:-} && $free -lt 1024 ]]; then
    warn "Storage is nearly full. This alone makes a TV lag. Remove apps or downloads you do not need."
  fi
  say ""
  say "  Using the most memory (reading takes a few seconds):"
  load_mem
  head -n 12 <<<"$MEM_CACHE" | awk 'NF { printf "    %5d MB  %s\n", $1 / 1024, $2 }'
  say ""
  say "  Using the most processor time lately:"
  head -n 6 <<<"$cpu" | awk 'NF { printf "    %8s  %s\n", $1, $2 }'
  printf '%s  available=%sMB of %sMB  storage_free=%sMB  turned_off=%s\n' \
    "$(date '+%F %T')" "$avail" "$total" "$free" "$(grep -c . "$DISABLED_LOG")" >>"$DIR/history.txt"
  if (( $(grep -c . "$DIR/history.txt") > 1 )); then
    say ""; say "  Your readings so far:"
    tail -n 5 "$DIR/history.txt" | sed 's/^/    /'
  fi
  write_report "$cpu"
}

# Everything needed to see why a TV is slow. No serial number, address or account is included.
write_report() {
  {
    say "TV report, $(date '+%F %T')"
    say "Model: $BRAND $MODEL, Android $ANDROID, $(tv getprop ro.product.cpu.abi)"
    say "Home screen: $(tv cmd package resolve-activity --brief -a android.intent.action.MAIN \
      -c android.intent.category.HOME | tail -n 1)"
    say ""; say "== Readings"; cat "$DIR/history.txt"
    say ""; say "== Memory (MB, process)"; head -n 40 <<<"$MEM_CACHE" | awk 'NF { printf "%d %s\n", $1 / 1024, $2 }'
    say ""; say "== Processor"; head -n 15 <<<"$1"
    say ""; say "== Installed apps, on"; tv pm list packages -3 -e | sed 's/^package://' | sort
    say ""; say "== Built-in apps, on"; tv pm list packages -s -e | sed 's/^package://' | sort
    say ""; say "== Turned off"; tv pm list packages -d | sed 's/^package://' | sort
    say ""; say "== HDMI and TV inputs"; tv dumpsys tv_input | grep -oE 'ComponentInfo\{[^}]+' | cut -d'{' -f2 | sort -u
  } >"$REPORT"
  say ""
  ok "Full report saved in $REPORT"
}

# ---------------------------------------------------------------- 2. debloat

debloat() {
  title "Turn off background bloat"
  local entry pkg what effect advice found=() list mb
  list=$(enabled_list)
  [[ -n $list ]] || return 1
  for entry in "${SAFE[@]}"; do
    grep -qxF "${entry%%|*}" <<<"$list" && found+=("$entry")
  done
  while read -r pkg; do   # list of promoted apps the store installs by itself
    [[ -n $pkg ]] && found+=("$pkg|automatic install list for promoted apps")
  done < <(grep '^android\.autoinstalls\.config\.' <<<"$list")

  if ((${#found[@]})); then
    say "Found on your TV:"
    for entry in "${found[@]}"; do say "  - ${entry#*|}  (${entry%%|*})"; done
    if yes_no "Turn these ${#found[@]} off?" y; then
      for entry in "${found[@]}"; do disable_pkg "${entry%%|*}" "${entry#*|}"; done
    fi
  else
    ok "No background bloat left to turn off."
  fi

  say ""
  say "Now the optional ones. The capital letter is the suggested answer: press Enter to accept it."
  load_mem
  for entry in "${ASK[@]}"; do
    IFS='|' read -r pkg what effect advice <<<"$entry"
    grep -qxF "$pkg" <<<"$list" || continue
    mb=$(mem_mb "$pkg")
    say ""
    say "  ${B}$what${N} (using $mb MB now): $effect."
    yes_no "Turn off $what?" "$advice" && disable_pkg "$pkg" "$what"
  done
  say ""
  say "Test the remote, HDMI input and Settings now. If something is missing, choose Undo."
}

# ---------------------------------------------------------------- 3. app picker

pick_apps() {
  title "Turn off apps you never use"
  local list icons pkg apps=() choice n i
  list=$(enabled_list)
  [[ -n $list ]] || return 1
  icons=$(tv cmd package query-activities --brief -a android.intent.action.MAIN \
            -c android.intent.category.LEANBACK_LAUNCHER | components | cut -d/ -f1 | sort -u)
  [[ -n $icons ]] || icons=$(tv pm list packages -3 -e | sed -n 's/^package://p' | sort)
  load_mem
  while read -r pkg; do
    [[ -n $pkg ]] || continue
    grep -qxF "$pkg" <<<"$list" || continue
    why_protected "$pkg" >/dev/null && continue
    [[ $pkg == "$STOCK_HOME" || $pkg == "$GOOGLE_TV_HOME" || $pkg == "$PROJECTIVY" ]] && continue
    is_wanted "$pkg" && continue        # these stay on the home screen
    apps+=("$pkg")
  done <<<"$icons"
  ((${#apps[@]})) || { ok "No apps to choose from."; return; }

  for i in "${!apps[@]}"; do
    pkg=${apps[i]}
    printf '  %2d) %-26s %4s MB  %s\n' $((i + 1)) "${LABEL[$pkg]:-}" "$(mem_mb "$pkg")" "$pkg"
  done
  say ""
  say "  Type numbers to turn off (example: 2 5 7)."
  say "  Type ? and a number (example: ?3) to open that app on the TV and see what it is."
  say "  Press Enter to finish."
  while read -r -p "  > " -a choice && ((${#choice[@]})); do
    for n in "${choice[@]}"; do
      local peek=0
      [[ $n == \?* ]] && { peek=1; n=${n#\?}; }
      if ! [[ $n =~ ^[0-9]{1,3}$ ]] || ((10#$n < 1 || 10#$n > ${#apps[@]})); then
        warn "No app number '$n'"; continue
      fi
      pkg=${apps[10#$n - 1]}
      if ((peek)); then
        tv monkey -p "$pkg" -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null
        say "  Opened $pkg on the TV."
      else
        disable_pkg "$pkg" "${LABEL[$pkg]:-}"
      fi
    done
  done
}

# ---------------------------------------------------------------- 4. home screen

foreground() {
  tv dumpsys activity activities |
    awk '/mResumedActivity|topResumedActivity|ResumedActivity:/ && !seen {
           for (i = 1; i <= NF; i++) if ($i ~ /\//) { split($i, a, "/"); print a[1]; seen = 1; break } }'
}

wait_for() {  # wait_for PKG SECONDS
  local i
  for ((i = 0; i < $2; i++)); do
    [[ $(foreground) == "$1" ]] && return 0
    sleep 1
  done
  return 1
}

press_home() { tv input keyevent KEYCODE_HOME >/dev/null; }

is_wanted() {
  local entry
  for entry in "${WANTED[@]}"; do grep -qiE -- "${entry#*|}" <<<"$1" && return 0; done
  return 1
}

# Says which of the chosen apps are on the TV.
report_wanted() {
  local list entry name match
  list=$(enabled_list)
  say ""
  say "  Your home screen apps:"
  for entry in "${WANTED[@]}"; do
    name=${entry%%|*}
    match=$(grep -iE -- "${entry#*|}" <<<"$list" | paste -sd ' ')
    if [[ -n $match ]]; then
      ok "$name  ($match)"
    else
      warn "$name: not found, or turned off. Install it from the Play Store and it will appear."
    fi
  done
  if in_log com.google.android.play.games && grep -qi crossyroad <<<"$list"; then
    say ""
    say "  Google Play Games is off. If Crossy Road does not open, turn it back on with:"
    say "      bash vsmart-tv.sh enable com.google.android.play.games"
  fi
}

install_simple_home() {
  local tmp out try
  tmp=$(mktemp -d) || return 1
  app_data | base64 -d >"$tmp/simple-home.apk"
  say "  Installing Simple Home. If the TV shows a warning about an unknown app, choose Install anyway."
  for try in 1 2; do
    out=$(timeout 180 "$ADB" -s "$TV" install -r "$tmp/simple-home.apk" </dev/null 2>&1 | tr -d '\r')
    [[ $(adb_state) == device ]] && break       # it was answered, not cut off by the Wi-Fi
    online || break
  done
  rm -rf "$tmp"
  if [[ $out != *Success* ]]; then
    warn "The TV did not install it: ${out##*$'\n'}"
    [[ $out == *VERIF* ]] &&
      say "      On the TV, open Settings > Device Preferences > Security & restrictions, turn off Verify apps, try again."
    return 1
  fi
  tv cmd package compile -m speed -f "$NEW_HOME" >/dev/null     # tiny app, so this takes seconds
  ok "Simple Home is installed."
}

remove_simple_home() { "$ADB" -s "$TV" uninstall "$NEW_HOME" </dev/null >/dev/null 2>&1; }

clean_home() {
  title "Switch to Simple Home"
  local list before before_act pkg turned_off=()
  list=$(enabled_list)
  [[ -n $list ]] || return 1

  if grep -qxF "$GOOGLE_TV_HOME" <<<"$list"; then
    warn "This TV uses the newer Google TV home screen, which this step does not replace. Nothing was changed."
    return 1
  fi
  if   grep -qxF "$STOCK_HOME" <<<"$list"; then before=$STOCK_HOME before_act=$STOCK_HOME_ACT
  elif grep -qxF "$PROJECTIVY" <<<"$list"; then before=$PROJECTIVY before_act=$PROJECTIVY_ACT
  elif grep -qxF "$NEW_HOME"   <<<"$list"; then
    install_simple_home || return 1
    press_home
    ok "Simple Home is already your home screen, and is now up to date."
    report_wanted
    return
  else
    warn "Could not tell which home screen this TV uses, so nothing was changed."; return 1
  fi

  install_simple_home || return 1

  # Try it before anything is replaced.
  tv am start -n "$NEW_HOME_ACT" >/dev/null
  if ! wait_for "$NEW_HOME" 15; then
    warn "Simple Home did not open on this TV. Your old home screen was left alone."
    remove_simple_home; return 1
  fi
  say ""
  say "  Simple Home is open on the TV. Nothing has been replaced yet. Try it with the remote:"
  say "    1. Move around with the arrows, and open Settings. Press Back to return."
  say "    2. Go left to an HDMI port and press OK."
  say ""
  if ! yes_no "Can you see your apps, and does the highlight move?" n; then
    remove_simple_home
    warn "Simple Home was removed. Your old home screen was left alone."
    return 1
  fi
  if ! yes_no "Did the HDMI port open?" n; then
    say "  You can still change ports with the Input button on the remote."
    if ! yes_no "Use Simple Home anyway?" n; then
      remove_simple_home
      warn "Simple Home was removed. Your old home screen was left alone."
      return 1
    fi
  fi

  tv cmd package set-home-activity --user 0 "$NEW_HOME_ACT" >/dev/null
  for pkg in "$STOCK_HOME" "$PROJECTIVY"; do
    grep -qxF "$pkg" <<<"$list" || continue
    disable_pkg "$pkg" "old home screen" && turned_off+=("$pkg")
  done
  press_home
  if ! wait_for "$NEW_HOME" 10 && [[ $(foreground) == "$SETUP_WRAITH" ]]; then
    # Google's setup app can grab the Home button
    disable_pkg "$SETUP_WRAITH" "Google setup screen" && turned_off+=("$SETUP_WRAITH")
    press_home
  fi
  if ! wait_for "$NEW_HOME" 10; then
    warn "The Home button does not open Simple Home. Putting the old home screen back."
    online || return 1
    for pkg in ${turned_off[@]+"${turned_off[@]}"}; do enable_pkg "$pkg"; done
    tv cmd package set-home-activity --user 0 "$before_act" >/dev/null
    press_home
    wait_for "$before" 10 && remove_simple_home
    return 1
  fi
  ok "The Home button now opens Simple Home."
  report_wanted
}

# ---------------------------------------------------------------- 5. speed

speed() {
  title "Speed settings"
  local key before after
  for key in "${ANIM_KEYS[@]}"; do tv settings put global "$key" 0.5 >/dev/null || return 1; done
  ok "Animations now take half the time."
  limit_background
  say ""
  say "  Clearing cached files. Logins and downloads are kept. This can take a minute."
  before=$(tv df -k /data | awk 'END { printf "%d", $4 / 1024 }')
  TV_TIMEOUT=300 tv pm trim-caches 999G >/dev/null
  after=$(tv df -k /data | awk 'END { printf "%d", $4 / 1024 }')
  ok "Storage free: $before MB before, $after MB after."
}

background_limited() { [[ $(tv cmd appops get "$1" RUN_ANY_IN_BACKGROUND) == *ignore* ]]; }

# Android's own "background restriction": the app opens as usual, but cannot run while it is off screen.
limit_background() {
  local pkg helpers apps=()
  [[ ${ANDROID%%.*} =~ ^[0-9]+$ ]] && ((${ANDROID%%.*} >= 9)) || return 0
  helpers=$(tv settings get secure enabled_accessibility_services)
  while read -r pkg; do
    [[ -n $pkg ]] || continue
    why_protected "$pkg" >/dev/null && continue
    grep -qiE -- "$BACKGROUND_OK" <<<"$pkg" && continue
    [[ $helpers == *"$pkg/"* ]] && continue
    background_limited "$pkg" && continue
    apps+=("$pkg")
  done < <(tv pm list packages -3 -e | sed -n 's/^package://p' | sort)
  ((${#apps[@]})) || return 0

  say ""
  say "  These installed apps can run while you are not using them:"
  for pkg in "${apps[@]}"; do say "    - $pkg"; done
  yes_no "Stop that? They still open and work as usual." y || return 0
  for pkg in "${apps[@]}"; do
    grep -qxF -- "$pkg" "$LIMITED_LOG" || printf '%s\n' "$pkg" >>"$LIMITED_LOG"
    tv cmd appops set "$pkg" RUN_ANY_IN_BACKGROUND ignore >/dev/null || return 1
    if background_limited "$pkg"; then
      ok "Runs only on screen: $pkg"
    else
      warn "This TV does not support background limits. Skipped."
      return 0
    fi
  done
}

# ---------------------------------------------------------------- 6. restart

booted() {
  [[ $(adb_state) == device ]] &&
    [[ $(timeout 10 "$ADB" -s "$TV" shell getprop sys.boot_completed </dev/null 2>/dev/null | tr -d '\r') == 1 ]]
}

restart() {
  title "Restart the TV"
  local end
  timeout 20 "$ADB" -s "$TV" reboot </dev/null >/dev/null 2>&1
  "$ADB" disconnect "$TV" >/dev/null 2>&1
  say "  Waiting for the TV to come back (up to 4 minutes) ..."
  sleep "${REBOOT_WAIT:-25}"
  end=$((SECONDS + ${REBOOT_MAX:-240}))
  until booted; do
    if ((SECONDS >= end)); then
      warn "No answer yet. Turn the TV on with the remote, then run this script again. If its IP address"
      say  "      changed, press Enter to search for it. If debugging switched itself off, turn it on again."
      return 1
    fi
    [[ $(adb_state) == offline ]] && "$ADB" disconnect "$TV" >/dev/null 2>&1
    timeout 12 "$ADB" connect "$TV" </dev/null >/dev/null 2>&1
    sleep "${POLL:-3}"
  done
  ok "The TV is back."
  sleep "${SETTLE_WAIT:-15}"
  in_log "$STOCK_HOME" || return 0
  local home=$NEW_HOME
  is_enabled "$NEW_HOME" || home=$PROJECTIVY
  press_home
  if wait_for "$home" 20; then ok "Your new home screen still works after the restart."
  else warn "The new home screen did not appear. Press Home on the remote. If it stays blank, choose Undo."; fi
}

# ---------------------------------------------------------------- 7. undo

# Without the backup folder (another PC, or deleted), find the apps this script knows that are off.
guess_changes() {  # fills GUESSED
  local entry pkg off
  off=$(tv pm list packages -d | sed -n 's/^package://p')
  # A TV this script never touched has both of these on.
  grep -qxF -e "$STOCK_HOME" -e com.google.android.tvrecommendations <<<"$off" || return 1
  for entry in "${SAFE[@]}" "${ASK[@]}" com.google.android.marvin.talkback "$SETUP_WRAITH" "$STOCK_HOME"; do
    grep -qxF "${entry%%|*}" <<<"$off" && GUESSED+=("${entry%%|*}")
  done
  ((${#GUESSED[@]})) || return 1
  warn "There is no record of changes on this PC. These apps are off and this script may have done it:"
  for pkg in "${GUESSED[@]}"; do say "    - $pkg"; done
}

undo() {
  title "Put everything back"
  local pkg key value failed=0 no_backup=0 GUESSED=()
  if [[ ! -s $DISABLED_LOG ]] && guess_changes; then no_backup=1; fi
  yes_no "Turn on every app this script turned off and restore the settings?" n || return
  ((no_backup)) && printf '%s\n' "${GUESSED[@]}" >"$DISABLED_LOG"
  in_log "$STOCK_HOME" && enable_pkg "$STOCK_HOME"      # the old home screen comes first
  tv cmd package set-home-activity --user 0 "$STOCK_HOME_ACT" >/dev/null
  while read -r pkg; do
    if [[ $pkg == "$PROJECTIVY" ]] && ! grep -qxF "$pkg" "$DIR/enabled-before.txt"; then
      say "  Projectivy stays off, because it was not on the TV originally. You can uninstall it in Settings."
      continue
    fi
    enable_pkg "$pkg" || failed=1
  done < <(tac "$DISABLED_LOG")
  while IFS='=' read -r key value; do
    [[ -n $key ]] || continue
    ((no_backup)) && value=null
    if [[ $value == null || -z $value ]]; then tv settings delete global "$key" >/dev/null
    else tv settings put global "$key" "$value" >/dev/null; fi
  done <"$DIR/settings-before.txt"
  ok "Animation settings restored."
  while read -r pkg; do
    tv cmd appops set "$pkg" RUN_ANY_IN_BACKGROUND allow >/dev/null
  done <"$LIMITED_LOG"
  if [[ -s $LIMITED_LOG && ! -e $LOST ]]; then
    : >"$LIMITED_LOG"
    ok "Apps may run in the background again."
  fi
  press_home
  if wait_for "$STOCK_HOME" 10; then remove_simple_home
  else warn "The old home screen has not appeared yet, so Simple Home was kept. Press Home on the remote."; fi
  if ((failed)); then warn "Some apps are still off. They are listed in $DISABLED_LOG"
  else ok "Done. The TV is back to how it was."; fi
}

# ---------------------------------------------------------------- menu

menu() {
  local c
  while true; do
    title "Vsmart TV cleaner, version 2 (Wi-Fi)"
    say "  1) Check the TV and save a report (changes nothing)"
    say "  2) Turn off background bloat"
    say "  3) Turn off apps you never use"
    say "  4) Switch to Simple Home (apps, ports, settings)"
    say "  5) Speed settings"
    say "  6) Restart the TV and check it"
    say "  7) Undo everything"
    say "  0) Exit"
    read -r -p "Choose: " c || break
    case $c in
      0|q) break ;;
      [1-7]) online || continue ;;
      *) warn "Choose a number from 0 to 7."; continue ;;
    esac
    case $c in
      1) check ;; 2) debloat ;; 3) pick_apps ;; 4) clean_home ;;
      5) speed ;; 6) restart ;; 7) undo ;;
    esac
  done
  say ""
  say "Finished? Turn off USB debugging on the TV (Developer options), so nobody else on your Wi-Fi can control it."
}

main() {
  local cmd=${1:-menu}
  case $cmd in
    -h|--help|help) sed -n '3,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    menu|check|debloat|apps|home|speed|restart|undo) ;;
    enable) [[ -n ${2:-} ]] || die "Usage: $0 enable PACKAGE" ;;
    *) die "Unknown command '$cmd'. Try: $0 --help" ;;
  esac
  connect
  identify
  backup
  load_safety
  case $cmd in
    apps) pick_apps ;;
    home) clean_home ;;
    enable) enable_pkg "$2" ;;
    *) "$cmd" ;;
  esac
}

# ---- app data: simple-home.apk, built from simple-home/ and added by simple-home/embed.sh
app_data() {
  cat <<'APK'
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
vwEAANQBAADeAQAA6AEAADkCAABTAgAAbwIAAM0CAADbAgAAFgMAAFIDAACMAwAAnQMAAL8DAADOAwAA7gMAAPUDAAAcHHJlcy9taXBtYXAteGhkcGktdjQv
aWNvbi5wbmcAICByZXMvZHJhd2FibGUteGhkcGktdjQvYmFubmVyLnBuZwAMDFNob3cgb24gaG9tZQA9PSUxJHMgY291bGQgbm90IGJlIG9wZW5lZC4gVXNl
IHRoZSBJbnB1dCBidXR0b24gb24gdGhlIHJlbW90ZS4AGBglMSRzIGNvdWxkIG5vdCBiZSBvcGVuZWQARERUaGlzIFRWIGRvZXMgbm90IGxpc3QgaXRzIHBv
cnRzLiBVc2UgdGhlIElucHV0IGJ1dHRvbiBvbiB0aGUgcmVtb3RlLgAtLU5vIGFwcHMgeWV0LiBJbnN0YWxsIG9uZSBmcm9tIHRoZSBQbGF5IFN0b3JlLgAk
JEhvbGQgT0sgb24gYW4gYXBwIHRvIG1vdmUgb3IgaGlkZSBpdAAjI01vdmUgd2l0aCB0aGUgYXJyb3dzLCB0aGVuIHByZXNzIE9LABYWQXBwIGluZm8gYW5k
IHVuaW5zdGFsbAAEBEhpZGUABARNb3ZlAAwMQmFjayB0byBhcHBzAAsLU2ltcGxlIEhvbWUACAhTZXR0aW5ncwASEkhpZGRlbiBhcHBzICglMSRkKQAHB0xp
dmUgVFYABQdXaeKAkUZpADtOS2jDtG5nIG3hu58gxJHGsOG7o2MgJTEkcy4gSMOjeSBkw7luZyBuw7p0IE5ndeG7k24gdsOgbyB0csOqbiDEkWnhu4F1IGto
aeG7g24uABEXUXVheSBs4bqhaSDhu6luZyBk4bulbmcAEhlLaMO0bmcgbeG7nyDEkcaw4bujYyAlMSRzAElbVFYga2jDtG5nIGN1bmcgY+G6pXAgZGFuaCBz
w6FjaCBj4buVbmcuIEjDo3kgZMO5bmcgbsO6dCBOZ3Xhu5NuIHbDoG8gdHLDqm4gxJFp4buBdSBraGnhu4NuLgAHC0PDoGkgxJHhurd0ACs4Q2jGsGEgY8Oz
IOG7qW5nIGThu6VuZy4gSMOjeSBjw6BpIHThu6sgQ+G7rWEgaMOgbmcgUGxheS4AKTlHaeG7ryBPSyB0csOqbiDhu6luZyBk4bulbmcgxJHhu4MgZGkgY2h1
eeG7g24gaG/hurdjIOG6qW4AKjdEw7luZyBwaMOtbSBtxalpIHTDqm4gxJHhu4MgZGkgY2h1eeG7g24sIHLhu5NpIGLhuqVtIE9LAAsOVHJ1eeG7gW4gaMOs
bmgAFx9UaMO0bmcgdGluIHbDoCBn4buhIGPDoGkgxJHhurd0AAgMSGnhu4duIGzhuqFpABUd4buobmcgZOG7pW5nIMSRw6Mg4bqpbiAoJTEkZCkAAgThuqhu
AAkLRGkgY2h1eeG7g24AAAACIAFICAAAfwAAAGgAbwBtAGUALgBzAGkAbQBwAGwAZQAuAHQAdgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAgAQAABgAAAIgBAAAUAAAAAAAAAAEAHABoAAAABgAAAAAAAAAAAQAANAAAAAAAAAAAAAAABwAAABIAAAAbAAAAJAAAACwAAAAEBGF0
dHIACAhkcmF3YWJsZQAGBm1pcG1hcAAGBnN0cmluZwAFBWNvbG9yAAUFc3R5bGUAAQAcAFABAAAUAAAAAAAAAAABAABsAAAAAAAAAAAAAAAJAAAAEAAAABsA
AAAmAAAALQAAADcAAABFAAAAVAAAAGAAAABsAAAAeAAAAIQAAACQAAAAnQAAAKcAAACyAAAAwAAAANMAAADcAAAABgZiYW5uZXIABARpY29uAAgIYXBwX25h
bWUACAhzZXR0aW5ncwAEBHdpZmkABwdsaXZlX3R2AAsLaGlkZGVuX2FwcHMADAxiYWNrX3RvX2FwcHMACQltZW51X21vdmUACQltZW51X2hpZGUACQltZW51
X3Nob3cACQltZW51X2luZm8ACQltb3ZlX2hlbHAACgpmaXJzdF9oaW50AAcHbm9fYXBwcwAICG5vX3BvcnRzAAsLY2Fubm90X29wZW4AEBBjYW5ub3Rfb3Bl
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
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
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
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA+A8AAAAAAABBUEsgU2lnIEJsb2NrIDQyUEsBAhcDFAACAAgAAAAhAJzBSe5RBAAAKA0AABMAAAAAAAAA
AAAgALaBAAAAAEFuZHJvaWRNYW5pZmVzdC54bWxQSwECFwMUAAAAAAAAACEAfDJGRcAGAADABgAAIAAAAAAAAAAAACAAtoGCBAAAcmVzL2RyYXdhYmxlLXho
ZHBpLXY0L2Jhbm5lci5wbmdQSwECFwMUAAAAAAAAACEAk7I0IUYFAABGBQAAHAAAAAAAAAAAACAAtoGACwAAcmVzL21pcG1hcC14aGRwaS12NC9pY29uLnBu
Z1BLAQIXAxQAAAAAAAAAIQARdrR79AwAAPQMAAAOAAAAAAAAAAAAIAC2gQIRAAByZXNvdXJjZXMuYXJzY1BLAQIXAxQAAgAIAAAAIQDb76yLokwAAKiWAAAL
AAAAAAAAAAAAIAC2gSQeAABjbGFzc2VzLmRleFBLAQIUABQAAAgIAAAAIQCHGXfQmQEAAGgCAAAQAAAAAAAAAAAAAAAAAO9qAABNRVRBLUlORi9IT01FLlNG
UEsBAhQAFAAACAgAAAAhAFeNaYwWBAAAZAQAABEAAAAAAAAAAAAAAAAAtmwAAE1FVEEtSU5GL0hPTUUuUlNBUEsBAhQAFAAACAgAAAAhAA7M5clHAQAA6QEA
ABQAAAAAAAAAAAAAAAAA+3AAAE1FVEEtSU5GL01BTklGRVNULk1GUEsFBgAAAAAIAAgADQIAAACQAAAAAA==
APK
}

main "$@"
