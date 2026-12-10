// swift-tools-version: 6.2
// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import PackageDescription
let package = Package(name: "FeatureContacts", defaultLocalization: "en", platforms: [.iOS(.v18), .macOS(.v15)], products: [.library(name: "FeatureContacts", targets: ["FeatureContacts"])], dependencies: [.package(path: "../AppData"), .package(path: "../RFDesign"), .package(path: "../RFLocalization"), .package(path: "../FeatureChat")], targets: [.target(name: "FeatureContacts", dependencies: ["AppData", "RFDesign", "RFLocalization", "FeatureChat"], exclude: ["Resources/Localizable.xcstrings"], resources: [.process("Resources/CompiledLocalizations")]), .testTarget(name: "FeatureContactsTests", dependencies: ["FeatureContacts", "AppData"])], swiftLanguageModes: [.v6])
