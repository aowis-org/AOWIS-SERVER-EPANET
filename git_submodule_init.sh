#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
cd "$project_dir"

# Initialize only direct dependencies at their recorded commits.
# Do not recurse into the unused external/epanet-msx/EPANET2.2 checkout.
case "${1:-}" in
    "")
        paths=(external/epanet external/GeographicLib external/epanet-msx external/AOWIS-MODEL)
        ;;
    --model) paths=(external/AOWIS-MODEL) ;;
    --help|-h)
        echo "Usage: $0 [--model]  (initialize pinned direct dependencies or only MODEL)"
        exit 0
        ;;
    *)
        echo "Usage: $0 [--model]" >&2
        exit 2
        ;;
esac
if (( $# > 1 )); then
    echo "Usage: $0 [--model]" >&2
    exit 2
fi

for path in "${paths[@]}"; do
    if [[ "$(git ls-files --stage -- "$path")" != "160000 "* ]]; then
        echo "Missing Git submodule gitlink: $path" >&2
        exit 1
    fi
done

git submodule sync -- "${paths[@]}"
git submodule update --init --checkout -- "${paths[@]}"
