## 1. Introduction

*This section is non-normative.* The LargestContentfulPaint API enables
developers to gain visibility into the loading and rendering process of
the web pages, in order for them to be able to optimize it.

Developers need a reliable metric that correlates with their user's
visual rendering experience. Paint loading metrics such as First Paint
and First Contentful Paint focus on initial rendering, but don't take
into account the importance of the painted content, and therefore may
indicate times in which the user still does not consider the page
useful.

Largest Contentful Paint (LCP) aims to be a page-load metric that:

- better correlates with user experience than First Paint and First
 Contentful Paint

- is easy to understand and reason about

- reduces the chance of gaming

The largest paint during the loading process of the page is likely to
signify a meaningful event from the user's perspective, and is therefore
something we want to expose by default to developers, enabling
performance teams, analytics providers and lab-based measurement tools
to collect those metrics without requiring extra annotation work by the
folks creating the content itself. The [LCP
explainer](https://github.com/w3c/largest-contentful-paint/blob/main/lcp-explainer.md)
describes how to compute the LCP metric from
[`LargestContentfulPaint`](#largestcontentfulpaint) entries.

The API relies heavily on concepts defined in
[\[PAINT-TIMING\]](#biblio-paint-timing "Paint Timing"),
which can be thought of as the low-level primitive that this high-level
feature is built on top of. For cases where the content creators are
willing to annotate their content and indicate the important points in
the page's loading cycle,
[\[ELEMENT-TIMING\]](#biblio-element-timing "Element Timing API")
is the API that will provide them more control over the elements that
get reported.

[NOTE:] The Largest Contentful Paint API will only expose
elements that are
[timing-eligible](https://w3c.github.io/paint-timing/#timing-eligible). Note that unlike Element Timing, there is no need to
annotate elements in order to have them be eligible for Largest
Contentful Paint.

### 1.1. Largest content

The algorithm used for this API keeps track of the content seen so far.
Whenever a new largest content is found, a new entry is created for it.
Content that is removed is still considered by the algorithm. In
particular, if the content removed was the largest, then a new entry is
created only if larger content is ever added. The algorithm terminates
whenever scroll or input events occur, since those are likely to
introduce new content into the website.

### 1.2. Usage example

The following example shows an image and a large body of text. The
developer then registers an observer that gets candidate entries for the
largest paint while the page is loading.

```
<img src="large_image.jpg">
<p id='large-paragraph'>This is large body of text.</p>
...
<script>
const observer = new PerformanceObserver((list) => {
 let perfEntries = list.getEntries();
 let lastEntry = perfEntries[perfEntries.length - 1];
 // Process the latest candidate for largest contentful paint
});
observer.observe({entryTypes: ['largest-contentful-paint']});
</script>
```

### 1.3. Limitations

*This section is non-normative.*

The LargestContentfulPaint API is based on heuristics. As such, it is
error prone. It has the following problems:

- The algorithm halts when it detects certain types of user inputs.
 However, this means that the algorithm will not capture the main
 content if the user input occurs before the main content is displayed.
 In fact, the algorithm may produce meaningless results or no results
 at all if user input occurs very early.

- To account for image carousels, content is still considered as the
 largest even if it's removed. This presents problems for websites with
 splash screens that use large content as placeholders.

The LargestContentfulPaint API is based on document loads. Therefore it
is not reset on:

- Back-forward cache, or bfcache, restorations.

- Same document history navigations as used within rich, JavaScript,
 applications.

When using the LargestContentfulPaint API you may wish to consider how
to handle these, outside of this API, since users may consider them as
page loads.

Additionally, pages loaded initially off-screen, such as in background
tabs, or through prerendering technology, will report larger values than
may be expected since they measure the time from load until paint so
again need to be considered how to handle.

## 2. Terminology

A [largest contentful paint
candidate] is a
[struct](https://infra.spec.whatwg.org/#struct) containing the following members:

- [element], an
 [element](https://dom.spec.whatwg.org/#concept-element)

- [size], a
 [number](https://drafts.csswg.org/css-values-4/#number)

- [width], a
 [number](https://drafts.csswg.org/css-values-4/#number)

- [height], a
 [number](https://drafts.csswg.org/css-values-4/#number)

- [request], a
 [Request](https://fetch.spec.whatwg.org/#concept-request) or null

- [loadTime], a
 [number](https://drafts.csswg.org/css-values-4/#number)

 A [largest contentful paint
candidate](#largest-contentful-paint-candidate)'s
[element](#largest-contentful-paint-candidate-element) can be stored weakly to prevent leaking elements that
have been removed from the DOM.

## 3. Largest Contentful Paint

 A user agent implementing the Largest Contentful Paint
API would need to include `"largest-contentful-paint"` in [`supportedEntryTypes`](https://w3c.github.io/performance-timeline/#dom-performanceobserver-supportedentrytypes) for [`Window`](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window) contexts. This allows developers to detect support for
the API.

Largest Contentful Paint involves the following new interface:

### 3.1. [`LargestContentfulPaint` interface]
```
[Exposed=Window]
interface LargestContentfulPaint : PerformanceEntry {
 readonly attribute DOMHighResTimeStamp loadTime;
 readonly attribute unsigned long size;
 readonly attribute DOMString id;
 readonly attribute USVString url;
 readonly attribute Element? element;
 [Default] object toJSON();
};

LargestContentfulPaint includes PaintTimingMixin;
```

Each [`LargestContentfulPaint`](#largestcontentfulpaint) object has these associated concepts:

- A [size],
 initially set to 0.

- A [loadTime],
 initially set to 0.

- An [id],
 initially set to the empty string.

- A [url],
 initially set to the empty string.

- An [element]
 containing the associated [`Element`](https://dom.spec.whatwg.org/#element), initially set to `null`.

The [`entryType`](https://w3c.github.io/performance-timeline/#dom-performanceentry-entrytype) attribute's getter must return the [`DOMString`](https://webidl.spec.whatwg.org/#idl-DOMString) `"largest-contentful-paint"`.

The [`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name) attribute's getter must return the empty string.

The [`startTime`](https://w3c.github.io/performance-timeline/#dom-performanceentry-starttime) attribute's getter must return the value of
[this](https://webidl.spec.whatwg.org/#this)'s [`renderTime`](https://w3c.github.io/paint-timing/#dom-painttimingmixin-rendertime).

The [`duration`](https://w3c.github.io/performance-timeline/#dom-performanceentry-duration) attribute's getter must return 0.

The [`loadTime`](#dom-largestcontentfulpaint-loadtime) attribute must return the value of
[this](https://webidl.spec.whatwg.org/#this)'s
[loadTime](#largestcontentfulpaint-loadtime).

The [`size`](#dom-largestcontentfulpaint-size) attribute must return the value of
[this](https://webidl.spec.whatwg.org/#this)'s
[size](#largestcontentfulpaint-size).

The [`id`](#dom-largestcontentfulpaint-id) attribute must return the value of
[this](https://webidl.spec.whatwg.org/#this)'s
[id](#largestcontentfulpaint-id).

The [`url`](#dom-largestcontentfulpaint-url) attribute must return the value of
[this](https://webidl.spec.whatwg.org/#this)'s
[url](#largestcontentfulpaint-url).

The [`element`](#dom-largestcontentfulpaint-element) attribute's getter must perform the following steps:

1. If [this](https://webidl.spec.whatwg.org/#this)'s
 [element](#largestcontentfulpaint-element) is not [exposed for paint
 timing](https://w3c.github.io/paint-timing/#exposed-for-paint-timing) given null, return null.

2. Return [this](https://webidl.spec.whatwg.org/#this)'s
 [element](#largestcontentfulpaint-element).

 The above algorithm defines that an element that is no
longer a
[descendant](https://dom.spec.whatwg.org/#concept-tree-descendant) of the [`Document`](https://dom.spec.whatwg.org/#document) will no longer be returned by [`element`](#dom-largestcontentfulpaint-element)'s attribute getter, including elements that are inside
a shadow DOM.

This specification also extends [`Document`](https://dom.spec.whatwg.org/#document) by adding to it:

- A [current largest contentful paint
 candidate], a [largest contentful paint
 candidate](#largest-contentful-paint-candidate) or null, initially null.

## 4. Processing model

Each [`Window`](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window) has [has dispatched scroll
event], a boolean which is initially set to false.

### 4.1. Modifications to the DOM specification

*This section will be removed once the
[\[DOM\]](#biblio-dom "DOM Standard") specification
has been modified.*

We modify the [event dispatch
algorithm](https://dom.spec.whatwg.org/#concept-event-dispatch) as follows.

Right after step 1, we add the following step:

- If `target`'s [relevant global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-global) is a [`Window`](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window) object, `event`'s [`type`](https://dom.spec.whatwg.org/#dom-event-type) is [`scroll`](https://drafts.csswg.org/cssom-view-1/#eventdef-document-scroll) and its [`isTrusted`](https://dom.spec.whatwg.org/#dom-event-istrusted) is true, set `target`'s [relevant global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-global)'s [has dispatched scroll
 event](#has-dispatched-scroll-event) to true.

### 4.2. Report Largest Contentful Paint

When asked to [report largest contentful
paint] given a [`Document`](https://dom.spec.whatwg.org/#document) `document`, a [paint timing
info](https://w3c.github.io/paint-timing/#paint-timing-info) `paintTimingInfo`, an [ordered
set](https://infra.spec.whatwg.org/#ordered-set) of [pending image
records](https://w3c.github.io/paint-timing/#pending-image-record) `paintedImages`, and an [ordered
set](https://infra.spec.whatwg.org/#ordered-set) of
[elements](https://dom.spec.whatwg.org/#concept-element) `paintedTextElements`, perform the following
steps:

 Each pending image record in `paintedImages`
and text element in `paintedTextElements` will only be
reported exactly once, from [mark paint
timing](https://w3c.github.io/paint-timing/#mark-paint-timing), for the first paint where the element is considered
paintable (i.e. has opacity and visibility) and contentful (i.e. image
resource or blocking fonts are sufficiently loaded).

1. Let `window` be `document`'s [relevant global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-global).

2. If either of `window`'s [has dispatched scroll
 event](#has-dispatched-scroll-event) or [has dispatched input
 event](https://w3c.github.io/event-timing/#has-dispatched-input-event) is true, return.

3. Let `newCandidate` be the result of [computing a new
 largest contentful paint
 candidate](#compute-a-new-largest-contentful-paint-candidate) given `document`,
 `paintedImages`, `paintedTextElements`, and
 `document`'s [current largest contentful paint
 candidate](#current-largest-contentful-paint-candidate).

4. If `newCandidate` is null, return.

5. Set `document`'s [current largest contentful paint
 candidate](#current-largest-contentful-paint-candidate) to `newCandidate`.

6. Let `entry` be the result of [creating a
 LargestContentfulPaint
 entry](#create-a-largestcontentfulpaint-entry) with `newCandidate`,
 `paintTimingInfo`, and `document`.

7. [Queue a paint-timed
 PerformanceEntry](https://w3c.github.io/paint-timing/#queue-a-paint-timed-performanceentry) given `entry`.

To [compute a new largest contentful paint
candidate], given a [`Document`](https://dom.spec.whatwg.org/#document) `document`, an [ordered
set](https://infra.spec.whatwg.org/#ordered-set) of [pending image
records](https://w3c.github.io/paint-timing/#pending-image-record) `paintedImages`, an [ordered
set](https://infra.spec.whatwg.org/#ordered-set) of
[elements](https://dom.spec.whatwg.org/#concept-element) `paintedTextElements`, and a [largest
contentful paint
candidate](#largest-contentful-paint-candidate) or null `currentCandidate`, perform the
following steps. They return a [largest contentful paint
candidate](#largest-contentful-paint-candidate) or null.

1. Let `currentSize` be `currentCandidate`'s
 [size](#largest-contentful-paint-candidate-size) if `currentCandidate` is not null or 0
 otherwise.

2. Let `largestSize` be `currentSize`.

3. Let `newCandidate` be null.

4. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `record` of `paintedImages`:

 1. Let `imageElement` be `record`'s
 [element](https://w3c.github.io/paint-timing/#pending-image-record-element).

 2. If `imageElement` is not [exposed for paint
 timing](https://w3c.github.io/paint-timing/#exposed-for-paint-timing), given `document`, continue.

 3. Let `intersectionRect` be the value returned by the
 intersection rect algorithm using `imageElement` as
 the target and viewport as the root.

 4. Let `result` be the [effective visual
 size](#effective-visual-size) of `imageElement` given
 `intersectionRect`, `record`'s
 [request](https://w3c.github.io/paint-timing/#pending-image-record-request), and `document`.

 5. If `result` is null, continue.

 6. If `result`'s
 [size](#effective-visual-size-result-size) is less than or equal to
 `largestSize`, continue.

 7. Set `largestSize` to `result`'s
 [size](#effective-visual-size-result-size).

 8. Set `newCandidate` to be a new [largest contentful
 paint
 candidate](#largest-contentful-paint-candidate) with the following values:

 1. [element](#largest-contentful-paint-candidate-element) set to `imageElement`.

 2. [size](#largest-contentful-paint-candidate-size) set to `result`'s
 [size](#effective-visual-size-result-size).

 3. [width](#largest-contentful-paint-candidate-width) set to `result`'s
 [width](#effective-visual-size-result-width).

 4. [height](#largest-contentful-paint-candidate-height) set to `result`'s
 [height](#effective-visual-size-result-height).

 5. [request](#largest-contentful-paint-candidate-request) set to `record`'s
 [request](https://w3c.github.io/paint-timing/#pending-image-record-request).

 6. [loadTime](#largest-contentful-paint-candidate-loadtime) set to `record`'s
 [loadTime](https://w3c.github.io/paint-timing/#pending-image-record-loadtime).

5. [For
 each](https://infra.spec.whatwg.org/#list-iterate) `element` of
 `paintedTextElements`,

 1. If `element` is not [exposed for paint
 timing](https://w3c.github.io/paint-timing/#exposed-for-paint-timing), given `document`, continue.

 2. If `element` has [alpha
 channel](https://drafts.csswg.org/css-color-4/#alpha-channel) value \<=0 or
 [opacity](https://drafts.csswg.org/css-color-3/#opacity) value \<=0:

 1. If `element`'s
 [text-shadow](https://drafts.csswg.org/css-text-decor-4/#propdef-text-shadow) value is none,
 `element`'s
 [stroke-color](https://drafts.csswg.org/fill-stroke-3/#propdef-stroke-color) value is
 [transparent](https://drafts.csswg.org/css-color-3/#transparent-def) and `element`'s
 [stroke-image](https://drafts.csswg.org/fill-stroke-3/#propdef-stroke-image) value is none,
 continue.

 3. Let `intersectionRect` be the union of the border
 boxes of all [`Text`](https://dom.spec.whatwg.org/#text)
 [nodes](https://dom.spec.whatwg.org/#concept-node) in `element`'s [set of owned text
 nodes](https://w3c.github.io/paint-timing/#set-of-owned-text-nodes), intersected with the visual viewport.

 4. Let `result` be the [effective visual
 size](#effective-visual-size) of `element` given
 `intersectionRect`, null, and `document`.

 5. If `result` is null, continue.

 6. If `result`'s
 [size](#effective-visual-size-result-size) is less than or equal to
 `largestSize`, continue.

 7. Set `largestSize` to `result`'s
 [size](#effective-visual-size-result-size).

 8. Set `newCandidate` to be a new [largest contentful
 paint
 candidate](#largest-contentful-paint-candidate) with the following values:

 1. [element](#largest-contentful-paint-candidate-element) set to `element`.

 2. [size](#largest-contentful-paint-candidate-size) set to `result`'s
 [size](#effective-visual-size-result-size).

 3. [width](#largest-contentful-paint-candidate-width) set to `result`'s
 [width](#effective-visual-size-result-width).

 4. [height](#largest-contentful-paint-candidate-height) set to `result`'s
 [height](#effective-visual-size-result-height).

 5. [request](#largest-contentful-paint-candidate-request) set to null.

 6. [loadTime](#largest-contentful-paint-candidate-loadtime) set to 0.

6. If `newCandidate` is not null and
 `currentSize` is greater than 0:

 1. If `newCandidate`'s
 [width](#largest-contentful-paint-candidate-width) minus `currentCandidate`'s
 [width](#largest-contentful-paint-candidate-width) is less than or equal to 3, and
 `newCandidate`'s
 [height](#largest-contentful-paint-candidate-height) minus `currentCandidate`'s
 [height](#largest-contentful-paint-candidate-height) is less than or equal to 3, return null.

7. Return `newCandidate`.

### 4.3. Determine the effective visual size of an element

In order to determine the [effective visual size] of an
[Element](https://dom.spec.whatwg.org/#concept-element), run the following steps:

: `intersectionRect`, a [`DOMRectReadOnly`](https://drafts.csswg.org/geometry-1/#domrectreadonly)

: `imageRequest`, a [`Request`](https://fetch.spec.whatwg.org/#request) or null

: `element`, an
 [Element](https://dom.spec.whatwg.org/#concept-element)

: `document`, a
 [Document](https://dom.spec.whatwg.org/#concept-document)

Output

: An [effective visual size result], which is a
 [struct](https://infra.spec.whatwg.org/#struct) with items
 [size]
 (a
 [number](https://drafts.csswg.org/css-values-4/#number)), [width] (a
 [number](https://drafts.csswg.org/css-values-4/#number)), and [height] (a
 [number](https://drafts.csswg.org/css-values-4/#number)), representing the effective visual size, width,
 and height to report for Largest Contentful Paint, in pixels; or
 null if the element should not be an LCP candidate.

 1. Let `width` be `intersectionRect`'s
 [`width`](https://drafts.csswg.org/geometry-1/#dom-domrectreadonly-width), rounded up to the nearest integer.

 2. Let `height` be `intersectionRect`'s
 [`height`](https://drafts.csswg.org/geometry-1/#dom-domrectreadonly-height), rounded up to the nearest integer.

 3. Let `size` be `width`` * ``height`.

 4. Let `root` be `document`'s [browsing
 context](https://html.spec.whatwg.org/multipage/document-sequences.html#concept-document-bc)'s [top-level browsing
 context](https://html.spec.whatwg.org/multipage/document-sequences.html#top-level-browsing-context)'s [active
 document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document).

 5. Let `rootWidth` be `root`'s [visual
 viewport](https://drafts.csswg.org/css-viewport/#visual-viewport)'s width, excluding any scrollbars.

 6. Let `rootHeight` be `root`'s [visual
 viewport](https://drafts.csswg.org/css-viewport/#visual-viewport)'s height, excluding any scrollbars.

 7. If `size` is equal to `rootWidth` times
 `rootHeight`, return null.

 [background-image](https://drafts.csswg.org/css-backgrounds-3/#propdef-background-image)s that cover the entire
 [visual
 viewport](https://drafts.csswg.org/css-viewport/#visual-viewport) are excluded.

 8. If `imageRequest` is not null, run the following
 steps to adjust for image position and upscaling:

 1. Let `concreteDimensions` be
 `imageRequest`'s [concrete object
 size](https://drafts.csswg.org/css-images-3/#concrete-object-size) within `element`.

 2. Let `visibleDimensions` be
 `concreteDimensions`, adjusted for positioning by
 [object-position](https://drafts.csswg.org/css-images-3/#propdef-object-position) or
 [background-position](https://drafts.csswg.org/css-backgrounds-3/#propdef-background-position) and
 `element`'s [content
 box](https://drafts.csswg.org/css-box-4/#content-box).

 Some of those algorithms are not rigorously
 defined in CSS. The expected result is to get the actual
 position and size of the image in `element` as a
 [`DOMRectReadOnly`](https://drafts.csswg.org/geometry-1/#domrectreadonly).

 3. Let `layoutArea` be
 `visibleDimensions``’s `[`width`](https://drafts.csswg.org/geometry-1/#dom-domrectreadonly-width)` * ``visibleDimensions``’s `[`height`](https://drafts.csswg.org/geometry-1/#dom-domrectreadonly-height).

 4. If `imageRequest`'s
 [response](https://fetch.spec.whatwg.org/#concept-response)'s content length in bytes is less than
 `layoutArea` \* 0.004, then return null.

 This heuristic tests whether the image
 resource contains sufficient data to be seen as contentful
 to the user. It compares the transferred file size with the
 image's unclipped, pre-transform rendered layout size
 (excluding element decorations, letterboxing, CSS
 transforms, and viewport clipping). Images which encode a
 very large number of pixels within a very small number of
 bytes are typically low-content backgrounds, gradients, or
 placeholders, and are not considered as LCP candidates.

 5. Let `clientContentRect` be the smallest
 [`DOMRectReadOnly`](https://drafts.csswg.org/geometry-1/#domrectreadonly) containing `visibleDimensions`
 with the CSS
 [transform](https://drafts.csswg.org/css-transforms-1/#propdef-transform)s of
 `element` and its ancestors applied.

 6. Let `intersectingClientContentRect` be the
 intersection of `clientContentRect` with
 `intersectionRect`.

 7. Set `width` to
 `intersectingClientContentRect`'s [`width`](https://drafts.csswg.org/geometry-1/#dom-domrectreadonly-width), rounded up to the nearest integer.

 8. Set `height` to
 `intersectingClientContentRect`'s [`height`](https://drafts.csswg.org/geometry-1/#dom-domrectreadonly-height), rounded up to the nearest integer.

 9. Set `size` to `width`` * ``height`.

 This ensures that we only intersect with
 the image itself and not with the element's decorations.

 10. Let `naturalArea` be
 `imageRequest``’s `[`natural width`](https://drafts.csswg.org/css-images-3/#natural-width)` * ``imageRequest``’s `[`natural height`](https://drafts.csswg.org/css-images-3/#natural-height).

 11. If `naturalArea` is 0, then return null.

 12. Let `boundingClientArea` be
 `clientContentRect``’s `[`width`](https://drafts.csswg.org/geometry-1/#dom-domrectreadonly-width)` * ``clientContentRect``’s `[`height`](https://drafts.csswg.org/geometry-1/#dom-domrectreadonly-height).

 13. Let `scaleFactor` be
 `boundingClientArea`` / ``naturalArea`.

 14. If `scaleFactor` is greater than 1, then divide
 `size` by `scaleFactor`.

 9. Return an [effective visual size
 result](#effective-visual-size-result) with
 [size](#effective-visual-size-result-size) set to `size`,
 [width](#effective-visual-size-result-width) set to `width`, and
 [height](#effective-visual-size-result-height) set to `height`.

### 4.4. Create a LargestContentfulPaint entry

In order to [create a [`LargestContentfulPaint`](#largestcontentfulpaint) entry], the user agent must run the
following steps:

: `candidate`, a [largest contentful paint
 candidate](#largest-contentful-paint-candidate)

: `paintTimingInfo`, a [paint timing
 info](https://w3c.github.io/paint-timing/#paint-timing-info)

: `document`, a [`Document`](https://dom.spec.whatwg.org/#document)

Output

: A [`LargestContentfulPaint`](#largestcontentfulpaint)

 1. Let `url` be the empty string.

 2. If `candidate`'s
 [request](#largest-contentful-paint-candidate-request) is not null, set `url` to be
 `candidate`'s
 [request](#largest-contentful-paint-candidate-request)'s
 [URL](https://fetch.spec.whatwg.org/#concept-request-url).

 3. Let `entry` be a new [`LargestContentfulPaint`](#largestcontentfulpaint) entry with `document`'s [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm), whose [paint timing
 info](https://w3c.github.io/paint-timing/#painttimingmixin-paint-timing-info) is `paintTimingInfo`, with its

 - [`size`](#dom-largestcontentfulpaint-size) set to `candidate`'s
 [size](#largest-contentful-paint-candidate-size),

 - [`url`](#dom-largestcontentfulpaint-url) set to `url`,

 - [`id`](#dom-largestcontentfulpaint-id) set to `candidate`'s
 [element](#largest-contentful-paint-candidate-element)'s [`id`](https://dom.spec.whatwg.org/#dom-element-id),

 - [`loadTime`](#dom-largestcontentfulpaint-loadtime) set to `candidate`'s
 [loadTime](#largest-contentful-paint-candidate-loadtime),

 - and [`element`](#dom-largestcontentfulpaint-element) set to `candidate`'s
 [element](#largest-contentful-paint-candidate-element).

 4. Return `entry`.

## 5. Security & privacy considerations

This API relies on
[\[PAINT-TIMING\]](#biblio-paint-timing "Paint Timing")
for its underlying primitives---including [`PaintTimingMixin`](https://w3c.github.io/paint-timing/#painttimingmixin) ([`paintTime`](https://w3c.github.io/paint-timing/#dom-painttimingmixin-painttime), [`presentationTime`](https://w3c.github.io/paint-timing/#dom-painttimingmixin-presentationtime), and [`renderTime`](https://w3c.github.io/paint-timing/#dom-painttimingmixin-rendertime)), [`loadTime`](#dom-largestcontentfulpaint-loadtime), and element exposure checks---and inherits the
considerations described in [Paint Timing § 6 Security & privacy
considerations](https://w3c.github.io/paint-timing/#sec-security)
(covering image load timing, cross-origin isolation and timestamp
coarsening for presentation timing, platform display cadence, and
cross-frame and DOM boundary isolation).

Unlike the similar API
[\[ELEMENT-TIMING\]](#biblio-element-timing "Element Timing API")
(see [Element Timing API § 4 Security & privacy
considerations](https://w3c.github.io/element-timing/#sec-security)),
LCP does not require explicit element annotation and may expose timing
details of some elements with small sizes, if they are still the largest
elements to be painted up until that point in the page's loading. That
does not expose sensitive information beyond what
[\[PAINT-TIMING\]](#biblio-paint-timing "Paint Timing")
and
[\[ELEMENT-TIMING\]](#biblio-element-timing "Element Timing API")
already enable.
