//! A pane's outbox: what a `lostty +…` command couldn't write to its
//! pane's terminal itself. Gemini runs commands in a sandbox that can't
//! reach the pane's terminal, the process tree or Application Support, but
//! may write under /tmp. The agent's hooks run outside the sandbox, and the
//! next one writes what waits here to the pane (claude_state).
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

/// Under /tmp, not $TMPDIR: the sandbox and the hooks must agree on it.
const root = "/tmp";
/// The most a queued message may hold, and the most a hook takes at once.
const max_message = 64 * 1024;
const max_total = 256 * 1024;

/// `/tmp/lostty-<uid>/outbox/<pane>`; null for a pane id that isn't a
/// plain id, so it can't name another folder.
pub fn dir(alloc: Allocator, pane: []const u8) ?[]const u8 {
    if (!isPaneId(pane)) return null;
    return std.fmt.allocPrint(alloc, "{s}/lostty-{d}/outbox/{s}", .{ root, std.posix.getuid(), pane }) catch null;
}

fn isPaneId(pane: []const u8) bool {
    if (pane.len == 0 or pane.len > 64) return false;
    for (pane) |c| if (!std.ascii.isAlphanumeric(c) and c != '-') return false;
    return true;
}

/// Queues `bytes` for `pane`'s terminal. False when it can't.
pub fn put(alloc: Allocator, pane: []const u8, bytes: []const u8) bool {
    if (bytes.len > max_message) return false;
    const path = dir(alloc, pane) orelse return false;
    if (!ensurePrivate(alloc, path)) return false;
    // Named by time, so a hook sends them in the order they came.
    const name = std.fmt.allocPrint(alloc, "{d:0>20}-{d}", .{ @as(u64, @intCast(std.time.nanoTimestamp())), std.c.getpid() }) catch return false;
    const tmp = std.fmt.allocPrint(alloc, "{s}/{s}.tmp", .{ path, name }) catch return false;
    const done = std.fmt.allocPrint(alloc, "{s}/{s}.seq", .{ path, name }) catch return false;
    {
        const file = std.fs.createFileAbsolute(tmp, .{ .mode = 0o600, .exclusive = true }) catch return false;
        defer file.close();
        file.writeAll(bytes) catch return false;
    }
    std.fs.renameAbsolute(tmp, done) catch return false;
    return true;
}

/// What waits for `pane`, oldest first, taken out of the outbox; null when
/// nothing does.
pub fn take(alloc: Allocator, pane: []const u8) ?[]u8 {
    const path = dir(alloc, pane) orelse return null;
    if (!isPrivate(path)) return null;
    var folder = std.fs.openDirAbsolute(path, .{ .iterate = true }) catch return null;
    defer folder.close();
    var names: std.ArrayList([]const u8) = .empty;
    var it = folder.iterate();
    while (it.next() catch null) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".seq")) continue;
        names.append(alloc, alloc.dupe(u8, entry.name) catch continue) catch break;
    }
    if (names.items.len == 0) return null;
    std.mem.sort([]const u8, names.items, {}, lessThan);
    var out: std.ArrayList(u8) = .empty;
    for (names.items) |name| {
        if (out.items.len >= max_total) break;
        const bytes = folder.readFileAlloc(alloc, name, max_message) catch {
            folder.deleteFile(name) catch {};
            continue;
        };
        folder.deleteFile(name) catch continue;
        out.appendSlice(alloc, bytes) catch break;
    }
    return if (out.items.len == 0) null else out.items;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// Makes `path` and its parents up to `/tmp/lostty-<uid>`, each only the
/// user's, and checks nobody else made one first: what's queued here is
/// written into a terminal.
fn ensurePrivate(alloc: Allocator, path: []const u8) bool {
    const base = std.fmt.allocPrint(alloc, "{s}/lostty-{d}", .{ root, std.posix.getuid() }) catch return false;
    var at: usize = base.len;
    while (true) {
        const part = path[0..at];
        std.posix.mkdir(part, 0o700) catch |e| if (e != error.PathAlreadyExists) return false;
        if (!owned(part)) return false;
        if (at == path.len) return true;
        at = std.mem.indexOfScalarPos(u8, path, at + 1, '/') orelse path.len;
    }
}

/// Whether `path` and `/tmp/lostty-<uid>` are the user's alone.
fn isPrivate(path: []const u8) bool {
    var buf: [64]u8 = undefined;
    const base = std.fmt.bufPrint(&buf, "{s}/lostty-{d}", .{ root, std.posix.getuid() }) catch return false;
    return owned(base) and owned(path);
}

fn owned(path: []const u8) bool {
    // Not following links: a link someone left in its place doesn't count.
    const st = std.posix.fstatat(std.posix.AT.FDCWD, path, std.posix.AT.SYMLINK_NOFOLLOW) catch return false;
    if (!std.posix.S.ISDIR(st.mode)) return false;
    return st.uid == std.posix.getuid() and st.mode & 0o077 == 0;
}

/// Whether this process runs in a macOS sandbox, as Gemini's commands do:
/// it can't reach the pane's terminal, so it queues instead.
pub fn sandboxed() bool {
    if (builtin.os.tag != .macos) return false;
    return sandbox_check(std.c.getpid(), null, 0) != 0;
}

extern "c" fn sandbox_check(pid: std.c.pid_t, operation: ?[*:0]const u8, kind: c_int, ...) c_int;

test "outbox: a queued message comes out once, in order" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var id_buf: [32]u8 = undefined;
    const pane = try std.fmt.bufPrint(&id_buf, "test-{d}", .{std.crypto.random.int(u32)});
    defer if (dir(alloc, pane)) |path| std.fs.deleteTreeAbsolute(path) catch {};
    try t.expect(take(alloc, pane) == null);
    try t.expect(put(alloc, pane, "one"));
    try t.expect(put(alloc, pane, "two"));
    try t.expectEqualStrings("onetwo", take(alloc, pane).?);
    try t.expect(take(alloc, pane) == null);
}

test "outbox: a pane id can't name another folder" {
    const t = std.testing;
    try t.expect(dir(t.allocator, "../etc") == null);
    try t.expect(dir(t.allocator, "a/b") == null);
    try t.expect(dir(t.allocator, "") == null);
}

test "outbox: this test process isn't sandboxed" {
    try std.testing.expect(!sandboxed());
}
