#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script_path="${script_dir}/$(basename "${BASH_SOURCE[0]}")"
srcroot="${SRCROOT:-$(cd "${script_dir}/.." && pwd)}"
repo_root="${srcroot}"

# Pin an Xcode for `zig build`'s SDK lookups (see select-developer-dir.sh).
# Always delegate so an inherited DEVELOPER_DIR is validated, not trusted blindly.
# Plain assignment, separate export, so a selector failure aborts under set -e.
DEVELOPER_DIR="$("${script_dir}/select-developer-dir.sh")"
export DEVELOPER_DIR
ghostty_dir="${srcroot}/ThirdParty/ghostty"
ghostty_submodule_path="${ghostty_dir#"${repo_root}/"}"
ghostty_build_root="${srcroot}/.build/ghostty"
ghostty_local_cache_dir="${ghostty_build_root}/.zig-cache"
ghostty_global_cache_dir="${ghostty_build_root}/.zig-global-cache"
ghostty_fingerprint_path="${ghostty_build_root}/fingerprint"
ghostty_legacy_prefix_path="${ghostty_dir}/zig-out"
ghostty_legacy_share_path="${ghostty_legacy_prefix_path}/share"
xcframework_path="${ghostty_build_root}/GhosttyKit.xcframework"
ghostty_resources_path="${ghostty_build_root}/share/ghostty"
ghostty_terminfo_path="${ghostty_build_root}/share/terminfo"
# Out-of-tree patches applied to the pinned ghostty submodule at build time.
# The submodule pointer stays on upstream; we never fork or commit into it.
ghostty_patches_dir="${srcroot}/patches/ghostty"

print_fingerprint() {
  (
    cd "${ghostty_dir}"
    {
      git rev-parse HEAD
      git diff --no-ext-diff --no-color HEAD -- . | shasum -a 256
      git ls-files --others --exclude-standard | LC_ALL=C sort | shasum -a 256
      shasum -a 256 "${script_path}" | awk '{print $1}'
      shasum -a 256 "${srcroot}/mise.toml" | awk '{print $1}'
      # The patches are applied at build time, so an edited patch must bust the cache.
      for patch in "${ghostty_patches_dir}"/*.patch; do
        [ -e "${patch}" ] || continue
        basename "${patch}"
        shasum -a 256 "${patch}" | awk '{print $1}'
      done | shasum -a 256
    } | shasum -a 256 | awk '{print $1}'
  )
}

prepare_xcframework() {
  local modulemap
  find "${xcframework_path}" -path '*/Headers/module.modulemap' -print0 | while IFS= read -r -d '' modulemap; do
    cat > "${modulemap}" <<'EOF'
module GhosttyKit {
    header "ghostty.h"
    export *
}
EOF
  done
}

ensure_ghostty_checkout() {
  if [ -f "${ghostty_dir}/build.zig" ]; then
    # Best effort, never fatal: move an old clone's remote to .gitmodules, and
    # flag a checkout off the staged pin, which the patches do not target.
    [ -e "${ghostty_dir}/.git" ] || return 0
    local expected_url configured_url pinned current
    expected_url="$(git -C "${repo_root}" config -f .gitmodules "submodule.${ghostty_submodule_path}.url" || true)"
    configured_url="$(git -C "${repo_root}" config "submodule.${ghostty_submodule_path}.url" || true)"
    if [ -n "${expected_url}" ] && [ "${configured_url}" != "${expected_url}" ]; then
      git -C "${repo_root}" submodule sync --quiet -- "${ghostty_submodule_path}" || true
    fi
    pinned="$(git -C "${repo_root}" ls-files --stage -- "${ghostty_submodule_path}" | awk '$3 == 0 {print $2}' || true)"
    current="$(git -C "${ghostty_dir}" rev-parse HEAD 2>/dev/null || true)"
    if [ -n "${pinned}" ] && [ -n "${current}" ] && [ "${current}" != "${pinned}" ]; then
      echo "warning: ${ghostty_submodule_path} is at ${current}, but the repo pins ${pinned}." >&2
      echo "         Run: git submodule update --init --recursive -- ${ghostty_submodule_path}" >&2
    fi
    return
  fi

  git -C "${repo_root}" submodule sync --recursive -- "${ghostty_submodule_path}"
  git -C "${repo_root}" submodule update --init --recursive -- "${ghostty_submodule_path}"

  if [ ! -f "${ghostty_dir}/build.zig" ]; then
    echo "error: missing ${ghostty_dir} after submodule update" >&2
    exit 1
  fi
}

# Repo-relative paths a patch touches. Parses the patch itself, not the tree, so
# it works even when the working tree is dirty.
ghostty_patch_files() {
  git -C "${ghostty_dir}" apply --numstat "$1" 2>/dev/null | awk '{ print $3 }'
}

# Append the local state of one patched file, as a diff, to a backup file.
# Fails when it could not be written.
save_ghostty_file() {
  local file="$1" backup="$2" status=0
  : >> "${backup}" || return 1
  if git -C "${ghostty_dir}" cat-file -e "HEAD:${file}" 2>/dev/null; then
    git -C "${ghostty_dir}" diff --no-ext-diff --no-color --binary HEAD -- "${file}" >> "${backup}"
  elif [ -e "${ghostty_dir}/${file}" ]; then
    # --no-index exits with 1 when the files differ, which they always do here.
    git -C "${ghostty_dir}" diff --no-ext-diff --no-color --binary --no-index -- /dev/null "${file}" >> "${backup}" || status=$?
    [ "${status}" -eq 1 ]
  fi
}

# Put one patched file back to the pinned SHA, or remove it when a patch added
# it. It can hold a local edit, so without a saved backup it stays as it is.
discard_ghostty_file() {
  local file="$1" backup="$2"
  if ! save_ghostty_file "${file}" "${backup}"; then
    echo "error: could not save ${file} to ${backup}, leaving it as it is." >&2
    return 1
  fi
  if git -C "${ghostty_dir}" cat-file -e "HEAD:${file}" 2>/dev/null; then
    git -C "${ghostty_dir}" checkout -- "${file}" 2>/dev/null || true
  else
    rm -f "${ghostty_dir}/${file}"
  fi
}

# Discard the state of every file the patches touch. All patches at once, because
# several of them touch the same file. Reads the file list line by line (bash 3.2
# compatible) so a path with spaces stays intact.
reset_ghostty_patch_files() {
  local patch f backup
  mkdir -p "${ghostty_build_root}"
  backup="${ghostty_build_root}/discarded-$(date +%Y%m%d-%H%M%S)-$$.patch"
  for patch in "${ghostty_patches_dir}"/*.patch; do
    [ -e "${patch}" ] || continue
    while IFS= read -r f; do
      [ -z "${f}" ] || discard_ghostty_file "${f}" "${backup}" || return 1
    done < <(ghostty_patch_files "${patch}")
  done
  if [ -s "${backup}" ]; then
    echo "warning: reset the patched files in ${ghostty_submodule_path}, the old state is in ${backup}" >&2
  else
    rm -f "${backup}"
  fi
}

# Apply the patches in name order. On a failure `failed_ghostty_patch` names the
# patch and the ones before it stay applied.
try_apply_ghostty_patches() {
  local patch
  for patch in "${ghostty_patches_dir}"/*.patch; do
    [ -e "${patch}" ] || continue
    failed_ghostty_patch="${patch}"
    git -C "${ghostty_dir}" apply "${patch}" 2>/dev/null || return 1
  done
}

# Apply our out-of-tree patches to the submodule working tree. Fails loudly if a
# patch no longer applies (e.g. after an upstream bump) so it's never silently
# skipped. The submodule's committed SHA is untouched; `revert_ghostty_patches`
# restores a pristine working tree on exit.
apply_ghostty_patches() {
  [ -d "${ghostty_patches_dir}" ] || return 0
  try_apply_ghostty_patches && return 0
  # Most likely a prior build was killed (SIGKILL / power loss) and left the tree
  # patched, wholly or in part. Start again from the pinned files before blaming
  # an upstream bump.
  reset_ghostty_patch_files || exit 1
  try_apply_ghostty_patches && return 0
  echo "error: ${failed_ghostty_patch} does not apply cleanly to ${ghostty_submodule_path}." >&2
  echo "       The submodule may have been bumped (refresh the patch), or a" >&2
  echo "       previous build left it dirty: git -C ${ghostty_submodule_path} checkout . && retry." >&2
  exit 1
}

# Undo the patches last to first: a later patch can touch the lines around an
# earlier one. If one does not reverse (e.g. a partially applied tree), reset the
# patched files instead, which also keeps `set -e` from aborting the trap.
revert_ghostty_patches() {
  [ -d "${ghostty_patches_dir}" ] || return 0
  local patch
  local patches=()
  for patch in "${ghostty_patches_dir}"/*.patch; do
    [ -e "${patch}" ] && patches=("${patch}" ${patches[@]+"${patches[@]}"})
  done
  for patch in ${patches[@]+"${patches[@]}"}; do
    if ! git -C "${ghostty_dir}" apply --reverse "${patch}" 2>/dev/null; then
      reset_ghostty_patch_files || true
      return 0
    fi
  done
}

ensure_ghostty_checkout

# Patch the pinned submodule in place for this build only, restoring it on exit
# so `git status` stays clean and the pin is never disturbed. Applied before the
# fingerprint so patched source is reflected in the rebuild trigger.
#
# Revert on signals too (not just EXIT): a cancelled Xcode build or Ctrl-C sends
# SIGINT/SIGTERM, which would otherwise skip the EXIT trap and leave the tree
# patched (dirty status + poisoned fingerprint). On signal we revert, clear the
# traps to avoid a double revert, and exit with the conventional 128+signal code.
revert_and_signal_exit() {
  revert_ghostty_patches
  trap - EXIT INT TERM
  case "$1" in
    TERM) exit 143 ;;
    *) exit 130 ;;
  esac
}
trap revert_ghostty_patches EXIT
trap 'revert_and_signal_exit INT' INT
trap 'revert_and_signal_exit TERM' TERM
apply_ghostty_patches

if [ "${1:-}" = "--print-fingerprint" ]; then
  print_fingerprint
  exit 0
fi

fingerprint="$(print_fingerprint)"

rm -rf "${ghostty_legacy_prefix_path}"
mkdir -p "${ghostty_build_root}" "${ghostty_legacy_prefix_path}"
ln -s "${ghostty_build_root}/share" "${ghostty_legacy_share_path}"

if [ -f "${ghostty_fingerprint_path}" ] &&
  [ -d "${xcframework_path}" ] &&
  [ -d "${ghostty_resources_path}" ] &&
  [ -d "${ghostty_terminfo_path}" ] &&
  [ "$(cat "${ghostty_fingerprint_path}")" = "${fingerprint}" ]; then
  exit 0
fi

rm -f "${ghostty_fingerprint_path}"
cd "${ghostty_dir}"
mise exec -- zig build -Doptimize=ReleaseFast -Demit-xcframework=true -Demit-macos-app=false -Dsentry=false --prefix "${ghostty_build_root}" --cache-dir "${ghostty_local_cache_dir}" --global-cache-dir "${ghostty_global_cache_dir}"
rsync -a --delete "${ghostty_dir}/macos/GhosttyKit.xcframework/" "${xcframework_path}/"
prepare_xcframework
printf '%s\n' "${fingerprint}" > "${ghostty_fingerprint_path}"
