//! What differs between the agents `+claude-state` serves: how a hook
//! adds text to the model's context, and the shape of the hook's input.
//! Codex's hooks match Claude Code's. The Antigravity CLI's (`agy`) don't,
//! so its input is turned into Claude Code's and the rest of
//! `+claude-state` reads one shape. See
//! docs/superpowers/specs/2026-11-28-agy-codex-live-facts.md.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Kind = @import("protocol.zig").Kind;
const speak = @import("speak.zig");

/// The hook output that adds `text` to the model's context at `event`.
pub fn context(alloc: Allocator, kind: Kind, event: []const u8, text: []const u8) Allocator.Error![]u8 {
    return switch (kind) {
        .claude, .codex => speak.output(alloc, event, text),
        .agy => std.json.Stringify.valueAlloc(alloc, .{
            .injectSteps = .{.{ .systemMessage = .{ .systemMessage = text } }},
        }, .{}),
    };
}

/// An agy hook's input as Claude Code would have sent it: the session,
/// transcript, event and tool under Claude Code's names, a shell command
/// as `Bash`, and a start as `startup`. A tool's own summary is its
/// description. Anything else is returned as it came.
pub fn normalize(alloc: Allocator, kind: Kind, root: Value) Allocator.Error!Value {
    if (kind != .agy or root != .object) return root;
    var out = std.json.ObjectMap.init(alloc);
    const renames = [_][2][]const u8{
        .{ "conversationId", "session_id" },
        .{ "transcriptPath", "transcript_path" },
        .{ "hookEventName", "hook_event_name" },
        .{ "cwd", "cwd" },
        .{ "modelName", "model" },
    };
    for (renames) |r| if (root.object.get(r[0])) |v| try out.put(r[1], v);
    if (root.object.get("hookEventName")) |event| {
        if (event == .string and std.mem.eql(u8, event.string, "SessionStart")) try out.put("source", .{ .string = "startup" });
    }
    const call = root.object.get("toolCall") orelse return .{ .object = out };
    if (call != .object) return .{ .object = out };
    const name = call.object.get("name") orelse return .{ .object = out };
    if (name != .string) return .{ .object = out };
    const args = call.object.get("args") orelse Value.null;
    var input = std.json.ObjectMap.init(alloc);
    var shell = std.mem.eql(u8, name.string, "run_command");
    if (args == .object) {
        if (args.object.get("toolSummary")) |summary| if (summary == .string and summary.string.len > 0) {
            try input.put("description", summary);
            shell = true;
        };
        if (args.object.get("CommandLine")) |line| try input.put("command", line);
    }
    try out.put("tool_name", if (shell) .{ .string = "Bash" } else name);
    try out.put("tool_input", if (shell) .{ .object = input } else args);
    return .{ .object = out };
}

/// Whether an agy PreInvocation is its turn's first model call. Later
/// calls in the turn count from 1.
pub fn turnStart(root: Value) bool {
    if (root != .object) return true;
    return switch (root.object.get("invocationNum") orelse return true) {
        .integer => |n| n == 0,
        else => true,
    };
}

/// Whether an agy Stop left nothing running in the background.
pub fn fullyIdle(root: Value) bool {
    if (root != .object) return true;
    return switch (root.object.get("fullyIdle") orelse return true) {
        .bool => |b| b,
        else => true,
    };
}

const testing = std.testing;
const protocol = @import("protocol.zig");

test "agent out: context is Claude Code's shape for Claude and Codex, injectSteps for agy" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const claude =
        \\{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"hi \"you\""}}
    ;
    try testing.expectEqualStrings(claude, try context(a, .claude, "SessionStart", "hi \"you\""));
    try testing.expectEqualStrings(claude, try context(a, .codex, "SessionStart", "hi \"you\""));
    try testing.expectEqualStrings(
        \\{"injectSteps":[{"systemMessage":{"systemMessage":"hi \"you\""}}]}
    , try context(a, .agy, "SessionStart", "hi \"you\""));
}

test "agent out: an agy tool call reads as Claude Code's Bash" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try normalize(a, .agy, protocol.parseInput(a,
        \\{"conversationId":"6d1ab153","cwd":"/w","hookEventName":"PreToolUse","stepIdx":3,
        \\"toolCall":{"args":{"CommandLine":"echo hi","WaitMsBeforeAsync":5000,"toolSummary":"Echo hi"},"id":"call_1","name":"run_command"},
        \\"transcriptPath":"/b/transcript_full.jsonl"}
    ));
    try testing.expectEqualStrings("Echo hi", protocol.action(a, root).?);
    try testing.expectEqualStrings("6d1ab153", root.object.get("session_id").?.string);
}

test "agent out: an agy stop names the conversation file" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try normalize(a, .agy, protocol.parseInput(a,
        \\{"conversationId":"c1","hookEventName":"Stop","fullyIdle":true,"transcriptPath":"/b/transcript_full.jsonl"}
    ));
    try testing.expectEqualStrings("/b/transcript_full.jsonl", protocol.transcriptPath(root).?);
    try testing.expectEqual(protocol.State.idle, protocol.refine(.idle, root).?);
}

test "agent out: an agy shell command without a summary shows the command" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try normalize(a, .agy, protocol.parseInput(a,
        \\{"hookEventName":"PreToolUse","toolCall":{"args":{"CommandLine":"make test"},"name":"run_command"}}
    ));
    try testing.expectEqualStrings("make test", protocol.action(a, root).?);
}

test "agent out: an agy start is a startup" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try normalize(a, .agy, protocol.parseInput(a,
        \\{"conversationId":"c1","hookEventName":"SessionStart"}
    ));
    try testing.expectEqualStrings("startup", speak.sessionSource(root).?);
}

test "agent out: an agy hook's model is its model" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try normalize(a, .agy, protocol.parseInput(a,
        \\{"hookEventName":"Stop","modelName":"gemini-4-neon-high"}
    ));
    try testing.expectEqualStrings("gemini-4-neon-high", protocol.model(root).?);
}

test "agent out: odd agy input names no tool, and other agents' input is untouched" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "{}", "{\"toolCall\":7}", "{\"hookEventName\":\"PreToolUse\",\"toolCall\":{\"name\":3}}", "[1]" }) |text| {
        const root = try normalize(a, .agy, protocol.parseInput(a, text));
        try testing.expect(protocol.action(a, root) == null);
    }
    const codex = protocol.parseInput(a, "{\"conversationId\":\"x\"}");
    try testing.expect((try normalize(a, .codex, codex)).object.get("session_id") == null);
}

test "agent out: an agy turn starts at invocation 0, and a stop can leave work running" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expect(turnStart(protocol.parseInput(a, "{\"invocationNum\":0}")));
    try testing.expect(!turnStart(protocol.parseInput(a, "{\"invocationNum\":1}")));
    try testing.expect(turnStart(protocol.parseInput(a, "{}")));
    try testing.expect(fullyIdle(protocol.parseInput(a, "{\"fullyIdle\":true}")));
    try testing.expect(!fullyIdle(protocol.parseInput(a, "{\"fullyIdle\":false}")));
    try testing.expect(fullyIdle(protocol.parseInput(a, "{}")));
}
