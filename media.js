// Runs in osascript. Prints what's playing once a second, or sends one command: toggle, next, prev, seek <seconds>.
function run(a) {
  ObjC.import('Foundation')
  $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load
  const wait = s => $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(s))
  if (a[0] === 'seek') {
    ObjC.bindFunction('MRMediaRemoteSetElapsedTime', ['void', ['double']])
    $.MRMediaRemoteSetElapsedTime(+a[1]); wait(1.2); return
  }
  if (a[0]) {
    ObjC.bindFunction('MRMediaRemoteSendCommand', ['bool', ['int', 'id']])
    $.MRMediaRemoteSendCommand({ toggle: 2, next: 4, prev: 5 }[a[0]], $()); wait(1.2); return
  }
  const R = $.NSClassFromString('MRNowPlayingRequest'), out = $.NSFileHandle.fileHandleWithStandardOutput
  let lastKey = null
  while (true) {
    let o = null
    try {
      const it = R.localNowPlayingItem
      if (it && !it.isNil() && !it.nowPlayingInfo.isNil()) {
        const raw = k => it.nowPlayingInfo.valueForKey('kMRMediaRemoteNowPlayingInfo' + k), g = k => { const v = raw(k); return v.isNil() ? null : ObjC.unwrap(v) }
        const ts = g('Timestamp')
        o = { t: g('Title') || '', a: g('Artist') || '', e: g('ElapsedTime') || 0, d: g('Duration') || 0, r: g('PlaybackRate') || 0, ts: ts ? +ts : Date.now() }
        const art = raw('ArtworkData'), key = o.t + '|' + o.a + '|' + (art.isNil() ? 0 : art.length)
        if (key !== lastKey) { lastKey = key; o.art = art.isNil() ? '' : ObjC.unwrap(art.base64EncodedStringWithOptions(0)) }
      }
    } catch (e) { o = null }
    if (!o) lastKey = null
    out.writeData($(JSON.stringify(o) + '\n').dataUsingEncoding(4))
    wait(1)
  }
}
