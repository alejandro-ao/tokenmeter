import SwiftUI
import TokenCore

let arguments = CommandLine.arguments
/// `--db <path>` runs against another database, for development.
let databaseURL = arguments.firstIndex(of: "--db").flatMap { arguments.indices.contains($0 + 1) ? URL(filePath: arguments[$0 + 1]) : nil }
    ?? Store.defaultURL

if let i = arguments.firstIndex(of: "--snapshot"), arguments.indices.contains(i + 1) {
    MainActor.assumeIsolated { Snapshot.run(into: URL(filePath: arguments[i + 1])) }
} else {
    TokenmeterApp.main()
}
