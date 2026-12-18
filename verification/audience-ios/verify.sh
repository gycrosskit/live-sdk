#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
output=build/audience-ios
mkdir -p "$output"
swiftc -emit-module -emit-library -module-name UIKit verification/picture-in-picture/MocksUIKit.swift -o "$output/libUIKit.dylib" -emit-module-path "$output/UIKit.swiftmodule"
swiftc -emit-module -emit-library -module-name ImSDK_Plus verification/audience-ios/MocksIm.swift -o "$output/libImSDK_Plus.dylib" -emit-module-path "$output/ImSDK_Plus.swiftmodule"
swiftc -I "$output" -L "$output" -lUIKit -emit-module -emit-library -module-name AtomicXCore verification/audience-ios/MocksAtomicX.swift -o "$output/libAtomicXCore.dylib" -emit-module-path "$output/AtomicXCore.swiftmodule"
swiftc -I "$output" -L "$output" -lUIKit -emit-module -emit-library -module-name TXLiteAVSDK_Professional verification/audience-ios/MocksTRTC.swift -o "$output/libTXLiteAVSDK_Professional.dylib" -emit-module-path "$output/TXLiteAVSDK_Professional.swiftmodule"
swiftc -I "$output" -L "$output" -lUIKit -lAtomicXCore -lImSDK_Plus -lTXLiteAVSDK_Professional -Xlinker -rpath -Xlinker "$(pwd)/$output" \
  ios/Sources/GycLiveNative/{GycLiveContracts,LiveMainThread,LiveAccountOwnership,GycLiveClient,AtomicXPreviewSession,AtomicXAudienceInteractionSession,LiveAudienceRoomTransition,LiveSharedPlayback,LivePlayerEvents}.swift \
  verification/audience-ios/main.swift -o "$output/contract"
"$output/contract"
