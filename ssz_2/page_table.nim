{.push raises: [].}

import stew/bitops2, ./[page_format, page_store]

export page_format, page_store

const maxRoots = 32

type PageTable* = object
  ## A committed tree: one root page per subtree, with every other page
  ## reached through the children of a page. A page id names its whole
  ## subtree, so trees share every page they did not write. A table owns no
  ## page: freeing is the business of the storage.
  roots: array[maxRoots, PageId]
  rootCount: int
  format: TreeFormat
  count: int

func set*(
    table: var PageTable, format: TreeFormat, count: int,
    roots: openArray[PageId]) =
  doAssert roots.len <= maxRoots
  for i, root in roots:
    table.roots[i] = root
  table.rootCount = roots.len
  table.format = format
  table.count = count

func rootCount*(table: PageTable): int =
  table.rootCount

func root*(table: PageTable, s: int): PageId =
  doAssert s < table.rootCount
  table.roots[s]

func len*(table: PageTable): int =
  ## Number of values in the committed tree.
  table.count

func format*(table: PageTable): TreeFormat =
  table.format

func samePages*(a, b: PageTable): bool =
  a.format == b.format and
    a.roots.toOpenArray(0, a.rootCount - 1) ==
      b.roots.toOpenArray(0, b.rootCount - 1)

func pageOf*[S](
    table: PageTable, spec: TreeSpec, store: S, n: int): (PageId, int) =
  ## The page holding flat-tree node `n`, and the slot of the node there.
  mixin child
  let
    location = table.format.locate(spec, n).expect("node inside the tree")
    sub = Subtree.init(table.format, spec, location.subtree)
  var id = table.root(location.subtree)
  for j in sub.pathTo(spec, location.level, location.pos):
    id = store.child(id, j)
  (id, sub.pageSlot(spec, location.level, location.pos))

func node*[S](table: PageTable, spec: TreeSpec, store: S, n: int): Digest =
  mixin node
  let (id, slot) = table.pageOf(spec, store, n)
  store.node(id, slot)

func appendSszRange*[S](
    table: PageTable, spec: TreeSpec, store: S, valueSize: int,
    first, last: int, output: var seq[byte]) =
  ## Append the SSZ bytes of values `[first, last)`, clamped to the tree.
  ## `first` sits on a leaf chunk boundary. The walk from the root happens
  ## once per leaf row, not once per value.
  mixin copyRow
  doAssert first mod spec.valsPerChunk == 0,
    "a range starts on a chunk boundary"
  let chunks = divCeil(table.count, spec.valsPerChunk)
  var
    bytesLeft = max(min(last, table.count) - first, 0) * valueSize
    chunk = first div spec.valsPerChunk
    row: seq[Digest]
  while chunk < chunks and bytesLeft > 0:
    let
      (id, slot) = table.pageOf(spec, store, table.format.leafPos(spec, chunk))
      rowStop = min(2 shl log2trunc(uint64(slot)), slot + chunks - chunk)
    row.setLen(rowStop - slot)
    store.copyRow(id, slot, row)
    let
      bytes = min(row.len * sizeof(Digest), bytesLeft)
      offset = output.len
    output.setLen(offset + bytes)
    copyMem(addr output[offset], addr row[0], bytes)
    bytesLeft -= bytes
    chunk += row.len

func appendSsz*[S](
    table: PageTable, spec: TreeSpec, store: S, valueSize: int,
    output: var seq[byte]) =
  ## Append the SSZ bytes of every value.
  table.appendSszRange(spec, store, valueSize, 0, table.count, output)
