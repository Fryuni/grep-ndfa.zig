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
group_counter: ID = 0,
reference_counter: ID = 0,
anchorEnd: bool = false,

parsingMode: union(enum) {
    Normal,
    CharacterGroup: struct {
        bytes: *ByteMatchSet,
        invert: bool = false,
    },
} = .Normal,

reader: std.io.Reader,

const Bounds = struct {
    group_id: ?ID = null,
    previous: ?*State = null,
    current: *State,
    end: *State,
};

const Range = struct {
    low: u8,
    high: u8,
};

const ByteMatchSet = std.bit_set.ArrayBitSet(usize, 256);

const State = struct {
    id: ID,
    transitions: std.ArrayList(Transition) = .empty,

    fn newTransition(self: *State, alloc: Alloc) Alloc.Error!*Transition {
        return try self.transitions.addOne(alloc);
    }

    fn newEpsilon(self: *State, alloc: Alloc, target: ID) Alloc.Error!void {
        try self.transitions.append(alloc, .{ .epsilon = target });
    }

    fn newStartGroup(self: *State, alloc: Alloc, target: ID, group_id: ID) Alloc.Error!void {
        var transition = try self.transitions.addOne(alloc);
        transition.setStartGroup(target, group_id);
    }

    fn newEndGroup(self: *State, alloc: Alloc, target: ID, group_id: ID) Alloc.Error!void {
        var transition = try self.transitions.addOne(alloc);
        transition.setEndGroup(target, group_id);
    }

    fn newBackreference(self: *State, alloc: Alloc, options: @FieldType(Transition, "backreference")) Alloc.Error!void {
        var transition = try self.transitions.addOne(alloc);
        transition.setBackreference(options);
    }

    fn newAlways(self: *State, alloc: Alloc, target: ID) Alloc.Error!void {
        var transition = try self.transitions.addOne(alloc);
        transition.setAlways(target);
    }

    fn newBytes(self: *State, alloc: Alloc, target: ID, bytes: []const u8) Alloc.Error!*Transition {
        var transition = try self.transitions.addOne(alloc);
        transition.set(target, bytes);
        return transition;
    }

    fn newRanges(self: *State, alloc: Alloc, target: ID, range: []const Range) Alloc.Error!*Transition {
        var transition = try self.transitions.addOne(alloc);
        transition.setRanges(target, range);
        return transition;
    }
};

const Direction = enum { forward, backward };

pub const Transition = union(enum) {
    always: ID,
    singleByte: struct { byte: u8, target: ID },
    multiByte: struct { bytes: ByteMatchSet, target: ID },
    startGroup: struct { target: ID, group_id: ID },
    endGroup: struct { target: ID, group_id: ID },
    backreference: struct {
        target: ID,
        group_id: ID,
        reference: ID,
    },
    epsilon: ID,

    fn newEpsilon(target: ID) Transition {
        var transition: Transition = undefined;
        transition.setEpsilon(target);
        return transition;
    }

    fn newStartGroup(target: ID, group_id: ID) Transition {
        var transition: Transition = undefined;
        transition.setStartGroup(target, group_id);
        return transition;
    }

    fn newEndGroup(target: ID, group_id: ID) Transition {
        var transition: Transition = undefined;
        transition.setEndGroup(target, group_id);
        return transition;
    }

    fn newBackreference(options: @FieldType(Transition, "backreference")) Transition {
        var transition: Transition = undefined;
        transition.setBackreference(options);
        return transition;
    }

    fn newAlways(target: ID) Transition {
        var transition: Transition = undefined;
        transition.setAlways(target);
        return transition;
    }

    fn newWithBytes(target: ID, bytes: []const u8) Transition {
        var transition: Transition = undefined;
        transition.set(target, bytes);
        return transition;
    }

    fn newWithRanges(target: ID, ranges: []const Range) Transition {
        var transition: Transition = undefined;
        transition.setRanges(target, ranges);
        return transition;
    }

    fn newWithRange(target: ID, low: u8, high: u8) Transition {
        return Transition.newWithRanges(target, &.{.{ .low = low, .high = high }});
    }

    fn setEpsilon(self: *Transition, target: ID) void {
        self.* = .{ .epsilon = target };
    }

    fn setStartGroup(self: *Transition, target: ID, group_id: ID) void {
        self.* = .{ .startGroup = .{ .target = target, .group_id = group_id } };
    }

    fn setEndGroup(self: *Transition, target: ID, group_id: ID) void {
        self.* = .{ .endGroup = .{ .target = target, .group_id = group_id } };
    }

    fn setBackreference(self: *Transition, options: @FieldType(Transition, "backreference")) void {
        self.* = .{ .backreference = options };
    }

    fn setAlways(self: *Transition, target: ID) void {
        self.* = .{ .always = target };
    }

    fn set(self: *Transition, target: ID, bytes: []const u8) void {
        std.debug.assert(bytes.len > 0);
        if (bytes.len == 1) {
            self.* = .{ .singleByte = .{ .byte = bytes[0], .target = target } };
        } else {
            var bitSet = ByteMatchSet.initEmpty();
            for (bytes) |b| {
                bitSet.set(b);
            }
            self.* = .{ .multiByte = .{ .bytes = bitSet, .target = target } };
        }
    }

    fn setRanges(self: *Transition, target: ID, ranges: []const Range) void {
        if (ranges.len == 0 and ranges[0].low == ranges[0].high) {
            const low = ranges[0].low;
            self.* = .{ .singleByte = .{ .byte = low, .target = target } };
            return;
        }

        var bitSet = ByteMatchSet.initEmpty();

        for (ranges) |r| {
            std.debug.assert(r.low <= r.high);
            bitSet.setRangeValue(.{
                .start = @intCast(r.low),
                .end = @as(usize, @intCast(r.high)) + 1,
            }, true);
        }

        self.* = .{ .multiByte = .{ .bytes = bitSet, .target = target } };
    }

    fn setEmptyRange(self: *Transition, target: ID) void {
        const bitSet = ByteMatchSet.initEmpty();
        self.* = .{ .multiByte = .{ .bytes = bitSet, .target = target } };
    }

    fn flip(self: *Transition) void {
        switch (self.*) {
            .singleByte => |t| {
                var bitSet = ByteMatchSet.initEmpty();
                bitSet.set(t.byte);
                bitSet.toggleAll();
                self.* = .{ .multiByte = .{ .bytes = bitSet, .target = t.target } };
            },
            .multiByte => |*t| {
                t.bytes.toggleAll();
            },
            .always => unreachable,
            .startGroup => unreachable,
            .endGroup => unreachable,
            .backreference => unreachable,
            .epsilon => unreachable,
        }
    }
};

pub fn parsePattern(alloc: Alloc, patternStr: []const u8) !Pattern {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    var p = Parser{
        .alloc = arena.allocator(),
        .reader = std.io.Reader.fixed(patternStr),
    };
    _ = try p.pushBounds(.capture);

    if ((p.reader.peekByte() catch ' ') != '^') {
        // If the pattern is not anchored at the start, add a repeated match-all transition
        // at the beginning to allow for any leading characters.
        const state = p.states.uncheckedAt(@intCast(STARTING_ID));
        // Link to itself to match any leading characters.
        _ = try state.newAlways(p.alloc, STARTING_ID);
    } else {
        p.reader.toss(1);
    }

    while (p.reader.bufferedLen() > 0) {
        try p.advanceByte();
    }

    if (p.parsingMode != .Normal or p.statePairList.count() != 1) {
        return error.UnbalancedPattern;
    }

    if (!p.anchorEnd) {
        // If the pattern is not anchored at the end, add a repeated match-all transition
        // at the end to allow for any trailing characters.
        const state = p.states.uncheckedAt(@intCast(ENDING_ID));
        // Link to itself to match any trailing characters.
        _ = try state.newAlways(p.alloc, ENDING_ID);
    }

    const finalBounds = try p.popBounds();
    std.debug.assert(finalBounds.end.id == ENDING_ID);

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
    if (byte == '\\') {
        return self.advanceEscaped();
    }

    switch (self.parsingMode) {
        .CharacterGroup => |payload| {
            if (byte != ']') {
                try self.addMatchBytes(true, &.{byte});
                return;
            }
            if (payload.invert) {
                payload.bytes.toggleAll();
            }
            self.parsingMode = .Normal;
            return;
        },
        .Normal => {}, // Continue below
    }

    switch (byte) {
        '^' => {
            return error.MisplacedAnchor;
        },
        '$' => {
            if (self.reader.bufferedLen() == 0) {
                self.anchorEnd = true;
                return;
            } else {
                return error.MisplacedAnchor;
            }
        },
        '[' => {
            const bounds = self.currentBounds();
            const state = try self.newState();
            const transition = try bounds.current.newTransition(self.alloc);
            transition.setEmptyRange(state.id);
            try self.advanceState(state);

            const bitSet = &transition.multiByte.bytes;
            const next_byte = self.reader.peekByte() catch ' ';
            self.parsingMode = .{ .CharacterGroup = .{
                .bytes = bitSet,
            } };
            if (next_byte == '^') {
                self.parsingMode.CharacterGroup.invert = true;
            }
        },
        '.' => try self.addMatchBytes(false, &.{'\n'}),
        '*' => try self.repeatZeroOrMore(),
        '+' => try self.repeatOneOrMore(),
        '?' => try self.repeatZeroOrOne(),
        '(' => {
            if (std.mem.eql(u8, self.reader.peek(2) catch "", "?:")) {
                self.reader.toss(2);
                _ = try self.pushBounds(.no_capture);
            } else {
                _ = try self.pushBounds(.capture);
            }
        },
        ')' => {
            _ = try self.popBounds();
        },
        '|' => try self.alternateInBounds(),
        else => try self.addMatchBytes(true, &.{byte}),
    }
}

fn advanceEscaped(self: *Parser) !void {
    const next_byte = self.reader.takeByte() catch return error.InvalidEscape;
    switch (next_byte) {
        'd' => try self.addMatchRanges(true, &.{.{ .low = '0', .high = '9' }}),
        'D' => try self.addMatchRanges(false, &.{.{ .low = '0', .high = '9' }}),
        'w' => try self.addMatchRanges(true, &.{
            .{ .low = 'A', .high = 'Z' },
            .{ .low = 'a', .high = 'z' },
            .{ .low = '0', .high = '9' },
            .{ .low = '_', .high = '_' },
        }),
        'W' => try self.addMatchRanges(true, &.{
            .{ .low = 'A', .high = 'Z' },
            .{ .low = 'a', .high = 'z' },
            .{ .low = '0', .high = '9' },
            .{ .low = '_', .high = '_' },
        }),
        's' => try self.addMatchBytes(true, &.{ ' ', '\t', '\n', '\r' }),
        'S' => try self.addMatchBytes(false, &.{ ' ', '\t', '\n', '\r' }),
        't' => try self.addMatchBytes(true, &.{'\t'}),
        'n' => try self.addMatchBytes(true, &.{'\n'}),
        'r' => try self.addMatchBytes(true, &.{'\r'}),
        '1'...'9' => {
            const bounds = self.currentBounds();
            const state = try self.newState();
            _ = try bounds.current.newBackreference(self.alloc, .{
                .target = state.id,
                .group_id = @intCast(next_byte - '0'),
                .reference = self.reference_counter,
            });
            self.reference_counter += 1;
            try self.advanceState(state);
        },
        else => |byte| try self.addMatchBytes(true, &.{byte}),
    }
}

fn addMatchRanges(self: *Parser, positive_match: bool, ranges: []const Range) !void {
    switch (self.parsingMode) {
        .CharacterGroup => |payload| {
            var local_mask = ByteMatchSet.initEmpty();
            for (ranges) |r| {
                local_mask.setRangeValue(.{
                    .start = @intCast(r.low),
                    .end = @as(usize, @intCast(r.high)) + 1,
                }, true);
            }
            if (!positive_match) {
                local_mask.toggleAll();
            }
            payload.bytes.setUnion(local_mask);
        },
        .Normal => {
            const bounds = self.currentBounds();
            const state = try self.newState();
            var transition = try bounds.current.newRanges(self.alloc, state.id, ranges);
            if (!positive_match) {
                transition.flip();
            }
            try self.advanceState(state);
        },
    }
}

fn addMatchBytes(self: *Parser, positive_match: bool, bytes: []const u8) !void {
    switch (self.parsingMode) {
        .CharacterGroup => |payload| {
            var local_mask = ByteMatchSet.initEmpty();
            for (bytes) |r| {
                local_mask.set(r);
            }
            if (!positive_match) {
                local_mask.toggleAll();
            }
            payload.bytes.setUnion(local_mask);
        },
        .Normal => {
            const bounds = self.currentBounds();
            const state = try self.newState();
            var transition = try bounds.current.newBytes(self.alloc, state.id, bytes);
            if (!positive_match) {
                transition.flip();
            }
            try self.advanceState(state);
        },
    }
}

fn repeatZeroOrMore(self: *Parser) !void {
    const bounds = self.currentBounds();
    const previous = bounds.previous orelse return error.InvalidRepeatPoint;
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

fn repeatOneOrMore(self: *Parser) !void {
    const bounds = self.currentBounds();
    const previous = bounds.previous orelse return error.InvalidRepeatPoint;

    // Transition from current to previous, forming the loop
    try bounds.current.newEpsilon(self.alloc, previous.id);

    bounds.previous = null;
}

fn repeatZeroOrOne(self: *Parser) !void {
    const bounds = self.currentBounds();
    const previous = bounds.previous orelse return error.InvalidRepeatPoint;
    const current = bounds.current;

    // Transition from previous to current, allowing skipping the match
    try previous.newEpsilon(self.alloc, current.id);

    bounds.previous = null;
}

fn currentBounds(self: *Parser) *Bounds {
    std.debug.assert(self.statePairList.count() > 0);
    return self.statePairList.uncheckedAt(self.statePairList.count() - 1);
}

fn parentBounds(self: *Parser) ?*Bounds {
    if (self.statePairList.count() < 2) return null;
    return self.statePairList.uncheckedAt(self.statePairList.count() - 2);
}

fn advanceState(self: *Parser, state: *State) error{UnbalancedPattern}!void {
    if (self.parsingMode != .Normal) {
        return error.UnbalancedPattern;
    }
    const bounds = self.currentBounds();
    bounds.previous = bounds.current;
    bounds.current = state;
}

fn pushBounds(self: *Parser, mode: enum { capture, no_capture }) !*Bounds {
    const current = if (self.statePairList.count() == 0)
        try self.newState()
    else
        self.currentBounds().current;

    const bounds = try self.statePairList.addOne(self.alloc);
    bounds.* = .{
        .previous = null,
        .current = current,
        .end = try self.newState(),
    };

    if (mode == .capture) {
        const group_id = self.group_counter;
        bounds.group_id = group_id;
        self.group_counter += 1;

        const groupStart = try self.newState();

        try current.newStartGroup(self.alloc, groupStart.id, group_id);
        bounds.current = groupStart;
    }

    return bounds;
}

fn popBounds(self: *Parser) !Bounds {
    var bounds = self.statePairList.pop() orelse return error.UnbalancedPattern;
    if (bounds.group_id) |group_id| {
        const group_end = try self.newState();
        try bounds.current.newEndGroup(self.alloc, group_end.id, group_id);
        bounds.current = group_end;
    }
    try bounds.current.newEpsilon(self.alloc, bounds.end.id);
    if (self.statePairList.count() > 0) {
        try self.advanceState(bounds.end);
    }
    return bounds;
}

fn alternateInBounds(self: *Parser) !void {
    if (self.parsingMode != .Normal) {
        return error.UnbalancedPattern;
    }
    const bounds = self.currentBounds();
    const parent = if (self.parentBounds()) |p| p.current else self.states.at(@intCast(STARTING_ID));

    // Complete current alternate path
    try bounds.current.newEpsilon(self.alloc, bounds.end.id);

    // Reset it to the same bounds
    bounds.previous = null;
    bounds.current = parent;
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
        &.{ Transition.newStartGroup(2, 0), Transition.newAlways(0) },
        &.{Transition.newAlways(1)},
        &.{Transition.newEndGroup(3, 0)},
        &.{Transition.newEpsilon(1)},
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
        &.{ Transition.newStartGroup(2, 0), Transition.newAlways(0) },
        &.{Transition.newAlways(1)},
        &.{Transition.newWithBytes(3, "a")},
        &.{Transition.newEndGroup(4, 0)},
        &.{Transition.newEpsilon(1)},
    };

    try std.testing.expectEqualDeep(expectedState, pattern.states);
}

test "digit pattern" {
    const pattern = try parsePattern(std.testing.allocator, "\\d");
    defer pattern.deinit(std.testing.allocator);

    const expectedState: []const []const Transition = &.{
        &.{ Transition.newStartGroup(2, 0), Transition.newAlways(0) },
        &.{Transition.newAlways(1)},
        &.{Transition.newWithRange(3, '0', '9')},
        &.{Transition.newEndGroup(4, 0)},
        &.{Transition.newEpsilon(1)},
    };

    try std.testing.expectEqualDeep(expectedState, pattern.states);
}

test "anchored digit pattern" {
    const pattern = try parsePattern(std.testing.allocator, "^\\d$");
    defer pattern.deinit(std.testing.allocator);

    const expectedState: []const []const Transition = &.{
        &.{Transition.newStartGroup(2, 0)},
        &.{},
        &.{Transition.newWithRange(3, '0', '9')},
        &.{Transition.newEndGroup(4, 0)},
        &.{Transition.newEpsilon(1)},
    };

    try std.testing.expectEqualDeep(expectedState, pattern.states);
}

test "character group pattern" {
    const pattern = try parsePattern(std.testing.allocator, "[abc]");
    defer pattern.deinit(std.testing.allocator);

    const expectedState: []const []const Transition = &.{
        &.{ Transition.newStartGroup(2, 0), Transition.newAlways(0) },
        &.{Transition.newAlways(1)},
        &.{Transition.newWithBytes(3, "abc")},
        &.{Transition.newEndGroup(4, 0)},
        &.{Transition.newEpsilon(1)},
    };

    try std.testing.expectEqualDeep(expectedState, pattern.states);
}

test "backreference" {
    const pattern = try parsePattern(std.testing.allocator, "^(\\d)\\1$");
    defer pattern.deinit(std.testing.allocator);

    const expectedState: []const []const Transition = &.{
        &.{Transition.newStartGroup(2, 0)},
        &.{},
        &.{Transition.newStartGroup(4, 1)},
        &.{Transition.newBackreference(.{ .target = 7, .group_id = 1, .reference = 0 })},
        &.{Transition.newWithRange(5, '0', '9')},
        &.{Transition.newEndGroup(6, 1)},
        &.{Transition.newEpsilon(3)},
        &.{Transition.newEndGroup(8, 0)},
        &.{Transition.newEpsilon(1)},
    };

    try std.testing.expectEqualDeep(expectedState, pattern.states);
}
