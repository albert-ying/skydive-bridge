#!/usr/bin/env bash
# Install the Skydive task queue: the ~/Skydive folder, the Skydive Kick app that opens the
# launcher, and optionally a launchd job that runs it every SKYDIVE_INTERVAL seconds.
#
#   install.sh             folder and app, ask for the Accessibility permission once per signature;
#                          leaves the schedule as it is (none on a first install)
#   install.sh check       say whether the trigger can run (exit 1 if not); changes nothing
#   install.sh ask         remove the app's Accessibility entry and show the macOS dialog, once
#                          per signature ("ask again" only after the user reports the switch on)
#   install.sh uninstall   remove the schedule, the app and its Accessibility entry; keep the queue
#
#   SKYDIVE_SCHEDULE=on    install, and write and load the schedule
#   SKYDIVE_SCHEDULE=off   remove the schedule only (builds nothing, asks nothing)
#   SKYDIVE_INTERVAL=3600  seconds between scheduled runs (default 1800)
#   SKYDIVE_SIGN_IDENTITY=-  sign ad hoc when the app is built, even if the keychain has a certificate
#                          (an app already built is kept until its source changes)
#   SKYDIVE_BIN_DIR=DIR    where the `skydive` command is linked (default ~/.local/bin)
#   SKYDIVE_APP=PATH       where the app goes (default ~/Applications/Skydive Kick.app)
#   SKYDIVE_QUEUE=DIR      the queue folder (default ~/Skydive)
#
# The app is rebuilt when it is missing, the Swift source is newer, the signature is invalid, or it
# is signed ad hoc while a certificate is available. It is built and signed in a temporary folder
# and moved into place once the signature verifies.
#
# macOS ties an Accessibility entry to the signature it was made for. With the Apple Development
# certificate the entry names the certificate and holds across rebuilds. With an ad hoc signature
# it names one build's hash, so the next rebuild loses the permission while System Settings still
# shows the switch on. The install therefore tests the permission by starting the app, and when
# macOS refuses it, removes the entry and asks once for the signature at hand.
set -euo pipefail

HERE="$(cd -P "$(dirname "$0")" && pwd -P)"
SKILL="$(dirname "$HERE")"
QUEUE="${SKYDIVE_QUEUE:-$HOME/Skydive}"
case "$QUEUE" in
  "~" | "~/"*) QUEUE="$HOME${QUEUE#\~}" ;;
  /*) ;;
  *) QUEUE="$PWD/$QUEUE" ;;
esac
INTERVAL="${SKYDIVE_INTERVAL:-1800}"
LABEL="io.github.albert-ying.skydive-bridge"
APP="${SKYDIVE_APP:-$HOME/Applications/Skydive Kick.app}"
BIN="$APP/Contents/MacOS/skydive-kick"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
SRC="$HERE/skydive_kick.swift"
ASKED="$QUEUE/logs/permission_asked"
CLI_DIR="${SKYDIVE_BIN_DIR:-$HOME/.local/bin}"
DOMAIN="gui/$(id -u)"
COMMAND="${1:-install}"

signature() {   # valid | adhoc | invalid | missing
  if [[ ! -x "$BIN" ]]; then
    echo missing
  elif ! codesign --verify --strict "$APP" 2>/dev/null; then
    echo invalid
  elif [[ "$(codesign -dv "$APP" 2>&1)" == *"Signature=adhoc"* ]]; then
    echo adhoc
  else
    echo valid
  fi
}

# The designated requirement: what an Accessibility entry made for this app checks. It stays the
# same across rebuilds signed with the same certificate.
requirement() {
  local details req
  details="$(codesign -d -r- "$APP" 2>&1)" || return 1
  req="$(sed -n 's/^#\{0,1\} *designated => //p' <<<"$details")"
  [[ -n "$req" ]] || return 1
  printf '%s\n' "$req"
}

asked_for_this_signature() {
  local req
  req="$(requirement)" || return 1
  [[ -f "$ASKED" && "$(<"$ASKED")" == "$req" ]]
}

# Does macOS let the app press keys? The app is started with `open`, so it is judged by its own
# signature as under launchd; started from this shell it would borrow the terminal's permission.
app_report() {   # what the app reports about its permission and about Skydive
  local out
  out="$(mktemp)"
  if open -n -g -a "$APP" --stdout "$out" --stderr "$out" --args --root "$QUEUE" --check-permission 2>/dev/null; then
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      if grep -q '^Skydive: ' "$out"; then break; fi
      sleep 0.5
    done
  fi
  cat "$out"
  rm -f "$out"
}

permission_in() {   # allowed | refused | unknown, from an app report
  if grep -q '^Accessibility: allowed' <<<"$1"; then
    echo allowed
  elif grep -q '^Accessibility: not allowed' <<<"$1"; then
    echo refused
  else
    echo unknown
  fi
}

own_permission() {   # allowed | refused | unknown
  permission_in "$(app_report)"
}

# Remove an entry that no longer fits the signature, then let macOS show its dialog once.
ask_permission() {
  local reset req
  if ! req="$(requirement)"; then
    echo "Could not read the app's signing requirement, so the request could not be recorded; nothing changed." >&2
    return 1
  fi
  if ! reset="$(tccutil reset Accessibility "$LABEL" 2>&1)"; then
    echo "Could not remove the earlier Accessibility entry ($reset). Asking again would change nothing."
    echo "The user removes Skydive Kick under System Settings > Privacy & Security > Accessibility (minus button); then run: $0 ask"
    return 1
  fi
  if ! open -n -a "$APP" --args --root "$QUEUE" --ask-permission; then
    echo "Could not start Skydive Kick from this session, so macOS showed no dialog. Run $0 ask in a terminal on the Mac's desktop."
    return 1
  fi
  mkdir -p "$QUEUE/logs"
  printf '%s\n' "$req" > "$ASKED"
  echo "Permission: macOS is asking to let Skydive Kick control this Mac. The user chooses Open System"
  echo "            Settings and switches Skydive Kick on under Privacy & Security > Accessibility."
  echo "            Then run: $0 check"
}

# A link that this install made: it points to this script, or it is broken and pointed to a copy of it.
our_link() {
  [[ -L "$1" ]] || return 1
  local target
  target="$(readlink "$1")"
  [[ "$(readlink -f "$1" 2>/dev/null)" == "$(readlink -f "$HERE/skydive")" ]] && return 0
  [[ ! -e "$1" && "$target" == */scripts/skydive ]]
}

# The plist goes only once the job is known to be stopped; a failed query is not "not loaded".
stop_schedule() {
  local detail
  if detail="$(launchctl print "$DOMAIN/$LABEL" 2>&1)"; then
    launchctl bootout "$DOMAIN/$LABEL" || { echo "launchctl could not stop $LABEL" >&2; return 1; }
  elif [[ "$detail" != *"Could not find service"* ]]; then
    echo "launchctl could not inspect $LABEL: $detail" >&2
    return 1
  fi
  rm -f "$PLIST"
}

# sed, not ${s//&/...}: in Bash 5.2 and later & in the replacement stands for the matched text.
xml() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

check() {
  local bad=0 job code sig detail report skydive
  fail() { echo "FAIL  $1"; bad=1; }

  sig="$(signature)"
  case "$sig" in
    valid)   echo "ok    app present and signed with a certificate: $APP" ;;
    adhoc)   echo "note  the app is signed ad hoc; its next rebuild loses the Accessibility permission" ;;
    invalid) fail "the app's signature does not verify (install.sh rebuilds it)" ;;
    missing) fail "the app is missing: $APP. It was removed or never installed. Run install.sh to install it; install.sh uninstall removes a leftover schedule" ;;
  esac
  if [[ "$sig" != missing && "$SRC" -nt "$BIN" ]]; then
    fail "the app is older than its source (install.sh rebuilds it and keeps the schedule as it is)"
  fi

  if [[ ! -f "$PLIST" ]]; then
    echo "note  no schedule installed; the trigger runs only when started by hand"
  elif ! detail="$(launchctl print "$DOMAIN" 2>&1 >/dev/null)"; then
    fail "could not inspect $DOMAIN, so the schedule is unverified (run check in a terminal on the Mac's desktop): $detail"
  elif job="$(launchctl print "$DOMAIN/$LABEL" 2>/dev/null)"; then
    code="$(sed -n 's/^[[:space:]]*last exit code = //p' <<<"$job" | head -n 1)"
    if [[ "$job" != *"program = $BIN"* ]]; then
      fail "the schedule runs another program than $BIN"
    elif [[ "$code" == 78* ]]; then
      fail "launchd did not find the program at its last run (exit 78); such runs write nothing to kick.log"
    else
      echo "ok    schedule loaded; last exit: ${code:-none yet}"
    fi
  else
    fail "the schedule's plist exists but the job is not loaded"
  fi

  if [[ "$sig" == valid || "$sig" == adhoc ]]; then
    report="$(app_report)"
    case "$(permission_in "$report")" in
      allowed) echo "ok    macOS lets Skydive Kick press keys" ;;
      refused)
        if asked_for_this_signature; then
          fail "macOS does not let Skydive Kick press keys, and it already asked for this signature. Switch Skydive Kick on under System Settings > Privacy & Security > Accessibility (an agent asks the user to and does not run install.sh ask). If the switch is on and this still fails: install.sh ask again"
        else
          fail "macOS does not let Skydive Kick press keys, and no request was made for this signature. With the user at the Mac: install.sh ask"
        fi ;;
      *) fail "could not start the app to test its Accessibility permission (run check in a terminal on the Mac's desktop)" ;;
    esac
    skydive="$(sed -n 's/^Skydive: //p' <<<"$report" | head -n 1)"
    case "$skydive" in
      running,*) echo "ok    Skydive is $skydive" ;;
      "") ;;  # an app built before this check reports nothing here
      *) fail "$skydive; the trigger presses nothing until this is fixed" ;;
    esac
  fi

  if [[ -s "$QUEUE/logs/kick.log" ]]; then
    echo "note  last lines of $QUEUE/logs/kick.log:"
    tail -n 3 "$QUEUE/logs/kick.log" | sed 's/^/        /'
  fi
  return "$bad"
}

uninstall() {
  local entry="its Accessibility entry removed"
  stop_schedule
  if ! tccutil reset Accessibility "$LABEL" >/dev/null 2>&1; then
    entry="its Accessibility entry could not be removed (the user removes it under Privacy & Security > Accessibility)"
  fi
  if [[ -d "$APP" ]]; then rm -rf "$APP"; fi
  if our_link "$CLI_DIR/skydive"; then rm -f "$CLI_DIR/skydive"; fi
  rm -f "$ASKED" "$QUEUE/logs/kick_problems.json" "$QUEUE/logs/kick_state.json"
  echo "Schedule and app removed, $entry. The queue in $QUEUE is kept."
}

case "$COMMAND" in
  check)     if check; then exit 0; else exit 1; fi ;;
  uninstall) uninstall; exit 0 ;;
  ask)
    if [[ "$(signature)" == missing ]]; then echo "The app is not installed." >&2; exit 1; fi
    if [[ "${2:-}" != again && "$(own_permission)" == allowed ]]; then
      echo "macOS already lets Skydive Kick press keys; nothing to ask."
      exit 0
    fi
    if asked_for_this_signature && [[ "${2:-}" != again ]]; then
      echo "macOS already asked for this signature. Switch Skydive Kick on under System Settings > Privacy & Security > Accessibility."
      echo "If the switch is on and $0 check still fails: $0 ask again"
      exit 0
    fi
    ask_permission; exit $? ;;
  install)   ;;
  *)         echo "usage: $0 [check | ask [again] | uninstall]" >&2; exit 64 ;;
esac

case "${SKYDIVE_SCHEDULE:-keep}" in
  off)  stop_schedule; echo "Schedule removed; the app and the queue are unchanged."; exit 0 ;;
  on|keep) ;;
  *)    echo "SKYDIVE_SCHEDULE must be on, off or keep" >&2; exit 64 ;;
esac

mkdir -p "$QUEUE"/{inbox,running,done,failed,files,logs}
# The queue README names ~/Skydive; a queue in another folder gets its own path in that sentence.
README_FROM='This folder is `~/Skydive`, at the top of the home folder (not `~/Documents/Skydive`).'
README_TO="This folder is \`$QUEUE\`."
if [[ "$QUEUE" == "$HOME/Skydive" ]]; then
  cp "$SKILL/queue/README.md" "$QUEUE/README.md"
else
  awk -v from="$README_FROM" -v to="$README_TO" '
    !done && (i = index($0, from)) { $0 = substr($0, 1, i - 1) to substr($0, i + length(from)); done = 1 }
    { print }' "$SKILL/queue/README.md" > "$QUEUE/README.md"
fi
cp "$SKILL/queue/TEMPLATE.md" "$QUEUE/TEMPLATE.md"

# The `skydive` command for agents and shells, linked so it follows this checkout. Only a missing
# entry, a link to this script, or a broken link that pointed to a copy of it is replaced; anything
# else, a link to another working checkout included, is left alone.
mkdir -p "$CLI_DIR"
if [[ ! -e "$CLI_DIR/skydive" && ! -L "$CLI_DIR/skydive" ]] || our_link "$CLI_DIR/skydive"; then
  ln -sfn "$HERE/skydive" "$CLI_DIR/skydive"
  CLI="$CLI_DIR/skydive"
  case ":$PATH:" in
    *":$CLI_DIR:"*) ;;
    *) CLI="$CLI (not on PATH: add  export PATH=\"$CLI_DIR:\$PATH\"  to ~/.zshrc and open a new terminal)" ;;
  esac
else
  CLI="$CLI_DIR/skydive is something else, so it was left alone; run $HERE/skydive"
fi

SIG="$(signature)"
if [[ "$SIG" != valid || "$SRC" -nt "$BIN" ]]; then
  IDENTITY="${SKYDIVE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ && !seen++ {print $2}' || true)}"
  if [[ "$IDENTITY" == - ]]; then IDENTITY=""; ADHOC_REQUESTED=1; fi
  if [[ -z "$IDENTITY" && -z "${ADHOC_REQUESTED:-}" ]]; then
    echo "No Apple Development certificate in the keychain, so the app is signed ad hoc. macOS then ties" >&2
    echo "its Accessibility permission to this one build, and after a rebuild install.sh asks again." >&2
  fi
  if [[ -z "$IDENTITY" && "$SIG" == adhoc && ! "$SRC" -nt "$BIN" ]]; then
    if [[ -n "${ADHOC_REQUESTED:-}" ]]; then
      echo "App:      $APP (ad hoc signature kept, as SKYDIVE_SIGN_IDENTITY=- asks)"
    else
      echo "App:      $APP (ad hoc signature kept; no certificate in the keychain)"
    fi
  else
    echo "Building $APP, signed with ${IDENTITY:-an ad hoc signature}"
    mkdir -p "$(dirname "$APP")"
    STAGE="$(mktemp -d)"
    trap 'rm -rf "$STAGE"' EXIT
    NEW="$STAGE/Skydive Kick.app"
    mkdir -p "$NEW/Contents/MacOS"
    cat > "$NEW/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$LABEL</string>
  <key>CFBundleName</key><string>Skydive Kick</string>
  <key>CFBundleExecutable</key><string>skydive-kick</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.1</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict>
</plist>
EOF
    swiftc -O -o "$NEW/Contents/MacOS/skydive-kick" "$SRC"
    codesign --force -s "${IDENTITY:--}" -i "$LABEL" "$NEW"
    codesign --verify --strict "$NEW"
    if [[ -e "$APP" ]]; then mv "$APP" "$STAGE/replaced.app"; fi
    if ! mv "$NEW" "$APP"; then
      if [[ -e "$STAGE/replaced.app" ]] && ! mv "$STAGE/replaced.app" "$APP"; then
        trap - EXIT
        echo "Could not move the new app into place or put the earlier one back; it is at $STAGE/replaced.app" >&2
        exit 1
      fi
      echo "Could not move the new app into place; the earlier one is kept." >&2
      exit 1
    fi
  fi
fi

# A rebuilt app keeps its path, so a loaded schedule runs it without a reload.
if [[ "${SKYDIVE_SCHEDULE:-keep}" == keep ]]; then
  if [[ -f "$PLIST" ]]; then SCHEDULE="unchanged ($PLIST)"; else SCHEDULE="none; the trigger runs only when started by hand"; fi
else
  mkdir -p "$(dirname "$PLIST")"
  NEW_PLIST="$(mktemp)"
  cat > "$NEW_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(xml "$BIN")</string>
    <string>--root</string>
    <string>$(xml "$QUEUE")</string>
  </array>
  <key>StartInterval</key><integer>$INTERVAL</integer>
  <key>RunAtLoad</key><false/>
  <key>ExitTimeOut</key><integer>20</integer>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$(xml "$QUEUE/logs/launchd.out.log")</string>
  <key>StandardErrorPath</key><string>$(xml "$QUEUE/logs/launchd.err.log")</string>
</dict>
</plist>
EOF
  plutil -lint -s "$NEW_PLIST"
  stop_schedule
  mv "$NEW_PLIST" "$PLIST"
  # bootout returns before the old job is gone, and bootstrap fails until it is.
  LOADED=0
  for _ in 1 2 3 4 5; do
    if ERR="$(launchctl bootstrap "$DOMAIN" "$PLIST" 2>&1)"; then LOADED=1; break; fi
    sleep 1
  done
  if [[ "$LOADED" != 1 ]]; then
    echo "launchctl could not load the schedule: $ERR" >&2
    exit 1
  fi
  SCHEDULE="every $INTERVAL s ($LABEL)"
fi

echo "Queue:    $QUEUE"
echo "App:      $APP"
echo "Command:  $CLI"
echo "Schedule: $SCHEDULE"

case "$(own_permission)" in
  allowed)
    echo "Permission: macOS lets Skydive Kick press keys" ;;
  refused)
    if asked_for_this_signature; then
      echo "Permission: still off, and macOS already asked for this signature. Switch Skydive Kick on"
      echo "            under System Settings > Privacy & Security > Accessibility."
    else
      ask_permission || true
    fi ;;
  *)
    echo "Permission: not tested (the app could not be started from this session). Run: $0 check" ;;
esac
