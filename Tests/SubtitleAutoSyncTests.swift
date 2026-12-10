import Foundation

@main struct SubtitleAutoSyncTests {
    static func main() throws {
        func fixtures(_ transform:(Double,Int)->Double = { t,_ in t },
                      _ words:(Int)->String = { "Cerca questa frase nel romanzo numero \($0)" }) -> [SubtitleCue] {
            (0..<60).map { index in
                let t = transform(Double(10 + index * 9 + index % 4), index)
                return SubtitleCue(id:index,start:t,end:t + 1.8,text:words(index))
            }
        }
        let reference = fixtures()
        func assertDelay(_ candidate:[SubtitleCue], _ seconds:Double?) {
            precondition(SubtitleAutoSync.match(reference:reference,candidate:candidate)?.delay == seconds)
        }
        assertDelay(reference, 0)
        assertDelay(fixtures { t,i in t+2.4+Double(i%3-1)*0.07 }, -2.4)
        assertDelay(fixtures { t,_ in t-1.6 }, 1.6)
        assertDelay(fixtures { t,_ in t*1.042 }, nil)
        assertDelay(fixtures { t,i in t+(i<30 ? 0 : 5) }, nil)
        assertDelay(fixtures { t,_ in t+31 }, nil)
        assertDelay(fixtures({t,_ in t}, {_ in "Tutti ripetono sempre la stessa frase"}), nil)
        assertDelay(fixtures({t,_ in t}, {"Non è questa la versione numero \($0)"}), nil)
        assertDelay(Array(reference.prefix(9)), nil)
        assertDelay(Array(reference.enumerated().filter { $0.offset.isMultiple(of:4) }.map(\.element)), nil)
        assertDelay(fixtures({t,_ in t}, {"CERCA QUESTA FRASE nel romanzo numero \($0)!"}), 0)
        precondition(!SubtitleAutoSync.usableLabel("Italiano · Forced"))
        precondition(SubtitleAutoSync.usableLabel("Italiano · SDH"))
        let complete = SubtitleAutoSync.match(reference:reference,candidate:reference)!
        let lesser = SubtitleAutoSync.match(reference:reference,candidate:Array(reference.prefix(50)))!
        precondition(complete.outranks(lesser) && !lesser.outranks(complete))
        func automatic(_ candidate:[SubtitleCue]) -> Double? {
            SubtitleAutoSync.automaticDelay(SubtitleAutoSync.match(reference:reference,candidate:candidate))
        }
        precondition(automatic(reference) == nil)
        precondition(automatic(fixtures { t,_ in t+0.3 }) == nil)
        precondition(automatic(fixtures { t,_ in t+2 }) == -2)
        precondition(automatic(fixtures { t,_ in t-1.6 }) == 1.6)
        precondition(automatic(fixtures { t,i in t+2+Double(i%3-1)*0.25 }) == nil)
        precondition(automatic(fixtures { t,i in t+(i<30 ? 0 : 5) }) == nil)
        precondition(automatic(Array(fixtures { t,_ in t+2 }.prefix(32))) == nil)
        let encoded = "WEBVTT\n\n" + reference.map {
            func stamp(_ t:Double)->String {
                let ms = Int((t * 1000).rounded())
                return String(format:"%02d:%02d:%02d.%03d",ms/3_600_000,ms/60_000%60,ms/1_000%60,ms%1_000)
            }
            return "\(stamp($0.start + 2.4)) --> \(stamp($0.end + 2.4))\n<i>\($0.text)</i>\n\n"
        }.joined()
        let parsed = try WebVTTTimeline.phrases(encoded)
        assertDelay(parsed,-2.4)
        let corrected = try WebVTTTimeline.segmentCues(encoded,delay:-2.4)
        precondition(abs(corrected[0].start-reference[0].start) < 0.001)
        print("Subtitle Auto Sync timing, weak reference, ranking and WebVTT cases passed")
    }
}
