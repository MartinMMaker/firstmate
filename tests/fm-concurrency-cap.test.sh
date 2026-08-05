#!/usr/bin/env bash
# Behavior tests for bin/fm-spawn.sh's concurrency-cap gate
# (docs/configuration.md "Concurrent work-stream cap").
#
# Every case is driven through the executable fm-spawn.sh interface, never
# through source inspection. A spawn that passes the cap gate still fails
# moments later at the ordinary missing-brief check, reached before any
# tmux/treehouse side effect, so these tests create no real windows or
# worktrees - the same technique tests/fm-spawn-batch.test.sh uses.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SPAWN="$ROOT/bin/fm-spawn.sh"
TMP_ROOT=$(fm_test_tmproot fm-concurrency-cap)
export FM_BACKEND=tmux

CAP_REACHED='concurrency cap reached'
CAP_NOTICE='concurrency cap overridden by --over-cap'

# Fresh home per test with a real project dir, so a spawn that clears the cap
# gate always fails deterministically at "no brief" rather than at "cd:
# <project>: No such file or directory".
new_home() {
  local name=$1 home
  home="$TMP_ROOT/$name"
  mkdir -p "$home/config" "$home/data" "$home/state" "$home/projects/alpha"
  printf '%s\n' "$home"
}

# run_raw_spawn <home> <arg>...: the spawn call exactly as typed, with no
# delivery contract appended. Scout and secondmate spawns refuse --mode/--yolo,
# so they cannot go through run_spawn below.
run_raw_spawn() {
  local home=$1
  shift
  FM_ROOT_OVERRIDE='' \
    FM_HOME="$home" \
    FM_STATE_OVERRIDE='' \
    FM_DATA_OVERRIDE='' \
    FM_PROJECTS_OVERRIDE='' \
    FM_CONFIG_OVERRIDE='' \
    FM_SPAWN_NO_GUARD=1 \
    "$SPAWN" "$@" 2>&1
}

run_spawn() {
  local home=$1
  shift
  run_raw_spawn "$home" "$@" "projects/alpha" --mode no-mistakes --yolo off
}

# fm-spawn.sh's positional order is <id> <project>, so build the call with id
# first and project appended by run_spawn.
run_ship_spawn() {
  local home=$1 id=$2
  shift 2
  run_spawn "$home" "$id" "$@"
}

# fill_metas <home> <count>: (re)creates exactly <count> filler meta files.
# Safe to call more than once on the same home with a larger count to add
# more in-flight tasks without disturbing the files already written.
fill_metas() {
  local home=$1 count=$2 i
  i=1
  while [ "$i" -le "$count" ]; do
    [ -e "$home/state/filler-$i.meta" ] || fm_write_meta "$home/state/filler-$i.meta" "kind=ship"
    i=$((i + 1))
  done
}

test_below_cap_is_unaffected() {
  local home out
  home=$(new_home below-cap)
  fill_metas "$home" 5
  out=$(run_ship_spawn "$home" newid-below-a1)
  assert_not_contains "$out" "$CAP_REACHED" "5 running work streams under the default cap of 6 should not be refused"
  assert_contains "$out" "no brief at" "spawn under the cap did not proceed to the ordinary next check"
  pass "spawning below the default cap of 6 is unaffected"
}

test_default_cap_refuses_at_six_and_names_count_and_cap() {
  local home out
  home=$(new_home default-cap)
  fill_metas "$home" 6
  out=$(run_ship_spawn "$home" newid-default-b2)
  assert_contains "$out" "$CAP_REACHED" "a new work stream at the default cap of 6 was not refused"
  assert_contains "$out" "6 work stream(s) already running" "refusal did not name the current count"
  assert_contains "$out" "cap is 6" "refusal did not name the cap"
  assert_not_contains "$out" "no brief at" "a refused spawn must not reach the ordinary next check"
  pass "the default cap of 6 refuses a new work stream and names the count and the cap"
}

test_configured_cap_is_honored() {
  local home out
  home=$(new_home configured-cap)
  printf '3\n' > "$home/config/concurrency-cap"
  fill_metas "$home" 2
  out=$(run_ship_spawn "$home" newid-config-c3)
  assert_not_contains "$out" "$CAP_REACHED" "2 running work streams under a configured cap of 3 should not be refused"
  assert_contains "$out" "no brief at" "spawn under a configured cap did not proceed to the ordinary next check"

  fill_metas "$home" 3
  out=$(run_ship_spawn "$home" newid-config-c4)
  assert_contains "$out" "$CAP_REACHED" "3 running work streams at a configured cap of 3 was not refused"
  assert_contains "$out" "cap is 3" "refusal did not name the configured cap"
  pass "config/concurrency-cap overrides the default and is enforced"
}

test_invalid_cap_config_is_an_actionable_error() {
  local home out
  home=$(new_home invalid-cap)
  printf 'bogus\n' > "$home/config/concurrency-cap"
  out=$(run_ship_spawn "$home" newid-invalid-d5)
  assert_contains "$out" "config/concurrency-cap" "invalid config error did not name the file"
  assert_contains "$out" "positive whole number" "invalid config error did not explain the required format"
  assert_not_contains "$out" "no brief at" "an invalid cap config must refuse rather than silently fall back to the default"
  pass "a malformed config/concurrency-cap is an actionable error, not a silent fallback"
}

test_multi_value_cap_config_is_refused() {
  local home out
  home=$(new_home multi-value-cap)
  printf '1\n2\n' > "$home/config/concurrency-cap"
  out=$(run_ship_spawn "$home" newid-multivalue-d5a)
  assert_contains "$out" "config/concurrency-cap" "multi-line config error did not name the file"
  assert_contains "$out" "positive whole number" "multi-line config error did not explain the required format"
  assert_not_contains "$out" "no brief at" "a multi-line cap config must be refused, never concatenated into a cap nobody wrote"

  printf '1 2\n' > "$home/config/concurrency-cap"
  out=$(run_ship_spawn "$home" newid-multivalue-d5b)
  assert_contains "$out" "positive whole number" "a two-word cap config was not refused"
  assert_not_contains "$out" "no brief at" "a two-word cap config must be refused rather than concatenated"
  pass "a config/concurrency-cap holding more than one value is refused, not silently joined"
}

test_non_positive_cap_config_is_refused() {
  local home out bad n=0
  home=$(new_home non-positive-cap)
  # A cap of zero would silently disable every spawn, and a leading zero reads
  # as octal to a human even though the shell compares it as decimal, so both
  # are refused rather than guessed at.
  for bad in 0 007 -1; do
    n=$((n + 1))
    printf '%s\n' "$bad" > "$home/config/concurrency-cap"
    out=$(run_ship_spawn "$home" "newid-nonpositive-d5f$n")
    assert_contains "$out" "config/concurrency-cap" "a cap of '$bad' was not refused by name"
    assert_contains "$out" "positive whole number" "a cap of '$bad' did not explain the required format"
    assert_contains "$out" "got '$bad'" "the refusal did not quote back the rejected value '$bad'"
    assert_not_contains "$out" "no brief at" "a cap of '$bad' must refuse rather than fall back to the default"
  done
  pass "zero, leading-zero, and negative config/concurrency-cap values are refused with the offending value named"
}

test_non_regular_cap_config_is_refused() {
  local home out
  home=$(new_home non-regular-cap)
  ln -s /dev/null "$home/config/concurrency-cap"
  out=$(run_ship_spawn "$home" newid-symlink-d5d)
  assert_contains "$out" "config/concurrency-cap" "a symlinked cap config did not name the file"
  assert_contains "$out" "must be a regular file" "a symlinked cap config did not explain the reason"
  assert_not_contains "$out" "no brief at" "a symlinked cap config must refuse rather than follow the link"

  rm -f "$home/config/concurrency-cap"
  mkdir "$home/config/concurrency-cap"
  out=$(run_ship_spawn "$home" newid-directory-d5e)
  assert_contains "$out" "must be a regular file" "a directory in place of the cap config was not refused"
  assert_not_contains "$out" "no brief at" "a directory in place of the cap config must refuse rather than fall back to the default"
  pass "a symlinked or otherwise non-regular config/concurrency-cap is an actionable error"
}

test_padded_cap_config_is_accepted() {
  local home out
  home=$(new_home padded-cap)
  printf '  3  \n' > "$home/config/concurrency-cap"
  fill_metas "$home" 3
  out=$(run_ship_spawn "$home" newid-padded-d5c)
  assert_contains "$out" "cap is 3" "surrounding whitespace was not stripped from the configured cap"
  pass "surrounding whitespace around a single cap value is stripped"
}

test_remote_secondmate_metas_do_not_hold_local_slots() {
  local home out i
  home=$(new_home remote-not-counted)
  fill_metas "$home" 5
  i=1
  while [ "$i" -le 3 ]; do
    fm_write_secondmate_meta "$home/state/remote-$i.meta" "$home/homes/remote-$i" "remote:remote-$i"
    printf 'remote_host=%s\n' "example.internal" >> "$home/state/remote-$i.meta"
    i=$((i + 1))
  done
  out=$(run_ship_spawn "$home" newid-remote-i10)
  assert_not_contains "$out" "$CAP_REACHED" "remote secondmate routes run on another machine and must not occupy local cap slots"
  assert_contains "$out" "no brief at" "spawn under the cap did not proceed to the ordinary next check"

  fill_metas "$home" 6
  out=$(run_ship_spawn "$home" newid-remote-j11)
  assert_contains "$out" "$CAP_REACHED" "local work streams at the cap must still be refused alongside remote routes"
  assert_contains "$out" "6 work stream(s) already running" "the refusal counted remote routes as local work streams"
  pass "remote secondmate routes are never counted against this machine's local cap"
}

test_over_cap_overrides_deliberately_and_visibly() {
  local home out
  home=$(new_home over-cap)
  fill_metas "$home" 6
  out=$(run_ship_spawn "$home" newid-over-e6 --over-cap)
  assert_contains "$out" "$CAP_NOTICE" "override did not print a visible notice"
  assert_contains "$out" "6 work stream(s) already running, cap is 6" "override notice did not name the count and cap"
  assert_contains "$out" "no brief at" "override did not proceed past the cap gate"
  pass "--over-cap proceeds past a reached cap and prints a visible notice"
}

test_respawn_of_existing_id_is_exempt() {
  local home out
  home=$(new_home respawn-exempt)
  fill_metas "$home" 6
  fm_write_meta "$home/state/existing-f7.meta" "kind=ship"
  out=$(run_ship_spawn "$home" existing-f7)
  assert_not_contains "$out" "$CAP_REACHED" "a respawn of an id that already has a meta file must never be refused by the cap"
  assert_contains "$out" "no brief at" "respawn of an existing id did not proceed to the ordinary next check"
  pass "a respawn (recovery) of a task id that already has a meta file is exempt from the cap regardless of count"
}

test_scout_and_local_secondmate_spawns_are_gated() {
  local home out
  # Every kind of work stream costs this machine the same resident memory, so
  # the ship spawns above are not the whole contract: a scout and a local
  # secondmate pass through the same choke point and are gated identically.
  home=$(new_home other-kinds)
  fill_metas "$home" 5
  out=$(run_raw_spawn "$home" newid-scout-k12 projects/alpha --scout)
  assert_not_contains "$out" "$CAP_REACHED" "a scout spawn under the cap should not be refused"
  assert_contains "$out" "no brief at" "scout spawn under the cap did not proceed to the ordinary next check"
  out=$(run_raw_spawn "$home" newid-mate-l13 --secondmate)
  assert_not_contains "$out" "$CAP_REACHED" "a local secondmate spawn under the cap should not be refused"
  assert_contains "$out" "no firstmate home supplied" "local secondmate spawn under the cap did not proceed to the ordinary next check"

  fill_metas "$home" 6
  out=$(run_raw_spawn "$home" newid-scout-m14 projects/alpha --scout)
  assert_contains "$out" "$CAP_REACHED" "a scout spawn at the cap was not refused"
  assert_not_contains "$out" "no brief at" "a refused scout spawn must not reach the ordinary next check"
  out=$(run_raw_spawn "$home" newid-mate-n15 --secondmate)
  assert_contains "$out" "$CAP_REACHED" "a local secondmate spawn at the cap was not refused"
  assert_not_contains "$out" "no firstmate home supplied" "a refused secondmate spawn must not reach the ordinary next check"

  out=$(run_raw_spawn "$home" newid-scout-o16 projects/alpha --scout --over-cap)
  assert_contains "$out" "$CAP_NOTICE" "--over-cap did not carry the scout spawn past a reached cap"
  assert_contains "$out" "no brief at" "an overridden scout spawn did not proceed to the ordinary next check"
  pass "scout and local secondmate spawns are gated by the same cap and honor --over-cap"
}

test_batch_forwards_over_cap_to_every_pair() {
  local home out
  home=$(new_home batch-over-cap)
  fill_metas "$home" 6
  out=$(FM_ROOT_OVERRIDE='' FM_HOME="$home" FM_STATE_OVERRIDE='' FM_DATA_OVERRIDE='' \
    FM_PROJECTS_OVERRIDE='' FM_CONFIG_OVERRIDE='' FM_SPAWN_NO_GUARD=1 \
    "$SPAWN" newid-batch-g8=projects/alpha newid-batch-h9=projects/alpha \
    --mode no-mistakes --yolo off --over-cap 2>&1)
  assert_not_contains "$out" "$CAP_REACHED" "batch dispatch did not forward --over-cap to its pairs"
  printf '%s\n' "$out" | grep -F 'batch: FAILED to spawn newid-batch-g8' >/dev/null \
    || fail "first batch pair did not proceed to the ordinary next check"
  printf '%s\n' "$out" | grep -F 'batch: FAILED to spawn newid-batch-h9' >/dev/null \
    || fail "second batch pair did not proceed to the ordinary next check"
  pass "batch dispatch forwards --over-cap so every pair proceeds past a reached cap"
}

test_below_cap_is_unaffected
test_default_cap_refuses_at_six_and_names_count_and_cap
test_configured_cap_is_honored
test_invalid_cap_config_is_an_actionable_error
test_multi_value_cap_config_is_refused
test_non_positive_cap_config_is_refused
test_non_regular_cap_config_is_refused
test_padded_cap_config_is_accepted
test_remote_secondmate_metas_do_not_hold_local_slots
test_over_cap_overrides_deliberately_and_visibly
test_respawn_of_existing_id_is_exempt
test_scout_and_local_secondmate_spawns_are_gated
test_batch_forwards_over_cap_to_every_pair

echo '# all fm-concurrency-cap tests passed'
