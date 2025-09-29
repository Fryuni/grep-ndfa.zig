const std = @import("std");
const Alloc = std.mem.Allocator;

const Parser = @import("./parser.zig");

const Self = @This();

states: []const []const Parser.Transition,

pub fn deinit(self: *const Self, alloc: Alloc) void {
    for (self.states) |transitions| {
        alloc.free(transitions);
    }
    alloc.free(self.states);
}

pub fn parse(alloc: Alloc, patternStr: []const u8) !Self {
    return Parser.parsePattern(alloc, patternStr);
}

const Matcher = struct {
    const BitSet = std.bit_set.ArrayBitSet(usize, 1 << 16);

    const MAX_GROUPS = 16;
    const Group = union(enum) {
        unused,
        open: usize,
        complete: [2]usize,
    };
    const SequenceMatch = struct {
        endPos: usize,
        state: usize,
    };
    const Result = struct {
        groups: [MAX_GROUPS]?[]const u8 = [_]?[]const u8{null} ** MAX_GROUPS,

        pub fn group(self: *const Result, n: usize) ?[]const u8 {
            if (n >= MAX_GROUPS) return null;
            return self.groups[n];
        }
    };

    activeStates: BitSet = BitSet.initEmpty(),
    groups: [MAX_GROUPS]Group = [_]Group{.unused} ** MAX_GROUPS,
    sequences: [MAX_GROUPS]SequenceMatch = [_]SequenceMatch{.{ .endPos = 0, .state = 0 }} ** MAX_GROUPS,
    fullStr: []const u8,
    pattern: Self,

    pub fn init(pattern: *const Self, str: []const u8) Matcher {
        var ms = Matcher{
            .pattern = pattern.*,
            .fullStr = str,
        };
        ms.activeStates.set(Parser.STARTING_ID);
        return ms;
    }

    fn followEpsilon(self: *Matcher, pos: usize) void {
        var pendingStates = self.activeStates;
        var newStates = BitSet.initEmpty();

        for (self.sequences, 0..) |seq, idx| {
            if (seq.state != 0 and seq.endPos == pos) {
                pendingStates.set(seq.state);
                self.sequences[idx] = .{ .endPos = 0, .state = 0 };
            }
        }

        while (pendingStates.count() > 0) {
            const state_index = pendingStates.findFirstSet().?;
            pendingStates.unset(state_index);
            if (newStates.isSet(state_index)) continue;

            newStates.set(state_index);
            const transitions = self.pattern.states[state_index];
            for (transitions) |transition| {
                switch (transition) {
                    .epsilon => |target| {
                        if (!newStates.isSet(target)) {
                            pendingStates.set(target);
                        }
                    },
                    .startGroup => |t| {
                        pendingStates.set(t.target);
                        if (t.group_id < MAX_GROUPS) {
                            switch (self.groups[t.group_id]) {
                                .unused => {
                                    self.groups[t.group_id] = .{ .open = pos };
                                },
                                .open => {},
                                .complete => {},
                            }
                        }
                    },
                    .endGroup => |t| {
                        pendingStates.set(t.target);
                        if (t.group_id < MAX_GROUPS) {
                            switch (self.groups[t.group_id]) {
                                .unused => {},
                                .open => |start| {
                                    self.groups[t.group_id] = .{ .complete = .{ start, pos } };
                                },
                                .complete => |bounds| {
                                    self.groups[t.group_id] = .{ .complete = .{ bounds[0], pos } };
                                },
                            }
                        }
                    },
                    .backreference => {},
                    .always => {},
                    .singleByte => {},
                    .multiByte => {},
                }
            }
        }

        self.activeStates = newStates;
    }

    fn consumeByte(self: *Matcher, byte: u8, pos: usize) void {
        var newStates = BitSet.initEmpty();
        var iter = self.activeStates.iterator(.{});
        while (iter.next()) |state_index| {
            const transitions = self.pattern.states[state_index];
            for (transitions) |transition| {
                switch (transition) {
                    .always => |target| newStates.set(target),
                    .singleByte => |t| {
                        if (t.byte == byte) {
                            newStates.set(t.target);
                        }
                    },
                    .multiByte => |t| {
                        if (t.bytes.isSet(byte)) {
                            newStates.set(t.target);
                        }
                    },
                    .backreference => |t| {
                        if (t.group_id >= MAX_GROUPS) continue;
                        switch (self.groups[t.group_id]) {
                            .complete => |bounds| {
                                const group = self.fullStr[bounds[0]..bounds[1]];
                                if (!std.mem.startsWith(u8, self.fullStr[pos..], group)) continue;

                                for (self.sequences, 0..) |seq, idx| {
                                    if (seq.state == 0) {
                                        self.sequences[idx] = .{
                                            .endPos = pos + group.len,
                                            .state = t.target,
                                        };
                                        break;
                                    }
                                }
                            },
                            else => {},
                        }
                    },
                    .startGroup => {},
                    .endGroup => {},
                    .epsilon => {},
                }
            }
        }
        self.activeStates = newStates;
        self.followEpsilon(pos + 1);
    }

    fn process(self: *Matcher) void {
        self.followEpsilon(0);
        for (self.fullStr, 0..) |byte, idx| {
            self.consumeByte(byte, idx);
        }
    }

    fn isAccepting(self: *Matcher) bool {
        return self.activeStates.isSet(Parser.ENDING_ID);
    }

    fn getResult(self: *Matcher) ?Result {
        if (!self.isAccepting()) return null;

        var res: Result = .{};

        for (self.groups, 0..) |group, idx| {
            switch (group) {
                .complete => |bounds| {
                    res.groups[idx] = self.fullStr[bounds[0]..bounds[1]];
                },
                else => {},
            }
        }

        return res;
    }
};

pub fn testStr(self: *const Self, str: []const u8) bool {
    var ms = Matcher.init(self, str);
    ms.process();
    return ms.isAccepting();
}

pub fn matchStr(self: *const Self, str: []const u8) ?Matcher.Result {
    var ms = Matcher.init(self, str);
    ms.process();
    return ms.getResult();
}

test "empty pattern matches any string" {
    const pattern = try parse(std.testing.allocator, "");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr(""));
    try std.testing.expect(pattern.testStr("a"));
    try std.testing.expect(pattern.testStr("abc"));
}

test "literal pattern matches exact string anywhere on input" {
    const pattern = try parse(std.testing.allocator, "abc");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr("abc"));
    try std.testing.expect(pattern.testStr("xabc"));
    try std.testing.expect(pattern.testStr("abcx"));
    try std.testing.expect(pattern.testStr("xabcx"));
    try std.testing.expect(!pattern.testStr("ab"));
    try std.testing.expect(!pattern.testStr("a"));
    try std.testing.expect(!pattern.testStr("bc"));
    try std.testing.expect(!pattern.testStr(""));
}

test "digit pattern matches any digit" {
    const pattern = try parse(std.testing.allocator, "\\d");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr("0"));
    try std.testing.expect(pattern.testStr("5"));
    try std.testing.expect(pattern.testStr("9"));
    try std.testing.expect(pattern.testStr("x0"));
    try std.testing.expect(pattern.testStr("0x"));
    try std.testing.expect(pattern.testStr("x0x"));
    try std.testing.expect(!pattern.testStr(""));
    try std.testing.expect(!pattern.testStr("a"));
    try std.testing.expect(!pattern.testStr("x"));
    try std.testing.expect(!pattern.testStr("xx"));
}

test "word pattern matches any word character" {
    const pattern = try parse(std.testing.allocator, "\\w");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr("a"));
    try std.testing.expect(pattern.testStr("Z"));
    try std.testing.expect(pattern.testStr("0"));
    try std.testing.expect(pattern.testStr("_"));
    try std.testing.expect(pattern.testStr("xA0_"));
    try std.testing.expect(!pattern.testStr(""));
    try std.testing.expect(!pattern.testStr(" "));
    try std.testing.expect(!pattern.testStr("-"));
    try std.testing.expect(!pattern.testStr("!"));
}

test "character group pattern matches any character in the group" {
    const pattern = try parse(std.testing.allocator, "^[abc]$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr("a"));
    try std.testing.expect(pattern.testStr("b"));
    try std.testing.expect(pattern.testStr("c"));
    try std.testing.expect(!pattern.testStr(""));
    try std.testing.expect(!pattern.testStr("ab"));
    try std.testing.expect(!pattern.testStr("d"));
}

test "negated character group pattern matches any character not in the group" {
    const pattern = try parse(std.testing.allocator, "^[^abc]$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr("d"));
    try std.testing.expect(pattern.testStr("x"));
    try std.testing.expect(pattern.testStr("0"));
    try std.testing.expect(!pattern.testStr(""));
    try std.testing.expect(!pattern.testStr("ab"));
    try std.testing.expect(!pattern.testStr("a"));
    try std.testing.expect(!pattern.testStr("b"));
    try std.testing.expect(!pattern.testStr("c"));
}

test "dot pattern matches any single character except newline" {
    const pattern = try parse(std.testing.allocator, "^.$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr("a"));
    try std.testing.expect(pattern.testStr("Z"));
    try std.testing.expect(pattern.testStr("0"));
    try std.testing.expect(pattern.testStr("_"));
    try std.testing.expect(pattern.testStr(" "));
    try std.testing.expect(pattern.testStr("-"));
    try std.testing.expect(pattern.testStr("!"));
    try std.testing.expect(!pattern.testStr(""));
    try std.testing.expect(!pattern.testStr("ab"));
    try std.testing.expect(!pattern.testStr("\n"));
}

test "star quantifier matches zero or more of the preceding element" {
    const pattern = try parse(std.testing.allocator, "^a*b$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr("b"));
    try std.testing.expect(pattern.testStr("ab"));
    try std.testing.expect(pattern.testStr("aaab"));
    try std.testing.expect(!pattern.testStr("a"));
    try std.testing.expect(!pattern.testStr("aabx"));
    try std.testing.expect(!pattern.testStr("xaaaab"));
    try std.testing.expect(!pattern.testStr("x"));
    try std.testing.expect(!pattern.testStr(""));
}

test "plus quantifier matches one or more of the preceding element" {
    const pattern = try parse(std.testing.allocator, "^a+b$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr("ab"));
    try std.testing.expect(pattern.testStr("aaab"));
    try std.testing.expect(!pattern.testStr("b"));
    try std.testing.expect(!pattern.testStr("a"));
    try std.testing.expect(!pattern.testStr("aabx"));
    try std.testing.expect(!pattern.testStr("xaaaab"));
    try std.testing.expect(!pattern.testStr("x"));
    try std.testing.expect(!pattern.testStr(""));
}

test "question mark quantifier matches zero or one of the preceding element" {
    const pattern = try parse(std.testing.allocator, "^a?b$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr("b"));
    try std.testing.expect(pattern.testStr("ab"));
    try std.testing.expect(!pattern.testStr("a"));
    try std.testing.expect(!pattern.testStr("aab"));
    try std.testing.expect(!pattern.testStr("aabx"));
    try std.testing.expect(!pattern.testStr("xaaaab"));
    try std.testing.expect(!pattern.testStr("x"));
    try std.testing.expect(!pattern.testStr(""));
}

test "repetition applies to groups" {
    const pattern = try parse(std.testing.allocator, "^(ab)+$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr("ab"));
    try std.testing.expect(pattern.testStr("abab"));
    try std.testing.expect(pattern.testStr("ababab"));
    try std.testing.expect(!pattern.testStr(""));
    try std.testing.expect(!pattern.testStr("a"));
    try std.testing.expect(!pattern.testStr("b"));
    try std.testing.expect(!pattern.testStr("aba"));
    try std.testing.expect(!pattern.testStr("abba"));
}

test "alternation matches one of the alternatives" {
    const pattern = try parse(std.testing.allocator, "^(cat|dog|mouse)$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr("cat"));
    try std.testing.expect(pattern.testStr("dog"));
    try std.testing.expect(pattern.testStr("mouse"));
    try std.testing.expect(!pattern.testStr(""));
    try std.testing.expect(!pattern.testStr("cats"));
    try std.testing.expect(!pattern.testStr("doggy"));
    try std.testing.expect(!pattern.testStr("mice"));
    try std.testing.expect(!pattern.testStr("elephant"));
}

test "group extraction" {
    const pattern = try parse(std.testing.allocator, "^(\\w+) (\\d+)$");
    defer pattern.deinit(std.testing.allocator);

    const result = pattern.matchStr("Alice 123").?;
    try std.testing.expectEqualStrings("Alice 123", result.group(0).?);
    try std.testing.expectEqualStrings("Alice", result.group(1).?);
    try std.testing.expectEqualStrings("123", result.group(2).?);
}

test "backreference" {
    const pattern = try parse(std.testing.allocator, "^(\\w+)(?: \\1)+$");
    defer pattern.deinit(std.testing.allocator);

    const result = pattern.matchStr("hello hello").?;
    try std.testing.expectEqualStrings("hello hello", result.group(0).?);
    try std.testing.expectEqualStrings("hello", result.group(1).?);

    try std.testing.expect(pattern.testStr("hello hello"));
    try std.testing.expect(pattern.testStr("banana banana banana"));
    try std.testing.expect(!pattern.testStr("hello world"));
    try std.testing.expect(!pattern.testStr("hello"));
}
