const std = @import("std");
const Allocator = std.mem.Allocator;
const session = @import("../../tmux/session.zig");
const launch = @import("../../tmux_launch.zig");

pub const usage =
    \\usage: lostty +open-terminal <folder> [--branch <name>] [--agent claude|codex|agy|none]
    \\         [--model <model>] [--permission ask|edits|auto|full] [--prompt-file <file>] [--title <text>]
    \\
;

/// How long Lostty gets to answer: a new branch fetches (up to 30 s), then
/// the terminal's session must start (up to 10 s).
const answer_wait_ns = 90 * std.time.ns_per_s;

/// A new terminal, as asked for on the command line.
pub const Args = struct {
    folder: []const u8,
    branch: ?[]const u8 = null,
    /// null: a plain shell.
    agent: ?[]const u8 = "claude",
    model: ?[]const u8 = null,
    permission: ?[]const u8 = null,
    prompt_file: ?[]const u8 = null,
    /// The card's title, as if the owner renamed it.
    title: ?[]const u8 = null,
};

/// The app's `NewTerminalRequest` (macos/LosttyRemote NewTerminal.swift),
/// field for field.
pub const Request = struct {
    id: []const u8,
    folder: []const u8,
    branch: ?[]const u8 = null,
    agent: ?[]const u8 = null,
    model: ?[]const u8 = null,
    permission: ?[]const u8 = null,
    promptFile: ?[]const u8 = null,
    title: ?[]const u8 = null,
    from: ?[]const u8 = null,
};

const flags = [_][]const u8{ "--branch", "--agent", "--model", "--permission", "--prompt-file", "--title" };

/// The arguments after `+open-terminal`, or null when they don't make one
/// terminal: one folder, each flag at most once with a value
/// (`--flag value` or `--flag=value`), a known agent and permission, and
/// no prompt without an agent.
pub fn parse(args: []const []const u8) ?Args {
    var folder: ?[]const u8 = null;
    var values: [flags.len]?[]const u8 = @splat(null);
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (!std.mem.startsWith(u8, arg, "--")) {
            if (folder != null) return null;
            folder = arg;
            continue;
        }
        const eq = std.mem.indexOfScalar(u8, arg, '=');
        const name = arg[0 .. eq orelse arg.len];
        const index = for (flags, 0..) |flag, n| {
            if (std.mem.eql(u8, flag, name)) break n;
        } else return null;
        if (values[index] != null) return null;
        const value = if (eq) |at| arg[at + 1 ..] else value: {
            i += 1;
            if (i == args.len) return null;
            break :value args[i];
        };
        if (value.len == 0) return null;
        values[index] = value;
    }
    var result: Args = .{ .folder = folder orelse return null };
    result.branch = values[0];
    if (values[1]) |agent| {
        if (std.mem.eql(u8, agent, "none")) {
            result.agent = null;
        } else if (std.mem.eql(u8, agent, "claude") or std.mem.eql(u8, agent, "codex") or std.mem.eql(u8, agent, "agy")) {
            result.agent = agent;
        } else if (std.mem.eql(u8, agent, "gemini")) {
            // Gemini runs as the Antigravity CLI, `agy`.
            result.agent = "agy";
        } else return null;
    }
    result.model = values[2];
    if (values[3]) |level| {
        for ([_][]const u8{ "ask", "edits", "auto", "full" }) |known| {
            if (std.mem.eql(u8, known, level)) break;
        } else return null;
        result.permission = level;
    }
    result.prompt_file = values[4];
    result.title = values[5];
    if (result.agent == null and (result.prompt_file != null or result.model != null or result.permission != null)) return null;
    return result;
}

/// The request as the app reads it: JSON, with what's absent left out.
pub fn encode(alloc: Allocator, request: Request) ![]u8 {
    return std.json.Stringify.valueAlloc(alloc, request, .{ .emit_null_optional_fields = false });
}

/// What the app answered in `@lostty_made_<id>`.
pub const Answer = union(enum) {
    /// The new terminal's session ("$12").
    made: []const u8,
    refused: []const u8,

    pub fn parse(value: []const u8) ?Answer {
        const text = std.mem.trim(u8, value, " \r\n");
        if (text.len == 0) return null;
        if (text[0] == '!') return .{ .refused = text[1..] };
        if (text[0] == '$') return .{ .made = text };
        return null;
    }
};

pub fn newId() [12]u8 {
    var bytes: [6]u8 = undefined;
    std.crypto.random.bytes(&bytes);
    return std.fmt.bytesToHex(bytes, .lower);
}

/// Runs `+open-terminal` with `argv`: 0 opened, 1 Lostty refused or didn't
/// answer, 2 a bad call.
pub fn run(alloc: Allocator, argv: []const []const u8, out: *std.Io.Writer, err: *std.Io.Writer) !u8 {
    const args = parse(argsAfter(argv)) orelse {
        try err.writeAll(usage);
        return 2;
    };
    const folder = std.fs.cwd().realpathAlloc(alloc, args.folder) catch {
        try err.print("open-terminal: no folder at {s}\n", .{args.folder});
        return 2;
    };
    const id = newId();
    const prompt = if (args.prompt_file) |file| keepPrompt(alloc, file, &id) catch {
        try err.print("open-terminal: can't read the prompt file {s}\n", .{file});
        return 2;
    } else null;
    const tmux = session.findTmux(alloc, std.posix.getenv("PATH"), launch.isExecutable) orelse {
        try err.writeAll("open-terminal: no tmux, so no Lostty to ask\n");
        return 1;
    };
    const json = try encode(alloc, .{
        .id = &id,
        .folder = folder,
        .branch = args.branch,
        .agent = args.agent,
        .model = args.model,
        .permission = args.permission,
        .promptFile = prompt,
        .title = args.title,
        .from = std.posix.getenv("LOSTTY_SURFACE"),
    });
    const request_option = try std.fmt.allocPrint(alloc, "@lostty_new_{s}", .{id});
    const answer_option = try std.fmt.allocPrint(alloc, "@lostty_made_{s}", .{id});
    const base = [_][]const u8{ tmux, "-u", "-L", session.socket, "-f", "/dev/null" };
    if (launch.runTmux(alloc, &(base ++ [_][]const u8{ "set-option", "-g", request_option, json, ";", "wait-for", "-S", "lostty-changed" })) == null) {
        try err.writeAll("open-terminal: Lostty isn't running (its tmux server didn't answer)\n");
        return 1;
    }
    const answer = waitForAnswer(alloc, &base, answer_option);
    _ = launch.runTmux(alloc, &(base ++ [_][]const u8{ "set-option", "-gu", request_option, ";", "set-option", "-gu", answer_option }));
    switch (answer orelse {
        try err.writeAll("open-terminal: Lostty didn't answer in 90 s (is it running? a Debug build too?)\n");
        return 1;
    }) {
        .refused => |why| {
            try err.print("open-terminal: Lostty refused: {s}\n", .{why});
            return 1;
        },
        .made => |id_of_session| {
            const shown = launch.runTmux(alloc, &(base ++ [_][]const u8{ "display-message", "-p", "-t", id_of_session, "#{session_name}\t#{@lostty_surface}" })) orelse "";
            var parts = std.mem.splitScalar(u8, std.mem.trim(u8, shown, " \r\n"), '\t');
            const name = parts.next() orelse "";
            const pane = parts.next() orelse "";
            try out.print("opened {s} {s} pane {s}\n", .{ id_of_session, name, pane });
            try out.print("Next: it works on its own. Read its screen with `tmux -L lostty capture-pane -p -t '{s}'`.\n", .{id_of_session});
            return 0;
        },
    }
}

fn waitForAnswer(alloc: Allocator, base: []const []const u8, option: []const u8) ?Answer {
    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(alloc, base) catch return null;
    argv.appendSlice(alloc, &.{ "show-options", "-gqv", option }) catch return null;
    var waited: u64 = 0;
    while (waited < answer_wait_ns) : (waited += 250 * std.time.ns_per_ms) {
        if (launch.runTmux(alloc, argv.items)) |value| {
            if (Answer.parse(value)) |answer| return answer;
        }
        std.Thread.sleep(250 * std.time.ns_per_ms);
    }
    return null;
}

/// A copy of the prompt for the agent to read at its start, where the
/// caller's own file can't be cleaned up first:
/// `~/Library/Application Support/Lostty/editions/orca/prompts/<id>.txt`.
fn keepPrompt(alloc: Allocator, file: []const u8, id: []const u8) ![]const u8 {
    const home = std.posix.getenv("HOME") orelse return error.NoHome;
    const dir = try std.fs.path.join(alloc, &.{ home, "Library/Application Support/Lostty/editions/orca/prompts" });
    try std.fs.cwd().makePath(dir);
    const path = try std.fmt.allocPrint(alloc, "{s}/{s}.txt", .{ dir, id });
    try std.fs.cwd().copyFile(file, std.fs.cwd(), path, .{});
    return path;
}

fn argsAfter(argv: []const []const u8) []const []const u8 {
    for (argv, 0..) |arg, i| if (std.mem.eql(u8, arg, "+open-terminal")) return argv[i + 1 ..];
    return &.{};
}

const testing = std.testing;

test "open-terminal: arguments" {
    const all = parse(&.{ "/repo", "--branch", "race-1", "--agent=codex", "--model", "gpt-6", "--permission", "full", "--prompt-file", "p.txt" }).?;
    try testing.expectEqualStrings("/repo", all.folder);
    try testing.expectEqualStrings("race-1", all.branch.?);
    try testing.expectEqualStrings("codex", all.agent.?);
    try testing.expectEqualStrings("gpt-6", all.model.?);
    try testing.expectEqualStrings("full", all.permission.?);
    try testing.expectEqualStrings("p.txt", all.prompt_file.?);

    const plain = parse(&.{"."}).?;
    try testing.expectEqualStrings("claude", plain.agent.?);
    try testing.expect(plain.branch == null and plain.permission == null);
    try testing.expect(parse(&.{ ".", "--agent", "none" }).?.agent == null);

    try testing.expect(parse(&.{}) == null);
    try testing.expect(parse(&.{ "a", "b" }) == null);
    try testing.expectEqualStrings("agy", parse(&.{ ".", "--agent", "agy" }).?.agent.?);
    try testing.expectEqualStrings("Review: photo upload", parse(&.{ ".", "--title", "Review: photo upload" }).?.title.?);
    try testing.expectEqualStrings("agy", parse(&.{ ".", "--agent", "gemini" }).?.agent.?);
    try testing.expect(parse(&.{ ".", "--agent", "cursor" }) == null);
    try testing.expect(parse(&.{ ".", "--permission", "yolo" }) == null);
    try testing.expect(parse(&.{ ".", "--branch" }) == null);
    try testing.expect(parse(&.{ ".", "--branch=" }) == null);
    try testing.expect(parse(&.{ ".", "--branch", "a", "--branch", "b" }) == null);
    try testing.expect(parse(&.{ ".", "--colour", "red" }) == null);
    try testing.expect(parse(&.{ ".", "--agent", "none", "--prompt-file", "p" }) == null);
}

test "open-terminal: the request is JSON the app reads, quotes and all" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const json = try encode(alloc, .{ .id = "0123456789ab", .folder = "/Users/me/my \"app\"\\x", .agent = "claude", .promptFile = "/p.txt" });
    try testing.expectEqualStrings(
        \\{"id":"0123456789ab","folder":"/Users/me/my \"app\"\\x","agent":"claude","promptFile":"/p.txt"}
    , json);
    const back = try std.json.parseFromSliceLeaky(Request, alloc, json, .{});
    try testing.expectEqualStrings("/Users/me/my \"app\"\\x", back.folder);
}

test "open-terminal: the app's answer" {
    try testing.expectEqualStrings("$12", Answer.parse("$12\n").?.made);
    try testing.expectEqualStrings("There's already a worktree for x.", Answer.parse("!There's already a worktree for x.").?.refused);
    try testing.expect(Answer.parse("") == null);
    try testing.expect(Answer.parse("\n") == null);
    const id = newId();
    for (id) |c| try testing.expect(std.ascii.isDigit(c) or (c >= 'a' and c <= 'f'));
}
