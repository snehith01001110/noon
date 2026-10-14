# atlas-current (corpus: this repository)

Atlas itself at main `02c4af4` (October 14), kept beside the older
`atlas-snapshot` case (`../atlas`), which pins the shape SM15.1 followed.

Since then the app launches its runtime from a `Task` closure:
`guard let bundled = Bundle.main.url(forAuxiliaryExecutable: "atlas-runtime")`
in one branch of an `if/else`, a tuple assignment into a deferred
`let executable: URL, …` declared earlier in the closure, and
`RuntimeClient(executable: executable, …)` inside a retry `while` loop. SM26
follows that chain, so the `launches` relation `atlas → atlas-runtime` is back.

The corpus is this repository: run the oracles with a second `--corpus`, the
directory holding this checkout (for example `--corpus ~/Documents`). Without
it the case is skipped (runner) or checked for shape only (checker).
