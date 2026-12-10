const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Action = @import("ghostty.zig").Action;
const agent_out = @import("claude/agent_out.zig");
const protocol = @import("claude/protocol.zig");
const sleep = @import("claude/sleep.zig");
const speak = @import("claude/speak.zig");
const zone = @import("claude/zone.zig");
const peers = @import("peers.zig");
const wire = @import("guard/wire.zig");
const orca = @import("editions/orca/state.zig");
const outbox = @import("claude/outbox.zig");
const agent_usage = @import("claude/agent_usage.zig");

pub const Options = struct {
    pub fn deinit(self: Options) void {
        _ = self;
    }

    /// Enables "-h" and "--help" to work.
    pub fn help(self: Options) !void {
        _ = self;
        return Action.help_error;
    }
};

/// The `claude-state` command is run by Lostty's Claude Code hooks to tell
/// the pane it runs in whether Claude is working: `+claude-state busy`,
/// `idle`, `exit`, `agents` or `resumed`. For `idle` and `resumed` it reads
/// the hook input on stdin, which can turn a Stop into `agents` (subagents
/// or background shells still working) or mean nothing should be sent
/// (protocol.refine). An `idle` says why the agent waits (permission,
/// question, failed, finished; editions/orca/state.zig) and names the
/// conversation file, for the Mac's turn observer. `tool` (PreToolUse) sends what the tool
/// call is about to do, for Lostty Mobile's session list, and denies a
/// SendMessage to an agent outside the pane's zone, or to one asleep,
/// which Lostty wakes to pass the message on. `subagent`
/// (SubagentStart) names the subagent and its transcript, and a SubagentStop
/// says `subagent_done` for it before anything else; `done` after a Bash
/// call that started a background shell says `shell`, and a prompt that is
/// Claude Code's notice of finished tasks says `shell_done` for each, for
/// the pane's strip of them. It never fails,
/// and prints only what the Mac app keeps for the pane (speak.Kind): the
/// queued texts on `busy`, the handoff's directive on `done` (a zone
/// move's note waits for the next prompt) and, after ListAgents, which
/// agents are in the pane's zone, and on `start` the zone's brief,
/// after the handoff when it follows /clear. Outside Lostty, without a
/// terminal, or with a bad argument it does nothing and exits 0, so a hook
/// can never break Claude.
pub fn run(gpa: Allocator) !u8 {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const argv = std.process.argsAlloc(alloc) catch return 0;
    var args: std.ArrayList([]const u8) = .empty;
    for (argv) |arg| args.append(alloc, arg) catch return 0;
    var state = protocol.stateFromArgs(args.items) orelse return 0;
    const pane = std.posix.getenv(protocol.surface_env) orelse return 0;
    if (orca.isForeignRun(std.posix.getenv)) return 0;
    // What the agent's commands queued from a sandbox goes first: it came
    // before this hook.
    if (outbox.take(alloc, pane)) |queued| _ = say(alloc, queued);
    const kind = protocol.kindFromArgs(args.items);
    const raw = rawInput(alloc);
    const input = agent_out.normalize(alloc, kind, raw) catch return 0;
    var detail: protocol.Detail = .{ .from = orca.agentFrom(args.items, input), .kind = kind };
    const tmux = inTmux();
    const marker = waitMarker(alloc, pane);
    // A subagent or background task finishing is said first, then whatever
    // its stop or prompt means.
    var stopped: ?[]u8 = null;
    // Codex's plan limits from its session log, said with its turn's end.
    var limits: ?[]u8 = null;
    switch (state) {
        // A prompt: give Claude what's queued for it, then say busy. A
        // zone's note comes with the zone's other agents as they are now,
        // and a conversation not yet told how to claim a feature is told.
        .busy => {
            unmark(marker);
            // agy runs this before each model call: after the turn's
            // first, it only takes the handoff's directive.
            if (kind == .agy and !agent_out.turnStart(raw)) {
                speakTexts(alloc, kind, "PreInvocation", &.{take(alloc, pane, .say)});
                return 0;
            }
            detail.model = otherModel(kind, input);
            const note = take(alloc, pane, .zone_say);
            const others = if (note != null) othersLine(alloc, pane, input) else null;
            speakTexts(alloc, kind, "UserPromptSubmit", &.{ take(alloc, pane, .say), note, others, claimOnce(alloc, pane, input) });
            if (protocol.finishedTasks(alloc, input)) |ended| for (ended) |task| {
                const shell: protocol.Shell = .{ .id = task.id, .failed = if (task.failed) true else null };
                const seq = protocol.encodeSequence(alloc, .shell_done, .{ .shell = shell }, tmux) catch continue;
                stopped = if (stopped) |first| std.mem.concat(alloc, u8, &.{ first, seq }) catch first else seq;
            };
        },
        // After a tool call: speak the handoff's directive (Claude's own
        // calls, not a subagent's), say Claude works again when the call
        // was one it waited on you for, and name a background shell it
        // started.
        .done => {
            if (speak.isSubagent(input)) return 0;
            speakTexts(alloc, kind, "PostToolUse", &.{ take(alloc, pane, .say), zoneAgents(alloc, pane, input) });
            var out: ?[]const u8 = null;
            if (marker != null and orca.unmark(marker.?)) {
                const working = orca.action(alloc, input) orelse "Working";
                out = protocol.encodeSequence(alloc, .tool, .{ .action = working, .from = detail.from }, tmux) catch null;
                record(alloc, .busy, null, detail.from.?);
            }
            var shell = protocol.backgroundShell(alloc, input) orelse return say(alloc, out);
            // A long output path leaves no room for the command.
            if (!protocol.fits(alloc, .shell, .{ .shell = shell })) shell.command = null;
            const seq = protocol.encodeSequence(alloc, .shell, .{ .shell = shell }, tmux) catch return say(alloc, out);
            return say(alloc, if (out) |first| std.mem.concat(alloc, u8, &.{ first, seq }) catch seq else seq);
        },
        // A session starting without the zone's brief gets it. After
        // /clear the fresh window also gets the handoff, and says so, or
        // says it was cleared with none (the Mac disarms the pane). Any
        // other start says `start`: a sleeping pane's resume woke it.
        .start => {
            const source = speak.sessionSource(input) orelse return 0;
            detail.model = otherModel(kind, input);
            const cleared = std.mem.eql(u8, source, "clear");
            if (zone.briefsAt(source)) {
                const handoff = if (cleared) take(alloc, pane, .start) else null;
                const brief = zoneBrief(alloc, pane, input);
                const note: ?[]const u8 = if (brief != null and kind != .claude) zone.no_messaging else null;
                speakTexts(alloc, kind, "SessionStart", &.{ handoff, brief, note, zone.in_lostty });
                if (cleared) state = if (handoff != null) .fresh else .cleared;
            }
        },
        // A subagent starting, for the pane's list (Claude's own internal
        // agents aren't listed).
        .subagent => detail.agent = protocol.subagent(alloc, input) orelse return 0,
        .idle, .resumed => {
            // An agy stop with background work still going isn't done yet.
            if (kind == .agy and !agent_out.fullyIdle(raw)) return 0;
            detail.model = otherModel(kind, input);
            if (state == .resumed) if (protocol.subagent(alloc, input)) |agent| {
                stopped = protocol.encodeSequence(alloc, .subagent_done, .{ .agent = agent }, tmux) catch null;
            };
            if (state == .idle) if (orca.notificationWait(input)) |wait| {
                // The dialog Claude already said it waits on.
                if (marker != null and orca.isMarked(marker.?)) return say(alloc, stopped);
                detail.wait = wait;
            };
            state = protocol.refine(state, input) orelse return say(alloc, stopped);
            if (state == .idle) detail.transcript = protocol.transcriptPath(input);
            if (kind == .codex) if (protocol.transcriptPath(input)) |log| if (agent_usage.fromCodexLog(alloc, log)) |json| {
                limits = protocol.encodeUserVar(alloc, agent_usage.user_var_name, json, tmux) catch null;
            };
            detail.pending = protocol.pendingWork(input);
        },
        .tool => tool: {
            if (input == .null) return 0;
            if (orca.fromSubagent(input)) {
                // Claude still waits on you while a subagent works on.
                if (marker != null and orca.isMarked(marker.?)) return 0;
            } else if (orca.asksQuestion(input)) {
                if (marker) |m| orca.mark(m, .question);
                state = .idle;
                detail.wait = .question;
                detail.action = orca.action(alloc, input);
                break :tool;
            } else unmark(marker);
            detail.action = protocol.action(alloc, input) orelse return 0;
            // Only Claude has SendMessage, and an agy tool hook that
            // prints anything but a decision fails the call.
            if (kind == .claude) holdMessage(alloc, pane, input, &detail);
        },
        .permission => {
            const wait = orca.permissionWait(input) orelse return 0;
            if (marker) |m| orca.mark(m, wait);
            state = .idle;
            detail.wait = wait;
            detail.action = orca.action(alloc, input);
        },
        .failed => {
            state = .idle;
            detail.wait = .failed;
            detail.transcript = protocol.transcriptPath(input);
        },
        .compacted => {
            if (!orca.isManualCompact(input)) return 0;
            state = .idle;
        },
        .interrupt => state = .idle,
        else => {},
    }
    if (state == .idle) {
        detail.wait = detail.wait orelse .finished;
        if (detail.wait == .finished or detail.wait == .failed) unmark(marker);
    }
    if (state == .exit) unmark(marker);

    const seq = protocol.encodeSequence(alloc, state, detail, tmux) catch return say(alloc, stopped);
    const both = std.mem.concat(alloc, u8, &.{ stopped orelse "", limits orelse "", seq }) catch seq;
    _ = say(alloc, both);
    record(alloc, state, detail.wait, detail.from.?);
    return 0;
}

fn waitMarker(alloc: Allocator, pane: []const u8) ?[]const u8 {
    const home = std.posix.getenv("HOME") orelse return null;
    return orca.markerPath(alloc, home, pane);
}

fn unmark(marker: ?[]const u8) void {
    if (marker) |m| _ = orca.unmark(m);
}

/// Keeps the pane's last state in its tmux pane option, which the tmux
/// server holds while Lostty is down; the app reads it at launch. The
/// bare wait reason goes beside it for the phone.
fn record(alloc: Allocator, state: protocol.State, wait: ?orca.Wait, from: orca.Agent) void {
    if (std.posix.getenv("TMUX") == null) return;
    const tmux_pane = std.posix.getenv("TMUX_PANE") orelse return;
    const json = orca.hookRecord(alloc, state, wait, from, std.time.timestamp()) orelse return;
    _ = std.process.Child.run(.{
        .allocator = alloc,
        .argv = &.{
            "tmux",       "set-option", "-p", "-t",      tmux_pane,        orca.tmux_option,           json, ";",
            "set-option", "-p",         "-t", tmux_pane, orca.wait_option, orca.waitWord(state, wait),
        },
    }) catch {};
}

/// Codex's or Gemini's model, which the hook names; Claude's comes with
/// its usage report.
fn otherModel(kind: protocol.Kind, input: std.json.Value) ?[]const u8 {
    return if (kind == .claude) null else protocol.model(input);
}

/// Writes `seq` to the pane's terminal; always 0, as a hook never fails.
fn say(alloc: Allocator, seq: ?[]const u8) u8 {
    const bytes = seq orelse return 0;
    const tty = openTerminal(alloc) orelse return 0;
    defer tty.close();
    writeWhole(tty, bytes) catch {};
    return 0;
}

/// Sends `seq`, a command's message for Lostty, to the pane's terminal. A
/// command in a sandbox (Gemini runs its commands in one) can't reach it,
/// so it queues `seq` in the pane's outbox, and the agent's next hook,
/// outside the sandbox, sends it. False when neither works.
pub fn send(alloc: Allocator, seq: []const u8) bool {
    if (!outbox.sandboxed()) if (openTerminal(alloc)) |tty| {
        defer tty.close();
        if (writeWhole(tty, seq)) |_| return true else |_| {}
    };
    const pane = std.posix.getenv(protocol.surface_env) orelse return false;
    return outbox.put(alloc, pane, seq);
}

/// Whether this command's message waits for the agent's next hook instead
/// of reaching Lostty now (see `send`).
pub fn queues() bool {
    return outbox.sandboxed();
}

/// Writes `bytes` to a pane's terminal in one piece. Hooks run side by
/// side (five subagents starting, their tool calls), and a write the
/// terminal can't take at once goes in chunks that another write would
/// split, losing both messages; holding the terminal's lock keeps each
/// whole. The lock goes with the file's close.
pub fn writeWhole(tty: std.fs.File, bytes: []const u8) !void {
    std.posix.flock(tty.handle, std.posix.LOCK.EX) catch {};
    try tty.writeAll(bytes);
}

/// Prints `texts` as the agent's added context for `event`, or nothing
/// when there are none.
fn speakTexts(alloc: Allocator, kind: protocol.Kind, event: []const u8, texts: []const ?[]const u8) void {
    const text = (speak.join(alloc, texts) catch return) orelse return;
    const out = agent_out.context(alloc, kind, event, text) catch return;
    std.fs.File.stdout().writeAll(out) catch {};
}

/// The pane's file of `kind`, or null when the pane id isn't one Lostty
/// sets.
fn paneFile(alloc: Allocator, pane: []const u8, kind: speak.Kind) ?[]const u8 {
    if (!speak.isPaneId(pane)) return null;
    const home = std.posix.getenv("HOME") orelse return null;
    return speak.queuedPath(alloc, home, pane, kind) catch null;
}

fn take(alloc: Allocator, pane: []const u8, kind: speak.Kind) ?[]const u8 {
    return speak.take(alloc, paneFile(alloc, pane, kind) orelse return null);
}

/// The brief of the pane's zone, left in place for the next session, and
/// the zone's other agents. A move's note still queued is dropped: the
/// brief is the zone as it is now.
fn zoneBrief(alloc: Allocator, pane: []const u8, input: std.json.Value) ?[]const u8 {
    if (paneFile(alloc, pane, .zone_say)) |path| std.fs.deleteFileAbsolute(path) catch {};
    const file = zoneFile(alloc, pane) orelse return null;
    const start = file.start orelse return null;
    // The brief holds how to claim a feature.
    if (file.claim != null) if (zone.sessionId(input)) |session| markTold(alloc, pane, session);
    const line = othersLine(alloc, pane, input) orelse return start;
    return std.fmt.allocPrint(alloc, "{s}\n{s}", .{ start, line }) catch start;
}

/// How to claim a feature, once a conversation: with its first prompt
/// when its start didn't say it, as a conversation that began before the
/// zone told it. Null when the zone has no claim or this one was told.
fn claimOnce(alloc: Allocator, pane: []const u8, input: std.json.Value) ?[]const u8 {
    const file = zoneFile(alloc, pane) orelse return null;
    const claim = file.claim orelse return null;
    const session = zone.sessionId(input) orelse return null;
    const path = paneFile(alloc, pane, .zone_told) orelse return null;
    if (std.fs.cwd().readFileAlloc(alloc, path, 256)) |told| {
        if (std.mem.eql(u8, told, session)) return null;
    } else |_| {}
    markTold(alloc, pane, session);
    return claim;
}

fn markTold(alloc: Allocator, pane: []const u8, session: []const u8) void {
    const path = paneFile(alloc, pane, .zone_told) orelse return;
    const file = std.fs.createFileAbsolute(path, .{}) catch return;
    defer file.close();
    file.writeAll(session) catch {};
}

/// After ListAgents, which lists every session on the Mac: which of them
/// are in the pane's zone. Null for other tools or outside a zone.
fn zoneAgents(alloc: Allocator, pane: []const u8, input: std.json.Value) ?[]const u8 {
    if (!zone.isListAgents(input)) return null;
    const file = zoneFile(alloc, pane) orelse return null;
    const title = file.zone orelse return null;
    const members = file.members orelse return null;
    const list = zone.others(alloc, members, file.features, agents(alloc), zone.sessionId(input), std.posix.getenv("TMUX_PANE")) catch return null;
    return zone.listAgentsNote(alloc, title, list) catch null;
}

/// The line naming the pane's zone's other agents and their features;
/// null with none.
fn othersLine(alloc: Allocator, pane: []const u8, input: std.json.Value) ?[]const u8 {
    const file = zoneFile(alloc, pane) orelse return null;
    const members = file.members orelse return null;
    const list = zone.others(alloc, members, file.features, agents(alloc), zone.sessionId(input), std.posix.getenv("TMUX_PANE")) catch return null;
    return zone.othersLine(alloc, list) catch null;
}

/// Denies a SendMessage that can't go as it is. One to an agent outside
/// the pane's zone names the target in `detail.denied`, for the app's
/// notice; the owner's Allow Once for that target lets one through. One
/// to a sleeping agent names it in `detail.wake`, with the message when it
/// fits, for the app to wake it and pass the message on. One that goes
/// names its target in `detail.sent`, for the canvas's trail.
fn holdMessage(alloc: Allocator, pane: []const u8, input: std.json.Value, detail: *protocol.Detail) void {
    const to = zone.sendTarget(input) orelse return;
    const running = agents(alloc);
    const sleepers = sleeping(alloc);
    if (zoneFile(alloc, pane)) |file| if (file.members) |members| {
        const all = sleep.withSleepers(alloc, running, sleepers) catch running;
        if (zone.decide(to, members, all, worktrees(alloc)) == .deny and !allowedOnce(alloc, pane, to)) {
            const held = holdForAllow(alloc, pane, .{
                .to = to,
                .from = sleep.sender(running, zone.sessionId(input)),
                .message = sleep.message(input) orelse "",
            });
            deny(alloc, zone.denyReason(alloc, to, file.zone, held) catch return);
            if (to.len <= protocol.denied_max) detail.denied = to;
            return;
        }
    };
    const asleep = sleep.find(to, sleepers, running) orelse {
        if (to.len <= protocol.denied_max) detail.sent = to;
        return;
    };
    detail.wake = .{
        .pane = asleep.pane,
        .from = sleep.sender(running, zone.sessionId(input)),
        .message = sleep.message(input),
    };
    if (!protocol.fits(alloc, .tool, detail.*)) detail.wake.?.message = null;
    if (!protocol.fits(alloc, .tool, detail.*)) {
        detail.wake = null;
        return;
    }
    deny(alloc, sleep.reason(alloc, to, detail.wake.?.message != null) catch return);
}

/// Keeps a message kept inside for the app's Allow Once to deliver;
/// false when there's no text or it couldn't be written.
fn holdForAllow(alloc: Allocator, pane: []const u8, held: zone.Held) bool {
    if (held.message.len == 0 or held.message.len > speak.text_max) return false;
    const path = paneFile(alloc, pane, .zone_held) orelse return false;
    const json = std.json.Stringify.valueAlloc(alloc, held, .{ .emit_null_optional_fields = false }) catch return false;
    const out = std.fs.createFileAbsolute(path, .{}) catch return false;
    defer out.close();
    out.writeAll(json) catch return false;
    return true;
}

/// Prints Claude Code's deny of the tool call, with `reason`.
fn deny(alloc: Allocator, reason: []const u8) void {
    const out = wire.claudeJson(alloc, "deny", reason) catch return;
    std.fs.File.stdout().writeAll(out) catch {};
}

/// The agents Lostty put to sleep; none outside Lostty or with no list.
fn sleeping(alloc: Allocator) []const sleep.Sleeper {
    const home = std.posix.getenv("HOME") orelse return &.{};
    const path = std.fs.path.join(alloc, &.{ home, sleep.path }) catch return &.{};
    const json = std.fs.cwd().readFileAlloc(alloc, path, speak.text_max) catch return &.{};
    return sleep.parse(alloc, json);
}

/// Takes the pane's Allow Once when it names `to`.
fn allowedOnce(alloc: Allocator, pane: []const u8, to: []const u8) bool {
    const path = paneFile(alloc, pane, .zone_allow) orelse return false;
    const text = std.fs.cwd().readFileAlloc(alloc, path, speak.text_max) catch return false;
    if (!zone.allows(text, to)) return false;
    const taken = speak.take(alloc, path) orelse return false;
    return zone.allows(taken, to);
}

pub fn zoneFile(alloc: Allocator, pane: []const u8) ?zone.File {
    const path = paneFile(alloc, pane, .zone) orelse return null;
    const json = std.fs.cwd().readFileAlloc(alloc, path, speak.text_max) catch return null;
    return zone.parse(alloc, json);
}

/// The worktrees of the repo Claude runs in; none outside a repo.
fn worktrees(alloc: Allocator) []const peers.Worktree {
    const cwd = std.process.getCwdAlloc(alloc) catch return &.{};
    const listed = peers.git(alloc, cwd, &.{ "worktree", "list", "--porcelain" }) orelse return &.{};
    return peers.parseWorktrees(alloc, listed) catch &.{};
}

/// Claude Code's running sessions, from its session files.
fn agents(alloc: Allocator) []const zone.Agent {
    const dir_path = sessionsDir(alloc) orelse return &.{};
    var dir = std.fs.openDirAbsolute(dir_path, .{ .iterate = true }) catch return &.{};
    defer dir.close();
    var list: std.ArrayList(zone.Agent) = .empty;
    var it = dir.iterate();
    while (it.next() catch null) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".json")) continue;
        const json = dir.readFileAlloc(alloc, entry.name, 1 << 16) catch continue;
        const agent = zone.parseAgent(alloc, json) orelse continue;
        list.append(alloc, agent) catch break;
    }
    return list.items;
}

fn sessionsDir(alloc: Allocator) ?[]const u8 {
    if (std.posix.getenv("CLAUDE_CONFIG_DIR")) |config| if (config.len > 0)
        return std.fs.path.join(alloc, &.{ config, "sessions" }) catch null;
    const home = std.posix.getenv("HOME") orelse return null;
    return std.fs.path.join(alloc, &.{ home, ".claude", "sessions" }) catch null;
}

/// The hook input Claude Code writes to stdin, read and parsed once. With
/// stdin a terminal (someone ran the command by hand), unreadable or not
/// JSON it is `.null`: a payload with nothing in it.
fn rawInput(alloc: Allocator) std.json.Value {
    const stdin = std.fs.File.stdin();
    if (std.posix.isatty(stdin.handle)) return .null;
    var buf: [4096]u8 = undefined;
    var reader = stdin.reader(&buf);
    const text = reader.interface.allocRemaining(alloc, .limited(4 << 20)) catch return .null;
    return protocol.parseInput(alloc, text);
}

/// The pane's terminal: the outermost one this process's ancestors share
/// (see `protocol.findTty`), else `/dev/tty`. `/dev/tty` comes last because
/// Gemini gives each command a terminal of its own, and what's written
/// there never reaches Lostty.
pub fn openTerminal(alloc: Allocator) ?std.fs.File {
    const Lookup = if (builtin.os.tag.isDarwin()) Kernel else Ps;
    if (protocol.findTty(Lookup{ .alloc = alloc }, std.c.getppid(), 8)) |name| {
        const path = std.fmt.allocPrint(alloc, "/dev/{s}", .{name}) catch return null;
        if (std.fs.openFileAbsolute(path, .{ .mode = .write_only })) |f| return f else |_| {}
    }
    return std.fs.openFileAbsolute("/dev/tty", .{ .mode = .write_only }) catch null;
}

/// Whether the pane runs in tmux, so what's written needs tmux's
/// passthrough. Gemini drops TMUX from its commands; Lostty's tmux panes
/// also carry LOSTTY_TMUX.
pub fn inTmux() bool {
    return std.posix.getenv("TMUX") != null or std.posix.getenv("LOSTTY_TMUX") != null;
}

/// What `ps -o ppid=,tty=` prints for a pid, read from the kernel the way
/// `ps` reads it, without starting `ps`: a hook runs on every tool call.
/// libproc's `proc_pidinfo` is no substitute: it refuses root's processes.
const Kernel = struct {
    alloc: Allocator,

    /// `struct kinfo_proc` (sys/sysctl.h) on 64-bit macOS: its size, and
    /// where `kp_eproc.e_ppid` and `kp_eproc.e_tdev` sit in it.
    const size = 648;
    const ppid_at = 560;
    const tdev_at = 572;
    /// `e_tdev` of a process with no terminal (NODEV).
    const no_device: i32 = -1;

    extern "c" fn devname_r(dev: i32, mode: std.c.mode_t, buf: [*]u8, len: c_int) ?[*:0]const u8;

    pub fn lookup(self: Kernel, pid: i32) ?protocol.ProcInfo {
        var info: [size]u8 align(8) = undefined;
        var len: usize = size;
        // CTL_KERN, KERN_PROC, KERN_PROC_PID. A pid that isn't running
        // succeeds with nothing written.
        const mib = [_]c_int{ 1, 14, 1, pid };
        if (std.c.sysctl(&mib, mib.len, &info, &len, null, 0) != 0 or len != size) return null;
        const ppid = std.mem.readInt(i32, info[ppid_at..][0..4], builtin.cpu.arch.endian());
        const tdev = std.mem.readInt(i32, info[tdev_at..][0..4], builtin.cpu.arch.endian());
        var buf: [64]u8 = undefined;
        const name = if (tdev == no_device) null else devname_r(tdev, std.c.S.IFCHR, &buf, buf.len);
        const tty = if (name) |n| self.alloc.dupe(u8, std.mem.span(n)) catch return null else null;
        return .{ .ppid = ppid, .tty = if (tty) |t| if (protocol.isTtyName(t)) t else null else null };
    }
};

/// The same from `ps` itself, where the kernel isn't macOS's.
const Ps = struct {
    alloc: Allocator,

    pub fn lookup(self: Ps, pid: i32) ?protocol.ProcInfo {
        var buf: [16]u8 = undefined;
        const pid_str = std.fmt.bufPrint(&buf, "{d}", .{pid}) catch return null;
        const result = std.process.Child.run(.{
            .allocator = self.alloc,
            .argv = &.{ "/bin/ps", "-o", "ppid=,tty=", "-p", pid_str },
        }) catch return null;
        return protocol.parsePs(result.stdout);
    }
};

test "claude state: the kernel names the parent and terminal ps names" {
    if (comptime !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kernel: Kernel = .{ .alloc = a };
    const ps: Ps = .{ .alloc = a };

    // This process and each ancestor up to launchd, which root owns.
    var pid: i32 = std.c.getpid();
    var seen: usize = 0;
    while (pid >= 1) : (seen += 1) {
        const want = ps.lookup(pid).?;
        const got = kernel.lookup(pid).?;
        try std.testing.expectEqual(want.ppid, got.ppid);
        try std.testing.expectEqualDeep(want.tty, got.tty);
        pid = got.ppid;
    }
    try std.testing.expect(seen >= 2);

    // The walk a hook makes picks the same terminal either way.
    try std.testing.expectEqualDeep(
        protocol.findTty(ps, std.c.getpid(), 64),
        protocol.findTty(kernel, std.c.getpid(), 64),
    );
    try std.testing.expect(kernel.lookup(std.math.maxInt(i32)) == null);
}

test {
    _ = @import("claude/agent_out.zig");
    _ = @import("claude/outbox.zig");
    _ = @import("claude/agent_usage.zig");
    _ = @import("claude/protocol.zig");
    _ = @import("editions/orca/state.zig");
    _ = @import("claude/sleep.zig");
    _ = @import("claude/speak.zig");
    _ = @import("claude/zone.zig");
}
