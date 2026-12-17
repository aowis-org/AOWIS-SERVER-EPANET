#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
model_args=()
if [[ -f "$project_dir/../AOWIS-MODEL/CMakeLists.txt" ]]; then
    model_dir="$(cd -- "$project_dir/../AOWIS-MODEL" && pwd -P)"
    model_args+=("-DAOWIS_SERVER_MODEL_SOURCE_DIR=$model_dir")
fi

cmake -S "$project_dir" -B "$project_dir/build-linux-tests" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DAOWIS_SERVER_EPANET_BUILD_SERVER=OFF \
    -DAOWIS_SERVER_EPANET_BUILD_TESTS=ON \
    "${model_args[@]}" \
    "$@"
cmake --build "$project_dir/build-linux-tests" --parallel

ctest --test-dir "$project_dir/build-linux-tests" --output-on-failure
