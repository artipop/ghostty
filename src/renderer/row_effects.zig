//! State behind row effects in custom shaders (`iRows`): when each viewport
//! row appeared, whether it looks important, and when a row effect needs the
//! next frame. Kept apart from the renderer so that it stays easy to rebase
//! and to test.

const std = @import("std");
const shadertoy = @import("shadertoy.zig");
const terminal = @import("../terminal/main.zig");

pub const max_rows = shadertoy.max_rows;

/// How long a row that scrolled into view without being new pretends to have
/// been around. Long enough to be past any appearance animation, short
/// enough not to count as old.
const quiet_age = 1.0;

/// How often a slow fade is redrawn, in seconds.
const fade_interval = 0.5;

/// One viewport row as seen by the current update.
pub const Input = struct {
    /// `RenderState.Row.id()`.
    serial: u64,
    y: u32,
    /// Hash of the row text.
    hash: u64,
    non_blank: u32,
    /// OSC 133 prompt kind: 0 none, 1 prompt, 2 prompt continuation.
    prompt: u8,
    /// 0 normal, 1 warning, 2 error.
    importance: u8,
};

/// Describe a captured viewport row.
pub fn inputFromRow(
    id: terminal.RenderState.Row.Id,
    raw: terminal.page.Row,
    cells: []const terminal.page.Cell,
) Input {
    var hasher = std.hash.Wyhash.init(0);
    var non_blank: u32 = 0;
    // Lowercase ASCII copy of the row for keyword matching.
    var text: [512]u8 = undefined;
    var text_len: usize = 0;
    for (cells) |cell| {
        const cp: u21 = cell.codepoint();
        hasher.update(std.mem.asBytes(&cp));
        if (cp != 0 and cp != ' ') non_blank += 1;
        if (text_len < text.len) {
            text[text_len] = if (cp < 128) std.ascii.toLower(@intCast(cp)) else '?';
            text_len += 1;
        }
    }
    return .{
        .serial = id.serial,
        .y = id.y,
        .hash = hasher.final(),
        .non_blank = non_blank,
        .prompt = @backingInt(raw.semantic_prompt),
        .importance = importance(text[0..text_len]),
    };
}

/// Guess how important a line is. `line` must be lowercase.
pub fn importance(line: []const u8) u8 {
    for ([_][]const u8{ "error", "fail", "panic" }) |word| {
        if (std.mem.indexOf(u8, line, word) != null) return 2;
    }
    return if (std.mem.indexOf(u8, line, "warn") != null) 1 else 0;
}

const Row = struct {
    serial: u64,
    y: u32,
    hash: u64,
    blank: bool,
    important: bool,
    born: f64,
};

pub const Tracker = struct {
    rows: [max_rows]Row = undefined,
    len: usize = 0,
    /// The last time a row appeared.
    last_appear: f64 = -std.math.inf(f64),

    /// Take the rows of a new update and write their metadata into `out`
    /// (x prompt kind, y importance, z appeared-at, w non-blank cells).
    ///
    /// A row keeps its "appeared at" time while its id stays, so typing on it
    /// or rewriting it in place does not restart animations. A row that moved
    /// under a new id (scroll region, reflow) is recognised by its text. With
    /// `quiet` set (resize, screen switch, scrollback browsing) unknown rows
    /// are not treated as new.
    pub fn update(
        self: *Tracker,
        input: []const Input,
        now: f64,
        quiet: bool,
        out: [][4]f32,
    ) void {
        const n = @min(input.len, max_rows, out.len);
        const prev = self.rows[0..self.len];

        var born: [max_rows]?f64 = @splat(null);
        var used: [max_rows]bool = @splat(false);

        // By identity first, so that matching by text can't steal a row.
        for (input[0..n], born[0..n]) |row, *result| {
            for (prev, 0..) |old, j| {
                if (used[j] or old.serial != row.serial or old.y != row.y) continue;
                used[j] = true;
                // A blank row receiving its first text appears now.
                if (!old.blank or row.non_blank == 0) result.* = old.born;
                break;
            }
        }

        for (input[0..n], born[0..n]) |row, *result| {
            if (result.* != null or row.non_blank == 0) continue;
            for (prev, 0..) |old, j| {
                if (used[j] or old.blank or old.hash != row.hash) continue;
                used[j] = true;
                result.* = old.born;
                break;
            }
        }

        var next: [max_rows]Row = undefined;
        for (input[0..n], born[0..n], next[0..n], out[0..n]) |row, result, *dst, *meta| {
            const time = result orelse time: {
                if (quiet or row.non_blank == 0) break :time now - quiet_age;
                self.last_appear = now;
                break :time now;
            };
            // What the user typed is never flagged.
            const level: u8 = if (row.prompt != 0) 0 else row.importance;
            dst.* = .{
                .serial = row.serial,
                .y = row.y,
                .hash = row.hash,
                .blank = row.non_blank == 0,
                .important = level > 0,
                .born = time,
            };
            meta.* = .{
                @floatFromInt(row.prompt),
                @floatFromInt(level),
                @floatCast(time),
                @floatFromInt(row.non_blank),
            };
        }

        @memcpy(self.rows[0..n], next[0..n]);
        self.len = n;
    }

    /// The time at which a row effect with this schedule needs its next
    /// frame, given that the previous one was drawn at `last_draw`. Null if
    /// the picture stays as it is until the terminal changes.
    pub fn nextFrame(
        self: *const Tracker,
        schedule: Schedule,
        last_draw: f64,
        focused: bool,
    ) ?Frame {
        // An appearance always finishes, otherwise an unfocused split would
        // keep showing half-shifted text.
        if (last_draw < self.last_appear + schedule.change) return .continuous;
        if (!focused) return null;

        var next: f64 = std.math.inf(f64);
        for (self.rows[0..self.len]) |row| {
            if (row.important and schedule.pulse > 0) {
                next = @min(next, last_draw + schedule.pulse);
            }
            if (row.blank or schedule.fade_end <= schedule.fade_start) continue;
            if (last_draw < row.born + schedule.fade_start) {
                next = @min(next, row.born + schedule.fade_start);
            } else if (last_draw < row.born + schedule.fade_end) {
                next = @min(next, last_draw + fade_interval);
            }
        }

        return if (std.math.isInf(next)) null else .{ .at = next };
    }
};

pub const Frame = union(enum) {
    /// Every display refresh.
    continuous,
    /// Once, at this time.
    at: f64,
};

/// When a row effect animates. A shader declares it in a comment line:
///
///     //!rows change=0.2 fade=60:180 pulse=0.033
///
///  * change: seconds of animation after a row appears;
///  * fade: slow animation between these ages of a row, in seconds;
///  * pulse: frame interval while a warning or error row is visible.
///
/// A row effect is turned off during selection and while Alt is held, and
/// gets frames only when this says so. A shader without the line is animated
/// as `custom-shader-animation` says, like any Ghostty shader.
pub const Schedule = struct {
    change: f64 = 0,
    fade_start: f64 = 0,
    fade_end: f64 = 0,
    pulse: f64 = 0,

    const marker = "//!rows";

    pub fn parse(source: []const u8) error{InvalidSchedule}!?Schedule {
        var lines = std.mem.splitScalar(u8, source, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (!std.mem.startsWith(u8, line, marker)) continue;

            var result: Schedule = .{};
            var words = std.mem.tokenizeAny(u8, line[marker.len..], " \t");
            while (words.next()) |word| {
                const eq = std.mem.indexOfScalar(u8, word, '=') orelse
                    return error.InvalidSchedule;
                const key = word[0..eq];
                const value = word[eq + 1 ..];
                if (std.mem.eql(u8, key, "change")) {
                    result.change = try seconds(value);
                } else if (std.mem.eql(u8, key, "pulse")) {
                    result.pulse = try seconds(value);
                } else if (std.mem.eql(u8, key, "fade")) {
                    const colon = std.mem.indexOfScalar(u8, value, ':') orelse
                        return error.InvalidSchedule;
                    result.fade_start = try seconds(value[0..colon]);
                    result.fade_end = try seconds(value[colon + 1 ..]);
                } else return error.InvalidSchedule;
            }
            return result;
        }
        return null;
    }

    fn seconds(text: []const u8) error{InvalidSchedule}!f64 {
        const v = std.fmt.parseFloat(f64, text) catch return error.InvalidSchedule;
        if (!(v >= 0 and v < 1e6)) return error.InvalidSchedule;
        return v;
    }

    /// The schedule of a chain of shaders, which needs a frame whenever any
    /// of them does.
    pub fn merge(a: Schedule, b: Schedule) Schedule {
        return .{
            .change = @max(a.change, b.change),
            .fade_start = if (a.fade_end <= a.fade_start)
                b.fade_start
            else if (b.fade_end <= b.fade_start)
                a.fade_start
            else
                @min(a.fade_start, b.fade_start),
            .fade_end = @max(a.fade_end, b.fade_end),
            .pulse = if (a.pulse == 0)
                b.pulse
            else if (b.pulse == 0)
                a.pulse
            else
                @min(a.pulse, b.pulse),
        };
    }
};

fn testRow(serial: u64, y: u32, text: []const u8) Input {
    return .{
        .serial = serial,
        .y = y,
        .hash = std.hash.Wyhash.hash(0, text),
        .non_blank = @intCast(text.len),
        .prompt = 0,
        .importance = importance(text),
    };
}

test "rows keep their time across scroll, typing and reflow" {
    const testing = std.testing;
    var t: Tracker = .{};
    var out: [3][4]f32 = undefined;

    t.update(&.{ testRow(1, 0, "a"), testRow(1, 1, "b"), testRow(1, 2, "") }, 10, true, &out);
    try testing.expectEqual(@as(f32, 9), out[0][2]);

    // Typing into the blank row makes it appear, more typing does not.
    t.update(&.{ testRow(1, 0, "a"), testRow(1, 1, "b"), testRow(1, 2, "$") }, 20, false, &out);
    try testing.expectEqual(@as(f32, 20), out[2][2]);
    t.update(&.{ testRow(1, 0, "a"), testRow(1, 1, "b"), testRow(1, 2, "$ ls") }, 30, false, &out);
    try testing.expectEqual(@as(f32, 20), out[2][2]);

    // Scroll by one: rows keep their time, the new one appears.
    t.update(&.{ testRow(1, 1, "b"), testRow(1, 2, "$ ls"), testRow(1, 3, "x") }, 40, false, &out);
    try testing.expectEqual(@as(f32, 9), out[0][2]);
    try testing.expectEqual(@as(f32, 20), out[1][2]);
    try testing.expectEqual(@as(f32, 40), out[2][2]);

    // Reflow: all ids change, text is recognised, unknown rows stay quiet.
    t.update(&.{ testRow(2, 0, "$ ls"), testRow(2, 1, "x"), testRow(2, 2, "new") }, 50, true, &out);
    try testing.expectEqual(@as(f32, 20), out[0][2]);
    try testing.expectEqual(@as(f32, 40), out[1][2]);
    try testing.expectEqual(@as(f32, 49), out[2][2]);
    try testing.expectEqual(@as(f64, 40), t.last_appear);
}

test "prompt rows are never important" {
    const testing = std.testing;
    var t: Tracker = .{};
    var out: [2][4]f32 = undefined;
    var typed = testRow(1, 0, "grep error log");
    typed.prompt = 1;
    t.update(&.{ typed, testRow(1, 1, "error: boom") }, 0, false, &out);
    try testing.expectEqual(@as(f32, 0), out[0][1]);
    try testing.expectEqual(@as(f32, 2), out[1][1]);
}

test "schedule" {
    const testing = std.testing;
    const s = (try Schedule.parse("// x\n//!rows change=0.2 fade=60:180 pulse=0.05\nvoid")).?;
    try testing.expectEqual(@as(f64, 0.2), s.change);
    try testing.expectEqual(@as(f64, 180), s.fade_end);
    try testing.expect(try Schedule.parse("void mainImage() {}") == null);
    try testing.expectError(error.InvalidSchedule, Schedule.parse("//!rows speed=1"));
}

test "frames are requested only while something moves" {
    const testing = std.testing;
    const s: Schedule = .{ .change = 0.2, .fade_start = 60, .fade_end = 180, .pulse = 0.05 };
    var t: Tracker = .{};
    var out: [1][4]f32 = undefined;
    t.update(&.{testRow(1, 0, "ok")}, 100, false, &out);

    try testing.expectEqual(Frame.continuous, t.nextFrame(s, 100.1, true).?);
    try testing.expectEqual(Frame.continuous, t.nextFrame(s, 100.1, false).?);
    try testing.expectEqual(Frame{ .at = 160 }, t.nextFrame(s, 101, true).?);
    try testing.expect(t.nextFrame(s, 101, false) == null);
    try testing.expectEqual(Frame{ .at = 170.5 }, t.nextFrame(s, 170, true).?);
    try testing.expect(t.nextFrame(s, 281, true) == null);

    t.update(&.{testRow(1, 1, "error")}, 300, true, &out);
    try testing.expectEqual(Frame{ .at = 300.05 }, t.nextFrame(s, 300, true).?);
}
