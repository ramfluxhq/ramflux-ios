// swift-tools-version: 6.2
// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import PackageDescription
let package = Package(name: "FeatureAppShell", defaultLocalization: "en", platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "FeatureAppShell", targets: ["FeatureAppShell"])],
    dependencies: [.package(path: "../AppData"), .package(path: "../RFDesign"), .package(path: "../RFLocalization"), .package(name: "RamfluxCoreBridge", path: "../..")], targets: [
        .target(name: "FeatureAppShell", dependencies: ["AppData", "RFDesign", "RFLocalization"], exclude: ["Resources/Localizable.xcstrings"], resources: [.process("Resources/CompiledLocalizations")]),
        .testTarget(name: "FeatureAppShellTests", dependencies: ["FeatureAppShell", "AppData", .product(name: "RamfluxCore", package: "RamfluxCoreBridge")]),
    ], swiftLanguageModes: [.v6])
