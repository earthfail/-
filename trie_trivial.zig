pub const Trie = struct {
    root: TrieNode,

    pub const MemError = Allocator.Error;
    pub fn insertString(t: *Trie, arena: Allocator, text: []const u8) MemError!void {
        var n: *TrieNode = &t.root;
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
            n = try n.getOrPutChild(arena, c);
        }
        n.is_leaf = true;
    }

    pub fn searchPrefix(t: Trie, prefix: []const u8) ?*const TrieNode {
        var n: *const TrieNode = &t.root;
        // for (prefix) |c| {
        //     const i = hashChar(c);
        //     if (n.children[i]) |child| {
        //         n = child;
        //     } else return null;
        // }
        for (prefix) |c| {
            if (@constCast(n).searchChild(c)) |child| {
                n = child;
            } else return null;
        }
        return n;
    }

    pub fn searchString(t: Trie, text: []const u8) bool {
        if (t.searchPrefix(text)) |n| {
            return n.is_leaf;
        }
        return false;
    }
};
pub const TrieNode = struct {
    // children: [N]?*TrieNode = [_]?*TrieNode{null} ** N,
    children: TrieNodeChildren = .empty,
    is_leaf: bool = false,

    pub const N = 'z' - 'a' + 1;

    pub const TrieNodeChild = struct { char: u8, node: *TrieNode };
    pub const TrieNodeChildren = ArrayList(TrieNodeChild);

    pub const init: TrieNode = .{};
    pub fn promote(t: TrieNode) Trie {
        return .{ .root = t };
    }

    pub fn searchChild(n: *TrieNode, c: u8) ?*TrieNode {
        for (n.children.items) |cn| {
            if (cn.char == c) {
                return cn.node;
            }
        }
        return null;
    }
    pub fn getOrPutChild(n: *TrieNode, allocator: Allocator, c: u8) !*TrieNode {
        if (n.searchChild(c)) |child| {
            return child;
        }
        const new_cap = n.children.capacity + 1;
        try n.children.ensureTotalCapacityPrecise(allocator, new_cap);
        const slot = n.children.addOneAssumeCapacity();
        slot.char = c;
        slot.node = try allocator.create(TrieNode);
        slot.node.* = .init;

        return slot.node;
    }
};

const hashChar = hashCharSimple;

fn hashCharSimple(c: u8) usize {
    return c - 'a';
}

const std = @import("std");
const ArrayList = std.ArrayList;
const AutoHashMap = std.AutoHashMap;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const log = std.log.scoped(.trie_trivial);
