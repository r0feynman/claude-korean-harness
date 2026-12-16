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

# ---- 하위 에이전트: 바꾸지 않는 도구는 통과 (단위 규칙은 U9 절에서 확인) ----
is sub_pre({ tool_name => 'Read', tool_input => { file_path => "$work/lib/A.pm" } })->{code}, 0, '서브에이전트의 읽기는 통과';
is sub_pre({ tool_name => 'Bash', tool_input => { command => 'ls -la' } })->{code}, 0, '서브에이전트의 읽기 전용 Bash는 통과';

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

# =========================== U9: 서브에이전트 TDD 관문 ===========================

# ---- 훅 도우미 ----
sub as_pre  { my ($id, $in) = @_; run_hook($home, 'PreToolUse',  { cwd => $work, agent_id => $id, agent_type => 'general-purpose', %$in }) }
sub as_post { my ($id, $in) = @_; run_hook($home, 'PostToolUse', { cwd => $work, agent_id => $id, agent_type => 'general-purpose', %$in }) }
sub as_write { my ($id, $path) = @_; as_pre($id, { tool_name => 'Write', tool_input => { file_path => $path, content => 'x' } }) }
sub as_bash  { my ($id, $cmd) = @_; as_pre($id, { tool_name => 'Bash', tool_input => { command => $cmd } }) }
# 신호는 PreToolUse를 통과한 뒤 PostToolUse에서 처리합니다.
sub as_signal {
    my ($id, $cmd) = @_;
    my $in = { tool_name => 'Bash', tool_input => { command => $cmd } };
    my $pre = defined $id ? as_pre($id, $in) : pre($in);
    is $pre->{code}, 0, "신호 PreToolUse 통과: $cmd";
    return ctx_of(defined $id ? as_post($id, $in) : run_hook($home, 'PostToolUse', { cwd => $work, %$in }));
}
# 테스트 실행 결과: stdout을 주고 PostToolUse 안내를 돌려받음
sub as_run {
    my ($id, $cmd, $stdout) = @_;
    ctx_of(as_post($id, { tool_name => 'Bash', tool_input => { command => $cmd }, tool_response => { stdout => $stdout, stderr => '' } }));
}
sub unit_of { state()->{work}{ $_[0] } // {} }
my $RUN = 'prove -l t/a.t; echo "dev-flow-exit=$?"';

{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan());
    is agent_pre('general-purpose', '가장 먼저 `: dev-flow unit U1`을 실행합니다')->{code}, 0, '메인 세션이 U1을 배정';
    sub_start('agent-1');

    # 묶기 전
    my $r = as_write('agent-1', "$work/t/a.t");
    is $r->{code}, 2, '단위를 알리기 전 서브에이전트의 쓰기는 막음';
    like $r->{err}, qr/먼저 `: dev-flow unit <단위>`를 실행해 맡은 단위를 알립니다/, '단위를 먼저 알리라고 안내';
    is as_bash('agent-1', 'touch x')->{code}, 2, '단위를 알리기 전 바꾸는 Bash도 막음';
    is as_bash('agent-1', 'ls')->{code}, 0, '단위를 알리기 전에도 읽기 전용 Bash는 통과';

    # 메인 세션이 보내면 안내만
    like as_signal(undef, ': dev-flow unit U1'), qr/작업 단위를 맡은 서브에이전트가 보냅니다/, '메인 세션의 unit 신호는 안내만';
    ok !defined unit_of('U1')->{agent}, '메인 세션의 신호로는 묶지 않음';

    # 묶기
    my $msg = as_signal('agent-1', ': dev-flow unit U1');
    is unit_of('U1')->{agent}, 'agent-1', 'unit 신호로 에이전트를 단위에 묶음';
    is unit_of('U1')->{tdd}{stage}, 'red', '코드 단위는 TDD 상태를 red로 시작';
    like $msg, qr/U1/, '맡은 단위를 알림';
    like $msg, qr/lib\/A\.pm, t\/a\.t/, '고칠 수 있는 파일 목록';
    like $msg, qr/red.*green.*refactor/s, 'TDD 순서 안내';
    like $msg, qr/^\Q$RUN\E$/m, '테스트 실행 명령 형식 안내';
    like $msg, qr/cd <폴더> && /, 'cd 앞붙이기 안내';
    like $msg, qr/: dev-flow done U1/, '끝낼 때 보낼 신호 안내';

    # 다른 에이전트, 맡기지 않은 단위, 없는 단위
    like as_signal('agent-2', ': dev-flow unit U1'), qr/다른 에이전트/, '다른 에이전트가 맡은 단위는 묶지 않음';
    is unit_of('U1')->{agent}, 'agent-1', '여전히 agent-1에게 묶임';
    like as_signal('agent-2', ': dev-flow unit U2'), qr/맡기지 않았/, '메인 세션이 맡기지 않은 단위는 묶지 않음';
    ok !defined unit_of('U2')->{agent}, 'U2는 묶이지 않음';
    like as_signal('agent-2', ': dev-flow unit U9'), qr/계획에 없/, '계획에 없는 단위는 묶지 않음';
    like as_signal('agent-2', ': dev-flow unit'), qr/단위 이름/, '단위 이름이 없으면 안내';
    is as_write('agent-2', "$work/t/a.t")->{code}, 2, '묶이지 않은 에이전트는 여전히 막음';

    # red
    $r = as_write('agent-1', "$work/lib/A.pm");
    is $r->{code}, 2, 'red에서 구현 파일 쓰기는 막음';
    like $r->{err}, qr/red 단계/, 'red 단계라서 막았다고 알림';
    is as_write('agent-1', "$work/t/a.t")->{code}, 0, 'red에서 테스트 파일 쓰기는 통과';
    is as_pre('agent-1', { tool_name => 'Edit', tool_input => { file_path => 't/a.t' } })->{code}, 0, '상대 경로 테스트 Edit도 통과';
    $r = as_write('agent-1', "$work/lib/C.pm");
    is $r->{code}, 2, '계획에 없는 파일은 막음';
    like $r->{err}, qr/계획에 없는 파일입니다. 메인 세션에 계획 수정을 요청합니다/, '계획 수정을 요청하라고 안내';
    is as_write('agent-1', "$work/t/zz.t")->{code}, 2, '계획에 없는 테스트 파일도 막음';
    is as_write('agent-1', "$work/plugins/daedalus/t/a.t")->{code}, 0, '하위 폴더 기준 경로도 같은 파일로 봄';
    like as_write('agent-1', "$work/plugins/daedalus/lib/A.pm")->{err}, qr/red 단계/, '하위 폴더 기준 구현 파일도 red 규칙으로 판정';
    is as_write('agent-1', "$work/xlib/A.pm")->{code}, 2, '경로 조각 경계가 다르면 다른 파일';

    $r = as_bash('agent-1', 'rm -rf x');
    is $r->{code}, 2, 'red에서 다른 바꾸는 Bash는 막음';
    like $r->{err}, qr/red 단계에서는 테스트를 쓰고 실행하는 일만 합니다/, 'red Bash 이유';
    is as_bash('agent-1', $RUN)->{code}, 0, 'red에서 테스트 실행 명령은 통과';
    is as_bash('agent-1', "cd $work/plugins/daedalus && $RUN")->{code}, 0, 'cd를 앞에 붙인 테스트 실행 명령도 통과';
    is as_bash('agent-1', "cd x; rm -rf y && $RUN")->{code}, 2, 'cd 자리에 다른 명령을 끼우면 막음';
    is as_bash('agent-1', "prove -l t/b.t; echo \"dev-flow-exit=\$?\"")->{code}, 2, '다른 단위의 테스트 명령은 막음';
    is as_bash('agent-1', 'git status')->{code}, 0, 'red에서도 읽기 전용 Bash는 통과';

    # 같은 에이전트가 다시 보내도 TDD 상태를 지우지 않음
    unlike as_signal('agent-1', ': dev-flow unit U1'), qr/다른 에이전트/, '같은 에이전트가 다시 보내면 괜찮음';

    # red → green
    is as_run('agent-1', 'ls', "a\n"), '', '테스트 명령이 아닌 Bash는 기록하지 않음';
    $msg = as_run('agent-1', $RUN, "not ok 1\ndev-flow-exit=1\n");
    is unit_of('U1')->{tdd}{stage}, 'green', '실패하면 green으로';
    like $msg, qr/red를 확인했습니다/, 'record_run 안내를 돌려줌';
    like $msg, qr/지금 단계: green/, '지금 단계를 알림';
    is unit_of('U1')->{agent}, 'agent-1', '기록 뒤에도 묶임 유지';

    # green
    $r = as_write('agent-1', "$work/t/a.t");
    is $r->{code}, 2, 'green에서 테스트 파일은 막음';
    like $r->{err}, qr/green 단계/, 'green 잠금 이유';
    is as_write('agent-1', "$work/lib/A.pm")->{code}, 0, 'green에서 구현 파일은 통과';
    is as_bash('agent-1', 'rm -rf tmp')->{code}, 0, 'green에서는 다른 바꾸는 Bash도 통과';

    $msg = as_run('agent-1', $RUN, "ok 1\n");
    like $msg, qr/dev-flow-exit/, '종료 코드를 못 읽으면 형식을 다시 안내';
    is unit_of('U1')->{tdd}{stage}, 'green', '못 읽으면 단계를 바꾸지 않음';

    $msg = as_run('agent-1', "cd $work && $RUN", "dev-flow-exit=1 (이전)\nok 1\ndev-flow-exit=0\n");
    is unit_of('U1')->{tdd}{stage}, 'refactor', '마지막 종료 코드 0이면 refactor로';
    like $msg, qr/green을 확인했습니다/, 'green 확인 안내';

    # refactor
    is unit_of('U1')->{tdd}{stale}, 0, 'refactor 시작은 stale 아님';
    is as_write('agent-1', "$work/plugins/daedalus/lib/A.pm")->{code}, 0, 'refactor에서 구현 파일 통과';
    is unit_of('U1')->{tdd}{stale}, 1, 'refactor에서 고치면 stale';
    is as_write('agent-1', "$work/t/a.t")->{code}, 0, 'refactor에서 테스트 파일도 통과';
    as_run('agent-1', $RUN, "dev-flow-exit=0\n");
    is unit_of('U1')->{tdd}{stale}, 0, '다시 통과하면 stale 해제';
    is unit_of('U1')->{tdd}{stage}, 'refactor', '여전히 refactor';

    # 이미 단위를 맡은 에이전트는 다른 단위를 묶지 않음
    seed(phase => 'implement', plan => sample_plan(), work => { %{ state()->{work} }, U2 => { status => 'active' } });
    like as_signal('agent-1', ': dev-flow unit U2'), qr/이미 U1/, '한 에이전트는 단위 하나만 맡음';
    ok !defined unit_of('U2')->{agent}, 'U2는 묶이지 않음';

    ok !-e "$home/.claude/harness/logs/errors.log", '훅 실행 중 오류 기록이 없음 (TDD 관문)'
        or diag do { open my $fh, '<', "$home/.claude/harness/logs/errors.log"; local $/; <$fh> };
}

# ---- 문서 단위는 TDD 없이 파일 목록만 봄 ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan(),
        work => { map({ ($_ => { status => 'done' }) } qw(U1 U2 U3)), U4 => { status => 'active' } });
    my $msg = as_signal('doc-1', ': dev-flow unit U4');
    is unit_of('U4')->{agent}, 'doc-1', '문서 단위도 묶음';
    ok !exists unit_of('U4')->{tdd}, '문서 단위는 TDD 상태가 없음';
    like $msg, qr/README\.md/, '파일 목록 안내';
    like $msg, qr/: dev-flow done U4/, '끝낼 때 보낼 신호 안내';
    is as_write('doc-1', "$work/README.md")->{code}, 0, '문서 단위의 파일은 바로 통과';
    like as_write('doc-1', "$work/lib/A.pm")->{err}, qr/계획에 없는 파일입니다/, '목록에 없는 파일은 막음';
    is as_bash('doc-1', 'rm -rf tmp')->{code}, 0, '문서 단위는 Bash를 막지 않음';
}

# =========================== U10: 단위 완료와 전체 완료 ===========================

sub stop_as { my ($id, $active) = @_; run_hook($home, 'SubagentStop', { cwd => $work, agent_id => $id, agent_type => 'general-purpose', stop_hook_active => $active ? JSON::PP::true : JSON::PP::false }) }
sub decision { (($_[0]{json} // {})->{decision}) // '' }
my @ALL_DONE = map { ($_ => { status => 'done' }) } qw(U1 U2 U3 U4);

like do { open my $fh, '<:encoding(UTF-8)', "$TestKit::ROOT/etc/dev-flow.conf" or die; local $/; <$fh> },
    qr/^assign_ttl\s*=\s*600$/m, 'dev-flow.conf에 assign_ttl 기본값';

# ---- 코드 단위 done ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan());
    agent_pre('general-purpose', ': dev-flow unit U1');
    ok state()->{work}{U1}{assigned_at}, '배정할 때 assigned_at 기록';
    sub_start('a1');
    as_signal('a1', ': dev-flow unit U1');

    like as_signal('a1', ': dev-flow done U1'), qr/red 단계입니다/, 'red에서는 done을 거부';
    is unit_of('U1')->{status}, 'active', '거부하면 그대로 active';
    like as_signal(undef, ': dev-flow done U1'), qr/red 단계입니다/, '메인 세션이 보내도 코드 단위는 TDD를 통과해야 함';
    like as_signal('a2', ': dev-flow done U1'), qr/맡은 단위만/, '다른 서브에이전트는 남의 단위를 끝낼 수 없음';

    as_write('a1', "$work/t/a.t");
    as_run('a1', $RUN, "dev-flow-exit=1\n");
    like as_signal('a1', ': dev-flow done U1'), qr/green 단계입니다/, 'green에서도 done을 거부';
    as_write('a1', "$work/lib/A.pm");
    as_run('a1', $RUN, "dev-flow-exit=0\n");
    as_write('a1', "$work/lib/A.pm");
    like as_signal('a1', ': dev-flow done U1'), qr/다시 돌려 통과/, 'refactor에서 stale이면 거부';
    as_run('a1', $RUN, "dev-flow-exit=0\n");

    my $msg = as_signal('a1', ': dev-flow done U1');
    like $msg, qr/U1.*끝냈습니다/, 'refactor이고 stale이 아니면 끝냄';
    is unit_of('U1')->{status}, 'done', 'status done';
    is unit_of('U1')->{tdd}{stage}, 'done', 'tdd도 done';
    ok !exists unit_of('U1')->{agent}, '에이전트 묶음을 풂';
    like $msg, qr/\| U1 \| 코드 \| 완료 \|/, '진행 표에 완료';
    like $msg, qr/\| U2 \| 코드 \| 대기 \|/, '진행 표에 남은 단위';
    like $msg, qr/지금 시작할 수 있는 단위: U2/, '이제 시작할 수 있는 단위';
    like $msg, qr/사용자에게 진행 표를 보여 줍니다/, '진행 표를 보여 주라고 안내';
    unlike $msg, qr/dev-flow complete/, '남은 단위가 있으면 complete 안내는 없음';
    like as_signal('a1', ': dev-flow done U1'), qr/이미 끝났/, '끝난 단위는 다시 끝내지 않음';
    is as_write('a1', "$work/lib/A.pm")->{code}, 2, '끝낸 뒤에는 묶음이 풀려 쓰기를 막음';

    is decision(stop_as('a1')), '', '단위를 끝낸 에이전트의 SubagentStop은 막지 않음';
    is running(), 0, '끝난 에이전트는 개수에서 빠짐';
    like as_signal(undef, ': dev-flow done U9'), qr/계획에 없/, '없는 단위';
    like as_signal(undef, ': dev-flow done'), qr/단위 이름/, '단위 이름이 없으면 안내';
}

# ---- 문서 단위 done ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan(), work => { map({ ($_ => { status => 'done' }) } qw(U1 U2)) });
    like as_signal(undef, ': dev-flow done U4'), qr/선행/, '선행이 끝나지 않은 단위는 끝낼 수 없음';
    seed(phase => 'implement', plan => sample_plan(), work => { map({ ($_ => { status => 'done' }) } qw(U1 U2 U3)), U4 => { status => 'active', agent => 'd1' } });
    like as_signal('d2', ': dev-flow done U4'), qr/맡은 단위만/, '남의 문서 단위도 끝낼 수 없음';
    my $msg = as_signal('d1', ': dev-flow done U4');
    is unit_of('U4')->{status}, 'done', '문서 단위는 TDD 없이 바로 끝냄';
    like $msg, qr/모든 단위가 끝났습니다/, '모두 끝났다고 알림';
    like $msg, qr/prove -l t\//, '전체 테스트 명령 안내';
    like $msg, qr/: dev-flow complete/, 'complete 신호 안내';

    seed(phase => 'implement', plan => sample_plan(), work => { map({ ($_ => { status => 'done' }) } qw(U1 U2 U3)) });
    as_signal(undef, ': dev-flow done U4');
    is unit_of('U4')->{status}, 'done', '메인 세션은 선행이 끝난 문서 단위를 끝낼 수 있음';
}

# ---- SubagentStop ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan());
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('s1');
    as_signal('s1', ': dev-flow unit U1');
    as_write('s1', "$work/t/a.t");
    as_run('s1', $RUN, "dev-flow-exit=1\n");

    my $r = stop_as('s1');
    is decision($r), 'block', '단위를 끝내지 않은 서브에이전트는 한 번 막음';
    like $r->{json}{reason}, qr/U1.*끝내지 않았습니다/s, '막는 이유';
    like $r->{json}{reason}, qr/지금 단계 green/, '지금 단계를 알림';
    like $r->{json}{reason}, qr/: dev-flow done U1/, 'done 신호 안내';
    is running(), 1, '막혔으면 아직 실행 중';

    $r = stop_as('s1', 1);
    is decision($r), '', 'stop_hook_active면 막지 않음';
    is unit_of('U1')->{status}, 'todo', '단위를 todo로 되돌림';
    ok !exists unit_of('U1')->{agent}, '묶음을 풂';
    is unit_of('U1')->{tdd}{stage}, 'green', 'TDD 진행 기록은 남김';
    is running(), 0, '막지 않았으면 개수에서 빠짐';

    is agent_pre('general-purpose', ': dev-flow unit U1')->{code}, 0, '되돌린 단위는 다시 배정 가능';
    sub_start('s2');
    like as_signal('s2', ': dev-flow unit U1'), qr/지금 단계: green/, '다음 에이전트가 TDD 단계를 이어 받음';
    is decision(stop_as('nobody')), '', '단위를 맡지 않은 에이전트는 막지 않음';
}

# ---- SubagentStart 안내 ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan());
    my $r = sub_start('n1');
    is $r->{json}{hookSpecificOutput}{hookEventName}, 'SubagentStart', 'SubagentStart 안내를 JSON으로 냄';
    my $msg = $r->{json}{hookSpecificOutput}{additionalContext} // '';
    like $msg, qr/: dev-flow unit <단위>/, '먼저 단위를 알리라고 안내';
    like $msg, qr/red.*green.*refactor/s, 'TDD 순서 안내';
    like $msg, qr/dev-flow-exit=\$\?/, '테스트 실행 형식 안내';
    like $msg, qr/: dev-flow done <단위>/, 'done 신호 안내';
    seed(phase => 'plan', plan => sample_plan(0));
    is sub_start('n2')->{out}, '', '구현 단계가 아니면 안내 없음';
}

# ---- 배정만 되고 묶이지 않은 단위는 assign_ttl 뒤 todo ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'active', assigned_at => time - 601 } });
    my $g = prompt_text();
    like $g, qr/\| U1 \| 코드 \| 대기 \|/, '오래된 배정은 진행 표에서 대기';
    like $g, qr/지금 시작할 수 있는 단위: U1, U2/, '오래된 배정은 다시 시작할 수 있음';
    like as_signal('late', ': dev-flow unit U1'), qr/맡기지 않았/, '오래된 배정에는 묶을 수 없음';
    is agent_pre('general-purpose', ': dev-flow unit U1')->{code}, 0, '오래된 배정은 다시 배정 가능';
    ok unit_of('U1')->{assigned_at} > time - 60, '다시 배정하면 assigned_at 갱신';

    seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'active', assigned_at => time - 10 } });
    like agent_pre('general-purpose', ': dev-flow unit U1')->{err}, qr/이미/, '최근 배정은 그대로 active';
    seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'active', assigned_at => time - 9999, agent => 'b1' } });
    like prompt_text(), qr/\| U1 \| 코드 \| 진행 중 \|/, '에이전트가 묶인 단위는 시간이 지나도 active';
}

# ---- complete ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'done' } });
    my $msg = as_signal(undef, ': dev-flow complete');
    like $msg, qr/남은 단위.*U2, U3, U4/s, '남은 단위가 있으면 목록을 알림';
    is state()->{phase}, 'implement', '남은 단위가 있으면 마치지 않음';

    seed(phase => 'implement', plan => sample_plan(), work => { @ALL_DONE }, agents => { limit => 7, running => {}, pending => [] });
    like as_signal('c1', ': dev-flow complete'), qr/메인 세션/, '서브에이전트의 complete는 거부';
    is state()->{phase}, 'implement', '서브에이전트가 보내면 그대로';

    $msg = as_signal(undef, ': dev-flow complete');
    like $msg, qr/요구사항을 마쳤습니다/, '마쳤다고 알림';
    like $msg, qr/전체 테스트\(`prove -l t\/`\) 출력과 단위별 진행 표를 증거로/, '증거로 보고하라고 안내';
    is state()->{phase}, 'idle', '대기 단계로';
    my $last = state()->{last_requirement};
    is $last->{title}, '알림', '마친 요구사항 기록';
    is $last->{plan}, '/work/docs/plans/p.md', '기록에 계획서 경로';
    is_deeply $last->{units}, { U1 => 'done', U2 => 'done', U3 => 'done', U4 => 'done' }, '기록에 단위별 최종 상태';
    ok !exists state()->{plan}, 'plan 칸을 지움';
    ok !exists state()->{work}, 'work 칸을 지움';
    ok !exists agents()->{limit}, '상한을 되돌림';
}

# ---- 처음부터 끝까지: 계획 승인 → 단위 둘 배정 → unit → red → green → refactor → done → complete ----
{
    local $home = new_home();
    local $work = tempdir(CLEANUP => 1);
    seed(phase => 'plan');
    make_path("$work/docs/plans");
    open my $fh, '>:encoding(UTF-8)', "$work/docs/plans/e2e.md" or die;
    print $fh "# 계획\n\n전체 테스트: `prove -l t/`\n\n| 단위 | 종류 | 선행 | 파일 | 테스트 |\n|---|---|---|---|---|\n"
        . "| U1 | 코드 | - | lib/A.pm, t/a.t | prove -l t/a.t |\n| U2 | 코드 | - | lib/B.pm, t/b.t | prove -l t/b.t |\n";
    close $fh;
    like as_signal(undef, ': dev-flow plan docs/plans/e2e.md'), qr/검사를 통과/, '흐름: 계획 검사 통과';
    run_hook($home, 'PostToolUse', answered_input({ $approve[0][1] => '승인 (추천)' }, @approve));
    is state()->{phase}, 'implement', '흐름: 승인 뒤 구현 단계';

    for my $u (['U1', 'e1', 'a'], ['U2', 'e2', 'b']) {
        is agent_pre('general-purpose', "가장 먼저 `: dev-flow unit $u->[0]`을 실행합니다")->{code}, 0, "흐름: $u->[0] 배정";
        sub_start($u->[1]);
    }
    is running(), 2, '흐름: 두 에이전트가 동시에 실행 중';
    my $last_msg;
    for my $u (['U1', 'e1', 'a'], ['U2', 'e2', 'b']) {
        my ($id, $ag, $n) = @$u;
        my $run = "prove -l t/$n.t; echo \"dev-flow-exit=\$?\"";
        like as_signal($ag, ": dev-flow unit $id"), qr/지금 단계: red/, "흐름: $id 묶음";
        is as_write($ag, "$work/lib/\U$n\E.pm")->{code}, 2, "흐름: $id red에서 구현 막음";
        is as_write($ag, "$work/t/$n.t")->{code}, 0, "흐름: $id 테스트 작성";
        like as_run($ag, $run, "not ok\ndev-flow-exit=1\n"), qr/지금 단계: green/, "흐름: $id red 확인";
        is as_write($ag, "$work/lib/\U$n\E.pm")->{code}, 0, "흐름: $id 구현";
        like as_run($ag, $run, "ok\ndev-flow-exit=0\n"), qr/지금 단계: refactor/, "흐름: $id green 확인";
        is as_write($ag, "$work/lib/\U$n\E.pm")->{code}, 0, "흐름: $id 정리";
        like as_run($ag, $run, "ok\ndev-flow-exit=0\n"), qr/끝낼 수 있습니다/, "흐름: $id 정리 뒤 통과";
        $last_msg = as_signal($ag, ": dev-flow done $id");
        like $last_msg, qr/$id.*끝냈습니다/, "흐름: $id done";
        is decision(stop_as($ag)), '', "흐름: $id 에이전트 종료";
    }
    like $last_msg, qr/모든 단위가 끝났습니다/, '흐름: 모든 단위 끝남';
    is running(), 0, '흐름: 실행 중 에이전트 없음';
    is bash_pre('prove -l t/')->{code}, 0, '흐름: 메인 세션이 전체 테스트 실행';
    like as_signal(undef, ': dev-flow complete'), qr/요구사항을 마쳤습니다/, '흐름: complete';
    is state()->{phase}, 'idle', '흐름: 대기 단계로';
    is_deeply state()->{last_requirement}{units}, { U1 => 'done', U2 => 'done' }, '흐름: 단위별 최종 상태 기록';

    ok !-e "$home/.claude/harness/logs/errors.log", '훅 실행 중 오류 기록이 없음 (흐름)'
        or diag do { open my $fh2, '<', "$home/.claude/harness/logs/errors.log"; local $/; <$fh2> };
}

done_testing;
