{.push raises: [].}

import results, ./[page_format, page_store]

export page_format, page_store

type
  Segment = object
    ## `segmentBytes` of pages of one kind, fixed when the segment is created:
    ##
    ## - with children: pages over the bottom page level, each with one child
    ##   id per node in `childrenPages`;
    ## - without children: bottom-level pages, which hold the leaves;
    ##   `childrenPages` stays empty.
    pageData: seq[Digest]
    childrenPages: seq[PageId]
    used: int

  PagePool* = object
    ## Page storage for a single owner. The pool keeps no reference counts:
    ## the owner of every version of a tree frees pages explicitly, through
    ## `PageSnapshot`.
    pageNodes: int
    segmentPages: int
    segments: seq[Segment]
    free: array[bool, seq[PageId]]
      ## Freed ids per segment kind, indexed by "has children".
    filling: array[bool, Opt[int]]
      ## The segment each kind takes fresh ids from.
    zeroPages: array[zeroHashesLen, PageId]
      ## The page of the all-zero subtree per depth. The pool owns these, and
      ## they are never freed.

func pushSegment(pool: var PagePool, inner: bool): int =
  doAssert (pool.segments.len + 1) * segmentBytes <= maxPoolBytes,
    "PagePool: exceeds maxPoolBytes"
  let slots = pool.segmentPages * pool.pageNodes
  pool.segments.add Segment(
    pageData: newSeq[Digest](slots),
    childrenPages: newSeq[PageId](if inner: slots else: 0))
  pool.filling[inner] = Opt.some(pool.segments.high)
  pool.segments.high

func freshId(pool: var PagePool, inner: bool): PageId =
  let
    filling = pool.filling[inner]
    segment =
      if filling.isSome and pool.segments[filling.get].used < pool.segmentPages:
        filling.get
      else:
        pool.pushSegment(inner)
  inc pool.segments[segment].used
  PageId(segment * pool.segmentPages + pool.segments[segment].used - 1)

func allocPage*(pool: var PagePool, hasChildren: bool): PageId =
  if pool.free[hasChildren].len > 0:
    pool.free[hasChildren].pop()
  else:
    pool.freshId(hasChildren)

func writeRow*(
    pool: var PagePool, id: PageId, slot: int, row: openArray[Digest]) =
  let
    segment = int(id) div pool.segmentPages
    base = (int(id) mod pool.segmentPages) * pool.pageNodes + slot
  for i, digest in row:
    pool.segments[segment].pageData[base + i] = digest

func setChild*(pool: var PagePool, id: PageId, j: int, child: PageId) =
  let
    segment = int(id) div pool.segmentPages
    i = int(id) mod pool.segmentPages
  pool.segments[segment].childrenPages[i * pool.pageNodes + j] = child

func reuse*(pool: var PagePool, id: PageId) =
  ## Sharing costs nothing: a shared page stays the property of the tree
  ## that allocated it.
  discard

func zeroPage*(pool: var PagePool, depth: int): PageId =
  pool.zeroPages[depth]

func isZeroPage*(pool: PagePool, depth: int, id: PageId): bool =
  pool.zeroPages[depth] == id

func node*(pool: PagePool, id: PageId, slot: int): Digest =
  let
    segment = int(id) div pool.segmentPages
    i = int(id) mod pool.segmentPages
  pool.segments[segment].pageData[i * pool.pageNodes + slot]

func child*(pool: PagePool, id: PageId, j: int): PageId =
  let
    segment = int(id) div pool.segmentPages
    i = int(id) mod pool.segmentPages
  pool.segments[segment].childrenPages[i * pool.pageNodes + j]

func copyRow*(
    pool: PagePool, id: PageId, slot: int, dst: var openArray[Digest]) =
  let
    segment = int(id) div pool.segmentPages
    base = (int(id) mod pool.segmentPages) * pool.pageNodes + slot
  for i in 0 ..< dst.len:
    dst[i] = pool.segments[segment].pageData[base + i]

func init*(_: type PagePool, pageNodes: int): PagePool =
  var pool = PagePool(
    pageNodes: pageNodes, segmentPages: segmentPages(pageNodes))
  pool.zeroPages = buildZeroPages(pool, pageNodes)
  pool

func pageNodes*(pool: PagePool): int =
  pool.pageNodes

func livePages*(pool: PagePool): int =
  ## Pages handed out and not freed, the zero pages included.
  var live = 0
  for segment in pool.segments:
    live += segment.used
  live - pool.free[false].len - pool.free[true].len

func freePage*(pool: var PagePool, id: PageId) =
  let inner =
    pool.segments[int(id) div pool.segmentPages].childrenPages.len > 0
  pool.free[inner].add id

func freeUnshared*(
    pool: var PagePool, spec: TreeSpec, sub: Subtree, at: PagePos,
    old: PageId, kept: Opt[PageId]) =
  ## Free the pages under `old` down to where they meet the pages under
  ## `kept`. Zero pages belong to the pool and stay.
  if kept == Opt.some(old) or pool.isZeroPage(sub.depth(spec, at), old):
    return
  for j in 0 ..< sub.childCount(spec, at):
    let keptChild =
      if kept.isSome: Opt.some(pool.child(kept.get, j))
      else: Opt.none(PageId)
    pool.freeUnshared(
      spec, sub, sub.child(spec, at, j), pool.child(old, j), keptChild)
  pool.freePage(old)
