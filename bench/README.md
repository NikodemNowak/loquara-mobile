# Engine benchmark

Compares `crates/tinyasr` with the original [TinyASR](https://github.com/dkaraush/tinyasr) it comes from, on your own computer. You need Git, Node 20 or newer and Rust.

```
node bench/run.mjs
```

It downloads the original engine at a fixed commit, builds both with the same settings, and lets them take turns on the same three recordings with the same models. It prints the median times and checks that the texts are the same. A smaller number of rounds is quicker: `node bench/run.mjs 3`.

- **Live dictation** hands over the sound 100 ms at a time without waiting for the microphone, so the time is the whole work of the processor while somebody dictates, not a delay after the last word.
- **Whole recording** hands over everything at once.

Close other programs first; they change the result more than you would expect.

To run it on GitHub's machines, start the **Engine benchmark** workflow, also in a fork.
