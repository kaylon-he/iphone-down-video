import XCTest
@testable import VideoDownloaderIOS

final class LinkExtractorTests: XCTestCase {
    func testDouyinShareTextExtraction() {
        let shareCopy = "4.89 复制打开抖音，看看【测试作者的作品】今天天气真好 https://v.douyin.com/iRNB2abc/ 01/23 @抖音小助手"
        let links = LinkExtractor.extractLinks(from: shareCopy)
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links[0].platform, .douyin)
        XCTAssertEqual(links[0].url.absoluteString, "https://v.douyin.com/iRNB2abc/")
    }

    func testYouTubeAndXMultiLineExtraction() {
        let text = """
        看这个视频：https://youtu.be/dQw4w9WgXcQ?si=abc，超赞！
        还有一条推文 https://x.com/elonmusk/status/1800000000000000001?s=20。
        重复链接 https://youtu.be/dQw4w9WgXcQ?si=abc
        """
        let links = LinkExtractor.extractLinks(from: text)
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(links[0].platform, .youtube)
        XCTAssertEqual(YouTubeParser.extractVideoID(from: links[0].url), "dQw4w9WgXcQ")
        XCTAssertEqual(links[1].platform, .x)
        XCTAssertEqual(XParser.extractTweetID(from: links[1].url), "1800000000000000001")
    }

    func testDouyinAwemeIDExtraction() {
        let url = URL(string: "https://www.iesdouyin.com/share/video/7345678901234567890/?region=CN")!
        XCTAssertEqual(DouyinParser.extractAwemeID(from: url), "7345678901234567890")
    }
}
