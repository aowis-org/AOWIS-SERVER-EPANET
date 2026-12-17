#!/usr/bin/env bash
# Shared by the normal and test Linux build scripts. Preserve old build trees
# rather than mixing native build generators or deleting existing artifacts.

prepare_ninja_build() {
    local build_dir="$1"
    local generator=""
    local migrate=false
    local backup tool

    for tool in cmake ninja; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            printf 'Error: %s is required for the EPANET Ninja build.\n' "$tool" >&2
            return 1
        fi
    done

    if [[ -f "$build_dir/CMakeCache.txt" ]]; then
        generator="$(sed -n 's/^CMAKE_GENERATOR:INTERNAL=//p' "$build_dir/CMakeCache.txt")"
        if [[ "$generator" != Ninja ]]; then
            migrate=true
        fi
    elif [[ -f "$build_dir/Makefile" || -f "$build_dir/build.ninja" || -d "$build_dir/CMakeFiles" ]]; then
        # A partial/cached build with no CMakeCache.txt may contain stale
        # generator-specific files. Start with a new directory.
        migrate=true
    fi

    if "$migrate"; then
        if [[ -L "$build_dir" ]]; then
            printf 'Error: %s is a symlink to an incompatible build tree; move or repoint it before configuring Ninja.\n' "$build_dir" >&2
            return 1
        fi
        backup="$(mktemp -d "${build_dir}.previous.XXXXXX")" || return 1
        if ! mv -- "$build_dir" "$backup/"; then
            rmdir -- "$backup" 2>/dev/null || true
            return 1
        fi
        printf 'Preserved previous %s build at %s/%s\n' "${generator:-incomplete}" "$backup" "$(basename -- "$build_dir")"
        printf 'Configuring a fresh Ninja build at %s\n' "$build_dir"
    fi
}
