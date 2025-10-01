// Simple copy-on-write implementation for Zig
const std = @import("std");
const Alloc = std.mem.Allocator;

const logger = std.log.scoped(.cow);

const CowState = enum {
    borrowed,
    owned,
};

pub fn Cow(
    comptime T: type,
    cloneFn: fn (alloc: Alloc, new: *T, old: *const T) Alloc.Error!void,
    // clearFn: fn (data: *T) void,
) type {
    return union(CowState) {
        const Self = @This();

        borrowed: *const T,
        owned: *T,

        pub fn initBorrowed(data: *const T) Self {
            logger.debug("Initializing borrowed {*}", .{data});
            return .{ .borrowed = data };
        }

        pub fn initOwned(alloc: Alloc, data: T) Alloc.Error!Self {
            logger.debug("Initializing owned {*}", .{data});
            const owned = try alloc.create(T);
            owned.* = data;
            return .{ .owned = owned };
        }

        pub fn get(self: Self) *const T {
            switch (self) {
                .borrowed => |b| {
                    logger.debug("Accessing borrowed {*}", .{b});
                    return b;
                },
                .owned => |o| {
                    // if (@intFromPtr(o) == 0xaaaaaaaaaaaaaaaa) {
                    //     std.debug.dumpCurrentStackTrace(null);
                    // }
                    logger.debug("Accessing owned {*} immutably", .{o});
                    return o;
                },
            }
        }

        pub fn getMutable(self: *Self, alloc: Alloc) Alloc.Error!*T {
            return switch (self.*) {
                .borrowed => |b| {
                    logger.debug("Cloning borrowed for mutable access: {*}", .{b});
                    const owned = try alloc.create(T);
                    try cloneFn(alloc, owned, b);
                    self.* = .{ .owned = owned };
                    return owned;
                },
                .owned => |o| {
                    logger.debug("Accessing owned {any} mutably", .{T});
                    return o;
                },
            };
        }

        pub fn borrow(self: Self) Self {
            return Self.initBorrowed(self.get());
        }

        pub fn deinit(self: Self, alloc: std.mem.Allocator) void {
            switch (self) {
                .borrowed => {},
                .owned => |o| {
                    alloc.destroy(o);
                },
            }
        }
    };
}
