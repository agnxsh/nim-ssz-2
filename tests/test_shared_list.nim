{.push raises: [].}
{.used.}

import
  std/random,
  unittest2,
  ../ssz_2/shared_list

import ssz_serialization except Digest, bytesPerChunk
import ssz_serialization/merkleization except
  Digest, bytesPerChunk, zeroHashes, mixInLength

const limit = 1 shl 20

type Balances = List[uint64, limit]

let spec = TreeSpec.init(uint64, 16, limit)

proc values(n: int): seq[uint64] =
  var res: seq[uint64]
  for i in 0 ..< n:
    res.add uint64(i)
  res

proc listOf(vals: openArray[uint64]): SharedList[uint64] =
  SharedList[uint64].init(spec, vals).expect("values fit the limit")

proc root(list: var SharedList[uint64]): Digest =
  list.commit()
  list.hashRoot()

proc fixedRoot(vals: seq[uint64]): Digest =
  hash_tree_root(Balances.init(vals))

proc emptyPoolPages(): int =
  var list = listOf([])
  list.dispose()
  list.referencedPages

suite "shared list":
  test "a built list roots as hash_tree_root":
    for n in [0, 1, 4, 5, 63, 64, 65, 1000]:
      var list = listOf(values(n))
      check list.hashRoot() == fixedRoot(values(n))
      list.dispose()

  test "appends past the capacity keep the root":
    var
      vals = @[3'u64]
      list = listOf(vals)
    for v in 0 ..< 300:
      check list.add(uint64(v)).isOk
      vals.add uint64(v)
      if v mod 37 == 0:
        check root(list) == fixedRoot(vals)
    check root(list) == fixedRoot(vals)
    var read: seq[uint64]
    for v in list:
      read.add v
    check read == vals
    list.dispose()

  test "a fork shares pages and each side keeps its own writes":
    let vals = values(5000)
    var a = listOf(vals)
    var b = a.fork()
    check b.hashRoot() == a.hashRoot()

    check:
      b.set(10, 99).isOk
      b.add(7).isOk
      a.set(4000, 1).isOk
    var
      aVals = vals
      bVals = vals
    aVals[4000] = 1
    bVals[10] = 99
    bVals.add 7
    check:
      root(a) == fixedRoot(aVals)
      root(b) == fixedRoot(bVals)
      a.get(10) == Opt.some(10'u64)
      b.get(4000) == Opt.some(4000'u64)
    a.dispose()
    b.dispose()

  test "a fork of an uncommitted list carries its writes":
    var
      vals = values(100)
      a = listOf(vals)
    check a.set(3, 55).isOk
    var b = a.fork()
    vals[3] = 55
    check:
      not b.isCommitted
      root(b) == fixedRoot(vals)
      root(a) == fixedRoot(vals)
    a.dispose()
    b.dispose()

  test "disposing every list frees every page":
    let baseline = emptyPoolPages()
    var a = listOf(values(3000))
    var b = a.fork()
    check b.set(0, 1).isOk
    discard root(b)
    var c = b.fork()
    c.migrateToProgressive()
    check c.add(5).isOk
    discard root(c)
    check a.add(1).isOk
    discard root(a)
    a.dispose()
    b.dispose()
    # The parked flat tree of the latest commit holds the pages of `a`.
    check c.referencedPages > baseline
    var d = c.fork()
    check d.set(1, 2).isOk
    d.commit()
    c.dispose()
    d.dispose()
    var e = listOf([])
    e.dispose()
    check e.referencedPages == baseline

  test "a progressive list roots as hash_tree_root of a seq":
    var
      rng = initRand(11)
      vals = values(100)
      list = SharedList[uint64].init(
        spec, vals, HashFormat.Progressive).expect("values fit the limit")
    check list.format == HashFormat.Progressive
    for round in 0 ..< 20:
      for _ in 0 ..< 40:
        let idx = rng.rand(vals.high)
        vals[idx] = rng.next()
        check list.set(idx, vals[idx]).isOk
      for _ in 0 ..< 60:
        vals.add rng.next()
        check list.add(vals[^1]).isOk
      check root(list) == hash_tree_root(vals)
    list.dispose()

  test "migration keeps forks in their own format":
    var
      vals = values(2000)
      fixed = listOf(vals)
      progressive = fixed.fork()
    progressive.migrateToProgressive()
    check:
      root(progressive) == hash_tree_root(vals)
      root(fixed) == fixedRoot(vals)
      fixed.set(5, 9).isOk
    vals[5] = 9
    check root(fixed) == fixedRoot(vals)
    fixed.dispose()
    progressive.dispose()

  test "bounds and limit errors":
    let small = TreeSpec.init(uint64, 16, 4)
    var list = SharedList[uint64].init(small, [1'u64, 2, 3]).expect("fits")
    check:
      list.set(3, 1) == Result[void, ListError].err(ListError.OutOfBounds)
      list.get(3).isNone
      list.add(4).isOk
      list.add(5) == Result[void, ListError].err(ListError.Full)
      SharedList[uint64].init(small, [1'u64, 2, 3, 4, 5]).isErr
    list.dispose()

  test "SSZ bytes of flat and committed lists":
    var
      vals = values(777)
      list = listOf(vals)
      committed, pending: seq[byte]
    var forked = list.fork()
    forked.appendSsz(committed)
    check list.set(1, 5).isOk
    vals[1] = 5
    list.appendSsz(pending)
    check:
      committed == SSZ.encode(Balances.init(values(777)))
      pending == SSZ.encode(Balances.init(vals))
    list.dispose()
    forked.dispose()

  test "random forks match per-fork reference values":
    var
      rng = initRand(99)
      lists = @[listOf(values(500))]
      refs = @[values(500)]
    for step in 0 ..< 300:
      let i = rng.rand(lists.high)
      case rng.rand(3)
      of 0:
        let idx = rng.rand(refs[i].high)
        refs[i][idx] = rng.next()
        check lists[i].set(idx, refs[i][idx]).isOk
      of 1:
        refs[i].add rng.next()
        check lists[i].add(refs[i][^1]).isOk
      of 2:
        check root(lists[i]) == fixedRoot(refs[i])
      else:
        if lists.len < 8:
          lists.add lists[i].fork()
          refs.add refs[i]
    for i in 0 ..< lists.len:
      check root(lists[i]) == fixedRoot(refs[i])
      lists[i].dispose()
