# TinyASR for Loquara

A copy of [TinyASR](https://github.com/dkaraush/tinyasr) by dkaraush (Apache-2.0), from commit `82df8aa`, with the changes that
Loquara needs until they are offered upstream:

- faster kernels for Intel and AMD (AVX2, AVX-VNNI) and for the matrix unit (SME2) of new Apple processors, which is used only
  after a check that it gives the same results and is faster,
- models read straight from their files, with less memory,
- fewer repeated passes over the same sound while somebody speaks.

The texts are the same as with the original.
