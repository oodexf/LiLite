#!/usr/bin/env bash
# Native macOS build: Xcode project LiLite.xcodeproj around the PiliNative SwiftPM package.
#   ./build.sh --sim               Debug for the iOS Simulator, install + launch (PILI_SIM=<udid|name>, default: booted)
#   ./build.sh --prepare           build MediaKit libraries (device + simulator) and stage Firebase, then use Xcode
#   ./build.sh                     Debug, device, unsigned      -> dist/PiliNative.ipa
#   ./build.sh --release           Release, device, unsigned    -> dist/PiliNative-release-unsigned.ipa
#   ./build.sh --release-personal  Release, device, unsigned, personal-team discovery
#   ./build.sh --sign | --sign-personal | --sign-dev   Release, Xcode automatic signing (PILI_TEAM)
set -euo pipefail
root=$(cd "$(dirname "$0")" && pwd)
mode=${1:-}
case "$mode" in
    ""|--sim|--prepare|--release|--release-personal|--sign|--sign-personal|--sign-dev) ;;
    *) echo "Usage: build.sh [--sim | --prepare | --release | --release-personal | --sign | --sign-personal | --sign-dev]" >&2; exit 2 ;;
esac
[[ $(uname -s) == Darwin ]] || { echo "LiLite builds natively on macOS with Xcode." >&2; exit 1; }
export PATH="$HOME/.local/bin:$PATH"   # meson / ninja / pkg-config for the MediaKit libraries
mkdir -p "$root/build" "$root/dist"
# One build at a time: staging, DerivedData and dist/ are shared.
exec 9>"$root/build/.pili-build.lock"
/usr/bin/python3 -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX)'

# --- MediaKit C libraries -> MediaKit/Vendor/PiliMediaVendor.xcframework + Vendor/include.
# The device slice is always built (cached after the first run), so every build links a
# complete xcframework; --sim and --prepare add the simulator slice.
case "$mode" in
  --sim|--prepare) media_modes=(ios iossim) ;;
  *) media_modes=(ios) ;;
esac
vendor="$root/MediaKit/Vendor"
build_vendor() {
  rm -rf "$vendor/lib"   # pre-xcframework layout
  mkdir -p "$vendor/include"
  for media in "${media_modes[@]}"; do
    sdkname=iphoneos; [[ $media == iossim ]] && sdkname=iphonesimulator
    ffmpeg_prefix=$(bash "$root/MediaKit/build-ffmpeg.sh" "$media")
    caption_prefix=$(/usr/bin/python3 "$root/MediaKit/build-subtitles.py" "$media")
    mpv_prefix=$(/usr/bin/python3 "$root/MediaKit/build-mpv.py" "$media")
    slice="$vendor/$sdkname"
    rm -rf "$slice"; mkdir -p "$slice"
    libs=()
    for prefix in "$ffmpeg_prefix" "$caption_prefix" "$mpv_prefix"; do
      # Same recipe, same arch: the headers are identical for both slices.
      rsync -a "$prefix/include/" "$vendor/include/"
      libs+=("$prefix"/lib/*.a)
    done
    libtool -static -no_warning_for_no_symbols -o "$slice/libPiliMediaVendor.a" "${libs[@]}"
    if [[ $media == ios ]]; then
      # LGPL relinking material shipped next to device releases.
      mkdir -p "$root/dist/MPV/include"
      cp "$mpv_prefix/lib/libmpv.a" "$mpv_prefix/lib/libplacebo.a" "$mpv_prefix/build-receipt.json" "$root/dist/MPV/"
      rsync -a "$mpv_prefix/include/mpv/" "$root/dist/MPV/include/mpv/"
    fi
  done
  slices=()
  for sdkname in iphoneos iphonesimulator; do
    if [[ -f "$vendor/$sdkname/libPiliMediaVendor.a" ]]; then slices+=(-library "$vendor/$sdkname/libPiliMediaVendor.a"); fi
  done
  rm -rf "$vendor/PiliMediaVendor.xcframework"
  xcodebuild -create-xcframework "${slices[@]}" -output "$vendor/PiliMediaVendor.xcframework" >/dev/null
}

# Keep SwiftPM's relative binaryTarget local. Cache complete, immutable snapshots
# including the matching LGPL relinking material, never a writable symlink.
if [[ -z ${PILI_VENDOR_DIR:-} || -n ${PILI_SUBTITLE_RELINK_PREFIX:-} || -n ${PILI_IOS_SDK:-} ]]; then
  build_vendor
else
  key=$(
    cd "$root"
    { xcodebuild -version; shasum -a 256 build.sh MediaKit/build-* MediaKit/patches/*.patch; } |
      shasum -a 256 | cut -d' ' -f1
  )
  mkdir -p "$PILI_VENDOR_DIR"
  cache="$PILI_VENDOR_DIR/$key"
  exec 8>"$PILI_VENDOR_DIR/.vendor.lock"
  /usr/bin/python3 -c 'import fcntl; fcntl.flock(8, fcntl.LOCK_EX)'
  if [[ ! -f "$cache/ready" ]]; then
    media_modes=(ios iossim)
    vendor="$cache/Vendor"
    build_vendor
    mkdir -p "$cache/MPV"
    rsync -a "$root/dist/MPV/" "$cache/MPV/"
    touch "$cache/ready"
  else
    echo "Using cached MediaKit libraries: $cache"
  fi
  mkdir -p "$root/MediaKit/Vendor" "$root/dist/MPV"
  rsync -a --delete "$cache/Vendor/" "$root/MediaKit/Vendor/"
  rsync -a "$cache/MPV/" "$root/dist/MPV/"
  exec 8>&-
fi

# --- Firebase static frameworks (device + simulator slices) and resources -> FirebaseSDK/.
if [[ $mode == --sign-dev && -z ${PILI_BUNDLE_ID:-} ]]; then
  PILI_BUNDLE_ID="XTL-${PILI_TEAM:?Set PILI_TEAM to your Apple team ID}.com.oodexf.LiLite"
fi
export PILI_BUNDLE_ID="${PILI_BUNDLE_ID:-com.oodexf.LiLite}"
firebase=$(/usr/bin/python3 "$root/Tools/firebase_sdk.py" "$root")
if [[ $mode == --prepare ]]; then
  echo "Prepared. Open LiLite.xcodeproj in Xcode, or run ./build.sh --sim."
  exit 0
fi

derived="$root/build/DerivedData"
xcode=(xcodebuild -project "$root/LiLite.xcodeproj" -scheme LiLite PILI_BUNDLE_ID="$PILI_BUNDLE_ID" -derivedDataPath "$derived"
  -skipPackagePluginValidation -skipMacroValidation)

# --- Simulator: Debug build, install into the simulator and launch.
if [[ $mode == --sim ]]; then
  "${xcode[@]}" -configuration Debug -destination 'generic/platform=iOS Simulator' build
  app="$derived/Build/Products/Debug-iphonesimulator/PiliNative.app"
  sim=${PILI_SIM:-booted}
  if [[ $sim == booted ]] && ! xcrun simctl list devices booted | grep -q Booted; then
    sim=$(xcrun simctl list devices available | sed -n 's/^ *\(iPhone [^(]*\) (\([0-9A-F-]*\)).*/\2/p' | head -1)
    [[ -n $sim ]] || { echo "No iPhone simulator available; create one in Xcode > Window > Devices and Simulators." >&2; exit 1; }
    xcrun simctl boot "$sim"
    open -a Simulator || echo "Simulator GUI unavailable, continuing with simctl" >&2
  fi
  bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
  xcrun simctl install "$sim" "$app"
  xcrun simctl terminate "$sim" "$bundle" >/dev/null 2>&1 || true
  xcrun simctl launch "$sim" "$bundle"
  echo "Launched $bundle on simulator $sim"
  exit 0
fi

# --- Device builds.
configuration=Release; signed=0; discovery=full; outfile=PiliNative-release-unsigned.ipa
case "$mode" in
  "") configuration=Debug; outfile=PiliNative.ipa ;;
  --release-personal) discovery=personal; outfile=PiliNative-personal-unsigned.ipa ;;
  --sign) signed=1; outfile=PiliNative-signed.ipa ;;
  --sign-personal) signed=1; discovery=personal; outfile=PiliNative-signed.ipa ;;
  --sign-dev) signed=1; discovery=personal; outfile=PiliNative-dev-signed.ipa
    # Development-only device build: -O but parallel and incremental (see Package.swift).
    export PILI_FAST_BUILD=1 ;;
esac
staging="$root/build/staging/$discovery"
rm -rf "$staging"; mkdir -p "$staging/Resources"
cp "$root/Resources/Info.plist" "$root/Resources/PiliPlus.entitlements" "$staging/Resources/"
if [[ $discovery == personal ]]; then
  # Personal teams cannot hold the multicast entitlement: Bonjour + directed DLNA/IP discovery instead.
  /usr/bin/python3 "$root/Tools/personal_profile.py" "$staging"
fi
settings=(INFOPLIST_FILE="$staging/Resources/Info.plist" CODE_SIGN_ENTITLEMENTS="$staging/Resources/PiliPlus.entitlements")
if [[ $signed == 1 ]]; then
  team=${PILI_TEAM:?Set PILI_TEAM to your Apple team ID and sign in to Xcode (Settings > Accounts)}
  settings+=(DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Automatic)
  xcode+=(-allowProvisioningUpdates)
else
  settings+=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=)
fi
xcode+=(-configuration "$configuration" -destination 'generic/platform=iOS')
archive=
if [[ $configuration == Debug ]]; then
  "${xcode[@]}" "${settings[@]}" build
  app="$derived/Build/Products/Debug-iphoneos/PiliNative.app"
else
  # Archive like Xcode's Product > Archive: stripped executable plus a matching dSYM.
  archive="$root/build/LiLite.xcarchive"
  rm -rf "$archive"
  "${xcode[@]}" -archivePath "$archive" "${settings[@]}" archive
  app="$archive/Products/Applications/PiliNative.app"
fi

# --- Package the .app as an IPA and verify it before it reaches dist/.
package="$root/build/package"
rm -rf "$package"; mkdir -p "$package/Payload"
ditto "$app" "$package/Payload/PiliNative.app"
(cd "$package" && zip -qry PiliNative.ipa Payload)
inspect=(/usr/bin/python3 "$root/Tools/inspect_ipa.py" --discovery "$discovery")
if [[ -f "$firebase/GoogleService-Info.plist" ]]; then inspect+=(--firebase-plist "$firebase/GoogleService-Info.plist"); fi
if [[ $signed == 1 ]]; then inspect+=(--signed); fi
"${inspect[@]}" "$package/PiliNative.ipa"
cp "$package/PiliNative.ipa" "$root/dist/$outfile"
if [[ -n $archive && -d "$archive/dSYMs/PiliNative.app.dSYM" ]]; then
  # Upload to Firebase Crashlytics (dSYM page) for symbolicated crash reports.
  rm -f "$root/dist/${outfile%.ipa}.dSYM.zip"
  ditto -c -k --keepParent "$archive/dSYMs/PiliNative.app.dSYM" "$root/dist/${outfile%.ipa}.dSYM.zip"
fi
echo "Built dist/$outfile"
