{.push raises: [].}
{.used.}

import
  std/random,
  unittest2,
  ../ssz_2/[page_pool, tree_reader]

import ssz_serialization except Digest, bytesPerChunk
import ssz_serialization/merkleization except
  Digest, bytesPerChunk, zeroHashes, mixInLength

const limit = 1 shl 20

type
  Balances = List[uint64, limit]
  Participation = List[uint8, limit]
  Roots = List[Digest, limit]

let
  balances = TreeSpec.init(uint64, 16, limit)
  participation = TreeSpec.init(uint8, 256, limit)
  roots = TreeSpec.init(Digest, 32, limit)

proc values(n: int): seq[uint64] =
  var res: seq[uint64]
  for i in 0 ..< n:
    res.add uint64(i) * 7 + 1
  res

proc digestOf(v: int): Digest =
  var res: Digest
  res.data[0] = byte(v)
  res.data[1] = byte(v shr 8)
  res.data[31] = 0xa5
  res

suite "flat tree":
  test "fixed root matches hash_tree_root of a List":
    for n in [0, 1, 4, 5, 63, 64, 65, 1000, 4097]:
      let
        vals = values(n)
        tree = FlatTree[uint64].fromValues(balances, n, vals)
      check tree.hashRoot() == hash_tree_root(Balances.init(vals))

  test "progressive root matches hash_tree_root of a seq":
    for n in [0, 1, 4, 5, 20, 21, 84, 85, 340, 341, 5000]:
      let
        vals = values(n)
        tree = FlatTree[uint64].fromValues(
          balances, n, vals, HashFormat.Progressive)
      check tree.hashRoot() == hash_tree_root(vals)

  test "byte and digest elements match hash_tree_root":
    var
      bytes: seq[uint8]
      digests: seq[Digest]
    for i in 0 ..< 3000:
      bytes.add uint8(i mod 251)
      digests.add digestOf(i)
    check:
      FlatTree[uint8].fromValues(participation, 3000, bytes).hashRoot() ==
        hash_tree_root(Participation.init(bytes))
      FlatTree[Digest].fromValues(roots, 3000, digests).hashRoot() ==
        hash_tree_root(Roots.init(digests))
      FlatTree[Digest].fromValues(
        roots, 3000, digests, HashFormat.Progressive).hashRoot() ==
        hash_tree_root(digests)

  test "a vector root has no length mix-in":
    let
      spec = TreeSpec.init(uint64, 32, 8192, isList = false)
      vals = values(8192)
      tree = FlatTree[uint64].fromValues(spec, 8192, vals)
    var arr: array[8192, uint64]
    for i, v in vals:
      arr[i] = v
    check tree.hashRoot() == hash_tree_root(arr)

  test "scattered and bulk writes rehash to the rebuilt root":
    var
      rng = initRand(42)
      vals = values(20_000)
      tree = FlatTree[uint64].fromValues(balances, vals.len, vals)
    for round in 0 ..< 5:
      for _ in 0 ..< 500:
        let idx = rng.rand(vals.high)
        vals[idx] = rng.next()
        tree[idx] = vals[idx]
      for idx in 7000 ..< 7400:
        vals[idx] = uint64(round)
        tree[idx] = vals[idx]
      tree.rehash()
      check tree.hashRoot() == hash_tree_root(Balances.init(vals))

  test "writing the stored value marks nothing":
    var tree = FlatTree[uint64].fromValues(balances, 100, values(100))
    tree[5] = tree[5]
    check not tree.hasWrites

  test "addAt saturates at the uint64 bounds":
    var tree = FlatTree[uint64].fromValues(balances, 4, [5'u64, 5, 5, 5])
    tree.addAt(0, 10)
    tree.addAt(1, -3)
    tree.addAt(2, -9)
    tree[3] = high(uint64) - 1
    tree.addAt(3, 5)
    check:
      tree[0] == 15
      tree[1] == 2
      tree[2] == 0
      tree[3] == high(uint64)

  test "appends past the capacity grow and keep the root":
    var
      vals = @[3'u64]
      tree = FlatTree[uint64].fromValues(balances, 1, vals)
    for v in 0 ..< 3000:
      tree.add uint64(v)
      vals.add uint64(v)
      if v mod 37 == 0:
        tree.rehash()
        check tree.hashRoot() == hash_tree_root(Balances.init(vals))
    tree.rehash()
    var read: seq[uint64]
    for v in tree:
      read.add v
    check:
      tree.hashRoot() == hash_tree_root(Balances.init(vals))
      read == vals

  test "a progressive tree grows across segments":
    var
      rng = initRand(7)
      vals: seq[uint64]
      tree = FlatTree[uint64].fromValues(
        balances, 0, vals, HashFormat.Progressive)
    for v in 0 ..< 6000:
      tree.add uint64(v) + 1
      vals.add uint64(v) + 1
      if v mod 53 == 0:
        let idx = rng.rand(vals.high)
        vals[idx] = rng.next()
        tree[idx] = vals[idx]
        tree.rehash()
        check tree.hashRoot() == hash_tree_root(vals)

  test "a write range spanning segments rehashes every segment":
    var
      vals = values(4000)
      tree = FlatTree[uint64].fromValues(
        balances, vals.len, vals, HashFormat.Progressive)
    for idx in 2 ..< 3900:
      vals[idx] = uint64(idx) xor 0xdead
      tree[idx] = vals[idx]
    tree.rehash()
    check tree.hashRoot() == hash_tree_root(vals)

  test "migration to progressive matches hash_tree_root of a seq":
    var
      vals = values(5000)
      tree = FlatTree[uint64].fromValues(balances, vals.len, vals)
    tree[9] = 1
    vals[9] = 1
    tree.rehash()
    tree.migrateToProgressive()
    check tree.hashRoot() == hash_tree_root(vals)
    tree.add 77
    vals.add 77
    tree.rehash()
    check tree.hashRoot() == hash_tree_root(vals)

  test "fillZero and copyFrom":
    var
      vals = values(1000)
      tree = FlatTree[uint64].fromValues(balances, vals.len, vals)
      other = FlatTree[uint64].fromValues(balances, vals.len, vals)
    tree.fillZero()
    check tree.hashRoot() ==
      hash_tree_root(Balances.init(newSeq[uint64](1000)))
    other[3] = 4
    vals[3] = 4
    other.rehash()
    tree.copyFrom(other)
    check tree.hashRoot() == hash_tree_root(Balances.init(vals))

  test "SSZ bytes round trip through flat and paged trees":
    var
      pool = PagePool.init(16)
      vals = values(1234)
      tree = FlatTree[uint64].fromValues(balances, vals.len, vals)
      table: PageTable
      flat, paged, ranged: seq[byte]
    tree.commit(pool, table, Opt.none(PageTable))
    tree.appendSsz(flat)
    table.appendSsz(balances, pool, sizeof(uint64), paged)
    table.appendSszRange(balances, pool, sizeof(uint64), 400, 1000, ranged)
    check:
      flat == SSZ.encode(Balances.init(vals))
      paged == flat
      ranged == flat[400 * 8 ..< 1000 * 8]

  test "commit and load round trip across formats and capacities":
    var
      pool = PagePool.init(16)
      vals = values(700)
      writer = FlatTree[uint64].fromValues(balances, vals.len, vals)
      a, b, c: PageTable
    writer.commit(pool, a, Opt.none(PageTable))

    writer[10] = 99
    for v in 0 ..< 5000:
      writer.add uint64(v)
    writer.rehash()
    let rootB = writer.hashRoot()
    writer.commit(pool, b, Opt.some(a))

    writer.migrateToProgressive()
    writer[4000] = 1
    writer.rehash()
    let rootC = writer.hashRoot()
    writer.commit(pool, c, Opt.some(b))

    check:
      a.hashRoot(balances, pool) == hash_tree_root(Balances.init(vals))
      b.hashRoot(balances, pool) == rootB
      c.hashRoot(balances, pool) == rootC

    writer.load(pool, c, a)
    check:
      writer.len == 700
      writer.hashRoot() == a.hashRoot(balances, pool)
      writer[10] == vals[10]
    writer.load(pool, a, b)
    check writer.hashRoot() == rootB
    writer[0] = 12345
    writer.load(pool, b, c)
    check writer.hashRoot() == rootC

  test "a load after uncommitted writes restores the target":
    var
      pool = PagePool.init(16)
      vals = values(9000)
      writer = FlatTree[uint64].fromValues(balances, vals.len, vals)
      a, b: PageTable
    writer.commit(pool, a, Opt.none(PageTable))
    writer[8000] = 5
    writer.rehash()
    writer.commit(pool, b, Opt.some(a))
    let rootB = writer.hashRoot()

    writer[3] = 1
    writer[8999] = 2
    writer.rehash()
    writer.load(pool, b, a)
    check writer.hashRoot() == hash_tree_root(Balances.init(vals))
    writer.load(pool, a, b)
    check writer.hashRoot() == rootB
