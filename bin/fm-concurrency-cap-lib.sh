# shellcheck shell=bash
# Concurrency-cap primitives for bin/fm-spawn.sh.
# Usage: . bin/fm-concurrency-cap-lib.sh
#
# The local, gitignored config/concurrency-cap file holds one strictly
# formatted positive whole number: the most work streams this home may run
# at once. Absent means the default. This library owns safe parsing and the
# cheap in-flight count fm-spawn.sh gates a genuinely new task id against;
# docs/configuration.md "Concurrent work-stream cap" is the single owner of
# the enforcement contract itself.

FM_CONCURRENCY_CAP_FILE="concurrency-cap"
FM_CONCURRENCY_CAP_DEFAULT="6"
FM_CONCURRENCY_CAP_ERROR=""
FM_CONCURRENCY_CAP_VALUE=""

# fm_concurrency_cap_value <config-dir>
# Prints the validated positive whole number cap and also sets
# FM_CONCURRENCY_CAP_VALUE, exactly like fm-startup-memory-budget-lib.sh's
# FM_STARTUP_MEMORY_BUDGET_VALUE: call this directly (never through a
# command-substituted subshell) when the caller also needs
# FM_CONCURRENCY_CAP_ERROR on failure, since a subshell assignment never
# reaches the calling shell. Absent file -> the default. A present but
# malformed value is an actionable error, never a silent fallback to the
# default.
fm_concurrency_cap_value() {
  local config_dir=$1 path value
  FM_CONCURRENCY_CAP_ERROR=""
  FM_CONCURRENCY_CAP_VALUE=""
  path="$config_dir/$FM_CONCURRENCY_CAP_FILE"
  if [ ! -e "$path" ] && [ ! -L "$path" ]; then
    FM_CONCURRENCY_CAP_VALUE=$FM_CONCURRENCY_CAP_DEFAULT
    printf '%s\n' "$FM_CONCURRENCY_CAP_VALUE"
    return 0
  fi
  if [ -L "$path" ] || [ ! -f "$path" ]; then
    # shellcheck disable=SC2034 # Public error consumed by the caller after a direct (non-subshell) call.
    FM_CONCURRENCY_CAP_ERROR="must be a regular file, not a symlink or special file"
    return 1
  fi
  value=$(<"$path") || {
    # shellcheck disable=SC2034 # Public error consumed by the caller after a direct (non-subshell) call.
    FM_CONCURRENCY_CAP_ERROR="could not be read"
    return 1
  }
  # Only surrounding whitespace is stripped. Whitespace *inside* the value
  # keeps it malformed, so a multi-line or multi-word file is refused below
  # rather than silently concatenated into a number nobody wrote.
  value=${value#"${value%%[![:space:]]*}"}
  value=${value%"${value##*[![:space:]]}"}
  case "$value" in
    ''|0|*[!0-9]*|0[0-9]*)
      # shellcheck disable=SC2034 # Public error consumed by the caller after a direct (non-subshell) call.
      FM_CONCURRENCY_CAP_ERROR="must contain one positive whole number (got '$value')"
      return 1
      ;;
  esac
  FM_CONCURRENCY_CAP_VALUE=$value
  printf '%s\n' "$value"
}

# fm_concurrency_cap_current_count <state-dir>
# Counts this home's in-flight (untorn-down) tasks that consume THIS machine's
# memory: one state/*.meta file per task, removed by teardown, so a task still
# holds a slot until its work lands or it is reaped. A remote secondmate route
# records its metadata in this home but runs its process on the remote host, so
# a meta carrying remote_host= is skipped, the same way the secondmate liveness
# sweep tells the two apart. Callers only invoke this for a task id that has no
# meta file of its own yet, so that id is never double-counted against itself.
fm_concurrency_cap_current_count() {
  local state_dir=$1 count=0 meta
  for meta in "$state_dir"/*.meta; do
    [ -e "$meta" ] || continue
    grep -q '^remote_host=.' "$meta" 2>/dev/null && continue
    count=$((count + 1))
  done
  printf '%s\n' "$count"
}
