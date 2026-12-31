#!/usr/bin/env bash
# The Mac release host's build, package and verification steps, parameterized by release_desktop.py.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
version=$1 build=$2 arch=$3 out=$4
case "$arch" in
  arm64) cpu=arm64 ;;
  x64) cpu=x86_64 ;;
  *) exit 2 ;;
esac
grep -Fxq "version: $version+$build" pubspec.yaml
team=NUHSLZ4RU4
# The local Git setting holds only a profile name. Credentials stay in Keychain.
notary=${NOTARY_PROFILE:-$(git config --local --get readyagent.notaryProfile || true)}
notary=${notary:-ReadyAgentCommunity}
work="$out/.work-$arch"
dmg="$out/ReadyAgent_${version}_macos_$arch.dmg"
mkdir -p "$work"

build_app() {
  local identity profile go_bin app bundle
  identity=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ && /NUHSLZ4RU4/ {print $2;exit}')
  profile=${LOCAL_CODING_BRIDGE_PROVISIONING_PROFILE:-}
  if [[ -z "$profile" ]]; then
    for candidate in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/"*.provisionprofile; do
      if security cms -D -i "$candidate" 2>/dev/null | plutil -extract 'Entitlements.com\.apple\.application-identifier' raw -o - - |
        grep -Fxq "$team.com.lightarrives.readyagent.local-bridge"; then
        profile=$candidate
        break
      fi
    done
  fi
  [[ -n "$identity" && -f "$profile" ]] || { echo 'Missing Developer ID or helper provisioning profile' >&2; exit 1; }
  go_bin="$(cd ../readyagent-local-bridge && go env GOROOT)/bin/go"
  if [[ ! -f ../readyagent-local-bridge/vendor/modules.txt ]]; then
    (cd ../readyagent-local-bridge && "$go_bin" mod vendor)
  fi
  flutter pub get --enforce-lockfile
  flutter build macos --release --config-only --no-pub
  xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration Release \
    -derivedDataPath "$work/dd" -destination 'generic/platform=macOS' -jobs 5 \
    "GO_BIN=$go_bin" "npm_config_cache=$work/npm-cache" npm_config_fetch_retries=2 \
    "ARCHS=$cpu" ONLY_ACTIVE_ARCH=NO CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$identity" \
    "DEVELOPMENT_TEAM=$team" "LOCAL_CODING_BRIDGE_SIGN_IDENTITY=$identity" \
    "LOCAL_CODING_BRIDGE_PROVISIONING_PROFILE=$profile" "LOCAL_CODING_BRIDGE_APP_IDENTIFIER_PREFIX=$team." \
    OTHER_CODE_SIGN_FLAGS=--timestamp build >"$work/build.log" 2>&1 ||
    { echo "Xcode failed. Inspect $work/build.log locally." >&2; exit 1; }
  bundle="$work/dd/Build/Products/Release/ReadyAgent.app"
  codesign --verify --deep --strict "$bundle"
  stage=$(mktemp -d "$work/stage.XXXXXXXX")
  app="$stage/ReadyAgent.app"
  ditto "$bundle" "$app"
  ACTION=install TARGET_BUILD_DIR="$stage" WRAPPER_NAME=ReadyAgent.app EXPANDED_CODE_SIGN_IDENTITY="$identity" \
    DEVELOPMENT_TEAM="$team" bash macos/SparkleSigning/sign_nested_code.sh
  sed 's/$(PRODUCT_BUNDLE_IDENTIFIER)/com.lightarrives.readyagent.community/g' macos/Runner/Release.entitlements > "$work/entitlements.plist"
  while IFS= read -r -d '' part; do
    [[ "$part" == */Sparkle.framework || "$part" == */Sparkle.framework/* ]] && continue
    details=$(codesign -dvvv "$part" 2>&1 || true)
    if [[ "$details" != *"Authority=Developer ID Application:"* || "$details" != *"Timestamp="* || "$details" != *"TeamIdentifier=$team"* ]]; then
      codesign --force --sign "$identity" --timestamp --options runtime "$part"
    fi
  done < <(find "$app/Contents/Frameworks" -depth \( -type d -name '*.framework' -o -type f -name '*.dylib' \) -print0)
  codesign --force --timestamp --options runtime --sign "$identity" --entitlements "$work/entitlements.plist" "$app"
  codesign --verify --strict --deep "$app"
  ln -s /Applications "$stage/Applications"
  hdiutil create -quiet -format ULMO -fs HFS+ -volname ReadyAgent -srcfolder "$stage" "$stage.dmg"
  codesign --force --timestamp --sign "$identity" "$stage.dmg"
  mv "$stage.dmg" "$dmg"
}

notarize() {
  # Do not prompt on a network or authentication failure, or overwrite an existing profile.
  local failure
  if ! failure=$(xcrun notarytool history --keychain-profile "$notary" 2>&1 >/dev/null); then
    if [[ -t 0 && "$failure" == *"No Keychain password item"* ]]; then
      echo '首次使用请在 Apple 公证工具的交互提示中配置本机钥匙串。'
      xcrun notarytool store-credentials "$notary"
    else
      echo 'Check the network and NOTARY_PROFILE in the login Keychain.' >&2
      exit 1
    fi
  fi
  if [[ ! -e "$dmg" ]]; then build_app; fi
  if [[ ! -s "$work/submission" ]]; then
    xcrun notarytool submit "$dmg" --no-s3-acceleration --keychain-profile "$notary" \
      --no-progress --output-format json > "$work/submit.json"
    plutil -extract id raw -o - "$work/submit.json" > "$work/submission"
  fi
  xcrun notarytool wait "$(cat "$work/submission")" --keychain-profile "$notary" \
    --timeout 60m --output-format json > "$work/result.json"
  [[ "$(plutil -extract status raw -o - "$work/result.json")" == Accepted ]] ||
    { echo "Notarization rejected. Inspect $work/result.json." >&2; exit 1; }
  xcrun stapler staple "$dmg"
}

if [[ ! -e "$dmg" ]] || ! xcrun stapler validate "$dmg" >/dev/null 2>&1; then notarize; fi
xcrun stapler validate "$dmg"
spctl -a -vv -t open --context context:primary-signature "$dmg"
mp=$(mktemp -d "$work/check.XXXXXXXX")
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mp" "$dmg"
trap 'hdiutil detach -quiet "$mp"' EXIT
app="$mp/ReadyAgent.app"
plist="$app/Contents/Info.plist"
test -L "$mp/Applications"
test "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "$version"
test "$(plutil -extract CFBundleVersion raw "$plist")" = "$build"
test "$(plutil -extract CFBundleIdentifier raw "$plist")" = com.lightarrives.readyagent.community
test "$(plutil -extract SUPublicEDKey raw "$plist")" = "$(plutil -extract SUPublicEDKey raw macos/Runner/Info.plist)"
codesign -dv "$app" 2>&1 | grep -Fxq "TeamIdentifier=$team"
helper=$(find "$app/Contents" -type f -name readyagent-local-bridge -print -quit)
for exe in "$app/Contents/MacOS/ReadyAgent" "$helper" "$app/Contents/Resources/local-agent/$arch/node/bin/node" "$app/Contents/Frameworks/App.framework/App"; do
  test "$(lipo -archs "$exe")" = "$cpu"
  codesign --verify --strict "$exe"
done
codesign --verify --strict --deep "$app"
spctl -a -vv -t execute "$app"
hdiutil detach -quiet "$mp"
trap - EXIT
node scripts/community_update_feed.mjs "$dmg"
echo "Verified $arch"
