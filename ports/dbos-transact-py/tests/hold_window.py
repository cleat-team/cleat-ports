"""One number for every test that claims a SUSPENSION: how long its sleep must be.

cleat#4351 made residency the default: a worker holds a run in memory through a wait
due within --resident-window-floor (10 s at the defaults, a starting point) and answers
it in the same segment, so a shorter sleep replays nothing and the run stays at
generation 1. A test about a suspension, a replay or a query on a suspended run needs a
sleep the worker REFUSES to hold, and asserts the run left generation 1 (cleat-ports#276).

THE RULE THIS NUMBER ENCODES. The worker compares to the window the time REMAINING when
it decides, which is the sleep less what elapsed between the guest asking for it and that
decision (the "shortfall"). So the sleep must satisfy

    sleep - window  >  the worst shortfall the run can see

At 12 s the left side was 2 s. At 20 s it is 10 s, against a worst measured shortfall of
4.94 s, which leaves about 5 s of slack.

MEASURED, 2026-11-29, a develop worker on MySQL, one machine, a fresh worker per run
(shortfall = sleep - (wake_at - time) from the worker's `workflow suspended` log line):

  unloaded, `test_query_state.py`   first test on a fresh worker 0.74-1.82 s (6 of 8 runs
                                    1.76-1.82 s); the second, warm test 0.38-0.49 s.
                                    54 fresh-worker runs at 12 s: 0 failures
  16 busy loops on 10 cores, 12 s   12 of 16 test runs failed with the nightly's assertion
                                    (no suspension logged); the 4 that suspended had
                                    shortfall 0.92-1.91 s, so the others had 2 s or more
  same load, 20 s                   16 of 16 suspended, shortfall 1.08-4.94 s (median 3.46)
  durabletask-go Test_SingleTimer   12 s: 8 of 8 failed, 0 suspensions; 20 s: 8 of 8 passed,
                                    shortfall 2.23-4.26 s, every one above the 2 s margin

The nightly runner is slower than this machine, which is the reading (derived, not
observed on the runner) of why the MySQL and SQL Server legs failed `test_query_state`
with "the run completed in one segment (generation 1)".

It is a margin, not a proof. Raise it if a held run is ever seen at 20 s, and read the
shortfall in the worker log first: the measurement above is the method.
"""

PAST_THE_HOLD_WINDOW_MS = 20_000
