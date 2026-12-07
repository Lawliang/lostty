//! The Orca edition's side of `lostty +ticket`: each verb's reply with the
//! agent's next step, and `show <key>`, which prints one ticket from the
//! pane's ticket file the app writes in the edition's data.

const std = @import("std");
const Allocator = std.mem.Allocator;
const speak = @import("../../claude/speak.zig");

/// Under $HOME: where the app writes each pane's project tickets.
pub const panes_dir = "Library/Application Support/Lostty/editions/orca/panes";

/// What `+ticket <verb>` prints once its report is on its way.
pub fn reply(verb: []const u8) []const u8 {
    const replies = [_]struct { verb: []const u8, text: []const u8 }{
        .{ .verb = "review", .text = "sent. The owner reviews it; Lostty types your next ticket here. " ++ refused ++ " End your turn." },
        .{ .verb = "blocked", .text = "sent. The owner and the manager see why; Lostty types the answer or your next ticket here. " ++ refused ++ " End your turn." },
        .{ .verb = "add", .text = "sent. Lostty types it into the feature's agent when it's free. " ++ refused ++ " Check with lostty +ticket list." },
        .{ .verb = "assign", .text = "sent. " ++ refused ++ " Check with lostty +ticket list." },
        .{ .verb = "working", .text = "sent. The zone's other agents now see what you work on." },
        .{ .verb = "job", .text = "sent. Your terminal's row shows it." },
    };
    for (replies) |r| if (std.mem.eql(u8, r.verb, verb)) return r.text;
    return "sent";
}

const refused = "If Lostty can't take it, it types why here.";

/// `+ticket` arguments with `--after <key>` taken out, and that key.
pub const Split = struct { args: []const []const u8, after: ?[]const u8 = null };

/// Takes `--after <key>` out of an add's arguments, wherever it sits: the
/// smallest piece of Orca's task graph, a ticket that stays queued until
/// ticket `key` is done. Null when `--after` comes twice, has no key, or
/// is on another verb.
pub fn splitAfter(alloc: Allocator, args: []const []const u8) Allocator.Error!?Split {
    var rest: std.ArrayList([]const u8) = .empty;
    var after: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (!std.mem.eql(u8, args[i], "--after")) {
            try rest.append(alloc, args[i]);
            continue;
        }
        if (after != null or i + 1 >= args.len) return null;
        const key = std.mem.trim(u8, args[i + 1], " \t\r\n");
        if (key.len == 0) return null;
        after = key;
        i += 1;
    }
    if (after != null and (rest.items.len == 0 or !std.mem.eql(u8, rest.items[0], "add"))) return null;
    return .{ .args = try rest.toOwnedSlice(alloc), .after = after };
}

/// The report's arguments with `"--after", key` last, as the app reads
/// them (OrcaAfter.split); `args` when there's no key.
pub fn withAfter(alloc: Allocator, args: []const []const u8, after: ?[]const u8) Allocator.Error![]const []const u8 {
    const key = after orelse return args;
    const out = try alloc.alloc([]const u8, args.len + 2);
    @memcpy(out[0..args.len], args);
    out[args.len] = "--after";
    out[args.len + 1] = key;
    return out;
}

pub const Ticket = struct {
    key: []const u8,
    feature: []const u8,
    state: []const u8,
    summary: []const u8,
    details: []const u8 = "",
    note: ?[]const u8 = null,
};

const File = struct { tickets: []const Ticket = &.{} };

pub fn ticketsPath(alloc: Allocator, home: []const u8, pane: []const u8) ?[]u8 {
    if (!speak.isPaneId(pane)) return null;
    return std.fmt.allocPrint(alloc, "{s}/{s}/{s}.tickets.json", .{ home, panes_dir, pane }) catch null;
}

/// The tickets in a ticket file; null when it doesn't parse.
pub fn parse(alloc: Allocator, json: []const u8) ?[]const Ticket {
    const file = std.json.parseFromSliceLeaky(File, alloc, json, .{ .ignore_unknown_fields = true }) catch return null;
    return file.tickets;
}

/// Ticket `key`, case aside, as `+ticket show` prints it:
///
///     TB-8 · Login · blocked
///     Continue with Google
///
///     At /auth/google
///
///     Last note: Needs GOOGLE_CLIENT_ID
pub fn show(alloc: Allocator, tickets: []const Ticket, key: []const u8) Allocator.Error!?[]u8 {
    const wanted = std.mem.trim(u8, key, " \t");
    for (tickets) |t| {
        if (!std.ascii.eqlIgnoreCase(t.key, wanted)) continue;
        var out: std.ArrayList(u8) = .empty;
        try out.print(alloc, "{s} · {s} · {s}\n{s}\n", .{ t.key, t.feature, t.state, t.summary });
        const details = std.mem.trim(u8, t.details, " \t\r\n");
        if (details.len > 0) try out.print(alloc, "\n{s}\n", .{details});
        const note = std.mem.trim(u8, t.note orelse "", " \t\r\n");
        if (note.len > 0) try out.print(alloc, "\nLast note: {s}\n", .{note});
        return try out.toOwnedSlice(alloc);
    }
    return null;
}

/// Runs `+ticket show <key>` in pane `pane`: 0 with the ticket printed, 1
/// with why not on `err`.
pub fn runShow(alloc: Allocator, pane: []const u8, key: []const u8, out: *std.Io.Writer, err: *std.Io.Writer) !u8 {
    const home = std.posix.getenv("HOME") orelse "";
    const path = ticketsPath(alloc, home, pane);
    const json = if (path) |p| std.fs.cwd().readFileAlloc(alloc, p, 4 << 20) catch null else null;
    const tickets = (if (json) |j| parse(alloc, j) else null) orelse {
        try err.writeAll("ticket: this terminal isn't in a project zone\n");
        return 1;
    };
    const text = try show(alloc, tickets, key) orelse {
        try err.print("ticket: there's no ticket {s} in this project. Run lostty +ticket list.\n", .{key});
        return 1;
    };
    try out.writeAll(text);
    return 0;
}

test "orca ticket: show prints the state, details and last note of one ticket" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const tickets = parse(alloc,
        \\{"tickets":[{"key":"TB-7","feature":"Login","state":"queued","summary":"Dark mode","details":""},
        \\{"key":"TB-8","feature":"Login","state":"blocked","summary":"Continue with Google",
        \\"details":"At /auth/google","note":"Needs GOOGLE_CLIENT_ID","extra":1}]}
    ) orelse return error.TestUnexpectedResult;
    try t.expectEqualStrings(
        \\TB-8 · Login · blocked
        \\Continue with Google
        \\
        \\At /auth/google
        \\
        \\Last note: Needs GOOGLE_CLIENT_ID
        \\
    , (try show(alloc, tickets, "tb-8")).?);
    try t.expectEqualStrings("TB-7 · Login · queued\nDark mode\n", (try show(alloc, tickets, "TB-7")).?);
    try t.expect(try show(alloc, tickets, "TB-9") == null);
    try t.expect(parse(alloc, "not json") == null);
}

test "orca ticket: the ticket file is the pane's, and only for a pane id" {
    const t = std.testing;
    const path = ticketsPath(t.allocator, "/Users/me", "0F8C2A5E-1B2C-4D3E-8F90-A1B2C3D4E5F6").?;
    defer t.allocator.free(path);
    try t.expectEqualStrings(
        "/Users/me/Library/Application Support/Lostty/editions/orca/panes/0F8C2A5E-1B2C-4D3E-8F90-A1B2C3D4E5F6.tickets.json",
        path,
    );
    try t.expect(ticketsPath(t.allocator, "/Users/me", "../../etc/passwd") == null);
}

test "orca ticket: each report's reply says what to do next" {
    const t = std.testing;
    try t.expect(std.mem.indexOf(u8, reply("review"), "End your turn") != null);
    try t.expect(std.mem.indexOf(u8, reply("blocked"), "End your turn") != null);
    try t.expect(std.mem.startsWith(u8, reply("add"), "sent."));
    try t.expectEqualStrings("sent", reply("list"));
}

test "orca ticket: --after comes out of an add, wherever it sits" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const last = (try splitAfter(alloc, &.{ "add", "Login", "Logout button", "--after", "TB-6" })).?;
    try t.expectEqual(@as(usize, 3), last.args.len);
    try t.expectEqualStrings("TB-6", last.after.?);
    const middle = (try splitAfter(alloc, &.{ "add", "--after", "tb-6", "Login", "Logout", "Details" })).?;
    try t.expectEqualStrings("Details", middle.args[3]);
    try t.expectEqualStrings("tb-6", middle.after.?);
    const plain = (try splitAfter(alloc, &.{ "review", "TB-7", "Done" })).?;
    try t.expect(plain.after == null and plain.args.len == 3);
    try t.expect(try splitAfter(alloc, &.{ "add", "Login", "Logout", "--after" }) == null);
    try t.expect(try splitAfter(alloc, &.{ "add", "Login", "Logout", "--after", " " }) == null);
    try t.expect(try splitAfter(alloc, &.{ "add", "Login", "Logout", "--after", "TB-1", "--after", "TB-2" }) == null);
    try t.expect(try splitAfter(alloc, &.{ "review", "TB-7", "Done", "--after", "TB-6" }) == null);
}

test "orca ticket: an add with --after reaches the app with the key last" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const split = (try splitAfter(alloc, &.{ "add", "Login", "Logout", "--after", "TB-6" })).?;
    const args = try withAfter(alloc, split.args, split.after);
    const out = try std.json.Stringify.valueAlloc(alloc, args, .{});
    try t.expectEqualStrings(
        \\["add","Login","Logout","--after","TB-6"]
    , out);
    const plain = try withAfter(alloc, split.args, null);
    try t.expectEqual(@as(usize, 3), plain.len);
}
