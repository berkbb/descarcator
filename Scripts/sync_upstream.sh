#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# Yalnızca geliştirici içindir: izlenen kod tabanlarını (pelican-down ve prism-download-manager, GitHub) takip eder;
# Descarcator.app'e hiç girmez. Komutlar için --help. macOS /bin/bash 3.2 ile çalışır.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ALL_KEYS="pelicandown prism"
# Seçilen proje: select_repo doldurur.
UP_KEY=""
UP_LABEL=""
UP_DIR=""
UP_URL=""
UP_BRANCH=""
# Descarcator için değişiklikleri incelenmiş son upstream commit'lerinin izlenen kaydı (docs/upstream-references.md).
LEDGER_FILE="$ROOT_DIR/docs/upstream-ledger.json"
# Kısmi klon commit geçmişinin tamamını tutar ("incelenmedi" listesi tam olur); eski dosya içerikleri gerektiğinde gelir.
CLONE_FILTER="blob:none"

MODE=""
TARGET_REPO="all"
TARGET_REF=""
MARK_COMMIT=""

usage() {
  cat <<'EOF'
Usage: ./Scripts/sync_upstream.sh <command>      (repo: pelicandown | prism; "all" where allowed)

  --check [all|repo]           Fetch and list every upstream commit after the last reviewed commit recorded in
                               docs/upstream-ledger.json, without changing any file. Missing local copies are
                               downloaded first.
  --pull [all|repo]            Same list, then update the local copies to the upstream branch.
  --pull <repo> <tag|sha>      Same for one project at a tag or commit.
  --mark-reviewed <repo> <sha> Record that the project is reviewed up to <sha> (use the "Full tip" printed by
                               --check). The commit must follow the previous one and be on the upstream branch.
  --clean [all|repo]           Delete the local copies to free disk space; --check downloads them again.
EOF
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check|--clean)
      MODE="${1#--}"
      if [[ $# -gt 1 && "$2" =~ ^(all|pelicandown|prism)$ ]]; then
        TARGET_REPO="$2"
        shift
      fi
      ;;
    --pull)
      MODE="pull"
      if [[ $# -gt 1 && "$2" =~ ^(all|pelicandown|prism)$ ]]; then
        TARGET_REPO="$2"
        shift
        if [[ $# -gt 1 && ! "$2" =~ ^- ]]; then
          TARGET_REF="$2"
          shift
        fi
      elif [[ $# -gt 1 && ! "$2" =~ ^- ]]; then
        die "--pull $2: name the project first (--pull pelicandown $2 or --pull prism $2)."
      fi
      [[ -z "$TARGET_REF" || "$TARGET_REPO" != "all" ]] || die "--pull all <ref>: a tag or commit belongs to one project; name it."
      ;;
    --mark-reviewed)
      MODE="mark"
      [[ $# -gt 2 && "$2" =~ ^(pelicandown|prism)$ && ! "$3" =~ ^- ]] \
        || die "--mark-reviewed needs a project and a commit: --mark-reviewed prism <sha>."
      TARGET_REPO="$2"
      MARK_COMMIT="$3"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done
[[ -n "$MODE" ]] || { usage >&2; exit 2; }

select_repo() {
  UP_KEY="$1"
  case "$1" in
    pelicandown)
      UP_LABEL="Pelican Down"
      UP_DIR="$ROOT_DIR/pelican-down-main"
      UP_URL="https://github.com/myominnoo/pelican-down.git"
      UP_BRANCH="main"
      ;;
    prism)
      UP_LABEL="Prism Download Manager"
      UP_DIR="$ROOT_DIR/prism-download-manager-main"
      UP_URL="https://github.com/FortoGraphy/prism-download-manager.git"
      UP_BRANCH="main"
      ;;
    *)
      die "unknown project: $1"
      ;;
  esac
}

selected_repos() { if [[ "$TARGET_REPO" == "all" ]]; then echo "$ALL_KEYS"; else echo "$TARGET_REPO"; fi; }

# --- Kayıt --------------------------------------------------------------------------------------------------

# Eksik ya da okunamayan kayıt "hiç incelenmedi" gibi görünür ve değişiklikleri gizlerdi; betiği durdurur.
require_ledger() {
  [[ -f "$LEDGER_FILE" ]] || die "$LEDGER_FILE is missing; restore it with git checkout -- docs/upstream-ledger.json."
  /usr/bin/plutil -convert xml1 -o /dev/null "$LEDGER_FILE" 2>/dev/null \
    || die "$LEDGER_FILE is not valid JSON (merge conflict?); fix it before running this script."
  local key field
  for key in $ALL_KEYS; do
    for field in branch lastReviewedCommit lastReviewedDate; do
      /usr/bin/plutil -extract "$key.$field" raw -o /dev/null "$LEDGER_FILE" 2>/dev/null \
        || die "$LEDGER_FILE has no $key.$field."
    done
  done
}

ledger_field() {
  /usr/bin/plutil -extract "$1.$2" raw -o - "$LEDGER_FILE"
}

ledger_get() {
  ledger_field "$UP_KEY" "$1"
}

# Kaydın tamamı yeniden yazılır: düzeni ve anahtar sırası güncellemeler arasında değişmez. Seçili projenin yeni
# değerleri verilir; ötekilerinki dosyadan okunur.
ledger_write() {
  local commit="$1" date="$2"
  local tmp="$LEDGER_FILE.tmp" key sep="" b c d
  {
    echo "{"
    for key in $ALL_KEYS; do
      b="$(ledger_field "$key" branch)"
      c="$(ledger_field "$key" lastReviewedCommit)"
      d="$(ledger_field "$key" lastReviewedDate)"
      if [[ "$key" == "$UP_KEY" ]]; then b="$UP_BRANCH"; c="$commit"; d="$date"; fi
      printf '%s  "%s" : {\n    "branch" : "%s",\n    "lastReviewedCommit" : "%s",\n    "lastReviewedDate" : "%s"\n  }' \
        "$sep" "$key" "$b" "$c" "$d"
      sep=$',\n'
    done
    printf '\n}\n'
  } > "$tmp"
  mv "$tmp" "$LEDGER_FILE"
}

# --- Yerel kopya --------------------------------------------------------------------------------------------

prepare_repo() {
  if [[ ! -d "$UP_DIR" ]]; then
    echo "Cloning $UP_LABEL from $UP_URL ($UP_BRANCH, --filter=$CLONE_FILTER)..."
    git clone -q --filter="$CLONE_FILTER" --single-branch --branch "$UP_BRANCH" "$UP_URL" "$UP_DIR"
  elif [[ ! -d "$UP_DIR/.git" ]]; then
    die "$UP_DIR exists but is not a git clone; delete it and run --check $UP_KEY."
  fi
  [[ "$(git -C "$UP_DIR" remote get-url origin 2>/dev/null || true)" == "$UP_URL" ]] \
    || die "$UP_DIR does not point at $UP_URL; delete it and run --check $UP_KEY."
}

fetch_branch() {
  git -C "$UP_DIR" fetch -q origin "+refs/heads/$UP_BRANCH:refs/remotes/origin/$UP_BRANCH"
}

# --- İnceleme listesi ---------------------------------------------------------------------------------------

review_base() {
  local reviewed
  reviewed="$(ledger_get lastReviewedCommit)"
  [[ -n "$reviewed" ]] || die "$LEDGER_FILE has an empty $UP_KEY.lastReviewedCommit; restore it from git."
  git -C "$UP_DIR" cat-file -e "${reviewed}^{commit}" 2>/dev/null \
    || die "the last reviewed commit ${reviewed:0:10} is not in $UP_DIR; run --clean $UP_KEY and then --check $UP_KEY."
  echo "$reviewed"
}

# İnceleme tabanından <target>'a kadar her upstream commit'ini, hiçbir dosyayı değiştirmeden listeler.
show_incoming() {
  local target="$1" target_name="$2"
  local base count merges
  base="$(review_base)"

  if ! git -C "$UP_DIR" merge-base --is-ancestor "$base" "$target"; then
    echo "WARNING: the reviewed commit ${base:0:10} is not an ancestor of $target_name; upstream history was" \
      "rewritten or the ref is older. Listing what $target_name has that the reviewed commit does not." >&2
  fi
  count="$(git -C "$UP_DIR" rev-list --count "$base..$target")"
  merges="$(git -C "$UP_DIR" rev-list --count --merges "$base..$target")"
  echo "== $UP_LABEL: $count upstream commit(s) not reviewed yet ($merges merges)" \
    "since $(git -C "$UP_DIR" log -1 --format='%h (%cs)' "$base");" \
    "fetched tip $target_name = $(git -C "$UP_DIR" log -1 --format='%h (%cs)' "$target")"
  echo "   Full tip for --mark-reviewed: $(git -C "$UP_DIR" rev-parse "$target")"
  if [[ "$(git -C "$UP_DIR" rev-parse HEAD)" != "$(git -C "$UP_DIR" rev-parse "$base")" ]]; then
    echo "   Local copy is at $(git -C "$UP_DIR" log -1 --format='%h (%cs)' HEAD)."
  fi
  [[ "$count" -gt 0 ]] || return 0

  git -C "$UP_DIR" diff --shortstat "$base" "$target"
  echo "-- Changed areas:"
  git -C "$UP_DIR" diff --name-only "$base" "$target" \
    | awk -F/ '{ if (NF > 2 && ($1 == "src" || $1 == "crates" || $1 == "app")) print $1 "/" $2; else print $1 }' \
    | sort | uniq -c | sort -rn | head -n 20 || true
  echo "-- All $count commits, oldest first (merges also show the merged title):"
  git -C "$UP_DIR" log --reverse --format='%h%x1f%cs%x1f%s%x1f%b%x1e' "$base..$target" \
    | awk 'BEGIN { RS = "\036"; FS = "\037" }
           NF >= 3 {
             sub(/^\n+/, "", $1)
             title = ""
             if ($3 ~ /^Merge / && $4 != "") {
               n = split($4, lines, "\n")
               for (i = 1; i <= n; i++) if (lines[i] != "") { title = "  [" lines[i] "]"; break }
             }
             print $1 " " $2 " " $3 title
           }'
}

# --- Komutlar -----------------------------------------------------------------------------------------------

mark_reviewed() {
  local commit="$1"
  local sha date old
  [[ -d "$UP_DIR/.git" ]] || die "$UP_DIR is not downloaded; run --check $UP_KEY first and review its list."
  git -C "$UP_DIR" rev-parse --verify -q "refs/remotes/origin/$UP_BRANCH" >/dev/null \
    || die "no fetched origin/$UP_BRANCH in $UP_DIR; run --check $UP_KEY."
  sha="$(git -C "$UP_DIR" rev-parse --verify -q "${commit}^{commit}")" || die "unknown commit for $UP_KEY: $commit"
  git -C "$UP_DIR" merge-base --is-ancestor "$sha" "origin/$UP_BRANCH" || die "$commit is not on upstream $UP_BRANCH."
  old="$(ledger_get lastReviewedCommit)"
  if [[ -n "$old" ]]; then
    git -C "$UP_DIR" merge-base --is-ancestor "$old" "$sha" \
      || die "$commit does not follow the last reviewed commit ${old:0:10}."
  fi
  date="$(git -C "$UP_DIR" log -1 --format=%cs "$sha")"
  ledger_write "$sha" "$date"
  echo "$UP_LABEL reviewed up to $(git -C "$UP_DIR" log -1 --format='%h (%cs) %s' "$sha")"
}

pull_repo() {
  local ref="$1"
  local target target_name prev
  [[ -z "$(git -C "$UP_DIR" status --porcelain)" ]] \
    || die "$UP_DIR has local changes (git -C $UP_DIR status); run --clean $UP_KEY to start over."

  echo "Fetching $UP_LABEL ($ref)..."
  fetch_branch
  if [[ "$ref" == "$UP_BRANCH" ]]; then
    target="origin/$UP_BRANCH"; target_name="origin/$UP_BRANCH"
  else
    git -C "$UP_DIR" fetch -q origin "$ref" || die "upstream $UP_LABEL has no ref $ref."
    target="$(git -C "$UP_DIR" rev-parse 'FETCH_HEAD^{commit}')"; target_name="$ref"
  fi
  show_incoming "$target" "$target_name"

  prev="$(git -C "$UP_DIR" rev-parse --short HEAD)"
  if [[ "$ref" == "$UP_BRANCH" ]]; then
    git -C "$UP_DIR" merge-base --is-ancestor HEAD "$target" \
      || die "$UP_DIR is not behind origin/$UP_BRANCH; run --clean $UP_KEY and --pull $UP_KEY."
    git -C "$UP_DIR" checkout -q -B "$UP_BRANCH" "$target"
  else
    git -C "$UP_DIR" checkout -q --detach "$target"
  fi
  echo "$UP_LABEL local copy: $prev -> $(git -C "$UP_DIR" rev-parse --short HEAD)"
}

clean_repo() {
  local size
  if [[ -d "$UP_DIR" ]]; then
    size="$(du -sh "$UP_DIR" | cut -f1)"
    rm -rf "$UP_DIR"
    echo "Deleted $UP_DIR ($size); --check downloads it again."
  fi
}

require_ledger

case "$MODE" in
  clean)
    for key in $(selected_repos); do select_repo "$key"; clean_repo; done
    ;;
  mark)
    select_repo "$TARGET_REPO"
    mark_reviewed "$MARK_COMMIT"
    ;;
  check)
    for key in $(selected_repos); do
      select_repo "$key"
      prepare_repo
      fetch_branch
      show_incoming "origin/$UP_BRANCH" "origin/$UP_BRANCH"
    done
    ;;
  pull)
    for key in $(selected_repos); do
      select_repo "$key"
      prepare_repo
      pull_repo "${TARGET_REF:-$UP_BRANCH}"
    done
    ;;
esac
