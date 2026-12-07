const std = @import("std");
const Allocator = std.mem.Allocator;
const Action = @import("ghostty.zig").Action;
const orca = @import("editions/orca/open_terminal.zig");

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

/// The `open-terminal` command (Orca edition) asks the running Lostty for
/// a new terminal in a folder, the way the phone does, and starts an agent
/// in it: `lostty +open-terminal <folder> [--branch <name>] [--agent
/// claude|codex|agy|none] [--model <model>] [--permission ask|edits|auto|full]
/// [--prompt-file <file>] [--title <text>]`. `--branch` makes the branch in a worktree of
/// its own that Lostty cleans up once its work is in main. The prompt
/// file's text is the agent's first message. Run from a canvas card, the
/// new terminal opens as a card beside it, in its zone; a terminal opened
/// this way can't open more. Prints the new session's id, name and pane,
/// then a `Next:` line. Exits 1 when Lostty refuses or doesn't answer, 2
/// on a bad call.
pub fn run(gpa: Allocator) !u8 {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var stdout_buf: [512]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    defer stdout_writer.interface.flush() catch {};
    var stderr_buf: [512]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    defer stderr_writer.interface.flush() catch {};
    return orca.run(alloc, try std.process.argsAlloc(alloc), &stdout_writer.interface, &stderr_writer.interface);
}
