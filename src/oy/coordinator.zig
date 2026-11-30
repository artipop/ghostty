//! The coordinator: an agent Oy runs outside the panes, asked from a shell
//! with `@ ...` (see `shell-integration/zsh/oy-integration`).
//!
//! The agent is any program that speaks ACP (Agent Client Protocol) on its
//! stdin and stdout: an adapter for Claude Code or Codex, or Gemini CLI. Oy is
//! the client. It gives each asking pane a session of its own in the pane's
//! directory, with the MCP server of `mcp.zig` as the pane's tools, and shows
//! the agent's permission requests to the user: the agent asks before it does
//! anything, the coordinator does not decide for the user.
//!
//! Threads: an ask runs on a thread of its own, one prompt at a time. Another
//! thread reads the agent's output. What the user has to see goes to the app
//! thread through the app mailbox, as `apprt.Action.oy_coordinator`.
const std = @import("std");
const Allocator = std.mem.Allocator;

const App = @import("../App.zig");
const apprt = @import("../apprt.zig");
const global = @import("../global.zig");
const mcp = @import("mcp.zig");

const log = std.log.scoped(.oy_coordinator);

const acp_version = 1;

/// The command that starts the agent, from the `coordinator` option.
pub fn agentScript(alloc: Allocator, option: []const u8) ![]const u8 {
    const Preset = struct { name: []const u8, bin: []const u8, package: []const u8 };
    const presets = [_]Preset{
        .{ .name = "claude", .bin = "claude-agent-acp", .package = "@agentclientprotocol/claude-agent-acp" },
        .{ .name = "codex", .bin = "codex-acp", .package = "@agentclientprotocol/codex-acp" },
    };
    for (presets) |p| if (std.mem.eql(u8, option, p.name)) {
        // The adapter if it is installed, otherwise the latest one through npx.
        return std.fmt.allocPrint(
            alloc,
            "command -v {s} >/dev/null 2>&1 && exec {s}; exec npx -y {s}",
            .{ p.bin, p.bin, p.package },
        );
    };
    if (std.mem.eql(u8, option, "gemini")) return alloc.dupe(u8, "exec gemini --experimental-acp");
    return std.fmt.allocPrint(alloc, "exec {s}", .{option});
}

/// What the user sees, sent to the app thread.
pub const Event = struct {
    arena: std.heap.ArenaAllocator,
    kind: apprt.action.OyCoordinator.Kind,
    /// The ask this is about.
    ask: u64,
    /// The pane that asked.
    pane: u64,
    /// For `.permission`, the id to answer with.
    permission: u64 = 0,
    text: [:0]const u8 = "",
    detail: [:0]const u8 = "",
    /// For `.permission`: the option names and their kinds, one per line.
    options: [:0]const u8 = "",
    option_kinds: [:0]const u8 = "",

    pub fn action(self: *const Event) apprt.action.OyCoordinator {
        return .{
            .kind = self.kind,
            .ask = self.ask,
            .pane = self.pane,
            .permission = self.permission,
            .text = self.text.ptr,
            .detail = self.detail.ptr,
            .options = self.options.ptr,
            .option_kinds = self.option_kinds.ptr,
        };
    }

    pub fn destroy(self: *Event) void {
        var arena = self.arena;
        arena.deinit();
    }
};

const Ask = struct {
    id: u64,
    pane: u64,
    text: []const u8,
    cwd: []const u8,
    /// The PATH of the asking shell, to find the agent.
    path: ?[]const u8,
};

/// A permission request waiting for the user.
const Pending = struct {
    agent: *Agent,
    /// The JSON-RPC id of the agent's request, as JSON.
    id_json: []const u8,
    option_ids: [][]const u8,
};

pub const Coordinator = struct {
    alloc: Allocator,
    mailbox: App.Mailbox,
    port: u16,

    /// Guards everything below.
    lock: std.Io.Mutex = .init,
    command: []const u8,
    agent: ?*Agent = null,
    /// Session ids by pane.
    sessions: std.AutoHashMapUnmanaged(u64, []const u8) = .empty,
    pending: std.AutoHashMapUnmanaged(u64, Pending) = .empty,
    next_id: u64 = 1,

    /// One prompt at a time.
    turn: std.Io.Mutex = .init,

    pub fn create(alloc: Allocator, mailbox: App.Mailbox, port: u16, option: []const u8) !*Coordinator {
        const self = try alloc.create(Coordinator);
        self.* = .{
            .alloc = alloc,
            .mailbox = mailbox,
            .port = port,
            .command = try agentScript(alloc, option),
        };
        return self;
    }

    /// On the app thread when the config changes. The running agent keeps
    /// going; the next one that starts uses the new command.
    pub fn setOption(self: *Coordinator, option: []const u8) void {
        const command = agentScript(self.alloc, option) catch return;
        const io = global.io();
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        self.alloc.free(self.command);
        self.command = command;
    }

    fn nextId(self: *Coordinator) u64 {
        const io = global.io();
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        defer self.next_id += 1;
        return self.next_id;
    }

    /// Ask the coordinator. Returns at once; the answer comes as events.
    pub fn ask(self: *Coordinator, pane: u64, text: []const u8, cwd: []const u8, path: ?[]const u8) !void {
        const a = try self.alloc.create(Ask);
        errdefer self.alloc.destroy(a);
        a.* = .{
            .id = self.nextId(),
            .pane = pane,
            .text = try self.alloc.dupe(u8, text),
            .cwd = try self.alloc.dupe(u8, cwd),
            .path = if (path) |p| try self.alloc.dupe(u8, p) else null,
        };
        const thread = try std.Thread.spawn(.{}, runAsk, .{ self, a });
        thread.detach();
    }

    fn runAsk(self: *Coordinator, a: *Ask) void {
        defer {
            self.alloc.free(a.text);
            self.alloc.free(a.cwd);
            if (a.path) |p| self.alloc.free(p);
            self.alloc.destroy(a);
        }
        self.emit(.working, a, a.text, "");

        const io = global.io();
        self.turn.lockUncancelable(io);
        defer self.turn.unlock(io);

        var arena_state: std.heap.ArenaAllocator = .init(self.alloc);
        defer arena_state.deinit();
        const reply = self.prompt(arena_state.allocator(), a) catch |err| {
            log.warn("ask failed err={}", .{err});
            const text = switch (err) {
                error.AgentExited => "The coordinator agent stopped. Is it installed and signed in?",
                error.AgentRefused => "The coordinator agent refused the request.",
                else => "The coordinator agent could not start.",
            };
            self.emit(.failed, a, text, "");
            return;
        };
        self.emit(.reply, a, reply, "");
    }

    fn prompt(self: *Coordinator, arena: Allocator, a: *Ask) ![]const u8 {
        const agent = try self.ensureAgent(a.path);
        const session = try self.ensureSession(arena, agent, a);
        agent.startReply();
        const result = try agent.request(arena, "session/prompt", .{
            .sessionId = session,
            .prompt = .{.{ .type = "text", .text = a.text }},
        });
        _ = result;
        return agent.takeReply(arena);
    }

    fn ensureAgent(self: *Coordinator, path: ?[]const u8) !*Agent {
        const io = global.io();
        {
            self.lock.lockUncancelable(io);
            defer self.lock.unlock(io);
            if (self.agent) |agent| if (!agent.isDead()) return agent;
            // A new agent has no sessions.
            var it = self.sessions.valueIterator();
            while (it.next()) |id| self.alloc.free(id.*);
            self.sessions.clearRetainingCapacity();
        }

        const command = command: {
            self.lock.lockUncancelable(io);
            defer self.lock.unlock(io);
            break :command try self.alloc.dupe(u8, self.command);
        };
        defer self.alloc.free(command);

        const agent = try Agent.start(self, command, path);
        var arena_state: std.heap.ArenaAllocator = .init(self.alloc);
        defer arena_state.deinit();
        _ = try agent.request(arena_state.allocator(), "initialize", .{
            .protocolVersion = acp_version,
            .clientCapabilities = .{
                .fs = .{ .readTextFile = false, .writeTextFile = false },
                .terminal = false,
            },
            .clientInfo = .{ .name = "oy", .version = "1" },
        });

        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        self.agent = agent;
        return agent;
    }

    fn ensureSession(self: *Coordinator, arena: Allocator, agent: *Agent, a: *Ask) ![]const u8 {
        const io = global.io();
        {
            self.lock.lockUncancelable(io);
            defer self.lock.unlock(io);
            if (self.sessions.get(a.pane)) |id| return try arena.dupe(u8, id);
        }

        // The agent acts as the asking pane: its tools default to that pane.
        const bearer = try std.fmt.allocPrint(arena, "Bearer {s}", .{&mcp.token(a.pane)});
        const url = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}/mcp", .{self.port});
        const result = try agent.request(arena, "session/new", .{
            .cwd = a.cwd,
            .mcpServers = .{.{
                .type = "http",
                .name = "oy",
                .url = url,
                .headers = .{.{ .name = "Authorization", .value = bearer }},
            }},
        });
        const id = switch (result) {
            .object => |o| switch (o.get("sessionId") orelse .null) {
                .string => |s| s,
                else => return error.AgentRefused,
            },
            else => return error.AgentRefused,
        };

        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        try self.sessions.put(self.alloc, a.pane, try self.alloc.dupe(u8, id));
        return id;
    }

    fn emit(self: *Coordinator, kind: apprt.action.OyCoordinator.Kind, a: *const Ask, text: []const u8, detail: []const u8) void {
        const event = self.newEvent(kind, a.id, a.pane, text, detail) catch return;
        self.send(event);
    }

    fn newEvent(
        self: *Coordinator,
        kind: apprt.action.OyCoordinator.Kind,
        ask_id: u64,
        pane: u64,
        text: []const u8,
        detail: []const u8,
    ) !*Event {
        var arena: std.heap.ArenaAllocator = .init(self.alloc);
        errdefer arena.deinit();
        const event = try arena.allocator().create(Event);
        event.* = .{
            .arena = undefined,
            .kind = kind,
            .ask = ask_id,
            .pane = pane,
            .text = try arena.allocator().dupeSentinel(u8, text, 0),
            .detail = try arena.allocator().dupeSentinel(u8, detail, 0),
        };
        event.arena = arena;
        return event;
    }

    fn send(self: *Coordinator, event: *Event) void {
        _ = self.mailbox.push(.{ .oy_coordinator = event }, .forever);
    }

    /// On the app thread: show the event. A permission request nobody can show
    /// is cancelled, so the agent doesn't wait forever.
    pub fn deliver(self: *Coordinator, rt_app: *apprt.App, event: *Event) void {
        defer event.destroy();
        const value = event.action();
        const shown = rt_app.performAction(.app, .oy_coordinator, .{ .ptr = &value }) catch false;
        if (!shown and event.kind == .permission) self.answer(event.permission, -1);
    }

    /// The user's answer to a permission request: the index of an option, or
    /// -1 to cancel.
    pub fn answer(self: *Coordinator, permission: u64, option: i32) void {
        const io = global.io();
        const pending = pending: {
            self.lock.lockUncancelable(io);
            defer self.lock.unlock(io);
            const kv = self.pending.fetchRemove(permission) orelse return;
            break :pending kv.value;
        };
        defer {
            for (pending.option_ids) |id| self.alloc.free(id);
            self.alloc.free(pending.option_ids);
            self.alloc.free(pending.id_json);
        }

        var arena_state: std.heap.ArenaAllocator = .init(self.alloc);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const outcome = if (option >= 0 and option < pending.option_ids.len)
            std.json.Stringify.valueAlloc(arena, .{
                .outcome = "selected",
                .optionId = pending.option_ids[@intCast(option)],
            }, .{}) catch return
        else
            "{\"outcome\":\"cancelled\"}";
        const line = std.fmt.allocPrint(
            arena,
            "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"outcome\":{s}}}}}\n",
            .{ pending.id_json, outcome },
        ) catch return;
        pending.agent.write(line);
    }

    /// From the agent's reader thread.
    fn permissionRequest(self: *Coordinator, agent: *Agent, id: std.json.Value, params: std.json.ObjectMap) !void {
        var arena_state: std.heap.ArenaAllocator = .init(self.alloc);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        const options = switch (params.get("options") orelse .null) {
            .array => |a| a.items,
            else => &.{},
        };
        var names: std.ArrayList(u8) = .empty;
        var kinds: std.ArrayList(u8) = .empty;
        const option_ids = try self.alloc.alloc([]const u8, options.len);
        var filled: usize = 0;
        errdefer {
            for (option_ids[0..filled]) |o| self.alloc.free(o);
            self.alloc.free(option_ids);
        }
        for (options) |option| {
            const o = switch (option) {
                .object => |o| o,
                else => return error.AgentRefused,
            };
            const option_id = stringField(o, "optionId") orelse return error.AgentRefused;
            option_ids[filled] = try self.alloc.dupe(u8, option_id);
            filled += 1;
            if (names.items.len > 0) {
                try names.append(arena, '\n');
                try kinds.append(arena, '\n');
            }
            try names.appendSlice(arena, oneLine(stringField(o, "name") orelse option_id));
            try kinds.appendSlice(arena, stringField(o, "kind") orelse "");
        }

        // What the agent wants to do: the tool's title and its input.
        const tool: ?std.json.ObjectMap = switch (params.get("toolCall") orelse .null) {
            .object => |o| o,
            else => null,
        };
        const title = if (tool) |t| stringField(t, "title") orelse "" else "";
        const input = if (tool) |t| if (t.get("rawInput")) |raw|
            try std.json.Stringify.valueAlloc(arena, raw, .{ .whitespace = .indent_2 })
        else
            "" else "";

        const io = global.io();
        const permission = self.nextId();
        {
            self.lock.lockUncancelable(io);
            defer self.lock.unlock(io);
            try self.pending.put(self.alloc, permission, .{
                .agent = agent,
                .id_json = try std.json.Stringify.valueAlloc(self.alloc, id, .{}),
                .option_ids = option_ids,
            });
        }

        const event = try self.newEvent(.permission, 0, 0, title, input);
        const ea = event.arena.allocator();
        event.permission = permission;
        event.options = try ea.dupeSentinel(u8, names.items, 0);
        event.option_kinds = try ea.dupeSentinel(u8, kinds.items, 0);
        self.send(event);
    }

    /// The agent went away: cancel what waits for the user.
    fn agentExited(self: *Coordinator, agent: *Agent) void {
        const io = global.io();
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        var it = self.pending.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.agent != agent) continue;
            for (entry.value_ptr.option_ids) |o| self.alloc.free(o);
            self.alloc.free(entry.value_ptr.option_ids);
            self.alloc.free(entry.value_ptr.id_json);
            self.pending.removeByPtr(entry.key_ptr);
            it = self.pending.iterator();
        }
    }
};

/// The agent process and the JSON-RPC connection to it.
///
/// It is never freed: a dead agent is left behind and a new one started, so
/// a thread that still holds a pointer to it stays safe.
const Agent = struct {
    coordinator: *Coordinator,
    child: std.process.Child,
    stdin: std.Io.File,

    /// Guards everything below and writes to stdin.
    lock: std.Io.Mutex = .init,
    dead: bool = false,
    next_request: i64 = 1,
    waiting: std.AutoHashMapUnmanaged(i64, *Waiter) = .empty,
    /// The agent's text of the current prompt turn.
    reply: std.ArrayList(u8) = .empty,

    const Waiter = struct {
        arena: Allocator,
        done: std.Io.Event = .unset,
        result: ?std.json.Value = null,
        failed: bool = false,
    };

    fn start(coordinator: *Coordinator, command: []const u8, path: ?[]const u8) !*Agent {
        const alloc = coordinator.alloc;
        const io = global.io();

        var env = try global.environMap();
        defer env.deinit();
        if (path) |p| try env.put("PATH", p);
        // Started from an agent's session, Oy would make the agent think it
        // runs inside another one.
        for ([_][]const u8{ "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_CHILD_SESSION" }) |name| {
            _ = env.orderedRemove(name);
        }

        var child = try std.process.spawn(io, .{
            .argv = &.{ "/bin/sh", "-c", command },
            .environ_map = &env,
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .ignore,
        });
        errdefer child.kill(io);

        const self = try alloc.create(Agent);
        self.* = .{ .coordinator = coordinator, .child = child, .stdin = child.stdin.? };
        const thread = try std.Thread.spawn(.{}, readLoop, .{ self, child.stdout.? });
        thread.detach();
        log.info("coordinator agent started: {s}", .{command});
        return self;
    }

    fn isDead(self: *Agent) bool {
        const io = global.io();
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        return self.dead;
    }

    fn write(self: *Agent, line: []const u8) void {
        const io = global.io();
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        if (self.dead) return;
        self.stdin.writeStreamingAll(io, line) catch |err| log.warn("write to agent failed err={}", .{err});
    }

    /// Send a request and wait for its result, parsed into `arena`.
    fn request(self: *Agent, arena: Allocator, method: []const u8, params: anytype) !std.json.Value {
        const io = global.io();
        var waiter: Waiter = .{ .arena = arena };
        const id = id: {
            self.lock.lockUncancelable(io);
            defer self.lock.unlock(io);
            if (self.dead) return error.AgentExited;
            const id = self.next_request;
            self.next_request += 1;
            try self.waiting.put(self.coordinator.alloc, id, &waiter);
            break :id id;
        };

        const line = try std.json.Stringify.valueAlloc(arena, .{
            .jsonrpc = "2.0",
            .id = id,
            .method = method,
            .params = params,
        }, .{});
        self.write(try std.mem.concat(arena, u8, &.{ line, "\n" }));

        waiter.done.waitUncancelable(io);
        if (waiter.failed) return error.AgentRefused;
        return waiter.result orelse error.AgentExited;
    }

    fn startReply(self: *Agent) void {
        const io = global.io();
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        self.reply.clearRetainingCapacity();
    }

    fn takeReply(self: *Agent, arena: Allocator) ![]const u8 {
        const io = global.io();
        self.lock.lockUncancelable(io);
        defer self.lock.unlock(io);
        return arena.dupe(u8, std.mem.trim(u8, self.reply.items, " \n"));
    }

    fn readLoop(self: *Agent, stdout: std.Io.File) void {
        const alloc = self.coordinator.alloc;
        const io = global.io();
        // Some lines are big, such as the list of the agent's commands.
        const buffer = alloc.alloc(u8, 8 << 20) catch return self.exited();
        defer alloc.free(buffer);
        var reader = stdout.readerStreaming(io, buffer);
        while (true) {
            const line = reader.interface.takeDelimiter('\n') catch |err| switch (err) {
                error.StreamTooLong => {
                    _ = reader.interface.discardDelimiterInclusive('\n') catch break;
                    continue;
                },
                else => break,
            } orelse break;
            self.handleLine(line) catch |err| log.warn("bad message from agent err={}", .{err});
        }
        self.exited();
    }

    fn exited(self: *Agent) void {
        const io = global.io();
        {
            self.lock.lockUncancelable(io);
            defer self.lock.unlock(io);
            self.dead = true;
            var it = self.waiting.valueIterator();
            while (it.next()) |w| w.*.done.set(io);
            self.waiting.clearRetainingCapacity();
        }
        self.coordinator.agentExited(self);
        _ = self.child.wait(io) catch {};
        log.info("coordinator agent exited", .{});
    }

    fn handleLine(self: *Agent, line: []const u8) !void {
        const io = global.io();
        var arena_state: std.heap.ArenaAllocator = .init(self.coordinator.alloc);
        defer arena_state.deinit();
        const message = try std.json.parseFromSliceLeaky(std.json.Value, arena_state.allocator(), line, .{});
        const object = switch (message) {
            .object => |o| o,
            else => return,
        };
        const id = object.get("id");
        const method = stringField(object, "method");

        // A response to one of our requests.
        if (method == null) {
            const n = switch (id orelse return) {
                .integer => |n| n,
                else => return,
            };
            self.lock.lockUncancelable(io);
            defer self.lock.unlock(io);
            const kv = self.waiting.fetchRemove(n) orelse return;
            const waiter = kv.value;
            if (object.get("result")) |result| {
                // Into the waiter's arena: the waiting thread owns it.
                const copy = try std.json.Stringify.valueAlloc(waiter.arena, result, .{});
                waiter.result = try std.json.parseFromSliceLeaky(std.json.Value, waiter.arena, copy, .{});
            } else {
                waiter.failed = true;
                if (object.get("error")) |e| {
                    const text = std.json.Stringify.valueAlloc(waiter.arena, e, .{}) catch "";
                    log.warn("agent error: {s}", .{text});
                }
            }
            waiter.done.set(io);
            return;
        }

        const params: std.json.ObjectMap = switch (object.get("params") orelse .null) {
            .object => |o| o,
            else => .empty,
        };

        if (std.mem.eql(u8, method.?, "session/update")) {
            const update = switch (params.get("update") orelse return) {
                .object => |o| o,
                else => return,
            };
            if (!std.mem.eql(u8, stringField(update, "sessionUpdate") orelse "", "agent_message_chunk")) return;
            const content = switch (update.get("content") orelse return) {
                .object => |o| o,
                else => return,
            };
            const text = stringField(content, "text") orelse return;
            self.lock.lockUncancelable(io);
            defer self.lock.unlock(io);
            try self.reply.appendSlice(self.coordinator.alloc, text);
            return;
        }

        const request_id = id orelse return;
        if (std.mem.eql(u8, method.?, "session/request_permission")) {
            return self.coordinator.permissionRequest(self, request_id, params);
        }

        // The client capabilities offer nothing else.
        const line_out = try std.json.Stringify.valueAlloc(arena_state.allocator(), .{
            .jsonrpc = "2.0",
            .id = request_id,
            .@"error" = .{ .code = -32601, .message = "Method not found" },
        }, .{});
        self.write(try std.mem.concat(arena_state.allocator(), u8, &.{ line_out, "\n" }));
    }
};

fn stringField(object: std.json.ObjectMap, name: []const u8) ?[]const u8 {
    return switch (object.get(name) orelse return null) {
        .string => |s| s,
        else => null,
    };
}

/// An option name for a list with one per line.
fn oneLine(text: []const u8) []const u8 {
    return std.mem.sliceTo(text, '\n');
}

test "agent presets" {
    const alloc = std.testing.allocator;
    const claude = try agentScript(alloc, "claude");
    defer alloc.free(claude);
    try std.testing.expectEqualStrings(
        "command -v claude-agent-acp >/dev/null 2>&1 && exec claude-agent-acp; " ++
            "exec npx -y @agentclientprotocol/claude-agent-acp",
        claude,
    );
    const other = try agentScript(alloc, "/opt/agent --acp");
    defer alloc.free(other);
    try std.testing.expectEqualStrings("exec /opt/agent --acp", other);
}
