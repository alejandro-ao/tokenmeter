import CoreServices
import Foundation

/// Reports files changed under the given folders, in batches.
public final class Watcher {
    private var stream: FSEventStreamRef?
    private let onChange: @Sendable (Set<String>, _ needsSweep: Bool) -> Void

    public init(directories: [String], onChange: @escaping @Sendable (Set<String>, Bool) -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            let watcher = Unmanaged<Watcher>.fromOpaque(info!).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            // The kernel drops details under load; then only a full sweep is safe.
            let dropped = (0..<count).contains {
                flags[$0] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0
            }
            watcher.onChange(Set(list), dropped)
        }
        stream = FSEventStreamCreate(
            nil, callback, &context, directories as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2,
            UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "tokenmeter.watcher", qos: .utility))
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
