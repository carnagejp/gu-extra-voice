#!/bin/bash
# 配布用のzipを dist に作る。ENGINE_EXE に作成済みの voice_engine.exe を渡すと、組み立てを省く。
# 版の番号は voice-engine/src/CMakeLists.txt と gu-voice-bridge/relay_voicevox.cs から読む。
set -euo pipefail
cd "$(dirname "$0")"
engine=$(sed -n 's/.*VERSION \([0-9.]*\) LANGUAGES.*/\1/p' voice-engine/src/CMakeLists.txt)
bridge=$(sed -n 's/.*AssemblyVersion("\([0-9.]*\)\.[0-9]*").*/\1/p' gu-voice-bridge/relay_voicevox.cs)
rm -rf build dist; mkdir -p build dist
if [ -z "${ENGINE_EXE:-}" ]; then
  git clone -q https://github.com/nyosegawa/irodori-cpu build/irodori-cpu
  git -C build/irodori-cpu checkout -q a267361
  git -C build/irodori-cpu apply "$PWD/voice-engine/src/patches/windows.patch"
  cmake -S voice-engine/src -B build/out -DCMAKE_TOOLCHAIN_FILE="$PWD/voice-engine/src/win.cmake" -DIRODORI_DIR="$PWD/build/irodori-cpu"
  cmake --build build/out -j"$(nproc)"
  ENGINE_EXE=build/out/voice_engine.exe
fi
top=build/zip/gu-extra-voice-$bridge; e=$top/voice-engine-$engine; mkdir -p "$e"
cp -r voice-engine/. "$e"; rm -r "$e/src"
cp "$ENGINE_EXE" "$e/"; cp licenses/irodori-cpu-Apache-2.0.txt "$e/irodori-cpu-LICENSE.txt"
cp -r gu-voice-bridge "$top/gu-voice-bridge-$bridge"
cp -r install.bat uninstall.bat README.md LICENSE THIRD_PARTY_NOTICES.md licenses docs "$top/"
sed -i "s#(gu-voice-bridge/#(gu-voice-bridge-$bridge/#g; s#(voice-engine/#(voice-engine-$engine/#g" "$top/README.md"
(cd build/zip && zip -qr "../../dist/gu-extra-voice-$bridge.zip" .)
sha256sum dist/*.zip
