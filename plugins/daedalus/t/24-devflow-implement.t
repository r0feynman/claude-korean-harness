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
use Harness::Module::DevFlow;
use Harness::DevFlow::Protocol qw(PLAN_HEADER AGENT_HEADER AGENT_WAIT);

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

is pre({ tool_name => 'Agent', tool_input => { subagent_type => 'general-purpose', prompt => '먼저 `: dev-flow unit U1`을 실행하고 U1을 구현' } })->{code}, 0,
    '단위를 알린 쓰기 에이전트는 통과';
is pre({ tool_name => 'Task', tool_input => { subagent_type => 'general-purpose', prompt => ': dev-flow unit U2' } })->{code}, 0, '단위를 알린 Task도 통과';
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

# =========================== U8: 에이전트 배정과 동시 상한 ===========================

# ---- Protocol 상수와 설정 ----
is AGENT_HEADER, '에이전트 추가', 'AGENT_HEADER';
is AGENT_WAIT, '기다리기', 'AGENT_WAIT';
like do { open my $fh, '<:encoding(UTF-8)', "$TestKit::ROOT/etc/dev-flow.conf" or die; local $/; <$fh> },
    qr/^agent_limit\s*=\s*5$/m, 'dev-flow.conf에 agent_limit 기본값';
{
    my $root = tempdir(CLEANUP => 1);
    make_path("$root/etc");
    open my $fh, '>', "$root/etc/dev-flow.conf" or die;
    print $fh "agent_limit = 3\n";
    close $fh;
    my $flow = Harness::Module::DevFlow->new(root => $root);
    my $st = Harness::Store->new(session => '')->scope('DevFlow');
    is $flow->slots($st)->limit, 3, '설정 agent_limit을 상한 기본값으로 씀';
    my $s = $flow->slots($st);
    $s->reserve;
    $flow->save_slots($st);
    is scalar @{ $st->get('agents')->{pending} }, 1, 'slots로 바꾼 값은 상태의 agents 칸에 남음';
    is(Harness::Module::DevFlow->new->slots($st)->limit, 5, '설정이 없으면 상한 5');
}

# ---- 훅 도우미 ----
sub agent_pre {
    my ($type, $prompt) = @_;
    pre({ tool_name => 'Agent', tool_input => { subagent_type => $type, prompt => $prompt // '조사' } });
}
sub sub_start { run_hook($home, 'SubagentStart', { agent_id => $_[0], agent_type => 'general-purpose', cwd => $work }) }
sub sub_stop  { run_hook($home, 'SubagentStop', { agent_id => $_[0], agent_type => 'general-purpose', cwd => $work }) }
sub agents    { state()->{agents} // {} }
sub running   { scalar keys %{ agents()->{running} // {} } }
sub pending   { scalar @{ agents()->{pending} // [] } }
my @more = [AGENT_HEADER, '에이전트를 더 띄울까요?', [['6개까지 허용 (추천)', '하나 더 띄웁니다.'], ['기다리기', '하나가 끝나기를 기다립니다.']]];
sub answer_more { ctx_of(run_hook($home, 'PostToolUse', answered_input({ $more[0][1] => $_[0] }, @more))) }

# ---- 구현 단계: 상한 ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan());
    for my $i (1 .. 5) {
        is agent_pre('Explore')->{code}, 0, "에이전트 ${i}번째 통과";
        is pending(), 1, "통과한 에이전트는 예약으로 셈 ($i)";
        sub_start("e$i");
        is pending(), 0, "SubagentStart로 예약이 실행 기록으로 바뀜 ($i)";
    }
    is running(), 5, '실행 중 5개';
    my $r = agent_pre('Explore');
    is $r->{code}, 2, '상한 5개에서 6번째 읽기 전용 에이전트도 막음';
    like $r->{err}, qr/실행 중 5개/, '막는 이유에 지금 수';
    like $r->{err}, qr/상한 5개/, '막는 이유에 상한';
    like $r->{err}, qr/에이전트 추가/, '승인 질문 header 안내';
    like $r->{err}, qr/6개까지 허용 \(추천\)/, '상한+1 선택지 안내';
    like $r->{err}, qr/기다리기/, '기다리기 선택지 안내';
    is pending(), 0, '막힌 에이전트는 예약하지 않음';

    $r = agent_pre('general-purpose', ': dev-flow unit U1');
    is $r->{code}, 2, '자리가 없으면 단위를 알린 쓰기 에이전트도 막음';
    ok !exists((state()->{work} // {})->{U1}), '자리가 없어 막히면 단위 상태를 바꾸지 않음';

    like prompt_text(), qr/실행 중 5개 \/ 상한 5개/, '안내문에 실행 중 수와 상한';

    sub_stop('e1');
    is running(), 4, 'SubagentStop으로 하나가 끝남';
    is agent_pre('Explore')->{code}, 0, '하나가 끝나면 다시 통과';
    sub_start('e6');
    is agent_pre('Explore')->{code}, 2, '다시 가득 차면 막음';

    like answer_more(AGENT_WAIT), qr/끝나기를 기다립니다/, '기다리기를 고르면 기다리라고 안내';
    is agents()->{limit}, undef, '기다리기는 상한을 바꾸지 않음';

    like answer_more('6개까지 허용 (추천)'), qr/상한을 6개로 올렸습니다.*이 요구사항이 끝날 때까지 유지됩니다/s, '승인하면 상한을 올렸다고 알림';
    is agents()->{limit}, 6, '상한 6 저장';
    is agent_pre('Explore')->{code}, 0, '상한을 올리면 6번째 통과';
    sub_start('e7');
    is agent_pre('Explore')->{code}, 2, '7번째는 다시 막음';
    like answer_more('5개까지 허용'), qr/상한 6개/, '지금 상한보다 작은 수는 올리지 않고 알림';
    is agents()->{limit}, 6, '상한은 그대로';
    like prompt_text(), qr/실행 중 6개 \/ 상한 6개/, '안내문에 올린 상한';

    bash_pre(': dev-flow cancel');
    is agents()->{limit}, undef, 'cancel 하면 상한을 되돌림';
    is running(), 6, 'cancel 해도 실행 중 기록은 남김';
    seed(phase => 'implement', plan => sample_plan(), agents => agents());
    like agent_pre('Explore')->{err}, qr/상한 5개/, '되돌린 뒤 상한은 5개';

    answer_more('7개까지 허용 (추천)');
    is agents()->{limit}, 7, '다시 올림';
    bash_pre(': dev-flow requirement 새 일');
    is agents()->{limit}, undef, '새 요구사항을 시작해도 상한을 되돌림';

    sub_stop("e$_") for 2 .. 7;
    is running(), 0, '모두 끝남';

    ok !-e "$home/.claude/harness/logs/errors.log", '훅 실행 중 오류 기록이 없음 (상한)'
        or diag do { open my $fh, '<', "$home/.claude/harness/logs/errors.log"; local $/; <$fh> };
}

# ---- 구현 단계: 쓰기 에이전트의 단위 배정 ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan());
    my $unchanged = sub { is_deeply state()->{work} // {}, {}, "$_[0]: 단위 상태를 바꾸지 않음" };

    my $r = agent_pre('general-purpose', 'U1을 구현합니다');
    is $r->{code}, 2, 'unit 표시가 없는 쓰기 에이전트는 막음';
    like $r->{err}, qr/: dev-flow unit <단위>/, '프롬프트에 단위 신호를 넣으라고 안내';
    $unchanged->('표시 없음');

    $r = agent_pre('general-purpose', '`: dev-flow unit U1` 다음 `: dev-flow unit U2`');
    is $r->{code}, 2, '단위가 둘이면 막음';
    like $r->{err}, qr/하나/, '한 단위만 맡기라고 안내';
    like $r->{err}, qr/U1, U2/, '찾은 단위를 알림';
    $unchanged->('단위 둘');

    $r = agent_pre('general-purpose', ': dev-flow unit U9');
    is $r->{code}, 2, '계획에 없는 단위는 막음';
    like $r->{err}, qr/U9.*계획에 없/s, '계획에 없다고 알림';
    $unchanged->('없는 단위');

    $r = agent_pre('general-purpose', ': dev-flow unit U3');
    is $r->{code}, 2, '선행이 안 끝난 단위는 막음';
    like $r->{err}, qr/선행/, '선행 때문이라고 알림';
    like $r->{err}, qr/U1, U2/, '끝나지 않은 선행 단위를 알림';
    like $r->{err}, qr/지금 시작할 수 있는 단위: U1, U2/, '지금 시작할 수 있는 단위를 알림';
    $unchanged->('선행 미완료');
    is pending(), 0, '막힌 에이전트는 예약하지 않음';

    $r = agent_pre('general-purpose', "가장 먼저 Bash로 `: dev-flow unit U1`을 실행합니다.\n그다음 `: dev-flow unit U1` 단위의 테스트를 씁니다.");
    is $r->{code}, 0, '같은 단위를 두 번 적어도 한 단위로 보고 통과';
    is state()->{work}{U1}{status}, 'active', '통과하면 단위가 active';
    ok !defined state()->{work}{U1}{agent}, '아직 맡은 에이전트는 모름';
    is pending(), 1, '통과한 쓰기 에이전트는 예약';

    $r = agent_pre('general-purpose', ': dev-flow unit U1');
    is $r->{code}, 2, '이미 active인 단위는 막음';
    like $r->{err}, qr/이미/, '이미 맡겼다고 알림';

    seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'done' }, U2 => { status => 'active' } });
    $r = agent_pre('general-purpose', ': dev-flow unit U1');
    is $r->{code}, 2, '끝난 단위는 막음';
    like $r->{err}, qr/끝났/, '끝났다고 알림';
    is state()->{work}{U1}{status}, 'done', '막혀도 끝난 상태 그대로';
    is agent_pre('Explore', '조사만')->{code}, 0, '읽기 전용 에이전트는 단위 표시 없이 통과';
    is_deeply state()->{work}, { U1 => { status => 'done' }, U2 => { status => 'active' } }, '읽기 전용 에이전트는 단위 상태를 바꾸지 않음';

    seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'done' }, U2 => { status => 'done' } });
    is agent_pre('general-purpose', ': dev-flow unit U3')->{code}, 0, '선행이 모두 끝나면 통과';
    is state()->{work}{U3}{status}, 'active', 'U3 active';

    ok !-e "$home/.claude/harness/logs/errors.log", '훅 실행 중 오류 기록이 없음 (배정)'
        or diag do { open my $fh, '<', "$home/.claude/harness/logs/errors.log"; local $/; <$fh> };
}

# ---- 구현 단계가 아니면 개수만 세고 막지 않음 ----
{
    local $home = new_home();
    for my $i (1 .. 6) {
        is agent_pre('Explore')->{code}, 0, "idle에서 에이전트 ${i}번째 통과";
        sub_start("i$i");
    }
    is running(), 6, 'idle에서도 실행 중 수를 셈';
    is state()->{phase} // 'idle', 'idle', '여전히 idle';
    bash_pre(': dev-flow task');
    is agent_pre('general-purpose', '아무 일')->{code}, 0, 'idle에서 쓰기 에이전트도 상한과 단위 표시 없이 통과';
    is pending(), 1, 'idle의 쓰기 에이전트도 예약으로 셈';
    sub_start('no-reserve-left');
    is pending(), 0, '예약이 실행 기록으로 바뀜';
    run_hook($home, 'SubagentStart', { agent_type => 'general-purpose', cwd => $work });
    is running(), 7, 'agent_id가 없는 SubagentStart는 건너뜀';

    seed(phase => 'plan', plan => sample_plan(0), agents => agents());
    is agent_pre('general-purpose', ': dev-flow unit U1')->{code}, 2, '계획 단계는 쓰기 에이전트를 막음';
    is pending(), 0, '단계에서 막힌 에이전트는 예약하지 않음';
}

done_testing;
