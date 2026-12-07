//! Pure logic for a pane's zone file, `<PANE>.zone.json` beside the
//! context handoff's queue: the Mac app rewrites it whenever the pane's
//! zone changes and deletes it when the pane leaves every zone. See
//! docs/superpowers/specs/2026-10-24-lostty-zones-design.md (§5, §7).

const std = @import("std");
const Allocator = std.mem.Allocator;
const peers = @import("../peers.zig");

/// The SessionStart sources that start Claude without the zone's brief in
/// its context. `resume` and `fork` carry the conversation that had it.
pub fn briefsAt(source: []const u8) bool {
    for ([_][]const u8{ "startup", "clear", "compact" }) |s| {
        if (std.mem.eql(u8, source, s)) return true;
    }
    return false;
}

/// What the app writes in a pane's zone file.
pub const File = struct {
    /// The brief a new Claude session in the zone starts with.
    start: ?[]const u8 = null,
    /// The zone's title: "Textberry › Onboarding" for a domain.
    zone: ?[]const u8 = null,
    /// The zone's folder, absolute: a domain's subfolder, else the
    /// project's. The Guard keeps writes inside it.
    folder: ?[]const u8 = null,
    /// The tmux sessions (on the `lostty` socket) of every pane in the
    /// project zone, its domains included. Null in a file from an app
    /// that didn't write them, or with none known: then nothing is kept
    /// inside.
    members: ?[]const []const u8 = null,
    /// The project's tickets, as `+ticket list` prints them. Null in a
    /// file from an app that didn't write them.
    board: ?[]const u8 = null,
    /// The feature (domain) each member in one works on, by tmux session.
    features: ?std.json.ArrayHashMap([]const u8) = null,
    /// How an agent outside the project's domains says what it works on:
    /// told once a conversation, at its start or with its next prompt.
    claim: ?[]const u8 = null,
};

/// The zone file `json`; null when it isn't one. An empty `start` or
/// `members` is none.
pub fn parse(alloc: Allocator, json: []const u8) ?File {
    var file = std.json.parseFromSliceLeaky(File, alloc, json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch return null;
    if (file.start) |s| if (s.len == 0) {
        file.start = null;
    };
    if (file.members) |m| if (m.len == 0) {
        file.members = null;
    };
    return file;
}

/// The project a zone title names: "Textberry" of "Textberry › Onboarding".
pub fn project(title: []const u8) []const u8 {
    const end = std.mem.indexOf(u8, title, " › ") orelse title.len;
    return title[0..end];
}

/// A Claude Code session, as its `~/.claude/sessions/<pid>.json` names it.
pub const Agent = struct {
    /// What ListAgents shows, and what SendMessage's `to` names.
    name: []const u8,
    /// Where it runs in tmux, `session:@window.%pane`; null outside tmux.
    tmux: ?[]const u8 = null,
    sessionId: ?[]const u8 = null,
    /// The folder it started in.
    cwd: ?[]const u8 = null,
};

/// A session file's agent; null without a name.
pub fn parseAgent(alloc: Allocator, json: []const u8) ?Agent {
    const agent = std.json.parseFromSliceLeaky(Agent, alloc, json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch return null;
    return if (agent.name.len == 0) null else agent;
}

/// The agent a PreToolUse hook's SendMessage is for (`tool_input.to`, else
/// `recipient`), its ` [ref]` left off; null for any other tool call.
pub fn sendTarget(root: std.json.Value) ?[]const u8 {
    if (!isText(root, "hook_event_name", "PreToolUse") or !isText(root, "tool_name", "SendMessage")) return null;
    const tool_input = root.object.get("tool_input") orelse return null;
    if (tool_input != .object) return null;
    // `to` wins over `recipient`, and neither may be anything but text.
    var to: ?[]const u8 = null;
    for ([_][]const u8{ "recipient", "to" }) |key| switch (tool_input.object.get(key) orelse .null) {
        .string => |name| to = name,
        .null => {},
        else => return null,
    };
    const name = target(to orelse return null);
    return if (name.len == 0) null else name;
}

/// Whether `root` is an object whose `key` is the text `want`.
fn isText(root: std.json.Value, key: []const u8, want: []const u8) bool {
    if (root != .object) return false;
    const value = root.object.get(key) orelse return false;
    return value == .string and std.mem.eql(u8, value.string, want);
}

/// "name [3fa9c1]" → "name": SendMessage's docs allow a ref after the name.
pub fn target(to: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, to, " ");
    if (!std.mem.endsWith(u8, trimmed, "]")) return trimmed;
    const open = std.mem.lastIndexOf(u8, trimmed, " [") orelse return trimmed;
    return std.mem.trimRight(u8, trimmed[0..open], " ");
}

/// Whether `location` (`session:@window.%pane`) is in a member session.
pub fn isMember(members: []const []const u8, location: ?[]const u8) bool {
    const loc = location orelse return false;
    const session = loc[0 .. std.mem.indexOfScalar(u8, loc, ':') orelse loc.len];
    for (members) |m| if (std.mem.eql(u8, m, session)) return true;
    return false;
}

pub const Decision = enum { allow, deny };

/// Whether a message to `to` stays inside the zone. `main` and names no
/// session file has (subagents, teammates, agent ids) stay inside Claude.
/// A named session is inside when it runs in a member tmux session, or
/// started in a worktree of this repo (`repo`): `+peers` sends a merge
/// check to those wherever they sit. Any other named session is outside.
pub fn decide(to: []const u8, members: []const []const u8, agents: []const Agent, repo: []const peers.Worktree) Decision {
    if (std.mem.eql(u8, to, "main")) return .allow;
    var named = false;
    for (agents) |agent| {
        if (!std.mem.eql(u8, agent.name, to)) continue;
        if (isMember(members, agent.tmux)) return .allow;
        if (agent.cwd) |cwd| if (peers.owner(repo, cwd) != null) return .allow;
        named = true;
    }
    return if (named) .deny else .allow;
}

/// Whether the owner's Allow Once (`<PANE>.zone.allow`'s text) names `to`.
pub fn allows(allowance: []const u8, to: []const u8) bool {
    return std.mem.eql(u8, std.mem.trim(u8, allowance, " \t\r\n"), to);
}

/// What Claude reads when a message to `to` is kept inside zone `title`:
/// `held` when Lostty kept its text, to deliver it on Allow Once.
pub fn denyReason(alloc: Allocator, to: []const u8, title: ?[]const u8, held: bool) Allocator.Error![]const u8 {
    const name = if (title) |t| project(t) else "this zone";
    return if (held)
        std.fmt.allocPrint(alloc, "Lostty zone: {s} is outside zone {s}, so this message was kept inside. " ++
            "If the owner presses Allow Once on the canvas, Lostty delivers it for you; don't resend.", .{ to, name })
    else
        std.fmt.allocPrint(alloc, "Lostty zone: {s} is outside zone {s}, so this message was kept inside. " ++
            "The owner can press Allow Once on the canvas, and you'll be told when you may retry.", .{ to, name });
}

/// The message kept inside, as the app reads `<PANE>.zone.held`.
pub const Held = struct {
    to: []const u8,
    from: ?[]const u8 = null,
    message: []const u8,
};

/// Another agent in the zone, and the feature it works on, if it's in one.
pub const Peer = struct {
    name: []const u8,
    feature: ?[]const u8 = null,
};

/// The zone's other agents, sorted by name, each once: sessions in a
/// member tmux session that aren't `session_id` or in tmux pane `pane`
/// (`%12`, as TMUX_PANE has it), with their session's feature.
pub fn others(
    alloc: Allocator,
    members: []const []const u8,
    features: ?std.json.ArrayHashMap([]const u8),
    agents: []const Agent,
    session_id: ?[]const u8,
    pane: ?[]const u8,
) Allocator.Error![]const Peer {
    var list: std.ArrayList(Peer) = .empty;
    for (agents) |agent| {
        if (!isMember(members, agent.tmux)) continue;
        if (session_id) |id| if (agent.sessionId) |s| if (std.mem.eql(u8, s, id)) continue;
        if (pane) |p| if (std.mem.endsWith(u8, agent.tmux.?, p)) continue;
        for (list.items) |n| {
            if (std.mem.eql(u8, n.name, agent.name)) break;
        } else {
            const tmux = agent.tmux.?;
            const session = tmux[0 .. std.mem.indexOfScalar(u8, tmux, ':') orelse tmux.len];
            try list.append(alloc, .{ .name = agent.name, .feature = if (features) |f| f.map.get(session) else null });
        }
    }
    std.mem.sort(Peer, list.items, {}, struct {
        fn lt(_: void, a: Peer, b: Peer) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lt);
    return list.items;
}

/// The brief's line naming the zone's other agents and their features;
/// null when none. With a feature known, how to pass its requests on.
pub fn othersLine(alloc: Allocator, list: []const Peer) Allocator.Error!?[]const u8 {
    if (list.len == 0) return null;
    var names: std.ArrayList([]const u8) = .empty;
    var any_feature = false;
    for (list) |peer| {
        if (peer.feature) |f| {
            any_feature = true;
            try names.append(alloc, try std.fmt.allocPrint(alloc, "{s} ({s})", .{ peer.name, f }));
        } else try names.append(alloc, peer.name);
    }
    const line = try std.fmt.allocPrint(alloc, "Other agents in this zone: {s}.", .{try std.mem.join(alloc, ", ", names.items)});
    if (!any_feature) return line;
    return try std.fmt.allocPrint(alloc, "{s}\nIf the owner asks for another agent's feature, don't start it: " ++
        "say whose it is, and on a yes send the request, word for word, to that agent with SendMessage.", .{line});
}

/// Whether a hook's input is for Claude Code's ListAgents.
pub fn isListAgents(root: std.json.Value) bool {
    return isText(root, "tool_name", "ListAgents");
}

/// What Claude hears after ListAgents in the zone `title`: ListAgents
/// lists every session on the Mac, so this names the zone's.
pub fn listAgentsNote(alloc: Allocator, title: []const u8, list: []const Peer) Allocator.Error![]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (list) |peer| try names.append(alloc, if (peer.feature) |f|
        try std.fmt.allocPrint(alloc, "{s} ({s})", .{ peer.name, f })
    else
        peer.name);
    const zone_agents = if (names.items.len == 0) "none besides you" else try std.mem.join(alloc, ", ", names.items);
    return std.fmt.allocPrint(alloc, "Your zone is {s}. ListAgents lists every Claude session on this Mac; " ++
        "the other agents in your zone are: {s}. When the owner asks about the other terminals or agents, " ++
        "answer about these, and mention the rest of that list only if asked.", .{ title, zone_agents });
}

/// Said at every start, in a zone or not: an agent that isn't told opens
/// the Mac's Terminal app, where the owner's canvas doesn't show it.
pub const in_lostty = "You are running in a Lostty terminal. To open a new terminal or start another agent session, " ++
    "use the lostty-open-terminal skill. Never open Terminal, iTerm or another terminal app: " ++
    "the owner can't see those on the canvas.";

/// Added to the brief of an agent that isn't Claude: a zone's brief is
/// written for Claude, whose messaging tools the others lack.
pub const no_messaging = "SendMessage and ListAgents are Claude's tools and aren't available to you. " ++
    "To pass something to another agent, ask the owner to pass it on.";

pub fn sessionId(root: std.json.Value) ?[]const u8 {
    if (root != .object) return null;
    const id = root.object.get("session_id") orelse return null;
    return if (id == .string) id.string else null;
}

const testing = std.testing;

const parseInput = @import("protocol.zig").parseInput;

test "claude zone: the file's brief, title and members" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const file = parse(a,
        \\{"start":"Lostty zone: Textberry (~/t).\nTextberry: an app","zone":"Textberry › Onboarding","folder":null,"members":["tb-1","tb-2"]}
    ).?;
    try testing.expectEqualStrings("Lostty zone: Textberry (~/t).\nTextberry: an app", file.start.?);
    try testing.expectEqualStrings("Textberry › Onboarding", file.zone.?);
    try testing.expectEqual(@as(usize, 2), file.members.?.len);
    try testing.expectEqualStrings("tb-2", file.members.?[1]);
    try testing.expect(file.folder == null);
    try testing.expectEqualStrings("/Users/me/t/onboarding", parse(a,
        \\{"folder":"/Users/me/t/onboarding"}
    ).?.folder.?);
    try testing.expect(parse(a,
        \\{"zone":"Textberry"}
    ).?.members == null);
    try testing.expect(parse(a,
        \\{"zone":"Textberry","members":[]}
    ).?.members == null);
    try testing.expect(parse(a,
        \\{"start":""}
    ).?.start == null);
    try testing.expectEqualStrings("Textberry tickets\nLogin\n  none", parse(a,
        \\{"zone":"Textberry","board":"Textberry tickets\nLogin\n  none"}
    ).?.board.?);
    try testing.expect(file.board == null);
    try testing.expect(file.claim == null);
    try testing.expectEqualStrings("When you start on a feature, run lostty +ticket working", parse(a,
        \\{"zone":"Textberry","claim":"When you start on a feature, run lostty +ticket working"}
    ).?.claim.?);
    try testing.expect(parse(a,
        \\{"start":7}
    ) == null);
    try testing.expect(parse(a, "not json") == null);
}

test "claude zone: which sources get the brief" {
    try testing.expect(briefsAt("startup"));
    try testing.expect(briefsAt("clear"));
    try testing.expect(briefsAt("compact"));
    try testing.expect(!briefsAt("resume"));
    try testing.expect(!briefsAt("fork"));
}

test "claude zone: a domain's project" {
    try testing.expectEqualStrings("Textberry", project("Textberry › Onboarding"));
    try testing.expectEqualStrings("Textberry", project("Textberry"));
}

test "claude zone: SendMessage's target without its ref" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("lostty-a9", sendTarget(parseInput(a,
        \\{"session_id":"s","hook_event_name":"PreToolUse","tool_name":"SendMessage","tool_input":{"to":"lostty-a9 [3fa9c1]","summary":"x","message":"y","type":"message","recipient":"lostty-a9 [3fa9c1]","recipient_kind":"name","content":"y"},"tool_use_id":"t"}
    )).?);
    try testing.expectEqualStrings("main", sendTarget(parseInput(a,
        \\{"hook_event_name":"PreToolUse","tool_name":"SendMessage","tool_input":{"recipient":"main"}}
    )).?);
    try testing.expect(sendTarget(parseInput(a,
        \\{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"to":"x"}}
    )) == null);
    try testing.expect(sendTarget(parseInput(a,
        \\{"hook_event_name":"PostToolUse","tool_name":"SendMessage","tool_input":{"to":"x"}}
    )) == null);
    try testing.expect(sendTarget(parseInput(a, "not json")) == null);
    // A name that isn't text names no one, whatever the other field says.
    try testing.expect(sendTarget(parseInput(a,
        \\{"hook_event_name":"PreToolUse","tool_name":"SendMessage","tool_input":{"to":7,"recipient":"main"}}
    )) == null);
    try testing.expectEqualStrings("main", sendTarget(parseInput(a,
        \\{"hook_event_name":"PreToolUse","tool_name":"SendMessage","tool_input":{"to":null,"recipient":"main"}}
    )).?);
    try testing.expectEqualStrings("name", target("name [3fa9c1]"));
    try testing.expectEqualStrings("name", target("name"));
    try testing.expectEqualStrings("a [b] c", target("a [b] c"));
    try testing.expectEqualStrings("[x]", target("[x]"));
}

test "claude zone: a session file's agent" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const agent = parseAgent(a,
        \\{"pid":98705,"sessionId":"abc","cwd":"/r","name":"zones-33","tmux":"zones-2:@12.%12","status":"busy"}
    ).?;
    try testing.expectEqualStrings("zones-33", agent.name);
    try testing.expectEqualStrings("zones-2:@12.%12", agent.tmux.?);
    try testing.expectEqualStrings("abc", agent.sessionId.?);
    try testing.expect(parseAgent(a,
        \\{"name":"solo"}
    ).?.tmux == null);
    try testing.expect(parseAgent(a,
        \\{"peerToken":"t","procStart":"x"}
    ) == null);
    try testing.expect(parseAgent(a,
        \\{"name":""}
    ) == null);
}

test "claude zone: a message stops at the zone's edge" {
    const members = [_][]const u8{ "tb-1", "tb-2" };
    const agents = [_]Agent{
        .{ .name = "inside", .tmux = "tb-2:@4.%4" },
        .{ .name = "outside", .tmux = "lostty:@2.%2" },
        .{ .name = "untmuxed" },
        .{ .name = "prefix", .tmux = "tb-10:@1.%1" },
        .{ .name = "other-repo", .tmux = "web:@5.%5", .cwd = "/web" },
        .{ .name = "same-repo", .tmux = "canvas:@3.%3", .cwd = "/repo/.claude/worktrees/canvas/macos" },
    };
    const repo = [_]peers.Worktree{
        .{ .path = "/repo", .head = "a" },
        .{ .path = "/repo/.claude/worktrees/canvas", .head = "b" },
    };
    try testing.expectEqual(Decision.allow, decide("inside", &members, &agents, &repo));
    try testing.expectEqual(Decision.deny, decide("outside", &members, &agents, &repo));
    try testing.expectEqual(Decision.deny, decide("untmuxed", &members, &agents, &repo));
    try testing.expectEqual(Decision.deny, decide("prefix", &members, &agents, &repo));
    try testing.expectEqual(Decision.deny, decide("other-repo", &members, &agents, &repo));
    try testing.expectEqual(Decision.allow, decide("same-repo", &members, &agents, &repo));
    try testing.expectEqual(Decision.deny, decide("same-repo", &members, &agents, &.{}));
    try testing.expectEqual(Decision.allow, decide("main", &members, &agents, &repo));
    try testing.expectEqual(Decision.allow, decide("a-subagent", &members, &agents, &repo));
}

test "claude zone: Allow Once names one target" {
    try testing.expect(allows("lostty-a9\n", "lostty-a9"));
    try testing.expect(!allows("lostty-a9", "lostty"));
    try testing.expect(!allows("", "lostty"));
}

test "claude zone: the deny names the target and the project" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings(
        "Lostty zone: lostty-a9 is outside zone Textberry, so this message was kept inside. " ++
            "The owner can press Allow Once on the canvas, and you'll be told when you may retry.",
        try denyReason(arena.allocator(), "lostty-a9", "Textberry › Onboarding", false),
    );
    try testing.expectEqualStrings(
        "Lostty zone: lostty-a9 is outside zone Textberry, so this message was kept inside. " ++
            "If the owner presses Allow Once on the canvas, Lostty delivers it for you; don't resend.",
        try denyReason(arena.allocator(), "lostty-a9", "Textberry › Onboarding", true),
    );
}

test "claude zone: the brief names the zone's other agents" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const members = [_][]const u8{ "tb-1", "tb-2", "tb-3" };
    const agents = [_]Agent{
        .{ .name = "tb-b", .tmux = "tb-2:@4.%4", .sessionId = "s2" },
        .{ .name = "me", .tmux = "tb-1:@3.%3", .sessionId = "s1" },
        .{ .name = "me-before-clear", .tmux = "tb-1:@3.%3", .sessionId = "s0" },
        .{ .name = "tb-a", .tmux = "tb-3:@5.%5", .sessionId = "s3" },
        .{ .name = "tb-a", .tmux = "tb-3:@5.%5", .sessionId = "s4" },
        .{ .name = "outside", .tmux = "lostty:@2.%2", .sessionId = "s5" },
    };
    const names = try others(a, &members, null, &agents, "s1", "%3");
    try testing.expectEqualStrings("Other agents in this zone: tb-a, tb-b.", (try othersLine(a, names)).?);
    try testing.expectEqual(@as(usize, 3), (try others(a, &members, null, &agents, "s1", null)).len);
    try testing.expect(try othersLine(a, try others(a, &.{"tb-1"}, null, &agents, "s1", "%3")) == null);
}

test "claude zone: the brief names each other agent's feature and how to pass a request on" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const file = parse(a,
        \\{"start":"Lostty zone: IDFK › Happybird.","members":["idfk","media-fix","notes"],"features":{"idfk":"Happybird","media-fix":"Karaoke"}}
    ).?;
    const agents = [_]Agent{
        .{ .name = "idfk-97", .tmux = "idfk:@1.%1", .sessionId = "s1" },
        .{ .name = "media-fix-02", .tmux = "media-fix:@2.%2", .sessionId = "s2" },
        .{ .name = "notes-4", .tmux = "notes:@3.%3", .sessionId = "s3" },
    };
    const line = (try othersLine(a, try others(a, file.members.?, file.features, &agents, "s1", "%1"))).?;
    try testing.expectEqualStrings("Other agents in this zone: media-fix-02 (Karaoke), notes-4.\n" ++
        "If the owner asks for another agent's feature, don't start it: say whose it is, " ++
        "and on a yes send the request, word for word, to that agent with SendMessage.", line);
}

test "claude zone: a hook's session id" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("s1", sessionId(parseInput(a,
        \\{"session_id":"s1","hook_event_name":"SessionStart","source":"startup"}
    )).?);
    try testing.expect(sessionId(parseInput(a, "{}")) == null);
}

test "zone: ListAgents names the zone's agents" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expect(isListAgents(parseInput(a, "{\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"ListAgents\"}")));
    try std.testing.expect(!isListAgents(parseInput(a, "{\"tool_name\":\"Read\"}")));
    const note = try listAgentsNote(a, "Lostty", &.{ .{ .name = "zones-7e" }, .{ .name = "media-fix-02", .feature = "Karaoke" } });
    try std.testing.expect(std.mem.indexOf(u8, note, "Your zone is Lostty.") != null);
    try std.testing.expect(std.mem.indexOf(u8, note, "are: zones-7e, media-fix-02 (Karaoke).") != null);
    try std.testing.expect(std.mem.indexOf(u8, try listAgentsNote(a, "Lostty", &.{}), "none besides you") != null);
}
