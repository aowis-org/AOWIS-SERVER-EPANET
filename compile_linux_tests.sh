#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ ! -f "$project_dir/external/AOWIS-MODEL/CMakeLists.txt" ]]; then
    echo "Missing AOWIS-MODEL submodule. Run ./git_submodule_init.sh --model." >&2
    exit 1
fi

cmake -S "$project_dir" -B "$project_dir/build-linux-tests" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DAOWIS_SERVER_EPANET_BUILD_SERVER=OFF \
    -DAOWIS_SERVER_EPANET_BUILD_TESTS=ON \
    "$@"
cmake --build "$project_dir/build-linux-tests" --parallel

ctest --test-dir "$project_dir/build-linux-tests" --output-on-failure
