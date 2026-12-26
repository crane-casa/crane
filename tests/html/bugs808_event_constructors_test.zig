//! DOM 2.4, "constructing events", for every event interface a page's global
//! exposes (GitHub #808): the object has the type it was given, is not
//! trusted, reaches a listener, and each attribute returns the member of its
//! name. Fifty-five constructors did nothing: the event had no type, and
//! dispatchEvent() of it threw.
//!
//! An interface this test does not know fails it, by name: with a type alone
//! an event is made of it, or it is given a dictionary here. One whose
//! dictionary requires an object no page can make in Crane yet is listed as
//! that, so what is not covered is said and not passed over.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

/// Sets `report`, whose last lines are empty lists when all is well. Short, because the launcher prints only the end of a
/// long failure.
const every_event =
    \\const p = document.createElement('p'), input = document.createElement('input');
    \\// `needs`: the interface of a required member that nothing in Crane makes yet.
    \\class Needs { constructor(name) { this.name = name; } }
    \\const needs = name => { throw new Needs(name); };
    \\const track = () => needs('MediaStreamTrack'), audio = () => needs('AudioBuffer'), session = () => needs('XRSession');
    \\// What each constructor is given beside a type: its own dictionary's members, and one of a dictionary it inherits from.
    \\// (Four are not on the global today: DeviceChangeEvent, RTCTrackEvent, XRInputSourcesChangeEvent, XRVisibilityMaskChangeEvent.)
    \\const members = {
    \\  AudioProcessingEvent: () => ({ playbackTime: 0.5, inputBuffer: audio(), outputBuffer: audio() }),
    \\  AutofillEvent: () => ({ autofillValues: [[input, 'v']], allowRefill: false }),
    \\  BlobEvent: () => ({ data: new Blob(['x']), timecode: 5.5 }),
    \\  BluetoothAdvertisingEvent: () => ({ device: needs('BluetoothDevice') }),
    \\  BufferedChangeEvent: () => { const { buffered } = document.createElement('video'); return { addedRanges: buffered, removedRanges: buffered }; },
    \\  CapturedMouseEvent: () => ({ surfaceX: 3, surfaceY: 4 }),
    \\  CharacterBoundsUpdateEvent: () => ({ rangeStart: 1, rangeEnd: 2 }),
    \\  ClipboardChangeEvent: () => ({ types: ['text/plain', 'text/html'], changeId: 2n ** 70n }),
    \\  ContentVisibilityAutoStateChangeEvent: () => ({ skipped: true }),
    \\  DeviceChangeEvent: () => ({ devices: [] }),
    \\  DeviceMotionEvent: () => ({ acceleration: { x: 1, y: 2 }, accelerationIncludingGravity: { z: 3 }, rotationRate: { alpha: 4, beta: null, gamma: 6 }, interval: 7 }),
    \\  DeviceOrientationEvent: () => ({ alpha: 1, beta: 2.5, gamma: null, absolute: true }),
    \\  DocumentPictureInPictureEvent: () => ({ window }),
    \\  FormDataEvent: () => ({ formData: new FormData() }),
    \\  GPUUncapturedErrorEvent: () => ({ error: needs('GPUError') }),
    \\  HIDConnectionEvent: () => ({ device: needs('HIDDevice') }),
    \\  HIDInputReportEvent: () => ({ device: needs('HIDDevice') }),
    \\  InstallResultEvent: () => ({ result: 'invalid-data' }),
    \\  MediaEncryptedEvent: () => ({ initDataType: 'cenc', initData: new ArrayBuffer(2) }),
    \\  MediaKeyMessageEvent: () => ({ messageType: 'license-renewal', message: new ArrayBuffer(3) }),
    \\  MediaStreamTrackEvent: () => ({ track: track() }),
    \\  MIDIMessageEvent: () => ({ data: new Uint8Array([1, 2]) }),
    \\  NDEFReadingEvent: () => ({ serialNumber: '04:07', message: { records: [{ recordType: 'empty' }] } }),
    \\  NavigateEvent: () => ({ destination: needs('NavigationDestination') }),
    \\  // This page, the initial about:blank, has no entry.
    \\  NavigationCurrentEntryChangeEvent: () => ({ from: needs('NavigationHistoryEntry') }),
    \\  NavigationEvent: () => ({ dir: 'left', relatedTarget: p, detail: 8, view: window }),
    \\  OfflineAudioCompletionEvent: () => ({ renderedBuffer: audio() }),
    \\  PaymentMethodChangeEvent: () => ({ methodName: 'https://pay.example/', methodDetails: p }),
    \\  PictureInPictureEvent: () => ({ pictureInPictureWindow: needs('PictureInPictureWindow') }),
    \\  PortalActivateEvent: () => ({ data: p }),
    \\  PresentationConnectionAvailableEvent: () => ({ connection: needs('PresentationConnection') }),
    \\  PresentationConnectionCloseEvent: () => ({ reason: 'wentaway', message: 'm' }),
    \\  PromiseRejectionEvent: () => ({ promise: Promise.resolve(), reason: p }),
    \\  RTCDTMFToneChangeEvent: () => ({ tone: '#' }),
    \\  RTCDataChannelEvent: () => ({ channel: needs('RTCDataChannel') }),
    \\  RTCErrorEvent: () => ({ error: needs('RTCError') }),
    \\  RTCPeerConnectionIceErrorEvent: () => ({ address: '192.0.2.1', port: 4711, url: 'turn:turn.example', errorCode: 703, errorText: 'text' }),
    \\  RTCPeerConnectionIceEvent: () => ({ candidate: new RTCIceCandidate({ candidate: '', sdpMid: '0' }), url: 'stun:stun.example' }),
    \\  RTCTrackEvent: () => ({ track: track() }),
    \\  SFrameTransformErrorEvent: () => ({ frame: needs('RTCEncodedVideoFrame') }),
    \\  SensorErrorEvent: () => ({ error: new DOMException('m', 'NotReadableError') }),
    \\  SnapEvent: () => ({ snapTargetBlock: document, snapTargetInline: p }),
    \\  SpeechRecognitionErrorEvent: () => ({ error: 'aborted', message: 'm' }),
    \\  SpeechRecognitionEvent: () => ({ results: needs('SpeechRecognitionResultList') }),
    \\  SpeechSynthesisErrorEvent: () => ({ utterance: new SpeechSynthesisUtterance('u'), charIndex: 3, charLength: 4, elapsedTime: 0.5, name: 'n', error: 'canceled' }),
    \\  SpeechSynthesisEvent: () => ({ utterance: new SpeechSynthesisUtterance('u'), charIndex: 3, charLength: 4, elapsedTime: 0.5, name: 'n' }),
    \\  TaskPriorityChangeEvent: () => ({ previousPriority: 'background' }),
    \\  TextUpdateEvent: () => ({ updateRangeStart: 1, updateRangeEnd: 2, text: 't', selectionStart: 3, selectionEnd: 4 }),
    \\  USBConnectionEvent: () => ({ device: needs('USBDevice') }),
    \\  ValueEvent: () => ({ value: Symbol('v') }),
    \\  WebGLContextEvent: () => ({ statusMessage: 'lost' }),
    \\  WindowControlsOverlayGeometryChangeEvent: () => ({ titlebarAreaRect: new DOMRect(1, 2, 3, 4), visible: true }),
    \\  XRInputSourceEvent: () => ({ frame: needs('XRFrame') }),
    \\  XRInputSourcesChangeEvent: () => ({ session: session() }),
    \\  XRLayerEvent: () => ({ layer: needs('XRLayer') }),
    \\  XRReferenceSpaceEvent: () => ({ referenceSpace: needs('XRReferenceSpace') }),
    \\  XRSessionEvent: () => ({ session: session() }),
    \\  XRVisibilityMaskChangeEvent: () => ({ session: session() }),
    \\};
    \\const plain = v => v !== null && typeof v === 'object' && [Object.prototype, Array.prototype].includes(Object.getPrototypeOf(v));
    \\const returned = (value, given) => plain(given) ? value !== null && typeof value === 'object' && Object.keys(given).every(key => returned(value[key], given[key])) : Object.is(value, given);
    \\// An attribute that is an object made from its member, and shows less of it than was given.
    \\const madeOf = (name, member, value) => name === 'NDEFReadingEvent' && member === 'message' && value instanceof NDEFMessage;
    \\const isEvent = v => typeof v === 'function' && v.prototype && (v === Event || v.prototype instanceof Event);
    \\const names = Object.getOwnPropertyNames(globalThis).filter(name => /Event$/.test(name) && isEvent(globalThis[name])).sort();
    \\const check = (e, type, flags, faults) => {
    \\  if (e.type !== type) faults.push('type ' + JSON.stringify(e.type));
    \\  if (e.isTrusted !== false) faults.push('isTrusted ' + e.isTrusted);
    \\  if (!(e.timeStamp > 0)) faults.push('timeStamp ' + e.timeStamp);
    \\  if (e.bubbles !== flags || e.cancelable !== flags || e.composed !== flags) faults.push('flags');
    \\  let heard = null;
    \\  const target = new EventTarget();
    \\  target.addEventListener(type, got => heard = got);
    \\  try { target.dispatchEvent(e); } catch (error) { faults.push('dispatch: ' + error.name); }
    \\  if (heard !== e) faults.push('no listener heard it');
    \\};
    \\const wrong = [], unknown = [], none = [], unmade = [];
    \\let made = 0;
    \\for (const name of names) {
    \\  const Interface = globalThis[name], faults = [];
    \\  // The constructor takes no type: the one the user agent's event has.
    \\  const [type, args] = name === 'CaptureActionEvent' ? ['captureaction', []] : ['x', ['x']];
    \\  let wants = null;
    \\  try { check(new Interface(...args), type, false, faults); } catch (error) {
    \\    if (/Illegal constructor$/.test(error.message)) { none.push(name); continue; }
    \\    wants = error;
    \\  }
    \\  if (wants && !(name in members)) { unknown.push(name); continue; }
    \\  try {
    \\    const own = name === 'CaptureActionEvent' ? { action: 'last' } : name in members ? members[name]() : {};
    \\    const e = new Interface(...args, { bubbles: true, cancelable: true, composed: true, ...own });
    \\    made++;
    \\    check(e, type, true, faults);
    \\    for (const member in own) if (!(member in e ? returned(e[member], own[member]) || madeOf(name, member, e[member]) : member === 'allowRefill')) faults.push(member);
    \\  } catch (error) {
    \\    if (error instanceof Needs) unmade.push(name + '(' + error.name + ')'); else faults.push(String(error));
    \\  }
    \\  if (faults.length) wrong.push(name + ': ' + faults.join(', '));
    \\}
    \\const list = (what, of) => what + ' ' + of.length + ': ' + of.join(' ');
    \\globalThis.report = [names.length + ' event interfaces, ' + made + ' made with a dictionary', list('NEEDS AN OBJECT NO PAGE MAKES', unmade), list('NO CONSTRUCTOR', none), list('NOT IN THIS TEST', unknown), list('WRONG', wrong)].join('\n');
;

fn everyConstructor() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(every_event);
    const text = try page.evaluate("report");
    defer std.testing.allocator.free(text);
    if (std.mem.endsWith(u8, text, "\nNOT IN THIS TEST 0: \nWRONG 0: ")) return;
    std.debug.print("{s}\n", .{text});
    return error.EventConstructorDoesNothing;
}

test "every event interface the global exposes makes an event of the type and the members it is given, which reaches a listener" {
    try helpers.onFreshThread(everyConstructor);
}
