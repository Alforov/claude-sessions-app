import Darwin
import Foundation

/// Calls `onChange` when entries are added to, removed from or renamed in a
/// directory (the hook script writes via rename, so every update counts).
final class DirectoryWatcher {
    let path: String
    private let source: DispatchSourceFileSystemObject
    private(set) var isValid = true

    init?(path: String, queue: DispatchQueue, onChange: @escaping () -> Void) {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        self.path = path
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let events = self.source.data
            if events.contains(.delete) || events.contains(.rename) {
                // The directory itself went away; the owner re-creates the watcher.
                self.isValid = false
            }
            onChange()
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit {
        source.cancel()
    }
}
