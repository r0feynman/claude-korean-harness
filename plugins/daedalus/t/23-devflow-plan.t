use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/lib";
use Test::More;
use JSON::PP;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use TestKit;
use Harness::Config;
use Harness::BashIntent;
use Harness::Context;
use Harness::DevFlow::MainPolicy;
use Harness::DevFlow::Protocol qw(PLAN_HEADER PLAN_YES PLAN_NO CANCEL_HEADER);
use Harness::DevFlow::Phase::Plan;
use Digest::MD5 qw(md5_hex);
use Encode qw(decode_utf8);

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
local $ENV{CLAUDE_HARNESS_DISABLE} = 'AskDecision';

# ---- Protocol 상수 ----
is PLAN_HEADER, '계획 승인', 'PLAN_HEADER';
is PLAN_YES, '승인', 'PLAN_YES';
is PLAN_NO, '고칠 부분 있어요', 'PLAN_NO';

# ---- MainPolicy: 경로 규칙 ----
my $policy = Harness::DevFlow::MainPolicy->new(config => Harness::Config->new, bash => Harness::BashIntent->new);
my $cwd = '/work/proj';
ok $policy->path_allowed($cwd, 'docs/plans/x.md'), 'docs/ 아래 상대 경로 허용';
ok !$policy->path_allowed($cwd, 'docs/notes.txt'), '기본값(*.md)에서는 docs/ 아래라도 .md가 아니면 막음';
ok $policy->path_allowed($cwd, 'README.md'), '*.md 허용';
ok $policy->path_allowed($cwd, 'lib/a/NOTES.md'), '하위 폴더의 *.md 허용';
ok $policy->path_allowed($cwd, '/work/proj/docs/plans/x.md'), 'cwd 아래 절대 경로는 상대 경로로 바꿔 비교';
ok $policy->path_allowed($cwd, './docs/x.md'), './로 시작해도 허용';
ok !$policy->path_allowed($cwd, 'lib/Foo.pm'), '코드 파일은 막음';
ok !$policy->path_allowed($cwd, '/work/proj/lib/Foo.pm'), 'cwd 아래 절대 경로의 코드 파일도 막음';
ok !$policy->path_allowed($cwd, '/other/docs/x.md'), 'cwd 바깥 절대 경로는 막음';
ok !$policy->path_allowed($cwd, '/work/project2/docs/x.md'), '이름이 cwd로 시작하는 다른 폴더도 막음';
ok !$policy->path_allowed($cwd, 'docs/../lib/Foo.md'), '..이 들어간 경로는 막음';
ok !$policy->path_allowed($cwd, '../x.md'), '..으로 cwd를 벗어나는 경로는 막음';
ok !$policy->path_allowed(undef, '/work/proj/docs/x.md'), 'cwd를 모르면 절대 경로는 막음';
ok !$policy->path_allowed($cwd, undef), '경로가 없으면 막음';
ok !$policy->path_allowed($cwd, 'docs.md.bak'), '*.md는 이름 끝부분만 비교';
ok !$policy->path_allowed($cwd, 'mydocs/x.txt'), 'docs/는 경로 앞부분만 비교';

{
    my $dir = tempdir(CLEANUP => 1);
    open my $fh, '>', "$dir/c.conf" or die;
    print $fh "main_allow = docs/ *.txt Makefile\n";
    close $fh;
    my $p = Harness::DevFlow::MainPolicy->new(config => Harness::Config->new(file => "$dir/c.conf"), bash => Harness::BashIntent->new);
    ok $p->path_allowed($cwd, 'a/b.txt'), '설정한 *.txt 허용';
    ok $p->path_allowed($cwd, 'Makefile'), '설정한 전체 경로 허용';
    ok !$p->path_allowed($cwd, 'sub/Makefile'), '전체 경로 항목은 경로 전체와 비교';
    ok !$p->path_allowed($cwd, 'README.md'), '설정에 없으면 *.md도 막음';
}

# ---- MainPolicy: Bash 규칙 ----
ok $policy->bash_allowed('ls -la'), '읽기 전용 명령 허용';
ok $policy->bash_allowed('git add docs && git commit -m "plan"'), 'git 명령 허용';
ok $policy->bash_allowed('cd /work/proj && git push'), 'cd와 git 조합 허용';
ok $policy->bash_allowed('gh pr create --title x; git status'), 'gh 허용';
ok $policy->bash_allowed('prove -l t/', 'prove -l t/'), '넘겨받은 테스트 명령 허용';
ok $policy->bash_allowed('  prove -l t/  ', ' prove -l t/'), '테스트 명령은 앞뒤 공백을 무시하고 비교';
ok $policy->bash_allowed('cd x && prove -l t/', 'prove -l t/'), 'cd 뒤 테스트 명령 허용';
ok !$policy->bash_allowed('prove -l t/'), '넘겨받지 않은 테스트 명령은 막음';
ok !$policy->bash_allowed('rm -rf lib'), '파일을 바꾸는 명령은 막음';
ok !$policy->bash_allowed('git status && rm x'), '조각 하나라도 허용 밖이면 막음';
ok !$policy->bash_allowed('git log > out.txt'), '리다이렉션은 막음';
ok !$policy->bash_allowed('git diff | sh'), '파이프로 넘긴 명령도 조각으로 판단';
ok !$policy->bash_allowed('git commit -m "$(rm -rf x)"'), '치환 안의 바꾸는 명령은 막음';
ok $policy->bash_allowed('git commit -m "a; b > c"'), '따옴표 안의 ;와 >는 문자로 봄';
ok !$policy->bash_allowed('gitx foo'), 'git으로 시작하는 다른 명령은 막음';

# ---- MainPolicy: check ----
my $ctx = sub { Harness::Context->new(event => 'PreToolUse', input => { cwd => $cwd, %{ $_[0] } }) };
is_deeply [ $policy->check($ctx->({ tool_name => 'Write', tool_input => { file_path => 'docs/plans/x.md' } })) ], [1], 'check: 허용 경로 Write';
my ($ok, $why) = $policy->check($ctx->({ tool_name => 'Edit', tool_input => { file_path => "$cwd/lib/Foo.pm" } }));
ok !$ok, 'check: 코드 Edit은 막음';
like $why, qr/lib\/Foo\.pm/, 'check: 막는 이유에 경로를 적음';
ok !($policy->check($ctx->({ tool_name => 'NotebookEdit', tool_input => { notebook_path => 'a.ipynb' } })))[0], 'check: NotebookEdit 경로도 판정';
ok !($policy->check($ctx->({ tool_name => 'MultiEdit', tool_input => { file_path => 'a.pl' } })))[0], 'check: MultiEdit 경로도 판정';
($ok, $why) = $policy->check($ctx->({ tool_name => 'Bash', tool_input => { command => 'make build' } }));
ok !$ok, 'check: 허용 밖 Bash는 막음';
like $why, qr/make build/, 'check: Bash 이유에 명령을 적음';
is_deeply [ $policy->check($ctx->({ tool_name => 'Bash', tool_input => { command => 'make test' } }), 'make test') ], [1], 'check: 테스트 명령을 넘기면 허용';
is_deeply [ $policy->check($ctx->({ tool_name => 'Read', tool_input => { file_path => 'lib/Foo.pm' } })) ], [1], 'check: 그 밖의 도구는 허용';

# ---- 설정 파일에 main_allow가 있음 ----
like do { open my $fh, '<:encoding(UTF-8)', "$TestKit::ROOT/etc/dev-flow.conf" or die; local $/; <$fh> },
    qr/^main_allow\s*=\s*\*\.md$/m, 'dev-flow.conf에 main_allow 기본값은 *.md';

# ---- Plan 단계 객체: 기본값, mkdir, 승인 답 ----
{
    my $phase = Harness::DevFlow::Phase::Plan->new(config => Harness::Config->new);
    is_deeply [ $phase->policy->allow_list ], ['*.md'], '설정이 없으면 계획 단계의 main_allow 기본값은 *.md';
    ok !$phase->policy->path_allowed($cwd, 'docs/notes.txt'), '기본값에서는 docs/ 아래 코드가 아닌 파일도 막음';
    ok $phase->mkdir_allowed($cwd, 'mkdir -p docs/plans'), 'mkdir -p docs/plans 허용';
    ok $phase->mkdir_allowed($cwd, 'mkdir -p docs'), 'mkdir -p docs 허용';
    ok $phase->mkdir_allowed($cwd, '  mkdir -p ./docs/plans/ '), './와 끝의 /는 무시';
    ok $phase->mkdir_allowed($cwd, "mkdir -p $cwd/docs/plans"), 'cwd 아래 절대 경로 허용';
    ok $phase->mkdir_allowed($cwd, 'mkdir -p docs/plans docs/notes'), '대상이 모두 docs/ 아래면 허용';
    ok !$phase->mkdir_allowed($cwd, 'mkdir -p lib'), 'docs 밖 폴더는 막음';
    ok !$phase->mkdir_allowed($cwd, 'mkdir -p docs/plans lib'), '대상 하나라도 docs 밖이면 막음';
    ok !$phase->mkdir_allowed($cwd, 'mkdir -p docs/../lib'), '..이 들어간 대상은 막음';
    ok !$phase->mkdir_allowed($cwd, 'mkdir -p /other/docs'), 'cwd 바깥 절대 경로는 막음';
    ok !$phase->mkdir_allowed($cwd, 'mkdir -p docsx'), 'docs로 시작하는 다른 폴더는 막음';
    ok !$phase->mkdir_allowed($cwd, 'mkdir docs/plans'), '-p 없는 mkdir은 판정하지 않음';
    ok !$phase->mkdir_allowed($cwd, 'mkdir -p docs/plans && rm -rf lib'), '다른 명령이 붙으면 막음';
    ok !$phase->mkdir_allowed($cwd, 'mkdir -p "docs/plans"; rm x'), '따옴표와 ;가 있으면 막음';
    ok !$phase->mkdir_allowed($cwd, 'mkdir -p -m 777 docs/plans'), '다른 옵션은 막음';
    ok !$phase->mkdir_allowed($cwd, 'mkdir -p'), '대상이 없으면 막음';

    my $dir = tempdir(CLEANUP => 1);
    open my $fh, '>', "$dir/c.conf" or die;
    print $fh "main_allow = notes/ spec/plan.md *.md\n";
    close $fh;
    my $p2 = Harness::DevFlow::Phase::Plan->new(config => Harness::Config->new(file => "$dir/c.conf"));
    is_deeply [ $p2->policy->allow_list ], ['notes/', 'spec/plan.md', '*.md'], '설정 파일의 main_allow를 씀';
    ok $p2->mkdir_allowed($cwd, 'mkdir -p notes/a'), '/로 끝나는 항목의 폴더 아래 허용';
    ok $p2->mkdir_allowed($cwd, 'mkdir -p spec'), '전체 경로 항목의 폴더 부분 허용';
    ok !$p2->mkdir_allowed($cwd, 'mkdir -p spec/x'), '전체 경로 항목의 폴더 아래 다른 폴더는 막음';

    ok $phase->is_approval($_), "승인 답: '$_'" for ('승인', '승인 (추천)', '  승인 (추천) ', '승인(추천)', ' 승인(추천) ');
    ok !$phase->is_approval($_), "승인이 아닌 답: '$_'" for ('승인 전에 U3을 나눠 주세요', '승인합니다', '고칠 부분 있어요', '', '승인(추천)요', '승인 ( 추천 )');
}

# ---- 훅: 인터뷰 종료 → plan 단계 ----
our $home = new_home();
our $work = tempdir(CLEANUP => 1);
sub bash { my ($cmd, $pid) = @_; { tool_name => 'Bash', tool_input => { command => $cmd }, prompt_id => $pid // 'p1', cwd => $work } }
sub post { my $r = run_hook($home, 'PostToolUse', bash(@_)); ($r->{json} // {})->{hookSpecificOutput}{additionalContext} // '' }
sub pre  { run_hook($home, 'PreToolUse', { prompt_id => 'p2', cwd => $work, %{ $_[0] } }) }
sub state { my $f = "$home/.claude/harness/state/test-session.json"; open my $fh, '<:raw', $f; local $/; JSON::PP->new->utf8->decode(<$fh>)->{DevFlow} }
sub ctx_of { ($_[0]{json} // {})->{hookSpecificOutput}{additionalContext} // '' }

my @confirm = ['이해 확인', '정리: 알림 기능을 만듭니다. 이해한 내용이 맞나요?', [['맞아요', '인터뷰로 넘어갑니다.'], ['고칠 부분 있어요', '다시 정리합니다.']]];
my @end = ['인터뷰 종료', '인터뷰를 마칠까요?', [['마치기 (추천)', '끝냅니다.'], ['더 물어보기', '더 묻습니다.']]];
run_hook($home, 'PreToolUse', bash(': dev-flow requirement 알림'));
run_hook($home, 'PostToolUse', answered_input({ $confirm[0][1] => '맞아요' }, @confirm));
post(': dev-flow table 목표=명확 범위=명확 하지않을것=명확 동작=명확 예외=명확 제약=명확 완료기준=명확 기존코드=해당없음');
my $r = run_hook($home, 'PostToolUse', { %{ answered_input({ $end[0][1] => '마치기 (추천)' }, @end) }, prompt_id => 'p1' });
my $done = ctx_of($r);
is state()->{phase}, 'plan', '인터뷰를 마치면 plan 단계';
like $done, qr/인터뷰를 마쳤습니다/, '인터뷰 종료를 알림';
like $done, qr/분류표: 목표 명확/, '분류표를 안내문에 넣음';
like $done, qr/다음은 구현 계획 단계입니다/, '다음 단계를 알림';
like $done, qr/docs\/plans\/<날짜>-<짧은 제목>\.md/, '계획서 위치 규칙';
like $done, qr/\| 단위 \| 종류 \| 선행 \| 파일 \| 테스트 \|/, '표 머리 규칙';
like $done, qr/: dev-flow plan <경로>/, 'plan 신호 안내';
unlike $done, qr/아직 하네스에 없습니다/, '옛 안내문은 없음';
is state()->{title}, '알림', '제목은 남김';
is state()->{kind}, 'requirement', '종류는 남김';
ok state()->{interview}{table}, '인터뷰 기록은 상태에 남김';

# ---- UserPromptSubmit 안내 ----
my $g = run_hook($home, 'UserPromptSubmit', { prompt_id => 'p2' })->{out};
like $g, qr/구현 계획 단계/, 'plan 단계 안내';
like $g, qr/요구사항: 알림/, '제목 표시';
like $g, qr/계획 승인/, '승인 질문 안내';
like $g, qr/진행 순서를 쉬운 말로 요약한 표를 본문에 보여 줍니다/, '진행 순서 표는 본문에 보여 준다고 안내';
like $g, qr/질문 창이 열리면 본문이 가려지므로, 질문 문장에도 단위마다 한 줄씩 `단위: 하는 일` 꼴로 요약을 넣습니다/,
    '질문 창에도 단위마다 한 줄 요약을 넣으라고 안내';

# ---- plan 단계의 메인 세션 규칙 ----
$r = pre({ tool_name => 'Agent', tool_input => { subagent_type => 'general-purpose' } });
is $r->{code}, 2, '쓰기 에이전트는 막음';
like $r->{err}, qr/계획 단계/, '막는 이유를 알림';
is pre({ tool_name => 'Agent', tool_input => { subagent_type => 'Explore' } })->{code}, 0, '읽기 전용 에이전트는 통과';
$r = pre({ tool_name => 'Write', tool_input => { file_path => "$work/lib/Foo.pm" } });
is $r->{code}, 2, '코드 파일 쓰기는 막음';
like $r->{err}, qr/lib\/Foo\.pm/, '막는 이유에 경로';
is pre({ tool_name => 'Write', tool_input => { file_path => 'docs/plans/x.md' } })->{code}, 0, 'docs/plans/x.md 쓰기는 통과';
is pre({ tool_name => 'Write', tool_input => { file_path => "$work/docs/plans/x.md" } })->{code}, 0, 'cwd 아래 절대 경로 계획서도 통과';
is pre({ tool_name => 'Bash', tool_input => { command => 'git add docs && git commit -m plan' } })->{code}, 0, 'git 명령은 통과';
is pre({ tool_name => 'Bash', tool_input => { command => 'ls' } })->{code}, 0, '읽기 전용 Bash는 통과';
is pre({ tool_name => 'Bash', tool_input => { command => 'rm -rf lib' } })->{code}, 2, '바꾸는 Bash는 막음';
is pre({ tool_name => 'Read', tool_input => { file_path => 'lib/Foo.pm' } })->{code}, 0, '읽기 도구는 통과';
is pre({ tool_name => 'Bash', tool_input => { command => ': dev-flow plan docs/plans/x.md' } })->{code}, 0, 'plan 신호는 PreToolUse 통과';
is pre({ tool_name => 'Bash', tool_input => { command => 'mkdir -p docs/plans' } })->{code}, 0, '계획서 폴더 만들기(mkdir -p docs/plans)는 통과';
is pre({ tool_name => 'Bash', tool_input => { command => 'mkdir -p lib' } })->{code}, 2, '다른 폴더 만들기는 막음';
is pre({ tool_name => 'Write', tool_input => { file_path => "$work/docs/notes.txt" } })->{code}, 2, 'docs/ 아래라도 .md가 아니면 막음(기본값 *.md)';

# 계획 단계의 서브에이전트도 메인 세션과 같은 기준
sub sub_pre { pre({ agent_id => 'a1', agent_type => 'general-purpose', %{ $_[0] } }) }
$r = sub_pre({ tool_name => 'Write', tool_input => { file_path => "$work/lib/Foo.pm" } });
is $r->{code}, 2, '서브에이전트의 코드 파일 쓰기도 막음';
like $r->{err}, qr/계획 단계/, '서브에이전트에게도 계획 단계라서 막았다고 알림';
is sub_pre({ tool_name => 'Edit', tool_input => { file_path => 'lib/Foo.pm' } })->{code}, 2, '서브에이전트의 코드 Edit도 막음';
is sub_pre({ tool_name => 'Bash', tool_input => { command => 'rm -rf lib' } })->{code}, 2, '서브에이전트의 바꾸는 Bash도 막음';
is sub_pre({ tool_name => 'Write', tool_input => { file_path => 'docs/plans/x.md' } })->{code}, 0, '서브에이전트의 계획서 쓰기는 통과';
is sub_pre({ tool_name => 'Read', tool_input => { file_path => 'lib/Foo.pm' } })->{code}, 0, '서브에이전트의 읽기 도구는 통과';
is sub_pre({ tool_name => 'Bash', tool_input => { command => 'ls lib' } })->{code}, 0, '서브에이전트의 읽기 전용 Bash는 통과';
like pre({ tool_name => 'Bash', tool_input => { command => ': dev-flow table 목표=명확' } })->{err}, qr/지금 단계\(plan\)/, 'plan 단계에서 인터뷰 신호는 막음';

# ---- plan 신호 ----
make_path("$work/docs/plans");
sub write_plan { my ($name, $text) = @_; open my $fh, '>:encoding(UTF-8)', "$work/docs/plans/$name" or die; print $fh $text; close $fh }
write_plan('bad.md', <<'EOF');
# 계획

| 단위 | 종류 | 선행 | 파일 | 테스트 |
|---|---|---|---|---|
| U1 | 코드 | - | lib/A.pm | prove t/a.t |
| U2 | 코드 | - | lib/A.pm | prove t/b.t |
EOF
my $msg = post(': dev-flow plan docs/plans/bad.md');
like $msg, qr/병렬 충돌/, '오류 계획은 오류 목록을 알림';
like $msg, qr/전체 테스트 줄이 없습니다/, '빠진 전체 테스트 줄도 알림';
ok !state()->{plan}, '오류 있는 계획은 상태에 저장하지 않음';
like post(': dev-flow plan docs/plans/none.md'), qr/읽지 못했습니다|없습니다/, '없는 파일이면 알림';
ok !state()->{plan}, '없는 파일도 저장하지 않음';

# 계획 없이 승인하면 넘어가지 않음
my @approve = [PLAN_HEADER, "이 순서로 진행할까요?\nU1: A 모듈을 만듭니다.\nU2: B 모듈을 만듭니다.\nU3: 두 모듈을 잇습니다.\nU4: README를 고칩니다.",
    [['승인 (추천)', '구현을 시작합니다.'], ['고칠 부분 있어요', '계획서를 고칩니다.']]];
sub ask_pre { pre(ask_input(@_)) }
my $opts = [['승인 (추천)', '구현을 시작합니다.'], ['고칠 부분 있어요', '계획서를 고칩니다.']];
is ask_pre([PLAN_HEADER, '이 순서로 진행할까요?', $opts])->{code}, 0, '검사한 계획이 없으면 승인 질문을 막지 않음';
$r = run_hook($home, 'PostToolUse', answered_input({ $approve[0][1] => '승인 (추천)' }, @approve));
like ctx_of($r), qr/plan <경로>|plan 신호/, '계획 없이 승인하면 plan 신호를 먼저 보내라고 안내';
is state()->{phase}, 'plan', '계획 없이 승인해도 plan 단계 유지';

write_plan('good.md', <<'EOF');
# 계획

전체 테스트: `prove -l t/`

| 단위 | 종류 | 선행 | 파일 | 테스트 |
|---|---|---|---|---|
| U1 | 코드 | - | lib/A.pm, t/a.t | prove -l t/a.t |
| U2 | 코드 | - | lib/B.pm, t/b.t | prove -l t/b.t |
| U3 | 코드 | U1, U2 | lib/A.pm, lib/B.pm, t/c.t | prove -l t/c.t |
| U4 | 문서 | U3 | README.md | 읽어서 확인 |
EOF
$msg = post(': dev-flow plan docs/plans/good.md');
like $msg, qr/검사를 통과/, '통과를 알림';
like $msg, qr/U1, U2/, '진행 순서에 병렬 단위를 함께 보여 줌';
like $msg, qr/U3.*U4/s, '직렬 단위 순서';
like $msg, qr/계획 승인/, '승인 질문 방법 안내';
like $msg, qr/진행 순서를 쉬운 말로 요약한 표를 본문에 보여 줍니다/, '통과 안내: 진행 순서 표는 본문에 보여 줌';
like $msg, qr/질문 창이 열리면 본문이 가려지므로, 질문 문장에도 단위마다 한 줄씩 `단위: 하는 일` 꼴로 요약을 넣습니다/,
    '통과 안내: 질문 창에도 단위마다 한 줄 요약을 넣으라고 안내';

# 승인 질문의 질문 문장에 모든 단위 이름이 있어야 함
$r = ask_pre([PLAN_HEADER, "이 순서로 진행할까요?\nU1: A 모듈\nU2: B 모듈", $opts]);
is $r->{code}, 2, '단위 이름이 빠진 승인 질문은 막음';
like $r->{err}, qr/U3, U4/, '빠진 단위 이름을 알림';
unlike $r->{err}, qr/U1|U2/, '들어 있는 단위 이름은 빠졌다고 하지 않음';
like $r->{err}, qr/질문 창이 열리면 본문이 가려지므로/, '본문이 가려진다는 이유를 알림';
like $r->{err}, qr/`단위: 하는 일`/, '단위마다 한 줄 요약을 넣으라고 알림';
$r = ask_pre([PLAN_HEADER, '이 순서로 진행할까요?', [['승인 (추천)', 'U1 U2 U3 U4를 진행합니다.'], ['고칠 부분 있어요', '계획서를 고칩니다.']]]);
is $r->{code}, 2, '선택지 설명에만 단위 이름이 있으면 막음(질문 문장에 있어야 함)';
is ask_pre($approve[0])->{code}, 0, '모든 단위 이름이 있는 승인 질문은 통과';
is ask_pre(['다른 질문', '어느 쪽으로 할까요? 하나를 골라 주세요.', $opts])->{code}, 0, '다른 header 질문은 단위 이름을 검사하지 않음';
$r = ask_pre(['다른 질문', '어느 쪽으로 할까요? 하나를 골라 주세요.', $opts], [PLAN_HEADER, '진행할까요? U1, U2', $opts]);
is $r->{code}, 2, '여러 질문 가운데 승인 질문만 검사해 막음';
like $r->{err}, qr/U3, U4/, '여러 질문 가운데 승인 질문의 빠진 단위를 알림';
# 승인 질문이 여럿이면 질문 문장을 합쳐 한 번에 검사
is ask_pre([PLAN_HEADER, "앞 단계를 진행할까요?\nU1: A 모듈\nU2: B 모듈", $opts],
    [PLAN_HEADER, "뒤 단계를 진행할까요?\nU3: 잇기\nU4: README", $opts])->{code}, 0, '단위를 여러 승인 질문에 나눠 적어도 합쳐서 모두 있으면 통과';
$r = ask_pre([PLAN_HEADER, "앞 단계를 진행할까요?\nU1: A 모듈\nU2: B 모듈", $opts], [PLAN_HEADER, "뒤 단계를 진행할까요?\nU3: 잇기", $opts]);
is $r->{code}, 2, '합쳐도 빠진 단위가 있으면 막음';
like $r->{err}, qr/다음 단위가 없습니다: U4\./, '합쳐서 빠진 단위만 알림';
# 단위 이름은 대소문자를 가리지 않음, 범위 표기는 인정하지 않음
is ask_pre([PLAN_HEADER, "진행할까요?\nu1: A 모듈\nu2: B 모듈\nu3: 잇기\nu4: README", $opts])->{code}, 0, '소문자로 적은 단위 이름도 인정';
$r = ask_pre([PLAN_HEADER, "진행할까요?\nU1-U4: 모듈을 만들고 잇고 README를 고칩니다.", $opts]);
is $r->{code}, 2, '범위 표기(U1-U4)는 단위 이름으로 인정하지 않음';
like $r->{err}, qr/범위 표기/, '범위 표기 대신 단위마다 한 줄씩 쓰라고 알림';
my $plan = state()->{plan};
ok $plan, '통과한 계획은 상태에 저장';
is $plan->{path}, "$work/docs/plans/good.md", '경로는 cwd 기준으로 바꿔 저장';
is $plan->{root}, $work, 'git 저장소가 아니면 그때의 cwd를 plan.root로 저장';
is $plan->{full_test}, 'prove -l t/', '전체 테스트 명령 저장';
is scalar @{ $plan->{units} }, 4, '단위 저장';
is $plan->{approved}, 0, '아직 승인 안 됨';
my $good_raw = do { open my $fh, '<:raw', "$work/docs/plans/good.md" or die; local $/; <$fh> };
is $plan->{md5}, md5_hex($good_raw), '검사한 계획서 내용의 MD5를 저장';
is post(": dev-flow plan $work/docs/plans/good.md") =~ /검사를 통과/ ? 1 : 0, 1, '절대 경로도 받음';

# 검사에 실패하면 저장된 계획을 지움
like post(': dev-flow plan docs/plans/bad.md'), qr/고칠 점/, '통과한 뒤 오류 계획을 보내면 오류를 알림';
ok !exists state()->{plan}, '검사에 실패하면 저장된 계획을 지움';
like post(': dev-flow plan docs/plans/good.md'), qr/검사를 통과/, '다시 통과';
like post(': dev-flow plan docs/plans/none.md'), qr/읽지 못했습니다/, '없는 파일을 보내면 알림';
ok !exists state()->{plan}, '읽지 못해도 저장된 계획을 지움';

# 고칠 부분이 있으면 다시 plan 신호
post(': dev-flow plan docs/plans/good.md');
$r = run_hook($home, 'PostToolUse', answered_input({ $approve[0][1] => '고칠 부분 있어요' }, @approve));
like ctx_of($r), qr/승인하지 않았습니다\(답: 고칠 부분 있어요\)/, '승인하지 않았다고 받은 답과 함께 알림';
like ctx_of($r), qr/계획서를 고친 뒤 `: dev-flow plan <경로>`로 다시 검사받습니다/, '고쳐서 다시 plan 신호를 보내라고 안내';
is state()->{phase}, 'plan', '여전히 plan 단계';
ok !exists state()->{plan}, '승인이 아닌 답을 받으면 저장된 계획을 지움';

# "승인"으로 시작하기만 하는 답은 승인이 아님
post(': dev-flow plan docs/plans/good.md');
$r = run_hook($home, 'PostToolUse', answered_input({ $approve[0][1] => '승인 전에 U3을 나눠 주세요' }, @approve));
is state()->{phase}, 'plan', '"승인 전에 ..." 답은 승인이 아님';
ok !exists state()->{plan}, '"승인 전에 ..." 답도 저장된 계획을 지움';
like ctx_of($r), qr/승인 전에 U3을 나눠 주세요/, '받은 답을 안내에 적음';

# 검사 뒤에 계획서가 바뀌면 승인하지 않음
post(': dev-flow plan docs/plans/good.md');
write_plan('good.md', decode_utf8($good_raw) =~ s/U4 \| 문서/U4 | 설정/r);
$r = run_hook($home, 'PostToolUse', answered_input({ $approve[0][1] => '승인 (추천)' }, @approve));
like ctx_of($r), qr/계획서가 검사 뒤에 바뀌었습니다/, '검사 뒤에 바뀐 계획서는 승인하지 않음';
like ctx_of($r), qr/: dev-flow plan /, '다시 검사받으라고 안내';
is state()->{phase}, 'plan', '바뀐 계획서면 plan 단계 유지';
ok !state()->{plan}{approved}, '바뀐 계획서면 승인 기록 없음';
like post(': dev-flow plan docs/plans/good.md'), qr/검사를 통과/, '바뀐 계획서를 다시 검사';

# 승인하면 implement로
$r = run_hook($home, 'PostToolUse', answered_input({ $approve[0][1] => '승인 (추천)' }, @approve));
like ctx_of($r), qr/구현 단계로 넘어갑니다/, '승인하면 구현 단계로 넘어간다고 알림';
is state()->{phase}, 'implement', 'implement 단계로';
is state()->{plan}{approved}, 1, '승인 기록';

ok !-e "$home/.claude/harness/logs/errors.log", '훅 실행 중 오류 기록이 없음'
    or diag do { open my $fh, '<', "$home/.claude/harness/logs/errors.log"; local $/; <$fh> };

# ---- cancel 하면 plan 상태를 지움 ----
is run_hook($home, 'PreToolUse', bash(': dev-flow cancel', 'p3'))->{code}, 2, '구현 단계의 cancel은 승인을 받으라고 막음';
my @cancel = [CANCEL_HEADER, '그만둘까요?', [['계속하기 (추천)', '이어 갑니다.'], ['그만두기', '흐름을 끝냅니다.']]];
run_hook($home, 'PostToolUse', { %{ answered_input({ $cancel[0][1] => '그만두기' }, @cancel) }, prompt_id => 'p3' });
is state()->{phase}, 'idle', 'cancel로 대기 단계';
ok !exists state()->{plan}, 'cancel 하면 plan 상태가 지워짐';

# ---- 흐름 도우미: 새 HOME에서 plan 단계까지 ----
sub to_plan_phase {
    run_hook($home, 'PreToolUse', bash(': dev-flow requirement 하나'));
    run_hook($home, 'PostToolUse', answered_input({ $confirm[0][1] => '맞아요' }, @confirm));
    post(': dev-flow table 목표=명확 범위=명확 하지않을것=명확 동작=명확 예외=명확 제약=명확 완료기준=명확 기존코드=해당없음');
    run_hook($home, 'PostToolUse', answered_input({ $end[0][1] => '마치기 (추천)' }, @end));
}
sub write_file { my ($path, $text) = @_; open my $fh, '>:encoding(UTF-8)', $path or die "$path: $!"; print $fh $text; close $fh }
sub set_state {
    my (%dev) = @_;
    my $f = "$home/.claude/harness/state/test-session.json";
    my $all = do { open my $fh, '<:raw', $f or die; local $/; JSON::PP->new->utf8->decode(<$fh>) };
    $all->{DevFlow}{$_} = $dev{$_} for keys %dev;
    open my $fh, '>:raw', $f or die; print $fh JSON::PP->new->utf8->encode($all); close $fh;
}
my $small_plan = "전체 테스트: `make test`\n\n| 단위 | 종류 | 선행 | 파일 | 테스트 |\n|---|---|---|---|---|\n| U1 | 코드 | - | a.c, t/a.t | make t1 |\n";

# 새 요구사항은 지금 흐름을 그만둔 뒤에 시작함
{
    local $home = new_home();
    local $work = tempdir(CLEANUP => 1);
    to_plan_phase();
    make_path("$work/docs/plans");
    write_plan('p.md', $small_plan);
    like post(': dev-flow plan docs/plans/p.md'), qr/검사를 통과/, '두 번째 계획 통과';
    ok state()->{plan}, '계획 저장';
    is run_hook($home, 'PreToolUse', bash(': dev-flow requirement 둘', 'p4'))->{code}, 2, 'plan 단계의 requirement는 승인 없이 막음';
    is state()->{phase}, 'plan', '막힌 requirement로는 단계가 바뀌지 않음';
    ok state()->{plan}, '막힌 requirement로는 plan 상태가 남음';
    run_hook($home, 'PostToolUse', { %{ answered_input({ $cancel[0][1] => '그만두기' }, @cancel) }, prompt_id => 'p4' });
    is state()->{phase}, 'idle', '그만두기로 흐름을 끝냄';
    ok !exists state()->{plan}, '그만두면 plan 상태가 지워짐';
    run_hook($home, 'PreToolUse', bash(': dev-flow requirement 둘', 'p4'));
    is state()->{phase}, 'confirm', '그만둔 뒤 새 요구사항 시작';
    ok !exists state()->{plan}, '새 흐름에는 plan 상태가 없음';
}

# ---- 저장소 루트(plan.root) ----
my $have_git = system('git --version >/dev/null 2>&1') == 0;
subtest 'git 저장소의 하위 폴더에서 일할 때 루트 기준으로 판정' => sub {
    plan skip_all => 'git이 없습니다' unless $have_git;
    local $home = new_home();
    my $repo = tempdir(CLEANUP => 1);
    system('git', 'init', '-q', $repo) == 0 or plan skip_all => 'git init 실패';
    make_path("$repo/sub", "$repo/docs/plans");
    local $work = "$repo/sub";
    to_plan_phase();
    is state()->{phase}, 'plan', 'plan 단계';
    is pre({ tool_name => 'Write', tool_input => { file_path => "$repo/docs/plans/p.md" } })->{code}, 0,
        'plan 신호 전: 하위 폴더로 cd해도 루트의 docs/plans/p.md(절대 경로) 쓰기는 통과';
    is pre({ tool_name => 'Write', tool_input => { file_path => "$repo/lib/Foo.pm" } })->{code}, 2, '루트의 코드 파일 쓰기는 막음';
    is pre({ tool_name => 'Bash', tool_input => { command => "mkdir -p $repo/docs/plans" } })->{code}, 0, '루트의 docs/plans 만들기는 통과';
    is pre({ tool_name => 'Bash', tool_input => { command => "mkdir -p $repo/lib" } })->{code}, 2, '루트의 다른 폴더 만들기는 막음';
    is sub_pre({ tool_name => 'Write', tool_input => { file_path => "$repo/docs/plans/p.md" } })->{code}, 0, '서브에이전트도 루트 기준으로 판정';

    write_file("$repo/docs/plans/p.md", $small_plan);
    like post(': dev-flow plan ../docs/plans/p.md'), qr/검사를 통과/, '상대 경로 계획서는 cwd 기준으로 풂';
    is state()->{plan}{root}, $repo, 'git 최상위 폴더를 plan.root에 저장(cwd와 같은 표기)';
    my $else = tempdir(CLEANUP => 1);
    is pre({ cwd => $else, tool_name => 'Write', tool_input => { file_path => "$repo/docs/plans/q.md" } })->{code}, 0,
        'plan 신호 뒤에는 저장된 plan.root로 판정';
    is pre({ cwd => $else, tool_name => 'Write', tool_input => { file_path => "$else/x.md" } })->{code}, 2,
        '저장된 루트 바깥 파일은 막음';
};

subtest 'git 저장소가 아니면 그때의 cwd가 루트' => sub {
    local $home = new_home();
    my $plain = tempdir(CLEANUP => 1);
    make_path("$plain/sub/docs/plans", "$plain/docs/plans");
    local $work = "$plain/sub";
    to_plan_phase();
    is pre({ tool_name => 'Write', tool_input => { file_path => "$plain/docs/plans/p.md" } })->{code}, 2,
        'cwd 바깥(위 폴더)의 계획서 쓰기는 막음';
    is pre({ tool_name => 'Write', tool_input => { file_path => 'docs/plans/p.md' } })->{code}, 0, 'cwd 아래 계획서 쓰기는 통과';
    write_plan('p.md', $small_plan);
    like post(': dev-flow plan docs/plans/p.md'), qr/검사를 통과/, '계획 통과';
    is state()->{plan}{root}, "$plain/sub", 'plan.root는 그때의 cwd';
};

# ---- 승인 질문의 단위 이름은 낱말 단위로 찾음 ----
subtest '승인 질문의 단위 이름 경계(E1과 E10)' => sub {
    local $home = new_home();
    local $work = tempdir(CLEANUP => 1);
    to_plan_phase();
    make_path("$work/docs/plans");
    write_plan('e.md', "전체 테스트: `make test`\n\n| 단위 | 종류 | 선행 | 파일 | 테스트 |\n|---|---|---|---|---|\n"
        . "| E1 | 코드 | - | a.c, t/a.t | make t1 |\n| E10 | 코드 | - | b.c, t/b.t | make t2 |\n");
    like post(': dev-flow plan docs/plans/e.md'), qr/검사를 통과/, '계획 통과';
    my $r = ask_pre([PLAN_HEADER, "진행할까요?\nE10: B를 만듭니다.", $opts]);
    is $r->{code}, 2, 'E10만 있으면 E1이 빠졌다고 막음';
    like $r->{err}, qr/다음 단위가 없습니다: E1\./, '빠진 단위 E1을 알림';
    $r = ask_pre([PLAN_HEADER, "진행할까요?\nE1x: A를 만듭니다.\nE10: B를 만듭니다.", $opts]);
    is $r->{code}, 2, '다른 낱말(E1x) 안의 E1도 인정하지 않음';
    is ask_pre([PLAN_HEADER, "진행할까요?\nE1: A를 만듭니다.\nE10: B를 만듭니다.", $opts])->{code}, 0, 'E1과 E10이 모두 있으면 통과';
    is ask_pre([PLAN_HEADER, "진행할까요? (E1)은 A, E10은 B를 만듭니다.", $opts])->{code}, 0, '괄호나 한글 조사가 붙어도 단위 이름으로 인정';
    is sub_pre({ %{ ask_input([PLAN_HEADER, '진행할까요?', $opts]) } })->{code}, 2, '서브에이전트의 승인 질문도 같은 기준으로 검사';
};

# ---- 검사 뒤에 계획서가 바뀌면 승인 질문을 막음 ----
subtest '승인 질문 전 계획서 MD5 확인' => sub {
    local $home = new_home();
    local $work = tempdir(CLEANUP => 1);
    to_plan_phase();
    make_path("$work/docs/plans");
    my $body = "전체 테스트: `make test`\n\n| 단위 | 종류 | 선행 | 파일 | 테스트 |\n|---|---|---|---|---|\n"
        . "| E1 | 코드 | - | a.c, t/a.t | make t1 |\n";
    write_plan('m.md', $body);
    like post(': dev-flow plan docs/plans/m.md'), qr/검사를 통과/, '계획 통과';
    my $ask = [PLAN_HEADER, "진행할까요?\nE1: A를 만듭니다.", $opts];
    is ask_pre($ask)->{code}, 0, '바뀌지 않은 계획서면 통과';
    write_plan('m.md', "$body\n덧붙인 줄\n");
    my $r = ask_pre($ask);
    is $r->{code}, 2, '검사 뒤에 바뀐 계획서면 승인 질문을 막음';
    like $r->{err}, qr/계획서가 검사 뒤에 바뀌었습니다/, '계획서가 바뀌었다고 알림';
    like $r->{err}, qr/: dev-flow plan /, '먼저 다시 검사받으라고 알림';
    is ask_pre(['다른 질문', '어느 쪽으로 할까요? 하나를 골라 주세요.', $opts])->{code}, 0, '다른 header 질문은 계획서가 바뀌어도 막지 않음';
    unlink "$work/docs/plans/m.md" or die;
    $r = ask_pre($ask);
    is $r->{code}, 2, '계획서를 읽지 못하면 승인 질문을 막음';
    like $r->{err}, qr/: dev-flow plan /, '읽지 못해도 다시 검사받으라고 알림';
    ok !-e "$home/.claude/harness/logs/errors.log", '계획서를 읽지 못해도 오류가 나지 않음';
};

# ---- 구현 중 계획 단계로 돌아온 뒤 서브에이전트가 멈추면 단위를 풂 ----
subtest '계획 단계의 on_subagent_stop' => sub {
    local $home = new_home();
    local $work = tempdir(CLEANUP => 1);
    to_plan_phase();
    make_path("$work/docs/plans");
    write_plan('p.md', "전체 테스트: `make test`\n\n| 단위 | 종류 | 선행 | 파일 | 테스트 |\n|---|---|---|---|---|\n"
        . "| U1 | 코드 | - | a.c, t/a.t | make t1 |\n| U2 | 코드 | - | b.c, t/b.t | make t2 |\n| U3 | 문서 | U1 | README.md | 읽어서 확인 |\n");
    like post(': dev-flow plan docs/plans/p.md'), qr/검사를 통과/, '계획 통과';
    run_hook($home, 'PostToolUse', answered_input({ $approve[0][1] => '승인(추천)' }, @approve));
    is state()->{phase}, 'implement', '띄어쓰기 없는 "승인(추천)"으로도 구현 단계로';
    my $t = time;
    set_state(work => {
        U1 => { status => 'active', agent => 'a7', assigned_at => $t, tdd => { stage => 'green' } },
        U2 => { status => 'active', agent => 'a8', assigned_at => $t },
        U3 => { status => 'done' },
    });
    like post(': dev-flow plan docs/plans/p.md'), qr/검사를 통과/, '구현 중 plan 신호로 다시 검사';
    is state()->{phase}, 'plan', '계획 단계로 돌아옴';
    my $r = run_hook($home, 'SubagentStop', { agent_id => 'a7', agent_type => 'general-purpose', cwd => $work });
    is $r->{code}, 0, 'SubagentStop 종료 코드 0';
    is((($r->{json} // {})->{decision}) // '', '', '멈춤을 막지 않음');
    is_deeply state()->{work}{U1}, { status => 'todo', tdd => { stage => 'green' } }, '멈춘 에이전트의 단위는 todo로, 묶음을 풀고 tdd 기록은 남김';
    is state()->{work}{U2}{agent}, 'a8', '다른 에이전트의 단위는 그대로';
    is state()->{work}{U2}{status}, 'active', '다른 에이전트의 단위 상태도 그대로';
    is state()->{work}{U3}{status}, 'done', '끝난 단위는 그대로';
    run_hook($home, 'SubagentStop', { agent_id => 'a9', agent_type => 'general-purpose', cwd => $work });
    is state()->{work}{U2}{agent}, 'a8', '단위가 없는 에이전트가 멈춰도 바뀌지 않음';
};

# ---- 프로젝트 명령: 저장, 통과 안내, 승인 질문 검사 ----
my $cmd_table = "전체 테스트: `make test`\n\n| 단위 | 종류 | 선행 | 파일 | 테스트 |\n|---|---|---|---|---|\n"
    . "| U1 | 코드 | - | a.c, t/a.t | make t1 |\n| U2 | 코드 | - | b.c, t/b.t | make t2 |\n";
my $cmd_section = "\n## 프로젝트 명령\n\n- `adb shell input tap` (U1, U2) 화면 탭\n- `adb shell uiautomator dump` (U1)\n";
subtest '프로젝트 명령' => sub {
    local $home = new_home();
    local $work = tempdir(CLEANUP => 1);
    to_plan_phase();
    make_path("$work/docs/plans");
    write_plan('c.md', $cmd_table . $cmd_section);
    my $msg = post(': dev-flow plan docs/plans/c.md');
    like $msg, qr/검사를 통과/, '명령을 선언한 계획 통과';
    is_deeply state()->{plan}{commands},
        [ { cmd => 'adb shell input tap', units => ['U1', 'U2'] }, { cmd => 'adb shell uiautomator dump', units => ['U1'] } ],
        '선언한 명령을 plan.commands에 저장';
    like $msg, qr/프로젝트 명령/, '통과 안내에 프로젝트 명령 목록';
    like $msg, qr/`adb shell input tap` \(U1, U2\)/, '통과 안내에 명령과 단위';
    like $msg, qr/`adb shell uiautomator dump` \(U1\)/, '통과 안내에 두 번째 명령과 단위';
    like $msg, qr/질문 문장에.*명령.*글자 그대로/, '승인 질문 문장에 명령을 글자 그대로 넣으라고 안내';

    my $units = "진행할까요?\nU1: A를 만듭니다.\nU2: B를 만듭니다.";
    my $r = ask_pre([PLAN_HEADER, $units, $opts]);
    is $r->{code}, 2, '명령이 빠진 승인 질문은 막음';
    like $r->{err}, qr/adb shell input tap/, '빠진 명령을 알림(첫째)';
    like $r->{err}, qr/adb shell uiautomator dump/, '빠진 명령을 알림(둘째)';
    $r = ask_pre([PLAN_HEADER, "$units\n명령: adb shell input tap", $opts]);
    is $r->{code}, 2, '명령 하나라도 빠지면 막음';
    like $r->{err}, qr/adb shell uiautomator dump/, '빠진 명령만 알림';
    unlike $r->{err}, qr/input tap/, '들어 있는 명령은 빠졌다고 하지 않음';
    $r = ask_pre([PLAN_HEADER, "$units\n명령: adb  shell input tap, ADB shell uiautomator dump", $opts]);
    is $r->{code}, 2, '글자가 다르면(공백, 대소문자) 명령으로 인정하지 않음';
    $r = ask_pre([PLAN_HEADER, "진행할까요?\nU1: A를 만듭니다.", $opts]);
    is $r->{code}, 2, '단위와 명령이 함께 빠지면 막음';
    like $r->{err}, qr/U2/, '빠진 단위도 알림';
    like $r->{err}, qr/adb shell input tap/, '빠진 명령도 알림';
    my $full = "$units\n명령: `adb shell input tap` (U1, U2), `adb shell uiautomator dump` (U1)";
    is ask_pre([PLAN_HEADER, $full, $opts])->{code}, 0, '단위와 명령이 모두 있으면 통과';
    is ask_pre([PLAN_HEADER, $units, [['승인 (추천)', 'adb shell input tap, adb shell uiautomator dump'], ['고칠 부분 있어요', '고칩니다.']]])->{code}, 2,
        '선택지 설명에만 명령이 있으면 막음';

    # 명령이 없는 계획: 목록은 비고 안내도 없음
    write_plan('n.md', $cmd_table);
    $msg = post(': dev-flow plan docs/plans/n.md');
    like $msg, qr/검사를 통과/, '명령이 없는 계획 통과';
    is_deeply state()->{plan}{commands}, [], '명령이 없으면 plan.commands는 빈 목록';
    unlike $msg, qr/프로젝트 명령/, '명령이 없으면 프로젝트 명령 안내를 생략';
    is ask_pre([PLAN_HEADER, $units, $opts])->{code}, 0, '명령이 없으면 단위만 있어도 통과';

    # 승인 뒤 명령을 더해 다시 제출하면 재승인이 필요
    run_hook($home, 'PostToolUse', answered_input({ $units => '승인 (추천)' }, [PLAN_HEADER, $units, $opts]));
    is state()->{phase}, 'implement', '승인하면 구현 단계';
    is state()->{plan}{approved}, 1, '승인 기록';
    write_plan('n.md', $cmd_table . $cmd_section);
    like post(': dev-flow plan docs/plans/n.md'), qr/검사를 통과/, '명령을 더한 계획서를 다시 제출';
    is state()->{phase}, 'plan', '다시 제출하면 계획 단계로 돌아옴';
    is state()->{plan}{approved}, 0, '다시 제출한 계획은 재승인 필요(approved=0)';
    is scalar @{ state()->{plan}{commands} }, 2, '다시 제출한 계획의 명령을 저장';
    ok !-e "$home/.claude/harness/logs/errors.log", '오류 기록 없음';
};

# ---- 루트 어긋남: <루트>/<기준 폴더>가 없으면 검사 오류 ----
my $base_plan = sub { "기준 폴더: `$_[0]`\n\n$cmd_table" };
subtest '기준 폴더가 루트 아래에 없으면 검사 오류' => sub {
    local $home = new_home();
    local $work = tempdir(CLEANUP => 1);
    to_plan_phase();
    make_path("$work/docs/plans", "$work/pkg");
    write_plan('b.md', $base_plan->('pkg'));
    like post(': dev-flow plan docs/plans/b.md'), qr/검사를 통과/, '루트 아래에 있는 기준 폴더는 통과';
    is state()->{plan}{base}, 'pkg', '기준 폴더 저장';
    write_plan('b.md', $base_plan->('nope/pkg'));
    my $msg = post(': dev-flow plan docs/plans/b.md');
    unlike $msg, qr/검사를 통과/, '루트 아래에 없는 기준 폴더는 통과하지 않음';
    like $msg, qr/고칠 점/, '검사 오류로 알림';
    like $msg, qr/\Q$work\E/, '지금 루트를 보여 줌';
    like $msg, qr/nope\/pkg/, '기준 폴더를 보여 줌';
    like $msg, qr/루트 기준으로 고치거나 지웁니다/, '기준 폴더를 루트 기준으로 고치거나 지우라고 안내';
    ok !exists state()->{plan}, '저장된 계획을 지움';
    write_file("$work/nope", "파일\n");
    write_plan('b.md', $base_plan->('nope'));
    unlike post(': dev-flow plan docs/plans/b.md'), qr/검사를 통과/, '기준 폴더가 폴더가 아니고 파일이면 통과하지 않음';
    write_plan('b.md', $cmd_table);
    like post(': dev-flow plan docs/plans/b.md'), qr/검사를 통과/, '기준 폴더가 없으면 검사하지 않음';
};

subtest '프로젝트 폴더에 git init 한 뒤 옛 루트 기준의 기준 폴더' => sub {
    plan skip_all => 'git이 없습니다' unless $have_git;
    local $home = new_home();
    my $top = tempdir(CLEANUP => 1);
    my $proj = "$top/Projects/app";
    make_path("$proj/docs/plans");
    system('git', 'init', '-q', $proj) == 0 or plan skip_all => 'git init 실패';
    local $work = $proj;
    to_plan_phase();
    write_plan('g.md', $base_plan->('Projects/app'));
    my $msg = post(': dev-flow plan docs/plans/g.md');
    unlike $msg, qr/검사를 통과/, '옛 루트 기준 기준 폴더는 통과하지 않음';
    like $msg, qr/\Q$proj\E/, 'git 최상위 폴더(지금 루트)를 보여 줌';
    like $msg, qr/Projects\/app/, '기준 폴더를 보여 줌';
    ok !exists state()->{plan}, '저장된 계획을 지움';
};

done_testing;
