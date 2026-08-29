#!/usr/bin/env bash

set -euo pipefail

umask 077

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OLD_ROOT="${ROOT_DIR}/../.codex-profiles"
NEW_ROOT="${HOME}/.codex-profiles"
STAGING_DIR=""

cleanup() {
  if [[ -n "${STAGING_DIR}" && -d "${STAGING_DIR}" ]]; then
    rm -rf -- "${STAGING_DIR}"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ -L "${OLD_ROOT}" ]]; then
  echo "Refusing to migrate from a symlinked legacy root: ${OLD_ROOT}" >&2
  exit 1
fi

if [[ -L "${NEW_ROOT}" ]]; then
  echo "Refusing to migrate into a symlinked profiles root: ${NEW_ROOT}" >&2
  exit 1
fi

install -d -m 700 "${NEW_ROOT}"

if [[ -d "${OLD_ROOT}" ]]; then
  shopt -s nullglob
  for profile_dir in "${OLD_ROOT}"/*; do
    [[ -d "${profile_dir}" && ! -L "${profile_dir}" ]] || continue
    name="$(basename "${profile_dir}")"

    if [[ "${name}" == "." || "${name}" == ".." || ! "${name}" =~ ^[a-z0-9][a-z0-9._-]{0,63}$ ]]; then
      echo "Skipped unsafe profile name: ${name}" >&2
      continue
    fi

    if [[ -n "$(find -P "${profile_dir}" -type l -print -quit)" ]]; then
      echo "Skipped ${name}: profile contains symbolic links" >&2
      continue
    fi

    dst="${NEW_ROOT}/${name}"
    if [[ -e "${dst}" || -L "${dst}" ]]; then
      echo "Skipped existing ${name}"
      continue
    fi

    STAGING_DIR="$(mktemp -d "${NEW_ROOT}/.${name}.migrating.XXXXXX")"
    if ! cp -R "${profile_dir}/." "${STAGING_DIR}/"; then
      echo "Failed to copy ${name}" >&2
      exit 1
    fi

    if [[ -n "$(find -P "${STAGING_DIR}" -type l -print -quit)" ]]; then
      echo "Failed to migrate ${name}: copied profile contains symbolic links" >&2
      exit 1
    fi

    chmod -R go-rwx "${STAGING_DIR}"

    if [[ -e "${dst}" || -L "${dst}" ]]; then
      rm -rf -- "${STAGING_DIR}"
      STAGING_DIR=""
      echo "Skipped existing ${name}"
      continue
    fi

    mv "${STAGING_DIR}" "${dst}"
    STAGING_DIR=""
    echo "Migrated ${name}"
  done
else
  echo "No legacy repo-local profile directory found."
fi
