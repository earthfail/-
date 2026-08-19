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

const StateMachine = struct {
    print_dot_file: bool = false,
    print_word_list: bool = true,
    print_nodes: bool = false,
    word_max_length: usize = 1000,
    scratch_limit: usize = std.heap.pageSize() * 10,
};
pub var state: StateMachine = .{};

const Guard = struct {
    i: usize = max_iterations,

    const max_iterations = 10000;
};
pub var __guard: Guard = .{};

fn resetScratch(scratch_allocator: *std.heap.ArenaAllocator) void {
    _ = scratch_allocator.reset(.{ .retain_with_limit = state.scratch_limit });
}

fn trimEnd(slice: []const u8, values_to_strip: []const u8) []const u8 {
    return std.mem.trimEnd(u8, slice, values_to_strip);
}

fn app(gpa: Allocator, io: std.Io, args: std.process.Args) !void {
    var stdout_buffer: [1024]u8 = undefined;
    var stdout_file_writer = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const stdout = &stdout_file_writer.interface;

    var scratch_allocator = std.heap.ArenaAllocator.init(gpa);
    defer scratch_allocator.deinit();
    const scratch = scratch_allocator.allocator();

    const args_slice = try args.toSlice(scratch);
    log.info(
        \\the program takes <word_list_path> <input_path> [padding]
        \\and searches for the words in the input. If the program found any word it will print it with context from the input
        \\the size of the padding.
        \\
        \\word_list is a file of words to search for with each word on one line
        \\input is a text file to search for the words in
        \\padding is a u32, the number of characters to print before and after the word. Will stop before newlines and tabs
        \\
    , .{});
    if (args_slice.len < 3) return error.FewCLIArguments;
    const padding: u32 = if (args_slice.len <= 3) 10 else p: {
        const v = parseInt(u32, args_slice[3], 10) catch 20; // just for the fun of it
        break :p v;
    };
    log.info("padding {}", .{padding});

    var arena_allocator = std.heap.ArenaAllocator.init(gpa);
    defer arena_allocator.deinit();
    const arena = arena_allocator.allocator();

    var word_list: ArrayList([]u8) = .empty;
    var heystack: []u8 = undefined;
    {
        const cwd = Io.Dir.cwd();
        const word_list_path = args_slice[1];
        const word_list_file = try cwd.openFile(io, word_list_path, .{ .allow_directory = false });
        defer word_list_file.close(io);
        var file_buf: [256]u8 = undefined;
        var word_list_reader = word_list_file.readerStreaming(io, &file_buf);
        const r = &word_list_reader.interface;

        var buf: Io.Writer.Allocating = .init(scratch);
        defer buf.deinit();
        while (r.streamDelimiterLimit(&buf.writer, '\n', .limited(state.word_max_length))) |_| {
            const w = trimEnd(buf.written(), "\r");
            if (w.len != 0) {
                try word_list.append(arena, try arena.dupe(u8, w));
            }
            buf.clearRetainingCapacity();

            if (r.takeByte()) |del| {
                assert(del == '\n');
            } else |err| if (err == error.EndOfStream) break else return err;
        } else |err| {
            log.err("stream delimiter: {}", .{err});
            return err;
        }

        const search_path = args_slice[2];
        const search_file = try cwd.openFile(io, search_path, .{ .allow_directory = false });
        defer search_file.close(io);
        var search_reader = search_file.reader(io, &file_buf);
        heystack = try search_reader.interface.allocRemaining(arena, .unlimited);

        resetScratch(&scratch_allocator);
    }
    if (state.print_word_list) {
        for (word_list.items, 0..) |word, i| {
            try stdout.print("{}: |{s}|, {}\n", .{ i, word, word.len });
        }
    }

    var t: Trie = try .init(arena);
    defer t.storage.deinit(arena);
    for (word_list.items, 0..) |word, i| {
        t.insertString(word) catch |err| {
            log.err("insertString, i {}, word |{s}|: {}", .{ i, word, err });
        };
    }

    try t.buildFailureLinks(gpa);

    if (state.print_nodes) {
        var it = t.words.iterator();
        while (it.next()) |kv| {
            try stdout.print("{} -> |{s}|\n", .{ @intFromEnum(kv.key_ptr.*), kv.value_ptr.* });
        }
        try stdout.flush();
    }

    if (state.print_dot_file) {
        try printGraph(gpa, stdout, &t);
        try stdout.flush();
    }

    // try printSuggestions(gpa, &t, "");

    // std.debug.print("heystack: |{s}|\n", .{heystack});
    try searchMatches(stdout, t, heystack, padding);
}

pub const Trie = struct {
    alloc: Allocator,
    storage: ArrayList(TrieNode),
    words: HashMapUnmanaged(Node, []const u8) = .empty, // contain only leaf nodes

    pub const MemError = Allocator.Error;
    pub fn init(allocator: Allocator) MemError!Trie {
        var t: Trie = .{ .alloc = allocator, .storage = try .initCapacity(allocator, 2), .words = .empty };
        // _ = t.storage.addManyAsArrayAssumeCapacity(2);
        _ = t.storage.appendNTimesAssumeCapacity(.init, 2);
        // t.storage.items[0] = .init; t.storage.items[0].failure_link = .null_node;
        t.storage.items[1] = .init;
        return t;
    }

    pub const Node = enum(u32) {
        null_node = 0,
        root = 1,
        _,

        pub fn node(n: Node, t: *Trie) *TrieNode {
            const i: usize = @intFromEnum(n);
            return &t.storage.items[i];
        }
        pub fn isLeaf(n: Node, t: Trie) bool {
            return t.words.contains(n);
        }
        pub fn searchChild(n: Node, t: *const Trie, c: u8) Node {
            for (n.node(@constCast(t)).children.items) |cn| {
                if (cn.char == c) {
                    return cn.node;
                }
            }
            return Node.null_node;
        }
        pub fn getOrPutChild(n: Node, t: *Trie, c: u8) MemError!Node {
            var n_ptr = n.node(t);
            {
                const child_exists = n_ptr.searchChild(c);
                if (child_exists != Node.null_node) {
                    return child_exists;
                }
            }
            const new_cap = n_ptr.children.capacity + 1;
            try n_ptr.children.ensureTotalCapacityPrecise(t.alloc, new_cap);
            const child = n_ptr.children.addOneAssumeCapacity();
            child.char = c;
            child.node = @enumFromInt(t.storage.items.len);

            const slot = try t.storage.addOne(t.alloc);
            slot.* = .init;

            return child.node;
        }
    };

    pub const TrieNode = struct {
        // children: [N]?*TrieNode = [_]?*TrieNode{null} ** N,
        children: TrieNodeChildren = .empty,
        failure_link: Node = .root,

        pub const N = 'z' - 'a' + 1;

        pub const TrieNodeChild = struct { char: u8, node: Node };
        pub const TrieNodeChildren = ArrayList(TrieNodeChild);

        pub const init: TrieNode = .{};

        pub fn searchChild(n: *TrieNode, c: u8) Node {
            for (n.children.items) |cn| {
                if (cn.char == c) {
                    return cn.node;
                }
            }
            return Node.null_node;
        }
    };

    pub fn buildFailureLinks(t: *Trie, gpa: Allocator) !void {
        const BuildState = struct {
            n: Node,
            x: Node,
            // using the trie as a state machine with each edge
            // correspondes to character input. Then n is the currect
            // state if we start from trie.root and reading
            // input[0..current] while x is the state if we are
            // reading input[1..current] so it is the state we should
            // go to if we start reading again.
        };
        var queue: std.Deque(BuildState) = try .initCapacity(gpa, 1);
        defer queue.deinit(gpa);
        {
            const r = Node.root.node(t);
            r.failure_link = Node.root;
            try queue.ensureUnusedCapacity(gpa, r.children.items.len);
            for (r.children.items) |child| {
                queue.pushBackAssumeCapacity(.{ .n = child.node, .x = Node.root });
            }
        }
        while (queue.frontPtr()) |front| {
            var n_ptr: *Trie.TrieNode = front.n.node(t);
            n_ptr.failure_link = front.x;
            try queue.ensureUnusedCapacity(gpa, n_ptr.children.items.len);
            // NOTE: queue could resize invalidating front pointer

            for (n_ptr.children.items) |child| {
                var child_state: BuildState = .{ .n = child.node, .x = n_ptr.failure_link };
                while (child_state.x.node(t).searchChild(child.char) == Node.null_node) {
                    const old_v = child_state.x;
                    child_state.x = child_state.x.node(t).failure_link;
                    // if (child_state.x == Node.root) break;
                    if (old_v == child_state.x) break;
                } else {
                    child_state.x = child_state.x.node(t).searchChild(child.char);
                }
                queue.pushBackAssumeCapacity(child_state);
                // TODO: fix and complete
            }
            _ = queue.popFront();
        }
    }

    pub fn insertString(t: *Trie, text: []const u8) MemError!void {
        var n: Node = Node.root;
        // var parent_leaf: ?struct { n: Node, i: usize } = null; // could use to save space when storing strings for each leaf node by only appending suffix to corrosponding output of a leaf parent node.
        // for (text) |c| {
        //     const i = hashChar(c);
        //     if (n.children[i] == null) {
        //         n.children[i] = try arena.create(TrieNode);
        //         n.children[i].?.* = .init;
        //     }
        //     n = n.children[i].?;
        // }
        // n.is_leaf = true;
        for (text) |c| {
            n = try n.getOrPutChild(t, c);
        }
        try t.words.put(t.alloc, n, try t.alloc.dupe(u8, text));
        // n.node(t).is_leaf = true;
    }

    pub fn searchPrefix(t: Trie, prefix: []const u8) Node {
        var n: Node = Node.root;
        // for (prefix) |c| {
        //     const i = hashChar(c);
        //     if (n.children[i]) |child| {
        //         n = child;
        //     } else return null;
        // }
        for (prefix) |c| {
            const child = n.searchChild(&t, c);
            if (false) {
                if (child != .null_node) {
                    n = child;
                } else return .null_node;
            } else {
                n = child;
            }
        }
        return n;
    }

    pub fn searchString(t: Trie, text: []const u8) bool {
        const child = t.searchPrefix(text);
        if (child != .null_node) {
            // return child.node(@constCast(&t)).is_leaf;
            return child.isLeaf(t);
        }
        return false;
    }
};

fn computeEdges(text: []const u8, word_start: usize, window: usize, padding: usize) [2]usize {
    // Could and maybe should change this to a function that only computes a and b
    var a: usize = @max(0, @as(isize, @intCast(word_start)) - @as(isize, @intCast(padding)));
    for (1..word_start - a + 1) |j| {
        const c = text[word_start - j];
        if (c == '\n' or c == '\t') {
            a = word_start - j + 1;
            break;
        }
    }
    var b: usize = @min(text.len, word_start + window + padding);
    for (word_start + window..b + 1) |j| {
        if (text[j] == '\n' or text[j] == '\t') {
            b = j;
            break;
        }
    }
    return [2]usize{ a, b };
}
pub fn searchMatches(stdout: *Io.Writer, t: Trie, heystack: []const u8, padding: usize) !void {
    var count: u32 = 0;
    var n: Trie.Node = .root;
    for (heystack, 0..) |c, i| {
        {
            var x = n;
            __guard = .{};
            while (true and __guard.i > 0) : (__guard.i -= 1) {
                if (t.words.get(x)) |word| {
                    count += 1;
                    const word_start = i - word.len;
                    const ab = computeEdges(heystack, word_start, word.len, padding);

                    try stdout.print("{s} | ({})\n", .{ heystack[ab[0]..ab[1]], word_start });
                    for (ab[0]..ab[1]) |j| {
                        const sym: u8 = if (word_start <= j and j < word_start + word.len) '^' else ' ';
                        try stdout.print("{c}", .{sym});
                    }
                    try stdout.print("\n", .{});
                    // std.debug.print("index: {}, word: |{s}|\n", .{ i - word.len, word });

                }
                const new_x = n.node(@constCast(&t)).failure_link;
                if (new_x == x) break;
                x = new_x;
            }
            assert(__guard.i > 0);
        }

        var child = n.searchChild(&t, c);
        __guard = .{};
        while (child == .null_node and __guard.i > 0) : (__guard.i -= 1) {
            n = n.node(@constCast(&t)).failure_link;
            child = n.searchChild(&t, c);
            if (n == .root and child == .null_node) {
                child = .root; // here is it not the child but for most paths it is
                break;
            }
        }
        assert(__guard.i > 0);
        n = child;
    }
    if (count == 0) {
        try stdout.print("NO MATCHES\n", .{});
    } else {
        try stdout.print("FOUND {}\n", .{count});
    }
    try stdout.flush();
}

pub fn printGraph(gpa: Allocator, w: *Io.Writer, t: *Trie) !void {
    try w.writeAll(
        \\digraph trie {
        // \\splines=false;
        \\splines=polylines;
        // \\rankdir=LR;
        \\node [shape=circle];
        \\
    );
    var queue: std.Deque(Trie.Node) = try .initCapacity(gpa, 1);
    defer queue.deinit(gpa);
    queue.pushBackAssumeCapacity(.root);

    while (queue.front()) |front| {
        const n_ptr = front.node(t);
        // if (n_ptr.is_leaf) {
        if (front.isLeaf(t.*)) {
            try w.print("n{} [shape=doublecircle];\n", .{@intFromEnum(front)});
        }
        if (n_ptr.failure_link != .root) {
            try w.print("n{} -> n{} [color=red, constraint=false];\n", .{ @intFromEnum(front), @intFromEnum(n_ptr.failure_link) });
        }
        try queue.ensureUnusedCapacity(gpa, n_ptr.children.items.len);
        for (n_ptr.children.items) |child| {
            try w.print("n{} -> n{} [label=\"{c}\"];\n", .{ @intFromEnum(front), @intFromEnum(child.node), child.char });
            queue.pushBackAssumeCapacity(child.node);
        }
        _ = queue.popFront();
    }
    try w.writeAll(
        \\}
        \\
    );
    // try w.writeByte('}');
}

pub fn printSuggestions(gpa: Allocator, t: *Trie, prefix: []const u8) !void {
    const root = t.searchPrefix(prefix);
    try printSuggestionsEx(gpa, t, prefix, root);
}
pub fn printSuggestionsEx(gpa: Allocator, t: *Trie, prefix: []const u8, root: Trie.Node) !void {
    const PrintState = struct {
        // n: *const Trie.TrieNode,
        n: Trie.Node,
        i: usize,
    };

    var stack: ArrayList(PrintState) = .empty;
    defer stack.deinit(gpa);
    try stack.append(gpa, .{ .n = root, .i = 0 });

    var string: ArrayList(u8) = try .initCapacity(gpa, prefix.len + 1);
    defer string.deinit(gpa);
    string.appendSliceAssumeCapacity(prefix);

    while (stack.items.len != 0) {
        const top: *PrintState = &stack.items[stack.items.len - 1];
        if (top.n.isLeaf(t.*) and top.i == 0) {
            std.debug.print("{s}\n", .{string.items});
        }
        const n_ptr = top.n.node(t);
        if (top.i >= n_ptr.children.items.len) {
            _ = string.pop();
            _ = stack.pop();
        } else {
            const kid = n_ptr.children.items[top.i];
            try string.append(gpa, kid.char);
            try stack.append(gpa, .{ .n = kid.node, .i = 0 });
            top.i += 1;
        }
    }
    if (false) {
        // fn dfs(n: anytype,str: []const u8) void {
        //     if (n.is_leaf) {
        //         print(str);
        //     }
        //     for (n.children()) |c| {
        //         // str += c.char;
        //         dfs(c.node,str);
        //     }
        //     // str.pop()
        // }
    }
}

const hashChar = hashCharSimple;

fn hashCharSimple(c: u8) usize {
    return c - 'a';
}

const std = @import("std");
const Io = std.Io;
const ArrayList = std.ArrayList;
// const AutoHashMap = std.AutoHashMap;
const HashMapUnmanaged = std.AutoHashMapUnmanaged;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const log = std.log.scoped(.aho_trivial);
const parseInt = std.fmt.parseInt;
