#!/bin/bash
# Public-repository hygiene check (AC-H). Run on the branch you are about to push.
# Checks the working tree (tracked + untracked, not ignored) and every commit in BASE..HEAD.
# Exit 0 = pass, 1 = at least one check failed, 2 = could not run.
#
# usage: scripts/hygiene-check.sh [BASE]   (default BASE: origin/main)
#
# Output lists only check names, counts and repo-relative file names, never matched text.

set -u
cd "$(git rev-parse --show-toplevel)" || exit 2
BASE="${1:-origin/main}"
git rev-parse --verify --quiet "$BASE" >/dev/null || { echo "base $BASE not found (run git fetch)"; exit 2; }

FAILED=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILED=1; }

# Paths from Git are always read NUL separated (-z): Git then neither quotes nor escapes them, so names
# with non-ASCII characters, spaces or quotes are checked exactly as they are stored.
# Working-tree files, NUL separated.
worktree() { git ls-files -z -co --exclude-standard; }
# Working-tree files and every path that a commit in BASE..HEAD touches (merges against each parent),
# NUL separated.
all_paths() { worktree; git log -z -m --name-only --format= "$BASE..HEAD"; }
# True if path $1 matches extended regex $2 (matches_i: ignoring case).
matches() { [[ "$1" =~ $2 ]]; }
matches_i() { local rc; shopt -s nocasematch; [[ "$1" =~ $2 ]]; rc=$?; shopt -u nocasematch; return $rc; }
# Messages and author/committer lines of the commits to be pushed.
history_text() { git log --format=fuller "$BASE..HEAD"; }
# Every blob introduced by those commits ("<sha> <path>"), including binary files and
# file versions that a later commit changed or removed.
history_blobs() {
  git rev-list --objects "$BASE..HEAD" \
    | git cat-file --batch-check='%(objecttype) %(objectname) %(rest)' | awk '$1 == "blob" { print $2, $3 }'
}
# Number of history blobs (optionally only under path prefix $3) whose content matches.
# $1 = grep flags (e.g. "-E" or "-F -i"), $2 = pattern. Binary content is searched too.
history_blob_hits() {
  local n=0 sha path
  while read -r sha path; do
    [ -n "${3:-}" ] && [[ "$path" != "$3"* ]] && continue
    git cat-file blob "$sha" | grep -q -a $1 -- "$2" && n=$((n + 1))
  done < <(history_blobs)
  echo "$n"
}
# Files whose contents match (binary files included, as text).
files_matching() { worktree | xargs -0 grep -a -l -E -- "$1" 2>/dev/null; }
files_matching_fixed() { worktree | xargs -0 grep -a -l -F -i -- "$1" 2>/dev/null; }
count_lines() { if [ -z "$1" ]; then echo 0; else printf '%s\n' "$1" | wc -l | tr -d ' '; fi; }

echo "hygiene check: working tree + $(git rev-list --count "$BASE..HEAD") commit(s) in $BASE..HEAD"

# --- AC-H.1 local paths, user name, host name -------------------------------------------
# Bracketed letters keep these patterns from matching this script itself.
PATH_PATTERNS=('/Use[r]s/' '/hom[e]/[^/[:space:]]+/' '/priv[a]te/var/folders' '/priv[a]te/tmp/')
hits=""
for i in "${!PATH_PATTERNS[@]}"; do
  p="${PATH_PATTERNS[$i]}"
  f=$(files_matching "$p")
  [ -n "$f" ] && hits+="$f"$'\n'
  n=$(( $(history_text | grep -c -E -- "$p") + $(history_blob_hits "-E" "$p") ))
  [ "$n" -gt 0 ] && hits+="(history: $n commit message(s) or file version(s) match local-path pattern $((i + 1)))"$'\n'
done
IDENTITIES=("$(id -un)" "$(hostname -s 2>/dev/null)")
if command -v scutil >/dev/null; then
  IDENTITIES+=("$(scutil --get LocalHostName 2>/dev/null)" "$(scutil --get ComputerName 2>/dev/null)")
fi
for value in "${IDENTITIES[@]}"; do
  [ ${#value} -lt 3 ] && continue
  f=$(files_matching_fixed "$value")
  [ -n "$f" ] && hits+="$f (local user/host name)"$'\n'
  n=$(( $(history_text | grep -c -F -i -- "$value") + $(history_blob_hits "-F -i" "$value") ))
  [ "$n" -gt 0 ] && hits+="(history: $n commit message(s) or file version(s) contain the local user/host name)"$'\n'
done
hits=$(printf '%s' "$hits" | sed '/^$/d' | sort -u)
if [ -z "$hits" ]; then pass "AC-H.1 no local paths, user name or host name"; else
  fail "AC-H.1 local paths / user name / host name found:"; printf '%s\n' "$hits" | sed 's/^/      /'; fi

# --- AC-H.2 session data ----------------------------------------------------------------
FIXTURES="Tests/MonitorCoreTests/Fixtures/"
RAW_EXT='\.(jsonl|db|sqlite|pb|pbtxt|log)$'
raw=""
while IFS= read -r -d '' path; do
  matches "$path" "$RAW_EXT" && [[ "$path" != "$FIXTURES"* ]] && raw+="$path"$'\n'
done < <(all_paths)
raw=$(printf '%s' "$raw" | sort -u)
if [ -z "$raw" ]; then pass "AC-H.2a no session-data files outside $FIXTURES"; else
  fail "AC-H.2a session-data files outside $FIXTURES:"; printf '%s\n' "$raw" | sed 's/^/      /'; fi

if swift scripts/gen-fixtures.swift >/dev/null 2>&1 \
   && git diff --quiet -- "$FIXTURES" \
   && [ -z "$(git status --porcelain -- "$FIXTURES")" ]; then
  pass "AC-H.2b fixtures are reproduced byte-for-byte by scripts/gen-fixtures.swift"
else
  fail "AC-H.2b regenerating fixtures changed files:"; git status --porcelain -- "$FIXTURES" | sed 's/^/      /'
fi

UUID_RE='[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
uuids=$(grep -r -c -E -- "$UUID_RE" docs/probe-logs 2>/dev/null | grep -v ':0$')
n=$(history_blob_hits "-E" "$UUID_RE" "docs/probe-logs/")
[ "$n" -gt 0 ] && uuids+=$'\n'"(history: $n file version(s) under docs/probe-logs)"
uuids=$(printf '%s' "$uuids" | sed '/^$/d')
if [ -z "$uuids" ]; then pass "AC-H.2c no UUIDs in docs/probe-logs (working tree and history)"; else
  fail "AC-H.2c UUIDs in docs/probe-logs:"; printf '%s\n' "$uuids" | sed 's/^/      /'; fi

# --- AC-H.3 images and videos -----------------------------------------------------------
IMG_EXT='\.(png|jpe?g|gif|webp|heic|heif|tiff?|bmp|svg|ico)$'
VID_EXT='\.(mp4|mov|m4v|webm|avi|mkv)$'
# True if stdin (a MANIFEST.txt) has the line "<sha256>  <path>" or "<sha256> *<path>". The path is
# passed through the environment, so awk compares it byte for byte without interpreting escapes.
listed() { S="$1" P="$2" awk '$0 == ENVIRON["S"] "  " ENVIRON["P"] || $0 == ENVIRON["S"] " *" ENVIRON["P"] { found = 1 } END { exit !found }'; }
bad_images=""
image_count=0
while IFS= read -r -d '' img; do
  matches_i "$img" "$IMG_EXT" || continue
  image_count=$((image_count + 1))
  sum=$(shasum -a 256 < "$img" | awk '{print $1}')
  listed "$sum" "$img" < docs/assets/MANIFEST.txt 2>/dev/null || bad_images+="$img"$'\n'
done < <(worktree)
# Every image version that a commit in BASE..HEAD adds or changes stays public through the history,
# even if a later commit replaces or removes it. Each such version must be listed with its sha256 in
# docs/assets/MANIFEST.txt as of that same commit.
for commit in $(git rev-list "$BASE..HEAD"); do
  while IFS= read -r -d '' img; do
    matches_i "$img" "$IMG_EXT" || continue
    sum=$(git cat-file blob "$commit:$img" | shasum -a 256 | awk '{print $1}')
    git cat-file blob "$commit:docs/assets/MANIFEST.txt" 2>/dev/null | listed "$sum" "$img" \
      || bad_images+="$img (version in commit $(git rev-parse --short "$commit"))"$'\n'
  done < <(git diff-tree -z -m -r --root --no-commit-id --name-only --diff-filter=ACMRT "$commit")
done
bad_images=$(printf '%s' "$bad_images" | sort -u)
if [ -z "$bad_images" ]; then pass "AC-H.3a $image_count image(s), all listed in docs/assets/MANIFEST.txt with matching sha256"; else
  fail "AC-H.3a images missing from docs/assets/MANIFEST.txt or with a different sha256:"; printf '%s\n' "$bad_images" | sed 's/^/      /'; fi
videos=""
while IFS= read -r -d '' path; do
  matches_i "$path" "$VID_EXT" && videos+="$path"$'\n'
done < <(all_paths)
videos=$(printf '%s' "$videos" | sort -u)
if [ -z "$videos" ]; then pass "AC-H.3b no video files"; else fail "AC-H.3b video files:"; printf '%s\n' "$videos" | sed 's/^/      /'; fi

# --- AC-H.4 secrets and e-mail addresses ------------------------------------------------
if ! command -v gitleaks >/dev/null; then
  fail "AC-H.4a gitleaks is not installed (required; install it, do not skip)"
else
  echo "      gitleaks $(gitleaks version)"
  export_dir=$(mktemp -d)
  trap 'rm -rf "$export_dir"' EXIT
  worktree | tar --null -T - -cf - | tar -xf - -C "$export_dir"
  gitleaks dir "$export_dir" --no-banner --redact --log-level error --exit-code 1 >/dev/null 2>&1
  dir_rc=$?
  gitleaks git . --no-banner --redact --log-level error --exit-code 1 >/dev/null 2>&1
  git_rc=$?
  if [ $dir_rc -eq 0 ] && [ $git_rc -eq 0 ]; then pass "AC-H.4a gitleaks: 0 findings in the working tree and in the full history"
  else fail "AC-H.4a gitleaks reported findings or failed (working tree exit $dir_rc, history exit $git_rc); rerun gitleaks with --redact -v to inspect"; fi
fi

EMAIL_RE='[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
ALLOWED='^(noreply@anthropic\.com|[A-Za-z0-9._%+-]+@users\.noreply\.github\.com)$'
emails=$( { worktree | xargs -0 grep -a -h -o -E -- "$EMAIL_RE" 2>/dev/null
            history_text | grep -o -E -- "$EMAIL_RE"
            history_blobs | while read -r sha path; do git cat-file blob "$sha" | grep -a -o -E -- "$EMAIL_RE"; done
          } | sort -u | grep -v -E "$ALLOWED")
if [ -z "$emails" ]; then pass "AC-H.4b no e-mail addresses other than the allowed no-reply ones"; else
  fail "AC-H.4b $(count_lines "$emails") disallowed e-mail address(es) found"
  worktree | xargs -0 grep -a -l -E -- "$EMAIL_RE" 2>/dev/null | while read -r f; do
    grep -a -o -E -- "$EMAIL_RE" "$f" | grep -q -v -E "$ALLOWED" && echo "      $f"
  done
fi

bad_ids=$(git log --format='%ae%n%ce' "$BASE..HEAD" | sort -u | grep -v -E '@users\.noreply\.github\.com$')
if [ -z "$bad_ids" ]; then pass "AC-H.4c every author and committer e-mail in $BASE..HEAD is a GitHub no-reply address"; else
  fail "AC-H.4c $(count_lines "$bad_ids") author/committer e-mail(s) are not GitHub no-reply addresses"; fi

echo
if [ $FAILED -eq 0 ]; then echo "RESULT: PASS"; exit 0; else echo "RESULT: FAIL"; exit 1; fi
