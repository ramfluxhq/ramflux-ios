// swift-tools-version: 6.2
// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import PackageDescription
let package = Package(name: "FeatureChat", defaultLocalization: "en", platforms: [.iOS(.v18), .macOS(.v15)], products: [.library(name: "FeatureChat", targets: ["FeatureChat"])], dependencies: [.package(path: "../AppData"), .package(path: "../RFDesign"), .package(path: "../RFLocalization"), .package(path: "../RFMedia"), .package(path: "../FeatureCards"), .package(name: "RamfluxCoreBridge", path: "../..")], targets: [.target(name: "FeatureChat", dependencies: ["AppData", "RFDesign", "RFLocalization", "RFMedia", "FeatureCards", .product(name: "RamfluxCore", package: "RamfluxCoreBridge")], exclude: ["Resources/Localizable.xcstrings"], resources: [.process("Resources/CompiledLocalizations"), .copy("Resources/Stickers")]), .testTarget(name: "FeatureChatTests", dependencies: ["FeatureChat", "AppData", "RFMedia"])], swiftLanguageModes: [.v6])
