#!/bin/sh
# SPDX-License-Identifier: MIT

set -eu

container=${CONTAINER:-container}
if [ "$#" -ne 1 ] || [ -z "$1" ]; then
    printf 'Set TEST_BASE_IMAGE to a dedicated local toolchain tag.\n' >&2
    exit 1
fi

tag=$1
shift
builder=$("$container" builder status --format json)
if [ "$(printf '%s' "$builder" | tr -d '[:space:]')" != '[]' ]; then
    # Apple Container can recreate BuildKit if its resource allocation changes.
    if ! cpus=$(printf '%s' "$builder" | plutil -extract 0.configuration.resources.cpus raw -expect integer -o - -- -) ||
        ! bytes=$(printf '%s' "$builder" | plutil -extract 0.configuration.resources.memoryInBytes raw -expect integer -o - -- -); then
        printf 'Could not read the existing BuildKit allocation; refusing to build %s.\n' "$tag" >&2
        exit 1
    fi
    set -- --cpus "$cpus" --memory "$((bytes / 1048576))mb"
fi

exec "$container" build --file Containerfile --target test-base --tag "$tag" \
    --build-arg "PG_IMAGE=${PG_IMAGE:-docker.io/library/postgres:18.7-bookworm}" "$@" . </dev/null
