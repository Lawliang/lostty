const std = @import("std");
const Allocator = std.mem.Allocator;
const Dir = std.fs.Dir;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Status = @import("../../claude/hooks.zig").Status;

/// Lostty's skills in an agent's skills folder, Orca's way: the `.lostty`
/// mark records the sha256 of the bytes Lostty installed, so Lostty can
/// tell its own untouched copy (updated silently) from one the owner
/// edited (left alone). Lostty deletes only bytes it can prove it wrote;
/// anything else it must remove goes to `backups` first. A same-named
/// folder without the mark is never touched. The mark's first line is
/// Core's, so a Core build still sees the folder as Lostty's.
pub const resources_subdir = "lostty-skills";
const prefix = "lostty-";
const mark = ".lostty";
const mark_text = "Installed by Lostty. Lostty replaces or removes this folder.\n";
const digest_key = "sha256 ";
const file_max = 1 << 20;

pub const Digest = [Sha256.digest_length * 2]u8;

/// One bundled skill as an agent's folder holds it.
pub const State = enum {
    /// No folder: install adds it.
    missing,
    /// Lostty's, the same as the app's.
    current,
    /// Lostty's and untouched since, but older than the app's: install
    /// updates it.
    stale,
    /// Lostty's, from a build that recorded no digest, and not the app's:
    /// install backs it up, then replaces it.
    unknown,
    /// Lostty's, changed since Lostty installed it: left alone.
    edited,
    /// The same name, but not installed by Lostty: never touched.
    foreign,

    pub fn needsInstall(self: State) bool {
        return switch (self) {
            .missing, .stale, .unknown => true,
            .current, .edited, .foreign => false,
        };
    }

    pub fn label(self: State) []const u8 {
        return switch (self) {
            .foreign => "not-lostty",
            else => @tagName(self),
        };
    }
};

pub const Skill = struct {
    name: []const u8,
    state: State,
};

/// installed when nothing install would change remains, not_installed
/// when every bundled skill is missing and none of Lostty's is left,
/// else partial. Edited and same-named folders count as installed:
/// install leaves them, so they mustn't keep asking for it.
pub fn status(alloc: Allocator, src: Dir, dest: Dir) !Status {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const skills = try states(arena.allocator(), src, dest);
    var all_missing = true;
    var any_to_install = false;
    for (skills) |skill| {
        if (skill.state != .missing) all_missing = false;
        if (skill.state.needsInstall()) any_to_install = true;
    }
    const left = try retired(arena.allocator(), src, dest);
    if (all_missing and left == null and !try anyOurs(dest)) return .not_installed;
    if (any_to_install or left != null) return .partial;
    return .installed;
}

/// Each bundled skill (the `lostty-*` folders in `src`), by name.
pub fn states(alloc: Allocator, src: Dir, dest: Dir) ![]Skill {
    var list: std.ArrayList(Skill) = .empty;
    var it = src.iterate();
    while (try it.next()) |entry| {
        if (!isSkill(entry)) continue;
        try list.append(alloc, .{ .name = try alloc.dupe(u8, entry.name), .state = try stateOf(alloc, src, dest, entry.name) });
    }
    std.mem.sort(Skill, list.items, {}, struct {
        fn lessThan(_: void, a: Skill, b: Skill) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lessThan);
    return list.toOwnedSlice(alloc);
}

pub fn stateOf(alloc: Allocator, src: Dir, dest: Dir, name: []const u8) !State {
    var to = dest.openDir(name, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return .missing,
        else => return err,
    };
    defer to.close();
    const recorded = try readMark(alloc, to) orelse return .foreign;
    var from = try src.openDir(name, .{ .iterate = true });
    defer from.close();
    const now = try digest(alloc, to);
    if (std.mem.eql(u8, &now, &try digest(alloc, from))) return .current;
    const installed = recorded orelse return .unknown;
    return if (std.mem.eql(u8, &now, &installed)) .stale else .edited;
}

/// Adds missing skills, updates the untouched ones, backs up and replaces
/// those of unknown origin, and removes the ones Lostty no longer ships
/// (backing up any it can't prove it wrote). Edited and same-named
/// folders stay as they are. True when anything changed.
pub fn install(alloc: Allocator, src: Dir, dest: Dir, backups: []const u8) !bool {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();
    var changed = false;
    for (try states(a, src, dest)) |skill| {
        switch (skill.state) {
            .missing, .stale => try dest.deleteTree(skill.name),
            .unknown => try backUp(a, dest, skill.name, backups),
            .current => {
                // A Core build's mark has no digest yet: record one, so a
                // later edit shows.
                var to = try dest.openDir(skill.name, .{ .iterate = true });
                defer to.close();
                if (try readMark(a, to)) |recorded| if (recorded == null) try writeMark(a, to);
                continue;
            },
            .edited, .foreign => continue,
        }
        try copyTree(a, src, dest, skill.name);
        var to = try dest.openDir(skill.name, .{ .iterate = true });
        defer to.close();
        try writeMark(a, to);
        changed = true;
    }
    while (try retired(a, src, dest)) |name| {
        try removeOurs(a, dest, name, backups);
        changed = true;
    }
    return changed;
}

/// Removes every skill Lostty installed, backing up the ones it can't
/// prove it wrote. True when anything changed.
pub fn remove(alloc: Allocator, dest: Dir, backups: []const u8) !bool {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    var changed = false;
    while (try firstOurs(arena.allocator(), dest, null)) |name| {
        try removeOurs(arena.allocator(), dest, name, backups);
        changed = true;
    }
    return changed;
}

/// sha256 over each file's path, executable bit and bytes, in path
/// order, the mark aside.
pub fn digest(alloc: Allocator, dir: Dir) !Digest {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();
    var paths: std.ArrayList([]const u8) = .empty;
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (try walker.next()) |entry| {
        if (entry.kind != .file or std.mem.eql(u8, entry.path, mark)) continue;
        try paths.append(a, try a.dupe(u8, entry.path));
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn lessThan(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lessThan);
    var hash = Sha256.init(.{});
    for (paths.items) |path| {
        const bytes = try dir.readFileAlloc(a, path, file_max);
        const executable = (try dir.statFile(path)).mode & 0o111 != 0;
        var len: [8]u8 = undefined;
        std.mem.writeInt(u64, &len, bytes.len, .little);
        hash.update(path);
        hash.update(&.{ 0, if (executable) 'x' else '-' });
        hash.update(&len);
        hash.update(bytes);
    }
    return std.fmt.bytesToHex(hash.finalResult(), .lower);
}

/// null without a mark; the recorded digest, or null inside when the mark
/// holds none (a Core build's).
fn readMark(alloc: Allocator, skill: Dir) !??Digest {
    const text = skill.readFileAlloc(alloc, mark, 4096) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer alloc.free(text);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, digest_key)) continue;
        const hex = std.mem.trim(u8, line[digest_key.len..], " \r");
        if (hex.len != @sizeOf(Digest)) continue;
        var result: Digest = undefined;
        @memcpy(&result, hex);
        return @as(?Digest, result);
    }
    return @as(?Digest, null);
}

fn writeMark(alloc: Allocator, skill: Dir) !void {
    const hex = try digest(alloc, skill);
    const text = try std.fmt.allocPrint(alloc, "{s}{s}{s}\n", .{ mark_text, digest_key, hex });
    defer alloc.free(text);
    try skill.writeFile(.{ .sub_path = mark, .data = text });
}

fn removeOurs(alloc: Allocator, dest: Dir, name: []const u8, backups: []const u8) !void {
    var to = try dest.openDir(name, .{ .iterate = true });
    const recorded = try readMark(alloc, to);
    const untouched = if (recorded) |r| if (r) |d| std.mem.eql(u8, &d, &try digest(alloc, to)) else false else false;
    to.close();
    if (untouched) return dest.deleteTree(name);
    try backUp(alloc, dest, name, backups);
}

/// Moves `dest/name` to `<backups>/<name>-<unix seconds>[-n]`.
fn backUp(alloc: Allocator, dest: Dir, name: []const u8, backups: []const u8) !void {
    var root = try std.fs.cwd().makeOpenPath(backups, .{});
    defer root.close();
    var n: usize = 0;
    while (true) : (n += 1) {
        const target = if (n == 0)
            try std.fmt.allocPrint(alloc, "{s}-{d}", .{ name, std.time.timestamp() })
        else
            try std.fmt.allocPrint(alloc, "{s}-{d}-{d}", .{ name, std.time.timestamp(), n });
        root.access(target, .{}) catch {
            std.fs.rename(dest, name, root, target) catch |err| switch (err) {
                // Another volume: copy, then delete.
                error.RenameAcrossMountPoints => {
                    try copyTree(alloc, dest, root, name);
                    try root.rename(name, target);
                    try dest.deleteTree(name);
                },
                else => return err,
            };
            return;
        };
    }
}

fn isSkill(entry: Dir.Entry) bool {
    return entry.kind == .directory and std.mem.startsWith(u8, entry.name, prefix);
}

fn anyOurs(dest: Dir) !bool {
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    return try firstOurs(fba.allocator(), dest, null) != null;
}

fn retired(alloc: Allocator, src: Dir, dest: Dir) !?[]const u8 {
    return firstOurs(alloc, dest, src);
}

/// The first lostty-* folder in `dest` holding the mark and, with `src`,
/// missing from it.
fn firstOurs(alloc: Allocator, dest: Dir, src: ?Dir) !?[]const u8 {
    var it = dest.iterate();
    while (try it.next()) |entry| {
        if (!isSkill(entry)) continue;
        var skill = dest.openDir(entry.name, .{}) catch continue;
        defer skill.close();
        skill.access(mark, .{}) catch continue;
        if (src) |s| if (s.access(entry.name, .{})) |_| continue else |_| {};
        return try alloc.dupe(u8, entry.name);
    }
    return null;
}

fn copyTree(alloc: Allocator, src: Dir, dest: Dir, name: []const u8) !void {
    var from = try src.openDir(name, .{ .iterate = true });
    defer from.close();
    var to = try dest.makeOpenPath(name, .{});
    defer to.close();
    var walker = try from.walk(alloc);
    defer walker.deinit();
    while (try walker.next()) |entry| switch (entry.kind) {
        .directory => try to.makePath(entry.path),
        .file => try from.copyFile(entry.path, to, entry.path, .{}),
        else => {},
    };
}

const testing = std.testing;

const Fixture = struct {
    tmp: testing.TmpDir,
    src: Dir,
    dest: Dir,
    backups: []const u8,

    fn init() !Fixture {
        var tmp = testing.tmpDir(.{ .iterate = true });
        try tmp.dir.makePath("src/lostty-a/scripts");
        try tmp.dir.writeFile(.{ .sub_path = "src/lostty-a/SKILL.md", .data = "a v1" });
        try tmp.dir.writeFile(.{ .sub_path = "src/lostty-a/scripts/run.sh", .data = "echo" });
        try tmp.dir.writeFile(.{ .sub_path = "src/README.md", .data = "readme" });
        try tmp.dir.makePath("dest/mine");
        try tmp.dir.makePath("backups");
        const backups = try tmp.dir.realpathAlloc(testing.allocator, "backups");
        return .{
            .tmp = tmp,
            .src = try tmp.dir.openDir("src", .{ .iterate = true }),
            .dest = try tmp.dir.openDir("dest", .{ .iterate = true }),
            .backups = backups,
        };
    }

    fn deinit(self: *Fixture) void {
        testing.allocator.free(self.backups);
        self.src.close();
        self.dest.close();
        self.tmp.cleanup();
    }

    fn state(self: *Fixture, name: []const u8) !State {
        return stateOf(testing.allocator, self.src, self.dest, name);
    }

    fn install_(self: *Fixture) !bool {
        return install(testing.allocator, self.src, self.dest, self.backups);
    }

    fn status_(self: *Fixture) !Status {
        return status(testing.allocator, self.src, self.dest);
    }

    fn read(self: *Fixture, path: []const u8) ![]u8 {
        return self.tmp.dir.readFileAlloc(testing.allocator, path, file_max);
    }

    fn backupCount(self: *Fixture) !usize {
        var dir = try self.tmp.dir.openDir("backups", .{ .iterate = true });
        defer dir.close();
        var it = dir.iterate();
        var n: usize = 0;
        while (try it.next()) |_| n += 1;
        return n;
    }

    /// The only backup's copy of `file`.
    fn readBackup(self: *Fixture, file: []const u8) ![]u8 {
        var dir = try self.tmp.dir.openDir("backups", .{ .iterate = true });
        defer dir.close();
        var it = dir.iterate();
        const entry = (try it.next()).?;
        const path = try std.fs.path.join(testing.allocator, &.{ entry.name, file });
        defer testing.allocator.free(path);
        return dir.readFileAlloc(testing.allocator, path, file_max);
    }
};

test "orca skills: install, then installed; a new app version updates an untouched copy silently" {
    var f = try Fixture.init();
    defer f.deinit();
    try testing.expectEqual(Status.not_installed, try f.status_());
    try testing.expect(try f.install_());
    try testing.expectEqual(Status.installed, try f.status_());
    try testing.expectEqual(State.current, try f.state("lostty-a"));
    try testing.expect(!try f.install_());

    try f.tmp.dir.writeFile(.{ .sub_path = "src/lostty-a/SKILL.md", .data = "a v2" });
    try testing.expectEqual(State.stale, try f.state("lostty-a"));
    try testing.expectEqual(Status.partial, try f.status_());
    try testing.expect(try f.install_());
    const now = try f.read("dest/lostty-a/SKILL.md");
    defer testing.allocator.free(now);
    try testing.expectEqualStrings("a v2", now);
    try testing.expectEqual(State.current, try f.state("lostty-a"));
    try testing.expectEqual(@as(usize, 0), try f.backupCount());
}

test "orca skills: an owner's edit is left alone and doesn't ask for an update" {
    var f = try Fixture.init();
    defer f.deinit();
    _ = try f.install_();
    try f.tmp.dir.writeFile(.{ .sub_path = "dest/lostty-a/SKILL.md", .data = "a, my way" });
    try f.tmp.dir.writeFile(.{ .sub_path = "src/lostty-a/SKILL.md", .data = "a v2" });

    try testing.expectEqual(State.edited, try f.state("lostty-a"));
    try testing.expectEqual(Status.installed, try f.status_());
    try testing.expect(!try f.install_());
    const kept = try f.read("dest/lostty-a/SKILL.md");
    defer testing.allocator.free(kept);
    try testing.expectEqualStrings("a, my way", kept);
}

test "orca skills: a same-named folder without the mark is never touched" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.tmp.dir.makePath("dest/lostty-a");
    try f.tmp.dir.writeFile(.{ .sub_path = "dest/lostty-a/SKILL.md", .data = "hand-made" });

    try testing.expectEqual(State.foreign, try f.state("lostty-a"));
    try testing.expect(!try f.install_());
    try testing.expect(!try remove(testing.allocator, f.dest, f.backups));
    const kept = try f.read("dest/lostty-a/SKILL.md");
    defer testing.allocator.free(kept);
    try testing.expectEqualStrings("hand-made", kept);
    try testing.expectError(error.FileNotFound, f.dest.access("lostty-a/.lostty", .{}));
    try testing.expectEqual(Status.installed, try f.status_());
}

test "orca skills: a Core-marked copy that differs is backed up, then replaced" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.tmp.dir.makePath("dest/lostty-a");
    try f.tmp.dir.writeFile(.{ .sub_path = "dest/lostty-a/SKILL.md", .data = "older or edited, who knows" });
    try f.tmp.dir.writeFile(.{ .sub_path = "dest/lostty-a/.lostty", .data = mark_text });

    try testing.expectEqual(State.unknown, try f.state("lostty-a"));
    try testing.expect(try f.install_());
    try testing.expectEqual(State.current, try f.state("lostty-a"));
    try testing.expectEqual(@as(usize, 1), try f.backupCount());
    const saved = try f.readBackup("SKILL.md");
    defer testing.allocator.free(saved);
    try testing.expectEqualStrings("older or edited, who knows", saved);
}

test "orca skills: a Core-marked copy that matches gets a digest, so a later edit shows" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.tmp.dir.makePath("dest/lostty-a/scripts");
    try f.tmp.dir.writeFile(.{ .sub_path = "dest/lostty-a/SKILL.md", .data = "a v1" });
    try f.tmp.dir.writeFile(.{ .sub_path = "dest/lostty-a/scripts/run.sh", .data = "echo" });
    try f.tmp.dir.writeFile(.{ .sub_path = "dest/lostty-a/.lostty", .data = mark_text });

    try testing.expect(!try f.install_());
    try f.tmp.dir.writeFile(.{ .sub_path = "dest/lostty-a/SKILL.md", .data = "a, my way" });
    try testing.expectEqual(State.edited, try f.state("lostty-a"));
}

test "orca skills: a retired skill goes; an edited one is backed up first" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.tmp.dir.makePath("src/lostty-old");
    try f.tmp.dir.writeFile(.{ .sub_path = "src/lostty-old/SKILL.md", .data = "old" });
    try f.tmp.dir.makePath("src/lostty-gone");
    try f.tmp.dir.writeFile(.{ .sub_path = "src/lostty-gone/SKILL.md", .data = "gone" });
    _ = try f.install_();
    try f.tmp.dir.writeFile(.{ .sub_path = "dest/lostty-old/SKILL.md", .data = "old, my way" });
    try f.tmp.dir.deleteTree("src/lostty-old");
    try f.tmp.dir.deleteTree("src/lostty-gone");

    try testing.expectEqual(Status.partial, try f.status_());
    try testing.expect(try f.install_());
    try testing.expectError(error.FileNotFound, f.dest.access("lostty-old", .{}));
    try testing.expectError(error.FileNotFound, f.dest.access("lostty-gone", .{}));
    try testing.expectEqual(@as(usize, 1), try f.backupCount());
    const saved = try f.readBackup("SKILL.md");
    defer testing.allocator.free(saved);
    try testing.expectEqualStrings("old, my way", saved);
    try f.dest.access("mine", .{});
}

test "orca skills: remove takes out Lostty's, backing up an edited one" {
    var f = try Fixture.init();
    defer f.deinit();
    try f.tmp.dir.makePath("src/lostty-b");
    try f.tmp.dir.writeFile(.{ .sub_path = "src/lostty-b/SKILL.md", .data = "b" });
    _ = try f.install_();
    try f.tmp.dir.writeFile(.{ .sub_path = "dest/lostty-b/SKILL.md", .data = "b, my way" });

    try testing.expect(try remove(testing.allocator, f.dest, f.backups));
    try testing.expect(!try remove(testing.allocator, f.dest, f.backups));
    try testing.expectError(error.FileNotFound, f.dest.access("lostty-a", .{}));
    try testing.expectError(error.FileNotFound, f.dest.access("lostty-b", .{}));
    try testing.expectEqual(@as(usize, 1), try f.backupCount());
    try f.dest.access("mine", .{});
    try testing.expectEqual(Status.not_installed, try f.status_());
}

test "orca skills: the digest sees content, names and the executable bit" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.makePath("s");
    try tmp.dir.writeFile(.{ .sub_path = "s/run.sh", .data = "echo" });
    var dir = try tmp.dir.openDir("s", .{ .iterate = true });
    defer dir.close();
    const first = try digest(testing.allocator, dir);
    try tmp.dir.writeFile(.{ .sub_path = "s/.lostty", .data = "mark" });
    try testing.expectEqualSlices(u8, &first, &try digest(testing.allocator, dir));
    const file = try dir.openFile("run.sh", .{});
    try file.chmod(0o755);
    file.close();
    const executable = try digest(testing.allocator, dir);
    try testing.expect(!std.mem.eql(u8, &first, &executable));
    try dir.rename("run.sh", "go.sh");
    try testing.expect(!std.mem.eql(u8, &executable, &try digest(testing.allocator, dir)));
}
