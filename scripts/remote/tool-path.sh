#!/bin/bash
# The signed builder and its dependency check select the same remote build tools.
export PATH="${HOME}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"
if ! command -v zig >/dev/null 2>&1; then
  zigdir="$(python3 -c 'import ziglang, os; print(os.path.dirname(ziglang.__file__))' 2>/dev/null || true)"
  if [[ -n "$zigdir" ]]; then
    export PATH="${zigdir}:${PATH}"
  fi
fi
