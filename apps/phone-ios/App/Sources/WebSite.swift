// Serves the site in the app bundle (Generated/web, put there by tools/embed-web.sh) at
// tinkerglass://app/, so the app works without internet and its site never changes under it.
import UniformTypeIdentifiers
import WebKit

final class WebSite: NSObject, WKURLSchemeHandler {
    static let scheme = "tinkerglass"
    static let start = URL(string: "tinkerglass://app/app/")!

    private let root = Bundle.main.resourceURL!.appendingPathComponent("web", isDirectory: true).standardizedFileURL

    /// The file of a path: itself, a folder's index.html, or the site's fallback page for a page
    /// that is rendered in the browser (a mod's details).
    private func file(_ path: String) -> URL? {
        let f = root.appendingPathComponent(path).standardizedFileURL
        guard f.path == root.path || f.path.hasPrefix(root.path + "/") else { return nil }
        var folder: ObjCBool = false
        if FileManager.default.fileExists(atPath: f.path, isDirectory: &folder) {
            if !folder.boolValue { return f }
            let index = f.appendingPathComponent("index.html")
            if FileManager.default.fileExists(atPath: index.path) { return index }
        }
        return f.pathExtension.isEmpty ? root.appendingPathComponent("fallback.html") : nil
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let url = task.request.url!
        let f = url.host == "app" ? file(url.path) : nil
        let data = f.flatMap { try? Data(contentsOf: $0) }
        let type = f.flatMap { UTType(filenameExtension: $0.pathExtension)?.preferredMIMEType } ?? "application/octet-stream"
        task.didReceive(HTTPURLResponse(url: url, statusCode: data == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": type.hasPrefix("text/") || type.contains("javascript") ? "\(type); charset=utf-8" : type,
            "Content-Length": String(data?.count ?? 0),
            "Cache-Control": "no-cache",
        ])!)
        task.didReceive(data ?? Data())
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
