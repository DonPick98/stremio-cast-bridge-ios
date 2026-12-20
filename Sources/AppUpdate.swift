import Foundation
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

struct AppVersion:Equatable,Comparable {
    let components:[Int]
    init?(_ text:String) {
        let pieces=text.split(separator:".",omittingEmptySubsequences:false)
        guard (2...3).contains(pieces.count),pieces.allSatisfy({!$0.isEmpty && $0.allSatisfy({$0.isASCII && $0.isNumber})}),
              pieces.allSatisfy({Int($0).map{(0..<10_000_000).contains($0)} == true}) else{return nil}
        components=pieces.map{Int($0)!}+Array(repeating:0,count:3-pieces.count)
    }
    static func < (lhs:Self,rhs:Self)->Bool {lhs.components.lexicographicallyPrecedes(rhs.components)}
}
struct AppRelease:Decodable {
    struct Asset:Decodable {
        let name:String
        let browser_download_url:URL
        let size:Int64
        let digest:String?
    }
    let tag_name:String
    let draft:Bool
    let prerelease:Bool
    let body:String?
    let assets:[Asset]
}
struct AppUpdateManifest:Decodable {
    let version:String
    let build:Int
    let minimumIOS:String
    let bundleIdentifier:String
    let asset:String
    let sha256:String
}
enum UpdateStore:String,CaseIterable {
    case automatic, altstore, sidestore
    // rawValue is persisted by older builds. The generic altstore scheme can open PAL.
    var installEndpoint:URL? {
        switch self {
        case .automatic:return nil
        case .altstore:return URL(string:"altstore-classic://install")
        case .sidestore:return URL(string:"sidestore://install")
        }
    }
    var title:String {
        switch self {
        case .automatic:return "Automatico"
        case .altstore:return "AltStore Classic"
        case .sidestore:return "SideStore"
        }
    }
    func resolved(in installed:Set<UpdateStore>)->UpdateStore? {
        if self != .automatic {return installed.contains(self) ? self:nil}
        return [UpdateStore.altstore,.sidestore].first {installed.contains($0)}
    }
}

struct AvailableAppUpdate {
    let version:String
    let build:Int
    let ipa:URL
    let notes:String
    var label:String {version+" ("+String(build)+")"}
    func installURL(for store:UpdateStore)->URL? {
        guard let endpoint=store.installEndpoint,
              var components=URLComponents(url:endpoint,resolvingAgainstBaseURL:false) else{return nil}
        components.queryItems=[URLQueryItem(name:"url",value:ipa.absoluteString)]
        return components.url
    }
}
enum AppUpdateError:Error {case metadata,incompatible,http,limit}
enum AppUpdatePolicy {
    static func automaticEnabled(_ preference:Bool?) -> Bool { preference ?? true }
    static func shouldOffer(_ version:String, deferred:String?, until:Date?, now:Date)->Bool {
        guard deferred==version,let until else{return true}
        return until<=now || until.timeIntervalSince(now)>86400
    }
    static let owner="DonPick98",repository="stremio-cast-bridge-ios"
    static let manifestName="cast-bridge-update.json"
    static func assetURL(_ url:URL,tag:String,name:String)->Bool {
        url.scheme=="https" && url.host=="github.com" && url.user==nil && url.password==nil && url.port==nil && url.query==nil && url.fragment==nil &&
        url.pathComponents==["/",owner,repository,"releases","download",tag,name] && !tag.contains("/") && !name.contains("/")
    }
    static func classicNumber(_ release:AppRelease)->Int? {
        guard release.prerelease,!release.draft,release.tag_name.hasPrefix("classic-"),
              let n=Int(release.tag_name.dropFirst(8)),n>0,n<=Int(Int32.max),
              release.tag_name=="classic-"+String(n) else{return nil}
        return n
    }
    static func latestClassic(_ releases:[AppRelease])->AppRelease? {
        releases.compactMap { row in classicNumber(row).map {($0,row)} }.max { $0.0 < $1.0 }?.1
    }
    static func manifestAsset(_ release:AppRelease,classic:Bool=false)throws->AppRelease.Asset {
        let found=release.assets.filter{$0.name==manifestName}
        guard !release.draft,(classic ? classicNumber(release) != nil : !release.prerelease),found.count==1,let asset=found.first,asset.size>0,asset.size<=65_536,
              assetURL(asset.browser_download_url,tag:release.tag_name,name:asset.name) else{throw AppUpdateError.metadata}
        return asset
    }
    static func candidate(_ release:AppRelease,manifest:AppUpdateManifest,currentVersion:String,currentBuild:Int,systemVersion:String,bundleIdentifier:String,classic:Bool=false)throws->AvailableAppUpdate? {
        _ = try manifestAsset(release,classic:classic)
        guard let version=AppVersion(manifest.version),let current=AppVersion(currentVersion),let minimum=AppVersion(manifest.minimumIOS),let system=AppVersion(systemVersion),
              (1...Int(Int32.max)).contains(manifest.build),manifest.bundleIdentifier==bundleIdentifier,
              release.tag_name == (classic ? "classic-"+String(manifest.build) : "v"+manifest.version),
              !classic || manifest.asset=="CastBridge-"+String(manifest.build)+"-unsigned.ipa",
              manifest.asset.hasSuffix(".ipa"),!manifest.asset.contains("/"),!manifest.asset.contains("\\"),
              manifest.sha256.range(of:"^[a-fA-F0-9]{64}$",options:.regularExpression) != nil else{throw AppUpdateError.metadata}
        if classic && manifest.build<=currentBuild {return nil}
        guard version>current || (version==current && manifest.build>currentBuild) else{return nil}
        guard system>=minimum else{throw AppUpdateError.incompatible}
        let found=release.assets.filter{$0.name==manifest.asset}
        guard found.count==1,let ipa=found.first,ipa.size>1_048_576,ipa.size<=524_288_000,
              ipa.digest?.lowercased()=="sha256:"+manifest.sha256.lowercased(),
              assetURL(ipa.browser_download_url,tag:release.tag_name,name:ipa.name) else{throw AppUpdateError.metadata}
        return AvailableAppUpdate(version:manifest.version,build:manifest.build,ipa:ipa.browser_download_url,notes:String((release.body ?? "").prefix(12_000)))
    }
}

#if canImport(UIKit)
@MainActor final class AppUpdater:ObservableObject {
    static let shared=AppUpdater()
    let classic=Bundle.main.object(forInfoDictionaryKey:"CastBridgeUpdateChannel") as? String == "classic"
    @Published var preference=UpdateStore(rawValue:UserDefaults.standard.string(forKey:"cast.updates.store") ?? "") ?? .automatic {
        didSet { UserDefaults.standard.set(preference.rawValue,forKey:"cast.updates.store") }
    }
    @Published private(set) var installed=Set<UpdateStore>()
    var selected:UpdateStore? { preference.resolved(in:installed) }
    var storeHint:String {
        guard let selected else {
            if preference == .altstore || installed.isEmpty {
                return "Per aprire AltStore Classic serve la versione 2.2 o successiva. Puoi anche scaricare l’IPA e importarla in Classic da My Apps → +."
            }
            return "SideStore non disponibile. Scegli un altro store."
        }
        let status=installed.count>1 ? "Entrambi rilevati. Uso \(selected.title)." : "Rilevato \(selected.title)."
        return selected == .altstore ? status+" Assicurati che AltServer sia raggiungibile." : status
    }
    func detectStores() {
        let found=Set(UpdateStore.allCases.filter { store in
            guard let url=store.installEndpoint else{return false}
            return UIApplication.shared.canOpenURL(url)
        })
        if found != installed { installed=found }
    }
    @Published private(set) var busy=false
    @Published private(set) var available:AvailableAppUpdate?
    @Published private(set) var message="Controlla le nuove versioni pubblicate."
    private var lastAutomaticCheck=Date.distantPast
    @Published private(set) var automaticOffer:String?
    private var automaticEnabled:Bool {
        AppUpdatePolicy.automaticEnabled(UserDefaults.standard.object(forKey:"cast.updates.automatic") as? Bool)
    }
    func deferUpdate() {
        automaticOffer=nil
        guard let update=available else{return}
        UserDefaults.standard.set(update.label,forKey:"cast.updates.deferred")
        UserDefaults.standard.set(Date().addingTimeInterval(86400),forKey:"cast.updates.until")
    }
    var currentLabel:String {
        let info=Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "—") (\(info["CFBundleVersion"] as? String ?? "—"))"
    }
    func checkIfNeeded() async {
        detectStores()
        guard automaticEnabled else{automaticOffer=nil;return}
        guard !busy,UIApplication.shared.applicationState == .active else{return}
        if Date().timeIntervalSince(lastAutomaticCheck)>=90 {
            await check()
        }
        guard !Task.isCancelled,automaticEnabled,let update=available,
              AppUpdatePolicy.shouldOffer(update.label,deferred:UserDefaults.standard.string(forKey:"cast.updates.deferred"),
                  until:UserDefaults.standard.object(forKey:"cast.updates.until") as? Date,now:Date()) else{return}
        automaticOffer=update.label
    }
    func check() async {
        guard !busy else{return}
        automaticOffer=nil;busy=true;message="Controllo le versioni disponibili…"
        defer{busy=false}
        do {
            let endpoint=classic ? "releases?per_page=20" : "releases/latest"
            let url=URL(string:"https://api.github.com/repos/\(AppUpdatePolicy.owner)/\(AppUpdatePolicy.repository)/\(endpoint)")!
            let (data,status)=try await fetch(url,limit:524_288)
            if status==404 {available=nil;message="Nessuna versione pubblica disponibile. Le build di sviluppo si installano ancora manualmente.";return}
            guard status==200 else{throw AppUpdateError.http}
            let release:AppRelease
            if classic {
                let releases=try JSONDecoder().decode([AppRelease].self,from:data)
                guard let latest=AppUpdatePolicy.latestClassic(releases) else {
                    available=nil;message="Nessuna build Classic pubblicata.";return
                }
                release=latest
            } else {
                release=try JSONDecoder().decode(AppRelease.self,from:data)
            }
            let asset=try AppUpdatePolicy.manifestAsset(release,classic:classic)
            let (manifestData,manifestStatus)=try await fetch(asset.browser_download_url,limit:65_536)
            guard manifestStatus==200 else{throw AppUpdateError.http}
            let manifest=try JSONDecoder().decode(AppUpdateManifest.self,from:manifestData)
            let info=Bundle.main.infoDictionary ?? [:]
            guard let version=info["CFBundleShortVersionString"] as? String,let rawBuild=info["CFBundleVersion"] as? String,let build=Int(rawBuild),
                  let canonical=info["CastBridgeCanonicalBundleID"] as? String else{throw AppUpdateError.metadata}
            available=try AppUpdatePolicy.candidate(release,manifest:manifest,currentVersion:version,currentBuild:build,systemVersion:UIDevice.current.systemVersion,bundleIdentifier:canonical,classic:classic)
            lastAutomaticCheck=Date()

            message=available==nil ? "Hai già questa versione o una build più recente.":"È disponibile una nuova versione."
        } catch is CancellationError {message="Controllo interrotto."}
        catch AppUpdateError.incompatible {available=nil;message="La nuova versione richiede un aggiornamento di iOS."}
        catch AppUpdateError.metadata {available=nil;message="La release non contiene un aggiornamento compatibile e completo. L’installazione non è disponibile."}
        catch {available=nil;message="Non riesco a controllare gli aggiornamenti. Riprova più tardi."}
    }
    private func fetch(_ url:URL,limit:Int) async throws ->(Data,Int) {
        let config=URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest=10;config.timeoutIntervalForResource=20
        config.httpCookieStorage=nil;config.urlCredentialStorage=nil;config.urlCache=nil
        let session=URLSession(configuration:config);defer{session.invalidateAndCancel()}
        var request=URLRequest(url:url);request.setValue("CastBridge",forHTTPHeaderField:"User-Agent")
        let (bytes,response)=try await session.bytes(for:request)
        guard let http=response as? HTTPURLResponse,http.url?.scheme=="https" else{throw AppUpdateError.http}
        guard http.statusCode==200 else{return (Data(),http.statusCode)}
        if http.expectedContentLength>Int64(limit){throw AppUpdateError.limit}
        var data=Data()
        for try await byte in bytes{try Task.checkCancellation();guard data.count<limit else{throw AppUpdateError.limit};data.append(byte)}
        return (data,http.statusCode)
    }
    func install() {
        guard !busy,UIApplication.shared.applicationState == .active else{return}
        let expected=selected
        detectStores()
        guard let store=selected,store==expected,let url=available?.installURL(for:store) else{
            message=storeHint
            return
        }
        let offer=available?.label
        automaticOffer=nil
        UIApplication.shared.open(url,options:[:]){[weak self] success in
            Task { @MainActor in
                if success,self?.available?.label==offer {self?.deferUpdate()}
                self?.message=success ? "Continua in \(store.title) per firmare e installare l’aggiornamento.":"Impossibile aprire \(store.title). Seleziona un altro store oppure scarica l’IPA." }
        }
    }
}
#endif
