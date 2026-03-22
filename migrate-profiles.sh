#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OLD_ROOT="${ROOT_DIR}/../.codex-profiles"
NEW_ROOT="${HOME}/.codex-profiles"

mkdir -p "${NEW_ROOT}"

if [[ -d "${OLD_ROOT}" ]]; then
  for profile_dir in "${OLD_ROOT}"/*; do
    [[ -d "${profile_dir}" ]] || continue
    name="$(basename "${profile_dir}")"
    dst="${NEW_ROOT}/${name}"
    if [[ ! -e "${dst}" ]]; then
      cp -R "${profile_dir}" "${dst}"
      echo "Migrated ${name}"
    else
      echo "Skipped existing ${name}"
    fi
  done
else
  echo "No legacy repo-local profile directory found."
fi
