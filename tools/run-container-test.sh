#!/bin/sh
# SPDX-License-Identifier: MIT

set -eu

container=${CONTAINER:-container}
cpus=${CPUS:-2}
memory=${MEMORY:-2g}
base=${TEST_BASE_IMAGE:-}
state=$(mktemp -d "${TMPDIR:-/tmp}/pggql-test-XXXXXXXX")
guest=${state##*/}
temporary_image=

cleanup()
{
    status=$?
    trap - 0
    trap '' HUP INT TERM
    if [ -n "$temporary_image" ]; then
        if guests=$("$container" list --all --quiet) &&
            ! printf '%s\n' "$guests" | grep -Fxq "$guest" &&
            images=$("$container" image list --quiet) &&
            { ! printf '%s\n' "$images" | grep -Fxq "$temporary_image" ||
                "$container" image delete --force "$temporary_image"; }; then
            :
        else
            printf 'Could not clean up %s; check that guest %s is gone before deleting the tag.\n' \
                "$temporary_image" "$guest" >&2
            if [ "$status" -eq 0 ]; then status=1; fi
        fi
    fi
    if ! rm -f "$state/Makefile.pgxs" "$state/pg_gql.control" "$state/LICENSE" "$state/NOTICE" \
        "$state/test-container.sh" || ! rmdir "$state"; then
        if [ "$status" -eq 0 ]; then status=1; fi
    fi
    exit "$status"
}

trap cleanup 0
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

if [ -n "$base" ]; then
    "$container" image inspect "$base" >/dev/null
else
    tag="pggql-test:$guest"
    images=$("$container" image list --quiet)
    if printf '%s\n' "$images" | grep -Fxq "$tag"; then
        printf 'Refusing to overwrite existing image %s.\n' "$tag" >&2
        exit 1
    fi
    temporary_image=$tag
    base=$tag
    printf 'Building temporary test image %s for guest %s.\n' "$tag" "$guest" >&2
    sh tools/build-test-base-image.sh "$tag"
fi

cp Makefile.pgxs pg_gql.control LICENSE NOTICE tools/test-container.sh "$state/"
"$container" run --rm -i --name "$guest" --cpus "$cpus" --memory "$memory" --user root \
    --entrypoint /bin/sh -v "$state:/pggql-input/meta:ro" \
    -v "$PWD/src:/pggql-input/src:ro" -v "$PWD/sql:/pggql-input/sql:ro" \
    -v "$PWD/test:/pggql-input/test:ro" -v "$PWD/LICENSES:/pggql-input/LICENSES:ro" \
    "$base" /pggql-input/meta/test-container.sh --mounted-worktree "$cpus" "$@"
