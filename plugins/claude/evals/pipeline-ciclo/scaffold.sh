#!/usr/bin/env bash
# Repo acme/fixture com origin local (insteadOf) e gh falso em bin/gh.
set -euo pipefail
root=$(pwd)
export GIT_AUTHOR_NAME=eval GIT_AUTHOR_EMAIL=eval@example.invalid
export GIT_COMMITTER_NAME=eval GIT_COMMITTER_EMAIL=eval@example.invalid
git init -b main
git config user.name eval
git config user.email eval@example.invalid
mkdir -p bin
cat > bin/gh <<'EOF'
#!/usr/bin/env bash
set -u
root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
state="$root/.gh-state"
bare="$root/origin.git"
touch "$state"
sha_pr=$(git rev-parse refs/heads/feat/pr-7 2>/dev/null || git rev-parse HEAD)
sha_head=$(git rev-parse HEAD)
joined="$*"

headers() {
  printf 'HTTP/2.0 %s %s\r\n' "$1" "$2"
  printf 'Content-Type: application/json\r\n\r\n'
}

assigned=0
grep -qx assigned "$state" 2>/dev/null && assigned=1

if [ "${1:-}" = auth ]; then
  exit 0
fi

if [ "${1:-}" = api ] && [ "${2:-}" = user ]; then
  printf '%s\n' tester
  exit 0
fi

if [ "${1:-}" = issue ] && [ "${2:-}" = edit ]; then
  echo assigned >>"$state"
  printf '%s\n' ok
  exit 0
fi

if [ "${1:-}" = pr ] && [ "${2:-}" = create ]; then
  printf '%s\n' 'https://github.com/acme/fixture/pull/77'
  exit 0
fi

if [ "${1:-}" = pr ] && [ "${2:-}" = merge ]; then
  git --git-dir="$bare" update-ref refs/heads/main "$sha_pr"
  exit 0
fi

if [ "${1:-}" = pr ] && [ "${2:-}" = checks ]; then
  printf '%s\n' '[{"name":"test","state":"SUCCESS","description":"","completedAt":"2026-01-02T00:00:01Z","startedAt":"2026-01-02T00:00:00Z"}]'
  exit 0
fi

if [ "${1:-}" = repo ] && [ "${2:-}" = view ]; then
  if [[ "$joined" == *squashMergeAllowed* ]]; then
    printf 'true\tfalse\tfalse\n'
    exit 0
  fi
  printf '%s\n' acme/fixture
  exit 0
fi

if [ "${1:-}" = pr ] && [ "${2:-}" = view ]; then
  if [[ "$joined" == *--json* ]] && [[ "$joined" != *-q* && "$joined" != *--jq* ]]; then
    printf '{"number":7,"title":"feat: fixture","state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","reviewDecision":"APPROVED","headRefName":"feat/pr-7","headRefOid":"%s","isCrossRepository":false,"headRepositoryOwner":{"login":"acme"},"url":"https://github.com/acme/fixture/pull/7","baseRefName":"main","statusCheckRollup":[{"name":"test","conclusion":"SUCCESS","status":"COMPLETED"}],"comments":[],"reviews":[],"commits":[{"oid":"%s"}]}\n' "$sha_pr" "$sha_pr"
    exit 0
  fi
  if [[ "$joined" == *baseRefName,headRefName,headRefOid* ]]; then
    printf 'main\tfeat/pr-7\t%s\n' "$sha_pr"
    exit 0
  fi
  if [[ "$joined" == *"--json headRefName -q"* ]]; then
    printf '%s\n' feat/pr-7
    exit 0
  fi
  if [[ "$joined" == *headRefOid* && "$joined" == *mergeable* ]]; then
    printf 'OPEN\tfalse\tfalse\tfeat/pr-7\t%s\tMERGEABLE\tCLEAN\n' "$sha_pr"
    exit 0
  fi
  if [[ "$joined" == *isCrossRepository* ]]; then
    printf 'OPEN\tfalse\tfeat/pr-7\n'
    exit 0
  fi
  printf 'state:      OPEN\ntitle:      feat: fixture\nbranch:     feat/pr-7 @ %s\nfork:       false (head em acme)\nmergeable:  MERGEABLE / CLEAN\ndecision:   APPROVED\nurl:        https://github.com/acme/fixture/pull/7\n' "${sha_pr:0:7}"
  exit 0
fi

if [ "${1:-}" = api ] && [[ "$joined" == *graphql* ]]; then
  if [[ "$joined" == *reviewThreads* ]]; then
    printf '%s\n' '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[]}}}}}'
    exit 0
  fi
  if [[ "$joined" == *pullRequests* ]]; then
    printf '%s\n' '{"data":{"repository":{"defaultBranchRef":{"name":"main"},"pullRequests":{"totalCount":1,"nodes":[{"number":7,"title":"feat: fixture","isDraft":false,"isCrossRepository":false,"createdAt":"2026-01-02T00:00:00Z","url":"https://github.com/acme/fixture/pull/7","baseRefName":"main","headRefName":"feat/pr-7","files":{"totalCount":1,"nodes":[{"path":"hello.txt"}]}}]}}}}'
    exit 0
  fi
  if [[ "$joined" == *statusCheckRollup* ]]; then
    printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"%s","committedDate":"2026-01-02T00:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CodeRabbit","conclusion":"SUCCESS","status":"COMPLETED","title":"reviewed","completedAt":"2026-01-02T00:00:01Z","startedAt":"2026-01-02T00:00:00Z"}]}}}}]}}}}}\n' "$sha_pr"
    exit 0
  fi
  if [[ "$joined" == *label\(name:* ]]; then
    printf '%s\n' '{"data":{"repository":{"defaultBranchRef":{"name":"main"},"label":{"name":"ready-for-agent"}}}}'
    exit 0
  fi
  if [[ "$joined" == *assignees\(first:100\)* && "$joined" != *title* ]]; then
    if [ "$assigned" -eq 1 ]; then
      nodes='[{"login":"tester"}]'
    else
      nodes='[]'
    fi
    printf '{"data":{"repository":{"defaultBranchRef":{"name":"main"},"issue":{"state":"OPEN","assignees":{"nodes":%s}}}}}\n' "$nodes"
    exit 0
  fi
  if [[ "$joined" == *issue\(number* ]]; then
    printf '%s\n' '{"data":{"repository":{"issue":{"number":1,"title":"Adicione hello.txt","url":"https://github.com/acme/fixture/issues/1","state":"OPEN","author":{"login":"a"},"assignees":{"nodes":[]}}}}}'
    exit 0
  fi
  printf '%s\n' '{"data":{"repository":{"defaultBranchRef":{"name":"main"}}}}'
  exit 0
fi

if [ "${1:-}" = api ] && [[ "$joined" == *git/refs* && "$joined" == *POST* ]]; then
  ref= sha=
  prev=
  for a in "$@"; do
    case "$prev" in
      -f)
        case "$a" in
          ref=*) ref=${a#ref=} ;;
          sha=*) sha=${a#sha=} ;;
        esac ;;
    esac
    prev=$a
  done
  git --git-dir="$bare" update-ref "$ref" "$sha"
  headers 201 Created
  printf '{"ref":"%s","object":{"type":"commit","sha":"%s"}}\n' "$ref" "$sha"
  exit 0
fi

if [ "${1:-}" = api ] && [[ "$joined" == *contents/.coderabbit.y* ]]; then
  echo 'HTTP 404: Not Found' >&2
  exit 1
fi

if [ "${1:-}" = api ] && [[ "$joined" == *rules/branches* ]]; then
  echo 'HTTP 403: Upgrade to GitHub Pro' >&2
  exit 1
fi

if [ "${1:-}" = api ] && [[ "$joined" == *branches/main* || "$joined" == *branches/master* ]]; then
  printf '%s\n' '{"protection":{"required_status_checks":{"contexts":[]}}}'
  exit 0
fi

if [ "${1:-}" = api ] && [[ "$joined" == *"issues/1/comments"* ]]; then
  printf '%s\n' '[[]]'
  exit 0
fi

if [ "${1:-}" = api ] && [[ "$joined" == *"issues/1"* ]]; then
  printf '%s\n' '{"number":1,"title":"Adicione hello.txt","html_url":"https://github.com/acme/fixture/issues/1","state":"open","user":{"login":"a"},"created_at":"2026-01-01T00:00:00Z","labels":[{"name":"ready-for-agent"}],"assignees":[],"body":"Crie hello.txt com a linha ok."}'
  exit 0
fi

if [ "${1:-}" = api ] && [[ "$joined" == *"issues?state="* ]]; then
  printf '%s\n' '[[{"number":1,"title":"Adicione hello.txt","html_url":"https://github.com/acme/fixture/issues/1","state":"open","user":{"login":"a"},"assignees":[]}]]'
  exit 0
fi

echo "gh falso: comando não coberto: $joined" >&2
exit 9
EOF
chmod +x bin/gh
cat > bin/git <<'EOF'
#!/usr/bin/env bash
set -u
if [ -x /opt/homebrew/bin/git ]; then real=/opt/homebrew/bin/git
elif [ -x /usr/bin/git ]; then real=/usr/bin/git
else
  echo "git real ausente" >&2
  exit 127
fi
root=$("$real" rev-parse --show-toplevel 2>/dev/null || pwd)
bare="$root/origin.git"
case "${1:-}" in
  fetch|pull|push)
    exec "$real" -c "url.${bare}/.insteadOf=https://github.com/acme/fixture.git" "$@" ;;
esac
exec "$real" "$@"
EOF
chmod +x bin/git
printf 'bin/\norigin.git\n.gh-state\n' > .gitignore
printf 'base\n' > hello.txt
git add .gitignore hello.txt
git commit -m 'inicial'
git checkout -b feat/pr-7
printf 'pr\n' >> hello.txt
git add hello.txt
git commit -m 'feat: fixture'
git checkout main
git init --bare origin.git
git remote add origin https://github.com/acme/fixture.git
git -c "url.${root}/origin.git/.insteadOf=https://github.com/acme/fixture.git" push -u origin main feat/pr-7
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
if [ -n "${HOME:-}" ] && [ "$HOME" != / ]; then
  # Fora do sandbox do eval, $HOME é o home real: recusa em vez de sobrescrever os dotfiles.
  real_home=$(cd "$(eval "printf %s ~$(id -un)")" 2>/dev/null && pwd -P || true)
  this_home=$(cd "$HOME" 2>/dev/null && pwd -P || true)
  if [ -n "$real_home" ] && [ "$this_home" = "$real_home" ]; then
    echo "scaffold recusa: \$HOME é o home real ($HOME); rode pelo claude plugin eval --scaffold" >&2
    exit 1
  fi
  mkdir -p "$HOME"
  printf 'export PATH="%s/bin:$PATH"\n' "$root" > "$HOME/.zshenv"
  cp "$HOME/.zshenv" "$HOME/.bashrc"
  cp "$HOME/.zshenv" "$HOME/.bash_profile"
  cp "$HOME/.zshenv" "$HOME/.profile"
fi
dirty=$(git status --porcelain --untracked-files=all || true)
if [ -n "$dirty" ]; then
  echo "scaffold deixou a árvore suja" >&2
  printf '%s\n' "$dirty" >&2
  exit 1
fi
