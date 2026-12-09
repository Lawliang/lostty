const std = @import("std");
const Allocator = std.mem.Allocator;
const Action = @import("../../ghostty.zig").Action;
const protocol = @import("../../claude/protocol.zig");
const claude_state = @import("../../claude_state.zig");
const ticket = @import("../../ticket.zig");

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

const usage = "usage: lostty +job \"<word>\"\n";

/// The `job` command names what a terminal's agent does, `lostty +job
/// Build`, for its row in a card it shares with its royal (the Orca
/// edition's stacked cards). It only labels the row: it makes no ticket
/// and changes nothing the agent may do. The word reaches the app through
/// the LOSTTY_TICKET user var as `["job", "<word>"]`. No word, or more
/// than one argument, prints usage and exits 2; outside a Lostty terminal
/// it says so and exits 1.
pub fn run(gpa: Allocator) !u8 {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const stderr = std.fs.File.stderr();
    const argv = try std.process.argsAlloc(alloc);
    const word = parse(argv) orelse {
        try stderr.writeAll(usage);
        return 2;
    };
    const tty = if (std.posix.getenv(protocol.surface_env) != null) claude_state.openTerminal(alloc) else null;
    const file = tty orelse {
        try stderr.writeAll("Not in a Lostty terminal\n");
        return 1;
    };
    defer file.close();
    const tmux = std.posix.getenv("TMUX") != null;
    const value = try ticket.json(alloc, &.{ "job", word });
    try claude_state.writeWhole(file, try protocol.encodeUserVar(alloc, ticket.user_var_name, value, tmux));
    var out_buf: [256]u8 = undefined;
    var out = std.fs.File.stdout().writer(&out_buf);
    try out.interface.writeAll("sent. Your terminal's row shows it.\n");
    try out.interface.flush();
    return 0;
}

/// The one word after `+job`, when it isn't blank.
fn parse(argv: []const []const u8) ?[]const u8 {
    var word: ?[]const u8 = null;
    for (argv[1..]) |arg| {
        if (std.mem.eql(u8, arg, "+job")) continue;
        if (word != null) return null;
        word = arg;
    }
    const job = word orelse return null;
    if (std.mem.trim(u8, job, " \t\r\n").len == 0) return null;
    return job;
}

test "job: parse" {
    const t = std.testing;
    try t.expectEqualStrings("Build", parse(&.{ "lostty", "+job", "Build" }).?);
    try t.expectEqualStrings("Bug fix", parse(&.{ "lostty", "+job", "Bug fix" }).?);
    try t.expect(parse(&.{ "lostty", "+job" }) == null);
    try t.expect(parse(&.{ "lostty", "+job", " " }) == null);
    try t.expect(parse(&.{ "lostty", "+job", "Build", "Verify" }) == null);
}

test "job: the word reaches the app as a job report" {
    const t = std.testing;
    const value = try ticket.json(t.allocator, &.{ "job", "Build" });
    defer t.allocator.free(value);
    try t.expectEqualStrings("[\"job\",\"Build\"]", value);
}
