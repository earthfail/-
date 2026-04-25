pub const std_options: std.Options = .{
    .log_level = .debug,
};

fn markovWords(gpa: Allocator, io: Io, args: std.process.Args) !void {
    const print_freq: bool = false;
    var args_it = try args.iterateAllocator(gpa);
    defer args_it.deinit();
    _ = args_it.skip();

    var storage: Storage = try .init(gpa);
    defer storage.deinit(gpa);

    var reader_arena_allocator = std.heap.ArenaAllocator.init(gpa);
    defer reader_arena_allocator.deinit();
    const reader_arena = reader_arena_allocator.allocator();

    const cwd = Io.Dir.cwd();
    while (args_it.next()) |path| {
        defer _ = reader_arena_allocator.reset(.retain_capacity);

        const f = try cwd.openFile(io, path, .{ .mode = .read_only, .allow_directory = false });
        defer f.close(io);
        const f_reader_buffer = try reader_arena.alloc(u8, 7 * 1024);
        var f_reader = f.reader(io, f_reader_buffer);
        const reader = &f_reader.interface;

        const input = try reader.allocRemaining(gpa, .unlimited);
        defer gpa.free(input);

        var it = std.mem.tokenizeAny(u8, input, &[_]u8{ ' ', '\n', '\t' });
        var i: usize = 0;
        var prev: Storage.String = .BEGN;
        while (it.next()) |tkn| : (i += 1) {
            const token = try storage.internString(gpa, tkn);
            defer prev = token;

            const gop = try storage.frequencies.getOrPut(
                gpa,
                [2]Storage.String{ prev, token },
            );
            if (!gop.found_existing) {
                gop.value_ptr.* = 0;
            }
            gop.value_ptr.* += 1;

            if (print_freq) std.debug.print("{d} -> (|{s}|,|{s}|)\n", .{ i, prev.slice(&storage), token.slice(&storage) });
        }
        const token = Storage.String.TERM;
        if (print_freq) std.debug.print("{d} -> (|{s}|,|{s}|)\n", .{ i, prev.slice(&storage), token.slice(&storage) });
        const gop = try storage.frequencies.getOrPut(
            gpa,
            [2]Storage.String{ prev, token },
        );
        if (!gop.found_existing) {
            gop.value_ptr.* = 0;
        }
        gop.value_ptr.* += 1;
    }
    {
        var arena_allocator = std.heap.ArenaAllocator.init(gpa);
        defer arena_allocator.deinit();
        const arena = arena_allocator.allocator();

        const StringFrequency = struct { s: Storage.String, f: u32 };
        var histogram: AutoHashMap(Storage.String, MultiArrayList(StringFrequency)) = .empty;

        var it_freq = storage.frequencies.iterator();
        while (it_freq.next()) |entry| {
            const gop = try histogram.getOrPut(arena, entry.key_ptr[0]);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(arena, .{ .s = entry.key_ptr[1], .f = entry.value_ptr.* });

            if (print_freq) std.debug.print("{d} -> (\"{s}\",\"{s}\") \n", .{ entry.value_ptr.*, entry.key_ptr[0].slice(&storage), entry.key_ptr[1].slice(&storage) });
        }

        var stdout_buffer: [1024]u8 = undefined;
        var stdout_writer = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
        const stdout = &stdout_writer.interface;

        const seed: u64 = blk: {
            const curr = Io.Timestamp.now(io, .real).toSeconds();
            break :blk @intCast(curr);
        };
        var random_context = std.Random.DefaultPrng.init(seed);
        const random = random_context.random();

        var token: Storage.String = .BEGN;
        var __guard_i: u32 = 10000;
        while (.TERM != token and __guard_i > 0) : (__guard_i -= 1) {
            const hist = histogram.get(token) orelse @panic("NO HISTOGRAM");
            const slice = hist.slice();
            const new_token_index = random.weightedIndex(u32, slice.items(.f));

            token = slice.items(.s)[new_token_index];
            if (.TERM == token) break;
            try stdout.writeAll(token.slice(&storage));
            try stdout.writeByte(' ');
        }

        try stdout.flush();
    }
}

const Storage = struct {
    // histograms: HashMap(String, Frequency.Slice) = .empty,
    // frequencies: ArrayList(Frequency) = .empty,

    frequencies: AutoHashMap([2]String, Frequency) = .empty,
    string_bytes: ArrayList(u8) = .empty,
    string_table: String.Table = .empty,

    pub const Frequency = u32;

    pub fn init(gpa: Allocator) Allocator.Error!Storage {
        var res: Storage = .{};
        try res.string_bytes.ensureTotalCapacity(gpa, 2);
        try res.string_table.ensureTotalCapacityContext(gpa, 2, String.TableContext{ .bytes = undefined });

        // @memset(res.string_bytes.items[0..2], 0);
        res.string_bytes.appendNTimesAssumeCapacity(0, 2);
        res.string_table.putAssumeCapacityContext(String.BEGN, {}, @as(
            String.TableContext,
            .{ .bytes = res.string_bytes.items },
        ));
        res.string_table.putAssumeCapacityContext(String.TERM, {}, @as(
            String.TableContext,
            .{ .bytes = res.string_bytes.items },
        ));

        return res;
    }

    pub fn deinit(self: *Storage, gpa: Allocator) void {
        self.string_bytes.deinit(gpa);
        self.string_table.deinit(gpa);

        self.frequencies.deinit(gpa);
    }

    pub const String = enum(u32) {
        BEGN = 0,
        TERM = 1,
        _,

        const Table = HashMapUnmanaged(String, void, TableContext, std.hash_map.default_max_load_percentage);

        const TableContext = struct {
            bytes: []const u8,

            pub fn eql(_: @This(), a: String, b: String) bool {
                return a == b;
            }
            pub fn hash(ctx: @This(), key: String) u64 {
                return std.hash_map.hashString(mem.sliceTo(ctx.bytes[@intFromEnum(key)..], 0));
            }
        };

        const TableIndexAdapter = struct {
            bytes: []const u8,

            pub fn eql(ctx: @This(), a: []const u8, b: String) bool {
                return mem.eql(u8, a, mem.sliceTo(ctx.bytes[@intFromEnum(b)..], 0));
            }
            pub fn hash(_: @This(), adapted_key: []const u8) u64 {
                assert(mem.indexOfScalar(u8, adapted_key, 0) == null);
                return std.hash_map.hashString(adapted_key);
            }
        };

        pub fn slice(index: String, state: *const Storage) [:0]const u8 {
            if (.BEGN == index) return "[BEGIN]";
            if (.TERM == index) return "[END]";
            const start_slice = state.string_bytes.items[@intFromEnum(index)..];
            return start_slice[0..mem.findScalar(u8, start_slice, 0).? :0];
        }
    };

    pub fn internString(state: *Storage, gpa: Allocator, bytes: []const u8) Allocator.Error!String {
        const gop = try state.string_table.getOrPutContextAdapted(
            gpa,
            bytes,
            @as(String.TableIndexAdapter, .{ .bytes = state.string_bytes.items }),
            @as(String.TableContext, .{ .bytes = state.string_bytes.items }),
        );
        if (gop.found_existing) return gop.key_ptr.*;

        try state.string_bytes.ensureUnusedCapacity(gpa, bytes.len + 1);
        const new_off: String = @enumFromInt(state.string_bytes.items.len);
        state.string_bytes.appendSliceAssumeCapacity(bytes);
        state.string_bytes.appendAssumeCapacity(0);
        gop.key_ptr.* = new_off;

        return new_off;
    }
};

// string_byte arraylist(u8)
// string_table hashmap(String,void)
// frequencies arraylist(Frequency)
// histograms hashmap(String,Frequency.Slice)
// Frequency struct {String, occurrences}
// Frequency.Slice struct {off,len}

const app = markovWords;
pub fn main(init: std.process.Init.Minimal) !void {
    std.debug.print("Salam\n", .{});
    var debug_allocator: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_allocator.allocator();
    defer if (true) {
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

    return app(gpa, io, init.args);
}

const std = @import("std");
const ArrayList = std.ArrayList;
const MultiArrayList = std.MultiArrayList;
const AutoHashMap = std.AutoHashMapUnmanaged;
const HashMapUnmanaged = std.HashMapUnmanaged;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const mem = std.mem;
const assert = std.debug.assert;
const log = std.log.scoped(.parrot);
