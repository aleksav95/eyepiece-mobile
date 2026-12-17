// Saves finished recordings to Photos (add-only access, asked when the first recording starts).
// Without that access, or if Photos refuses a clip, it goes to the app's Documents folder, which
// the Files app shows under On My iPhone → tinkerglass.
import Photos
import TinkerglassViewer
import UIKit

final class PhotosClipSaver: ClipSaver {
    private let fallback = FolderClipSaver.documents(place: "Files → On My iPhone → tinkerglass")

    private var allowed: Bool {
        let s = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        return s == .authorized || s == .limited
    }

    func prepare(_ done: @escaping () -> Void) {
        guard PHPhotoLibrary.authorizationStatus(for: .addOnly) == .notDetermined else { done(); return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in DispatchQueue.main.async(execute: done) }
    }

    func save(_ clip: URL, seconds: Double, done: @escaping (String) -> Void) {
        // the app may be on its way to the background (the session ends there): finish the save first
        let task = UIApplication.shared.beginBackgroundTask(withName: "tinkerglass.save-clip")
        let finish = { (text: String) in
            DispatchQueue.main.async {
                done(text)
                UIApplication.shared.endBackgroundTask(task)
            }
        }
        guard allowed else {
            fallback.save(clip, seconds: seconds) { finish("Photos access is off. \($0)") }
            return
        }
        PHPhotoLibrary.shared().performChanges({
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = true
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: clip, options: options)
        }) { [fallback] ok, error in
            if ok {
                finish("Saved \(RecordingClock.text(seconds)) to Photos")
            } else {
                let why = error?.localizedDescription ?? "unknown error"
                fallback.save(clip, seconds: seconds) { finish("Photos refused the clip (\(why)). \($0)") }
            }
        }
    }
}
