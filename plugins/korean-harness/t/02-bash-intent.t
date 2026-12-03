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
);
my @write = (
    'echo hi > a.txt', 'mkdir x', 'rm -rf x', 'git commit -m x', 'git push', 'git switch -c feat',
    'git branch new-branch', 'sed -i "" s/a/b/ f', 'find . -delete', 'npm install', 'gh pr create',
    'gh issue create --title x', 'ls; touch a', 'perl script.pl', 'cat a >> b', 'git remote add o url',
);
ok $b->is_read_only($_), "읽기 전용: $_" for @read;
ok !$b->is_read_only($_), "바꾸는 명령: $_" for @write;

done_testing;
