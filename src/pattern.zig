const std = @import("std");
const Alloc = std.mem.Allocator;

const Parser = @import("./parser.zig");
const Matcher = @import("./matcher.zig");

const logger = std.log.scoped(.pattern);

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

pub fn matchStr(self: *const Self, str: []const u8) ?Matcher.Result {
    return Matcher.match(self, str);
}

pub fn matchStrAlloc(self: *const Self, alloc: Alloc, str: []const u8) !?Matcher.Result {
    return Matcher.matchAlloc(alloc, self, str);
}

pub fn testStr(self: *const Self, str: []const u8) bool {
    return Matcher.testStr(self, str);
}

pub fn testStrAlloc(self: *const Self, alloc: Alloc, str: []const u8) !bool {
    return Matcher.testStrAlloc(alloc, self, str);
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

    const result = (try pattern.matchStrAlloc(std.testing.allocator, "Alice 123")).?;
    try std.testing.expectEqualStrings("Alice 123", result.group(0).?);
    try std.testing.expectEqualStrings("Alice", result.group(1).?);
    try std.testing.expectEqualStrings("123", result.group(2).?);
}

test "backreference" {
    const pattern = try parse(std.testing.allocator, "^(\\w+)(?: \\1)+$");
    defer pattern.deinit(std.testing.allocator);

    const result = (try pattern.matchStrAlloc(std.testing.allocator, "hello hello")).?;
    try std.testing.expectEqualStrings("hello hello", result.group(0).?);
    try std.testing.expectEqualStrings("hello", result.group(1).?);

    try std.testing.expect(try pattern.testStrAlloc(std.testing.allocator, "hello hello"));
    try std.testing.expect(try pattern.testStrAlloc(std.testing.allocator, "banana banana banana"));
    try std.testing.expect(!try pattern.testStrAlloc(std.testing.allocator, "hello world"));
    try std.testing.expect(!try pattern.testStrAlloc(std.testing.allocator, "hello"));
}

test "backreference alternation" {
    const pattern = try parse(std.testing.allocator, "^(a|b)\\1$");
    defer pattern.deinit(std.testing.allocator);

    try std.testing.expect(pattern.testStr("aa"));
    try std.testing.expect(pattern.testStr("bb"));
    try std.testing.expect(!pattern.testStr("ab"));
    try std.testing.expect(!pattern.testStr("ba"));
    try std.testing.expect(!pattern.testStr("a"));
    try std.testing.expect(!pattern.testStr("b"));
    try std.testing.expect(!pattern.testStr(""));

    const result = pattern.matchStr("aa").?;
    try std.testing.expectEqualStrings("aa", result.group(0).?);
    try std.testing.expectEqualStrings("a", result.group(1).?);
}

test "failed from codecrafters 1" {
    const pattern = try parse(std.testing.allocator, "(b..s|c..e) here and \\1 there");
    defer pattern.deinit(std.testing.allocator);

    const result = pattern.matchStr("bugs here and bugs there").?;
    try std.testing.expectEqualStrings("bugs here and bugs there", result.group(0).?);
    try std.testing.expectEqualStrings("bugs", result.group(1).?);
}
