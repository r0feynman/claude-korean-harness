use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib";
use Test::More;
use Harness::BashIntent;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
my $b = Harness::BashIntent->new;

my @read = (
    'ls -la', 'cat a.txt | grep x', 'git status -sb && git log --oneline -3', 'git diff HEAD~1',
    'cd /tmp && ls', 'find . -name "*.pm"', 'sed -n 1,20p a', 'git branch', 'git branch -a',
    'gh pr view 3', 'jq . a.json 2>/dev/null', 'grep -rn "a > b" .', ': dev-flow task', 'echo hi 2>&1',
    'X=1 ls',
    # 셸 구문과 awk (실제로 오탐이 났던 명령 포함)
    q{cd docs && for f in 01-*.md 02-*.md; do echo "=== $f"; awk '/시사점/{p=1} p' "$f"; done},
    'for f in *.pm; do wc -l $f; done', 'if test -f a; then cat a; else ls; fi',
    'while read l; do echo $l; done < a.txt', '(cd /tmp && ls)', '{ ls; pwd; }', '! grep -q x a',
    'echo "$(date)"', 'head=$(git rev-parse HEAD)', 'for f in $(ls); do cat $f; done',
    q{awk '{print $1}' a.txt}, q{awk -F: '{print $1}' /etc/passwd | sort}, '[[ -f a ]] && cat a',
);
my @write = (
    'echo hi > a.txt', 'mkdir x', 'rm -rf x', 'git commit -m x', 'git push', 'git switch -c feat',
    'git branch new-branch', 'sed -i "" s/a/b/ f', 'find . -delete', 'npm install', 'gh pr create',
    'gh issue create --title x', 'ls; touch a', 'perl script.pl', 'cat a >> b', 'git remote add o url',
    # 셸 구문 안이나 치환 안에 숨은 쓰기
    'for f in *; do rm $f; done', 'if true; then mkdir x; fi', '(cd x && make)', '{ ls; touch a; }',
    'echo "$(rm -rf x)"', 'echo `touch a`', 'for f in $(touch a); do ls; done', 'echo $(echo $(rm x))',
    'while true; do git push; done', 'echo $((1+2))',
    q{awk '{print > "out"}' a}, q{awk 'BEGIN{system("rm x")}'}, q{awk '{print | "sh"}' a},
    q{awk -i inplace '{print}' a},
);
ok $b->is_read_only($_), "읽기 전용: $_" for @read;
ok !$b->is_read_only($_), "바꾸는 명령: $_" for @write;

done_testing;
