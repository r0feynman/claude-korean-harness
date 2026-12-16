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
use Harness::Store;
use Harness::DevFlow::Phase::Implement;
use Harness::DevFlow::Protocol qw(PLAN_HEADER);

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
local $ENV{CLAUDE_HARNESS_DISABLE} = 'AskDecision';

# 계획: U1, U2는 병렬, U3은 둘 다 끝나야, U4(문서)는 U3 다음
sub sample_plan {
    my ($approved) = @_;
    return {
        path => '/work/docs/plans/p.md', full_test => 'prove -l t/', approved => $approved // 1,
        units => [
            { id => 'U1', kind => '코드', deps => [],           files => ['lib/A.pm', 't/a.t'], test => 'prove -l t/a.t' },
            { id => 'U2', kind => '코드', deps => [],           files => ['lib/B.pm', 't/b.t'], test => 'prove -l t/b.t' },
            { id => 'U3', kind => '코드', deps => ['U1', 'U2'], files => ['lib/A.pm', 'lib/B.pm'], test => 'prove -l t/a.t t/b.t' },
            { id => 'U4', kind => '문서', deps => ['U3'],       files => ['README.md'], test => '읽어서 확인' },
        ],
    };
}

# ---- 단계 객체: 진행 상태 읽기와 쓰기 ----
my $phase = Harness::DevFlow::Phase::Implement->new(config => Harness::Config->new);
is $phase->name, 'implement', '단계 이름';
{
    my $st = Harness::Store->new(session => '')->scope('DevFlow');
    $st->set(plan => sample_plan());
    is_deeply $phase->work($st), {}, 'work가 비어 있으면 빈 해시';
    is $phase->unit_status($st, $_), 'todo', "work가 비어 있으면 ${_}은 todo" for qw(U1 U2 U3 U4);
    is_deeply [ $phase->ready_units($st) ], [qw(U1 U2)], '선행이 없는 단위만 시작할 수 있음';

    $phase->set_unit($st, 'U1', status => 'active', agent => 'a1');
    is $phase->unit_status($st, 'U1'), 'active', 'set_unit으로 상태를 씀';
    is $st->get('work')->{U1}{agent}, 'a1', 'set_unit의 다른 칸도 저장';
    is_deeply [ $phase->ready_units($st) ], ['U2'], 'active 단위는 시작할 수 있는 목록에서 빠짐';

    $phase->set_unit($st, 'U1', status => 'done');
    is $st->get('work')->{U1}{agent}, 'a1', 'set_unit은 다른 칸을 남김';
    is_deeply [ $phase->ready_units($st) ], ['U2'], '선행 하나만 끝나면 U3은 아직';
    $phase->set_unit($st, 'U2', status => 'done');
    is_deeply [ $phase->ready_units($st) ], ['U3'], '선행이 모두 끝나면 U3 시작 가능';
    is_deeply [ $phase->test_commands($st) ], ['prove -l t/a.t', 'prove -l t/b.t', 'prove -l t/a.t t/b.t', '읽어서 확인', 'prove -l t/'],
        '계획의 단위 테스트와 전체 테스트 명령';
}

# ---- 훅 도우미 ----
our $home = new_home();
our $work = tempdir(CLEANUP => 1);
my $state_file = sub { "$home/.claude/harness/state/test-session.json" };
sub seed {
    my (%dev) = @_;
    make_path("$home/.claude/harness/state");
    open my $fh, '>:raw', $state_file->() or die;
    print $fh JSON::PP->new->utf8->encode({ DevFlow => { title => '알림', kind => 'requirement', phase_since => time, %dev } });
    close $fh;
}
sub state { open my $fh, '<:raw', $state_file->() or die; local $/; JSON::PP->new->utf8->decode(<$fh>)->{DevFlow} }
sub ctx_of { ($_[0]{json} // {})->{hookSpecificOutput}{additionalContext} // '' }
sub prompt_text { my $r = run_hook($home, 'UserPromptSubmit', { prompt_id => 'p9', cwd => $work }); ctx_of($r) || $r->{out} }
sub pre { run_hook($home, 'PreToolUse', { prompt_id => 'p2', cwd => $work, %{ $_[0] } }) }
sub bash_pre { pre({ tool_name => 'Bash', tool_input => { command => $_[0] } }) }
sub sub_pre { pre({ agent_id => 'agent-1', agent_type => 'general-purpose', %{ $_[0] } }) }

# ---- 계획 승인 → 구현 단계, 승인 안내에 구현 단계 안내가 붙음 ----
seed(phase => 'plan', plan => sample_plan(0));
my @approve = [PLAN_HEADER, '이 순서로 진행할까요?', [['승인 (추천)', '구현을 시작합니다.'], ['고칠 부분 있어요', '계획서를 고칩니다.']]];
my $r = run_hook($home, 'PostToolUse', answered_input({ $approve[0][1] => '승인 (추천)' }, @approve));
my $msg = ctx_of($r);
is state()->{phase}, 'implement', '승인하면 implement 단계';
like $msg, qr/구현 단계로 넘어갑니다/, '넘어간다고 알림';
like $msg, qr/구현 단계입니다/, '승인 안내에 구현 단계 안내가 붙음';
like $msg, qr/오케스트레이터/, '오케스트레이터 역할 안내';
like $msg, qr/: dev-flow unit <단위>/, '단위 알리기 신호 안내';
like $msg, qr/지금 시작할 수 있는 단위: U1, U2/, '승인 직후 시작할 수 있는 단위';

# ---- UserPromptSubmit 안내 ----
my $g = prompt_text();
like $g, qr/구현 단계입니다/, '구현 단계 안내';
like $g, qr/요구사항: 알림/, '제목 표시';
like $g, qr/\| 단위 \| 종류 \| 상태 \|/, '진행 표 머리';
like $g, qr/\| U1 \| 코드 \| 대기 \|/, 'U1 대기';
like $g, qr/\| U4 \| 문서 \| 대기 \|/, 'U4 대기';
like $g, qr/지금 시작할 수 있는 단위: U1, U2/, '시작할 수 있는 단위';
like $g, qr/서브에이전트/, '서브에이전트에게 맡긴다고 안내';
like $g, qr/5개/, '동시 실행 상한 안내';
like $g, qr/표/, '단위가 끝날 때마다 표로 보고하라고 안내';
like $g, qr/전체 테스트: prove -l t\//, '전체 테스트 명령 표시';

seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'done' }, U2 => { status => 'active' } });
$g = prompt_text();
like $g, qr/\| U1 \| 코드 \| 완료 \|/, 'done은 완료';
like $g, qr/\| U2 \| 코드 \| 진행 중 \|/, 'active는 진행 중';
like $g, qr/\| U3 \| 코드 \| 대기 \|/, 'todo는 대기';
like $g, qr/지금 시작할 수 있는 단위: 없음/, '시작할 수 있는 단위가 없으면 없음';

seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'done' }, U2 => { status => 'done' } });
like prompt_text(), qr/지금 시작할 수 있는 단위: U3/, '선행이 끝나면 U3 시작 가능';

# ---- 메인 세션 규칙 ----
seed(phase => 'implement', plan => sample_plan());
$r = pre({ tool_name => 'Write', tool_input => { file_path => "$work/lib/A.pm" } });
is $r->{code}, 2, '메인 세션의 코드 Write는 막음';
like $r->{err}, qr/구현 단계에서 메인 세션은 코드를 직접 고치지 않습니다/, '막는 이유: 메인 세션은 코드를 고치지 않음';
like $r->{err}, qr/서브에이전트에게 맡깁니다/, '막는 이유: 서브에이전트에게 맡김';
like $r->{err}, qr/lib\/A\.pm/, '막는 이유에 경로';
is pre({ tool_name => 'Edit', tool_input => { file_path => 't/a.t' } })->{code}, 2, '메인 세션의 테스트 Edit도 막음';
is pre({ tool_name => 'Write', tool_input => { file_path => "$work/docs/notes.txt" } })->{code}, 0, 'docs/ 쓰기는 통과';
is pre({ tool_name => 'Edit', tool_input => { file_path => 'docs/plans/p.md' } })->{code}, 0, '계획서 고치기는 통과';
is pre({ tool_name => 'Write', tool_input => { file_path => 'README.md' } })->{code}, 0, '*.md 쓰기는 통과';
is pre({ tool_name => 'Read', tool_input => { file_path => 'lib/A.pm' } })->{code}, 0, '읽기 도구는 통과';

is bash_pre('prove -l t/a.t')->{code}, 0, '단위 테스트 명령은 통과';
is bash_pre('prove -l t/a.t t/b.t')->{code}, 0, '다른 단위 테스트 명령도 통과';
is bash_pre('prove -l t/')->{code}, 0, '전체 테스트 명령은 통과';
is bash_pre('cd sub && prove -l t/')->{code}, 0, 'cd 뒤 전체 테스트도 통과';
is bash_pre('git add -A && git commit -m "U1 완료"')->{code}, 0, 'git 명령은 통과';
is bash_pre('gh pr create --title x')->{code}, 0, 'gh 명령은 통과';
is bash_pre('ls -la')->{code}, 0, '읽기 전용 Bash는 통과';
$r = bash_pre('rm -rf lib');
is $r->{code}, 2, '바꾸는 Bash는 막음';
like $r->{err}, qr/서브에이전트에게 맡깁니다/, 'Bash를 막을 때도 서브에이전트에게 맡긴다고 알림';
is bash_pre("perl -pi -e 's/a/b/' lib/A.pm")->{code}, 2, '파일을 고치는 perl 한 줄 코드는 막음';
is bash_pre('prove -l t/zzz.t')->{code}, 2, '계획에 없는 테스트 명령은 막음';

is pre({ tool_name => 'Agent', tool_input => { subagent_type => 'general-purpose', prompt => 'U1을 구현' } })->{code}, 0,
    '쓰기 에이전트는 지금은 통과 (U8에서 규칙을 더함)';
is pre({ tool_name => 'Task', tool_input => { subagent_type => 'general-purpose' } })->{code}, 0, 'Task도 통과';
is pre({ tool_name => 'Agent', tool_input => { subagent_type => 'Explore' } })->{code}, 0, '읽기 전용 에이전트는 통과';

# ---- 하위 에이전트는 이 단위에서 막지 않음 ----
is sub_pre({ tool_name => 'Write', tool_input => { file_path => "$work/lib/A.pm" } })->{code}, 0, '서브에이전트의 코드 Write는 통과';
is sub_pre({ tool_name => 'Edit', tool_input => { file_path => 't/a.t' } })->{code}, 0, '서브에이전트의 테스트 Edit은 통과';
is sub_pre({ tool_name => 'Bash', tool_input => { command => 'rm -rf tmp' } })->{code}, 0, '서브에이전트의 바꾸는 Bash는 통과';

ok !-e "$home/.claude/harness/logs/errors.log", '훅 실행 중 오류 기록이 없음'
    or diag do { open my $fh, '<', "$home/.claude/harness/logs/errors.log"; local $/; <$fh> };

# ---- cancel과 새 요구사항은 진행 상태(work)를 지움 ----
seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'done' } });
bash_pre(': dev-flow cancel');
is state()->{phase}, 'idle', 'cancel로 대기 단계';
ok !exists state()->{work}, 'cancel 하면 work가 지워짐';

seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'done' } });
bash_pre(': dev-flow requirement 다른 일');
is state()->{phase}, 'confirm', '새 요구사항 시작';
ok !exists state()->{work}, '새 요구사항을 시작하면 work가 지워짐';

done_testing;
