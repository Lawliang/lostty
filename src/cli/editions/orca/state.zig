//! Orca edition: what `+claude-state` adds to the LOSTTY_CLAUDE message.
//! Why a pane's agent waits (`Wait`, the message's `"wait"`), which agent
//! sent it (`Agent`, `"from"`), the pane's wait marker that lets
//! PostToolUse end a wait, the last state kept in a tmux pane option for a
//! Lostty that was down, and the hook runs that aren't Claude's own.

const std = @import("std");
const Allocator = std.mem.Allocator;
const protocol = @import("../../claude/protocol.zig");
const speak = @import("../../claude/speak.zig");

/// Why an agent stopped and waits for the owner. `finished`: its turn
/// ended normally. `failed`: an API error ended it (StopFailure).
/// `permission`: it asks to run a tool. `question`: it asks the owner
/// something (AskUserQuestion, an MCP form).
pub const Wait = enum { permission, question, failed, finished };

/// The coding agent whose hook ran.
pub const Agent = enum { claude, codex };

/// Set when something other than Claude Code's own interactive session
/// ran Claude's hooks: a Claude background job (`CLAUDE_JOB_DIR`), or
/// Cursor, Grok or Devin reading `~/.claude/settings.json`. Their events
/// would light the pane of whatever terminal started them.
const foreign_env = [_][]const u8{ "CLAUDE_JOB_DIR", "CURSOR_VERSION", "GROK_HOOK_EVENT", "DEVIN_PROJECT_DIR" };

/// Whether this hook run isn't Claude Code's (or Codex's) own: `getenv`
/// names an environment lookup like `std.posix.getenv`.
pub fn isForeignRun(getenv: anytype) bool {
    for (foreign_env) |name| if (getenv(name)) |value| if (value.len > 0) return true;
    return false;
}

/// The agent a hook ran for: `--agent=codex` in its command, else a
/// conversation file under `.codex`, else Claude.
pub fn agentFrom(alloc: Allocator, argv: []const []const u8, input: ?[]const u8) Agent {
    for (argv) |arg| if (std.mem.startsWith(u8, arg, "--agent=")) {
        if (std.meta.stringToEnum(Agent, arg["--agent=".len..])) |agent| return agent;
    };
    const root = parse(alloc, input orelse return .claude) orelse return .claude;
    const path = string(root, "transcript_path") orelse return .claude;
    return if (std.mem.indexOf(u8, path, "/.codex/") != null) .codex else .claude;
}

/// A PermissionRequest from Claude itself: a question for AskUserQuestion,
/// otherwise a permission. Null for a subagent's, which may be a
/// background one that can't show the dialog (Claude Code then denies it
/// with no one asked); the Notification six seconds later covers a
/// subagent's dialog that does show.
pub fn permissionWait(alloc: Allocator, input: []const u8) ?Wait {
    const root = parse(alloc, input) orelse return null;
    if (!isEvent(root, "PermissionRequest") or isSubagent(root)) return null;
    const tool = string(root, "tool_name") orelse return .permission;
    return if (std.mem.eql(u8, tool, "AskUserQuestion")) .question else .permission;
}

/// A PreToolUse of AskUserQuestion by Claude itself: it waits on the
/// owner's answer from here.
pub fn asksQuestion(alloc: Allocator, input: []const u8) bool {
    const root = parse(alloc, input) orelse return false;
    if (!isEvent(root, "PreToolUse") or isSubagent(root)) return false;
    const tool = string(root, "tool_name") orelse return false;
    return std.mem.eql(u8, tool, "AskUserQuestion");
}

/// What a Notification waits for. `permission_prompt` comes six seconds
/// after the dialog shows, for Claude or a subagent: a permission unless
/// the pane already said why it waits. MCP forms and an agent asking for
/// input are questions. Null for the rest, which keep Core's plain `idle`.
pub fn notificationWait(alloc: Allocator, input: []const u8) ?Wait {
    const root = parse(alloc, input) orelse return null;
    if (!isEvent(root, "Notification")) return null;
    const kind = string(root, "notification_type") orelse return null;
    const questions = [_][]const u8{ "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input" };
    if (std.mem.eql(u8, kind, "permission_prompt")) return .permission;
    for (questions) |q| if (std.mem.eql(u8, kind, q)) return .question;
    return null;
}

/// A PostCompact after the owner's own /compact, which may end with no
/// Stop. Auto-compaction carries on with the turn.
pub fn isManualCompact(alloc: Allocator, input: []const u8) bool {
    const root = parse(alloc, input) orelse return false;
    const trigger = string(root, "trigger") orelse return false;
    return isEvent(root, "PostCompact") and std.mem.eql(u8, trigger, "manual");
}

/// The tool call a PermissionRequest, PreToolUse or PostToolUse names, as
/// `protocol.action` words it; a question by its first question.
pub fn action(alloc: Allocator, input: []const u8) ?[]const u8 {
    const root = parse(alloc, input) orelse return null;
    const tool = string(root, "tool_name") orelse return null;
    const tool_input = root.object.get("tool_input") orelse .null;
    if (std.mem.eql(u8, tool, "AskUserQuestion")) if (firstQuestion(tool_input)) |q| {
        const line = std.fmt.allocPrint(alloc, "Asking: {s}", .{q}) catch return null;
        return protocol.clean(alloc, line) catch null;
    };
    return protocol.toolAction(alloc, tool, tool_input);
}

fn firstQuestion(input: std.json.Value) ?[]const u8 {
    if (input != .object) return null;
    const questions = input.object.get("questions") orelse return null;
    if (questions != .array or questions.array.items.len == 0) return null;
    const first = questions.array.items[0];
    if (first != .object) return null;
    const text = string(first, "question") orelse return null;
    return if (std.mem.trim(u8, text, " \t\r\n").len == 0) null else text;
}

/// A hook input from a subagent (it names its `agent_id`).
pub fn fromSubagent(alloc: Allocator, input: []const u8) bool {
    const root = parse(alloc, input) orelse return false;
    return isSubagent(root);
}

/// Under $HOME: the edition's per-pane files.
pub const panes_dir = "Library/Application Support/Lostty/editions/orca/panes";

/// The pane's wait marker: set while Claude itself waits on a permission
/// or a question (the reason inside), so its next PostToolUse can say it
/// works again and a subagent's tool call doesn't. Null for a pane id
/// Lostty doesn't make.
pub fn markerPath(alloc: Allocator, home: []const u8, pane: []const u8) ?[]const u8 {
    if (!speak.isPaneId(pane)) return null;
    return std.fmt.allocPrint(alloc, "{s}/{s}/{s}.wait", .{ home, panes_dir, pane }) catch null;
}

pub fn mark(path: []const u8, wait: Wait) void {
    if (std.fs.path.dirname(path)) |dir| std.fs.cwd().makePath(dir) catch return;
    const file = std.fs.createFileAbsolute(path, .{}) catch return;
    defer file.close();
    file.writeAll(@tagName(wait)) catch {};
}

pub fn isMarked(path: []const u8) bool {
    std.fs.accessAbsolute(path, .{}) catch return false;
    return true;
}

/// Clears the marker; true when one was set.
pub fn unmark(path: []const u8) bool {
    std.fs.deleteFileAbsolute(path) catch return false;
    return true;
}

/// The tmux pane option holding the pane's last state, which the tmux
/// server keeps while Lostty is down.
pub const tmux_option = "@lostty_hook";

/// The pane option the phone reads for why a terminal waits
/// (`TmuxRemote.waitOption`): the bare reason while it waits, else empty.
pub const wait_option = "@lostty_wait";

pub fn waitWord(state: protocol.State, wait: ?Wait) []const u8 {
    if (state != .idle) return "";
    return if (wait) |w| @tagName(w) else "";
}

/// What the pane option holds: `{"state":"idle","wait":"permission","from":"claude","at":1793613895}`,
/// `at` in Unix seconds. Only for states the app keeps (busy, idle, exit,
/// agents, resumed); null for the rest.
pub fn hookRecord(alloc: Allocator, state: protocol.State, wait: ?Wait, from: Agent, at: i64) ?[]u8 {
    switch (state) {
        .busy, .idle, .exit, .agents, .resumed => {},
        else => return null,
    }
    return std.json.Stringify.valueAlloc(alloc, .{
        .state = @tagName(state),
        .wait = wait,
        .from = from,
        .at = at,
    }, .{ .emit_null_optional_fields = false }) catch null;
}

fn parse(alloc: Allocator, input: []const u8) ?std.json.Value {
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, alloc, input, .{}) catch return null;
    return if (parsed == .object) parsed else null;
}

fn string(object: std.json.Value, key: []const u8) ?[]const u8 {
    if (object != .object) return null;
    const value = object.object.get(key) orelse return null;
    return if (value == .string) value.string else null;
}

fn isEvent(root: std.json.Value, name: []const u8) bool {
    const event = string(root, "hook_event_name") orelse return false;
    return std.mem.eql(u8, event, name);
}

fn isSubagent(root: std.json.Value) bool {
    const id = string(root, "agent_id") orelse return false;
    return id.len > 0;
}

test "orca state: another CLI or a background job running Claude's hooks is skipped" {
    const t = std.testing;
    const Env = struct {
        fn none(_: []const u8) ?[]const u8 {
            return null;
        }
        fn job(name: []const u8) ?[]const u8 {
            return if (std.mem.eql(u8, name, "CLAUDE_JOB_DIR")) "/tmp/job" else null;
        }
        fn cursor(name: []const u8) ?[]const u8 {
            return if (std.mem.eql(u8, name, "CURSOR_VERSION")) "3.1" else null;
        }
        fn grok(name: []const u8) ?[]const u8 {
            return if (std.mem.eql(u8, name, "GROK_HOOK_EVENT")) "Stop" else null;
        }
        fn devin(name: []const u8) ?[]const u8 {
            return if (std.mem.eql(u8, name, "DEVIN_PROJECT_DIR")) "/p" else null;
        }
        fn blank(name: []const u8) ?[]const u8 {
            return if (std.mem.eql(u8, name, "CURSOR_VERSION")) "" else null;
        }
    };
    try t.expect(!isForeignRun(Env.none));
    try t.expect(isForeignRun(Env.job));
    try t.expect(isForeignRun(Env.cursor));
    try t.expect(isForeignRun(Env.grok));
    try t.expect(isForeignRun(Env.devin));
    try t.expect(!isForeignRun(Env.blank));
}

test "orca state: the agent comes from the command, then the conversation's folder" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = std.testing;
    try t.expectEqual(Agent.codex, agentFrom(a, &.{ "lostty", "+claude-state", "busy", "--agent=codex" }, null));
    try t.expectEqual(Agent.claude, agentFrom(a, &.{ "lostty", "+claude-state", "busy" }, null));
    try t.expectEqual(Agent.codex, agentFrom(a, &.{ "lostty", "+claude-state", "idle" },
        \\{"hook_event_name":"Stop","transcript_path":"/Users/x/.codex/sessions/2026/r.jsonl"}
    ));
    try t.expectEqual(Agent.claude, agentFrom(a, &.{ "lostty", "+claude-state", "idle" },
        \\{"hook_event_name":"Stop","transcript_path":"/Users/x/.claude/projects/p/s.jsonl"}
    ));
    try t.expectEqual(Agent.claude, agentFrom(a, &.{ "lostty", "+claude-state", "idle", "--agent=gemini" }, "not json"));
}

test "orca state: a permission request is a permission, or a question for AskUserQuestion" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = std.testing;
    try t.expectEqual(Wait.permission, permissionWait(a,
        \\{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"touch x"}}
    ).?);
    try t.expectEqual(Wait.question, permissionWait(a,
        \\{"hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion","tool_input":{}}
    ).?);
    try t.expect(permissionWait(a,
        \\{"hook_event_name":"PermissionRequest","tool_name":"Bash","agent_id":"a1"}
    ) == null);
    try t.expect(permissionWait(a,
        \\{"hook_event_name":"PreToolUse","tool_name":"Bash"}
    ) == null);
    try t.expect(permissionWait(a, "nope") == null);
}

test "orca state: Claude asking a question waits from its PreToolUse" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = std.testing;
    try t.expect(asksQuestion(a,
        \\{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion"}
    ));
    try t.expect(!asksQuestion(a,
        \\{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","agent_id":"a1"}
    ));
    try t.expect(!asksQuestion(a,
        \\{"hook_event_name":"PreToolUse","tool_name":"Bash"}
    ));
}

test "orca state: notifications that wait say why" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = std.testing;
    try t.expectEqual(Wait.permission, notificationWait(a,
        \\{"hook_event_name":"Notification","notification_type":"permission_prompt"}
    ).?);
    try t.expectEqual(Wait.question, notificationWait(a,
        \\{"hook_event_name":"Notification","notification_type":"elicitation_dialog"}
    ).?);
    try t.expect(notificationWait(a,
        \\{"hook_event_name":"Notification","notification_type":"plugin_notification"}
    ) == null);
    try t.expect(notificationWait(a,
        \\{"hook_event_name":"Stop"}
    ) == null);
}

test "orca state: only the owner's own /compact ends a turn" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = std.testing;
    try t.expect(isManualCompact(a,
        \\{"hook_event_name":"PostCompact","trigger":"manual","compact_summary":"s"}
    ));
    try t.expect(!isManualCompact(a,
        \\{"hook_event_name":"PostCompact","trigger":"auto"}
    ));
    try t.expect(!isManualCompact(a,
        \\{"hook_event_name":"PreCompact","trigger":"manual"}
    ));
}

test "orca state: the action names the call, and a question by its text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = std.testing;
    try t.expectEqualStrings("Asking: Red or blue?", action(a,
        \\{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Red or blue?","options":[]}]}}
    ).?);
    try t.expectEqualStrings("Create empty file", action(a,
        \\{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"touch x","description":"Create empty file"}}
    ).?);
    try t.expectEqualStrings("AskUserQuestion", action(a,
        \\{"hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion","tool_input":{}}
    ).?);
}

test "orca state: the wait marker is set, seen and cleared once" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const home = try tmp.dir.realpath(".", &buf);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = markerPath(a, home, "0F8C2A5E-1B2C-4D3E-8F90-A1B2C3D4E5F6").?;
    try t.expect(std.mem.indexOf(u8, path, "/editions/orca/panes/") != null);
    try t.expect(!isMarked(path));
    mark(path, .question);
    try t.expect(isMarked(path));
    try t.expect(unmark(path));
    try t.expect(!isMarked(path));
    try t.expect(!unmark(path));
    try t.expect(markerPath(a, home, "../../etc/passwd") == null);
}

test "orca state: the tmux record keeps only states, with when and why" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = std.testing;
    try t.expectEqualStrings(
        \\{"state":"idle","wait":"permission","from":"claude","at":1793613895}
    , hookRecord(a, .idle, .permission, .claude, 1793613895).?);
    try t.expectEqualStrings(
        \\{"state":"busy","from":"codex","at":7}
    , hookRecord(a, .busy, null, .codex, 7).?);
    try t.expect(hookRecord(a, .tool, null, .claude, 7) == null);
    try t.expectEqualStrings("question", waitWord(.idle, .question));
    try t.expectEqualStrings("", waitWord(.idle, null));
    try t.expectEqualStrings("", waitWord(.busy, .permission));
    try t.expect(hookRecord(a, .subagent, null, .claude, 7) == null);
}
