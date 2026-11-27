# Connecting Spaghettio (storkme/spaghettio)

Spaghettio is a Rust workspace (`crates/core`: recipe solver → bus layout → blueprint export →
23 functional checks). It currently exposes generation only through its WASM bindings / web app
(`?item=…&rate=…`). It has **no license file**, so it is not vendored here.

`factorio_design.adapters.spaghettio.SpaghettioEngine` shells out to a wrapper binary named by
`SPAGHETTIO_BIN` (or `spaghettio-generate` on `PATH`). The contract is:

```
spaghettio-generate --item electronic-circuit --rate 3 [--from-ore]
# prints one blueprint exchange string per line on stdout
```

A minimal wrapper is a ~30-line `src/bin/` added to a local clone of `crates/core` that calls the
same functions the WASM binding calls (solver + layout + `blueprint_export`). Build with
`cargo build --release`, then:

```bash
export SPAGHETTIO_BIN=/path/to/spaghettio/target/release/spaghettio-generate
python3 scripts/generate_poc.py     # uses Spaghettio first, then the built-in generator
./factorio-design collect --source generated && ./factorio-design pipeline --skip-collect
```

Generated designs are collected as source `generated-poc` (`generated=1` in the catalogue) and
exported only to `exports/books/generated/`, never mixed with collected designs.

Phase 1 status: not built. The build environment could reach GitHub but not crates.io, so the
workspace's dependencies (`flate2`, `microlp`, `varisat`, …) could not be fetched. The proof of
concept therefore used the built-in `SimpleCircuitGenerator`, which implements the same
`DesignEngine` interface.
