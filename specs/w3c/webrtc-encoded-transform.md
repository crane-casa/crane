## 1. Introduction

The
[\[WEBRTC-NV-USE-CASES\]](#biblio-webrtc-nv-use-cases "WebRTC Extended Use Cases")
document describes the use-case of

- Untrusted JavaScript Cloud Conferencing

which requires that the conferencing server does not have access to the
cleartext media (requirement N27).

This specification provides access to encoded media, which is the output
of the encoder part of a codec and the input to the decoder part of a
codec which allows the user agent to apply encryption locally.

The interface is inspired by
[\[WEBCODECS\]](#biblio-webcodecs "WebCodecs") to
provide access to such functionality while retaining the setup flow of
RTCPeerConnection

## 2. Specification

The Streams definition doesn't use WebIDL much, but the WebRTC spec
does. This specification shows the IDL extensions for WebRTC.

It uses an additional API on
[`RTCRtpSender`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpsender) and
[`RTCRtpReceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpreceiver) to insert the processing into the pipeline.

```
typedef (RTCRtpSFrameEncryptor or RTCRtpScriptTransform) RTCRtpSenderTransform;
typedef (RTCRtpSFrameDecryptor or RTCRtpScriptTransform) RTCRtpReceiverTransform;

// New methods for RTCRtpSender and RTCRtpReceiver
partial interface RTCRtpSender {
 attribute RTCRtpSenderTransform? transform;
};

partial interface RTCRtpReceiver {
 attribute RTCRtpReceiverTransform? transform;
};
```

This API allows manipulation of [encoded frames] in the media pipeline between
the processing steps of an
[`RTCRtpSender`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpsender)'s underlying [encoder] and [packetizer], and/or between an
[`RTCRtpReceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpreceiver)'s underlying [depacketizer] and [decoder].

The [encoder](#encoder) and
[depacketizer](#depacketizer)
each have a [\[\[processedFramesQueue\]\]] internal slot initialized to an
empty [queue](https://infra.spec.whatwg.org/#queue), and a
[\[\[transformFrameAlgorithm\]\]] internal slot initialized to
the [passthrough algorithm] which, given an [encoded
frame](#encoded-frames)
`frame`, is to return `frame`.

Whenever the [encoder](#encoder)
outputs an [encoded frame](#encoded-frames), the user agent MUST invoke the
[encoder](#encoder).[\[\[transformFrameAlgorithm\]\]](#transformframealgorithm) on it and pass the result to the associated
[packetizer](#packetizer) in place
of the original frame.

Whenever the [depacketizer](#depacketizer) outputs an [encoded
frame](#encoded-frames), the
user agent MUST invoke the
[depacketizer](#depacketizer).[\[\[transformFrameAlgorithm\]\]](#transformframealgorithm) on it and pass the result to the associated
[decoder](#decoder) in place of the
original frame.

### 2.1. Extension operation

At construction of each
[`RTCRtpTransceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtptransceiver), run the following steps:

1. Initialize
 [this](https://webidl.spec.whatwg.org/#this).`[[useSFrame]]` to undefined.

2. If [this](https://webidl.spec.whatwg.org/#this) is associated with a media description, initialize
 [this](https://webidl.spec.whatwg.org/#this).`[[useSFrame]]` from the media description. If
 [this](https://webidl.spec.whatwg.org/#this).`[[useSFrame]]` is true, enable SFrame RTP
 packetization for
 [this](https://webidl.spec.whatwg.org/#this).

3. Otherwise, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to run the following steps:

 1. If [this](https://webidl.spec.whatwg.org/#this).`[[useSFrame]]` is undefined, set
 [this](https://webidl.spec.whatwg.org/#this).`[[useSFrame]]` to false.

[`RTCRtpTransceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtptransceiver).`[[useSFrame]]` should be set either synchronously, in
case it is already tied to a SDP m-section, or asynchronously, before it
is associated to a SDP m-section. This ensures that
[`RTCRtpTransceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtptransceiver).`[[useSFrame]]` and the corresponding SDP are always
synchronized. By doing so, the handling related to the
negotiation-needed flag, like the [check the negotiation-needed
flag](https://w3c.github.io/webrtc-pc/#dfn-check-if-negotiation-is-needed) algorithm, does not need to take into account
[`RTCRtpTransceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtptransceiver).`[[useSFrame]]`.

At construction of each
[`RTCRtpSender`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpsender) or
[`RTCRtpReceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpreceiver), run the following steps:

1. Initialize
 [this](https://webidl.spec.whatwg.org/#this).`[[transform]]` to null.

2. Initialize
 [this](https://webidl.spec.whatwg.org/#this).`[[pipeToController]]` to null.

3. Initialize
 [this](https://webidl.spec.whatwg.org/#this).`[[frameSource]]` to
 [this](https://webidl.spec.whatwg.org/#this)'s [encoder](#encoder) if
 [this](https://webidl.spec.whatwg.org/#this) is an
 [`RTCRtpSender`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpsender) or
 [this](https://webidl.spec.whatwg.org/#this)'s
 [depacketizer](#depacketizer) otherwise.

#### 2.1.1. Stream processing

Streams backpressure can optimize throughput while limiting processing
and memory consumption by pausing data production as early as possible
in a data pipeline. This proves useful in contexts where reliability is
essential and latency is less of a concern. On the other hand, WebRTC
media pipelines favour low latency over reliability, for instance by
allowing to drop frames at various places and by using recovery
mechanisms. Buffering within a transform would add latency without
allowing web applications to adapt much. The User Agent is responsible
for doing these adaptations, especially since it controls both ends of
the transform. For those reasons, streams backpressure is disabled in
WebRTC encoded transforms.

The [readEncodedData] algorithm is given an
[`RTCRtpScriptTransformer`](#rtcrtpscripttransformer) `transformer` as parameter, and
`frame` as input. It is defined by running the following
steps:

1. Set `frame`.`[[owner]]` to
 `transformer`.[`[[frameSource]]`](#dom-rtcrtpscripttransformer-framesource-slot).

2. Set `frame`.`[[counter]]` to
 `transformer`.[`[[lastEnqueuedFrameCounter]]`](#dom-rtcrtpscripttransformer-lastenqueuedframecounter-slot).

3. If `frame`.`[[owner]]` is a
 [depacketizer](#depacketizer):

 1. If the relevant RTP packet contains the [RTP Header Extension
 for Absolute Capture
 Time](#biblio-rtp-ext-capture-time "RTP Header Extension for Absolute Capture Time"),
 set `frame`.`[[captureTime]]` to the [absolute
 capture
 timestamp](https://datatracker.ietf.org/doc/draft-ietf-avtcore-abs-capture-time/#absolute-capture-timestamp)
 field and set `frame`.`[[senderCaptureTimeOffset]]`
 to the [capture clock offset
 field](https://datatracker.ietf.org/doc/draft-ietf-avtcore-abs-capture-time/#estimated-capture-clock-offset)
 if it is present.

 2. Otherwise, if the relevant RTP packet does not contain the [RTP
 Header Extension for Absolute Capture
 Time](#biblio-rtp-ext-capture-time "RTP Header Extension for Absolute Capture Time")
 but a previous RTP packet did, set
 `frame`.`[[captureTime]]` to the result of
 calculating the absolute capture timestamp according to
 [timestamp
 interpolation](https://datatracker.ietf.org/doc/draft-ietf-avtcore-abs-capture-time/#timestamp-interpolation)
 and set `frame`.`[[senderCaptureTimeOffset]]` to the
 most recent value that was present.

 3. Otherwise, set `frame`.`[[captureTime]]` to undefined
 and set `frame`.`[[senderCaptureTimeOffset]]` to
 undefined.

4. If `frame`.`[[owner]]` is an
 [encoder](#encoder), set
 `frame`.`[[captureTime]]` to the capture timestamp using
 the methodology described in [RTP Header Extension for Absolute
 Capture Time
 § absolute-capture-timestamp](https://datatracker.ietf.org/doc/draft-ietf-avtcore-abs-capture-time/#absolute-capture-timestamp)
 and set frame.`[[senderCaptureTimeOffset]]` to undefined.

5. [Enqueue](https://streams.spec.whatwg.org/#readablestream-enqueue) `frame` into
 `transformer`.[`[[readable]]`](#dom-rtcrtpscripttransformer-readable-slot).

The [writeEncodedData] algorithm is given an
[`RTCRtpScriptTransformer`](#rtcrtpscripttransformer) `transformer` as parameter and a
`frame` as input. It is defined by running the following
steps:

1. If `frame`.`[[owner]]` is not equal to
 `transformer`.[`[[frameSource]]`](#dom-rtcrtpscripttransformer-framesource-slot), abort these steps and return [a promise resolved
 with](https://webidl.spec.whatwg.org/#a-promise-resolved-with) undefined. A processor cannot create frames, or
 move frames between streams.

2. If `frame`.`[[counter]]` is equal or smaller than
 `transformer`.`[[lastReceivedFrameCounter]]`, abort these
 steps and return [a promise resolved
 with](https://webidl.spec.whatwg.org/#a-promise-resolved-with) undefined. A processor cannot reorder frames,
 although it may delay them or drop them.

3. Set `transformer`.`[[lastReceivedFrameCounter]]` to
 `frame`.`[[counter]]`.

4. Let `data` be `frame`.`[[data]]`.

5. Let `serializedFrame` be
 [StructuredSerializeWithTransfer](https://html.spec.whatwg.org/multipage/structured-data.html#structuredserializewithtransfer)(`frame`, « `data` »).

6. Let `frameCopy` be
 [StructuredDeserializeWithTransfer](https://html.spec.whatwg.org/multipage/structured-data.html#structureddeserializewithtransfer)(`serializedFrame`,
 `frame`'s [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm)).

7. Let `processedFrame` be `frameCopy`'s
 underlying [encoded frame](#encoded-frames).

8. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel),
 [enqueue](https://infra.spec.whatwg.org/#queue-enqueue) `processedFrame` onto
 `transformer`.[`[[frameSource]]`](#dom-rtcrtpscripttransformer-framesource-slot).[\[\[processedFramesQueue\]\]](#processedframesqueue).

9. Return [a promise resolved
 with](https://webidl.spec.whatwg.org/#a-promise-resolved-with) undefined.

On the sender side, as part of
[readEncodedData](#abstract-opdef-readencodeddata), frames produced by the
[encoder](#encoder) MUST be
[enqueued](https://streams.spec.whatwg.org/#readablestream-enqueue) into
`transformer`.[`[[readable]]`](#dom-rtcrtpscripttransformer-readable-slot) in the [encoder](#encoder)'s output order. As
[writeEncodedData](#abstract-opdef-writeencodeddata) ensures that the transform cannot reorder
frames, the encoder's output order is also the order followed by
packetizers to generate RTP packets and assign RTP packet sequence
numbers. The [packetizer](#packetizer) may expect the transformed data to still conform to the
original format, e.g. a series of NAL units separated by Annex B start
codes.

On the receiver side, as part of
[readEncodedData](#abstract-opdef-readencodeddata), frames produced by the
[depacketizer](#depacketizer)
MUST be
[enqueued](https://streams.spec.whatwg.org/#readablestream-enqueue) into
`transformer`.[`[[readable]]`](#dom-rtcrtpscripttransformer-readable-slot) in the same [encoder](#encoder)'s output order. To ensure the order is respected, the
[depacketizer](#depacketizer)
will typically use RTP packet sequence numbers to reorder RTP packets as
needed before
[enqueuing](https://streams.spec.whatwg.org/#readablestream-enqueue) frames into
`transformer`.[`[[readable]]`](#dom-rtcrtpscripttransformer-readable-slot). As
[writeEncodedData](#abstract-opdef-writeencodeddata) ensures that the transform cannot reorder
frames, this will be the order expected by the
[decoder](#decoder).

#### 2.1.2. RTCRtpTransform common processing

An RTCRtpTransform has a private slot:

- `[[owner]]` of type
 [`RTCRtpSender`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpsender) or
 [`RTCRtpReceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpreceiver), initialized to null.

Each RTCRtpTransform has an [association
algorithm]
and a [disassociation
algorithm], both empty by default.

### 2.2. Extension attribute

The [`transform`] getter steps are to return
[this](https://webidl.spec.whatwg.org/#this).`[[transform]]`. The setter steps are:

1. Let `transform` be the argument to the setter.

2. Let `transceiver` be the
 [`RTCRtpTransceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtptransceiver) associated to
 [this](https://webidl.spec.whatwg.org/#this).

3. If `transform`.`[[useSFrame]]` is true, run the following
 steps:

 1. If `transceiver`.`[[useSFrame]]` is false, throw a
 [`InvalidModificationError`](https://webidl.spec.whatwg.org/#invalidmodificationerror) and abort these steps.

 2. Otherwise, if `transceiver`.`[[useSFrame]]` is
 undefined, run the following steps:

 1. Set `transceiver`.`[[useSFrame]]` to true.

 2. Enable SFrame RTP packetization for
 `transceiver`.

4. Otherwise, run the following steps:

 1. If `transceiver`.`[[useSFrame]]` is true, throw a
 [`InvalidModificationError`](https://webidl.spec.whatwg.org/#invalidmodificationerror) and abort these steps.

 2. Set `transceiver`.`[[useSFrame]]` to false.

5. If `transform` is not null and
 `transform`.`[[owner]]` is not null, throw a
 [`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror) and abort these steps.

6. Set `transform`.`[[owner]]` to
 [this](https://webidl.spec.whatwg.org/#this).

7. Let `oldTransform` be
 [this](https://webidl.spec.whatwg.org/#this).`[[transform]]`.

8. If `oldTransform` is not null, run
 `oldTransform`'s [disassociation
 algorithm](#abstract-opdef-rtcrtptransform-disassociation-algorithm).

9. Set [this](https://webidl.spec.whatwg.org/#this).`[[transform]]` to `transform`.

10. If `transform` is not null, run `transform`'s
 [association
 algorithm](#abstract-opdef-rtcrtptransform-association-algorithm) with
 [this](https://webidl.spec.whatwg.org/#this).

11. If `transform` is null, run the following steps:

 1. Let `frameSource` be
 [this](https://webidl.spec.whatwg.org/#this).`[[frameSource]]`.

 2. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel), set
 `frameSource`.[\[\[transformFrameAlgorithm\]\]](#transformframealgorithm) to the [passthrough
 algorithm](#passthrough-algorithm).

This algorithm is defined so that transforms can be updated dynamically.
There is no guarantee on which frame will happen the switch from the
previous transform to the new transform.

If a web application sets the transform synchronously at creation of the
[`RTCRtpSender`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpsender) (for instance when calling addTrack), the transform
will receive the first frame generated by the
[`RTCRtpSender`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpsender)'s encoder. Similarly, if a web application sets the
transform synchronously at creation of the
[`RTCRtpReceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpreceiver) (for instance when calling addTrack, or at track event
handler), the transform will receive the first full frame generated by
the
[`RTCRtpReceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpreceiver)'s packetizer.

## 3. SFrame transforms

The APIs presented in this section allow applications to process SFrame
data using specific cipher suites defined in
[\[RFC9605\]](#biblio-rfc9605 "Secure Frame (SFrame): Lightweight Authenticated Encryption for Real-Time Media").

```
// List of supported cipher suites, as defined in [[RFC9605]] section 4.5 and in https://datatracker.ietf.org/doc/draft-barnes-sframe-iana-256/.
enum SFrameCipherSuite {
 "AES_128_CTR_HMAC_SHA256_80",
 "AES_128_CTR_HMAC_SHA256_64",
 "AES_128_CTR_HMAC_SHA256_32",
 "AES_128_GCM_SHA256_128",
 "AES_256_GCM_SHA512_128",
 "AES_256_CTR_HMAC_SHA512_80",
 "AES_256_CTR_HMAC_SHA512_64",
 "AES_256_CTR_HMAC_SHA512_32"
};

dictionary SFrameTransformOptions {
 required SFrameCipherSuite cipherSuite;
};

enum SFrameType {
 "per-frame",
 "per-packet"
};

dictionary RTCRtpSFrameEncryptorOptions : SFrameTransformOptions {
 SFrameType type = "per-frame";
};

typedef [EnforceRange] unsigned long long SmallCryptoKeyID;
typedef (SmallCryptoKeyID or bigint) CryptoKeyID;

interface mixin SFrameEncryptorManager {
 Promise<undefined> setEncryptionKey(CryptoKey key, CryptoKeyID keyId);
};

interface mixin SFrameDecryptorManager {
 Promise<undefined> addDecryptionKey(CryptoKey key, CryptoKeyID keyId);
 Promise<undefined> removeDecryptionKey(CryptoKeyID keyId);
 attribute EventHandler onerror;
};

[Exposed=Window]
interface RTCRtpSFrameEncryptor {
 constructor(RTCRtpSFrameEncryptorOptions options);
};
RTCRtpSFrameEncryptor includes SFrameEncryptorManager;

[Exposed=Window]
interface RTCRtpSFrameDecryptor : EventTarget {
 constructor(SFrameTransformOptions options);
};
RTCRtpSFrameDecryptor includes SFrameDecryptorManager;

[Exposed=(Window,DedicatedWorker)]
interface SFrameEncryptorStream {
 constructor(SFrameTransformOptions options);
};
SFrameEncryptorStream includes GenericTransformStream;
SFrameEncryptorStream includes SFrameEncryptorManager;

[Exposed=(Window,DedicatedWorker)]
interface SFrameDecryptorStream : EventTarget {
 constructor(SFrameTransformOptions options);
};
SFrameDecryptorStream includes GenericTransformStream;
SFrameDecryptorStream includes SFrameDecryptorManager;

enum SFrameTransformErrorEventType {
 "authentication",
 "keyID",
 "syntax"
};

[Exposed=(Window,DedicatedWorker)]
interface SFrameTransformErrorEvent : Event {
 constructor(DOMString type, SFrameTransformErrorEventInit eventInitDict);

 readonly attribute SFrameTransformErrorEventType errorType;
 readonly attribute CryptoKeyID? keyID;
 readonly attribute (RTCEncodedVideoFrame or RTCEncodedAudioFrame) frame;
};

dictionary SFrameTransformErrorEventInit : EventInit {
 required SFrameTransformErrorEventType errorType;
 required (RTCEncodedVideoFrame or RTCEncodedAudioFrame) frame;
 CryptoKeyID? keyID;
};
```

The
[`new RTCRtpSFrameEncryptor(``options``)`] constructor
steps are:

1. Let `options` be the method's first argument.

2. Run the [SFrame initialization
 algorithm](#sframe-initialization-algorithm) with `this` and `options`.

3. Set `this`.`[[role]]` to \'encrypt\'.

4. Set `this`.`[[useSFrame]]` to true.

The
[`new RTCRtpSFrameDecryptor(``options``)`] constructor
steps are:

1. Let `options` be the method's first argument.

2. Run the [SFrame initialization
 algorithm](#sframe-initialization-algorithm) with `this` and `options`.

3. Set `this`.`[[role]]` to \'decrypt\'.

4. Set `this`.`[[useSFrame]]` to true.

The
[`new SFrameEncryptorStream(``options``)`] constructor
steps are:

1. Let `options` be the method's first argument.

2. Run the [SFrame initialization
 algorithm](#sframe-initialization-algorithm) with `this` and `options`.

3. Set `this`.`[[role]]` to \'encrypt\'.

The
[`new SFrameDecryptorStream(``options``)`] constructor
steps are:

1. Let `options` be the method's first argument.

2. Run the [SFrame initialization
 algorithm](#sframe-initialization-algorithm) with `this` and `options`.

3. Set `this`.`[[role]]` to \'decrypt\'.

### 3.1. Algorithms

The [SFrame initialization algorithm], given `this`
and `options`, runs these steps:

1. Let `transformAlgorithm` be an algorithm which takes a
 `frame` as input and runs the [SFrame transform
 algorithm](#sframe-transform-algorithm) with `this` and `frame`.

2. If
 `options`\[\"[`type`](#dom-rtcrtpsframeencryptoroptions-type)\"\] is
 [present](https://infra.spec.whatwg.org/#map-exists), run these steps:

 1. If
 `options`\[\"[`type`](#dom-rtcrtpsframeencryptoroptions-type)\"\] is \'per-frame\', use per-frame sending as
 defined in
 [\[RTP-SFRAME-PAYLOAD\]](#biblio-rtp-sframe-payload "RTP Payload Format for SFrame").

 2. Otherwise, use per-packet sending as defined in
 [\[RTP-SFRAME-PAYLOAD\]](#biblio-rtp-sframe-payload "RTP Payload Format for SFrame").

3. Set `this`.`[[transform]]` to a new
 [`TransformStream`](https://streams.spec.whatwg.org/#transformstream).

4. [Set
 up](https://streams.spec.whatwg.org/#readablestream-set-up)
 [this](https://webidl.spec.whatwg.org/#this).`[[transform]]` with
 [transformAlgorithm](https://streams.spec.whatwg.org/#transformstream-set-up-transformalgorithm) set to `transformAlgorithm`.

5. Set `this`.`[[cipherSuite]]` to
 `options`\[\"[`cipherSuite`](#dom-sframetransformoptions-ciphersuite)\"\].

6. Set `this`.`[[readable]]` to
 `this`.`[[transform]]`.`[[readable]]`.

7. Set `this`.`[[writable]]` to
 `this`.`[[transform]]`.`[[writable]]`.

The [SFrame transform algorithm], given `this` and
`frame`, runs these steps:

1. Let `role` be `this`.`[[role]]`.

2. If `this`.`[[owner]]` is an
 [`RTCRtpSender`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpsender), set `role` to \'encrypt\'.

3. If `this`.`[[owner]]` is an
 [`RTCRtpReceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpreceiver), set `role` to \'decrypt\'.

4. Let `data` be undefined.

5. If `frame` is a
 [`BufferSource`](https://webidl.spec.whatwg.org/#BufferSource), set `data` to `frame`.

6. If `frame` is a
 [`RTCEncodedAudioFrame`](#rtcencodedaudioframe), set `data` to
 `frame`.[`data`](#dom-rtcencodedaudioframe-data)

7. If `frame` is a
 [`RTCEncodedVideoFrame`](#rtcencodedvideoframe), set `data` to
 `frame`.[`data`](#dom-rtcencodedvideoframe-data)

8. If `data` is undefined, abort these steps.

9. Let `buffer` be the result of running the SFrame
 algorithm with `data`,
 `this`.`[[cipherSuite]]`, and `role` as
 parameters. This algorithm is defined by
 [\[RFC9605\]](#biblio-rfc9605 "Secure Frame (SFrame): Lightweight Authenticated Encryption for Real-Time Media")
 and returns an
 [`ArrayBuffer`](https://webidl.spec.whatwg.org/#idl-ArrayBuffer).

10. If the SFrame algorithm exits abruptly with an error, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to run the following sub steps:

 1. If the processing fails on decryption side due to
 `data` not following the SFrame format, [fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [`error`](#dom-sframedecryptormanager-onerror) at `this`, using the
 [`SFrameTransformErrorEvent`](#sframetransformerrorevent) interface with its
 [`errorType`](#dom-sframetransformerrorevent-errortype) attribute set to
 [`syntax`](#dom-sframetransformerroreventtype-syntax) and its
 [`frame`](#dom-sframetransformerrorevent-frame) attribute set to `frame`.

 2. If the processing fails on decryption side due to the key
 identifier parsed in `data` being unknown, [fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [`error`](#dom-sframedecryptormanager-onerror) at `this`, using the
 [`SFrameTransformErrorEvent`](#sframetransformerrorevent) interface with its
 [`errorType`](#dom-sframetransformerrorevent-errortype) attribute set to
 [`keyID`](#dom-sframetransformerroreventtype-keyid), its
 [`frame`](#dom-sframetransformerrorevent-frame) attribute set to `frame` and its
 [`keyID`](#dom-sframetransformerrorevent-keyid) attribute set to the keyID value parsed in the
 SFrame header.

 3. If the processing fails on decryption side due to validation of
 the authentication tag, [fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [`error`](#dom-sframedecryptormanager-onerror) at `this`, using the
 [`SFrameTransformErrorEvent`](#sframetransformerrorevent) interface with its
 [`errorType`](#dom-sframetransformerrorevent-errortype) attribute set to
 [`authentication`](#dom-sframetransformerroreventtype-authentication) and its
 [`frame`](#dom-sframetransformerrorevent-frame) attribute set to `frame`.

 4. Abort these steps.

11. If `frame` is a
 [`BufferSource`](https://webidl.spec.whatwg.org/#BufferSource), set `frame` to `buffer`.

12. If `frame` is a
 [`RTCEncodedAudioFrame`](#rtcencodedaudioframe), set
 `frame`.[`data`](#dom-rtcencodedaudioframe-data) to `buffer`.

13. If `frame` is a
 [`RTCEncodedVideoFrame`](#rtcencodedvideoframe), set
 `frame`.[`data`](#dom-rtcencodedvideoframe-data) to `buffer`.

14. [Enqueue](https://streams.spec.whatwg.org/#readablestream-enqueue) `frame` in
 `this`.`[[transform]]`.

### 3.2. Methods

The
[`setEncryptionKey(``key``, ``keyId``)`] method steps are:

1. Let `promise` be [a new
 promise](https://webidl.spec.whatwg.org/#a-new-promise).

2. If `keyId` is a
 [`bigint`](https://webidl.spec.whatwg.org/#idl-bigint) which cannot be represented as a integer between 0
 and 2^64^-1 inclusive,
 [reject](https://webidl.spec.whatwg.org/#reject) `promise` with a
 [`RangeError`](https://webidl.spec.whatwg.org/#exceptiondef-rangeerror) exception and abort these steps.

3. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel), run the following steps:

 1. Set the SFrame transform encryption algorithm's key material to
 `key` and `keyId`, as defined by
 [\[RFC9605\]](#biblio-rfc9605 "Secure Frame (SFrame): Lightweight Authenticated Encryption for Real-Time Media").

 2. If setting the key material fails, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [reject](https://webidl.spec.whatwg.org/#reject) `promise` with an
 [`InvalidModificationError`](https://webidl.spec.whatwg.org/#invalidmodificationerror) exception and abort these steps.

 3. [Queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [resolve](https://webidl.spec.whatwg.org/#resolve) `promise` with undefined.

4. Return `promise`.

The
[`addDecryptionKey(``key``, ``keyId``)`] method steps are:

1. Let `promise` be [a new
 promise](https://webidl.spec.whatwg.org/#a-new-promise).

2. If `keyId` is a
 [`bigint`](https://webidl.spec.whatwg.org/#idl-bigint) which cannot be represented as a integer between 0
 and 2^64^-1 inclusive,
 [reject](https://webidl.spec.whatwg.org/#reject) `promise` with a
 [`RangeError`](https://webidl.spec.whatwg.org/#exceptiondef-rangeerror) exception, and abort these steps.

3. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel), run the following steps:

 1. Let `keyStore` be the key store used for the SFrame
 transform algorithm, as defined by
 [\[RFC9605\]](#biblio-rfc9605 "Secure Frame (SFrame): Lightweight Authenticated Encryption for Real-Time Media").

 2. [Set](https://infra.spec.whatwg.org/#map-set) `keyStore`\[`keyId`\] to
 `key`.

 3. If setting the key material fails, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [reject](https://webidl.spec.whatwg.org/#reject) `promise` with an
 [`InvalidModificationError`](https://webidl.spec.whatwg.org/#invalidmodificationerror) exception and abort these steps.

 4. [Queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [resolve](https://webidl.spec.whatwg.org/#resolve) `promise` with undefined.

4. Return `promise`.

The
[`removeDecryptionKey(``keyId``)`] method steps are:

1. Let `promise` be [a new
 promise](https://webidl.spec.whatwg.org/#a-new-promise).

2. If `keyId` is a
 [`bigint`](https://webidl.spec.whatwg.org/#idl-bigint) which cannot be represented as a integer between 0
 and 2^64^-1 inclusive,
 [reject](https://webidl.spec.whatwg.org/#reject) `promise` with a
 [`RangeError`](https://webidl.spec.whatwg.org/#exceptiondef-rangeerror) exception, and abort these steps.

3. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel), run the following steps:

 1. Let `keyStore` be the key store used for the SFrame
 transform algorithm, as defined by
 [\[RFC9605\]](#biblio-rfc9605 "Secure Frame (SFrame): Lightweight Authenticated Encryption for Real-Time Media").

 2. [Remove](https://infra.spec.whatwg.org/#map-remove) `keyStore`\[`keyId`\].

 3. [Queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [resolve](https://webidl.spec.whatwg.org/#resolve) `promise` with undefined.

4. Return `promise`.

## 4. Script Transform

In this section, the capture system refers to the system where media is
sourced from and the sender system refers to the system that is sending
RTP and RTCP packets to the receiver system where
[`RTCEncodedFrameMetadata`](#dictdef-rtcencodedframemetadata) data is populated.

### [4.1. ][[`RTCEncodedFrameMetadata`] dictionary]
```
dictionary RTCEncodedFrameMetadata {
 unsigned long synchronizationSource;
 octet payloadType;
 sequence<unsigned long> contributingSources;
 unsigned long rtpTimestamp;
 DOMHighResTimeStamp receiveTime;
 DOMHighResTimeStamp captureTime;
 DOMHighResTimeStamp senderCaptureTimeOffset;
 DOMString mimeType;
};
```

#### 4.1.1. Members

[`synchronizationSource`], of type [unsigned long](https://webidl.spec.whatwg.org/#idl-unsigned-long)[unsigned long]

: The synchronization source (ssrc) identifier is an unsigned integer
 value per
 [\[RFC3550\]](#biblio-rfc3550 "RTP: A Transport Protocol for Real-Time Applications")
 used to identify the stream of RTP packets that the encoded frame
 object is describing.

[`payloadType`], of type [octet](https://webidl.spec.whatwg.org/#idl-octet)[octet]

: The payload type is an unsigned integer value in the range from 0 to
 127 per
 [\[RFC3550\]](#biblio-rfc3550 "RTP: A Transport Protocol for Real-Time Applications")
 that is used to describe the format of the RTP payload.

[`contributingSources`], of type `sequence<unsigned long>`[sequence\<unsigned long\>]

: The list of contribution sources (csrc list) as defined in
 [\[RFC3550\]](#biblio-rfc3550 "RTP: A Transport Protocol for Real-Time Applications").

[`rtpTimestamp`], of type [unsigned long](https://webidl.spec.whatwg.org/#idl-unsigned-long)[unsigned long]

: The RTP timestamp identifier is an unsigned integer value per
 [\[RFC3550\]](#biblio-rfc3550 "RTP: A Transport Protocol for Real-Time Applications")
 that reflects the sampling instant of the first octet in the RTP
 data packet.

[`receiveTime`], of type [DOMHighResTimeStamp](https://w3c.github.io/hr-time/#typedefdef-domhighrestimestamp)[DOMHighResTimeStamp]

: For frames coming from an RTCRtpReceiver, represents the timestamp
 of the last received packet used to produce this media frame. This
 timestamp is relative to
 [`Performance`](https://w3c.github.io/hr-time/#performance).[`timeOrigin`](https://w3c.github.io/hr-time/#dom-performance-timeorigin).

[`captureTime`], of type [DOMHighResTimeStamp](https://w3c.github.io/hr-time/#typedefdef-domhighrestimestamp)[DOMHighResTimeStamp]

: The capture time of this frame in the capture system's clock. On
 populating this member, the user agent MUST return the value of the
 frame's `[[captureTime]]` slot, shifted to be relative to
 [`Performance`](https://w3c.github.io/hr-time/#performance).[`timeOrigin`](https://w3c.github.io/hr-time/#dom-performance-timeorigin).

[`senderCaptureTimeOffset`], of type [DOMHighResTimeStamp](https://w3c.github.io/hr-time/#typedefdef-domhighrestimestamp)[DOMHighResTimeStamp]

: The
 [`senderCaptureTimeOffset`](#dom-rtcencodedframemetadata-sendercapturetimeoffset) is the sender system's estimate of the offset
 between its own NTP clock and the capture system's NTP clock, for
 the same frame that the
 [`captureTime`](#dom-rtcencodedframemetadata-capturetime) was originated from. On populating this member, the
 user agent MUST return the value of the frame's
 `[[senderCaptureTimeOffset]]` slot.

[`mimeType`], of type [DOMString](https://webidl.spec.whatwg.org/#idl-DOMString)[DOMString]

: The codec MIME media type/subtype defined in the IANA media types
 registry
 [\[IANA-MEDIA-TYPES\]](#biblio-iana-media-types "Media Types"),
 e.g. audio/opus or video/VP8.

### [4.2. ][[`RTCEncodedVideoFrameMetadata`] dictionary]
```
dictionary RTCEncodedVideoFrameMetadata : RTCEncodedFrameMetadata {
 unsigned long long frameId;
 sequence<unsigned long long> dependencies;
 unsigned short width;
 unsigned short height;
 unsigned long spatialIndex;
 unsigned long temporalIndex;
 long long timestamp; // microseconds
};
```

#### 4.2.1. Members

[`frameId`], of type [unsigned long long](https://webidl.spec.whatwg.org/#idl-unsigned-long-long)[unsigned long long]

: An identifier for the encoded frame, monotonically increasing in
 decode order. Its lower 16 bits match the frame_number of the AV1
 Dependency Descriptor Header Extension defined in Appendix A of
 [\[AV1-RTP-SPEC\]](#biblio-av1-rtp-spec "RTP Payload Format For AV1"),
 if present. Only present for received frames if the Dependency
 Descriptor Header Extension is present.

[`dependencies`], of type `sequence<unsigned long long>`[sequence\<unsigned long long\>]

: List of frameIds of frames this frame references. Only present for
 received frames if the AV1 Dependency Descriptor Header Extension
 defined in Appendix A of
 [\[AV1-RTP-SPEC\]](#biblio-av1-rtp-spec "RTP Payload Format For AV1")
 is present.

[`timestamp`], of type [long long](https://webidl.spec.whatwg.org/#idl-long-long)[long long]

: The media presentation timestamp (PTS) in microseconds of raw frame,
 matching the
 [`timestamp`](https://w3c.github.io/webcodecs/#dom-videoframe-timestamp) for raw frames which correspond to this frame.

### [4.3. ][[`RTCEncodedVideoFrame`] interface]
```
dictionary RTCEncodedVideoFrameOptions {
 RTCEncodedVideoFrameMetadata metadata;
};

// New interfaces to define RTC specific encoded video and audio frames used by RTCRtpScriptTransform.
[Exposed=(Window,DedicatedWorker), Serializable]
interface RTCEncodedVideoFrame {
 constructor(RTCEncodedVideoFrame originalFrame, optional RTCEncodedVideoFrameOptions options = );
 readonly attribute EncodedVideoChunkType type;
 attribute ArrayBuffer data;
 RTCEncodedVideoFrameMetadata getMetadata();
};
```

#### 4.3.1. Constructor

[`constructor()`]

: Creates a new
 [`RTCEncodedVideoFrame`](#rtcencodedvideoframe) from the given `originalFrame` and
 `options`.`[metadata]`. The newly created frame is
 completely independent of `originalFrame`, with its
 `[[data]]` being a deep copy of
 `originalFrame`.`[[data]]`. The new frame's
 `[[metadata]]` is a deep copy of
 `originalFrame`.`[[metadata]]`, with fields replaced with
 deep copies of the fields present in
 `options`.`[metadata]`.

 When called, run the following steps:

 1. Set this.`[[type]]` to `originalFrame`.`[[type]]`.

 2. Let this.`[[data]]` be the result of
 [\[CloneArrayBuffer\]](#biblio-clonearraybuffer "CloneArrayBuffer")(`originalFrame`.`[[data]]`,
 0,
 `originalFrame`.`[[data]]`.`[[ArrayBufferByteLength]]`).

 3. Let `[[metadata]]` represent the metadata associated with this
 newly constructed frame.

 1. For each {`[[key]]`,`[[value]]`} pair of
 `originalFrame`.`[[getMetadata()]]`, set
 `[[metadata]]`.`[[key]]` to a deep copy of `[[value]]`.

 2. For each {`[[key]]`,`[[value]]`} pair of
 `options`.`[metadata]`, set
 `[[metadata]]`.`[[key]]` to a deep copy of `[[value]]`.

#### 4.3.2. Members

[`type`], of type [EncodedVideoChunkType](https://w3c.github.io/webcodecs/#enumdef-encodedvideochunktype), readonly[EncodedVideoChunkType]

: The type attribute allows the application to determine when a frame
 is a key frame or a delta frame. On getting,
 `this`.`[[type]]` MUST be returned.

[`data`], of type [ArrayBuffer](https://webidl.spec.whatwg.org/#idl-ArrayBuffer)[ArrayBuffer]

: The encoded frame data. The format of the data depends on the video
 codec that is used to encode/decode the frame which can be
 determined by looking at the
 [`mimeType`](#dom-rtcencodedframemetadata-mimetype). For [SVC](https://w3c.github.io/webrtc-svc/), each
 spatial layer is transformed separately. On getting,
 `this`.`[[data]]` MUST be returned. On setting,
 `this`.`[[data]]` MUST be set to the new value.

 Since packetizers may drop certain elements, e.g. AV1 temporal
 delimiter OBUs, the input to a receive-side transform may be
 different from the output of a send-side transform.

 The following table gives a number of examples:

 mimeType

 Data format

 video/VP8

 The data starts with the \"uncompressed data chunk\" defined in
 [section
 9.1](https://datatracker.ietf.org/doc/html/rfc6386#section-9.1) of
 [\[RFC6386\]](#biblio-rfc6386 "VP8 Data Format and Decoding Guide")
 and is followed by the rest of the frame data. The [VP8 payload
 descriptor](https://www.rfc-editor.org/rfc/rfc7741#section-4.1) is
 not accessible.

 video/VP9

 The data is a frame as described in Section 6 of
 [\[VP9\]](#biblio-vp9 "VP9 Bitstream & Decoding Process Specification").
 The [VP9 payload
 descriptor](https://datatracker.ietf.org/doc/html/draft-ietf-payload-vp9#section-4.2)
 is not accessible.

 video/H264

 The data is a series of NAL units in Annex B format, as defined in
 [\[ITU-T-REC-H.264\]](#biblio-itu-t-rec-h264 "H.264 : Advanced video coding for generic audiovisual services")
 Annex B.

 video/AV1

 The data is a series of OBUs compliant to the [low-overhead
 bitstream
 format](https://aomediacodec.github.io/av1-spec/#low-overhead-bitstream-format)
 as described in Section 5 of
 [\[AV1\]](#biblio-av1 "AV1 Bitstream & Decoding Process Specification").
 The [AV1 aggregation
 header](https://aomediacodec.github.io/av1-rtp-spec/#aggregation-header)
 is not accessible.

#### 4.3.3. Methods

[`getMetadata()`]

: Returns the metadata associated with the frame.

#### 4.3.4. Serialization

[`RTCEncodedVideoFrame`](#rtcencodedvideoframe) objects are [serializable
objects](https://html.spec.whatwg.org/multipage/structured-data.html#serializable-objects). Their [serialization
steps](https://html.spec.whatwg.org/multipage/structured-data.html#serialization-steps), given `value`, `serialized`, and
`forStorage`, are:

1. If `forStorage` is true, then throw a
 [`DataCloneError`](https://webidl.spec.whatwg.org/#datacloneerror).

2. Set `serialized`.`[[type]]` to the value of
 `value`.`[[type]]`.

3. Set `serialized`.`[[metadata]]` to an internal
 representation of `value`'s metadata.

4. Set `serialized`.`[[data]]` to the
 [sub-serialization](https://html.spec.whatwg.org/multipage/structured-data.html#sub-serialization) of `value`.`[[data]]`.

Their [deserialization
steps](https://html.spec.whatwg.org/multipage/structured-data.html#deserialization-steps), given `serialized`, `value` and
`realm`, are:

1. Set `value`.`[[type]]` to
 `serialized`.`[[type]]`.

2. Set `value`'s metadata to the platform object
 representation of `serialized`.`[[metadata]]`.

3. Set `value`.`[[data]]` to the
 [sub-deserialization](https://html.spec.whatwg.org/multipage/structured-data.html#sub-deserialization) of `serialized`.`[[data]]`.

The internal form of a serialized RTCEncodedVideoFrame is not
observable; it is defined chiefly so that it can be used with frame
cloning in the
[writeEncodedData](#abstract-opdef-writeencodeddata) algorithm and in the
[`structuredClone()`](https://html.spec.whatwg.org/multipage/structured-data.html#dom-structuredclone) operation. An implementation is therefore free to
choose whatever method works best.

### [4.4. ][[`RTCEncodedAudioFrameMetadata`] dictionary]
```
dictionary RTCEncodedAudioFrameMetadata : RTCEncodedFrameMetadata {
 short sequenceNumber;
 double audioLevel;
};
```

#### 4.4.1. Members

[`sequenceNumber`], of type [short](https://webidl.spec.whatwg.org/#idl-short)[short]

: The RTP sequence number as defined in
 [\[RFC3550\]](#biblio-rfc3550 "RTP: A Transport Protocol for Real-Time Applications").
 Only exists for incoming audio frames.

 Comparing two sequence numbers requires serial number arithmetic
 described in
 [\[RFC1982\]](#biblio-rfc1982 "Serial Number Arithmetic").

[`audioLevel`], of type [double](https://webidl.spec.whatwg.org/#idl-double)[double]

: The audio level of this frame. The value is between 0..1 (linear),
 where 1.0 represents 0 dBov, 0 represents silence, and 0.5
 represents approximately 6 dBSPL change in the sound pressure level
 from 0 dBov.

 If the frame comes from a remotely sourced track, this MUST be
 converted from the level value defined in
 [\[RFC6464\]](#biblio-rfc6464 "A Real-time Transport Protocol (RTP) Header Extension for Client-to-Mixer Audio Level Indication").
 If the
 [\[RFC6464\]](#biblio-rfc6464 "A Real-time Transport Protocol (RTP) Header Extension for Client-to-Mixer Audio Level Indication")
 header extension is not present in the received packets of the
 frame, this value MUST be absent. This RFC defines the audio level
 as an integral value from 0 to 127 representing the audio level in
 negative decibels relative to the loudest signal that the system
 could possibly encode. Thus, 0 represents the loudest signal the
 system could possibly encode, and 127 represents silence. To convert
 these values to the linear 0..1 range, a value of 127 is converted
 to 0, and all other values are converted using the equation:
 `10^(-rfc_level/20)`.

 If the frame comes from a locally sourced track, the level MUST be
 taken directly from the source and used as input to generate a value
 for the
 [\[RFC6464\]](#biblio-rfc6464 "A Real-time Transport Protocol (RTP) Header Extension for Client-to-Mixer Audio Level Indication")
 header extension, if negotiated.

### [4.5. ][[`RTCEncodedAudioFrame`] interface]
```
dictionary RTCEncodedAudioFrameOptions {
 RTCEncodedAudioFrameMetadata metadata;
};

[Exposed=(Window,DedicatedWorker), Serializable]
interface RTCEncodedAudioFrame {
 constructor(RTCEncodedAudioFrame originalFrame, optional RTCEncodedAudioFrameOptions options = );
 attribute ArrayBuffer data;
 RTCEncodedAudioFrameMetadata getMetadata();
};
```

#### 4.5.1. Constructor

[`constructor()`]

: Creates a new
 [`RTCEncodedAudioFrame`](#rtcencodedaudioframe) from the given `originalFrame` and
 `options`.`[metadata]`. The newly created frame is
 completely independent of `originalFrame`, with its
 `[[data]]` being a deep copy of
 `originalFrame`.`[[data]]`. The new frame's
 `[[metadata]]` is a deep copy of
 `originalFrame`.`[[metadata]]`, with fields replaced with
 deep copies of the fields present in
 `options`.`[metadata]`.

 When called, run the following steps:

 1. Let this.`[[data]]` be the result of
 [\[CloneArrayBuffer\]](#biblio-clonearraybuffer "CloneArrayBuffer")(`originalFrame`.`[[data]]`,
 0,
 `originalFrame`.`[[data]]`.`[[ArrayBufferByteLength]]`).

 2. Let `[[metadata]]` represent the metadata associated with this
 newly constructed frame.

 1. For each {`[[key]]`,`[[value]]`} pair of
 `originalFrame`.`[[getMetadata()]]`, set
 `[[metadata]]`.`[[key]]` to a deep copy of `[[value]]`.

 2. For each {`[[key]]`,`[[value]]`} pair of
 `options`.`[metadata]`, set
 `[[metadata]]`.`[[key]]` to a deep copy of `[[value]]`.

#### 4.5.2. Members

[`data`], of type [ArrayBuffer](https://webidl.spec.whatwg.org/#idl-ArrayBuffer)[ArrayBuffer]

: The encoded frame data. The format of the data depends on the audio
 codec that is used to encode/decode the frame which can be
 determined by looking at the
 [`mimeType`](#dom-rtcencodedframemetadata-mimetype). On getting, `this`.`[[data]]` MUST be
 returned. On setting, `this`.`[[data]]` MUST be set to
 the new value. The following table gives a number of examples:

 mimeType

 Data format

 audio/opus

 The data is Opus packets, as described in [section
 3](https://datatracker.ietf.org/doc/html/rfc6716#section-3) of
 [\[RFC6716\]](#biblio-rfc6716 "Definition of the Opus Audio Codec").

 audio/PCMU

 The data is a sequence of bytes of arbitrary length, where each byte
 is a u-law encoded PCM sample as defined by Table 2a and 2b in
 [\[ITU-G.711\]](#biblio-itu-g711 "G.711 : Pulse code modulation (PCM) of voice frequencies").

 audio/PCMA

 The data is a sequence of bytes of arbitrary length, where each byte
 is an A-law encoded PCM sample as defined by Tables 1a and 1b in
 [\[ITU-G.711\]](#biblio-itu-g711 "G.711 : Pulse code modulation (PCM) of voice frequencies").

 audio/G722

 The data is G.722 audio as described in
 [\[ITU-G.722\]](#biblio-itu-g722 "G.722 : 7 kHz audio-coding within 64 kbit/s").

 audio/RED

 The data is Redundant Audio Data as described in [section
 3](https://www.rfc-editor.org/rfc/rfc2198#section-3) of
 [\[RFC2198\]](#biblio-rfc2198 "RTP Payload for Redundant Audio Data").

 audio/CN

 The data is Comfort Noise as described in [section
 3](https://www.rfc-editor.org/rfc/rfc3389#section-3) of
 [\[RFC3389\]](#biblio-rfc3389 "Real-time Transport Protocol (RTP) Payload for Comfort Noise (CN)").

#### 4.5.3. Methods

[`getMetadata()`]

: Returns the metadata associated with the frame.

#### 4.5.4. Serialization

[`RTCEncodedAudioFrame`](#rtcencodedaudioframe) objects are [serializable
objects](https://html.spec.whatwg.org/multipage/structured-data.html#serializable-objects). Their [serialization
steps](https://html.spec.whatwg.org/multipage/structured-data.html#serialization-steps), given `value`, `serialized`, and
`forStorage`, are:

1. If `forStorage` is true, then throw a
 [`DataCloneError`](https://webidl.spec.whatwg.org/#datacloneerror).

2. Set `serialized`.`[[metadata]]` to an internal
 representation of `value`'s metadata.

3. Set `serialized`.`[[data]]` to the
 [sub-serialization](https://html.spec.whatwg.org/multipage/structured-data.html#sub-serialization) of `value`.`[[data]]`.

Their [deserialization
steps](https://html.spec.whatwg.org/multipage/structured-data.html#deserialization-steps), given `serialized`, `value` and
`realm`, are:

1. Set `value`'s metadata to the platform object
 representation of `serialized`.`[[metadata]]`

2. Set `value`.`[[data]]` to the
 [sub-deserialization](https://html.spec.whatwg.org/multipage/structured-data.html#sub-deserialization) of `serialized`.`[[data]]`.

## [5. ][[`RTCRtpScriptTransform`] interface]
```
enum RTCRtpScriptTransformType {
 "sframe"
};

dictionary WorkerAndParameters {
 required Worker worker;
 RTCRtpScriptTransformType type;
};

typedef (Worker or WorkerAndParameters) WorkerOrWorkerAndParameters;

[Exposed=Window]
interface RTCRtpScriptTransform {
 constructor(WorkerOrWorkerAndParameters workerOrWorkerAndParameters, optional any options, optional sequence<object> transfer);
};
```

### 5.1. Internal slots

An
[`RTCRtpScriptTransform`](#rtcrtpscripttransform) object has the following internal slot:

Internal Slot

Description (*non-normative*)

[`[[worker]]`]

The
[`Worker`](https://html.spec.whatwg.org/multipage/workers.html#worker) provided in the constructor.

### 5.2. Constructor

The
[`new RTCRtpScriptTransform(``workerOrWorkerAndParameters``, ``options``, ``transfer``)`]
constructor steps are:

1. Let `worker` be undefined.

2. Let `useSFrame` be undefined.

3. If `workerOrWorkerAndParameters` is a
 [`Worker`](https://html.spec.whatwg.org/multipage/workers.html#worker) object, set `worker` to
 `workerOrWorkerAndParameters` and `useSFrame`
 to false.

4. Otherwise, run the following substeps:

 1. Set `worker` to
 `workerOrWorkerAndParameters`\[\"worker\"\].

 2. Set `useSFrame` to true if
 `workerOrWorkerAndParameters`\[\"type\"\] is
 \"sframe\" and false otherwise.

5. Initialize
 [this](https://webidl.spec.whatwg.org/#this)'s internal slot as follows:

 [`[[worker]]`](#dom-rtcrtpscripttransform-worker-slot)

 : `worker`

6. Initialize
 [this](https://webidl.spec.whatwg.org/#this).`[[useSFrame]]` to `useSFrame`.

7. Let `serializedOptions` be the result of
 [StructuredSerializeWithTransfer](https://html.spec.whatwg.org/multipage/structured-data.html#structuredserializewithtransfer)(`options`,
 `transfer`).

8. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task) on the DOM manipulation [task
 source](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) with `worker`'s
 [`WorkerGlobalScope`](https://html.spec.whatwg.org/multipage/workers.html#workerglobalscope) to run the following steps:

 1. Let `transformerOptions` be the result of
 [StructuredDeserializeWithTransfer](https://html.spec.whatwg.org/multipage/structured-data.html#structureddeserializewithtransfer)(`serializedOptions`, the
 current Realm).

 2. Let `transformer` be the result of
 [creating](#rtcrtpscripttransformer-create) a
 [`RTCRtpScriptTransformer`](#rtcrtpscripttransformer) with `transformerOptions`.

 3. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [`rtctransform`] using
 [`RTCTransformEvent`](#rtctransformevent) with
 [`transformer`](#dom-rtctransformevent-transformer) set to `transformer` on
 `transformer`'s [relevant global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-global).

// FIXME: Describe error handling (worker closing flag true at
RTCRtpScriptTransform creation time. And worker being terminated while
transform is processing data).

### 5.3. Algorithms

Each
[`RTCRtpScriptTransform`](#rtcrtpscripttransform) has the following [association
algorithm](#abstract-opdef-rtcrtptransform-association-algorithm), given `rtcObject`:

1. Let `transform` be the
 [`RTCRtpScriptTransform`](#rtcrtpscripttransform) object that owns the [association
 algorithm](#abstract-opdef-rtcrtptransform-association-algorithm).

2. Let `frameSource` be `rtcObject`'s
 `[[frameSource]]`.

3. Let `workerGlobalScope` be
 `transform`.[`[[worker]]`](#dom-rtcrtpscripttransform-worker-slot)'s
 [`WorkerGlobalScope`](https://html.spec.whatwg.org/multipage/workers.html#workerglobalscope).

4. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task) on the DOM manipulation [task
 source](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) with `workerGlobalScope` to run the
 following steps:

 1. Let `transformer` be the
 [`RTCRtpScriptTransformer`](#rtcrtpscripttransformer) object associated with `transform`.

 2. Set
 `transformer`.[`[[frameSource]]`](#dom-rtcrtpscripttransformer-framesource-slot) to `frameSource`.

5. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel), set
 `frameSource`.[\[\[transformFrameAlgorithm\]\]](#transformframealgorithm) to the following steps, given an [encoded
 frame](#encoded-frames)
 `frame` as input:

 1. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task) on the DOM manipulation [task
 source](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) with `workerGlobalScope` to run the
 following steps:

 1. Let `transformer` be the
 [`RTCRtpScriptTransformer`](#rtcrtpscripttransformer) object associated with
 `transform`.

 2. Let `jsFrame` be a new
 [`RTCEncodedVideoFrame`](#rtcencodedvideoframe) from `frame` if
 `frame` is a video frame, or a new
 [`RTCEncodedAudioFrame`](#rtcencodedaudioframe) from `frame` otherwise.

 3. Invoke
 [readEncodedData](#abstract-opdef-readencodeddata) with `transformer` and
 `jsFrame`.

 2. Wait for
 `frameSource`.[\[\[processedFramesQueue\]\]](#processedframesqueue) to become non-empty.

 3. Return the result of
 [dequeueing](https://infra.spec.whatwg.org/#queue-dequeue) from
 `frameSource`.[\[\[processedFramesQueue\]\]](#processedframesqueue).

Each
[`RTCRtpScriptTransform`](#rtcrtpscripttransform) has the following [disassociation
algorithm](#abstract-opdef-rtcrtptransform-disassociation-algorithm):

1. Let `transform` be the
 [`RTCRtpScriptTransform`](#rtcrtpscripttransform) object that owns the [disassociation
 algorithm](#abstract-opdef-rtcrtptransform-disassociation-algorithm).

2. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task) on the DOM manipulation [task
 source](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) with
 `transform`.[`[[worker]]`](#dom-rtcrtpscripttransform-worker-slot)'s
 [`WorkerGlobalScope`](https://html.spec.whatwg.org/multipage/workers.html#workerglobalscope) to run the following steps:

 1. Let `transformer` be the
 [`RTCRtpScriptTransformer`](#rtcrtpscripttransformer) object associated with `transform`.

 2. [cancel](https://streams.spec.whatwg.org/#readablestream-cancel)
 `transformer`.[`[[readable]]`](#dom-rtcrtpscripttransformer-readable-slot).

 3. [abort](https://streams.spec.whatwg.org/#writablestream-abort)
 `transformer`.[`[[writable]]`](#dom-rtcrtpscripttransformer-writable-slot).

## [6. ][[`RTCRtpScriptTransformer`] interface]
```
[Exposed=DedicatedWorker]
interface RTCRtpScriptTransformer : EventTarget {
 // Attributes and methods related to the transformer source
 readonly attribute ReadableStream readable;
 Promise<undefined> generateKeyFrame(optional DOMString rid);
 Promise<undefined> sendKeyFrameRequest();
 // Attributes and methods related to the transformer sink
 readonly attribute WritableStream writable;
 attribute EventHandler onkeyframerequest;
 // Attributes for configuring the Javascript code
 readonly attribute any options;
};
```

### 6.1. Internal slots

An
[`RTCRtpScriptTransformer`](#rtcrtpscripttransformer) object has the following internal slots:

Internal Slot

Description (*non-normative*)

[`[[frameSource]]`]

An [encoder](#encoder), a
[depacketizer](#depacketizer),
or undefined.

[`[[options]]`]

An optional
[`Object`](https://tc39.es/ecma262/multipage/fundamental-objects.html#sec-object-objects), or null.

[`[[readable]]`]

A
[`ReadableStream`](https://streams.spec.whatwg.org/#readablestream).

[`[[writable]]`]

A
[`WritableStream`](https://streams.spec.whatwg.org/#writablestream).

[`[[lastReceivedFrameCounter]]`]

A count of frames received.

[`[[lastEnqueuedFrameCounter]]`]

A count of frames enqueued.

To [create] an
[`RTCRtpScriptTransformer`](#rtcrtpscripttransformer), given an `options` object, perform the
following steps:

1. Let `transformer` be a
 [new](https://webidl.spec.whatwg.org/#new)
 [`RTCRtpScriptTransformer`](#rtcrtpscripttransformer), with:

 [`[[frameSource]]`](#dom-rtcrtpscripttransformer-framesource-slot)

 : undefined

 [`[[options]]`](#dom-rtcrtpscripttransformer-options-slot)

 : `options`

 [`[[readable]]`](#dom-rtcrtpscripttransformer-readable-slot)

 : A new
 [`ReadableStream`](https://streams.spec.whatwg.org/#readablestream)

 [`[[writable]]`](#dom-rtcrtpscripttransformer-writable-slot)

 : A new
 [`WritableStream`](https://streams.spec.whatwg.org/#writablestream)

 [`[[lastReceivedFrameCounter]]`](#dom-rtcrtpscripttransformer-lastreceivedframecounter-slot)

 : 0

 [`[[lastEnqueuedFrameCounter]]`](#dom-rtcrtpscripttransformer-lastenqueuedframecounter-slot)

 : 0

2. [Set
 up](https://streams.spec.whatwg.org/#readablestream-set-up)
 `transformer`.[`[[readable]]`](#dom-rtcrtpscripttransformer-readable-slot).

 The
 [readEncodedData](#abstract-opdef-readencodeddata) algorithm, given `this` as
 parameter, provides encoded frames to it.

3. Let `writeAlgorithm` be an action that runs
 [writeEncodedData](#abstract-opdef-writeencodeddata) with `this` as parameter and
 `frame` as input, given `frame`.

4. [Set
 up](https://streams.spec.whatwg.org/#writablestream-set-up)
 `transformer`.[`[[writable]]`](#dom-rtcrtpscripttransformer-writable-slot) with its
 [writeAlgorithm](https://streams.spec.whatwg.org/#writablestream-set-up-writealgorithm) set to `writeAlgorithm` and its
 [highWaterMark](https://streams.spec.whatwg.org/#writablestream-set-up-highwatermark) set to `Infinity`.

 highWaterMark is set to Infinity to explicitly disable backpressure.

5. Return `transformer`.

### 6.2. Methods

The
[`generateKeyFrame(``rid``)`] method steps are:

1. Let `promise` be a new promise.

2. Run the [generate key frame
 algorithm](#abstract-opdef-generate-key-frame-algorithm) with `promise`,
 `this`.`[[frameSource]]` and `rid`.

3. Return `promise`.

The
[`sendKeyFrameRequest()`] method steps are:

1. Let `promise` be a new promise.

2. Run the [send request key frame
 algorithm](#abstract-opdef-send-request-key-frame-algorithm) with `promise` and
 `this`.`[[frameSource]]`.

3. Return `promise`.

### 6.3. Attributes

The [`options`] getter steps are:

1. Return [this](https://webidl.spec.whatwg.org/#this).`[[options]]`.

The [`readable`] getter steps are:

1. Return [this](https://webidl.spec.whatwg.org/#this).`[[readable]]`.

The [`writable`] getter steps are:

1. Return [this](https://webidl.spec.whatwg.org/#this).`[[writable]]`.

The
[`onbandwidthestimate`] EventHandler has type bandwidthestimate.

The [`onkeyframerequest`] EventHandler has type keyframerequest.

### 6.4. Events

```
[Exposed=DedicatedWorker]
interface RTCTransformEvent : Event {
 readonly attribute RTCRtpScriptTransformer transformer;
};

partial interface DedicatedWorkerGlobalScope {
 attribute EventHandler onrtctransform;
};

[Exposed=DedicatedWorker]
interface KeyFrameRequestEvent : Event {
 constructor(DOMString type, optional DOMString rid);
 readonly attribute DOMString? rid;
};
```

The following event fires on an
[`RTCRtpScriptTransformer`](#rtcrtpscripttransformer):

- keyframerequest of type
 [`KeyFrameRequestEvent`](#keyframerequestevent) - fired when the sink determines that a key frame has
 been requested.

The steps that generate an event of type
[`KeyFrameRequestEvent`](#keyframerequestevent) are as follows:

When the [encoder](#encoder) of an
associated
[`RTCRtpScriptTransformer`](#rtcrtpscripttransformer) `transformer` receives a keyframe request,
for instance from an incoming RTCP Picture Loss Indication (PLI) or Full
Intra Refresh (FIR), queue a task to perform the following steps:

1. Set `rid` to the RID of the appropriate layer, or
 undefined if the request is not for a specific layer.

2. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named `keyframerequest` at `transformer`
 using
 [`KeyFrameRequestEvent`](#keyframerequestevent) with its
 [`cancelable`](https://dom.spec.whatwg.org/#dom-event-cancelable) attribute initialized to \"true\", and with
 [`rid`](#dom-keyframerequestevent-rid) set to `rid`.

3. If the event's [canceled
 flag](https://dom.spec.whatwg.org/#canceled-flag) is true, abort these steps.

4. Run the [generate key frame
 algorithm](#abstract-opdef-generate-key-frame-algorithm) with a new promise,
 `transformer`.`[[frameSource]]` and `rid`.

### 6.5. KeyFrame Algorithms

The [generate key frame
algorithm], given
`promise`, `frameSource` and `rid`, is
defined by running these steps:

1. If `frameSource` is not an
 [encoder](#encoder), reject
 `promise` with
 [`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror), abort these steps.

2. Let `encoder` be `frameSource`.

3. If `encoder` does not belong to a video
 [`RTCRtpSender`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpsender), reject `promise` with
 [`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror), abort these steps.

4. If `rid` is defined, but does not conform to the grammar
 requirements specified in Section 10 of
 [\[RFC8851\]](#biblio-rfc8851 "RTP Payload Format Restrictions"),
 then reject `promise` with
 [`TypeError`](https://webidl.spec.whatwg.org/#exceptiondef-typeerror) and abort these steps.

5. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel), run the following steps:

 1. Let `layers` be a new
 [list](https://infra.spec.whatwg.org/#list) of the layers for this `encoder`,
 ordered by negotiated encoding index.

 2. [Remove](https://infra.spec.whatwg.org/#list-remove) from `layers` all layers that are
 not
 [`active`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpencodingparameters-active), or whose corresponding
 [`RTCRtpSender`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpsender) track has ended.

 3. If `rid` is not undefined,
 [remove](https://infra.spec.whatwg.org/#list-remove) from `layers` all layers whose RID
 is not `rid`.

 If no `rid` is passed in, keyframes are
 generated for all active layers.

 1. If `layers` is now empty, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to reject `promise` with
 [`NotFoundError`](https://webidl.spec.whatwg.org/#notfounderror) and abort these steps.

 2. [Remove](https://infra.spec.whatwg.org/#list-remove) from `layers` all layers already
 [found](https://infra.spec.whatwg.org/#list-contain) in any `[[layers]]` of any tasks in
 `encoder`.`[[pendingKeyFrameTasks]]`.

 3. Create a pending key frame task called `task` with
 `task`.`[[layers]]` set to `layers` and
 `task`.`[[promise]]` set to `promise`.

 4. If `encoder`.`[[pendingKeyFrameTasks]]` is undefined,
 initialize `encoder`.`[[pendingKeyFrameTasks]]` to an
 empty set.

 5. [Append](https://infra.spec.whatwg.org/#set-append) `task` to
 `encoder`.`[[pendingKeyFrameTasks]]`.

 6. For each `layer` in `layers` (if any),
 instruct `encoder` to generate a key frame for its
 next provided video frame to that `layer`.

For any [encoder](#encoder)
associated with an
[`RTCRtpScriptTransformer`](#rtcrtpscripttransformer) `transformer`, the user agent MUST run the
following steps just before any `frame` is
[enqueued](https://streams.spec.whatwg.org/#readablestream-enqueue) into
`transformer`.[`[[readable]]`](#dom-rtcrtpscripttransformer-readable-slot):

1. Let `encoder` be
 `transformer`.[`[[frameSource]]`](#dom-rtcrtpscripttransformer-framesource-slot).

2. If `encoder`.`[[pendingKeyFrameTasks]]` is undefined,
 abort these steps.

3. If `frame` is not a video
 [`"key"`](https://w3c.github.io/webcodecs/#dom-encodedvideochunktype-key) frame, abort these steps.

4. For each `task` in
 `encoder`.`[[pendingKeyFrameTasks]]`, run the following
 steps:

 1. If `frame` was generated for a layer
 [contained](https://infra.spec.whatwg.org/#list-contain) in `task`.`[[layers]]`, then run the
 following steps:

 1. [Remove](https://infra.spec.whatwg.org/#list-remove) that layer from
 `task`.`[[layers]]`.

 2. If `task`.`[[layers]]` is now empty, then
 [remove](https://infra.spec.whatwg.org/#list-remove) `task` from
 `encoder`.`[[pendingKeyFrameTasks]]`.

 3. [Resolve](https://webidl.spec.whatwg.org/#resolve) `task`.`[[promise]]` with
 undefined.

By resolving the promises just before enqueuing the corresponding key
frame in a
[`RTCRtpScriptTransformer`](#rtcrtpscripttransformer)'s readable, the resolution callbacks of the promises
are always executed just before the corresponding key frame is exposed.
If the promise is associated with several layers, it will be resolved
once key frames have been enqueued for all of them.

The [send request key frame
algorithm], given
`promise` and `frameSource`, is defined by running
these steps:

1. If `frameSource` is not a
 [depacketizer](#depacketizer), reject `promise` with
 [`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror), abort these steps.

2. Let `depacketizer` be `frameSource`.

3. If `depacketizer` does not belong to a video
 [`RTCRtpReceiver`](https://w3c.github.io/webrtc-pc/#dom-rtcrtpreceiver), reject `promise` with
 [`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror), abort these steps.

4. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel), run the following steps:

 1. If sending a Full Intra Request (FIR) by
 `depacketizer`'s receiver is not deemed appropriate,
 [resolve](https://webidl.spec.whatwg.org/#resolve) `promise` with undefined and abort
 these steps. Section 4.3.1 of
 [\[RFC5104\]](#biblio-rfc5104 "Codec Control Messages in the RTP Audio-Visual Profile with Feedback (AVPF)")
 provides guidelines of how and when it is appropriate to sending
 a Full Intra Request.

 2. Generate a Full Intra Request (FIR) packet as defined in section
 4.3.1 of
 [\[RFC5104\]](#biblio-rfc5104 "Codec Control Messages in the RTP Audio-Visual Profile with Feedback (AVPF)")
 and send it through `depacketizer`'s receiver.

 3. [Queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [resolve](https://webidl.spec.whatwg.org/#resolve) `promise` with undefined.

## 7. Privacy and security considerations

This API gives Javascript access to the content of media streams. This
is also available from other sources, such as Canvas and WebAudio.

However, streams that are isolated (as specified in
[\[WEBRTC-IDENTITY\]](#biblio-webrtc-identity "Identity for WebRTC 1.0"))
or tainted with another origin, cannot be accessed using this API, since
that would break the isolation rule.

The API will allow access to some aspects of timing information that are
otherwise unavailable, which allows some fingerprinting surface.

The API will give access to encoded media, which means that the JS
application will have full control over what's delivered to internal
components like the packetizer or the decoder. This may require
additional care with auditing how data is handled inside these
components.

For instance, packetizers may expect to see data only from trusted
encoders, and may not be audited for reception of data from untrusted
sources.

## 8. Examples

See the [explainer
document](https://github.com/w3c/webrtc-encoded-transform/blob/master/explainer.md#code-examples).
