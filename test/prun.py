#!/usr/bin/env python3
"""Run test/run.py's sections across processes, and merge the results honestly.

WHY THIS EXISTS. The suite is 1719 assertions in ~306 seconds on 14 cores, and it uses one of them.
The cost is not compute: nearly every section builds a sandbox and then spawns the 14k-line binary
several times, so the run is dominated by process startup that parallelises perfectly.

WHY IT SHARDS BY SECTION rather than by assertion. `--section` already exists, is already how
verify.yaml gates a change on what it touches, and #105 established the soundness rule for it:
top-level sections are independently selectable, and any subset of a NESTED sequence is extended to
a leading slice. Reusing that selector means this runner inherits a property somebody already
measured instead of inventing one.

WHAT IT DOES NOT CLAIM. Sections are selected independently; they are not PROVEN independent when
run CONCURRENTLY. Two sections that write the same absolute path would race here and not in a serial
run. `--verify` exists for exactly that: it runs the shards, runs the whole suite serially, and
diffs every assertion NAME and VERDICT between them. A speedup that changes an outcome is not a
speedup, and the only honest way to know is to compare.

`--reuse-green` IS THE RELEASE GATE'S FLAG. Every green full run is recorded against a fingerprint
of the content it ran on (test/.green-runs.json, gitignored). With the flag, a run whose content
already has a recent green record passes without re-running; anything else runs as usual. lamp's
polish for this repo is meant to be `python3 test/prun.py --reuse-green`, so a release stands on the
full run verify just did rather than repeating it serially. Why, and what the fingerprint cannot
see, is written beside content_tree() below.
"""
import argparse, datetime, json, os, re, shutil, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
RUN = os.path.join(HERE, "run.py")
TIMINGS = os.path.join(HERE, ".section-times.json")
GREEN = os.path.join(HERE, ".green-runs.json")
FLOOR = os.path.join(HERE, "suite-floor.json")
COUNT = re.compile(r"^(\d+) passed, (\d+) failed", re.M)
OUTCOME = re.compile(r"^  (ok|FAIL)\s+(.*)$", re.M)


def sections():
    """[(top_level_name, [names to select for it])] — a parent and the nested sections it owns.

    SHARDING TOP-LEVEL NAMES ALONE SILENTLY LOSES CHECKS, and `--verify` caught it: 10 assertions
    present in a serial run were ABSENT from the parallel one — #88's setter record and four of
    #94's — while the parallel run cheerfully reported MORE outcomes than the suite has, because
    duplication elsewhere masked the loss. A shard that covers less and counts more is the short
    denominator again, arriving in the thing built to make the suite faster.

    So a nested section is selected EXPLICITLY, in the same shard as the top-level section it sits
    under — nearest preceding top-level by line number. Selecting the parent does not reliably reach
    it, and the runner must not assume the selector's closure will.
    """
    r = subprocess.run([sys.executable, RUN, "--list-sections"], capture_output=True, text=True)
    src = open(RUN).read().split("\n")
    listed = []
    for line in r.stdout.splitlines():
        m = re.match(r"^\s*(\d+)\s+(.*)$", line)
        if not m:
            continue
        ln = int(m.group(1))
        raw = src[ln - 1] if 0 < ln <= len(src) else ""
        name = m.group(2).rstrip()
        # THE TRAILER IS NOT A SECTION. `--list-sections` ends with "138 sections. Select with: …",
        # which starts with a number and therefore matched this regex — so a phantom section has
        # been in this list all along, passed to a shard as a `--section` that names nothing, and
        # counted in the group total. Whether it landed as a TOP-LEVEL group depended on the
        # indentation of whichever source line happened to share its number, so the count moved for
        # reasons having nothing to do with the suite.
        #
        # Found by the new floor on its first real use, which is the argument for the floor: the
        # phantom cost nothing visible for as long as nobody compared the number to anything.
        #
        # The discriminator is that a REAL section's name appears in its own source line — it is
        # printed there. Measured across the whole list: 138 of 138 real sections satisfy that, and
        # the trailer is the only line that does not.
        if not (name and name in raw):
            continue
        listed.append((ln, name, len(raw) - len(raw.lstrip())))
    # NESTED SECTIONS WITH NO PRECEDING TOP-LEVEL ONE WERE DROPPED ON THE FLOOR. `cur is None`
    # until the first indent<=4 section, and in this suite the shared-fixture block opens FIRST:
    # 57 of 138 sections precede any top-level one, so they were in no group, named by no shard,
    # and absent from every count this file prints. The docstring above promises a nested section is
    # selected explicitly "in the same shard as the top-level section it sits under" — for these
    # there is no such section, and the loop silently skipped them rather than saying so.
    #
    # They still RAN, which is why nothing noticed: run.py extends any subset of a nested sequence
    # to a leading slice, so selecting anything in that block pulls them in. That is a property of
    # the selector, not of this runner, and it is exactly the "the runner must not assume the
    # selector's closure will reach it" the docstring warns about — with this file doing the
    # assuming. `--verify` is the check that they still run; it is not a reason to leave them
    # unnamed.
    #
    # They become ONE group: they share a fixture and the leading-slice rule means selecting the
    # last pulls the rest anyway, so splitting them would buy no parallelism and pay the prefix
    # cost repeatedly.
    groups, cur = [], None
    leading = []
    for ln, name, indent in listed:
        if indent <= 4:
            cur = (name, [name])
            groups.append(cur)
        elif cur is not None:
            cur[1].append(name)
        else:
            leading.append(name)
    if leading:
        groups.insert(0, (leading[0], list(leading)))
    return groups


def shard(groups, jobs):
    """Longest-processing-time-first, using measured section times when we have them.

    LPT because the run is long-tailed: one section is 37.8s and the median is under a second, so
    round-robin leaves a shard holding the tail while thirteen idle. Unknown sections are assumed
    average rather than zero — assuming zero packs every new section into one bin.
    """
    try:
        with open(TIMINGS) as f:
            known = json.load(f)
    except (OSError, ValueError):
        known = {}
    avg = (sum(known.values()) / len(known)) if known else 1.0
    order = sorted(groups, key=lambda g: known.get(g[0], avg), reverse=True)
    bins = [[] for _ in range(jobs)]
    load = [0.0] * jobs
    for top, names in order:
        i = load.index(min(load))
        bins[i].extend(names)               # parent AND its nested sections, together
        load[i] += known.get(top, avg)
    return [b for b in bins if b]


def run_shard(names):
    cmd = [sys.executable, RUN]
    for n in names:
        cmd += ["--section", n]
    t0 = time.time()
    r = subprocess.run(cmd, capture_output=True, text=True)
    return {"names": names, "sec": time.time() - t0, "rc": r.returncode,
            "out": r.stdout + r.stderr}


def floor_breaches(floor, distinct, n_groups):
    """Which recorded floors this run came in UNDER, as printable lines. Empty when it did not.

    At module level for the reason every selector here is: a rule that lives inside main() cannot be
    driven by the suite, and a floor nobody can drive is one that gets believed rather than checked.

    A MISSING OR NON-INT ENTRY IS NOT A BREACH. An absent floor means nothing was recorded, which is
    a different thing from a floor of zero — and reading absence as satisfied is how the runner
    would report a clean bill for a file it could not parse. main() says so separately when the
    whole file is missing, rather than letting silence here stand in for it.
    """
    out_ = []
    for key, now, what in (("distinct", distinct, "distinct assertion(s)"),
                           ("groups", n_groups, "section group(s)")):
        want = floor.get(key)
        if isinstance(want, int) and not isinstance(want, bool) and now < want:
            out_.append(f"{what}: {now}, floor {want} (down {want - now})")
    return out_


def outcomes(text):
    return {m.group(2).strip(): m.group(1) for m in OUTCOME.finditer(text)}


# A GREEN RUN IS EVIDENCE ABOUT CONTENT, so it is recorded against the content and reused for it.
#
# WHY THIS EXISTS, measured over 312 runs of lamp's publish trigger (.game_loop/log.jsonl, 2026-08
# to 2026-12): lamp's gate re-ran the whole suite SERIALLY on the commit `verify` had just passed in
# parallel, and the step grew from a 4.7-minute median in August to 12 minutes in December. Of its 13
# failures, one was a 180s budget, two came after the suite passed (lamp refusing for its own
# reason), and ten lost their reason to a record that kept only stderr (fixed in aceeed4). No
# recorded failure was the suite catching something verify had not.
#
# The re-run was not pure waste, and the two things it bought are kept:
#   1. A FULL suite on exactly what ships. verify runs only the sections a change owes, so a commit
#      that touched only a guard carried section evidence. Reuse is granted only for a FULL run
#      recorded against the identical tree, so that commit still runs the whole suite at release.
#   2. Serial order. Only `--verify` compares serial and parallel; that is a property of the
#      runner, not of a commit, and belongs on a schedule rather than on every release.
#
# WHAT THE FINGERPRINT DOES NOT SEE (INV6): gitignored files (local config, session state), and the
# machine — the interpreter, gh, bash. A record older than GREEN_MAX_AGE is ignored so that drift
# in the second kind is bounded; verify-then-release is minutes apart, so the bound costs nothing.
GREEN_MAX_AGE = 12 * 3600
GREEN_KEEP = 10


def content_tree(root=REPO):
    """The git tree hash of `root`'s working tree as it is NOW — tracked and untracked files, the
    gitignored ones excluded — or None when that cannot be known.

    Built in a COPY of the index, so the real index (what the person has staged) is never touched.
    None when `root` is not itself a repository's top level: the sweep runs this suite in a tree
    with no .git, and a tree nested in some OTHER repository must not borrow that one's hash.
    """
    def git(*args, env=None):
        return subprocess.run(["git", *args], cwd=root, env=env, capture_output=True, text=True)
    try:
        top = git("rev-parse", "--show-toplevel")
        if top.returncode != 0 or os.path.realpath(top.stdout.strip()) != os.path.realpath(root):
            return None
        idx = git("rev-parse", "--git-path", "index")
        if idx.returncode != 0:
            return None
        real_index = os.path.join(root, idx.stdout.strip())
        with tempfile.TemporaryDirectory() as d:
            copy = os.path.join(d, "index")
            if os.path.exists(real_index):
                # Seeded, so unchanged files are not re-hashed — and copy2, NOT copyfile, because
                # the index's OWN mtime is what git's racy-clean check compares each file against.
                # A fresh mtime on the copy made a same-size edit within a second of the last index
                # write read as unchanged: a stale hash, which here would be a false reuse. Caught
                # by the suite flaking on exactly that edit, not by reasoning.
                shutil.copy2(real_index, copy)
            env = dict(os.environ, GIT_INDEX_FILE=copy)
            if git("add", "-A", "--", ".", env=env).returncode != 0:
                return None
            tree = git("write-tree", env=env)
        sha = tree.stdout.strip()
        return sha if tree.returncode == 0 and re.fullmatch(r"[0-9a-f]{40,64}", sha) else None
    except (OSError, ValueError):
        return None


def green_runs(path=GREEN):
    """The recorded green full runs, newest last. An unreadable record is NO record: reuse is the
    optimisation, and the answer to not knowing is to run the suite."""
    try:
        with open(path) as f:
            runs = json.load(f)
        return [r for r in runs if isinstance(r, dict) and isinstance(r.get("tree"), str)]
    except (OSError, ValueError, TypeError):
        return []


def reusable_green(tree, runs, now=None, max_age=GREEN_MAX_AGE):
    """The recorded green run for exactly `tree` that is young enough to stand for this machine, or
    None. A None tree (content unknown) matches nothing, however the record reads."""
    if not tree:
        return None
    now = time.time() if now is None else now
    for r in reversed(runs):
        at = r.get("at")
        if r["tree"] == tree and isinstance(at, (int, float)) and 0 <= now - at <= max_age:
            return r
    return None


def remember_green(tree, distinct, wall, path=GREEN, started=None):
    """Record a green FULL run against the content it ran on. Written atomically; a lost race with
    another session's write costs only a re-run, never a false green."""
    runs = [r for r in green_runs(path) if r["tree"] != tree]
    runs.append({"tree": tree, "at": time.time() if started is None else started,
                 "distinct": distinct, "wall_sec": round(wall, 1)})
    tmp = path + ".tmp.%d" % os.getpid()
    with open(tmp, "w") as f:
        json.dump(runs[-GREEN_KEEP:], f, indent=1)
        f.write("\n")
    os.replace(tmp, path)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-j", "--jobs", type=int, default=0, help="0 = one per core")
    ap.add_argument("--verify", action="store_true",
                    help="also run the whole suite serially and diff every outcome")
    ap.add_argument("--time", action="store_true",
                    help="record per-section times for future balancing")
    ap.add_argument("--reuse-green", action="store_true",
                    help="pass without re-running when a green full run is recorded for this exact "
                         "content (a release gate's flag: the work it repeats was just done)")
    a = ap.parse_args()
    # THE FINGERPRINT IS TAKEN BEFORE THE RUN, and again after it: a file edited mid-run was checked
    # in its old form, so a run whose two readings differ is evidence about neither and is not kept.
    tree_before = content_tree()
    if a.reuse_green:
        prior = reusable_green(tree_before, green_runs())
        if prior:
            print("prun: a green FULL run is recorded for this exact content (tree %s, %s, %s "
                  "distinct, %ss wall) — not re-running it.\n  It does not see gitignored files or "
                  "the machine; a record older than %dh is not reused."
                  % (tree_before[:12],
                     datetime.datetime.fromtimestamp(prior["at"]).isoformat(timespec="seconds"),
                     prior.get("distinct", "?"), prior.get("wall_sec", "?"), GREEN_MAX_AGE // 3600))
            return 0
        print("prun: no green full run is recorded for this content%s — running the suite." %
              ("" if tree_before else " (the content could not be fingerprinted here)"))
    jobs = a.jobs or (os.cpu_count() or 4)
    groups = sections()
    secs = [n for _t, ns in groups for n in ns]
    if not secs:
        print("prun: the suite listed NO sections — refusing to report a pass over nothing.")
        return 2
    # BEFORE shard() rebinds the name: `groups` goes from "the suite's section groups" to "the
    # per-worker bins", and the floor is about the former. Comparing the wrong one made the first
    # run of this floor report a breach of 81 against 14 bins — caught by running it.
    n_groups = len(groups)
    groups = shard(groups, jobs)
    t0 = time.time()
    with ThreadPoolExecutor(max_workers=len(groups)) as ex:
        results = list(ex.map(run_shard, groups))
    wall = time.time() - t0

    passed = failed = 0
    merged = {}
    silent = []                    # shards that never reported — see below
    for r in results:
        m = COUNT.search(r["out"])
        if m:
            passed += int(m.group(1)); failed += int(m.group(2))
        else:
            # A SHARD THAT NEVER REPORTED IS NOT A SHARD THAT PASSED. Without this the totals were
            # summed only over shards that produced a trailer, so a shard which CRASHED contributed
            # nothing to either number — and `1 if failed else 0` then returned 0. Measured: one
            # deliberate RuntimeError inside a section gave `1912 passed, 0 failed`, exit 0, and no
            # mention of the traceback anywhere in this output. 180 assertions never ran and the
            # gate was green, which is what `verify` runs for the whole-suite rules.
            #
            # This is the third outcome the summary did not have: passed, failed, and NEVER
            # ANSWERED. Counting the shard as a failure would be a different lie — nothing in it
            # failed — so it gets its own name and its own exit.
            silent.append(r)
        merged.update(outcomes(r["out"]))
        if r["rc"] != 0:
            for line in r["out"].splitlines():
                if line.startswith("  FAIL"):
                    print(line)
    print("%d passed, %d failed  ·  %d shard(s) on %d job(s), %.1fs wall" %
          (passed, failed, len(groups), jobs, wall))
    # A SUM OVER SHARDS IS NOT AN ASSERTION COUNT, and this line was read as one. A shared fixture
    # prefix re-runs in every shard that needs it, so the totals above exceeded the suite's own
    # serial count by 276 — and that gap was mistaken for LOST COVERAGE by the first person to
    # compare the two numbers, which was me. `--verify` then showed the distinct sets identical:
    # 1871 either way, nothing absent in either direction, no verdict differing. Nothing was lost;
    # the totals were counting the same assertion in several shards.
    #
    # This is the short-denominator shape the docstring warns about, arriving in the SUMMARY rather
    # than in the sharding: a shard that covers less can still count more. So the line now says
    # what it is a sum OF, because a number that cannot be compared to anything is not evidence —
    # and the one comparison a reader will reach for is the serial run this is meant to replace.
    # A SHORT RUN IS NOT A SMALL SUITE (showrunner, #104). The zero case is guarded above —
    # `sections()` returning nothing is refused rather than reported as a pass over nothing. The
    # case that actually happens is SHORT: a parse change in --list-sections, a header style that
    # stops matching, a shard-builder that drops a group. Then every shard that DID run passes, the
    # total is merely smaller, and this exits 0. showrunner emptied their dispatch tuple and got
    # "16 passed, 0 failed, exit 0" — not zero, a plausible small green run, which their release
    # gate accepted. Their point is the one worth stealing: a suite cannot notice its own absence
    # using an expectation that shrinks with it.
    #
    # So the expectation lives OUTSIDE the run, in a recorded floor, and is raised deliberately.
    # That is the same tripwire the mutation sweep already uses per producer, and it costs an
    # explicit update whenever assertions are legitimately removed — which is the point: a
    # DECISION, rather than a number nobody was watching.
    distinct, total = len(merged), passed + failed
    floor = {}
    try:
        with open(FLOOR) as f:
            floor = json.load(f)
    except (OSError, ValueError):
        pass
    below = floor_breaches(floor, distinct, n_groups)
    if below:
        print("\nSUITE FLOOR BREACHED — this run covered LESS than the recorded floor, and every\n"
              "  shard that ran passed, so nothing else here would have said so:")
        for _b in below:
            print("    " + _b)
        print("  A short run is not a small suite. Either a section stopped being FOUND (check\n"
              "  --list-sections), or assertions were removed on purpose — in which case lower the\n"
              "  floor in test/suite-floor.json in the same commit, so it is a decision on the\n"
              "  record rather than a number that quietly followed the code down.")
    elif floor.get("distinct") and distinct > floor["distinct"]:
        print("  floor: %d distinct (this run %d, +%d) — raise it in test/suite-floor.json when "
              "this settles" % (floor["distinct"], distinct, distinct - floor["distinct"]))
    elif not floor:
        print("  floor: NOT RECORDED — test/suite-floor.json is missing or unreadable, so a run "
              "that covered less than the last one would not be noticed here.")
    if total != distinct:
        print("  %d distinct assertion(s) · %d outcome(s) counted more than once (a shared fixture"
              "\n  prefix re-runs in every shard that needs it). The totals above are a SUM OVER"
              "\n  SHARDS, NOT comparable to the serial runner's count — --verify diffs the NAMES."
              % (distinct, total - distinct))
    print("  slowest shard: %.1fs (%d sections)" %
          max((r["sec"], len(r["names"])) for r in results))
    for r in silent:
        print("\nSHARD NEVER REPORTED — it produced no `N passed, M failed` line, so none of its\n"
              "  assertions are in the totals above and their outcome is UNKNOWN, not passing.\n"
              "  sections: %s" % ", ".join(n[:60] for n in r["names"][:4]))
        tail = [l for l in r["out"].splitlines() if l.strip()][-3:]
        for l in tail:
            print("    " + l[:104])

    if a.time:
        # One section per shard is the only way to attribute time to a section honestly.
        with ThreadPoolExecutor(max_workers=jobs) as ex:
            solo = list(ex.map(run_shard, [[n] for n in secs]))
        with open(TIMINGS, "w") as f:
            json.dump({r["names"][0]: round(r["sec"], 2) for r in solo}, f, indent=1)
        print("  recorded %d section times for balancing" % len(solo))

    if a.verify:
        print("\nverifying against a serial full run — a speedup that changes an outcome is not one")
        r = subprocess.run([sys.executable, RUN], capture_output=True, text=True)
        full = outcomes(r.stdout + r.stderr)
        missing = sorted(k for k in full if k not in merged)
        extra = sorted(k for k in merged if k not in full)
        differ = sorted(k for k in merged if k in full and merged[k] != full[k])
        print("  serial: %d outcomes · parallel: %d" % (len(full), len(merged)))
        print("  in serial but ABSENT from parallel : %d" % len(missing))
        print("  in parallel but absent from serial : %d" % len(extra))
        print("  present in both, DIFFERENT verdict : %d" % len(differ))
        for k in (missing[:5] + differ[:5]):
            print("      %s" % k[:100])
        if missing or differ:
            return 1
    # A SILENT SHARD FAILS THE RUN. It is not `failed` (nothing in it failed) and it must not be
    # 0 (nothing in it was established either) — the exit code is what `verify` reads, and a run
    # that lost a shard has not gated the paths that shard covered.
    # `below` joins the exit condition: a floor that reports and returns 0 is a floor `verify`
    # never reads, and verify's whole input from this runner is the exit code.
    code = 1 if (failed or silent or below) else 0
    if code == 0 and tree_before:
        if content_tree() == tree_before:
            remember_green(tree_before, distinct, wall, started=t0)
        else:
            print("  content CHANGED during the run, so this green is not recorded for reuse: "
                  "what passed is no longer what is here.")
    return code


if __name__ == "__main__":
    sys.exit(main())
