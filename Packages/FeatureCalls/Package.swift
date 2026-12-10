// swift-tools-version: 6.2
// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import PackageDescription
let package = Package(name: "FeatureCalls", defaultLocalization: "en", platforms: [.iOS(.v18), .macOS(.v15)], products: [.library(name: "FeatureCalls", targets: ["FeatureCalls"])], dependencies: [.package(path: "../AppData"), .package(path: "../RFDesign"), .package(path: "../RFLocalization"), .package(path: "../Push")], targets: [.target(name: "FeatureCalls", dependencies: ["AppData", "RFDesign", "RFLocalization", "Push"], exclude: ["Resources/Localizable.xcstrings"], resources: [.process("Resources/CompiledLocalizations")]), .testTarget(name: "FeatureCallsTests", dependencies: ["FeatureCalls", "AppData"])], swiftLanguageModes: [.v6])
