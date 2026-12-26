
## 1. Why?

The description of events in the current UIEvents spec is woefully
underspecified. This has led to different User Agents (UAs) implementing
the same feature with different behaviors.

The intent with this document is to:

- Describe the current behaviors that are shared by existing UAs

- Identify behaviors where they differ

- Initiate discussions to resolve the differences

Part of this process will necessarily require that we describe processes
that rightfully belong in other specifications (e.g., Pointer Events or
Input Events). The intent is to eventually move those portions into
their appropriate home, but they are kept here while drafting this
document to make it easier to discuss.

## 2. Native OS Requirements

The following is the set of assumptions that this specification makes
about the underlying native operating system. It is expected that the
native OS will provide these basic services for the UA.

In the event that the native OS does not provide these services, then
the UA will need to implement them.

### 2.1. MouseEvent Requirements

The native OS platform will provide:

- An event when the mouse is moved

- An event when a mouse button is pressed

- An event when a mouse button is released

- A way to identify when a mouse button press should be interpreted as a
 \"click\"

 - For example, as a flag or as a separate event

 - If a separate \"click\" event is fired, then the native OS will fire
 it immediately after the corresponding \"mouse up\" event, with no
 intervening mouse-related events

- A way to identify when a mouse click is a \"double click\"

For these events, the OS will be able to provide the following info:

- The x,y mouse coordinates relative to the native OS desktop

- The x,y mouse coordinates relative to the UA's window viewport

- Which keyboard modifiers are currently being held

### 2.2. PointerEvent Requirements

TODO: Specify native requirements here.

### 2.3. KeyboardEvent Requirements

The native OS platform will provide:

- An event when a key is pressed

 On Windows: WM_KEYDOWN, WM_SYSKEYDOWN

 On macOS: NSKeyDown, NSFlagsChanged (for modifiers
 without other keys)

- An event when a key is released

 On Windows: WM_KEYUP, WM_SYSKEYUP

 On macOS: NSKeyUp, NSFlagsChanged (for modifiers
 without other keys)

- An event when a character should be generated as a result of a
 keypress

 - This may be a separate event, or it may be combined with the keydown
 event

 - If a separate event, then there are no intervening key events
 between keydown and char

 On Windows: WM_CHAR, WM_SYSCHAR

 On macOS: Combined with keydown

- An event when text should be inserted

 - These are commonly used for alternate input devices like chordal
 keyboards or speech input

 - This may be the same event as for when a key is pressed

 On Windows: WM_CHAR (without associated
 keydown/keyup) Note: On macOS: NSTextInputClient with insertText

- A way to identify key events that are \"repeat\"s from the key being
 held down

 - The platform will maintain a key repeat threshold

- A way to identify the modifier keys that are held in combination with
 a key press

 - Either via flags in the messages, or via a separate call

 On Windows: included with WM\_ messages

 On macOS: included with NSKey messages and
 NSFlagChanged

 On Linux (GTK): not provided with messages. need to
 request separately

### 2.4. IME Requirements

IMEs differ wildly on different
platforms, and often have different capabilities (such as whether or not
they can be \"canceled\") even on the same platform. What is the common
set of requirements that we can rely on?

For example, on Windows, Win+\'.\' opens
an emoji window that will generate composition events. But there is not
indication from the OS that composition is about to take place. A
similar problem exists with \"shape writing\" using the virtual
keyboard.

### 2.5. Native Entry Points

#### 2.5.1. Mouse

- [handle native mouse
 down](#handle-native-mouse-down)

- [handle native mouse
 up](#handle-native-mouse-up)

- [handle native mouse
 click](#handle-native-mouse-click)

- [handle native mouse double
 click](#handle-native-mouse-double-click)

- [handle native mouse
 move](#handle-native-mouse-move)

#### 2.5.2. Touch

TODO: Include native touch events and resolve with native mouse events.
How do these two event types interact on the common platforms? When are
mouse events generated from touch events?

#### 2.5.3. Keyboard

- [handle native key
 down](#handle-native-key-down)

- [handle native key
 press](#handle-native-key-press)

- [handle native key
 up](#handle-native-key-up)

#### 2.5.4. Clipboard

- [handle native cut](#handle-native-cut)

- [handle native copy](#handle-native-copy)

- [handle native
 paste](#handle-native-paste)

## 3. Event

Move to/merge with
[\[DOM\]](#biblio-dom "DOM Standard") spec
[`Event`](https://dom.spec.whatwg.org/#event) interface.

### 3.1. Event Interface

A [`Event`](https://dom.spec.whatwg.org/#event) has the following additional internal state:

[due to user interaction flag]

This is a proposal. See
[uievents/270](https://github.com/w3c/uievents/issues/270)

### [3.2. ][[initialize an Event]](#initialize%20an%20event)

Input

: `event`, the
 [`Event`](https://dom.spec.whatwg.org/#event) to initialize

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

For reference, see [initialize an
event](https://dom.spec.whatwg.org/#concept-event-initialize), [list of
event
flags](https://dom.spec.whatwg.org/#stop-propagation-flag).

1. Initialize the following public attributes

 1. Set
 `event`.[`type`](https://dom.spec.whatwg.org/#dom-event-type) = `eventType`

 2. Set
 `event`.[`target`](https://dom.spec.whatwg.org/#dom-event-target) = `eventTarget`

 3. Set
 `event`.[`currentTarget`](https://dom.spec.whatwg.org/#dom-event-currenttarget) = null (This will be set appropriately during
 dispatch)

 4. Set
 `event`.[`eventPhase`](https://dom.spec.whatwg.org/#dom-event-eventphase) =
 [`NONE`](https://dom.spec.whatwg.org/#dom-event-none) (This will be set appropriately during
 dispatch)

 5. Set
 `event`.[`bubbles`](https://dom.spec.whatwg.org/#dom-event-bubbles) = true

 6. Set
 `event`.[`cancelable`](https://dom.spec.whatwg.org/#dom-event-cancelable) = true

 7. Set
 `event`.[`defaultPrevented`](https://dom.spec.whatwg.org/#dom-event-defaultprevented) = false

 8. Set
 `event`.[`composed`](https://dom.spec.whatwg.org/#dom-event-composed) = false // See COMPAT note for mouseenter and
 mouseleave

 9. Set
 `event`.[`isTrusted`](https://dom.spec.whatwg.org/#dom-event-istrusted) = false

 10. Set
 `event`.[`timeStamp`](https://dom.spec.whatwg.org/#dom-event-timestamp) = Number of milliseconds relative to the time
 origin

2. Initialize the following historical attributes

 1. Set `event`.srcElement = `eventTarget`

 2. Set `event`.cancelBubble = alias for stopPropagation

 3. Set `event`.returnValue = alias for !canceled_flag

3. Initialize the following internal state

 1. Unset `event`'s [stop propagation
 flag](https://dom.spec.whatwg.org/#stop-propagation-flag)

 2. Unset `event`'s [stop immediate propagation
 flag](https://dom.spec.whatwg.org/#stop-immediate-propagation-flag)

 3. Unset `event`'s [canceled
 flag](https://dom.spec.whatwg.org/#canceled-flag)

 4. Unset `event`'s [in passive listener
 flag](https://dom.spec.whatwg.org/#in-passive-listener-flag)

 5. Unset `event`'s [composed
 flag](https://dom.spec.whatwg.org/#composed-flag)

 6. Unset `event`'s [initialized
 flag](https://dom.spec.whatwg.org/#initialized-flag)

 7. Unset `event`'s [dispatch
 flag](https://dom.spec.whatwg.org/#dispatch-flag)

4. Initialize the following proposed internal state

 1. Unset `event`'s [due to user interaction
 flag](#uievent-due-to-user-interaction-flag)

## 4. UI Event

### 4.1. UIEvent Interface

A
[`UIEvent`](https://w3c.github.io/uievents/#uievent) has the following:

[`view`]

[`detail`]

Along with the following historical attribute:

[`which`]

Add definition for UIEventInit

### [4.2. ][[initialize a UIEvent]](#initialize%20a%20uievent)

Input

: `event`, the
 [`UIEvent`](https://w3c.github.io/uievents/#uievent) to initialize

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. [Initialize an
 Event](#initialize-an-event) with `event`, `eventType` and
 `eventTarget`

2. Initialize the following public attributes

 1. Set
 `event`.[`view`](#dom-uievent-view) = the `eventTarget`'s [node
 document](https://dom.spec.whatwg.org/#concept-node-document)'s
 [`Window`](https://html.spec.whatwg.org/multipage/nav-history-apis.html#window) object

 2. Set
 `event`.[`detail`](#dom-uievent-detail) = 0

3. Initialize the following historical attributes

 1. Set
 `event`.[`which`](#dom-keyboardevent-which) = 0 (used by both
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent) and
 [`KeyboardEvent`](https://w3c.github.io/uievents/#keyboardevent))

4. If this event is the result of user interaction, then

 1. Set `event`'s [due to user interaction
 flag](#uievent-due-to-user-interaction-flag)

 See
 [uievents/270](https://github.com/w3c/uievents/issues/270)

 2. Set
 `event`.[`isTrusted`](https://dom.spec.whatwg.org/#dom-event-istrusted) = false

Event firing for load, unload, abort,
error, select. Should those be covered here or are they handled
elsewhere already?

## 5. Focus Event

TODO

## 6. Mouse Event

### 6.1. MouseEvent Interface

A
[`MouseEvent`](https://w3c.github.io/uievents/#mouseevent) has the following:

[`screenX`]

[`screenY`]

[`clientX`]

[`clientY`]

[`ctrlKey`]

[`shiftKey`]

[`altKey`]

[`metaKey`]

[`button`]

[`buttons`]

[`relatedTarget`]

getModifierState(keyArg)

### 6.2. Global State for MouseEvent

#### 6.2.1. User Agent-Level State

The UA must maintain the following values that are shared for the entire
User Agent.

A [mouse button bitmask] that tracks the current state of the mouse
buttons.

#### 6.2.2. Window-Level State

The UA must maintain the following values that are shared for the
Window.

A [last mouse element] value (initially undefined) that keeps track
of the last
[`Element`](https://dom.spec.whatwg.org/#element) that we sent a MouseEvent to.

A [last mouse DOM path] value (initially empty) that contains a
snapshot of the ancestors
[`Element`](https://dom.spec.whatwg.org/#element)s of the [last mouse
element](#last-mouse-element) when the most recent mouse event was sent.

### [6.3. ][[initialize a MouseEvent]](#initialize%20a%20mouseevent)

Input

: `event`, the
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent) to initialize

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. [Initialize a
 UIEvent](#initialize-a-uievent) with `event`, `eventType` and
 `eventTarget`

2. Initialize the following public attributes

 1. Set
 `event`.[`screenX`](#dom-mouseevent-screenx) = the x-coordinate of the position where the
 event occurred relative to the origin of the desktop

 2. Set
 `event`.[`screenY`](#dom-mouseevent-screeny) = the y-coordinate of the position where the
 event occurred relative to the origin of the desktop

 3. Set
 `event`.[`clientX`](#dom-mouseevent-clientx) = the x-coordinate of the position where the
 event occurred relative to the origin of the viewport

 4. Set
 `event`.[`clientY`](#dom-mouseevent-clienty) = the y-coordinate of the position where the
 event occurred relative to the origin of the
 [viewport](https://www.w3.org/TR/CSS2/visuren.html#viewport)

 5. [Set event
 modifiers](#set-event-modifiers) with `event`

 6. Set
 `event`.[`button`](#dom-mouseevent-button) = 0

 7. Set
 `event`.[`buttons`](#dom-mouseevent-buttons) = [mouse button
 bitmask](#mouse-button-bitmask)

3. [Initialize PointerLock attributes for
 MouseEvent](#initialize-pointerlock-attributes-for-mouseevent) with `event`

4. [Initialize CSSOM attributes for
 MouseEvent](#initialize-cssom-attributes-for-mouseevent) with `event`

### [6.4. ][[create a MouseEvent]](#create%20a%20mouseevent)

Input

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. Let `event` = the result of [creating a new
 event](https://dom.spec.whatwg.org/#concept-event-create) using
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)

2. [Initialize a
 MouseEvent](#initialize-a-mouseevent) with `event`, `eventType` and
 `eventTarget`

3. Return `event`

### [6.5. ][[calculate MouseEvent button attribute]](#calculate%20mouseevent%20button%20attribute)

Input

: `mbutton`, an ID that identifies a mouse button

Output

: A button ID suitable for storing in the
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)\'s
 [`button`](#dom-mouseevent-button) attribute

1. If `mbutton` is the primary mouse button, then return 0

2. If `mbutton` is the auxiliary (middle) mouse button, then
 return 1

3. If `mbutton` is the secondary mouse button, then return 2

4. If `mbutton` is the X1 (back) button, then return 3

5. If `mbutton` is the X2 (forward) button, then return 4

### [6.6. ][[set MouseEvent attributes from native]](#set%20mouseevent%20attributes%20from%20native)

Input

: `event`, the
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent) to initialize

: `native`, the native mouse event

Output

: None

(#issue-b7b1e314①) TODO

1. If
 `event`.[`type`](https://dom.spec.whatwg.org/#dom-event-type) is one of \[ mousedown, mouseup \], then

 1. Let `mbutton` be an ID from `native` that
 identifies which mouse button was pressed

 2. Set
 `event`.[`button`](#dom-mouseevent-button) = [calculate MouseEvent button
 attribute](#calculate-mouseevent-button-attribute) with `mbutton`

### [6.7. ][[handle native mouse down]](#handle%20native%20mouse%20down)

Input

: `native`, the native mousedown

Output

: None

1. Let `mbutton` be an ID from `native` that
 identifies which mouse button was pressed

2. Update the [mouse button
 bitmask](#mouse-button-bitmask) as follows:

 1. If `mbutton` is the primary mouse button, then set
 the 0x01 bit

 2. If `mbutton` is the secondary mouse button, then set
 the 0x02 bit

 3. If `mbutton` is the auxiliary (middle) mouse button,
 then set the 0x04 bit

 (#issue-e1271e39) Other buttons can be added starting
 with 0x08

3. Let `target` = [hit test](#hit-test) with viewport-relative coordinates from
 `native`

4. Let `event` = [create a
 MouseEvent](#create-a-mouseevent) with \"mousedown\", `target`

5. [Set MouseEvent attributes from
 native](#set-mouseevent-attributes-from-native) with `native`

6. [Maybe send pointerdown
 event](#maybe-send-pointerdown-event) with `event`

7. Let `result` =
 [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `event` at `target`

8. If `result` is true and `target` is a
 [focusable
 area](https://html.spec.whatwg.org/#focusable-area) that is [click
 focusable](https://html.spec.whatwg.org/#click-focusable), then

 1. Run the [focusing
 steps](https://html.spec.whatwg.org/#focusing-steps) at `target`

9. if `mbutton` is the secondary mouse button, then

 1. [Maybe show context
 menu](#maybe-show-context-menu) with `native`, `target`

### [6.8. ][[handle native mouse up]](#handle%20native%20mouse%20up)

Input

: `native`, the native mouseup

Output

: None

 Other mouse events can occur between the mousedown and
mouseup.

1. Let `mbutton` be an ID from `native` that
 identifies which mouse button was pressed

2. Update the [mouse button
 bitmask](#mouse-button-bitmask) as follows:

 1. If `mbutton` is the primary mouse button, then clear
 the 0x01 bit

 2. If `mbutton` is the secondary mouse button, then
 clear the 0x02 bit

 3. If `mbutton` is the auxiliary (middle) mouse button,
 then clear the 0x04 bit

3. Let `target` = [hit test](#hit-test) with viewport-relative coordinates from
 `native`

4. Let `event` = [create a
 MouseEvent](#create-a-mouseevent) with \"mouseup\", `target`

5. [Set MouseEvent attributes from
 native](#set-mouseevent-attributes-from-native) with `native`

6. [Maybe send pointerup
 event](#maybe-send-pointerup-event) with `event`

7. [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `event` at `target`

### [6.9. ][[handle native mouse click]](#handle%20native%20mouse%20click)

Input

: `native`, the native mouse click

Output

: None

 The platform should call this immediately after [handle
native mouse
up](#handle-native-mouse-up) for mouseups that generate clicks.

1. Let `target` = [hit test](#hit-test) with viewport-relative coordinates from
 `native`

2. [Send click event](#send-click-event) with `native` and `target`.

### [6.10. ][[send click event]](#send%20click%20event)

Input

: `native`, the native mousedown

: `target`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. Let `mbutton` = 1 (primary mouse button by default)

2. If `native` is valid, then

 1. Let `mbutton` be an ID from `native` that
 identifies which mouse button was pressed

3. Let `eventType` = \"auxclick\"

4. If `mbutton` is the primary mouse button, then

 1. Set `eventType` = \"click\"

5. Let `event` = [create a
 PointerEvent](#create-a-pointerevent) with `eventType` and `target`

6. If `native` is valid, then

 1. [Set MouseEvent attributes from
 native](#set-mouseevent-attributes-from-native) with `event`, `native`

 2. If
 `event`.[`screenX`](#dom-mouseevent-screenx) is not an integer value, then round it.

 3. If
 `event`.[`screenY`](#dom-mouseevent-screeny) is not an integer value, then round it.

7. [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `event` at `target`

 See
[pointerevents/100](https://github.com/w3c/pointerevents/issues/100) for
info about browsers using PointerEvents and rounded coordinates.

 Any \"default action\" is handled during dispatch by
triggering the [activation
behavior](https://dom.spec.whatwg.org/#eventtarget-activation-behavior)
algorithm for the target. So there is no need for handle that here.
However, need to verify that the existing spec handles
disabled/css-pointer-events/inert/\...

 To handle \`HTMLelement.click()\`, call this algorithm
with `native` = null and `target` =
\`HTMLelement\`.

 To handle keyboard-initiated clicks, call this
algorithm with `native` = null and `target` =
currently focused element.

### [6.11. ][[handle native mouse double click]](#handle%20native%20mouse%20double%20click)

Input

: `native`, the native mouse double click

Output

: None

 This should be called immediately after handle native
mouse click for mouse clicks that generate double clicks.

1. Let `mbutton` be an ID from `native` that
 identifies which mouse button was pressed

2. If `mbutton` is not the primary mouse button, then return

3. Let `target` = [hit test](#hit-test) with viewport-relative coordinates from
 `native`

4. Let `event` = [create a
 PointerEvent](#create-a-pointerevent) with \"dblclick\" and `target`

5. [Set MouseEvent attributes from
 native](#set-mouseevent-attributes-from-native) with `event`, `native`

6. If
 `event`.[`screenX`](#dom-mouseevent-screenx) is not an integer value, then round it.

7. If
 `event`.[`screenY`](#dom-mouseevent-screeny) is not an integer value, then round it.

8. [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `event` at `target`

### [6.12. ][[handle native mouse move]](#handle%20native%20mouse%20move)

Input

: `native`, the native mouse move

Output

: None

This algorithm makes assumptions about
the dispatch of PointerEvents because they are not currently specified
explicitly. Once
[pointerevents/285](https://github.com/w3c/pointerevents/issues/285) is
resolved this may need to be updated.

1. Let `target` = [hit test](#hit-test) with viewport-relative coordinates from
 `native`

2. Let `targetDomPath` = [calculate DOM
 path](#calculate-dom-path)

3. Generate events for leaving the current element:

 1. If [last mouse
 element](#last-mouse-element) is defined and not equal to
 `target`, then

 1. Let `mouseout` = [create a
 MouseEvent](#create-a-mouseevent) with \"mouseout\" and [last mouse
 element](#last-mouse-element)

 (#issue-6c6e5fe0) TODO: Set `mouseout`
 attributes from `native`. +CSSOM attributes

 1. [Maybe send pointerout
 event](#maybe-send-pointerout-event) with `mouseout`

 2. [Dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `mouseout` at
 `target`

 (#issue-f864a356) Verify behavior when
 canceled (appears to have no effect).

 3. Let `leaveElements` be a copy of [last mouse DOM
 path](#last-mouse-dom-path) with all elements common to
 `targetDomPath` removed.

 4. For each `element` in `leaveElements`,
 do

 (#issue-c3b2625c) Handle case where
 `element` has been deleted. Also case where it
 has been moved: Should the DOM mutation have triggered a
 mouseleave event? Should we sent it now? Should it be
 dropped? Need to verify what current browsers do.

 1. Let `mouseleave` = [create a
 MouseEvent](#create-a-mouseevent) with \"mouseleave\" and
 `element`

 2. Set
 `mouseleave`.[`bubbles`](https://dom.spec.whatwg.org/#dom-event-bubbles) = false

 3. Set
 `mouseleave`.[`cancelable`](https://dom.spec.whatwg.org/#dom-event-cancelable) = false

 4. Set
 `mouseleave`.[`composed`](https://dom.spec.whatwg.org/#dom-event-composed) = false

 (#issue-ab0000b0) Compat: Value of
 event.composed. Spec says false. Chrome/Linux = true
 Firefox/Linux = false

 5. [Maybe send pointerleave
 event](#maybe-send-pointerleave-event) with `mouseleave`

 6. Let `result` =
 [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `mouseleave` at
 `element`

4. Generate events for entering the new element:

 1. If `target` is not [last mouse
 element](#last-mouse-element), then

 1. Let `mouseover` = [create a
 MouseEvent](#create-a-mouseevent) with \"mouseover\" and `target`

 (#issue-6c6e5fe0①) TODO: Set `mouseout`
 attributes from `native`. +CSSOM attributes

 1. [Maybe send pointerover
 event](#maybe-send-pointerover-event) with `mouseover`

 2. [Dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `mouseout` at
 `target`

 (#issue-f864a356①) Verify behavior when
 canceled (appears to have no effect).

 3. Let `enterElements` be a copy of
 `targetDomPath` with all elements common to [last
 mouse DOM
 path](#last-mouse-dom-path) removed.

 4. For each `element` in `enterElements`,
 do

 (#issue-9fc42a9a) Handle case where
 `element` has been deleted or moved.

 1. Let `mouseenter` = [create a
 MouseEvent](#create-a-mouseevent) with \"mouseenter\" and
 `element`

 2. Set
 `mouseenter`.[`bubbles`](https://dom.spec.whatwg.org/#dom-event-bubbles) = false

 3. Set
 `mouseenter`.[`cancelable`](https://dom.spec.whatwg.org/#dom-event-cancelable) = false

 4. Set
 `mouseenter`.[`composed`](https://dom.spec.whatwg.org/#dom-event-composed) = false

 (#issue-ab0000b0①) Compat: Value of
 event.composed. Spec says false. Chrome/Linux = true
 Firefox/Linux = false

 5. [Maybe send pointerenter
 event](#maybe-send-pointerenter-event) with `mouseenter`

 (#issue-9a3a918a) Compat for shadow DOM
 elements Chrome/Linux fires this event at the element and
 the shadow root

 1. Let `result` =
 [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `mouseenter` at
 `element`

 5. Set [last mouse
 element](#last-mouse-element) to `target`

 6. Set [last mouse DOM
 path](#last-mouse-dom-path) to `targetDomPath`

5. Let `mousemove` = [create a
 MouseEvent](#create-a-mouseevent) with \"mousemove\" and `element`

6. [Set PointerLock attributes for
 mousemove](#set-pointerlock-attributes-for-mousemove)

7. [Maybe send pointermove
 event](#maybe-send-pointermove-event) with `mousemove`

8. [Dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `mousemove` at `element`

### [6.13. ][[maybe show context menu]](#maybe%20show%20context%20menu)

Input

: `native`, the native mousedown or pointer event

: `target`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

 1. Let `menuevent` = [create a
 PointerEvent](#create-a-pointerevent) with \"contextmenu\", `target`

 2. If `native` is valid, then

 1. [Set MouseEvent attributes from
 native](#set-mouseevent-attributes-from-native) with `native`

 3. Let `result` =
 [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `menuevent` at `target`

 4. If `result` is true, then show the UA context menu

 To handle a context menu triggered by the keyboard,
call this algorithm with `native` = null and
`target` = currently focused element.

## 7. Wheel Event

(#issue-b7b1e314②) TODO

## 8. Input Event

### [8.1. ][[initialize an InputEvent]](#initialize%20an%20Inputevent)

Input

: `e`, the
 [`Event`](https://dom.spec.whatwg.org/#event) to initialize

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. [Initialize a
 UIEvent](#initialize-a-uievent) with `e`, `eventType` and
 `eventTarget`

2. Initialize the following public attributes

 1. Set event.data = null

 2. Set event.isComposing = false

 3. Set event.inputType = \"\"

 4. Set event.composed = true

 Setting composed to true matches current UA
 behavior, but it makes more sense for this to be false. See
 [whatwg/html/5453](https://github.com/whatwg/html/issues/5453)
 for discussion.

3. Initialize the additional editing attributes from \[\[Input
 Events\]\]

 (#issue-0a3912f8) Move the following into InputEvents
 spec ([level 1](https://www.w3.org/TR/input-events-1/) or [level
 2](https://www.w3.org/TR/input-events-2/)) since that's where these
 attributes are defined.

 1. Set `e`.dataTransfer = false

 2. Set `e`.targetRanges = \[\]

### [8.2. ][[create an InputEvent]](#create%20an%20inputevent)

Input

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. Let `e` = the result of [creating a new
 event](https://dom.spec.whatwg.org/#concept-event-create) using
 [`InputEvent`](https://w3c.github.io/uievents/#inputevent)

2. [Initialize an
 InputEvent](#initialize-an-inputevent) with `e`, `eventType` and
 `eventTarget`

3. Return `e`

### [8.3. ][[fire key input events]](#fire%20key%20input%20events)

Input

: `key`, a DOMString containing the string corresponding to
 the key

: `target`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. If [suppress key input events
 flag](#suppress-key-input-events-flag) is set, then

 1. Exit (since the keydown was canceled)

Handle historical keypress event here.
Return if cancelled.

1. Let `inputType` = null

2. Let `data` = null

How much of this can be moved into the
\[\[Input Events\]\] spec? Issue: List more keys here

1. If `key` is \"Backspace\", then `inputType` =
 \"deleteContentBackward\"

2. If `key` is \"Delete\", then `inputType` =
 \"deleteContentForward\"

3. Otherwise,

 1. `inputType` = \"insertText\"

 (#issue-7c029583) `inputType` should be
 \"insertParagraph\" or \"insertLineBreak\" when pressing Enter.

 1. `data` = `key`

4. If `inputType` is not null, then

 Need to verify Firefox behavior. Can be enabled by
 changing the \"dom.input_events.beforeinput_enabled\" pref in
 \"about:config\"

 1. Let `result` = [fire an
 InputEvent](#fire-an-inputevent) with \"beforeinput\", `inputType`
 and `data`

 2. If `result` is false, then return.

 3. Let `textInputData` be `data`.

 4. Let `shouldFireTextInput` to true.

 5. If `inputType` is either \"insertParagraph\" or
 \"insertLineBreak\", then:

 1. Set `textInputData` to \"\\n\".

 2. If `target` is an
 [`HTMLInputElement`](https://html.spec.whatwg.org/multipage/input.html#htmlinputelement), then set `shouldFireTextInput`
 to false.

 6. If `inputType` is not one of \"insertText\",
 \"insertParagraph\" or \"insertLineBreak\", then set
 `shouldFireTextInput` to false.

 7. If `shouldFireTextInput` is true, then:

 1. Set `result` = [fire a
 TextEvent](#fire-a-textevent①) with \"textInput\", and
 `textInputData`

 The \"textInput\" event is obsolete.

 1. If `result` is false, then return.

 Perform DOM update here. Insert key into
 `target` element

 Compat: For insertFromPaste, Chrome has data =
 null, Firefox has data = same as beforeinput.

 1. [Fire an
 InputEvent](#fire-an-inputevent) with \"input\", `inputType` and
 `data`

### [8.4. ][[fire an InputEvent]](#fire%20an%20inputevent)

Input

: `eventType`, a DOMString containing the event type

: `inputType`, a DOMString containing the input event type

: `data`, a DOMString containing event data

Output

: None

What about target ranges? Need to add
support here.

The target for input events should
consider focus, but should also ensure that the element is editable and
being modified. Compare: [fire a
compositionevent](#fire-a-compositionevent)

1. Let target = [currently focused area of a top-level browsing
 context](https://html.spec.whatwg.org/#currently-focused-area-of-a-top-level-browsing-context)

2. Let `event` = result of [create an
 InputEvent](#create-an-inputevent) with `eventType`, `target`

3. Set `event`.[`inputType`] =
 `inputType`

4. Set
 `event`.[`data`](https://w3c.github.io/uievents/#dom-inputevent-data) = `data`

5. Return the result of
 [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `event` at `target`

## 9. Text Event

 [`TextEvent`] is obsolete.

### 9.1. TextEvent Interface

See [IDL
definition](https://w3c.github.io/uievents/#legacy-textevent-events) in
UI Events.

The [`data`] attribute must
return the value it was initialized to.

[`initTextEvent(``type``, ``bubbles``, ``cancelable``, ``view``, ``data``)`] method steps are:

1. If [this](https://webidl.spec.whatwg.org/#this)'s [dispatch
 flag](https://dom.spec.whatwg.org/#dispatch-flag) is set, then return.

2. [Initialize a
 UIEvent](#initialize-a-uievent) with
 [this](https://webidl.spec.whatwg.org/#this), `type` and `eventTarget`

3. Set [this](https://webidl.spec.whatwg.org/#this).[`bubbles`](https://dom.spec.whatwg.org/#dom-event-bubbles) = `bubbles`

4. Set [this](https://webidl.spec.whatwg.org/#this).[`cancelable`](https://dom.spec.whatwg.org/#dom-event-cancelable) = `cancelable`

5. Set [this](https://webidl.spec.whatwg.org/#this).[`view`](#dom-uievent-view) = `view`

 The bubbles/cancelable/view should be parameters to \"Initialize a
 UIEvent\" instead of being set twice.

6. Set [this](https://webidl.spec.whatwg.org/#this).[`data`](#dom-textevent-data) = `data`

### [9.2. ][[initialize a TextEvent]]
Input

: `e`, the
 [`Event`](https://dom.spec.whatwg.org/#event) to initialize

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. [Initialize a
 UIEvent](#initialize-a-uievent) with `e`, `eventType` and
 `eventTarget`

2. Initialize the following public attributes

 1. Set event.data = \"\"

### [9.3. ][[create a TextEvent]]
Input

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. Let `e` = the result of [creating a new
 event](https://dom.spec.whatwg.org/#concept-event-create) using
 [`TextEvent`]

2. [Initialize a
 TextEvent](#initialize-a-textevent①) with `e`, `eventType` and
 `eventTarget`

3. Return `e`

### [9.4. ][[fire a TextEvent]]
Input

: `eventType`, a DOMString containing the event type

: `data`, a DOMString containing event data, or null

Output

: None

1. Let target = [currently focused area of a top-level browsing
 context](https://html.spec.whatwg.org/#currently-focused-area-of-a-top-level-browsing-context)

2. Let `event` = result of [create a
 TextEvent](#create-a-textevent①) with `eventType`, `target`

3. If `data` is null, set `data` to the empty
 string.

4. Set
 `event`.[`data`](#dom-textevent-data) = `data`

5. Return the result of
 [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `event` at `target`

## 10. Keyboard Event

### 10.1. KeyboardEvent Interface

A
[`KeyboardEvent`](https://w3c.github.io/uievents/#keyboardevent) has the following:

[`DOM_KEY_LOCATION_STANDARD`]

[`DOM_KEY_LOCATION_LEFT`]

[`DOM_KEY_LOCATION_RIGHT`]

[`DOM_KEY_LOCATION_NUMPAD`]

[`key`]

[`code`]

[`location`]

[`ctrlKey`]

[`shiftKey`]

[`altKey`]

[`metaKey`]

[`repeat`]

[`isComposing`]

getModifierState(keyArg) - handled by [get modifier
state](#get-modifier-state)

Along with the following historical attributes:

[`keyCode`]

[`keyChar`]

And the following internal state:

[shift flag]

[control flag]

[alt flag]

[altgraph flag]

[meta flag]

[capslock flag]

[numlock flag]

### 10.2. Global State for KeyboardEvent

#### 10.2.1. User Agent-Level State

The UA must maintain the following values that are shared for the entire
User Agent.

A [key modifier state] (initially empty) that keeps track of the
current state of each [modifier
key](https://www.w3.org/TR/uievents-key/#keys-modifier) available on the system.

#### 10.2.2. Window-Level State

The UA must maintain the following values that are shared for the
Window.

A [suppress key input events flag] (initially false) that is used
to suppress input events when the initial keydown event is canceled.

### [10.3. ][[initialize a KeyboardEvent]](#initialize%20a%20keyboardevent)

Input

: `event`, the
 [`KeyboardEvent`](https://w3c.github.io/uievents/#keyboardevent) to initialize

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. [Initialize a
 UIEvent](#initialize-a-uievent) with `event`, `eventType` and
 `eventTarget`

2. Initialize the following public attributes

 1. Set
 `event`.[`key`](#dom-keyboardevent-key) = \"\"

 2. Set
 `event`.[`code`](#dom-keyboardevent-code) = \"\"

 3. Set
 `event`.[`location`](#dom-keyboardevent-location) =
 [`DOM_KEY_LOCATION_STANDARD`](#dom-keyboardevent-dom_key_location_standard)

 4. Set
 `event`.[`shiftKey`](#dom-keyboardevent-shiftkey) = false

 5. Set
 `event`.[`ctrlKey`](#dom-keyboardevent-ctrlkey) = false

 6. Set
 `event`.[`altKey`](#dom-keyboardevent-altkey) = false

 7. Set
 `event`.[`metaKey`](#dom-keyboardevent-metakey) = false

 8. Set
 `event`.[`repeat`](#dom-keyboardevent-repeat) = false

 9. Set
 `event`.[`isComposing`](#dom-keyboardevent-iscomposing) = false

3. Initialize the following historical attributes

 1. Set
 `event`.[`keyCode`](#dom-keyboardevent-keycode) = 0

 2. Set
 `event`.[`charCode`](https://w3c.github.io/uievents/#dom-keyboardevent-charcode) = 0

4. Initialize the following internal state

 (#issue-b4147fbf) Need to review: ScrollLock, Hyper,
 Super, and (for virtual keyboards) Symbol, SymbolLock

 1. Unset `event`'s [shift
 flag](#keyboardevent-shift-flag)

 2. Unset `event`'s [control
 flag](#keyboardevent-control-flag)

 3. Unset `event`'s [alt
 flag](#keyboardevent-alt-flag)

 4. Unset `event`'s [altgraph
 flag](#keyboardevent-altgraph-flag)

 5. Unset `event`'s [meta
 flag](#keyboardevent-meta-flag)

 6. Unset `event`'s [capslock
 flag](#keyboardevent-capslock-flag)

 7. Unset `event`'s [numlock
 flag](#keyboardevent-numlock-flag)

### [10.4. ][[create a KeyboardEvent]](#create%20a%20keyboardevent)

Input

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. Let `e` = the result of [creating a new
 event](https://dom.spec.whatwg.org/#concept-event-create) using
 [`KeyboardEvent`](https://w3c.github.io/uievents/#keyboardevent)

2. [Initialize a
 KeyboardEvent](#initialize-a-keyboardevent) with `e`, `eventType` and
 `eventTarget`

3. Return `e`

### [10.5. ][[set event modifiers]](#set%20event%20modifiers)

Input

: `event`, the
 [`KeyboardEvent`](https://w3c.github.io/uievents/#keyboardevent) or
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent) to update

Output

: None

eval: ScrollLock, Hyper, Super, and (for
virtual keyboards) Symbol, SymbolLock

1. Set `event`'s [shift
 flag](#keyboardevent-shift-flag) if [key modifier
 state](#key-modifier-state) includes \"Shift\", unset it otherwise

2. Set `event`'s [control
 flag](#keyboardevent-control-flag) if [key modifier
 state](#key-modifier-state) includes \"Control\", unset it otherwise

3. Set `event`'s [alt
 flag](#keyboardevent-alt-flag) if [key modifier
 state](#key-modifier-state) includes \"Alt\", unset it otherwise

4. Set `event`'s [altgraph
 flag](#keyboardevent-altgraph-flag) if [key modifier
 state](#key-modifier-state) includes \"AltGraph\", unset it otherwise

5. Set `event`'s [meta
 flag](#keyboardevent-meta-flag) if [key modifier
 state](#key-modifier-state) includes \"Meta\", unset it otherwise

6. Set `event`'s [capslock
 flag](#keyboardevent-capslock-flag) if [key modifier
 state](#key-modifier-state) includes \"CapsLock\", unset it otherwise

7. Set `event`'s [numlock
 flag](#keyboardevent-numlock-flag) if [key modifier
 state](#key-modifier-state) includes \"NumLock\", unset it otherwise

8. Set
 `event`.[`shiftKey`](#dom-keyboardevent-shiftkey) = true if the event's [shift
 flag](#keyboardevent-shift-flag) is set, false otherwise

9. Set
 `event`.[`ctrlKey`](#dom-keyboardevent-ctrlkey) = true if the event's [control
 flag](#keyboardevent-control-flag) is set, false otherwise

10. Set
 `event`.[`altKey`](#dom-keyboardevent-altkey) = true if the event's [alt
 flag](#keyboardevent-alt-flag) or [altgraph
 flag](#keyboardevent-altgraph-flag) is set, false otherwise

11. Set
 `event`.[`metaKey`](#dom-keyboardevent-metakey) = true if the event's [meta
 flag](#keyboardevent-meta-flag) is set, false otherwise

### [10.6. ][[set KeyboardEvent attributes]](#set%20keyboardevent%20attributes)

Input

: `event`, the
 [`KeyboardEvent`](https://w3c.github.io/uievents/#keyboardevent) to initialize

: `nativeKey`, native key info

Output

: None

1. Set the following public attributes

 1. Set
 `event`.[`key`](#dom-keyboardevent-key) = the key attribute value for this key press

 (#issue-d5cc0d9d) Needs more formal description of
 non-printable characters

 (#issue-2200ddf1) Need to include description of
 how AltGraph should be handled. See
 [uievents/147](https://github.com/w3c/uievents/issues/147)

 2. Set
 `event`.[`code`](#dom-keyboardevent-code) = the key code attribute value corresponding to
 the physical key that was pressed.

 3. Set
 `event`.[`location`](#dom-keyboardevent-location) = the result of [calculate key
 location](#calculate-key-location) with `event`.code

 4. if `nativeKey` indicates that this is a repeat key
 event

 1. Set
 `event`.[`repeat`](#dom-keyboardevent-repeat)

 5. [set event
 modifiers](#set-event-modifiers) with `event`

2. Set the following historical attributes

 (#issue-40bc3077) TODO: For historical reasons, we
 can't have a formal description of these fields without recognizing
 that certain UAs produce different values.

 1. Set
 `event`.[`keyCode`](#dom-keyboardevent-keycode) = ???

 2. Set
 `event`.[`charCode`](https://w3c.github.io/uievents/#dom-keyboardevent-charcode) = ???

 3. Set
 `event`.[`which`](#dom-keyboardevent-which) = ???

### [10.7. ][[calculate key location]](#calculate%20key%20locationinitialize%20a%20keyboardevent)

Input

: `code`, the
 [`code`](#dom-keyboardevent-code) for the key

Output

: The DOM key location for the specified key

1. If `code` is any of \[ \"AltLeft\", \"ControlLeft\",
 \"MetaLeft\", \"ShiftLeft\"\], then

 1. return
 [`DOM_KEY_LOCATION_LEFT`](#dom-keyboardevent-dom_key_location_left)

2. If `code` is any of \[ \"AltRight\", \"ControlRight\",
 \"MetaRight\", \"ShiftRight\"\], then

 1. return
 [`DOM_KEY_LOCATION_RIGHT`](#dom-keyboardevent-dom_key_location_right)

3. If `code` matches any of the values in the [numpad
 section](https://www.w3.org/TR/uievents-code/#key-numpad-section),
 then

 1. return
 [`DOM_KEY_LOCATION_NUMPAD`](#dom-keyboardevent-dom_key_location_numpad)

4. return
 [`DOM_KEY_LOCATION_STANDARD`](#dom-keyboardevent-dom_key_location_standard)

### [10.8. ][[get modifier state]](#get%20modifier%20state)

Input

: `event`, the
 [`KeyboardEvent`](https://w3c.github.io/uievents/#keyboardevent) to initialize

: `modifier`, a DOMString containing the name of the
 modifier key

Output

: True if the modifier is currently set, false otherwise

1. If `modifier` is \"Shift\", then return true if
 `event`'s [shift
 flag](#keyboardevent-shift-flag) is set

2. If `modifier` is \"Control\", then return true if
 `event`'s [control
 flag](#keyboardevent-control-flag) is set

3. If `modifier` is \"Alt\", then return true if
 `event`'s [alt
 flag](#keyboardevent-alt-flag) is set

4. If `modifier` is \"AltGraph\", then return true if
 `event`'s [altgraph
 flag](#keyboardevent-altgraph-flag) is set

5. If `modifier` is \"Meta\", then return true if
 `event`'s [meta
 flag](#keyboardevent-meta-flag) is set

6. If `modifier` is \"CapsLock\", then return true if
 `event`'s [capslock
 flag](#keyboardevent-capslock-flag) is set

7. If `modifier` is \"NumLock\", then return true if
 `event`'s [numlock
 flag](#keyboardevent-numlock-flag) is set

8. Return false

### [10.9. ][[handle pre browser key]](#handle%20pre%20browser%20key)

Input

: `key`, basic info about the key

Output

: True is the User Agent has already handled this key

1. If [Keyboard Lock is
 enabled](#keyboard-lock-is-enabled), then return false

 Keyboard Lock is not an official standard. This is
 demonstrating how it might be integrated.

These key shortcuts are defined by the
User Agent (e.g., Cmd-T on Mac). They should be defined in such a way
that the UA is in control.

Need a more complete list of these
pre-keydown browser keys, or a better description of the sort of keys
the UA handles.

1. If `key` is the shortcut to create a new tab, then

 1. Create a new tab

 2. Return true

2. If `key` is the shortcut to close a window, then

 1. Close the current tab

 2. Return true

IME is often provided by the native OS.
So the requirements need to be defined and added to the [IME
Requirements](#req-ime) section.

How should IME keys be represented. We
need the native OS to call [enter composition
mode](#enter-composition-mode) and [exit composition
mode](#exit-composition-mode)

When should [begin
composition](#begin-composition) be called? How should that be hooked with the native
IME calls.

1. Return false

### [10.10. ][[handle post browser key]](#handle%20post%20browser%20key)

Input

: `key`, basic info about the key

Output

: True is the User Agent has already handled this key

1. If [Keyboard Lock is
 enabled](#keyboard-lock-is-enabled), then return false

 (#issue-713be494) Placeholder until there's an actual
 agreed-upon definition for Keyboard Lock.

2. If `key` is:

 1. The shortcut to cut (e.g., ctrl-x), then [Handle native
 cut](#handle-native-cut)

 2. The shortcut to copy (e.g., ctrl-c), then [Handle native
 copy](#handle-native-copy)

 3. The shortcut to paste (e.g., ctrl-v), then [Handle native
 paste](#handle-native-paste)

 (#issue-9a62a3b5) Need more complete set of
 post-keydown browser keys. Perhaps define a set of common
 browser keys (clipboard, open/close tabs, quit).

 4. And then return true

3. Return false

### [10.11. ][[handle native key down]](#handle%20native%20key%20down)

Input

: `nativeKey`, native key info

Output

: None

1. Update global modifier key state

2. If `nativeKey` is left or right Shift key, then add
 \"Shift\" to [key modifier
 state](#key-modifier-state)

3. If `nativeKey` is left or right Control key, then add
 \"Control\" to [key modifier
 state](#key-modifier-state)

4. If `nativeKey` is left or right Alt key, then add \"Alt\"
 to [key modifier
 state](#key-modifier-state)

5. If `nativeKey` is AltGraph key, then add \"AltGraph\" to
 [key modifier
 state](#key-modifier-state)

6. If `nativeKey` is left or right Meta key, then add
 \"Meta\" to [key modifier
 state](#key-modifier-state)

7. If [handle pre browser
 key](#handle-pre-browser-key) with `nativeKey`, then

 Chrome/Firefox handle some BrowserKeys before
 generating keydown events. Tested with ctrl-t (to create new tab)

 1. exit

8. Let target = [currently focused area of a top-level browsing
 context](https://html.spec.whatwg.org/#currently-focused-area-of-a-top-level-browsing-context)

9. Let `event` = result of [create a
 KeyboardEvent](#create-a-keyboardevent) with \"keydown\", `target`

10. [set KeyboardEvent
 attributes](#set-keyboardevent-attributes) with `event`, `nativeKey`

11. Let `result` =
 [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `event` at `target`

 when in composition, canceling the keydown has no
 effect (tested: macOS Chrome; TODO: test other configs)

12. If the [in composition
 flag](#in-composition-flag) is set, then

 1. [handle composition
 key](#handle-composition-key) and exit

13. Unset the [suppress key input events
 flag](#suppress-key-input-events-flag)

14. If `result` = false, then

 1. Set the [suppress key input events
 flag](#suppress-key-input-events-flag)

15. If native platform has separate CHAR event, then

 (#issue-41fee8f3) Is this check necessary? Can native
 CHAR events be ignored or do they contain needed info?

 1. Exit (because CHAR event will trigger [handle native key
 press](#handle-native-key-press))

<!-- -->

1. Call [handle native key
 press](#handle-native-key-press) with `nativeKey`

### [10.12. ][[handle native key up]](#handle%20native%20key%20up)

Input

: `nativeKey`, native key info

Output

: None

1. Update global modifier key state

 1. If `nativeKey` is left or right Shift key, then
 remove \"Shift\" to [key modifier
 state](#key-modifier-state)

 2. If `nativeKey` is left or right Control key, then
 remove \"Control\" to [key modifier
 state](#key-modifier-state)

 3. If `nativeKey` is left or right Alt key, then remove
 \"Alt\" to [key modifier
 state](#key-modifier-state)

 4. If `nativeKey` is AltGraph key, then remove
 \"AltGraph\" to [key modifier
 state](#key-modifier-state)

 5. If `nativeKey` is left or right Meta key, then remove
 \"Meta\" to [key modifier
 state](#key-modifier-state)

2. Let target = [currently focused area of a top-level browsing
 context](https://html.spec.whatwg.org/#currently-focused-area-of-a-top-level-browsing-context)

3. Let `event` = result of [create a
 KeyboardEvent](#create-a-keyboardevent) with \"keyup\", `target`

4. [set KeyboardEvent
 attributes](#set-keyboardevent-attributes) with `event`, `nativeKey`

5. [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `event` at `target`

### [10.13. ][[handle native key press]](#handle%20native%20key%20press)

Input

: `nativeKey`, native key info

Output

: None

 This may be called directly if the native platform
generates CHAR events that are separate from keydown events. Or it may
be called from [handle native key
down](#handle-native-key-down).

1. If [composition mode
 flag](#composition-mode-flag) is set, then

 1. [Handle composition
 key](#handle-composition-key) with `nativeKey`

 2. Exit

2. If [handle post browser
 key](#handle-post-browser-key), then exit

3. Let `target` = [currently focused area of a top-level
 browsing
 context](https://html.spec.whatwg.org/#currently-focused-area-of-a-top-level-browsing-context)

 (#issue-beb23471) What should happen if the event
 focus has changed since the keydown event? What is the appropriate
 target for the keyup? The current focus or the previous? Are there
 security issues (e.g., if it's not safe to edit the current focus)?

4. Let `key` = extract info from `nativeKey`

5. [Fire key input
 events](#fire-key-input-events) with `key` and `target`

## 11. Composition Event

### 11.1. Global State for CompositionEvent

#### 11.1.1. Window-Level State

The UA must maintain the following values that are shared for the
Window.

A [composition mode flag] (initially false) that is set if the native
IME is enabled and the next key press will trigger compositionstart.

An [in composition flag] (initially false) that tracks if the system
is currently in the middle of input composition (i.e., after
[compositionstart](https://www.w3.org/TR/uievents/#compositionstart) but before
[compositionend](https://www.w3.org/TR/uievents/#compositionend)).

### [11.2. ][[initialize a CompositionEvent]](#initialize%20a%20compositionevent)

Input

: `e`, the
 [`Event`](https://dom.spec.whatwg.org/#event) to initialize

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. [Initialize a
 UIEvent](#initialize-a-uievent) with `e`, `eventType` and
 `eventTarget`

2. Initialize the following public attributes

 1. Set event.data = \"\"

 This attribute has the same name as an
 attribute in InputEvent.

### [11.3. ][[create a CompositionEvent]](#create%20a%20compositionevent)

Input

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. Let `e` = the result of [creating a new
 event](https://dom.spec.whatwg.org/#concept-event-create) using
 [`CompositionEvent`](https://w3c.github.io/uievents/#compositionevent)

2. [Initialize a
 CompositionEvent](#initialize-a-compositionevent) with `e`, `eventType` and
 `eventTarget`

3. Return `e`

### [11.4. ][[fire a CompositionEvent]](#fire%20a%20compositionevent)

Input

: `eventType`, a DOMString containing the event type

: `data`, a DOMString containing event data

Output

: None

1. Let target = [currently focused area of a top-level browsing
 context](https://html.spec.whatwg.org/#currently-focused-area-of-a-top-level-browsing-context)

 (#issue-82843cb4) The target for compositionstart
 should be determined by the element with focus, but subsequent
 composition events should be fired on that same element. Need to
 test what happens when focus changes during composition. On the Mac,
 if you change focus, the composition target changes. On Windows,
 behavior depends on the IME.

2. Let `event` = result of [create a
 CompositionEvent](#create-a-compositionevent) with `eventType`, `target`

3. Set
 `event`.[`data`](https://w3c.github.io/uievents/#dom-compositionevent-data) = `data`

4. Return the result of
 [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `event` at `target`

### [11.5. ][[enter composition mode]](#enter%20composition%20mode)

Input

: None

Output

: None

This is an oversimplification. We need
to native OS to call then when the user enters composition mode.

1. Set the [composition mode
 flag](#composition-mode-flag)

### [11.6. ][[exit composition mode]](#exit%20composition%20mode)

Input

: None

Output

: None

1. [End composition](#end-composition)

2. Unset the [composition mode
 flag](#composition-mode-flag)

### [11.7. ][[handle composition key]](#handle%20composition%20key)

Input

: None

Output

: None

 This is called when a key is added to the composition
buffer, or when the user navigates between composition options.

 This is where the IME handles the UI part to navigate
the candidates or accept all or part of the text. Not sure how much (if
any) of this makes sense to \"specify\" here since it is controlled by
the IME.

1. If special IME key, then

2. If arrow, then select new candidate

3. If enter, then accept the current candidate, run [end
 composition](#end-composition) and exit

 1. \...

Need agreement on event order for
compositionupdate and beforeinput. Chrome currently does bi -\> cu,
whereas Safari does cu -\> bi. Firefox doesn't yet produce bi, but
prefers cu -\> bi. See
[input-events/49](https://github.com/w3c/input-events/issues/49) and
[uievents/66](https://github.com/w3c/uievents/issues/66)

1. Let `data` = the current composition candidate string

2. [Fire a
 CompositionEvent](#fire-a-compositionevent) with \"compositionupdate\" and `data`

 (#issue-2170a384) Verify compositionupdate cannot be
 canceled

3. Let `result` = [fire an
 InputEvent](#fire-an-inputevent) with \"beforeinput\", \"insertCompositionText\" and
 `data`

 (#issue-8be390f6) Not all beforeinput events can be
 canceled - need to encode that here

4. If `result` is true, then

 1. Update the DOM with the composition text

 2. [Fire an
 InputEvent](#fire-an-inputevent) with \"input\", \"insertCompositionText\" and
 `data`

 Not cancelable

### [11.8. ][[begin composition]](#begin%20composition)

Input

: None

Output

: None

1. If [in composition
 flag](#in-composition-flag), then exit

2. Let `data` = currently selected text

3. Let `result` = [fire a
 CompositionEvent](#fire-a-compositionevent) with \"compositionstart\" and `data`

 (#issue-e3eb5b91) Document what happens when
 `result` is not true (event canceled)

4. Set [in composition
 flag](#in-composition-flag)

5. [Handle composition
 key](#handle-composition-key)

### [11.9. ][[end composition]](#end%20composition)

Input

: None

Output

: None

1. If [in composition
 flag](#in-composition-flag) is not set, then exit

Compat: Chrome sends out
beforeinput/compositionupdate/textInput/input sequence before
compositionend (tested on macOS). Compare with Firefox.

1. Set `result` = [fire a
 TextEvent](#fire-a-textevent①) with \"textInput\", and `data`

 The \"textInput\" event is obsolete.

2. If `result` is false, then return.

3. (#issue-a4437074) fire an input event here.

4. Let `data` = the current composition candidate string

5. [fire a
 CompositionEvent](#fire-a-compositionevent) with \"compositionend\" and `data`

 (#issue-acf5a28c) Document what to do with result

6. If Firefox:

 (#issue-273f9f41) Compat: Firefox sends input events
 after compositionend. Not sure when the DOM is updated relative to
 compositionend (tested on macOS). Need to resolve this.

 1. [Fire an
 InputEvent](#fire-an-inputevent) with \"input\", \"insertCompositionText\" and
 `data`

7. Unset the [in composition
 flag](#in-composition-flag)

## 12. Pointer Event

The contents of this section should
eventually be moved into the PointerEvent spec.

### [12.1. ][[initialize a PointerEvent]](#initialize%20a%20pointerevent)

Input

: `event`, the
 [`PointerEvent`](https://w3c.github.io/pointerevents/#dom-pointerevent) to initialize

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. [Initialize a
 MouseEvent](#initialize-a-mouseevent) with `event`, `eventType` and
 `eventTarget`

TODO - initialize the pointerevent
attributes

### [12.2. ][[create a PointerEvent]](#create%20a%20pointerevent)

Input

: `eventType`, a DOMString containing the event type

: `eventTarget`, the
 [`EventTarget`](https://dom.spec.whatwg.org/#eventtarget) of the event

Output

: None

1. Let `event` = the result of [creating a new
 event](https://dom.spec.whatwg.org/#concept-event-create) using
 [`PointerEvent`](https://w3c.github.io/pointerevents/#dom-pointerevent)

2. [Initialize a
 PointerEvent](#initialize-a-pointerevent) with `event`, `eventType` and
 `eventTarget`

3. Return `event`

### [12.3. ][[create PointerEvent from MouseEvent]](#create%20pointerevent%20from%20mouseevent)

Input

: `eventType`, a DOMString containing the event type

: `mouseevent`, the corresponding
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)

Output

: None

1. Let `event` = the result of [creating a new
 event](https://dom.spec.whatwg.org/#concept-event-create) using
 [`PointerEvent`](https://w3c.github.io/pointerevents/#dom-pointerevent)

2. Let `target` =
 `mouseevent`.[`target`](https://dom.spec.whatwg.org/#dom-event-target)

3. [Initialize a
 PointerEvent](#initialize-a-pointerevent) with `event`, `eventType` and
 `target`

4. Copy MouseEvent attributes from `mouseevent` into
 `event`

5. Return `event`

### [12.4. ][[maybe send pointerout event]](#maybe%20send%20pointerout%20event)

Input

: `mouseout`, the corresponding mouseout
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)

Output

: None

1. Let `pointerout` = [create PointerEvent from
 MouseEvent](#create-pointerevent-from-mouseevent) with \"pointerout\" and `mouseout`

2. Set pointerevent attributes

 (#issue-b7b1e314③) TODO

3. Let `target` =
 `mouseout`.[`target`](https://dom.spec.whatwg.org/#dom-event-target)

4. [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `pointerout` at `target`

### [12.5. ][[maybe send pointerleave event]](#maybe%20send%20pointerleave%20event)

Input

: `mouseout`, the corresponding mouseout
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)

Output

: None

1. Let `pointerout` = [create PointerEvent from
 MouseEvent](#create-pointerevent-from-mouseevent) with \"pointerout\" and `mouseout`

2. Set pointerevent attributes

 (#issue-b7b1e314④) TODO

3. Let `target` =
 `mouseout`.[`target`](https://dom.spec.whatwg.org/#dom-event-target)

4. [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `pointerout` at `target`

### [12.6. ][[maybe send pointerover event]](#maybe%20send%20pointerover%20event)

Input

: `mouseout`, the corresponding mouseout
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)

Output

: None

1. Let `pointerout` = [create PointerEvent from
 MouseEvent](#create-pointerevent-from-mouseevent) with \"pointerout\" and `mouseout`

2. Set pointerevent attributes

 (#issue-b7b1e314⑤) TODO

3. Let `target` =
 `mouseout`.[`target`](https://dom.spec.whatwg.org/#dom-event-target)

4. [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `pointerout` at `target`

### [12.7. ][[maybe send pointerenter event]](#maybe%20send%20pointerenter%20event)

Input

: `mouseout`, the corresponding mouseout
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)

Output

: None

1. Let `pointerout` = [create PointerEvent from
 MouseEvent](#create-pointerevent-from-mouseevent) with \"pointerout\" and `mouseout`

2. Set pointerevent attributes

 (#issue-b7b1e314⑥) TODO

3. Let `target` =
 `mouseout`.[`target`](https://dom.spec.whatwg.org/#dom-event-target)

4. [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `pointerout` at `target`

### [12.8. ][[maybe send pointermove event]](#maybe%20send%20pointermove%20event)

Input

: `mouseout`, the corresponding mouseout
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)

Output

: None

Can this send pointermove and
pointerrawupdate? Or do we need 2 methods?

What is needed to properly define how
pointermove events are coalesced?

1. Let `pointerout` = [create PointerEvent from
 MouseEvent](#create-pointerevent-from-mouseevent) with \"pointerout\" and `mouseout`

2. Set pointerevent attributes

 (#issue-b7b1e314⑦) TODO

3. Let `target` =
 `mouseout`.[`target`](https://dom.spec.whatwg.org/#dom-event-target)

4. [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `pointerout` at `target`

### [12.9. ][[maybe send pointerdown event]](#maybe%20send%20pointerdown%20event)

Input

: `mouseout`, the corresponding mouseout
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)

Output

: None

Unlike mousedown events,
[pointerdown](https://w3c.github.io/pointerevents/#the-pointerdown-event)
events are not nested when multiple buttons are pressed. The MouseEvent
is passed so that the fields can be copied into the PointerEvent.

1. Let `pointerout` = [create PointerEvent from
 MouseEvent](#create-pointerevent-from-mouseevent) with \"pointerout\" and `mouseout`

2. Set pointerevent attributes

 (#issue-b7b1e314⑧) TODO

3. Let `target` =
 `mouseout`.[`target`](https://dom.spec.whatwg.org/#dom-event-target)

4. [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `pointerout` at `target`

### [12.10. ][[maybe send pointerup event]](#maybe%20send%20pointerup%20event)

Input

: `mouseout`, the corresponding mouseout
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)

Output

: None

Unlike mouseup events,
[pointerup](https://w3c.github.io/pointerevents/#the-pointerup-event)
events are not nested when multiple buttons are pressed. The MouseEvent
is passed so that the fields can be copied into the PointerEvent.

1. Let `pointerout` = [create PointerEvent from
 MouseEvent](#create-pointerevent-from-mouseevent) with \"pointerout\" and `mouseout`

2. Set pointerevent attributes

 (#issue-b7b1e314⑨) TODO

3. Let `target` =
 `mouseout`.[`target`](https://dom.spec.whatwg.org/#dom-event-target)

4. [dispatch](https://dom.spec.whatwg.org/#concept-event-dispatch) `pointerout` at `target`

## 13. Pointer Lock

The contents of this section should
eventually be moved into the
[\[PointerLock\]](#biblio-pointerlock "Pointer Lock")
spec

 The algorithms here are an oversimplification since
they don't account for the lock/unlock state the or the pointer leaving
and re-entering the UA screen boundaries. That should be fixed as part
of moving this section to the PointerLock spec.

### 13.1. MouseEvent Interface Extension

A
[`MouseEvent`](https://w3c.github.io/uievents/#mouseevent) has the following:

[`movementX`]

[`movementY`]

### 13.2. Global State for PointerLock

#### 13.2.1. Window-Level State

The UA must maintain the following values that are shared for the
Window.

A [last mouse move] value (initially undefined) that records the position of
the last mousemove event.

### [13.3. ][[initialize PointerLock attributes for MouseEvent]](#initialize%20pointerlock%20attributes%20for%20mouseevent)

Input

: `event`, a
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)

Output

: None

1. Set
 `event`.[`movementX`](#dom-mouseevent-movementx) = 0

2. Set
 `event`.[`movementY`](#dom-mouseevent-movementy) = 0

### [13.4. ][[set PointerLock attributes for mousemove]](#set%20pointerlock%20attributes%20for%20mousemove)

Input

: `event`, a
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)

Output

: None

1. If
 `event`.[`type`](https://dom.spec.whatwg.org/#dom-event-type) is not \"mousemove\", then exit

2. If [last mouse move](#last-mouse-move) is not defined, then

 1. Set
 `event`.[`movementX`](#dom-mouseevent-movementx) = 0

 2. Set
 `event`.[`movementY`](#dom-mouseevent-movementy) = 0

3. Otherwise,

 1. Set
 `event`.[`movementX`](#dom-mouseevent-movementx) =
 `event`.[`screenX`](#dom-mouseevent-screenx) - [last mouse
 move](#last-mouse-move)'s x-coordinate

 2. Set
 `event`.[`movementY`](#dom-mouseevent-movementy) =
 `event`.[`screenX`](#dom-mouseevent-screenx) - [last mouse
 move](#last-mouse-move)'s y-coordinate

4. Set [last mouse move](#last-mouse-move) = (
 `event`.[`screenX`](#dom-mouseevent-screenx),
 `event`.[`screenY`](#dom-mouseevent-screeny) )

## 14. Keyboard Lock

KeyboardLock is not yet an accepted
standard and is included here as a placeholder to explore how it might
be integrated.

The contents of this section should
eventually be moved into the
[\[WICG-Keyboard-Lock\]](#biblio-wicg-keyboard-lock "Keyboard Lock")
spec

### 14.1. Global State for Keyboard Lock

#### 14.1.1. User Agent-Level State

The UA must maintain the following values that are shared for the entire
User Agent.

(#issue-b7b1e314①⓪) TODO

#### 14.1.2. Window-Level State

The UA must maintain the following values that are shared for the
Window.

A [keyboard lock enable flag] (initially false) that tracks
whether Keyboard Lock is currently enabled.

### [14.2. ][[Keyboard Lock is enabled]](#keyboard%20lock%20is%20enabled)

Input

: None

Output

: True if keyboard lock is enabled.

1. Return [keyboard lock enable
 flag](#keyboard-lock-enable-flag)

## 15. Core DOM

These definitions probably belong in
another spec.

### [15.1. ][[hit test]](#hit%20test)

Input

: `pos`, the x,y coordinates relative to the viewport

Output

: The frontmost DOM element at `pos`

To account for
[inert](https://html.spec.whatwg.org/#inert) or
[disabled](https://html.spec.whatwg.org/#concept-fe-disabled) elements.
this should call
[elementsFromPoint](https://www.w3.org/TR/cssom-view-1/#dom-document-elementfrompoint) and reject invalid elements

1. Return
 [\[CSSOM-View\]](#biblio-cssom-view "CSSOM View Module")\'s
 [elementFromPoint](https://www.w3.org/TR/cssom-view-1/#dom-document-elementfrompoint) with `pos`

### [15.2. ][[calculate DOM path]](#calculate%20dom%20path)

Input

: `element`, the starting element

Output

: The list of ancestor elements for the given element

1. Let `path` = A list that contains `element`

This needs a proper definition to add
ancestors to `path`.

1. Return `path`

## 16. CSSOM

The contents of this section should
eventually be moved into the
[\[CSSOM\]](#biblio-cssom "CSS Object Model (CSSOM)")
spec

### [16.1. ][[initialize CSSOM attributes for MouseEvent]](#initialize%20cssom%20attributes%20for%20mouseevent)

Input

: `event`, a
 [`MouseEvent`](https://w3c.github.io/uievents/#mouseevent)

Output

: None

1. Set
 `event`.[`pageX`](https://drafts.csswg.org/cssom-view-1/#dom-mouseevent-pagex) according to
 [pageX](https://www.w3.org/TR/cssom-view-1/#dom-mouseevent-pagex)

2. Set
 `event`.[`pageY`](https://drafts.csswg.org/cssom-view-1/#dom-mouseevent-pagey) according to
 [pageY](https://www.w3.org/TR/cssom-view-1/#dom-mouseevent-pagey)

3. Set
 `event`.[`x`](https://drafts.csswg.org/cssom-view-1/#dom-mouseevent-x) according to
 [x](https://www.w3.org/TR/cssom-view-1/#dom-mouseevent-x)

4. Set
 `event`.[`y`](https://drafts.csswg.org/cssom-view-1/#dom-mouseevent-y) according to
 [y](https://www.w3.org/TR/cssom-view-1/#dom-mouseevent-y)

5. Set
 `event`.[`offsetX`](https://drafts.csswg.org/cssom-view-1/#dom-mouseevent-offsetx) according to
 [offsetX](https://www.w3.org/TR/cssom-view-1/#dom-mouseevent-offsetx)

6. Set
 `event`.[`offsetY`](https://drafts.csswg.org/cssom-view-1/#dom-mouseevent-offsety) according to
 [offsetY](https://www.w3.org/TR/cssom-view-1/#dom-mouseevent-offsety)

## 17. Clipboard

Should these be moved into the Clipboard
spec?

### [17.1. ][[handle native cut]](#handle%20native%20cut)

Input

: None

Output

: None

Define when the \"cut\" event is fired.

1. Let `data` = null

2. Let `result` = [fire an
 InputEvent](#fire-an-inputevent) with \"beforeinput\", \"deleteByCut\" and
 `data`

3. If `result` is true, then

4. Copy selected text to clipboard

5. Remove selected text from DOM target element

6. [Fire an
 InputEvent](#fire-an-inputevent) with \"input\", \"deleteByCut\" and
 `data`

### [17.2. ][[handle native copy]](#handle%20native%20copy)

Input

: None

Output

: None

 No input events fired

Define when \"copy\" event is fired.
Should that be in the Clipboard Spec?

1. Update clipboard with current selection

### [17.3. ][[handle native paste]](#handle%20native%20paste)

Input

: None

Output

: None

 This is intended to be called when the UA triggers a
paste action (via user action)

Define when the \"paste\" event is
fired.

1. Let `data` = the text on the clipboard being pasted

2. Let `result` = [fire an
 InputEvent](#fire-an-inputevent) with \"beforeinput\", \"insertFromPaste\" and
 `data`

3. If `result` is false, then return.

4. Set `result` = [fire a
 TextEvent](#fire-a-textevent①) with \"textInput\", and `data`

 The \"textInput\" event is obsolete.

5. If `result` is false, then return.

6. Paste clipboard contents into DOM target element

7. [Fire an
 InputEvent](#fire-an-inputevent) with \"input\", \"insertFromPaste\" and
 `data`

## 18. Acknowledgements

Thanks to the following for their contributions to this document:

- Anupam Snigdha

- Domenic Denicola

- Masayuki Nakano
