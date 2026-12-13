#!/usr/bin/env python3
"""Instrument the paired lab transport only. No UI event or score is forged.
No URL, device identifier, payload, title or credentials are logged.
"""
import collections, json, statistics, time
from pathlib import Path
def split_lab(lab,source):
    """Use one aggregate monotonic byte budget per profile.
    A delayed scheduler wake cannot make every subsequent read late. Carry at
    most 250 ms of credit; never grant initial credit or an unlimited burst.
    """
    import threading,types
    class Budget:
        def __init__(self,mbps):
            self.rate=mbps*1_000_000/8
            self.lock=threading.Lock();self.deadline=None;self.opened=0
            self.maxLag=0;self.operations=0;self.charge=0
            self.details=[];self.arrivals=[]
        def begin(self):
            if not self.rate:return
            with self.lock:
                if not self.opened:self.deadline=time.monotonic()
                self.opened+=1
        def end(self):
            if not self.rate:return
            with self.lock:
                self.opened-=1
                assert self.opened>=0
        def take(self,n):
            if not self.rate:return time.monotonic()
            with self.lock:
                now=time.monotonic()
                self.deadline=(now if self.deadline is None else max(self.deadline,now-.250))+n/self.rate
                due=self.deadline
                self.operations+=1;self.charge+=n
            while True:
                left=due-time.monotonic()
                if left<=0:break
                time.sleep(left)
            with self.lock:self.maxLag=max(self.maxLag,time.monotonic()-due)
            return due
    src=source.read_text()
    old='chunk=f.read(min(8192,end-start+1))'
    assert src.count(old)==1
    # Less sensitivity to coarse timer scheduling under simulator load.
    src=src.replace(old,'chunk=f.read(min(131072 if mode.startswith("classic") else 32768,end-start+1))')
    offset='t0=time.monotonic();sent=0;first=-1'
    finish='ordinal=-1 if item.suffix'
    assert src.count(offset)==src.count(finish)==1
    src=src.replace(offset,offset+';self.server.buckets[mode].begin()')
    src=src.replace(finish,'self.server.buckets[mode].end()\n            '+finish)
    def alter(before,after):
        nonlocal src
        assert src.count(before)==1, before
        src=src.replace(before,after)
    alter('sent=0;first=-1;self.server.buckets[mode].begin()',
          'sent=0;first=-1;self.server.buckets[mode].begin();parts=[];edge=t0')
    alter("                    chunk=f.read(", """                    read=time.monotonic()
                    parts.append(('other',edge,read))
                    chunk=f.read(""")
    alter('                    self.server.buckets[mode].take(len(chunk));self.wfile.write(chunk);start+=len(chunk)',
          """                    entered=time.monotonic()
                    parts.append(('read',read,entered))
                    due=self.server.buckets[mode].take(len(chunk))
                    resumed=time.monotonic()
                    cut=max(entered,min(due,resumed))
                    parts.extend([('paced',entered,cut),('late',cut,resumed)])
                    writing=time.monotonic()
                    parts.append(('other',resumed,writing))
                    self.wfile.write(chunk)
                    edge=time.monotonic()
                    parts.append(('write',writing,edge))
                    start+=len(chunk)""")
    alter('            self.server.buckets[mode].end()',"""            parts.append(('other',edge,time.monotonic()))
            self.server.buckets[mode].end()""")
    alter('                target=self.server.network[mode]',"""                if len(self.server.buckets[mode].details)<120:self.server.buckets[mode].details.append(parts)
                target=self.server.network[mode]""")
    alter('            self.received[mode].append(row)',"""            if hasattr(self.buckets[mode],'arrivals'):
                self.buckets[mode].arrivals.append((row['kind'],row['at'],time.monotonic()))
            self.received[mode].append(row)""")
    copy=types.ModuleType('paced_loopback')
    exec(compile(src,'paced_loopback.py','exec'),copy.__dict__)
    copy.Bucket=Budget
    return copy


def profile(host,mode):
    # Busy-time decomposition: one sample of elapsed time divided equally
    # among concurrent operations. This is server wall time, not WAN traffic.
    with host.lock:
        net=list(host.network[mode]);q=host.buckets[mode]
        details=list(q.details);arrivals=list(q.arrivals)
    assert len(net)==len(details)
    moments=[];raw=collections.defaultdict(float);tops=collections.defaultdict(float)
    for parts in details:
        for name,a,b in parts:
            if b<=a:continue
            moments.extend([(a,name,1),(b,name,-1)])
            raw[name]+=b-a;tops[name]=max(tops[name],b-a)
    moments.sort()
    share=collections.defaultdict(float)
    previous=None;busy=0;peak=0;active=collections.Counter()
    for stamp,name,d in moments:
        tasks=sum(active.values())
        if tasks:
            peak=max(peak,tasks)
            dt=stamp-previous;busy+=dt
            for key,count in active.items():
                share[key]+=dt*count/tasks
        active[name]+=d
        assert active[name]>=0
        previous=stamp
    assert sum(active.values())==0 and abs(sum(share.values())-busy)<1e-5
    totals=sum(x[3] for x in net)
    def ms(obj):return {k:round(obj.get(k,0)*1000,2) for k in ('paced','late','write','read','other')}
    # Sender and host clocks can have different origins. Compare only
    # *changes* in delivery time, never an absolute one-way latency.
    skew=[end-begin for _,begin,end in arrivals]
    return dict(count=len(net),chunks=q.operations,n=totals,parallel=peak,
       busyMs=round(1000*busy,2),theoryMs=round(totals*1000/q.rate,2) if q.rate else None,
       activeMbps=round(totals*8/1e6/busy,4) if busy else None,
       aggregateMs=ms(raw),busySharesMs=ms(share),longestMs=ms(tops),
       deliverySpanMs=round(1000*(max(skew)-min(skew)),1) if skew else None)
