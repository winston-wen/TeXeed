import CoreServices
import Darwin
import Foundation

@MainActor final class ProjectDirectoryObserver {
    enum Change {
        case all
        case paths(Set<String>)
    }

    private let prefix: String
    private let changed: (Change) -> Void
    private var stream: FSEventStreamRef?

    init?(root: String, changed: @escaping (Change) -> Void) {
        guard let resolved = realpath(root, nil) else { return nil }
        let directory = String(cString: resolved)
        free(resolved)
        prefix = directory.hasSuffix("/") ? directory : directory + "/"
        self.changed = changed
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let options = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer
        guard let stream = FSEventStreamCreate(nil, { _, info, count, rawPaths, flags, _ in
            guard let info else { return }
            // The stream calls back on the main dispatch queue.
            MainActor.assumeIsolated {
                let observer = Unmanaged<ProjectDirectoryObserver>.fromOpaque(info).takeUnretainedValue()
                let paths = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue()
                guard let names = paths as NSArray as? [String] else { return }
                observer.receive(names, flags: UnsafeBufferPointer(start: flags, count: count))
            }
        }, &context, [directory] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
           0.04, FSEventStreamCreateFlags(options)) else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private func receive(_ names: [String], flags: UnsafeBufferPointer<FSEventStreamEventFlags>) {
        let rescan = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
        let membership = kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed
        var paths = Set<String>()
        for (name, flag) in zip(names, flags) {
            if flag & FSEventStreamEventFlags(rescan) != 0 {
                changed(.all)
                return
            }
            guard flag & FSEventStreamEventFlags(membership) != 0, name.hasPrefix(prefix) else { continue }
            let relative = String(name.dropFirst(prefix.count))
            let leaf = (relative as NSString).lastPathComponent.lowercased()
            if leaf.hasPrefix(".texeed-"), leaf.hasSuffix(".tmp") { continue }
            paths.insert(relative)
        }
        if !paths.isEmpty { changed(.paths(paths)) }
    }
}
