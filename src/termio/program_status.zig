//! Program status records (OSC 7501) of one terminal, and the single status
//! the apprt shows for it.
//!
//! A program keeps one record per id. Each report replaces its record and
//! `clear` removes a record together with everything beneath it. The apprt
//! only gets a summary: the record that most needs the user's attention.

const std = @import("std");
const Allocator = std.mem.Allocator;
const terminal = @import("../terminal/main.zig");

const Report = terminal.osc.Command.ProgramStatus.Report;
const parser = terminal.osc.program_status;

/// The summary of a terminal's records. A fixed size so it can be sent
/// between threads by value.
pub const Summary = struct {
    state: State = .none,
    kind: Kind = .none,
    app: [parser.max_app_bytes:0]u8 = @splat(0),
    msg: [max_msg_bytes:0]u8 = @splat(0),

    /// The message is cut to this many bytes.
    pub const max_msg_bytes = 255;

    /// Sync with: ghostty_action_program_status_state_e
    pub const State = enum(c_int) { none, idle, working, done, blocked, @"error" };

    /// Sync with: ghostty_action_program_status_kind_e
    pub const Kind = enum(c_int) { none, permission, question, auth };
};

/// A program can make up any number of ids, so the records are limited.
const max_records = 64;

const Record = struct {
    id: []u8,
    summary: Summary,
};

pub const Records = struct {
    list: std.ArrayList(Record) = .empty,

    pub fn deinit(self: *Records, alloc: Allocator) void {
        self.clear(alloc);
        self.list.deinit(alloc);
    }

    /// Remove every record.
    pub fn clear(self: *Records, alloc: Allocator) void {
        for (self.list.items) |record| alloc.free(record.id);
        self.list.clearRetainingCapacity();
    }

    /// Apply one report. A report for a new id beyond the limit is dropped.
    pub fn apply(self: *Records, alloc: Allocator, report: Report) Allocator.Error!void {
        const id = report.readOption(.id) orelse "";
        const state: Summary.State = switch (report.state) {
            .idle => .idle,
            .working => .working,
            .done => .done,
            .blocked => .blocked,
            .@"error" => .@"error",
            .clear => return self.remove(alloc, id),
        };

        var next: Summary = .{ .state = state };
        if (report.readOption(.kind)) |kind| next.kind = switch (kind) {
            .permission => .permission,
            .question => .question,
            .auth => .auth,
        };
        if (report.readOption(.app)) |app| {
            const len = @min(app.len, next.app.len);
            @memcpy(next.app[0..len], app[0..len]);
        }
        {
            var buf: [parser.max_msg_bytes]u8 = undefined;
            var writer: std.Io.Writer = .fixed(&buf);
            report.writeText(.msg, &writer) catch unreachable;
            copyUtf8(&next.msg, writer.buffered());
        }

        for (self.list.items) |*record| {
            if (std.mem.eql(u8, record.id, id)) {
                record.summary = next;
                return;
            }
        }

        if (self.list.items.len >= max_records) return;
        const owned = try alloc.dupe(u8, id);
        errdefer alloc.free(owned);
        try self.list.append(alloc, .{ .id = owned, .summary = next });
    }

    /// The status of the terminal as a whole. A record without an `app`
    /// takes it from the root record.
    pub fn summary(self: *const Records) Summary {
        var result: Summary = .{};
        var root_app: [parser.max_app_bytes:0]u8 = @splat(0);
        for (self.list.items) |record| {
            if (record.id.len == 0) root_app = record.summary.app;
            if (rank(record.summary.state) > rank(result.state)) result = record.summary;
        }
        if (result.app[0] == 0) result.app = root_app;
        return result;
    }

    fn remove(self: *Records, alloc: Allocator, id: []const u8) void {
        var i: usize = 0;
        while (i < self.list.items.len) {
            const other = self.list.items[i].id;
            const beneath = id.len == 0 or std.mem.eql(u8, other, id) or
                (other.len > id.len and other[id.len] == '/' and std.mem.startsWith(u8, other, id));
            if (beneath) {
                alloc.free(self.list.orderedRemove(i).id);
            } else i += 1;
        }
    }

    /// How much a state needs the user's attention.
    fn rank(state: Summary.State) u8 {
        return switch (state) {
            .none => 0,
            .idle => 1,
            .done => 2,
            .working => 3,
            .@"error" => 4,
            .blocked => 5,
        };
    }
};

/// Copy as much of `src` as fits without cutting a codepoint in half.
fn copyUtf8(dst: *[Summary.max_msg_bytes:0]u8, src: []const u8) void {
    var len = @min(src.len, dst.len);
    while (len > 0 and len < src.len and src[len] & 0xC0 == 0x80) len -= 1;
    @memcpy(dst[0..len], src[0..len]);
}

fn testReport(records: *Records, comptime body: []const u8) !void {
    var p: terminal.osc.Parser = .init(std.testing.allocator);
    defer p.deinit();
    p.nextSlice("7501;" ++ body);
    try records.apply(std.testing.allocator, p.end('\x1b').?.program_status.report);
}

test "program status: the record that needs attention wins" {
    const testing = std.testing;
    var records: Records = .{};
    defer records.deinit(testing.allocator);

    try testing.expectEqual(.none, records.summary().state);

    try testReport(&records, "state=working:app=claude-code");
    try testReport(&records, "state=blocked:id=tool:kind=permission:msg=YXBwcm92ZQ==");
    const s = records.summary();
    try testing.expectEqual(.blocked, s.state);
    try testing.expectEqual(.permission, s.kind);
    try testing.expectEqualStrings("claude-code", std.mem.sliceTo(&s.app, 0));
    try testing.expectEqualStrings("approve", std.mem.sliceTo(&s.msg, 0));

    try testReport(&records, "state=clear:id=tool");
    try testing.expectEqual(.working, records.summary().state);
}

test "program status: clear removes children, without an id everything" {
    const testing = std.testing;
    var records: Records = .{};
    defer records.deinit(testing.allocator);

    try testReport(&records, "state=working:id=a");
    try testReport(&records, "state=working:id=a/b");
    try testReport(&records, "state=done:id=ab");
    try testReport(&records, "state=clear:id=a");
    try testing.expectEqual(.done, records.summary().state);

    try testReport(&records, "state=clear");
    try testing.expectEqual(.none, records.summary().state);
}

test "program status: a long message is cut between codepoints" {
    var msg: [Summary.max_msg_bytes:0]u8 = @splat(0);
    const letters: [200][2]u8 = @splat("ы".*);
    copyUtf8(&msg, "a" ++ std.mem.asBytes(&letters));
    try std.testing.expect(std.unicode.utf8ValidateSlice(std.mem.sliceTo(&msg, 0)));
}
