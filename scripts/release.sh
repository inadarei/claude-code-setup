#!/bin/sh
# Makes a release (ADR-32): the commit of VERSION, the tag, the push, and the GitHub release.
# Usage: make release [VERSION=2.0]

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

# valid <text>: <number>.<number>, with no zeros in front.
valid() {
    case "$1" in
        *[!0-9.]*) return 1 ;; # also a newline
    esac
    printf '%s\n' "$1" | grep -Eqx '(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})'
}

# higher <a> <b>: a is a higher version than b.
higher() {
    [ "${1%.*}" -gt "${2%.*}" ] || { [ "${1%.*}" -eq "${2%.*}" ] && [ "${1#*.}" -gt "${2#*.}" ]; }
}

tag_exists() { git rev-parse -q --verify "refs/tags/$1" >/dev/null; }

# find_last_release: sets $last (a version) and $last_tag (empty: no release yet).
# Only v<number>.<number> is a release. The old tags v1 and v2 are prototypes.
find_last_release() {
    last=0.0
    last_tag=""
    for t in $(git tag -l 'v[0-9]*'); do
        v=${t#v}
        if valid "$v" && higher "$v" "$last"; then
            last="$v"
            last_tag="$t"
        fi
    done
}

is_clean() { [ -z "$(git status --porcelain --untracked-files=normal)" ]; }

# is_pushed: the tag on origin is our tag. An error of git push can also come after a successful push.
is_pushed() {
    remote=$(git ls-remote origin "refs/tags/$tag") && [ "${remote%%[!0-9a-f]*}" = "$(git rev-parse "refs/tags/$tag")" ]
}

# undo: remove only our own tag, commit, and change of VERSION.
undo() {
    undone=yes
    if tag_exists "$tag"; then
        git tag -d "$tag" >/dev/null || undone=no
    fi
    head=$(git rev-parse HEAD)
    if [ "$head" != "$start" ]; then
        # The third argument: git moves main only if our commit is still the last one.
        if [ "$(git log -1 --format='%P %s')" != "$start Release $new" ] ||
            ! git update-ref refs/heads/main "$start" "$head"; then
            undone=no
        fi
    fi
    if [ "$undone" = yes ] && [ "$new" != "$current" ]; then
        git checkout -q "$start" -- VERSION || undone=no
    fi
    if [ "$undone" = yes ]; then
        printf 'Nothing is released. The local commit and the tag are removed. You can run the command again.\n' >&2
    else
        printf 'Nothing is released, but the undo is not complete. Examine "git status", "git log", and the tag %s.\n' "$tag" >&2
    fi
}

at_exit() {
    status=$?
    trap - EXIT
    [ "$pending" = no ] || undo
    exit "$status"
}

main() {
    cd "$(dirname "$0")/.." || exit 1
    # With "make release VERSION=2.0", make gives the variable also to the make commands below.
    unset VERSION MAKEFLAGS MFLAGS MAKEOVERRIDES MAKELEVEL

    # 1. The checks. Nothing changes.
    [ "$(git symbolic-ref -q --short HEAD)" = main ] || die "the branch is not main."
    is_clean || die "there are changes that are not committed, or untracked files. See \"git status\"."
    git fetch -q --tags origin || die "cannot fetch from origin."
    start=$(git rev-parse HEAD)
    [ "$start" = "$(git rev-parse refs/remotes/origin/main)" ] || die "main is not equal to origin/main. Pull or push first."
    command -v gh >/dev/null 2>&1 || die "the gh command is not found."
    gh auth status --hostname github.com >/dev/null 2>&1 || die "gh is not logged in. Use \"gh auth login\"."

    # 2. The version.
    current=$(cat VERSION)
    valid "$current" || die "the file VERSION does not contain a version such as 1.0."
    find_last_release
    if [ "$#" -gt 0 ]; then
        new="$1"
    elif tag_exists "v$current"; then
        new="${current%.*}.$((${current#*.} + 1))"
    else
        new="$current" # it has no release yet
    fi
    valid "$new" || die "\"$new\" is not a version such as 1.1."
    tag="v$new"
    ! tag_exists "$tag" || die "the tag $tag exists."
    higher "$new" "$last" || die "$new is not higher than the last release ($last)."
    ! higher "$current" "$new" || die "$new is lower than the current VERSION ($current)."

    # 3. The lint. The owner runs the tests separately.
    if ! make lint; then
        die "make lint failed. Nothing is changed."
    fi

    # 4. The question.
    printf '\nLast release: %s\nCurrent VERSION: %s\nNew release: %s\n\n' "${last_tag:-none}" "$current" "$new"
    if [ -z "$last_tag" ]; then
        printf 'This is the first release. It contains %s commits.\n' "$(git rev-list --count HEAD)"
    else
        printf 'Changes since the last release:\n'
        git --no-pager log --first-parent --format='  %h %s' "refs/tags/$last_tag..HEAD"
        printf '\nAfter the push, users see the update notice in their next new session, at most about 3 hours later.\n'
    fi
    (exec 3<>/dev/tty) 2>/dev/null || die "there is no terminal for the question. Nothing is changed."
    exec 3<>/dev/tty
    while :; do
        printf 'Release %s? [N/y] ' "$new" >&3
        IFS= read -r answer <&3 || answer=n # the end of the input
        case "$answer" in
            y | Y) break ;;
            "" | n | N) die "stopped. Nothing is changed." ;;
        esac
        printf 'Please answer y or n.\n' >&3
    done
    if [ "$(git symbolic-ref -q HEAD) $(git rev-parse HEAD)" != "refs/heads/main $start" ] || ! is_clean; then
        die "the repository changed during the lint or the question. Nothing is released."
    fi

    # 5. The commit, the tag, and the push. The trap removes them after a failure.
    pending=yes
    if [ "$new" != "$current" ]; then
        printf '%s\n' "$new" >VERSION || die "cannot write VERSION."
        git commit -q -m "Release $new" -- VERSION || die "cannot commit."
    fi
    git tag -a "$tag" -m "Release $new" || die "cannot make the tag."
    git push --atomic origin refs/heads/main "refs/tags/$tag" || is_pushed || die "the push failed."
    pending=no
    printf 'Pushed: main and the tag %s.\n' "$tag"

    # 6. The GitHub release.
    if [ -z "$last_tag" ]; then
        set -- --notes "First official release."
    else
        set -- --generate-notes --notes-start-tag "$last_tag"
    fi
    if ! gh release create "$tag" --verify-tag --title "$tag" "$@" </dev/null; then
        [ -n "$last_tag" ] || set -- "--notes 'First official release.'"
        printf '\nThe version %s is released and users get the notice, but the GitHub release failed. To complete it, run:\n  %s\n' \
            "$new" "gh release create $tag --verify-tag --title $tag $*" >&2
        exit 1
    fi
    printf '\nReleased %s: VERSION, the tag %s, and the GitHub release.\n' "$new" "$tag"
}

pending=no
trap at_exit EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
main "$@"
