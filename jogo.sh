#!/bin/bash
# Coloca o jogo dentro do .app: converte cada .so (ELF) em framework Mach-O de iOS.
set -eo pipefail
APP="$1"; MVKFW="$2"
mkdir -p "$APP/Frameworks"
cp -R "$MVKFW" "$APP/Frameworks/"

if [ -n "$APK_URL" ]; then curl -fL --retry 3 "$APK_URL" -o jogo.apk; fi
if [ ! -f jogo.apk ]; then echo "sem jogo.apk/APK_URL: app gerado sem jogo" >> relatorio.txt; exit 0; fi

INC=""
for d in runtime runtime/{jni,libc,gfx,xr,media,guest,diag}; do INC="$INC -I$d"; done
xcrun --sdk macosx clang -O2 -arch arm64 $INC tools/klepton_ld.c runtime/kl_x18.c runtime/kl_env.c \
  runtime/guest/kl_guestpatch.c -o klepton-ld 2>err.txt || { grep -m10 "error:" err.txt >> relatorio.txt; exit 1; }

rm -rf apk && mkdir apk
unzip -q jogo.apk 'lib/arm64-v8a/*' -d apk || { echo "APK sem libs arm64" >> relatorio.txt; exit 1; }
[ -f apk/lib/arm64-v8a/libunity.so ] || echo "AVISO: nao parece Unity; o inicio so foi preparado para Unity" >> relatorio.txt

for so in apk/lib/arm64-v8a/*.so; do
  name=$(basename "$so" .so)
  case "$name" in libOVRPlugin|libovrplatformloader|libvrapi|libfrda|libscript) continue;; esac
  fw=$(printf '%s' "$name" | tr '+' 'x')
  dir="$APP/Frameworks/$fw.framework"; mkdir -p "$dir"
  ./klepton-ld "$so" -o "$dir/$fw" --platform ios --install-name "@rpath/$fw.framework/$fw" --quiet 2>err.txt \
    || { echo "== falhou converter $name" >> relatorio.txt; cat err.txt >> relatorio.txt; exit 1; }
  id=$(printf '%s' "$name" | tr -c 'A-Za-z0-9.-' '-')
  cat > "$dir/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$fw</string>
<key>CFBundleIdentifier</key><string>com.teste.guest.$id</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>17.0</string>
</dict></plist>
EOF
  echo "convertido: $name" >> relatorio.txt
done

cp jogo.apk "$APP/jogo.apk"
unzip -q jogo.apk 'assets/*' -d apk
cp -R apk/assets "$APP/jogo-assets"
# OBB opcional: pasta obb/ no repo (nome original) ou OBB_URL + OBB_NOME
if [ -n "$OBB_URL" ]; then mkdir -p obb; curl -fL "$OBB_URL" -o "obb/${OBB_NOME:?defina OBB_NOME}"; fi
if [ -d obb ]; then cp -R obb "$APP/obb"; fi
