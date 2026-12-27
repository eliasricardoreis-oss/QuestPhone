#!/bin/bash
set -eo pipefail
: > relatorio.txt
# em qualquer falha, imprime onde parou e o motivo no log do Codemagic
falhou() {
  echo "===== FALHOU: linha $1: $2 ====="
  for f in relatorio.txt err.txt; do [ -s $f ] && { echo "--- $f"; tail -60 $f; }; done
  [ -s xcode.log ] && { echo "--- xcode.log"; grep -E -A5 "error:|Undefined symbols|BUILD FAILED" xcode.log | head -80; }
}
set -E
trap 'falhou $LINENO "$BASH_COMMAND"' ERR
trap 'c=$?; [ $c -ne 0 ] && falhou fim "codigo $c"; true' EXIT
HOMEBREW_NO_INSTALL_CLEANUP=1 brew install -q xcodegen vulkan-headers
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
INC="-Ivisionos/Sources -I$(brew --prefix)/include"
for d in runtime runtime/{jni,libc,gfx,xr,media,guest,diag}; do INC="$INC -I$d"; done
printf 'include Makefile\nprint-src:\n\t@echo $(RUNTIME_SHIP) $(RUNTIME_DIAG)\n' > p.mk
SRCS="$(make -s -f p.mk print-src) visionos/Sources/kl_app.c"
rm -rf obj && mkdir obj
n=0; ruins=0
for f in $SRCS; do
  n=$((n+1))
  xcrun --sdk iphoneos clang -c -O2 -target arm64-apple-ios17.0 -DKL_TARGET_DEFAULT='"jogo"' -isysroot "$SDK" $INC "$f" -o obj/$n.o 2>err.txt \
    || { echo "== $f" >> relatorio.txt; grep -m10 "error:" err.txt >> relatorio.txt; ruins=1; }
done
[ $ruins = 0 ] || { rm -f err.txt; exit 1; }
xcrun libtool -static -o libklepton.a obj/*.o

curl -sfL https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.2/MoltenVK-ios.tar -o mvk.tar
rm -rf mvk && mkdir mvk && tar -xf mvk.tar -C mvk
MVKFW=$(find "$PWD/mvk" -type d -name MoltenVK.framework -path '*ios-arm64/*' | head -1)
[ -n "$MVKFW" ] || { echo "MoltenVK.framework nao encontrado" >> relatorio.txt; exit 1; }
LD="-force_load $PWD/libklepton.a -lz -lc++"
for f in AudioToolbox CoreAudio VideoToolbox CoreMedia CoreVideo IOSurface CoreFoundation AVFoundation Foundation Metal QuartzCore UIKit CoreGraphics; do LD="$LD -framework $f"; done

# o compilador de .metal e um download separado nos Xcodes novos
xcrun -sdk iphoneos metal -v >/dev/null 2>&1 || xcodebuild -downloadComponent MetalToolchain
xcrun -sdk iphoneos metal -c App/Lens.metal -o lens.air 2>err.txt \
  || { echo "== App/Lens.metal" >> relatorio.txt; grep -m20 "error" err.txt >> relatorio.txt; exit 1; }

xcodegen generate
if ! xcodebuild -project QuestTest.xcodeproj -target QuestTest -sdk iphoneos -configuration Release \
     SYMROOT="$PWD/build" CODE_SIGNING_ALLOWED=NO OTHER_LDFLAGS="$LD" build > xcode.log 2>&1; then
  echo "== erro no build do app" >> relatorio.txt
  grep -E -A60 "Undefined symbols|error:" xcode.log | head -150 >> relatorio.txt
  cat relatorio.txt; exit 1
fi
rm -rf Payload && mkdir Payload && cp -R build/Release-iphoneos/QuestTest.app Payload/
bash jogo.sh Payload/QuestTest.app "$MVKFW"
zip -qr QuestTest.ipa Payload
echo "IPA pronto" >> relatorio.txt
