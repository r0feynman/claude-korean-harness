use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/lib";
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use Harness::Config;
use Harness::BashIntent;
use Harness::Context;
use Harness::DevFlow::MainPolicy;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $policy = Harness::DevFlow::MainPolicy->new(config => Harness::Config->new, bash => Harness::BashIntent->new);
my @tests = ('prove -l t/');
sub allowed { $policy->bash_allowed($_[0], @tests) }

# ---- 통과해야 하는 명령 ----
for my $cmd (
    'prove -l t/ 2>&1 | tail -20',
    'prove -l t/ >/dev/null 2>&1',
    'prove -l t/ &>/dev/null',
    'prove -l t/ 2>/dev/null; echo done',
    'cd plugins/daedalus && prove -l t/',
    'cd plugins/daedalus && prove -l t/ 2>&1 | tail -5',
    'git log --oneline | head -3',
    'git add -A && git commit -m x',
    'git commit -m "a; b > c"',
    'git -C plugins/daedalus status',
    'git --no-pager log -1',
    'git --no-pager -C x diff --stat',
    'git status && git diff',
    'git branch feat/x && git switch feat/x',
    'git push -u origin feat/x',
    'git fetch && git pull --rebase && git merge main',
    'git tag v1 && git remote -v',
    'git show HEAD:lib/A.pm | head',
    'git rev-parse HEAD; git ls-files; git blame lib/A.pm',
    'git init',
    'cd /w/Projects/app && git init',
    'git init -q Projects/app',
    'git init -b main',
    'git init --initial-branch=main x',
    'gh pr create --title x --body y',
    'gh pr view 3 && gh pr checks 3',
    'gh pr merge 3 --squash',
    'gh pr ready 3; gh pr edit 3 --title y; gh pr comment 3 -b ok; gh pr diff 3; gh pr status; gh pr list',
    'gh issue create --title x; gh issue close 4; gh issue comment 4 -b x',
    'gh issue view 4; gh issue list; gh issue edit 4 --title y',
    'gh repo view',
    'gh run list; gh run view 5',
    'gh api repos/o/r/pulls',
    'gh api repos/o/r/pulls --jq ".[0].title"',
    'ls -la',
    'grep -rn foo lib | wc -l',
    'git checkout -b feat/x',
    'git checkout -B feat/x origin/main',
    'git checkout -b feat/x main',
    'git checkout -q -b feat/x --track origin/x',
    'git restore --staged lib/A.pm',
    'git restore -S a b',
    'git restore --staged -- lib/A.pm',
    'git reset',
    'git reset -q',
    'git reset --soft HEAD~1',
    'git reset --mixed HEAD~1',
    'git reset HEAD~1',
    'git reset lib/A.pm',
    'git -P log -1',
    'git -P -C x diff',
    'GIT_PAGER=cat git log',
    'PAGER=cat git log -1',
    'GIT_PAGER= git log',
    'git fetch origin && git pull origin main',
    'git push --set-upstream origin feat/x',
) {
    ok allowed($cmd), "허용: $cmd";
}

# ---- 막혀야 하는 명령 ----
for my $cmd (
    'prove -l t/ > out.txt',
    'prove -l t/ 2>&1 > out.txt',
    'prove -l t/ >> out.txt',
    'git log > out.txt',
    'git checkout -- lib/A.pm',
    'git restore lib/A.pm',
    'git apply docs/x.patch',
    'git am docs/x.patch',
    'git reset --hard',
    'git stash pop',
    'git cherry-pick abc',
    'git rebase main',
    'git revert HEAD',
    'git config alias.x "!sh"',
    'git clean -fd',
    'git rm lib/A.pm',
    'git mv lib/A.pm lib/B.pm',
    'git format-patch -1',
    'git',
    "git -c alias.x='!sh' x",
    'git -c core.pager=sh log',
    'git --exec-path=/tmp log',
    'git --git-dir=/tmp/x log',
    'git --work-tree=/tmp status',
    'git diff --output=lib/A.pm',
    'git log --output lib/A.pm',
    "git log '--output=lib/A.pm'",
    'git status && git checkout lib/A.pm',
    'git status & rm -rf lib',
    'GIT_EXTERNAL_DIFF=./x.sh git diff',
    '/usr/bin/git checkout lib/A.pm',
    'gh api -X PUT repos/o/r/contents/a',
    'gh api --method=PUT repos/o/r/contents/a',
    'gh api --method PATCH repos/o/r',
    'gh api repos/o/r/issues -f title=x',
    'gh api repos/o/r/issues -F title=x',
    'gh api repos/o/r/issues --field title=x',
    'gh api repos/o/r/issues --raw-field title=x',
    'gh api repos/o/r/contents/a --input a.json',
    'gh api -XPUT repos/o/r',
    'gh repo delete o/r --yes',
    'gh repo create x',
    'gh pr close 3',
    'gh issue delete 4',
    'gh run rerun 5',
    'gh secret set X',
    'gh',
    'git diff | sh',
    'git commit -m "$(rm -rf x)"',
    'git commit -m `rm -rf x`',
    'diff <(rm x) a',
    'git commit -m "unclosed',
    'rm -rf lib',
    'prove -l t/x.t',
    "awk '{print > \"x\"}' a.txt",
    'git checkout main',
    'git checkout -b feat/x HEAD -- a',
    'git checkout -b',
    'git checkout -b feat/x a b',
    'git checkout -f -b feat/x',
    'git restore --staged --worktree a',
    'git restore -SW a',
    'git restore -W --staged a',
    'git restore --source=HEAD a',
    'git reset --hard HEAD~1',
    'git reset --merge',
    'git reset --keep HEAD',
    'git reset HEAD~1 a',
    'git reset -- a',
    'git reset --soft HEAD -- a',
    'git reset a b',
    'git reset -p',
    'FOO=1 git log',
    'GIT_PAGER=sh git log',
    "GIT_PAGER='rm -rf x' git log",
    'GIT_PAGER=cat FOO=1 git log',
    "git fetch --upload-pack='cp x lib/A.pm; git-upload-pack' .",
    'git fetch --upload-pack sh .',
    'git fetch --upload=sh .',
    'git pull --upload-pack=x',
    'git push --receive-pack=x origin',
    'git push --exec=x origin',
    'git push --exec x origin',
    'git init --template=/tmp/t',
    'git init --template /tmp/t',
    'git init --separate-git-dir=/tmp/g',
    'git init a b',
    'git fetch -u x .',
    'git pull -u x',
    'git fetch -qu x .',
    'git -P -c core.pager=sh log',
) {
    ok !allowed($cmd), "막음: $cmd";
}

# ---- 테스트 명령 ----
ok $policy->bash_allowed('make test', 'make test'), '넘겨받은 테스트 명령 허용';
ok $policy->bash_allowed('make test 2>&1 | tail', 'make test'), '리다이렉션을 지우고 테스트 명령과 비교';
ok !$policy->bash_allowed('make test'), '넘겨받지 않은 테스트 명령은 막음';
ok $policy->bash_allowed('cd x && FOO=1 prove', 'cd x && FOO=1 prove'), '명령 전체가 테스트 명령과 같으면 허용';

# ---- check: 막는 이유 ----
my $ctx = sub { Harness::Context->new(event => 'PreToolUse', input => { cwd => '/w', tool_name => 'Bash', tool_input => { command => $_[0] } }) };
sub reason { my ($ok, $why) = $policy->check($ctx->($_[0]), @tests); ok !$ok, "check 막음: $_[0]"; $why // '' }
my $why = reason('git checkout -- lib/A.pm');
like $why, qr/git checkout/, '이유에 막힌 git 하위 명령을 적음';
like $why, qr/서브에이전트/, '이유에 서브에이전트에게 맡기라고 적음';
like $why, qr/git checkout -- lib\/A\.pm/, '이유에 명령 전체를 적음';
like reason("git -c alias.x='!sh' x"), qr/-c/, '이유에 막힌 전역 옵션을 적음';
like reason('git diff --output=a'), qr/--output/, '이유에 --output을 적음';
like reason('gh api -X PUT repos/o/r/contents/a'), qr/gh api/, '이유에 gh api를 적음';
like reason('gh repo delete o/r'), qr/gh repo delete/, '이유에 막힌 gh 하위 명령을 적음';
like reason('prove -l t/ > out.txt'), qr/리다이렉션/, '이유에 리다이렉션을 적음';
like reason('make build'), qr/make build/, '이유에 막힌 조각을 적음';
is_deeply [ $policy->check($ctx->('prove -l t/ 2>&1 | tail -20'), @tests) ], [1], 'check: 허용이면 (1)';
like reason('git checkout -- lib/A.pm'), qr/git switch -c <이름>/, '이유에 git switch -c를 안내';
like reason('git checkout HEAD~1 a'), qr/git switch <이름>/, '두 인자 checkout의 이유에 git switch를 안내';
like reason('git reset --hard'), qr/--hard/, '이유에 reset --hard를 적음';
like reason('git restore lib/A.pm'), qr/--staged/, '이유에 restore --staged만 된다고 적음';
like reason("git fetch --upload-pack=x ."), qr/--upload-pack/, '이유에 막힌 실행 옵션을 적음';
like reason('FOO=1 git log'), qr/환경 변수/, '이유에 환경 변수를 적음';

# ---- check_at: 기준 폴더(root)와 cwd가 다를 때 ----
my $R = tempdir(CLEANUP => 1);
make_path("$R/lib", "$R/sub/deep", "$R/docs/plans", "$R/feat");
for my $f ("$R/lib/A.pm", "$R/sub/notes.txt", "$R/sub/deep/y.txt", "$R/release") { open my $fh, '>', $f or die; close $fh }
my $at = sub {
    my ($cwd, $tool, $input) = @_;
    Harness::Context->new(event => 'PreToolUse', input => { cwd => $cwd, tool_name => $tool, tool_input => $input });
};
sub at_ok { my ($p, $c, $root, $label) = @_; is_deeply [ $p->check_at($c, $root, @tests) ], [1], "check_at 허용: $label" }
sub at_no { my ($p, $c, $root, $label) = @_; my ($ok, $why) = $p->check_at($c, $root, @tests); ok !$ok, "check_at 막음: $label"; $why // '' }
my $W = sub { $at->($_[0], 'Write', { file_path => $_[1], content => 'x' }) };
my $B = sub { $at->($_[0], 'Bash', { command => $_[1] }) };

# 경로: 도구의 상대 경로는 cwd로 풀고, 비교는 root 기준으로 합니다.
at_ok $policy, $W->("$R/sub", "$R/docs/plans/p.md"), $R, 'cwd가 하위 폴더여도 root 아래 절대 경로 계획서';
at_ok $policy, $W->("$R/sub", 'x.md'), $R, '상대 경로는 cwd로 풀어 root 안이면 허용';
at_no $policy, $W->("$R/sub", "$R/lib/A.pm"), $R, 'root 안이라도 허용 목록 밖이면 막음';
at_no $policy, $W->("$R/sub", '/elsewhere/x.md'), $R, 'root 바깥 절대 경로';
at_no $policy, $W->('/elsewhere', 'x.md'), $R, 'cwd가 root 바깥이면 상대 경로도 root 바깥';
at_no $policy, $W->("$R/sub", '../x.md'), $R, '..이 들어간 경로는 막음';
ok !($policy->check($W->("$R/sub", "$R/docs/plans/p.md"), @tests))[0], 'check는 cwd를 root로 씀(하위 폴더에서는 root 계획서를 막음)';
{
    my $dir = tempdir(CLEANUP => 1);
    open my $fh, '>', "$dir/c.conf" or die; print $fh "main_allow = docs/plans/\n"; close $fh;
    my $p = Harness::DevFlow::MainPolicy->new(config => Harness::Config->new(file => "$dir/c.conf"), bash => Harness::BashIntent->new);
    at_ok $p, $W->($R, 'docs/plans/p.md'), $R, 'cwd가 root면 docs/plans/ 상대 경로 허용';
    at_ok $p, $W->("$R/sub", "$R/docs/plans/p.md"), $R, 'cwd가 달라도 root 기준 docs/plans/ 허용';
    at_no $p, $W->("$R/sub", 'docs/plans/p.md'), $R, 'cwd로 풀면 sub/docs/plans/라 막음';
    ok $p->path_allowed($R, 'docs/plans/p.md', "$R/sub") == 0, 'path_allowed(root, path, cwd)도 cwd로 풂';
    ok $p->path_allowed($R, "$R/docs/plans/p.md", "$R/sub"), 'path_allowed: root 기준 비교';
}

# Bash: git checkout <이름>은 root나 cwd 기준으로 있는 파일/폴더 이름이면 막습니다.
at_ok $policy, $B->("$R/sub", 'git checkout main'), $R, 'checkout <브랜치>';
at_ok $policy, $B->("$R/sub", 'git checkout feat/x'), $R, 'checkout <브랜치>(슬래시)';
at_ok $policy, $B->("$R/sub", 'git checkout -'), $R, 'checkout - (이전 브랜치)';
at_ok $policy, $B->("$R/sub", 'git checkout -q main && git status'), $R, 'checkout -q <브랜치>';
at_ok $policy, $B->("$R/sub", 'git checkout -b release'), $R, 'checkout -b는 파일 이름과 같아도 허용';
at_no $policy, $B->("$R/sub", 'git checkout lib/A.pm'), $R, 'root 기준으로 있는 파일';
at_no $policy, $B->("$R/sub", 'git checkout notes.txt'), $R, 'cwd 기준으로 있는 파일';
at_no $policy, $B->("$R/sub", 'git checkout release'), $R, '파일 이름과 같은 브랜치 이름';
at_no $policy, $B->("$R/sub", 'git checkout feat'), $R, '폴더 이름과 같은 브랜치 이름';
at_no $policy, $B->("$R/sub", 'git checkout deep'), $R, 'cwd 기준으로 있는 폴더';
at_no $policy, $B->("$R/sub", "git checkout $R/lib/A.pm"), $R, '절대 경로 파일';
at_no $policy, $B->($R, 'cd sub/deep && git checkout y.txt'), $R, 'cd한 폴더 기준으로 있는 파일';
at_no $policy, $B->($R, 'git -C sub/deep checkout y.txt'), $R, '-C 폴더 기준으로 있는 파일';
at_no $policy, $B->("$R/sub", 'git checkout .'), $R, 'checkout .';
at_no $policy, $B->("$R/sub", "git checkout '*.pm'"), $R, '패턴 경로';
at_no $policy, $B->("$R/sub", 'git checkout :/lib'), $R, '경로 매직';
at_no $policy, $B->("$R/sub", 'git checkout -f main'), $R, 'checkout -f는 작업 트리 변경을 버림';
at_no $policy, $B->("$R/sub", 'git checkout --theirs a'), $R, 'checkout --theirs';
at_no $policy, $B->("$R/sub", 'git checkout -p main'), $R, 'checkout -p';
at_no $policy, $B->("$R/sub", 'git checkout main -- a'), $R, 'checkout <브랜치> -- 경로';
at_no $policy, $B->("$R/sub", 'git checkout'), $R, '인자 없는 checkout';
like at_no($policy, $B->("$R/sub", 'git checkout release'), $R, '이유 확인'), qr/git switch -c <이름>.*서브에이전트/s, '파일 이름과 같은 브랜치의 이유에 git switch 안내';

# ---- cd가 붙은 테스트 명령: Claude Code가 cd <지금 cwd> && 부분을 떼고 넘김 ----
{
    my $full = 'cd /w/Projects/app && .venv/bin/pytest -m "not e2e"';
    my $rel  = 'cd Projects/app && .venv/bin/pytest tests/a.py';
    my $v = sub { my ($cmd, $cwd, @t) = @_; ($policy->bash_verdict_at($cmd, '/w', $cwd, @t))[0] };
    ok $v->('.venv/bin/pytest -m "not e2e"', '/w/Projects/app', $full), 'cwd가 cd 대상(절대 경로)이면 cd 없는 꼴도 테스트 명령';
    ok $v->('.venv/bin/pytest -m "not e2e" 2>&1 | tail -3', '/w/Projects/app', $full), 'cd 없는 꼴에 리다이렉션과 파이프를 붙여도 허용';
    ok $v->('.venv/bin/pytest tests/a.py', '/w/Projects/app', $rel), 'cwd가 cd 대상(루트 기준 상대 경로)이면 cd 없는 꼴도 테스트 명령';
    ok !$v->('.venv/bin/pytest -m "not e2e"', '/w/other', $full), 'cwd가 cd 대상이 아니면 cd 없는 꼴은 막음';
    ok !$v->('.venv/bin/pytest -m "not e2e"', undef, $full), 'cwd를 모르면 cd 없는 꼴은 막음';
    ok $v->($full, '/w', $full), 'cd가 붙은 원래 꼴은 그대로 허용';
}

done_testing;
