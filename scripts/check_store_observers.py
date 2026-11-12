#!/usr/bin/env python3
"""SP4b: the store no longer forwards its sub-models' changes, so a view that observes
the store and reads a sub-model through it (`store.inspections.…`, or a store helper
that reads one, such as `store.liveSessions`) must observe that sub-model itself
(`@EnvironmentObject … : InspectionCoordinator`), or it would silently stop redrawing.
The window (`ContentView`) observes only the store, the workspace and the workbench;
its other sub-model references are actions, listed here. Exit 1 on any gap."""
import pathlib
import re
import sys

ROOT = pathlib.Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parent.parent
MODELS = {
    "workspace": "WorkspaceModel", "workbench": "WorkbenchModel", "inspections": "InspectionCoordinator",
    "sessionReviews": "SessionReviewModel", "workspaceFiles": "FilesModel",
    "workspaceRecovery": "WorkspaceRecoveryModel", "architectureMap": "ArchitectureMapController",
}
# Store helpers that read a sub-model (AtlasStore*.swift).
HELPERS = {
    "WorkspaceModel": ["liveSessions", "selectedLiveSession", "selectedLiveSessionID", "dockSessions", "historySessions",
                       "attentionSessions", "inboxSessions", "activeSessionCount", "projectSessions", "projectDrafts",
                       "taskOrder", "isBusy", "viewedSessionID"],
    "SessionReviewModel": ["reviews"],
    "FilesModel": ["files"],
    "InspectionCoordinator": ["coordinationNote", "mergeOrderLines", "overlapPartners", "repositoryOperationsInProgress"],
}
WINDOW = {"ContentView": {"WorkspaceModel", "WorkbenchModel"}}
# The window's references to models it doesn't observe: each runs only in an action.
WINDOW_ACTIONS = ["store.inspections.goToFileAvailable, !showGoToFile", "store.inspections.goToFile.open(",
                  "store.inspections.refreshArchitecture(projectID: id); store.inspections.refreshGraph(projectID: id)"]


def structs(source):
    starts = [(m.start(), m.group(1)) for m in re.finditer(r"^(?:private |fileprivate )?(?:struct|final class|class|extension|enum) (\w+)", source, re.M)]
    for index, (start, name) in enumerate(starts):
        end = starts[index + 1][0] if index + 1 < len(starts) else len(source)
        yield name, source[start:end]


def needed(body):
    found = set()
    for name, model in MODELS.items():
        pattern = r"store\.workspace\.workbench\b" if name == "workbench" else r"store\." + name + r"\b(?!\.workbench)"
        if re.search(pattern, body):
            found.add(model)
    for model, helpers in HELPERS.items():
        if any(re.search(r"store\." + helper + r"\b", body) for helper in helpers):
            found.add(model)
    # Per-computer recovery access carries the same observation requirement as
    # the legacy store.workspaceRecovery property (SH4). Match the routed read,
    # including its unavailable-model fallback, rather than only the old spelling.
    if re.search(r"store\.connection\(forSession:[^\n;]+?\.recovery\b", body):
        found.add("WorkspaceRecoveryModel")
    return found


def observed(body):
    return set(re.findall(r"@(?:EnvironmentObject|ObservedObject|StateObject)\s+(?:private\s+)?var\s+\w+\s*:\s*(\w+)", body))


def main():
    # A view's reads include its extensions' (in any file); its observations are its own.
    bodies, have_by_name, where = {}, {}, {}
    for path in sorted((ROOT / "Atlas").rglob("*.swift")):
        for name, body in structs(path.read_text()):
            bodies[name] = bodies.get(name, "") + body
            if not body.startswith("extension"):
                have_by_name[name] = observed(body)
                where[name] = path.relative_to(ROOT)
    gaps, checked = [], 0
    for name, have in sorted(have_by_name.items()):
        if "AtlasStore" not in have:
            continue
        checked += 1
        body = bodies[name]
        if name in WINDOW:
            for action in WINDOW_ACTIONS:
                body = body.replace(action, "")
            extra = (have - {"AtlasStore"}) - WINDOW[name]
            if extra:
                gaps.append(f"{where[name]}: {name} observes {sorted(extra)}: the window must not (SP4b's idle bar)")
        missing = needed(body) - have
        if missing:
            gaps.append(f"{where[name]}: {name} reads {sorted(missing)} through the store without observing it")
    for gap in gaps:
        print(gap, file=sys.stderr)
    if gaps:
        return 1
    print(f"store observers: {checked} views observing the store each observe the sub-models they read")
    return 0


if __name__ == "__main__":
    sys.exit(main())
