// Where finished recordings go. The iOS app saves them to Photos; the macOS harness, and the iOS
// app when Photos is not allowed, keep them in a folder (FolderClipSaver).
import Foundation

public protocol ClipSaver: AnyObject {
    /// Runs before a recording starts, on the main queue: ask for any permission now, while the user
    /// is looking, rather than when the clip is done. Call `done` on the main queue.
    func prepare(_ done: @escaping () -> Void)
    /// Keeps the finished clip (a file in the temporary folder, which this may move) and says, in a
    /// short sentence for the user, where it went or why it could not. Call `done` on the main queue.
    func save(_ clip: URL, seconds: Double, done: @escaping (String) -> Void)
}

/// Moves clips into a folder.
public final class FolderClipSaver: ClipSaver {
    public let folder: URL
    /// How the user finds the folder, as in "Saved 0:42 in Files → On My iPhone → tinkerglass".
    public let place: String

    public init(folder: URL, place: String? = nil) {
        self.folder = folder
        self.place = place ?? folder.path
    }

    /// The app's Documents folder (on iOS, what the Files app shows for the app).
    public static func documents(place: String) -> FolderClipSaver {
        FolderClipSaver(folder: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0], place: place)
    }

    public func prepare(_ done: @escaping () -> Void) { done() }

    public func save(_ clip: URL, seconds: Double, done: @escaping (String) -> Void) {
        let note: String
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // two clips can start in the same second (the picture size changed): "name 2.mp4"
            let base = clip.deletingPathExtension().lastPathComponent, ext = clip.pathExtension
            var target = folder.appendingPathComponent(clip.lastPathComponent)
            var n = 2
            while FileManager.default.fileExists(atPath: target.path) {
                target = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
                n += 1
            }
            try FileManager.default.moveItem(at: clip, to: target)
            note = "Saved \(RecordingClock.text(seconds)) in \(place)"
        } catch {
            note = "Could not save the clip: \(error.localizedDescription)"
        }
        DispatchQueue.main.async { done(note) }
    }
}

public enum RecordingClock {
    /// 42 s → "0:42", 3725 s → "1:02:05".
    public static func text(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Where a new clip is written while it records: a folder of its own in the temporary folder
    /// (so two clips never share a file), named "tinkerglass 2026-12-14 08.15.03.mp4".
    public static func newClipURL(at date: Date = Date()) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("tinkerglass \(f.string(from: date)).mp4")
    }
}
