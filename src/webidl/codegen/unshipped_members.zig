//! The members that Crane has and no browser on a desktop shows (GitHub #145), by family, and which families are off the objects.
//!
//! A specification's IDL is where Crane's members come from, so Crane has what is only a proposal, what its authors gave up, and what is there on a
//! phone alone. A member of a family in `off` is implemented and not exposed: its function in the module's `implemented` table is `false`, as a
//! NotImplemented stub's is (stubs.zig, GitHub #216), so no Meta table has it and script cannot see it. Taking a family off is one word here and
//! `zig build codegen -- --dest-root src/webidl/`.
//!
//! `off` changes only with the user's own word for the family: the rule of 2026-12-09 ("restore": interface_object_removals.zig) holds for members too.
//!
//! An entry names the interface, mixin or namespace that DECLARES the member (a mixin's is off wherever the mixin is included) and why it is in its
//! family. Codegen stops on an entry whose member the IDL no longer declares (ir.zig `checkUnshippedMembers`), so the snapshot update that drops the
//! member drops its entry. An entry goes, too, when a browser ships the member.
//!
//! Counted beside Chrome 160, Firefox 162 and Safari 27.3 on a desktop, and MDN's compatibility data (8.1.14, 2026-12-17) for the phones.
//! Interfaces that no browser has are not here: they stay (2026-12-09). Nor are the CSS properties: css/properties.zig is their table.

const std = @import("std");

pub const Family = enum {
    /// The touch events' handlers, which a page takes for a phone.
    touch,
    /// What else a phone has and a computer has not.
    phone,
    /// Its authors gave it up, or the last browser that had it took it out.
    given_up,
    /// Not the name that the specification's own text and the browsers have.
    wrong_name,
    /// A browser is building it: behind a flag, in a preview, or in the next version.
    building,
    /// In a specification, and in no browser of a computer or a phone.
    paper,
};

/// What the client of a tab may emulate.
pub const Emulated = enum { touch, phone };

pub const Member = struct {
    interface: []const u8,
    member: []const u8,
    family: Family,
    why: []const u8,
    /// Off, the member - an event handler - is on the objects of the pages of a tab whose client emulates this, as in Chrome: the
    /// `emulated_properties` of the interfaces that have it.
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

/// The families that are off the objects.
pub const off: std.EnumSet(Family) = .init(.{ .touch = true, .phone = true, .given_up = true, .wrong_name = true });

const touch = "Touch Events, \"expose legacy touch event APIs\": pages take the name for a phone. Chrome has it with a touch screen alone, Firefox and Safari on a computer never";
const orientation = "Compatibility: phones have it (Chrome, Firefox and Samsung Internet on Android, Safari on iOS), and no computer but one that emulates a phone (Chrome)";
const pencil = "Touch Events: Safari on iOS alone, for its pencil";
const portals = "Portals: \"not currently being actively pursued\" (the proposal's own README); no browser shipped it";
const fenced = "Fenced Frames: Chrome 126 to 155 had it and took it out with the element (version 156, 2026-10-20)";
const regions = "CSS Regions: Chrome took it out in 2014, Safari after it, and no browser has it";
const snap = "CSS Scroll Snap 2: the draft's IDL has the old name; its table of handlers and Chrome (129) have onscrollsnapchange and onscrollsnapchanging";
const quads = "CSSOM View, GeometryUtils: Chrome 161 ships it, Firefox has it behind layout.css.getBoxQuads.enabled";
const container = "Container Timing: behind a flag in Chrome (145) and Firefox (156)";
const tree = "Web Animations 2, the tree of group effects: no browser";
const font5 = "CSS Fonts 5: no browser";
const page = "CSS Paged Media 3's printers' marks: no browser";
const spatial = "CSS Spatial Navigation: no browser";
const loaf = "Long Animation Frames: no browser yet (Chrome has sourceCharPosition)";
const identity = "Identity for WebRTC: no browser has this part";
const ice = "IceTransport Extensions for WebRTC: no browser has the constructor that it goes with";
const webxr = "WebXR Device API: a headset's browser at most";

pub const table = [_]Member{
    .{ .interface = "GlobalEventHandlers", .member = "ontouchstart", .family = .touch, .why = touch, .back = .touch },
    .{ .interface = "GlobalEventHandlers", .member = "ontouchend", .family = .touch, .why = touch, .back = .touch },
    .{ .interface = "GlobalEventHandlers", .member = "ontouchmove", .family = .touch, .why = touch, .back = .touch },
    .{ .interface = "GlobalEventHandlers", .member = "ontouchcancel", .family = .touch, .why = touch, .back = .touch },
    .{ .interface = "Window", .member = "onorientationchange", .family = .phone, .why = orientation, .back = .phone },
    .{ .interface = "HTMLBodyElement", .member = "onorientationchange", .family = .phone, .why = orientation, .back = .phone },
    .{ .interface = "HTMLInputElement", .member = "capture", .family = .phone, .why = "HTML Media Capture: phones have it (Chrome and Firefox on Android, Safari on iOS), for their cameras" },
    .{ .interface = "Touch", .member = "altitudeAngle", .family = .phone, .why = pencil },
    .{ .interface = "Touch", .member = "azimuthAngle", .family = .phone, .why = pencil },
    .{ .interface = "Touch", .member = "touchType", .family = .phone, .why = pencil },
    .{ .interface = "ServiceWorkerGlobalScope", .member = "oncontentdelete", .family = .phone, .why = "Content Index: Chrome on Android alone" },

    .{ .interface = "Window", .member = "portalHost", .family = .given_up, .why = portals },
    .{ .interface = "WindowEventHandlers", .member = "onportalactivate", .family = .given_up, .why = portals },
    .{ .interface = "Window", .member = "fence", .family = .given_up, .why = fenced },
    .{ .interface = "GlobalEventHandlers", .member = "onfencedtreeclick", .family = .given_up, .why = fenced },
    .{ .interface = "Region", .member = "getRegionFlowRanges", .family = .given_up, .why = regions },
    .{ .interface = "Region", .member = "regionOverset", .family = .given_up, .why = regions },
    .{ .interface = "LanguageModel", .member = "onquotaoverflow", .family = .given_up, .why = "Prompt API: \"DEPRECATED: This attribute is only available in extension contexts\"; oncontextoverflow took its place" },

    .{ .interface = "GlobalEventHandlers", .member = "onsnapchanged", .family = .wrong_name, .why = snap },
    .{ .interface = "GlobalEventHandlers", .member = "onsnapchanging", .family = .wrong_name, .why = snap },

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
    .{ .interface = "PerformanceEntry", .member = "id", .family = .paper, .why = "Performance Timeline: no browser (Chrome has navigationId)" },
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

test "nothing is off without the user's word" {
    const live: Choice = .{};
    for (&table) |*entry| try std.testing.expectEqual(live.off.contains(entry.family), live.hidden(entry.interface, entry.member) != null);
    try std.testing.expectEqual(@as(usize, 0), off.count());
}
