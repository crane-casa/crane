//! An event keeps the members of the dictionary its constructor was given
//! (dom.dictionary_event, GitHub #808): each attribute reads the value it was
//! initialized to, for as long as the event lives and no longer. One event of
//! each kind of member: nodes (SnapEvent), another platform object
//! (BufferedChangeEvent), a value of any type (PortalActivateEvent).
const std = @import("std");
const engine = @import("engine");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");
const testing = std.testing;

fn expectEvaluates(page: helpers.Page, expected: []const u8, source: []const u8) !void {
    const text = try page.evaluate(source);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(expected, text);
}

fn attributesAreTheMembers() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const p = document.createElement('p'), object = {}, symbol = Symbol(), ranges = () => document.createElement('video').buffered;
        \\const a = ranges(), b = ranges();
        \\const snap = new SnapEvent('scrollsnapchange', { bubbles: true, snapTargetBlock: document, snapTargetInline: p });
        \\const bare = new SnapEvent('scrollsnapchange'), nulls = new SnapEvent('x', { snapTargetBlock: null, snapTargetInline: undefined });
        \\const changed = new BufferedChangeEvent('bufferedchange', { cancelable: true, addedRanges: a, removedRanges: b });
        \\const data = value => new PortalActivateEvent('portalactivate', { data: value }).data;
        \\const facts = {
        \\  'type and flags': snap.type === 'scrollsnapchange' && snap.bubbles && !snap.cancelable && changed.cancelable && !changed.bubbles,
        \\  'nodes': snap.snapTargetBlock === document && snap.snapTargetInline === p,
        \\  'none given': bare.snapTargetBlock === null && bare.snapTargetInline === null && nulls.snapTargetBlock === null && nulls.snapTargetInline === null,
        \\  'ranges': changed.addedRanges === a && changed.removedRanges === b,
        \\  'any': data(object) === object && data(symbol) === symbol && data('text') === 'text' && data(7n) === 7n && data(-0.5) === -0.5 && data(true) === true && data(p) === p,
        \\  'any, none given': data(undefined) === null && data(null) === null && new PortalActivateEvent('x').data === null,
        \\};
        \\const refused = make => { try { make(); return false; } catch (error) { return error instanceof TypeError; } };
        \\facts['no node'] = refused(() => new SnapEvent('x', { snapTargetBlock: {} })) && refused(() => new SnapEvent('x', { snapTargetInline: window }));
        \\facts['no ranges'] = refused(() => new BufferedChangeEvent('x', { addedRanges: [] }));
        \\// w3c/media-source issue 370: the type of these attributes has no null.
        \\const none = new BufferedChangeEvent('x', { addedRanges: a });
        \\facts['ranges, none given'] = none.addedRanges === a && none.removedRanges instanceof TimeRanges && none.removedRanges.length === 0 && none.removedRanges === none.removedRanges;
        \\globalThis.report = Object.keys(facts).filter(name => !facts[name]).join('; ');
    );
    try expectEvaluates(page, "", "report");
}

test "a dictionary event's attributes are the members its constructor was given" {
    try helpers.onFreshThread(attributesAreTheMembers);
}

fn membersLiveWithTheEvent() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Only the events name their members, each of which carries a mark of the page's own.
    try page.run(
        \\globalThis.marked = (value, mark) => Object.assign(value, { mark });
        \\globalThis.ranges = mark => marked(document.createElement('video').buffered, mark);
        \\globalThis.events = [
        \\  new SnapEvent('x', { snapTargetBlock: marked(document.createElement('p'), 1), snapTargetInline: marked(document.createTextNode('t'), 2) }),
        \\  new BufferedChangeEvent('x', { addedRanges: ranges(3), removedRanges: ranges(4) }),
        \\  new PortalActivateEvent('x', { data: marked({}, 5) }),
        \\  new PortalActivateEvent('x', { data: marked(document.createElement('p'), 6) }),
        \\];
        \\globalThis.read = ([snap, changed, portal, node]) => [snap.snapTargetBlock, snap.snapTargetInline, changed.addedRanges, changed.removedRanges, portal.data, node.data].map(value => value && value.mark).join();
    );
    try page.turn();
    try page.run("collectNow()");
    try expectEvaluates(page, "1,2,3,4,5,6", "read(events)");
}

test "a dictionary event keeps its members through a collection" {
    try helpers.onFreshThread(membersLiveWithTheEvent);
}

fn cyclesAreCollected() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Each member names its event: a strong hold in either direction would keep the two for the realm's life.
    try page.run(
        \\globalThis.refs = [];
        \\for (const [make, member] of [
        \\  [value => new SnapEvent('x', { snapTargetBlock: value }), document.createElement('p')],
        \\  [value => new BufferedChangeEvent('x', { addedRanges: value }), document.createElement('video').buffered],
        \\  [value => new PortalActivateEvent('x', { data: value }), {}],
        \\  [value => new PortalActivateEvent('x', { data: value }), () => 0],
        \\]) {
        \\  member.event = make(member);
        \\  refs.push(new WeakRef(member), new WeakRef(member.event));
        \\}
    );
    try page.turn();
    try page.run("collectNow()");
    try expectEvaluates(page, "0 of 8 left", "refs.filter(ref => ref.deref()).length + ' of ' + refs.length + ' left'");
}

test "a dictionary event and a member that names it are collected together" {
    try helpers.onFreshThread(cyclesAreCollected);
}

fn nodesOfOtherDocuments() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.marked = (value, mark) => Object.assign(value, { mark });
        \\const other = document.implementation.createHTMLDocument('other');
        \\const inOther = marked(other.createElement('p'), 1);
        \\other.body.append(inOther);
        \\const frame = document.createElement('iframe');
        \\document.body.append(frame);
        \\const inFrame = marked(frame.contentDocument.createElement('p'), 2);
        \\frame.contentDocument.body.append(inFrame);
        \\globalThis.first = new SnapEvent('x', { snapTargetBlock: inOther, snapTargetInline: inFrame });
        \\// Adopted by another document while the event lives: into it, and out of the event's own.
        \\const goes = marked(document.createElement('p'), 3), comes = marked(document.implementation.createHTMLDocument('third').createElement('p'), 4);
        \\document.body.append(goes);
        \\globalThis.second = new SnapEvent('x', { snapTargetBlock: goes, snapTargetInline: comes });
        \\const taker = document.implementation.createHTMLDocument('taker');
        \\taker.body.append(goes);
        \\document.adoptNode(comes);
        \\frame.remove();
        \\globalThis.read = event => [event.snapTargetBlock, event.snapTargetInline].map(node => node ? node.mark + ' ' + (node.ownerDocument === document ? 'here' : node.ownerDocument.title || 'untitled') + (node.isConnected ? ' connected' : '') : node).join();
    );
    try page.turn();
    try page.run("collectNow()");
    try expectEvaluates(page, "1 other connected,2 untitled connected", "read(first)");
    try expectEvaluates(page, "3 taker connected,4 here", "read(second)");
}

test "a dictionary event keeps a node of another document, and one adopted while the event lives" {
    try helpers.onFreshThread(nodesOfOtherDocuments);
}

/// An event native code makes has no wrapper to trace it from until script sees it.
fn unwrappedEvents() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    // The first round makes what a realm keeps of each interface; the second must leave the bytes as it found them.
    var held: [2]i64 = undefined;
    for (&held) |*bytes| {
        const node = try interfaces.HTMLDivElement.init(realm.allocator, realm);
        // Script had it, and let it go: from here only the event keeps its wrapper, and with it the node.
        (try engine.retainValue(realm, .{ .instance = node })).release();
        const ranges = try interfaces.TimeRanges.init(realm.allocator, realm);
        const snap = try interfaces.SnapEvent.call_constructor(realm, .initInterned("x"), .passed(.{ .base = .{}, .snapTargetBlock = .passed(node) }));
        const changed = try interfaces.BufferedChangeEvent.call_constructor(realm, .initInterned("x"), .passed(.{ .base = .{}, .addedRanges = ranges, .removedRanges = ranges }));
        const portal = try interfaces.PortalActivateEvent.call_constructor(realm, .initInterned("x"), .passed(.{ .base = .{}, .data = .{ .instance = ranges } }));
        try page.run("collectNow()");
        try testing.expectEqual(@as(?*runtime.Instance, node), try interfaces.SnapEvent.get_snapTargetBlock(snap));
        try testing.expectEqual(ranges, try interfaces.BufferedChangeEvent.get_addedRanges(changed));
        try testing.expectEqual(ranges, try interfaces.BufferedChangeEvent.get_removedRanges(changed));
        for ([_]*runtime.Instance{ snap, changed, portal }) |event| {
            try testing.expect(!engine.hasWrapper(event));
            event.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(event));
        }
        try page.run("collectNow()");
        bytes.* = try handleBytes();
    }
    try testing.expectEqual(held[0], held[1]);
}

/// The global handle bytes of the Browser this thread has entered.
fn handleBytes() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, "global_handle_bytes")) return c.value;
    return error.NoSuchCounter;
}

test "a dictionary event script never saw keeps its members, and lets them go when it is freed" {
    try helpers.onFreshThread(unwrappedEvents);
}

test "engine-free: a dictionary event whose member cannot be kept is freed whole" {
    interfaces.process_hooks.startHooksForTest();
    runtime.initializeRuntime(testing.allocator);
    defer runtime.deinitializeRuntime();
    var ctx_data = try runtime.ContextData.init(testing.allocator, .{});
    defer ctx_data.deinit();
    const ctx: runtime.Context = &ctx_data;
    // A type the engine does not list, long enough to be the event's own copy.
    const event_type: runtime.DOMString = .initInterned("a-type-of-forty-characters-is-a-copy-----");
    const div = try interfaces.HTMLDivElement.init(ctx.allocator, ctx);
    defer runtime.Instance.deinit(div);
    const snap = try interfaces.SnapEvent.call_constructor(ctx, event_type, .passed(.{ .base = .{}, .snapTargetBlock = .passed(null), .snapTargetInline = .passed(div) }));
    try testing.expectEqual(@as(?*runtime.Instance, null), try interfaces.SnapEvent.get_snapTargetBlock(snap));
    try testing.expectEqual(@as(?*runtime.Instance, div), try interfaces.SnapEvent.get_snapTargetInline(snap));
    runtime.Instance.deinit(snap);
    // With no engine nothing can keep a string value of `any`: the step fails after the type was copied.
    try testing.expect(std.meta.isError(interfaces.PortalActivateEvent.call_constructor(ctx, event_type, .passed(.{ .base = .{}, .data = .fromStringRef("text") }))));
}

/// Members a constructor converts or refuses itself.
fn ownSteps() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const thrown = make => { try { make(); return 'nothing'; } catch (error) { return error; } };
        \\const id = changeId => new ClipboardChangeEvent('clipboardchange', { changeId }).changeId;
        \\const mine = new Error('of the page');
        \\const surface = (surfaceX, surfaceY) => new CapturedMouseEvent('x', { surfaceX, surfaceY });
        \\const facts = {
        \\  'a bigint not given is 0n': () => new ClipboardChangeEvent('x').changeId === 0n && id(undefined) === 0n,
        \\  'a bigint is converted as ToBigInt says': () => id(7n) === 7n && id(Object(8n)) === 8n && id('9') === 9n && id(true) === 1n,
        \\  'a number is no bigint': () => thrown(() => id(5)) instanceof TypeError,
        \\  'what valueOf throws comes out as it is': () => thrown(() => id({ valueOf() { throw mine; } })) === mine,
        \\  'an array is frozen, and the same each time': () => { const e = new ClipboardChangeEvent('x', { types: ['a'] }); return Object.isFrozen(e.types) && e.types === e.types && new ClipboardChangeEvent('x').types.length === 0; },
        \\  'a surface is a point or nowhere': () => surface(0, 5).surfaceY === 5 && surface(-1, -1).surfaceX === -1 && [[-1, 5], [5, -1], [-5, -5]].every(at => thrown(() => surface(...at)) instanceof RangeError),
        \\  'an acceleration of no numbers': () => { const motion = new DeviceMotionEvent('x', { acceleration: {} }); return motion.acceleration instanceof DeviceMotionEventAcceleration && motion.acceleration.x === null && motion.rotationRate === null && motion.interval === 0; },
        \\  'no timecode': () => Number.isNaN(new BlobEvent('x', { data: new Blob() }).timecode),
        \\  'text formats': () => { const formats = new TextFormatUpdateEvent('x', { textFormats: [new TextFormat({ rangeEnd: 3, underlineStyle: 'wavy' })] }), format = formats.getTextFormats()[0]; return format instanceof TextFormat && format === formats.getTextFormats()[0] && formats.getTextFormats() !== formats.getTextFormats() && format.rangeEnd === 3 && format.underlineStyle === 'wavy' && format.underlineThickness === 'none'; },
        \\  'createEvent': () => document.createEvent('DeviceMotionEvent').interval === 0 && document.createEvent('DeviceOrientationEvent').alpha === null,
        \\};
        \\globalThis.report = Object.keys(facts).map(name => { try { return facts[name]() ? '' : name; } catch (error) { return name + ' (' + error + ')'; } }).filter(Boolean).join('; ');
    );
    try expectEvaluates(page, "", "report");
}

test "a dictionary event's constructor converts and refuses what its own specification says" {
    try helpers.onFreshThread(ownSteps);
}

/// The events that no page has - those of a service worker's global and a worker's, and DeviceChangeEvent, which the bindings
/// leave out (interface_bindings.zig's interface_skip_list) - so their constructors are called as the binding calls them.
fn workersEvents() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const allocator = realm.allocator;
    // An object of a type that is no node, in the place of the ones a worker is given.
    const object = try interfaces.TimeRanges.init(allocator, realm);
    const owner = try engine.retainValue(realm, .{ .instance = object });
    defer owner.release();

    const sync = try made(interfaces.SyncEvent.call_constructor(realm, .initInterned("x"), .{ .base = extendable, .tag = .initInterned("a tag"), .lastChance = true }));
    defer free(sync);
    try expectText(allocator, "a tag", try interfaces.SyncEvent.get_tag(sync));
    try testing.expect(try interfaces.SyncEvent.get_lastChance(sync));
    const periodic = try made(interfaces.PeriodicSyncEvent.call_constructor(realm, .initInterned("x"), .{ .base = extendable, .tag = .initInterned("") }));
    defer free(periodic);
    try expectText(allocator, "", try interfaces.PeriodicSyncEvent.get_tag(periodic));
    const index = try made(interfaces.ContentIndexEvent.call_constructor(realm, .initInterned("x"), .{ .base = extendable, .id = .initInterned("an id") }));
    defer free(index);
    try expectText(allocator, "an id", try interfaces.ContentIndexEvent.get_id(index));
    const clicked = try made(interfaces.NotificationEvent.call_constructor(realm, .initInterned("x"), .{ .base = extendable, .notification = object }));
    defer free(clicked);
    try expectText(allocator, "", try interfaces.NotificationEvent.get_action(clicked));
    try testing.expectEqual(object, try interfaces.NotificationEvent.get_notification(clicked));
    const changed = try made(interfaces.PushSubscriptionChangeEvent.call_constructor(realm, .initInterned("x"), .passed(.{ .base = extendable, .newSubscription = object })));
    defer free(changed);
    try testing.expectEqual(@as(?*runtime.Instance, object), try interfaces.PushSubscriptionChangeEvent.get_newSubscription(changed));
    try testing.expectEqual(@as(?*runtime.Instance, null), try interfaces.PushSubscriptionChangeEvent.get_oldSubscription(changed));
    // The registration is BackgroundFetchEvent's attribute, of the event that inherits from it too.
    inline for (.{ interfaces.BackgroundFetchEvent, interfaces.BackgroundFetchUpdateUIEvent }) |Interface| {
        const fetched = try made(Interface.call_constructor(realm, .initInterned("x"), .{ .base = extendable, .registration = object }));
        defer free(fetched);
        try testing.expectEqual(object, try interfaces.BackgroundFetchEvent.get_registration(fetched));
    }

    // Push API 10.4: data is an object over the string's UTF-8.
    const bare = try made(interfaces.PushEvent.call_constructor(realm, .initInterned("x"), .passed(.{ .base = extendable })));
    defer free(bare);
    try testing.expectEqual(@as(?*runtime.Instance, null), try interfaces.PushEvent.get_data(bare));
    const push = try made(interfaces.PushEvent.call_constructor(realm, .initInterned("x"), .passed(.{ .base = extendable, .data = .{ .usvstring = "[\"\u{e9}\"]" } })));
    defer free(push);
    const data = (try interfaces.PushEvent.get_data(push)) orelse return error.NoData;
    const text = try interfaces.PushMessageData.call_text(data);
    defer allocator.free(text);
    try testing.expectEqualStrings("[\"\u{e9}\"]", text);
    const json: engine.Owned = .{ .value = try interfaces.PushMessageData.call_json(data) };
    defer json.release();
    try testing.expect(engine.isArrayExoticObject(realm, json.value));
    inline for (.{ interfaces.PushMessageData.call_bytes, interfaces.PushMessageData.call_arrayBuffer }) |read| {
        const buffer: engine.Owned = .{ .value = try read(data) };
        defer buffer.release();
        const bytes = (try engine.getCopyOfBufferSourceBytes(realm, buffer.value, testing.allocator)) orelse return error.NoBytes;
        defer testing.allocator.free(bytes);
        try testing.expectEqualStrings("[\"\u{e9}\"]", bytes);
    }
    const blob = try interfaces.PushMessageData.call_blob(data);
    defer free(blob);
    try testing.expectEqual(@as(u64, 6), try interfaces.Blob.get_size(blob));

    // Media Capture and Streams: the user inserted none of the devices that script names.
    const devices = try interfaces.DeviceChangeEvent.call_constructor(realm, .initInterned("x"), .notPassed());
    defer free(devices);
    try expectJson(realm, "[]", try interfaces.DeviceChangeEvent.get_devices(devices));
    try expectJson(realm, "[]", try interfaces.DeviceChangeEvent.get_userInsertedDevices(devices));

    // Neither of these takes a dictionary.
    const asked = try interfaces.CanMakePaymentEvent.call_constructor(realm, .initInterned("x"));
    defer free(asked);
    try expectText(allocator, "x", try interfaces.Event.get_type(asked));
    const frame = try interfaces.KeyFrameRequestEvent.call_constructor(realm, .initInterned("x"), .passed(.initInterned("hi")));
    defer free(frame);
    try expectText(allocator, "hi", (try interfaces.KeyFrameRequestEvent.get_rid(frame)) orelse return error.NoRid);
    const whole = try interfaces.KeyFrameRequestEvent.call_constructor(realm, .initInterned("x"), .notPassed());
    defer free(whole);
    try testing.expect((try interfaces.KeyFrameRequestEvent.get_rid(whole)) == null);

    // Web-based Payment Handler: the dictionaries as objects, and what stands for a member that is not given.
    const paid = try made(interfaces.PaymentRequestEvent.call_constructor(realm, .initInterned("x"), .passed(.{
        .base = extendable,
        .topOrigin = "https://top.example",
        .methodData = &.{.{ .supportedMethods = .initInterned("https://pay.example") }},
        .total = .{ .currency = .initInterned("USD"), .value = .initInterned("1.00") },
    })));
    defer free(paid);
    const origin = try interfaces.PaymentRequestEvent.get_topOrigin(paid);
    defer allocator.free(origin);
    try testing.expectEqualStrings("https://top.example", origin);
    try expectJson(realm, "[{\"supportedMethods\":\"https://pay.example\"}]", try interfaces.PaymentRequestEvent.get_methodData(paid));
    try expectJson(realm, "{\"currency\":\"USD\",\"value\":\"1.00\"}", try interfaces.PaymentRequestEvent.get_total(paid));
    try expectJson(realm, "[]", try interfaces.PaymentRequestEvent.get_modifiers(paid));
    try testing.expect((try interfaces.PaymentRequestEvent.get_paymentOptions(paid)) == null);
}

/// The ExtendableEventInit that each of their dictionaries inherits from.
const extendable: @FieldType(@typeInfo(@TypeOf(interfaces.SyncEvent.call_constructor)).@"fn".param_types[2].?, "base") = .{ .base = .{ .bubbles = true } };

/// `event`, which has the type and the flag it was made with.
fn made(event: anyerror!*runtime.Instance) !*runtime.Instance {
    const instance = try event;
    errdefer free(instance);
    try expectText(instance.ctx.allocator, "x", try interfaces.Event.get_type(instance));
    try testing.expect(try interfaces.Event.get_bubbles(instance));
    try testing.expect(!try interfaces.Event.get_cancelable(instance));
    return instance;
}

fn free(instance: *runtime.Instance) void {
    instance.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(instance));
}

/// `text` is the caller's, as a getter's result is the binding's.
fn expectText(allocator: std.mem.Allocator, expected: []const u8, text: runtime.DOMString) !void {
    var owned = text;
    defer owned.deinit(allocator);
    try testing.expectEqualStrings(expected, owned.asSlice());
}

fn expectJson(realm: runtime.Context, expected: []const u8, value: runtime.JSValue) !void {
    const owned: engine.Owned = .{ .value = value };
    defer owned.release();
    const json = try engine.serializeJsonToBytes(realm, owned.value, testing.allocator);
    defer testing.allocator.free(json);
    try testing.expectEqualStrings(expected, json);
}

test "the events that no page has return the members they were given" {
    try helpers.onFreshThread(workersEvents);
}
