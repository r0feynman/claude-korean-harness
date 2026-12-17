use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/lib";
use Test::More;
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

done_testing;
