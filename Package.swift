// swift-tools-version: 6.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import PackageDescription

let package = Package(
    name: "VoiceMemoKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "TranscriptCheck", targets: ["TranscriptCheck"])],
    targets: [
        .target(name: "TranscriptCheck"),
        .testTarget(name: "TranscriptCheckTests", dependencies: ["TranscriptCheck"]),
    ],
    swiftLanguageModes: [.v6]
)
// Recording and transcribing need Apple's AVFoundation and Speech. The text check needs neither, so it also builds and is tested on Linux.
#if os(macOS)
package.products.append(.library(name: "VoiceMemoKit", targets: ["VoiceMemoKit"]))
package.targets += [
    .target(name: "VoiceMemoKit", dependencies: ["TranscriptCheck"]),
    .testTarget(name: "VoiceMemoKitTests", dependencies: ["VoiceMemoKit"]),
]
#endif
