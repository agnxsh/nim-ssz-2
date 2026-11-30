{.push raises: [].}

import
  stew/bitops2,
  ./[chunk_writes, page_table, subtree_hashing]

export page_table

type
  AllocatedPage* = object
    ## A page one commit allocated.
    topNode*: uint32 ## Flat-tree node held in slot 1 of the page.
    id*: PageId

  FlatTree*[T: SszScalar] = object
    ## The Merkle tree of one SSZ list or vector, as one flat array of nodes.
    ##
    ## The internal nodes come first, in heap order: the root at index 1, and
    ## node `i` over nodes `2 * i` and `2 * i + 1`. The leaves follow and pack
    ## the values, so the tree is also the value store. A progressive tree
    ## holds one such heap per segment, then every leaf.
    ##
    ## A write marks its leaf chunk. `rehash` hashes the marked paths level by
    ## level in batched calls. `commit` cuts the array into copy-on-write
    ## pages, and `load` copies the pages of a committed tree into the array.
    spec: TreeSpec
    format: TreeFormat
    nodes: seq[Digest]
    count: int
    writes: ChunkWrites

func spec*(tree: FlatTree): TreeSpec =
  tree.spec

func format*(tree: FlatTree): TreeFormat =
  tree.format

func len*(tree: FlatTree): int =
  ## Number of values.
  tree.count

func node*(tree: FlatTree, n: int): Digest =
  tree.nodes[n]

func hasWrites*(tree: FlatTree): bool =
  ## Whether a chunk was written since the latest load or commit.
  not tree.writes.isEmpty

func hasPendingRehash*(tree: FlatTree): bool =
  tree.writes.hasUnhashed

func dataStart(tree: FlatTree): int =
  tree.format.dataStart(tree.spec)

func chunkCount(tree: FlatTree): int =
  divCeil(tree.count, tree.spec.valsPerChunk)

func buildSegment(tree: var FlatTree, k, nonZeroChunks: int) =
  let
    segmentChunks = 1 shl (2 * k)
    segmentStart = progressiveSegmentStart[k]
    nonZero = min(max(nonZeroChunks - segmentStart, 0), segmentChunks)
  buildSubtreeHashes(
    tree.nodes, tree.spec.segmentOffset[k], segmentChunks,
    tree.dataStart + segmentStart, nonZero)

func build(tree: var FlatTree, nonZeroChunks: int) =
  ## Hash every internal node, given that chunks from `nonZeroChunks` on are
  ## zero.
  case tree.format.kind
  of HashFormat.Fixed:
    let capacity = tree.format.chunkCapacity
    buildSubtreeHashes(tree.nodes, 0, capacity, capacity, nonZeroChunks)
  of HashFormat.Progressive:
    for k in 0 .. tree.format.lastSegment:
      tree.buildSegment(k, nonZeroChunks)

func initFormat(
    spec: TreeSpec, capacity: int, format: HashFormat): TreeFormat =
  let chunks = divCeil(capacity, spec.valsPerChunk)
  case format
  of HashFormat.Fixed:
    TreeFormat.fixed(int(nextPow2(uint64(max(chunks, 1)))))
  of HashFormat.Progressive:
    TreeFormat.progressive(progressiveLastSegmentFor(chunks))

func init*[T](_: type FlatTree[T], spec: TreeSpec): FlatTree[T] =
  ## An empty tree, to be filled by `load`.
  doAssert spec.valsPerChunk == valsPerChunk(T),
    "tree spec matches the element type"
  FlatTree[T](spec: spec)

func fromLeaves*[T](
    _: type FlatTree[T], spec: TreeSpec, capacity, count: int,
    leaves: openArray[Digest], format = HashFormat.Fixed): FlatTree[T] =
  ## A hashed tree of `count` values packed in `leaves`, with room for
  ## `capacity` values.
  doAssert capacity >= count, "capacity covers the values"
  doAssert leaves.len == divCeil(count, valsPerChunk(T)),
    "one leaf chunk per packed group of values"
  var tree = FlatTree[T].init(spec)
  tree.format = initFormat(spec, capacity, format)
  tree.nodes = newSeq[Digest](tree.format.numNodes(spec))
  tree.count = count
  tree.writes.resize(tree.format.dataCapacity)
  let dataStart = tree.dataStart
  var nonZero = leaves.len
  while nonZero > 0 and leaves[nonZero - 1] == zeroHashes[0]:
    dec nonZero
  if nonZero > 0:
    copyMem(
      addr tree.nodes[dataStart], unsafeAddr leaves[0],
      nonZero * sizeof(Digest))
  tree.build(nonZero)
  tree

func fromValues*[T](
    _: type FlatTree[T], spec: TreeSpec, capacity: int,
    values: openArray[T], format = HashFormat.Fixed): FlatTree[T] =
  ## A hashed tree of `values`, with room for `capacity` values.
  FlatTree[T].fromLeaves(
    spec, capacity, values.len, packChunks(values), format)

func `[]`*[T](tree: FlatTree[T], idx: int): T =
  doAssert idx >= 0 and idx < tree.count, "index out of range"
  let perChunk = tree.spec.valsPerChunk
  tree.nodes[tree.dataStart + idx div perChunk].lane(T, idx mod perChunk)

iterator items*[T](tree: FlatTree[T]): T =
  let
    perChunk = tree.spec.valsPerChunk
    dataStart = tree.dataStart
  for idx in 0 ..< tree.count:
    yield tree.nodes[dataStart + idx div perChunk].lane(T, idx mod perChunk)

func appendSsz*[T](tree: FlatTree[T], output: var seq[byte]) =
  ## Append the SSZ bytes of every value, read straight from the leaves.
  let bytes = tree.count * sizeof(T)
  if bytes > 0:
    let offset = output.len
    output.setLen(offset + bytes)
    copyMem(addr output[offset], unsafeAddr tree.nodes[tree.dataStart], bytes)

func `[]=`*[T](tree: var FlatTree[T], idx: int, v: T) =
  ## Write `v` at `idx` and mark its chunk for rehashing. Writing the stored
  ## value marks nothing.
  doAssert idx >= 0 and idx < tree.count, "index out of range"
  let
    perChunk = tree.spec.valsPerChunk
    chunk = idx div perChunk
    lane = idx mod perChunk
    leaf = tree.dataStart + chunk
  if tree.nodes[leaf].lane(T, lane) == v:
    return
  tree.nodes[leaf].setLane(lane, v)
  tree.writes.mark(chunk)

func addAt*(tree: var FlatTree[uint64], idx: int, delta: int64) =
  ## Add `delta` to the value at `idx`, saturating at the `uint64` bounds.
  let
    old = tree[idx]
    updated =
      if delta >= 0:
        let sum = old + uint64(delta)
        if sum < old: high(uint64) else: sum
      else:
        let magnitude = not uint64(delta) + 1
        if magnitude > old: 0'u64 else: old - magnitude
  tree[idx] = updated

func rehashProgressive(tree: var FlatTree) =
  let dataStart = tree.dataStart
  template unhashed: untyped = tree.writes.unhashedRanges
  var start = 0
  while start < unhashed.len:
    let
      k = progressiveSegmentOfChunk(int(unhashed[start].start))
      segmentStart = uint32(progressiveSegmentStart[k])
      segmentStop = uint32(progressiveSegmentStart[k + 1])
    var stop = start
    while stop < unhashed.len and unhashed[stop].start < segmentStop:
      inc stop

    # The final range may spill into the following segment, so it is cut at
    # the boundary and only its head is hashed in this pass. The tail then
    # takes the slot of the head, where the following pass picks it up as its
    # first range.
    let spill = unhashed[stop - 1].stop > segmentStop
    var tail: NodeRange
    if spill:
      tail = NodeRange(start: segmentStop, stop: unhashed[stop - 1].stop)
      unhashed[stop - 1].stop = segmentStop

    for i in start ..< stop:
      unhashed[i].start -= segmentStart
      unhashed[i].stop -= segmentStart
    rehashSubtree(
      tree.nodes, tree.spec.segmentOffset[k], 1 shl (2 * k),
      dataStart + int(segmentStart),
      unhashed.toOpenArray(start, stop - 1))
    start = stop
    if spill:
      dec start
      unhashed[start] = tail

func rehash*(tree: var FlatTree) =
  ## Hash the paths over every chunk written since the latest rehash.
  tree.writes.takeUnhashed()
  if tree.writes.unhashedRanges.len == 0:
    return
  case tree.format.kind
  of HashFormat.Fixed:
    let capacity = tree.format.chunkCapacity
    rehashSubtree(
      tree.nodes, 0, capacity, capacity, tree.writes.unhashedRanges)
  of HashFormat.Progressive:
    tree.rehashProgressive()

func moveNodes(nodes: var seq[Digest], src, dst, len: int) =
  if len > 0:
    moveMem(addr nodes[dst], addr nodes[src], len * sizeof(Digest))

func growFixed(tree: var FlatTree) =
  ## Double the capacity. The current tree becomes the left child of the
  ## grown root, so only that root is hashed.
  let
    oldMax = tree.format.chunkCapacity
    newMax = 2 * oldMax
    depth = log2trunc(uint64(oldMax))
  tree.nodes.setLen(2 * newMax)
  tree.nodes.moveNodes(oldMax, newMax, oldMax)
  for i in newMax + oldMax ..< 2 * newMax:
    tree.nodes[i] = zeroHashes[0]
  # Deepest level first: each destination lies past every source still to
  # move.
  for level in countdown(depth - 1, 0):
    let start = 1 shl level
    tree.nodes.moveNodes(start, 2 * start, start)
    for i in 3 * start ..< 4 * start:
      tree.nodes[i] = zeroHashes[depth - level]
  tree.nodes[1] = hashPair(tree.nodes[2], tree.nodes[3])

  tree.format = TreeFormat.fixed(newMax)
  tree.writes.resize(newMax)
  tree.writes.markAllHashed()

func growProgressive(tree: var FlatTree) =
  ## Add one segment. The leaves move to their place in the grown layout,
  ## and only the added segment is hashed.
  let
    old = tree.format
    grown = TreeFormat.progressive(old.lastSegment + 1)
    oldStart = old.dataStart(tree.spec)
    grownStart = grown.dataStart(tree.spec)
  tree.nodes.setLen(grown.numNodes(tree.spec))
  tree.nodes.moveNodes(oldStart, grownStart, old.dataCapacity)
  for i in grownStart + old.dataCapacity ..< tree.nodes.len:
    tree.nodes[i] = zeroHashes[0]

  tree.format = grown
  tree.buildSegment(grown.lastSegment, 0)
  tree.writes.resize(grown.dataCapacity)
  tree.writes.markAllHashed()

func appendEmpty*(tree: var FlatTree): int =
  ## Append a zero value and return its index. An append past the capacity
  ## grows the tree with copies and a single hash.
  doAssert tree.spec.isList, "a vector has fixed length"
  doAssert tree.count < tree.spec.sszLimit, "list is at its SSZ limit"
  let idx = tree.count
  inc tree.count
  if tree.chunkCount > tree.format.dataCapacity:
    case tree.format.kind
    of HashFormat.Fixed: tree.growFixed()
    of HashFormat.Progressive: tree.growProgressive()
  idx

func add*[T](tree: var FlatTree[T], v: T) =
  ## Append `v`.
  let idx = tree.appendEmpty()
  tree[idx] = v

func migrateToProgressive*[T](tree: var FlatTree[T]) =
  ## Switch a fixed tree to the EIP-7916 progressive layout. The whole tree
  ## is rehashed.
  if tree.format.kind == HashFormat.Progressive:
    return
  let
    capacity = tree.format.chunkCapacity
    chunks = tree.chunkCount
  tree = FlatTree[T].fromLeaves(
    tree.spec, capacity * tree.spec.valsPerChunk, tree.count,
    tree.nodes.toOpenArray(capacity, capacity + chunks - 1),
    HashFormat.Progressive)
  tree.writes.markAllHashed()

func copyFrom*[T](tree: var FlatTree[T], src: FlatTree[T]) =
  ## Overwrite every node with the nodes of `src`, a hashed tree of the same
  ## layout and length.
  doAssert tree.format == src.format, "source has the same format"
  doAssert tree.count == src.count, "source has the same length"
  doAssert not src.hasPendingRehash, "source is hashed"
  tree.nodes = src.nodes
  tree.writes.clear()
  tree.writes.markAllHashed()

func fillZero*(tree: var FlatTree) =
  ## Set every value to zero.
  for i in tree.dataStart ..< tree.nodes.len:
    tree.nodes[i] = zeroHashes[0]
  tree.build(0)
  tree.writes.clear()
  tree.writes.markAllHashed()

func loadPage[S](
    tree: var FlatTree, pages: S, sub: Subtree, at: PagePos,
    loaded: Opt[PageId], target: PageId) =
  mixin child, copyRow
  let chunks = sub.chunksUnder(tree.spec, at)
  if loaded == Opt.some(target) and
      not tree.writes.touches(chunks.start, chunks.stop):
    return
  for row in sub.rowsOf(tree.spec, at):
    pages.copyRow(
      target, row.len, tree.nodes.toOpenArray(row.node, row.node + row.len - 1))
  for j in 0 ..< sub.childCount(tree.spec, at):
    let loadedChild =
      if loaded.isSome: Opt.some(pages.child(loaded.get, j))
      else: Opt.none(PageId)
    tree.loadPage(
      pages, sub, sub.child(tree.spec, at, j), loadedChild,
      pages.child(target, j))

func load*[S](
    tree: var FlatTree, pages: S, loaded: PageTable, target: PageTable) =
  ## Copy the committed tree `target` into the array. `loaded` is the table
  ## the array matches outside its written chunks, so only pages that differ
  ## or hold writes are copied. An empty `loaded` table, or one in another
  ## format, copies every page.
  ##
  ## Equal page ids prove equal content only while those pages are live:
  ## `loaded` names a tree whose pages were not freed.
  let
    format = target.format
    sameFormat = loaded.format == format and tree.format == format
  tree.nodes.setLen(format.numNodes(tree.spec))
  if not sameFormat:
    tree.writes.clear()
  tree.format = format
  for s in 0 ..< format.subtreeCount:
    let
      sub = Subtree.init(format, tree.spec, s)
      loadedRoot =
        if sameFormat and s < loaded.rootCount: Opt.some(loaded.root(s))
        else: Opt.none(PageId)
    tree.loadPage(pages, sub, sub.root(tree.spec), loadedRoot, target.root(s))

  tree.count = target.len
  tree.writes.clear()
  tree.writes.resize(format.dataCapacity)

func commitPage[A](
    tree: FlatTree, alloc: var A, sub: Subtree, at: PagePos,
    parent: Opt[PageId], allocated: ptr seq[AllocatedPage]): PageId =
  mixin child, reuse, zeroPage, allocPage, writeRow, setChild
  let chunks = sub.chunksUnder(tree.spec, at)
  if parent.isSome and not tree.writes.touches(chunks.start, chunks.stop):
    alloc.reuse(parent.get)
    return parent.get

  # A subtree is all zero iff its root is the zero hash of its depth: the
  # collision resistance the Merkle tree rests on.
  let
    topNode = sub.topNode(tree.spec, at)
    depth = sub.depth(tree.spec, at)
    children = sub.childCount(tree.spec, at)
  if tree.nodes[topNode] == zeroHashes[depth]:
    return alloc.zeroPage(depth)

  let id = alloc.allocPage(children != 0)
  for row in sub.rowsOf(tree.spec, at):
    alloc.writeRow(
      id, row.len, tree.nodes.toOpenArray(row.node, row.node + row.len - 1))
  if allocated != nil:
    allocated[].add AllocatedPage(topNode: uint32(topNode), id: id)
  for j in 0 ..< children:
    let parentChild =
      if parent.isSome: Opt.some(alloc.child(parent.get, j))
      else: Opt.none(PageId)
    alloc.setChild(
      id, j,
      tree.commitPage(
        alloc, sub, sub.child(tree.spec, at, j), parentChild, allocated))
  id

func commitImpl[A](
    tree: var FlatTree, alloc: var A, dst: var PageTable,
    parent: Opt[PageTable], allocated: ptr seq[AllocatedPage]) =
  doAssert not tree.writes.hasUnhashed, "commit follows rehash"
  let
    format = tree.format
    shares = parent.isSome and parent.get.format == format
  var roots: seq[PageId]
  for s in 0 ..< format.subtreeCount:
    let
      sub = Subtree.init(format, tree.spec, s)
      parentRoot =
        if shares: Opt.some(parent.get.root(s)) else: Opt.none(PageId)
    roots.add tree.commitPage(
      alloc, sub, sub.root(tree.spec), parentRoot, allocated)
  dst.set(format, tree.count, roots)
  tree.writes.clear()

func commit*[A](
    tree: var FlatTree, alloc: var A, dst: var PageTable,
    parent: Opt[PageTable]) =
  ## Commit the hashed tree into `dst`. Pages without writes are shared with
  ## `parent`, pages with writes are allocated, and all-zero subtrees share
  ## the zero page of their depth. A parent in another format, or none,
  ## shares nothing.
  tree.commitImpl(alloc, dst, parent, nil)

func commit*[A](
    tree: var FlatTree, alloc: var A, dst: var PageTable,
    parent: Opt[PageTable], allocated: var seq[AllocatedPage]) =
  ## Commit the hashed tree into `dst`, and append every allocated page to
  ## `allocated`.
  tree.commitImpl(alloc, dst, parent, addr allocated)
