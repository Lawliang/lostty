const std = @import("std");
const Allocator = std.mem.Allocator;
const Action = @import("../../ghostty.zig").Action;
const protocol = @import("../../claude/protocol.zig");
const claude_state = @import("../../claude_state.zig");

pub const user_var_name = "LOSTTY_VISUAL";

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

const usage = "usage: lostty +visual <page.html>\n";

/// The `visual` command opens an HTML page an agent wrote in a card beside
/// its terminal on Lostty's canvas (the Orca edition's take on Orca's
/// `::orca-visual`): `lostty +visual chart.html`. The page runs offline,
/// reads only its own folder, and can't talk to Lostty. Running it again
/// on the same page reloads its card. The path reaches the app as the
/// LOSTTY_VISUAL user var, made absolute. A path that isn't an existing
/// .html or .htm file prints usage and exits 2; outside a Lostty terminal
/// it says so and exits 1.
pub fn run(gpa: Allocator) !u8 {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const stderr = std.fs.File.stderr();
    const argv = try std.process.argsAlloc(alloc);
    const path = parse(argv) orelse {
        try stderr.writeAll(usage);
        return 2;
    };
    const absolute = std.fs.cwd().realpathAlloc(alloc, path) catch {
        try stderr.writeAll("visual: no such file\n");
        return 2;
    };
    const tty = if (std.posix.getenv(protocol.surface_env) != null) claude_state.openTerminal(alloc) else null;
    const file = tty orelse {
        try stderr.writeAll("Not in a Lostty terminal\n");
        return 1;
    };
    defer file.close();
    const tmux = std.posix.getenv("TMUX") != null;
    try claude_state.writeWhole(file, try protocol.encodeUserVar(alloc, user_var_name, absolute, tmux));
    var out_buf: [1024]u8 = undefined;
    var out = std.fs.File.stdout().writer(&out_buf);
    try out.interface.print("opened {s} in a card beside this terminal\n", .{absolute});
    try out.interface.flush();
    return 0;
}

/// The one page path after `+visual`, when it names an .html or .htm file.
fn parse(argv: []const []const u8) ?[]const u8 {
    var path: ?[]const u8 = null;
    for (argv[1..]) |arg| {
        if (std.mem.eql(u8, arg, "+visual")) continue;
        if (path != null) return null;
        path = arg;
    }
    const page = path orelse return null;
    const ext = std.fs.path.extension(page);
    if (!std.ascii.eqlIgnoreCase(ext, ".html") and !std.ascii.eqlIgnoreCase(ext, ".htm")) return null;
    return page;
}

test "visual: parse" {
    const t = std.testing;
    try t.expectEqualStrings("chart.html", parse(&.{ "lostty", "+visual", "chart.html" }).?);
    try t.expectEqualStrings("/tmp/a/B.HTM", parse(&.{ "lostty", "+visual", "/tmp/a/B.HTM" }).?);
    try t.expect(parse(&.{ "lostty", "+visual" }) == null);
    try t.expect(parse(&.{ "lostty", "+visual", "notes.md" }) == null);
    try t.expect(parse(&.{ "lostty", "+visual", "a.html", "b.html" }) == null);
}

test "visual: the page reaches the app as LOSTTY_VISUAL" {
    const t = std.testing;
    const seq = try protocol.encodeUserVar(t.allocator, user_var_name, "/tmp/chart.html", false);
    defer t.allocator.free(seq);
    try t.expectEqualStrings("\x1b]1337;SetUserVar=LOSTTY_VISUAL=L3RtcC9jaGFydC5odG1s\x07", seq);
}
