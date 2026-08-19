pub const Trie = struct {
    root: TrieNode,
    is_leaf: bool = false,

    pub const TrieNodeComplete = struct {
        is_leaf: bool,
        node: *const TrieNode,
    };

    pub const MemError = Allocator.Error;
    pub fn insertString(t: *Trie, arena: Allocator, text: []const u8) MemError!void {
        var n: *TrieNode = &t.root;
        var is_leaf_ptr: *bool = &t.is_leaf;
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
            const n_child = try n.getOrPutChild(arena, c);
            n = n_child.node;
            is_leaf_ptr = &n_child.is_leaf;
        }
        is_leaf_ptr.* = true;
    }

    pub fn searchPrefix(t: Trie, prefix: []const u8) ?TrieNodeComplete {
        var n: *const TrieNode = &t.root;
        var is_leaf = t.is_leaf;
        // for (prefix) |c| {
        //     const i = hashChar(c);
        //     if (n.children[i]) |child| {
        //         n = child;
        //     } else return null;
        // }
        for (prefix) |c| {
            if (@constCast(n).searchChild(c)) |child| {
                n = child.node;
                is_leaf = child.is_leaf;
            } else return null;
        }
        return .{ .is_leaf = is_leaf, .node = n };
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
    // is_leaf: bool = false, // #TODO: move into trienodechild to make it more compact

    pub const N = 'z' - 'a' + 1;

    pub const TrieNodeChild = struct {
        char: u8,
        is_leaf: bool = false,
        node: *TrieNode,
    };

    pub const TrieNodeChildren = ArrayList(TrieNodeChild);

    pub const init: TrieNode = .{};
    pub fn promote(t: TrieNode) Trie {
        return .{ .root = t };
    }

    pub fn searchChild(n: *TrieNode, c: u8) ?*TrieNodeChild {
        for (n.children.items) |*cn| {
            if (cn.char == c) {
                return cn;
            }
        }
        return null;
    }
    pub fn getOrPutChild(n: *TrieNode, allocator: Allocator, c: u8) !*TrieNodeChild {
        if (n.searchChild(c)) |child| {
            return child;
        }
        const new_cap = n.children.capacity + 1;
        try n.children.ensureTotalCapacityPrecise(allocator, new_cap);
        const slot = n.children.addOneAssumeCapacity();
        slot.char = c;
        slot.is_leaf = false;
        slot.node = try allocator.create(TrieNode);
        slot.node.* = .init;

        return slot;
    }
};

const hashChar = hashCharSimple;

fn hashCharSimple(c: u8) usize {
    return c - 'a';
}

const std = @import("std");
const ArrayList = std.ArrayList;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const log = std.log.scoped(.trie_compact);
