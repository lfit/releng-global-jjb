#!/usr/bin/env bash
# SPDX-License-Identifier: EPL-1.0
# SPDX-FileCopyrightText: 2026 The Linux Foundation
#
# Tests for SIGUL_CLIENT_IMAGE: with it set, sigul-sign-dir.sh and the
# tag-git-repo function of release-job.sh sign in that container image of
# the Sigul client, and use neither a client on the agent nor the image
# built from docker/Dockerfile.

# shellcheck source=tests/shell/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

IMAGE="registry.example.org/sigul/client@sha256:0123"

# A docker that logs each call to $SCRATCH/docker.log, keeps the script a
# 'run' reads on standard input in $SCRATCH/docker-run.sh, and exits with
# $DOCKER_RC for a 'run' (0 by default).
logging_docker () {
    stub docker <<'STUB'
echo "docker $*" >> "$SCRATCH/docker.log"
if [[ $1 == run ]]; then
    cat > "$SCRATCH/docker-run.sh"
    exit "${DOCKER_RC:-0}"
fi
STUB
}

# Commands that must not run when the image is set: each logs its call.
forbidden_tools () {
    local tool
    for tool in sigul wget; do
        stub "$tool" <<STUB
echo "$tool \$*" >> "\$SCRATCH/forbidden.log"
STUB
    done
}

# The environment the job's earlier steps leave for the signing step.
signing_environment () {
    mkdir -p "$SCRATCH/ws@tmp" "$SCRATCH/ws/m2repo"
    touch "$SCRATCH/ws@tmp/config1.tmp" "$SCRATCH/ws@tmp/config2.tmp"
    export WORKSPACE="$SCRATCH/ws" SIGN_DIR="$SCRATCH/ws/m2repo" SIGN_MODE=serial \
        SIGUL_KEY=example-release SIGUL_CONFIG="$SCRATCH/ws@tmp/config1.tmp" \
        SIGUL_PASSWORD="$SCRATCH/ws@tmp/config2.tmp" SIGUL_CLIENT_IMAGE="$IMAGE"
    cat > ~/lf-env.sh <<'SH'
lftools-uv () { echo "lftools-uv $*" >> "$SCRATCH/forbidden.log"; }
SH
    stub id <<'STUB'
[[ $1 == -u ]] && echo 1000 || echo 1000
STUB
}

test_sign_dir_signs_in_the_image () {
    logging_docker
    forbidden_tools
    signing_environment
    bash "$REPO_ROOT/shell/sigul-sign-dir.sh" > "$SCRATCH/out" 2>&1 \
        || fail "sigul-sign-dir.sh failed: $(cat "$SCRATCH/out")"
    assert_contains "$(cat "$SCRATCH/docker.log")" "docker pull $IMAGE" "docker calls"
    local run
    run="$(grep '^docker run ' "$SCRATCH/docker.log")"
    assert_contains "$run" " $IMAGE -s" "docker run"
    assert_contains "$run" "-u 1000:1000" "docker run"
    # run_test makes $SCRATCH/home the HOME.
    assert_contains "$run" "source=$SCRATCH/home,target=$SCRATCH/home" "docker run"
    assert_contains "$run" "source=$SCRATCH/ws@tmp,target=$SCRATCH/ws@tmp" "docker run"
    assert_contains "$run" "source=$SIGN_DIR,target=$SIGN_DIR" "docker run"
    assert_eq "$(grep -o 'target=[^ ]*' <<< "$run" | sort | uniq -d)" "" "repeated mounts"
    assert_contains "$(cat "$SCRATCH/docker-run.sh")" "sign-data -a" "script run in the image"
    assert_not_contains "$(cat "$SCRATCH/docker.log")" "docker build" "docker calls"
    [[ ! -e $SCRATCH/forbidden.log ]] || fail "ran: $(cat "$SCRATCH/forbidden.log")"
}

test_sign_dir_fails_when_signing_fails () {
    logging_docker
    forbidden_tools
    signing_environment
    export DOCKER_RC=1
    if bash "$REPO_ROOT/shell/sigul-sign-dir.sh" > "$SCRATCH/out" 2>&1; then
        fail "sigul-sign-dir.sh succeeded although the client failed"
    fi
}

# Jenkins runs the script as its shebang asks, a login shell, at SHLVL 1
# on some agents. Ubuntu's ~/.bash_logout then runs clear_console, which
# fails without a terminal, and a login shell runs ~/.bash_logout on an
# explicit 'exit': under 'set -e' that turned a signed directory into a
# failed step. This .bash_logout fails the same way at SHLVL 1.
test_sign_dir_succeeds_in_a_login_shell () {
    logging_docker
    forbidden_tools
    signing_environment
    # run_test makes $SCRATCH/home the HOME.
    cat > "$SCRATCH/home/.bash_logout" <<'SH'
if [ "$SHLVL" = 1 ]; then false; fi
SH
    env SHLVL=0 bash --noprofile -l "$REPO_ROOT/shell/sigul-sign-dir.sh" \
        > "$SCRATCH/out" 2>&1 \
        || fail "sigul-sign-dir.sh failed in a login shell: $(cat "$SCRATCH/out")"
    assert_contains "$(cat "$SCRATCH/docker.log")" "docker run" "docker calls"
}

test_sign_dir_downloads_helpers_from_pinned_ref () {
    signing_environment
    unset SIGUL_CLIENT_IMAGE
    export GLOBAL_JJB_VERSION=v0.98.2
    logging_docker
    stub sudo <<'STUB'
exit 0
STUB
    stub wget <<'STUB'
if [[ $# != 3 || $1 != -O ]]; then
    printf 'expected one download URL, got: %s\n' "$*" >&2
    exit 1
fi
printf '%s\n' "$3" >> "$SCRATCH/downloads"
printf 'stub download\n' > "$2"
STUB

    # Exercise the Ubuntu fallback regardless of the test host's distro.
    printf 'ID=ubuntu\nVERSION_ID=22.04\n' > "$SCRATCH/os-release"
    sed 's|/etc/os-release|./os-release|g' \
        "$REPO_ROOT/shell/sigul-sign-dir.sh" > "$SCRATCH/sign.sh"
    bash "$SCRATCH/sign.sh" </dev/null > "$SCRATCH/out" 2>&1 \
        || fail "sigul-sign-dir.sh failed: $(cat "$SCRATCH/out")"

    local base_url="https://raw.githubusercontent.com/lfit/releng-global-jjb/v0.98.2"
    assert_eq "$(cat "$SCRATCH/downloads")" \
        "$base_url/shell/sigul-sign.sh
$base_url/shell/sigul-sign-git-tag.sh
$base_url/docker/Dockerfile" "helper download URLs"
    assert_contains "$(cat "$SCRATCH/docker.log")" "docker build" "docker calls"
}

# The tag-git-repo function of release-job.sh, alone.
tag_function () {
    awk '/^tag-git-repo\(\)\{/,/^}$/' "$REPO_ROOT/shell/release-job.sh"
}

test_tag_is_signed_in_the_image () {
    logging_docker
    forbidden_tools
    signing_environment
    stub gpg <<'STUB'
exit 0
STUB
    stub git <<'STUB'
echo "git $*" >> "$SCRATCH/git.log"
[[ $1 == cat-file ]] && exit 128
exit 0
STUB
    tag_function > "$SCRATCH/tag.sh"
    [[ -s $SCRATCH/tag.sh ]] || fail "no tag-git-repo function in release-job.sh"
    export TAG_RELEASE=true GERRIT_URL=https://gerrit.example.org GIT_TAG=v1.0.0 \
        PROJECT=example SIGNING_PUBKEY=/dev/null JOB_NAME=example-release-verify \
        DRY_RUN=true
    mkdir -p "$SCRATCH/ws/repo"
    # A separate bash, so that the function's exit on failure ends it alone.
    # shellcheck disable=SC2016  # expanded by that bash
    bash -c 'cd "$1" && source "$2" && tag-git-repo' tag "$SCRATCH/ws/repo" "$SCRATCH/tag.sh" \
        > "$SCRATCH/out" 2>&1 || fail "tag-git-repo failed: $(cat "$SCRATCH/out")"
    local run
    run="$(grep '^docker run ' "$SCRATCH/docker.log")"
    assert_contains "$run" " $IMAGE -s" "docker run"
    assert_contains "$run" "source=$SCRATCH/ws/repo,target=$SCRATCH/ws/repo" "docker run"
    assert_contains "$run" "-e GIT_TAG=v1.0.0" "docker run"
    assert_contains "$(cat "$SCRATCH/docker-run.sh")" "sign-git-tag" "script run in the image"
    assert_contains "$(cat "$SCRATCH/git.log")" "git tag -v v1.0.0" "git calls"
    [[ ! -e $SCRATCH/forbidden.log ]] || fail "ran: $(cat "$SCRATCH/forbidden.log")"
}

run_all_tests
