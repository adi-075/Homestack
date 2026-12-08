import AppKit
import Foundation

/// Finds a Remote Desktop app on this Mac, best first.
enum RDPClient {
    /// FreeRDP's own-window client (Homebrew: `brew install freerdp`). Open source; Homestack can
    /// log it in by itself. The X11 one (xfreerdp) needs XQuartz, so only the SDL one is used.
    static var freerdpPath: String? {
        ["/opt/homebrew/bin/sdl-freerdp3", "/opt/homebrew/bin/sdl-freerdp",
         "/usr/local/bin/sdl-freerdp3", "/usr/local/bin/sdl-freerdp"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Microsoft's Windows App (Mac App Store), or Jump Desktop: they open .rdp files.
    static var rdpFileApp: URL? {
        for id in ["com.microsoft.rdc.macos", "com.p5sys.jump.mac.viewer"] {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
        }
        return nil
    }

    /// A minimal .rdp file: where to connect and as whom. Never the password.
    static func rdpFile(port: Int, user: String) -> String {
        """
        full address:s:127.0.0.1:\(port)
        username:s:\(user)
        dynamic resolution:i:1
        smart sizing:i:1
        screen mode id:i:1
        prompt for credentials on client:i:1
        authentication level:i:0

        """
    }
}
