#!/bin/zsh
# ./build.sh          build a universal app and install it to ~/Applications
# ./build.sh test     run the unit tests
# ./build.sh dist     also write dist/LogiHandoff.zip to copy to another Mac
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
SRC=Sources/LogiHandoff
SHARED=($SRC/HIDPP.swift $SRC/SlotConfig.swift)

if [[ "${1:-}" == "test" ]]; then
  swiftc -swift-version 5 $SHARED Tests/main.swift -o build/tests && ./build/tests
  exit
fi

APP=build/LogiHandoff.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS
for arch in arm64 x86_64; do
  swiftc -swift-version 5 -O -target $arch-apple-macos13.0 $SHARED $SRC/main.swift -o build/LogiHandoff-$arch
done
lipo -create build/LogiHandoff-arm64 build/LogiHandoff-x86_64 -output $APP/Contents/MacOS/LogiHandoff
cp $SRC/Info.plist $APP/Contents/Info.plist
codesign --force --sign - $APP/Contents/MacOS/LogiHandoff
codesign --force --sign - $APP

mkdir -p ~/Applications
pkill -x LogiHandoff || true
rm -rf ~/Applications/LogiHandoff.app
cp -R $APP ~/Applications/
echo "Installed ~/Applications/LogiHandoff.app"

if [[ "${1:-}" == "dist" ]]; then
  mkdir -p dist
  rm -f dist/LogiHandoff.zip
  ditto -c -k --keepParent $APP dist/LogiHandoff.zip
  echo "Wrote dist/LogiHandoff.zip"
fi
