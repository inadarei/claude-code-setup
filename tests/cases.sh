# shellcheck shell=sh
# Runs the cases of a test script in parallel (docs/testing.md). The script sets ROOT, PYTHON, and WORK, a new temporary folder.
# It defines case_start, which begin calls for each case, and calls finish at the end.
# JOBS is the number of cases that run at the same time (default and maximum: the number of cores).

passes=0
failures=0
case_no=0
shown=0
all_passes=0
all_failures=0
started=0
active=0
running='' # <case>:<process of its collector> for each case that has no result
OUT=''

cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null)
case "$cores" in '' | *[!0-9]*) cores=1 ;; esac
JOBS="${JOBS:-$cores}"
case "$JOBS" in
    '' | 0* | *[!0-9]*)
        printf 'JOBS must be a number from 1.\n' >&2
        exit 1
        ;;
    ?????*) JOBS=$cores ;; # possibly too large for the shell
esac
[ "$JOBS" -le "$cores" ] || JOBS=$cores

cancel() {
    trap '' INT TERM HUP
    "$PYTHON" "$ROOT/tests/run.py" stop $$ || {
        trap - EXIT # some processes possibly use WORK
        printf 'Some processes possibly did not stop. Their folder stays: %s\n' "$WORK"
    }
    show_finished
    exit 130 # the script removes WORK
}
trap cancel INT TERM HUP

# A case: begin '<name>'; ( <commands> end) 2>&1 | collect &
begin() {
    wait_for "$JOBS"
    show_finished
    case_no=$((case_no + 1))
    printf '%s\n' "- $1" >"$WORK/title$case_no"
    H="$WORK/home$case_no"
    CASE_TMP="$WORK/tmp$case_no"
    # All commands of the case get its HOME and TMPDIR. CASE_TMP is only for the installer: the shell also makes files in TMPDIR.
    HOME="$H"
    TMPDIR="$WORK/shell-tmp$case_no"
    export HOME TMPDIR
    mkdir "$H" "$CASE_TMP" "$TMPDIR"
    case_start
}
# freeze <path...>: files that more than one case reads. A write to them fails.
freeze() { chmod -R a-w "$@"; }
# copy_of <folder> <new folder>: a copy of frozen files that a case can change.
copy_of() { cp -R "$1" "$2" && chmod -R u+w "$2"; }
end() { printf '%s %s\n' "$passes" "$failures" >"$WORK/new-count$case_no" && mv "$WORK/new-count$case_no" "$WORK/count$case_no"; }
collect() {
    cat "$WORK/title$case_no" - >"$WORK/new-log$case_no"
    mv "$WORK/new-log$case_no" "$WORK/log$case_no"
}
# wait_for <number>: wait until fewer than this number of cases run.
wait_for() {
    [ "$case_no" -eq 0 ] || [ "$case_no" -eq "$started" ] || running="$running $case_no:$!"
    started=$case_no
    while find_active && [ "$active" -ge "$1" ]; do sleep 0.05; done
}
# find_active: keep only the cases that still run. A collector that stopped without a result gives a failure.
find_active() {
    jobs >/dev/null 2>&1 # dash sees only then that a process ended
    still=''
    active=0
    for entry in $running; do
        n=${entry%%:*}
        [ ! -f "$WORK/log$n" ] || continue
        if kill -0 "${entry#*:}" 2>/dev/null; then
            still="$still $entry"
            active=$((active + 1))
        elif [ ! -f "$WORK/log$n" ]; then # not in the time after the first look
            : >"$WORK/lost$n"
            cp "$WORK/title$n" "$WORK/log$n"
        fi
    done
    running=$still
}
# show_finished: print the next cases in their order, until one that is not complete. Add their results.
show_finished() {
    while [ -f "$WORK/log$((shown + 1))" ]; do
        shown=$((shown + 1))
        cat "$WORK/log$shown"
        result=$(cat "$WORK/count$shown" 2>/dev/null)
        [ ! -f "$WORK/lost$shown" ] || result=lost
        case "$result" in
            *[!0-9\ ]* | *' '*' '* | ' '* | *' ' | 0[0-9]* | *' 0'[0-9]*) result='' ;;
            *' '*) ;;
            *) result='' ;;
        esac
        if [ -z "$result" ]; then
            printf '    FAIL: the case stopped before its end, or its result is not valid\n'
            result='0 1'
        fi
        all_passes=$((all_passes + ${result% *}))
        all_failures=$((all_failures + ${result#* }))
    done
}
# finish: wait for all cases, and print the sum. The status is 0 only if there is no failure.
finish() {
    wait_for 1
    wait
    show_finished
    printf '\n%s checks passed, %s failed\n' "$all_passes" "$all_failures"
    [ "$all_failures" -eq 0 ] && [ "$shown" -eq "$case_no" ]
}

check() { # <description> <command...>
    what="$1"
    shift
    if "$@"; then
        passes=$((passes + 1))
    else
        failures=$((failures + 1))
        printf '    FAIL: %s\n' "$what"
        printf '%s\n' "$OUT" | sed 's/^/    | /'
    fi
}
