#!/bin/bash
# The service passes a validated plan in a new, private directory.
set -euo pipefail
umask 077
device=$1
work=$2
src="$(cd "$(dirname "$0")" && pwd)"
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
cd "$work"
command -v xcodegen >/dev/null || { echo '请先安装 XcodeGen。'; exit 2; }
team="${SIMULATOR_PANEL_TEAM:-}"
if [[ -z "$team" ]]; then
    # Select only a local wildcard development profile containing this device.
    for profile in "$HOME"/Library/Developer/Xcode/UserData/Provisioning\ Profiles/*.mobileprovision "$HOME"/Library/MobileDevice/Provisioning\ Profiles/*.mobileprovision; do
        [[ -f "$profile" ]] || continue
        security cms -D -i "$profile" > profile.plist 2>/dev/null || continue
        [[ "$(plutil -extract Entitlements.application-identifier raw profile.plist 2>/dev/null)" == *'.*' ]] || continue
        [[ "$(plutil -extract Entitlements.get-task-allow raw profile.plist 2>/dev/null)" == true ]] || continue
        plutil -extract ProvisionedDevices json -o - profile.plist | grep -Fiq "$device" || continue
        team=$(plutil -extract TeamIdentifier.0 raw profile.plist)
        break
    done
    if [[ -f profile.plist ]]; then unlink profile.plist; fi
fi
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { echo '未找到匹配真机的开发签名，请配置 Xcode 开发团队和通配描述文件。'; exit 3; }
test_case=PanelCheck/testSelectedApp
if [[ "${3:-}" == mouse ]]; then test_case=PanelMouse/testMouse; fi
cp "$src/Check.swift" "$src/Mouse.m" "$src/project.yml" .
xcodegen generate --quiet
exec /usr/bin/xcrun xcodebuild test -project PanelCheck.xcodeproj -scheme PanelCheck \
    -destination "platform=iOS,id=$device" -destination-timeout 12 -parallel-testing-enabled NO \
    -derivedDataPath "$work/build" -resultBundlePath "$work/result.xcresult" \
    "-only-testing:PanelCheck/$test_case" "DEVELOPMENT_TEAM=$team"
