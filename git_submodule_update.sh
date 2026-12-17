#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
cd "$project_dir"

# Update the direct solver dependencies as before, but advance MODEL only
# on explicit request. Do not recurse into MSX's unused EPANET2.2 submodule.
case "${1:-}" in
    "") paths=(external/epanet external/GeographicLib external/epanet-msx) ;;
    --model) paths=(external/AOWIS-MODEL) ;;
    --all) paths=(external/epanet external/GeographicLib external/epanet-msx external/AOWIS-MODEL) ;;
    --help|-h)
        echo "Usage: $0 [--model|--all]  (default: solver dependencies only)"
        exit 0
        ;;
    *)
        echo "Usage: $0 [--model|--all]" >&2
        exit 2
        ;;
esac
if (( $# > 1 )); then
    echo "Usage: $0 [--model|--all]" >&2
    exit 2
fi

for path in "${paths[@]}"; do
    if [[ "$(git ls-files --stage -- "$path")" != "160000 "* ]]; then
        echo "Missing Git submodule gitlink: $path" >&2
        exit 1
    fi
done

git submodule sync -- "${paths[@]}"
git submodule update --init --checkout --remote -- "${paths[@]}"

if [[ "${1:-}" == --model || "${1:-}" == --all ]]; then
    printf '\nReview and commit the updated MODEL gitlink, if intended:\n'
    printf '  git diff --submodule=log -- external/AOWIS-MODEL\n'
    printf '  git add external/AOWIS-MODEL\n'
fi
