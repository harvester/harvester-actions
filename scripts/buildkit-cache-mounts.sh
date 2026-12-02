#!/bin/bash
# Copy BuildKit cache mount contents between the builder and a directory on
# the runner. Used by restore-buildkit-cache-mounts and
# save-buildkit-cache-mounts.
#
# Usage: buildkit-cache-mounts.sh {keys|prepare|inject|extract}
#
# Environment:
#   KEY_PREFIX    cache key prefix (keys only)
#   SHA           commit sha appended to the key (keys only)
#   MOUNTS        newline-separated cache mount ids
#   CACHE_PATH    runner directory holding one <id>.tar per mount id
#   BUILDER       optional buildx builder name
#   HELPER_IMAGE  image with a shell and tar (inject/extract only)
#
# BuildKit shares a cache mount between builds by its id alone, so a
# generated Dockerfile that mounts the same ids reaches the same data as the
# caller's own Dockerfile.
set -euo pipefail

mode=${1:-}
case "$mode" in
  keys|prepare|inject|extract) ;;
  *)
    echo "Usage: $0 {keys|prepare|inject|extract}" >&2
    exit 1
    ;;
esac

# keys writes the cache keys built from KEY_PREFIX to GITHUB_OUTPUT:
#   key          <prefix>-<sha>  exact key to restore and save under
#   restore-key  <prefix>-       fallback; the newest entry with it wins
# Callers only choose the prefix, so every commit saves a new entry.
keys() {
  local prefix=${KEY_PREFIX:-}
  # Trim surrounding whitespace and any trailing "-"; the separator is ours.
  prefix="${prefix#"${prefix%%[![:space:]]*}"}"
  prefix="${prefix%"${prefix##*[![:space:]]}"}"
  while [[ "$prefix" == *- ]]; do
    prefix=${prefix%-}
  done
  if [[ -z "$prefix" ]]; then
    echo "::error::key-prefix is empty"
    exit 1
  fi
  if [[ "$prefix" == *[$'\n',]* ]]; then
    echo "::error::key-prefix must be one line without commas"
    exit 1
  fi
  : "${SHA:?SHA is required}"
  local key="$prefix-$SHA"
  # actions/cache rejects keys longer than 512 characters.
  if (( ${#key} > 512 )); then
    echo "::error::key-prefix is too long; the key \"$key\" exceeds 512 characters"
    exit 1
  fi
  echo "Cache key: $key"
  echo "Restore key: $prefix-"
  {
    echo "key=$key"
    echo "restore-key=$prefix-"
  } >> "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
}

if [[ "$mode" == keys ]]; then
  keys
  exit 0
fi

: "${CACHE_PATH:?CACHE_PATH is required}"

ids=()
while IFS= read -r id; do
  id="${id//[[:space:]]/}"
  [[ -z "$id" ]] && continue
  if [[ ! "$id" =~ ^[A-Za-z0-9._-]+$ || "$id" == . || "$id" == .. ]]; then
    echo "::error::invalid cache mount id \"$id\"; want letters, digits, \".\", \"_\", or \"-\""
    exit 1
  fi
  ids+=("$id")
done <<< "${MOUNTS:-}"

if [[ ${#ids[@]} -eq 0 ]]; then
  echo "::error::mounts lists no cache mount id"
  exit 1
fi

# Go module caches are read-only; make the tree writable before replacing it.
reset_dir() {
  if [[ -e "$1" ]]; then
    chmod -R u+w "$1"
    rm -rf "$1"
  fi
  mkdir -p "$1"
}

# join SEP ITEM... prints the items separated by SEP.
join() {
  local sep=$1 out=$2 item
  shift 2
  for item in "$@"; do
    out+="$sep$item"
  done
  printf '%s' "$out"
}

build() {
  local args=(buildx build --progress=plain --file -)
  if [[ -n "${BUILDER:-}" ]]; then
    args+=(--builder "$BUILDER")
  fi
  # Cache mount contents are not part of the layer cache key. The changing
  # build arg forces the copy step to run. --no-cache must not be used: it
  # also resets the cache mounts.
  args+=(--build-arg "CACHE_BUSTER=$(date +%s%N)" "$@")
  docker "${args[@]}"
}

# Each mount is stored as <id>.tar under CACHE_PATH. A tar keeps ownership
# and read-only modes (Go's module cache is 0555), which the local exporter
# cannot write back as a non-root user, and is one file instead of many.

prepare() {
  # actions/cache/restore extracts into an existing tree; start empty so a
  # path reused by earlier steps on a persistent runner cannot leak in.
  reset_dir "$CACHE_PATH"
}

inject() {
  local run="RUN --network=none --mount=type=bind,target=/cache-source"
  local copy=()
  local i
  local found=0
  for i in "${!ids[@]}"; do
    run+=" --mount=type=cache,target=/mnt/$i,id=${ids[$i]}"
    copy+=("if [ -f /cache-source/${ids[$i]}.tar ]; then tar -xpf /cache-source/${ids[$i]}.tar -C /mnt/$i; fi")
    if [[ -f "$CACHE_PATH/${ids[$i]}.tar" ]]; then
      found=1
    fi
  done

  if [[ $found -eq 0 ]]; then
    echo "No cache restored for any mount; nothing to inject."
    return 0
  fi

  mkdir -p "$CACHE_PATH"
  # The cache directory is the build context, bound at /cache-source.
  build "$CACHE_PATH" <<EOF
FROM ${HELPER_IMAGE:?HELPER_IMAGE is required}
ARG CACHE_BUSTER
$run \\
    set -e; $(join '; ' "${copy[@]}")
EOF
}

extract() {
  local run="RUN --network=none"
  local copy=("mkdir -p /cache-output")
  local i
  for i in "${!ids[@]}"; do
    run+=" --mount=type=cache,target=/mnt/$i,id=${ids[$i]},readonly"
    copy+=("tar -cf /cache-output/${ids[$i]}.tar -C /mnt/$i .")
  done

  # Export into a fresh directory so a stale restored copy cannot survive.
  reset_dir "$CACHE_PATH"

  local context
  context=$(mktemp -d)

  build --output "type=local,dest=$CACHE_PATH" "$context" <<EOF
FROM ${HELPER_IMAGE:?HELPER_IMAGE is required} AS extract
ARG CACHE_BUSTER
$run \\
    $(join ' && ' "${copy[@]}")

FROM scratch
COPY --from=extract /cache-output/ /
EOF
  rmdir "$context"
  ls -l "$CACHE_PATH"
}

"$mode"
