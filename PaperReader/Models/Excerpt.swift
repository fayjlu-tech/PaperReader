import Foundation
import SwiftData

/// A quoted passage the user chose to keep (via the "摘录" selection-menu
/// action), independent of the PDF highlight annotation drawn at the same
/// spot — this is what powers the excerpt-list view and jump-back navigation.
@Model
final class Excerpt {
    var documentFileName: String
    var documentTitle: String
    var pageIndex: Int
    var text: String
    var createdAt: Date

    init(documentFileName: String, documentTitle: String, pageIndex: Int, text: String) {
        self.documentFileName = documentFileName
        self.documentTitle = documentTitle
        self.pageIndex = pageIndex
        self.text = text
        self.createdAt = Date()
    }
}
