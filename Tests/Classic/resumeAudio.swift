func fixture(_ stamp:String,_ format:String) -> PacketCopyResume {
    let json = """
    {"packets":[{"pts_time":"\(stamp)","flags":"K"}],"format":{"start_time":"0","format_name":"\(format)"},"streams":[{"has_b_frames":2}]}
    """
    return PacketCopyResume(Data(json.utf8))!
}
let jump = fixture("2247.208","matroska")
precondition(jump.isNear(2254.016))
precondition(jump.resumeAudioFilter == "atrim=start=-0.132434")
precondition(fixture("767.042","mov,mp4").resumeAudioFilter == "atrim=start=-0.002000")
precondition(fixture("0","matroska").resumeAudioFilter == nil)
let sample = """
{"packets":[{"stream_index":2,"pts_time":"2219.946","flags":"K__"},{"stream_index":0,"pts_time":"2220.021","flags":"K__"},{"stream_index":1,"pts_time":"0.000","flags":"K__"}],"format":{"start_time":"0","format_name":"matroska,webm"},"streams":[{"index":0,"codec_type":"video","has_b_frames":2},{"index":1,"codec_type":"audio"},{"index":2,"codec_type":"audio"},{"index":3,"codec_type":"audio"}]}
"""
let parsed = PacketCopyResume(Data(sample.utf8))!
precondition(parsed.offset == 2220.021)
precondition(parsed.audioPTS == [0.0,2219.946,nil])
