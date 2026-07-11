import XCTest
@testable import PaperReader

final class PDFReflowEngineTests: XCTestCase {

    // MARK: - ReflowBlock Tests

    func testReflowBlockText() {
        let fullWidth = ReflowBlock.fullWidth("Header Text")
        let paragraph = ReflowBlock.paragraph("Body text here")

        XCTAssertEqual(fullWidth.text, "Header Text")
        XCTAssertEqual(paragraph.text, "Body text here")
    }

    func testReflowBlockId() {
        let block1 = ReflowBlock.fullWidth("This is a test block")
        let block2 = ReflowBlock.paragraph("This is a test block")
        let block3 = ReflowBlock.fullWidth("Different content")

        XCTAssertEqual(block1.id, block2.id)
        XCTAssertNotEqual(block1.id, block3.id)
    }

    // MARK: - ChatMessage Tests

    func testChatMessageProperties() {
        let userMessage = ChatMessage(role: .user, content: "Hello")
        let assistantMessage = ChatMessage(role: .assistant, content: "Hi there")

        XCTAssertEqual(userMessage.role, .user)
        XCTAssertEqual(userMessage.content, "Hello")
        XCTAssertEqual(assistantMessage.role, .assistant)
        XCTAssertEqual(assistantMessage.content, "Hi there")
    }

    func testChatMessageIdIsUnique() {
        let msg1 = ChatMessage(role: .user, content: "Test")
        let msg2 = ChatMessage(role: .user, content: "Test")

        XCTAssertNotEqual(msg1.id, msg2.id)
    }

    // MARK: - PaperDocument Tests

    func testPaperDocumentInitialization() {
        let doc = PaperDocument(title: "Test Paper", fileName: "test.pdf", pageCount: 10)

        XCTAssertEqual(doc.title, "Test Paper")
        XCTAssertEqual(doc.fileName, "test.pdf")
        XCTAssertEqual(doc.pageCount, 10)
        XCTAssertEqual(doc.lastReadPage, 0)
        XCTAssertNotNil(doc.importedAt)
    }

    func testPaperDocumentFileURL() {
        let doc = PaperDocument(title: "Test", fileName: "test.pdf", pageCount: 5)
        let expectedURL = PDFLibraryManager.pdfsDirectory.appendingPathComponent("test.pdf")

        XCTAssertEqual(doc.fileURL, expectedURL)
    }
}
