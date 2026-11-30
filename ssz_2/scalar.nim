{.push raises: [].}

import stew/endians2, ./digest

export digest

type SszScalar* = uint8 | uint16 | uint32 | uint64 | Digest
  ## Element types a leaf chunk packs: SSZ basic unsigned integers, and
  ## `Digest` for 32-byte values and for the roots of composite elements.

template valsPerChunk*(T: type SszScalar): int =
  bytesPerChunk div sizeof(T)

func lane*(chunk: Digest, T: type SszScalar, lane: int): T =
  ## Value number `lane` of the values packed in `chunk`.
  when T is Digest:
    chunk
  elif cpuEndian == littleEndian:
    doAssert lane >= 0 and lane < valsPerChunk(T), "lane inside the chunk"
    var res {.noinit.}: T
    copyMem(addr res, unsafeAddr chunk.data[lane * sizeof(T)], sizeof(T))
    res
  else:
    let offset = lane * sizeof(T)
    T.fromBytesLE(chunk.data.toOpenArray(offset, offset + sizeof(T) - 1))

func setLane*[T: SszScalar](chunk: var Digest, lane: int, v: T) =
  ## Store `v` as value number `lane` of the values packed in `chunk`.
  when T is Digest:
    chunk = v
  elif cpuEndian == littleEndian:
    doAssert lane >= 0 and lane < valsPerChunk(T), "lane inside the chunk"
    copyMem(addr chunk.data[lane * sizeof(T)], unsafeAddr v, sizeof(T))
  else:
    let offset = lane * sizeof(T)
    chunk.data[offset ..< offset + sizeof(T)] = v.toBytesLE()

func packChunks*[T: SszScalar](values: openArray[T]): seq[Digest] =
  ## `values` packed into leaf chunks, the final chunk zero-padded.
  const perChunk = valsPerChunk(T)
  var res = newSeq[Digest]((values.len + perChunk - 1) div perChunk)
  when T is Digest or cpuEndian == littleEndian:
    if values.len > 0:
      copyMem(addr res[0], unsafeAddr values[0], values.len * sizeof(T))
  else:
    for i, v in values:
      res[i div perChunk].setLane(i mod perChunk, v)
  res
