#!/usr/bin/env bash
# End-to-end replay of the incident this change exists to survive.
#
# Builds a synthetic fleet whose durable state looks like 2026-08-23 - two ships
# in flight, both stranded inside the same minute, one by a provider usage limit
# and one by a genuine code failure - then drives the SHIPPED commands an
# operator would actually run, in order. Nothing here reads the implementation
# source; every line in the transcript is a command's own stdout.
set -u
ROOT=$1                      # the worktree under test
OUT=$2                       # transcript destination
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/fm-wall-replay.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
WALL="$ROOT/bin/fm-usage-wall.sh"
BASE_PATH=/usr/bin:/bin:/usr/sbin:/sbin

export GIT_AUTHOR_NAME=fmreplay GIT_AUTHOR_EMAIL=fmreplay@example.invalid
export GIT_COMMITTER_NAME=$GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL=$GIT_AUTHOR_EMAIL

exec > >(tee "$OUT") 2>&1

say() { printf '\n\n========== %s ==========\n\n' "$*"; }
# Paths are elided to $WALL / $HOME_DIR / $SCRATCH so the transcript stays
# readable; the commands are otherwise verbatim.
run() {
  printf '$ %s\n\n' "$(printf '%s' "$*" \
    | sed -e "s#$WALL#\$WALL#g" -e "s#$ROOT#\$ROOT#g" -e "s#$SCRATCH#\$SCRATCH#g")"
  eval "$@"
  printf '\n[exit %s]\n' "$?"
}

# --- the fleet as it stood when the wall landed ------------------------------
HOME_DIR="$SCRATCH/home"
mkdir -p "$HOME_DIR/state" "$HOME_DIR/data" "$HOME_DIR/config"
printf 'manual\n' > "$HOME_DIR/config/backlog-backend"

new_ship() {  # <id> <branch>
  local id=$1 branch=$2
  local repo="$SCRATCH/$id-repo" wt="$SCRATCH/$id-wt"
  mkdir -p "$repo"; git -C "$repo" init -q
  printf '# %s\n' "$id" > "$repo/README.md"
  git -C "$repo" add README.md; git -C "$repo" commit -qm initial
  git clone --quiet --bare "$repo" "$repo.origin.git"
  git -C "$repo" remote add origin "file://$(cd "$repo.origin.git" && pwd)"
  git -C "$repo" worktree add --quiet -b "$branch" "$wt"
  printf 'half-finished fix\n' > "$wt/in-flight.txt"
  mkdir -p "$SCRATCH/$id-bin"
  cat > "$HOME_DIR/state/$id.meta" <<EOF
window=fmreplay:fm-$id
endpoint_task_id=$id
worktree=$wt
project=$repo
harness=claude
kind=ship
mode=no-mistakes
yolo=off
backend=tmux
model=claude-opus-5
effort=high
EOF
}

# stub_tmux <bin-dir> <window> <capture-file>
stub_tmux() {
  cat > "$1/tmux" <<SH
#!/usr/bin/env bash
case "\${1:-}" in
  list-windows) printf '%s\n' "$2"; exit 0 ;;
  display-message) printf '%%1\n'; exit 0 ;;
  capture-pane) exec cat "$3" ;;
esac
exit 0
SH
  chmod +x "$1/tmux"
}

# stub_nm <bin-dir> <branch> <run-id> <status> <steps> <log-file>
stub_nm() {
  local bin=$1
  cat > "$bin/nm-overview" <<EOF
repo: $SCRATCH
current_branch: $2
daemon: running
active_run:
  id: "$3"
  branch: $2
  status: $4
  head: deadbeef
  steps[9]{step,status,findings,duration_ms}:
$5
branch_sync:
  state: pipeline_owned
  next_action:
    code: recover_custody
EOF
  cat > "$bin/no-mistakes" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = axi ] && [ "\${2:-}" = logs ]; then cat "$6"; exit 0; fi
if [ "\${1:-}" = axi ]; then cat "$bin/nm-overview"; exit 0; fi
exit 0
SH
  chmod +x "$bin/no-mistakes"
}

new_ship walled  fm/walled-ship
new_ship crashed fm/crashed-ship

# The vendor phrasing, verbatim as observed on 2026-08-23, with the harness's
# own non-zero exit on its own separate line - the corroboration a wall verdict
# requires.
LIMIT="You've hit your weekly limit - resets Aug 26 at 10am (Europe/Rome)"
printf 'applying review fix 3 of 4\n%s\nclaude exited: exit status 1\n' "$LIMIT" \
  > "$SCRATCH/walled-capture.txt"
printf 'reviewing the diff\n%s\nclaude exited: exit status 1\n' "$LIMIT" \
  > "$SCRATCH/walled-review.log"
stub_tmux "$SCRATCH/walled-bin" fmreplay:fm-walled "$SCRATCH/walled-capture.txt"
stub_nm "$SCRATCH/walled-bin" fm/walled-ship RUN-2026-08-23-A failed \
  '    intent,completed,0,0
    review,failed,0,120' "$SCRATCH/walled-review.log"

# The ship on the same account, in the same minute, that actually failed.
printf 'running tests\nFAIL tests/parser_test.go:88 nil map write\nexit status 1\n' \
  > "$SCRATCH/crashed-capture.txt"
printf 'go test ./...\n--- FAIL: TestParse (0.01s)\n    nil map write\nFAIL\nexit status 1\n' \
  > "$SCRATCH/crashed-review.log"
stub_tmux "$SCRATCH/crashed-bin" fmreplay:fm-crashed "$SCRATCH/crashed-capture.txt"
stub_nm "$SCRATCH/crashed-bin" fm/crashed-ship RUN-2026-08-23-B failed \
  '    test,failed,0,90' "$SCRATCH/crashed-review.log"

WALLED_ENV="env FM_HOME=$HOME_DIR PATH=$SCRATCH/walled-bin:$BASE_PATH"
CRASHED_ENV="env FM_HOME=$HOME_DIR PATH=$SCRATCH/crashed-bin:$BASE_PATH"

# =============================================================================
say "OUTCOME 1a - headroom BEFORE dispatching, read LIVE against this host's real quota-axi"
run "quota-axi --version"
run "$WALL headroom"

say "OUTCOME 1b - the same live reading as structured output for a consumer"
run "$WALL headroom --json | jq ."

say "OUTCOME 1c - an UNMEASURABLE gauge reads UNKNOWN, never silently fine"
mkdir -p "$SCRATCH/absent"
printf 'no quota-axi on PATH at all:\n\n'
run "env PATH=$SCRATCH/absent:$BASE_PATH $WALL headroom"
mkdir -p "$SCRATCH/broken"
cat > "$SCRATCH/broken/quota-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then printf '0.1.40\n'; exit 0; fi
printf 'quota-axi: provider backend unreachable\n' >&2; exit 3
SH
chmod +x "$SCRATCH/broken/quota-axi"
printf '\na gauge that is present but errors:\n\n'
run "env PATH=$SCRATCH/broken:$BASE_PATH $WALL headroom"
mkdir -p "$SCRATCH/hang"
cat > "$SCRATCH/hang/quota-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then printf '0.1.40\n'; exit 0; fi
sleep 300
SH
chmod +x "$SCRATCH/hang/quota-axi"
printf '\na gauge that hangs - bounded, and still a reading:\n\n'
run "env PATH=$SCRATCH/hang:$BASE_PATH FM_USAGE_WALL_QUOTA_TIMEOUT=3 $WALL headroom"

say "OUTCOME 1d - a build below the floor is REFUSED loudly, naming version and floor"
mkdir -p "$SCRATCH/old"
cat > "$SCRATCH/old/quota-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then printf '0.1.20\n'; exit 0; fi
cat <<'EOF'
bin: /fake/quota-axi
effective[1]{provider,percentRemaining}:
  claude,92
EOF
SH
chmod +x "$SCRATCH/old/quota-axi"
printf 'The stub below is a pre-floor build reporting 92%% remaining. The refusal\n'
printf 'is what matters: the old layout is never read, so 92 never reaches a reader.\n\n'
run "env PATH=$SCRATCH/old:$BASE_PATH $WALL headroom"

say "OUTCOME 1e - a gauge at the wall, and a gauge that is tight, are not 'ok'"
mkdir -p "$SCRATCH/atwall"
cat > "$SCRATCH/atwall/quota-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then printf '0.1.40\n'; exit 0; fi
cat <<'EOF'
bin: /fake/quota-axi
quota[3]{provider,scope,effectivePercentRemaining,runway,confidence,limitedBy,resetsAt}:
  claude,all_models,0,exhausted,established,weekly,"2026-08-26T10:00:00Z"
  claude,opus,4,exhausted,established,weekly,"2026-08-26T10:00:00Z"
  codex,all_models,12,projected_exhaustion,established,five_hour,"2026-08-30T18:00:00Z"
exhaustion[2]{provider,scope,usableRunwaySeconds,limitingWindowId}:
  claude,all_models,0,weekly
  codex,all_models,900,five_hour
attention[1]{provider,kind,detail,remedy}:
  cursor,auth_required,"Cursor sign-in required","approve local credential access once"
EOF
SH
chmod +x "$SCRATCH/atwall/quota-axi"
printf 'Note the ledger: 6 rows emitted by the gauge, 5 read into the reading and\n'
printf '1 declined with its reason - the model-scoped claude row the account-scope\n'
printf 'filter drops. Nothing the gauge printed goes unaccounted for.\n\n'
run "env PATH=$SCRATCH/atwall:$BASE_PATH $WALL headroom"

say "OUTCOME 1f - the gauge is rendered WHERE DISPATCH HAPPENS (fleet view, the heartbeat surface)"
run "env FM_HOME=$HOME_DIR PATH=$SCRATCH/atwall:$SCRATCH/walled-bin:$BASE_PATH:/opt/homebrew/bin $ROOT/bin/fm-fleet-view.sh | sed -n '/## Headroom/,\$p'"

say "OUTCOME 4 - it FIRES on the observable condition, without being remembered"
printf 'The session-start digest reads the gauge on EVERY session open. Nobody has\n'
printf 'to remember to run anything.\n\n'
run "env FM_HOME=$HOME_DIR FM_ROOT_OVERRIDE=$ROOT PATH=$SCRATCH/atwall:$SCRATCH/walled-bin:$BASE_PATH:/opt/homebrew/bin $ROOT/bin/fm-session-start.sh 2>&1 | sed -n '/Headroom before dispatch/,/^Work under way/p'"
printf '\nAnd when the wall has already landed and taken the endpoints with it, the\n'
printf 'same digest emits a USAGE_WALL first read for every endpoint that is not\n'
printf 'alive, and routes to the procedure - unprompted:\n\n'
mkdir -p "$SCRATCH/gone-bin"
cp "$SCRATCH/atwall/quota-axi" "$SCRATCH/gone-bin/quota-axi"
printf '#!/usr/bin/env bash\nexit 1\n' > "$SCRATCH/gone-bin/tmux"
chmod +x "$SCRATCH/gone-bin/tmux"
run "env FM_HOME=$HOME_DIR FM_ROOT_OVERRIDE=$ROOT PATH=$SCRATCH/gone-bin:$BASE_PATH:/opt/homebrew/bin $ROOT/bin/fm-session-start.sh 2>&1 | grep -E 'endpoint: dead|USAGE_WALL|usage-limit-recovery before treating'"

say "OUTCOME 3a - diagnose tells a WALL apart from a CRASH, from the evidence"
printf 'The ship that hit the wall - the endpoint terminal still holds the line:\n\n'
run "$WALLED_ENV $WALL diagnose walled"
printf '\nThe ship that actually failed, on the same account, in the same minute:\n\n'
run "$CRASHED_ENV $WALL diagnose crashed"

say "OUTCOME 3b - diagnose reads the wall out of the STEP LOG, where the 2026-08-23 evidence actually was"
printf 'The terminal is gone (the harness died and the pane was reclaimed), which is\n'
printf 'the real 2026-08-23 shape. The verdict comes from the pipeline step log.\n\n'
printf 'idle shell - nothing left on screen\n' > "$SCRATCH/walled-capture.txt"
run "$WALLED_ENV $WALL diagnose walled"

say "OUTCOME 3b2 - a wall verdict requires CORROBORATION, so prose about a limit is not a wall"
printf 'Same limit phrasing, but the only other line narrating an exit carries a\n'
printf 'limit phrasing too - which is what this repo OWN documentation of this\n'
printf 'detector looks like. It must not read as a wall.\n\n'
printf "Reading the recovery skill:\n  - a wall prints \"you've hit your weekly limit\" and the harness exits non-zero\n" \
  > "$SCRATCH/walled-review.log"
run "$WALLED_ENV $WALL diagnose walled"
printf '\nTransient transport throttling is not a wall either:\n\n'
printf 'HTTP 429 Too Many Requests\nrate limited, backing off\ntests failed: 3 assertions\nexit status 1\n' \
  > "$SCRATCH/walled-review.log"
run "$WALLED_ENV $WALL diagnose walled"

say "OUTCOME 2 - the resume record is GENERATED from live durable state, not hand-written"
printf 'reviewing the diff\n%s\nclaude exited: exit status 1\n' "$LIMIT" > "$SCRATCH/walled-review.log"
run "$WALLED_ENV $WALL resume"
printf '\nThe record, read back by a process that never saw the wall:\n\n'
run "cat $HOME_DIR/state/resume-record.md"

say "OUTCOME 2b - regenerating picks up state as it is NOW (a hand-written plan cannot)"
printf 'The recovery moves the branch and leaves the worktree dirty. A hand-written\n'
printf 'plan would now be wrong; the generated one is not.\n\n'
run "git -C $SCRATCH/walled-wt checkout -q -b fm/walled-ship-recovered && printf 'recovery edit\n' >> $SCRATCH/walled-wt/in-flight.txt"
run "$WALLED_ENV $WALL resume >/dev/null && grep -nE 'branch:|uncommitted' $HOME_DIR/state/resume-record.md"

say "OUTCOME 3c - the PROCEDURE lives in the shared tracked surface, behind a trigger line"
run "sed -n '1,14p' $ROOT/.agents/skills/usage-limit-recovery/SKILL.md"
run "grep -n 'usage-limit-recovery' $ROOT/AGENTS.md"
printf '\nand the parts the intent names by hand - diagnose-from-the-step-log,\nsettle-custody-first, the #3113 relaunch refusal and its workaround, and why\nthat workaround is safe only when a live agent is positively excluded:\n\n'
run "sed -n '40,68p' $ROOT/.agents/skills/usage-limit-recovery/SKILL.md"
run "sed -n '69,94p' $ROOT/.agents/skills/usage-limit-recovery/SKILL.md"

say "NON-GOALS - no budgeting, no scheduler, no policy engine: this command decides NOTHING"
run "env PATH=$SCRATCH/atwall:$BASE_PATH $WALL headroom >/dev/null; echo \"a reading AT the wall exits \$? - it reports, it does not refuse or gate a dispatch\""
run "$WALL --nope; echo \"usage error exits \$?\""
