import Foundation

@main
struct LanguageTests {
    static func main() {
        precondition(RecognitionLanguage.cantonese.argument(for: .qwen17) == "Chinese")
        precondition(RecognitionLanguage.cantonese.argument(for: .funASR) == "中文")
        precondition(RecognitionLanguage.english.argument(for: .funASR) == "英文")
        precondition(RecognitionLanguage.japanese.argument(for: .funASR) == "日文")
        precondition(RecognitionLanguage.automatic.argument(for: .qwen17) == nil)
        precondition(!RecognitionLanguage.supported(by: .funASR).contains(.korean))
        precondition(RecognitionLanguage.supported(by: .qwen17).contains(.korean))
        precondition(ASREngine.qwen17.supportsSubtitles)
        precondition(!ASREngine.funASR.supportsSubtitles)
        let srt = "1\n00:00:00,000 --> 00:00:01,000\n你好世界\n"
        precondition(transcriptionTextForMetrics(srt, format: "srt") == "你好世界")
        let vtt = "WEBVTT\n\n00:00.000 --> 00:01.000\n<c.green>测试字幕</c>\n"
        precondition(transcriptionTextForMetrics(vtt, format: "vtt") == "测试字幕")
        print("LanguageTests: PASS")
    }
}
