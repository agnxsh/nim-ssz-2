{.push raises: [].}
{.used.}

import unittest2, ../ssz_2/page_snapshot

## Sixteen chunks in pages of four nodes: a root page over two pages of four
## leaf pages each, two chunks per leaf page.

const cap = 16 * 4

let p4 = TreeSpec.init(uint64, 4)

type Write = tuple[idx: int, v: uint64]

proc values(n: int, fill: uint64): seq[uint64] =
  ## `n` non-zero values, distinct per `fill`.
  var res: seq[uint64]
  for i in 0 ..< n:
    res.add (fill shl 32) or uint64(i + 1)
  res

proc treeOf(vals: openArray[uint64]): FlatTree[uint64] =
  FlatTree[uint64].fromValues(p4, cap, vals)

proc baseOf(pool: var PagePool, vals: openArray[uint64]): PageSnapshot =
  var tree = treeOf(vals)
  PageSnapshot.fromTree(tree, pool)

proc fork(
    pool: var PagePool, parent: PageSnapshot, writes: openArray[Write],
    appended: openArray[uint64]): PageSnapshot =
  ## `parent` with `writes` applied, and `appended` values added after them.
  var tree = FlatTree[uint64].init(p4)
  tree.load(pool, PageTable(), parent.table)
  for write in writes:
    tree[write.idx] = write.v
  for v in appended:
    tree.add v
  tree.rehash()
  var snapshot: PageSnapshot
  snapshot.commit(tree, pool, parent)
  snapshot

proc with(
    vals: openArray[uint64], writes: openArray[Write],
    appended: openArray[uint64]): seq[uint64] =
  var res = @vals
  for write in writes:
    res[write.idx] = write.v
  res.add appended
  res

proc holds(
    pool: PagePool, snapshot: PageSnapshot, vals: openArray[uint64]): bool =
  ## The snapshot reads back `vals` and roots as a tree built from them.
  for i, v in vals:
    if snapshot.table.get(p4, pool, uint64, i) != v:
      return false
  snapshot.table.len == vals.len and
    snapshot.table.hashRoot(p4, pool) == treeOf(vals).hashRoot()

proc pagesOf(vals: openArray[uint64]): int =
  ## Live pages of a pool holding only `vals`.
  var pool = PagePool.init(4)
  discard baseOf(pool, vals)
  pool.livePages

suite "page pool":
  test "finalizing a lineage keeps exactly the pages of the winner":
    # base <- a <- w, with a dead sibling d of a.
    var pool = PagePool.init(4)
    let
      vals = values(cap, 1)
      aVals = with(vals, [(0, 7'u64)], [])
      wVals = with(aVals, [(60, 8'u64)], [])
    var
      base = baseOf(pool, vals)
      a = fork(pool, base, [(0, 7'u64)], [])
      w = fork(pool, a, [(60, 8'u64)], [])
      d = fork(pool, base, [(32, 9'u64)], [])

    base.promote(p4, pool, w)
    a.release(p4, pool, base)
    d.release(p4, pool, base)
    w.release(p4, pool, base)

    check:
      holds(pool, base, wVals)
      pool.livePages == pagesOf(wVals)

  test "a released winner frees nothing the base holds":
    var pool = PagePool.init(4)
    let
      vals = values(cap, 1)
      wVals = with(vals, [(0, 7'u64)], [])
      w2Vals = with(wVals, [(4, 9'u64)], [])
    var
      base = baseOf(pool, vals)
      w = fork(pool, base, [(0, 7'u64)], [])
    base.promote(p4, pool, w)
    w.release(p4, pool, base)
    check:
      holds(pool, base, wVals)
      pool.livePages == pagesOf(wVals)

    var w2 = fork(pool, w, [(4, 9'u64)], [])
    base.promote(p4, pool, w2)
    w2.release(p4, pool, base)
    check:
      holds(pool, base, w2Vals)
      pool.livePages == pagesOf(w2Vals)

  test "promote never frees a zero page":
    # A fork growing into padding without writing it shares the zero page.
    var pool = PagePool.init(4)
    let
      vals = values(8, 1)
      grownVals = with(vals, [(0, 7'u64)], [0'u64, 0, 0, 0])
      writtenVals = with(grownVals, [(8, 5'u64), (0, 6'u64)], [])
    var
      base = baseOf(pool, vals)
      grown = fork(pool, base, [(0, 7'u64)], [0'u64, 0, 0, 0])
    base.promote(p4, pool, grown)
    grown.release(p4, pool, base)
    check holds(pool, base, grownVals)

    var written = fork(pool, base, [(8, 5'u64), (0, 6'u64)], [])
    base.promote(p4, pool, written)
    written.release(p4, pool, base)
    check:
      holds(pool, base, writtenVals)
      pool.livePages == pagesOf(writtenVals)

  test "release is idempotent and keeps the dead fork readable":
    var pool = PagePool.init(4)
    let vals = values(cap, 1)
    var
      base = baseOf(pool, vals)
      dead = fork(pool, base, [(0, 7'u64)], [])

    dead.release(p4, pool, base)
    let live = pool.livePages
    dead.release(p4, pool, base)

    check:
      pool.livePages == live
      live == pagesOf(vals)
      not dead.ownsPages
    for i in 0 ..< vals.len:
      discard dead.table.get(p4, pool, uint64, i)

  test "freed pages are handed out again":
    var pool = PagePool.init(4)
    let vals = values(cap, 1)
    var base = baseOf(pool, vals)
    for round in 0 ..< 50:
      var w = fork(pool, base, [(round mod cap, uint64(round) + 100)], [])
      base.promote(p4, pool, w)
      w.release(p4, pool, base)
    check pool.livePages == pagesOf(vals)
