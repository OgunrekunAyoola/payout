#!/usr/bin/env python3
"""Fire Submit and Cancel at the same transfer at the same moment, many times, and count who won.

    python3 scripts/race.py              # 20 rounds against runserver on :8000
    API=http://127.0.0.1:8765/api/transfers/ python3 scripts/race.py 50

Each round creates a fresh pending transfer, then releases both requests together from
two threads held at a barrier. The transfer can end up processing (submit won) or
cancelled (cancel won), never both: the losing request gets a 409 and changes nothing.
Each loser's 409 says how it was refused: "lost the race" means the compare-and-swap in
Transfer.transition_to caught it, because the status changed between its read and its
write. The run fails if any round ends with both requests succeeding, or with a
cancelled transfer holding a provider id, the state no webhook could ever correct.

One edge this does not close, and says so: in a round Submit loses, it had already called
the provider before its write was refused. The mock costs nothing; a real provider would
hold an orphaned instruction. The fix is a provider API keyed on our reference, so a
repeat names the same payout (see submit_transfer in backend/transfers/services.py).

Standard library only.
"""

import json
import os
import sys
import threading
import time
import urllib.error
import urllib.request

API = os.environ.get("API", "http://127.0.0.1:8000/api/transfers/")
ROUNDS = int(sys.argv[1]) if len(sys.argv) > 1 else 20


def call(method, url, body=None, headers=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method,
                                 headers={"Content-Type": "application/json", **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def one_round(n):
    _, t = call("POST", API, {"amount": "75.00", "currency": "USD", "recipient_ref": f"RACE-{n:02d}"},
                {"Idempotency-Key": f"race-{time.time_ns()}-{n}"})
    ref = t["reference"]
    gate = threading.Barrier(2)
    codes, details = {}, {}

    def fire(action):
        gate.wait()  # both threads leave here together
        codes[action], body = call("POST", f"{API}{ref}/{action}/")
        details[action] = body.get("detail", "")

    threads = [threading.Thread(target=fire, args=(a,)) for a in ("submit", "cancel")]
    for th in threads:
        th.start()
    for th in threads:
        th.join()
    _, final = call("GET", f"{API}{ref}/")
    loser = "submit" if codes["submit"] >= 300 else "cancel"
    raced = details.get(loser, "").startswith("Transfer was modified concurrently")
    return codes["submit"], codes["cancel"], final["status"], final.get("provider_transfer_id"), raced


def main():
    wins = {"submit": 0, "cancel": 0}
    broken = caught = 0
    print(f"{ROUNDS} rounds: Submit and Cancel fired at the same moment\n")
    for n in range(1, ROUNDS + 1):
        s, c, status, prov, raced = one_round(n)
        caught += raced
        both = s < 300 and c < 300
        stranded = status == "cancelled" and prov
        broken += both or bool(stranded)
        winner = "submit" if s < 300 else "cancel" if c < 300 else "none"
        if winner in wins:
            wins[winner] += 1
        loser = "cancel" if winner == "submit" else "submit"
        how = f"{loser} lost the race" if raced else f"{loser} refused"
        print(f"round {n:02d}  submit {s}  cancel {c}  -> {status:<10} {how}"
              + ("   <-- BROKEN" if both or stranded else ""))
    if broken:
        print(f"\n{broken} round(s) broke the rule")
    else:
        print(f"\nsubmit won {wins['submit']}, cancel won {wins['cancel']}, both won 0")
        print("cancelled transfers holding a provider id: 0")
        print(f"losers caught by the compare-and-swap: {caught} of {ROUNDS}")
    return 1 if broken else 0


if __name__ == "__main__":
    sys.exit(main())
