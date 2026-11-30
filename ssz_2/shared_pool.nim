{.push raises: [].}

import ./page_store

export page_store

type
  Segment = object
    pageData: seq[Digest]
    childrenPages: seq[PageId]
    childCounts: seq[uint32]
    refs: seq[uint32]
    used: int

  SharedPool* = object
    ## Page storage with one reference count per page.
    ##
    ## The count of a page is the number of table roots and parent child
    ## slots pointing at it. A commit takes one count per page its tree
    ## holds. A page whose count reaches zero is freed and releases its
    ## children.
    ##
    ## The counts are plain integers: a pool and the trees over it belong to
    ## one thread.
    pageNodes: int
    segmentPages: int
    segments: seq[Segment]
    free: array[bool, seq[PageId]]
      ## Freed ids per segment kind, indexed by "has children".
    filling: array[bool, int]
      ## The segment each kind takes fresh ids from, or -1.
    zeroPages: array[zeroHashesLen, PageId]
      ## The page of the all-zero subtree per depth. The pool holds one
      ## reference to each, so they are never freed.

template segmentOf(pool: SharedPool, id: PageId): int =
  int(id) div pool.segmentPages

template indexOf(pool: SharedPool, id: PageId): int =
  int(id) mod pool.segmentPages

func allocPage*(pool: var SharedPool, hasChildren: bool): PageId =
  let id =
    if pool.free[hasChildren].len > 0:
      pool.free[hasChildren].pop()
    else:
      var segment = pool.filling[hasChildren]
      if segment < 0 or pool.segments[segment].used == pool.segmentPages:
        doAssert (pool.segments.len + 1) * segmentBytes <= maxPoolBytes,
          "SharedPool: exceeds maxPoolBytes"
        let slots = pool.segmentPages * pool.pageNodes
        pool.segments.add Segment(
          pageData: newSeq[Digest](slots),
          childrenPages: newSeq[PageId](if hasChildren: slots else: 0),
          childCounts: newSeq[uint32](pool.segmentPages),
          refs: newSeq[uint32](pool.segmentPages))
        segment = pool.segments.high
        pool.filling[hasChildren] = segment
      inc pool.segments[segment].used
      PageId(segment * pool.segmentPages + pool.segments[segment].used - 1)
  pool.segments[pool.segmentOf(id)].refs[pool.indexOf(id)] = 1
  pool.segments[pool.segmentOf(id)].childCounts[pool.indexOf(id)] = 0
  id

func writeRow*(
    pool: var SharedPool, id: PageId, slot: int, row: openArray[Digest]) =
  let base = pool.indexOf(id) * pool.pageNodes + slot
  for i, digest in row:
    pool.segments[pool.segmentOf(id)].pageData[base + i] = digest

func setChild*(pool: var SharedPool, id: PageId, j: int, child: PageId) =
  let i = pool.indexOf(id)
  template segment: untyped = pool.segments[pool.segmentOf(id)]
  segment.childrenPages[i * pool.pageNodes + j] = child
  segment.childCounts[i] = max(segment.childCounts[i], uint32(j + 1))

func retain*(pool: var SharedPool, id: PageId) =
  ## Take one reference to `id`.
  template refs: untyped =
    pool.segments[pool.segmentOf(id)].refs[pool.indexOf(id)]
  doAssert refs != 0, "retained a free page"
  inc refs

func release*(pool: var SharedPool, id: PageId) =
  ## Drop one reference to `id`. The final release frees the page and
  ## releases its children.
  let
    s = pool.segmentOf(id)
    i = pool.indexOf(id)
  doAssert pool.segments[s].refs[i] != 0, "released a free page"
  dec pool.segments[s].refs[i]
  if pool.segments[s].refs[i] != 0:
    return
  let inner = pool.segments[s].childrenPages.len > 0
  for j in 0 ..< int(pool.segments[s].childCounts[i]):
    pool.release(pool.segments[s].childrenPages[i * pool.pageNodes + j])
  pool.free[inner].add id

func reuse*(pool: var SharedPool, id: PageId) =
  pool.retain(id)

func zeroPage*(pool: var SharedPool, depth: int): PageId =
  pool.retain(pool.zeroPages[depth])
  pool.zeroPages[depth]

func node*(pool: SharedPool, id: PageId, slot: int): Digest =
  pool.segments[pool.segmentOf(id)].pageData[
    pool.indexOf(id) * pool.pageNodes + slot]

func child*(pool: SharedPool, id: PageId, j: int): PageId =
  pool.segments[pool.segmentOf(id)].childrenPages[
    pool.indexOf(id) * pool.pageNodes + j]

func copyRow*(
    pool: SharedPool, id: PageId, slot: int, dst: var openArray[Digest]) =
  let base = pool.indexOf(id) * pool.pageNodes + slot
  for i in 0 ..< dst.len:
    dst[i] = pool.segments[pool.segmentOf(id)].pageData[base + i]

func init*(_: type SharedPool, pageNodes: int): SharedPool =
  var pool = SharedPool(
    pageNodes: pageNodes, segmentPages: segmentPages(pageNodes),
    filling: [-1, -1])
  pool.zeroPages = buildZeroPages(pool, pageNodes)
  pool

func referencedPages*(pool: SharedPool): int =
  ## Pages holding at least one reference, the zero pages included.
  var referenced = 0
  for segment in pool.segments:
    for refs in segment.refs:
      if refs != 0:
        inc referenced
  referenced
