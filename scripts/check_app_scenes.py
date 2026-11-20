#!/usr/bin/env python3
"""0.4.2's freeze: SwiftUI writes a menu bar item's visibility back through its
`isInserted` binding on every scene update; bound to `@AppStorage` in the app
(`struct AtlasApp: App`), each write re-ran the scenes, forever (build/Hang-0.4.2/).
So Atlas/AtlasApp.swift binds no `isInserted:`, and the App struct holds no
`@AppStorage` or `@SceneStorage`. Exit 1 on either."""
import pathlib
import re
import sys

ROOT = pathlib.Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parent.parent
source = (ROOT / "Atlas/AtlasApp.swift").read_text()
start = source.index("struct AtlasApp: App")
# The App struct runs to the next top-level declaration.
end = re.search(r"^(?:private |fileprivate )?(?:struct|final class|class|enum|extension) ", source[start + 1:], re.M)
body = source[start:start + 1 + end.start()] if end else source[start:]
code = [line.strip() for line in body.splitlines() if not line.strip().startswith("//")]
found = [line for line in code if re.search(r"@(AppStorage|SceneStorage)\b", line)]
found += [line.strip() for line in source.splitlines() if "isInserted:" in line and not line.strip().startswith("//")]
if found:
    print("check_app_scenes: the app's scenes observe defaults or bind a menu bar item (0.4.2's launch freeze):")
    for line in found:
        print("  " + line)
    sys.exit(1)
print("check_app_scenes: ok")
