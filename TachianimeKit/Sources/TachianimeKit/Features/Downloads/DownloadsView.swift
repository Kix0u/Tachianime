import Foundation
import SwiftUI

/// Compatibility wrapper: the download queue now lives in `DownloadQueueScreen`.
struct DownloadsView: View {
    var body: some View {
        DownloadQueueScreen()
    }
}
