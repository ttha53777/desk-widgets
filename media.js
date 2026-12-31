// Runs in osascript and stays open. For every line it's sent (poll, toggle, next, prev, seek <seconds>) it does that, then prints what's playing.
function run() {
  ObjC.import('Foundation')
  $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load
  ObjC.bindFunction('MRMediaRemoteSetElapsedTime', ['void', ['double']])
  ObjC.bindFunction('MRMediaRemoteSendCommand', ['bool', ['int', 'id']])
  const R = $.NSClassFromString('MRNowPlayingRequest'), input = $.NSFileHandle.fileHandleWithStandardInput, out = $.NSFileHandle.fileHandleWithStandardOutput
  const commands = { toggle: 2, next: 4, prev: 5 }
  let lastKey = null
  for (let n = 0; n < 3000; n++) {   // then the app starts a fresh one, which keeps memory small
    const data = input.availableData
    if (!+data.length) return   // the app quit
    for (const line of ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, 4)).split('\n')) {
      const [c, v] = line.split(' ')
      if (c === 'seek') $.MRMediaRemoteSetElapsedTime(+v)
      else if (commands[c]) $.MRMediaRemoteSendCommand(commands[c], $())
    }
    let o = null
    try {
      const it = R.localNowPlayingItem
      if (it && !it.isNil() && !it.nowPlayingInfo.isNil()) {
        const raw = k => it.nowPlayingInfo.valueForKey('kMRMediaRemoteNowPlayingInfo' + k), g = k => { const v = raw(k); return v.isNil() ? null : ObjC.unwrap(v) }
        const ts = g('Timestamp')
        o = { t: g('Title') || '', a: g('Artist') || '', e: g('ElapsedTime') || 0, d: g('Duration') || 0, r: g('PlaybackRate') || 0, ts: ts ? +ts : 0 }
        const art = raw('ArtworkData'), key = o.t + '|' + o.a + '|' + (art.isNil() ? 0 : art.length)
        if (key !== lastKey) { lastKey = key; o.art = art.isNil() ? '' : ObjC.unwrap(art.base64EncodedStringWithOptions(0)) }
      }
    } catch (e) { o = null }
    if (!o) lastKey = null
    out.writeData($(JSON.stringify(o) + '\n').dataUsingEncoding(4))
  }
}
