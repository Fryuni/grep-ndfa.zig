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

const MatchState = struct {
    const BitSet = std.bit_set.ArrayBitSet(usize, 1 << 16);

    activeStates: BitSet = BitSet.initEmpty(),
    pattern: Self,

    pub fn init(pattern: *const Self) MatchState {
        var ms = MatchState{
            .pattern = pattern.*,
        };
        ms.activeStates.set(Parser.STARTING_ID);
        ms.followEpsilon();
        return ms;
    }

    fn followEpsilon(self: *MatchState) void {
        var pendingStates = self.activeStates;
        var newStates = BitSet.initEmpty();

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
                    else => {},
                }
            }
        }

        self.activeStates = newStates;
    }

    fn consumeByte(self: *MatchState, byte: u8) void {
        var newStates = BitSet.initEmpty();
        var iter = self.activeStates.iterator(.{});
        while (iter.next()) |state_index| {
            const transitions = self.pattern.states[state_index];
            for (transitions) |transition| {
                switch (transition) {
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
                    .epsilon => {},
                }
            }
        }
        self.activeStates = newStates;
        self.followEpsilon();
    }

    fn consumeStr(self: *MatchState, s: []const u8) void {
        for (s) |b| {
            self.consumeByte(b);
        }
    }

    fn isAccepting(self: *MatchState) bool {
        return self.activeStates.isSet(Parser.ENDING_ID);
    }
};

pub fn matchStr(self: *const Self, str: []const u8) bool {
    var ms = MatchState.init(self);
    ms.consumeStr(str);
    return ms.isAccepting();
}

test "empty pattern matches any string" {
    const pattern = try parse(std.testing.allocator, "");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.matchStr(""));
    try std.testing.expect(pattern.matchStr("a"));
    try std.testing.expect(pattern.matchStr("abc"));
}

test "literal pattern matches exact string anywhere on input" {
    const pattern = try parse(std.testing.allocator, "abc");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.matchStr("abc"));
    try std.testing.expect(pattern.matchStr("xabc"));
    try std.testing.expect(pattern.matchStr("abcx"));
    try std.testing.expect(pattern.matchStr("xabcx"));
    try std.testing.expect(!pattern.matchStr("ab"));
    try std.testing.expect(!pattern.matchStr("a"));
    try std.testing.expect(!pattern.matchStr("bc"));
    try std.testing.expect(!pattern.matchStr(""));
}

test "digit pattern matches any digit" {
    const pattern = try parse(std.testing.allocator, "\\d");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.matchStr("0"));
    try std.testing.expect(pattern.matchStr("5"));
    try std.testing.expect(pattern.matchStr("9"));
    try std.testing.expect(pattern.matchStr("x0"));
    try std.testing.expect(pattern.matchStr("0x"));
    try std.testing.expect(pattern.matchStr("x0x"));
    try std.testing.expect(!pattern.matchStr(""));
    try std.testing.expect(!pattern.matchStr("a"));
    try std.testing.expect(!pattern.matchStr("x"));
    try std.testing.expect(!pattern.matchStr("xx"));
}

test "word pattern matches any word character" {
    const pattern = try parse(std.testing.allocator, "\\w");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.matchStr("a"));
    try std.testing.expect(pattern.matchStr("Z"));
    try std.testing.expect(pattern.matchStr("0"));
    try std.testing.expect(pattern.matchStr("_"));
    try std.testing.expect(pattern.matchStr("xA0_"));
    try std.testing.expect(!pattern.matchStr(""));
    try std.testing.expect(!pattern.matchStr(" "));
    try std.testing.expect(!pattern.matchStr("-"));
    try std.testing.expect(!pattern.matchStr("!"));
}

test "character group pattern matches any character in the group" {
    const pattern = try parse(std.testing.allocator, "^[abc]$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.matchStr("a"));
    try std.testing.expect(pattern.matchStr("b"));
    try std.testing.expect(pattern.matchStr("c"));
    try std.testing.expect(!pattern.matchStr(""));
    try std.testing.expect(!pattern.matchStr("ab"));
    try std.testing.expect(!pattern.matchStr("d"));
}

test "negated character group pattern matches any character not in the group" {
    const pattern = try parse(std.testing.allocator, "^[^abc]$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.matchStr("d"));
    try std.testing.expect(pattern.matchStr("x"));
    try std.testing.expect(pattern.matchStr("0"));
    try std.testing.expect(!pattern.matchStr(""));
    try std.testing.expect(!pattern.matchStr("ab"));
    try std.testing.expect(!pattern.matchStr("a"));
    try std.testing.expect(!pattern.matchStr("b"));
    try std.testing.expect(!pattern.matchStr("c"));
}

test "dot pattern matches any single character except newline" {
    const pattern = try parse(std.testing.allocator, "^.$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.matchStr("a"));
    try std.testing.expect(pattern.matchStr("Z"));
    try std.testing.expect(pattern.matchStr("0"));
    try std.testing.expect(pattern.matchStr("_"));
    try std.testing.expect(pattern.matchStr(" "));
    try std.testing.expect(pattern.matchStr("-"));
    try std.testing.expect(pattern.matchStr("!"));
    try std.testing.expect(!pattern.matchStr(""));
    try std.testing.expect(!pattern.matchStr("ab"));
    try std.testing.expect(!pattern.matchStr("\n"));
}

test "star quantifier matches zero or more of the preceding element" {
    const pattern = try parse(std.testing.allocator, "^a*b$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.matchStr("b"));
    try std.testing.expect(pattern.matchStr("ab"));
    try std.testing.expect(pattern.matchStr("aaab"));
    try std.testing.expect(!pattern.matchStr("a"));
    try std.testing.expect(!pattern.matchStr("aabx"));
    try std.testing.expect(!pattern.matchStr("xaaaab"));
    try std.testing.expect(!pattern.matchStr("x"));
    try std.testing.expect(!pattern.matchStr(""));
}

test "plus quantifier matches one or more of the preceding element" {
    const pattern = try parse(std.testing.allocator, "^a+b$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.matchStr("ab"));
    try std.testing.expect(pattern.matchStr("aaab"));
    try std.testing.expect(!pattern.matchStr("b"));
    try std.testing.expect(!pattern.matchStr("a"));
    try std.testing.expect(!pattern.matchStr("aabx"));
    try std.testing.expect(!pattern.matchStr("xaaaab"));
    try std.testing.expect(!pattern.matchStr("x"));
    try std.testing.expect(!pattern.matchStr(""));
}

test "question mark quantifier matches zero or one of the preceding element" {
    const pattern = try parse(std.testing.allocator, "^a?b$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.matchStr("b"));
    try std.testing.expect(pattern.matchStr("ab"));
    try std.testing.expect(!pattern.matchStr("a"));
    try std.testing.expect(!pattern.matchStr("aab"));
    try std.testing.expect(!pattern.matchStr("aabx"));
    try std.testing.expect(!pattern.matchStr("xaaaab"));
    try std.testing.expect(!pattern.matchStr("x"));
    try std.testing.expect(!pattern.matchStr(""));
}

test "repetition applies to groups" {
    const pattern = try parse(std.testing.allocator, "^(ab)+$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.matchStr("ab"));
    try std.testing.expect(pattern.matchStr("abab"));
    try std.testing.expect(pattern.matchStr("ababab"));
    try std.testing.expect(!pattern.matchStr(""));
    try std.testing.expect(!pattern.matchStr("a"));
    try std.testing.expect(!pattern.matchStr("b"));
    try std.testing.expect(!pattern.matchStr("aba"));
    try std.testing.expect(!pattern.matchStr("abba"));
}

test "alternation matches one of the alternatives" {
    const pattern = try parse(std.testing.allocator, "^(cat|dog|mouse)$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.matchStr("cat"));
    try std.testing.expect(pattern.matchStr("dog"));
    try std.testing.expect(pattern.matchStr("mouse"));
    try std.testing.expect(!pattern.matchStr(""));
    try std.testing.expect(!pattern.matchStr("cats"));
    try std.testing.expect(!pattern.matchStr("doggy"));
    try std.testing.expect(!pattern.matchStr("mice"));
    try std.testing.expect(!pattern.matchStr("elephant"));
}
