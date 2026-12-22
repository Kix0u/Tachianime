import AVFoundation
import CryptoKit
import Foundation
import GRDB
import Libmpv
import Nuke
import NukeUI
import SwiftSoup
import SwiftUI
import WebKit
import ZIPFoundation

enum DependencyProbe {
    static func mpvVersion() -> Int32 {
        mpv_client_api_version()
    }

    static func grdbVersion() -> String {
        sqlite3_libversion().map { String(cString: $0) } ?? "unknown"
    }
}
