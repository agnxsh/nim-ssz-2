{.push raises: [].}
{.used.}

import unittest2, ../ssz_2/subtree_hashing

func filled(v: int): Digest =
  var res: Digest
  for b in res.data.mitems:
    b = byte(v)
  res

suite "subtree hashing":
  test "rehash of scattered leaves matches a rebuild":
    const cap = 1 shl 10
    var nodes = newSeq[Digest](2 * cap)
    for i in 0 ..< cap:
      nodes[cap + i] = filled(i)
    buildSubtreeHashes(nodes, 0, cap, cap, cap)

    var dirty: seq[NodeRange]
    for i in countup(0, cap - 65, 7):
      dirty.add NodeRange(start: uint32(i), stop: uint32(i + 1))
    dirty.add NodeRange(start: uint32(cap - 40), stop: uint32(cap))
    for range in dirty:
      for i in int(range.start) ..< int(range.stop):
        nodes[cap + i] = filled(0xff)
    rehashSubtree(nodes, 0, cap, cap, dirty)

    var rebuilt = nodes
    buildSubtreeHashes(rebuilt, 0, cap, cap, cap)
    check nodes == rebuilt

  test "zero leaves take precomputed zero hashes":
    const cap = 64
    var nodes = newSeq[Digest](2 * cap)
    for i in 0 ..< 5:
      nodes[cap + i] = filled(i + 1)
    buildSubtreeHashes(nodes, 0, cap, cap, 5)
    var full = nodes
    buildSubtreeHashes(full, 0, cap, cap, cap)
    check:
      nodes == full
      nodes[3] == zeroHashes[5]
