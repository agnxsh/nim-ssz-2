# ssz_2
# Copyright (c) 2026 Gattaca
# Licensed and distributed under
#   * MIT license (license terms in the root directory or at https://opensource.org/licenses/MIT).
# This file may not be copied, modified, or distributed except according to those terms.

{.push raises: [].}

## Times list hashing scenarios on a mainnet-sized list of balances, for
## `FlatTree` with a `PagePool` and for `HashList` of ssz_serialization.
##
## `FlatTree` is timed per stage:
## * write: storing the values and marking their chunks
## * rehash: hashing the marked paths, which yields the root
## * commit: storing the tree as copy-on-write pages
##
## `HashList` is timed per stage:
## * write: storing the values and clearing their cached hashes
## * root: `hash_tree_root`
##
## write + rehash of `FlatTree` covers the work of write + root of
## `HashList`. `HashList` has no stage matching commit. Every round asserts
## that both libraries produce the same root.

import
  std/[monotimes, random, strformat, times],
  ../ssz_2/[page_snapshot]

import ssz_serialization except Digest, bytesPerChunk
import ssz_serialization/merkleization except
  Digest, bytesPerChunk, zeroHashes, mixInLength

const
  entries = 2_300_000
  nonZero = 900_000
  limit = 1 shl 40

type
  Balances = HashList[uint64, limit]

  Timings = object
    ## Milliseconds per stage, summed over the rounds of a scenario.
    write, rehash, commit, load: float
    listCopy, listWrite, listRoot: float

template timed(body: untyped): float =
  ## Milliseconds `body` takes.
  block:
    let start = getMonoTime()
    body
    float(inNanoseconds(getMonoTime() - start)) / 1e6

proc ms(v: float): string =
  try:
    &"{v:>9.3f}"
  except ValueError:
    "        ?"

proc report(name: string, t: Timings, rounds: int, forked: bool) =
  let
    n = float(rounds)
    hashing = (t.write + t.rehash) / n
    total = (t.write + t.rehash + t.commit + t.load) / n
    listTotal = (t.listCopy + t.listWrite + t.listRoot) / n
  echo name
  echo "  FlatTree  write", ms(t.write / n), "  rehash", ms(t.rehash / n),
    "  = ", ms(hashing), "  commit", ms(t.commit / n),
    (if forked: "  load" & ms(t.load / n) else: ""),
    "  total", ms(total)
  echo "  HashList  write", ms(t.listWrite / n), "  root  ",
    ms(t.listRoot / n), "  = ", ms((t.listWrite + t.listRoot) / n),
    (if forked: "  copy  " & ms(t.listCopy / n) else: ""),
    "  total", ms(listTotal)

proc main() =
  let spec = TreeSpec.init(uint64, 16, limit)
  var
    rng = initRand(1)
    values = newSeq[uint64](entries)
  for i in 0 ..< nonZero:
    values[i] = 32_000_000_000'u64 + uint64(rng.rand(1_000_000))

  echo "milliseconds per round; `=` sums the stages both libraries share"

  var
    pool = PagePool.init(16)
    tree: FlatTree[uint64]
    base: PageSnapshot
    list: Balances
    build: Timings
  build.rehash = timed:
    tree = FlatTree[uint64].fromValues(spec, entries, values)
  build.commit = timed:
    base = PageSnapshot.fromTree(tree, pool)
  build.listWrite = timed:
    list = Balances.init(values)
  var listRoot: Digest
  build.listRoot = timed:
    listRoot = hash_tree_root(list)
  doAssert tree.hashRoot() == listRoot
  report("build (FlatTree hashes while building)", build, 1, false)

  for writes in [500, 2000, nonZero]:
    let rounds = if writes == nonZero: 3 else: 20
    var t: Timings
    for round in 0 ..< rounds:
      var updates: seq[(int, uint64)]
      for i in 0 ..< writes:
        let idx = if writes == nonZero: i else: rng.rand(nonZero - 1)
        updates.add (idx, 31_000_000_000'u64 + uint64(rng.rand(1_000_000)))

      var fork: PageSnapshot
      t.write += (timed do:
        for (idx, v) in updates:
          tree[idx] = v)
      t.rehash += (timed do:
        tree.rehash())
      t.commit += (timed do:
        fork.commit(tree, pool, base))
      t.listWrite += (timed do:
        for (idx, v) in updates:
          list[idx] = v)
      t.listRoot += (timed do:
        listRoot = hash_tree_root(list))
      doAssert tree.hashRoot() == listRoot
      doAssert fork.table.hashRoot(spec, pool) == listRoot

      base.promote(spec, pool, fork)
      fork.release(spec, pool, base)
    report(&"{writes} writes", t, rounds, false)

  # Two versions alive at once: the parent stays readable while the fork is
  # written. `FlatTree` commits the fork over the parent and then loads the
  # parent again; `HashList` copies the list.
  const forkRounds = 10
  var t: Timings
  for round in 0 ..< forkRounds:
    var updates: seq[(int, uint64)]
    for i in 0 ..< 500:
      updates.add (
        rng.rand(nonZero - 1), 30_000_000_000'u64 + uint64(rng.rand(1_000)))

    var
      fork: PageSnapshot
      forked: Balances
    t.write += (timed do:
      for (idx, v) in updates:
        tree[idx] = v)
    t.rehash += (timed do:
      tree.rehash())
    t.commit += (timed do:
      fork.commit(tree, pool, base))
    let forkRoot = tree.hashRoot()
    t.load += (timed do:
      tree.load(pool, fork.table, base.table))
    t.listCopy += (timed do:
      forked = list)
    t.listWrite += (timed do:
      for (idx, v) in updates:
        forked[idx] = v)
    t.listRoot += (timed do:
      listRoot = hash_tree_root(forked))
    doAssert forkRoot == listRoot
    doAssert tree.hashRoot() == hash_tree_root(list)
    fork.release(spec, pool, base)
  report("fork + 500 writes, parent kept", t, forkRounds, true)

main()
