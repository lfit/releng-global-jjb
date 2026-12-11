#!/usr/bin/env bash
# SPDX-License-Identifier: EPL-1.0
# SPDX-FileCopyrightText: 2026 The Linux Foundation

# shellcheck source=tests/shell/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
TOOLS+=" mv rmdir sha256sum unzip zip"

packer_setup () {
    export WORKSPACE="$SCRATCH/work space" PACKER_VERSION=1.2.4
    mkdir -p "$WORKSPACE/bin"
    printf 'fixture packer\n' > packer
    zip -q fixture.zip packer
    read -r PACKER_SHA256 _ < <(sha256sum fixture.zip)
    export PACKER_SHA256
    archive="$WORKSPACE/packer_${PACKER_VERSION}_linux_amd64.zip"
    stub wget <<'SH'
[[ $1 == -nv && $2 == -O && $4 == "https://releases.hashicorp.com/packer/$PACKER_VERSION/$3" ]] || exit 1
cp "$SCRATCH/fixture.zip" "$3"
SH
}

test_install_then_reuse_verified_archive () {
    packer_setup
    bash "$REPO_ROOT/shell/packer-install.sh"
    diff fixture.zip "$archive"
    diff packer "$WORKSPACE/bin/packer.io"
    stub wget <<< 'exit 1'
    cat > "$WORKSPACE/bin/packer.io" <<'SH'
#!/bin/sh
touch "$SCRATCH/old-binary-ran"
SH
    bash "$REPO_ROOT/shell/packer-install.sh"
    [[ ! -e $SCRATCH/old-binary-ran && -x $WORKSPACE/bin/packer.io ]]
    diff packer "$WORKSPACE/bin/packer.io"
}

test_reject_wrong_bytes_before_extraction () {
    packer_setup
    stub unzip <<'SH'
touch "$SCRATCH/extracted"
SH
    printf 'wrong bytes' >> fixture.zip
    if bash "$REPO_ROOT/shell/packer-install.sh"; then fail "accepted corrupt download"; fi
    [[ ! -e $archive ]] || fail "cached corrupt download"
    cp fixture.zip "$archive"
    if bash "$REPO_ROOT/shell/packer-install.sh"; then fail "accepted corrupt cache"; fi
    [[ ! -e $SCRATCH/extracted && ! -e $WORKSPACE/bin/packer.io ]]
}

test_custom_version_requires_digest_before_download () {
    packer_setup
    unset PACKER_SHA256
    stub wget <<'SH'
touch "$SCRATCH/downloaded"
SH
    if bash "$REPO_ROOT/shell/packer-install.sh" > out 2>&1; then fail "accepted missing digest"; fi
    assert_contains "$(cat out)" "Set packer-sha256"
    [[ ! -e $SCRATCH/downloaded ]]
}

run_all_tests
