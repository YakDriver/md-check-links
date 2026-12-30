#!/usr/bin/env bash

# Runs markdown-link-check over the selected Markdown files and fails when any check fails.
#
# Exit codes:
#   0   every link is alive, or no file matched
#   2   bad input or missing checker
#   113 markdown-link-check reported dead links or failed

set -euo pipefail

export UV_THREADPOOL_SIZE="${UV_THREADPOOL_SIZE:-128}"

# Files per markdown-link-check process. One process per file costs a Node.js start each time.
BATCH_SIZE="${MLC_BATCH_SIZE:-100}"

QUIET=no
VERBOSE=no
CONFIG=mlc_config.json
DIRECTORY=.
DEPTH=-1
MODIFIED=no
BRANCH=main
PREFIX=""
EXTENSION=".md"
FILE=""

die () {
   echo "ERROR [✖] $*" >&2
   exit 2
}

if [[ "${1:-}" == -* ]]; then
   OPTIONS=q:v:c:d:t:m:b:p:f:e:
   LONGOPTS=quiet:,verbose:,config:,directory:,depth:,modified:,branch:,prefix:,file:,extension:

   PARSED=$(getopt --options="$OPTIONS" --longoptions="$LONGOPTS" --name "$0" -- "$@") || exit 2
   eval set -- "$PARSED"

   while true; do
      case "$1" in
         -q|--quiet)     QUIET="$2";     shift 2 ;;
         -v|--verbose)   VERBOSE="$2";   shift 2 ;;
         -c|--config)    CONFIG="$2";    shift 2 ;;
         -d|--directory) DIRECTORY="$2"; shift 2 ;;
         -t|--depth)     DEPTH="$2";     shift 2 ;;
         -m|--modified)  MODIFIED="$2";  shift 2 ;;
         -b|--branch)    BRANCH="$2";    shift 2 ;;
         -p|--prefix)    PREFIX="$2";    shift 2 ;;
         -f|--file)      FILE="$2";      shift 2 ;;
         -e|--extension) EXTENSION="$2"; shift 2 ;;
         --)             shift; break ;;
         *)              die "Unrecognized option: $1" ;;
      esac
   done
   if [ "$#" -gt 0 ]; then
      die "Unexpected arguments: $*"
   fi
else
   # Positional arguments, in the order action.yml passes them.
   QUIET="${1:-$QUIET}"
   VERBOSE="${2:-$VERBOSE}"
   CONFIG="${3:-$CONFIG}"
   DIRECTORY="${4:-$DIRECTORY}"
   DEPTH="${5:-$DEPTH}"
   MODIFIED="${6:-$MODIFIED}"
   BRANCH="${7:-$BRANCH}"
   PREFIX="${8:-}"
   EXTENSION="${9:-$EXTENSION}"
   FILE="${10:-}"
fi

EXTENSION="${EXTENSION:-.md}"
DIRECTORY="${DIRECTORY:-.}"
DEPTH="${DEPTH:--1}"

if ! [[ "$DEPTH" =~ ^-?[0-9]+$ ]]; then
   die "depth must be an integer, got: $DEPTH"
fi

# An earlier image silently passed every check because markdown-link-check wasn't on PATH. Fail instead.
if ! MLC_BIN=$(command -v markdown-link-check); then
   die "markdown-link-check is not on PATH ($PATH)"
fi

echo "::group::md-check-links settings"
echo "markdown-link-check: $MLC_BIN $("$MLC_BIN" --version 2>/dev/null)"
echo "node: $(node --version)"
echo "QUIET: ${QUIET}"
echo "VERBOSE: ${VERBOSE}"
echo "CONFIG: ${CONFIG}"
echo "DIRECTORY: ${DIRECTORY}"
echo "DEPTH: ${DEPTH}"
echo "MODIFIED: ${MODIFIED}"
echo "BRANCH: ${BRANCH}"
echo "PREFIX: ${PREFIX}"
echo "EXTENSION: ${EXTENSION}"
echo "FILE: ${FILE}"
echo "::endgroup::"

MLC_ARGS=()
if [ -f "$CONFIG" ]; then
   echo "Using markdown-link-check configuration file: $CONFIG"
   MLC_ARGS+=(--config "$CONFIG")
else
   echo "Cannot find $CONFIG"
   echo "NOTE: See https://github.com/tcort/markdown-link-check#config-file-format to know more about"
   echo "customizing markdown-link-check by using a configuration file."
fi
if [ "$QUIET" = "yes" ]; then
   MLC_ARGS+=(-q)
fi
if [ "$VERBOSE" = "yes" ]; then
   MLC_ARGS+=(-v)
fi

IFS=', ' read -r -a DIRS <<< "$DIRECTORY"
for dir in "${DIRS[@]}"; do
   [ -d "$dir" ] || die "Can't find the directory: $dir"
done

EXTRA_FILES=()
if [ -n "$FILE" ]; then
   IFS=', ' read -r -a EXTRA_FILES <<< "$FILE"
   for f in "${EXTRA_FILES[@]}"; do
      [ -f "$f" ] || die "Can't find the file: $f"
   done
fi

FILES=()

if [ "$MODIFIED" = "yes" ]; then
   git config --global --add safe.directory '*'
   git fetch origin "${BRANCH}" --depth=1 > /dev/null
   BASE_HASH=$(git rev-parse "origin/${BRANCH}")

   while IFS= read -r -d '' path; do
      if [ "${path##*.}" = "${EXTENSION#.}" ]; then
         FILES+=("$path")
      fi
   done < <(git diff -z --name-only --diff-filter=AM "$BASE_HASH" -- "${DIRS[@]}")
else
   DEPTH_ARGS=()
   if [ "$DEPTH" -ne -1 ]; then
      DEPTH_ARGS=(-maxdepth "$DEPTH")
   fi

   while IFS= read -r -d '' path; do
      FILES+=("$path")
   done < <(find "${DIRS[@]}" "${DEPTH_ARGS[@]}" -type f -name "${PREFIX}*${EXTENSION}" -not -path '*/node_modules/*' -print0)
fi

# Additional files are checked wherever they are, not only inside the directories.
for f in "${EXTRA_FILES[@]}"; do
   FILES+=("$f")
done

OUTPUT=$(mktemp)
trap 'rm -f "$OUTPUT"' EXIT

write_output () {
   if [ -n "${GITHUB_OUTPUT:-}" ]; then
      local delimiter
      delimiter="MLC_$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
      {
         echo "mlc_output<<${delimiter}"
         cat
         echo "${delimiter}"
      } >> "$GITHUB_OUTPUT"
   fi
}

banner () {
   echo "=========================> MARKDOWN LINK CHECK <========================="
}

if [ "${#FILES[@]}" -eq 0 ]; then
   banner
   echo "No files matched. Nothing to check."
   echo "No files matched." | write_output
   exit 0
fi

echo "Checking ${#FILES[@]} file(s) with: markdown-link-check ${MLC_ARGS[*]}"

FAILED=0
for ((i = 0; i < ${#FILES[@]}; i += BATCH_SIZE)); do
   if ! "$MLC_BIN" "${MLC_ARGS[@]}" "${FILES[@]:i:BATCH_SIZE}" >> "$OUTPUT" 2>&1; then
      FAILED=1
   fi
done

# markdown-link-check exits non-zero on dead links. The marker check also catches older versions that didn't.
if grep -q "ERROR:" "$OUTPUT"; then
   FAILED=1
fi

banner
if [ "$FAILED" -ne 0 ]; then
   cat "$OUTPUT"
   echo
   echo "[✖] markdown-link-check failed for at least one of ${#FILES[@]} file(s)."
   echo "========================================================================="
   write_output < "$OUTPUT"
   exit 113
fi

echo
echo "[✔] All links are good! Checked ${#FILES[@]} file(s)."
echo
echo "========================================================================="
echo "[✔] All links are good!" | write_output
