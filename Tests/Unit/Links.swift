import Foundation
import Testing
@testable import VidKeep

@Test func sharedText() throws {
    let result = try LinkInput.analyze("复制链接：https://example.org/a。\n【https://example.org/a】")
    #expect(result.links.map(\.absoluteString) == ["https://example.org/a"])
    #expect(result.duplicateCount == 1)
}

@Test(arguments: ["，", "、", "；"])
func chineseListSeparators(_ delimiter: String) throws {
    let links = try LinkInput.parse("链接：https://example.org/a?q=1\(delimiter)https://example.org/b")
    #expect(links.map(\.absoluteString) == ["https://example.org/a?q=1", "https://example.org/b"])
}

@Test func preserveQueryAndFragment() throws {
    let url = "https://example.org/a?url=https://example.org/x&v=a%EF%BC%8Cb,c#t=12"
    let links = try LinkInput.parse(url)
    #expect(links.map(\.absoluteString) == [url])
}

@Test(arguments: ["file:///tmp/file", "javascript:https://example.org", "https://a:b@example.org",
                  "http://example.org/%x", "https://example.org:99999", "无链接"])
func rejectInvalidInput(_ value: String) {
    #expect(throws: (any Error).self) { try LinkInput.parse(value) }
}

@Test func enforceBatchLimitAfterDeduplication() throws {
    let list = (0..<500).map { "https://example.org/\($0)" }.joined(separator: "\n")
    let batch = try LinkInput.analyze(list + "\nhttps://example.org/0")
    #expect(batch.links.count == 500)
    #expect(batch.duplicateCount == 1)
    #expect(throws: (any Error).self) { try LinkInput.parse(list + "\nhttps://example.org/500") }
}
