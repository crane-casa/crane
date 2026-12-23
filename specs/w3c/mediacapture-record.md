## 1. Overview

This API attempts to make basic recording very simple, while still
allowing for more complex use cases. In the simplest case, the
application instantiates a
[`MediaRecorder`](#mediarecorder) object, calls
[`start()`](#dom-mediarecorder-start) and then calls
[`stop()`](#dom-mediarecorder-stop) or waits for the
[`MediaStreamTrack`](https://w3c.github.io/mediacapture-main/#dom-mediastreamtrack)(s)
[\[GETUSERMEDIA\]](#biblio-getusermedia "Media Capture and Streams")
to be ended. The contents of the recording will be made available in the
platform's default encoding via the
[`ondataavailable`](#dom-mediarecorder-ondataavailable) event. Functions are available to query the platform's
available set of encodings, and to select the desired ones if the author
wishes. The application can also choose how much data it wants to
receive at one time. By default a
[`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob) containing the entire recording is returned when the
recording finishes. However the application can choose to receive
smaller buffers of data at regular intervals.

## 2. Media Recorder API

```
[Exposed=Window]
interface MediaRecorder : EventTarget {
 constructor(MediaStream stream, optional MediaRecorderOptions options = );
 readonly attribute MediaStream stream;
 readonly attribute DOMString mimeType;
 readonly attribute RecordingState state;
 attribute EventHandler onstart;
 attribute EventHandler onstop;
 attribute EventHandler ondataavailable;
 attribute EventHandler onpause;
 attribute EventHandler onresume;
 attribute EventHandler onerror;
 readonly attribute unsigned long videoBitsPerSecond;
 readonly attribute unsigned long audioBitsPerSecond;
 readonly attribute BitrateMode audioBitrateMode;

 undefined start(optional unsigned long timeslice);
 undefined stop();
 undefined pause();
 undefined resume();
 undefined requestData();

 static boolean isTypeSupported(DOMString type);
};
```

### 2.1. Constructors

[`MediaRecorder(MediaStream stream, optional MediaRecorderOptions options = )`]
: When the
 [`MediaRecorder()`](#dom-mediarecorder-mediarecorder) constructor is invoked, the User Agent MUST run the
 following steps:
 1. Let `stream` be the constructor's first argument.
 2. Let `options` be the constructor's second argument.
 3. Let `type` be `options`'
 [`mimeType`](#dom-mediarecorderoptions-mimetype).
 4. If invoking [is type
 supported](#abstract-opdef-is-type-supported) with `type` and the value
 true returns false, throw a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) and abort these steps.
 5. Let `recorder` be a newly constructed
 [`MediaRecorder`](#mediarecorder) object.
 6. Let `recorder` have a
 [\[\[ConstrainedMimeType\]\]] internal slot,
 initialized to the value of `options`'
 [`mimeType`](#dom-mediarecorderoptions-mimetype) member.
 7. Let `recorder` have a
 [\[\[ConstrainedBitsPerSecond\]\]] internal slot,
 initialized to the value of `options`'
 [`bitsPerSecond`](#dom-mediarecorderoptions-bitspersecond) member if it is present, otherwise `null`.
 8. Let `recorder` have a
 [\[\[VideoKeyFrameIntervalDuration\]\]] internal slot,
 initialized to the value of `options`'
 [`videoKeyFrameIntervalDuration`](#dom-mediarecorderoptions-videokeyframeintervalduration) member if it is present, otherwise `null`.
 9. Let `recorder` have a
 [\[\[VideoKeyFrameIntervalCount\]\]] internal slot,
 initialized to the value of `options`'
 [`videoKeyFrameIntervalCount`](#dom-mediarecorderoptions-videokeyframeintervalcount) member if it is present, otherwise `null`.
 10. Initialize `recorder`'s
 [`stream`](#dom-mediarecorder-stream) attribute to `stream`.
 11. Initialize `recorder`'s
 [`mimeType`](#dom-mediarecorder-mimetype) attribute to the value of
 `recorder`'s
 [\[\[ConstrainedMimeType\]\]](#constrainedmimetype) slot.
 12. Initialize `recorder`'s
 [`state`](#dom-mediarecorder-state) attribute to
 [`inactive`](#dom-recordingstate-inactive).
 13. Initialize `recorder`'s
 [`videoBitsPerSecond`](#dom-mediarecorder-videobitspersecond) attribute to the value of `options`'
 [`videoBitsPerSecond`](#dom-mediarecorderoptions-videobitspersecond) member, if it is present. Otherwise, choose a
 target value the User Agent deems reasonable for video.
 14. Initialize `recorder`'s
 [`audioBitsPerSecond`](#dom-mediarecorder-audiobitspersecond) attribute to the value of `options`'
 [`audioBitsPerSecond`](#dom-mediarecorderoptions-audiobitspersecond) member, if it is present. Otherwise, choose a
 target value the User Agent deems reasonable for audio.
 15. If `recorder`'s
 [\[\[ConstrainedBitsPerSecond\]\]](#constrainedbitspersecond) slot is not `null`, set `recorder`'s
 [`videoBitsPerSecond`](#dom-mediarecorder-videobitspersecond) and
 [`audioBitsPerSecond`](#dom-mediarecorder-audiobitspersecond) attributes to values the User Agent deems
 reasonable for the respective media types, such that the sum of
 [`videoBitsPerSecond`](#dom-mediarecorder-videobitspersecond) and
 [`audioBitsPerSecond`](#dom-mediarecorder-audiobitspersecond) is close to the value of
 `recorder`'s
 [\[\[ConstrainedBitsPerSecond\]\]](#constrainedbitspersecond) slot.
 16. If `recorder` supports the
 [`BitrateMode`](#enumdef-bitratemode) specified by the value of `options`'
 [`audioBitrateMode`](#dom-mediarecorderoptions-audiobitratemode) member, then initialize `recorder`'s
 [`audioBitrateMode`](#dom-mediarecorder-audiobitratemode) attribute to the value of `options`'
 [`audioBitrateMode`](#dom-mediarecorderoptions-audiobitratemode) member, else initialize `recorder`'s
 [`audioBitrateMode`](#dom-mediarecorder-audiobitratemode) attribute to the value \"variable\".
 17. Return `recorder`.

### 2.2. Attributes

[`stream`], of type [MediaStream](https://w3c.github.io/mediacapture-main/#dom-mediastream), readonly
: The
 [`MediaStream`](https://w3c.github.io/mediacapture-main/#dom-mediastream)
 [\[GETUSERMEDIA\]](#biblio-getusermedia "Media Capture and Streams")
 to be recorded.

[`mimeType`], of type [DOMString](https://webidl.spec.whatwg.org/#idl-DOMString), readonly
: The MIME type
 [\[RFC2046\]](#biblio-rfc2046 "Multipurpose Internet Mail Extensions (MIME) Part Two: Media Types")
 used by the
 [`MediaRecorder`](#mediarecorder) object. The User Agent SHOULD be able to play back
 any of the MIME types it supports for recording. For example, it
 should be able to display a video recording in the HTML \<video\>
 tag.
 :::
 [`mimeType`](#dom-mediarecorder-mimetype) specifies the media type and container format for
 the recording via a type/subtype combination, with the codecs and/or
 profiles parameters
 [\[RFC6381\]](#biblio-rfc6381 "The 'Codecs' and 'Profiles' Parameters for "Bucket" Media Types")
 specified where ambiguity might arise. Individual codecs might have
 further optional specific parameters.
 :::

[`state`], of type [RecordingState](#enumdef-recordingstate), readonly
: The current state of the
 [`MediaRecorder`](#mediarecorder) object.

[`onstart`], of type [EventHandler](https://html.spec.whatwg.org/multipage/webappapis.html#eventhandler)
: Called to handle the
 [start](#eventdef-mediarecorder-start) event.

[`onstop`], of type [EventHandler](https://html.spec.whatwg.org/multipage/webappapis.html#eventhandler)
: Called to handle the
 [stop](#eventdef-mediarecorder-stop) event.

[`ondataavailable`], of type [EventHandler](https://html.spec.whatwg.org/multipage/webappapis.html#eventhandler)
: Called to handle the
 [dataavailable](#eventdef-mediarecorder-dataavailable) event. The
 [`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob) of recorded data is contained in this event and can
 be accessed via its
 [`data`](#dom-blobevent-data) attribute.

[`onpause`], of type [EventHandler](https://html.spec.whatwg.org/multipage/webappapis.html#eventhandler)
: Called to handle the
 [pause](#eventdef-mediarecorder-pause) event.

[`onresume`], of type [EventHandler](https://html.spec.whatwg.org/multipage/webappapis.html#eventhandler)
: Called to handle the
 [resume](#eventdef-mediarecorder-resume) event.

[`onerror`], of type [EventHandler](https://html.spec.whatwg.org/multipage/webappapis.html#eventhandler)
: Called to handle an
 [`ErrorEvent`](https://html.spec.whatwg.org/multipage/webappapis.html#errorevent).

[`videoBitsPerSecond`], of type [unsigned long](https://webidl.spec.whatwg.org/#idl-unsigned-long), readonly
: The target bitrate used to encode video tracks.

[`audioBitsPerSecond`], of type [unsigned long](https://webidl.spec.whatwg.org/#idl-unsigned-long), readonly
: The target bitrate used to encode audio tracks.

[`audioBitrateMode`], of type [BitrateMode](#enumdef-bitratemode), readonly
: The
 [`BitrateMode`](#enumdef-bitratemode) used to encode audio tracks.

### 2.3. Methods

For historical reasons, the following methods alter
[`state`](#dom-mediarecorder-state) synchronously and fire events asynchronously.

[`start(optional unsigned long timeslice)`]

: When a
 [`MediaRecorder`](#mediarecorder) object's
 [`start()`](#dom-mediarecorder-start) method is invoked, the UA MUST run the following
 steps:

 1. Let `recorder` be the
 [`MediaRecorder`](#mediarecorder) object on which the method was invoked.

 2. Let `timeslice` be the method's first argument, if
 provided, or `undefined`.

 3. Let `stream` be the value of `recorder`'s
 [`stream`](#dom-mediarecorder-stream) attribute.

 4. Let `tracks` be the set of
 [`live`](https://w3c.github.io/mediacapture-main/#idl-def-MediaStreamTrackState.live) tracks in `stream`'s [track
 set](https://w3c.github.io/mediacapture-main/#dfn-track-set).

 5. If the value of `recorder`'s
 [`state`](#dom-mediarecorder-state) attribute is not
 [`inactive`](#dom-recordingstate-inactive), throw an
 [`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) and abort these steps.

 6. If the [isolation
 properties](https://www.w3.org/TR/webrtc-identity/#isolated-media-streams) of `stream` disallow access from
 `recorder`, throw a
 [`SecurityError`](https://webidl.spec.whatwg.org/#securityerror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) and abort these steps.

 7. If `stream` is
 [inactive](https://www.w3.org/TR/mediacapture-streams/#stream-inactive), throw a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) and abort these steps.

 8. If the
 [\[\[ConstrainedMimeType\]\]](#constrainedmimetype) slot specifies a media type, container, or
 codec, then constrain the configuration of `recorder`
 to the media type, container, and codec specified in the
 [\[\[ConstrainedMimeType\]\]](#constrainedmimetype) slot.

 9. If `recorder`'s
 [\[\[ConstrainedBitsPerSecond\]\]](#constrainedbitspersecond) slot is not `null`, set `recorder`'s
 [`videoBitsPerSecond`](#dom-mediarecorder-videobitspersecond) and
 [`audioBitsPerSecond`](#dom-mediarecorder-audiobitspersecond) attributes to values the User Agent deems
 reasonable for the respective media types, for recording all
 tracks in `tracks`, such that the sum of
 [`videoBitsPerSecond`](#dom-mediarecorder-videobitspersecond) and
 [`audioBitsPerSecond`](#dom-mediarecorder-audiobitspersecond) is close to the value of
 `recorder`'s
 [\[\[ConstrainedBitsPerSecond\]\]](#constrainedbitspersecond) slot.

 10. Let `videoBitrate` be the value of
 `recorder`'s
 [`videoBitsPerSecond`](#dom-mediarecorder-videobitspersecond) attribute, and constrain the configuration of
 `recorder` to target an aggregate bitrate of
 `videoBitrate` bits per second for all video tracks
 `recorder` will be recording.
 `videoBitrate` is a hint for the encoder and the
 value might be surpassed, not achieved, or only be achieved over
 a long period of time.

 11. Let `audioBitrate` be the value of
 `recorder`'s
 [`audioBitsPerSecond`](#dom-mediarecorder-audiobitspersecond) attribute, and constrain the configuration of
 `recorder` to target an aggregate bitrate of
 `audioBitrate` bits per second for all audio tracks
 `recorder` will be recording.
 `audioBitrate` is a hint for the encoder and the
 value might be surpassed, not achieved, or only be achieved over
 a long period of time.

 12. Let `videoKeyFrameIntervalDuration` be
 `recorder`.[\[\[VideoKeyFrameIntervalDuration\]\]](#videokeyframeintervalduration), and let
 `videoKeyFrameIntervalCount` be
 `recorder`.[\[\[VideoKeyFrameIntervalCount\]\]](#videokeyframeintervalcount). The UA SHOULD constrain the configuration of
 `recorder` so that the video encoder follows the
 below rules:

 - If `videoKeyFrameIntervalDuration` is not `null`
 and `videoKeyFrameIntervalCount` is `null`, the
 video encoder produces a keyframe on the first frame arriving
 after `videoKeyFrameIntervalDuration` milliseconds
 elapsed since the last key frame.
 - If `videoKeyFrameIntervalCount` is not `null` and
 `videoKeyFrameIntervalDuration` is `null`, the
 video encoder produces a keyframe on the first frame arriving
 after `videoKeyFrameIntervalCount` frames passed
 since the last key frame.
 - If both `videoKeyFrameIntervalDuration` and
 `videoKeyFrameIntervalCount` are not `null`, then
 throw a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) and abort these steps.
 - If both `videoKeyFrameIntervalDuration` and
 `videoKeyFrameIntervalCount` are `null`, the User
 Agent may emit key frames as it deems fit.

 Note that encoders will sometimes make independent decisions
 about when to emit key frames.

 13. Constrain the configuration of `recorder` to encode
 using the
 [`BitrateMode`](#enumdef-bitratemode) specified by the value of
 `recorder`'s
 [`audioBitrateMode`](#dom-mediarecorder-audiobitratemode) attribute for all audio tracks
 `recorder` will be recording.

 14. For each track in `tracks`, if the User Agent cannot
 record the track using the current configuration, then throw a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) and abort these steps.

 15. Set `recorder`'s
 [`state`](#dom-mediarecorder-state) to
 [`recording`](#dom-recordingstate-recording), and run the following steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel):
 1. If the container and codecs to use for the recording have
 not yet been fully specified, the User Agent specifies them
 in `recorder`'s current configuration. The User
 Agent MAY take the sources of the tracks in
 `tracks` into account when deciding which
 container and codecs to use.

 :::
 By looking at the sources of the tracks in
 `tracks` when recording starts, the User Agent
 could choose a configuration that avoids re-encoding track
 content. For example, if the MediaStreamTrack is a remote
 track sourced from an RTCPeerConnection, the User Agent
 could pick the same codec as is used for the
 MediaStreamTrack's RTP stream, should it be known. However,
 if the codec of the RTP stream changes while recording, the
 User Agent has to be prepared to re-encode it to avoid
 interruptions.
 :::

 2. If the User Agent does not support the specified combination
 of media type/subtype, codecs and container, then it MUST
 abort the remaining steps and queue a task, using the DOM
 manipulation task source, that runs the following steps:
 1. [Inactivate the
 recorder](#abstract-opdef-inactivate-the-recorder) with `recorder`.
 2. [Fire an error
 event](#fire-an-error-event) named
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror) at `recorder`.
 3. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [stop](#eventdef-mediarecorder-stop) at `recorder`.

 3. Start recording all tracks in `tracks` using the
 `recorder`'s current configuration and gather the
 data into a
 [`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob) `blob`. Queue a task, using the
 DOM manipulation task source, to run the following steps:
 1. Let `extendedMimeType` be the value of
 `recorder`'s
 [\[\[ConstrainedMimeType\]\]](#constrainedmimetype) slot.
 2. Modify `extendedMimeType` by adding media
 type, subtype and codecs parameter reflecting the
 configuration used by the MediaRecorder to record all
 tracks in `tracks`, if not already present.
 This MAY include the profiles parameter
 [\[RFC6381\]](#biblio-rfc6381 "The 'Codecs' and 'Profiles' Parameters for "Bucket" Media Types")
 or further codec-specific parameters.
 3. Set `recorder`'s
 [`mimeType`](#dom-mediarecorder-mimetype) attribute to
 `extendedMimeType`.
 4. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [start](#eventdef-mediarecorder-start) at `recorder`.

 4. If at any point `stream`'s [isolation
 properties](https://www.w3.org/TR/webrtc-identity/#isolated-media-streams) change so that
 [`MediaRecorder`](#mediarecorder) is no longer allowed access to it, the UA
 MUST stop gathering data, discard any data that it has
 gathered, and queue a task, using the DOM manipulation task
 source, that runs the following steps:
 1. [Inactivate the
 recorder](#abstract-opdef-inactivate-the-recorder) with `recorder`.
 2. [Fire an error
 event](#fire-an-error-event) named
 [`SecurityError`](https://webidl.spec.whatwg.org/#securityerror) at `recorder`.
 3. [Fire a blob
 event](#fire-a-blob-event) named
 [dataavailable](#eventdef-mediarecorder-dataavailable) at `recorder`
 with `blob`.
 4. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [stop](#eventdef-mediarecorder-stop) at `recorder`.

 5. If at any point, a track is added to or removed from
 `stream`'s [track
 set](https://w3c.github.io/mediacapture-main/#dfn-track-set), the UA MUST stop gathering data, and queue
 a task, using the DOM manipulation task source, that runs
 the following steps:
 1. [Inactivate the
 recorder](#abstract-opdef-inactivate-the-recorder) with `recorder`.
 2. [Fire an error
 event](#fire-an-error-event) named
 [`InvalidModificationError`](https://webidl.spec.whatwg.org/#invalidmodificationerror) at `recorder`.
 3. [Fire a blob
 event](#fire-a-blob-event) named
 [dataavailable](#eventdef-mediarecorder-dataavailable) at `recorder`
 with `blob`.
 4. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [stop](#eventdef-mediarecorder-stop) at `recorder`.

 6. If the UA at any point is unable to continue gathering data
 for reasons other than [isolation
 properties](https://www.w3.org/TR/webrtc-identity/#isolated-media-streams) or `stream`'s [track
 set](https://w3c.github.io/mediacapture-main/#dfn-track-set), it MUST stop gathering data, and queue a
 task, using the DOM manipulation task source, that runs the
 following steps:
 1. [Inactivate the
 recorder](#abstract-opdef-inactivate-the-recorder) with `recorder`.
 2. [Fire an error
 event](#fire-an-error-event) named
 [`UnknownError`](https://webidl.spec.whatwg.org/#unknownerror) at `recorder`.
 3. [Fire a blob
 event](#fire-a-blob-event) named
 [dataavailable](#eventdef-mediarecorder-dataavailable) at `recorder`
 with `blob`.
 4. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [stop](#eventdef-mediarecorder-stop) at `recorder`.

 7. If `timeslice` is not `undefined`, then once a
 minimum of `timeslice` milliseconds of data have
 been collected, or some minimum time slice imposed by the
 UA, whichever is greater, start gathering data into a new
 [`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob) `blob`, and queue a task, using
 the DOM manipulation task source, that [fires a blob
 event](#fire-a-blob-event) named
 [dataavailable](#eventdef-mediarecorder-dataavailable) at `recorder` with
 `blob`.

 Note that an `undefined` value of `timeslice`
 will be understood as the largest `unsigned long` value.

 8. If all recorded tracks become
 [`ended`](https://w3c.github.io/mediacapture-main/#idl-def-MediaStreamTrackState.ended), then stop gathering data, and queue a
 task, using the DOM manipulation task source, that runs the
 following steps:
 1. [Inactivate the
 recorder](#abstract-opdef-inactivate-the-recorder) with `recorder`.
 2. [Fire a blob
 event](#fire-a-blob-event) named
 [dataavailable](#eventdef-mediarecorder-dataavailable) at `recorder`
 with `blob`.
 3. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [stop](#eventdef-mediarecorder-stop) at `recorder`.

 Note that
 [`stop()`](#dom-mediarecorder-stop),
 [`requestData()`](#dom-mediarecorder-requestdata), and
 [`pause()`](#dom-mediarecorder-pause) also affect the recording behavior.

 The UA MUST record
 [`stream`](#dom-mediarecorder-stream) in such a way that the original Tracks can be
 retrieved at playback time. When multiple
 [`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob)s are returned (because of
 [`timeslice`](#dom-mediarecorder-start-timeslice-timeslice) or
 [`requestData()`](#dom-mediarecorder-requestdata)), the individual Blobs need not be playable, but
 the combination of all the Blobs from a completed recording MUST be
 playable.

 If any Track within the
 [`MediaStream`](https://w3c.github.io/mediacapture-main/#dom-mediastream) is
 [`muted`](https://w3c.github.io/mediacapture-main/#dom-mediastreamtrack-muted) or not
 [`enabled`](https://w3c.github.io/mediacapture-main/#dom-mediastreamtrack-enabled) at any time, the UA will only record black frames
 or silence since that is the content produced by the Track.

 The [Inactivate the
 recorder] algorithm given a
 `recorder`, is as follows:

 1. Set `recorder`'s
 [`mimeType`](#dom-mediarecorder-mimetype) attribute to the value of the
 [\[\[ConstrainedMimeType\]\]](#constrainedmimetype) slot.
 2. Set `recorder`'s
 [`state`](#dom-mediarecorder-state) attribute to
 [`inactive`](#dom-recordingstate-inactive).
 3. If `recorder`'s
 [\[\[ConstrainedBitsPerSecond\]\]](#constrainedbitspersecond) slot is not `undefined`, set
 `recorder`'s
 [`videoBitsPerSecond`](#dom-mediarecorder-videobitspersecond) and
 [`audioBitsPerSecond`](#dom-mediarecorder-audiobitspersecond) attributes to values the User Agent deems
 reasonable for the respective media types, such that the sum of
 [`videoBitsPerSecond`](#dom-mediarecorder-videobitspersecond) and
 [`audioBitsPerSecond`](#dom-mediarecorder-audiobitspersecond) is close to the value of
 `recorder`'s
 [\[\[ConstrainedBitsPerSecond\]\]](#constrainedbitspersecond) slot.

[`stop()`]
: When a
 [`MediaRecorder`](#mediarecorder) object's
 [`stop()`](#dom-mediarecorder-stop) method is invoked, the UA MUST run the following
 steps:
 1. Let `recorder` be the
 [`MediaRecorder`](#mediarecorder) object on which the method was invoked.
 2. If `recorder`'s
 [`state`](#dom-mediarecorder-state) attribute is
 [`inactive`](#dom-recordingstate-inactive), abort these steps.
 3. [Inactivate the
 recorder](#abstract-opdef-inactivate-the-recorder) with `recorder`.
 4. Queue a task, using the DOM manipulation task source, that runs
 the following steps:
 1. Stop gathering data.
 2. Let `blob` be the Blob of collected data so far,
 then [fire a blob
 event](#fire-a-blob-event) named
 [dataavailable](#eventdef-mediarecorder-dataavailable) at `recorder` with
 `blob`.
 3. [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [stop](#eventdef-mediarecorder-stop) at `recorder`.
 5. return `undefined`.

[`pause()`]
: When a
 [`MediaRecorder`](#mediarecorder) object's
 [`pause()`](#dom-mediarecorder-pause) method is invoked, the UA MUST run the following
 steps:
 1. If
 [`state`](#dom-mediarecorder-state) is
 [`inactive`](#dom-recordingstate-inactive), throw an
 [`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) and abort these steps.
 2. If
 [`state`](#dom-mediarecorder-state) is
 [`paused`](#dom-recordingstate-paused), abort these steps.
 3. Set
 [`state`](#dom-mediarecorder-state) to
 [`paused`](#dom-recordingstate-paused), and queue a task, using the DOM manipulation
 task source, that runs the following steps:
 1. Stop gathering data into `blob` (but keep it
 available so that recording can be resumed in the future).
 2. Let `target` be the MediaRecorder context object.
 [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [pause](#eventdef-mediarecorder-pause) at `target`.
 4. return `undefined`.

[`resume()`]
: When a
 [`MediaRecorder`](#mediarecorder) object's
 [`resume()`](#dom-mediarecorder-resume) method is invoked, the UA MUST run the following
 steps:
 1. If
 [`state`](#dom-mediarecorder-state) is
 [`inactive`](#dom-recordingstate-inactive), throw an
 [`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) and abort these steps.
 2. If
 [`state`](#dom-mediarecorder-state) is
 [`recording`](#dom-recordingstate-recording), abort these steps.
 3. Set
 [`state`](#dom-mediarecorder-state) to
 [`recording`](#dom-recordingstate-recording), and queue a task, using the DOM manipulation
 task source, that runs the following steps:
 1. Resume (or continue) gathering data into the current
 `blob`.
 2. Let `target` be the MediaRecorder context object.
 [Fire an
 event](https://dom.spec.whatwg.org/#concept-event-fire) named
 [resume](https://w3c.github.io/webdriver-bidi/#resume) at `target`.
 4. return `undefined`.

[`requestData()`]
: When a
 [`MediaRecorder`](#mediarecorder) object's
 [`requestData()`](#dom-mediarecorder-requestdata) method is invoked, the UA MUST run the following
 steps:
 1. If
 [`state`](#dom-mediarecorder-state) is
 [`inactive`](#dom-recordingstate-inactive) throw an
 [`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror)
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) and terminate these steps. Otherwise the UA
 MUST queue a task, using the DOM manipulation task source, that
 runs the following steps:
 1. Let `blob` be the
 [`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob) of collected data so far and let
 `target` be the
 [`MediaRecorder`](#mediarecorder) context object, then [fire a blob
 event](#fire-a-blob-event) named
 [dataavailable](#eventdef-mediarecorder-dataavailable) at `target` with
 `blob`. (Note that `blob` will be
 empty if no data has been gathered yet.)
 2. Create a new Blob and gather subsequent data into it.
 2. return `undefined`.

[`isTypeSupported(DOMString type) `]
: This method is deprecated; it exists for legacy compatibility
 reasons only. The [list of synchronously exposed codec
 identifiers] is: `"vp8"`, `"vp9"`,
 `"h264"` aka `"avc1"`, `"av1"` aka `"av01"`, `"hvc1"`, `"hev1"`,
 `"avc1"`, `"avc3"`, `"opus"`, and `"pcm"`.
 :::
 Due to the difficulty of detecting hardware support synchronously,
 precise answers can be timing dependent. Users are expected to
 discover specific profile levels and newer codecs through
 [`MediaCapabilities`](https://w3c.github.io/media-capabilities/#mediacapabilities) instead:
 ``` highlight
 const {supported} = await navigator.mediaCapabilities.encodingInfo({
 type: "record",
 video: {
 contentType: "video/webm;codecs=av01.0.19M.08",
 width: 640,
 height: 480,
 framerate: 30,
 bitrate: 300000,
 }
 });
 ```
 :::
: Check to see whether a
 [`MediaRecorder`](#mediarecorder) can record in a specified MIME type. If true is
 returned from this method, it only indicates that the
 [`MediaRecorder`](#mediarecorder) implementation is capable of recording
 [`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob) objects for the specified MIME type. Recording may
 still fail if sufficient resources are not available to support the
 concrete media encoding. When this method is invoked, the User Agent
 must return the result of [is type
 supported](#abstract-opdef-is-type-supported), with the method's first argument and the
 value false.
: The [is type supported] algorithm, given a
 `type` and a boolean `deferNewerCodecsCheck`,
 consists of the following steps.
 1. If `type` is an empty string, then return true (note
 that this case is essentially equivalent to leaving up to the UA
 the choice of both container and codecs).
 2. If `type` is not a valid MIME type string, then
 return false.
 3. If the MediaRecorder does not support the combination of media
 type/subtype, and container specified in `type` then
 return false.
 4. Let `codecStrings` be the
 [list](https://infra.spec.whatwg.org/#list) result of [strictly
 splitting](https://infra.spec.whatwg.org/#strictly-split) on `","` the string after `codecs=` if present
 in `type`, or an empty
 [list](https://infra.spec.whatwg.org/#list) otherwise.
 5. If `codecStrings` contains more than one audio codec
 or more than one video codec, then return false.
 6. Let `codecIdentifiers` be an empty
 [list](https://infra.spec.whatwg.org/#list).
 7. For each `codecString` in `codecStrings`,
 run the following steps:
 1. Let `codecIdentifier` be the [ASCII
 lowercase](https://infra.spec.whatwg.org/#ascii-lowercase) of the first part of [strictly
 splitting](https://infra.spec.whatwg.org/#strictly-split) `codecString` on `"."`.
 2. [Append](https://infra.spec.whatwg.org/#list-append) `codecIdentifier` to
 `codecIdentifiers`.

 :::
 The remainder of this algorithm only tests against the
 identifier part of the codec specifier (e.g. `"av01"`), ignoring
 any part after a period (e.g. `"av01.0.19M.08"`).
 :::
 8. For each `codecIdentifier` in
 `codecIdentifiers` that [is synchronously
 exposed](#abstract-opdef-is-synchronously-exposed), run the following step:
 1. If the MediaRecorder does not support
 `codecIdentifier` in combination with the media
 type/subtype and container specified in `type`,
 then return false.
 9. If any `codecIdentifier` in
 `codecIdentifiers` is not [synchronously
 exposed](#abstract-opdef-is-synchronously-exposed), then return
 `deferNewerCodecsCheck`.
 10. Return true.
: The [is synchronously
 exposed] algorithm, given a
 `codecIdentifier`, consists of the following steps:
 1. Return true if any item in the [list of synchronously exposed
 codec
 identifiers](#list-of-synchronously-exposed-codec-identifiers) is an exact match for
 `codecIdentifier`, otherwise false.

### 2.4. Data handling

To [fire a blob event] with a
[`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob) `blob` means to [fire an
event](https://dom.spec.whatwg.org/#concept-event-fire) at `target` using a
[`BlobEvent`](#blobevent) with
its [`data`](#dom-blobevent-data) attribute initialized to `blob`.

Usually `blob` will be the data gathered by the UA after the
last transition to
[`recording`](#dom-recordingstate-recording)
[`state`](#dom-mediarecorder-state).

### 2.5. MediaRecorderOptions

```
dictionary MediaRecorderOptions {
 DOMString mimeType = "";
 unsigned long audioBitsPerSecond;
 unsigned long videoBitsPerSecond;
 unsigned long bitsPerSecond;
 BitrateMode audioBitrateMode = "variable";
 DOMHighResTimeStamp videoKeyFrameIntervalDuration;
 unsigned long videoKeyFrameIntervalCount;
};
```

#### 2.5.1. Members

[`mimeType`], of type [DOMString](https://webidl.spec.whatwg.org/#idl-DOMString), defaulting to `""`
: The container and codec format(s)
 [\[RFC2046\]](#biblio-rfc2046 "Multipurpose Internet Mail Extensions (MIME) Part Two: Media Types")
 for the recording, which may include any parameters that are defined
 for the format.
 :::
 [`mimeType`](#dom-mediarecorderoptions-mimetype) specifies the media type and container format for
 the recording via a type/subtype combination, with the codecs and/or
 profiles parameters
 [\[RFC6381\]](#biblio-rfc6381 "The 'Codecs' and 'Profiles' Parameters for "Bucket" Media Types")
 specified where ambiguity might arise. Individual codecs might have
 further optional or mandatory specific parameters.
 :::

[`audioBitsPerSecond`], of type [unsigned long](https://webidl.spec.whatwg.org/#idl-unsigned-long)
: Aggregate target bits per second for encoding of the Audio track(s),
 if any.

[`videoBitsPerSecond`], of type [unsigned long](https://webidl.spec.whatwg.org/#idl-unsigned-long)
: Aggregate target bits per second for encoding of the Video track(s),
 if any.

[`bitsPerSecond`], of type [unsigned long](https://webidl.spec.whatwg.org/#idl-unsigned-long)
: Aggregate target bits per second for encoding of all Video and Audio
 Track(s) present. This member overrides either
 [`audioBitsPerSecond`](#dom-mediarecorderoptions-audiobitspersecond) or
 [`videoBitsPerSecond`](#dom-mediarecorderoptions-videobitspersecond) if present, and might be distributed among the
 present track encoders as the UA sees fit.

[`audioBitrateMode`], of type [BitrateMode](#enumdef-bitratemode), defaulting to `"variable"`
: Specifes the
 [`BitrateMode`](#enumdef-bitratemode) that should be used to encode the Audio track(s).

[`videoKeyFrameIntervalDuration`], of type [DOMHighResTimeStamp](https://w3c.github.io/hr-time/#typedefdef-domhighrestimestamp)
: Specifies the nominal interval in time between key frames in the
 encoded video stream. The UA controls key frame generation
 considering this dictionary member as well as
 [`videoKeyFrameIntervalCount`](#dom-mediarecorderoptions-videokeyframeintervalcount).

[`videoKeyFrameIntervalCount`], of type [unsigned long](https://webidl.spec.whatwg.org/#idl-unsigned-long)
: Specifies the interval in number of frames between key frames in the
 encoded video stream. The UA controls key frame generation
 considering this dictionary member as well as
 [`videoKeyFrameIntervalDuration`](#dom-mediarecorderoptions-videokeyframeintervalduration).

### 2.6. BitrateMode

```
enum BitrateMode {
 "constant",
 "variable"
};
```

#### 2.6.1. Values

[`constant`]
: Encode at a constant bitrate.

[`variable`]
: Encode using a variable bitrate, allowing more space to be used for
 complex signals and less space for less complex signals.

### 2.7. RecordingState

```
enum RecordingState {
 "inactive",
 "recording",
 "paused"
};
```

#### 2.7.1. Values

[`inactive`]
: Recording is not occuring: Either it has not been started or it has
 been stopped.

[`recording`]
: Recording has been started and the UA is capturing data.

[`paused`]
: Recording has been started, then paused, and not yet stopped or
 resumed.

## 3. Blob Event

```
[Exposed=Window]
interface BlobEvent : Event {
 constructor(DOMString type, BlobEventInit eventInitDict);
 [SameObject] readonly attribute Blob data;
 readonly attribute DOMHighResTimeStamp timecode;
};
```

### 3.1. Constructors

[`BlobEvent(DOMString type, BlobEventInit eventInitDict)`]

:

### 3.2. Attributes

[`data`], of type [Blob](https://w3c.github.io/FileAPI/#dfn-Blob), readonly
: The encoded
 [`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob) whose
 [`type`](https://w3c.github.io/FileAPI/#dfn-type) attribute indicates the encoding of the blob data.

[`timecode`], of type [DOMHighResTimeStamp](https://w3c.github.io/hr-time/#typedefdef-domhighrestimestamp), readonly
: For a MediaRecorder instance, the
 [`timecode`](#dom-blobevent-timecode) in the first produced
 [`BlobEvent`](#blobevent)
 MUST contain 0. Subsequent
 [`BlobEvent`](#blobevent)'s
 [`timecode`](#dom-blobevent-timecode) contain the difference of the timestamp of creation
 of the first chunk in said
 [`BlobEvent`](#blobevent)
 and the timestamp of the first chunk of the first produced
 [`BlobEvent`](#blobevent), as
 [`DOMHighResTimeStamp`](https://w3c.github.io/hr-time/#typedefdef-domhighrestimestamp)
 [\[HR-TIME\]](#biblio-hr-time "High Resolution Time").

### 3.3. BlobEventInit

```
dictionary BlobEventInit : EventInit {
 required Blob data;
 DOMHighResTimeStamp timecode;
};
```

#### 3.3.1. Members

[`data`], of type [Blob](https://w3c.github.io/FileAPI/#dfn-Blob)
: A
 [`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob) object containing the data to deliver via
 [`BlobEvent`](#blobevent).

[`timecode`], of type [DOMHighResTimeStamp](https://w3c.github.io/hr-time/#typedefdef-domhighrestimestamp)
: The timecode to be used in initializing
 [`BlobEvent`](#blobevent).

## 4. Error handling

### 4.1. General principles

*This section is non-normative.*

The UA will throw a
[`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) when the error can be detected at the time that the
call is made. In all other cases the UA will [fire an error
event](#fire-an-error-event). If recording has been started and not yet stopped when
the error occurs, let `blob` be the
[`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob) of collected data so far; after raising the error, the
UA will [fire a dataavailable
event](#fire-a-blob-event)
with `blob`; immediately after the UA will then [fire an
event](https://dom.spec.whatwg.org/#concept-event-fire) named
[stop](#eventdef-mediarecorder-stop). The UA may set platform-specific limits,
such as those for the minimum and maximum
[`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob) size that it will support, or the number of
[`MediaStreamTrack`](https://w3c.github.io/mediacapture-main/#dom-mediastreamtrack)s it will record at once. It will signal a fatal error
if these limits are exceeded.

### 4.2. Error events

To [fire an error event] means to [fire an
event](https://dom.spec.whatwg.org/#concept-event-fire) using
[`ErrorEvent`](https://html.spec.whatwg.org/multipage/webappapis.html#errorevent) as `eventConstructor`.

### 4.3. Exception Summary

Each of the exceptions defined in this document is a
[`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) with a specific type.

Name

Description

[`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror)

An operation was called on an object on which it is not allowed or at a
time when it is not allowed, or if a request is made on a source object
that has been deleted or removed.

[`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror)

An operation could not be performed because the MIME type was not
supported or the set of tracks could not be recorded by the MIME type.
User agents should provide as much additional information as possible in
the `message` attribute.

[`SecurityError`](https://webidl.spec.whatwg.org/#securityerror)

The [isolation
properties](https://www.w3.org/TR/webrtc-identity/#isolated-media-streams) of the
[`MediaStream`](https://w3c.github.io/mediacapture-main/#dom-mediastream) do not allow the MediaRecorder access to it.

[`InvalidModificationError`](https://webidl.spec.whatwg.org/#invalidmodificationerror)

The set of
[`MediaStreamTrack`](https://w3c.github.io/mediacapture-main/#dom-mediastreamtrack)s of the recoded
[`MediaStream`](https://w3c.github.io/mediacapture-main/#dom-mediastream) has changed, preventing any further recording.

## 5. Event summary

The following additional events fire on
[`MediaRecorder`](#mediarecorder) objects:

Event name

Interface

[Fired](https://dom.spec.whatwg.org/#concept-event-fire)
when\...

[`start`]

[`Event`](https://dom.spec.whatwg.org/#event)

The UA has started recording data from the MediaStream.

[`stop`]

[`Event`](https://dom.spec.whatwg.org/#event)

The UA has stopped recording data from the MediaStream.

[`dataavailable`]

[`BlobEvent`](#blobevent)

The UA generates this event to return data to the application. The
[`data`](#dom-blobevent-data) attribute of this event contains a
[`Blob`](https://w3c.github.io/FileAPI/#dfn-Blob) of recorded data.

[`pause`]

[`Event`](https://dom.spec.whatwg.org/#event)

The UA has paused recording data from the MediaStream.

[`resume`]

[`Event`](https://dom.spec.whatwg.org/#event)

The UA has resumed recording data from the MediaStream.

[`error`]

[`ErrorEvent`](https://html.spec.whatwg.org/multipage/webappapis.html#errorevent)

An error has occurred, e.g. out of memory or a modification to the
[`stream`](#dom-mediarecorder-stream) has occurred that makes it impossible to continue
recording (e.g. a Track has been added to or removed from the said
[`stream`](#dom-mediarecorder-stream) while recording is occurring).

## 6. Privacy and Security Considerations

*This section is non-normative*.

Given that the source of data for
[`MediaRecorder`](#mediarecorder) is always going to be a
[`MediaStream`](https://w3c.github.io/mediacapture-main/#dom-mediastream), a large part of the security is essentially offloaded
onto the
[\[GETUSERMEDIA\]](#biblio-getusermedia "Media Capture and Streams")
and its \"Privacy and Security Consideration\" Section. In particular,
the source
[`MediaStream`](https://w3c.github.io/mediacapture-main/#dom-mediastream) is assumed to be coming from a [secure
context](https://html.spec.whatwg.org/multipage/webappapis.html#secure-context).

### 6.1. Resource exhaustion

Video and audio encoding can consume a great deal of resources. A
malicious website could try to block or bring down the UA by configuring
too large a workload, e.g. encoding large frame resolutions and/or
framerates.

[`MediaRecorder`](#mediarecorder) can be configured to hold on to the encoded data for a
certain period of time upon
[`start()`](#dom-mediarecorder-start) by means of the
[`timeslice`](#dom-mediarecorder-start-timeslice-timeslice) parameter. Too large a time slice parameter can force
the UA to buffer a large amount of data, causing jankiness and otherwise
memory exhaustion.

UAs should take measures to avoid the encoding and buffering process
from exhausting the resources.

### 6.2. Fingerprinting

[`MediaRecorder`](#mediarecorder) provides information regarding the supported video and
audio MIME types via the
[`isTypeSupported()`](#dom-mediarecorder-istypesupported) method. It will also select the most appropriate codec
and bandwidth allocation combination when these are not defined in the
[`MediaRecorderOptions`](#dictdef-mediarecorderoptions), and make this information available via the
[`type`](https://w3c.github.io/FileAPI/#dfn-type) attribute of the `event`'s `data` received in
[`ondataavailable`](#dom-mediarecorder-ondataavailable). It will also try to honour the
[`MediaRecorderOptions`](#dictdef-mediarecorderoptions) if specified.

A malicious website could try to use this information for [active
fingerprinting](https://www.w3.org/TR/fingerprinting-guidance/#dfn-active-fingerprinting) in a number of ways, e.g. it might try to

- Infer the device and hardware characteristics or determine the
 operating system vendor and/or version differences by means of
 identifying the user agent capabilities: a UA might provide use of a
 certain codec and/or hardware encoding accelerator only on a given
 platform (or generation thereof), or those might have a
 resolution/frame rate limit, making it vulnerable to fingerprinting.

- Infer any of the above by statistical measurements of system
 performance: e.g. the UA might provide different by-default bandwidth
 allocations depending on the hardware capabilities, or the UA could
 try measuring the system load when encoding different resolutions of
 certain input vectors.

The UAs should take measures to mitigate this [fingerprinting
surface](https://w3c.github.io/fingerprinting-guidance/#dfn-fingerprinting-surface) increase by e.g. implementing broad support for a given
codec or MIME type and not making it dependent on e.g. architecture or
hardware revisions nor OS/ version support, to prevent device/hardware
characteristics inference through browser functionality. The UA should
also take steps for making the default values that limit the amount and
identifiability of the UA capabilities.

## 7. Examples

Slightly modified versions of these examples can be found in e.g. [this
codepen collection](https://codepen.io/collection/XjkNbN/).

### 7.1. Check for [`MediaRecorder` and content types]
This example checks if the implementation supports a few popular
codec/container combinations.

The following example can also be found in e.g. [this
codepen](https://codepen.io/miguelao/pen/edqNab?editors=0010) with
minimal modifications.

``` highlight
if (window.MediaRecorder == undefined) {
 console.error('MediaRecorder not supported, boo');
} else {
 var contentTypes = ["video/webm",
 "video/webm;codecs=vp8",
 "video/x-matroska;codecs=avc1",
 "audio/webm",
 "video/mp4;codecs=avc1",
 "video/invalid"];
 contentTypes.forEach(contentType => {
 console.log(contentType + ' is '
 + (MediaRecorder.isTypeSupported(contentType) ?
 'supported' : 'NOT supported '));
 });
}
```

### 7.2. Recording webcam video and audio

This example captures an video+audio
[`MediaStream`](https://w3c.github.io/mediacapture-main/#dom-mediastream) using
[`getUserMedia()`](https://w3c.github.io/mediacapture-main/#dom-mediadevices-getusermedia), plugs it into a `<video>` tag and tries to record it,
retrieving the recorded chunks via the
[`ondataavailable`](#dom-mediarecorder-ondataavailable) event. Note that the recording will go on forever until
either MediaRecorder is
[`stop()`](#dom-mediarecorder-stop)ed or all the
[`MediaStreamTrack`](https://w3c.github.io/mediacapture-main/#dom-mediastreamtrack)s of the recorded
[`MediaStream`](https://w3c.github.io/mediacapture-main/#dom-mediastream) are
[`ended`](https://w3c.github.io/mediacapture-main/#idl-def-MediaStreamTrackState.ended).

The following example can also be found in e.g. [this
codepen](https://codepen.io/miguelao/pen/wzVMJb?editors=0010) with
minimal modifications.

``` highlight
<html>
<body>
<video autoplay/>
<script>
 var recordedChunks = ;

 function gotMedia(stream) {
 // |video| shows a live view of the captured MediaStream.
 var video = document.querySelector('video');
 video.src = URL.createObjectURL(stream);

 var recorder = null;
 try {
 recorder = new MediaRecorder(stream, {mimeType: "video/webm"});
 } catch (e) {
 console.error('Exception while creating MediaRecorder: ' + e);
 return;
 }

 recorder.ondataavailable = (event) => {
 console.log(' Recorded chunk of size ' + event.data.size + "B");
 recordedChunks.push(event.data);
 };

 recorder.start(100);
 }

 navigator.mediaDevices.getUserMedia({video: true, audio: true})
 .then(gotMedia)
 .catch(e => { console.error('getUserMedia() failed: ' + e); });
</script>
</body>
</html>
```

The `recordedChunks` can be saved to a file using e.g. the function
`download()` in the [MediaRecorder Web Fundamentals
article](https://developers.google.com/web/updates/2016/01/mediarecorder).
