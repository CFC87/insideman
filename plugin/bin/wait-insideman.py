#!/usr/bin/env python3
"""Waits for the insideman on behalf of the mod's sync hooks (INSIDEMAN_SYNC_BACKLOG).

    wait-insideman.py backlog <state-dir> <threshold> <seconds> [<state-dir>...]   until fewer than <threshold> messages are unreviewed
    wait-insideman.py final   <state-dir> <final-id>  <seconds> [<state-dir>...]   until the insideman has reviewed that FINAL

More state dirs after <seconds>: the session runs more than one insideman (a Codex insideman's records are in
state/codex/). Their unreviewed messages count together; an insideman whose status went stale, or whose bridge reports
failed starts and no running insideman, counts as none.
final-reviewed.json is in the first state dir.

Exit 0 when the condition holds, 10 when <seconds> passed first, 3 when no insideman is running (its status is older
than 30 s, or missing for the whole call), 4 for a FINAL the insideman will not review (it has taken in everything and
gone quiet without reviewing that id). The mod calls it through $.process.run, whose time does not count against a
hook's budget; it loops on exit 10 for a strict wait. (Not 2: Python exits 2 when it cannot open the script.)

Unreviewed messages: those in the inbox not yet written to the insideman, plus those written that no insideman turn
has ended after (the bridge's state/bridge-status.json). An insideman idle for 3 s has taken in all it was written:
a message waiting for it would have started a turn. Standard library only.
"""
import json
import os
import sys
import time

QUIET_S = 3
QUIET_FINAL_S = 15  # a FINAL taken in at a turn's very end starts the next turn, whose first output can take a while
STALE_S = 10  # the bridge rewrites its status at least every half second while it runs
GONE_S = 30  # a status this old: no bridge (a restart after a crash or reload gets this long)
TIMED_OUT, NO_INSIDEMAN, NO_REVIEW = 10, 3, 4


def status(state):
    try:
        with open(os.path.join(state, "bridge-status.json"), encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def running(st, now):
    return st is not None and now - float(st.get("at", 0)) < STALE_S and bool(st.get("alive"))


def unreviewed(state, st, now):
    try:
        inbox = sum(1 for n in os.listdir(os.path.join(state, "inbox")) if n.endswith(".json"))
    except FileNotFoundError:
        inbox = 0
    if st is None:
        return inbox
    # a status older than the last message written to the insideman (its move into sent/ sets the ctime) does not
    # know of it: the insideman is not idle yet
    try:
        sent = [os.path.getctime(os.path.join(state, "inbox", "sent", n)) for n in os.listdir(os.path.join(state, "inbox", "sent"))]
    except FileNotFoundError:
        sent = []
    if sent and max(sent) >= float(st.get("at", 0)):
        return inbox + 1
    quiet = not st.get("busy") and now - float(st.get("last_output", 0)) > QUIET_S
    written = 0 if quiet else max(int(st.get("unprocessed", 0)), 1 if st.get("busy") else 0)
    return inbox + written


def quiet(st, now, seconds=QUIET_S):
    return st is not None and not st.get("busy") and now - float(st.get("last_output", 0)) > seconds


def reviewed(state, final_id):
    try:
        with open(os.path.join(state, "final-reviewed.json"), encoding="utf-8") as f:
            return json.load(f).get("id") == final_id
    except (OSError, ValueError):
        return False


def main():
    if len(sys.argv) < 5 or sys.argv[1] not in ("backlog", "final"):
        print(__doc__, file=sys.stderr)
        return 64
    kind, state, arg, seconds = sys.argv[1], sys.argv[2], sys.argv[3], float(sys.argv[4])
    states = [state] + sys.argv[5:]
    start = time.time()
    while True:
        now = time.time()
        if kind == "final" and reviewed(state, arg):
            return 0
        sts = [(d, status(d)) for d in states]
        # gone: its status went stale (no bridge), or its bridge keeps failing to start the insideman (a status without
        # start_failures, from an older bridge, counts as before)
        gone = [st is not None and (now - float(st.get("at", 0)) > GONE_S or (int(st.get("start_failures") or 0) > 0 and not st.get("alive")))
                for _, st in sts]
        live = [(d, st) for (d, st), g in zip(sts, gone) if not g]  # an insideman that stopped long ago reviews nothing
        if not live:
            return NO_INSIDEMAN
        pending = sum(unreviewed(d, st, now) for d, st in live)
        if kind == "backlog" and pending < max(1, int(arg)):
            return 0
        runs = [st for _, st in live if running(st, now)]
        if kind == "final" and pending == 0 and runs and all(quiet(st, now, QUIET_FINAL_S) for st in runs):
            return NO_REVIEW  # every insideman took in the FINAL and went quiet without reviewing it
        if now - start >= seconds:
            return NO_INSIDEMAN if all(st is None for _, st in live) else TIMED_OUT
        time.sleep(0.2)


if __name__ == "__main__":
    sys.exit(main())
