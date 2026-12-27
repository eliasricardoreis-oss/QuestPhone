#!/bin/bash
# Compila o ANGLE (OpenGL ES -> Metal) para iOS. A primeira vez demora; depois vem do cache.
set -eo pipefail
CACHE="$HOME/angle-ios"
if [ ! -d "$CACHE/libGLESv2.framework" ] || [ ! -d "$CACHE/libEGL.framework" ]; then
  command -v ninja >/dev/null || brew install -q ninja
  # depot_tools recem-clonado precisa ser preparado antes do gclient
  mkdir -p vendor
  git clone -q https://chromium.googlesource.com/chromium/tools/depot_tools.git vendor/depot_tools
  git -C vendor/depot_tools checkout -q 6afa997717b2c0e1382e1465bedbe1a6855b9388
  vendor/depot_tools/ensure_bootstrap > bootstrap.log 2>&1 || { tail -30 bootstrap.log >> relatorio.txt; exit 1; }
  make angle-ios > angle.log 2>&1 || { echo "== erro no ANGLE" >> relatorio.txt; tail -40 angle.log >> relatorio.txt; exit 1; }
  mkdir -p "$CACHE"
  cp -R vendor/out/ios/libEGL.framework vendor/out/ios/libGLESv2.framework "$CACHE/"
fi
cp -R "$CACHE/libEGL.framework" "$CACHE/libGLESv2.framework" "$1/Frameworks/"
