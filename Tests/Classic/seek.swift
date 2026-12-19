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
