{.push raises: [].}

import ./chunk_bits

export chunk_bits

type ChunkWrites* = object
  ## Chunks written since the latest load or commit: a page is dirty iff one
  ## of them lies under it. Chunks awaiting a rehash are tracked separately,
  ## so a rehash visits each write once.
  unhashed: ChunkBits
  hashed: ChunkBits
  unhashedRanges*: seq[NodeRange]

func mark*(writes: var ChunkWrites, chunk: int) =
  writes.unhashed.mark(chunk)

func markAllHashed*(writes: var ChunkWrites) =
  ## Mark every chunk as written and hashed, as a whole-tree rewrite leaves
  ## them.
  writes.hashed.markAll()

func hasUnhashed*(writes: ChunkWrites): bool =
  not writes.unhashed.isEmpty

func isEmpty*(writes: ChunkWrites): bool =
  writes.unhashed.isEmpty and writes.hashed.isEmpty

func touches*(writes: ChunkWrites, start, stop: int): bool =
  ## Whether any chunk in `[start, stop)` is written.
  writes.unhashed.anyIn(start, stop) or writes.hashed.anyIn(start, stop)

func takeUnhashed*(writes: var ChunkWrites) =
  ## Store the unhashed chunks in `unhashedRanges` as sorted, disjoint,
  ## maximal ranges, and count them as hashed.
  writes.unhashed.drainInto(writes.hashed, writes.unhashedRanges)

func resize*(writes: var ChunkWrites, chunks: int) =
  writes.unhashed.resize(chunks)
  writes.hashed.resize(chunks)

func clear*(writes: var ChunkWrites) =
  writes.unhashed.clear()
  writes.hashed.clear()
