import SwiftUI

@main
struct YTAudioApp: App {
    init() {
        if CommandLine.arguments.contains("-ytselftest") {
            DispatchQueue.global().async {
                var err: NSString?
                let r = PythonBridge.downloadURL("not-a-url", outputDir: NSTemporaryDirectory(), progress: { _, _ in }, error: &err)
                print("SELFTEST result=\(r ?? "nil") error=\(err ?? "nil")")
                exit(0)
            }
        }
    }
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
