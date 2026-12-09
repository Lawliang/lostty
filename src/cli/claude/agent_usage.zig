//! An agent's own plan limits for the bar's usage ring, as the
//! LOSTTY_AGENT_USAGE user var: `{"v":1,"agent":"codex","five":{"pct":12,
//! "reset":1760000000},"week":{"pct":16,"reset":1760400000}}`, `pct` being
//! the percent used. Claude's come with its status line (LOSTTY_USAGE);
//! Codex writes its limits into its session log, read here at each turn's
//! end; Lostty asks Gemini's `agy usage` itself, which is too slow for a hook.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub const user_var_name = "LOSTTY_AGENT_USAGE";

/// How much of the log's end to read: the last turn's events.
const tail_bytes = 512 * 1024;

/// The LOSTTY_AGENT_USAGE value from Codex's session log at `path`: its
/// last `rate_limits`. Null when the log has none.
pub fn fromCodexLog(alloc: Allocator, path: []const u8) ?[]u8 {
    const file = std.fs.openFileAbsolute(path, .{}) catch return null;
    defer file.close();
    const size = file.getEndPos() catch return null;
    const start = if (size > tail_bytes) size - tail_bytes else 0;
    file.seekTo(start) catch return null;
    const text = alloc.alloc(u8, @intCast(size - start)) catch return null;
    const read = file.readAll(text) catch return null;
    return fromCodexText(alloc, text[0..read]);
}

/// `fromCodexLog` on the log's text: the last line with `rate_limits` in
/// its payload.
pub fn fromCodexText(alloc: Allocator, text: []const u8) ?[]u8 {
    var end = text.len;
    while (end > 0) {
        const start = if (std.mem.lastIndexOfScalar(u8, text[0 .. end - 1], '\n')) |i| i + 1 else 0;
        const line = text[start..end];
        end = start;
        if (std.mem.indexOf(u8, line, "\"rate_limits\"") == null) continue;
        const root = std.json.parseFromSliceLeaky(Value, alloc, line, .{}) catch continue;
        const payload = field(root, "payload") orelse continue;
        const limits = field(payload, "rate_limits") orelse continue;
        return encode(alloc, "codex", field(limits, "primary"), field(limits, "secondary")) catch null;
    }
    return null;
}

fn encode(alloc: Allocator, agent: []const u8, five: ?Value, week: ?Value) !?[]u8 {
    var out = std.json.ObjectMap.init(alloc);
    try out.put("v", .{ .integer = 1 });
    try out.put("agent", .{ .string = agent });
    var any = false;
    if (try window(alloc, five)) |v| {
        try out.put("five", v);
        any = true;
    }
    if (try window(alloc, week)) |v| {
        try out.put("week", v);
        any = true;
    }
    if (!any) return null;
    return try std.json.Stringify.valueAlloc(alloc, Value{ .object = out }, .{});
}

/// `{"pct":…,"reset":…}` from Codex's `{"used_percent":…,"resets_at":…}`.
fn window(alloc: Allocator, value: ?Value) !?Value {
    const v = value orelse return null;
    const pct = number(field(v, "used_percent")) orelse return null;
    if (!std.math.isFinite(pct)) return null;
    var out = std.json.ObjectMap.init(alloc);
    try out.put("pct", .{ .float = std.math.clamp(pct, 0, 100) });
    if (number(field(v, "resets_at"))) |reset| try out.put("reset", .{ .integer = @intFromFloat(@round(reset)) });
    return .{ .object = out };
}

fn field(value: Value, name: []const u8) ?Value {
    if (value != .object) return null;
    return value.object.get(name);
}

fn number(value: ?Value) ?f64 {
    return switch (value orelse return null) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
}

test "agent usage: Codex's last rate limits" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const log =
        \\{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":50.0,"resets_at":1}}}}
        \\{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":12.5,"window_minutes":300,"resets_at":1796184308},"secondary":{"used_percent":16.0,"resets_at":1796537969}}}}
        \\{"type":"response_item","payload":{"type":"message"}}
        \\
    ;
    try t.expectEqualStrings(
        \\{"v":1,"agent":"codex","five":{"pct":12.5,"reset":1796184308},"week":{"pct":16,"reset":1796537969}}
    , fromCodexText(alloc, log).?);
    try t.expect(fromCodexText(alloc, "{\"payload\":{}}\n") == null);
    try t.expect(fromCodexText(alloc, "") == null);
}
