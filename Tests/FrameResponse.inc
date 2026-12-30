// Test only. Read three aggregate luminance distances for consecutive
// game frames and the calculated midpoint. No image leaves the device.
static PSO responsePSO;
static void MeasureResponse(CB buffer,Tex real,Tex middle,const Packet &packet) {
    static id<MTLBuffer> lastLuma;
    static Seq lastN=0, lastEpoch=0;
    const auto n=packet->n;
    // Two adjacent frames every two seconds at a 60 fps input rate.
    if (!responsePSO || n%120>1 || !readable(middle) || !readable(real)) return;
    if (!lastLuma)
        lastLuma=[buffer.device newBufferWithLength:110*189 options:MTLResourceStorageModePrivate];
    if (!lastLuma) return;
    auto totals=[buffer.device newBufferWithLength:3*sizeof(uint32_t) options:MTLResourceStorageModeShared];
    if (!totals) return;
    memset(totals.contents,0,totals.length);
    auto e=[buffer computeCommandEncoder];
    if (!e) return;
    [e setComputePipelineState:responsePSO];
    [e setTexture:real atIndex:0];
    [e setTexture:middle atIndex:1];
    [e setBuffer:lastLuma offset:0 atIndex:0];
    [e setBuffer:totals offset:0 atIndex:1];
    [e dispatchThreads:MTLSizeMake(110,189,1) threadsPerThreadgroup:MTLSizeMake(16,16,1)];
    [e endEncoding];
    bool consecutive=lastN && lastN+1==n && lastEpoch==packet->stamp;
    lastN=n; lastEpoch=packet->stamp;
    if (!consecutive) return;
    const double hold=packet->holdMidpoint;
    [buffer addCompletedHandler:^(CB done) {
        if (done.status!=MTLCommandBufferStatusCompleted) return;
        auto v=static_cast<const uint32_t *>(totals.contents);
        Log(@"qa motion n=%llu native_delta=%u from_prior=%u from_real=%u hold_ms=%.2f",n,v[0],v[1],v[2],1000*hold);
    }];
}
