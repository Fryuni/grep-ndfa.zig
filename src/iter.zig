const std = @import("std");

pub fn Indexed(comptime T: type) type {
    return struct { ptr: T, idx: usize };
}

fn PtrType(comptime T: type, comptime source: type) type {
    return switch (@typeInfo(source)) {
        .pointer => |ptr_info| {
            if (ptr_info.is_const) {
                return *const T;
            } else {
                return *T;
            }
        },
        else => @compileError("Unsupported type for PtrType"),
    };
}

pub fn Source(comptime T: type, comptime S: type) type {
    const ptr_info = switch (@typeInfo(S)) {
        .pointer => |ptr_info| ptr_info,
        else => @compileError(
            std.fmt.comptimePrint("Unsupported type for iteration source: {any} is not a pointer\n", .{S}),
        ),
    };

    if (ptr_info.size == .one and ptr_info.child == std.ArrayList(T)) {
        return struct {
            const Self = @This();
            data: S,

            pub inline fn len(self: Self) usize {
                return self.data.items.len;
            }

            pub fn at(self: Self, index: usize) PtrType(T, S) {
                std.debug.assert(index < self.len());
                return &self.data.items[index];
            }
        };
    } else if (ptr_info.child == T) {
        return struct {
            const Self = @This();
            data: S,

            pub inline fn len(self: Self) usize {
                return self.data.len;
            }

            pub fn at(self: Self, index: usize) PtrType(T, S) {
                std.debug.assert(index < self.len());
                return &self.data[index];
            }
        };
    } else {
        @compileError(
            std.fmt.comptimePrint("Unsupported type for iteration source for {any}: {any}\n", .{ T, S }),
        );
    }
}

pub fn forward(comptime T: type, s: anytype) forwardIterator(T, @TypeOf(s)) {
    return .init(s);
}

fn forwardIterator(comptime T: type, comptime S: type) type {
    return struct {
        const Self = @This();
        data: Source(T, S),
        index: usize,

        pub fn init(s: S) Self {
            return Self{
                .data = .{ .data = s },
                .index = 0,
            };
        }

        pub fn nextIndex(self: *Self) ?usize {
            if (self.index >= self.data.len()) return null;
            const result = self.index;
            self.index += 1;
            return result;
        }

        pub fn nextIdx(self: *Self) ?Indexed(PtrType(T, S)) {
            return if (self.nextIndex()) |idx| .{ .ptr = self.data.at(idx), .idx = idx } else null;
        }

        pub fn next(self: *Self) ?PtrType(T, S) {
            return if (self.nextIndex()) |idx| self.data.at(idx) else null;
        }
    };
}

pub fn backwards(comptime T: type, s: anytype) backwardIterator(T, @TypeOf(s)) {
    return .init(s);
}

fn backwardIterator(comptime T: type, comptime S: type) type {
    return struct {
        const Self = @This();
        data: Source(T, S),
        index: usize,

        pub fn init(s: S) Self {
            const source: Source(T, S) = .{ .data = s };
            return Self{
                .data = source,
                .index = source.len(),
            };
        }

        pub fn nextIndex(self: *Self) ?usize {
            if (self.index == 0) return null;
            self.index -= 1;
            return self.index;
        }

        pub fn nextIdx(self: *Self) ?Indexed(PtrType(T, S)) {
            return if (self.nextIndex()) |idx| .{ .ptr = self.data.at(idx), .idx = idx } else null;
        }

        pub fn next(self: *Self) ?PtrType(T, S) {
            return if (self.nextIndex()) |idx| self.data.at(idx) else null;
        }
    };
}
