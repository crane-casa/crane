//! The members that Crane has and no browser on a computer shows (GitHub #145), by family, and which families are off the objects.
//!
//! A specification's IDL is where Crane's members come from, so Crane has what is only a proposal, what its authors gave up, and what is there on a
//! phone alone. That no browser has a name is no reason to take it away: what does its work stays (the user, 2026-12-26). A name goes when nothing
//! is behind it in Crane, or when real pages go wrong by it; each family says which. HTML 2.1.10 has the first: where a feature is not supported "the
//! attribute itself would be omitted from the objects [...] leaving the attribute on the object but making it return null or throw an exception is
//! insufficient".
//!
//! A member of a family in `off` is implemented and not exposed: its function in the module's `implemented` table is `false`, as a NotImplemented
//! stub's is (stubs.zig, GitHub #216), so no Meta table has it and script cannot see it. Its source stays. Taking a family off, or giving it back,
//! is one word here and `zig build codegen -- --dest-root src/webidl/`; `off` changes only with the user's own word for the family.
//!
//! An entry names the interface, mixin or namespace that DECLARES the member (a mixin's is off wherever the mixin is included) and why it is in its
//! family. Codegen stops on an entry whose member the IDL no longer declares (ir.zig `checkUnshippedMembers`), so the snapshot update that drops the
//! member drops its entry. An entry goes, too, when a browser on a computer ships the member.
//!
//! Counted beside Chrome 160, Firefox 162 and Safari 27.3 on a computer: none of the three has one of these names there. Who has a name on a phone,
//! behind a flag or in a preview is MDN's compatibility data (8.1.14, 2026-12-17); where a reason names one browser, the other two have it nowhere.
//! Interfaces that no browser has are another table's (interface_object_removals.zig), and the CSS properties are css/properties.zig's.

const std = @import("std");

pub const Family = enum {
    /// The touch events' handlers. They work, and pages take them for a phone: with them no card of GitHub's opened over a name.
    touch,
    /// What a phone does and a computer does not: nothing turns a computer, and nothing in Crane lists a page's offline content for its user.
    phone,
    /// Its authors gave it up, or the last browser that had it took it out. Nothing is behind it in Crane: a null, or a handler that nothing calls.
    given_up,
    /// Not the name that the specification's own text goes by. Nothing is behind it in Crane: no event has that name.
    wrong_name,
    /// The browsers of phones alone have it, and it does its work in Crane. It stays.
    phone_works,
    /// A browser is building it: behind a flag, in a preview, or in the next version. It stays.
    building,
    /// In a specification, and in no browser of a computer or a phone. It stays.
    paper,
};

/// What the client of a tab may emulate.
pub const Emulated = enum { touch, phone };

pub const Member = struct {
    interface: []const u8,
    member: []const u8,
    family: Family,
    why: []const u8,
    /// Off, the member is on the objects of the pages of a tab whose client emulates this: the `emulated_properties` of the interfaces that have it.
    back: ?Emulated = null,
};

/// The table and the families that are off: the live ones, unless a run's CodegenConfig gives others (a test's fixtures).
pub const Choice = struct {
    table: []const Member = &table,
    off: std.EnumSet(Family) = off,

    /// The entry of a member that is off, or null. `name` is the member's IDL name or the one its functions have (a dash is an underscore there).
    pub fn hidden(self: *const Choice, interface: []const u8, name: []const u8) ?*const Member {
        const entry = find(self.table, interface, name) orelse return null;
        return if (self.off.contains(entry.family)) entry else null;
    }
};

/// The families that are off the objects: the user's word of 2026-12-26 for the 51 names of four of them, less the four that turned out to do their
/// work (`phone_works`).
pub const off: std.EnumSet(Family) = .init(.{ .touch = true, .phone = true, .given_up = true, .wrong_name = true });

const touch = "Touch Events, \"expose legacy touch event APIs\": pages take the name for the sign of a phone, so the specification has other machines go without it. Chrome and Firefox have it in a tab whose touch is emulated, and all three have it on a phone";
const orientation = "Compatibility 4.2: a browser \"must not expose them on non-Mobile platforms\"; a page that finds it waits for a turn that never comes. Chrome has it in a tab that emulates a phone, Firefox has not, and all three have it on a phone";
const pencil = "Touch Events: Safari on iOS, for its pencil. A Touch has what its maker gave it";
const portals = "Portals: \"not currently being actively pursued\" (the proposal's own README); no browser shipped it";
const fenced = "Fenced Frames: Chrome 126 to 155 had it and took it out with the element (version 156, 2026-10-20)";
const regions = "CSS Regions: Chrome took it out in 2014, Safari after it, and Firefox never had it";
const snap = "CSS Scroll Snap 2: the draft's IDL has the old name; its table of handlers and Chrome (129) have onscrollsnapchange and onscrollsnapchanging";
const quads = "CSSOM View, GeometryUtils: Chrome 161 ships it, Firefox has it behind layout.css.getBoxQuads.enabled";
const container = "Container Timing: behind a flag in Chrome (145) and Firefox (156)";
const tree = "Web Animations 2, the tree of group effects: no browser";
const font5 = "CSS Fonts 5: no browser";
const page = "CSS Paged Media 3's printers' marks: no browser";
const spatial = "CSS Spatial Navigation: no browser";
const loaf = "Long Animation Frames: no browser yet (Chrome has sourceCharPosition, another name)";
const identity = "Identity for WebRTC: no browser has this part";
const ice = "IceTransport Extensions for WebRTC: no browser has the constructor that it goes with";
const webxr = "WebXR Device API: a headset's browser at most";

pub const table = [_]Member{
    .{ .interface = "GlobalEventHandlers", .member = "ontouchstart", .family = .touch, .why = touch, .back = .touch },
    .{ .interface = "GlobalEventHandlers", .member = "ontouchend", .family = .touch, .why = touch, .back = .touch },
    .{ .interface = "GlobalEventHandlers", .member = "ontouchmove", .family = .touch, .why = touch, .back = .touch },
    .{ .interface = "GlobalEventHandlers", .member = "ontouchcancel", .family = .touch, .why = touch, .back = .touch },
    .{ .interface = "Window", .member = "orientation", .family = .phone, .why = orientation, .back = .phone },
    .{ .interface = "Window", .member = "onorientationchange", .family = .phone, .why = orientation, .back = .phone },
    .{ .interface = "HTMLBodyElement", .member = "onorientationchange", .family = .phone, .why = orientation, .back = .phone },
    .{ .interface = "ServiceWorkerGlobalScope", .member = "oncontentdelete", .family = .phone, .why = "Content Index: Chrome on Android" },

    .{ .interface = "Window", .member = "portalHost", .family = .given_up, .why = portals },
    .{ .interface = "WindowEventHandlers", .member = "onportalactivate", .family = .given_up, .why = portals },
    .{ .interface = "Window", .member = "fence", .family = .given_up, .why = fenced },
    .{ .interface = "GlobalEventHandlers", .member = "onfencedtreeclick", .family = .given_up, .why = fenced },
    .{ .interface = "Region", .member = "getRegionFlowRanges", .family = .given_up, .why = regions },
    .{ .interface = "Region", .member = "regionOverset", .family = .given_up, .why = regions },
    .{ .interface = "LanguageModel", .member = "onquotaoverflow", .family = .given_up, .why = "Prompt API: \"DEPRECATED: This attribute is only available in extension contexts\"; oncontextoverflow took its place" },

    .{ .interface = "GlobalEventHandlers", .member = "onsnapchanged", .family = .wrong_name, .why = snap },
    .{ .interface = "GlobalEventHandlers", .member = "onsnapchanging", .family = .wrong_name, .why = snap },

    .{ .interface = "HTMLInputElement", .member = "capture", .family = .phone_works, .why = "HTML Media Capture: all three have it on a phone, for its camera. It reflects its content attribute" },
    .{ .interface = "Touch", .member = "altitudeAngle", .family = .phone_works, .why = pencil },
    .{ .interface = "Touch", .member = "azimuthAngle", .family = .phone_works, .why = pencil },
    .{ .interface = "Touch", .member = "touchType", .family = .phone_works, .why = pencil },

    .{ .interface = "GeometryUtils", .member = "getBoxQuads", .family = .building, .why = quads },
    .{ .interface = "HTMLElement", .member = "scrollParent", .family = .building, .why = "CSSOM View: behind a flag in Chrome (139)" },
    .{ .interface = "HTMLElement", .member = "containerTiming", .family = .building, .why = container },
    .{ .interface = "HTMLElement", .member = "containerTimingIgnore", .family = .building, .why = container },
    .{ .interface = "PerformanceEventTiming", .member = "targetSelector", .family = .building, .why = "Event Timing: behind a flag in Chrome (143)" },
    .{ .interface = "CSS", .member = "layoutWorklet", .family = .building, .why = "CSS Layout API: behind a flag in Chrome (65)" },
    .{ .interface = "XRSession", .member = "onframeratechange", .family = .building, .why = "WebXR Device API: behind a flag in Chrome (113)" },
    .{ .interface = "AudioSession", .member = "onstatechange", .family = .building, .why = "Audio Session: in Firefox's preview" },

    .{ .interface = "AnimationEffect", .member = "parent", .family = .paper, .why = tree },
    .{ .interface = "AnimationEffect", .member = "previousSibling", .family = .paper, .why = tree },
    .{ .interface = "AnimationEffect", .member = "nextSibling", .family = .paper, .why = tree },
    .{ .interface = "AnimationEffect", .member = "before", .family = .paper, .why = tree },
    .{ .interface = "AnimationEffect", .member = "after", .family = .paper, .why = tree },
    .{ .interface = "AnimationEffect", .member = "replace", .family = .paper, .why = tree },
    .{ .interface = "AnimationEffect", .member = "remove", .family = .paper, .why = tree },
    .{ .interface = "AnimationTimeline", .member = "play", .family = .paper, .why = "Web Animations 2: no browser" },
    .{ .interface = "CSSFontFaceDescriptors", .member = "fontNamedInstance", .family = .paper, .why = font5 },
    .{ .interface = "CSSFontFaceDescriptors", .member = "font-named-instance", .family = .paper, .why = font5 },
    .{ .interface = "CSSFontFaceDescriptors", .member = "fontSize", .family = .paper, .why = font5 },
    .{ .interface = "CSSFontFaceDescriptors", .member = "font-size", .family = .paper, .why = font5 },
    .{ .interface = "CSSFontFaceDescriptors", .member = "superscriptPositionOverride", .family = .paper, .why = font5 },
    .{ .interface = "CSSFontFaceDescriptors", .member = "superscript-position-override", .family = .paper, .why = font5 },
    .{ .interface = "CSSFontFaceDescriptors", .member = "subscriptPositionOverride", .family = .paper, .why = font5 },
    .{ .interface = "CSSFontFaceDescriptors", .member = "subscript-position-override", .family = .paper, .why = font5 },
    .{ .interface = "CSSFontFaceDescriptors", .member = "superscriptSizeOverride", .family = .paper, .why = font5 },
    .{ .interface = "CSSFontFaceDescriptors", .member = "superscript-size-override", .family = .paper, .why = font5 },
    .{ .interface = "CSSFontFaceDescriptors", .member = "subscriptSizeOverride", .family = .paper, .why = font5 },
    .{ .interface = "CSSFontFaceDescriptors", .member = "subscript-size-override", .family = .paper, .why = font5 },
    .{ .interface = "CSSPageDescriptors", .member = "marks", .family = .paper, .why = page },
    .{ .interface = "CSSPageDescriptors", .member = "bleed", .family = .paper, .why = page },
    .{ .interface = "Element", .member = "getSpatialNavigationContainer", .family = .paper, .why = spatial },
    .{ .interface = "Element", .member = "focusableAreas", .family = .paper, .why = spatial },
    .{ .interface = "Element", .member = "spatialNavigationSearch", .family = .paper, .why = spatial },
    .{ .interface = "CSS", .member = "animationWorklet", .family = .paper, .why = "CSS Animation Worklet API: no browser" },
    .{ .interface = "HTMLImageElement", .member = "controls", .family = .paper, .why = "HTML: no browser yet" },
    .{ .interface = "HTMLInputElement", .member = "hspace", .family = .paper, .why = "HTML 16.3: no browser" },
    .{ .interface = "HTMLInputElement", .member = "vspace", .family = .paper, .why = "HTML 16.3: no browser" },
    .{ .interface = "PerformanceEntry", .member = "id", .family = .paper, .why = "Performance Timeline: no browser (Chrome has navigationId, another name)" },
    .{ .interface = "PerformanceScriptTiming", .member = "sourceLine", .family = .paper, .why = loaf },
    .{ .interface = "PerformanceScriptTiming", .member = "sourceColumn", .family = .paper, .why = loaf },
    .{ .interface = "TouchEvent", .member = "getModifierState", .family = .paper, .why = "Touch Events: no browser" },
    .{ .interface = "Client", .member = "lifecycleState", .family = .paper, .why = "Page Lifecycle: no browser" },
    .{ .interface = "FetchEvent", .member = "replacesClientId", .family = .paper, .why = "Service Workers: no browser" },
    .{ .interface = "Keyboard", .member = "onlayoutchange", .family = .paper, .why = "Keyboard Map: no browser" },
    .{ .interface = "CaptureController", .member = "oncapturedmousechange", .family = .paper, .why = "Captured Mouse Events: no browser" },
    .{ .interface = "MediaDevices", .member = "oncaptureaction", .family = .paper, .why = "The Capture-Handle Actions Mechanism: no browser" },
    .{ .interface = "MediaStreamTrack", .member = "onisolationchange", .family = .paper, .why = identity },
    .{ .interface = "RTCPeerConnection", .member = "idpErrorInfo", .family = .paper, .why = identity },
    .{ .interface = "RTCIceTransport", .member = "onerror", .family = .paper, .why = ice },
    .{ .interface = "RTCIceTransport", .member = "onicecandidate", .family = .paper, .why = ice },
    .{ .interface = "RTCRtpScriptTransformer", .member = "onkeyframerequest", .family = .paper, .why = "WebRTC Encoded Transform: no browser" },
    .{ .interface = "XRSession", .member = "frameRate", .family = .paper, .why = webxr },
    .{ .interface = "XRSession", .member = "supportedFrameRates", .family = .paper, .why = webxr },
    .{ .interface = "XRPose", .member = "linearVelocity", .family = .paper, .why = webxr },
    .{ .interface = "XRPose", .member = "angularVelocity", .family = .paper, .why = webxr },
    .{ .interface = "XRRenderState", .member = "passthroughFullyObscured", .family = .paper, .why = webxr },
    .{ .interface = "XRFrame", .member = "body", .family = .paper, .why = "WebXR Body Tracking: a headset's browser at most" },
    .{ .interface = "XRWebGLDepthInformation", .member = "imageIndex", .family = .paper, .why = "WebXR Depth Sensing: a headset's browser at most" },
};

fn sameName(member: []const u8, name: []const u8) bool {
    if (member.len != name.len) return false;
    for (member, name) |a, b| if (a != b and !(a == '-' and b == '_')) return false;
    return true;
}

/// The entry of `interface`'s member `name`, in `entries`.
pub fn find(entries: []const Member, interface: []const u8, name: []const u8) ?*const Member {
    for (entries) |*entry| {
        if (std.mem.eql(u8, entry.interface, interface) and sameName(entry.member, name)) return entry;
    }
    return null;
}

test "each member is named once, with its reason" {
    for (&table, 0..) |*entry, i| {
        try std.testing.expect(entry.why.len > 0);
        for (table[i + 1 ..]) |other| try std.testing.expect(!(std.mem.eql(u8, entry.interface, other.interface) and std.mem.eql(u8, entry.member, other.member)));
    }
}

test "a member is found by its own name and by its functions'" {
    try std.testing.expect(find(&table, "CSSFontFaceDescriptors", "font-size").?.family == .paper);
    try std.testing.expect(find(&table, "CSSFontFaceDescriptors", "font_size").?.family == .paper);
    try std.testing.expect(find(&table, "CSSFontFaceDescriptors", "font-weight") == null);
    try std.testing.expect(find(&table, "Element", "ontouchstart") == null);
}

test "what does its work stays, and so does what a browser is building or a specification alone has" {
    const live: Choice = .{};
    for (&table) |*entry| try std.testing.expectEqual(live.off.contains(entry.family), live.hidden(entry.interface, entry.member) != null);
    for ([_]Family{ .phone_works, .building, .paper }) |family| try std.testing.expect(!off.contains(family));
    try std.testing.expect(live.hidden("HTMLInputElement", "capture") == null);
}
