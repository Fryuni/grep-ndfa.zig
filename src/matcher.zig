const std = @import("std");
const iter = @import("./iter.zig");
const Alloc = std.mem.Allocator;
const Pattern = @import("./pattern.zig");
const Parser = @import("./parser.zig");
const Cow = @import("./cow.zig").Cow;

const logger = std.log.scoped(.matcher);

const Self = @This();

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
pub const Result = struct {
    groups: [MAX_GROUPS]?[]const u8 = [_]?[]const u8{null} ** MAX_GROUPS,

    pub fn group(self: *const Result, n: usize) ?[]const u8 {
        if (n >= MAX_GROUPS) return null;
        return self.groups[n];
    }
};

const AllocBranch = struct {
    const AllocGroup = struct {
        group_id: Parser.ID,
        group: Group,
    };
    const AllocGroups = std.ArrayList(AllocGroup);

    state: Parser.ID,
    groups: Cow(AllocGroups, cloneGroups),

    fn cloneGroups(
        alloc: Alloc,
        new: *AllocGroups,
        old: *const AllocGroups,
    ) Alloc.Error!void {
        logger.debug("Cloning groups:\n    {*} -> {*}", .{ old, new });
        new.* = .empty;
        if (old.items.len == 0) return;
        logger.debug("    Writing...", .{});
        try new.appendSlice(alloc, old.items);
        logger.debug("    Cloned!", .{});
    }
};

const Mode = enum {
    NoAlloc,
    Alloc,
};

const State = union(Mode) {
    NoAlloc: struct {
        activeStates: BitSet = BitSet.initEmpty(),
        groups: [MAX_GROUPS]Group = [_]Group{.unused} ** MAX_GROUPS,
        sequences: [MAX_GROUPS]SequenceMatch = [_]SequenceMatch{.{ .endPos = 0, .state = 0 }} ** MAX_GROUPS,
    },
    Alloc: struct {
        alloc: Alloc,
        activeStates: std.ArrayList(AllocBranch) = .empty,
        sequences: AllocSequences = .empty,
    },

    const AllocSequence = struct {
        state: AllocBranch,
        endPos: usize,
    };
    const AllocSequences = std.ArrayList(AllocSequence);
};

fullStr: []const u8,
pattern: Pattern,
state: State,

fn init(pattern: *const Pattern, str: []const u8, alloc: ?Alloc) Alloc.Error!Self {
    var ms = Self{
        .pattern = pattern.*,
        .fullStr = str,
        .state = if (alloc) |a| .{ .Alloc = .{ .alloc = a } } else .{ .NoAlloc = .{} },
    };
    switch (ms.state) {
        .NoAlloc => |*state| {
            state.activeStates.set(Parser.STARTING_ID);
        },
        .Alloc => |*state| {
            _ = try state.activeStates.append(state.alloc, .{
                .state = Parser.STARTING_ID,
                .groups = .initBorrowed(&.empty),
            });
        },
    }
    return ms;
}

fn activateSequences(self: *Self, pos: usize) !void {
    switch (self.state) {
        .NoAlloc => |*state| {
            for (state.sequences, 0..) |seq, idx| {
                if (seq.state != 0 and seq.endPos == pos) {
                    state.activeStates.set(seq.state);
                    state.sequences[idx] = .{ .endPos = 0, .state = 0 };
                }
            }
        },
        .Alloc => |*state| {
            var it = iter.backwards(State.AllocSequence, state.sequences.items);
            while (it.nextIdx()) |seq| {
                if (seq.ptr.endPos == pos) {
                    _ = try state.activeStates.append(state.alloc, seq.ptr.state);
                    _ = state.sequences.swapRemove(seq.idx);
                }
            }
        },
    }
}

fn followEpsilon(self: *Self, pos: usize) Alloc.Error!void {
    try self.activateSequences(pos);

    switch (self.state) {
        .NoAlloc => |*state| {
            var pendingStates = state.activeStates;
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
                        .startGroup => |t| {
                            pendingStates.set(t.target);
                            if (t.group_id < MAX_GROUPS) {
                                switch (state.groups[t.group_id]) {
                                    .unused => {
                                        state.groups[t.group_id] = .{ .open = pos };
                                    },
                                    .open => {},
                                    .complete => {},
                                }
                            }
                        },
                        .endGroup => |t| {
                            pendingStates.set(t.target);
                            if (t.group_id < MAX_GROUPS) {
                                switch (state.groups[t.group_id]) {
                                    .unused => {},
                                    .open => |start| {
                                        state.groups[t.group_id] = .{ .complete = .{ start, pos } };
                                    },
                                    .complete => {},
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

            state.activeStates = newStates;
        },
        .Alloc => |*state| {
            var it = iter.forward(AllocBranch, &state.activeStates);
            while (it.nextIndex()) |idx| {
                const branch = state.activeStates.items[idx];

                const transitions = self.pattern.states[branch.state];
                for (transitions) |transition| {
                    switch (transition) {
                        .epsilon => |target| {
                            const newBranch = try state.activeStates.addOne(state.alloc);
                            newBranch.* = .{
                                .state = target,
                                .groups = branch.groups.borrow(),
                            };
                        },
                        .startGroup => |t| {
                            const newBranch = try state.activeStates.addOne(state.alloc);
                            newBranch.* = .{
                                .state = t.target,
                                .groups = branch.groups.borrow(),
                            };

                            const groups = try newBranch.groups.getMutable(state.alloc);
                            std.debug.assert(t.group_id == groups.items.len);

                            if (groups.getLastOrNull()) |last| {
                                std.debug.assert(last.group_id == newBranch.groups.get().items.len - 1);
                            }

                            try groups.append(state.alloc, .{
                                .group_id = t.group_id,
                                .group = .{ .open = pos },
                            });
                        },
                        .endGroup => |t| {
                            const newBranch = try state.activeStates.addOne(state.alloc);
                            newBranch.* = .{
                                .state = t.target,
                                .groups = branch.groups.borrow(),
                            };

                            const groups = try newBranch.groups.getMutable(state.alloc);
                            std.debug.assert(t.group_id < groups.items.len);

                            const group: *AllocBranch.AllocGroup = &groups.items[t.group_id];

                            switch (group.group) {
                                .open => |start| {
                                    group.group = .{ .complete = .{ start, pos } };
                                },
                                .unused => unreachable,
                                .complete => unreachable,
                            }
                        },
                        .backreference => {},
                        .always => {},
                        .singleByte => {},
                        .multiByte => {},
                    }
                }
            }
        },
    }
}

fn consumeByte(self: *Self, byte: u8, pos: usize) Alloc.Error!void {
    switch (self.state) {
        .NoAlloc => |*state| {
            var newStates = BitSet.initEmpty();
            var it = state.activeStates.iterator(.{});
            while (it.next()) |state_index| {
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
                            switch (state.groups[t.group_id]) {
                                .complete => |bounds| {
                                    const group = self.fullStr[bounds[0]..bounds[1]];
                                    if (!std.mem.startsWith(u8, self.fullStr[pos..], group)) continue;

                                    for (state.sequences, 0..) |seq, idx| {
                                        if (seq.state == 0) {
                                            state.sequences[idx] = .{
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
            state.activeStates = newStates;
        },
        .Alloc => |*state| {
            var it = iter.backwards(AllocBranch, &state.activeStates);
            while (it.nextIndex()) |idx| {
                const branch = state.activeStates.swapRemove(idx);

                const transitions = self.pattern.states[branch.state];
                for (transitions) |transition| {
                    switch (transition) {
                        .always => |target| {
                            try state.activeStates.append(state.alloc, .{
                                .state = target,
                                .groups = branch.groups.borrow(),
                            });
                        },
                        .singleByte => |t| {
                            if (t.byte == byte) {
                                try state.activeStates.append(state.alloc, .{
                                    .state = t.target,
                                    .groups = branch.groups.borrow(),
                                });
                            }
                        },
                        .multiByte => |t| {
                            if (t.bytes.isSet(byte)) {
                                try state.activeStates.append(state.alloc, .{
                                    .state = t.target,
                                    .groups = branch.groups.borrow(),
                                });
                            }
                        },
                        .backreference => |t| {
                            const groups = branch.groups.get();
                            std.debug.assert(t.group_id < groups.items.len);

                            const group = groups.items[t.group_id];
                            std.debug.assert(group.group_id == t.group_id);

                            switch (group.group) {
                                .complete => |bounds| {
                                    const groupStr = self.fullStr[bounds[0]..bounds[1]];
                                    if (!std.mem.startsWith(u8, self.fullStr[pos..], groupStr)) continue;

                                    try state.sequences.append(state.alloc, .{
                                        .endPos = pos + groupStr.len,
                                        .state = .{
                                            .state = t.target,
                                            .groups = branch.groups.borrow(),
                                        },
                                    });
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
        },
    }
    try self.followEpsilon(pos + 1);
}

fn process(self: *Self) Alloc.Error!void {
    try self.followEpsilon(0);
    for (self.fullStr, 0..) |byte, idx| {
        try self.consumeByte(byte, idx);
    }
}

fn run(pattern: *const Pattern, str: []const u8, alloc: ?Alloc) Alloc.Error!Self {
    var m = try Self.init(pattern, str, alloc);
    try m.process();
    return m;
}

pub fn match(pattern: *const Pattern, str: []const u8) ?Result {
    var m = run(pattern, str, null) catch unreachable;
    return m.getResult();
}

pub fn matchAlloc(alloc: Alloc, pattern: *const Pattern, str: []const u8) Alloc.Error!?Result {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    var m = try run(pattern, str, arena.allocator());
    return m.getResult();
}

pub fn testStr(pattern: *const Pattern, str: []const u8) bool {
    var m = run(pattern, str, null) catch unreachable;
    return m.isAccepting();
}

pub fn testStrAlloc(alloc: Alloc, pattern: *const Pattern, str: []const u8) Alloc.Error!bool {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    var m = try run(pattern, str, arena.allocator());
    return m.isAccepting();
}

fn isAccepting(self: *Self) bool {
    return switch (self.state) {
        .NoAlloc => |state| state.activeStates.isSet(Parser.ENDING_ID),
        .Alloc => |state| for (state.activeStates.items) |branch| {
            if (branch.state == Parser.ENDING_ID) {
                break true;
            }
        } else false,
    };
}

fn getResult(self: *Self) ?Result {
    if (!self.isAccepting()) return null;

    var res: Result = .{};

    switch (self.state) {
        .NoAlloc => |state| {
            for (state.groups, 0..) |group, idx| {
                switch (group) {
                    .complete => |bounds| {
                        res.groups[idx] = self.fullStr[bounds[0]..bounds[1]];
                    },
                    else => {},
                }
            }
        },
        .Alloc => |state| {
            var winningBranch: AllocBranch = .{ .state = 1, .groups = .initBorrowed(&.empty) };
            {
                var winningStart: usize = std.math.maxInt(usize);
                var winningSize: usize = std.math.maxInt(usize);
                var it = iter.forward(AllocBranch, &state.activeStates);
                while (it.next()) |b| {
                    const branch = b.*;
                    if (branch.state != Parser.ENDING_ID) continue;

                    const groups = branch.groups.get();
                    if (groups.items.len == 0) continue;
                    const bounds = switch (groups.items[0].group) {
                        .complete => |bounds| bounds,
                        else => continue,
                    };
                    const size = bounds[1] - bounds[0];
                    if (bounds[0] < winningStart or (bounds[0] == winningStart and size > winningSize)) {
                        winningSize = size;
                        winningStart = bounds[0];
                        winningBranch = branch;
                    }
                }
                if (winningBranch.state != Parser.ENDING_ID) {
                    return null;
                }
            }

            const groups = winningBranch.groups.get().items;

            for (groups, 0..@min(groups.len, MAX_GROUPS)) |group, idx| {
                switch (group.group) {
                    .complete => |bounds| {
                        res.groups[idx] = self.fullStr[bounds[0]..bounds[1]];
                    },
                    else => {},
                }
            }
        },
    }

    return res;
}
