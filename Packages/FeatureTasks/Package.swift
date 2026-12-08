// swift-tools-version: 6.2
// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import PackageDescription
let package = Package(name: "FeatureTasks", defaultLocalization: "en", platforms: [.iOS(.v18), .macOS(.v15)], products: [.library(name: "FeatureTasks", targets: ["FeatureTasks"])], dependencies: [.package(path: "../AppData"), .package(path: "../RFDesign"), .package(path: "../RFLocalization")], targets: [.target(name: "FeatureTasks", dependencies: ["AppData", "RFDesign", "RFLocalization"], exclude: ["Resources/Localizable.xcstrings"], resources: [.process("Resources/CompiledLocalizations")]), .testTarget(name: "FeatureTasksTests", dependencies: ["FeatureTasks", "AppData"])], swiftLanguageModes: [.v6])
