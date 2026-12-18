# Portable quiet SHA-256 verification for the model tooling (source this).
#
# GNU coreutils `sha256sum --check --status` is the reference behaviour.
# macOS ships a Darwin `sha256sum` that accepts `--check` but not
# `--status`, so probe once and fall back to `shasum -a 256`, which
# supports the same flags. Reads "hash  file" lines on stdin; silent on
# success, non-zero exit on any mismatch or tool failure.

if printf '' | sha256sum --check --status >/dev/null 2>&1; then
  sha256_verify() { sha256sum --check --status; }
elif command -v shasum >/dev/null 2>&1; then
  sha256_verify() { shasum -a 256 --check --status; }
else
  echo "sha256sum or shasum is required" >&2
  exit 1
fi