// swift-tools-version: 6.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A package of its own, so an app that uses VoiceMemoKit never builds it.
import PackageDescription

let package = Package(
    name: "Measure",
    platforms: [.macOS("26.0")],
    dependencies: [.package(name: "VoiceMemoKit", path: "../..")],
    targets: [
        .executableTarget(name: "measure", dependencies: ["VoiceMemoKit"]),
        .executableTarget(name: "try-engine", dependencies: ["VoiceMemoKit"]),
    ],
    swiftLanguageModes: [.v6]
)
