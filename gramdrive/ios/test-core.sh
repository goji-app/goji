#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
dir="$PWD/build/compatibility"
mkdir -p "$dir/Sources/GramDrive" "$dir/Tests/GramDriveTests"
cp Sources/CollectionRules.swift Sources/FileParts.swift Sources/Ledger.swift Sources/DriveFormat.swift "$dir/Sources/GramDrive/"
cp Tests/*.swift "$dir/Tests/GramDriveTests/"
cat > "$dir/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "GramDrive", platforms: [.macOS(.v14)],
    targets: [.target(name: "GramDrive"), .testTarget(name: "GramDriveTests", dependencies: ["GramDrive"])])
SWIFT
swift test --package-path "$dir"
