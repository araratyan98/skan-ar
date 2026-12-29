#!/bin/bash
# Fetches the splat trainer (Apache-2.0) at a reviewed commit and builds its core from source.
# usage: scripts/msplat.sh ios|simulator|macos
set -euo pipefail
cd "$(dirname "$0")/.."
commit=8915af0e56095b7d9c636399c565aaeb3a161b0b
if [ ! -d Vendor/msplat/.git ]; then
  git init -q Vendor/msplat
  git -C Vendor/msplat fetch -q --depth 1 https://github.com/Plinth-it/msplat-ios $commit
  git -C Vendor/msplat checkout -q FETCH_HEAD
fi
cd Vendor/msplat
# The compiled shaders come with the sources; only the C++ part is built here.
sed -i '' 's/^add_dependencies(msplat_core metallib)$//' CMakeLists.txt
args=(-DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF)
case "$1" in
  ios) args+=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 -DMSPLAT_METAL_SDK=iphoneos
              -DCMAKE_OSX_SYSROOT="$(xcrun --sdk iphoneos --show-sdk-path)") ;;
  simulator) args+=(-DCMAKE_SYSTEM_NAME=iOS "-DCMAKE_OSX_ARCHITECTURES=arm64;x86_64" -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0
                    -DMSPLAT_METAL_SDK=iphonesimulator -DCMAKE_OSX_SYSROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)") ;;
  macos) args+=(-DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DMSPLAT_METAL_SDK=macosx) ;;
esac
cmake -B build/$1 "${args[@]}" > build-$1.log 2>&1 || { tail -40 build-$1.log; exit 1; }
cmake --build build/$1 --target msplat_core -j "$(sysctl -n hw.ncpu)" >> build-$1.log 2>&1 || { grep -E 'error' build-$1.log | head -20; tail -20 build-$1.log; exit 1; }
mkdir -p build/headers
cp core/include/msplat_c_api.h build/headers/
printf 'module MsplatCore {\n    header "msplat_c_api.h"\n    export *\n}\n' > build/headers/module.modulemap
rm -rf MsplatCore.xcframework
xcodebuild -create-xcframework -library build/$1/libmsplat_core.a -headers build/headers -output MsplatCore.xcframework
