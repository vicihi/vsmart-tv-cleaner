#!/usr/bin/env bash
# Builds simple-home.apk on Linux Mint or Ubuntu. First install the tools:
#   sudo apt install aapt apksigner zipalign dalvik-exchange libandroid-23-java default-jdk-headless
set -euo pipefail
cd "$(dirname "$0")"
SDK=/usr/lib/android-sdk/platforms/android-23/android.jar
rm -rf build && mkdir -p build/gen build/classes

aapt package -f -m -J build/gen -M AndroidManifest.xml -S res -I "$SDK"
javac -nowarn -Xlint:-options -source 8 -target 8 -encoding UTF-8 -bootclasspath "$SDK" -d build/classes \
  $(find src build/gen -name '*.java')
dalvik-exchange --dex --min-sdk-version=23 --output=build/classes.dex build/classes
aapt package -f -0 arsc -M AndroidManifest.xml -S res -I "$SDK" -F build/raw.apk
(cd build && aapt add raw.apk classes.dex >/dev/null)
zipalign -f 4 build/raw.apk build/aligned.apk

# Your own signing key. Keep it: Android only accepts updates signed with the same key.
[[ -f signing.keystore ]] || keytool -genkeypair -keystore signing.keystore -storepass simplehome \
  -keypass simplehome -alias home -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Simple Home"
apksigner sign --min-sdk-version 23 --ks signing.keystore --ks-pass pass:simplehome \
  --out simple-home.apk build/aligned.apk
apksigner verify --min-sdk-version 23 simple-home.apk
rm -f simple-home.apk.idsig
echo "Built $(pwd)/simple-home.apk ($(stat -c %s simple-home.apk) bytes)"
