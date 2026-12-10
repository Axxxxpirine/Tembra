#!/bin/zsh
# App Store screenshots of the iPhone app in each listing language (raw simulator captures).
# Usage: scripts/appstore-screenshots.sh [lang ...]   (default: every language)
# Output: docs/appstore/raw/<lang>/<name>.png, then scripts/appstore-frames.py adds the captions.
set -euo pipefail
cd "$(dirname "$0")/.."
DEVICE_NAME="iPhone 18 Pro Max"
UDID=$(xcrun simctl list devices available | grep "$DEVICE_NAME (" | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl status_bar "$UDID" override --time "9:41" --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
DERIVED=build-screenshots
xcodebuild -project Tembra.xcodeproj -scheme Tembra -configuration Debug -destination "id=$UDID" \
  -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO build-for-testing -quiet
xcrun simctl install "$UDID" "$(find "$DERIVED/Build/Products/Debug-iphonesimulator" -maxdepth 1 -name 'Tembra.app' | head -1)"
xcrun simctl privacy "$UDID" grant microphone ch.joey.tembra
# Face ID enrolled, so the settings screenshot shows the lock enabled (approved by the loop below).
xcrun simctl spawn "$UDID" notifyutil -s com.apple.BiometricKit.enrollmentChanged 1
xcrun simctl spawn "$UDID" notifyutil -p com.apple.BiometricKit.enrollmentChanged

typeset -A LOCALE SEARCH
LOCALE=(fr fr_CH en en_US de de_DE it it_IT es es_ES pt-BR pt_BR pt-PT pt_PT)
SEARCH=(fr devis en quote de Angebot it preventivo es presupuesto pt-BR orçamento pt-PT orçamento)
LANGS=("$@")
(( ${#LANGS} )) || LANGS=(fr en de it es pt-BR pt-PT)
for lang in $LANGS; do
  echo "== $lang"
  result="$DERIVED/screens-$lang.xcresult"; rm -rf "$result"
  ( while true; do xcrun simctl spawn "$UDID" notifyutil -p com.apple.BiometricKit_Sim.pearl.match >/dev/null 2>&1; sleep 2; done ) &
  approver=$!
  TEST_RUNNER_TEMBRA_SCREENSHOTS=1 TEST_RUNNER_TEMBRA_LANG="$lang" TEST_RUNNER_TEMBRA_LOCALE="${LOCALE[$lang]}" \
  TEST_RUNNER_TEMBRA_SEARCH="${SEARCH[$lang]}" \
    xcodebuild -project Tembra.xcodeproj -scheme Tembra -destination "id=$UDID" -derivedDataPath "$DERIVED" \
    -only-testing:TembraUITests/TembraUITests/testAppStoreScreenshots -resultBundlePath "$result" \
    CODE_SIGNING_ALLOWED=NO test-without-building -quiet
  kill $approver 2>/dev/null || true
  out="docs/appstore/raw/$lang"; tmp="$DERIVED/attachments-$lang"
  rm -rf "$out" "$tmp"; mkdir -p "$out" "$tmp"
  xcrun xcresulttool export attachments --path "$result" --output-path "$tmp" >/dev/null
  python3 - "$tmp" "$out" <<'PY'
import json, shutil, sys, pathlib
tmp, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
for test in json.loads((tmp / "manifest.json").read_text()):
    for a in test["attachments"]:
        name = a["suggestedHumanReadableName"].split("_")[0]
        shutil.copy(tmp / a["exportedFileName"], out / f"{name}.png")
PY
  ls "$out"
done
xcrun simctl status_bar "$UDID" clear
