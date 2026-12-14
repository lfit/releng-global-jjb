#!/bin/bash -l
# SPDX-License-Identifier: EPL-1.0
##############################################################################
# Copyright (c) 2018 The Linux Foundation and others.
#
# All rights reserved. This program and the accompanying materials
# are made available under the terms of the Eclipse Public License v1.0
# which accompanies this distribution, and is available at
# http://www.eclipse.org/legal/epl-v10.html
##############################################################################
echo "---> sigul-sign-dir.sh"

# Ensure we fail the job if any steps fail.
set -e -o pipefail

# Git ref of lfit/releng-global-jjb used for helper files fetched at
# runtime. Defaults to master to preserve existing behaviour; set this to
# the tag the submodule is pinned to so a job cannot pick up a helper
# newer than the global-jjb it was generated from.
GLOBAL_JJB_VERSION="${GLOBAL_JJB_VERSION:-master}"

# shellcheck disable=SC1090
. ~/lf-env.sh
# An agent's ~/lf-env.sh is copied when it boots, so may predate lftools-uv.
if ! declare -F lftools-uv > /dev/null; then
    lf_env="$(mktemp)"
    lf_env_url="https://raw.githubusercontent.com/lfit/releng-global-jjb"
    wget -nv -O "$lf_env" "$lf_env_url/${GLOBAL_JJB_VERSION:-master}/jenkins-init-scripts/lf-env.sh" || true
    # shellcheck disable=SC1090
    source "$lf_env"
    rm -f "$lf_env"
    if ! declare -F lftools-uv > /dev/null; then
        echo "ERROR: lf-env.sh has no lftools-uv function" >&2
        exit 1
    fi
fi

# With SIGUL_CLIENT_IMAGE set, sign in that image of the Sigul client and in
# nothing else: neither a client installed on the agent nor the image built
# from docker/Dockerfile. The image runs as the agent's user, with HOME,
# where sigul-configuration.sh unpacked the client's NSS database, the
# directories of the two managed files, and SIGN_DIR mounted at the same
# paths. An image of the 1.x client is needed for a 1.x bridge.
if [[ -n "${SIGUL_CLIENT_IMAGE:-}" ]]; then
    echo "INFO: Signing in the Sigul client image ${SIGUL_CLIENT_IMAGE}"
    docker pull "${SIGUL_CLIENT_IMAGE}"
    declare -A seen=()
    mounts=()
    for dir in "${HOME}" "$(dirname "${SIGUL_CONFIG}")" \
            "$(dirname "${SIGUL_PASSWORD}")" "${SIGN_DIR}"; do
        if [[ -z "${seen[$dir]:-}" ]]; then
            seen[$dir]=1
            mounts+=(--mount "type=bind,source=${dir},target=${dir}")
        fi
    done
    docker run --rm -i \
        --security-opt label=disable \
        -u "$(id -u):$(id -g)" \
        -e HOME="${HOME}" \
        -e USER="${USER:-jenkins}" \
        -e SIGUL_KEY="${SIGUL_KEY}" \
        -e SIGUL_CONFIG="${SIGUL_CONFIG}" \
        -e SIGUL_PASSWORD="${SIGUL_PASSWORD}" \
        -e SIGN_DIR="${SIGN_DIR}" \
        "${mounts[@]}" \
        -w "${SIGN_DIR}" \
        --entrypoint bash \
        "${SIGUL_CLIENT_IMAGE}" -s <<'SIGN'
set -eu -o pipefail
sigul --version
count=0
while IFS= read -r -d '' file; do
    sigul --batch -c "${SIGUL_CONFIG}" sign-data -a -o "${file}.asc" \
        "${SIGUL_KEY}" "${file}" < "${SIGUL_PASSWORD}"
    count=$((count + 1))
done < <(find "${SIGN_DIR}" -type f ! -name "*.asc" ! -name "*.md5" \
    ! -name "*.sha1" ! -name "_maven.repositories" \
    ! -name "_remote.repositories" ! -name "*.lastUpdated" \
    ! -name "maven-metadata-local.xml" ! -name "maven-metadata.xml" -print0)
if [[ ${count} -eq 0 ]]; then
    echo "ERROR: No files to sign in ${SIGN_DIR}"
    exit 1
fi
echo "INFO: Signed ${count} files"
SIGN
else
    # Without the image: a client on the agent, or the image built from
    # docker/Dockerfile. The branches end without an explicit 'exit': a login
    # shell, as the shebang asks, runs ~/.bash_logout on one, and Ubuntu's
    # fails without a terminal at SHLVL 1, failing a signed directory.
    # Detect the OS using /etc/os-release (works on all modern distros)
    # Falls back to facter for legacy images that still have it installed.
    # VERSION_ID carries what both facter facts reported on the platforms
    # below: "8" on CentOS 8 and "22.04" on Ubuntu.
    if [ -f /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        OS="${ID:-}"
        # facter spelled RHEL "redhat", keep that spelling for the checks below
        if [ "$OS" = "rhel" ]; then
            OS="redhat"
        fi
        OS_DIST_RELEASE="${VERSION_ID:-}"
        OS_RELEASE="${VERSION_ID:-}"
    elif command -v facter > /dev/null 2>&1; then
        OS=$(facter operatingsystem | tr '[:upper:]' '[:lower:]')
        OS_DIST_RELEASE=$(facter lsbdistrelease | tr '[:upper:]' '[:lower:]')
        OS_RELEASE=$(facter operatingsystemrelease | tr '[:upper:]' '[:lower:]')
    else
        echo "ERROR: Unable to detect OS: /etc/os-release not found and facter not installed"
        exit 1
    fi
    if [[ "$OS_DIST_RELEASE" == "8" && "${OS}" =~ ^(fedora|centos|redhat)$ ]] || \
       [[ "$OS_RELEASE" =~ ^(20.04|22.04|24.04)$ && "${OS}" =~ ^(ubuntu|debian)$ ]]; then
        # Get Dockerfile and entrypoint scripts to build the docker image.
        # shellcheck disable=SC2140
        wget -O "${WORKSPACE}/sigul-sign.sh" "https://raw.githubusercontent.com/"\
    "lfit/releng-global-jjb/${GLOBAL_JJB_VERSION}/shell/sigul-sign.sh"
        # shellcheck disable=SC2140
        wget -O "${WORKSPACE}/sigul-sign-git-tag.sh" "https://raw.githubusercontent.com/"\
    "lfit/releng-global-jjb/${GLOBAL_JJB_VERSION}/shell/sigul-sign-git-tag.sh"
        # shellcheck disable=SC2140
        wget -O "${WORKSPACE}/Dockerfile" "https://raw.githubusercontent.com/"\
    "lfit/releng-global-jjb/${GLOBAL_JJB_VERSION}/docker/Dockerfile"

        # Validate downloaded files are non-empty
        for f in "${WORKSPACE}/sigul-sign.sh" \
                 "${WORKSPACE}/sigul-sign-git-tag.sh" \
                 "${WORKSPACE}/Dockerfile"; do
            if [[ ! -s "$f" ]]; then
                echo "ERROR: Downloaded file is empty or missing: $f"
                exit 1
            fi
        done

        # Setup the docker environment for jenkins user
        docker build --no-cache -f "${WORKSPACE}/Dockerfile" \
            --build-arg SIGN_DIR="${SIGN_DIR}" \
            -t sigul-sign "${WORKSPACE}"

        # Verify sigul is available in the built image
        echo "INFO: Verifying sigul installation in Docker image..."
        docker run --rm --entrypoint /bin/bash \
            sigul-sign -c "sigul --version" || {
            echo "ERROR: sigul not found in Docker image." \
                "Check yum install logs above."
            exit 1
        }

        docker volume create --driver local \
            --opt type=none \
            --opt device=/w/workspace \
            --opt o=bind \
            wrkspc_vol

        docker volume inspect wrkspc_vol

        # shellcheck disable=SC2140
        docker run --rm \
            -e SIGUL_KEY="${SIGUL_KEY}" \
            -e SIGUL_PASSWORD="${SIGUL_PASSWORD}" \
            -e SIGUL_CONFIG="${SIGUL_CONFIG}" \
            -e SIGN_DIR="${SIGN_DIR}" \
            -e WORKSPACE="${WORKSPACE}" \
            --security-opt label:disable \
            --mount type=bind,source="/w/workspace",target="/w/workspace" \
            --mount type=bind,source="/home/jenkins",target="/home/jenkins" \
            -u root:root -w "$(pwd)" sigul-sign

        # Cleanup docker volume
        docker volume rm wrkspc_vol 2>/dev/null || true

        # change the .asc files owner permissions back to jenkins
        sudo chown -R jenkins:jenkins "${SIGN_DIR}"
    else
        lftools-uv sign sigul -m "${SIGN_MODE}" "${SIGN_DIR}"
    fi
fi
