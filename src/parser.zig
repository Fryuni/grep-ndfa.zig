const std = @import("std");
const Alloc = std.mem.Allocator;
const Pattern = @import("./pattern.zig");

const Parser = @This();

pub const ID = u16;
pub const STARTING_ID: ID = 0;
pub const ENDING_ID: ID = 1;

alloc: Alloc,
statePairList: std.SegmentedList(Bounds, 8) = .{},
states: std.SegmentedList(State, 0) = .{},

anchorStart: bool = false,
anchorEnd: bool = false,

reader: std.io.Reader,

const Bounds = struct {
    previous: ?*State = null,
    current: *State,
    end: *State,
};

const State = struct {
    id: ID,
    transitions: std.ArrayList(Transition) = .empty,

    fn newTransition(self: *State, alloc: Alloc) Alloc.Error!*Transition {
        return try self.transitions.addOne(alloc);
    }

    fn newEpsilon(self: *State, alloc: Alloc, target: ID) Alloc.Error!void {
        try self.transitions.append(alloc, .{ .epsilon = target });
    }

    fn newBytes(self: *State, alloc: Alloc, target: ID, bytes: []const u8) Alloc.Error!void {
        var transition = try self.transitions.addOne(alloc);
        transition.set(target, bytes);
    }

    fn newRange(self: *State, alloc: Alloc, target: ID, low: u8, high: u8) Alloc.Error!void {
        var transition = try self.transitions.addOne(alloc);
        transition.setRange(target, low, high);
    }
};

pub const Transition = union(enum) {
    singleByte: struct { byte: u8, target: ID },
    multiByte: struct { bytes: std.bit_set.ArrayBitSet(usize, 256), target: ID },
    epsilon: ID,

    fn newEpsilon(target: ID) Transition {
        var transition: Transition = undefined;
        transition.setEpsilon(target);
        return transition;
    }

    fn newWithBytes(target: ID, bytes: []const u8) Transition {
        var transition: Transition = undefined;
        transition.set(target, bytes);
        return transition;
    }

    fn newWithRange(target: ID, low: u8, high: u8) Transition {
        var transition: Transition = undefined;
        transition.setRange(target, low, high);
        return transition;
    }

    fn setEpsilon(self: *Transition, target: ID) void {
        self.* = .{ .epsilon = target };
    }

    fn set(self: *Transition, target: ID, bytes: []const u8) void {
        if (bytes.len == 0) {
            self.* = .{ .epsilon = target };
        } else if (bytes.len == 1) {
            self.* = .{ .singleByte = .{ .byte = bytes[0], .target = target } };
        } else {
            var bitSet = std.StaticBitSet(256).initEmpty();
            for (bytes) |b| {
                bitSet.set(b);
            }
            self.* = .{ .multiByte = .{ .bytes = bitSet, .target = target } };
        }
    }

    fn setRange(self: *Transition, target: ID, low: u8, high: u8) void {
        std.debug.assert(low <= high);
        if (low == high) {
            self.* = .{ .singleByte = .{ .byte = low, .target = target } };
            return;
        }

        var bitSet = std.bit_set.ArrayBitSet(usize, 256).initEmpty();

        bitSet.setRangeValue(.{
            .start = @intCast(low),
            .end = @as(usize, @intCast(high)) + 1,
        }, true);

        self.* = .{ .multiByte = .{ .bytes = bitSet, .target = target } };
    }
};

fn init(alloc: Alloc, patternStr: []const u8) !Parser {
    var p = Parser{
        .alloc = alloc,
        .reader = std.io.Reader.fixed(patternStr),
    };
    try p.pushBounds();
    return p;
}

pub fn parsePattern(alloc: Alloc, patternStr: []const u8) !Pattern {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    var p = try Parser.init(arena.allocator(), patternStr);

    while (p.reader.bufferedLen() > 0) {
        try p.advanceByte();
    }

    if (!p.anchorStart) {
        // If the pattern is not anchored at the start, add a repeated match-all transition
        // at the beginning to allow for any leading characters.
        const state = p.states.uncheckedAt(@intCast(STARTING_ID));
        // Link to itself to match any leading characters.
        try state.newRange(p.alloc, STARTING_ID, 0, 255);
    }

    if (!p.anchorEnd) {
        // If the pattern is not anchored at the end, add a repeated match-all transition
        // at the end to allow for any trailing characters.
        const state = p.states.uncheckedAt(@intCast(ENDING_ID));
        // Link to itself to match any trailing characters.
        try state.newRange(p.alloc, ENDING_ID, 0, 255);
    }

    if (p.statePairList.count() != 1) {
        return error.UnbalancedPattern;
    }

    const finalBounds = p.statePairList.pop().?;

    std.debug.assert(finalBounds.end.id == 1);

    try finalBounds.current.newEpsilon(p.alloc, ENDING_ID);

    var stateTransitions = try alloc.alloc([]const Transition, p.states.count());
    var stateIterator = p.states.iterator(0);
    while (stateIterator.next()) |state| {
        const transitions = try alloc.alloc(Transition, state.transitions.items.len);
        @memcpy(transitions, state.transitions.items);
        stateTransitions[state.id] = transitions;
    }

    return .{
        .states = stateTransitions,
    };
}

fn advanceByte(self: *Parser) !void {
    const byte = try self.reader.takeByte();
    switch (byte) {
        '\\' => try self.advanceEscaped(),
        '^' => {
            if (self.statePairList.at(0).current.id == STARTING_ID) {
                self.anchorStart = true;
                return;
            } else {
                return error.MisplacedAnchor;
            }
        },
        '$' => {
            if (self.reader.bufferedLen() == 0) {
                self.anchorEnd = true;
                return;
            } else {
                return error.MisplacedAnchor;
            }
        },
        else => try self.addMatchBytes(&.{byte}),
    }
}

fn advanceEscaped(self: *Parser) !void {
    const next_byte = self.reader.takeByte() catch return error.InvalidEscape;
    switch (next_byte) {
        'd' => try self.addMatchRange('0', '9'),
        else => |byte| try self.addMatchBytes(&.{byte}),
    }
}

fn addMatchRange(self: *Parser, low: u8, high: u8) !void {
    const bounds = self.currentBounds();
    const state = try self.newState();
    try bounds.current.newRange(self.alloc, state.id, low, high);
    self.advanceState(state);
}

fn addMatchBytes(self: *Parser, bytes: []const u8) !void {
    const bounds = self.currentBounds();
    const state = try self.newState();
    try bounds.current.newBytes(self.alloc, state.id, bytes);
    self.advanceState(state);
}

fn repeatZeroOrMore(self: *Parser) !void {
    const bounds = self.currentBounds();
    const previous = bounds.previous orelse return error.InvalidRepetPoint;
    const current = bounds.current;
    const loopPoint = try self.newState();

    // Transition from current to previous, forming the loop
    try bounds.current.newEpsilon(self.alloc, previous.id);

    // Transition from previous to loop point, to allow zero repetitions
    try previous.newEpsilon(self.alloc, loopPoint.id);

    // Transition from current to loop point, to allow exiting the loop
    try current.newEpsilon(self.alloc, loopPoint.id);

    bounds.previous = null;
    bounds.current = loopPoint;
}

fn currentBounds(self: *Parser) *Bounds {
    std.debug.assert(self.statePairList.count() > 0);
    return self.statePairList.uncheckedAt(self.statePairList.count() - 1);
}

fn advanceState(self: *Parser, state: *State) void {
    const bounds = self.currentBounds();
    bounds.previous = bounds.current;
    bounds.current = state;
}

fn pushBounds(self: *Parser) !void {
    try self.statePairList.append(self.alloc, .{
        .previous = null,
        .current = try self.newState(),
        .end = try self.newState(),
    });
}

fn popBounds(self: *Parser) !Bounds {
    const bounds = self.statePairList.pop() orelse return error.UnbalancedPattern;
    try bounds.current.newEpsilon(self.alloc, bounds.end.id);
    if (self.statePairList.count() > 0) {
        self.advanceState(bounds.end);
    }
    return bounds;
}

fn newState(self: *Parser) error{OutOfMemory}!*State {
    const newId = self.states.count();
    const state = try self.states.addOne(self.alloc);
    state.* = .{ .id = @intCast(newId) };
    return state;
}

test "empty pattern" {
    const pattern = try parsePattern(std.testing.allocator, "");
    defer pattern.deinit(std.testing.allocator);

    const expectedState: []const []const Transition = &.{
        &.{
            Transition.newWithRange(0, 0, 255),
            Transition.newEpsilon(1),
        },
        &.{Transition.newWithRange(1, 0, 255)},
    };

    try std.testing.expectEqualDeep(expectedState, pattern.states);
}

test "invalid escape" {
    const result = parsePattern(std.testing.allocator, "\\");
    try std.testing.expectError(error.InvalidEscape, result);
}

test "single byte pattern" {
    const pattern = try parsePattern(std.testing.allocator, "a");
    defer pattern.deinit(std.testing.allocator);

    const expectedState: []const []const Transition = &.{
        &.{
            Transition.newWithBytes(2, "a"),
            Transition.newWithRange(0, 0, 255),
        },
        &.{Transition.newWithRange(1, 0, 255)},
        &.{
            Transition.newEpsilon(1),
        },
    };

    try std.testing.expectEqualDeep(expectedState, pattern.states);
}

test "digit pattern" {
    const pattern = try parsePattern(std.testing.allocator, "\\d");
    defer pattern.deinit(std.testing.allocator);

    const expectedState: []const []const Transition = &.{
        &.{
            Transition.newWithRange(2, '0', '9'),
            Transition.newWithRange(0, 0, 255),
        },
        &.{Transition.newWithRange(1, 0, 255)},
        &.{Transition.newEpsilon(1)},
    };

    try std.testing.expectEqualDeep(expectedState, pattern.states);
}

test "anchored digit pattern" {
    const pattern = try parsePattern(std.testing.allocator, "^\\d$");
    defer pattern.deinit(std.testing.allocator);

    const expectedState: []const []const Transition = &.{
        &.{
            Transition.newWithRange(2, '0', '9'),
        },
        &.{},
        &.{Transition.newEpsilon(1)},
    };

    try std.testing.expectEqualDeep(expectedState, pattern.states);
}
