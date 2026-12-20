import Foundation
@main struct AppUpdateTests {
    static func main() throws {
        let now=Date()
        precondition(AppUpdatePolicy.automaticEnabled(nil))
        precondition(!AppUpdatePolicy.automaticEnabled(false))
        precondition(!AppUpdatePolicy.shouldOffer("1",deferred:"1",until:now.addingTimeInterval(3600),now:now))
        precondition(AppUpdatePolicy.shouldOffer("2",deferred:"1",until:now.addingTimeInterval(3600),now:now))
        precondition(AppUpdatePolicy.shouldOffer("1",deferred:"1",until:now,now:now))
        precondition(AppVersion("1.9")! < AppVersion("1.10.0")!)
        precondition(AppVersion("0.8.1")==AppVersion("0.8.1"))
        precondition(AppVersion("16.1")==AppVersion("16.1.0"))
        for bad in ["v1.2","1","1.2.3.4","-1.2","1..2","1.2-beta","1.2.1e9","1.٢","99999999999999999999.0"] {precondition(AppVersion(bad)==nil)}
        let base="https://github.com/DonPick98/stremio-cast-bridge-ios/releases/download/v0.8.2/"
        let hash=String(repeating:"a",count:64)
        func release(tag:String="v0.8.2",draft:Bool=false,prerelease:Bool=false,url:String?=nil,digest:String?=nil,duplicate:Bool=false)->AppRelease {
            let manifest=AppRelease.Asset(name:AppUpdatePolicy.manifestName,browser_download_url:URL(string:base+AppUpdatePolicy.manifestName)!,size:1024,digest:nil)
            let ipa=AppRelease.Asset(name:"CastBridge.ipa",browser_download_url:URL(string:url ?? base+"CastBridge.ipa")!,size:50_000_000,digest:digest ?? "sha256:"+hash)
            return AppRelease(tag_name:tag,draft:draft,prerelease:prerelease,body:"Release notes",assets:[manifest,ipa]+(duplicate ? [ipa]:[]))
        }
        func manifest(bundle:String="app.example.castbridge",sha:String?=nil,build:Int=36,minimum:String="16.1")->AppUpdateManifest {
            AppUpdateManifest(version:"0.8.2",build:build,minimumIOS:minimum,bundleIdentifier:bundle,asset:"CastBridge.ipa",sha256:sha ?? hash)
        }
        func candidate(_ row:AppRelease,_ info:AppUpdateManifest?=nil,version:String="0.8.1",build:Int=35,ios:String="27.2") throws->AvailableAppUpdate? {
            try AppUpdatePolicy.candidate(row,manifest:info ?? manifest(),currentVersion:version,currentBuild:build,systemVersion:ios,bundleIdentifier:"app.example.castbridge")
        }
        let good=try candidate(release())!
        precondition(good.version=="0.8.2" && good.build==36)
        let both:Set<UpdateStore>=[.sidestore,.altstore]
        precondition(UpdateStore.automatic.resolved(in:both) == .altstore)
        precondition(UpdateStore.automatic.resolved(in:[.sidestore]) == .sidestore)
        precondition(UpdateStore.automatic.resolved(in:[.altstore]) == .altstore)
        precondition(UpdateStore.automatic.resolved(in:[]) == nil)
        precondition(UpdateStore.altstore.resolved(in:both) == .altstore)
        precondition(UpdateStore.sidestore.resolved(in:both) == .sidestore)
        precondition(UpdateStore.altstore.resolved(in:[.sidestore]) == nil)
        precondition(UpdateStore.sidestore.resolved(in:[.altstore]) == nil)
        precondition(good.installURL(for:.automatic) == nil)
        let alt=URLComponents(url:good.installURL(for:.altstore)!,resolvingAgainstBaseURL:false)!
        precondition(alt.scheme=="altstore-classic" && alt.host=="install")
        precondition(UpdateStore(rawValue:"altstore") == .altstore)
        precondition(UpdateStore.automatic.installEndpoint == nil)
        let endpoint=UpdateStore.altstore.installEndpoint
        precondition(endpoint?.absoluteString=="altstore-classic://install")
        let genericOnly=Set(UpdateStore.allCases.filter { $0.installEndpoint?.scheme=="altstore" })
        precondition(UpdateStore.automatic.resolved(in:genericOnly)==nil)
        let plist=try Data(contentsOf:URL(fileURLWithPath:"CastRemote/Info.plist"))
        let config=try PropertyListSerialization.propertyList(from:plist,format:nil) as! [String:Any]
        let schemes=Set(config["LSApplicationQueriesSchemes"] as! [String])
        precondition(!schemes.contains("altstore"))
        for store in [UpdateStore.altstore,.sidestore] {
            let probe=store.installEndpoint!
            let target=good.installURL(for:store)!
            precondition(schemes.contains(probe.scheme!) && probe.scheme==target.scheme && probe.host==target.host)
        }
        precondition(alt.queryItems == [URLQueryItem(name:"url",value:base+"CastBridge.ipa")])
        let components=URLComponents(url:good.installURL(for:.sidestore)!,resolvingAgainstBaseURL:false)!
        precondition(components.scheme=="sidestore" && components.host=="install")
        precondition(components.queryItems?.first?.value==base+"CastBridge.ipa")
        let equal=try candidate(release(),version:"0.8.2",build:36)
        let older=try candidate(release(),version:"0.9.0",build:1)
        let newerBuild=try candidate(release(),version:"0.8.2",build:35)
        precondition(equal==nil && older==nil && newerBuild != nil)
        func rejected(_ block:()throws->Void) {
            do{try block();fatalError("Invalid update accepted")}catch AppUpdateError.metadata{}catch AppUpdateError.incompatible{}catch{fatalError("Unexpected update error")}
        }
        for row in [release(draft:true),release(prerelease:true),release(tag:"v0.8.3"),release(duplicate:true),release(digest:"sha256:"+String(repeating:"b",count:64))] {
            rejected{_ = try candidate(row)}
        }
        for info in [manifest(bundle:"other.app"),manifest(sha:"invalid"),manifest(build:0),manifest(minimum:"99.0")] {
            rejected{_ = try candidate(release(),info)}
        }
        for url in ["http://github.com/DonPick98/stremio-cast-bridge-ios/releases/download/v0.8.2/CastBridge.ipa",base+"CastBridge.ipa?token=bad",base+"CastBridge.ipa#x","https://github.com/other/repo/releases/download/v0.8.2/CastBridge.ipa","https://github.com.evil.example/download/CastBridge.ipa",base+"Other.ipa"] {
            rejected{_ = try candidate(release(url:url))}
        }
        func trial(_ n:Int, draft:Bool=false)->AppRelease {
            let tag="classic-"+String(n)
            let prefix="https://github.com/DonPick98/stremio-cast-bridge-ios/releases/download/"+tag+"/"
            let name="CastBridge-"+String(n)+"-unsigned.ipa"
            return AppRelease(tag_name:tag,draft:draft,prerelease:true,body:nil,assets:[
                .init(name:AppUpdatePolicy.manifestName,browser_download_url:URL(string:prefix+AppUpdatePolicy.manifestName)!,size:300,digest:nil),
                .init(name:name,browser_download_url:URL(string:prefix+name)!,size:70_000_000,digest:"sha256:"+hash)])
        }
        let rows=[release(),trial(122),trial(123,draft:true),trial(99),release(tag:"classic-999")]
        precondition(AppUpdatePolicy.latestClassic(rows)?.tag_name=="classic-122")
        let info122=AppUpdateManifest(version:"0.8.26",build:122,minimumIOS:"16.1",bundleIdentifier:"app.example.castbridge",asset:"CastBridge-122-unsigned.ipa",sha256:hash)
        func checkTrial(_ row:AppRelease,_ n:Int) throws->AvailableAppUpdate? {
            try AppUpdatePolicy.candidate(row,manifest:info122,currentVersion:"0.8.26",currentBuild:n,systemVersion:"17.0",bundleIdentifier:"app.example.castbridge",classic:true)
        }
        let offer122=try checkTrial(trial(122),121)
        let same122=try checkTrial(trial(122),122)
        precondition(same122==nil && offer122?.label=="0.8.26 (122)")
        precondition(offer122?.installURL(for:.sidestore)?.scheme=="sidestore")
        precondition(AppUpdatePolicy.shouldOffer("0.8.26 (123)",deferred:offer122?.label,until:now.addingTimeInterval(3600),now:now))
        rejected{_ = try checkTrial(trial(123),121)}
        rejected{_ = try checkTrial(release(),121)}
        rejected{_ = try candidate(trial(122),info122)}
        let encoded=Data(#"{"version":"0.8.2","build":36,"minimumIOS":"16.1","bundleIdentifier":"app.example.castbridge","asset":"CastBridge.ipa","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}"#.utf8)
        let decoded=try JSONDecoder().decode(AppUpdateManifest.self,from:encoded)
        precondition(decoded.build==36)
        print("App updates passed: numeric version/build order, OS compatibility, exact release/asset/bundle, digest coherence, duplicate rejection and store selection, AltStore Classic and SideStore URL round-trip")
    }
}
