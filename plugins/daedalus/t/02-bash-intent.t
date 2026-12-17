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
    # 버전과 도움말, perl과 python 한 줄 코드 (실제로 오탐이 났던 명령 포함)
    'claude --version', 'node --version', 'python3 -V', 'gh --help', 'perl -v',
    q{perl -ne 'print if /x/' a.txt}, q{perl -lane 'print $F[0]' a.txt}, q{perl -0777 -ne 'print length' a},
    q{perl -Ilib -e 'use Harness::BashIntent; print Harness::BashIntent->new->is_read_only("ls")'},
    q{perl -MJSON::PP -e 'print decode_json(q({"a":1}))->{a}'}, q{perl -pe 's/a/b/' a.txt},
    q{perl -e 'open my $f, "<", "a" or die; print <$f>'}, q{perl -E 'say for 1..3' | head -2},
    q{python3 -c 'import json,sys; print(json.load(open("a.json"))["k"])'}, q{python -c "print(1+1)"},
    q{python3 -c 'print("a,b".replace(",", " "))'}, q{python3 -Ic 'import sys; print(sys.version)'},
    q{python3 -c 'import re; print(re.findall("x", "xx"))'}, q{python3 -c 'import sys; sys.stdout.write("x")'},
    q{perl -ne 'print' a.txt b.txt}, q{perl -e 'print 1' -- -i}, q{perl -e'print 1'},
    # env 뒤의 명령, sort, uniq, xxd, sed 스크립트, git --output (읽기로 남아야 하는 것)
    "env", "env X=1", "env ls -la", "env X=1 Y=2 cat a", "sort -r a", "sort -n -t , -k2 a", "sort -to a",
    "uniq a", "uniq -c a", "uniq -f 1 a", "xxd a", "xxd -l 16 a", "git diff --output-indicator-new=+",
    q{sed "s/a/b/" a}, q{sed -n '/word/p' a}, q{sed -n -e '1p' -e '$p' a}, q{sed '/x/d; s/a/b/g' a},
    q{sed -E 's/(a|b)/c/2' a}, q{sed 'y/abc/xyz/' a}, q{sed -n '/a\/b/p' a}, q{sed '1!G;h;$!d' a},
    q{grep "write" a | sed -n 1p}, q{sed -n '/x/{p;q}' a}, q{sed '/x/i hello' a}, q{sed -n '/[/]/p' a},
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
    # perl과 python: 스크립트 파일, 그 자리 고침, 쓰기 함수, 명령 실행
    'claude', 'claude --version extra', 'perl a.pl -e x', 'python3 a.py', 'python3 -m http.server',
    'python3 a.py -c x', q{perl -pi -e 's/a/b/' f}, q{perl -i.bak -pe 's/a/b/' f}, q{perl -ipe 's/a/b/' f},
    q{perl -e 'unlink "a"'}, q{perl -e 'open my $f, ">", "a"; print $f 1'}, q{perl -e 'open F, ">a"'},
    q{perl -e 'open F, ">>", "a"'}, q{perl -e 'open F, "+<", "a"'}, q{perl -e 'open F, "-|", "ls"'},
    q{perl -e 'open F, "ls |"'}, q{perl -e 'system("rm x")'}, q{perl -e 'print `rm x`'}, q{perl -e 'qx(rm x)'},
    q{perl -MFile::Path=make_path -e 'make_path("x")'}, q{perl -e 'rename "a", "b"'}, q{perl -e 'mkdir "x"'},
    q{python3 -c 'open("a","w").write("x")'}, q{python3 -c 'import os; os.remove("a")'},
    q{python3 -c 'import shutil; shutil.rmtree("x")'}, q{python3 -c 'import subprocess; subprocess.run(["rm","x"])'},
    q{python3 -c 'from pathlib import Path; Path("a").write_text("x")'}, q{python3 -c 'open("a", mode="a")'},
    q{python3 -c 'import os; os.system("rm x")'}, q{python3 -c 'exec("x")'}, q{python3 -c 'print(1)' > out},
    q{perl -ne 'BEGIN{$^I=""} s/a/b/; print' f}, q{perl -MFile::Temp=tempfile -e 'tempfile()'},
    q{python3 -c 'import pandas as pd; pd.DataFrame().to_csv("a.csv")'}, q{python3 -c 'import sqlite3; sqlite3.connect("a.db")'},
    q{python3 -c 'import numpy as np; np.save("a", [1])'},
    # 리뷰에서 찾은 놓침: -e 뒤의 -i, readpipe, open3, q() 모드, extractall, posix_spawn, Path.replace
    q{perl -pe 's/a/b/' -i f}, q{perl -pe 's/a/b/' -i.bak f}, q{perl -e'1' -i f}, q{perl -e 'readpipe("rm x")'},
    q{perl -MIPC::Open3 -e 'open3(my $i, my $o, undef, "rm", "x")'}, q{perl -e 'open my $f, q(>), "a"'},
    q{perl -e 'open my $f, qq{>>}, "a"'}, q{perl -e 'kill 9, 123'},
    q{python3 -c 'import zipfile; zipfile.ZipFile("a.zip").extractall()'},
    q{python3 -c 'import os; os.posix_spawn("/bin/rm", ["rm","x"], {})'},
    q{python3 -c 'from pathlib import Path; Path("a").replace("b")'},
    # env로 감싼 쓰기, sort -o, uniq 출력 파일, xxd -r, sed의 w/W/e, git --output
    "env perl -i -pe s/a/b/ f", "env X=1 rm x", "env -i ls", "env -u X ls", "env -- ls", "env X=1 sh -c ls",
    "sort -o out a", "sort -ro out a", "sort -o'out' a", "sort --output=out a", "sort --output out a",
    "sort --compress-program=gzip a", "uniq a out", "uniq -c a out", "xxd -r a b", "xxd -r -p a", "xxd a out",
    q{sed -n 'w out' a}, q{sed '/x/w out' a}, q{sed -n '1e date' a}, q{sed 'W out' a},
    q{sed 's/a/b/w out' a}, q{sed 's/a/b/e' a}, q{sed -n '/x/{w out
}' a}, q{sed -n -e 1p -e 'w out' a},
    "sed -n w out a", "sed -f script.sed a", q{sed '/a\/b/w out' a}, q{sed -n '$!{h;w out
}' a},
    q{env sed -n 'w out' a}, "git diff --output=x", "git log --output x", "git show --output=y HEAD",
);
ok $b->is_read_only($_), "읽기 전용: $_" for @read;
ok !$b->is_read_only($_), "바꾸는 명령: $_" for @write;

done_testing;
