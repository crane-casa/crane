//! Members that a page finds, and that answered null or did nothing whatever was asked of them (GitHub #223): the plain records of
//! WebCodecs, WebRTC and WebTransport kept nothing of what they were made with, a scroll timeline had no source, scrollParent named no
//! element. Beside each family is what Chrome 159 and Firefox 162 answer to the same calls
//! (wpt-results/lanes/parse2/evidence/real-members-*.txt); where the two differ, the row is the specification's answer.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");

/// An expression, and what it is as a string.
const Row = struct { []const u8, []const u8 };

/// What the expressions use.
const helper_script =
    \\// The object's attributes, each with its value.
    \\globalThis.members = (object) => Object.getOwnPropertyNames(Object.getPrototypeOf(object)).filter((name) => name !== 'constructor' && typeof object[name] !== 'function').sort().map((name) => name + '=' + object[name]).join(' ');
    \\globalThis.candidate = (text) => { const c = new RTCIceCandidate({ candidate: text, sdpMid: 'a' }); return ['foundation', 'component', 'priority', 'address', 'protocol', 'port', 'type', 'tcpType', 'relatedAddress', 'relatedPort'].map((name) => c[name]).join(' ').trim(); };
    \\// SharedArrayBuffer has no name of its own in a page that is not isolated.
    \\globalThis.Shared = new WebAssembly.Memory({ initial: 1, maximum: 1, shared: true }).buffer.constructor;
    \\globalThis.bytesOf = (chunk) => { const bytes = new Uint8Array(chunk.byteLength); chunk.copyTo(bytes); return bytes.join(); };
    \\globalThis.video = (more) => new EncodedVideoChunk({ type: 'key', timestamp: 1, data: new Uint8Array([1, 2, 3]), ...more });
    \\globalThis.audio = (more) => new EncodedAudioChunk({ type: 'key', timestamp: 1, data: new Uint8Array([1, 2, 3]), ...more });
    \\globalThis.record = (recordType, data, more) => new NDEFRecord({ recordType, data, ...more });
    \\globalThis.shown = (r) => [r.recordType, r.mediaType, r.id, r.encoding, r.lang, r.data && '<' + new TextDecoder().decode(r.data) + '>'].map(String).join(' ');
    \\globalThis.inside = (recordType, records) => record(recordType, { records }).toRecords().map(shown).join('; ');
    \\globalThis.refused = (f) => { try { f(); return 'made'; } catch (e) { return e.name; } };
    \\globalThis.url = { recordType: 'url', data: 'https://w3.org' };
    \\globalThis.nest = (n) => ({ records: [n === 0 ? { recordType: 'empty' } : { recordType: 'example.com:a', data: nest(n - 1) }] });
    \\globalThis.scroller = (style) => { document.body.innerHTML = `<div id=box style="${style}"><p>1</p></div>`; return { box: document.body.firstChild, p: document.querySelector('p') }; };
    \\globalThis.sourceOf = (subject, axis = 'block') => { const source = new ViewTimeline({ subject, axis }).source; return source === null ? 'null' : source.id || source.localName; };
;

const web_codecs = [_]Row{
    .{ "members(new VideoColorSpace({ primaries: 'bt709', transfer: 'iec61966-2-1', matrix: 'bt2020-ncl', fullRange: false }))", "fullRange=false matrix=bt2020-ncl primaries=bt709 transfer=iec61966-2-1" },
    .{ "members(new VideoColorSpace())", "fullRange=null matrix=null primaries=null transfer=null" },
    .{ "members(new VideoColorSpace({ primaries: null, fullRange: 1 }))", "fullRange=true matrix=null primaries=null transfer=null" },
    .{ "JSON.stringify(new VideoColorSpace({ matrix: 'rgb' }))", "{\"primaries\":null,\"transfer\":null,\"matrix\":\"rgb\",\"fullRange\":null}" },
    .{ "new VideoColorSpace({ matrix: 'x' })", "TypeError: Failed to construct 'VideoColorSpace': 'x' is not a value of VideoMatrixCoefficients." },
    .{ "members(video({ type: 'delta', timestamp: -5, duration: 7, data: new Uint16Array([1, 2, 3]) }))", "byteLength=6 duration=7 timestamp=-5 type=delta" },
    .{ "members(audio({ timestamp: 2 ** 53 - 1 }))", "byteLength=3 duration=null timestamp=9007199254740991 type=key" },
    .{ "video({ duration: null }).duration", "0" },
    .{ "video({ duration: 2 ** 53 - 1 }).duration", "9007199254740991" },
    .{ "bytesOf(video()) + '|' + bytesOf(audio({ data: new ArrayBuffer(2) }))", "1,2,3|0,0" },
    .{ "bytesOf(audio({ data: new DataView(new Uint8Array([4, 5, 6, 7]).buffer, 1, 2) }))", "5,6" },
    // A copy of its own: what is written into the buffer afterwards is not in it.
    .{ "(() => { const data = new Uint8Array([1, 2]), chunk = video({ data }); data.fill(7); return bytesOf(chunk); })()", "1,2" },
    .{ "(() => { const to = new Uint8Array(6).fill(9), result = video().copyTo(to.subarray(1)); return result + ' ' + to.join(); })()", "undefined 9,1,2,3,9,9" },
    .{ "(() => { const to = new ArrayBuffer(4); audio().copyTo(to); return new Uint8Array(to).join(); })()", "1,2,3,0" },
    .{ "(() => { const to = new Shared(4); audio().copyTo(to); return new Uint8Array(to).join(); })()", "1,2,3,0" },
    .{ "(() => { const to = new Uint8Array(new Shared(4), 1); audio().copyTo(to); return new Uint8Array(to.buffer).join(); })()", "0,1,2,3" },
    .{ "bytesOf(video({ data: (() => { const shared = new Shared(2); new Uint8Array(shared).fill(8); return shared; })() }))", "8,8" },
    .{ "video().copyTo(new Uint8Array(2))", "TypeError: Failed to execute 'copyTo' on 'EncodedVideoChunk': The destination has room for fewer than the chunk's 3 bytes." },
    .{ "(() => { const to = new Uint8Array(4); to.buffer.transfer(); return audio().copyTo(to); })()", "TypeError: Failed to execute 'copyTo' on 'EncodedAudioChunk': The destination has room for fewer than the chunk's 3 bytes." },
    .{ "(() => { const to = new Uint8Array(4); to.buffer.transfer(); return audio({ data: new Uint8Array() }).copyTo(to); })()", "undefined" },
    // The buffers in `transfer` are detached, that of the data and any other.
    .{ "(() => { const data = new Uint8Array([1, 2, 3]).subarray(1), other = new ArrayBuffer(5), chunk = video({ data, transfer: [data.buffer, other] }); return bytesOf(chunk) + ' ' + data.length + ' ' + other.byteLength; })()", "2,3 0 0" },
    .{ "(() => { const b = new ArrayBuffer(3); try { video({ data: b, transfer: [b, b] }); } catch (e) { return e.name + ': ' + e.message + ' ' + b.byteLength; } })()", "DataCloneError: Failed to construct 'EncodedVideoChunk': An ArrayBuffer is in 'transfer' twice. 3" },
    .{ "(() => { const b = new ArrayBuffer(3), c = new ArrayBuffer(3); b.transfer(); try { audio({ transfer: [c, b] }); } catch (e) { return e.name + ' ' + c.byteLength; } })()", "DataCloneError 3" },
    .{ "(() => { const memory = new WebAssembly.Memory({ initial: 1 }).buffer; try { audio({ transfer: [memory] }); } catch (e) { return e.name + ' ' + memory.byteLength; } })()", "DataCloneError 65536" },
    .{ "(() => { const b = new ArrayBuffer(3); b.transfer(); return video({ data: b }).byteLength; })()", "0" },
    .{ "new EncodedVideoChunk({ type: 'key', timestamp: 0 })", "TypeError: Failed to construct 'EncodedVideoChunk': The member 'data' of EncodedVideoChunkInit is required." },
    .{ "new EncodedVideoChunk({ type: 'x', timestamp: 0, data: new ArrayBuffer(1) })", "TypeError: Failed to construct 'EncodedVideoChunk': 'x' is not a value of EncodedVideoChunkType." },
    // [Serializable], but not to be stored.
    .{ "(() => { const chunk = structuredClone(video({ type: 'delta', timestamp: -3, duration: 4 })); return chunk.constructor.name + ' ' + members(chunk) + ' ' + bytesOf(chunk); })()", "EncodedVideoChunk byteLength=3 duration=4 timestamp=-3 type=delta 1,2,3" },
    .{ "members(structuredClone(audio()))", "byteLength=3 duration=null timestamp=1 type=key" },
    .{ "(() => { try { history.replaceState(video(), ''); } catch (e) { return e.name; } })()", "DataCloneError" },
};

const web_rtc = [_]Row{
    .{ "candidate('candidate:1905690388 1 udp 2113937151 192.168.0.1 58041 typ host generation 0 ufrag thC8 network-cost 50')", "1905690388 rtp 2113937151 192.168.0.1 udp 58041 host" },
    .{ "candidate('candidate:435653019 2 tcp 1845501695 192.168.0.196 4444 typ srflx raddr www.example.com rport 22222 tcptype active')", "435653019 rtcp 1845501695 192.168.0.196 tcp 4444 srflx active www.example.com 22222" },
    .{ "candidate('a=candidate:a+/9 1 UDP 0 2001:DB8::1 0 typ relay raddr :: rport 65535 \\r\\n')", "a+/9 rtp 0 2001:DB8::1 udp 0 relay  :: 65535" },
    .{ "candidate('CANDIDATE:1 1 udp 4294967295 a-b.local 5 TYP Prflx')", "1 rtp 4294967295 a-b.local udp 5 prflx" },
    .{ "candidate('candidate:1 1 udp 2 1.2.3.4 5 typ srflx rport 6 tcptype so')", "1 rtp 2 1.2.3.4 udp 5 srflx   6" },
    .{ "candidate('candidate:1 1 udp 2 1.2.3.4 5 typ host ufrag a raddr 9.9.9.9 rport 8 generation')", "1 rtp 2 1.2.3.4 udp 5 host" },
    // Not well formed, or a value that the attribute has not: "abort these steps".
    .{ "[" ++
        "'1 1 udp 2 1.2.3.4 5 typ host', ' candidate:1 1 udp 2 1.2.3.4 5 typ host', 'candidate: 1 1 udp 2 1.2.3.4 5 typ host', 'candidate:a-b 1 udp 2 1.2.3.4 5 typ host', " ++
        "'candidate:' + 'x'.repeat(33) + ' 1 udp 2 1.2.3.4 5 typ host', 'candidate:1  1 udp 2 1.2.3.4 5 typ host', 'candidate:1 3 udp 2 1.2.3.4 5 typ host', 'candidate:1 -1 udp 2 1.2.3.4 5 typ host', " ++
        "'candidate:1 1 tls 2 1.2.3.4 5 typ relay', 'candidate:1 1 udp 4294967296 1.2.3.4 5 typ host', 'candidate:1 1 udp 2 1.2.3.4 65536 typ host', 'candidate:1 1 udp 2 1.2.3.4 5 typ nat', " ++
        "'candidate:1 1 udp 2 1.2.3.4 5 typ', 'candidate:1 1 udp 2 1.2.3.4 5', 'candidate:1 1 udp 2 1.2.3.4 5 typ srflx raddr', 'candidate:1 1 udp 2 1.2.3.4 5 typ srflx raddr 1.1.1.1 rport x', " ++
        "'candidate:1 1 tcp 2 1.2.3.4 5 typ host', 'candidate:1 1 tcp 2 1.2.3.4 5 typ host tcptype what', '<junk>', ''].map(candidate).join('|')", "|||||||||||||||||||" },
    .{ "(() => { const c = new RTCIceCandidate({ sdpMLineIndex: 65535 }); return [c.candidate, c.sdpMid, c.sdpMLineIndex, c.usernameFragment, c.relayProtocol, c.url, c.priority].join('|'); })()", "||65535||||" },
    .{ "(() => { const c = new RTCIceCandidate(new RTCIceCandidate({ sdpMid: 'v', candidate: '<junk>', usernameFragment: 'u', relayProtocol: 'tls', url: 'turn:x' })); return [c.candidate, c.sdpMid, c.usernameFragment, c.relayProtocol, c.url].join('|'); })()", "<junk>|v|u|tls|turn:x" },
    .{ "(() => { const c = new RTCIceCandidate({ sdpMid: 'a', url: 'stun:x' }); return JSON.stringify(c) + (c.toJSON() === c.toJSON()); })()", "{\"candidate\":\"\",\"sdpMLineIndex\":null,\"sdpMid\":\"a\",\"usernameFragment\":null}false" },
    .{ "new RTCIceCandidate({ candidate: 'candidate:1 1 udp 2 1.2.3.4 5 typ host' })", "TypeError: Failed to construct 'RTCIceCandidate': 'sdpMid' and 'sdpMLineIndex' are both null." },
    .{ "new RTCIceCandidate({ sdpMid: 'a', candidate: null }).candidate", "null" },
    .{ "JSON.stringify(new RTCSessionDescription({ type: 'offer', sdp: 'v=0' })) + JSON.stringify(new RTCSessionDescription({ type: 'rollback' }))", "{\"type\":\"offer\",\"sdp\":\"v=0\"}{\"type\":\"rollback\",\"sdp\":\"\"}" },
    .{ "(() => { const d = new RTCSessionDescription({ type: 'answer', sdp: 'é' }); return d.type + d.sdp; })()", "answer\u{e9}" },
    .{ "new RTCSessionDescription({ type: 'x' })", "TypeError: Failed to construct 'RTCSessionDescription': 'x' is not a value of RTCSdpType." },
    .{ "(() => { const e = new RTCError({ errorDetail: 'dtls-failure', sctpCauseCode: 4, sentAlert: -1 }, 'm'); return [e, e.code, e instanceof DOMException, e.errorDetail, e.sctpCauseCode, e.sentAlert, e.receivedAlert, e.sdpLineNumber].join('|'); })()", "OperationError: m|0|true|dtls-failure|4|4294967295||" },
    .{ "new RTCError({})", "TypeError: Failed to construct 'RTCError': The member 'errorDetail' of RTCErrorInit is required." },
    .{ "new RTCErrorEvent('error', { error: new RTCError({ errorDetail: 'sctp-failure', sctpCauseCode: 12 }) }).error.sctpCauseCode", "12" },
};

const web_transport = [_]Row{
    .{ "(() => { const e = new WebTransportError('m', { source: 'session', streamErrorCode: 3 }); return [e, e.code, e instanceof DOMException, e.source, e.streamErrorCode].join('|'); })()", "WebTransportError: m|0|true|session|3" },
    .{ "(() => { const e = new WebTransportError(); return [e.name, e.message, e.source, e.streamErrorCode].join('|'); })()", "WebTransportError||stream|" },
    // [Clamp].
    .{ "[2 ** 40, -5, 2.5, 3.5, NaN, undefined].map((code) => new WebTransportError('', { streamErrorCode: code }).streamErrorCode).join('|')", "4294967295|0|2|4|0|" },
    .{ "(() => { const e = structuredClone(new WebTransportError('m', { source: 'session', streamErrorCode: 0 })); return [e.constructor.name, e, e.source, e.streamErrorCode].join('|'); })()", "WebTransportError|WebTransportError: m|session|0" },
    .{ "structuredClone(new WebTransportError('m')).streamErrorCode", "null" },
};

const timelines = [_]Row{
    .{ "(() => { const p = document.createElement('p'), t = new ScrollTimeline({ source: p, axis: 'x' }); return (t.source === p) + ' ' + t.axis + ' ' + t.currentTime; })()", "true x null" },
    .{ "(() => { const t = new ScrollTimeline(); return (t.source === document.scrollingElement) + ' ' + (t.source === document.documentElement) + ' ' + t.axis; })()", "true true block" },
    .{ "new ScrollTimeline({ source: null }).source", "null" },
    .{ "new ScrollTimeline({ source: undefined }).source === document.documentElement", "true" },
    .{ "new ScrollTimeline({ axis: 'auto' })", "TypeError: Failed to construct 'ScrollTimeline': 'auto' is not a value of ScrollAxis." },
    .{ "document.body.animate([], { duration: 5, timeline: new ScrollTimeline() }).timeline.source === document.documentElement", "true" },
    .{ "(() => { const t = new PointerTimeline(); return (t.source === document.documentElement) + ' ' + t.axis; })()", "true block" },
    .{ "(() => { const t = new PointerTimeline({ source: document.body, axis: 'inline' }); return (t.source === document.body) + ' ' + t.axis; })()", "true inline" },
};

/// A view progress timeline's source is what its subject scrolls with, found when it is asked. So in Chrome 159, which has the timeline run (GitHub #277: here
/// its current time is null); Firefox 162 has it behind a flag.
const views = [_]Row{
    .{ "(() => { const s = scroller('overflow: auto'), t = new ViewTimeline({ subject: s.p }); return [t.subject === s.p, t.source === s.box, t.axis, t.currentTime, t instanceof ScrollTimeline].join(' '); })()", "true true block 50% true" },
    .{ "(() => { const s = scroller('overflow: hidden'); return new ViewTimeline({ subject: s.p, axis: 'y' }).axis + ' ' + sourceOf(s.p); })()", "y box" },
    .{ "(() => { const s = scroller('overflow: clip'); return sourceOf(s.p) + ' ' + sourceOf(s.box) + ' ' + sourceOf(document.body) + ' ' + sourceOf(document.documentElement); })()", "html html html html" },
    .{ "(() => { const s = scroller('overflow-x: clip; overflow-y: hidden'); return ['x', 'inline', 'y', 'block'].map((axis) => sourceOf(s.p, axis)).join(' '); })()", "html html box box" },
    .{ "(() => { const s = scroller('overflow-x: clip; overflow-y: hidden; writing-mode: vertical-rl'); return ['x', 'inline', 'y', 'block'].map((axis) => sourceOf(s.p, axis)).join(' '); })()", "html box box html" },
    // What it moves with, and not only what is around it.
    .{ "(() => { const s = scroller('overflow: auto'); s.p.style.position = 'absolute'; return sourceOf(s.p); })()", "html" },
    // One without a box has none, until it has a box.
    .{ "(() => { const s = scroller('overflow: auto'); return sourceOf(document.createElement('p')); })()", "null" },
    .{ "(() => { const s = scroller('overflow: auto'), t = new ViewTimeline({ subject: s.p }), seen = []; s.box.style.display = 'none'; seen.push(t.source); s.box.style.display = ''; seen.push(t.source.id); document.body.append(s.p); seen.push(t.source.localName); return seen.join(); })()", ",box,html" },
    .{ "(() => { const p = document.createElement('p'); return ['auto', '10px', '10px 20%', 'auto 5px', '1cm', 'calc(1px + 1%)', '-5px'].map((inset) => new ViewTimeline({ subject: p, inset }).axis).join(); })()", "block,block,block,block,block,block,block" },
    .{ "(() => { const p = document.createElement('p'); return [[CSS.px(5)], [CSS.px(5), CSS.percent(5)], [new CSSKeywordValue('auto')], [new CSSKeywordValue('AUTO'), CSS.cm(1)]].map((inset) => new ViewTimeline({ subject: p, inset }).axis).join(); })()", "block,block,block,block" },
    .{ "new ViewTimeline({ subject: document.body, inset: 'none' })", "TypeError: Failed to construct 'ViewTimeline': An inset is one or two of 'auto', a length and a percentage, in no unit of a font or of the window." },
    .{ "['', '10px 10px 10px', '10', '10deg', [], [CSS.px(5), CSS.px(5), CSS.px(5)], [new CSSKeywordValue('none')], [CSS.deg(5)], [CSS.number(5)], '1em', '1vh', [CSS.em(1)]].map((inset) => { try { new ViewTimeline({ subject: document.body, inset }); return 'made'; } catch (e) { return e.name; } }).join()", "TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError" },
    .{ "new ViewTimeline({ axis: 'x' })", "TypeError: Failed to construct 'ViewTimeline': The member 'subject' of ViewTimelineOptions is required." },
};

/// Web NFC's messages and records, as web-platform-tests has them, which Chrome for Android passes: no browser of a desk has the interfaces.
const nfc = [_]Row{
    .{ "shown(record('empty', 'a'))", "empty null null null null null" },
    .{ "shown(record('text', 'H\\u00e4'))", "text null null utf-8 en <H\xc3\xa4>" },
    .{ "shown(record('text', 'a', { id: 'x/y', lang: 'fr' }))", "text null x/y utf-8 fr <a>" },
    .{ "(() => { document.documentElement.lang = 'de'; const r = shown(record('text', 'a')); document.documentElement.removeAttribute('lang'); return r; })()", "text null null utf-8 de <a>" },
    .{ "shown(record('text', new Uint8Array([104, 0]).subarray(0, 1), { encoding: 'utf-16be' }))", "text null null utf-16be en <h>" },
    .{ "shown(record('url', 'https://www.example.com/a b'))", "url null null null null <https://www.example.com/a b>" },
    .{ "shown(record('absolute-url', 'https://example.com', { id: '' }))", "absolute-url null  null null <https://example.com>" },
    .{ "shown(record('mime', new Uint8Array([97]).buffer, { mediaType: 'Text/Plain; a=B' }))", "mime text/plain;a=B null null null <a>" },
    .{ "shown(record('mime', new Uint8Array([97]), { mediaType: 'none' }))", "mime application/octet-stream null null null <a>" },
    .{ "shown(record('unknown', new Uint8Array([97])))", "unknown null null null null <a>" },
    .{ "shown(record('foo.eXamPle.com:bAr*-', new Uint8Array([97])))", "foo.eXamPle.com:bAr*- null null null null <a>" },
    .{ "shown(record('a'.repeat(251) + ':xyz', new Uint8Array([97]))).length", "279" },
    // What is in a record: as bytes of the tag, and read back.
    .{ "inside('example.com:a', [{ recordType: 'text', data: 'b', id: 'i' }, { recordType: 'empty' }, { recordType: 'url', data: 'https://www.example.com/' }, { recordType: 'mime', data: new Uint8Array([99]), mediaType: 'image/gif' }])", "text null i utf-8 en <b>; empty null null null null null; url null null null null <https://www.example.com/>; mime image/gif null null null <c>" },
    .{ "inside('example.com:a', [{ recordType: 'absolute-url', data: 'tel:1' }, { recordType: 'unknown', data: new Uint8Array([100]) }, { recordType: 'h\\u00e5ndv\\u00e6rker.dk:x', data: new Uint8Array([101]) }, { recordType: ':l', data: new Uint8Array([102]) }])", "absolute-url null null null null <tel:1>; unknown null null null null <d>; h\xc3\xa5ndv\xc3\xa6rker.dk:x null null null null <e>; :l null null null null <f>" },
    .{ "inside('example.com:a', [{ recordType: 'text', data: 'x'.repeat(300) }]).length", "326" },
    .{ "shown(record('example.com:a', { records: [{ recordType: ':l', data: { records: [{ recordType: 'text', data: 'z' }] } }] }).toRecords()[0].toRecords()[0])", "text null null utf-8 en <z>" },
    // A smart poster has its URL first, whatever it was given first.
    .{ "inside('smart-poster', [{ recordType: 'text', data: 'title' }, { recordType: ':act', data: new Uint8Array([97]) }, { recordType: 'url', data: 'https://w3.org' }])", "url null null null null <https://w3.org/>; text null null utf-8 en <title>; :act null null null null <a>" },
    .{ "['', 'a', 'abcd'].map((bytes) => record('example.com:a', new TextEncoder().encode(bytes)).toRecords()).join()", ",," },
    .{ "(() => { const r = record('text', 'a'); return (r.data === r.data) + ' ' + (r.data instanceof DataView); })()", "true true" },
    .{ "(() => { const r = record('example.com:a', { records: [{ recordType: 'text', data: 'b' }] }); new Uint8Array(r.data.buffer).fill(0); return r.toRecords(); })()", "null" },
    // A message has its records, and an event of the reader its message.
    .{ "(() => { const m = new NDEFMessage({ records: [{ recordType: 'text', data: 'a' }] }); return [Object.isFrozen(m.records), m.records === m.records, shown(m.records[0]), m.records[0] instanceof NDEFRecord].join(); })()", "true,true,text null null utf-8 en <a>,true" },
    .{ "new NDEFReadingEvent('reading', { message: { records: [{ recordType: 'text', data: 'a' }] } }).message.records.map(shown).join()", "text null null utf-8 en <a>" },
    // What no tag could have.
    .{ "[() => record('empty', '', { id: 'a' }), () => record('text', 'a', { mediaType: 'text/plain' }), () => record('url', 'https://a', { mediaType: 'text/plain' }), () => record('mime', 'a'), () => record('unknown', 'a'), () => record('text', 5), () => record('text'), () => record('text', 'a', { encoding: 'utf-16' }), () => record('text', new Uint8Array(1), { encoding: 'latin1' })].map(refused).join()", "TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError" },
    .{ "['TeXt', 'xyz', ':xyz', 'example.com:', 'example.com:x[', 'example.com:hell\\u00f6', 'a'.repeat(252) + ':xyz'].map((type) => refused(() => record(type, new Uint8Array(1)))).join()", "TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError" },
    .{ "[':hell\\u00f6', ':' + 'a'.repeat(256), 'xyz', ':Xyz', ':-xyz'].map((recordType) => refused(() => inside('example.com:a', [{ recordType, data: new Uint8Array(1) }]))).join()", "TypeError,TypeError,TypeError,TypeError,TypeError" },
    .{ "['a', new Uint8Array(1), {}, { records: [] }, { records: [{ recordType: 'text', data: 'a' }] }, { records: [url, url] }, { records: [url, { recordType: ':s', data: new Uint8Array(1) }] }, { records: [url, { recordType: ':t', data: new Uint8Array(1) }, { recordType: ':t', data: new Uint8Array(1) }] }].map((data) => refused(() => record('smart-poster', data))).join()", "TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError" },
    .{ "[() => record('url', 'no'), () => record('absolute-url', 'no'), () => record('text', 'a', { lang: 'a'.repeat(64) })].map(refused).join()", "SyntaxError,SyntaxError,SyntaxError" },
    .{ "['empty', 'text', 'url'].map((type) => refused(() => record(type, 'https://a').toRecords())).join()", "NotSupportedError,NotSupportedError,NotSupportedError" },
    .{ "record('xyz', new Uint8Array(1))", "TypeError: Failed to construct 'NDEFRecord': 'xyz' is not a valid record type." },
    // Thirty-two messages in one another, and no more.
    .{ "new NDEFMessage(nest(31)).records.length + ' ' + refused(() => new NDEFMessage(nest(32)))", "1 TypeError" },
    .{ "(() => { const r = { recordType: 'example.com:a' }; r.data = { records: [r] }; return refused(() => new NDEFMessage(r.data)); })()", "TypeError" },
};

/// The CSS Parser API's records: what each was made of, and the CSS that it stands for. No browser has them.
const css_parser = [_]Row{
    .{ "(() => { const inner = new CSSParserBlock('()', []), rule = new CSSParserQualifiedRule(['a']), r = new CSSParserAtRule('media', ['screen', ' and ', inner], [rule]); return [r.name, r.prelude.length, r.prelude[0], r.prelude[2] === inner, r.prelude === r.prelude, Object.isFrozen(r.prelude), r.body[0] === rule, Object.isFrozen(r.body), r instanceof CSSParserRule].join(); })()", "media,3,screen,true,true,true,true,true,true" },
    .{ "[new CSSParserAtRule('a', []).body, new CSSParserAtRule('a', [], null).body, new CSSParserAtRule('a', [], []).body.length].map(String).join()", "null,null,0" },
    .{ "[new CSSParserQualifiedRule([]), new CSSParserQualifiedRule([], null), new CSSParserQualifiedRule([], [])].map((r) => Object.isFrozen(r.body) + ' ' + r.body.length).join()", "true 0,true 0,true 0" },
    .{ "(() => { const d = new CSSParserDeclaration('color'), rule = new CSSParserQualifiedRule(['a']); return [d.name, d.body.length, new CSSParserDeclaration('--x', [rule]).body[0] === rule].join(); })()", "color,0,true" },
    .{ "(() => { const a = new CSSParserBlock('[]', []), f = new CSSParserFunction('f', [[a, a], []]); return [f.name, f.args.length, f.args[0][1] === a, Object.isFrozen(f.args), Object.isFrozen(f.args[0]), f.args[1].length, a.name, f instanceof CSSParserValue].join(); })()", "f,2,true,true,true,0,[],true" },
    .{ "new CSSParserAtRule('import', ['\"a.css\"'])", "@import \"a.css\";" },
    .{ "new CSSParserAtRule('media', [' print'], [new CSSParserQualifiedRule(['a', ' > ', 'b'], [new CSSParserDeclaration('color')])])", "@media print { a > b { color:; } }" },
    .{ "new CSSParserQualifiedRule([CSS.px(3), '/', new CSSParserBlock('[]', [new CSSParserBlock('{}', [])])])", "3px/[{}] { }" },
    .{ "new CSSParserFunction('f', [[new CSSParserBlock('()', []), new CSSParserFunction('g', [])], [new CSSParserFunction('h', [[]])]])", "f(()g(), h())" },
    // (A name of no block, or of half a one, is the page's own.)
    .{ "[new CSSParserBlock('[', []), new CSSParserBlock('x', [new CSSParserBlock('()', [])])].map((block) => block.name + ' ' + block).join()", "[ [],x ()" },
    .{ "[() => new CSSParserAtRule('a', [], ['b']), () => new CSSParserDeclaration('a', [new CSSParserBlock('()', [])]), () => new CSSParserFunction('a', [['b']])].map(refused).join()", "TypeError,TypeError,TypeError" },
};

const exceptions = [_]Row{
    // Media Capture and Streams 9.1, FedCM 3.5.
    .{ "(() => { const e = new OverconstrainedError('width', 'There is none so wide.'); return [e.name, e.message, e.constraint, e.code, e instanceof DOMException].join('|'); })()", "OverconstrainedError|There is none so wide.|width|0|true" },
    .{ "(() => { const e = new OverconstrainedError(''); return [e.name, e.message, e.constraint].join('|'); })()", "OverconstrainedError||" },
    .{ "(() => { const e = new IdentityCredentialError('no', { error: 'access_denied', url: 'https://idp.test/why' }); return [e.name, e.message, e.error, e.url, e.code, e instanceof DOMException].join('|'); })()", "IdentityCredentialError|no|access_denied|https://idp.test/why|0|true" },
    .{ "(() => { const e = new IdentityCredentialError(); return [e.message, e.error, e.url].join('|'); })()", "||" },
    .{ "members(new InputDeviceCapabilities({ firesTouchEvents: 1 }))", "firesTouchEvents=true pointerMovementScrolls=false" },
    .{ "members(new InputDeviceCapabilities())", "firesTouchEvents=false pointerMovementScrolls=false" },
    // Web Animations 2 6.2: "for a monotonic timeline the duration is unresolved", and 100% for one that goes by how far something is scrolled.
    .{ "[document.timeline, new DocumentTimeline(), new ScrollTimeline(), new ViewTimeline({ subject: document.body }), new PointerTimeline()].map((t) => String(t.duration)).join()", "null,null,100%,100%,100%" },
};

const bluetooth = [_]Row{
    .{ "(() => { const f = new BluetoothLEScanFilter({ name: 'a', namePrefix: '' }); return f.name + '|' + f.namePrefix; })()", "a|" },
    .{ "new BluetoothLEScanFilter({ namePrefix: 'b' }).name", "null" },
    .{ "new BluetoothLEScanFilter()", "TypeError: Failed to construct 'BluetoothLEScanFilter': A filter has to have at least one member." },
};

fn expectRows(comptime expected: []const Row) !void {
    const url = "https://parse2-members.test/page";
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = url });
    try loop_settle.settle(browser);
    testing.allocator.free(try page.evaluateScriptToString(helper_script, testing.allocator));
    var wrong: usize = 0;
    for (expected) |row| {
        const source = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{ return String({s}); }} catch (e) {{ return e.name + ': ' + e.message; }} }})()", .{row[0]});
        defer testing.allocator.free(source);
        const said = try page.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, row[1], said)) continue;
        wrong += 1;
        std.debug.print("{s}\n   wanted {s}\n   got    {s}\n", .{ row[0], row[1], said });
    }
    try testing.expectEqual(0, wrong);
}

fn webCodecs() !void {
    try expectRows(&web_codecs);
}

fn webRTC() !void {
    try expectRows(&web_rtc);
}

fn webTransport() !void {
    try expectRows(&web_transport);
}

fn timelinesOfScrollAndPointer() !void {
    try expectRows(&timelines);
}

fn timelinesOfAView() !void {
    try expectRows(&views);
}

fn webNFC() !void {
    try expectRows(&nfc);
}

fn cssParser() !void {
    try expectRows(&css_parser);
}

fn exceptionsAndSmall() !void {
    try expectRows(&exceptions);
}

fn bluetoothFilter() !void {
    try expectRows(&bluetooth);
}

test "parse2_real_members: an encoded chunk and a colour space of WebCodecs have what they were made with" {
    try helpers.onFreshThread(webCodecs);
}

test "parse2_real_members: a candidate, a session description and an error of WebRTC have what they were made with" {
    try helpers.onFreshThread(webRTC);
}

test "parse2_real_members: an error of WebTransport has what it was made with" {
    try helpers.onFreshThread(webTransport);
}

test "parse2_real_members: the timeline of a scroll or a pointer has a source and an axis" {
    try helpers.onFreshThread(timelinesOfScrollAndPointer);
}

test "parse2_real_members: the timeline of a view has a subject, and what that scrolls with" {
    try helpers.onFreshThread(timelinesOfAView);
}

test "parse2_real_members: a message of Web NFC and its records have what they were made with, and what is in them" {
    try helpers.onFreshThread(webNFC);
}

test "parse2_real_members: a rule, a declaration, a block and a function of the CSS Parser API have what they were made with" {
    try helpers.onFreshThread(cssParser);
}

test "parse2_real_members: a Bluetooth scan's filter has the names it was made with" {
    try helpers.onFreshThread(bluetoothFilter);
}

test "parse2_real_members: two kinds of DOMException, an input device and the length of a timeline are what they were made with" {
    try helpers.onFreshThread(exceptionsAndSmall);
}
