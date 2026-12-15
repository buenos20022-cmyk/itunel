#!/bin/bash
# Сборка iTUNEL.app на Mac: ./build.sh arm64|x86_64
set -euo pipefail
cd "$(dirname "$0")"
arch=${1:-$(uname -m)}
version=1.12.25
case "$arch" in
    arm64) go=arm64; sum=a4a06d507f3f4d951490168d1372fce4c02db7211e88af9da13f93ed98068d5e ;;
    x86_64) go=amd64; sum=fb9cb2a1d3160b9ef4a288818286ad27711907228232b8d84410cad7e42726d8 ;;
    *) echo 'arm64 или x86_64'; exit 1 ;;
esac
out="build/$arch"
app="$out/iTUNEL.app"
rm -rf "$out"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/cache

name="sing-box-$version-darwin-$go"
[[ -f "build/cache/$name.tar.gz" ]] || curl -fsSL -o "build/cache/$name.tar.gz" \
    "https://github.com/SagerNet/sing-box/releases/download/v$version/$name.tar.gz"
echo "$sum  build/cache/$name.tar.gz" | shasum -a 256 -c
tar -xzf "build/cache/$name.tar.gz" -C "$out"

flags=(-O -swift-version 5 -target "$arch-apple-macos12.0")
swiftc "${flags[@]}" Sources/Core.swift Sources/App/main.swift -module-name iTUNEL -o "$app/Contents/MacOS/iTUNEL"
swiftc "${flags[@]}" Sources/Core.swift Sources/Helper/main.swift -module-name Helper -o "$app/Contents/Resources/itunel-helper"
cp Info.plist "$app/Contents/"
cp Resources/* "$app/Contents/Resources/"
cp "$out/$name/sing-box" "$app/Contents/Resources/sing-box"
cp "$out/$name/LICENSE" "$app/Contents/Resources/LICENSE-sing-box"
chmod 755 "$app/Contents/Resources/sing-box" "$app/Contents/Resources/itunel-helper"

# Локальная подпись без сертификата Apple: сначала вложенные программы, затем приложение.
for f in sing-box itunel-helper; do codesign --force --sign - "$app/Contents/Resources/$f"; done
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
ditto -c -k --keepParent "$app" "build/iTUNEL-3.0.1-$arch.zip"
echo "Готово: build/iTUNEL-3.0.1-$arch.zip"
