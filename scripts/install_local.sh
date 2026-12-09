#!/bin/zsh
# Build Farside (Release), sign it ad-hoc and install it to /Applications.
#
# Usage: scripts/install_local.sh [--no-launch]
#
# Why the re-signing step: a Release build enables the Hardened Runtime. With an
# ad-hoc signature that turns on library validation, and macOS then refuses to
# load the embedded SDL2/OpenSSL frameworks ("different Team IDs"), so the app
# crashes at launch. The script signs the frameworks and the app ad-hoc without
# the Hardened Runtime and keeps the app's entitlements.
set -euo pipefail

repo_root="${0:A:h:h}"
app_name="Farside.app"
install_path="/Applications/${app_name}"
bundle_id="com.farazfarid.farside"
launch=1
[[ "${1:-}" == "--no-launch" ]] && launch=0

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/farside-install.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT
derived="${work_dir}/DerivedData"
build_log="${work_dir}/build.log"

echo "==> Building Release (log: ${build_log})"
if ! xcodebuild \
  -project "${repo_root}/Moonlight.xcodeproj" \
  -scheme "Moonlight for macOS" \
  -configuration Release \
  -destination "platform=macOS,arch=$(uname -m)" \
  -derivedDataPath "$derived" \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
  build >"$build_log" 2>&1; then
  grep -E "error:" "$build_log" | head -20 || true
  echo "Build failed. Full log kept at: ${repo_root}/build-install.log" >&2
  cp "$build_log" "${repo_root}/build-install.log"
  exit 1
fi

built_app="${derived}/Build/Products/Release/${app_name}"
[[ -d "$built_app" ]] || { echo "Built app not found: $built_app" >&2; exit 1; }

echo "==> Signing ad-hoc without Hardened Runtime"
entitlements="${work_dir}/entitlements.plist"
codesign -d --entitlements "$entitlements" --xml "$built_app" 2>/dev/null || true
for framework in "$built_app"/Contents/Frameworks/*.framework(N); do
  codesign --force --sign - "$framework" 2>/dev/null
done
helper_dir="$built_app/Contents/Library/LaunchServices"
for helper in "$helper_dir"/*(N.); do
  codesign --force --sign - --preserve-metadata=identifier "$helper" 2>/dev/null
done
if [[ -s "$entitlements" ]]; then
  codesign --force --sign - --entitlements "$entitlements" "$built_app" 2>/dev/null
else
  codesign --force --sign - "$built_app" 2>/dev/null
fi
codesign --verify --deep --strict "$built_app"

if pgrep -x Farside >/dev/null; then
  echo "==> Quitting running Farside"
  osascript -e "tell application id \"${bundle_id}\" to quit" >/dev/null 2>&1 || true
  for _ in {1..20}; do pgrep -x Farside >/dev/null || break; sleep 0.5; done
  if pgrep -x Farside >/dev/null; then
    echo "Farside is still running. Quit it and run the script again." >&2
    exit 1
  fi
fi

echo "==> Installing to ${install_path}"
backup=""
if [[ -d "$install_path" ]]; then
  backup="${work_dir}/${app_name}.previous"
  mv "$install_path" "$backup"
fi
if ! ditto "$built_app" "$install_path"; then
  echo "Copy failed, restoring previous version" >&2
  rm -rf "$install_path"
  [[ -n "$backup" ]] && mv "$backup" "$install_path"
  exit 1
fi

lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
[[ -x "$lsregister" ]] && "$lsregister" -f "$install_path" >/dev/null 2>&1 || true
touch "$install_path"

version="$(defaults read "${install_path}/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo "?")"
build="$(defaults read "${install_path}/Contents/Info.plist" CFBundleVersion 2>/dev/null || echo "?")"
echo "==> Installed Farside ${version} (${build})"

if [[ "$launch" -eq 1 ]]; then
  open "$install_path"
  sleep 4
  if pgrep -x Farside >/dev/null; then
    echo "==> Farside is running"
  else
    echo "Farside did not stay open. Check ~/Library/Logs/DiagnosticReports for a Farside crash report." >&2
    if [[ -n "$backup" ]]; then
      echo "Restoring the previous version." >&2
      rm -rf "$install_path"
      mv "$backup" "$install_path"
    fi
    exit 1
  fi
fi
