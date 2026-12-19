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
