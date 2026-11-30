{.push raises: [].}

import std/math, stew/bitops2, ./digest

export digest

## Contract between the hashing code and page storage.
##
## Hashing reaches committed pages only through the operations listed here,
## so a storage decides alone who owns a page and when it is freed.
##
## A page store `S` provides:
## * `node(store: S, id: PageId, slot: int): Digest`
## * `child(store: S, id: PageId, j: int): PageId`
## * `copyRow(store: S, id: PageId, slot: int, dst: var openArray[Digest])`
##
## A page allocator `A` is a page store that also provides:
## * `allocPage(alloc: var A, hasChildren: bool): PageId`
## * `writeRow(alloc: var A, id: PageId, slot: int, row: openArray[Digest])`
## * `setChild(alloc: var A, id: PageId, j: int, child: PageId)`
## * `reuse(alloc: var A, id: PageId)`, which shares the whole subtree of `id`
## * `zeroPage(alloc: var A, depth: int): PageId`, the page of an all-zero
##   subtree whose top node has Merkle depth `depth`
##
## Every page a committed tree holds comes from exactly one of `allocPage`,
## `reuse` and `zeroPage`.

type PageId* = uint32

const
  segmentBytes* = 1 shl 20
    ## Pages are allocated in segments of this many bytes.
  maxPoolBytes* = 1 shl 32

func segmentPages*(pageNodes: int): int =
  ## Pages of `pageNodes` nodes per segment.
  let pageBytes = pageNodes * sizeof(Digest)
  doAssert pageNodes >= 2 and isPowerOfTwo(pageNodes),
    "page size is a power of two of at least 2 nodes"
  doAssert pageBytes <= segmentBytes, "a page fits in one segment"
  segmentBytes div pageBytes

func buildZeroPages*[A](
    alloc: var A, pageNodes: int): array[zeroHashesLen, PageId] =
  ## The page of the all-zero subtree per depth. Pages are cut from the
  ## leaves up, so a depth fixes the row count and whether the page has
  ## children, which are zero pages themselves.
  mixin allocPage, writeRow, reuse, setChild
  let levelsPerPage = log2trunc(uint64(pageNodes))
  var
    pages: array[zeroHashesLen, PageId]
    row: seq[Digest]
  for depth in 0 ..< zeroHashesLen:
    let
      rows = depth mod levelsPerPage + 1
      children = if depth < levelsPerPage: 0 else: 1 shl rows
      id = alloc.allocPage(children != 0)
    for r in 0 ..< rows:
      row.setLen(1 shl r)
      for slot in row.mitems:
        slot = zeroHashes[depth - r]
      alloc.writeRow(id, 1 shl r, row)
    for j in 0 ..< children:
      let child = pages[depth - rows]
      alloc.reuse(child)
      alloc.setChild(id, j, child)
    pages[depth] = id
  pages
