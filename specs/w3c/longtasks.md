## 1. Introduction

As the page is loading and while the user is interacting with the page
afterwards, both the application and browser queue various events that
are then executed by the browser \-- e.g. user agent schedules input
events based on user's activity, the application schedules callbacks for
requestAnimationFrame and other callbacks, etc. Once in the queue, the
browser dequeues these events one-by-one and executes them.

However, some tasks can take a long time (multiple frames) and if/when
that happens, the UI thread may become blocked and block all other tasks
as well. To the user, this is commonly visible as a \"locked up\" page
where the browser is unable to respond to user input; this is a major
source of bad user experience on the web today:

Delayed \"time to Interactive\":

: while the page is loading, or even completely visually rendered,
 long tasks often tie up the main thread and prevent the user from
 interacting with the page. Poorly designed third-party content is
 frequently the culprit.

High/variable input latency:

: critical user-interaction events (e.g. tap, click, scroll, wheel,
 etc.) are queued behind long tasks which yields janky and
 unpredictable user experience.

High/variable event handling latency:

: like input, processing event callbacks (e.g. onload events, etc.)
 delay application updates.

Janky animations and scrolling:

: some animation and scrolling interactions require coordination
 between compositor and main threads; if a long task is blocking the
 main thread it can affect responsiveness of animations and
 scrolling.

Some applications (and
[RUM](https://en.wikipedia.org/wiki/Real_user_monitoring) vendors) are
already attempting to identify and track cases where \"long tasks\"
happen. For example, one known pattern is to install a \~short periodic
timer and inspect the elapsed time between the successive expirations:
if the elapsed time is greater than the timer period, then there is high
likelihood that one or more long tasks have delayed execution of the
event loop. This approach mostly works but has several bad performance
implications: by polling to detect long tasks, the application prevents
quiescence and long idle blocks (see requestIdleCallback); it's bad for
battery life; there is no way to know what is causing the delay (e.g.
first party or third party code).

The
[RAIL](https://developers.google.com/web/fundamentals/performance/rail)
performance model suggests that applications should respond to user
input in less than 100ms (for touch move and scrolling, the threshold is
16ms). The goal of this API is to surface notifications about tasks that
may prevent the application from hitting these targets. This API
surfaces tasks that take 50ms or more. A website without these tasks
should respond to user input in under 100ms: it will take less than 50ms
to finish the task that is being executed when the user input is
received and less than 50ms to execute the task to react to such user
input.

### 1.1. Usage Example

```
const observer = new PerformanceObserver(function(list) {
 for (const entry of list.getEntries()) {
 // Process long task notifications:
 // report back for analytics and monitoring
 // ...
 }
});
// Register observer for previous and future long task notifications.
observer.observe({type: "longtask", buffered: true});
// Long script execution after this will result in queueing
// and receiving "longtask" entries in the observer.
```

## 2. Terminology

[Long task]
refers to any of the following occurrences whose duration exceeds 50ms:

- An event loop
 [task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) plus the [perform a microtask
 checkpoint](https://html.spec.whatwg.org/multipage/webappapis.html#perform-a-microtask-checkpoint) that follows immediately afterwards. This captures
 the duration of an event loop
 [task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task), including its associated
 [microtasks](https://html.spec.whatwg.org/multipage/webappapis.html#microtask).

- An [update the
 rendering](https://html.spec.whatwg.org/multipage/webappapis.html#update-the-rendering) step within the [event loop processing
 model](https://html.spec.whatwg.org/multipage/#event-loop-processing-model).

- A pause between the last step and the next first step of the [event
 loop processing
 model](https://html.spec.whatwg.org/multipage/#event-loop-processing-model). This captures any work that the user agent performs
 in its UI thread outside of the [event
 loop](https://html.spec.whatwg.org/multipage/#event-loop).

The [browsing context container] for a [browsing
context](https://html.spec.whatwg.org/multipage/#browsing-context) `bc` is `bc`'s [active
document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document)'s [node
navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#node-navigable)'s
[container](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-container).

 This term is outdated, and the new terms should be
reused when revamping this.

[Culprit browsing context container] refers to the [browsing
context
container](#browsing-context-container)
([`iframe`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#the-iframe-element),
[`object`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#the-object-element), etc.) that is being implicated, on the whole, for
a [long task](#long-task).

[Attribution]
refers to identifying the type of work (such as script, layout etc.)
that contributed significantly to the long task, as well as identifying
which [culprit browsing context
container](#culprit-browsing-context-container) is responsible for that work.

## 3. Long Task Timing

Long Task timing involves the following new interfaces:

### 3.1. [`PerformanceLongTaskTiming` interface]
```
[Exposed=Window]
interface PerformanceLongTaskTiming : PerformanceEntry {
 /* Overloading PerformanceEntry */
 readonly attribute DOMHighResTimeStamp startTime;
 readonly attribute DOMHighResTimeStamp duration;
 readonly attribute DOMString name;
 readonly attribute DOMString entryType;

 readonly attribute FrozenArray<TaskAttributionTiming> attribution;
 [Default] object toJSON();
};
```

The values of the attributes of a [`PerformanceLongTaskTiming`](#performancelongtasktiming) are set in the processing model in [§ 4.1 Report long
tasks](#report-long-tasks). The following provides an informative
summary of how they will be set.

The [`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name) attribute's getter will return one of the following
strings:

\"[`unknown`]\"

: The long task originated from work that the user agent performed
 outside of the [event
 loop](https://html.spec.whatwg.org/multipage/#event-loop).

\"[`self`]\"

: The long task originated from an event loop
 [task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) within this [browsing
 context](https://html.spec.whatwg.org/multipage/#browsing-context).

\"[`same-origin-ancestor`]\"

: The long task originated from an event loop
 [task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) within a
 [same-origin](https://html.spec.whatwg.org/multipage/browsers.html#same-origin) [ancestor
 navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#ancestor-navigables).

\"[`same-origin-descendant`]\"

: The long task originated from an event loop
 [task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) within a
 [same-origin](https://html.spec.whatwg.org/multipage/browsers.html#same-origin) [descendant browsing
 context](https://html.spec.whatwg.org/multipage/#list-of-the-descendant-browsing-contexts).

\"[`same-origin`]\"

: The long task originated from an event loop
 [task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) within a
 [same-origin](https://html.spec.whatwg.org/multipage/browsers.html#same-origin) [browsing
 context](https://html.spec.whatwg.org/multipage/#browsing-context) that is not an ancestor or descendant.

\"[`cross-origin-ancestor`]\"

: The long task originated from an event loop
 [task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) within a cross-origin [ancestor
 navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#ancestor-navigables).

\"[`cross-origin-descendant`]\"

: The long task originated from an event loop
 [task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) within a cross-origin [descendant browsing
 context](https://html.spec.whatwg.org/multipage/#list-of-the-descendant-browsing-contexts).

\"[`cross-origin-unreachable`]\"

: The long task originated from an event loop
 [task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) within a cross-origin [browsing
 context](https://html.spec.whatwg.org/multipage/#browsing-context) that is not an ancestor or descendant.

\"[`multiple-contexts`]\"

: The long task originated from an event loop
 [task](https://html.spec.whatwg.org/multipage/webappapis.html#concept-task) involving multiple [browsing
 contexts](https://html.spec.whatwg.org/multipage/#browsing-context).

 There are some inconsistencies across these names, such
as the \"-unreachable\" and the \"-contexts\" suffixes. These names are
kept for backward compatibility reasons.

The [`entryType`](#dom-performancelongtasktiming-entrytype) attribute's getter step is to return
`"longtask"`.

The [`startTime`](#dom-performancelongtasktiming-starttime) attribute's getter step is to return a
[`DOMHighResTimeStamp`](https://w3c.github.io/hr-time/#idl-def-domhighrestimestamp) of when the task started.

The [`duration`](#dom-performancelongtasktiming-duration) attribute's getter step is to return a
[`DOMHighResTimeStamp`](https://w3c.github.io/hr-time/#idl-def-domhighrestimestamp) equal to the elapsed time between the start and end of
task, with a 1 ms granularity.

The
[`attribution`] attribute's getter will return a frozen
array of [`TaskAttributionTiming`](#taskattributiontiming) entries.

### 3.2. [`TaskAttributionTiming` interface]
```
[Exposed=Window]
interface TaskAttributionTiming : PerformanceEntry {
 /* Overloading PerformanceEntry */
 readonly attribute DOMHighResTimeStamp startTime;
 readonly attribute DOMHighResTimeStamp duration;
 readonly attribute DOMString name;
 readonly attribute DOMString entryType;

 readonly attribute DOMString containerType;
 readonly attribute DOMString containerSrc;
 readonly attribute DOMString containerId;
 readonly attribute DOMString containerName;
 [Default] object toJSON();
};
```

The values of the attributes of a [`TaskAttributionTiming`](#taskattributiontiming) are set in the processing model in [§ 4.1 Report long
tasks](#report-long-tasks). The following provides an informative
summary of how they will be set.

The [`name`](#dom-taskattributiontiming-name) attribute's getter will always return
\"`unknown`\".

The [`entryType`](#dom-taskattributiontiming-entrytype) attribute's getter will always return
\"`taskattribution`\".

The [`startTime`](#dom-taskattributiontiming-starttime) attribute's getter will always return 0.

The [`duration`](#dom-taskattributiontiming-duration) attribute's getter will always return 0.

The
[`containerType`] attribute's getter will return the type
of the [culprit browsing context
container](#culprit-browsing-context-container), such as \"`iframe`\", \"`embed`\", or \"`object`\". If no single [culprit browsing context
container](#culprit-browsing-context-container) is found, it will return \"`window`\".

The
[`containerName`] attribute's getter will return the value
of the
[container](#culprit-browsing-context-container)'s `name` content
attribute. If no single [culprit browsing context
container](#culprit-browsing-context-container) is found, it will return the empty string.

The
[`containerId`] attribute's getter will return the value
of the
[container](#culprit-browsing-context-container)'s `id` content
attribute. If no single [culprit browsing context
container](#culprit-browsing-context-container) is found, it will return the empty string.

The
[`containerSrc`] attribute's getter will return the value
of the
[container](#culprit-browsing-context-container)'s `src` content
attribute. If no single [culprit browsing context
container](#culprit-browsing-context-container) is found, it will return the empty string.

### 3.3. Pointing to the culprit

::: non-normative
*This section is non-normative.*

A [long task](#long-task) can
involve different types of work (such as script, layout, style etc), and
it could be executed within different [browsing
contexts](https://html.spec.whatwg.org/multipage/#browsing-context), or it could be global in nature such as a long garbage
collection that spans the entire [agent
cluster](https://html.spec.whatwg.org/multipage/#integration-with-the-javascript-agent-cluster-formalism) or [browsing context group
set](https://html.spec.whatwg.org/multipage/#browsing-context-group-set).

Thus [attribution](#attribution)
has a couple of facets:

- Pointing to the origin of the long task and/or the overall location of
 the [culprit browsing
 context](#culprit-browsing-context-container): this is referred to as [minimal culprit
 attribution] and is captured in the [`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name) field.

- Pointing to the type of work involved in the [long
 task](#long-task), and its
 associated [culprit browsing context
 container](#culprit-browsing-context-container): this is captured in [`TaskAttributionTiming`](#taskattributiontiming) objects in the [`attribution`](#dom-performancelongtasktiming-attribution) field of [`PerformanceLongTaskTiming`](#performancelongtasktiming).

Therefore, [`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name) and [`attribution`](#dom-performancelongtasktiming-attribution) fields on [`PerformanceLongTaskTiming`](#performancelongtasktiming) together paint the picture for where the blame rests
for a long task. When delivering this information the Web's same-origin
policy must be adhered to.

These fields are not independent. The following gives an overview of how
they are related:

[`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name)

[Culprit browsing context
container](#culprit-browsing-context-container) implicated by [`attribution`](#dom-performancelongtasktiming-attribution)

\"[`self`](#self)\"

empty

\"[`same-origin-ancestor`](#same-origin-ancestor)\"

same-origin culprit

\"[`same-origin-descendant`](#same-origin-descendant)\"

same-origin culprit

\"[`same-origin`](#same-origin)\"

same-origin culprit

\"[`cross-origin-ancestor`](#cross-origin-ancestor)\"

empty

\"[`cross-origin-descendant`](#cross-origin-descendant)\"

empty

\"[`cross-origin-unreachable`](#cross-origin-unreachable)\"

empty

\"[`multiple-contexts`](#multiple-contexts)\"

empty

\"[`unknown`](#unknown)\"

empty

## 4. Processing model

 A user agent implementing the Long Tasks API would need
to include `"longtask"` in
[`supportedEntryTypes`](https://w3c.github.io/performance-timeline/#supportedentrytypes-attribute) for [`Window`](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window) contexts, respectively.

This allows developers to detect support for long tasks.

### 4.1. Report long tasks

Given `start time`, `end time`,
`top-level browsing contexts`, and `task`, perform
the following algorithm:

1. [Record task end
 time](https://w3c.github.io/long-animation-frames/#record-task-end-time) given `end time` and `task`'s
 [document](https://html.spec.whatwg.org/multipage/#concept-task-document).

2. If `end time` minus `start time` is less than
 the long tasks threshold of 50 ms, abort these steps.

3. Let `destinationRealms` be an empty set.

4. Determine the set of [JavaScript
 Realms](https://tc39.github.io/ecma262/#sec-code-realms) to which reports will be delivered:

 For each [top-level browsing
 context](https://html.spec.whatwg.org/multipage/document-sequences.html#top-level-browsing-context) `topmostBC` in
 `top-level browsing contexts`:

 1. Add `topmostBC`'s [active
 document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document)'s [relevant
 Realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm) to `destinationRealms`.

 2. Let `descendantBCs` be `topmostBC`'s
 [active
 document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document)'s [list of the descendant browsing
 contexts](https://html.spec.whatwg.org/multipage/#list-of-the-descendant-browsing-contexts).

 3. Let `document` be `descendantBC`'s [active
 document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document).

 4. For each `descendantBC` in
 `descendantBCs`, add (`document`'s
 [relevant
 Realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm), `document`'s [relevant settings
 object](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-settings-object)'s [cross-origin isolated
 capability](https://html.spec.whatwg.org/multipage/webappapis.html#concept-settings-object-cross-origin-isolated-capability)) to `destinationRealms`.

5. A user agent may remove some [JavaScript
 Realms](https://tc39.github.io/ecma262/#sec-code-realms) from `destinationRealms`.

 this removal could be used to avoid reporting long
tasks for [JavaScript
Realms](https://tc39.github.io/ecma262/#sec-code-realms) that the user agent handles in a separate process.
However, this concept is not specified precisely.

there is some ongoing discussion
regarding the scope of which [`Documents`](https://dom.spec.whatwg.org/#document) gain visibility over which long tasks, so this logic
could change in the future. [\[Issue
#75\]](https://github.com/WICG/longtasks/issues/75)

1. For each (`destinationRealm`,
 `crossOriginIsolatedCapability`) in
 `destinationRealms`:

 1. Let `name` be the empty string. This will be used to
 report [minimal culprit
 attribution](#minimal-culprit-attribution), below.

 2. Let `culpritSettings` be `null`.

 3. Process `task`'s [script evaluation environment
 settings object
 set](https://html.spec.whatwg.org/multipage/#script-evaluation-environment-settings-object-set) to determine `name` and
 `culpritSettings` as follows:

 1. If `task`'s [script evaluation environment
 settings object
 set](https://html.spec.whatwg.org/multipage/#script-evaluation-environment-settings-object-set) is empty: set `name` to
 \"[`unknown`](#unknown)\" and `culpritSettings` to
 `null`.

 2. Otherwise, if `task`'s [script evaluation
 environment settings object
 set](https://html.spec.whatwg.org/multipage/#script-evaluation-environment-settings-object-set)'s length is greater than one: set
 `name` to \"[`multiple-contexts`](#multiple-contexts)\" and `culpritSettings` to
 `null`.

 3. Otherwise, i.e. if `task`'s [script evaluation
 environment settings object
 set](https://html.spec.whatwg.org/multipage/#script-evaluation-environment-settings-object-set)'s length is one:

 1. Set `culpritSettings` to the single item in
 `task`'s [script evaluation environment
 settings object
 set](https://html.spec.whatwg.org/multipage/#script-evaluation-environment-settings-object-set).

 2. Let `destinationSettings` be
 `destinationRealm`'s [relevant settings
 object](https://html.spec.whatwg.org/multipage/webappapis.html#relevant-settings-object).

 3. Let `destinationOrigin` be
 `destinationSettings`'s
 [origin](https://html.spec.whatwg.org/multipage/webappapis.html#concept-settings-object-origin).

 4. Let `destinationBC` be
 `destinationSettings`'s [global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-settings-object-global)'s [browsing
 context](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window-bc).

 5. Let `culpritBC` be
 `culpritSettings`'s [global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-settings-object-global)'s [browsing
 context](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window-bc).

 6. Assert: `culpritBC` is not `null`.

 7. If `culpritSettings` is the same as
 `destinationSettings`, set `name`
 to \"[`self`](#self)\".

 8. Otherwise, if `culpritSettings`'s
 [origin](https://html.spec.whatwg.org/multipage/webappapis.html#concept-settings-object-origin) and `destinationOrigin` are
 [same
 origin](https://html.spec.whatwg.org/multipage/browsers.html#same-origin):

 1. If `destinationBC` is `null`, set `name`
 to \"[`same-origin`](#same-origin)\".

 2. Otherwise, if `culpritBC` is an
 [ancestor](https://html.spec.whatwg.org/multipage/#ancestor-browsing-context) of `destinationBC`, set
 `name` to
 \"[`same-origin-ancestor`](#same-origin-ancestor)\".

 3. Otherwise, if `destinationBC` is an
 [ancestor](https://html.spec.whatwg.org/multipage/#ancestor-browsing-context) of `culpritBC`, set
 `name` to
 \"[`same-origin-descendant`](#same-origin-descendant)\".

 4. Otherwise, set `name` to
 \"[`same-origin`](#same-origin)\".

 9. Otherwise:

 1. If `destinationBC` is `null`, set `name`
 to \"[`cross-origin-unreachable`](#cross-origin-unreachable)\".

 2. Otherwise, if `culpritBC` is an
 [ancestor](https://html.spec.whatwg.org/multipage/#ancestor-browsing-context) of `destinationBC`, set
 `name` to
 \"[`cross-origin-ancestor`](#cross-origin-ancestor)\" and set
 `culpritSettings` to `null`.

 [NOTE:] this is not reported because of
 security. Developers should look this up themselves.

 3. Otherwise, if `destinationBC` is an
 [ancestor](https://html.spec.whatwg.org/multipage/#ancestor-browsing-context) of `culpritBC`, set
 `name` to
 \"[`cross-origin-descendant`](#cross-origin-descendant)\".

 4. Otherwise, set `name` to
 \"[`cross-origin-unreachable`](#cross-origin-unreachable)\".

 4. Let `attribution` be a new
 [`TaskAttributionTiming`](#taskattributiontiming) object with `destinationRealm` and
 set its attributes as follows:

 1. Set `attribution`'s [`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name) attribute to \"[`unknown`](#unknown)\".

 [NOTE:] future iterations of this API will add more
 values to the [`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name) attribute of a
 [`TaskAttributionTiming`](#taskattributiontiming) object, but for now it can only be a single
 value.

 2. Set `attribution`'s [`entryType`](https://w3c.github.io/performance-timeline/#dom-performanceentry-entrytype) attribute to `"taskattribution"`.

 3. Set `attribution`'s [`startTime`](https://w3c.github.io/performance-timeline/#dom-performanceentry-starttime) and [`duration`](https://w3c.github.io/performance-timeline/#dom-performanceentry-duration) to 0.

 4. Set `attribution`'s [`containerType`](#dom-taskattributiontiming-containertype) attribute to `"window"`.

 5. Set `attribution`'s [`containerName`](#dom-taskattributiontiming-containername) and [`containerSrc`](#dom-taskattributiontiming-containersrc) attributes to the empty string.

 6. If `culpritSettings` is not `null`:

 1. Let `culpritBC` be
 `culpritSettings`'s [global
 object](https://html.spec.whatwg.org/multipage/webappapis.html#concept-settings-object-global)'s [browsing
 context](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window-bc).

 2. Assert: `culpritBC` is not `null`.

 3. Let `container` be `culpritBC`'s
 [browsing context
 container](#browsing-context-container).

 4. Assert: `container` is not `null`.

 5. Set `attribution`'s [`containerId`](#dom-taskattributiontiming-containerid) attribute to the value of
 `container`'s
 [ID](https://dom.spec.whatwg.org/#concept-id), or the empty string if the ID is
 unset.

 6. If `container` is an
 [`iframe`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#the-iframe-element) element:

 1. Set `attribution`'s [`containerType`](#dom-taskattributiontiming-containertype) attribute to \"`iframe`\".

 2. Set `attribution`'s [`containerName`](#dom-taskattributiontiming-containername) attribute to the value of
 `container`'s
 [`name`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#attr-iframe-name) content attribute, or the
 empty string if the attribute is absent.

 3. Set `attribution`'s [`containerSrc`](#dom-taskattributiontiming-containersrc) attribute to the value of
 `container`'s
 [`src`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#attr-iframe-src) content attribute, or the
 empty string if the attribute is absent.

 [NOTE:] it is intentional that we record the
 frame's
 [`src`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#attr-iframe-src) attribute here, and not its
 current URL, as this is meant primarily to help identify
 frames, and allowing discovery of the current URL of a
 cross-origin iframe is a security problem.

 7. If `container` is a
 [`frame`](https://html.spec.whatwg.org/multipage/obsolete.html#frame) element:

 1. Set `attribution`'s [`containerType`](#dom-taskattributiontiming-containertype) attribute to \"`frame`\".

 2. Set `attribution`'s [`containerName`](#dom-taskattributiontiming-containername) attribute to the value of
 `container`'s `name` content attribute, or
 the empty string if the attribute is absent.

 3. Set `attribution`'s [`containerSrc`](#dom-taskattributiontiming-containersrc) attribute to the value of
 `container`'s `src` content attribute, or
 the empty string if the attribute is absent.

 8. If `container` is an
 [`object`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#the-object-element) element:

 1. Set `attribution`'s [`containerType`](#dom-taskattributiontiming-containertype) attribute to \"`object`\".

 2. Set `attribution`'s [`containerName`](#dom-taskattributiontiming-containername) attribute to the value of
 `container`'s
 [name](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#attr-object-name)
 content attribute, or the empty string if the
 attribute is absent.

 3. Set `attribution`'s [`containerSrc`](#dom-taskattributiontiming-containersrc) attribute to the value of
 `container`'s
 [`data`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#attr-object-data) content attribute, or the
 empty string if the attribute is absent.

 9. If `container` is an
 [`embed`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#the-embed-element) element:

 1. Set `attribution`'s [`containerType`](#dom-taskattributiontiming-containertype) attribute to \"`embed`\".

 2. Set `attribution`'s [`containerName`](#dom-taskattributiontiming-containername) attribute to the empty string.

 3. Set `attribution`'s [`containerSrc`](#dom-taskattributiontiming-containersrc) attribute to the value of
 `container`'s
 [`src`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#attr-embed-src) content attribute, or the
 empty string if the attribute is absent.

 5. Create a new [`PerformanceLongTaskTiming`](#performancelongtasktiming) object `newEntry` with
 `destinationRealm` and set its attributes as follows:

 1. Set `newEntry`'s [`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name) attribute to `name`.

 2. Set `newEntry`'s [`entryType`](https://w3c.github.io/performance-timeline/#dom-performanceentry-entrytype) attribute to \"`longtask`\".

 3. Set `newEntry`'s [`startTime`](https://w3c.github.io/performance-timeline/#dom-performanceentry-starttime) attribute to the result of
 [coarsening](https://w3c.github.io/hr-time/#dfn-coarsen-time) `start time` given
 `crossOriginIsolatedCapability`.

 4. Let `dur` be the result of
 [coarsening](https://w3c.github.io/hr-time/#dfn-coarsen-time) `end time` given
 `crossOriginIsolatedCapability`, minus
 `newEntry`'s [`startTime`](https://w3c.github.io/performance-timeline/#dom-performanceentry-starttime).

 5. Set `newEntry`'s [`duration`](https://w3c.github.io/performance-timeline/#dom-performanceentry-duration) attribute to the integer part of
 `dur`.

 6. If `attribution` is not `null`, set `newEntry`'s
 [`attribution`](#dom-performancelongtasktiming-attribution) attribute to a new frozen array containing
 the single value `attribution`.

 [NOTE:] future iterations of this API will add more
 values to the [`attribution`](#dom-performancelongtasktiming-attribution) attribute, but for now it only contains a
 single value.

 6. [Queue the
 PerformanceEntry](https://w3c.github.io/performance-timeline/#dfn-queue-a-performanceentry) `newEntry`.

## 5. Security & privacy considerations

Long Tasks API adheres to the same-origin policy by including
origin-safe attribution information about the source of the long task.
There is a 50ms threshold for long tasks. Durations are only provided in
1 ms granularity. Together this provides adequate protection against
cross-origin leaks.

The Long Tasks API provides timing information about the duration and
type of tasks executed by the user, as well as attribution such as the
browsing context causing the function calls. This could enable an
attacker to perform side-channel timing attacks to guess the user's
action, or identify the user. For example, a pattern of long script
followed by a long render could be put together to guess user's
interaction with a social widget. Detailed function call attribution
would be used to determine the user's action.

While the API doesn't introduce any new privacy attacks, it could make
existing privacy attacks faster. Mitigations for this are possible and
can be implemented as needed:

- Further clamp or add random jitter to the long task duration provided
 by the API to make attacks harder to exploit.

- Limit the number of origins for which longtasks are exposed by the
 API, and obfuscate the attribution of any tasks afterwards. For
 instance, a page with 5 iframes could receive only attribution for
 tasks from 3 of those iframes, and would receive no attribution
 ([`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name) set to `unknown`\") for tasks from the other 2.

- Allow dropping the culprit/attribution information after a certain
 threshold. For instance, after 10 longtasks all entries would receive
 no attribution and their [`name`](https://w3c.github.io/performance-timeline/#dom-performanceentry-name) would be \"`unknown`\".

- Add a built-in delay to the timing information exposed to make attacks
 dependent on longtask volume harder to execute.

### 5.1. What is Exposed to Observers?

All observers within the top level page (i.e. all iframes in the page
and the main frame) will receive notifications about presence of long
tasks. We expose the start time of the task, its duration (with 1 ms
granularity), and a pointer to the culprit frame. This information can
already be observed today, and with higher resolution, using setTimeout.
An attacker can do this by clearing everything else on the page and
adding the vulnerable cross-origin resource to ensure that delays from
the setTimeout are caused by that resource. Observers in other different
pages (tabs or windows) should not receive notifications, regardless of
the architecture of the user agent.

Cross origin rules for what is exposed:

- Cross-origin observers may see the direction of the culprit e.g if the
 culprit is a deeply nested iframe, then the host page can see the
 first cross-origin between itself and the culprit.

- Conversely, if the culprit is the top level page, then a deeply
 embedded iframe can see that a longtask occurrred in its cross-origin
 ancestor but does not receive any information about it.

### 5.2. Attack Scenarios Considered

The following are the timing attacks considered:

1. **Traditional timing attacks**: using external resource load time to
 reveal the size of private data. For instance the number of hidden
 pictures in a gallery, whether username is valid, etc. See an
 [example](http://crypto.stanford.edu/~dabo/papers/webtiming.pdf).

2. **Side-channel timing attacks**: using time for video parsing,
 script parsing, App Cache reads or Cache API (service workers) usage
 to uniquely identify a user, or to create a profile of the user's
 age, gender, location, and interests etc. For
 [instance](https://tom.vg/papers/timing-attacks_ccs2015.pdf), status
 updates from a social network can be limited to certain demographic
 (eg. females of age 20-30) the file size of the permalink page can
 be used to determine whether the user is in the target demographic.

These scenarios are addressed by the 50ms threshold AND respecting
cross-origin boundary i.e. not showing task type or additional
attribution to untrusted cross origin observers.
