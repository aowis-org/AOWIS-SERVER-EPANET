#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ ! -f "$project_dir/external/AOWIS-MODEL/CMakeLists.txt" ]]; then
    echo "Missing AOWIS-MODEL submodule. Run ./git_submodule_init.sh --model." >&2
    exit 1
fi

cmake -S "$project_dir" -B "$project_dir/build-linux" -DCMAKE_BUILD_TYPE=Release \
    "$@"
cmake --build "$project_dir/build-linux" --parallel
