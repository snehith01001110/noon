#!/usr/bin/env python3
"""A hook command that records an agent's token counts, and nothing else (AC0).

The real-agents tier's collision scenario adds it to Codex as a
`PostModelRequest` hook through its test wrapper (the command
`"${ATLAS_AC0_USAGE_HOOK:-/usr/bin/true}"`, the same for every run, so Codex
asks to trust it once). It reads the hook's JSON on stdin and appends one
line to `$ATLAS_AC0_TOKENS`: the event's name and every number found under a
key naming usage or tokens (`{"usage.input_tokens": 1234, ...}`). Text is
never kept. It prints nothing and always exits 0."""
import json
import os
import sys
import time


def numbers(value, path='', inside=False, found=None):
    """Numbers under keys naming usage or tokens, by dotted path."""
    found = {} if found is None else found
    if isinstance(value, dict):
        for key, item in value.items():
            named = inside or 'usage' in key.lower() or 'token' in key.lower()
            numbers(item, f'{path}.{key}' if path else str(key), named, found)
    elif isinstance(value, list):
        for index, item in enumerate(value):
            numbers(item, f'{path}[{index}]', inside, found)
    elif inside and isinstance(value, (int, float)) and not isinstance(value, bool):
        found[path] = value
    return found


def main():
    target = os.environ.get('ATLAS_AC0_TOKENS')
    try:
        payload = json.load(sys.stdin)
    except (ValueError, OSError):
        return
    if not target or not isinstance(payload, dict):
        return
    event = payload.get('hook_event_name') or payload.get('event') or ''
    line = {'at': round(time.time(), 3), 'event': str(event)[:64], 'usage': numbers(payload)}
    try:
        with open(target, 'a') as out:
            out.write(json.dumps(line) + '\n')
    except OSError:
        pass


if __name__ == '__main__':
    try:
        main()
    except Exception:  # A hook never fails the agent's turn.
        pass
    sys.exit(0)
