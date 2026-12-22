#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
firmware="$root/qmk_firmware"
source_url=https://github.com/vial-kb/vial-qmk.git
revision=dd43959ae5c08d8a28d38a1acf7b04e86b14a344
converter=platforms/chibios/converters/promicro_to_halcyon
target="$root/converters/promicro_to_halcyon"

command -v qmk >/dev/null
git config --global --get-all safe.directory | grep -Fxq "$root" ||
    git config --global --add safe.directory "$root"
git -C "$root" submodule update --init --recursive

if [[ -e "$firmware" || -L "$firmware" ]]; then
    # Never reset or patch a developer's existing tree in place.
    if [[ -L "$firmware" || ! -d "$firmware/.git" ]] ||
        [[ "$(git -C "$firmware" remote get-url origin)" != "$source_url" ]] ||
        [[ "$(git -C "$firmware" rev-parse HEAD)" != "$revision" ]] ||
        [[ "$(readlink "$firmware/$converter")" != "$target" ]]; then
        echo "Existing $firmware differs from CI. Preserve it elsewhere before setup." >&2
        exit 1
    fi
    for patch in "$root"/patches/[0-9][0-9][0-9][0-9]-*.patch; do
        git -C "$firmware" apply --reverse --check "$patch"
    done
else
    staging="$(mktemp -d "$root/.vial-qmk.XXXXXXXX")"
    trap 'rm -rf -- "$staging"' EXIT
    git init -q "$staging"
    git -C "$staging" remote add origin "$source_url"
    git -C "$staging" fetch --depth=1 origin "$revision"
    git -C "$staging" checkout --detach "$revision"
    git -C "$staging" submodule update --init --recursive
    ln -sT "$target" "$staging/$converter"
    bash "$root/scripts/apply-qmk-patches.sh" "$staging"
    mv -T "$staging" "$firmware"
    trap - EXIT
fi

qmk config "user.qmk_home=$firmware"
qmk config "user.overlay_dir=$root"
