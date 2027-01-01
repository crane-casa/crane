## 1. Introduction

*This section is non-normative.*

Knowing when critical elements are displayed on screen is key to
understanding page load performance. While fast rendering of the
essential components is not sufficient for a satisfactory loading
experience, it is necessary. Therefore, monitoring these rendering
timestamps is important to improve and prevent regressions in page
loads.

This specification gives developers and analytics providers an API to
measure rendering timestamps of critical elements. There is currently no
good way to measure these timestamps for real users. Existing approaches
would require either registering observers too early or significant DOM
manipulation. These approaches are discussed on the [§ 4 Security &
privacy considerations](#sec-security) section.

Web developers are the experts in critical user interactions for their
sites, so they should be allowed to tell the user agent which are the
elements they care about. Thus, this API exposes rendering timing
information about web-developer-annotated elements.

### 1.1. Elements exposed

The Element Timing API supports timing information about
[timing-eligible](https://w3c.github.io/paint-timing/#timing-eligible) elements, as defined by
[\[PAINT-TIMING\]](#biblio-paint-timing "Paint Timing").

Elements that have a \"`elementtiming`\" content attribute are reported in the
[report image element
timing](#report-image-element-timing) and the [report text element
timing](#report-text-element-timing) algorithms.

### 1.2. Usage example

The following example shows an image that is registered for observation
via its `elementtiming`
attribute, and an observer gathering the timing information.

```
<img... elementtiming='foobar'/>
<p elementtiming='important-paragraph'>This is text I care about.</p>
...
<script>
const observer = new PerformanceObserver((list) => {
 let perfEntries = list.getEntries();
 // Process the entries by iterating over them.
});
observer.observe({type: 'element', buffered: true});
</script>
```

The following are sample elements whose rendering timestamps could be
measured by using this API and which should be compared to page
navigation:

- The images in the image carousel of a shopping site.

- The main photo in a story of a news site.

- The title of a blog post.

- The first paragraph in an entry of an encyclopedia site.

The API could have use cases outside of page load by comparing the
rendering timestamps with input timestamps. For example, developers
could monitor the time it takes for a widget to show up after a click
that triggers it.

## 2. Element Timing

Element Timing involves the following new interfaces:

### 2.1. [`PerformanceElementTiming` interface]
```
[Exposed=Window]
interface PerformanceElementTiming : PerformanceEntry {
 readonly attribute DOMHighResTimeStamp loadTime;
 readonly attribute DOMRectReadOnly intersectionRect;
 readonly attribute DOMString identifier;
 readonly attribute unsigned long naturalWidth;
 readonly attribute unsigned long naturalHeight;
 readonly attribute DOMString id;
 readonly attribute Element? element;
 readonly attribute USVString url;
 [Default] object toJSON();
};

PerformanceElementTiming includes PaintTimingMixin;
```

A [`PerformanceElementTiming`](#performanceelementtiming) object reports timing information about one associated
element.

Each [`PerformanceElementTiming`](#performanceelementtiming) object has these associated concepts, all of which are
initially set to `null`:

- A [request]
 containing the [image
 request](https://html.spec.whatwg.org/multipage/images.html#image-request) (if the entry is for image content).

- An [element]
 containing the associated [`Element`](https://dom.spec.whatwg.org/#element).

The associated concepts and some attributes for
[`PerformanceElementTiming`](#performanceelementtiming) are specified in the processing model in [§ 3.3 Report
Image Element Timing](#sec-report-image-element) and [§ 3.4 Report Text
Element Timing](#sec-report-text).

The [`entryType`](https://w3c.github.io/performance-timeline/#dom-performanceentry-entrytype) attribute's getter must return the [`DOMString`](https://webidl.spec.whatwg.org/#idl-DOMString) `"element"`.

The [`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name) attribute's getter must return the value it was
initialized to.

The [`startTime`](https://w3c.github.io/performance-timeline/#dom-performanceentry-starttime) attribute's getter must return the value of
[this](https://webidl.spec.whatwg.org/#this)'s [`renderTime`](https://w3c.github.io/paint-timing/#dom-painttimingmixin-rendertime).

The [`duration`](https://w3c.github.io/performance-timeline/#dom-performanceentry-duration) attribute's getter must return 0.

The [`loadTime`](#dom-performanceelementtiming-loadtime) attribute's getter must return the value it was
initialized to.

The [`intersectionRect`](#dom-performanceelementtiming-intersectionrect) attribute must return the value it was initialized to.

The [`identifier`](#dom-performanceelementtiming-identifier) attribute's getter must return the value it was
initialized to.

The [`naturalWidth`](#dom-performanceelementtiming-naturalwidth) attribute must return the value it was initialized to.

The [`naturalHeight`](#dom-performanceelementtiming-naturalheight) attribute must return the value it was initialized to.

The [`id`](#dom-performanceelementtiming-id) attribute's getter must return the value it was
initialized to.

The [`element`](#dom-performanceelementtiming-element) attribute's getter must perform the following steps:

1. If [this](https://webidl.spec.whatwg.org/#this)'s [element](#element) is not [exposed for paint
 timing](https://w3c.github.io/paint-timing/#exposed-for-paint-timing) given null, return null.

2. Return [this](https://webidl.spec.whatwg.org/#this)'s [element](#element).

 This means that an element that is no longer
[descendant](https://dom.spec.whatwg.org/#concept-tree-descendant) of the [`Document`](https://dom.spec.whatwg.org/#document) will no longer be returned by [`element`](#dom-performanceelementtiming-element)'s attribute getter.

The [`url`](#dom-performanceelementtiming-url) attribute's getter must perform the following steps:

1. If [this](https://webidl.spec.whatwg.org/#this)'s [request](#request) is null, return the empty string.

2. Let `urlString` be
 [this](https://webidl.spec.whatwg.org/#this)'s [request](#request)'s [current
 URL](https://html.spec.whatwg.org/multipage/images.html#img-req-url).

3. Let `url` be the result of
 [parsing](https://url.spec.whatwg.org/#concept-url-parser) `urlString`.

4. If `url`'s
 [scheme](https://url.spec.whatwg.org/#concept-url-scheme) is \"\`data\`\", trim `urlString` to its
 first 100 characters.

5. Return `urlString`.

 The URL is trimmed for data URLs to avoid excessive
memory in the entry.

## 3. Processing model

 A user agent implementing the Element Timing API would
need to include `"element"` in
[`supportedEntryTypes`](https://w3c.github.io/performance-timeline/#dom-performanceobserver-supportedentrytypes) for [`Window`](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window) contexts. This allows developers to detect support for
element timing.

### 3.1. Modifications to the DOM specification

*This section will be removed once the
[\[DOM\]](#biblio-dom "DOM Standard") specification
has been modified.*

We extend the [`Element`](https://dom.spec.whatwg.org/#element) interface as follows:

```
partial interface Element {
 [CEReactions, Reflect] attribute DOMString elementTiming;
};
```

### 3.2. Report Element Timing

When asked to [report element timing] given a [`Document`](https://dom.spec.whatwg.org/#document) `doc`, a [paint timing
info](https://w3c.github.io/paint-timing/#paint-timing-info) `paintTimingInfo`, an [ordered
set](https://infra.spec.whatwg.org/#ordered-set) of [pending image
records](https://w3c.github.io/paint-timing/#pending-image-record) `paintedImages`, and an [ordered
set](https://infra.spec.whatwg.org/#ordered-set) of [elements](#element) `paintedTextNodes`, perform the following
steps:

1. For each `record` in `paintedImages`:

 1. Run the [report image element
 timing](#report-image-element-timing) algorithm passing in `record`,
 `paintTimingInfo`, and `doc`.

2. For each [`Element`](https://dom.spec.whatwg.org/#element) `element` in
 `paintedTextNodes`:

 1. Run the [report text element
 timing](#report-text-element-timing) given `element`,
 `paintTimingInfo`, and `doc`.

### 3.3. Report Image Element Timing

When asked to [report image element timing] given a [pending image
record](https://w3c.github.io/paint-timing/#pending-image-record) `record`, a [paint timing
info](https://w3c.github.io/paint-timing/#paint-timing-info) `paintTimingInfo` and a [`Document`](https://dom.spec.whatwg.org/#document) `document`, perform the following steps:

1. If `record`'s
 [element](https://w3c.github.io/paint-timing/#pending-image-record-element)'s \"`elementtiming`\" content attribute is absent, then
 abort these steps.

2. Let `intersectionRect` be the value returned by the
 [intersection rect
 algorithm](https://w3c.github.io/IntersectionObserver/#calculate-intersection-rect-algo) using `record`'s
 [element](https://w3c.github.io/paint-timing/#pending-image-record-element) as the target and viewport as the root.

3. Create and initialize a [`PerformanceElementTiming`](#performanceelementtiming) object `entry` with
 `document`'s [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm), whose [paint timing
 info](https://w3c.github.io/paint-timing/#painttimingmixin-paint-timing-info) is `paintTimingInfo`.

 1. Initialize `entry`'s
 [request](#request) to
 `record`'s
 [request](https://w3c.github.io/paint-timing/#pending-image-record-request).

 2. Initialize `entry`'s
 [element](#element) to
 `record`'s
 [element](https://w3c.github.io/paint-timing/#pending-image-record-element).

 3. Initialize `entry`'s [`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name) to the [`DOMString`](https://webidl.spec.whatwg.org/#idl-DOMString) \"image-paint\".

 4. Initialize `entry`'s [`loadTime`](#dom-performanceelementtiming-loadtime) to `record`'s
 [loadTime](https://w3c.github.io/paint-timing/#pending-image-record-loadtime).

 5. Initialize `entry`'s [`intersectionRect`](#dom-performanceelementtiming-intersectionrect) to `intersectionRect`.

 6. Initialize `entry`'s [`identifier`](#dom-performanceelementtiming-identifier) to `record`'s
 [element](https://w3c.github.io/paint-timing/#pending-image-record-element)'s \"`elementtiming`\" content attribute.

 7. Initialize `entry`'s [`naturalWidth`](#dom-performanceelementtiming-naturalwidth) and [`naturalHeight`](#dom-performanceelementtiming-naturalheight) by running the same steps for an
 [`img`](https://html.spec.whatwg.org/multipage/embedded-content.html#the-img-element)'s [`naturalWidth`](https://html.spec.whatwg.org/multipage/embedded-content.html#dom-img-naturalwidth) and [`naturalHeight`](https://html.spec.whatwg.org/multipage/embedded-content.html#dom-img-naturalheight) attribute getters, but using
 `record`'s
 [request](https://w3c.github.io/paint-timing/#pending-image-record-request) as the image.

 8. Initialize `entry`'s [`id`](#dom-performanceelementtiming-id) to `record`'s
 [element](https://w3c.github.io/paint-timing/#pending-image-record-element)'s \"`id`\" content attribute.

4. [Queue a paint-timed
 PerformanceEntry](https://w3c.github.io/paint-timing/#queue-a-paint-timed-performanceentry) given `entry`.

### 3.4. Report Text Element Timing

When asked to [report text element timing] given an [`Element`](https://dom.spec.whatwg.org/#element) `element`, a [paint timing
info](https://w3c.github.io/paint-timing/#paint-timing-info) `paintTimingInfo` and a [`Document`](https://dom.spec.whatwg.org/#document) `document`, perform the following steps:

1. If `element`'s \"`elementtiming`\" content attribute is absent, then
 abort these steps.

2. Let `intersectionRect` be an empty rectangle.

3. For each [`Text`](https://dom.spec.whatwg.org/#text)
 [node](https://dom.spec.whatwg.org/#boundary-point-node) `text` in `element`'s [set of
 owned text
 nodes](https://w3c.github.io/paint-timing/#set-of-owned-text-nodes):

 1. Augment `intersectionRect` to be smallest rectangle
 containing the border box of `text` and
 `intersectionRect`.

4. Intersect `intersectionRect` with the visual viewport.

5. Create and initialize a [`PerformanceElementTiming`](#performanceelementtiming) object `entry` with
 `document`'s [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm), whose [paint timing
 info](https://w3c.github.io/paint-timing/#painttimingmixin-paint-timing-info) is `paintTimingInfo`.

 1. Initialize `entry`'s
 [element](#element) to
 `element`.

 2. Initialize `entry`'s [`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name) to the [`DOMString`](https://webidl.spec.whatwg.org/#idl-DOMString) \"text-paint\".

 3. Initialize `entry`'s [`loadTime`](#dom-performanceelementtiming-loadtime) to 0.

 4. Initialize `entry`'s [`intersectionRect`](#dom-performanceelementtiming-intersectionrect) to `intersectionRect`.

 5. Initialize `entry`'s [`identifier`](#dom-performanceelementtiming-identifier) to `element`'s
 \"`elementtiming`\"
 content attribute.

 6. Initialize `entry`'s [`naturalWidth`](#dom-performanceelementtiming-naturalwidth) and [`naturalHeight`](#dom-performanceelementtiming-naturalheight) to 0.

 7. Initialize `entry`'s [`id`](#dom-performanceelementtiming-id) to `element`'s \"`id`\" content attribute.

6. [Queue a paint-timed
 PerformanceEntry](https://w3c.github.io/paint-timing/#queue-a-paint-timed-performanceentry) given `entry`.

## 4. Security & privacy considerations

This API is built on top of
[\[PAINT-TIMING\]](#biblio-paint-timing "Paint Timing")
and exposes the same underlying paint timing and image loading
primitives---including [`loadTime`](#dom-performanceelementtiming-loadtime) and [`PaintTimingMixin`](https://w3c.github.io/paint-timing/#painttimingmixin) ([`paintTime`](https://w3c.github.io/paint-timing/#dom-painttimingmixin-painttime), [`presentationTime`](https://w3c.github.io/paint-timing/#dom-painttimingmixin-presentationtime), and [`renderTime`](https://w3c.github.io/paint-timing/#dom-painttimingmixin-rendertime))---for developer-annotated elements, along with
[`intersectionRect`](#dom-performanceelementtiming-intersectionrect). See [Paint Timing § 6 Security & privacy
considerations](https://w3c.github.io/paint-timing/#sec-security) for
the security and privacy considerations covering those shared
primitives, including image load timing ([Paint Timing § 6.3 Image load
timing](https://w3c.github.io/paint-timing/#sec-security-load-time)),
cross-origin isolation and timestamp coarsening for presentation timing
([Paint Timing § 6.1 Cross-origin resource timing and timestamp
coarsening](https://w3c.github.io/paint-timing/#sec-security-coarsening)),
platform display cadence ([Paint Timing § 6.2 Platform and display
timing](https://w3c.github.io/paint-timing/#sec-security-platform)), and
cross-frame and DOM boundary isolation ([Paint Timing § 6.4 Cross-frame
and DOM boundary
isolation](https://w3c.github.io/paint-timing/#sec-security-isolation)).

What Element Timing specifically adds beyond
[\[PAINT-TIMING\]](#biblio-paint-timing "Paint Timing")
is the ability to select the specific animation frame in which an
individual annotated element (including a cross-origin image) is first
painted, and to report its [`intersectionRect`](#dom-performanceelementtiming-intersectionrect).

Selecting the first-paint frame of a specific cross-origin image does
not introduce a fundamentally new attack vector: per-resource checks
such as \`Timing-Allow-Origin\` would be ineffective here because
same-origin and cross-origin images painted in the same frame share the
same [paint timing
info](https://w3c.github.io/paint-timing/#paint-timing-info), and an attacker can already isolate the paint
timestamp of a cross-origin image in other ways (for example, by
painting a same-origin element alongside it, forcing a long animation
frame, or observing
[\[PAINT-TIMING\]](#biblio-paint-timing "Paint Timing")
in an iframe as shown below). Moreover, exposing a coarse
[`renderTime`](https://w3c.github.io/paint-timing/#dom-painttimingmixin-rendertime) (as coarsened and delayed by
[\[PAINT-TIMING\]](#biblio-paint-timing "Paint Timing")'s
[mark paint
timing](https://w3c.github.io/paint-timing/#mark-paint-timing) algorithm when not cross-origin isolated) is not
considered a substantial attack vector given that image [natural
size](https://drafts.csswg.org/css-images-3/#natural-size) and loading time are already exposed in other ways.

```
// In the attacker frame.
<iframe src=attack.html></iframe>
<script>
 window.onmessage = e => {
 let timestamp = e.data;
 // Acquired the display timestamp for 'victim.jpg'!
 }
</script>

// In the attack.html iframe.
<img src='victim.jpg'/>
<script>
 // Wait until onload or some time when the PaintTiming entries will be visible.
 window.onload = () => {
 let entry = performance.getEntriesByName('first-contentful-paint')[0];
 top.postMessage(entry.startTime, '*');
 }
</script>
```

The other nontrivial parameter exposed here is [`intersectionRect`](#dom-performanceelementtiming-intersectionrect). This can already be polyfilled, for example by
registering an [`IntersectionObserver`](https://w3c.github.io/IntersectionObserver/#intersectionobserver) once the target image or text content has loaded. That
approach is less efficient and requires registering observers early, so
exposing [`intersectionRect`](#dom-performanceelementtiming-intersectionrect) directly does not reveal information that is not
already accessible to script.
