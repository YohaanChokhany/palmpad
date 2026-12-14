#!/bin/zsh
# Keeps the iPhone app from expiring.
#
# A free Apple ID (Personal Team) signs the iPhone app for 7 days; after that it won't
# open. This script rebuilds the app from the latest commit pushed to the repository's
# origin (a clean copy, so unfinished edits in the working folder never reach the phone)
# and installs it with devicectl. It refreshes at most once a day, whenever the phone can
# be reached: plugged in, or on a network where the Mac can see it. Missing a few days is
# fine; the copy lasts 7.
#
# The agent never reads the working folder: macOS keeps background jobs out of Desktop,
# Documents and Downloads, where a checkout often lives. `install-agent` copies this
# script and the gitignored signing settings into STATE_DIR and records origin's address;
# the build fetches from there (over HTTPS, so a public repository needs no login). Run
# `install-agent` again after changing this script or Config/Signing.xcconfig.
#
#   scripts/reinstall-iphone.sh               check, and reinstall if due (what the agent runs)
#   scripts/reinstall-iphone.sh --now         reinstall now, if the phone can be reached
#   scripts/reinstall-iphone.sh --build-only  build the clean copy and stop (to test the build)
#   scripts/reinstall-iphone.sh status        when the installed copy expires, and the log
#   scripts/reinstall-iphone.sh install-agent     check every 15 minutes (launchd agent)
#   scripts/reinstall-iphone.sh uninstall-agent
#
# Due means: the last reinstall was more than REFRESH_HOURS ago, and the phone isn't
# connected to the Mac right now (reinstalling restarts the app), unless the copy has less
# than URGENT_HOURS left. Within WARN_HOURS of expiry with the phone out of reach, a
# notification asks for the cable, at most every 6 hours.

set -u
REFRESH_HOURS=20
URGENT_HOURS=48
WARN_HOURS=36
RENEW_PROFILE_HOURS=96   # build with a fresh signing profile once the cached one has less left

REPO=${0:A:h:h}
STATE_DIR="$HOME/Library/Application Support/PalmpadReinstall"
WORK_DIR="$HOME/Library/Caches/PalmpadReinstall"
LOG="$HOME/Library/Logs/PalmpadReinstall.log"
LABEL=com.palmpad.reinstall-iphone
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

mkdir -p "$STATE_DIR" "$WORK_DIR" "${LOG:h}"

log() { print -r -- "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }
notify() { /usr/bin/osascript -e "display notification \"$1\" with title \"Palmpad\"" >/dev/null 2>&1; }
state() { [[ -f "$STATE_DIR/$1" ]] && cat "$STATE_DIR/$1"; }
set_state() { print -r -- "$2" > "$STATE_DIR/$1"; }
now() { date +%s; }

# MARK: Agent

if [[ ${1:-} == install-agent ]]; then
    origin=$(git -C "$REPO" remote get-url origin) || { print "No origin remote in $REPO"; exit 1; }
    # git@github.com:owner/repo.git -> https://github.com/owner/repo.git
    [[ $origin == git@*:* ]] && origin="https://${${origin#git@}/://}"
    set_state source "$origin"
    cp "$REPO/Config/Signing.xcconfig" "$STATE_DIR/Signing.xcconfig" || exit 1
    cp "${0:A}" "$STATE_DIR/reinstall-iphone.sh" || exit 1
    cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array><string>/bin/zsh</string><string>$STATE_DIR/reinstall-iphone.sh</string></array>
    <key>StartInterval</key><integer>900</integer>
    <key>RunAtLoad</key><true/>
    <key>ProcessType</key><string>Background</string>
    <key>StandardOutPath</key><string>$LOG</string>
    <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PLIST
    launchctl bootout "gui/$UID/$LABEL" 2>/dev/null
    launchctl bootstrap "gui/$UID" "$PLIST" && print "Installed: checks every 15 minutes, builds $origin. Log: $LOG"
    exit
fi

if [[ ${1:-} == uninstall-agent ]]; then
    launchctl bootout "gui/$UID/$LABEL" 2>/dev/null
    rm -f "$PLIST"
    print "Removed."
    exit
fi

if [[ ${1:-} == status ]]; then
    expiry=$(state expiry)
    if [[ -n $expiry ]]; then
        print "Installed copy expires $(date -r "$expiry" '+%a %d %b %H:%M') ($(( (expiry - $(now)) / 3600 )) h left)"
        print "Last reinstall: $(date -r "$(state installed_at)" '+%a %d %b %H:%M'), commit $(state commit)"
    else
        print "No reinstall recorded yet."
    fi
    launchctl print "gui/$UID/$LABEL" >/dev/null 2>&1 && print "Agent: running" || print "Agent: not installed"
    print "\nLast log lines:"
    tail -n 8 "$LOG" 2>/dev/null
    exit
fi

# MARK: Due?

force=0 build_only=0
[[ ${1:-} == --now ]] && force=1
[[ ${1:-} == --build-only ]] && force=1 build_only=1

expiry=$(state expiry)
installed_at=$(state installed_at)
hours_left=$(( ${expiry:-0} > 0 ? (expiry - $(now)) / 3600 : 0 ))
hours_since=$(( ${installed_at:-0} > 0 ? ($(now) - installed_at) / 3600 : 9999 ))

if (( !force && hours_since < REFRESH_HOURS )); then
    exit 0   # refreshed today; the common case, so it says nothing
fi
# After a failed build or install, wait an hour before trying again.
if (( !force && $(now) - ${$(state failed_at):-0} < 3600 )); then
    exit 0
fi

# The paired iPhone and whether it can be reached right now.
device=$(xcrun devicectl list devices --json-output /dev/stdout 2>/dev/null | /usr/bin/python3 -c '
import json, sys
for d in json.load(sys.stdin)["result"]["devices"]:
    hw, conn = d["hardwareProperties"], d["connectionProperties"]
    if hw.get("deviceType") == "iPhone" and conn.get("pairingState") == "paired":
        print(hw["udid"], conn.get("tunnelState", ""))
        break
')
udid=${device%% *}
reachable=$([[ -n $device && ${device##* } != unavailable ]] && print 1 || print 0)

if (( !reachable && !build_only )); then
    if (( hours_left < WARN_HOURS )); then
        last_warned=$(state warned_at)
        if (( $(now) - ${last_warned:-0} > 6 * 3600 )); then
            notify "The iPhone app expires in about $hours_left h. Plug the iPhone into this Mac to renew it."
            set_state warned_at "$(now)"
            log "Not reachable, $hours_left h left: asked for the cable"
        fi
    fi
    (( force )) && print "The iPhone can't be reached. Plug it in, or join a network where the Mac can see it."
    exit 0
fi

# Reinstalling restarts the app: not while it's in use, unless time is running out.
if (( !force && hours_left >= URGENT_HOURS )) && \
   lsof -nP -a -c Palmpad -iTCP -sTCP:ESTABLISHED >/dev/null 2>&1; then
    log "Due, but the phone is connected and in use; trying later"
    exit 0
fi

# MARK: Build and install

# One run at a time (launchd won't overlap itself, but --now might).
zmodload zsh/system
touch "$WORK_DIR/lock"
zsystem flock -t 0 "$WORK_DIR/lock" 2>/dev/null || exit 0

source_url=$(state source)
if [[ -z $source_url || ! -f "$STATE_DIR/Signing.xcconfig" ]]; then
    log "Not set up: run scripts/reinstall-iphone.sh install-agent from the repository"
    (( force )) && print "Not set up: run scripts/reinstall-iphone.sh install-agent from the repository first."
    exit 1
fi
# The newest commit on origin's default branch, kept in a bare mirror between runs.
mirror="$WORK_DIR/repo.git"
if [[ -d $mirror ]]; then
    git -C "$mirror" fetch --quiet --force origin '+HEAD:refs/heads/build' 2>> "$LOG"
else
    git clone --quiet --bare "$source_url" "$mirror" 2>> "$LOG" && \
        git -C "$mirror" fetch --quiet --force origin '+HEAD:refs/heads/build' 2>> "$LOG"
fi
commit=$(git -C "$mirror" rev-parse --short build 2>/dev/null)
if [[ -z $commit ]]; then
    log "Couldn't fetch $source_url"
    (( force )) && print "Couldn't fetch $source_url"
    exit 1   # offline, most likely; the next check tries again
fi
log "Reinstalling commit $commit (${hours_left} h left on the old copy)"
src="$WORK_DIR/src"
rm -rf "$src" && mkdir -p "$src"
git -C "$mirror" archive build | tar -x -C "$src"
# Personal signing values are gitignored; the clean copy needs them.
cp "$STATE_DIR/Signing.xcconfig" "$src/Config/"

build_log="$WORK_DIR/build.log"

# A failure: logged every time, notified at most every 6 hours.
failed() {
    log "$1; see $build_log"
    set_state failed_at "$(now)"
    (( force )) && print "$1; see $build_log"
    if (( $(now) - ${$(state failure_notified_at):-0} > 6 * 3600 )); then
        notify "$2"
        set_state failure_notified_at "$(now)"
    fi
    exit 1
}

# Xcode reuses a cached provisioning profile until it has expired, so a daily rebuild would
# keep shipping the same aging profile and the app would still die on day 7. Deleting this
# app's cached profiles that are close to expiry makes Xcode fetch a fresh 7-day one.
prefix=$(sed -n 's/^BUNDLE_ID_PREFIX *= *//p' "$src/Config/Signing.xcconfig" | tail -1)
for profile in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision(N) \
               "$HOME/Library/MobileDevice/Provisioning Profiles"/*.mobileprovision(N); do
    decoded=$(security cms -D -i "$profile" 2>/dev/null) || continue
    app_id=$(plutil -extract Entitlements.application-identifier raw - <<< "$decoded" 2>/dev/null)
    [[ -n "$prefix" && "$app_id" == *."$prefix".ios* ]] || continue
    expires=$(plutil -extract ExpirationDate raw - <<< "$decoded" 2>/dev/null) || continue
    left=$(( $(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$expires" +%s) - $(now) ))
    if (( left < RENEW_PROFILE_HOURS * 3600 )); then
        rm -f "$profile"
        log "Dropped a cached profile with $(( left / 3600 )) h left, to get a fresh one"
    fi
done

if ! (cd "$src" && xcodegen generate --quiet && \
      xcodebuild -project Palmpad.xcodeproj -scheme PalmpadiOS -configuration Debug \
        -destination 'generic/platform=iOS' -derivedDataPath "$WORK_DIR/DerivedData" \
        -allowProvisioningUpdates build) > "$build_log" 2>&1; then
    if grep -q "login details for account .* were rejected" "$build_log"; then
        failed "Build failed: Xcode's Apple ID login has expired" \
            "Can't renew the iPhone app: sign in again in Xcode, Settings, Accounts."
    fi
    failed "Build failed" "Couldn't rebuild the iPhone app. Details in ~/Library/Logs/PalmpadReinstall.log."
fi

app="$WORK_DIR/DerivedData/Build/Products/Debug-iphoneos/Palmpad.app"
if (( build_only )); then
    print "Built $commit: $app"
    exit 0
fi
if ! xcrun devicectl device install app --device "$udid" "$app" >> "$build_log" 2>&1; then
    failed "Install failed" "Couldn't install the renewed iPhone app. Details in ~/Library/Logs/PalmpadReinstall.log."
fi

new_expiry=$(security cms -D -i "$app/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw - 2>/dev/null)
set_state expiry "$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$new_expiry" +%s)"
set_state installed_at "$(now)"
set_state commit "$commit"
rm -f "$STATE_DIR/warned_at" "$STATE_DIR/failed_at" "$STATE_DIR/failure_notified_at"
log "Installed $commit; good until $new_expiry"
(( force )) && print "Installed $commit; good until $new_expiry"
exit 0
