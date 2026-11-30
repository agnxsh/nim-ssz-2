{.push raises: [].}

import ./[chunk_bits, digest]

export chunk_bits, digest

## Hashing of one binary subtree stored in a node array.
##
## The subtree has `capacity` leaves, a power of two. Its internal nodes sit
## in heap order from `internalStart`: the root at `internalStart + 1`, and
## node `i` over nodes `2 * i` and `2 * i + 1`. Its leaves sit contiguously
## from `leavesStart`. A subtree of one leaf has no internal node.

const runBatch = 16
  ## Pairs per batched call for scattered writes: one full SIMD group.

type RunBatch = object
  pairs: array[2 * runBatch, Digest]
  parents: array[runBatch, int]
  len: int

func buildSubtreeHashes*(
    nodes: var openArray[Digest],
    internalStart, capacity, leavesStart, nonZero: int) =
  ## Hash every internal node. Leaves from index `nonZero` on are zero, so
  ## the nodes over them take precomputed zero hashes.
  if capacity <= 1:
    return
  var
    level = capacity shr 1
    filled = (min(nonZero, capacity) + 1) div 2
    zeroDepth = 2
  hashPairsWithin(nodes, internalStart + level, leavesStart, filled)
  for i in internalStart + level + filled ..< internalStart + capacity:
    nodes[i] = zeroHashes[1]

  while level > 1:
    let
      parent = level shr 1
      nextFilled = (filled + 1) div 2
    hashPairsWithin(
      nodes, internalStart + parent, internalStart + level, nextFilled)
    for i in internalStart + parent + nextFilled ..< internalStart + level:
      nodes[i] = zeroHashes[zeroDepth]
    level = parent
    filled = nextFilled
    inc zeroDepth

func flush(batch: var RunBatch, nodes: var openArray[Digest]) =
  var hashed {.noinit.}: array[runBatch, Digest]
  hashPairs(
    hashed.toOpenArray(0, batch.len - 1),
    batch.pairs.toOpenArray(0, 2 * batch.len - 1))
  for i in 0 ..< batch.len:
    nodes[batch.parents[i]] = hashed[i]
  batch.len = 0

func dedupParents(
    dirty: var openArray[NodeRange], len: int, base: uint32): int =
  ## Replace the `len` sorted ranges with the ranges of their parents, merged
  ## where they touch, and return the number of ranges left.
  var n = 0
  for j in 0 ..< len:
    let parent = NodeRange(
      start: base + (dirty[j].start shr 1),
      stop: base + ((dirty[j].stop - 1) shr 1) + 1)
    if n > 0 and parent.start <= dirty[n - 1].stop:
      dirty[n - 1].stop = max(dirty[n - 1].stop, parent.stop)
    else:
      dirty[n] = parent
      inc n
  n

func hashRuns(
    nodes: var openArray[Digest], dirty: openArray[NodeRange], len: int,
    internalStart, childStart, childBase: int) =
  ## Hash the parents in `dirty`, given as internal node indices. The
  ## children of parent `p` sit at `childStart + 2 * (p - childBase)`.
  ## Short runs share batched calls, so scattered writes fill whole SIMD
  ## groups.
  var batch: RunBatch
  for r in 0 ..< len:
    let
      lo = int(dirty[r].start)
      hi = int(dirty[r].stop)
    if hi - lo >= runBatch:
      hashPairsWithin(
        nodes, internalStart + lo, childStart + 2 * (lo - childBase), hi - lo)
      continue
    for parent in lo ..< hi:
      let child = childStart + 2 * (parent - childBase)
      batch.pairs[2 * batch.len] = nodes[child]
      batch.pairs[2 * batch.len + 1] = nodes[child + 1]
      batch.parents[batch.len] = internalStart + parent
      inc batch.len
      if batch.len == runBatch:
        batch.flush(nodes)
  if batch.len > 0:
    batch.flush(nodes)

func rehashSubtree*(
    nodes: var openArray[Digest],
    internalStart, capacity, leavesStart: int,
    dirty: var openArray[NodeRange]) =
  ## Rehash the paths over the leaves in `dirty`: sorted, disjoint ranges of
  ## leaf indices local to the subtree. `dirty` is consumed as scratch space.
  if capacity <= 1 or dirty.len == 0:
    return
  let bottom = capacity shr 1
  var len = dedupParents(dirty, dirty.len, uint32(bottom))
  hashRuns(nodes, dirty, len, internalStart, leavesStart, bottom)

  var level = bottom
  while level > 1:
    len = dedupParents(dirty, len, 0)
    level = level shr 1
    hashRuns(nodes, dirty, len, internalStart, internalStart, 0)
