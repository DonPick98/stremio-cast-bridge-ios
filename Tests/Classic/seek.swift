import Foundation
var q=PlaybackSeekIntent()
q.submit(now:10)
let first=q.generation
q.submit(now:10.1)
let second=q.generation
q.dispatched(first)
precondition(q.pending && q.delay(for:first,now:10.2)==nil)
precondition(q.delay(for:second,now:10.2)! > 0.19)
precondition(q.delay(for:second,now:10.5)==0)
q.dispatched(second)
precondition(!q.pending)
q.cancel()
precondition(!q.accepts(second))
for (value,duration,local,expected) in [(-30.0,0.0,true,0.0),(30,.nan,false,30),(110,100,true,99),(110,100,false,100),(30,0.5,true,0),(.infinity,50,true,0)] {
    precondition(PlaybackSeekIntent.clamped(value,duration:duration,local:local)==expected)
}

for point in [1439.771,1438.385,1430.012] {
    precondition(PlaybackResume.initial(point,duration:1450.930,liveHandoff:false)==0)
    precondition(PlaybackResume.initial(point,duration:1450.930,liveHandoff:true)==point)
}
for (point,length,expected) in [(1400.0,1450.930,1400.0),(90,100,90),(1470,1500,0),(1469,1500,1469),(450,0,450),(.nan,1500,0),(1510,1500,0)] {
    precondition(PlaybackResume.initial(point,duration:length,liveHandoff:false)==expected)
}

var monitor=PlaybackProgressMonitor()
func sample(_ seconds:Double,_ point:Double,_ fresh:Bool,_ expected:Bool=true)->Bool {
    monitor.observe(position:point,now:Date(timeIntervalSince1970:seconds),expectedToAdvance:expected,fresh:fresh,afterRemoteSeek:true)
}
precondition(!sample(0,611.360,true))
precondition(!sample(7,611.360,false) && monitor.shouldProbe)
precondition(!sample(7.1,611.360,true))
precondition(!sample(12.2,611.360,false) && monitor.shouldProbe)
precondition(sample(12.3,611.360,true))
monitor.reset()
precondition(!sample(0,611.360,true))
precondition(!sample(16,611.360,false))
precondition(!sample(17,611.360,true))
precondition(!sample(20,614.360,true))
precondition(!sample(40,614.360,true,false))
precondition(!sample(41,614.360,true))

for (x,expected) in [(-10.0,0.0),(12,0),(62,0.25),(112,0.5),(212,1),(250,1)] {
    precondition(PlaybackSeekIntent.fraction(x:x,width:224)==expected)
}
precondition(PlaybackSeekIntent.fraction(x:.nan,width:224)==nil)
precondition(PlaybackSeekIntent.fraction(x:10,width:24)==nil)
precondition(PlaybackSeekIntent.fraction(x:112,width:224)! * 5908.792 == 2954.396)

for mask in 0..<128 {
    let retry = CaptionHLSRetry.shouldRetry(failed:mask & 1 != 0,sameSource:mask & 2 != 0,
        embedded:mask & 4 != 0,separate:mask & 8 != 0,overlay:mask & 16 != 0,
        extracting:mask & 32 != 0,available:mask & 64 != 0)
    precondition(retry == (mask == 7))
}

var slots=LiveTextSlots()
precondition(slots.next==nil)
slots.reserve()
for i in 0..<8 {
    let identity=LiveTextSlots.Identity(key:"vlc_2",delay:Double(i),scale:1)
    let id=slots.next!
    slots.commit(identity,id:id)
    precondition(slots.lookup(identity)==82001+i)
    precondition(slots.lookup(.init(key:"vlc_3",delay:Double(i),scale:1))==nil)
}
precondition(slots.next==nil)
precondition(LiveTextSlots().lookup(.init(key:"vlc_2",delay:0,scale:1))==nil)
var retrySlots=LiveTextSlots()
retrySlots.reserve()
let failedTrack=LiveTextSlots.Identity(key:"vlc_2",delay:0,scale:1)
retrySlots.commit(failedTrack,id:82001)
retrySlots.retire(82001)
precondition(retrySlots.next==82002 && retrySlots.lookup(failedTrack)==nil)
retrySlots.commit(failedTrack,id:82002)
precondition(retrySlots.lookup(failedTrack)==82002)

for offset in [0.327,0.381,0.399] {
    var startup=PlaybackProgressMonitor()
    func tick(_ sec:Double,_ fresh:Bool,_ active:Bool=true,_ delta:Double=0)->Bool {
        startup.observe(position:2220+offset+delta,now:Date(timeIntervalSince1970:sec),
                        expectedToAdvance:active,fresh:fresh,localStartupBuffer:true)
    }
    precondition(!tick(0,true))
    precondition(!tick(5,false) && startup.shouldProbe)
    precondition(!tick(5.1,true))
    precondition(!tick(10.2,false) && startup.shouldProbe)
    precondition(tick(10.3,true))
    startup.reset()
    precondition(!tick(0,true) && !tick(11,false) && !tick(11.1,true))
    precondition(!tick(12,true,true,0.5))
    precondition(!tick(25,true,false))
    precondition(!tick(26,true))
}

func precise(_ w:Int=1920,_ h:Int=1080,_ fps:Double=24000.0/1001.0,
             fixed:Bool=true,hevc:Bool=true,at:Double=3.25,text:Bool=true,retry:Bool=false)->Bool {
    OverlaySeekPolicy.eligible(width:w,height:h,fps:fps,fixed:fixed,hevc:hevc,position:at,text:text,normalizedRetry:retry)
}
precondition(precise() && precise(1280,720,24))
precondition(!precise(3840,1604) && !precise(1920,1080,60) && !precise(1919))
precondition(!precise(0) && !precise(1920,1080,.nan) && !precise(fixed:false))
precondition(!precise(hevc:false) && !precise(at:0) && !precise(at:.infinity))
precondition(!precise(text:false) && !precise(retry:true))

func warm(_ menu:Bool=false,_ stable:Bool=true,_ power:Bool=false,_ thermal:Int=0,
          _ battery:Float=0.5,_ charging:Bool=false,_ foreground:Bool=true)->Bool {
    CaptionWarmPolicy.allowed(menu:menu,foreground:foreground,stable:stable,lowPower:power,
                              thermal:thermal,battery:battery,charging:charging)
}
precondition(warm() && warm(true,false) && !warm(false,false))
precondition(!warm(true,true,true) && !warm(true,true,false,2))
precondition(!warm(false,true,false,0,0.2) && warm(false,true,false,0,0.1,true))
precondition(!warm(true,true,false,0,0.8,false,false))
func uhd(_ w:Int,_ h:Int,_ hevc:Bool=true,_ allowed:Bool=true,_ indexed:Bool=true)->Bool {
    CaptionWarmPolicy.preferIndexedCopy(width:w,height:h,hevc:hevc,copyable:allowed,indexed:indexed)
}
precondition(uhd(3840,1604) && uhd(3840,2160) && !uhd(1920,1080))
precondition(!uhd(3840,1604,false) && !uhd(3840,1604,true,false) && !uhd(3840,1604,true,true,false))
precondition(!uhd(4096,2160) && !uhd(0,2160))

for codec in ["BDPG", "spu ", "PGS\0", "dvdsub", "S_VOBSUB", "S_HDMV/PGS", "dvbsub"] {
    precondition(BitmapCaptionCodec.matches(codec))
}
for codec in ["subt","ass","unknown","pgs-extra"] {precondition(!BitmapCaptionCodec.matches(codec))}
precondition(CaptionWarmPolicy.skipIndex(key:"a",miss:"a",elapsed:1))
precondition(!CaptionWarmPolicy.skipIndex(key:"b",miss:"a",elapsed:1))
precondition(!CaptionWarmPolicy.skipIndex(key:"a",miss:"a",elapsed:90))
precondition(CaptionWarmPolicy.reusable(origin:0,sameTrack:true,bytes:1024))
precondition(!CaptionWarmPolicy.reusable(origin:nil,sameTrack:true,bytes:1024))
precondition(!CaptionWarmPolicy.reusable(origin:0,sameTrack:false,bytes:1024))
precondition(!CaptionWarmPolicy.reusable(origin:1,sameTrack:true,bytes:1024))
precondition(!CaptionWarmPolicy.reusable(origin:0,sameTrack:true,bytes:1048577))
let rdBase=URL(string:"https://stream.example.test/t/a/list.m3u8")!
let rdList="#EXTM3U\n#EXTINF:4.0,\nfirst.ts\n#EXTINF:5,\nsecond.ts\n#EXT-X-ENDLIST"
precondition(ClassicStartup.segment(rdList,base:rdBase,position:0)?.lastPathComponent=="first.ts")
precondition(ClassicStartup.segment(rdList,base:rdBase,position:4)?.lastPathComponent=="second.ts")
precondition(ClassicStartup.segment(rdList,base:rdBase,position:10)==nil)
for bad in ["https://other.example.test/a","http://stream.example.test/a","//user@stream.example.test/a"] {
    precondition(ClassicStartup.segment(rdList.replacingOccurrences(of:"first.ts",with:bad),base:rdBase,position:0)==nil)
}
precondition(ClassicStartup.segment("#EXT-X-BYTERANGE:32\n"+rdList,base:rdBase,position:0)==nil)
precondition(ClassicStartup.verdict(status:206,prefix:[0x47]+Array(repeating:0,count:187)+[0x47])=="ts")
precondition(ClassicStartup.verdict(status:200,prefix:Array("1234moof".utf8))=="mp4")
for status in [401,403,416] {
    precondition(ClassicStartup.verdict(status:status,prefix:Array("<html>".utf8))=="inconclusive")
}
for status in [404,410] { precondition(ClassicStartup.verdict(status:status,prefix:[])=="denied") }
precondition(ClassicStartup.verdict(status:416,prefix:[])=="inconclusive")
precondition(ClassicStartup.verdict(status:200,prefix:Array("<HTML>".utf8))=="error_body")
precondition(ClassicStartup.currentError(pending:true,accepted:true,seen:15,session:15,missingInfo:true))
precondition(!ClassicStartup.currentError(pending:true,accepted:true,seen:14,session:15,missingInfo:true))
precondition(!ClassicStartup.currentError(pending:true,accepted:false,seen:15,session:15,missingInfo:true))
precondition(!ClassicStartup.currentError(pending:true,accepted:true,seen:15,session:15,missingInfo:false))
precondition(ClassicStartup.preferCopy(h264:true,copyable:true,width:1920,height:1080))
precondition(!ClassicStartup.preferCopy(h264:true,copyable:false,width:1920,height:1080))
precondition(!ClassicStartup.preferCopy(h264:false,copyable:true,width:3840,height:2160))

var sliderTest=PlaybackSeekIntent()
sliderTest.submit(now:1,settle:0)
let released=sliderTest.generation
precondition(sliderTest.delay(for:released,now:1)==0)
sliderTest.submit(now:2,settle:0.2)
precondition(sliderTest.delay(for:released,now:2)==nil)
precondition(abs((sliderTest.delay(for:sliderTest.generation,now:2) ?? -1)-0.2)<0.001)
