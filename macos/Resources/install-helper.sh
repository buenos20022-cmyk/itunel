#!/bin/bash
set -euo pipefail
source_dir=${1:?Resources directory required}
owner_uid=${2:?User UID required}
[[ $EUID -eq 0 ]] || { echo 'Administrator privileges required'; exit 1; }
[[ "$owner_uid" =~ ^[0-9]+$ && "$owner_uid" -ge 500 ]] || exit 1
/usr/bin/id -nu "$owner_uid" >/dev/null
root='/Library/Application Support/iTUNEL'
label='uk.inspired20000.itunel.helper'
plist="/Library/LaunchDaemons/$label.plist"
[[ ! -L "$root" ]] || { echo 'Refusing symbolic link as install directory'; exit 1; }
if [[ -e "$root" && $(/usr/bin/stat -f %u "$root") != 0 ]]; then
    echo 'Existing install directory is not owned by root; move it aside before installation'; exit 1
fi
for file in itunel-helper sing-box; do
    [[ -f "$source_dir/$file" && ! -L "$source_dir/$file" ]] || { echo "Missing resource: $file"; exit 1; }
done
/bin/launchctl bootout "system/$label" >/dev/null 2>&1 || true
# Ждём, пока прежняя служба отключит VPN и вернёт DNS.
for _ in {1..120}; do /bin/launchctl print "system/$label" >/dev/null 2>&1 || break; sleep 0.25; done
/bin/mkdir -p "$root"
/usr/sbin/chown root:wheel "$root"
/bin/chmod 755 "$root"
/usr/bin/install -o root -g wheel -m 755 "$source_dir/itunel-helper" "$root/itunel-helper"
/usr/bin/install -o root -g wheel -m 755 "$source_dir/sing-box" "$root/sing-box"
[[ ! -L "$plist" ]] || { echo 'Refusing symbolic link as launchd plist'; exit 1; }
/bin/cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key><array><string>$root/itunel-helper</string><string>$owner_uid</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>ThrottleInterval</key><integer>10</integer>
<key>ExitTimeOut</key><integer>30</integer>
<key>ProcessType</key><string>Background</string>
<key>StandardErrorPath</key><string>/Library/Logs/iTUNEL-service.log</string>
</dict></plist>
PLIST
/usr/sbin/chown root:wheel "$plist"
/bin/chmod 644 "$plist"
/usr/bin/install -o root -g wheel -m 600 /dev/null /Library/Logs/iTUNEL-service.log
/usr/bin/plutil -lint "$plist"
/bin/launchctl bootstrap system "$plist"
echo 'iTUNEL service installed. Subsequent connections do not use administrator prompts.'
