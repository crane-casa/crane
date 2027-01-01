//! Which boxes of a page a point may be on, found without asking each of them (GitHub #2278). A page has thousands of boxes and a point is on a dozen.
//!
//! The boxes stand in painting order, and those beside one another there are mostly beside one another on the page too: so they are taken in groups of `few`, each with the smallest rectangle around
//! its boxes, and those groups in groups again. A point that is not in a group's rectangle is on no box of it.
//!
//! What moves boxes together is a `Plane`: what they are scrolled in, what turns them, and whether they stay where they are when the page is scrolled. The rectangles are as the layout has the boxes,
//! with nothing scrolled, stuck or transformed, and the point is taken to each plane once for a question. So a map stands until a box is another one or elsewhere (`DocumentLayout.places_epoch`) or
//! they are painted in another order, however the page is scrolled, animated or painted. A group has a rectangle for each plane that its boxes are in. Where these are too many, one stands for what is in a scroll container that is the
//! box of that itself, in the plane around it: nothing in it is seen outside (`Maker.lift`).

const std = @import("std");
const builtin = @import("builtin");
const hot = @import("invariant").hot;
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const fragments = @import("fragments.zig");
const moved = @import("moved.zig");
const scroll = @import("scroll.zig");
const style_mod = @import("style.zig");

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const Origin = box_tree.Origin;
const Point = platform.Point;
const Rect = platform.Rect;
const Tree = box_tree.Tree;
const Turn = box_tree.Turn;

const left = style_mod.left;
const top = style_mod.top;

pub const Map = struct {
    /// Of which boxes it was made (`DocumentLayout.places_epoch`).
    epoch: u64 = 0,
    /// What each box's position and fragments are from (`Tree.flowOrigin`), by box, in the space that its plane has.
    points: std.ArrayList(Point) = .empty,
    plane_of: std.ArrayList(u32) = .empty,
    planes: std.ArrayList(Plane) = .empty,
    /// The boxes that a point may be on, in painting order.
    order: std.ArrayList(Index) = .empty,
    /// One of them is a list item, which may have a marker beside it (hit_test.zig `besideItem`).
    has_items: bool = false,
    /// Around each `few` of them, and around each `few` of those.
    groups: [2]std.ArrayList(Group) = @splat(.empty),
    areas: std.ArrayList(Area) = .empty,
    /// Which question it is now (`Plane.asked`).
    question: u64 = 0,
    /// For tests: how many steps the walks of all questions made, each over a box or a group that was left out.
    looked_at: if (builtin.is_test) usize else void = if (builtin.is_test) 0 else {},

    pub const few = 24;

    pub const Plane = struct {
        /// The box around its boxes, or one of them, for which a point is elsewhere than for what is around it (`moved.Matrices.hasPlaceOfItsOwn`), and the plane of what is around that; none in a
        /// plane where nothing is transformed.
        moved_by: Index = box_tree.none,
        outer: u32 = 0,
        /// The scroll container around them.
        scrolled_in: Index = box_tree.none,
        /// The nearest box, one of them or around them, that sticks, or that stays where it is while one around it sticks (sticky.zig): how far is asked with each question.
        stuck_by: Index = box_tree.none,
        /// They stay when the page is scrolled.
        is_fixed: bool = false,
        turn: Turn = .{},
        /// The plane of the scroll container; `Area.unknown` where that is transformed otherwise than what is in it, and where there is none.
        around: u32 = Area.unknown,

        /// Where the point is for them, for the question `asked`.
        asked: u64 = 0,
        place: moved.Matrices.Place = undefined,
        pixel: Rect = undefined,
        point: Point = undefined,

        /// How far what sticks is from where the flow has it: the box itself, and those around it (sticky.zig `stick`).
        fn stuck(self: *const Plane, tree: *const Tree) Point {
            var by: Point = .{};
            var at = self.stuck_by;
            while (at != box_tree.none) : (at = tree.get(at).parent) {
                if (!tree.get(at).flags.offset or tree.get(at).style.position == .relative) continue;
                const own = tree.offsetOf(at);
                by = .{ .x = by.x + own.x, .y = by.y + own.y };
            }
            return by;
        }

        fn isAs(self: *const Plane, other: *const Plane) bool {
            return self.moved_by == other.moved_by and self.scrolled_in == other.scrolled_in and self.stuck_by == other.stuck_by and self.is_fixed == other.is_fixed and std.meta.eql(self.turn, other.turn);
        }
    };

    /// The areas of a group: `count` from `from` on; `too_many`: no point is out of it.
    pub const Group = struct {
        from: u32 = 0,
        count: u32 = 0,

        const too_many = std.math.maxInt(u32);
    };

    /// The rectangle around some boxes of one plane.
    pub const Area = struct {
        x: f64 = std.math.inf(f64),
        y: f64 = std.math.inf(f64),
        end_x: f64 = -std.math.inf(f64),
        end_y: f64 = -std.math.inf(f64),
        plane: u32,

        const unknown = std.math.maxInt(u32);

        fn isEmpty(self: *const Area) bool {
            return !(self.end_x > self.x and self.end_y > self.y);
        }

        fn take(self: *Area, other: *const Area) void {
            self.x = @min(self.x, other.x);
            self.y = @min(self.y, other.y);
            self.end_x = @max(self.end_x, other.end_x);
            self.end_y = @max(self.end_y, other.end_y);
        }

        fn takeRect(self: *Area, rect: *const Rect, from: Point) void {
            // (Nothing is in one without a size.)
            if (!(rect.width > 0 and rect.height > 0)) return;
            self.take(&.{ .x = from.x + rect.x, .y = from.y + rect.y, .end_x = from.x + rect.x + rect.width, .end_y = from.y + rect.y + rect.height, .plane = self.plane });
        }
    };

    /// Makes it anew, of the boxes as they are in `epoch`, in the memory that it has.
    pub fn make(self: *Map, tree: *const Tree, painted: []const Index, epoch: u64, frame: fragments.Frame, allocator: Allocator) Allocator.Error!void {
        const count = tree.boxes.items.len;
        try self.points.resize(allocator, count);
        try self.plane_of.resize(allocator, count);
        self.planes.clearRetainingCapacity();
        try self.planes.append(allocator, .{});
        var maker: Maker = .{ .tree = tree, .frame = frame, .allocator = allocator, .map = self };
        defer maker.numbers.deinit(allocator);
        var none: ?u32 = null;
        const page: Origin = if (tree.has_turned) tree.contentOrigin(box_tree.none) else .{};
        if (tree.root != box_tree.none) try maker.visit(tree.root, .{ .x = page.x, .y = page.y }, &page.turn, 0, &none);
        self.order.clearRetainingCapacity();
        try self.order.ensureTotalCapacity(allocator, painted.len);
        self.has_items = false;
        for (painted) |index| if (canBeHit(tree, index)) {
            self.order.appendAssumeCapacity(index);
            self.has_items = self.has_items or tree.get(index).style.display.list_item;
        };
        self.areas.clearRetainingCapacity();
        const boxes = self.order.items;
        const near = &self.groups[0];
        try near.resize(allocator, (boxes.len + few - 1) / few);
        for (near.items, 0..) |*own, i| {
            var here: Maker.Areas = .{};
            for (boxes[i * few ..][0..@min(few, boxes.len - i * few)]) |index| maker.add(&here, &areaOf(tree, index, self.points.items[index], self.plane_of.items[index]));
            own.* = try here.keep(allocator, &self.areas);
        }
        const far = &self.groups[1];
        try far.resize(allocator, (near.items.len + few - 1) / few);
        for (far.items, 0..) |*own, i| {
            var here: Maker.Areas = .{};
            for (near.items[i * few ..][0..@min(few, near.items.len - i * few)]) |group| {
                if (group.count == Group.too_many) here.is_full = true else for (self.areas.items[group.from..][0..group.count]) |area| maker.add(&here, &area);
            }
            own.* = try here.keep(allocator, &self.areas);
        }
        self.epoch = epoch;
    }

    pub fn deinit(self: *Map, allocator: Allocator) void {
        self.points.deinit(allocator);
        self.plane_of.deinit(allocator);
        self.planes.deinit(allocator);
        self.order.deinit(allocator);
        for (&self.groups) |*own| own.deinit(allocator);
        self.areas.deinit(allocator);
        self.* = undefined;
    }

    /// Whether every box is where the map has it, for the frame that it is asked with: each asked by itself. For Debug.
    pub fn isRight(self: *const Map, tree: *const Tree) bool {
        for (self.order.items) |index| {
            const plane = &self.planes.items[self.plane_of.items[index]];
            const own = self.points.items[index];
            const stuck = plane.stuck(tree);
            const now = tree.flowOrigin(index);
            const least = leastOf(tree, index);
            if (@abs(own.x + stuck.x - now.x) > least or @abs(own.y + stuck.y - now.y) > least or !std.meta.eql(plane.turn, now.turn)) return false;
        }
        return true;
    }

    /// Less than this is what places leave that are added up in another order.
    const hair = 1.0 / 1024.0;

    /// The same for box `index`. (Numbers of 2^51 px are half a pixel apart, and some box that it is in may be so far from where it is: GitHub #2463.)
    fn leastOf(tree: *const Tree, index: Index) f64 {
        var far: f64 = 0;
        var at = index;
        while (at != box_tree.none) : (at = tree.get(at).parent) {
            const box = tree.get(at);
            const by = tree.offsetOf(at);
            far = @max(far, @abs(box.x), @abs(box.y), @abs(by.x), @abs(by.y));
        }
        return @max(hair, far * 64 * std.math.floatEps(f64));
    }

    /// Nothing of a table's row is painted for a point to be on, nor of a group of them or a column: the cells are what is there, and the table (Chrome,
    /// Firefox). What is no part of a table has a cell of nobody around it, which stands for the row's element.
    fn canBeHit(tree: *const Tree, index: Index) bool {
        const box = tree.get(index);
        // An svg element is there whatever it says of itself: who asks knows
        // what of its drawing is (protocol 6.9 hitTest).
        return (box.replaced == .svg or box.style.visibility == .visible) and !box.part().isBare();
    }

    fn areaOf(tree: *const Tree, index: Index, from: Point, plane: u32) Area {
        const box = tree.get(index);
        var out: Area = .{ .plane = plane };
        if (tree.piecesOf(index)) |pieces| {
            for (pieces) |*piece| out.takeRect(piece, .{ .x = from.x + box.x, .y = from.y + box.y });
        } else if (box.kind == .inline_box or box.kind == .text) {
            for (tree.shownFragments(index)) |*piece| out.takeRect(piece, from);
        } else out.takeRect(&.{ .x = box.x, .y = box.y, .width = box.width, .height = box.height }, from);
        // (What stands beside a list item is known when a point is there: hit_test.zig `besideItem`. It may be as wide as it likes.)
        if (box.style.display.list_item and out.end_y > out.y) {
            const is_level = box.style.writing_mode == .horizontal_tb and box.style.space == 0;
            if (!is_level or box.style.direction != .rtl) out.x = -std.math.inf(f64);
            if (!is_level or box.style.direction == .rtl) out.end_x = std.math.inf(f64);
            if (!is_level) out.y, out.end_y = .{ -std.math.inf(f64), std.math.inf(f64) };
        }
        return out;
    }

    /// Goes over the boxes that `point` may be on, the topmost first.
    pub const Walk = struct {
        map: *Map,
        seen: *const Seen,
        at: usize,
        /// Every box of the group that `at` is in may have it.
        is_in: bool = false,

        pub fn next(self: *Walk) callconv(hot) ?Index {
            while (self.at != 0) {
                const i = self.at - 1;
                if (builtin.is_test) self.map.looked_at += 1;
                if (!self.is_in or self.at % few == 0) {
                    const group = i / few;
                    if (self.at % (few * few) == 0 or !self.is_in and group == self.map.groups[0].items.len - 1) if (!self.seen.isIn(self.map.groups[1].items[group / few])) {
                        self.at = group / few * few * few;
                        self.is_in = false;
                        continue;
                    };
                    if (!self.seen.isIn(self.map.groups[0].items[group])) {
                        self.at = group * few;
                        self.is_in = false;
                        continue;
                    }
                    self.is_in = true;
                }
                self.at = i;
                return self.map.order.items[i];
            }
            return null;
        }
    };

    /// One question: where `point` of the viewport is, for each plane that it is asked of.
    pub const Seen = struct {
        map: *Map,
        tree: *const Tree,
        frame: fragments.Frame,
        at: Point,

        pub fn walk(self: *const Seen) Walk {
            return .{ .map = self.map, .seen = self, .at = self.map.order.items.len };
        }

        /// Where it is for box `index`: `Plane.pixel`, `point` and `place`.
        pub fn of(self: *const Seen, index: Index) callconv(hot) *const Plane {
            return self.onPlane(self.map.plane_of.items[index]);
        }

        fn onPlane(self: *const Seen, number: u32) *const Plane {
            const plane = &self.map.planes.items[number];
            if (plane.asked != self.map.question) self.ask(plane);
            return plane;
        }

        noinline fn ask(self: *const Seen, plane: *Plane) void {
            plane.asked = self.map.question;
            plane.place = if (plane.moved_by == box_tree.none)
                .{ .point = self.at, .pixel = moved.pixelAt(self.at) }
            else
                (moved.Matrices{ .tree = self.tree, .frame = self.frame }).placeIn(plane.moved_by, self.at, &self.onPlane(plane.outer).place);
            // A box is laid out in the document's coordinates, which the viewport's scroll moves - except a box in a position: fixed subtree, placed against
            // the viewport itself (fragments.inFixedSubtree; CSS 2 9.6.1) [ruling lazy635-15].
            var by: Point = if (plane.is_fixed) .{} else self.frame.scroll;
            if (self.frame.positions) |positions| if (plane.scrolled_in != box_tree.none) {
                const inside = scroll.positionOf(self.tree, positions, plane.scrolled_in);
                const around = scroll.moved(self.tree, positions, plane.scrolled_in);
                by = .{ .x = by.x + inside.x + around.x, .y = by.y + inside.y + around.y };
            };
            if (plane.stuck_by != box_tree.none) {
                const stuck = plane.stuck(self.tree);
                by = .{ .x = by.x - stuck.x, .y = by.y - stuck.y };
            }
            const pixel = plane.place.pixel;
            const back = plane.turn.back();
            plane.pixel = back.rect(.{ .x = pixel.x + by.x, .y = pixel.y + by.y, .width = pixel.width, .height = pixel.height });
            const point = back.rect(.{ .x = plane.place.point.x + by.x, .y = plane.place.point.y + by.y });
            plane.point = .{ .x = point.x, .y = point.y };
        }

        /// Whether a walk passes over the box at `i` in the painting order.
        pub fn leavesOut(self: *const Seen, i: usize) bool {
            return !self.isIn(self.map.groups[1].items[i / few / few]) or !self.isIn(self.map.groups[0].items[i / few]);
        }

        /// Whether a part of the pixel is in an area of `group`. (A point that a plane has not got is in none.)
        fn isIn(self: *const Seen, group: Group) bool {
            if (group.count == Group.too_many) return true;
            for (self.map.areas.items[group.from..][0..group.count]) |*area| {
                const pixel = &self.onPlane(area.plane).pixel;
                if (pixel.y < area.end_y and pixel.y + pixel.height >= area.y and pixel.x < area.end_x and pixel.x + pixel.width >= area.x) return true;
            }
            return false;
        }
    };

    pub fn see(self: *Map, tree: *const Tree, frame: fragments.Frame, point: Point) Seen {
        self.question += 1;
        return .{ .map = self, .tree = tree, .frame = frame, .at = point };
    }
};

const Maker = struct {
    /// Those of a group, one for each plane.
    const Areas = struct {
        room: [most + 1]Map.Area = undefined,
        len: usize = 0,
        /// The one that was added to last: what is beside a box is mostly on its plane.
        last: usize = 0,
        is_full: bool = false,

        /// More than this are asked no quicker than the boxes themselves.
        const most = 4;

        fn keep(self: *const Areas, allocator: Allocator, into: *std.ArrayList(Map.Area)) Allocator.Error!Map.Group {
            if (self.is_full) return .{ .count = Map.Group.too_many };
            const from = into.items.len;
            try into.appendSlice(allocator, self.room[0..self.len]);
            return .{ .from = @intCast(from), .count = @intCast(self.len) };
        }
    };

    fn add(self: *const Maker, to: *Areas, area: *const Map.Area) callconv(hot) void {
        if (area.isEmpty()) return;
        if (to.last < to.len and to.room[to.last].plane == area.plane) return to.room[to.last].take(area);
        self.addElsewhere(to, area);
    }

    noinline fn addElsewhere(self: *const Maker, to: *Areas, area: *const Map.Area) void {
        if (to.is_full) return;
        var one = area.*;
        while (true) {
            for (to.room[0..to.len], 0..) |*own, i| if (own.plane == one.plane) {
                to.last = i;
                return own.take(&one);
            };
            to.room[to.len] = one;
            to.last = to.len;
            to.len += 1;
            if (to.len <= Areas.most) return;
            // The one that is the farthest in goes to the plane around it, where it may meet another one.
            var deepest: ?usize = null;
            var depth: usize = 0;
            for (to.room[0..to.len], 0..) |*own, i| {
                const its = self.depthOf(own.plane);
                if (its > depth) {
                    deepest = i;
                    depth = its;
                }
            }
            const i = deepest orelse {
                to.is_full = true;
                to.len = 0;
                return;
            };
            one = self.lift(&to.room[i]);
            to.len -= 1;
            to.room[i] = to.room[to.len];
        }
    }

    /// In how many scroll containers what is on plane `number` is, as far as each can stand for what is in it.
    fn depthOf(self: *const Maker, number: u32) usize {
        var count: usize = 0;
        var at = self.map.planes.items[number].around;
        while (at != Map.Area.unknown) : (at = self.map.planes.items[at].around) count += 1;
        return count;
    }

    /// The box of the scroll container that `area` is in, on the plane around that: what is in the container is clipped by it, wherever it is scrolled to.
    fn lift(self: *const Maker, area: *const Map.Area) Map.Area {
        const plane = &self.map.planes.items[area.plane];
        return Map.areaOf(self.tree, plane.scrolled_in, self.map.points.items[plane.scrolled_in], plane.around);
    }

    tree: *const Tree,
    frame: fragments.Frame,
    allocator: Allocator,
    map: *Map,
    /// The planes of the boxes that are no longer around the one that is looked at, by a hash of what they are: a page may scroll in a thousand places.
    numbers: std.AutoHashMapUnmanaged(u64, u32) = .empty,

    /// Box `index`, whose parent is in plane `around`, and what is in it. `flow`: where what is in the parent begins, in the space that `turn` has. `beside`: the plane of those in the parent that
    /// nothing takes out of its flow, once one was asked.
    ///
    /// (The turn is handed on where it is: a copy of its three bytes for each box is written in parts and read as one, which a processor waits for.)
    fn visit(self: *Maker, index: Index, flow: Point, turn: *const Turn, around: u32, beside: *?u32) Allocator.Error!void {
        const tree = self.tree;
        const box = tree.get(index);
        var at = flow;
        const sticks = box.style.position == .sticky or box.out_of_flow.isPositioned() and (box.out_of_flow != .absolute or self.tree.anchors.anchored.contains(index));
        if (box.flags.offset and !(sticks and self.asksWhatSticks())) {
            const by = tree.offsetOf(index);
            at = .{ .x = at.x + by.x, .y = at.y + by.y };
        }
        self.map.points.items[index] = at;
        const plane = switch (box.out_of_flow) {
            .no, .float_left, .float_right => if (sticks or tree.any_moved and self.hasPlaceOfItsOwn(index)) try self.planeOf(index, turn, around, sticks) else beside.* orelse asked: {
                // (That of the parent, where nothing in that is scrolled nor turned otherwise.)
                const own = if (box.parent != box_tree.none and !fragments.hasScrollPosition(tree, box.parent) and (!tree.has_turned or std.meta.eql(turn.*, self.map.planes.items[around].turn)))
                    around
                else
                    try self.planeOf(index, turn, around, false);
                beside.* = own;
                break :asked own;
            },
            else => try self.planeOf(index, turn, around, sticks),
        };
        self.map.plane_of.items[index] = plane;
        if (box.first_child == box_tree.none) return;
        var shared: ?u32 = null;
        if (!box.isFrame()) return self.visitAll(index, at, turn, plane, &shared);
        const border = box.border();
        const x = border[left] + box.padding[left];
        const y = border[top] + box.padding[top] + tree.contentShift(index);
        if (box.html_role != .turned) return self.visitAll(index, .{ .x = at.x + box.x + x, .y = at.y + box.y + y }, turn, plane, &shared);
        const own = tree.turnOf(index);
        const inside = (Origin{ .x = at.x + box.x, .y = at.y + box.y, .turn = turn.* }).into(own, own.size(.{ .width = box.width, .height = box.height })).at(x, y);
        return self.visitAll(index, .{ .x = inside.x, .y = inside.y }, &inside.turn, plane, &shared);
    }

    fn visitAll(self: *Maker, parent: Index, flow: Point, turn: *const Turn, plane: u32, shared: *?u32) callconv(hot) Allocator.Error!void {
        var it = self.tree.children(parent);
        while (it.next()) |child| try self.visit(child, flow, turn, plane, shared);
    }

    fn hasPlaceOfItsOwn(self: *const Maker, index: Index) bool {
        return (moved.Matrices{ .tree = self.tree, .frame = self.frame }).hasPlaceOfItsOwn(index);
    }

    /// Whether how far something sticks is asked with each question. (Where a writing mode is turned in another a move is another one in each: the map is made anew then, root.zig `stick`.)
    fn asksWhatSticks(self: *const Maker) bool {
        return self.tree.isStuck() and !self.tree.has_turned;
    }

    fn planeOf(self: *Maker, index: Index, turn: *const Turn, around: u32, sticks: bool) Allocator.Error!u32 {
        const tree = self.tree;
        const box = tree.get(index);
        const planes = &self.map.planes;
        const plane_of = self.map.plane_of.items;
        var own = planes.items[around];
        if (tree.any_moved and self.hasPlaceOfItsOwn(index)) {
            own.moved_by = index;
            own.outer = around;
        }
        if (sticks and self.asksWhatSticks()) own.stuck_by = index;
        const holder = tree.scrolledIn(index);
        own.scrolled_in = if (holder == box_tree.none) box_tree.none else if (fragments.hasScrollPosition(tree, holder)) holder else planes.items[plane_of[holder]].scrolled_in;
        switch (box.out_of_flow) {
            .fixed => own.is_fixed = true,
            .page => own.is_fixed = false,
            else => {},
        }
        own.turn = turn.*;
        own.around = if (own.scrolled_in == box_tree.none) Map.Area.unknown else around: {
            const outer = plane_of[own.scrolled_in];
            const its = &planes.items[outer];
            if (scroll.shows(tree, own.scrolled_in, tree.sizeOf(own.scrolled_in)) == null) break :around Map.Area.unknown;
            break :around if (its.moved_by == own.moved_by and its.stuck_by == own.stuck_by and its.is_fixed == own.is_fixed and std.meta.eql(its.turn, own.turn)) outer else Map.Area.unknown;
        };
        if (own.isAs(&planes.items[around])) return around;
        var hash: std.hash.Wyhash = .init(0);
        std.hash.autoHash(&hash, .{ own.moved_by, own.scrolled_in, own.stuck_by, own.is_fixed });
        hash.update(std.mem.asBytes(&own.turn));
        const entry = try self.numbers.getOrPut(self.allocator, hash.final());
        if (entry.found_existing and own.isAs(&planes.items[entry.value_ptr.*])) return entry.value_ptr.*;
        entry.value_ptr.* = @intCast(planes.items.len);
        try planes.append(self.allocator, own);
        return entry.value_ptr.*;
    }
};
