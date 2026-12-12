"""Identical, route-independent gates for the two pinned simulator builds.
Same transport fixture, thresholds, failure injection, selectors and scoring.
A CVPixelBuffer is not a displayed frame. A selected subtitle is not an active caption.
"""
from collections import Counter
import loopback89 as lab
FAMILIES={'classic':'testClassic','metered':'testMetered','stalled':'testRDVideoFirst','exhausted':'testExhaustionVisible'}
CASES={f+s:t+s for f,t in FAMILIES.items() for s in ('','Off')}
CASES['controls']='testControls'
assert set(CASES)==set(lab.modes)
MEASURE=['tapToFirstLoad','tapToFirstPixelSample','tapToPlayingFrame','tapToConfirmedPlus4','finalLoadToPlayingFrame']
def diff(a,b):
    if not a['passEvidence'] or not b['passEvidence']:return None
    return {k:round(a[k]-b[k],3) for k in MEASURE if a.get(k)!=None and b.get(k)!=None}
def score(host):
    report={}
    for mode in CASES:
        issues=[]
        off=mode.endswith('Off');family=mode.removesuffix('Off')
        fault=family in ('stalled','exhausted')
        terminal=family=='exhausted';controls=family=='controls'
        seq=2 if fault else 1
        rows=host.rows(mode)
        count=Counter(x['kind'] for x in rows)
        def select(k):return [x for x in rows if x['kind']==k]
        def have(ok,cause):
            if not ok and cause not in issues:issues.append(cause)
        def secs(a,b):
            return round(a['at']-b['at'],3) if a and b else None
        def enter(name):return next(iter(select(name)),None)
        def single(name):return next((x for x in select(name) if x['load']==seq),None)
        tapped=enter('tapped')
        for k in ('denied','faultError','decodeFailure','badText','seekError','unsupportedDirect','consent','full_caption_request','offViolation'):
            have(count[k]==0,k)
        for k in ('handoff','sourceList','source','tapped','finished'):
            have(count[k]==1,'invalid_'+k)
        if not terminal:have(not count['issue'] and not count['clearIssue'],'blocking_issue')
        if not controls:have(not count['userCommand'],'manual_rescue')
        have(count['remoteLoad']==seq and count['localHLS']==count['localCopy']==0,'video_load_count')
        loads=select('remoteLoad')
        have([(x['load'],x['v']) for x in loads]==[(i,1) for i in range(1,seq+1)],'load_state')
        have(all(abs(x['p']-80.981)<.1 for x in loads),'resume_target')
        if tapped and loads:have(tapped['at']<=loads[0]['at'],'load_before_tap')
        have([x['v'] for x in select('manifestRequest')]==[1]*seq,'audio_request')
        plans=select('manifest')
        expect=[0,1] if fault else [int(not controls)]
        have([x['v'] for x in plans]==expect,'quality_request')
        for plan,load in zip(plans,loads):
            have(0<=load['at']-plan['at']<=1.5,'caption_delays_load')
        have([(x['load'],x['v']) for x in select('loadChoice')]==[(i,4 if off else 5) for i in range(1,seq+1)],'wrong_load_choice')
        if off:
            have(not any(count[k] for k in ('remote_text_start','remote_text_at_load','remote_text_deferred','remote_text_wait_user','vtt','caption_index_fallback','remote_text_cache')),'muted_still_read_or_active')
            have(not any(x['v'] for x in select('edit')),'unexpected_text_activation')
        else:
            have(any(x['v']==5 for x in select('remote_text_start')),'wrong_text_request')
            if fault:
                have(count['remote_text_wait_user']>0 and not count['remote_text_at_load'] and not count['vtt'],'pending_text_not_reproduced')
                have(not any(x['v'] for x in select('edit')),'unavailable_text_active')
            else:have(any(x['load']==seq for x in select('vtt')),'missing_valid_ita_resume_vtt')
        errors=select('receiverError')
        if fault:
            have([x['load'] for x in errors]==([1,2] if terminal else [1]) and count['offline']==1 and count['remote_return']==1,'fault_or_retry_count')
            have(not any(x['load']==1 and x['kind'] in ('pixel','frame','senderClock') for x in rows),'injected_failure_not_held')
            if len(loads)>=2:
                have(0<loads[1]['at']-loads[0]['at']<42,'retry_window')
                retry=enter('remote_return')
                have(retry and 0<=loads[1]['at']-retry['at']<=6.1,'retry_validation')
                have(errors and loads[0]['at']<errors[0]['at']<loads[1]['at'],'retry_before_failure')
        else:
            have(not errors and not count['remote_return'] and not count['offline'] and not count['restart'],'unexpected_retry')
        with host.lock:
            traffic=host.media[mode].copy()
            http=[r[:] for r in sorted(host.network[mode])]
        if http:
            initial=http[0][0]
            for x in http:x[0]-=initial
        have(not traffic['otherLanguage'] and not traffic['over'],'unexpected_video_requests')
        have((host.buckets[mode].rate>0)==(family=='metered'),'wrong_bandwidth')
        pixel=single('pixel')
        started=single('avSeek');sought=single('avSeekOK')
        play=single('avPlayIssued');ready=single('itemReady')
        frames=[x for x in select('frame') if x['load']==seq]
        clocks=[x for x in select('senderClock') if x['load']==seq]
        first=frames[0] if frames else None
        firstcmd=enter('userCommand')
        before=lambda x:not firstcmd or x['at']<firstcmd['at']
        initialFrames=[x for x in frames if before(x)]
        initialClocks=[x for x in clocks if before(x)]
        moving=next((x for x in initialClocks if x['p']>=84.981),None)
        aligned=sum(any(0<=c['at']-x['at']<=.25 and abs(c['p']-x['p'])<=.75 for x in initialFrames) for c in initialClocks)
        t=enter('vtt');done=enter('finished')
        finalLoad=loads[seq-1] if len(loads)>=seq else None
        if terminal:
            issue=enter('issue');clear=enter('clearIssue')
            have(not traffic['bytes'] and not any(count[k] for k in ('pixel','frame','senderClock','avPlayIssued','avSeekOK')),'false_playback')
            have(count['issue']==count['clearIssue']==1 and errors and issue and clear and done and
                 errors[-1]['at']<=issue['at']<=clear['at']<done['at'],'terminal_not_clear')
        else:
            have(traffic['bytes']>0 and traffic['requests']>=2,'video_path')
            have(len(initialFrames)>=5 and initialFrames[-1]['p']-initialFrames[0]['p']>=2.4,'no_decoded_progress')
            have(first and abs(first['p']-80.981)<=1.5,'first_frame_target')
            have(first and finalLoad and pixel and finalLoad['at']<=pixel['at']<=first['at'],'pixel_order')
            have(started and sought and play and ready and first and finalLoad and
                 finalLoad['at']<=started['at']<=sought['at']<=play['at']<=first['at'] and
                 finalLoad['at']<=ready['at']<=first['at'] and abs(started['p']-80.981)<.1,'preroll_only')
            have(len(initialClocks)>=3 and moving and done and moving['at']<done['at'],'no_confirmed_motion')
            have(clocks and all((c['v']&3)==(1 if off else 3) for c in clocks),'track_lost')
            have(any(c['v']&4 for c in initialClocks),'no_enabled_audio')
            have(all(b['p']>=a['p']-.1 for a,b in zip(initialClocks,initialClocks[1:])),'clock_rewind')
            have(aligned>=3,'clock_mismatch')
        if controls:
            commands=select('userCommand')
            have(len(commands)==3,'wrong_control_count')
            # Internal service actions must not be mistaken for a response to an explicit command.
            results=[]
            for i,k in enumerate(('pause','play','seek')):
                out=next((x for x in select(k) if len(commands)>i and x['at']>=commands[i]['at']
                         and (len(commands)<=i+1 or x['at']<commands[i+1]['at'])),None)
                have(out,'missing_'+k);results.append(out)
            pause,resume,jump=results
            if pause and resume and jump:
                have(not any(pause['at']+.3<x['at']<resume['at'] and x['p']>pause['p']+.6 for x in frames),'advanced_while_paused')
                have(any(resume['at']<x['at']<jump['at'] and x['p']>pause['p']+.5 for x in frames),'not_resumed')
                have(any(x['at']>jump['at'] and abs(x['p']-jump['p'])<3 for x in frames),'seek_not_applied')
            bg=enter('background')
            fg=next((x for x in select('foreground') if bg and x['at']>bg['at']),None)
            have(bg and fg and jump and bg['at']>jump['at'] and any(x['at']>fg['at'] for x in frames)
                 and any(x['at']>fg['at'] for x in clocks),'background_return')
        # A failed baseline is comparable only if the expected entry and stimulus were actually reached.
        identity=bool(tapped and count['handoff']==count['sourceList']==count['source']==count['tapped']==1 and
                    loads and loads[0]['load']==1 and loads[0]['v']==1 and abs(loads[0]['p']-80.981)<.1 and
                    plans and plans[0]['v']==expect[0] and select('loadChoice') and select('loadChoice')[0]['v']==(4 if off else 5)
                    and not count['denied'] and not count['faultError'] and not count['unsupportedDirect'])
        if fault:identity=bool(identity and count['offline']==1 and errors and errors[0]['load']==1 and
                       (off or any(x['v']==5 for x in select('remote_text_start'))))
        else:identity=bool(identity and traffic['bytes']>0)
        av=lab.avtrace(rows,seq,finalLoad['at']) if finalLoad else None
        row=dict(passEvidence=not issues,reason=issues,entryObserved=identity,loads=len(loads),plans=[x['v'] for x in plans],
          selections=[x['v'] for x in select('loadChoice')],tapToFirstLoad=secs(loads[0] if loads else None,tapped),
          tapToSecondLoad=secs(finalLoad,tapped) if fault else None,tapToFirstPixelSample=secs(pixel,tapped),
          tapToItemReady=secs(ready,tapped),tapToSeekStart=secs(started,tapped),tapToSeekCompleted=secs(sought,tapped),
          tapToPlayCommand=secs(play,tapped),tapToPlayingFrame=secs(first,tapped),tapToConfirmedPlus4=secs(moving,tapped),
          finalLoadToPlayingFrame=secs(first,finalLoad),firstVTTAccepted=secs(t,tapped),firstVTTBeforePlayingFrame=secs(first,t),
          firstPlayingPosition=round(first['p'],3) if first else None,
          finalClock=round(clocks[-1]['p'],3) if clocks else None,aligned=aligned,
          observedVideoBytes=traffic['bytes'],observedVideoRequests=traffic['requests'],av=av,
          http=http[:20] if family=='metered' else [],consent=bool(count['consent']),issue=bool(count['issue']),
          retry=count['remote_return'],manual=count['userCommand'],stopped=secs(enter('receiverError'),tapped),
          profiles=[x['v'] for x in select('checkedProfile')],
          maxSampleGap=round(max((b['at']-a['at'] for a,b in zip(initialFrames,initialFrames[1:])),default=0),3))
        report[mode]=row
    return report
def compare(base,trial):
    assert set(base)==set(trial)==set(CASES)
    controls={n:{k:diff(s[k],s[k+'Off']) for k in FAMILIES} for n,s in [('baseline',base),('candidate',trial)]}
    valid=all(r['entryObserved'] for s in [base,trial] for r in s.values())
    changes={}
    for name in CASES:
        a,b=base[name],trial[name]
        status='not_comparable' if not (a['entryObserved'] and b['entryObserved']) else ('pass_both' if a['passEvidence'] else 'recovered') if b['passEvidence'] else 'regression' if a['passEvidence'] else 'fails_both'
        changes[name]=dict(result=status,candidateMinusBase=diff(b,a))
    return dict(observedAll=valid,changes=changes,onMinusOff=controls,
      candidatePass=valid and all(r['passEvidence'] for r in trial.values()),
      firstStimulusReproduced=all(base[n]['entryObserved'] and base[n]['consent'] and base[n]['loads']==1 for n in ('stalled','stalledOff','exhausted','exhaustedOff')))
