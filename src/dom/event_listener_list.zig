//! DOM 2.7 "event listener list": an EventTarget's listeners - its event
//! handlers' listeners among them - in ONE block made with the first one
//! (lane lis1, plan-v2 N5; tmp/redesign/nodedata/framework-pages.md finding 3).
//!
//! What a target keeps is `List`, one pointer (8 bytes): null for a target
//! that never had a listener, which is nearly every node. The block is a
//! small header and the listeners themselves, 32 bytes each, in the order
//! the spec gives them, every event type in the same array. (A target that
//! is no node, which is there to be listened to, has room for the first one
//! in itself: `List.beginIn`.)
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
//! A LONG list, one of more than 32, is also a hash table (`Index`; GitHub #891): what is asked of it - whether it has this
//! listener, which of its listeners an event of this type calls - takes the same steps whatever it holds. The three browsers go
//! over a type's listeners one by one, and over the types, so that the page that adds thousands to one target pays by the square of
//! their number; Blink's crash reports carry a target's count to look for such pages (event_listener_map.cc, crbug.com/1420890).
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

    /// The listed type `bytes` is, whose first and last word are `first` and
    /// `last` and whose look-up starts at `start` (`slotOf`); null for any
    /// other string.
    inline fn get(bytes: []const u8, first: u64, last: u64, start: usize) ?u16 {
        var at = start;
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
/// type in `static_types` (the low bit set); the type itself where it is no
/// longer than `most_in_place` ('ping', 'update': `is_in_place`); else the
/// address of an owned copy (`Custom`, 4-byte aligned, so both bits are
/// clear). Which representation a string gets depends only on the string, so
/// two types are the same string exactly when they are the same word or equal
/// copies.
pub const EventType = struct {
    bits: usize,

    /// Beside the length and, from the second byte on, the type's own bytes.
    /// Such a type had a block of its own, made for each listener and freed
    /// with it: 200 of the 3,500 instructions of an element's first listener
    /// for one, with the element (GitHub #947).
    const is_in_place: usize = 2;
    pub const most_in_place = @sizeOf(usize) - 1;

    /// The type of `len` bytes, `most_in_place` at most, that are `word`.
    inline fn inPlace(word: u64, len: usize) usize {
        return @as(usize, @intCast(word)) << 8 | len << 2 | is_in_place;
    }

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
        if (key.kept_bits != 0) return .{ .bits = key.kept_bits };
        const bytes = key.bytes;
        const len = std.math.cast(u32, bytes.len) orelse return error.OutOfMemory;
        const block = try allocator.alignedAlloc(u8, .of(Custom), @sizeOf(Custom) + bytes.len);
        const copy: *Custom = @ptrCast(block.ptr);
        copy.* = .{ .len = len, .word = key.word };
        @memcpy(block[@sizeOf(Custom)..], bytes);
        return .{ .bits = @intFromPtr(copy) };
    }

    /// Free an owned copy; most types have none.
    pub fn deinit(self: EventType, allocator: std.mem.Allocator) void {
        const copy = self.ownedCopy() orelse return;
        const base: [*]align(@alignOf(Custom)) u8 = @ptrCast(@constCast(copy));
        allocator.free(base[0 .. @sizeOf(Custom) + copy.len]);
    }

    fn ownedCopy(self: EventType) ?*const Custom {
        if (self.bits & (1 | is_in_place) != 0) return null;
        return @ptrFromInt(self.bits);
    }

    /// The type's string, BORROWED: static, the copy's (valid while the
    /// listener keeps it), or in `self`.
    pub fn slice(self: *const EventType) []const u8 {
        if (self.ownedCopy()) |owned| return owned.bytes();
        if (self.bits & 1 == 1) return static_types[self.bits >> 1];
        comptime std.debug.assert(builtin.cpu.arch.endian() == .little);
        return std.mem.asBytes(&self.bits)[1..][0 .. self.bits >> 2 & 7];
    }

    /// Whether this is the type `key` was looked up for.
    pub fn matches(self: EventType, key: Key) bool {
        if (key.kept_bits != 0) return self.bits == key.kept_bits;
        const owned = self.ownedCopy() orelse return false;
        // The length and the first word, then - past 8 bytes - the rest.
        if (owned.len != key.bytes.len or owned.word != key.word) return false;
        if (owned.len <= @sizeOf(u64)) return true;
        return std.mem.eql(u8, owned.bytes()[@sizeOf(u64)..], key.bytes[@sizeOf(u64)..]);
    }

    /// Whether two kept types are the same string.
    pub fn eql(self: EventType, other: EventType) bool {
        if (self.bits == other.bits) return true;
        const a = self.ownedCopy() orelse return false;
        const b = other.ownedCopy() orelse return false;
        return std.mem.eql(u8, a.bytes(), b.bytes());
    }

    /// The hash an index has of the type: its string's (`Key.hash`).
    fn hash(self: EventType) u32 {
        return typeHash(self.bits, if (self.ownedCopy()) |owned| owned.bytes() else null);
    }

    /// No type: what a listener that left a long list has at its place there (`List.removeAt`). It has no string, is no key's
    /// and owns nothing.
    const none: EventType = .{ .bits = std.math.maxInt(usize) };
};

/// The hash of a type that has no copy, by its bits, or of a copy's bytes: all of them, for types that begin alike are what a page
/// makes many of ('user-1', 'user-2').
fn typeHash(kept_bits: usize, copied: ?[]const u8) u32 {
    return spread(if (copied) |bytes| std.hash.Wyhash.hash(0, bytes) else kept_bits);
}

/// 32 bits that each bit of `value` had a part in, the first ones the most.
inline fn spread(value: u64) u32 {
    return @truncate((value *% 0x9E37_79B9_7F4A_7C15) >> 32);
}

/// A type looked up once - an event's, for a whole dispatch; an argument's,
/// for one call - and matched against kept types without copying or a
/// lookup per listener. `bytes` is BORROWED.
pub const Key = struct {
    /// The listed type's bits, or 0 for a type the table does not list.
    static_bits: usize,
    /// What a listener keeps of the type (`EventType.bits`) where that is no
    /// address: `static_bits`, or a short type itself. 0 for any other.
    kept_bits: usize,
    bytes: []const u8,
    /// For a type the table does not list, its first word (`firstWord`),
    /// which an owned copy keeps too; 0 otherwise.
    word: u64 = 0,
    /// What each of its listeners has of it (`Bits.tag`).
    tag: Tag,

    pub inline fn of(bytes: []const u8) Key {
        const first = firstWord(bytes);
        const last = lastWord(bytes);
        const slot = static_ids.slotOf(bytes.len, first, last);
        const tag: Tag = @intCast(slot >> (static_ids.slot_bits - @bitSizeOf(Tag)));
        const id = static_ids.get(bytes, first, last, slot) orelse return .{
            .static_bits = 0,
            .kept_bits = if (bytes.len <= EventType.most_in_place) EventType.inPlace(first, bytes.len) else 0,
            .bytes = bytes,
            .word = first,
            .tag = tag,
        };
        const bits = (@as(usize, id) << 1) | 1;
        return .{ .static_bits = bits, .kept_bits = bits, .bytes = bytes, .tag = tag };
    }

    /// The hash of the type, kept (`EventType.hash`) or asked about.
    fn hash(self: Key) u32 {
        return typeHash(self.kept_bits, if (self.kept_bits != 0) null else self.bytes);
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
/// ("This does not deactivate the event handler"). Or the listener is no event
/// handler's but the platform's own (`native`, `Native`).
pub const HandlerValue = enum(u2) { none, compiled, raw, native };

/// A listener that is the platform's own: what an SVG animation that begins
/// with a click hears the click by. It is called where a page's listener in its
/// place would be, and what stops that one - stopPropagation() on the way,
/// stopImmediatePropagation() of a listener before it - stops it: Blink's
/// NativeEventListener (core/dom/events/native_event_listener.h; WebKit has
/// EventListener::NativeEventListenerType, Gecko a listener of its system
/// group, which nothing stops).
///
/// It stands in the place of an event handler because the walk asks what an
/// event handler's value is before it calls one: a page's own listeners are
/// called without a question more. No page finds it, and no debugger.
///
/// `Listener.object` is its address. It is its maker's, who takes it out of the
/// list before it goes, unless the target has gone (dom.event_handlers.listen).
pub const Native = struct {
    heard: *const fn (self: *const Native, event: *runtime.Instance) void,
};

/// A listener's id: from EventTarget's process-wide counter, from 1.
pub const Id = u48;

/// Six bits of a type, from its length and its first and last eight bytes
/// (`Key.of`): of 64 other types, 63 have others.
pub const Tag = u6;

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
    /// Its type's (`Key.tag`): nearly every listener of another type is told
    /// from one that is searched for by this one word, and what its type is -
    /// a block of its own for a type the platform does not have - is not read
    /// (GitHub #873: an application's own object, whose twenty types an event
    /// was held against one by one, in both passes).
    tag: Tag,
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

    /// What one is searched for by before its type and its callback are looked at: the tag, capture and which of the two kinds.
    const told_by: u64 = @bitCast(Bits{ .id = 0, .tag = std.math.maxInt(Tag), .capture = true, .kind = .handler });

    comptime {
        if (@backingInt(Kind.listener) != 0 or @backingInt(HandlerValue.none) != 0 or @backingInt(ScriptCallback.unknown) != 0) @compileError("told_by has the bits of more than three fields");
    }

    /// Whether the two have those three alike: one compare.
    pub inline fn looksLike(self: Bits, other: Bits) bool {
        return (@as(u64, @bitCast(self)) ^ @as(u64, @bitCast(other))) & told_by == 0;
    }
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
    /// held the same way), the `RawHandler` (`raw`), or null. The `Native` of
    /// the platform's own.
    object: ?*anyopaque,
    /// The callback context (WebIDL 3.2.16, 3.2.19) of `object`'s value.
    context: ?runtime.Context,
    bits: Bits,

    /// Whether an event of type `key` calls it in the capturing pass of its
    /// path or, `capture` false, in the bubbling one: DOM inner invoke's
    /// steps 2.1, 2.3 and 2.4. Neither its type nor its capture ever changes.
    pub inline fn isCalled(self: *const Listener, key: Key, capture: bool) bool {
        return self.isOfType(key) and self.bits.capture == capture;
    }

    /// Whether it is of `key`'s type.
    pub inline fn isOfType(self: *const Listener, key: Key) bool {
        return self.bits.tag == key.tag and self.type.matches(key);
    }

    /// Whether it is the listener of the event handler for `key`'s type.
    pub inline fn isHandler(self: *const Listener, key: Key) bool {
        return self.bits.kind == .handler and !self.isNative() and self.isOfType(key);
    }

    /// Whether it is the platform's own (`Native`).
    pub inline fn isNative(self: *const Listener) bool {
        return self.bits.value == .native;
    }

    /// Whether this is what is left of a listener that is gone from a long list (`List.removeAt`): only its id, by which a walk
    /// finds its place.
    pub inline fn isGone(self: *const Listener) bool {
        return self.type.bits == EventType.none.bits;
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

/// The block: this header, then `capacity` listeners, and for a long list its
/// index (`Index`). Named outside this file only as the address a `List` is (a
/// node keeps its list's in a slot of its rare block: dom.node_rare_data's
/// `event_listeners`).
pub const Header = packed struct(u64) {
    /// The places taken: a listener's each, or in a long list also that of one
    /// that is gone - never the last, so that it is 0 for a list that holds none.
    len: u32,
    capacity: Capacity,
    /// The block is no allocation of the list's: it is a part of its target (`List.beginIn`).
    in_target: bool,
    /// The target's owner hears every change of the list
    /// (dom.event_listener_changes.watch). In the block, not in every
    /// target (lesson
    /// architecture-keep-while-listening-needs-the-listener-list-to-tell-its-owner.md).
    watched: bool,
};

const Capacity = u30;

const block_align: std.mem.Alignment = .of(Listener);

/// The bytes of a list's first block, which has room for one listener (dom.listener_blocks).
pub const first_block_bytes = @sizeOf(Header) + @sizeOf(Listener);

/// Room in a target for its list's first block (`List.beginIn`).
pub const FirstBlock = [first_block_bytes]u8;

comptime {
    if (@sizeOf(Header) % @alignOf(Listener) != 0) @compileError("listeners after the header would be misaligned");
}

/// The capacity from which on a list is long, and has an index (`Index`). Below it, up to 32 listeners, what is asked of a list
/// goes over them, which costs less than the hash the index would begin with; and a target with a few listeners, as nearly
/// every one that has any, has the block it always had.
const long_from: Capacity = 64;

/// What a long list is asked by, behind the listeners in its block: a hash table whose entries are the listeners at their places,
/// so that their order stays the list's (Tyler Close's "deterministic hash tables", which V8's OrderedHashTable - objects/
/// ordered-hash-table.h - and SpiderMonkey's OrderedHashTable are, for Map and Set). It has two kinds of chain:
///
/// - the listeners of one TYPE, in their order: what an event calls, with nothing else looked at;
/// - those of one HASH, of all that the standard compares - type, callback, capture: whether the list has a listener.
///
/// A listener that leaves keeps its place until more than half of the places are such: then the others move together, once for
/// as many removals. It names places by one more than their index, 0 being none.
const Index = struct {
    items: [*]Listener,
    /// How many listeners are gone and still have their place.
    gone: *u32,
    /// One for each place.
    links: [*]Link,
    /// The chains' beginnings, as many of each kind as there are places: the last listener of a hash that has this head, and the
    /// first listener of the first of the types that have it.
    by_hash: [*]u32,
    by_type: [*]u32,
    /// How far a hash is shifted to name its head: the block's capacity is a power of two.
    shift: u5,

    const Link = extern struct {
        /// `listenerHash`, and the hash of its type.
        hash: u32,
        type_hash: u32,
        /// The one before it whose hash has the same head.
        same_head: u32,
        /// Of the listeners of its type, the one before it - for the first of them, the last one - and the one after it, none
        /// for the last. One that is gone keeps the one that was after it, which a walk that stands there goes on to
        /// (`List.nextInLong`).
        before: u32,
        after: u32,
        /// For the first of its type: the first of the next type whose hash has the same head.
        next_type: u32,
    };

    fn bytes(capacity: usize) usize {
        if (capacity < long_from) return 0;
        return @sizeOf(u32) + capacity * (@sizeOf(Link) + 2 * @sizeOf(u32));
    }

    /// Of a long list's block.
    fn of(header: *Header) Index {
        const items = List.entries(header);
        const capacity = header.capacity;
        const gone: [*]u32 = @ptrCast(items + capacity);
        const links: [*]Link = @ptrCast(gone + 1);
        const heads: [*]u32 = @ptrCast(links + capacity);
        return .{ .items = items, .gone = &gone[0], .links = links, .by_hash = heads, .by_type = heads + capacity, .shift = @intCast(32 - @as(u32, @ctz(capacity))) };
    }

    inline fn hashHead(self: Index, hash: u32) *u32 {
        return &self.by_hash[hash >> self.shift];
    }

    inline fn typeHead(self: Index, type_hash: u32) *u32 {
        return &self.by_type[type_hash >> self.shift];
    }

    /// The first listener of `type`, a `Key` or a kept type, whose hash is `type_hash`: its place, 0 for none.
    inline fn firstOf(self: Index, type_hash: u32, @"type": anytype) u32 {
        var first = self.typeHead(type_hash).*;
        while (first != 0) : (first = self.links[first - 1].next_type) {
            if (self.links[first - 1].type_hash == type_hash and sameType(self.items[first - 1].type, @"type")) break;
        }
        return first;
    }

    inline fn sameType(kept: EventType, other: anytype) bool {
        return if (@TypeOf(other) == Key) kept.matches(other) else kept.eql(other);
    }

    /// Give the listener at `index` its hashes. `numbers`: `List.ensureUnusedCapacity`.
    fn name(self: Index, index: usize, numbers: anytype) void {
        const listener = &self.items[index];
        const type_hash = listener.type.hash();
        self.links[index].type_hash = type_hash;
        self.links[index].hash = listenerHash(type_hash, listener.bits.kind, listener.bits.capture, if (listener.bits.kind == .listener) numbers.of(listener) else 0);
    }

    /// Put the listener at `index`, which has its hashes, into its two chains: it is behind every one they hold.
    fn put(self: Index, index: usize) void {
        const place: u32 = @intCast(index + 1);
        const link = &self.links[index];
        const same_head = self.hashHead(link.hash);
        link.same_head = same_head.*;
        same_head.* = place;
        link.after = 0;
        link.next_type = 0;
        const first = self.firstOf(link.type_hash, self.items[index].type);
        if (first != 0) {
            const last = self.links[first - 1].before;
            self.links[last - 1].after = place;
            self.links[first - 1].before = place;
            link.before = last;
        } else {
            const types = self.typeHead(link.type_hash);
            link.next_type = types.*;
            types.* = place;
            link.before = place;
        }
    }

    /// Take the listener at `index` out of its two chains. What was after it stays written there (`Link.after`).
    fn take(self: Index, index: usize) void {
        const place: u32 = @intCast(index + 1);
        const link = self.links[index];
        var same_head = self.hashHead(link.hash);
        while (same_head.* != place) same_head = &self.links[same_head.* - 1].same_head;
        same_head.* = link.same_head;
        // Nothing is after the last one, and only the first one's `before` names that.
        if (self.links[link.before - 1].after != 0) {
            self.links[link.before - 1].after = link.after;
            const names_before = if (link.after != 0) link.after else self.firstOf(link.type_hash, self.items[index].type);
            self.links[names_before - 1].before = link.before;
            return;
        }
        var first = self.typeHead(link.type_hash);
        while (first.* != place) first = &self.links[first.* - 1].next_type;
        if (link.after == 0) {
            first.* = link.next_type;
            return;
        }
        first.* = link.after;
        self.links[link.after - 1].next_type = link.next_type;
        self.links[link.after - 1].before = link.before;
    }

    /// Move the listeners of `header`'s block together, in their order, into the places of those that are gone, and make the
    /// chains anew: as many steps as there are places taken. The links have their hashes.
    fn settle(self: Index, header: *Header) void {
        for (self.items[0..header.len], self.links) |*listener, *link| {
            if (listener.isGone()) continue;
            self.hashHead(link.hash).* = 0;
            self.typeHead(link.type_hash).* = 0;
        }
        var to: u32 = 0;
        for (0..header.len) |from| {
            if (self.items[from].isGone()) continue;
            if (to != from) {
                self.items[to] = self.items[from];
                self.links[to].hash = self.links[from].hash;
                self.links[to].type_hash = self.links[from].type_hash;
            }
            self.put(to);
            to += 1;
        }
        header.len = to;
        self.gone.* = 0;
    }
};

/// What an index finds a listener by: a hash of its type, which list of the two it is of, its capture, and the number of its
/// callback - 0 for an event handler's, of which a type has one.
fn listenerHash(type_hash: u32, kind: Kind, capture: bool, callback: u32) u32 {
    return spread(@as(u64, type_hash) << 32 ^ @as(u64, callback) << 2 ^ @as(u64, @intFromBool(capture)) << 1 ^ @backingInt(kind));
}

/// The listeners of a long list that can be the one that is looked for (`List.candidates`).
pub const Candidates = struct {
    links: [*]const Index.Link,
    hash: u32,
    place: u32,

    /// The index of the next one, or null.
    pub inline fn next(self: *Candidates) ?usize {
        while (self.place != 0) {
            const index = self.place - 1;
            const link = &self.links[index];
            self.place = link.same_head;
            if (link.hash == self.hash) return index;
        }
        return null;
    }
};

/// A target's event listener list: null until its first listener, event
/// handler or watching owner. 8 bytes.
pub const List = struct {
    header: ?*Header = null,

    fn entries(header: *Header) [*]Listener {
        const base: [*]align(@alignOf(Listener)) u8 = @ptrCast(@alignCast(header));
        return @ptrCast(@alignCast(base + @sizeOf(Header)));
    }

    fn blockBytes(capacity: usize) usize {
        return @sizeOf(Header) + capacity * @sizeOf(Listener) + Index.bytes(capacity);
    }

    fn block(header: *Header) []align(@alignOf(Listener)) u8 {
        const base: [*]align(@alignOf(Listener)) u8 = @ptrCast(@alignCast(header));
        return base[0..blockBytes(header.capacity)];
    }

    /// How many places it has taken: 0 for one that holds no listener, and
    /// in a list that is not long the number of its listeners.
    pub fn len(self: List) usize {
        const header = self.header orelse return 0;
        return header.len;
    }

    /// Whether it is long: it has an index (`candidates`), and some of its
    /// places may be of listeners that are gone (`Listener.isGone`).
    pub inline fn isLong(self: List) bool {
        const header = self.header orelse return false;
        return header.capacity >= long_from;
    }

    /// The listeners, BORROWED: valid until the list next changes, so never
    /// across a call that can run script or change it - scan, then act. One
    /// that is gone from a long list is among them, and is of no type.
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
        return if (isAllocated(header)) blockBytes(header.capacity) else 0;
    }

    /// Whether the block is the list's to free.
    inline fn isAllocated(header: *const Header) bool {
        return header != &unheard and !header.in_target;
    }

    /// Whether it has a block: it had a listener.
    pub inline fn wasHeard(self: List) bool {
        return self.header != null and self.header != @as(?*const Header, &unheard);
    }

    pub fn watched(self: List) bool {
        const header = self.header orelse return false;
        return header.watched;
    }

    /// The header of every watched list that never had a listener, so that
    /// watching one takes no block: most signals that follow another
    /// (`AbortSignal.any`) are never listened to. Never written.
    const unheard: Header = .{ .len = 0, .capacity = 0, .in_target = false, .watched = true };

    /// Mark the list watched.
    pub fn watch(self: *List) void {
        const header = self.header orelse {
            self.header = @constCast(&unheard);
            return;
        };
        if (header != &unheard) header.watched = true;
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
    ///
    /// `numbers.of(*const Listener) u32` numbers a listener's callback for the
    /// index of a list that is long or becomes it: the same for the same
    /// callback whenever it is asked, and seldom the same for two. It is not
    /// asked about an event handler's.
    pub fn ensureUnusedCapacity(self: *List, allocator: std.mem.Allocator, count: usize, numbers: anytype) error{OutOfMemory}!void {
        const old = self.header;
        if (old == null or old == &unheard) {
            // The first listener's block holds exactly one (most targets that
            // have one have only one).
            const first = try make(allocator, std.math.ceilPowerOfTwoAssert(usize, @max(count, 1)));
            first.watched = old != null;
            self.header = first;
            return;
        }
        const header = old.?;
        const needed = @as(usize, header.len) + count;
        if (needed <= header.capacity) return;
        // The places of listeners that are gone are room as well, when they
        // are a quarter of all: what it takes to move the others together is
        // paid for by as many appends, as the copy of a block that doubles.
        if (header.capacity >= long_from) {
            const index: Index = .of(header);
            if (index.gone.* >= @max(count, header.capacity / 4)) return index.settle(header);
        }
        // After the first, double.
        var wanted: usize = @max(header.capacity, 1);
        while (wanted < needed) wanted *= 2;
        try self.grow(allocator, wanted, numbers);
    }

    /// The list with no listener yet in `memory`, a block of its own for one (`first_block_bytes`).
    pub inline fn inBlock(memory: []align(16) u8) List {
        const header: *Header = @ptrCast(memory.ptr);
        header.* = .{ .len = 0, .capacity = 1, .in_target = false, .watched = false };
        return .{ .header = header };
    }

    /// Room for the first listener in `place`, a part of the target whose list this is, which stands where it is for as long as the
    /// target does. Only while the list has no block (`wasHeard`). What the list grows to is its allocator's, as every other's.
    pub inline fn beginIn(self: *List, place: *align(@alignOf(Header)) FirstBlock) void {
        const header: *Header = @ptrCast(place);
        header.* = .{ .len = 0, .capacity = 1, .in_target = true, .watched = self.header != null };
        self.header = header;
    }

    /// The list's block, when it is one for one listener, to be kept for another list (dom.listener_blocks): then the list is
    /// empty. Null, and nothing done, for any other.
    pub inline fn leaveFirstBlock(self: *List) ?[]align(@alignOf(Listener)) u8 {
        const header = self.header orelse return null;
        if (header.capacity != 1 or header.in_target) return null;
        self.header = null;
        return block(header);
    }

    fn make(allocator: std.mem.Allocator, capacity: usize) error{OutOfMemory}!*Header {
        const kept_capacity = std.math.cast(Capacity, capacity) orelse return error.OutOfMemory;
        const made = try allocator.alignedAlloc(u8, block_align, blockBytes(capacity));
        const header: *Header = @ptrCast(made.ptr);
        header.* = .{ .len = 0, .capacity = kept_capacity, .in_target = false, .watched = false };
        if (kept_capacity >= long_from) clearHeads(.of(header), kept_capacity);
        return header;
    }

    fn grow(self: *List, allocator: std.mem.Allocator, capacity: usize, numbers: anytype) error{OutOfMemory}!void {
        const new_capacity = std.math.cast(Capacity, capacity) orelse return error.OutOfMemory;
        const old = self.header.?;
        const old_capacity = old.capacity;
        const moved = if (old.in_target) outside: {
            // The place is the target's still, with nothing in it that is anyone's.
            const made = try allocator.alignedAlloc(u8, block_align, blockBytes(capacity));
            @memcpy(made[0..first_block_bytes], block(old));
            break :outside made;
        } else try allocator.realloc(block(old), blockBytes(capacity));
        const header: *Header = @ptrCast(moved.ptr);
        header.in_target = false;
        self.header = header;
        if (new_capacity < long_from) {
            header.capacity = new_capacity;
            return;
        }
        // The index is behind the listeners' places, so it moves with their
        // number: the links from where the smaller block had them, which is
        // before the larger one's own.
        const old_links: ?[*]const Index.Link = if (old_capacity >= long_from) Index.of(header).links else null;
        header.capacity = new_capacity;
        const index: Index = .of(header);
        if (old_links) |links| {
            @memcpy(index.links[0..header.len], links[0..header.len]);
        } else for (0..header.len) |i| index.name(i, numbers);
        clearHeads(index, new_capacity);
        // Those that are gone have no place in the new block.
        index.settle(header);
    }

    fn clearHeads(index: Index, capacity: usize) void {
        index.gone.* = 0;
        @memset(index.by_hash[0..capacity], 0);
        @memset(index.by_type[0..capacity], 0);
    }

    /// Append `listener`, whose id must be greater than every id in the list.
    /// `numbers`: `ensureUnusedCapacity`.
    pub fn append(self: *List, allocator: std.mem.Allocator, listener: Listener, numbers: anytype) error{OutOfMemory}!void {
        try self.ensureUnusedCapacity(allocator, 1, numbers);
        self.appendAssumeCapacity(listener, numbers);
    }

    pub inline fn appendAssumeCapacity(self: *List, listener: Listener, numbers: anytype) void {
        const header = self.header.?;
        if (builtin.mode == .debug) {
            invariant.assert(listener.bits.tag == Key.of(listener.type.slice()).tag, @src());
            invariant.assert(header.len < header.capacity, @src());
            if (header.len > 0) invariant.assert(entries(header)[header.len - 1].bits.id < listener.bits.id, @src());
        }
        entries(header)[header.len] = listener;
        header.len += 1;
        if (header.capacity >= long_from) nameLast(header, numbers);
    }

    /// The last listener of a long list has just come: the index has it too.
    noinline fn nameLast(header: *Header, numbers: anytype) void {
        const index: Index = .of(header);
        index.name(header.len - 1, numbers);
        index.put(header.len - 1);
    }

    /// Take the listener at `index` out of the list, keeping the order of
    /// the rest. Returns it, BY VALUE: what it owns is the caller's.
    ///
    /// In line, as `appendAssumeCapacity`, and what a long list does out of
    /// line in both: a target with one listener or two, which gains and loses
    /// it with every render of a page, paid for the calls (GitHub #891).
    pub inline fn removeAt(self: *List, index: usize) Listener {
        const header = self.header.?;
        const removed = entries(header)[index];
        if (header.capacity >= long_from) takeFromLong(header, index) else {
            // Those behind it move up; most often there is none.
            const items = entries(header)[0..header.len];
            for (index + 1..items.len) |from| items[from - 1] = items[from];
            header.len -= 1;
        }
        return removed;
    }

    /// `removeAt` of a long list: the others stay where they are.
    noinline fn takeFromLong(header: *Header, place: usize) void {
        const index: Index = .of(header);
        index.take(place);
        index.items[place] = .{ .type = .none, .object = null, .context = null, .bits = .{ .id = index.items[place].bits.id, .tag = 0 } };
        index.gone.* += 1;
        // The last place taken is always a listener's (`Header.len`).
        while (header.len > 0 and index.items[header.len - 1].isGone()) {
            header.len -= 1;
            index.gone.* -= 1;
        }
        if (index.gone.* > header.len / 2) index.settle(header);
    }

    /// The listeners of a long list that can be the one of `key`'s type,
    /// `kind`, `capture` and the callback whose number is `callback`
    /// (0 for an event handler): almost always that one alone or
    /// none, for the caller to compare.
    pub fn candidates(self: List, key: Key, kind: Kind, capture: bool, callback: u32) Candidates {
        const index: Index = .of(self.header.?);
        const hash = listenerHash(key.hash(), kind, capture, callback);
        return .{ .links = index.links, .hash = hash, .place = index.hashHead(hash).* };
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

    /// Free the block. What its listeners own must have been released.
    pub fn deinit(self: *List, allocator: std.mem.Allocator) void {
        const header = self.header orelse return;
        if (isAllocated(header)) allocator.free(block(header));
        self.header = null;
    }

    /// The index of the listener whose id is `id`, if it is still in the
    /// list: ids increase along it, so a binary search.
    pub fn indexOfId(self: List, id: Id) ?usize {
        if (id == 0) return null;
        const items = self.view();
        const index = firstAfter(items, id - 1, id) orelse return null;
        return if (items[index].isGone()) null else index;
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
        if (self.isLong()) {
            var handlers = self.candidates(key, .handler, false, 0);
            while (handlers.next()) |i| if (self.view()[i].isHandler(key)) return i;
            return null;
        }
        for (self.view(), 0..) |*listener, i| if (listener.isHandler(key)) return i;
        return null;
    }

    /// Whether a listener of `key`'s type is in the list.
    pub fn holdsType(self: List, key: Key) bool {
        if (self.isLong()) return Index.of(self.header.?).firstOf(key.hash(), key) != 0;
        for (self.view()) |*listener| if (listener.isOfType(key)) return true;
        return false;
    }

    /// Whether a listener of `key`'s type that is not passive is in the list.
    pub fn holdsBlocking(self: List, key: Key) bool {
        for (self.view()) |*listener| if (!listener.bits.passive and listener.isOfType(key)) return true;
        return false;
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
        if (self.isLong()) return self.callsInLong(key, capture);
        const items = self.view();
        var of_type = false;
        for (items, 0..) |*item, index| {
            if (!item.isOfType(key)) continue;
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

    /// `calls` for both passes of an event whose target is in no tree, from one look at the listeners: the second pass's stands
    /// while nothing ran in the first.
    pub fn callsOfBoth(self: List, key: Key) BothCalls {
        if (self.isLong()) return self.callsOfBothInLong(key);
        const none: Calls = .{ .first = null, .of_type = false, .cursor = .{ .limit = 0 } };
        var both: BothCalls = .{ .capturing = none, .bubbling = none };
        var of_type = false;
        for (self.view(), 1..) |*item, place| {
            if (!item.isOfType(key)) continue;
            of_type = true;
            const pass = if (item.bits.capture) &both.capturing else &both.bubbling;
            if (pass.first == null) {
                pass.first = item;
                pass.cursor.index = place;
                pass.cursor.last = item.bits.id;
            }
            pass.cursor.limit = item.bits.id;
        }
        both.capturing.of_type = of_type;
        both.bubbling.of_type = of_type;
        return both;
    }

    /// `calls` of a long list: of the type's own listeners, from each end.
    noinline fn callsInLong(self: List, key: Key, capture: bool) Calls {
        const index: Index = .of(self.header.?);
        return callsOfType(index, index.firstOf(key.hash(), key), capture);
    }

    noinline fn callsOfBothInLong(self: List, key: Key) BothCalls {
        const index: Index = .of(self.header.?);
        const first_of_type = index.firstOf(key.hash(), key);
        return .{ .capturing = callsOfType(index, first_of_type, true), .bubbling = callsOfType(index, first_of_type, false) };
    }

    fn callsOfType(index: Index, first_of_type: u32, capture: bool) Calls {
        var first = first_of_type;
        while (first != 0 and index.items[first - 1].bits.capture != capture) first = index.links[first - 1].after;
        if (first == 0) return .{ .first = null, .of_type = first_of_type != 0, .cursor = .{ .limit = 0 } };
        var last = index.links[first_of_type - 1].before;
        while (index.items[last - 1].bits.capture != capture) last = index.links[last - 1].before;
        const listener = &index.items[first - 1];
        return .{ .first = listener, .of_type = true, .cursor = .{ .index = first, .last = listener.bits.id, .limit = index.items[last - 1].bits.id } };
    }

    /// The next listener to call of the walk `cursor` is on (`calls`), or
    /// null for none. Reads the list as it is now, as `next`.
    pub inline fn nextCalled(self: List, cursor: *Cursor, key: Key, capture: bool) ?*const Listener {
        if (self.isLong()) return self.nextInLong(cursor, key, capture);
        while (self.next(cursor)) |listener| if (listener.isCalled(key, capture)) return listener;
        return null;
    }

    /// `nextCalled` of a long list: the type's own listeners, one after the
    /// other, from the place of the one visited last - which it still has when
    /// it is gone (`Index.Link.after`), and where nothing else can be but a
    /// listener added since, past the walk's end. Once the listeners have moved
    /// together, the list is gone over for the place, by ids.
    noinline fn nextInLong(self: List, cursor: *Cursor, key: Key, capture: bool) ?*const Listener {
        const items = self.view();
        const index: Index = .of(self.header.?);
        var place = cursor.index;
        if (place == 0 or place > items.len or items[place - 1].bits.id != cursor.last) {
            place = (firstAfter(items, cursor.last, cursor.limit) orelse return null) + 1;
            while (place <= items.len and items[place - 1].bits.id <= cursor.limit) : (place += 1) {
                if (items[place - 1].isCalled(key, capture)) return cursor.visit(items, place - 1);
            }
            return null;
        }
        while (true) {
            place = index.links[place - 1].after;
            if (place == 0 or place > items.len or items[place - 1].bits.id > cursor.limit) return null;
            if (items[place - 1].isCalled(key, capture)) return cursor.visit(items, place - 1);
        }
    }

    /// The next listener of the clone `cursor` walks, or null at its end.
    /// Reads the list as it is now: the caller may have run script since the
    /// last call. BORROWED: in place, valid until the list next changes - the
    /// caller tells a listener's type and phase through it, and copies one it
    /// calls before anything can run. In a long list one that is gone is
    /// visited too, and is of no type.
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
        /// Listeners whose type a visit of the path held against the event's:
        /// those with its tag (`Bits.tag`).
        types_compared: std.atomic.Value(u64) = .init(0),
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

    pub const Counter = enum { listless_visits, listener_realm_lookups, types_compared, list_reads, listener_entry_points, keeper_questions };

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

/// `Calls` for each of the two passes (`List.callsOfBoth`).
pub const BothCalls = struct { capturing: Calls, bubbling: Calls };

comptime {
    if (@sizeOf(List) != 8) @compileError("an event listener list is one pointer");
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

fn testListener(id: Id, @"type": EventType) Listener {
    return .{ .type = @"type", .object = @ptrFromInt(@as(usize, id) * 16), .context = null, .bits = .{ .id = id, .tag = Key.of(@"type".slice()).tag } };
}

/// What numbers the callbacks of the tests' listeners: their addresses do, `different` of them at most.
const TestNumbers = struct {
    different: u32 = std.math.maxInt(u32),

    pub fn of(self: TestNumbers, listener: *const Listener) u32 {
        return @truncate(@intFromPtr(listener.object) / 16 % self.different);
    }
};

fn ids(list: List, buffer: []Id) []Id {
    for (list.view(), 0..) |listener, i| buffer[i] = listener.bits.id;
    return buffer[0..list.len()];
}

test "a short type that is not listed is kept in its listener, whatever its bytes, and is told from every other" {
    // No allocation: the failing allocator is never asked.
    var random_state = std.Random.DefaultPrng.init(testing.random_seed);
    const random = random_state.random();
    var texts: [400][EventType.most_in_place]u8 = undefined;
    var kept: [texts.len]EventType = undefined;
    var lengths: [texts.len]usize = undefined;
    for (&texts, &kept, &lengths, 0..) |*text, *one, *len, i| {
        // Of few letters, so that many are alike but for one, with bytes of nought and past ASCII among them.
        len.* = i % (EventType.most_in_place + 1);
        for (text[0..len.*]) |*byte| byte.* = ([_]u8{ 'a', 'b', 0, 0xC3, 0xFF })[random.uintLessThan(usize, 5)];
        const name = text[0..len.*];
        one.* = try EventType.init(testing.failing_allocator, name);
        try testing.expectEqual(EventType.is_in_place, one.bits & 3);
        try testing.expectEqualStrings(name, one.slice());
        try testing.expect(one.matches(.of(name)));
        one.deinit(testing.failing_allocator);
    }
    for (&texts, &kept, lengths) |*text, *one, len| for (&texts, &kept, lengths) |*other_text, *other, other_len| {
        const same = std.mem.eql(u8, text[0..len], other_text[0..other_len]);
        try testing.expectEqual(same, one.matches(.of(other_text[0..other_len])));
        try testing.expectEqual(same, one.eql(other.*));
        if (same) try testing.expectEqual(one.hash(), Key.of(other_text[0..other_len]).hash());
    };
    // One byte more has a copy, and a listed one is its id whatever its length.
    const letters: [EventType.most_in_place + 1]u8 = @splat('a');
    const longer = try EventType.init(testing.allocator, &letters);
    defer longer.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), longer.bits & 3);
    try testing.expectEqual(@as(usize, 1), (try EventType.init(testing.failing_allocator, "load")).bits & 1);
    try testing.expect(longer.matches(.of(&letters)) and !longer.matches(.of(letters[1..])));
}

test "a listed type is an id and costs nothing; one that is neither listed nor short is an owned copy" {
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

    try list.append(testing.allocator, testListener(1, try EventType.init(testing.allocator, "click")), TestNumbers{});
    defer list.deinit(testing.allocator);
    // The header and one listener: 40 bytes (a 48-byte malloc class).
    try testing.expectEqual(@as(usize, 40), list.allocatedBytes());
    try list.append(testing.allocator, testListener(2, try EventType.init(testing.allocator, "click")), TestNumbers{});
    try testing.expectEqual(@as(usize, 8 + 2 * 32), list.allocatedBytes());
    try list.append(testing.allocator, testListener(3, try EventType.init(testing.allocator, "click")), TestNumbers{});
    try testing.expectEqual(@as(usize, 8 + 4 * 32), list.allocatedBytes());
}

test "a list is watched with no block before it has a listener, and the first one's block is watched" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    try testing.expect(!list.watched());
    list.watch();
    list.watch();
    try testing.expect(list.watched());
    try testing.expectEqual(@as(usize, 0), list.allocatedBytes());
    try testing.expectEqual(@as(usize, 0), list.len());
    try testing.expect(!list.hasUnusedCapacity(1));
    try list.append(testing.allocator, testListener(5, try EventType.init(testing.allocator, "change")), TestNumbers{});
    try testing.expect(list.watched());
    try testing.expectEqual(@as(usize, 40), list.allocatedBytes());
    // One that has a listener is watched where it is, and another list that waits is still as it was.
    var heard: List = .{};
    defer heard.deinit(testing.allocator);
    try heard.append(testing.allocator, testListener(6, try EventType.init(testing.allocator, "change")), TestNumbers{});
    try testing.expect(!heard.watched());
    heard.watch();
    try testing.expect(heard.watched());
    var waiting: List = .{};
    waiting.watch();
    waiting.deinit(testing.allocator);
    try testing.expect(!waiting.watched());
}

test "the first listener's block is a part of the target, and what the list grows to is the allocator's" {
    var place: FirstBlock align(8) = undefined;
    var list: List = .{};
    try testing.expect(!list.wasHeard());
    list.beginIn(&place);
    try testing.expect(list.wasHeard() and list.hasUnusedCapacity(1) and !list.watched());
    // One listener after another, with no allocation; nor does the list's end have any.
    for (1..5) |id| {
        try list.append(testing.failing_allocator, testListener(@intCast(id), try EventType.init(testing.allocator, "click")), TestNumbers{});
        try testing.expectEqual(@as(usize, 0), list.allocatedBytes());
        try testing.expectEqual(@as(Id, @intCast(id)), list.at(0).bits.id);
        _ = list.removeAt(0);
    }
    try testing.expectEqual(null, list.leaveFirstBlock());
    list.deinit(testing.failing_allocator);
    try testing.expect(!list.wasHeard());

    // The second one: without memory for it the list is as it was, and with it nothing of it is in the target.
    list.watch();
    try testing.expect(!list.wasHeard());
    list.beginIn(&place);
    try testing.expect(list.watched());
    try list.append(testing.failing_allocator, testListener(10, try EventType.init(testing.allocator, "click")), TestNumbers{});
    try testing.expectError(error.OutOfMemory, list.append(testing.failing_allocator, testListener(11, try EventType.init(testing.allocator, "click")), TestNumbers{}));
    try testing.expectEqual(@as(usize, 1), list.len());
    try testing.expectEqual(@as(Id, 10), list.at(0).bits.id);
    for (11..13) |id| try list.append(testing.allocator, testListener(@intCast(id), try EventType.init(testing.allocator, "click")), TestNumbers{});
    @memset(&place, 0xAA);
    try testing.expect(list.watched());
    try testing.expectEqual(@as(usize, 8 + 4 * 32), list.allocatedBytes());
    for (list.view(), 10..) |listener, id| try testing.expectEqual(@as(Id, @intCast(id)), listener.bits.id);
    list.deinit(testing.allocator);
}

test "removeAt keeps the order of the rest; indexOfId finds by id" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    for (1..7) |id| try list.append(testing.allocator, testListener(@intCast(id * 10), try EventType.init(testing.allocator, "click")), TestNumbers{});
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
    for (1..4) |id| try list.append(testing.allocator, testListener(@intCast(id), try EventType.init(testing.allocator, "click")), TestNumbers{});
    var cursor = list.clone().?;
    try testing.expectEqual(@as(Id, 1), list.next(&cursor).?.bits.id);
    // Appended during the walk - the list reallocates and moves.
    for (4..20) |id| try list.append(testing.allocator, testListener(@intCast(id), try EventType.init(testing.allocator, "click")), TestNumbers{});
    try testing.expectEqual(@as(Id, 2), list.next(&cursor).?.bits.id);
    try testing.expectEqual(@as(Id, 3), list.next(&cursor).?.bits.id);
    try testing.expect(list.next(&cursor) == null);
    try testing.expect(list.next(&cursor) == null);
}

test "the clone skips a listener removed before it is reached, and survives the removal of the one it is on" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    for (1..7) |id| try list.append(testing.allocator, testListener(@intCast(id), try EventType.init(testing.allocator, "click")), TestNumbers{});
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
    try list.append(testing.allocator, testListener(7, try EventType.init(testing.allocator, "click")), TestNumbers{});
    try testing.expect(list.next(&cursor) == null);
}

test "the clone ends when every listener is removed under it, and a list refilled after is new" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    for (1..4) |id| try list.append(testing.allocator, testListener(@intCast(id), try EventType.init(testing.allocator, "click")), TestNumbers{});
    var cursor = list.clone().?;
    _ = list.next(&cursor).?;
    while (list.len() > 0) _ = list.removeAt(0);
    try testing.expect(list.next(&cursor) == null);
    try list.append(testing.allocator, testListener(8, try EventType.init(testing.allocator, "click")), TestNumbers{});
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
        try list.append(testing.allocator, added, TestNumbers{});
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
    try list.append(testing.allocator, testListener(7, ping), TestNumbers{});
    try testing.expect(!cursor.atEnd());
    try testing.expect(list.nextCalled(&cursor, key, false) == null);
}

test "an event handler's listener keeps its place and id when its value is replaced" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    try list.append(testing.allocator, testListener(1, try EventType.init(testing.allocator, "click")), TestNumbers{});
    var handler = testListener(2, try EventType.init(testing.allocator, "click"));
    handler.bits.kind = .handler;
    handler.bits.value = .compiled;
    try list.append(testing.allocator, handler, TestNumbers{});
    try list.append(testing.allocator, testListener(3, try EventType.init(testing.allocator, "click")), TestNumbers{});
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

/// A list beside an array of what it has to hold, and the listeners the two are given.
const Beside = struct {
    numbers: TestNumbers,
    random: std.Random,
    list: List = .{},
    model: std.ArrayListUnmanaged(Listener) = .empty,
    types: [5]EventType,
    keys: [5]Key,
    next_id: Id = 1,

    const names = [5][]const u8{ "ping", "click", "user-changed-1", "user-changed-2", "load" };

    fn init(numbers: TestNumbers, random: std.Random) !Beside {
        var self: Beside = .{ .numbers = numbers, .random = random, .types = undefined, .keys = undefined };
        for (names, &self.types, &self.keys) |name, *kept, *key| {
            kept.* = try .init(testing.allocator, name);
            key.* = .of(name);
        }
        return self;
    }

    fn deinit(self: *Beside) void {
        self.list.deinit(testing.allocator);
        self.model.deinit(testing.allocator);
        for (self.types) |kept| kept.deinit(testing.allocator);
    }

    fn pick(self: *Beside, below: usize) usize {
        return self.random.uintLessThan(usize, below);
    }

    /// "Add an event listener" step 5, as EventTarget takes it: a callback of 60, or an event handler.
    fn add(self: *Beside) !void {
        const kind = self.pick(self.types.len);
        const handler = self.pick(20) == 0;
        var listener = testListener(self.next_id, self.types[kind]);
        listener.object = if (handler) null else @ptrFromInt((1 + self.pick(60)) * 16);
        listener.bits.kind = if (handler) .handler else .listener;
        listener.bits.capture = !handler and self.random.boolean();
        const there: ?Id = for (self.model.items) |other| {
            if (other.type.eql(listener.type) and other.object == listener.object and other.bits.capture == listener.bits.capture) break other.bits.id;
        } else null;
        const index = if (handler) self.list.indexOfHandler(self.keys[kind]) else self.find(self.keys[kind], &listener);
        try testing.expectEqual(there, if (index) |i| self.list.at(i).bits.id else null);
        if (there != null) return;
        self.next_id += 1;
        try self.model.append(testing.allocator, listener);
        try self.list.append(testing.allocator, listener, self.numbers);
    }

    fn find(self: *Beside, key: Key, listener: *const Listener) ?usize {
        if (self.list.isLong()) {
            var found = self.list.candidates(key, .listener, listener.bits.capture, self.numbers.of(listener));
            while (found.next()) |i| if (same(&self.list.view()[i], key, listener)) return i;
            return null;
        }
        for (self.list.view(), 0..) |*other, i| if (same(other, key, listener)) return i;
        return null;
    }

    fn same(other: *const Listener, key: Key, listener: *const Listener) bool {
        return other.isCalled(key, listener.bits.capture) and other.object == listener.object and other.bits.kind == .listener;
    }

    /// The first, the last or another one leaves.
    fn remove(self: *Beside) !void {
        if (self.model.items.len == 0) return;
        const index = switch (self.pick(4)) {
            0 => 0,
            1 => self.model.items.len - 1,
            else => self.pick(self.model.items.len),
        };
        const gone = self.model.orderedRemove(index);
        const removed = self.list.removeAt(self.list.indexOfId(gone.bits.id).?);
        try testing.expectEqual(gone, removed);
        try testing.expectEqual(null, self.list.indexOfId(gone.bits.id));
    }

    /// An event of one type, in one pass, with listeners that come and go while they are called.
    fn dispatch(self: *Beside) !void {
        const kind = self.pick(self.types.len);
        const capture = self.random.boolean();
        const meanwhile = self.pick(3) * self.pick(40);
        var called: usize = 0;
        const cloned = try testing.allocator.dupe(Listener, self.model.items);
        defer testing.allocator.free(cloned);
        const calls = self.list.calls(self.keys[kind], capture);
        const both = self.list.callsOfBoth(self.keys[kind]);
        try testing.expectEqual(calls, if (capture) both.capturing else both.bubbling);
        try testing.expectEqual(self.list.calls(self.keys[kind], !capture), if (capture) both.bubbling else both.capturing);
        var cursor = calls.cursor;
        var given: ?*const Listener = calls.first;
        var of_type = false;
        for (cloned) |*listener| {
            if (!listener.type.eql(self.types[kind])) continue;
            of_type = true;
            if (listener.bits.capture != capture or !self.holds(listener.bits.id)) continue;
            if (called > 0) given = self.list.nextCalled(&cursor, self.keys[kind], capture);
            called += 1;
            try testing.expectEqual(listener.*, given.?.*);
            if (self.pick(2) == 0) for (0..self.pick(meanwhile + 1)) |_| if (self.pick(3) == 0) try self.add() else try self.remove();
        }
        try testing.expectEqual(of_type, calls.of_type);
        if (called == 0) return testing.expectEqual(null, given);
        try testing.expectEqual(null, self.list.nextCalled(&cursor, self.keys[kind], capture));
    }

    fn holds(self: *Beside, id: Id) bool {
        return for (self.model.items) |listener| {
            if (listener.bits.id == id) break true;
        } else false;
    }

    /// The list holds what it has to, and its index says so.
    fn check(self: *Beside) !void {
        var stayed: usize = 0;
        var gone: usize = 0;
        for (self.list.view()) |*listener| {
            if (listener.isGone()) {
                gone += 1;
                continue;
            }
            try testing.expectEqual(self.model.items[stayed], listener.*);
            stayed += 1;
        }
        try testing.expectEqual(self.model.items.len, stayed);
        for (self.types, self.keys) |kept, key| {
            const held = for (self.model.items) |listener| {
                if (listener.type.eql(kept)) break true;
            } else false;
            try testing.expectEqual(held, self.list.holdsType(key));
        }
        if (!self.list.isLong()) return testing.expectEqual(0, gone);
        const index: Index = .of(self.list.header.?);
        try testing.expectEqual(gone, index.gone.*);
        try testing.expect(gone <= self.list.len() / 2);
        // The listeners of each type, from the first and from the last.
        for (self.types, self.keys) |kept, key| {
            const first = index.firstOf(key.hash(), key);
            var place = first;
            var before = if (first != 0) index.links[first - 1].before else 0;
            for (self.list.view(), 1..) |*listener, at| {
                if (!listener.type.eql(kept)) continue;
                try testing.expectEqual(at, place);
                try testing.expectEqual(before, index.links[place - 1].before);
                before = place;
                place = index.links[place - 1].after;
            }
            try testing.expectEqual(0, place);
            if (first != 0) try testing.expectEqual(before, index.links[first - 1].before);
        }
    }
};

test "a long list is what a list is, whatever comes, goes and is gone over meanwhile" {
    var random_state = std.Random.DefaultPrng.init(testing.random_seed);
    // Numbers that tell the callbacks apart, some that are shared, and none at all.
    for ([_]u32{ std.math.maxInt(u32), 7, 1 }) |different| {
        errdefer std.debug.print("{d} numbers for the callbacks\n", .{different});
        var beside: Beside = try .init(.{ .different = different }, random_state.random());
        defer beside.deinit();
        for (0..6_000) |step| {
            // It grows for a time, and then loses more than it gets.
            const come: usize = if (step / 750 % 2 == 0) 75 else 25;
            switch (beside.pick(12)) {
                0 => try beside.dispatch(),
                else => if (beside.pick(100) < come) try beside.add() else try beside.remove(),
            }
            if (step % 7 == 0) try beside.check();
        }
        while (beside.model.items.len > 0) try beside.remove();
        try testing.expectEqual(0, beside.list.len());
        try testing.expectEqual(null, beside.list.clone());
        try beside.check();
        // And it is one to add to.
        for (0..100) |_| try beside.add();
        try beside.check();
    }
}

test "a list has an index from its 33rd listener on, and nothing for one before" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    const click: EventType = try .init(testing.allocator, "click");
    for (1..33) |id| try list.append(testing.allocator, testListener(@intCast(id), click), TestNumbers{});
    try testing.expect(!list.isLong());
    try testing.expectEqual(8 + 32 * 32, list.allocatedBytes());
    // No memory for the larger block: it is the list it was.
    var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0, .resize_fail_index = 0 });
    try testing.expectError(error.OutOfMemory, list.append(failing.allocator(), testListener(33, click), TestNumbers{}));
    try testing.expectEqual(32, list.len());
    try list.append(testing.allocator, testListener(33, click), TestNumbers{});
    try testing.expect(list.isLong());
    // As much again, and one number.
    try testing.expectEqual(8 + 64 * 32 + 64 * 32 + 4, list.allocatedBytes());
}

test "a list's block does not grow while half of it is of listeners that are gone" {
    var list: List = .{};
    defer list.deinit(testing.allocator);
    const click: EventType = try .init(testing.allocator, "click");
    var id: Id = 0;
    for (0..40) |_| {
        id += 1;
        try list.append(testing.allocator, testListener(id, click), TestNumbers{});
    }
    const bytes = list.allocatedBytes();
    // One comes and the oldest goes, a thousand times.
    for (0..1_000) |_| {
        id += 1;
        try list.append(testing.allocator, testListener(id, click), TestNumbers{});
        try testing.expectEqual(id - 40, list.removeAt(list.indexOfId(id - 40).?).bits.id);
    }
    try testing.expectEqual(bytes, list.allocatedBytes());
    var buffer: [40]Id = undefined;
    var stayed: usize = 0;
    for (list.view()) |*listener| if (!listener.isGone()) {
        buffer[stayed] = listener.bits.id;
        stayed += 1;
    };
    for (buffer[0..stayed], id - 39..) |listener_id, expected| try testing.expectEqual(expected, listener_id);
    try testing.expectEqual(40, stayed);
}
