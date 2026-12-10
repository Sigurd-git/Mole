#if BURROW_SMOKE_TEST
import AppKit
import WebKit

@MainActor
final class DesktopSmokeTest {
    let fixture: URL
    let uninstallFixture: URL
    var checkStatusMenu: ((URL) -> Bool)?
    private let script: URL
    private let output: URL
    private var started = false

    init?(arguments: [String]) {
        guard arguments.count >= 6, arguments[1] == "--smoke-test" else { return nil }
        fixture = URL(fileURLWithPath: arguments[2], isDirectory: true)
        script = URL(fileURLWithPath: arguments[3])
        output = URL(fileURLWithPath: arguments[4], isDirectory: true)
        uninstallFixture = URL(fileURLWithPath: arguments[5], isDirectory: true)
    }

    func start(in webView: WKWebView) {
        guard !started else { return }
        started = true
        do {
            let source = try String(contentsOf: script, encoding: .utf8)
            let environment = ProcessInfo.processInfo.environment
            let fixtures = [
                "fixture": fixture.path, "uninstallFixture": uninstallFixture.path,
                "selectedFixturePath": environment["BURROW_SMOKE_CLEAN"] ?? "",
                "keptFixturePath": environment["BURROW_SMOKE_KEEP"] ?? "",
                "leftoverFixturePath": environment["BURROW_SMOKE_LEFTOVER"] ?? "",
                "keptLeftoverFixturePath": environment["BURROW_SMOKE_LEFTOVER_KEEP"] ?? ""
            ]
            webView.callAsyncJavaScript(source, arguments: fixtures, in: nil, in: .page) { result in
                switch result {
                case .success(let value):
                    guard let report = value as? String else {
                        self.fail("Smoke script did not return a test report.")
                        return
                    }
                    guard self.checkStatusMenu?(self.output.appendingPathComponent("menu.png")) == true else {
                        self.fail("The menu bar sample, history summary, or popover failed verification.")
                        return
                    }
                    self.captureReport(report, webView: webView)
                case .failure(let error):
                    let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
                    self.fail(message ?? error.localizedDescription)
                }
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    func captureReview(in webView: WKWebView, name: String, reply: @escaping (Any?, String?) -> Void) {
        webView.takeSnapshot(with: WKSnapshotConfiguration()) { image, error in
            guard let tiff = image?.tiffRepresentation,
                  let data = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                reply(nil, error?.localizedDescription ?? "Could not capture review")
                return
            }
            do {
                try data.write(to: self.output.appendingPathComponent(name + ".png"))
                reply(true, nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    private func captureReport(_ report: String, webView: WKWebView) {
        webView.takeSnapshot(with: WKSnapshotConfiguration()) { image, error in
            do {
                if let error { throw error }
                guard let tiff = image?.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiff),
                      let png = bitmap.representation(using: .png, properties: [:]) else {
                    self.fail("Couldn't capture the native WebKit window.")
                    return
                }
                try png.write(to: self.output.appendingPathComponent("overview.png"), options: .atomic)
                try report.write(to: self.output.appendingPathComponent("smoke.json"), atomically: true, encoding: .utf8)
                print(report)
                NSApp.terminate(nil)
            } catch {
                self.fail(error.localizedDescription)
            }
        }
    }

    private func fail(_ message: String) {
        FileHandle.standardError.write(Data(("Burrow smoke test: " + message + "\n").utf8))
        NSApp.terminate(nil)
    }
}
#endif
