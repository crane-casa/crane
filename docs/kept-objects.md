# Objects that stay for an event that may still come

A page often keeps an object nowhere but in its own listener:

```js
indexedDB.open('d', 1).onsuccess = e => { e.target.result.onversionchange = () => location.reload(); };
```

Nothing that script holds leads to the connection, and the collector may take it. The standards say for each kind of object when it must not: while an event may still come that a listener of it would hear. A kind that is forgotten loses its event without a word, and only on a page that has worked long enough for the collector to run in between: a port lost 2,988 of 3,000 messages so, in every release up to 0.1.0 (#1544), and an open database never heard `versionchange` (#1547).

**How it is held.** `engine.keepPlatformObjectAliveChecked` and `releasePlatformObject`, a counted keep of the object's wrapper: as strong as a handle while its realm is attached, and an edge from the realm's own global once it is detached, so that a page that is gone keeps nothing. `dom.same_object.Pin` is the same with an owner. A keep has an end that always comes: the last event, `close()`, the end of its document. Never let go of it in the middle of a dispatch; the listeners after the one that runs need it.

**What a new kind needs:** a row here, the keep, and a line in `tests/html/bst598_forgotten_objects_test.zig`, which makes one of each kind that needs no server, lets go of it, collects, and waits for its event. That test passes in Chrome 160 and Firefox 162 as it stands.

| Kind | The rule | Where it is held | A test that collects between |
|---|---|---|---|
| XMLHttpRequest | XHR 3.2: while `send()` is under way and it listens for one of its events. Held for the whole fetch, whatever listens | `XMLHttpRequest.zig` `keep_alive` | `html/bst598_forgotten_objects_test.zig`; wpt `crane/r2-frame-churn-activity-dropped.sub.html` |
| AbortSignal of others | DOM 3.2.1: not aborted, with source signals, and an `abort` listener or abort algorithms. One of `AbortSignal.timeout()` is held by its timer | `AbortSignal.zig` `listenersChanged` | `html/str652_composite_signal_page_test.zig`, `html/bst598_forgotten_objects_test.zig` |
| TaskSignal of another | Scheduling APIs 3.3.1: with a source signal and a `prioritychange` listener or algorithms | `TaskSignal.zig` `listenersChanged` | `html/bst598_forgotten_objects_test.zig` |
| WebSocket | WebSockets 7: connecting, open or closing, with a listener for what may still come, or with data queued. Held until it is closed, whatever listens (Blink's way) | `WebSocket.zig` `kept_alive` | `html/bst598_forgotten_objects_test.zig` |
| EventSource | HTML 9.2.9: connecting or open with a listener, and while a task of it is queued | `EventSource.zig` `syncPendingActivity` | wpt `crane/es-lifetime.html`, `crane/es-queued-message.html` |
| MessagePort | HTML 9.4.6: entangled, or its queue is enabled and not empty | `MessagePort.zig` `syncPendingActivity` | `html/bst598_forgotten_ports_test.zig` |
| BroadcastChannel | HTML 9.5: not closed, with a listener for `message` or `messageerror`. Held until it is closed, whatever listens | `BroadcastChannel.zig` `kept` | `html/bst598_forgotten_objects_test.zig`, `html/coi2_keep_release_test.zig` |
| Worker, and its two ports | HTML 10.2.1.2 and 10.2.6.3: the ports never go before the Worker and the scope. The Worker stays until its worker has ended and its last message is delivered | `Worker.zig` `releaseWhenIdle` | wpt `crane/eb-worker-pending-activity.html`; `html/bst598_forgotten_objects_test.zig` |
| SharedWorker | its port's rule | `SharedWorker.zig` | `html/bst598_forgotten_objects_test.zig` |
| ServiceWorker, ServiceWorkerRegistration | Service Workers 2.1 and 2.3: one object for each in an environment. Held while the environment lives | `src/service_worker/realm.zig` `keep` | none of its own |
| IDBDatabase | IndexedDB 4.4: not closed, with a listener for `abort`, `error` or `versionchange`. Also for `close`, as in Blink | `IDBDatabase.zig` `syncKept` | `html/bst598_forgotten_connection_test.zig` |
| IDBRequest, IDBTransaction | no sentence; the events of what is under way | the tasks of `IDBFactory.zig` and `IDBTransaction.zig` | `html/bst598_forgotten_objects_test.zig` |
| `img`, SVG `image` | HTML 4.8.4.3.5: the node document holds an element whose image is updated, connected or not | `HTMLImageElement.zig`, `SVGImageElement.zig` | wpt `crane/wr-pending-activity-keeps-tree.html`; `html/bst598_forgotten_objects_test.zig` |
| `audio`, `video` | HTML 4.8.11: not before it can play no more sound | `src/html/media/runtime.zig` `Activity.sync` | none of its own |
| FileReader | no sentence; a read under way | `FileReader.zig` `keep` | `html/blobsrc2_file_reader_free_test.zig`, `html/bst598_forgotten_objects_test.zig` |
| a body that is read | Fetch 5.7: only where nobody could tell | `fetch_body.zig` `keep` | `html/bst598_forgotten_objects_test.zig` |
| PermissionStatus | Permissions 6.3.5: with a `change` listener | `PermissionStatus.zig` `listenersChanged` | `html/ls1_permission_status_keep_test.zig`; wpt `permissions/permissions-cg.https.html` |
| Notification | Notifications 3.1: while it is shown, with a listener for `click`, `show`, `close` or `error`. Crane shows none yet: held for its `error` | `Notification.zig` `kept_alive` | wpt `notifications/worker-gc.https.window.js` |
| MediaQueryList | no sentence; a `change` listener, as in the three engines | `MediaQueryList.zig` `listenersChanged` | `html/sel667_kept_media_lists_test.zig` |
| IntersectionObserver | Intersection Observer 3.3: while it observes a target | `IntersectionObserver.zig` | wpt `crane/proto-intersection-observer-lifetime.html` |
| ResizeObserver | Resize Observer 3.5: while it observes a target | `ResizeObserver.zig` | `html/bst598_forgotten_objects_test.zig` |
| MutationObserver | DOM 4.3: the nodes' lists of registered observers | `src/dom/mutation_observer_algorithms.zig` | wpt `crane/mutation-observer-lifetime.html` |
| PerformanceObserver | Performance Timeline: the global's list of registered observers | `src/dom/performance_timeline.zig` | `html/bst598_forgotten_objects_test.zig` |
| ReportingObserver | Reporting: the global's list of registered observers | `src/dom/reporting.zig` | wpt `crane/csp3-observer-queue-gc.html` |
| Animation | no sentence; one that is to finish, or whose event is on its way | `src/dom/animations/model.zig` | wpt `crane/webanim-animation-playback.html`; `html/bst598_forgotten_objects_test.zig` |
| FontFace, FontFaceSet | no sentence; a load under way | `src/dom/style/font_loading.zig` | wpt `crane/fm1-fontfaceset-load-lifetime.html` |
| ViewTransition | no sentence; until it has finished | `src/dom/view_transitions.zig` | `html/ka1_detached_keeps_test.zig` |
| LockManager | no sentence; a request under way | `LockManager.zig` | `html/bst598_forgotten_objects_test.zig` |
| RTCPeerConnection | WebRTC, "Garbage collection": until it is closed | `RTCPeerConnection.zig` | wpt `crane/tmpl1-rtc-peer-connection-kept-while-open.html` |

**Rules that wait for their objects.** Nothing in Crane can make these yet; whoever brings them brings the keep: an RTCDataChannel (WebRTC), a MediaStreamTrack that has not ended (Media Capture and Streams), a WakeLockSentinel (Screen Wake Lock) - each standard has a section "Garbage collection" - and a notification that is shown.
