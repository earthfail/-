// Knuth Morris Patric algorithm
// used for searching for a string inside another string.
const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const mem = std.mem;
const ErrorMemory = mem.Allocator.Error;
const log = std.log.scoped(.kmp);
// https://github.com/ComputerBread/algorithms/blob/b9ce55f4ab86e7798ecfee269c284c6cda16f9c3/KMP-string-matching/kmp.js
const ArrayList = std.ArrayList;
// const AutoHashMap = std.AutoHashMap;
// const HashMap = std.HashMap;
/// return an array `sufpref` of length input.len such that sufpref[i] is the length of the longest
/// (strict) prefix of input[0..i+1] which is also a (strict) suffix of input[0..i+1] (strict means is not everything)
fn longestSuffixPrefix(allocator: mem.Allocator, input: []const u8) ErrorMemory![]const usize {
    var sufprefix: []usize = try allocator.alloc(usize, input.len);
    var len: usize = 0; // length of prefix that matches a suffix of input[1..i] (excluding i)
    var i: usize = 1;
    sufprefix[0] = 0;
    while (i < input.len) {
        if (input[i] == input[len]) {
            len += 1;
            sufprefix[i] = len;
            i += 1;
        } else if (len != 0) {
            len = sufprefix[len - 1];
        } else {
            sufprefix[i] = 0;
            i += 1;
        }
    }
    return sufprefix;
}
const ErrorSearch = error{ NotFound, ParamMismatch };
const ErrorKMP = ErrorSearch || ErrorMemory;
pub fn searchKMPEx(allocator: mem.Allocator, stack: *ArrayList(usize), haystack: []const u8, needle: []const u8, sufprefix: []const usize) ErrorKMP!void {
    if (needle.len == 0) return ErrorSearch.NotFound;
    if (sufprefix.len != needle.len) return ErrorSearch.ParamMismatch;

    var it_hay: usize = 0;
    var it_ndle: usize = 0;
    while (it_hay < haystack.len) {
        if (needle[it_ndle] == haystack[it_hay]) {
            it_ndle += 1;
            it_hay += 1;
            if (it_ndle == needle.len) {
                const m = it_hay - it_ndle;
                try stack.append(allocator, m);
                it_ndle = sufprefix[it_ndle - 1];
            }
        } else if (it_ndle == 0) {
            it_hay += 1;
        } else {
            it_ndle = sufprefix[it_ndle - 1];
        }
    }
}
pub fn searchKMP(allocator: mem.Allocator, haystack: []const u8, needle: []const u8) ErrorKMP!ArrayList(usize) {
    const sufprefix = try longestSuffixPrefix(allocator, needle);
    defer allocator.free(sufprefix);

    var stack: ArrayList(usize) = .empty;
    try searchKMPEx(allocator, &stack, haystack, needle, sufprefix);
    return stack;
}

pub fn main(init: std.process.Init.Minimal) !void {
    log.debug("Salam", .{});
    var debug_allocator: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_allocator.allocator();
    defer if (false) {
        const status = debug_allocator.deinit();
        if (status == .leak) {
            @panic("there was a leak. call a plumber");
        }
    };

    var threaded: std.Io.Threaded = .init(gpa, .{
        .argv0 = .init(init.args),
        .environ = init.environ,
    });
    defer threaded.deinit();
    const io = threaded.io();

    // var evented: std.Io.Evented = undefined;
    // evented.init(gpa, .{
    //     .argv0 = .init(init.args),
    //     .environ = init.environ,
    // });
    // defer evented.deinit();
    // const io = evented.io();

    return app(gpa, io, init.args);
}

fn app(gpa: Allocator, io: std.Io, args: std.process.Args) !void {
    _ = args;
    // var buffer: [1024]u8 = undefined;
    var stdin_buffer: [1024]u8 = undefined;
    var stdin_reader = std.Io.File.stdin().readerStreaming(io, &stdin_buffer);
    const stdin = &stdin_reader.interface;

    const print = std.debug.print;

    var ws: Io.Writer.Allocating = .init(gpa);
    defer ws.deinit();
    // print("Please Enter text to search into (max 1023)\n", .{});
    print("Please Enter text to search into\n", .{});
    // for window it is \r\n for linux it should be \n. I have compatibility issues
    const line_input_len = try stdin.streamDelimiter(&ws.writer, '\n');
    _ = try stdin.discard(.limited(1));

    // const line_input = try stdin.readUntilDelimiterAlloc(gpa, '\n', 1024);
    // const line_input = try gpa.dupe(u8,ws.written());
    const line_input = try ws.toOwnedSlice();
    assert(line_input_len == line_input.len);
    const input: []const u8 = if (builtin.os.tag == .windows) std.mem.trimRight(u8, line_input, "\r") else line_input;
    defer gpa.free(line_input);
    print("got input \"{s}\" {any}\n", .{ input, input });

    print("Please Enter text to search for\n", .{});
    _ = try stdin.streamDelimiter(&ws.writer, '\n');
    _ = try stdin.discard(.limited(1));
    const line_needle = try ws.toOwnedSlice();
    const needle: []const u8 = if (builtin.os.tag == .windows) std.mem.trimRight(u8, line_needle, "\r") else line_needle;
    defer gpa.free(line_needle);
    print("got needle \"{s}\" {any}\n", .{ needle, needle });

    if (true) {
        const result = try longestSuffixPrefix(gpa, needle);
        defer gpa.free(result);
        // print("got result {any}\n", .{result});
        for (result, 0..) |r, i| {
            print("{}: {}\n", .{ i, r });
        }
        var all_valid = true;
        for (result, 1..) |prefix_len, i| {
            if (!checkPrefixSuffixProperty(needle[0..i], prefix_len)) {
                print("index {} failed the prefix-suffix property. Got {}\n", .{ i - 1, prefix_len });
                print("    prefix: {s}\n", .{needle[0..prefix_len]});
                print("    suffix: {s}\n", .{needle[i - prefix_len .. i]});
                all_valid = false;
            }
        }
        if (all_valid) {
            print("prefix-suffix property is true for input\n", .{});
        }
    }
    if (searchKMP(gpa, input, needle)) |index_list| {
        for (index_list.items) |index| {
            const d = 10;
            const a: usize = @intCast(@max(@as(isize, @intCast(index)) - d, 0));
            const b = @min(index + needle.len + d, input.len);
            print("{s}| {}\n", .{ input[a..b], index });
            for (a..b) |m| {
                const c: u8 = if (m == index) '^' else ' ';
                print("{c}", .{c});
            }
            print("\n", .{});
        }
    } else |err| {
        print("didn't find it because {}\n", .{err});
    }

    print("Salam\n", .{});
}

/// check if input[0..prefix_len] is indeed a suffix
fn checkPrefixSuffixProperty(input: []const u8, prefix_len: usize) bool {
    assert(prefix_len < input.len);
    const len = input.len;
    for (input[0..prefix_len], input[len - prefix_len .. len]) |prefix, suffix| {
        if (prefix != suffix) {
            return false;
        }
    }
    return true;
}
