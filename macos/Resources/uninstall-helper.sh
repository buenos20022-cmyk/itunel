#!/bin/bash
# Удаляет VPN-службу: sudo bash uninstall-helper.sh
# Туннели и ключи пользователя не трогает, их удаляет само приложение.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo 'Запустите через sudo'; exit 1; }
label='uk.inspired20000.itunel.helper'
root='/Library/Application Support/iTUNEL'
# При остановке служба отключает VPN и возвращает прежний DNS.
/bin/launchctl bootout "system/$label" >/dev/null 2>&1 || true
for _ in {1..40}; do /usr/bin/pgrep -f "$root/itunel-helper" >/dev/null || break; sleep 0.25; done
if [[ -e "$root/dns-before-vpn.json" ]]; then
    echo "Прежний DNS не восстановлен, служба оставлена на диске: $root"; exit 1
fi
/bin/rm -f "/Library/LaunchDaemons/$label.plist" "$root/itunel-helper" "$root/sing-box" "$root/config-template.json" "$root/run-config.json"
/bin/rmdir "$root" 2>/dev/null || true
echo 'Служба iTUNEL удалена'
