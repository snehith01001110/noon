#!/usr/bin/env python3
"""A release's job on GitHub waiting for one stage of the release Mac.

Usage (release.yml): scripts/release/wait_for_mac.py STAGE
scripts/release/pipeline.py reports each stage as a commit status named
`release/<run>/<stage>` on the release's commit. This prints each new description and
exits 0 on success, 1 on failure. Only the repository owner's statuses count: another
collaborator could post one."""
import json
import os
import subprocess
import sys
import time

EVERY = 20


def latest(statuses, context, owner):
    """The newest status for `context` by `owner` (GitHub lists the newest first)."""
    return next((s for s in statuses if s['context'] == context
                 and (s.get('creator') or {}).get('login') == owner), None)


def main():
    stage = sys.argv[1]
    context = f'release/{os.environ["GITHUB_RUN_ID"]}/{stage}'
    path = f'repos/{os.environ["GITHUB_REPOSITORY"]}/commits/{os.environ["GITHUB_SHA"]}/statuses?per_page=100'
    said = None
    print(f'Waiting for the Mac ({context}).', flush=True)
    while True:
        reply = subprocess.run(['gh', 'api', path], capture_output=True, text=True)
        if reply.returncode == 0:
            status = latest(json.loads(reply.stdout), context, os.environ['GITHUB_REPOSITORY_OWNER'])
            now = status and (status['state'], status['description'])
            if now and now != said:
                said = now
                print(f'{status["created_at"]}  {now[0]}: {now[1]}', flush=True)
            if now and now[0] == 'success':
                with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as summary:
                    summary.write(f'**{stage}:** {now[1]}\n')
                return 0
            if now and now[0] in ('failure', 'error'):
                print(f'::error::{now[1]}', flush=True)
                return 1
        else:
            print(f'GitHub did not answer: {reply.stderr.strip()[:200]}', flush=True)
        time.sleep(EVERY)


if __name__ == '__main__':
    sys.exit(main())
