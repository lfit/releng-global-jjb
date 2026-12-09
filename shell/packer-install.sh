#!/bin/bash
# SPDX-License-Identifier: EPL-1.0
##############################################################################
# Copyright (c) 2017 The Linux Foundation and others.
#
# All rights reserved. This program and the accompanying materials
# are made available under the terms of the Eclipse Public License v1.0
# which accompanies this distribution, and is available at
# http://www.eclipse.org/legal/epl-v10.html
##############################################################################
echo "---> packer-install.sh"
set -eu -o pipefail

PACKER_VERSION="${PACKER_VERSION:-1.2.3}"
if [[ ! $PACKER_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][A-Za-z0-9.+-]+)?$ ]]; then
    echo "ERROR: Invalid Packer version: $PACKER_VERSION" >&2
    exit 1
fi

# These are archive digests, not checksums fetched alongside the download.
sha256="${PACKER_SHA256:-}"
if [[ -z $sha256 ]]; then
    case "$PACKER_VERSION" in
        1.9.1) sha256=793ed62255b9e572eda0c77d2a770f5fde501314b7598320786f1e51feb260d6 ;;
        1.2.3) sha256=822fe76c2dfe699f187ef8c44537d10453a1545db620e40b345cf6991a690f7d ;;
    esac
fi
if [[ ! $sha256 =~ ^[[:xdigit:]]{64}$ ]]; then
    echo "ERROR: Set packer-sha256 to the reviewed linux_amd64 archive digest for Packer $PACKER_VERSION." >&2
    exit 1
fi

# JJB appends build or validate to this script. Keep the trap and cd local.
(
    archive="packer_${PACKER_VERSION}_linux_amd64.zip"
    stage=$(mktemp -d "$WORKSPACE/.packer-install.XXXXXXXX")
    trap 'rm -f -- "$stage/$archive" "$stage/packer.io"; rmdir -- "$stage"' EXIT
    cd "$stage"
    if [[ -f $WORKSPACE/$archive ]]; then
        cp -- "$WORKSPACE/$archive" "$archive"
    else
        wget -nv -O "$archive" "https://releases.hashicorp.com/packer/$PACKER_VERSION/$archive"
    fi
    printf '%s  %s\n' "$sha256" "$archive" | sha256sum --check --strict -
    unzip -p "$archive" packer > packer.io
    chmod 0755 packer.io
    if [[ ! -f $WORKSPACE/$archive ]]; then
        mv -T -- "$archive" "$WORKSPACE/$archive"
    fi
    mkdir -p "$WORKSPACE/bin"
    mv -fT -- packer.io "$WORKSPACE/bin/packer.io"
)
export PATH="${WORKSPACE}/bin:$PATH"
