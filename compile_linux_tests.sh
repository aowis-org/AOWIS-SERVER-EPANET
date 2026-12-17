#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ ! -f "$project_dir/external/AOWIS-MODEL/CMakeLists.txt" ]]; then
    echo "Missing AOWIS-MODEL submodule. Run ./git_submodule_init.sh --model." >&2
    exit 1
fi

build_dir="$project_dir/build-linux-tests"
source "$project_dir/tools/prepare_ninja_build.sh"
prepare_ninja_build "$build_dir"

cmake -S "$project_dir" -B "$build_dir" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DAOWIS_SERVER_EPANET_BUILD_SERVER=OFF \
    -DAOWIS_SERVER_EPANET_BUILD_TESTS=ON \
    "$@"
cmake --build "$build_dir" --parallel

ctest --test-dir "$build_dir" --output-on-failure
