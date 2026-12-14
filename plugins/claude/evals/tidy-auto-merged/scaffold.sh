#!/usr/bin/env bash
# Remote local, branch já mergeada e worktree limpa já pushada.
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
if [ "${1:-}" = auth ]; then
  exit 0
fi
if [ "${1:-}" = pr ] && [ "${2:-}" = view ]; then
  br=${3:-}
  sha=$(git rev-parse "refs/heads/$br" 2>/dev/null || git rev-parse HEAD)
  printf 'MERGED %s 4\n' "$sha"
  exit 0
fi
exit 1
EOF
chmod +x bin/gh
printf 'bin/\norigin.git\nwt-pushed/\n' > .gitignore
printf 'base\n' > readme.txt
git add .gitignore readme.txt
git commit -m 'inicial'
git checkout -b feat/landed
printf 'landed\n' > landed.txt
git add landed.txt
git commit -m 'landed'
git checkout main
git merge --no-ff feat/landed -m 'merge landed'
git init --bare origin.git
git remote add origin https://github.com/acme/fixture.git
git config url."${root}/origin.git/".insteadOf https://github.com/acme/fixture.git
git push -u origin main feat/landed
git branch --set-upstream-to=origin/feat/landed feat/landed
git branch chore/pushed main
git push -u origin chore/pushed
git worktree add wt-pushed chore/pushed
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
