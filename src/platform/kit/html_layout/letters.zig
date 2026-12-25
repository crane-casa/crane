//! The letters of a line of text, one after the other, with the edges between
//! them: where a caret stands, and which letter a point is nearest to. What a
//! layout adds up word by word (inline.zig `Collector.text`) is gone over letter
//! by letter here, for who asks (control_text.zig, page_text.zig).

const std = @import("std");
const platform = @import("platform");
const text_metrics = @import("text_metrics.zig");

const LayoutStyle = platform.LayoutStyle;

/// From `at` to `end` in `text`.
pub const Letters = struct {
    font: text_metrics.Font,
    transform: LayoutStyle.TextTransform,
    collapses: bool,
    text: []const u8,
    at: usize,
    end: usize,
    /// Where the next one begins.
    x: f64,
    /// Where the line has no more room: the spaces that hang there have none
    /// (inline.zig `hang`).
    most: f64 = std.math.inf(f64),
    /// What stands before the next one is a space, or the start of a line: of several
    /// spaces that collapse, the first one stands there.
    after_space: bool = true,

    pub fn of(style: *const LayoutStyle, text: []const u8, from: usize, to: usize, x: f64) Letters {
        return .{ .font = .of(style), .transform = style.text_transform, .collapses = collapsesSpaces(style), .text = text, .at = from, .end = to, .x = x };
    }

    pub const Letter = struct { from: usize, left: f64, right: f64 };

    pub fn next(self: *Letters) ?Letter {
        if (self.at >= self.end) return null;
        const from = self.at;
        const len = text_metrics.letterLength(self.text[from..self.end]);
        self.at += len;
        const before = self.x;
        self.x = @min(@max(self.most, before), before + self.widthOf(from, len));
        self.after_space = isSpace(self.text[from]);
        return .{ .from = from, .left = before, .right = self.x };
    }

    fn widthOf(self: *const Letters, from: usize, len: usize) f64 {
        const letter = self.text[from..][0..len];
        if (isSpace(letter[0])) {
            if (self.collapses and self.after_space) return 0;
            return if (letter[0] == '\t' and !self.collapses) 8 * self.font.width(" ") else self.font.width(" ");
        }
        var changed: [1]u8 = undefined;
        if (len == 1 and self.transform != .none) {
            changed[0] = switch (self.transform) {
                .uppercase => std.ascii.toUpper(letter[0]),
                .lowercase => std.ascii.toLower(letter[0]),
                .capitalize => if (from == 0 or isSpace(self.text[from - 1])) std.ascii.toUpper(letter[0]) else letter[0],
                .none => letter[0],
            };
            return self.font.width(&changed);
        }
        return self.font.width(letter);
    }

    /// Where the edge before the letter at `offset` is; behind the last one for what is
    /// after it.
    pub fn edgeAt(self: Letters, offset: usize) f64 {
        var letters = self;
        while (letters.next()) |letter| if (letter.from >= offset) return letter.left;
        return letters.x;
    }

    /// The edge of a letter that is nearest to `x`: before which one, or the end.
    pub fn nearestTo(self: Letters, x: f64) usize {
        var letters = self;
        while (letters.next()) |letter| if (x < (letter.left + letter.right) / 2) return letter.from;
        return self.end;
    }
};

pub fn isSpace(byte: u8) bool {
    return switch (byte) {
        ' ', '\t', '\n', '\r', 0x0c => true,
        else => false,
    };
}

/// Whether several spaces are one in a text of `style` (CSS Text 3 4.1.1).
pub fn collapsesSpaces(style: *const LayoutStyle) bool {
    return style.white_space_collapse == .collapse or style.white_space_collapse == .preserve_breaks;
}
