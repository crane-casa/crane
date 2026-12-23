//! DOM 2.7 "event listener list": an EventTarget's listeners - its event
//! handlers' listeners among them - in ONE block made with the first one
//! (lane lis1, plan-v2 N5; tmp/redesign/nodedata/framework-pages.md finding 3).
//!
//! What a target keeps is `List`, one pointer (8 bytes): null for a target
//! that never had a listener, which is nearly every node. The block is a
//! small header and the listeners themselves, 32 bytes each, in the order
//! the spec gives them, every event type in the same array:
//!
//! - Gecko keeps listeners as values in arrays, an event handler being a
//!   listener of its own kind in the same array (EventListenerManager.h:
//!   `struct Listener` with `mListenerIsHandler` and `mHandlerIsString`;
//!   `SetEventHandlerInternal` finds the handler's listener and swaps the
//!   handler inside it, so it keeps its position). Its arrays were one
//!   `nsAutoTObserverArray<Listener, 2>` for every type until it moved to
//!   one `ListenerArray` per type atom (`EventListenerMap`).
//! - Blink keeps a vector of (type, listener vector) pairs because "an
//!   EventTarget rarely has event listeners for many event types, and
//!   HeapVector is faster in such cases" (event_listener_map.h:
//!   `HeapVector<std::pair<AtomicString, Member<EventListenerVector>>, 2>`),
//!   each listener a `RegisteredEventListener` whose capture, passive, once
//!   and removed flags are one-bit fields (registered_event_listener.h).
//! - WebKit: the same pair vector (EventListenerMap.h: `Vector<std::pair<
//!   AtomString, EventListenerVector>, 0, CrashOnOverflow, 4>`), inside the
//!   weak-pointer control block, made on first use (EventTarget.h:
//!   `WeakPtrImplWithEventTargetData`); an attribute handler is a listener
//!   in the same vector whose function is replaced in place
//!   (`setAttributeEventListener` -> `replaceJSFunctionForAttributeListener`).
//! - Servo: per type, a `Vec<Rc<RefCell<EventListenerEntry>>>` with phase,
//!   once, passive and removed, an inline handler being an entry kind
//!   (`EventListenerType::Inline`) replaced in place.
//!
//! One array for every type, as Gecko's first shape: a page's target holds a
//! listener or two (two in five elements on React, Vue and Preact pages hold
//! exactly one, framework-pages.md table D), and a type map would be a
//! second block for the one list. A type is an 8-byte `EventType`: an id for
//! the types the platform fires, an owned copy for any other.
//!
//! Dispatch's "clone" (DOM 2.9 "invoke" step 8) copies nothing: see `Cursor`.
//!
//! The list knows nothing of the engine: a listener's callback is an opaque
//! engine handle and its callback context, which EventTarget turns back into
//! the engine protocol's owned values. It keeps them, frees nothing of them,
//! and hands each removed listener back BY VALUE for its owner to release.
const std = @import("std");
const invariant = @import("invariant");
const builtin = @import("builtin");
const runtime = @import("runtime");
const RawSource = @import("event_handlers.zig").RawSource;

// ============================================================================
// Event types
// ============================================================================

/// The event types a listener's type is kept as an id for: those the
/// platform's own algorithms fire (HTML's event handler table, the event
/// index, UI Events, Pointer Events, Touch Events, CSS animations and
/// transitions, the workers, storage, media, network and service worker
/// events). A type not listed costs one small copy; which types are listed
/// changes no behaviour.
const static_types = [_][]const u8{
    // HTML GlobalEventHandlers
    "abort",                       "auxclick",                   "beforeinput",              "beforematch",
    "beforetoggle",                "blur",                       "cancel",                   "canplay",
    "canplaythrough",              "change",                     "click",                    "close",
    "command",                     "contextlost",                "contextmenu",              "contextrestored",
    "copy",                        "cuechange",                  "cut",                      "dblclick",
    "drag",                        "dragend",                    "dragenter",                "dragleave",
    "dragover",                    "dragstart",                  "drop",                     "durationchange",
    "emptied",                     "ended",                      "error",                    "focus",
    "formdata",                    "input",                      "invalid",                  "keydown",
    "keypress",                    "keyup",                      "load",                     "loadeddata",
    "loadedmetadata",              "loadstart",                  "mousedown",                "mouseenter",
    "mouseleave",                  "mousemove",                  "mouseout",                 "mouseover",
    "mouseup",                     "paste",                      "pause",                    "play",
    "playing",                     "progress",                   "ratechange",               "reset",
    "resize",                      "scroll",                     "scrollend",                "securitypolicyviolation",
    "seeked",                      "seeking",                    "select",                   "slotchange",
    "stalled",                     "submit",                     "suspend",                  "timeupdate",
    "toggle",                      "volumechange",               "waiting",                  "wheel",
    "webkitAnimationEnd",          "webkitAnimationIteration",   "webkitAnimationStart",     "webkitTransitionEnd",
    // HTML WindowEventHandlers
    "afterprint",                  "beforeprint",                "beforeunload",             "hashchange",
    "languagechange",              "message",                    "messageerror",             "offline",
    "online",                      "pagehide",                   "pagereveal",               "pageshow",
    "pageswap",                    "popstate",                   "rejectionhandled",         "storage",
    "unhandledrejection",          "unload",                     "orientationchange",
    // Documents
           "readystatechange",
    "visibilitychange",            "DOMContentLoaded",           "selectionchange",          "selectstart",
    "fullscreenchange",            "fullscreenerror",            "pointerlockchange",        "pointerlockerror",
    "prerenderingchange",
    // UI Events, Pointer Events, Touch Events
             "focusin",                    "focusout",                 "compositionstart",
    "compositionupdate",           "compositionend",             "textInput",                "mousewheel",
    "DOMMouseScroll",              "DOMActivate",                "DOMFocusIn",               "DOMFocusOut",
    "pointerdown",                 "pointerup",                  "pointermove",              "pointerover",
    "pointerout",                  "pointerenter",               "pointerleave",             "pointercancel",
    "pointerrawupdate",            "gotpointercapture",          "lostpointercapture",       "touchstart",
    "touchend",                    "touchmove",                  "touchcancel",
    // CSS animations and transitions
                 "animationstart",
    "animationend",                "animationiteration",         "animationcancel",          "transitionrun",
    "transitionstart",             "transitionend",              "transitioncancel",
    // Mutation events
            "DOMNodeInserted",
    "DOMNodeRemoved",              "DOMSubtreeModified",         "DOMCharacterDataModified", "DOMAttrModified",
    "DOMNodeInsertedIntoDocument", "DOMNodeRemovedFromDocument",
    // Network, workers, storage
    "loadend",                  "timeout",
    "open",                        "connect",                    "statechange",              "updatefound",
    "controllerchange",            "install",                    "activate",                 "fetch",
    "push",                        "sync",                       "success",                  "upgradeneeded",
    "blocked",                     "versionchange",              "complete",                 "update",
    "updateend",                   "updatestart",                "sourceopen",               "sourceended",
    "sourceclose",                 "addsourcebuffer",            "removesourcebuffer",       "addtrack",
    "removetrack",                 "enter",                      "exit",                     "start",
    "end",                         "result",                     "dataavailable",            "stop",
    "resume",                      "mute",                       "unmute",                   "encrypted",
    "waitingforkey",               "enterpictureinpicture",      "leavepictureinpicture",    "devicemotion",
    "deviceorientation",           "gamepadconnected",           "gamepaddisconnected",      "icecandidate",
    "track",                       "negotiationneeded",          "datachannel",              "bufferedamountlow",
    "closing",                     "keystatuseschange",          "levelchange",              "chargingchange",
    "voiceschanged",               "boundary",                   "mark",                     "nomatch",
    "finish",                      "remove",                     "show",                     "search",
    "beforecopy",                  "beforecut",                  "beforepaste",              "contentvisibilityautostatechange",
    // The Navigation API
    "navigate",                    "navigatesuccess",            "navigateerror",            "currententrychange",
    "dispose",
};

/// `static_types` by what tells most of them apart - the length, the first
/// word and the last - in an open-addressed table made at compile time: a
/// look-up reads one slot, one entry and compares two words. It is made by
/// every addEventListener, removeEventListener and dispatch, twice for an
/// added listener; std.StaticStringMap, which walks the strings of the
/// asked length and compares each byte by byte, took about 230 instructions
/// (lane evt657 round 4, GitHub #657). (Blink and Gecko compare atoms, made
/// once from the script's string.)
///
/// The hash only says where to start: a look-up answers an entry when it is
/// the whole string - its length and both words, and past 16 bytes the bytes
/// between - and goes on to the next slot when it is not, until a free one.
/// So two types of one hash cost a look-up another slot and are never taken
/// for each other. A page can make any number of strings that share a slot
/// with a listed type: each reads that slot's short run and is a type of its
/// own (`EventType.Custom`), and no page's string is ever put in the table,
/// so none can make the run longer.
const static_ids = struct {
    const slot_bits = 10;
    const slot_count = 1 << slot_bits;

    const Entry = struct { first: u64, last: u64, name: []const u8 };

    const entries: [static_types.len]Entry = made: {
        @setEvalBranchQuota(100_000);
        var list: [static_types.len]Entry = undefined;
        for (static_types, 0..) |name, i| list[i] = .{ .first = firstWord(name), .last = lastWord(name), .name = name };
        break :made list;
    };

    const Table = struct {
        /// An entry's index plus one, at its hash or the first free slot
        /// after it; 0 for a free slot.
        slots: [slot_count]u8,
        /// The most slots any listed type's look-up reads.
        longest: usize,
    };

    const table: Table = made: {
        @setEvalBranchQuota(1_000_000);
        var slots: [slot_count]u8 = @splat(0);
        var longest: usize = 0;
        for (entries, 0..) |entry, i| {
            var at = slotOf(entry.name.len, entry.first, entry.last);
            var read: usize = 1;
            while (slots[at] != 0) : (read += 1) {
                // An id is the name's index: a name listed twice has two.
                if (std.mem.eql(u8, entries[slots[at] - 1].name, entry.name)) @compileError("event type listed twice: " ++ entry.name);
                at = (at + 1) % slot_count;
            }
            slots[at] = @intCast(i + 1);
            longest = @max(longest, read);
        }
        break :made .{ .slots = slots, .longest = longest };
    };

    inline fn slotOf(len: usize, first: u64, last: u64) usize {
        const mixed = (first ^ std.math.rotl(u64, last, 23) ^ len) *% 0x9E37_79B9_7F4A_7C15;
        return @intCast(mixed >> (64 - slot_bits));
    }

    /// The listed type `bytes` is, whose first word is `first`; null for any
    /// other string.
    inline fn get(bytes: []const u8, first: u64) ?u16 {
        const last = lastWord(bytes);
        var at = slotOf(bytes.len, first, last);
        while (true) : (at = (at + 1) % slot_count) {
            const slot = table.slots[at];
            if (slot == 0) return null;
            const entry = &entries[slot - 1];
            if (entry.first != first or entry.last != last or entry.name.len != bytes.len) continue;
            // The two words are the whole string up to 16 bytes.
            if (bytes.len <= 2 * @sizeOf(u64) or std.mem.eql(u8, entry.name[@sizeOf(u64)..], bytes[@sizeOf(u64)..])) return slot - 1;
        }
    }
};

/// A listener's type (DOM 2.7 "type (a string)"), 8 bytes: an id for a
/// type in `static_types` (the low bit set), else the address of an owned
/// copy (`Custom`, 4-byte aligned, so the low bit is clear). Which
/// representation a string gets depends only on the string, so two types
/// are the same string exactly when they are the same id or equal copies.
pub const EventType = struct {
    bits: usize,

    /// An owned copy of a type the table does not list: its length and its
    /// first word (`firstWord`), then its bytes. The word tells a listener's
    /// type from the event's with one compare where the length agrees, and
    /// is the whole comparison for a type of 8 bytes or fewer (lane evt657
    /// round 3: a byte compare a listener, on every dispatch of a type the
    /// table does not list).
    ///
    /// 4-byte aligned, the word too: a page chooses these bytes, so the
    /// block belongs in the heap's bytes range, apart from every object. The
    /// general heap puts a block there when its alignment is below a
    /// pointer's and with the objects when it is not (runtime/heap/general.zig
    /// `partitionFor`; tests/html/hard1b2_satellite_placement_test.zig B1).
    const Custom = extern struct {
        len: u32,
        word: u64 align(4),

        fn bytes(self: *const Custom) []const u8 {
            const base: [*]const u8 = @ptrCast(self);
            return base[@sizeOf(Custom)..][0..self.len];
        }

        comptime {
            if (@alignOf(Custom) != 4 or @sizeOf(Custom) != 12) @compileError("a custom type's block is page bytes: 4-byte aligned");
        }
    };

    /// `bytes` as a listener keeps it: a listed type costs nothing, any
    /// other is copied (`deinit` frees the copy).
    pub fn init(allocator: std.mem.Allocator, bytes: []const u8) error{OutOfMemory}!EventType {
        return initKeyed(allocator, .of(bytes));
    }

    /// `init` for a type looked up already.
    pub fn initKeyed(allocator: std.mem.Allocator, key: Key) error{OutOfMemory}!EventType {
        if (key.static_bits != 0) return .{ .bits = key.static_bits };
        const bytes = key.bytes;
        const len = std.math.cast(u32, bytes.len) orelse return error.OutOfMemory;
        const block = try allocator.alignedAlloc(u8, .of(Custom), @sizeOf(Custom) + bytes.len);
        const copy: *Custom = @ptrCast(block.ptr);
        copy.* = .{ .len = len, .word = key.word };
        @memcpy(block[@sizeOf(Custom)..], bytes);
        return .{ .bits = @intFromPtr(copy) };
    }

    /// Free an owned copy; a listed type has none.
    pub fn deinit(self: EventType, allocator: std.mem.Allocator) void {
        const copy = self.ownedCopy() orelse return;
        const base: [*]align(@alignOf(Custom)) u8 = @ptrCast(@constCast(copy));
        allocator.free(base[0 .. @sizeOf(Custom) + copy.len]);
    }

    fn ownedCopy(self: EventType) ?*const Custom {
        if (self.bits & 1 == 1) return null;
        return @ptrFromInt(self.bits);
    }

    /// The type's string, BORROWED: static, or the copy's (valid while the
    /// listener keeps it).
    pub fn slice(self: EventType) []const u8 {
        if (self.ownedCopy()) |owned| return owned.bytes();
        return static_types[self.bits >> 1];
    }

    /// Whether this is the type `key` was looked up for.
    pub fn matches(self: EventType, key: Key) bool {
        if (key.static_bits != 0) return self.bits == key.static_bits;
        const owned = self.ownedCopy() orelse return false;
        // The length and the first word, then - past 8 bytes - the rest.
        if (owned.len != key.bytes.len or owned.word != key.word) return false;
        if (owned.len <= @sizeOf(u64)) return true;
        return std.mem.eql(u8, owned.bytes()[@sizeOf(u64)..], key.bytes[@sizeOf(u64)..]);
    }

    /// Whether `matches` tells this from `key` by length or first word
    /// alone: an owned type and a key the table does not list. Debug
    /// counting (DispatchCounts.type_word_rejects).
    pub fn rejectedByWord(self: EventType, key: Key) bool {
        if (key.static_bits != 0) return false;
        const owned = self.ownedCopy() orelse return false;
        return owned.len != key.bytes.len or owned.word != key.word;
    }

    /// Whether two kept types are the same string.
    pub fn eql(self: EventType, other: EventType) bool {
        if (self.bits == other.bits) return true;
        const a = self.ownedCopy() orelse return false;
        const b = other.ownedCopy() orelse return false;
        return std.mem.eql(u8, a.bytes(), b.bytes());
    }
};

/// A type looked up once - an event's, for a whole dispatch; an argument's,
/// for one call - and matched against kept types without copying or a
/// lookup per listener. `bytes` is BORROWED.
pub const Key = struct {
    /// The listed type's bits, or 0 for a type the table does not list.
    static_bits: usize,
    bytes: []const u8,
    /// For a type the table does not list, its first word (`firstWord`),
    /// which an owned copy keeps too; 0 otherwise.
    word: u64 = 0,

    pub fn of(bytes: []const u8) Key {
        const first = firstWord(bytes);
        const id = static_ids.get(bytes, first) orelse return .{ .static_bits = 0, .bytes = bytes, .word = first };
        return .{ .static_bits = (@as(usize, id) << 1) | 1, .bytes = bytes };
    }

    /// Whether this is one of `types`, each a listed type: a compare of ids.
    pub inline fn isOneOf(self: Key, comptime types: []const []const u8) bool {
        inline for (types) |name| {
            const bits = comptime listed: {
                @setEvalBranchQuota(10_000);
                for (static_types, 0..) |listed_name, i| if (std.mem.eql(u8, listed_name, name)) break :listed (i << 1) | 1;
                @compileError(name ++ " is not a listed type");
            };
            if (self.static_bits == bits) return true;
        }
        return false;
    }
};

/// A type's first 8 bytes as one little-endian word, zero past its end: two
/// strings of one length up to 8 bytes are equal exactly when their words
/// are.
fn firstWord(bytes: []const u8) u64 {
    const len = bytes.len;
    if (len >= 8) return std.mem.readInt(u64, bytes[0..8], .little);
    // Two loads that overlap where the length is between: a byte in both is
    // the same byte at the same place.
    if (len >= 4) {
        const low: u64 = std.mem.readInt(u32, bytes[0..4], .little);
        const high: u64 = std.mem.readInt(u32, bytes[len - 4 ..][0..4], .little);
        return low | high << @intCast((len - 4) * 8);
    }
    if (len == 0) return 0;
    return @as(u64, bytes[0]) | @as(u64, bytes[len >> 1]) << @intCast((len >> 1) * 8) | @as(u64, bytes[len - 1]) << @intCast((len - 1) * 8);
}

/// A type's last 8 bytes as one little-endian word, 0 for one of fewer than
/// 8, whose first word is all of it.
inline fn lastWord(bytes: []const u8) u64 {
    if (bytes.len < 8) return 0;
    return std.mem.readInt(u64, bytes[bytes.len - 8 ..][0..8], .little);
}

// ============================================================================
// Listeners
// ============================================================================

/// Whether a listener was added with addEventListener or is an event
/// handler's (HTML "activate an event handler").
pub const Kind = enum(u1) { listener, handler };

/// An event handler's value, kept in its listener (HTML 8.1.8.1 "event
/// handler": a value and a listener): null, a callback the binding converted
/// (`compiled`), or an internal raw uncompiled handler (`raw`). A
/// compilation that fails leaves the value null and the listener in place
/// ("This does not deactivate the event handler").
pub const HandlerValue = enum(u2) { none, compiled, raw };

/// A listener's id: from EventTarget's process-wide counter, from 1.
pub const Id = u54;

/// The highest id a listener can have.
pub const max_id = std.math.maxInt(Id);

/// Whether a listener's callback is a script's own function or object, made in
/// its callback context's realm: then the callback's realm - which DOM inner
/// invoke asks before every call - is `Listener.context`, with nothing looked
/// up (lane evt657 round 4, GitHub #657). An engine that knows says so of a
/// function as the callback is kept (engine.keepCallbackInterface:
/// `script_function`); else it is found once, before the listener's first
/// call. It cannot change: the callback is this one object for the listener's
/// life (an event handler's new value starts at `unknown` again), and the realm
/// of a function or an ordinary object, and whether it is callable, are fixed
/// when it is made (ECMA-262 OrdinaryFunctionCreate, MakeBasicObject).
pub const ScriptCallback = enum(u2) {
    /// Not asked yet.
    unknown,
    /// A function whose code is a script's (engine.isScriptFunction: not a
    /// bound function, a proxy, a built-in function or a platform object's
    /// operation - another window's postMessage), made in the realm
    /// `Listener.context` names.
    of_context,
    /// An ordinary object made in that realm, called through its handleEvent
    /// (engine.isScriptObject: no proxy, no platform object).
    object_of_context,
    /// Anything else: a function or an object of another realm, the kinds
    /// above. Its realm is looked up at each call.
    other,
};

pub const Bits = packed struct(u64) {
    /// Unique in the process, and increasing along a list: a listener is
    /// appended with the next id, and nothing is ever inserted before
    /// another. An event handler's listener keeps its id while its value is
    /// replaced; a handler deactivated and activated again is a new listener
    /// with a new id.
    id: Id,
    /// capture (a boolean, initially false)
    capture: bool = false,
    /// passive, resolved when the listener is added ("add an event
    /// listener" step 4 sets the default passive value).
    passive: bool = false,
    /// once (a boolean, initially false)
    once: bool = false,
    kind: Kind = .listener,
    /// An event handler's value (`kind` handler only).
    value: HandlerValue = .none,
    /// A signal holds abort steps naming this listener ("add an event
    /// listener" step 6): its owner takes them off the signal when the
    /// listener leaves the list, however it leaves (EventTarget's signal
    /// records, lane leak3). A bit here, not the signal: most listeners
    /// have none.
    abort_steps: bool = false,
    /// `Listener.object` is an engine.TracedHold's handle - traced from the
    /// target at collection time (refcount step 8: its anchor's or the
    /// walk's trace_held_nodes) - not a strong hold. A realm's global and a
    /// lazily made entry keep strong holds (EventTarget's `Kept`).
    traced: bool = false,
    /// A listener's callback, or an event handler's compiled value.
    script: ScriptCallback = .unknown,
};

/// One event listener (DOM 2.7), 32 bytes, BY VALUE: what the list hands
/// out is a copy, so no reader holds a pointer into storage that moves.
///
/// Its signal is not kept: only "add an event listener" reads it (step 6
/// gives the signal abort steps naming the listener's id; `Bits.abort_steps`
/// says it did, so the steps can leave the signal with the listener). Its removed flag
/// is not kept either: a listener the spec removes leaves the list at once,
/// and dispatch's clone (`Cursor`) holds only listeners still in it - the
/// two ways the spec's "whose removed is false" is read.
pub const Listener = struct {
    type: EventType,
    /// A listener's callback (DOM: "callback (null or an EventListener
    /// object)"): the engine handle of the callback interface's object, an
    /// owned hold - a traced one when `bits.traced` (engine.TracedHold), a
    /// strong one otherwise - null when the binding's value had no object.
    /// An event handler's value: the compiled function's handle (`compiled`,
    /// held the same way), the `RawHandler` (`raw`), or null.
    object: ?*anyopaque,
    /// The callback context (WebIDL 3.2.16, 3.2.19) of `object`'s value.
    context: ?runtime.Context,
    bits: Bits,

    /// Whether an event of type `key` calls it in the capturing pass of its
    /// path or, `capture` false, in the bubbling one: DOM inner invoke's
    /// steps 2.1, 2.3 and 2.4. Neither its type nor its capture ever changes.
    pub inline fn isCalled(self: *const Listener, key: Key, capture: bool) bool {
        return self.type.matches(key) and self.bits.capture == capture;
    }

    /// The raw uncompiled handler a `raw` event handler keeps.
    pub fn rawHandler(self: Listener) ?*RawHandler {
        if (self.bits.kind != .handler or self.bits.value != .raw) return null;
        return @ptrCast(@alignCast(self.object.?));
    }
};

comptime {
    if (@sizeOf(Listener) != 32) @compileError(std.fmt.comptimePrint("a listener grew past 32 bytes: {d}", .{@sizeOf(Listener)}));
}

/// HTML's internal raw uncompiled handler, kept by an event handler's
/// listener (`HandlerValue.raw`): its body and its location, in one block.
/// The body is kept rather than re-read from the content attribute: CSP may
/// reject a replacement, and a body or frameset element's Window handler
/// outlives the element (dom.event_handlers.RawSource).
pub const RawHandler = extern struct {
    body_len: u32,
    url_len: u32,
    lineno: u32,
    _pad: u32 = 0,

    pub fn create(allocator: std.mem.Allocator, raw: RawSource) error{OutOfMemory}!*RawHandler {
        const body_len = std.math.cast(u32, raw.body.len) orelse return error.OutOfMemory;
        const url_len = std.math.cast(u32, raw.url.len) orelse return error.OutOfMemory;
        const block = try allocator.alignedAlloc(u8, .of(RawHandler), @sizeOf(RawHandler) + raw.body.len + raw.url.len);
        const self: *RawHandler = @ptrCast(block.ptr);
        self.* = .{ .body_len = body_len, .url_len = url_len, .lineno = raw.lineno };
        @memcpy(block[@sizeOf(RawHandler)..][0..raw.body.len], raw.body);
        @memcpy(block[@sizeOf(RawHandler) + raw.body.len ..][0..raw.url.len], raw.url);
        return self;
    }

    pub fn destroy(self: *RawHandler, allocator: std.mem.Allocator) void {
        const base: [*]align(@alignOf(RawHandler)) u8 = @ptrCast(self);
        allocator.free(base[0 .. @sizeOf(RawHandler) + self.body_len + self.url_len]);
    }

    /// Its body and location, BORROWED from the block.
    pub fn source(self: *const RawHandler) RawSource {
        const base: [*]const u8 = @ptrCast(self);
        const body = base[@sizeOf(RawHandler)..][0..self.body_len];
        return .{ .body = body, .url = base[@sizeOf(RawHandler) + self.body_len ..][0..self.url_len], .lineno = self.lineno };
    }
};

// ============================================================================
// The list
// ============================================================================

/// The block: this header, then `capacity` listeners. Named outside this
/// file only as the address a `List` is (a node keeps its list's in a slot
/// of its rare block: dom.node_rare_data's `event_listeners`).
pub const Header = packed struct(u64) {
    len: u32,
    capacity: u31,
    /// The target's owner hears every change of the list
    /// (dom.event_listener_changes.watch). In the block, not in every
    /// target: an owner that asks makes the block (lesson
    /// architecture-keep-while-listening-needs-the-listener-list-to-tell-its-owner.md).
    watched: bool,
};

const block_align: std.mem.Alignment = .of(Listener);

comptime {
    if (@sizeOf(Header) % @alignOf(Listener) != 0) @compileError("listeners after the header would be misaligned");
}

/// A target's event listener list: null until its first listener, event
/// handler or watching owner. 8 bytes.
pub const List = struct {
    header: ?*Header = null,

    fn entries(header: *Header) [*]Listener {
        const base: [*]align(@alignOf(Listener)) u8 = @ptrCast(@alignCast(header));
        return @ptrCast(@alignCast(base + @sizeOf(Header)));
    }

    fn blockBytes(capacity: usize) usize {
        return @sizeOf(Header) + capacity * @sizeOf(Listener);
    }

    fn block(header: *Header) []align(@alignOf(Listener)) u8 {
        const base: [*]align(@alignOf(Listener)) u8 = @ptrCast(@alignCast(header));
        return base[0..blockBytes(header.capacity)];
    }

    /// How many listeners it holds.
    pub fn len(self: List) usize {
        const header = self.header orelse return 0;
        return header.len;
    }

    /// The listeners, BORROWED: valid until the list next changes, so never
    /// across a call that can run script or change it - scan, then act.
    pub fn view(self: List) []const Listener {
        const header = self.header orelse return &.{};
        return entries(header)[0..header.len];
    }

    /// The listener at `index`, by value.
    pub fn at(self: List, index: usize) Listener {
        return self.view()[index];
    }

    /// The bytes the list has allocated (its block), for measurements.
    pub fn allocatedBytes(self: List) usize {
        const header = self.header orelse return 0;
        return blockBytes(header.capacity);
    }

    pub fn watched(self: List) bool {
        const header = self.header orelse return false;
        return header.watched;
    }

    /// Mark the list watched, making its block (with room for nothing) if
    /// the target has none yet.
    pub fn watch(self: *List, allocator: std.mem.Allocator) error{OutOfMemory}!void {
        if (self.header == null) try self.grow(allocator, 0);
        self.header.?.watched = true;
    }

    /// Whether the block has room for `count` more listeners now: then
    /// `ensureUnusedCapacity` would change nothing, and a holder that keeps
    /// the list's address elsewhere (a node's rare block) has nothing to
    /// write back.
    pub fn hasUnusedCapacity(self: List, count: usize) bool {
        const header = self.header orelse return false;
        return @as(usize, header.len) + count <= header.capacity;
    }

    /// Room for `count` more listeners, so that the appends after it cannot
    /// fail (a step that must change nothing when it fails makes room first).
    pub fn ensureUnusedCapacity(self: *List, allocator: std.mem.Allocator, count: usize) error{OutOfMemory}!void {
        const length = self.len();
        const capacity: usize = if (self.header) |header| header.capacity else 0;
        if (length + count <= capacity and self.header != null) return;
        // The first listener's block holds exactly one (most targets that
        // have one have only one); after that, double.
        var wanted: usize = if (capacity == 0) 1 else capacity * 2;
        while (wanted < length + count) wanted *= 2;
        try self.grow(allocator, wanted);
    }

    fn grow(self: *List, allocator: std.mem.Allocator, capacity: usize) error{OutOfMemory}!void {
        const new_capacity = std.math.cast(u31, capacity) orelse return error.OutOfMemory;
        if (self.header) |header| {
            const moved = try allocator.realloc(block(header), blockBytes(capacity));
            const new_header: *Header = @ptrCast(moved.ptr);
            new_header.capacity = new_capacity;
            self.header = new_header;
            return;
        }
        const made = try allocator.alignedAlloc(u8, block_align, blockBytes(capacity));
        const header: *Header = @ptrCast(made.ptr);
        header.* = .{ .len = 0, .capacity = new_capacity, .watched = false };
        self.header = header;
    }

    /// Append `listener`, whose id must be greater than every id in the list.
    pub fn append(self: *List, allocator: std.mem.Allocator, listener: Listener) error{OutOfMemory}!void {
        try self.ensureUnusedCapacity(allocator, 1);
        self.appendAssumeCapacity(listener);
    }

    pub fn appendAssumeCapacity(self: *List, listener: Listener) void {
        const header = self.header.?;
        if (builtin.mode == .debug) {
            invariant.assert(header.len < header.capacity, @src());
            if (header.len > 0) invariant.assert(entries(header)[header.len - 1].bits.id < listener.bits.id, @src());
        }
        entries(header)[header.len] = listener;
        header.len += 1;
    }

    /// Take the listener at `index` out of the list, keeping the order of
    /// the rest. Returns it, BY VALUE: what it owns is the caller's.
    pub fn removeAt(self: *List, index: usize) Listener {
        const header = self.header.?;
        const items = entries(header)[0..header.len];
        const removed = items[index];
        std.mem.copyForwards(Listener, items[index .. items.len - 1], items[index + 1 ..]);
        header.len -= 1;
        return removed;
    }

    /// Replace what the listener at `index` keeps (an event handler's new
    /// value), keeping its place and its id. Returns the old one, BY VALUE.
    pub fn replaceAt(self: *List, index: usize, listener: Listener) Listener {
        const header = self.header.?;
        const slot = &entries(header)[index];
        if (builtin.mode == .debug) invariant.assert(slot.bits.id == listener.bits.id, @src());
        const old = slot.*;
        slot.* = listener;
        return old;
    }

    /// Record what the callback of the listener visited last - `next`'s last
    /// answer, with nothing run since - is (`Bits.script`).
    pub fn setScriptCallback(self: List, cursor: Cursor, id: Id, script: ScriptCallback) void {
        const header = self.header orelse return;
        if (cursor.index == 0 or cursor.index > header.len) return;
        const listener = &entries(header)[cursor.index - 1];
        if (listener.bits.id == id) listener.bits.script = script;
    }

    /// Forget every listener, keeping the block (its owner has released
    /// what they owned).
    pub fn clearRetainingCapacity(self: *List) void {
        const header = self.header orelse return;
        header.len = 0;
    }

    /// Free the block. What its listeners own must have been released.
    pub fn deinit(self: *List, allocator: std.mem.Allocator) void {
        const header = self.header orelse return;
        allocator.free(block(header));
        self.header = null;
    }

    /// The index of the listener whose id is `id`, if it is still in the
    /// list: ids increase along it, so a binary search.
    pub fn indexOfId(self: List, id: Id) ?usize {
        if (id == 0) return null;
        return firstAfter(self.view(), id - 1, id);
    }

    /// The index of the first listener whose id is greater than `after`,
    /// if that id is at most `limit`.
    fn firstAfter(items: []const Listener, after: Id, limit: Id) ?usize {
        var low: usize = 0;
        var high: usize = items.len;
        while (low < high) {
            const mid = low + (high - low) / 2;
            if (items[mid].bits.id <= after) low = mid + 1 else high = mid;
        }
        if (low == items.len or items[low].bits.id > limit) return null;
        return low;
    }

    /// The event handler listener of the type `key` was made for, if one is
    /// activated (an event handler map has one handler per name, and Crane
    /// keys handlers by their event type).
    pub fn indexOfHandler(self: List, key: Key) ?usize {
        for (self.view(), 0..) |listener, i| {
            if (listener.bits.kind == .handler and listener.type.matches(key)) return i;
        }
        return null;
    }

    /// DOM 2.9 "invoke" step 8: "Let listeners be a clone of event's
    /// currentTarget attribute value's event listener list", without
    /// copying it. The clone is every listener in the list now: ids increase
    /// along the list, so it is the listeners whose id is at most the last
    /// one's. Walking it with `next`, a listener appended after the clone was
    /// taken has a greater id and is never reached; one removed has left the
    /// list and is never reached - the spec's "whose removed is false",
    /// since a clone's listener is the same struct the list holds; one whose
    /// handler value was replaced is the same listener, reached once. Null
    /// for a list with no listener.
    ///
    /// The browsers copy: Blink a `HeapVector<Member<RegisteredEventListener>,
    /// 1>` per dispatch (EventTarget::FireEventListeners, "Calling
    /// FireEventListener causes a clone of listeners_vector"), WebKit a
    /// `Vector<Ref<RegisteredEventListener>, 1>` ("Intentionally creates a
    /// copy of the listeners vector to avoid event listeners added after this
    /// point from being run"), Servo its `Vec` of `Rc`s; each copy holds the
    /// listeners by reference so a removal's flag is seen. Gecko copies
    /// nothing: it walks the live array with an end-limited observer iterator
    /// (`HandleEventWithListenerArray`, `aListeners->EndLimitedRange()`),
    /// which removals adjust. This is Gecko's walk, with the list's
    /// increasing ids in place of a registered iterator: nothing is copied
    /// and nothing registered, and a list that moves (it grows by
    /// reallocation) or shifts under a callback is found again by id.
    pub fn clone(self: List) ?Cursor {
        const items = self.view();
        if (items.len == 0) return null;
        return .{ .limit = items[items.len - 1].bits.id };
    }

    /// What of the clone an event of type `key` calls in one pass of its path
    /// (`Listener.isCalled`), found before any of it runs: the first listener,
    /// and a cursor at it whose limit is the last. A listener's type and
    /// capture never change, so no callback can add one to them - it can only
    /// remove one the walk has not reached, which `nextCalled` then does not
    /// find. The scan runs from each end and reads no listener twice.
    ///
    /// The browsers clone or walk every listener of the type, both passes'
    /// (`clone`), and Blink and WebKit choose by the pass inside the loop, as
    /// Crane did: the published dispatch row's targets have one listener for
    /// each pass, and each walk came back to the list for the other pass's
    /// (lane evt657 round 9, GitHub #657).
    pub fn calls(self: List, key: Key, capture: bool) Calls {
        const items = self.view();
        var of_type = false;
        for (items, 0..) |*item, index| {
            if (!item.type.matches(key)) continue;
            of_type = true;
            if (item.bits.capture != capture) continue;
            var last = items.len - 1;
            while (last > index and !items[last].isCalled(key, capture)) last -= 1;
            return .{
                .first = item,
                .of_type = true,
                .cursor = .{ .index = index + 1, .last = item.bits.id, .limit = items[last].bits.id },
            };
        }
        return .{ .first = null, .of_type = of_type, .cursor = .{ .limit = 0 } };
    }

    /// The next listener to call of the walk `cursor` is on (`calls`), or
    /// null for none. Reads the list as it is now, as `next`.
    pub inline fn nextCalled(self: List, cursor: *Cursor, key: Key, capture: bool) ?*const Listener {
        while (self.next(cursor)) |listener| if (listener.isCalled(key, capture)) return listener;
        return null;
    }

    /// The next listener of the clone `cursor` walks, or null at its end.
    /// Reads the list as it is now: the caller may have run script since the
    /// last call. BORROWED: in place, valid until the list next changes - the
    /// caller tells a listener's type and phase through it, and copies one it
    /// calls before anything can run.
    pub inline fn next(self: List, cursor: *Cursor) ?*const Listener {
        const items = self.view();
        const index = cursor.index;
        // Nothing visited yet is the list's first listener (its id is above
        // 0). Otherwise the list may have shifted under the walk - a listener
        // at or before the last one visited was removed: the place is found
        // again by id.
        if (index != 0 and (index > items.len or items[index - 1].bits.id != cursor.last)) return nextById(items, cursor);
        if (index == items.len or items[index].bits.id > cursor.limit) return null;
        return cursor.visit(items, index);
    }

    fn nextById(items: []const Listener, cursor: *Cursor) ?*const Listener {
        @branchHint(.cold);
        return cursor.visit(items, firstAfter(items, cursor.last, cursor.limit) orelse return null);
    }
};

/// Debug builds: what dispatch's fast paths did, per Browser (lane evt657,
/// GitHub #657, round 3) - a BrowserScope supplement the tests read
/// (`BrowserScope.existing`) to see that a fast path engaged. Outside Debug
/// it has no fields, and `count` compiles to nothing: no build but Debug
/// makes the supplement, reads the scope or touches a counter.
pub const DispatchCounts = struct {
    counts: if (builtin.mode == .debug) Fields else void = if (builtin.mode == .debug) .{} else {},

    pub const Fields = struct {
        /// Path items invoke visited with no listener and no local step:
        /// returned from before currentTarget and inner invoke.
        listless_visits: std.atomic.Value(u64) = .init(0),
        /// A listener's callback realm asked of the engine: once per
        /// listener for a script function of its callback context's realm
        /// (`ScriptCallback`), at every call for any other.
        listener_realm_lookups: std.atomic.Value(u64) = .init(0),
        /// Listeners whose owned type was told apart from the event's by its
        /// length and first word, with no byte compare.
        type_word_rejects: std.atomic.Value(u64) = .init(0),
        /// Reads of a target's list by a dispatch: at the visit, and after a
        /// callback.
        list_reads: std.atomic.Value(u64) = .init(0),
        /// Listener calls that asked Long Animation Frames for an entry point
        /// (dom.script_timing.recordTimingInfoForEventListener): none that
        /// script of the listener's realm made.
        listener_entry_points: std.atomic.Value(u64) = .init(0),
        /// Dispatches that asked whether script's own frame keeps the event's
        /// wrapper (dom.event_dispatch.ActiveDispatch.event_kept).
        keeper_questions: std.atomic.Value(u64) = .init(0),
    };

    pub const Counter = enum { listless_visits, listener_realm_lookups, type_word_rejects, list_reads, listener_entry_points, keeper_questions };

    pub fn init(_: std.mem.Allocator) DispatchCounts {
        return .{};
    }

    pub fn deinit(_: *DispatchCounts) void {}

    /// Count one `counter` for `instance`'s Browser. Debug builds only.
    pub inline fn count(instance: *const runtime.Instance, comptime counter: Counter) void {
        if (comptime builtin.mode == .debug) countIn(instance.ctx, counter);
    }

    /// `count` for `realm`'s Browser (none for a null realm).
    pub inline fn countIn(realm: ?runtime.Context, comptime counter: Counter) void {
        if (comptime builtin.mode == .debug) {
            const scope = (realm orelse return).browser_scope orelse return;
            const self = scope.of(DispatchCounts) catch return;
            _ = @field(self.counts, @tagName(counter)).fetchAdd(1, .monotonic);
        }
    }

    /// `scope`'s count of `counter` (0 when none was made). Debug builds only.
    pub fn read(scope: *runtime.BrowserScope, comptime counter: Counter) u64 {
        if (comptime builtin.mode == .debug) {
            const self = scope.existing(DispatchCounts) orelse return 0;
            return @field(self.counts, @tagName(counter)).load(.monotonic);
        }
        return 0;
    }
};

comptime {
    // Outside Debug the counters are nothing ([ruling evt657-11]).
    if (builtin.mode != .debug and @sizeOf(DispatchCounts) != 0) @compileError("DispatchCounts must be empty outside Debug");
}

/// A walk over a list's clone (`List.clone`): where it is, and where the
/// clone ends.
pub const Cursor = struct {
    /// One past the listener visited last, when the list has not shifted.
    index: usize = 0,
    /// The id of the listener visited last; 0 (and `index` 0) before the
    /// first.
    last: Id = 0,
    /// The clone's last listener's id.
    limit: Id,

    /// Whether the listener visited last is the clone's last one: nothing is
    /// left to walk, whatever the list holds now.
    pub inline fn atEnd(self: Cursor) bool {
        return self.last == self.limit;
    }

    inline fn visit(self: *Cursor, items: []const Listener, index: usize) *const Listener {
        const listener = &items[index];
        self.index = index + 1;
        self.last = listener.bits.id;
        return listener;
    }
};

/// What of a target's clone an event calls in one pass (`List.calls`).
pub const Calls = struct {
    /// The first listener to call, BORROWED in place until the list next
    /// changes; null when the pass calls none.
    first: ?*const Listener,
    /// Whether the clone holds a listener of the type, whatever its pass:
    /// inner invoke's `found` (step 2.2), which "invoke" step 11 reads.
    of_type: bool,
    /// At `first`; its limit is the last listener to call.
    cursor: Cursor,
};

comptime {
    if (@sizeOf(List) != 8) @compileError("an event listener list is one pointer");
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

fn testListener(id: Id, @"type": EventType) Listener {
    return .{ .type = @"type", .object = @ptrFromInt(id * 16), .context = null, .bits = .{ .id = id } };
}

fn ids(list: List, buffer: []Id) []Id {
    for (list.view(), 0..) |listener, i| buffer[i] = listener.bits.id;
    return buffer[0..list.len()];
}

test "a listed type is an id and costs nothing; any other is an owned copy" {
    const click = try EventType.init(testing.allocator, "click");
    try testing.expect(click.bits & 1 == 1);
    try testing.expectEqualStrings("click", click.slice());
    click.deinit(testing.allocator);

    const custom = try EventType.init(testing.allocator, "my-event");
    defer custom.deinit(testing.allocator);
    try testing.expect(custom.bits & 1 == 0);
    try testing.expectEqualStrings("my-event", custom.slice());

    try testing.expect(click.matches(Key.of("click")));
    try testing.expect(!click.matches(Key.of("Click")));
    try testing.expect(!click.matches(Key.of("my-event")));
    try testing.expect(custom.matches(Key.of("my-event")));
    try testing.expect(!custom.matches(Key.of("my-even")));
    try testing.expect(!custom.matches(Key.of("click")));

    const again = try EventType.init(testing.allocator, "my-event");
    defer again.deinit(testing.allocator);
    try testing.expect(custom.eql(again));
    try testing.expect(!custom.eql(click));

    // The empty string is a type too.
    const empty = try EventType.init(testing.allocator, "");
    defer empty.deinit(testing.allocator);
    try testing.expect(empty.matches(Key.of("")));
    try testing.expectEqualStrings("", empty.slice());
}

test "a key is one of the listed types it is asked about, and of no other" {
    try testing.expect(Key.of("wheel").isOneOf(&.{ "touchstart", "wheel" }));
    try testing.expect(!Key.of("click").isOneOf(&.{ "touchstart", "wheel" }));
    try testing.expect(!Key.of("Wheel").isOneOf(&.{ "touchstart", "wheel" }));
    try testing.expect(!Key.of("").isOneOf(&.{ "touchstart", "wheel" }));
}

test "the legacy mixed-case types are listed as they are spelled" {
    try testing.expect(Key.of("webkitAnimationEnd").static_bits != 0);
    try testing.expect(Key.of("webkitanimationend").static_bits == 0);
}

test "the type table answers every listed type by its index, and nothing one byte away from one" {
    // A look-up reads a slot or two; a table grown crowded is made larger.
    try testing.expect(static_ids.table.longest <= 4);
    var buffer: [64]u8 = undefined;
    for (static_types, 0..) |name, i| {
        const key = Key.of(name);
        try testing.expectEqual((i << 1) | 1, key.static_bits);
        try testing.expectEqualStrings(name, (EventType{ .bits = key.static_bits }).slice());
        @memcpy(buffer[0..name.len], name);
        // Each byte changed, one more, one fewer.
        for (0..name.len) |at| {
            buffer[at] ^= 0x80;
            defer buffer[at] ^= 0x80;
            try testing.expectEqual(@as(usize, 0), Key.of(buffer[0..name.len]).static_bits);
        }
        buffer[name.len] = 0;
        try testing.expectEqual(@as(usize, 0), Key.of(buffer[0 .. name.len + 1]).static_bits);
        const shorter = Key.of(name[0 .. name.len - 1]);
        if (shorter.static_bits != 0) try testing.expectEqualStrings(name[0 .. name.len - 1], (EventType{ .bits = shorter.static_bits }).slice());
    }
    try testing.expectEqual(@as(usize, 0), Key.of("").static_bits);
}

test "two types of one hash are two types: the whole string is compared, not its hash" {
    const allocator = testing.allocator;
    const slotFor = struct {
        fn of(name: []const u8) usize {
            return static_ids.slotOf(name.len, firstWord(name), lastWord(name));
        }
    }.of;
    // One length, one first word and one last word - so one hash - and only
    // the bytes between them differ: 9 to 15 of 23.
    const listed = "securitypolicyviolation";
    const other = "securityPOLICYviolation";
    try testing.expectEqual(listed.len, other.len);
    try testing.expectEqual(firstWord(listed), firstWord(other));
    try testing.expectEqual(lastWord(listed), lastWord(other));
    try testing.expectEqual(slotFor(listed), slotFor(other));
    const listed_key = Key.of(listed);
    const other_key = Key.of(other);
    try testing.expect(listed_key.static_bits != 0);
    try testing.expectEqual(@as(usize, 0), other_key.static_bits);

    // Listeners of the two, one more of the second's hash that is neither,
    // and an event of each: a listener hears its own type alone.
    const third = "securityPolicYviolation";
    try testing.expectEqual(slotFor(listed), slotFor(third));
    const names = [_][]const u8{ listed, other, third };
    for (names, 0..) |kept, i| {
        const kept_type = try EventType.init(allocator, kept);
        defer kept_type.deinit(allocator);
        try testing.expectEqualStrings(kept, kept_type.slice());
        for (names, 0..) |fired, j| {
            try testing.expectEqual(i == j, kept_type.matches(.of(fired)));
            const fired_type = try EventType.init(allocator, fired);
            defer fired_type.deinit(allocator);
            try testing.expectEqual(i == j, kept_type.eql(fired_type));
        }
    }

    // Listed types that start at one slot with different words: each is
    // found, past the other.
    var shared: usize = 0;
    for (static_types, 0..) |name, i| {
        for (static_types[0..i], 0..) |earlier, j| {
            if (slotFor(earlier) != slotFor(name)) continue;
            shared += 1;
            try testing.expectEqual((i << 1) | 1, Key.of(name).static_bits);
            try testing.expectEqual((j << 1) | 1, Key.of(earlier).static_bits);
        }
    }
    try testing.expect(shared > 0);
}

test "a type's first word is its first 8 bytes, zero past its end, at every length" {
    const text = "abcdefghij";
    for (0..text.len + 1) |len| {
        var word: [8]u8 = @splat(0);
        const n = @min(len, 8);
        @memcpy(word[0..n], text[0..n]);
        try testing.expectEqual(std.mem.readInt(u64, &word, .little), firstWord(text[0..len]));
    }
}

test "a list is one pointer; an empty list has no block; the first listener's block holds exactly one" {
    try testing.expectEqual(@as(usize, 8), @sizeOf(List));
    try testing.expectEqual(@as(usize, 32), @sizeOf(Listener));
    var list: List = .{};
    try testing.expectEqual(@as(usize, 0), list.allocatedBytes());
    try testing.expect(list.clone() == null);

    try list.append(testing.allocator, testListener(1, try EventType.init(testing.allocator, "click")));
    defer list.deinit(testing.allocator);
    // The header and one listener: 40 bytes (a 48-byte malloc class).
    try testing.expectEqual(@as(usize, 40), list.allocatedBytes());
    try list.append(testing.allocator, testListener(2, try EventType.init(testing.allocator, "click")));
    try testing.expectEqual(@as(usize, 8 + 2 * 32), list.allocatedBytes());
    try list.append(testing.allocator, testListener(3, try EventType.init(testing.allocator, "click")));
    try testing.expectEqual(@as(usize, 8 + 4 * 32), list.allocatedBytes());
}

test "watching makes a block with room for nothing, and the first listener grows it to one" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    try testing.expect(!list.watched());
    try list.watch(testing.allocator);
    try testing.expect(list.watched());
    try testing.expectEqual(@as(usize, 8), list.allocatedBytes());
    try list.append(testing.allocator, testListener(5, try EventType.init(testing.allocator, "change")));
    try testing.expect(list.watched());
    try testing.expectEqual(@as(usize, 40), list.allocatedBytes());
}

test "removeAt keeps the order of the rest; indexOfId finds by id" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    for (1..7) |id| try list.append(testing.allocator, testListener(@intCast(id * 10), try EventType.init(testing.allocator, "click")));
    var buffer: [8]Id = undefined;
    _ = list.removeAt(2);
    try testing.expectEqualSlices(Id, &.{ 10, 20, 40, 50, 60 }, ids(list, &buffer));
    try testing.expectEqual(@as(?usize, 2), list.indexOfId(40));
    try testing.expectEqual(@as(?usize, null), list.indexOfId(30));
    try testing.expectEqual(@as(?usize, 4), list.indexOfId(60));
    try testing.expectEqual(@as(?usize, null), list.indexOfId(70));
    try testing.expectEqual(@as(?usize, 0), list.indexOfId(10));
}

test "the clone visits the listeners present when it was taken, in order, and none appended after" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    for (1..4) |id| try list.append(testing.allocator, testListener(@intCast(id), try EventType.init(testing.allocator, "click")));
    var cursor = list.clone().?;
    try testing.expectEqual(@as(Id, 1), list.next(&cursor).?.bits.id);
    // Appended during the walk - the list reallocates and moves.
    for (4..20) |id| try list.append(testing.allocator, testListener(@intCast(id), try EventType.init(testing.allocator, "click")));
    try testing.expectEqual(@as(Id, 2), list.next(&cursor).?.bits.id);
    try testing.expectEqual(@as(Id, 3), list.next(&cursor).?.bits.id);
    try testing.expect(list.next(&cursor) == null);
    try testing.expect(list.next(&cursor) == null);
}

test "the clone skips a listener removed before it is reached, and survives the removal of the one it is on" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    for (1..7) |id| try list.append(testing.allocator, testListener(@intCast(id), try EventType.init(testing.allocator, "click")));
    var cursor = list.clone().?;
    try testing.expectEqual(@as(Id, 1), list.next(&cursor).?.bits.id);
    try testing.expectEqual(@as(Id, 2), list.next(&cursor).?.bits.id);
    // The current one (a once listener, or one removing itself) and one ahead.
    _ = list.removeAt(list.indexOfId(2).?);
    _ = list.removeAt(list.indexOfId(4).?);
    try testing.expectEqual(@as(Id, 3), list.next(&cursor).?.bits.id);
    // One behind: the list shifts left under the walk.
    _ = list.removeAt(list.indexOfId(1).?);
    try testing.expectEqual(@as(Id, 5), list.next(&cursor).?.bits.id);
    // Removed and appended again: a new listener, past the clone.
    _ = list.removeAt(list.indexOfId(6).?);
    try list.append(testing.allocator, testListener(7, try EventType.init(testing.allocator, "click")));
    try testing.expect(list.next(&cursor) == null);
}

test "the clone ends when every listener is removed under it, and a list refilled after is new" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    for (1..4) |id| try list.append(testing.allocator, testListener(@intCast(id), try EventType.init(testing.allocator, "click")));
    var cursor = list.clone().?;
    _ = list.next(&cursor).?;
    list.clearRetainingCapacity();
    try testing.expect(list.next(&cursor) == null);
    try list.append(testing.allocator, testListener(8, try EventType.init(testing.allocator, "click")));
    try testing.expect(list.next(&cursor) == null);
}

test "what a pass calls is found from both ends: the first listener, the last one, and whether any is of the type" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    const ping = try EventType.init(testing.allocator, "ping");
    const pong = try EventType.init(testing.allocator, "pong");
    defer ping.deinit(testing.allocator);
    defer pong.deinit(testing.allocator);
    const key: Key = .of("ping");
    try testing.expectEqual(Calls{ .first = null, .of_type = false, .cursor = .{ .limit = 0 } }, list.calls(key, true));
    // capture: 1 and 4; bubble: 2 and 5; another type: 3 and 6.
    for ([_]struct { EventType, bool }{ .{ ping, true }, .{ ping, false }, .{ pong, true }, .{ ping, true }, .{ ping, false }, .{ pong, false } }, 1..) |listener, id| {
        var added = testListener(@intCast(id), listener[0]);
        added.bits.capture = listener[1];
        try list.append(testing.allocator, added);
    }
    for ([_]struct { bool, Id, Id }{ .{ true, 1, 4 }, .{ false, 2, 5 } }) |pass| {
        const found = list.calls(key, pass[0]);
        var cursor = found.cursor;
        try testing.expect(found.of_type);
        try testing.expectEqual(pass[1], found.first.?.bits.id);
        try testing.expect(!cursor.atEnd());
        try testing.expectEqual(pass[2], list.nextCalled(&cursor, key, pass[0]).?.bits.id);
        try testing.expect(cursor.atEnd());
        try testing.expect(list.nextCalled(&cursor, key, pass[0]) == null);
    }
    // Of the type, but none for this pass.
    _ = list.removeAt(list.indexOfId(4).?);
    _ = list.removeAt(list.indexOfId(1).?);
    try testing.expectEqual(Calls{ .first = null, .of_type = true, .cursor = .{ .limit = 0 } }, list.calls(key, true));
    // The last one to call leaves before the walk reaches it: the walk ends
    // without it, and does not go on to one added since.
    const found = list.calls(key, false);
    var cursor = found.cursor;
    _ = list.removeAt(list.indexOfId(5).?);
    try list.append(testing.allocator, testListener(7, ping));
    try testing.expect(!cursor.atEnd());
    try testing.expect(list.nextCalled(&cursor, key, false) == null);
}

test "an event handler's listener keeps its place and id when its value is replaced" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    try list.append(testing.allocator, testListener(1, try EventType.init(testing.allocator, "click")));
    var handler = testListener(2, try EventType.init(testing.allocator, "click"));
    handler.bits.kind = .handler;
    handler.bits.value = .compiled;
    try list.append(testing.allocator, handler);
    try list.append(testing.allocator, testListener(3, try EventType.init(testing.allocator, "click")));
    const index = list.indexOfHandler(Key.of("click")).?;
    try testing.expectEqual(@as(usize, 1), index);
    try testing.expectEqual(@as(?usize, null), list.indexOfHandler(Key.of("input")));
    var replacement = handler;
    replacement.object = @ptrFromInt(0x1230);
    var cursor = list.clone().?;
    _ = list.next(&cursor).?;
    const old = list.replaceAt(index, replacement);
    try testing.expectEqual(handler.object, old.object);
    const reached = list.next(&cursor).?;
    try testing.expectEqual(@as(Id, 2), reached.bits.id);
    try testing.expectEqual(replacement.object, reached.object);
}

test "a raw handler keeps its body and location in one block" {
    const raw = try RawHandler.create(testing.allocator, .{ .body = "alert(1)", .url = "https://example.test/", .lineno = 7 });
    defer raw.destroy(testing.allocator);
    const source = raw.source();
    try testing.expectEqualStrings("alert(1)", source.body);
    try testing.expectEqualStrings("https://example.test/", source.url);
    try testing.expectEqual(@as(u32, 7), source.lineno);
}
