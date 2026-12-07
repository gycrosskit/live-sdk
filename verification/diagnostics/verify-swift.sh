#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
output=build/diagnostics/swift
mkdir -p "$output"
printf '@_exported import Foundation\n' > "$output/Empty.swift"
for module in UIKit AtomicXCore; do
  swiftc -emit-module -module-name "$module" "$output/Empty.swift" -emit-module-path "$output/$module.swiftmodule"
done
swiftc -emit-module -emit-library -module-name ImSDK_Plus verification/diagnostics/MocksIm.swift \
  -o "$output/libImSDK_Plus.dylib" -emit-module-path "$output/ImSDK_Plus.swiftmodule"
swiftc -I "$output" -L "$output" -lImSDK_Plus -Xlinker -rpath -Xlinker "$PWD/$output" \
  ios/Sources/GycLiveNative/GycLiveContracts.swift ios/Sources/GycLiveNative/LiveMainThread.swift \
  ios/Sources/GycLiveNative/GycLiveClient+LiveIm.swift verification/diagnostics/ImHost.swift \
  verification/diagnostics/main.swift -o "$output/checks"
"$output/checks"
