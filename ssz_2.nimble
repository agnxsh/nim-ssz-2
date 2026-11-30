mode = ScriptMode.Verbose

packageName   = "ssz_2"
version       = "0.1.0"
author        = "Gattaca"
description   = "Incremental SSZ merkleization on flat hash trees"
license       = "MIT"
skipDirs      = @["tests", "benchmarks"]

requires "nim >= 2.2.10",
         "stew >= 0.4.2",
         "nimcrypto",
         "results",
         "hashtree_abi",
         "unittest2",
         "ssz_serialization"

let nimc = getEnv("NIMC", "nim") # Which nim compiler to use
let lang = getEnv("NIMLANG", "c") # Which backend (c/cpp)
let flags = getEnv("NIMFLAGS", "") # Extra flags for the compiler
let verbose = getEnv("V", "") notin ["", "0"]

from os import quoteShell

let cfg =
  " --styleCheck:usages --styleCheck:error" &
  (if verbose: "" else: " --verbosity:0") &
  " --skipParentCfg --skipUserCfg --outdir:build " &
  quoteShell("--nimcache:build/nimcache/$projectName")

proc build(args, path: string) =
  exec nimc & " " & lang & " " & cfg & " " & flags & " " & args & " " & path

proc run(args, path: string) =
  build args & " --mm:refc -r", path
  build args & " --mm:orc -r", path

task test, "Run all tests":
  for hashtree in [false, true]:
    for release in [false, true]:
      var opts = "--threads:on -d:SSZ2_PREFER_HASHTREE=" & $hashtree
      if release:
        opts = opts & " -d:release"
      run opts, "tests/test_all"

task bench, "Compare list hashing with ssz_serialization":
  build "-d:release --mm:orc -r", "benchmarks/bench_lists"
