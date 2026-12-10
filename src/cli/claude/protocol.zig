//! Pure logic for `+claude-state`: the LOSTTY_CLAUDE wire format. See
//! docs/superpowers/specs/2026-10-05-lostty-claude-trace-design.md (§2.1).

const std = @import("std");
const Allocator = std.mem.Allocator;
const orca = @import("../editions/orca/state.zig");

pub const user_var_name = "LOSTTY_CLAUDE";
pub const surface_env = "LOSTTY_SURFACE";

/// `agents`: Claude finished its turn but its subagents or background
/// shells are still working, so it carries on by itself when they finish.
/// `resumed`: the last of them finished, so Claude itself works again. `tool`: Claude (or one of
/// its subagents) is about to run a tool; it carries the action, not a
/// change of state. `done` (PostToolUse) only speaks queued text. `start`
/// (SessionStart) says a session started, which wakes a sleeping pane;
/// after a /clear it sends `fresh` (the fresh window took the handoff) or
/// `cleared` (none waited) instead.
/// `subagent` (SubagentStart) and `subagent_done` (SubagentStop) name a
/// subagent and its transcript, and `shell` (PostToolUse) and `shell_done`
/// (the task notification Claude Code prompts itself with) a background
/// shell, for the pane's strip of them; they change no state. `start`
/// from Codex says a session began. The Orca edition's hook arguments
/// `permission` (PermissionRequest), `failed` (StopFailure), `compacted`
/// (PostCompact) and `interrupt` (Codex's Esc) go out as `idle` with a
/// wait.
pub const State = enum { busy, idle, exit, agents, resumed, tool, done, start, fresh, cleared, subagent, subagent_done, shell, shell_done, permission, failed, compacted, interrupt };

/// A subagent Claude started: its id, its type ("Explore"), and its own
/// transcript.
pub const Subagent = struct {
    id: []const u8,
    type: []const u8,
    transcript: []const u8,
};

/// A background shell Claude started: its task id, the description Claude
/// gave it, its command (one line, cut short) for a name when there's no
/// description, and the file its output goes to. `shell_done` carries the
/// id, and `failed` when Claude Code said it failed.
pub const Shell = struct {
    id: []const u8,
    description: ?[]const u8 = null,
    command: ?[]const u8 = null,
    output: ?[]const u8 = null,
    failed: ?bool = null,
};

/// A background task Claude Code's notice says ended, and whether it failed.
pub const Finished = struct {
    id: []const u8,
    failed: bool = false,
};

/// A sleeping agent to wake: its pane, who messaged it and what, when the
/// message fits in the user var.
pub const Wake = struct {
    pane: []const u8,
    from: ?[]const u8 = null,
    message: ?[]const u8 = null,
};

/// What a message says beyond its state.
pub const Detail = struct {
    /// `tool`: what the tool call does, as `action` words it.
    action: ?[]const u8 = null,
    /// `idle`: why the agent waits (orca/state.zig).
    wait: ?orca.Wait = null,
    /// Which agent's hook sent it; never on subagent messages, whose
    /// `agent` is the subagent.
    from: ?orca.Agent = null,
    /// `idle`: the conversation file the Stop or Notification hook named,
    /// for the Mac's turn observer.
    transcript: ?[]const u8 = null,
    /// `tool`: the agent a SendMessage was for, kept inside the pane's
    /// zone (zone.zig), for the canvas's notice.
    denied: ?[]const u8 = null,
    /// `tool`: the agent a SendMessage goes to, let through, for the
    /// canvas's trail from this pane's card to that agent's.
    sent: ?[]const u8 = null,
    /// `tool`: a SendMessage held for a sleeping agent (sleep.zig), for the
    /// app to wake it and pass the message on.
    wake: ?Wake = null,
    /// `subagent` and `subagent_done`: which subagent.
    agent: ?Subagent = null,
    /// `shell` and `shell_done`: which background shell.
    shell: ?Shell = null,
    /// A Stop (`idle` or `agents`): whether the session has work that
    /// will come back to it (`pendingWork`), so Lostty doesn't put it to
    /// sleep. Null for anything else.
    pending: ?bool = null,
    /// Which coding agent's hook this is. Left out of the message for
    /// Claude, so its messages stay as they were.
    kind: ?Kind = null,
    /// Codex's and Gemini's model id, which every hook names, for the
    /// bar's model menu. Claude's comes with its usage report instead.
    model: ?[]const u8 = null,
};

/// The coding agents whose hooks call `+claude-state`.
pub const Kind = enum { claude, codex, agy };

/// The longest action sent, in characters.
pub const action_max = 80;

/// The longest kept-inside target sent, in bytes; a longer one is dropped.
pub const denied_max = 256;

/// The longest message JSON sent: Ghostty keeps an OSC 1337 of up to 2048
/// bytes, `SetUserVar=LOSTTY_CLAUDE=` and the JSON's base64 included.
pub const json_max = 1500;

/// The longest conversation file path sent, in bytes; a longer one is
/// dropped rather than cut.
pub const transcript_max = 1024;

pub fn parseState(s: []const u8) ?State {
    return std.meta.stringToEnum(State, s);
}

/// Background task types that keep working for Claude after its turn, as
/// Claude Code names them in the Stop and SubagentStop hook input's
/// `background_tasks` (which lists only running and pending tasks).
/// Shells count even though a dev server can run for hours; monitors are
/// left out, as they only watch.
const working_task_types = [_][]const u8{ "subagent", "workflow", "teammate", "shell" };

/// The hook input Claude Code writes to stdin, parsed once for everything
/// that reads it. Input that isn't JSON is `.null`, which every reader
/// takes as a payload with nothing in it. `arena` owns the value.
pub fn parseInput(arena: Allocator, input: []const u8) std.json.Value {
    return std.json.parseFromSliceLeaky(std.json.Value, arena, input, .{}) catch .null;
}

/// Refines the hook's `state` with the hook input Claude Code passes on
/// stdin. Returns null when the hook should send nothing.
/// - Stop (`idle`): `agents` while working tasks are still running.
/// - SubagentStop (`resumed`): nothing while other working tasks still run.
/// - Notification: nothing for `idle_prompt` and `auth_success`, which
///   don't mean Claude is waiting on the person to continue.
/// Input that isn't a hook payload leaves `state` as it is.
pub fn refine(state: State, root: std.json.Value) ?State {
    if (root != .object) return state;
    const event = stringField(root, "hook_event_name") orelse return state;
    if (std.mem.eql(u8, event, "Notification")) {
        const kind = stringField(root, "notification_type") orelse return state;
        if (std.mem.eql(u8, kind, "idle_prompt") or std.mem.eql(u8, kind, "auth_success")) return null;
        return state;
    }
    if (std.mem.eql(u8, event, "Stop") and state == .idle) {
        return if (runningTasks(root, null)) .agents else .idle;
    }
    if (std.mem.eql(u8, event, "SubagentStop") and state == .resumed) {
        return if (runningTasks(root, stringField(root, "agent_id"))) null else .resumed;
    }
    return state;
}

/// Whether a Stop leaves the session with work that comes back to it: a
/// scheduled wakeup, cron or /loop (`session_crons`), or any background
/// task, monitors included. Quitting such a session asks "exit and stop
/// tasks?" and drops what it scheduled. Null for anything but a Stop.
pub fn pendingWork(root: std.json.Value) ?bool {
    if (root != .object) return null;
    const event = stringField(root, "hook_event_name") orelse return null;
    if (!std.mem.eql(u8, event, "Stop")) return null;
    for ([_][]const u8{ "session_crons", "background_tasks" }) |key| {
        const list = root.object.get(key) orelse continue;
        if (list == .array and list.array.items.len > 0) return true;
    }
    return false;
}

/// Whether a Notification hook's input is Claude asking permission (for
/// the tool call the last PreToolUse described).
pub fn isPermissionPrompt(root: std.json.Value) bool {
    if (root != .object) return false;
    const event = stringField(root, "hook_event_name") orelse return false;
    const kind = stringField(root, "notification_type") orelse return false;
    return std.mem.eql(u8, event, "Notification") and std.mem.eql(u8, kind, "permission_prompt");
}

/// The conversation file a Stop, StopFailure or Notification hook's input names
/// (`transcript_path`, which Claude Code and Codex both send). Null for
/// other events, a missing or blank path, or one longer than
/// `transcript_max` bytes. The Mac decides whether to read it.
pub fn transcriptPath(root: std.json.Value) ?[]const u8 {
    if (root != .object) return null;
    const event = stringField(root, "hook_event_name") orelse return null;
    const named = [_][]const u8{ "Stop", "StopFailure", "Notification" };
    for (named) |n| {
        if (std.mem.eql(u8, event, n)) break;
    } else return null;
    const path = textField(root, "transcript_path") orelse return null;
    return if (path.len > transcript_max) null else path;
}

/// The model the hook input names (`model`), as a model name may be
/// spelled; null for anything else.
pub fn model(root: std.json.Value) ?[]const u8 {
    if (root != .object) return null;
    const name = stringField(root, "model") orelse return null;
    if (name.len == 0 or name.len > 80) return null;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "-._:[]", c) == null) return null;
    return name;
}

/// The subagent a SubagentStart or SubagentStop hook fires for. Its
/// transcript is SubagentStop's `agent_transcript_path`; SubagentStart
/// names only the parent's, and the subagent's sits in a `subagents`
/// folder beside it (`<session>.jsonl` → `<session>/subagents/agent-<id>.jsonl`).
/// Null for Claude Code's own internal agents (prompt suggestions, /btw),
/// whose type is empty, and for anything else.
pub fn subagent(alloc: Allocator, root: std.json.Value) ?Subagent {
    if (root != .object) return null;
    const event = stringField(root, "hook_event_name") orelse return null;
    const id = textField(root, "agent_id") orelse return null;
    const kind = textField(root, "agent_type") orelse return null;
    if (std.mem.indexOfAny(u8, id, "/\\") != null or std.mem.indexOf(u8, id, "..") != null) return null;
    const transcript = if (std.mem.eql(u8, event, "SubagentStop"))
        textField(root, "agent_transcript_path") orelse return null
    else if (std.mem.eql(u8, event, "SubagentStart")) path: {
        const parent = textField(root, "transcript_path") orelse return null;
        if (!std.mem.endsWith(u8, parent, ".jsonl")) return null;
        const file = if (std.mem.startsWith(u8, id, "agent-")) id else std.fmt.allocPrint(alloc, "agent-{s}", .{id}) catch return null;
        break :path std.fmt.allocPrint(alloc, "{s}/subagents/{s}.jsonl", .{ parent[0 .. parent.len - ".jsonl".len], file }) catch return null;
    } else return null;
    if (transcript.len > transcript_max) return null;
    return .{ .id = id, .type = kind, .transcript = transcript };
}

/// The background shell a PostToolUse hook's Bash call started
/// (`tool_response.backgroundTaskId`). Claude Code writes its output to
/// `<session>/tasks/<id>.output`, the folder holding the session's
/// scratchpad. Null for anything else.
pub fn backgroundShell(alloc: Allocator, root: std.json.Value) ?Shell {
    if (root != .object) return null;
    const event = stringField(root, "hook_event_name") orelse return null;
    const tool = stringField(root, "tool_name") orelse return null;
    if (!std.mem.eql(u8, event, "PostToolUse") or !std.mem.eql(u8, tool, "Bash")) return null;
    const id = textField(root.object.get("tool_response") orelse return null, "backgroundTaskId") orelse return null;
    if (!isTaskId(id)) return null;
    const input_value = root.object.get("tool_input");
    const description = if (input_value) |v| textField(v, "description") else null;
    const command = if (input_value) |v| textField(v, "command") else null;
    const output = if (textField(root, "scratchpad_dir")) |dir| if (std.fs.path.dirnamePosix(dir)) |session|
        std.fmt.allocPrint(alloc, "{s}/tasks/{s}.output", .{ session, id }) catch null
    else
        null else null;
    return .{
        .id = id,
        .description = if (description) |d| clean(alloc, d) catch null else null,
        .command = if (command) |c| clean(alloc, c) catch null else null,
        .output = if (output) |o| if (o.len <= transcript_max) o else null else null,
    };
}

/// The background tasks a UserPromptSubmit says finished: the notice Claude
/// Code prompts itself with names each, with a `<status>` (`completed`,
/// `failed`, `killed`, `stopped`). Null for a prompt the owner typed.
pub fn finishedTasks(alloc: Allocator, root: std.json.Value) ?[]const Finished {
    if (root != .object) return null;
    const event = stringField(root, "hook_event_name") orelse return null;
    if (!std.mem.eql(u8, event, "UserPromptSubmit")) return null;
    const text = stringField(root, "prompt") orelse return null;
    if (!std.mem.startsWith(u8, std.mem.trimLeft(u8, text, " \t\r\n"), "<task-notification>")) return null;
    var ids: std.ArrayList(Finished) = .empty;
    var rest = text;
    while (std.mem.indexOf(u8, rest, "<task-id>")) |start| {
        rest = rest[start + "<task-id>".len ..];
        const end = std.mem.indexOf(u8, rest, "</task-id>") orelse break;
        const id = rest[0..end];
        rest = rest[end..];
        // Its status, before the next task's id.
        const notice = rest[0 .. std.mem.indexOf(u8, rest, "<task-id>") orelse rest.len];
        const failed = std.mem.indexOf(u8, notice, "<status>failed</status>") != null;
        if (isTaskId(id)) ids.append(alloc, .{ .id = id, .failed = failed }) catch return null;
    }
    return ids.toOwnedSlice(alloc) catch null;
}

/// A background task's id as Claude Code makes them: letters and digits.
fn isTaskId(id: []const u8) bool {
    if (id.len == 0 or id.len > 64) return false;
    for (id) |c| if (!std.ascii.isAlphanumeric(c)) return false;
    return true;
}

/// What a PreToolUse hook's tool call does, as a person reads it at a
/// glance: "Editing Foo.swift", "Searching for \"bar\"", or the
/// description Claude gave a shell command (never the command itself when
/// it gave one: commands can carry secrets). One line, at most
/// `action_max` characters. Null when the input isn't a PreToolUse
/// payload, or for a to-do list with nothing in progress.
pub fn action(alloc: Allocator, root: std.json.Value) ?[]const u8 {
    if (root != .object) return null;
    const event = stringField(root, "hook_event_name") orelse return null;
    if (!std.mem.eql(u8, event, "PreToolUse")) return null;
    const tool = stringField(root, "tool_name") orelse return null;
    return toolAction(alloc, tool, root.object.get("tool_input") orelse .null);
}

/// What a call of `tool` with `input` does, worded as `action` words it;
/// for a subagent's feed (feed.zig) too.
pub fn toolAction(alloc: Allocator, tool: []const u8, input: std.json.Value) ?[]const u8 {
    const raw = (describe(alloc, tool, input) catch return null) orelse return null;
    const line = clean(alloc, raw) catch return null;
    return if (line.len == 0) null else line;
}

fn describe(alloc: Allocator, tool: []const u8, input: std.json.Value) Allocator.Error!?[]const u8 {
    const is = struct {
        fn any(name: []const u8, names: []const []const u8) bool {
            for (names) |n| if (std.mem.eql(u8, name, n)) return true;
            return false;
        }
    }.any;
    if (is(tool, &.{ "Edit", "MultiEdit", "Write", "NotebookEdit" })) {
        if (textField(input, "file_path") orelse textField(input, "notebook_path")) |path|
            return try std.fmt.allocPrint(alloc, "Editing {s}", .{std.fs.path.basenamePosix(path)});
    } else if (is(tool, &.{"Read"})) {
        if (textField(input, "file_path")) |path|
            return try std.fmt.allocPrint(alloc, "Reading {s}", .{std.fs.path.basenamePosix(path)});
    } else if (is(tool, &.{ "Grep", "Glob" })) {
        if (textField(input, "pattern")) |pattern| return try std.fmt.allocPrint(alloc, "Searching for \"{s}\"", .{pattern});
    } else if (is(tool, &.{"WebSearch"})) {
        if (textField(input, "query")) |query| return try std.fmt.allocPrint(alloc, "Searching for \"{s}\"", .{query});
    } else if (is(tool, &.{"WebFetch"})) {
        if (textField(input, "url")) |url| return try std.fmt.allocPrint(alloc, "Reading {s}", .{host(url)});
    } else if (is(tool, &.{"Bash"})) {
        if (textField(input, "description")) |description| return description;
        if (textField(input, "command")) |command| {
            const trimmed = std.mem.trim(u8, command, " \t\r\n");
            return trimmed[0 .. std.mem.indexOfScalar(u8, trimmed, '\n') orelse trimmed.len];
        }
    } else if (is(tool, &.{ "Task", "Agent" })) {
        if (textField(input, "description")) |description| return try std.fmt.allocPrint(alloc, "Agent: {s}", .{description});
    } else if (is(tool, &.{"TodoWrite"})) {
        // The item now in progress, as Claude words it while working on it.
        const todos = if (input == .object) input.object.get("todos") orelse return null else return null;
        if (todos != .array) return null;
        for (todos.array.items) |todo| {
            const status = if (todo == .object) stringField(todo, "status") orelse continue else continue;
            if (!std.mem.eql(u8, status, "in_progress")) continue;
            return textField(todo, "activeForm") orelse textField(todo, "content");
        }
        return null;
    }
    // An MCP tool ("mcp__server__tool") by its own name.
    if (std.mem.startsWith(u8, tool, "mcp__")) if (std.mem.lastIndexOf(u8, tool, "__")) |i| {
        if (i + 2 < tool.len) return tool[i + 2 ..];
    };
    return tool;
}

/// A string field with something in it besides blanks.
fn textField(object: std.json.Value, key: []const u8) ?[]const u8 {
    if (object != .object) return null;
    const s = stringField(object, key) orelse return null;
    return if (std.mem.trim(u8, s, " \t\r\n").len == 0) null else s;
}

/// "https://docs.example.com:8080/a?b" → "docs.example.com".
fn host(url: []const u8) []const u8 {
    const rest = if (std.mem.indexOf(u8, url, "://")) |i| url[i + 3 ..] else url;
    const end = std.mem.indexOfAny(u8, rest, "/:?#") orelse rest.len;
    return if (end == 0) url else rest[0..end];
}

/// One line: control characters and runs of blanks become one space, then
/// at most `action_max` characters, the last an ellipsis when cut.
pub fn clean(alloc: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var blank = false;
    for (raw) |c| {
        if (c <= ' ' or c == 0x7f) {
            blank = out.items.len > 0;
            continue;
        }
        if (blank) try out.append(alloc, ' ');
        blank = false;
        try out.append(alloc, c);
    }
    // Characters start at every byte but UTF-8 continuation bytes.
    var chars: usize = 0;
    for (out.items) |c| chars += @intFromBool(c & 0xC0 != 0x80);
    if (chars > action_max) {
        var seen: usize = 0;
        const cut = for (out.items, 0..) |c, i| {
            if (c & 0xC0 == 0x80) continue;
            if (seen == action_max - 1) break i;
            seen += 1;
        } else out.items.len;
        out.shrinkRetainingCapacity(cut);
        while (out.items.len > 0 and out.items[out.items.len - 1] == ' ') out.items.len -= 1;
        try out.appendSlice(alloc, "\u{2026}");
    }
    return out.toOwnedSlice(alloc);
}

fn stringField(object: std.json.Value, key: []const u8) ?[]const u8 {
    const value = object.object.get(key) orelse return null;
    return if (value == .string) value.string else null;
}

/// Whether `background_tasks` lists a working task other than `except` (the
/// subagent that is stopping; its task id is its agent id).
fn runningTasks(root: std.json.Value, except: ?[]const u8) bool {
    const tasks = root.object.get("background_tasks") orelse return false;
    if (tasks != .array) return false;
    for (tasks.array.items) |task| {
        if (task != .object) continue;
        const kind = stringField(task, "type") orelse continue;
        const is_working = for (working_task_types) |t| {
            if (std.mem.eql(u8, kind, t)) break true;
        } else false;
        if (!is_working) continue;
        if (except) |id| if (stringField(task, "id")) |task_id| if (std.mem.eql(u8, task_id, id)) continue;
        return true;
    }
    return false;
}

/// The state named right after `+claude-state` in argv, if valid.
pub fn stateFromArgs(argv: []const []const u8) ?State {
    for (argv, 0..) |arg, i| {
        if (!std.mem.eql(u8, arg, "+claude-state")) continue;
        if (i + 1 >= argv.len) return null;
        return parseState(argv[i + 1]);
    }
    return null;
}

/// The agent named by `--agent=<name>` after `+claude-state`; Claude when
/// there is none or the name is unknown.
pub fn kindFromArgs(argv: []const []const u8) Kind {
    var seen = false;
    for (argv) |arg| {
        if (!seen) {
            seen = std.mem.eql(u8, arg, "+claude-state");
            continue;
        }
        const prefix = "--agent=";
        if (!std.mem.startsWith(u8, arg, prefix)) continue;
        return std.meta.stringToEnum(Kind, arg[prefix.len..]) orelse .claude;
    }
    return .claude;
}

pub const ProcInfo = struct {
    ppid: i32,
    /// Terminal name as `ps` prints it ("ttys001", "pts/3"), or null.
    tty: ?[]const u8,
};

/// Parses `ps -o ppid=,tty= -p <pid>` output.
pub fn parsePs(out: []const u8) ?ProcInfo {
    var it = std.mem.tokenizeAny(u8, out, " \t\r\n");
    const ppid = std.fmt.parseInt(i32, it.next() orelse return null, 10) catch return null;
    const tty = it.next() orelse return .{ .ppid = ppid, .tty = null };
    return .{ .ppid = ppid, .tty = if (isTtyName(tty)) tty else null };
}

/// "ttys001" or "pts/3": letters/digits with at most one "/" and no dots.
pub fn isTtyName(s: []const u8) bool {
    if (s.len == 0 or std.mem.indexOfScalar(u8, s, '?') != null) return false;
    var slashes: usize = 0;
    for (s) |c| {
        if (c == '/') {
            slashes += 1;
        } else if (!std.ascii.isAlphanumeric(c)) return false;
    }
    return slashes <= 1;
}

/// Claude Code runs hooks without a controlling terminal, and Gemini runs
/// commands in a terminal of its own that nobody sees. Walk up from `start`
/// (at most `max_hops` processes) to the first one attached to a terminal,
/// then on while its parents share one: the last is the pane's own, where
/// the agent and its shell run.
/// `ctx.lookup(pid) ?ProcInfo` supplies process info.
pub fn findTty(ctx: anytype, start: i32, max_hops: usize) ?[]const u8 {
    var found: ?[]const u8 = null;
    var pid = start;
    var hops: usize = 0;
    while (hops < max_hops and pid > 1) : (hops += 1) {
        const info = ctx.lookup(pid) orelse break;
        if (info.tty) |tty| {
            found = tty;
        } else if (found != null) break;
        pid = info.ppid;
    }
    return found;
}

/// OSC 1337 SetUserVar carrying `{"v":1,"state":"<state>"}`, plus
/// `"action"`, `"wait"`, `"transcript"`, `"denied"` and `"from"` when
/// `detail` has them. With `tmux`, wrapped in tmux's DCS passthrough (requires
/// `allow-passthrough on`).
pub fn encodeSequence(alloc: Allocator, state: State, detail: Detail, tmux: bool) ![]u8 {
    const json = try encodeJson(alloc, state, detail);
    defer alloc.free(json);
    return encodeUserVar(alloc, user_var_name, json, tmux);
}

/// Whether the message for `state` and `detail` fits in what the terminal
/// takes (`json_max`).
pub fn fits(alloc: Allocator, state: State, detail: Detail) bool {
    const json = encodeJson(alloc, state, detail) catch return false;
    defer alloc.free(json);
    return json.len <= json_max;
}

fn encodeJson(alloc: Allocator, state: State, detail: Detail) ![]u8 {
    return std.json.Stringify.valueAlloc(alloc, .{
        .v = 1,
        .state = @tagName(state),
        .action = detail.action,
        .wait = detail.wait,
        .transcript = detail.transcript,
        .denied = detail.denied,
        .sent = detail.sent,
        .wake = detail.wake,
        .agent = detail.agent,
        .shell = detail.shell,
        .from = if (detail.agent == null) detail.from else null,
        .pending = detail.pending,
        .kind = if (detail.kind) |k| (if (k == .claude) null else @as(?[]const u8, @tagName(k))) else null,
        .model = detail.model,
    }, .{ .emit_null_optional_fields = false });
}

/// OSC 1337 SetUserVar setting `name` to `json` (base64-encoded on the
/// wire). With `tmux`, wrapped in tmux's DCS passthrough.
pub fn encodeUserVar(alloc: Allocator, name: []const u8, json: []const u8, tmux: bool) ![]u8 {
    const encoder = std.base64.standard.Encoder;
    const b64 = try alloc.alloc(u8, encoder.calcSize(json.len));
    defer alloc.free(b64);
    _ = encoder.encode(b64, json);
    if (tmux) {
        return std.fmt.allocPrint(alloc, "\x1bPtmux;\x1b\x1b]1337;SetUserVar={s}={s}\x07\x1b\\", .{ name, b64 });
    }
    return std.fmt.allocPrint(alloc, "\x1b]1337;SetUserVar={s}={s}\x07", .{ name, b64 });
}

test "claude protocol: parsePs" {
    const t = std.testing;
    const a = parsePs("  38137 ttys001\n").?;
    try t.expectEqual(@as(i32, 38137), a.ppid);
    try t.expectEqualStrings("ttys001", a.tty.?);
    const b = parsePs("1 ??\n").?;
    try t.expect(b.tty == null);
    const c = parsePs("812 pts/3\n").?;
    try t.expectEqualStrings("pts/3", c.tty.?);
    try t.expect(parsePs("812 ?\n").?.tty == null);
    try t.expect(parsePs("") == null);
    try t.expect(parsePs("abc ttys001") == null);
    // Nothing path-like beyond one "pts/N" level.
    try t.expect(parsePs("5 ../../etc/passwd").?.tty == null);
}

test "claude protocol: findTty walks up to the pane's terminal" {
    const Table = struct {
        pub fn lookup(_: @This(), pid: i32) ?ProcInfo {
            return switch (pid) {
                300 => .{ .ppid = 200, .tty = null }, // +claude-state's sh
                200 => .{ .ppid = 100, .tty = null }, // hook runner
                100 => .{ .ppid = 1, .tty = "ttys001" }, // claude
                // Gemini's command runs in Gemini's own terminal.
                40 => .{ .ppid = 30, .tty = "ttys009" }, // lostty
                30 => .{ .ppid = 20, .tty = "ttys001" }, // antigravity
                20 => .{ .ppid = 10, .tty = "ttys001" }, // the pane's shell
                10 => .{ .ppid = 1, .tty = null }, // tmux server
                else => null,
            };
        }
    };
    const t = std.testing;
    try t.expectEqualStrings("ttys001", findTty(Table{}, 300, 8).?);
    try t.expect(findTty(Table{}, 300, 2) == null);
    try t.expect(findTty(Table{}, 999, 8) == null);
    try t.expectEqualStrings("ttys001", findTty(Table{}, 40, 8).?);
}

test "claude protocol: parseState" {
    const t = std.testing;
    try t.expectEqual(State.busy, parseState("busy").?);
    try t.expectEqual(State.idle, parseState("idle").?);
    try t.expectEqual(State.exit, parseState("exit").?);
    try t.expectEqual(State.agents, parseState("agents").?);
    try t.expectEqual(State.resumed, parseState("resumed").?);
    try t.expectEqual(State.tool, parseState("tool").?);
    try t.expect(parseState("BUSY") == null);
    try t.expect(parseState("") == null);
}

test "claude protocol: stateFromArgs" {
    const t = std.testing;
    try t.expectEqual(State.busy, stateFromArgs(&.{ "/x/ghostty", "+claude-state", "busy" }).?);
    try t.expect(stateFromArgs(&.{ "/x/ghostty", "+claude-state" }) == null);
    try t.expect(stateFromArgs(&.{ "/x/ghostty", "+claude-state", "nope" }) == null);
    try t.expect(stateFromArgs(&.{ "/x/ghostty", "busy" }) == null);
}

test "claude protocol: encodeSequence round-trips through base64" {
    const alloc = std.testing.allocator;
    const seq = try encodeSequence(alloc, .idle, .{}, false);
    defer alloc.free(seq);
    const prefix = "\x1b]1337;SetUserVar=LOSTTY_CLAUDE=";
    try std.testing.expect(std.mem.startsWith(u8, seq, prefix));
    try std.testing.expect(std.mem.endsWith(u8, seq, "\x07"));
    const b64 = seq[prefix.len .. seq.len - 1];
    var out: [64]u8 = undefined;
    const n = try std.base64.standard.Decoder.calcSizeForSlice(b64);
    try std.base64.standard.Decoder.decode(out[0..n], b64);
    try std.testing.expectEqualStrings("{\"v\":1,\"state\":\"idle\"}", out[0..n]);
}

test "claude protocol: encodeSequence wraps for tmux" {
    const alloc = std.testing.allocator;
    const seq = try encodeSequence(alloc, .busy, .{}, true);
    defer alloc.free(seq);
    try std.testing.expect(std.mem.startsWith(u8, seq, "\x1bPtmux;\x1b\x1b]1337;SetUserVar=LOSTTY_CLAUDE="));
    try std.testing.expect(std.mem.endsWith(u8, seq, "\x07\x1b\\"));
}

test "claude protocol: Stop with subagents or shells still running reports agents" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const running =
        \\{"hook_event_name":"Stop","stop_hook_active":false,"background_tasks":[
        \\{"id":"b1","type":"shell","status":"running","description":"dev server"},
        \\{"id":"a7","type":"subagent","status":"running","description":"Explore","agent_type":"Explore"}]}
    ;
    try t.expectEqual(State.agents, refine(.idle, parseInput(alloc, running)).?);
    const workflow =
        \\{"hook_event_name":"Stop","background_tasks":[{"id":"w1","type":"workflow","status":"pending"}]}
    ;
    try t.expectEqual(State.agents, refine(.idle, parseInput(alloc, workflow)).?);
    // A background shell counts too; a monitor alone doesn't.
    const shell =
        \\{"hook_event_name":"Stop","background_tasks":[{"id":"b1","type":"shell","status":"running"}]}
    ;
    try t.expectEqual(State.agents, refine(.idle, parseInput(alloc, shell)).?);
    const monitor =
        \\{"hook_event_name":"Stop","background_tasks":[{"id":"m1","type":"monitor","status":"running"}]}
    ;
    try t.expectEqual(State.idle, refine(.idle, parseInput(alloc, monitor)).?);
    try t.expectEqual(State.idle, refine(.idle, parseInput(alloc, "{\"hook_event_name\":\"Stop\",\"background_tasks\":[]}")).?);
    try t.expectEqual(State.idle, refine(.idle, parseInput(alloc, "{\"hook_event_name\":\"Stop\"}")).?);
}

test "claude protocol: a Stop says whether work will come back to the session" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const wakeup =
        \\{"hook_event_name":"Stop","background_tasks":[],"session_crons":[
        \\{"id":"c1","schedule":"7 14 13 11 *","recurring":false,"prompt":"check in"}]}
    ;
    try t.expectEqual(true, pendingWork(parseInput(alloc, wakeup)).?);
    const monitor =
        \\{"hook_event_name":"Stop","background_tasks":[{"id":"m1","type":"monitor","status":"running"}]}
    ;
    try t.expectEqual(true, pendingWork(parseInput(alloc, monitor)).?);
    try t.expectEqual(false, pendingWork(parseInput(alloc, "{\"hook_event_name\":\"Stop\",\"background_tasks\":[],\"session_crons\":[]}")).?);
    try t.expectEqual(false, pendingWork(parseInput(alloc, "{\"hook_event_name\":\"Stop\"}")).?);
    try t.expect(pendingWork(parseInput(alloc, "{\"hook_event_name\":\"Notification\",\"notification_type\":\"permission_prompt\"}")) == null);
    try t.expect(pendingWork(parseInput(alloc, "not json")) == null);
}

test "claude protocol: SubagentStop resumes only when nothing else still works" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const last =
        \\{"hook_event_name":"SubagentStop","agent_id":"a7","background_tasks":[
        \\{"id":"a7","type":"subagent","status":"running"},{"id":"m1","type":"monitor","status":"running"}]}
    ;
    try t.expectEqual(State.resumed, refine(.resumed, parseInput(alloc, last)).?);
    const shell =
        \\{"hook_event_name":"SubagentStop","agent_id":"a7","background_tasks":[
        \\{"id":"a7","type":"subagent","status":"running"},{"id":"b1","type":"shell","status":"running"}]}
    ;
    try t.expect(refine(.resumed, parseInput(alloc, shell)) == null);
    const others =
        \\{"hook_event_name":"SubagentStop","agent_id":"a7","background_tasks":[
        \\{"id":"a7","type":"subagent","status":"running"},{"id":"a8","type":"subagent","status":"running"}]}
    ;
    try t.expect(refine(.resumed, parseInput(alloc, others)) == null);
}

test "claude protocol: idle and auth notifications send nothing" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    try t.expect(refine(.idle, parseInput(alloc, "{\"hook_event_name\":\"Notification\",\"notification_type\":\"idle_prompt\"}")) == null);
    try t.expect(refine(.idle, parseInput(alloc, "{\"hook_event_name\":\"Notification\",\"notification_type\":\"auth_success\"}")) == null);
    try t.expectEqual(State.idle, refine(.idle, parseInput(alloc, "{\"hook_event_name\":\"Notification\",\"notification_type\":\"permission_prompt\"}")).?);
    try t.expectEqual(State.idle, refine(.idle, parseInput(alloc, "{\"hook_event_name\":\"Notification\"}")).?);
}

test "claude protocol: input that isn't a hook payload keeps the state" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    try t.expectEqual(State.idle, refine(.idle, parseInput(alloc, "")).?);
    try t.expectEqual(State.idle, refine(.idle, parseInput(alloc, "not json")).?);
    try t.expectEqual(State.resumed, refine(.resumed, parseInput(alloc, "[1,2]")).?);
    try t.expectEqual(State.busy, refine(.busy, parseInput(alloc, "{\"hook_event_name\":\"UserPromptSubmit\"}")).?);
    // Only a Stop hook's idle is refined to agents.
    const stop = "{\"hook_event_name\":\"Stop\",\"background_tasks\":[{\"id\":\"a\",\"type\":\"subagent\"}]}";
    try t.expectEqual(State.exit, refine(.exit, parseInput(alloc, stop)).?);
}

fn decodeSequence(alloc: Allocator, seq: []const u8) ![]u8 {
    const prefix = "\x1b]1337;SetUserVar=LOSTTY_CLAUDE=";
    const b64 = seq[prefix.len .. seq.len - 1];
    const out = try alloc.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(b64));
    try std.base64.standard.Decoder.decode(out, b64);
    return out;
}

test "claude protocol: encodeSequence carries the action, a wait and who sent it" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const tool = try encodeSequence(alloc, .tool, .{ .action = "Searching for \"a\\b\"" }, false);
    try t.expectEqualStrings(
        \\{"v":1,"state":"tool","action":"Searching for \"a\\b\""}
    , try decodeSequence(alloc, tool));
    const asks = try encodeSequence(alloc, .idle, .{ .wait = .permission, .from = .codex }, false);
    try t.expectEqualStrings("{\"v\":1,\"state\":\"idle\",\"wait\":\"permission\",\"from\":\"codex\"}", try decodeSequence(alloc, asks));
    const sub = try encodeSequence(alloc, .subagent, .{ .agent = .{ .id = "a", .type = "Explore", .transcript = "/t" }, .from = .claude }, false);
    try t.expect(std.mem.indexOf(u8, try decodeSequence(alloc, sub), "\"from\"") == null);
}

test "claude protocol: action words each tool call" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"/a/b/Foo.swift\"}}", "Editing Foo.swift" },
        .{ "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"/a/new.md\"}}", "Editing new.md" },
        .{ "{\"tool_name\":\"NotebookEdit\",\"tool_input\":{\"notebook_path\":\"/n.ipynb\"}}", "Editing n.ipynb" },
        .{ "{\"tool_name\":\"Read\",\"tool_input\":{\"file_path\":\"/a/TmuxRemote.swift\"}}", "Reading TmuxRemote.swift" },
        .{ "{\"tool_name\":\"Grep\",\"tool_input\":{\"pattern\":\"listFormat\"}}", "Searching for \"listFormat\"" },
        .{ "{\"tool_name\":\"Glob\",\"tool_input\":{\"pattern\":\"**/*.zig\"}}", "Searching for \"**/*.zig\"" },
        .{ "{\"tool_name\":\"WebSearch\",\"tool_input\":{\"query\":\"tmux hooks\"}}", "Searching for \"tmux hooks\"" },
        .{ "{\"tool_name\":\"WebFetch\",\"tool_input\":{\"url\":\"https://docs.example.com:8/a?b\"}}", "Reading docs.example.com" },
        .{ "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"TOKEN=x make\",\"description\":\"Build the app\"}}", "Build the app" },
        .{ "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"  zig build test\\n  echo done\"}}", "zig build test" },
        .{ "{\"tool_name\":\"Agent\",\"tool_input\":{\"description\":\"Find sources\"}}", "Agent: Find sources" },
        .{ "{\"tool_name\":\"Task\",\"tool_input\":{\"description\":\"Find sources\"}}", "Agent: Find sources" },
        .{ "{\"tool_name\":\"TodoWrite\",\"tool_input\":{\"todos\":[{\"status\":\"completed\",\"activeForm\":\"Old\"},{\"status\":\"in_progress\",\"activeForm\":\"Fixing the header\"}]}}", "Fixing the header" },
        .{ "{\"tool_name\":\"mcp__XcodeBuildMCP__build_sim\",\"tool_input\":{}}", "build_sim" },
        .{ "{\"tool_name\":\"Skill\",\"tool_input\":{\"skill\":\"x\"}}", "Skill" },
        // A field missing or blank: the tool's name.
        .{ "{\"tool_name\":\"Read\",\"tool_input\":{\"file_path\":\"  \"}}", "Read" },
        .{ "{\"tool_name\":\"Bash\"}", "Bash" },
        // One line, blanks collapsed.
        .{ "{\"tool_name\":\"Bash\",\"tool_input\":{\"description\":\"Run\\tthe\\n\\ntests  \"}}", "Run the tests" },
    };
    for (cases) |c| {
        const input = try std.fmt.allocPrint(alloc, "{{\"hook_event_name\":\"PreToolUse\",{s}", .{c[0][1..]});
        try t.expectEqualStrings(c[1], action(alloc, parseInput(alloc, input)) orelse "(null)");
    }
}

test "claude protocol: action caps the line and ignores other input" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const long = "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Bash\",\"tool_input\":{\"description\":\"" ++
        "\u{e9}" ** 100 ++ "\"}}";
    const line = action(alloc, parseInput(alloc, long)).?;
    try t.expectEqual(@as(usize, action_max), try std.unicode.utf8CountCodepoints(line));
    try t.expect(std.mem.endsWith(u8, line, "\u{2026}"));
    // A cut that lands after a blank doesn't leave it before the ellipsis.
    const spaced = "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Bash\",\"tool_input\":{\"description\":\"" ++
        "a" ** 78 ++ " " ++ "b" ** 10 ++ "\"}}";
    try t.expectEqualStrings("a" ** 78 ++ "\u{2026}", action(alloc, parseInput(alloc, spaced)).?);
    const todo = "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"TodoWrite\",\"tool_input\":{\"todos\":[{\"status\":\"pending\",\"activeForm\":\"Later\"}]}}";
    try t.expect(action(alloc, parseInput(alloc, todo)) == null);
    try t.expect(action(alloc, parseInput(alloc, "{\"hook_event_name\":\"Stop\",\"tool_name\":\"Bash\"}")) == null);
    try t.expect(action(alloc, parseInput(alloc, "not json")) == null);
    try t.expect(action(alloc, parseInput(alloc, "")) == null);
}
test "claude protocol: transcriptPath reads Stop and Notification input" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    try t.expectEqualStrings("/Users/a/.claude/projects/p/s.jsonl", transcriptPath(parseInput(alloc, "{\"hook_event_name\":\"Stop\",\"transcript_path\":\"/Users/a/.claude/projects/p/s.jsonl\"}")).?);
    try t.expectEqualStrings("/Users/a/.codex/sessions/r.jsonl", transcriptPath(parseInput(alloc, "{\"hook_event_name\":\"Notification\",\"notification_type\":\"permission_prompt\",\"transcript_path\":\"/Users/a/.codex/sessions/r.jsonl\"}")).?);
    try t.expect(transcriptPath(parseInput(alloc, "{\"hook_event_name\":\"Stop\"}")) == null);
    try t.expect(transcriptPath(parseInput(alloc, "{\"hook_event_name\":\"Stop\",\"transcript_path\":\"  \"}")) == null);
    try t.expect(transcriptPath(parseInput(alloc, "{\"hook_event_name\":\"Stop\",\"transcript_path\":42}")) == null);
    try t.expect(transcriptPath(parseInput(alloc, "{\"hook_event_name\":\"PreToolUse\",\"transcript_path\":\"/x.jsonl\"}")) == null);
    try t.expect(transcriptPath(parseInput(alloc, "not json")) == null);
    try t.expect(transcriptPath(parseInput(alloc, "")) == null);
}

test "claude protocol: transcriptPath drops an over-long path" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const at_max = "{\"hook_event_name\":\"Stop\",\"transcript_path\":\"/" ++ "a" ** (transcript_max - 1) ++ "\"}";
    try t.expectEqual(@as(usize, transcript_max), transcriptPath(parseInput(alloc, at_max)).?.len);
    const over = "{\"hook_event_name\":\"Stop\",\"transcript_path\":\"/" ++ "a" ** transcript_max ++ "\"}";
    try t.expect(transcriptPath(parseInput(alloc, over)) == null);
}

test "claude protocol: encodeSequence carries the transcript" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const done = try encodeSequence(alloc, .idle, .{ .transcript = "/Users/a/.claude/projects/p/s.jsonl" }, false);
    try t.expectEqualStrings(
        "{\"v\":1,\"state\":\"idle\",\"transcript\":\"/Users/a/.claude/projects/p/s.jsonl\"}",
        try decodeSequence(alloc, done),
    );
    const asks = try encodeSequence(alloc, .idle, .{ .wait = .failed, .transcript = "/t.jsonl" }, false);
    try t.expectEqualStrings(
        "{\"v\":1,\"state\":\"idle\",\"wait\":\"failed\",\"transcript\":\"/t.jsonl\"}",
        try decodeSequence(alloc, asks),
    );
}

test "claude protocol: encodeSequence carries a message kept inside the zone" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const kept = try encodeSequence(alloc, .tool, .{ .action = "SendMessage", .denied = "lostty-a9" }, false);
    try t.expectEqualStrings(
        \\{"v":1,"state":"tool","action":"SendMessage","denied":"lostty-a9"}
    , try decodeSequence(alloc, kept));
    const sent = try encodeSequence(alloc, .tool, .{ .action = "SendMessage", .sent = "lostty-a9" }, false);
    try t.expectEqualStrings(
        \\{"v":1,"state":"tool","action":"SendMessage","sent":"lostty-a9"}
    , try decodeSequence(alloc, sent));
}

test "claude protocol: encodeSequence carries a message held for a sleeping agent" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const detail: Detail = .{ .action = "SendMessage", .wake = .{ .pane = "P1", .from = "me", .message = "hi" } };
    try t.expectEqualStrings(
        \\{"v":1,"state":"tool","action":"SendMessage","wake":{"pane":"P1","from":"me","message":"hi"}}
    , try decodeSequence(alloc, try encodeSequence(alloc, .tool, detail, false)));
    try t.expect(fits(alloc, .tool, detail));
    const long = try alloc.alloc(u8, json_max);
    @memset(long, 'x');
    try t.expect(!fits(alloc, .tool, .{ .action = "SendMessage", .wake = .{ .pane = "P1", .message = long } }));
}

test "claude protocol: the longest message fits in the terminal's OSC buffer" {
    const osc_max = 2048;
    try std.testing.expect("SetUserVar=LOSTTY_CLAUDE=".len + std.base64.standard.Encoder.calcSize(json_max) <= osc_max);
}

test "claude protocol: a started subagent's transcript sits beside its parent's" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const started = subagent(a, parseInput(a,
        \\{"hook_event_name":"SubagentStart","transcript_path":"/h/.claude/projects/p/s1.jsonl","agent_id":"a765","agent_type":"Explore"}
    )).?;
    try std.testing.expectEqualStrings("a765", started.id);
    try std.testing.expectEqualStrings("Explore", started.type);
    try std.testing.expectEqualStrings("/h/.claude/projects/p/s1/subagents/agent-a765.jsonl", started.transcript);
    // An id that already reads "agent-…" isn't doubled.
    try std.testing.expectEqualStrings("/p/s1/subagents/agent-abc.jsonl", subagent(a, parseInput(a,
        \\{"hook_event_name":"SubagentStart","transcript_path":"/p/s1.jsonl","agent_id":"agent-abc","agent_type":"Plan"}
    )).?.transcript);
}

test "claude protocol: a stopped subagent names its own transcript" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const stopped = subagent(a, parseInput(a,
        \\{"hook_event_name":"SubagentStop","transcript_path":"/p/s1.jsonl","agent_id":"def456","agent_type":"Explore","agent_transcript_path":"/p/s1/subagents/agent-def456.jsonl"}
    )).?;
    try std.testing.expectEqualStrings("def456", stopped.id);
    try std.testing.expectEqualStrings("/p/s1/subagents/agent-def456.jsonl", stopped.transcript);
}

test "claude protocol: internal agents and odd ids aren't subagents" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        \\{"hook_event_name":"SubagentStop","agent_id":"x1","agent_type":"","agent_transcript_path":"/p/x.jsonl"}
        ,
        \\{"hook_event_name":"SubagentStart","transcript_path":"/p/s1.jsonl","agent_id":"../../etc","agent_type":"Explore"}
        ,
        \\{"hook_event_name":"SubagentStart","transcript_path":"/p/s1.txt","agent_id":"a1","agent_type":"Explore"}
        ,
        \\{"hook_event_name":"Stop","transcript_path":"/p/s1.jsonl","agent_id":"a1","agent_type":"Explore"}
        ,
        "nope",
    }) |input| try std.testing.expect(subagent(a, parseInput(a, input)) == null);
}

test "claude protocol: a subagent message carries the agent" {
    const a = std.testing.allocator;
    const seq = try encodeSequence(a, .subagent, .{ .agent = .{ .id = "a1", .type = "Explore", .transcript = "/p/agent-a1.jsonl" } }, false);
    defer a.free(seq);
    const prefix = "\x1b]1337;SetUserVar=LOSTTY_CLAUDE=";
    const b64 = seq[prefix.len .. seq.len - 1];
    var json: [256]u8 = undefined;
    const n = try std.base64.standard.Decoder.calcSizeForSlice(b64);
    try std.base64.standard.Decoder.decode(json[0..n], b64);
    try std.testing.expectEqualStrings(
        \\{"v":1,"state":"subagent","agent":{"id":"a1","type":"Explore","transcript":"/p/agent-a1.jsonl"}}
    , json[0..n]);
}

test "claude protocol: a background Bash call names its shell and output" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const shell = backgroundShell(a, parseInput(a,
        \\{"scratchpad_dir":"/private/tmp/claude-501/-p/9bfe/scratchpad","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"sleep 2","description":"Print six\nticks","run_in_background":true},"tool_response":{"stdout":"","backgroundTaskId":"bbsacozcd"}}
    )).?;
    try std.testing.expectEqualStrings("bbsacozcd", shell.id);
    try std.testing.expectEqualStrings("Print six ticks", shell.description.?);
    try std.testing.expectEqualStrings("sleep 2", shell.command.?);
    try std.testing.expectEqualStrings("/private/tmp/claude-501/-p/9bfe/tasks/bbsacozcd.output", shell.output.?);
    // A foreground call, another tool, or an odd id names none.
    for ([_][]const u8{
        \\{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_response":{"stdout":"hi"}}
        ,
        \\{"hook_event_name":"PostToolUse","tool_name":"Read","tool_response":{"backgroundTaskId":"b1"}}
        ,
        \\{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_response":{"backgroundTaskId":"../x"}}
        ,
    }) |input| try std.testing.expect(backgroundShell(a, parseInput(a, input)) == null);
}

test "claude protocol: a task notification prompt names the finished tasks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const finished = finishedTasks(a, parseInput(a,
        \\{"hook_event_name":"UserPromptSubmit","prompt":"<task-notification>\n<task-id>bbsacozcd</task-id>\n<status>completed</status>\n</task-notification>\n<task-notification>\n<task-id>b2</task-id>\n</task-notification>"}
    )).?;
    try std.testing.expectEqual(@as(usize, 2), finished.len);
    try std.testing.expectEqualStrings("bbsacozcd", finished[0].id);
    try std.testing.expect(!finished[0].failed);
    try std.testing.expectEqualStrings("b2", finished[1].id);
    const failed = finishedTasks(a, parseInput(a,
        \\{"hook_event_name":"UserPromptSubmit","prompt":"<task-notification>\n<task-id>b3</task-id>\n<status>failed</status>\n</task-notification>\n<task-notification>\n<task-id>b4</task-id>\n<status>killed</status>\n</task-notification>"}
    )).?;
    try std.testing.expect(failed[0].failed);
    try std.testing.expect(!failed[1].failed);
    try std.testing.expect(finishedTasks(a, parseInput(a,
        \\{"hook_event_name":"UserPromptSubmit","prompt":"fix the <task-id>x</task-id> parser"}
    )) == null);
    try std.testing.expect(finishedTasks(a, parseInput(a,
        \\{"hook_event_name":"Stop"}
    )) == null);
}

test "claude protocol: a shell message carries the shell" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings(
        \\{"v":1,"state":"shell","shell":{"id":"b1","description":"Dev server","output":"/t/tasks/b1.output"}}
    , try decodeSequence(a, try encodeSequence(a, .shell, .{ .shell = .{ .id = "b1", .description = "Dev server", .output = "/t/tasks/b1.output" } }, false)));
    try std.testing.expectEqualStrings(
        \\{"v":1,"state":"shell_done","shell":{"id":"b1"}}
    , try decodeSequence(a, try encodeSequence(a, .shell_done, .{ .shell = .{ .id = "b1" } }, false)));
    try std.testing.expectEqualStrings(
        \\{"v":1,"state":"shell_done","shell":{"id":"b1","failed":true}}
    , try decodeSequence(a, try encodeSequence(a, .shell_done, .{ .shell = .{ .id = "b1", .failed = true } }, false)));
}

test "claude protocol: kindFromArgs" {
    try std.testing.expectEqual(Kind.codex, kindFromArgs(&.{ "lostty", "+claude-state", "busy", "--agent=codex" }));
    try std.testing.expectEqual(Kind.agy, kindFromArgs(&.{ "lostty", "+claude-state", "busy", "--agent=agy" }));
    try std.testing.expectEqual(Kind.claude, kindFromArgs(&.{ "lostty", "+claude-state", "busy" }));
    try std.testing.expectEqual(Kind.claude, kindFromArgs(&.{ "lostty", "+claude-state", "busy", "--agent=bogus" }));
    try std.testing.expectEqual(Kind.claude, kindFromArgs(&.{ "--agent=codex", "+claude-state", "busy" }));
}

test "claude protocol: a model id is read, and odd ones are dropped" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("gpt-6.1-sol", model(parseInput(a, "{\"model\":\"gpt-6.1-sol\"}")).?);
    try std.testing.expect(model(parseInput(a, "{\"model\":\"a b\"}")) == null);
    try std.testing.expect(model(parseInput(a, "{\"model\":7}")) == null);
    try std.testing.expect(model(parseInput(a, "{}")) == null);
    const json = try encodeJson(std.testing.allocator, .idle, .{ .kind = .codex, .model = "gpt-6.1-sol" });
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"model\":\"gpt-6.1-sol\"") != null);
}

test "claude protocol: the message carries the agent kind, except Claude's" {
    const alloc = std.testing.allocator;
    const codex = try encodeJson(alloc, .busy, .{ .kind = .codex });
    defer alloc.free(codex);
    try std.testing.expectEqualStrings("{\"v\":1,\"state\":\"busy\",\"kind\":\"codex\"}", codex);
    const agy = try encodeJson(alloc, .idle, .{ .kind = .agy });
    defer alloc.free(agy);
    try std.testing.expect(std.mem.indexOf(u8, agy, "\"kind\":\"agy\"") != null);
    const claude = try encodeJson(alloc, .busy, .{ .kind = .claude });
    defer alloc.free(claude);
    try std.testing.expectEqualStrings("{\"v\":1,\"state\":\"busy\"}", claude);
}
