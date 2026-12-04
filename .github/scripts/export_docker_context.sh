#!/usr/bin/env bash
set -euo pipefail

context="$1"
output="$2"
definition=$(mktemp -d)
trap 'rm -rf -- "$definition"' EXIT

# Keep the probe outside the context and match the build's ignore-file name.
if [[ -f "$context/Dockerfile.dockerignore" ]]; then
  cp -- "$context/Dockerfile.dockerignore" "$definition/"
fi

# Use Docker's context filtering without pulling DHI images or running project code.
printf 'FROM scratch\nCOPY . /\n' > "$definition/Dockerfile"

DOCKER_BUILDKIT=1 docker build --build-arg SOURCE_DATE_EPOCH=0 \
  --file "$definition/Dockerfile" --output "$output" "$context"
