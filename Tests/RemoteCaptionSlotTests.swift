import Foundation

@main struct RemoteCaptionSlotTests {
    @MainActor static func main() async throws {
        let pool=RemoteCaptionSlots()
        let peer="127.0.0.1"
        await pool.open(peer:peer,localIP:peer)
        let initial=pool.urls
        precondition(initial.count==6)
        let session=URLSession(configuration:.ephemeral)
        defer {session.invalidateAndCancel();pool.stop()}
        func fetch(_ url:URL) async throws -> String {
            let (body,response)=try await session.data(from:url)
            precondition((response as? HTTPURLResponse)?.statusCode==200)
            return String(decoding:body,as:UTF8.self)
        }
        let prefetched=initial.keys.sorted().first!
        let empty=try await fetch(initial[prefetched]!)
        precondition(empty.trimmingCharacters(in:.whitespacesAndNewlines)=="WEBVTT")
        var assigned=Set<Int>()
        for index in 0..<5 {
            let key=RemoteCaptionKey(identity:"track-\(index)",delay:0,scale:1)
            let text="WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nline-\(index)\n\n"
            async let first=pool.bind(key,text:text)
            async let second=pool.bind(key,text:text)
            let (a,b)=await (first,second)
            guard let id=a, b==id else{fatalError("Concurrent binds must share one track")}
            precondition(id != prefetched && assigned.insert(id).inserted)
            precondition(pool.id(key,peer:"127.0.0.2")==nil)
            precondition(key.registered(id,urls:pool.urls,loaded:initial)==id)
            precondition(key.registered(id,urls:pool.urls,loaded:[:])==nil)
            let content=try await fetch(initial[id]!)
            precondition(content.contains("line-\(index)"))
            let repeated=await pool.bind(key,text:text)
            precondition(repeated==id)
        }
        let exhausted=await pool.bind(RemoteCaptionKey(identity:"more",delay:1,scale:1),text:"WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nextra\n\n")
        precondition(exhausted==nil && pool.urls==initial)
        pool.stop()
        precondition(pool.urls.isEmpty)
        print("Remote VTT loopback passed: prefetch, immutable IDs, peer isolation, registered URLs, exhaustion and cleanup")
    }
}
