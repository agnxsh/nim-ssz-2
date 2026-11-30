{.push raises: [].}

import stew/bitops2, ./flat_tree

export flat_tree

## Reads of the values and the SSZ root of a tree, from a flat tree or from
## the pages of a committed tree.

template computeRoot(
    spec: TreeSpec, format: TreeFormat, count: int,
    n, nodeAt: untyped): Digest =
  ## SSZ root of a tree of `count` values, with `nodeAt` evaluating to
  ## flat-tree node `n`.
  block:
    let contents =
      case format.kind
      of HashFormat.Fixed:
        let
          capacity = format.chunkCapacity
          padded = nextPow2(uint64(divCeil(spec.sszLimit, spec.valsPerChunk)))
        doAssert uint64(capacity) <= padded, "tree fits the SSZ limit"
        var root =
          block:
            let n {.inject.} = 1
            nodeAt
        for h in log2trunc(uint64(capacity)) ..< log2trunc(padded):
          root = hashPair(root, zeroHashes[h])
        root
      of HashFormat.Progressive:
        let dataStart = format.dataStart(spec)
        foldProgressiveSpine(
          progressiveSegmentsFor(divCeil(count, spec.valsPerChunk)), k):
            block:
              let n {.inject.} =
                if k == 0: dataStart else: spec.segmentOffset[k] + 1
              nodeAt
    if spec.isList: mixInLength(contents, count) else: contents

func hashRoot*(tree: FlatTree): Digest =
  ## SSZ `hash_tree_root` of a hashed tree.
  doAssert not tree.hasPendingRehash, "root follows rehash"
  computeRoot(tree.spec, tree.format, tree.len, n, tree.node(n))

func hashRoot*[S](table: PageTable, spec: TreeSpec, store: S): Digest =
  ## SSZ `hash_tree_root` of a committed tree.
  computeRoot(spec, table.format, table.len, n, table.node(spec, store, n))

func get*[S](
    table: PageTable, spec: TreeSpec, store: S, T: type SszScalar,
    idx: int): T =
  ## Value `idx` of a committed tree.
  doAssert idx >= 0 and idx < table.len, "index out of range"
  doAssert spec.valsPerChunk == valsPerChunk(T),
    "tree spec matches the element type"
  let chunk = table.format.leafPos(spec, idx div spec.valsPerChunk)
  table.node(spec, store, chunk).lane(T, idx mod spec.valsPerChunk)
