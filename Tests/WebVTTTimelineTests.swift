import Foundation
@main struct WebVTTTimelineTests {
    static func main() throws {
        let extracted = Data("WEBVTT\n\n00:00.100 --> 00:00.800\nFirst\n\n00:01.000 --> 00:01.000\nDiscard\n\n00:02.000 --> 00:03.000\nLast\n".utf8)
        let repaired = try SubtitleDocument.extractedWebVTT(extracted)
        precondition(repaired.contains("First") && repaired.contains("Last") && !repaired.contains("Discard"))

        let input = "WEBVTT\n\n1\n00:00:10.000 --> 00:00:12.000\nOld\n\n2\n00:00:58.500 --> 00:01:04.250 align:start\nCiao\nHello\n\n3\n00:02:00.000 --> 00:02:02.000\nLater\n"
        let result = String(data:try WebVTTTimeline.rebased(input,offset:60),encoding:.utf8)!
        precondition(!result.contains("Old") && result.contains("00:00:00.000 --> 00:00:04.250 align:start"))
        precondition(result.contains("Ciao\nHello") && result.contains("00:01:00.000 --> 00:01:02.000"))
        let empty = String(data:try WebVTTTimeline.rebased(input,offset:1000),encoding:.utf8)!
        precondition(empty.hasPrefix("WEBVTT") && !empty.contains("-->"))
        let annotated = "WEBVTT\n\nNOTE esempio --> nota\nCommento\n\n00:00:10.000 --> 00:00:12.000\n<00:00:10.500>Ciao\n"
        let rebased = String(data:try WebVTTTimeline.rebased(annotated,offset:10),encoding:.utf8)!
        precondition(rebased.contains("NOTE esempio --> nota") && rebased.contains("<00:00:00.500>Ciao"))
        let delayed = String(data:try WebVTTTimeline.rebased(input,offset:60,delay:30),encoding:.utf8)!
        precondition(delayed.contains("00:00:28.500 --> 00:00:34.250"))
        let earlier = String(data:try WebVTTTimeline.rebased(input,offset:60,delay:-60),encoding:.utf8)!
        precondition(earlier.contains("00:00:00.000 --> 00:00:02.000") && !earlier.contains("Ciao"))
        let inlineDelayed = String(data:try WebVTTTimeline.rebased(annotated,offset:10,delay:0.5),encoding:.utf8)!
        precondition(inlineDelayed.contains("<00:00:01.000>Ciao"))
        let tenthsDelayed = String(data:try WebVTTTimeline.rebased(annotated,offset:10,delay:0.1),encoding:.utf8)!
        precondition(tenthsDelayed.contains("00:00:00.100 --> 00:00:02.100") && tenthsDelayed.contains("<00:00:00.600>Ciao"))
        let scaled = String(data:try WebVTTTimeline.rebased(annotated,offset:8,delay:0.1,timeScale:24.0/25),encoding:.utf8)!
        precondition(scaled.contains("00:00:01.700 --> 00:00:03.620") && scaled.contains("<00:00:02.180>Ciao"))
        let transcript = "\u{feff}WEBVTT\r\n\r\nNOTE ignore this\r\nmetadata\r\n\r\n4\r\n00:06.200 --> 00:08.000 align:start\r\n<v Actor><i>Caffè &amp; tè</i></v>\r\n&lt;qui&gt;\r\n\r\n00:02.100 --> 00:04.000\r\n<00:02.250>Prima &amp;lt;\r\n"
        let phrases = try WebVTTTimeline.phrases(transcript)
        precondition(phrases.count == 2 && phrases[0].start == 2.1 && phrases[0].end == 4)
        precondition(phrases[0].text == "Prima &lt;" && phrases[1].text == "Caffè & tè\n<qui>")
        precondition(SubtitleCue.searchKey(phrases[1].text).contains(SubtitleCue.searchKey("CAFFE & TE   <qui>")))
        precondition(SubtitleCue.followedID(in:phrases,playbackTime:0,delay:0) == phrases[0].id)
        precondition(SubtitleCue.followedID(in:phrases,playbackTime:5.9,delay:0) == phrases[0].id)
        precondition(SubtitleCue.followedID(in:phrases,playbackTime:6.25,delay:0) == phrases[1].id)
        precondition(SubtitleCue.followedID(in:phrases,playbackTime:6.25,delay:0.1) == phrases[0].id)
        precondition(SubtitleCue.followedID(in:phrases,playbackTime:6.15,delay:-0.1) == phrases[1].id)
        precondition(SubtitleCue.followedID(in:phrases,playbackTime:6.1,delay:0.1,timeScale:24.0/25) == phrases[1].id)
        precondition(SubtitleCue.followedID(in:phrases,playbackTime:300,delay:0) == phrases[1].id)
        precondition(SubtitleCue.followedID(in:[],playbackTime:0,delay:0) == nil)
        let cueStarts:[Double] = [100,130,160,190,220]
        let skewed = cueStarts.enumerated().map { i,time in
            SubtitleCalibration.Mark(cueStart:time,playbackTime:time*1.04-2+(i == 2 ? 0.9 : 0))
        }
        let measured = try SubtitleCalibration.fit(skewed)
        precondition(abs(measured.scale-1.04)<0.000001 && abs(measured.delay - (-2))<0.000001)
        let fixed = try SubtitleCalibration.fit(cueStarts.map { .init(cueStart:$0,playbackTime:$0+1.3) })
        precondition(fixed.scale == 1 && abs(fixed.delay-1.3)<0.000001)
        let close = (0..<5).map { SubtitleCalibration.Mark(cueStart:Double($0),playbackTime:Double($0)+3) }
        do {
            _ = try SubtitleCalibration.fit(close)
            fatalError("Calibration accepted five consecutive seconds")
        } catch SubtitleCalibration.Failure.spacing {}
        let mismatched:[Double] = [105,135,169,207,225]
        let wrong = zip(cueStarts,mismatched).map { SubtitleCalibration.Mark(cueStart:$0,playbackTime:$1) }
        do {
            _ = try SubtitleCalibration.fit(wrong)
            fatalError("Calibration accepted mismatched lines")
        } catch SubtitleCalibration.Failure.inconsistent {}
        let emptyPhrases = try WebVTTTimeline.phrases("WEBVTT\n\n00:02.000 --> 00:03.000\n<i></i>\n\n")
        precondition(emptyPhrases.isEmpty)
        do { _ = try WebVTTTimeline.rebased("bad",offset:1); fatalError("Invalid subtitle accepted") } catch StreamHeaderError.invalid {}
        do { _ = try WebVTTTimeline.rebased("WEBVTT\n\n999999999999999999999999:00:00.000 --> 999999999999999999999999:00:01.000\nBad\n",offset:0); fatalError("Unbounded timestamp accepted") } catch StreamHeaderError.invalid {}
        print("Caption timeline tests passed: seeking, clipped cues, settings and text preservation")
    }
}
