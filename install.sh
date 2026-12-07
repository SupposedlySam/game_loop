#!/usr/bin/env bash
# install game_loop into a target project: copy the .game_loop/ payload and wire the Claude Code hooks.
#
#   From a clone:   ./install.sh /path/to/your/project
#   One-liner:      curl -fsSL https://raw.githubusercontent.com/SupposedlySam/game_loop/main/install.sh | bash -s -- .
#   A worktree:     ./install.sh /path/to/project/.worktrees/feature      (adopts the project's rules)
#   A sibling tree: ./install.sh --same-as /path/to/project /path/to/copy
#   Central code:   ./install.sh --central /path/to/your/project   (dispatches to a shared, machine-
#                    wide install instead of copying the tool in — see docs/how-it-works.md)
#
# The one-liner needs no local clone: the installer fetches the payload tarball from GitHub itself.
# Override the source with GAME_LOOP_REPO=owner/repo and GAME_LOOP_REF=branch|tag (default: main),
# or GAME_LOOP_CHANNEL=stable|beta to install the newest commit marked at that level.
#
# Idempotent: re-running updates the scripts and re-merges the hooks without duplicating them. Your
# state.json, config.json, INVARIANTS.md, verify.yaml and LEDGER.md are NEVER overwritten once they
# exist — those are yours. Only the bin/ scripts are always refreshed.
#
# A LINKED WORKTREE is a second working copy of ONE project, not a new project (issue #30). Seeding
# the blank templates there hands it a DIFFERENT harness — most dangerously an empty verify.yaml,
# which owes nothing and so reports success while checking nothing. So a linked worktree is detected
# and the MAIN checkout's owned files are copied instead; if that checkout has no harness either,
# this refuses rather than quietly substituting defaults. Nobody has to know a flag for that.
set -euo pipefail

REPO="${GAME_LOOP_REPO:-SupposedlySam/game_loop}"
REF="${GAME_LOOP_REF:-main}"
LEVEL_REF=""     # set when REF itself names a confidence level — see the GL_LEVEL block below

# GAME_LOOP_CHANNEL=stable|beta — resolve "the newest commit we marked at that level" HERE, once,
# instead of in every consumer's script (#61).
#
# WHY THIS IS NOT MERELY A CONVENIENCE. The tags are ANNOTATED, so tag order is not commit order,
# and the two plausible sorts disagree:
#     git tag -l 'stable-*' --sort=-creatordate    -> newest      CORRECT
#     git tag -l 'stable-*' --sort=-committerdate  -> much older   WRONG
# Both look reasonable. A consumer who picks the wrong one silently pins an older commit, and the
# installer then correctly stamps THAT commit's level as stable — so the mistake is invisible
# downstream forever. A silent wrong answer is the failure this whole project is organised against,
# and leaving the knowledge in a README for everyone to re-implement is how it keeps happening.
#
# `git ls-remote --sort` needs no clone and asks the remote directly, so this costs one network call
# and cannot drift from what the repo actually carries.
if [ -n "${GAME_LOOP_CHANNEL:-}" ]; then
  case "$GAME_LOOP_CHANNEL" in
    stable|beta) : ;;
    *) echo "GAME_LOOP_CHANNEL must be 'stable' or 'beta' (got '$GAME_LOOP_CHANNEL')." >&2; exit 1 ;;
  esac
  if [ -n "${GAME_LOOP_REF:-}" ]; then
    echo "Set GAME_LOOP_CHANNEL or GAME_LOOP_REF, not both — two sources for one answer is the" >&2
    echo "shape where nobody can say afterwards which one was installed." >&2
    exit 1
  fi
  # The channel IS a ref, moved by whoever marked the commit. Nothing here sorts anything, needs
  # git, or reads a tag object: this resolves to one more codeload request on the path below.
  REF="$GAME_LOOP_CHANNEL"
fi

# Does the ref we are about to fetch NAME a confidence level? Both grains count: the moving channel
# pointer (`stable`) and one mark's immutable tag (`stable-<sha>`).
case "$REF" in
  stable|stable-*) LEVEL_REF="stable" ;;
  beta|beta-*)     LEVEL_REF="beta" ;;
esac

# Locate the payload. Running from a clone, it sits next to this script. Piped through `curl | bash`
# there is no checkout — fetch the repo tarball into a temp dir and use that. `--strip-components=1`
# drops the archive's top folder (game_loop-<ref>/) so we never have to guess its name.
#
# BASH_SOURCE[0] is the ONLY honest answer to "was I loaded from a file on disk?". A previous
# version fell back to `$0`, and that broke the documented one-liner on the one path that matters
# most: piped, `$0` is "bash", `dirname bash` is ".", and SRC silently became WHEREVER THE USER WAS
# STANDING. On a fresh directory that is harmless — the file test below fails and the fetch happens
# anyway — but on an UPGRADE the target already has .game_loop/bin/game_loop, so the test passed
# against the target's OWN (old) copy, the fetch was skipped, SRC and TARGET resolved to the same
# path, and the run died claiming you had pointed it at the game_loop repo. The single path that
# could never work was upgrading, which is exactly the path nothing else propagates either.
SELF="${BASH_SOURCE[0]:-}"
if [ -n "$SELF" ] && [ -f "$SELF" ]; then
  SRC="$(cd "$(dirname "$SELF")" 2>/dev/null && pwd || true)"
else
  SRC=""   # piped: no local payload exists, and inferring one from the cwd is the bug above
fi
# A NAMED REF THAT CANNOT BE HONOURED IS REFUSED, NEVER DROPPED (#92). REF is read only inside the
# fetch below, so installing from a clone silently ignored it: asking for `stable` installed the
# clone's working tree instead, stamped ALPHA, with nothing said. A caller who names a ref has told
# you which bytes they want.
#
# Checking the ref out inside their clone would mutate a tree they did not offer, and fetching
# anyway would ignore the local payload they explicitly pointed at — so this refuses and names both
# ways forward instead of choosing one for them.
if [ -n "${SRC:-}" ] && [ -f "$SRC/.game_loop/bin/game_loop" ] \
   && { [ -n "${GAME_LOOP_CHANNEL:-}" ] || [ -n "${GAME_LOOP_REF:-}" ]; }; then
  _gl_named="${GAME_LOOP_CHANNEL:-$GAME_LOOP_REF}"
  echo "REFUSED — you asked for '$_gl_named', and this installer is running from a CLONE." >&2
  echo "" >&2
  echo "    payload here : $SRC/.game_loop/" >&2
  echo "    you asked for: $_gl_named" >&2
  echo "" >&2
  echo "Running from a clone installs THIS WORKING TREE. The ref you named is only honoured on the" >&2
  echo "fetch path, so continuing would install different bytes than you asked for and say nothing" >&2
  echo "— which is the failure this project exists to refuse. Choose which you meant:" >&2
  echo "" >&2
  echo "    install the clone you are standing in:" >&2
  echo "        unset GAME_LOOP_CHANNEL GAME_LOOP_REF && $SELF <target>" >&2
  echo "" >&2
  echo "    install the ref you named (fetches it):" >&2
  echo "        GAME_LOOP_CHANNEL=$_gl_named sh -c \"\$(curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh)\" -- <target>" >&2
  exit 3
fi
if [ -z "${SRC:-}" ] || [ ! -f "$SRC/.game_loop/bin/game_loop" ]; then
  command -v curl >/dev/null 2>&1 || { echo "curl is required to fetch game_loop." >&2; exit 1; }
  command -v tar  >/dev/null 2>&1 || { echo "tar is required to unpack game_loop." >&2; exit 1; }
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  echo "Fetching game_loop ($REPO@$REF) from GitHub…"
  mkdir -p "$TMP/payload"
  # A TAG IS A REF TOO (#61). This hardcoded refs/heads/, while the header has always documented
  # GAME_LOOP_REF as "branch|tag" — so the documented flag for the one thing a consumer most wants,
  # a marked release, 404'd. Measured: refs/heads/<tag> is 404, refs/tags/<tag> is 200. The branch
  # is tried first so the default path is unchanged and costs no extra request.
  if ! curl -fsSL "https://codeload.github.com/$REPO/tar.gz/refs/heads/$REF" 2>/dev/null \
       | tar -xz -C "$TMP/payload" --strip-components=1 2>/dev/null; then
    rm -rf "$TMP/payload"; mkdir -p "$TMP/payload"
    if ! curl -fsSL "https://codeload.github.com/$REPO/tar.gz/refs/tags/$REF" 2>/dev/null \
         | tar -xz -C "$TMP/payload" --strip-components=1 2>/dev/null; then
      # SAY WHICH REF AND WHY, not `curl: (56) 404`. A channel that nobody has marked yet is the
      # likeliest way to land here, and it is a perfectly ordinary state — `beta` does not exist
      # until something is marked beta. An installer that answers that with a transport error makes
      # the reader debug their network instead of reading one sentence.
      echo "" >&2
      echo "No ref '$REF' in $REPO — tried refs/heads/$REF and refs/tags/$REF, both 404." >&2
      if [ -n "$LEVEL_REF" ] && [ "$REF" = "${GAME_LOOP_CHANNEL:-}" ]; then
        echo "" >&2
        echo "'$REF' is a CHANNEL POINTER, and it only exists once something has been marked at" >&2
        echo "that level. Nothing has been, or it was never pushed. Your options:" >&2
        echo "  * pick a level that exists:   git ls-remote --tags https://github.com/$REPO" >&2
        echo "  * install an exact release:   GAME_LOOP_REF=<tag> ..." >&2
        echo "  * install the tip:            omit GAME_LOOP_CHANNEL (records alpha, honestly)" >&2
      else
        echo "Check the spelling, or list what exists: git ls-remote https://github.com/$REPO" >&2
      fi
      exit 1
    fi
  fi
  SRC="$TMP/payload"
  FETCHED=1        # we downloaded $REF ourselves, so asking GitHub for its sha describes THIS payload
  if [ ! -f "$SRC/.game_loop/bin/game_loop" ]; then
    echo "Fetched archive did not contain the game_loop payload (looked in $SRC/.game_loop/bin/)." >&2
    exit 1
  fi
fi

usage() {
  cat <<'USAGE'
usage: ./install.sh [--same-as <checkout>] [--fresh] [--central] [--local|--shared]
                    [--skills|--no-skills]
                    /path/to/your/project
       ./install.sh --skills-only          (user-level skills, no project touched)
       (or pipe via curl: ... | bash -s -- .)

  --same-as <checkout>  carry the SAME harness as <checkout>: copy ITS owned files rather than
                        seeding blank templates. A LINKED WORKTREE is detected and adopted with no
                        flag at all — reach for this only where git cannot connect the two trees
                        (a sibling clone, a copied directory, a tarball someone unpacked).
  --over-vendored       install over a payload a package manager placed (installed-by.json). Refused
                        by default: it replaces a blessed, stamped release with the source checkout's
                        current state and undoes the vendoring. The packager's own upgrade command is
                        named in the refusal.
  --over-blessed        install over a beta/stable install from a source commit carrying no mark.
                        Refused by default: it downgrades CONFIDENCE to alpha, silently removing the
                        only signal a consumer has. Mark the source commit instead.
  --fresh               seed the blank templates even in a linked worktree whose main checkout has
                        no harness. The refusal's escape hatch: say it, and it is yours.
  --skills / --no-skills
                        install (or don't) the Claude Code SKILLS this ships — gl-install,
                        gl-refused, gl-mandate, gl-harden and game_loop. They are USER-level, so
                        they land in ~/.claude/skills/ and apply in every project, NOT in the
                        target. Neither flag given: you are ASKED, and a run with no terminal to
                        ask (CI, a piped script with no tty) installs none.
  --skills-only         install just those skills and exit. Takes no target directory — nothing
                        about this touches a project.
  --context-cap[=N] / --no-context-cap
                        turn the limit gate's CONTEXT trigger on (or off) in the target's config,
                        capping a session at N tokens (default 300000). Neither flag given: you are
                        ASKED, once, and the answer is REMEMBERED for 15 days in
                        ~/.game_loop/install-answers.json so installing across several repos is not
                        the same question N times. A run with no terminal to ask at leaves it off.
                        A target whose config already decides this is never asked and never
                        rewritten.
  --local               install for YOU, not for the team. Hooks go into
                        .claude/settings.local.json instead of the source-controlled
                        .claude/settings.json, and .game_loop/ — plus settings.local.json itself —
                        is added to .git/info/exclude, which is PER-CLONE, so no tracked file
                        changes and `git status` stays clean. Nothing this installs then reaches
                        anybody
                        who clones the repo. A FRESH install without it is SHARED, which is the
                        design: the payload and the gates are committed, and everyone who clones
                        gets both. A RE-install keeps whichever mode the repo already has, so an
                        upgrade never flips it (#142).
  --shared              make this install the TEAM's, switching a --local one over: the ignore
                        --local wrote is removed, and any leftover hooks in settings.local.json
                        are NAMED rather than deleted, because that file is yours. Only needed to
                        change a --local install; a fresh one is shared already.
  --central             don't copy the tool's code into this repo at all — write 5 tiny dispatcher
                        shims that run it from a shared, machine-wide install instead (set up once
                        with `game_loop self --pin <ref> --dest ~/.claude/game_loop-central`, or
                        wherever GAME_LOOP_CENTRAL points). Rules/config (config.json, verify.yaml,
                        INVARIANTS.md, LEDGER.md) still seed locally, same as always. See
                        docs/how-it-works.md for the full story. Omit on a later re-install to
                        revert this repo back to full local copies.
USAGE
}

TARGET=""
LOCAL_INSTALL=0        # --local: hooks to settings.local.json, exclude via .git/info/exclude
SHARED_INSTALL=0       # --shared: the explicit way to turn a --local install into the team's (#142)
OVER_VENDORED=0
OVER_BLESSED=0
SAME_AS=""
FORCE_FRESH=0
CENTRAL=0
WANT_SKILLS=""      # "" = nobody said; ask if there is a terminal to ask at
SKILLS_ONLY=0
CONTEXT_CAP=""             # "" = nobody said; ask, or read a remembered answer
CONTEXT_CAP_TOKENS=300000
CONTEXT_CAP_WHY=""         # HOW the answer was reached — printed, so nothing decides this silently
while [ $# -gt 0 ]; do
  case "$1" in
    --local)       LOCAL_INSTALL=1; shift ;;
    --shared)      SHARED_INSTALL=1; shift ;;
    --skills)      WANT_SKILLS="yes"; shift ;;
    --no-skills)   WANT_SKILLS="no";  shift ;;
    --skills-only) SKILLS_ONLY=1; WANT_SKILLS="yes"; shift ;;
    --context-cap) CONTEXT_CAP="yes"; shift ;;
    --context-cap=*)
      CONTEXT_CAP="yes"; CONTEXT_CAP_TOKENS="${1#--context-cap=}"; shift
      case "$CONTEXT_CAP_TOKENS" in
        ''|*[!0-9]*) echo "--context-cap takes a token count, e.g. --context-cap=200000" >&2; exit 1 ;;
      esac ;;
    --no-context-cap) CONTEXT_CAP="no"; shift ;;
    --same-as)
      if [ $# -lt 2 ]; then
        echo "--same-as needs the path of the checkout whose harness this tree should carry." >&2
        exit 1
      fi
      SAME_AS="$2"; shift 2 ;;
    --same-as=*) SAME_AS="${1#--same-as=}"; shift ;;
    --fresh)     FORCE_FRESH=1; shift ;;
    --central)   CENTRAL=1; shift ;;
    --over-vendored) OVER_VENDORED=1; shift ;;
    --over-blessed)  OVER_BLESSED=1; shift ;;
    -h|--help)   usage; exit 0 ;;
    --)          shift ;;
    -*)          echo "unknown option: $1" >&2; usage >&2; exit 1 ;;
    *)
      if [ -n "$TARGET" ]; then
        echo "install.sh takes ONE target directory (got '$TARGET' and '$1')." >&2
        exit 1
      fi
      TARGET="$1"; shift ;;
  esac
done

# ── the skills this ships ────────────────────────────────────────────────────────────────────────
#
# game_loop ships Claude Code SKILLS (templates/skills/<name>/SKILL.md). They are USER-level, not
# project-level: they teach a session how to install this thing, how to read one of its refusals, and
# how to run under a mandate — none of which is knowledge about the project being installed into. So
# they land in the user's global skills directory and apply everywhere, and NOTHING about them is
# written into $TARGET.
#
# Which is exactly why they are OPTIONAL and ASKED FOR. Every other line this installer writes lands
# inside a directory the user named; this one reaches into their home. A tool that quietly installs
# global behaviour while you were asking it to set up one repo is the kind of thing you rip out.
#
# LINK when the payload is durable, COPY when it is not. Running from a real checkout, a symlink
# makes `git pull` there the upgrade path for every skill at once. Piped through `curl | bash` the
# payload is a temp dir this script deletes on exit, so a link would dangle within the second — copy,
# and SAY which of the two happened rather than leaving the user to discover it from an edit that did
# not stick.
SKILLS_SRC="$SRC/templates/skills"
SKILLS_DEST="${GAME_LOOP_SKILLS_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills}"
SKILL_MARK=".installed-by-game_loop"

skills_available() {
  [ -d "$SKILLS_SRC" ] && [ -n "$(ls -A "$SKILLS_SRC" 2>/dev/null || true)" ]
}

# The list, for the prompt — read off disk, so adding a skill never means editing this question.
skills_list() {
  local d
  for d in "$SKILLS_SRC"/*/; do
    [ -f "$d/SKILL.md" ] || continue
    printf '%s ' "$(basename "$d")"
  done
}

ask_skills() {
  [ -z "$WANT_SKILLS" ] || return 0
  skills_available || { WANT_SKILLS="no"; return 0; }
  # STDIN IS THE SCRIPT under the documented `curl ... | bash` one-liner, so a bare `read` there
  # consumes the rest of the installer and the run dies somewhere unrelated. /dev/tty or nothing.
  #
  # And the probe is an OPEN, not `[ -r /dev/tty ]`. Measured: with no controlling terminal the node
  # is still present and still passes the -r permission test, then the open fails "Device not
  # configured" — so the test said yes, the prompt printed to nobody, and bash raised the error. A
  # check that passes while the thing it stands for is false is the exact shape this tool exists to
  # refuse; asking the device whether it opens is the only question with the right answer.
  if ! { : < /dev/tty; } 2>/dev/null; then
    WANT_SKILLS="no"
    echo
    echo "  skills  NOT installed — no terminal to ask at (CI, or a pipe with no tty)."
    echo "          They are user-level and this is the one thing here that writes outside the"
    echo "          target, so silence is a no. To add them: ./install.sh --skills-only"
    return 0
  fi
  echo
  echo "  This also ships Claude Code SKILLS — user-level, so they work in EVERY project:"
  echo "    $(skills_list)"
  echo "  They go to $SKILLS_DEST (your home), not to the project."
  printf "  Install them? [y/N] "
  local reply=""
  read -r reply < /dev/tty || reply=""
  case "$reply" in
    y|Y|yes|YES|Yes) WANT_SKILLS="yes" ;;
    *)               WANT_SKILLS="no" ;;
  esac
}

# ── the context cap: the one question this installer REMEMBERS ───────────────────────────────────
#
# game_loop's limit gate has a second trigger: a session whose CONTEXT has grown past a cap is
# refused ordinary tool calls until it hands off. A session re-sends its whole context on every
# call, so a long run pays for its entire history every turn — measured over one week on one
# account, 80.7% of the spend was exactly that, and capping at 300K would have taken the week from
# 62% of the usage window to 45% for the same work.
#
# It ships OFF, like the probe, because it INTERRUPTS a run somebody is watching, and a behaviour
# change that interrupts you should be a decision you made rather than one you inherited. So the
# installer asks — and REMEMBERS the answer for $ANSWER_TTL_DAYS.
#
# The memory is the point, not a convenience. Anyone running this across several repos would
# otherwise answer the identical question once per repo, and a prompt that fires every time is a
# prompt people learn to hit enter through — which is indistinguishable from not asking, while
# looking like consent. It is machine-wide (~/.game_loop/, where the guards already read a
# machine-wide config from) because the answer is about the PERSON, not the project.
#
# THREE THINGS OUTRANK IT, in this order: a flag on the command line, an explicit
# limits.context.enabled already in the target's config (that tree has decided; re-asking invites
# overwriting it), and then the remembered answer. Below all three, no terminal means no.
ANSWERS_F="${GAME_LOOP_ANSWERS_FILE:-${HOME:-/nonexistent}/.game_loop/install-answers.json}"
ANSWER_TTL_DAYS="${GAME_LOOP_ANSWER_TTL_DAYS:-15}"
# Below this a cap stops being a guardrail and becomes a wall the harness cannot get out from
# behind — every call refused, including the ones that would fix the setting.
CONTEXT_CAP_FLOOR=50000

# BOTH LAYERS, because the gitignored one is where this answer most belongs. config.json is TRACKED
# and is the seed a fresh install copies from, so a site's own answer written there is handed to
# everybody who installs from that checkout — this project shipped exactly that leak for the length
# of one commit. config.local.json is the documented home for a value true of one machine. Reading
# only the tracked file would re-ask somebody who has already answered in the right place, and then
# write a second, disagreeing copy of the answer into the wrong one.
context_cap_already_set() {
  python3 - "$TARGET/.game_loop/config.json" "$TARGET/.game_loop/config.local.json" <<'PY'
import json, sys
for p in sys.argv[1:]:
    try:
        with open(p) as f:
            c = json.load(f)
    except (OSError, ValueError):
        continue         # absent, or unreadable — neither is "already decided"
    lim = c.get("limits") if isinstance(c.get("limits"), dict) else {}
    ctx = lim.get("context") if isinstance(lim.get("context"), dict) else {}
    if "enabled" in ctx:
        print(p)          # NAME the file that decided, so "left as it was" is checkable, not a claim
        sys.exit(0)
sys.exit(1)
PY
}

# Prints "<yes|no> <tokens> <age-in-days>" if a live answer is on record, and nothing otherwise.
remembered_answer() {
  ANSWERS_F="$ANSWERS_F" TTL="$ANSWER_TTL_DAYS" python3 <<'PY'
import json, os, time
try:
    with open(os.environ["ANSWERS_F"]) as f:
        a = json.load(f)["context_cap"]
    age = (time.time() - float(a["asked_at"])) / 86400.0
    ttl = float(os.environ["TTL"])
except (OSError, ValueError, KeyError, TypeError):
    raise SystemExit(0)                      # no memory, or one that will not parse: ask
if ttl <= 0 or age > ttl or age < 0 or a.get("answer") not in ("yes", "no"):
    raise SystemExit(0)                      # expired, or nothing usable: ask again
print(f'{a["answer"]} {int(a.get("threshold_tokens") or 300000)} {int(age)}')
PY
}

remember_answer() {
  ANSWERS_F="$ANSWERS_F" ANS="$1" TOK="$2" TTL="$ANSWER_TTL_DAYS" python3 <<'PY'
import json, os, tempfile, time
p = os.environ["ANSWERS_F"]
try:
    os.makedirs(os.path.dirname(p) or ".", exist_ok=True)
    try:
        with open(p) as f:
            d = json.load(f)
        if not isinstance(d, dict):
            d = {}
    except (OSError, ValueError):
        d = {}
    d["context_cap"] = {"answer": os.environ["ANS"],
                        "threshold_tokens": int(os.environ["TOK"]),
                        "asked_at": int(time.time()),
                        "asked_at_local": time.strftime("%Y-%m-%d %H:%M"),
                        "ttl_days": float(os.environ["TTL"]),
                        "note": "delete this key (or this file) to be asked again next install"}
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(p) or ".", prefix=".answers.")
    with os.fdopen(fd, "w") as f:
        json.dump(d, f, indent=2)
        f.write("\n")
    os.replace(tmp, p)
except OSError:
    pass          # a memory that cannot be written costs one extra question, never the install
PY
}

ask_context_cap() {
  if [ -n "$CONTEXT_CAP" ]; then
    CONTEXT_CAP_WHY="you said so on the command line"
    return 0
  fi
  local decided=""
  decided="$(context_cap_already_set || true)"
  if [ -n "$decided" ]; then
    CONTEXT_CAP="keep"
    CONTEXT_CAP_WHY="$decided already decides it"
    return 0
  fi
  local mem=""
  mem="$(remembered_answer 2>/dev/null || true)"
  if [ -n "$mem" ]; then
    # shellcheck disable=SC2086 — three space-separated fields this script printed itself
    set -- $mem
    CONTEXT_CAP="$1"; CONTEXT_CAP_TOKENS="$2"
    CONTEXT_CAP_WHY="remembered — you answered $3 day(s) ago, and this is kept for $ANSWER_TTL_DAYS days in $ANSWERS_F"
    return 0
  fi
  # /dev/tty or nothing, and the probe is an OPEN rather than a permission test — the reasoning is
  # spelled out at ask_skills above, where it was measured. STDIN is the script itself under the
  # documented `curl ... | bash` one-liner.
  if ! { : < /dev/tty; } 2>/dev/null; then
    CONTEXT_CAP="no"
    CONTEXT_CAP_WHY="no terminal to ask at (CI, or a pipe with no tty) — silence is a no, and nothing was remembered"
    return 0
  fi
  echo
  echo "  CONTEXT CAP — the limit gate's second trigger. It INTERRUPTS you, so it is asked."
  echo "    A session re-sends its WHOLE context on every call, so a long run pays for its entire"
  echo "    history every turn. Measured over one week on one account: 80.7% of the spend. With"
  echo "    this on, a session past the cap is refused ordinary tool calls until it writes a"
  echo "    handoff, and is pointed at \`game_loop successor\` to start a fresh session cheaply."
  echo "    Off unless you say yes. Changeable any time in .game_loop/config.json."
  printf "  Turn it on? [y/N, or a cap in tokens like 200000] "
  local reply=""
  read -r reply < /dev/tty || reply=""
  case "$reply" in
    y|Y|yes|YES|Yes) CONTEXT_CAP="yes" ;;
    ''|*[!0-9]*)     CONTEXT_CAP="no" ;;
    *)               CONTEXT_CAP="yes"; CONTEXT_CAP_TOKENS="$reply" ;;
  esac
  if [ "$CONTEXT_CAP" = "yes" ] && [ "$CONTEXT_CAP_TOKENS" -lt "$CONTEXT_CAP_FLOOR" ]; then
    echo "  $CONTEXT_CAP_TOKENS is below the floor — a cap that low refuses every call including the"
    echo "  ones that would raise it. Using $CONTEXT_CAP_FLOOR."
    CONTEXT_CAP_TOKENS="$CONTEXT_CAP_FLOOR"
  fi
  remember_answer "$CONTEXT_CAP" "$CONTEXT_CAP_TOKENS"
  CONTEXT_CAP_WHY="you answered just now, and it is kept for $ANSWER_TTL_DAYS days in $ANSWERS_F"
}

apply_context_cap() {
  case "$CONTEXT_CAP" in
    keep)
      echo
      echo "  context cap  left exactly as it was — $CONTEXT_CAP_WHY"
      return 0 ;;
    yes) ;;
    *)
      echo
      echo "  context cap  OFF — $CONTEXT_CAP_WHY"
      echo "               Turn it on later:  ./install.sh --context-cap $TARGET"
      return 0 ;;
  esac
  # INTO config.local.json, THE GITIGNORED LAYER — not the tracked config.json, and this is the
  # whole lesson of the leak above. The question was asked of a PERSON and the answer is remembered
  # machine-wide, so writing it to a tracked file would push one person's answer to their whole team
  # through git, and then to everyone who installs from that checkout. The local layer is read by
  # every component (config() merges it over config.json) and is ignored by the .gitignore this
  # installer writes — on a fresh install, and, since the migration above, on an upgrade too. That
  # second half was FALSE for every tree installed before the entry existed, and this paragraph
  # asserted it anyway: the module that argues a rule is the likeliest place to violate it.
  #
  # NEVER a blind rewrite: an unparseable config is not a config with nothing in it, and clobbering
  # one would delete whatever the site was relying on it to say.
  if ! CFG="$TARGET/.game_loop/config.local.json" TOK="$CONTEXT_CAP_TOKENS" python3 <<'PY'
import json, os, tempfile
p = os.environ["CFG"]
try:
    with open(p) as f:
        c = json.load(f)
    if not isinstance(c, dict):
        raise ValueError("not an object")
except FileNotFoundError:
    c = {}                      # absent is the ordinary case — this file is created on demand
except (OSError, ValueError):
    raise SystemExit(1)
lim = c.get("limits") if isinstance(c.get("limits"), dict) else {}
ctx = lim.get("context") if isinstance(lim.get("context"), dict) else {}
ctx["enabled"] = True
ctx["threshold_tokens"] = int(os.environ["TOK"])
lim["context"] = ctx
c["limits"] = lim
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(p) or ".", prefix=".config.")
with os.fdopen(fd, "w") as f:
    json.dump(c, f, indent=2)
    f.write("\n")
os.replace(tmp, p)
PY
  then
    echo
    echo "  ⚠ context cap NOT enabled — $TARGET/.game_loop/config.local.json could not be read as"
    echo "    JSON, and rewriting a config nobody can parse would delete whatever it meant to say."
    echo "    Fix that file, then:  ./install.sh --context-cap $TARGET"
    return 0
  fi
  echo
  echo "  context cap  ON at $CONTEXT_CAP_TOKENS tokens — $CONTEXT_CAP_WHY"
  echo "               .game_loop/config.local.json -> limits.context (the GITIGNORED layer: your"
  echo "               answer, not your team's). Past that cap a session is refused"
  echo "               ordinary tool calls until it hands off; \`game_loop successor\` starts the next."
}

install_skills() {
  [ "$WANT_SKILLS" = "yes" ] || return 0
  if ! skills_available; then
    echo "  ⚠ no skills in this payload ($SKILLS_SRC) — nothing to install."
    return 0
  fi
  mkdir -p "$SKILLS_DEST"
  local mode="linked"
  # FETCHED is set only where we downloaded the payload into $TMP, which the EXIT trap removes.
  [ "${FETCHED:-0}" = 1 ] && mode="copied"
  echo
  echo "  skills → $SKILLS_DEST"
  local d name dest
  for d in "$SKILLS_SRC"/*/; do
    [ -f "$d/SKILL.md" ] || continue
    name="$(basename "$d")"
    dest="$SKILLS_DEST/$name"
    # SOMEBODY ELSE'S SKILL OF THE SAME NAME IS NOT OURS TO REPLACE. A hand-written skill, or one
    # another tool installed, is destroyed silently by a copy — and the name collision is the ONLY
    # evidence it ever existed. Ours are recognisable two ways: a symlink into a templates/skills
    # tree, or a copy carrying the marker file we wrote next to it.
    if [ -e "$dest" ] || [ -L "$dest" ]; then
      if [ -L "$dest" ]; then
        case "$(readlink "$dest")" in
          */templates/skills/*) : ;;
          *) echo "    ⚠ kept    $name — a symlink that is not game_loop's ($(readlink "$dest"))"; continue ;;
        esac
      elif [ ! -f "$dest/$SKILL_MARK" ]; then
        echo "    ⚠ kept    $name — already there and NOT installed by game_loop. Yours, untouched."
        echo "              Ours is at $d — merge by hand if you want it."
        continue
      fi
      rm -rf "$dest"
    fi
    if [ "$mode" = "linked" ]; then
      ln -s "${d%/}" "$dest"
      echo "    linked  $name"
    else
      mkdir -p "$dest"
      cp "$d/SKILL.md" "$dest/SKILL.md"
      printf '%s\n' "installed by game_loop install.sh — safe to delete; a re-install replaces it." \
        > "$dest/$SKILL_MARK"
      echo "    copied  $name"
    fi
  done
  if [ "$mode" = "linked" ]; then
    echo "    (symlinks into $SKILLS_SRC — updating that checkout updates these)"
  else
    echo "    (copies — the payload was fetched into a temp dir, so there was nothing to link to."
    echo "     Re-run --skills-only from a clone to get symlinks that follow git pull instead.)"
  fi
  echo "    Skills are read at session start — start a new Claude Code session to use them."
}

if [ "$SKILLS_ONLY" = 1 ]; then
  if [ -n "$TARGET" ]; then
    echo "--skills-only installs user-level skills and touches no project, so it takes no target" >&2
    echo "directory (got '$TARGET'). Drop it, or drop --skills-only." >&2
    exit 1
  fi
  install_skills
  echo
  echo "Done — skills only. No project was touched."
  exit 0
fi

if [ -z "$TARGET" ]; then
  usage >&2
  exit 1
fi
if [ ! -d "$TARGET" ]; then
  echo "No such directory: $TARGET" >&2
  exit 1
fi
TARGET="$(cd "$TARGET" && pwd)"

# A VENDORED PAYLOAD IS NOT OURS TO REPLACE. installed-by.json is written by a package manager that
# placed a blessed, stamped release here; running this installer over it swaps that for whatever is
# in the SOURCE checkout at this instant — which may be dirty, ahead of any blessed commit, or on a
# branch — and drops the vendoring on the floor. `game_loop status` and the update notice already
# redirect to the packager's own command; this is the path that does the damage and it was the one
# not looking.
#
# Refused rather than warned, because the warning arrives after the copy in every design where the
# copy is the point. Escape named in the message, per INV5: a vendored install that is BROKEN must
# still be repairable by the installer that broke it.
# WOULD THIS REPLACE A BLESSED INSTALL WITH AN UNBLESSED ONE? Checked HERE, before the copy, because
# the existing ALPHA notice prints ~160 lines later — beside "Done", describing something already
# done. I wrote "a warning after the copy is a report, not a guard" in a commit message and then did
# exactly this to a consumer an hour afterwards, skimming my own warning while grepping for "Done".
#
# A FRESH install from an alpha commit is ordinary and stays a warning. The harm is the DOWNGRADE: an
# install carrying beta or stable becoming alpha, which silently removes the only signal a consumer
# has about whether anyone stands behind the code. Distinct from the vendored case above and not
# covered by it — the repo this happened to carries no packager marker at all.
#
# Only fires where the incoming level can be KNOWN before copying: a source that is its own git
# checkout, whose HEAD tags are readable. Anywhere else it says nothing rather than guessing, which
# is the rule the level machinery below already follows.
if [ "$OVER_BLESSED" -eq 0 ] && [ -f "$TARGET/.game_loop/CONFIDENCE" ]; then
  HAVE_LEVEL="$(tr -d '[:space:]' < "$TARGET/.game_loop/CONFIDENCE" 2>/dev/null)"
  if [ "$HAVE_LEVEL" = "stable" ] || [ "$HAVE_LEVEL" = "beta" ]; then
    # SAME PRECEDENCE AS THE LEVEL LOGIC BELOW THE COPY, which already had this right: tags only
    # when the source IS its own checkout, otherwise the payload's own recorded level, otherwise
    # nothing. Asking git and stopping is what broke every packager-vendored install.
    #
    # `rev-parse --git-dir` was the wrong test and is not merely narrower: it SUCCEEDS for a vendored
    # directory inside somebody else's repo, so .lamp/game_loop/ would have been judged by the
    # consuming project's tags. Right command, wrong namespace, confident answer.
    SRC_TOP_PRE="$(git -C "$SRC" rev-parse --show-toplevel 2>/dev/null || true)"
    INCOMING=""
    if [ -n "$SRC_TOP_PRE" ] && [ "$(cd "$SRC_TOP_PRE" 2>/dev/null && pwd -P)" = "$(cd "$SRC" 2>/dev/null && pwd -P)" ]; then
      INCOMING="alpha"
      for _pt in $(git -C "$SRC" tag --points-at HEAD 2>/dev/null); do
        case "$_pt" in
          stable-*) INCOMING="stable" ;;
          beta-*)   [ "$INCOMING" = "stable" ] || INCOMING="beta" ;;
        esac
      done
    elif [ -f "$SRC/.game_loop/CONFIDENCE" ]; then
      # THE PAYLOAD ALREADY CARRIES THE ANSWER, in game_loop's own format, written by game_loop's own
      # installer. Reading it needs no knowledge of any packager — which is the objection that turned
      # up this fix rather than a lamp-specific one.
      case "$(tr -d '[:space:]' < "$SRC/.game_loop/CONFIDENCE")" in
        stable) INCOMING="stable" ;;
        beta)   INCOMING="beta" ;;
        alpha)  INCOMING="alpha" ;;
        *)      INCOMING="" ;;
      esac
    fi
    if [ "$INCOMING" = "alpha" ]; then
      echo "REFUSED — this would DOWNGRADE a blessed install." >&2
      echo "  $TARGET currently carries: CONFIDENCE = $HAVE_LEVEL" >&2
      echo "  The source checkout's HEAD carries no beta-* or stable-* tag, so this install would" >&2
      echo "  be stamped ALPHA — replacing the only signal a consumer has that somebody stands" >&2
      echo "  behind this code, with the value that means nobody has said." >&2
      echo "  Mark the commit first, then install:" >&2
      echo "      game_loop confidence --mark stable   # in the source checkout" >&2
      echo "  ONLY if this install is BROKEN and reinstalling is the repair — never to get past this" >&2
      echo "  message. Taking it stamps ALPHA over a $HAVE_LEVEL install, destroying the one signal a" >&2
      echo "  consumer has about whether anybody stands behind the code:" >&2
      echo "      ./install.sh --over-blessed $TARGET" >&2
      exit 1
    fi
  fi
fi

VENDOR_MARK="$TARGET/.game_loop/installed-by.json"
# IS THE PACKAGER ITSELF THE CALLER? A payload vendored INSIDE the consumer, installing into that
# same consumer, is the packager's own upgrade running its own install command — the path the marker
# tells people to use. Refusing there deadlocks it: `lamp upgrade` invokes this, and the refusal
# names `lamp upgrade` as the remedy. Reported by a consumer who had adopted the marker by hand, and
# who could not move forward without deleting a file that states a true fact about their tree.
#
# Derived from the paths rather than from a flag the packager passes, so it needs no new contract and
# no coordinated change: nothing but a vendored payload can be inside the tree it is installing into.
SRC_REAL_PRE="$(cd "$SRC" 2>/dev/null && pwd -P || true)"
TGT_REAL_PRE="$(cd "$TARGET" 2>/dev/null && pwd -P || true)"
FROM_INSIDE=0
case "$SRC_REAL_PRE" in
  "$TGT_REAL_PRE"/*) [ -n "$TGT_REAL_PRE" ] && FROM_INSIDE=1 ;;
esac

# A DECLARED PACKAGER CALLER, for the packagers the path test cannot see: one that vendors into a
# shared store rather than into the consumer. DERIVED from the marker rather than hardcoded, so this
# file still names no package manager — a packager calling itself `lamp` sets LAMP_INSTALL, one
# calling itself `brew` sets BREW_INSTALL. lamp shipped exactly this variable independently, which is
# the agreement worth having: the same contract reached from both sides without either naming the
# other.
PKG_DECLARED=0
if [ -f "$VENDOR_MARK" ]; then
  _pkg_name="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("name",""))' "$VENDOR_MARK" 2>/dev/null || echo "")"
  if [ -n "$_pkg_name" ]; then
    _pkg_var="$(printf '%s' "$_pkg_name" | tr '[:lower:]-' '[:upper:]_' | tr -cd '[:alnum:]_')_INSTALL"
    eval "_pkg_val=\${$_pkg_var:-}"
    [ -n "$_pkg_val" ] && PKG_DECLARED=1
  fi
fi

if [ "$OVER_VENDORED" -eq 0 ] && [ "$FROM_INSIDE" -eq 0 ] && [ "$PKG_DECLARED" -eq 0 ] && [ -f "$VENDOR_MARK" ]; then
  VENDOR_NAME="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("name","?"))' "$VENDOR_MARK" 2>/dev/null || echo "?")"
  VENDOR_CMD="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("upgrade",""))' "$VENDOR_MARK" 2>/dev/null || echo "")"
  echo "REFUSED — $TARGET carries a VENDORED game_loop payload." >&2
  echo "  WHAT WAS TESTED, all three true at once:" >&2
  echo "    1. $TARGET/.game_loop/installed-by.json exists — placed by: $VENDOR_NAME" >&2
  echo "    2. the source payload is NOT inside this project (it is at $SRC)," >&2
  echo "       so this is not $VENDOR_NAME running its own upgrade from a tree it vendored here" >&2
  echo "    3. \$$_pkg_var is not set in the environment, which is how $VENDOR_NAME declares" >&2
  echo "       itself the caller. Any of those three false and this would have proceeded." >&2
  [ -n "$VENDOR_CMD" ] && echo "  Upgrade THROUGH it, which keeps the blessed release, its VERSION stamp and its CONFIDENCE:" >&2
  [ -n "$VENDOR_CMD" ] && echo "      $VENDOR_CMD" >&2
  echo "  This installer would copy whatever is in the source checkout RIGHT NOW — possibly dirty," >&2
  echo "  possibly ahead of any blessed commit — and undo the vendoring." >&2
  echo "  If that is genuinely what you want (a broken vendored install is the case that needs it):" >&2
  echo "      ./install.sh --over-vendored $TARGET" >&2
  exit 1
fi

if [ "$TARGET" = "$SRC" ]; then
  # Name the EVIDENCE, not an inference about which repo you are in. The old wording asserted
  # "that is the game_loop repo itself", which cost a bug reporter a control run to disprove —
  # their directory was a stub, not this repo. What is actually known is that the two paths match.
  echo "REFUSED: the payload and the target are the same directory —" >&2
  echo "    $TARGET" >&2
  echo "Installing a checkout onto itself would copy bin/ over its own source. If this IS the" >&2
  echo "game_loop repo it already dogfoods game_loop and needs no install; if you meant to upgrade" >&2
  echo "a project, name that project's path instead of this one." >&2
  exit 1
fi

# WHICH FILES ARE THE PROJECT'S is single-sourced in the payload — `game_loop owned --porcelain`
# (see OWNED_FILES in .game_loop/bin/game_loop). Read here rather than listed again, so adding an
# owned file is one line in one place instead of a hunt through the installer.
OWNED="$(python3 "$SRC/.game_loop/bin/game_loop" owned --porcelain 2>/dev/null \
         | python3 -c 'import json, sys
for o in json.load(sys.stdin)["owned"]:
    print(o["path"], o["seed_from"], "rule" if o["rule"] else "notes", sep="\t")' 2>/dev/null || true)"
if [ -z "$OWNED" ]; then
  echo "Could not read the owned-file set from the payload (game_loop owned --porcelain)." >&2
  echo "The payload at $SRC looks incomplete — re-fetch it." >&2
  exit 1
fi

# Does this checkout carry any of the project's own files? "Has a harness worth copying" — one
# owned file is enough, because a half-installed parent is still the project's rules and not ours.
has_owned() {
  local dir="$1" name rest
  while IFS=$'\t' read -r name rest; do
    [ -n "$name" ] || continue
    [ -e "$dir/.game_loop/$name" ] && return 0
  done <<EOF
$OWNED
EOF
  return 1
}

# The MAIN checkout of a linked worktree, or nothing. `git worktree list --porcelain` prints the
# main worktree FIRST; that is the whole detection. Every failure mode — no git, not a repo, a
# detached HEAD, a bare main worktree (no files to copy), a parent that has been deleted — leaves
# this printing nothing and returning non-zero, so the ordinary path is reached unchanged.
main_checkout_of() {
  local tree="$1" listing first path
  command -v git >/dev/null 2>&1 || return 1
  listing="$(git -C "$tree" worktree list --porcelain 2>/dev/null)" || return 1
  [ -n "$listing" ] || return 1
  first="$(printf '%s\n' "$listing" | awk 'NF==0 { exit } { print }')"
  if printf '%s\n' "$first" | grep -qx 'bare'; then return 1; fi
  path="$(printf '%s\n' "$first" | sed -n 's/^worktree //p' | head -1)"
  [ -n "$path" ] && [ -d "$path" ] || return 1
  path="$(cd "$path" 2>/dev/null && pwd -P)" || return 1
  [ "$path" != "$(cd "$tree" && pwd -P)" ] || return 1
  printf '%s\n' "$path"
}

# THE LINKED WORKTREES THIS INSTALL IS ABOUT TO DRIFT (#98). The commit gate resolves per tree and
# compares a worktree's harness against the MAIN CHECKOUT's, so installing here silently changes
# what every other live tree is measured against. Nothing used to fire at upgrade time: the install
# succeeds, `status` looks healthy here, and the worktrees look fine because nothing has asked them
# anything yet. It surfaces later as a REFUSED COMMIT on finished work — the most expensive moment
# to find out, and it lands on whoever holds that work rather than on whoever caused the drift.
#
# Reported by a consumer who hit it on six worktrees at once and only noticed because they ran a
# reconcile for an unrelated reason. They were then DECLINING a beneficial upgrade, because the
# blast radius of installing was invisible at the moment of choosing.
#
# This warns, it does not refuse: the upgrade is usually right, and a gate that blocks it would be
# routed around. What it must not do is stay quiet, which is what it did before. Printed BEFORE
# anything is written, so it is a thing you can still act on rather than a report of what happened.
linked_worktrees_of() {
  local tree="$1" listing
  command -v git >/dev/null 2>&1 || return 0
  listing="$(git -C "$tree" worktree list --porcelain 2>/dev/null)" || return 0
  # every `worktree ` line after the first block — the main checkout is printed first, always
  printf '%s\n' "$listing" | sed -n 's/^worktree //p' | tail -n +2
}

warn_worktrees_about_to_drift() {
  local target="$1" others n
  # Only when installing INTO the main checkout. A worktree adopting its parent is the ordinary
  # path and drifts nobody.
  main_checkout_of "$target" >/dev/null 2>&1 && return 0
  others="$(linked_worktrees_of "$target")"
  [ -n "$others" ] || return 0
  n="$(printf '%s\n' "$others" | grep -c .)"
  echo ""
  echo "⚠ $n LINKED WORKTREE(S) WILL DRIFT FROM THIS INSTALL."
  echo "  The commit gate compares each tree's harness against THIS checkout's, so writing here"
  echo "  changes what they are measured against. They will not notice now — it surfaces later as"
  echo "  a refused commit on finished work, for whoever is holding that work."
  printf '%s\n' "$others" | sed 's/^/    /'
  echo ""
  echo "  Re-provision each one AFTER this finishes, from this directory:"
  printf '%s\n' "$others" | sed "s|^|    $0 |"
  echo ""
  echo "  WHAT THIS CANNOT SEE: whether they actually drifted. It counts the trees git knows about"
  echo "  and nothing more — a tree may already match, or may carry its own harness on purpose."
  echo "  \`game_loop worktree --porcelain\` in each one answers that after the fact."
  echo ""
}

warn_worktrees_about_to_drift "$TARGET"

# Resolve the adoption source BEFORE anything is copied: a refusal that has already written half a
# harness into the tree is not a refusal.
ADOPT_FROM=""
ADOPT_WHY=""
if [ -n "$SAME_AS" ]; then
  if [ "$FORCE_FRESH" = 1 ]; then
    echo "--same-as and --fresh ask for opposite things (adopt that tree's rules / seed blank ones)." >&2
    exit 1
  fi
  if [ ! -d "$SAME_AS" ]; then
    echo "--same-as: no such directory: $SAME_AS" >&2
    exit 1
  fi
  SAME_AS="$(cd "$SAME_AS" && pwd)"
  if [ "$SAME_AS" = "$TARGET" ]; then
    echo "--same-as points at the target itself — a tree already carries its own harness." >&2
    exit 1
  fi
  if ! has_owned "$SAME_AS"; then
    echo "REFUSED — --same-as $SAME_AS carries no game_loop files to copy." >&2
    echo "  Install there first, then run this again. Seeding the blank templates instead would" >&2
    echo "  hand this tree an empty verify.yaml, which owes nothing and reports success anyway." >&2
    exit 1
  fi
  ADOPT_FROM="$SAME_AS"
  ADOPT_WHY="--same-as"
elif PARENT="$(main_checkout_of "$TARGET")"; then
  if has_owned "$PARENT"; then
    ADOPT_FROM="$PARENT"
    ADOPT_WHY="linked worktree"
  elif [ "$FORCE_FRESH" = 1 ] || has_owned "$TARGET"; then
    : # an explicit --fresh, or a re-install in a tree that already has its own files
  else
    echo "REFUSED — $TARGET is a LINKED WORKTREE of" >&2
    echo "  $PARENT" >&2
    echo "and that checkout carries no game_loop files. These are two trees of ONE project, so" >&2
    echo "seeding the blank templates here would give this tree a DIFFERENT harness from the" >&2
    echo "project it belongs to — an empty verify.yaml owes nothing, so the commit gate would" >&2
    echo "report success while checking nothing at all." >&2
    echo >&2
    echo "  → install into the main checkout first:  ./install.sh $PARENT" >&2
    echo "  → or copy another tree's rules:          ./install.sh --same-as <checkout> $TARGET" >&2
    echo "  → or, if this tree really is its own project:  ./install.sh --fresh $TARGET" >&2
    exit 1
  fi
fi

# Fresh install vs update: decided before we copy anything, so the closing summary can say which.
if [ -f "$TARGET/.game_loop/bin/game_loop" ]; then FRESH=0; else FRESH=1; fi

echo "Installing game_loop into: $TARGET"
mkdir -p "$TARGET/.game_loop/bin"

# Was this repo centrally wired BEFORE this run? Checked here, before anything below touches
# .game_loop/bin/ — a repo written by `--central` carries the 5 shims but never guard-writes-impl.sh
# (see the --central branch below), so its absence on an existing, non-fresh install is the signal.
WAS_CENTRAL=0
if [ "$CENTRAL" != 1 ] && [ "$FRESH" != 1 ] && [ ! -f "$TARGET/.game_loop/bin/guard-writes-impl.sh" ]; then
  WAS_CENTRAL=1
fi

if [ "$CENTRAL" = 1 ]; then
  # --central: don't copy the tool at all. Write 5 tiny shims that dispatch to a shared, machine-wide
  # install instead (docs/how-it-works.md has the full story). The other 5 files a normal install
  # carries — guard-writes-impl.sh, guard-mcp-impl.sh, limit-probe.sh, notify.py, flair.py — are never
  # looked up relative to the LOCAL repo (they resolve via CODE_ROOT, wherever the running code
  # actually lives), so this repo needs none of them, not even as shims.
  cp "$SRC/templates/central-shims/game_loop" "$SRC/templates/central-shims/watchdog" \
     "$SRC/templates/central-shims/guard-writes.sh" "$SRC/templates/central-shims/guard-mcp.sh" \
     "$SRC/templates/central-shims/verify" \
     "$TARGET/.game_loop/bin/"
  # A door without its room would be a broken install — but it cannot reach here. The payload
  # completeness probe above (`game_loop owned --porcelain`, ~line 737) runs the payload's OWN
  # entry point, so a stub whose module is missing dies on ImportError there and the install
  # refuses with "payload looks incomplete" before any copy happens. A second refusal at this
  # point was written and then removed: it never fired, and a guard that cannot fire reads as
  # protection while providing none (#111).
  chmod +x "$TARGET/.game_loop/bin/game_loop" "$TARGET/.game_loop/bin/watchdog" \
           "$TARGET/.game_loop/bin/guard-writes.sh" "$TARGET/.game_loop/bin/guard-mcp.sh" \
           "$TARGET/.game_loop/bin/verify"
  # Remove anything a PRIOR non-central install left behind — switching modes must not leave dead,
  # unreferenced copies sitting in the tree looking like they still matter.
  rm -f "$TARGET/.game_loop/bin/guard-writes-impl.sh" "$TARGET/.game_loop/bin/guard-mcp-impl.sh" \
        "$TARGET/.game_loop/bin/limit-probe.sh" "$TARGET/.game_loop/bin/notify.py" \
        "$TARGET/.game_loop/bin/flair.py" "$TARGET/.game_loop/bin/remind.py"
  rm -rf "$TARGET/.game_loop/offers"   # the reminder catalogue is read from the central install too
  echo "  $([ "$FRESH" = 1 ] && echo wrote || echo refreshed)  .game_loop/bin/ — 5 dispatcher shims (game_loop, watchdog, guard-writes.sh, guard-mcp.sh, verify), no local copy of the tool"
  GLC="${GAME_LOOP_CENTRAL:-$HOME/.claude/game_loop-central}"
  if [ -x "$GLC/.game_loop/bin/game_loop" ]; then
    echo "  central install found at $GLC — reachable right now"
  else
    echo "  ⚠ no central install at $GLC yet — hooks will degrade (open for writes, closed for MCP) until one exists"
    echo "    populate it with: game_loop self --pin <ref> --dest $GLC"
  fi
else
  # Always refresh the executables — they are the tool. (flair.py is decoration and notify.py is
  # paging; both are imported by the others and both degrade to no-ops.)
  # _gl_impl.py IS THE TOOL; bin/game_loop is a ~30-line door that imports it (so Python caches the
  # bytecode instead of re-parsing 10k lines on all 3,126 spawns a suite makes). Ship the door
  # without the room and every install is a stub importing a module that is not there.
  #
  # COPIED ONLY IF THE PAYLOAD HAS IT (#111), and this is a VERSION-SKEW fix rather than a nicety.
  # The documented provisioning shape pins the payload by ref and fetches THIS INSTALLER FROM MAIN,
  # so a new installer meets an old payload by construction. Every stable-* tag predates the split,
  # so an unconditional `cp` of this path aborted the whole install with
  #     cp: .../payload/.game_loop/bin/_gl_impl.py: No such file or directory
  # — a hard failure, on a payload that was perfectly installable a commit earlier.
  IMPL=""
  [ -f "$SRC/.game_loop/bin/_gl_impl.py" ] && IMPL="$SRC/.game_loop/bin/_gl_impl.py"
  # remind.py: the same version-skew rule, for the same reason — a payload pinned before reminders
  # existed is still installable, and its _gl_impl.py does not import a module it never had.
  REMIND=""
  [ -f "$SRC/.game_loop/bin/remind.py" ] && REMIND="$SRC/.game_loop/bin/remind.py"
  cp "$SRC/.game_loop/bin/game_loop" ${IMPL:+"$IMPL"} ${REMIND:+"$REMIND"} \
     "$SRC/.game_loop/bin/watchdog" \
     "$SRC/.game_loop/bin/guard-writes.sh" "$SRC/.game_loop/bin/guard-writes-impl.sh" \
     "$SRC/.game_loop/bin/guard-mcp.sh" "$SRC/.game_loop/bin/guard-mcp-impl.sh" \
     "$SRC/.game_loop/bin/verify" "$SRC/.game_loop/bin/flair.py" "$SRC/.game_loop/bin/notify.py" \
     "$SRC/.game_loop/bin/limit-probe.sh" \
     "$TARGET/.game_loop/bin/"
  chmod +x "$TARGET/.game_loop/bin/game_loop" "$TARGET/.game_loop/bin/watchdog" \
           "$TARGET/.game_loop/bin/guard-writes.sh" "$TARGET/.game_loop/bin/guard-writes-impl.sh" \
           "$TARGET/.game_loop/bin/guard-mcp.sh" "$TARGET/.game_loop/bin/guard-mcp-impl.sh" \
           "$TARGET/.game_loop/bin/verify" "$TARGET/.game_loop/bin/limit-probe.sh"
  # THE REMINDER CATALOGUE (.game_loop/offers/): game_loop's own entries for tools that ship no
  # offer of their own. Replaced whole, never merged: it is game_loop's, versioned with it, and an
  # entry dropped upstream must not linger here as an offer nobody maintains. What a project ADOPTED
  # from it lives in .game_loop/reminders.json, which this never touches.
  if [ -d "$SRC/.game_loop/offers" ]; then
    rm -rf "$TARGET/.game_loop/offers"
    cp -R "$SRC/.game_loop/offers" "$TARGET/.game_loop/offers"
  fi
  echo "  $([ "$FRESH" = 1 ] && echo copied || echo refreshed)  .game_loop/bin/ (game_loop, watchdog, guard-writes.sh + -impl, guard-mcp.sh + -impl, verify, flair.py, notify.py, remind.py, limit-probe.sh)"
  if [ "$WAS_CENTRAL" = 1 ]; then
    echo "  reverted from central dispatch to full local copies — this repo no longer depends on a central install"
  fi
fi

# The behaviour record ships and is ALWAYS refreshed — it is tool data, not one of the project's own
# files. Refreshing it is what makes the installed copy mean "the record as of your install", which
# is what `status` diffs against main to name changes you have not seen (#37). Seeding it once and
# leaving it would freeze the baseline at the first install and the notice would repeat forever.
if [ -f "$SRC/.game_loop/behaviour.json" ]; then
  cp "$SRC/.game_loop/behaviour.json" "$TARGET/.game_loop/behaviour.json"
  echo "  $([ "$FRESH" = 1 ] && echo copied || echo refreshed)  .game_loop/behaviour.json (what an existing verb now costs or refuses differently)"
fi

# THE AGENT BRIEF SHIPS (#60). It did not, and that was the hole under the whole of item 1: llms.txt
# is the file written for the agent, and it existed only in game_loop's own repo. An installed
# project had NOTHING for an agent to read — so a session that arrived by a global slash command,
# never having loaded the project's CLAUDE.md, met a refusal with no document behind it. A pointer
# is worthless without the thing it points at, and I nearly shipped one naming a path that is absent
# from every consumer. Refreshed like the executables, because it is tool documentation rather than
# one of the project's own files.
# The claims record ships and is always refreshed, like behaviour.json: it is tool data describing
# what this HARNESS believes about the host, not one of the project's own files. A consumer needs it
# because the belief is the harness's and the risk is theirs -- if the host moved, their limit gate
# is the thing that fails toward believing there is headroom.
if [ -f "$SRC/.game_loop/claims.json" ]; then
  cp "$SRC/.game_loop/claims.json" "$TARGET/.game_loop/claims.json"
  echo "  $([ "$FRESH" = 1 ] && echo copied || echo refreshed)  .game_loop/claims.json (what this harness believes about its host, and when it last checked)"
fi

if [ -f "$SRC/llms.txt" ]; then
  cp "$SRC/llms.txt" "$TARGET/.game_loop/llms.txt"
  echo "  $([ "$FRESH" = 1 ] && echo copied || echo refreshed)  .game_loop/llms.txt (the agent brief — what a refusal points at)"
fi

# THE REACH RULES SHIP, and are always refreshed: game_loop's wording of advice that showrunner's
# reach gate gives when an agent hand-rolls something game_loop already does. The rules describe
# game_loop's behaviour, so game_loop words them. If showrunner held its own copy, that copy would
# be a second statement of game_loop's behaviour, free to disagree with this one. A project without
# showrunner carries the file and nothing reads it, which costs one small file.
if [ -f "$SRC/.game_loop/reach.json" ]; then
  cp "$SRC/.game_loop/reach.json" "$TARGET/.game_loop/reach.json"
  echo "  $([ "$FRESH" = 1 ] && echo copied || echo refreshed)  .game_loop/reach.json (advice showrunner's reach gate gives on game_loop's behalf)"
fi

# Stamp the game_loop commit we installed from, so `status` can flag when a re-install is due. From a
# clone that's HEAD; from the curl/tarball path (no .git) ask GitHub for the ref's sha. Best effort.
GL_SHA=""
# WHOSE CHECKOUT IS THIS? git resolves by walking UP, so `git -C "$SRC" rev-parse HEAD` inside a
# VENDORED copy -- one with no .git of its own, which is what any extraction or package manager
# produces -- does not fail. It finds the CONSUMING repo's .git and answers with that repo's HEAD.
# Measured: a game_loop archive at .vendor/ inside a throwaway consumer reported the consumer's sha,
# not game_loop's, and would have stamped VERSION with a commit from an unrelated repository.
#
# The discriminator is the toplevel: a source that is its own checkout has one equal to itself.
# Nothing else distinguishes them, and the failure is silent in the worst way -- a plausible sha,
# from a real repo, that describes none of the installed files.
SRC_TOP="$(git -C "$SRC" rev-parse --show-toplevel 2>/dev/null || true)"
SRC_OWN=0
if [ -n "$SRC_TOP" ] && [ "$(cd "$SRC_TOP" 2>/dev/null && pwd -P)" = "$(cd "$SRC" 2>/dev/null && pwd -P)" ]; then
  SRC_OWN=1
fi
if [ "$SRC_OWN" = 1 ]; then
  GL_SHA="$(git -C "$SRC" rev-parse HEAD)"
elif [ -f "$SRC/.game_loop/VERSION" ]; then
  # A vendored tree may carry the stamp its packager wrote. That is the only party that knows which
  # commit the extraction came from, so it is the only honest source here.
  GL_SHA="$(tr -d '[:space:]' < "$SRC/.game_loop/VERSION")"
  echo "  note    the source is not its own git checkout; carried its recorded VERSION forward"
elif [ "${FETCHED:-0}" = 1 ] && command -v curl >/dev/null 2>&1; then
  # ONLY when we fetched it. Asking GitHub for $REF's sha describes the payload when the payload IS
  # that download -- and describes nothing when $SRC is a directory somebody handed us. A vendored
  # tree extracted from an OLD commit would otherwise be stamped with today's main, which is the
  # same lie as stamping the consumer's HEAD, arrived at by a different road.
  # GIT PROTOCOL FIRST, REST second. The unauthenticated REST API allows 60 requests an hour PER IP,
  # shared by everything on the machine and by everyone behind the same address — so a team pulling
  # this down on the same afternoon exhausts it between them, and every install after that gets no
  # VERSION and therefore a permanently silent update check. Measured here, twice, and the second
  # time the budget read 0 of 60.
  #
  # `git ls-remote` answers the same question over the git protocol, which that budget does not
  # govern. `$REF^{}` dereferences an ANNOTATED tag to its commit; a lightweight tag or a branch has
  # nothing to dereference and returns empty, so the plain ref is tried next. The REST call stays as
  # the last resort for a machine with no git.
  if command -v git >/dev/null 2>&1; then
    GL_SHA="$(git ls-remote "https://github.com/$REPO" "$REF^{}" 2>/dev/null | awk 'NR==1{print $1}')"
    [ -n "$GL_SHA" ] || GL_SHA="$(git ls-remote "https://github.com/$REPO" "$REF" 2>/dev/null | awk 'NR==1{print $1}')"
  fi
  if [ -z "${GL_SHA:-}" ]; then
    GL_SHA="$(curl -fsSL "https://api.github.com/repos/$REPO/commits/$REF" 2>/dev/null \
              | python3 -c 'import json,sys; print((json.load(sys.stdin) or {}).get("sha",""))' 2>/dev/null || true)"
  fi
fi
# THE STAMP MUST DESCRIBE WHAT LANDED. The payload is copied from the source WORKING TREE, while the
# sha comes from HEAD -- the same thing only when that tree is clean. Installing from a checkout with
# uncommitted work therefore stamped a commit whose content is not what was copied, and since
# `status` uses the stamp to decide whether a re-install is due, the target reported itself current
# while carrying files that exist in no commit. Reported by a downstream package manager that read
# install.sh rather than guessing, and verified here before fixing.
#
# NOT REFUSED, MARKED. Installing from a work-in-progress checkout is a legitimate thing to do -- it
# is how this repo is developed. What is not legitimate is recording it as though it were a commit.
# Only meaningful when the source IS its own checkout -- otherwise this compares against whichever
# repository git walked up into, which is the same defect one line down.
if [ "$SRC_OWN" = 1 ] && [ -n "$GL_SHA" ] && ! git -C "$SRC" diff --quiet HEAD 2>/dev/null; then
  GL_SHA="${GL_SHA}-dirty"
  echo "  ⚠ the source checkout has uncommitted changes, so what was copied is NOT $(printf '%s' "$GL_SHA" | cut -c1-8)."
  echo "    Stamped -dirty: the sha does not describe these files, and status will say so."
fi
if [ -z "$GL_SHA" ]; then
  echo "  ⚠ no VERSION stamped: the source is not its own git checkout and carries no recorded"
  echo "    VERSION, so nothing here knows which commit these files came from. Leaving it UNSET is"
  echo "    the honest answer — a wrong sha would make the update check confidently wrong."
  echo "    WHAT IT COSTS YOU: with no stamp, \`status\` cannot tell you a newer game_loop exists."
  echo "    It goes quiet rather than wrong, and quiet is indistinguishable from up to date."
  echo "    LIKELIEST CAUSE: no git on this machine AND the GitHub REST lookup unavailable. That"
  echo "    budget is 60 requests an hour PER IP, shared by everyone behind one address, so a team"
  echo "    installing on the same afternoon can use it up between them — and a GitHub incident"
  echo "    produces the same silence. Installing git avoids both, since the sha is then read over"
  echo "    the git protocol. Otherwise re-run this later; nothing else about the install is wrong."
fi
# WHAT LEVEL WAS THE SOURCE AT? A clone gives you whatever was on main that morning, so the sha
# alone does not say whether the author stands behind it. Carried into the target so `status` can
# say it later, when nobody remembers which commit they installed from.
# THE LEVEL RIDES TAGS, AND AN EXTRACTION HAS NO TAGS. A `git archive` of a marked commit carries
# none of them, so the resolver correctly finds no mark and correctly applies the default -- and a
# commit tagged stable installs itself as ALPHA. Measured end to end by a packager an hour after the
# scheme shipped, and it is the worse half of the same gap as the VERSION stamp: alpha is the
# DEFAULT, so the failure is silent by construction and reads as an honest answer.
#
# So the level travels as a FILE when there are no tags to read. Deliberately the SAME file this
# installer writes, rather than any packager's own format: a vendored tree that carries
# .game_loop/CONFIDENCE (and .game_loop/VERSION) is honoured, whoever produced it. game_loop names
# no package manager, and any of them can satisfy this with two lines and no coupling either way.
GL_LEVEL=""
if [ "$SRC_OWN" = 1 ]; then
  GL_LEVEL="alpha"
  for _t in $(git -C "$SRC" tag --points-at HEAD 2>/dev/null); do
    case "$_t" in
      stable-*) GL_LEVEL="stable" ;;
      beta-*)   [ "$GL_LEVEL" = "stable" ] || GL_LEVEL="beta" ;;
    esac
  done
elif [ "${FETCHED:-0}" = 1 ] && [ -n "$LEVEL_REF" ]; then
  # WE ASKED GITHUB FOR A LEVEL REF AND IT ANSWERED (#61). A codeload tarball carries no .git, so
  # `git tag --points-at` cannot run and the level fell through to the alpha DEFAULT — meaning an
  # install from a commit carrying a stable mark recorded ALPHA, and recorded it silently, because
  # alpha is what absence looks like. Correct by the scheme's rules and wrong about the world.
  #
  # Requesting refs/tags/stable-<sha> (or the moving channel ref) from the configured repo and
  # receiving a tree IS the proof: that resolution was done by the remote against its own refs, and
  # it is the same trust root as fetching the payload at all. What it does NOT prove is anything
  # about a repo nobody configured — GAME_LOOP_REPO points somewhere, and this records that
  # somewhere's judgement, exactly as the rest of the install does.
  GL_LEVEL="$LEVEL_REF"
  echo "  note    level taken from the ref this was fetched by ($REF) — a tarball carries no tags"
elif [ -f "$SRC/.game_loop/CONFIDENCE" ]; then
  GL_LEVEL="$(tr -d '[:space:]' < "$SRC/.game_loop/CONFIDENCE")"
  case "$GL_LEVEL" in
    alpha|beta|stable) echo "  note    the source is not its own checkout; carried its recorded level ($GL_LEVEL) forward" ;;
    *) GL_LEVEL="" ;;
  esac
fi
if [ -z "$GL_LEVEL" ]; then
  GL_LEVEL="alpha"
fi
printf '%s\n' "$GL_LEVEL" > "$TARGET/.game_loop/CONFIDENCE"
if [ "$GL_LEVEL" = "alpha" ]; then
  echo "  ⚠ installed from an ALPHA commit — nothing marks it, which is the DEFAULT rather than a"
  echo "    judgement. The author pushes while features are half-landed. For something they stand"
  echo "    behind: git tag -l 'beta-*' 'stable-*'"
else
  echo "  level   $GL_LEVEL — the source commit carries a $GL_LEVEL mark"
fi
if [ -n "$GL_SHA" ]; then
  printf '%s\n' "$GL_SHA" > "$TARGET/.game_loop/VERSION"
  echo "  stamped .game_loop/VERSION ($(printf '%s' "$GL_SHA" | cut -c1-8)) — status flags when a re-install is due"
  # #49: this install is the thing that INVALIDATES the update cache, so it must not leave it
  # behind. The cached `latest` was recorded before the sha just stamped existed, and comparing the
  # two guarantees a wrong answer for the whole TTL — precisely the window in which somebody runs
  # `status` to confirm the update worked.
  rm -f "$TARGET/.game_loop/.update_cache.json"
fi

# Seed the user-owned files only if absent — never clobber their config or notes. With an adoption
# source resolved, "absent" is filled from THAT tree instead of from the shipped templates: the two
# trees are one project, so its rules are the right default, and the blank template is the wrong one.
# $2 is where a FRESH seed comes from (templates/verify.yaml for the one that ships empty).
seed() {
  local dest="$1" src="${2:-.game_loop/$1}"
  if [ -e "$TARGET/.game_loop/$dest" ]; then
    echo "  kept    .game_loop/$dest (already present)"
  elif [ -n "$ADOPT_FROM" ] && [ -e "$ADOPT_FROM/.game_loop/$dest" ]; then
    cp "$ADOPT_FROM/.game_loop/$dest" "$TARGET/.game_loop/$dest"
    echo "  adopted .game_loop/$dest (from $ADOPT_FROM)"
  else
    cp "$SRC/$src" "$TARGET/.game_loop/$dest"
    echo "  seeded  .game_loop/$dest"
  fi
}
if [ -n "$ADOPT_FROM" ]; then
  echo "  adopting the harness of $ADOPT_FROM ($ADOPT_WHY) — its rules, not the blank templates"
fi

# THE PARENT'S OWN SCRIPTS, not just its rules (#69). verify.yaml can invoke a script the PROJECT
# wrote, which lives in .game_loop/bin/ because that is where the rule points at it. Adopting the
# rules without them produces a tree whose gate names a command that is not there — and since #66
# that is correctly reported as "could not tell", so an orchestrator correctly refuses to dispatch
# and no tree can satisfy both. Every gate right, no forward path.
#
# EXTRAS ONLY. Anything the payload ships is copied from the payload further down, so adopting a
# parent can never install its older game_loop over this newer one. Carried rather than seeded:
# these have no template to fall back on.
if [ -n "$ADOPT_FROM" ] && [ -d "$ADOPT_FROM/.game_loop/bin" ]; then
  mkdir -p "$TARGET/.game_loop/bin"
  ADOPTED_EXTRAS=""
  for _f in "$ADOPT_FROM"/.game_loop/bin/*; do
    [ -f "$_f" ] || continue
    _n="$(basename "$_f")"
    # Shipped by this payload? then it is game_loop's, and the payload copy wins.
    [ -e "$SRC/.game_loop/bin/$_n" ] && continue
    [ -e "$TARGET/.game_loop/bin/$_n" ] && continue
    cp "$_f" "$TARGET/.game_loop/bin/$_n"
    [ -x "$_f" ] && chmod +x "$TARGET/.game_loop/bin/$_n"
    ADOPTED_EXTRAS="$ADOPTED_EXTRAS $_n"
  done
  if [ -n "$ADOPTED_EXTRAS" ]; then
    echo "  adopted .game_loop/bin/ project script(s):$ADOPTED_EXTRAS (from $ADOPT_FROM)"
    echo "          a rule that names a command absent from this tree is a gate that cannot run"
  fi
fi
# Driven by the payload's own owned-file set (read into $OWNED above), so this loop never has to be
# edited when game_loop adds a file.
while IFS=$'\t' read -r OWNED_NAME OWNED_SRC OWNED_KIND; do
  [ -n "$OWNED_NAME" ] || continue
  seed "$OWNED_NAME" "$OWNED_SRC"
done <<EOF
$OWNED
EOF

# An adopted tree whose files were ALREADY there may still differ from the tree it belongs to — and
# `seed` correctly refuses to clobber them. Say so, loudly, rather than leaving two rule sets running.
if [ -n "$ADOPT_FROM" ]; then
  DRIFTED=""
  while IFS=$'\t' read -r OWNED_NAME OWNED_SRC OWNED_KIND; do
    [ -n "$OWNED_NAME" ] || continue
    [ "$OWNED_KIND" = "rule" ] || continue
    [ -e "$ADOPT_FROM/.game_loop/$OWNED_NAME" ] || continue
    cmp -s "$TARGET/.game_loop/$OWNED_NAME" "$ADOPT_FROM/.game_loop/$OWNED_NAME" \
      || DRIFTED="$DRIFTED $OWNED_NAME"
  done <<EOF
$OWNED
EOF
  if [ -n "$DRIFTED" ]; then
    echo "  ⚠ DRIFT — these were already present and DIFFER from $ADOPT_FROM, and were kept:"
    for D in $DRIFTED; do echo "      .game_loop/$D"; done
    echo "    Two trees of one project are enforcing two rule sets. Yours to resolve — nothing here"
    echo "    overwrites a file you own. \`game_loop status\` re-states it, and"
    echo "    \`game_loop worktree --porcelain\` answers it as JSON."
  fi
fi

# Set project_name in a freshly-seeded config to the target's directory name — but NEVER in an
# adopted one: there the name is the PROJECT's, and renaming it to this tree's directory name would
# manufacture the very drift the adoption just prevented.
RENAME_PROJECT=1
if [ -n "$ADOPT_FROM" ] && cmp -s "$TARGET/.game_loop/config.json" "$ADOPT_FROM/.game_loop/config.json"; then
  RENAME_PROJECT=0
fi
if [ "$RENAME_PROJECT" = 1 ]; then
python3 - "$TARGET" <<'PY'
import json, os, sys
target = sys.argv[1]
cf = os.path.join(target, ".game_loop", "config.json")
try:
    with open(cf) as f:
        c = json.load(f)
except (OSError, ValueError):
    sys.exit(0)
if c.get("project_name") in (None, "", "game_loop"):
    c["project_name"] = os.path.basename(target)
    with open(cf, "w") as f:
        json.dump(c, f, indent=2)
        f.write("\n")
PY
fi

# --local's OTHER HALF. Hooks in settings.local.json reach nobody, but a committed .game_loop/ still
# would — the payload, the state, the log. A "for me only" install that ships the harness to the team
# anyway would be the disclosure problem again wearing a flag. Appended to the repo's own .gitignore,
# idempotently, and only when asked: the SHARED install deliberately tracks .game_loop/ and must not
# have it ignored out from under it.
GI_ROOT="$TARGET/.gitignore"
GI_MARK="# game_loop, installed with --local: for this machine only, not the team."

# WHERE --local's IGNORE GOES, and this moved (#127). It used to append to the target's tracked
# .gitignore, which is the one thing the flag promises not to do: a private decision arriving as a
# diff on everybody's next pull. Raised by showrunner, argued better by a consumer of theirs, and
# then MEASURED here — `git status --porcelain` after a --local install was exactly " M .gitignore",
# the tracked file and nothing else. .git/info/exclude is git's own place for "ignore my tooling in
# my clone without telling my teammates", it takes the same syntax including # comments, and the
# marked-block convention the revert depends on transfers verbatim.
#
# RESOLVED INSIDE THE TARGET, because `rev-parse --git-common-dir` answers RELATIVE to the repo you
# asked about — joining it to the installer's own cwd writes the WRONG repo's exclude file, and a
# hand-check then passes by reading the file it just wrongly wrote. showrunner hit exactly that and
# handed it over as the trap on the way here.
# THE ANSWER MUST BE NON-EMPTY, and that is not pedantry. `cd "$(cmd)"` where cmd FAILED becomes
# `cd ""`, which bash treats as staying put rather than erroring — so a non-repository target
# silently resolved to the target itself and this wrote $TARGET/info/exclude, a file git never
# reads, while printing "wrote .git/info/exclude". A false success: told the payload was ignored
# when it was not. Found by driving the non-repo case, not by reading the diff — the third time in
# this file's history that only a real run caught it.
GL_EXCLUDE=""
GL_IS_WORKTREE=0
GL_COMMON_REL=$( cd "$TARGET" 2>/dev/null && git rev-parse --git-common-dir 2>/dev/null ) || GL_COMMON_REL=""
if [ -n "$GL_COMMON_REL" ]; then
  COMMON=$( cd "$TARGET" 2>/dev/null && cd "$GL_COMMON_REL" 2>/dev/null && pwd ) || COMMON=""
  GL_GITDIR_REL=$( cd "$TARGET" 2>/dev/null && git rev-parse --git-dir 2>/dev/null ) || GL_GITDIR_REL=""
  GITDIR=$( cd "$TARGET" 2>/dev/null && cd "$GL_GITDIR_REL" 2>/dev/null && pwd ) || GITDIR=""
  if [ -n "$COMMON" ]; then
    [ -n "$GITDIR" ] && [ "$COMMON" != "$GITDIR" ] && GL_IS_WORKTREE=1
    GL_EXCLUDE="$COMMON/info/exclude"
  fi
fi

# THE MODE IS STICKY (#142). It used to be decided by the flag on THIS run alone, so a re-install
# that left out --local was read as "revert to shared": a repo installed with `--central --local`
# and upgraded with `--central <repo>`, the documented way to keep a central install current, got a
# new untracked settings.json, lost its exclude block, and had every gate registered in BOTH
# settings files. The installer warned, after doing it. An upgrade is not a decision about who the
# install is for, so a re-install now keeps the mode the repo already has, and changing it takes a
# flag that says so: --local one way, --shared the other.
#
# PRIOR --local IS READ FROM WHAT --local WRITES: its marked block (in info/exclude, or in
# .gitignore from before #127), or game_loop's hooks in settings.local.json with none in
# settings.json. ".game_loop/" and not "game_loop": game_loop's hooks route through .game_loop/bin/,
# and a bare "game_loop" also matches any path under a checkout that happens to be named that.
if [ "$LOCAL_INSTALL" = "1" ] && [ "$SHARED_INSTALL" = "1" ]; then
  echo "--local and --shared ask for opposite installs; pass one." >&2
  exit 1
fi
PRIOR_LOCAL=0
if [ "$FRESH" != "1" ]; then
  for _f in "$GI_ROOT" "$GL_EXCLUDE"; do
    if [ -n "$_f" ] && [ -f "$_f" ] && grep -qxF "$GI_MARK" "$_f" 2>/dev/null; then
      PRIOR_LOCAL=1
    fi
  done
  if [ -f "$TARGET/.claude/settings.local.json" ] \
     && grep -qF ".game_loop/" "$TARGET/.claude/settings.local.json" 2>/dev/null \
     && ! { [ -f "$TARGET/.claude/settings.json" ] \
            && grep -qF ".game_loop/" "$TARGET/.claude/settings.json" 2>/dev/null; }; then
    PRIOR_LOCAL=1
  fi
fi
if [ "$SHARED_INSTALL" = "1" ]; then
  if [ "$PRIOR_LOCAL" = "1" ]; then
    echo "  mode    SHARED, switched from --local because --shared was passed"
  fi
elif [ "$LOCAL_INSTALL" != "1" ] && [ "$PRIOR_LOCAL" = "1" ]; then
  LOCAL_INSTALL=1
  echo "  mode    kept --local: this repo was installed for one machine, and a re-install keeps"
  echo "          its mode (#142). Pass --shared to make it the team's instead."
fi

# Merge the hooks into the settings file, idempotently. WHICH FILE IS THE WHOLE OF --local:
# settings.json is source-controlled and reaches everyone who clones; settings.local.json is
# machine-local and reaches nobody. Same merge either way — only the destination changes.
mkdir -p "$TARGET/.claude"
SETTINGS_BASENAME="settings.json"
[ "$LOCAL_INSTALL" = "1" ] && SETTINGS_BASENAME="settings.local.json"
python3 - "$SRC/templates/settings.hooks.json" "$TARGET/.claude/$SETTINGS_BASENAME" <<'PY'
import json, os, sys
block_f, settings_f = sys.argv[1], sys.argv[2]
with open(block_f) as f:
    block = json.load(f)["hooks"]
try:
    with open(settings_f) as f:
        settings = json.load(f)
except (OSError, ValueError):
    settings = {}
hooks = settings.setdefault("hooks", {})


def commands(entry):
    return [h.get("command", "") for h in entry.get("hooks", [])]


# Report pre-existing NON-game_loop hooks on the events we manage. They run ALONGSIDE ours, and a
# second blocking Stop hook can fight game_loop's over turn-ends, so a human should know they are
# there. (game_loop's own hooks route through .game_loop/bin/, so that substring is how we recognize
# ours.)
#
# REPORTED, NEVER PRESCRIBED (#144). This used to say "Delete the stale ones by hand" over EVERY
# foreign hook, and on a repo that also runs showrunner it listed showrunner's own guards (its
# worktree, dispatch and reach gates, its GitHub waker) under that heading. An agent following the
# advice literally would have switched off real gates. Nothing here can tell a leftover from a hook
# somebody depends on, so it does not pretend to: tools this installer KNOWS are named as
# coexisting, and everything else is "check whether it is yours", with the decision left to a human.
KNOWN_SIBLINGS = (
    ("showrunner", ("/.showrunner/", "/.showrunner_self/", "bin/showrunner")),
    ("llm_chat", ("/llm_chat/", "llm-chat-")),
)


def sibling(cmd):
    for name, marks in KNOWN_SIBLINGS:
        if any(m in cmd for m in marks):
            return name
    return None


known, unknown = {}, []
for event in ("Stop", "PreToolUse", "PostToolUse", "UserPromptSubmit"):
    for entry in hooks.get(event, []):
        for cmd in commands(entry):
            if cmd and ".game_loop/" not in cmd:
                who = sibling(cmd)
                if who:
                    known.setdefault(who, []).append(event)
                else:
                    unknown.append((event, cmd))
if known:
    print("  coexisting hooks from known tools, left as they are: "
          + "; ".join(f"{who} ({len(evs)}: {', '.join(sorted(set(evs)))})"
                      for who, evs in sorted(known.items())))
if unknown:
    print("  ⚠ other hooks on events game_loop also uses — they run ALONGSIDE game_loop's, and a")
    print("    second blocking Stop hook can fight it over turn-ends. Nothing was changed. Check that")
    print("    each one is yours and still wanted; this cannot tell a leftover from a gate you rely on:")
    for event, cmd in unknown:
        print(f"      {event}: {cmd}")

# RETIRE what game_loop no longer registers. The merge below only ever ADDS, so dropping an event
# from the template would leave every existing install carrying it forever. Only game_loop's OWN
# command is removed (it routes through .game_loop/bin/ and names the verb); anything else on the
# event is somebody else's and stays.
#   PostCompact (#141): game_loop's JSON hookSpecificOutput failed validation on that event after
#   every compaction. SessionStart runs again with source "compact" and carries the context, so the
#   registration bought only an error. (Plain stdout from PostCompact can reach the model, as
#   measured on 2.1.319; it would only have been a second copy of the same context.)
RETIRED = {"PostCompact": "game_loop sessionstart"}
for event, verb in RETIRED.items():
    arr = hooks.get(event)
    if not isinstance(arr, list):
        continue
    kept_entries, dropped = [], 0
    for entry in arr:
        hs = entry.get("hooks", []) if isinstance(entry, dict) else []
        mine = [h for h in hs if ".game_loop/" in h.get("command", "") and verb in h.get("command", "")]
        if not mine:
            kept_entries.append(entry)
            continue
        dropped += len(mine)
        rest = [h for h in hs if h not in mine]
        if rest:
            kept_entries.append({**entry, "hooks": rest})
    if dropped:
        if kept_entries:
            hooks[event] = kept_entries
        else:
            del hooks[event]
        print(f"  retired {event} hook ({verb}): no longer registered, see #141")

# ONE ENTRY PER NEW HOOK, NEVER A HOOK ADDED INSIDE AN EXISTING ENTRY. The de-dupe below skips an
# entry when ANY of its commands is already registered, so a command appended to the Stop entry that
# carries stopgate would reach fresh installs and never an upgraded one. remindhook's Stop
# registration is its own entry for exactly that reason.
for event, new_entries in block.items():
    arr = hooks.setdefault(event, [])
    existing_cmds = {c for e in arr for c in commands(e)}
    for entry in new_entries:
        # de-dupe on the actual command strings so re-installing never stacks duplicates
        if any(c in existing_cmds for c in commands(entry)):
            # ...but RAISE a timeout that is now too short, never lower one (#133). Skipping the
            # whole entry kept every existing install on the 10s Stop timeout that killed stopgate
            # mid-run, and only a fresh install would ever have got the fix.
            want = {h.get("command", ""): h.get("timeout") for h in entry.get("hooks", [])}
            for e in arr:
                for h in e.get("hooks", []):
                    w = want.get(h.get("command", ""))
                    if isinstance(w, (int, float)) and isinstance(h.get("timeout"), (int, float)) \
                            and h["timeout"] < w:
                        print(f"  raised  {event} hook timeout {h['timeout']}s -> {w}s: "
                              f"{h.get('command', '')[-40:]}")
                        h["timeout"] = w
            continue
        arr.append(entry)
        existing_cmds.update(commands(entry))

with open(settings_f, "w") as f:
    json.dump(settings, f, indent=2)
    f.write("\n")
print("  merged  .claude/" + os.path.basename(settings_f)
      + " (PreToolUse guard + limitgate + crongate + Stop gate + watchdog + reminders)")
# SAY WHICH FILE, AND WHAT THAT MEANS. This is the SHARED, source-controlled settings file, and
# .game_loop/ is tracked too, so committing this turns the gates on for everyone who clones the
# repo — which is the design, and was never told to the person choosing it. "merged
# .claude/settings.json" carries that news only to a reader who already knows Claude Code's
# convention that settings.json is shared and settings.local.json is machine-local. Somebody
# installing this as a personal tool should not learn it from a colleague's pull.
if os.path.basename(settings_f) == "settings.local.json":
    print("          ^ machine-local and gitignored, so NOTHING installed here reaches anybody who")
    print("            clones this repo — including your teammates. Re-run without --local to make")
    print("            it the team's guardrail instead.")
else:
    print("          ^ that file is SOURCE-CONTROLLED, and .game_loop/ is tracked too — so once you")
    print("            commit, everyone who clones this repo gets the payload and the gates. That is")
    print("            the design (a guardrail the team shares), not an accident.")
    print("            Want it for yourself only? Re-run with --local, which writes the hooks to")
    print("            .claude/settings.local.json and excludes .game_loop/ per-clone instead.")

# The statusline is the ONLY place Claude Code exposes subscription rate limits, so it is the tap
# that feeds the limitgate and the watchdog's limit-park. Set it only when the project has none —
# a statusline is the user's front yard, and clobbering theirs to install a tap earns a rip-out.
# Prefers a pinned checkout exactly as the hooks do, and — where it cannot find the tap at all —
# SAYS SO in the one place a statusline is guaranteed to be read. The old `else cat >/dev/null`
# exited 0, printed nothing and wrote nothing, so a mis-resolved path was indistinguishable from a
# healthy tap; the usage-limit gates it feeds all fail open, and would have done it in silence.
GL_STATUSLINE = ('p="${CLAUDE_PROJECT_DIR:-.}"; gl="$p/.game_loop_self/.game_loop/bin/game_loop"; '
                 '[ -x "$gl" ] || gl="$p/.game_loop/bin/game_loop"; '
                 'if [ -x "$gl" ]; then GAME_LOOP_HOME="$p/.game_loop" exec "$gl" statusline; '
                 'else cat >/dev/null; '
                 'echo "🎮 game_loop: statusline tap not found — usage-limit gates are inert"; fi')
sl = settings.get("statusLine")
if not sl:
    settings["statusLine"] = {"type": "command", "command": GL_STATUSLINE, "refreshInterval": 60}
    with open(settings_f, "w") as f:
        json.dump(settings, f, indent=2)
        f.write("\n")
    print("  set     statusLine (usage-limit tap → .game_loop/limits.json + one-row display)")
elif ".game_loop/bin/game_loop" not in json.dumps(sl):
    print("  ⚠ statusLine already configured and left alone — the usage-limit features need its")
    print("    data tap. Chain it from your own script (append this line, passing stdin through):")
    print('      tee >("${CLAUDE_PROJECT_DIR:-.}"/.game_loop/bin/game_loop statusline >/dev/null) | <your script>')
    print("    or replace your statusLine command with: " + GL_STATUSLINE)
PY

# CAN THE INSTALLED COPY RUN EVERY HOOK NOW REGISTERED? (#153) Asked of the copy just installed, by
# running it: the merge above only ever ADDS, so a registration already here from a newer game_loop
# (another install, the other settings file, a hand edit) survives it naming a verb this bin/ lacks.
# Before USAGE_EXIT such a hook exited 2 and blocked every prompt in the tree. A payload older than
# the `hooks` verb cannot answer, and that is said rather than read as "all fine".
# `|| _hk_rc=$?`, not `; _hk_rc=$?`: under set -e a failing assignment ends the install right here.
_hk_rc=0
_hk_out="$(cd "$TARGET" && "$TARGET/.game_loop/bin/game_loop" hooks 2>&1)" || _hk_rc=$?
case "$_hk_rc" in
  0) ;;
  1) echo; printf '%s\n' "$_hk_out" | sed 's/^/  /' ;;
  *) echo "  note    could not check the registered hooks against this payload (game_loop hooks exited $_hk_rc;"
     echo "          payloads before #153 do not have the check)" ;;
esac


if [ "$LOCAL_INSTALL" = "1" ]; then
  # ASK GIT, NOT ONE FILE. This used to `grep -qxF` the target's .gitignore, so a repo that ignores
  # .game_loop/ through .git/info/exclude or core.excludesFile read as un-ignored and the line was
  # appended again on EVERY re-install — undoing a decision that repo had deliberately made.
  # `git check-ignore` consults all three sources, which is the resolution git itself uses.
  # THREE OUTCOMES, NOT TWO: 0 ignored, 1 not ignored, 128 could not answer.
  #
  # `|| GI_RC=$?` and not a bare call: this runs under `set -e`, and exit 1 is the EXPECTED answer.
  GI_RC=0
  ( cd "$TARGET" 2>/dev/null && git check-ignore -q .game_loop/ 2>/dev/null ) || GI_RC=$?

  # MIGRATION off the tracked file. An earlier --local wrote its marked block into .gitignore; leave
  # it there and this repo keeps carrying the private decision in source control forever.
  if [ -f "$GI_ROOT" ] && grep -qxF "$GI_MARK" "$GI_ROOT" 2>/dev/null; then
    python3 - "$GI_ROOT" "$GI_MARK" <<'PYGI'
import sys
p, mark = sys.argv[1], sys.argv[2]
with open(p) as f:
    lines = f.read().split("\n")
out, i = [], 0
while i < len(lines):
    if lines[i] == mark:
        i += 1
        if i < len(lines) and lines[i].strip() == ".game_loop/":
            i += 1
        while out and out[-1].strip() == "":
            out.pop()
        continue
    out.append(lines[i])
    i += 1
with open(p, "w") as f:
    f.write("\n".join(out).rstrip("\n") + "\n")
PYGI
    echo "  moved   .gitignore's --local block out of source control (#127) — it is going to"
    echo "          .git/info/exclude, which is per-clone and tells your teammates nothing."
    GI_RC=1
  fi

  if [ "$GL_IS_WORKTREE" = "1" ]; then
    # showrunner's refusal, and it is right: info/exclude lives in the COMMON dir, so writing it
    # from a linked worktree changes the MAIN checkout's ignores for every tree sharing it. That is
    # a decision about somebody else's working copy, made from inside this one.
    echo "  ⚠ this target is a LINKED WORKTREE, and .git/info/exclude is shared with the main"
    echo "    checkout — writing it here would change what every other tree ignores. Wrote nothing."
    echo "    Install into the main checkout, or add .game_loop/ to your own ignores by hand."
  elif [ -z "$GL_EXCLUDE" ]; then
    echo "  ⚠ could not ask git where this repo keeps its exclude file (no git, or not a"
    echo "    repository). Wrote nothing — a --local install leaves the payload committable until"
    echo "    you ignore .game_loop/ yourself."
  elif [ "$GI_RC" = "0" ]; then
    echo "  ok      .game_loop/ is already ignored here (.gitignore, info/exclude or core.excludesFile)"
  else
    mkdir -p "$(dirname "$GL_EXCLUDE")"
    { [ -s "$GL_EXCLUDE" ] && [ -n "$(tail -c 1 "$GL_EXCLUDE")" ] && echo ""; } >> "$GL_EXCLUDE" 2>/dev/null || true
    # settings.local.json TOO, and not because Claude Code might forget. MEASURED: on this machine
    # it is ignored by the USER'S GLOBAL core.excludesFile — not by Claude Code, not by the repo,
    # not by anything shipped here. On a machine without that line it is untracked and visible, and
    # the next `git add -A` commits one developer's private hooks under their own name.
    printf '%s\n' "" "$GI_MARK" ".game_loop/" ".claude/settings.local.json" >> "$GL_EXCLUDE"
    echo "  wrote   .git/info/exclude (+ .game_loop/, .claude/settings.local.json) — per-clone, so"
    echo "          this decision reaches nobody and leaves your tree clean"
  fi

  # THE OTHER DIRECTION OF THE SAME DOOR. Install SHARED then re-install --local and the merge
  # writes settings.local.json while the tracked settings.json keeps its copy — the two files MERGE
  # rather than override, so every gate is registered twice, Stop gate included. Reported by
  # showrunner with a two-line reproduction; reproduced here before believing it.
  # NOT REPAIRED: settings.json is source-controlled and those entries may be a team's.
  #
  # HOOK COMMANDS ONLY, read as JSON. This was `grep -qF ".game_loop/"` over the whole file, which
  # also matched a tracked statusLine running `.game_loop/bin/game_loop statusline`. showrunner hit
  # it at #224: the warning said every gate fired twice and told them to delete entries from a
  # tracked file that held no hooks at all, so following it would have removed a working statusLine
  # to fix duplicates that did not exist. A statusLine is not a gate and cannot double one.
  # An unparseable file is SAID, not read as "no hooks": could-not-look is not looked-and-clean.
  _gl_dbl=""
  if [ -f "$TARGET/.claude/settings.json" ]; then
    _gl_dbl="$(python3 - "$TARGET/.claude/settings.json" <<'PYDBL' 2>/dev/null || echo unreadable
import json, sys
try:
    with open(sys.argv[1]) as f:
        d = json.load(f)
except (OSError, ValueError):
    print("unreadable")
    sys.exit(0)
n = 0
events = d.get("hooks") if isinstance(d, dict) else None
for groups in (events.values() if isinstance(events, dict) else []):
    for g in (groups if isinstance(groups, list) else []):
        for h in ((g.get("hooks") or []) if isinstance(g, dict) else []):
            if isinstance(h, dict) and ".game_loop/" in str(h.get("command") or ""):
                n += 1
print(n)
PYDBL
)"
  fi
  if [ "$_gl_dbl" = "unreadable" ]; then
    echo "  ⚠ .claude/settings.json could not be parsed as JSON, so whether it ALSO registers"
    echo "    game_loop's hooks is UNKNOWN. If it does, the two files merge and every gate fires"
    echo "    twice. Read it yourself before trusting this install."
  elif [ -n "$_gl_dbl" ] && [ "$_gl_dbl" != "0" ]; then
    echo "  ⚠ .claude/settings.json ALSO has $_gl_dbl game_loop hook(s), from an earlier shared install. The"
    echo "    two settings files MERGE rather than override, so every gate is now registered TWICE"
    echo "    and fires twice — the Stop gate included. Left alone because that file is source-"
    echo "    controlled and those entries may be your team's: remove them there if this repo is"
    echo "    meant to be yours alone. \`game_loop self\` will keep saying so until one side is gone."
  fi
else
  # THE REVERT, reached by --shared since #142 (a bare re-install keeps --local, above). Before
  # this branch existed, a shared re-install left every --local artifact in place, so you got a
  # SHARED install whose payload was still ignored: it reported success and shipped nothing.
  # ONLY OUR OWN MARKED BLOCK IS REMOVED, from either file — an untagged `.game_loop/` somebody
  # added themselves is THEIR line. An installer that edits files it does not own gets exactly one
  # liberty: undoing its own writes.
  for _f in "$GI_ROOT" "$GL_EXCLUDE"; do
    [ -n "$_f" ] && [ -f "$_f" ] && grep -qxF "$GI_MARK" "$_f" 2>/dev/null || continue
    python3 - "$_f" "$GI_MARK" <<'PYGI2'
import sys
p, mark = sys.argv[1], sys.argv[2]
with open(p) as f:
    lines = f.read().split("\n")
out, i = [], 0
while i < len(lines):
    if lines[i] == mark:
        i += 1
        while i < len(lines) and lines[i].strip() in (".game_loop/", ".claude/settings.local.json"):
            i += 1
        while out and out[-1].strip() == "":
            out.pop()
        continue
    out.append(lines[i])
    i += 1
with open(p, "w") as f:
    f.write("\n".join(out).rstrip("\n") + "\n")
PYGI2
    echo "  removed $(basename "$_f")'s --local block — this is a SHARED install and the payload"
    echo "          must be committable, or your teammates clone a repo with no harness in it."
  done
  if [ -f "$GI_ROOT" ] && grep -qxF ".game_loop/" "$GI_ROOT" 2>/dev/null; then
    echo "  ⚠ .gitignore ignores .game_loop/ but not through a block this installer wrote, so it is"
    echo "    left alone. A SHARED install needs the payload committed — remove that line yourself,"
    echo "    or your teammates get the hooks and nothing for them to run."
  fi
  if [ -f "$TARGET/.claude/settings.local.json" ] \
     && grep -qF ".game_loop/" "$TARGET/.claude/settings.local.json" 2>/dev/null; then
    echo "  ⚠ .claude/settings.local.json still has game_loop hooks from a --local install. The two"
    echo "    settings files MERGE rather than override, so every gate now runs TWICE. Delete the"
    echo "    game_loop entries there; \`game_loop self\` will keep saying so until you do."
  fi
fi


# Ignore the runtime files.
GI="$TARGET/.game_loop/.gitignore"
if [ ! -e "$GI" ]; then
  cat > "$GI" <<'EOF'
state.json
sessions/
edited.txt
write-guard-probe
log.jsonl
verified.json
probe/
*.pid
.state.*.tmp
notify.json
limits.json
.limits.*.tmp
.limits.lock
HANDOFF.md
.update_cache.json
triggers.json
triggers.d/
config.local.json
reminders.local.json
EOF
  echo "  wrote   .game_loop/.gitignore"
else
  if ! grep -q '^sessions/$' "$GI"; then
    echo "sessions/" >> "$GI"
    echo "  updated .game_loop/.gitignore (+ sessions/ — per-session state)"
  fi
  # notify.json holds a Slack credential — it must be ignored BEFORE anyone writes it.
  if ! grep -q '^notify.json$' "$GI"; then
    printf 'notify.json\nlimits.json\n.limits.*.tmp\n.limits.lock\nHANDOFF.md\n' >> "$GI"
    echo "  updated .game_loop/.gitignore (+ notify.json, limits.json, HANDOFF.md)"
  fi
  if ! grep -q '^.update_cache.json$' "$GI"; then
    echo ".update_cache.json" >> "$GI"
    echo "  updated .game_loop/.gitignore (+ .update_cache.json — update-check cache)"
  fi
  # triggers.json is SITE wiring — local paths, room names, sometimes a credential in a command.
  # Ignored before anyone writes one, for the same reason notify.json is.
  if ! grep -q '^triggers.json$' "$GI"; then
    printf 'triggers.json\ntriggers.d/\nconfig.local.json\n' >> "$GI"
    echo "  updated .game_loop/.gitignore (+ triggers.json — this project's own triggers)"
  fi
  # the no-session fallback's edited-path record (the per-session one is under sessions/)
  if ! grep -q '^edited.txt$' "$GI"; then
    echo "edited.txt" >> "$GI"
    echo "  updated .game_loop/.gitignore (+ edited.txt — what this session actually wrote)"
  fi
  # the write guard's invocation mark, same fallback shape: runtime state, never committed.
  # AN IGNORE LIST ONLY PROTECTS THE INSTALLS THAT RECEIVE IT. config.local.json shipped in the
  # fresh-install block with no migration, so every tree installed before that line existed still
  # TRACKS the file this project names as the place for machine-local values — in a public repo,
  # for anyone who cloned it. Reported by a consumer running git check-ignore against their own
  # installed tree, which is a check I never ran against anyone's.
  if ! grep -q '^config.local.json$' "$GI"; then
    echo "config.local.json" >> "$GI"
    echo "  updated .game_loop/.gitignore (+ config.local.json — MACHINE-LOCAL settings, which"
    echo "          were tracked until now on installs older than that entry)"
  fi
  if ! grep -q '^write-guard-probe$' "$GI"; then
    echo "write-guard-probe" >> "$GI"
    echo "  updated .game_loop/.gitignore (+ write-guard-probe — the write guard's run mark)"
  fi
  # reminders.local.json holds THIS machine's reminders (a host's, like SRCode's, which nobody
  # cloning the project runs). Ignored before anyone writes one, or the first adopt commits it.
  if ! grep -q '^reminders.local.json$' "$GI"; then
    echo "reminders.local.json" >> "$GI"
    echo "  updated .game_loop/.gitignore (+ reminders.local.json — this machine's reminders)"
  fi
fi

# Per-session migration honesty: an active mandate in the OLD repo-global state.json gates nobody
# once state is per-session. Its owning session would just go quiet — say so out loud instead.
if python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as f:
        m = (json.load(f).get("mandate") or {})
    sys.exit(0 if m.get("active") else 1)
except Exception:
    sys.exit(1)' "$TARGET/.game_loop/state.json" 2>/dev/null; then
  echo
  echo "  ⚠ MIGRATION: .game_loop/state.json holds an ACTIVE mandate from before per-session state."
  echo "    State is now per Claude Code session (.game_loop/sessions/<id>/), so that mandate no"
  echo "    longer gates any session. In the session that owns that work, re-bind it:"
  echo "      ./.game_loop/bin/game_loop mandate --set \"<the mandate>\""
  echo "    then retire the old one:"
  echo "      GAME_LOOP_SESSION= ./.game_loop/bin/game_loop mandate --clear --notes \"migrated to per-session state\""
fi

# ASKED LAST, deliberately. The project install is finished and reported by this point, so the
# questions this installer asks land after the thing the user actually came for — not in front of
# them, where an unanswered prompt would hold up the install they asked for.
ask_skills
install_skills
ask_context_cap
apply_context_cap

echo
if [ "$FRESH" = 1 ] && [ -n "$ADOPT_FROM" ]; then
  echo "Done — this tree now carries the SAME harness as:"
  echo "  $ADOPT_FROM"
  echo "Its rules were copied, not re-seeded, so both trees enforce one project. Next:"
  echo "  1. START A NEW CLAUDE CODE SESSION — hooks are read at session start, so the ones this"
  echo "     installer just wrote are NOT active in the session you ran it from."
  echo "  2. In that new session, run:  ./.game_loop/bin/game_loop status"
  echo "     Its WORKTREE block re-checks this tree's rules against the project's every session."
  echo "  3. Provisioning trees from a script? \`game_loop worktree --porcelain\` is that check as"
  echo "     JSON (exit 0 only when it MATCHED), and \`game_loop owned --porcelain\` is the file set."
elif [ "$FRESH" = 1 ]; then
  echo "Done — fresh install. Next:"
  echo "  1. Edit  $TARGET/.game_loop/INVARIANTS.md   — your project's north star"
  echo "  2. Edit  $TARGET/.game_loop/config.json     — read_roots / allow_write_roots / deploy_verbs"
  echo "     Paths under your home go in as ~/... — the guard expands the tilde, and this file is"
  echo "     COMMITTED, so an absolute /home/you/... hands every clone a write root only you have."
  echo "  3. START A NEW CLAUDE CODE SESSION. Hooks are read at session start, so the hooks this"
  echo "     installer just wrote are NOT active in the session you ran it from — every gate is"
  echo "     registered on disk and silently never invoked. \`game_loop status\` will warn you."
  echo "  4. In that new session, run:  ./.game_loop/bin/game_loop status"
  echo "  5. To run unattended: ./.game_loop/bin/game_loop mandate --set \"<what to work on>\""
  echo "  6. OPTIONAL — Slack paging (arm questions, stuck runs, limit parks, phone replies):"
  echo "     create $TARGET/.game_loop/notify.json (gitignored; schema in .game_loop/bin/notify.py),"
  echo "     then verify with:  ./.game_loop/bin/game_loop notify --test"
  echo
  echo "  TIP: game_loop is the project-local binary ./.game_loop/bin/game_loop — NOT a global command."
  echo "       For bare 'game_loop ...' from anywhere in the repo, add the shell function in the README."
else
  echo "Done — updated in place. Scripts refreshed; your config, invariants and notes were kept."
  echo "  Nothing else to do. Sanity-check with:  ./.game_loop/bin/game_loop status"
fi
