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
use Harness::DevFlow::Protocol qw(PLAN_HEADER AGENT_HEADER AGENT_WAIT CANCEL_HEADER CANCEL_STOP);
use Digest::MD5 qw(md5_hex);
use Encode qw(encode_utf8);

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
local $ENV{CLAUDE_HARNESS_DISABLE} = 'AskDecision';

our $home;
our $work = tempdir(CLEANUP => 1);

# 계획: U1, U2는 병렬, U3은 둘 다 끝나야, U4(문서)는 U3 다음. 계획서 파일은 $work/docs/plans/p.md
my $SAMPLE_MD = <<'EOF';
# 계획

전체 테스트: `prove -l t/`

| 단위 | 종류 | 선행 | 파일 | 테스트 |
|---|---|---|---|---|
| U1 | 코드 | - | lib/A.pm, t/a.t | prove -l t/a.t |
| U2 | 코드 | - | lib/B.pm, t/b.t | prove -l t/b.t |
| U3 | 코드 | U1, U2 | lib/A.pm, lib/B.pm, t/a.t, t/b.t | prove -l t/a.t t/b.t |
| U4 | 문서 | U3 | README.md | 읽어서 확인 |
EOF
sub sample_plan {
    my ($approved) = @_;
    return {
        path => "$work/docs/plans/p.md", full_test => 'prove -l t/', base => '', approved => $approved // 1,
        units => [
            { id => 'U1', kind => '코드', deps => [],           files => ['lib/A.pm', 't/a.t'], test => 'prove -l t/a.t' },
            { id => 'U2', kind => '코드', deps => [],           files => ['lib/B.pm', 't/b.t'], test => 'prove -l t/b.t' },
            { id => 'U3', kind => '코드', deps => ['U1', 'U2'], files => ['lib/A.pm', 'lib/B.pm', 't/a.t', 't/b.t'], test => 'prove -l t/a.t t/b.t' },
            { id => 'U4', kind => '문서', deps => ['U3'],       files => ['README.md'], test => '읽어서 확인' },
        ],
    };
}
# 검사를 통과한 것처럼 승인 대기 계획을 만듭니다: 계획서 파일을 쓰고 그 내용의 MD5를 함께 둡니다(승인할 때 비교).
sub checked_plan {
    make_path("$work/docs/plans");
    open my $fh, '>:encoding(UTF-8)', "$work/docs/plans/p.md" or die;
    print $fh $SAMPLE_MD;
    close $fh;
    return { %{ sample_plan(0) }, md5 => md5_hex(encode_utf8($SAMPLE_MD)) };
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
$home = new_home();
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
# plan, implement 단계의 cancel은 바로 끝나지 않고, "흐름 취소"에서 "그만두기"를 골라야 끝납니다.
my @cancel_q = [CANCEL_HEADER, '흐름을 그만둘까요?', [['계속하기 (추천)', '이어서 합니다.'], [CANCEL_STOP, '흐름을 끝냅니다.']]];
sub cancel_flow {
    my $r = bash_pre(': dev-flow cancel');
    run_hook($home, 'PostToolUse', answered_input({ $cancel_q[0][1] => CANCEL_STOP }, @cancel_q));
    return $r;
}

# ---- 계획 승인 → 구현 단계, 승인 안내에 구현 단계 안내가 붙음 ----
seed(phase => 'plan', plan => checked_plan());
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
is pre({ tool_name => 'Write', tool_input => { file_path => "$work/docs/notes.md" } })->{code}, 0, 'docs/ 아래 .md 쓰기는 통과';
is pre({ tool_name => 'Write', tool_input => { file_path => "$work/docs/notes.txt" } })->{code}, 2, '.md가 아니면 docs/ 아래라도 막음(기본값 *.md)';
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
is cancel_flow()->{code}, 2, '구현 단계의 cancel은 바로 끝나지 않음';
is state()->{phase}, 'idle', '"그만두기"를 고르면 대기 단계';
ok !exists state()->{work}, 'cancel 하면 work가 지워짐';

seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'done' } });
is bash_pre(': dev-flow requirement 다른 일')->{code}, 2, '구현 단계의 requirement는 승인 없이 막음';
is state()->{phase}, 'implement', '막힌 requirement로는 단계가 바뀌지 않음';
ok exists state()->{work}, '막힌 requirement로는 work가 남음';
run_hook($home, 'PostToolUse', answered_input({ $cancel_q[0][1] => CANCEL_STOP }, @cancel_q));
is state()->{phase}, 'idle', '"그만두기"로 흐름을 끝냄';
ok !exists state()->{work}, '그만두면 work가 지워짐';
bash_pre(': dev-flow requirement 다른 일');
is state()->{phase}, 'confirm', '그만둔 뒤 새 요구사항 시작';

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

    cancel_flow();
    is agents()->{limit}, undef, 'cancel 하면 상한을 되돌림';
    is running(), 6, 'cancel 해도 실행 중 기록은 남김';
    seed(phase => 'implement', plan => sample_plan(), agents => agents());
    like agent_pre('Explore')->{err}, qr/상한 5개/, '되돌린 뒤 상한은 5개';

    answer_more('7개까지 허용 (추천)');
    is agents()->{limit}, 7, '다시 올림';
    is bash_pre(': dev-flow requirement 새 일')->{code}, 2, '구현 단계의 requirement는 막음';
    is agents()->{limit}, 7, '막힌 requirement로는 상한을 바꾸지 않음';
    run_hook($home, 'PostToolUse', answered_input({ $cancel_q[0][1] => CANCEL_STOP }, @cancel_q));
    is agents()->{limit}, undef, '"그만두기"로 흐름을 끝내면 상한을 되돌림';
    bash_pre(': dev-flow requirement 새 일');
    is state()->{phase}, 'confirm', '그만둔 뒤 새 요구사항 시작';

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
    like $msg, qr/^\Qcd $work && $RUN\E$/m, '테스트 실행 명령 형식 안내: 루트를 알면 기준 폴더가 없어도 루트 절대 경로로 cd (P3)';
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
    is as_write('agent-1', "$work/plugins/daedalus/t/a.t")->{code}, 2, '기준 폴더가 없으면 하위 폴더의 같은 이름 파일은 다른 파일 (F7)';
    like as_write('agent-1', "$work/plugins/daedalus/lib/A.pm")->{err}, qr/계획에 없는 파일/, '끝부분만 같은 경로는 계획에 없는 파일 (F7)';
    is as_write('agent-1', "$work/xlib/A.pm")->{code}, 2, '경로 조각 경계가 다르면 다른 파일';

    $r = as_bash('agent-1', 'rm -rf x');
    is $r->{code}, 2, 'red에서 다른 바꾸는 Bash는 막음';
    like $r->{err}, qr/red 단계에서는 테스트를 쓰고 실행하는 일만 합니다/, 'red Bash 이유';
    is as_bash('agent-1', $RUN)->{code}, 0, 'red에서 테스트 실행 명령은 통과';
    is as_bash('agent-1', "cd $work && $RUN")->{code}, 0, 'cd 대상이 기준 폴더(없으면 cwd)면 테스트 실행 명령으로 봄';
    is as_bash('agent-1', "cd $work/plugins/daedalus && $RUN")->{code}, 0, 'prove는 검사 명령이라 다른 폴더로 cd 해도 실행은 통과 (G5)';
    is as_run('agent-1', "cd $work/plugins/daedalus && $RUN", "dev-flow-exit=1\n"), '', 'cd 대상이 기준 폴더가 아니면 테스트 실행으로 기록하지 않음 (F7)';
    is as_bash('agent-1', "cd x; rm -rf y && $RUN")->{code}, 2, 'cd 자리에 다른 명령을 끼우면 막음';
    is as_run('agent-1', "prove -l t/b.t; echo \"dev-flow-exit=\$?\"", "dev-flow-exit=1\n"), '', '다른 단위의 테스트 명령은 기록하지 않음';
    is as_bash('agent-1', "make test; echo \"dev-flow-exit=\$?\"")->{code}, 2, '허용 목록에 없는 다른 테스트 명령은 막음';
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
    is as_bash('agent-1', 'rm -rf tmp')->{code}, 2, 'green에서도 바꾸는 Bash는 막음 (F7)';

    $msg = as_run('agent-1', $RUN, "ok 1\n");
    like $msg, qr/dev-flow-exit/, '종료 코드를 못 읽으면 형식을 다시 안내';
    is unit_of('U1')->{tdd}{stage}, 'green', '못 읽으면 단계를 바꾸지 않음';

    $msg = as_run('agent-1', "cd $work && $RUN", "dev-flow-exit=1 (이전)\nok 1\ndev-flow-exit=0\n");
    is unit_of('U1')->{tdd}{stage}, 'refactor', '마지막 종료 코드 0이면 refactor로';
    like $msg, qr/green을 확인했습니다/, 'green 확인 안내';

    # refactor
    is unit_of('U1')->{tdd}{stale}, 0, 'refactor 시작은 stale 아님';
    is as_write('agent-1', "$work/lib/A.pm")->{code}, 0, 'refactor에서 구현 파일 통과';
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
    is as_bash('doc-1', 'rm -rf tmp')->{code}, 2, '문서 단위도 바꾸는 Bash는 막음 (F7)';
}

# =========================== U10: 단위 완료와 전체 완료 ===========================

sub stop_as { my ($id, $active) = @_; run_hook($home, 'SubagentStop', { cwd => $work, agent_id => $id, agent_type => 'general-purpose', stop_hook_active => $active ? JSON::PP::true : JSON::PP::false }) }
sub decision { (($_[0]{json} // {})->{decision}) // '' }
my @ALL_DONE = map { ($_ => { status => 'done' }) } qw(U1 U2 U3 U4);

like do { open my $fh, '<:encoding(UTF-8)', "$TestKit::ROOT/etc/dev-flow.conf" or die; local $/; <$fh> },
    qr/^assign_ttl\s*=\s*120$/m, 'dev-flow.conf에 assign_ttl 기본값 120 (F7)';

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
    is $last->{plan}, "$work/docs/plans/p.md", '기록에 계획서 경로';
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

# =========================== F7: 구현 단계 보강 ===========================

# ---- 기본값 ----
{
    my $p = Harness::DevFlow::Phase::Implement->new(config => Harness::Config->new);
    is_deeply [ $p->policy->allow_list ], ['*.md'], '설정이 없으면 구현 단계의 main_allow 기본값도 *.md';
    is $p->{assign_ttl}, 120, '설정이 없으면 assign_ttl 120';
    my $conf = do { open my $fh, '<:encoding(UTF-8)', "$TestKit::ROOT/etc/dev-flow.conf" or die; local $/; <$fh> };
    my ($conf_allow) = $conf =~ /^subagent_bash_allow\s*=\s*(.*?)\s*$/m;
    is $conf_allow, Harness::DevFlow::Phase::Implement::SUBAGENT_BASH_ALLOW, 'dev-flow.conf의 subagent_bash_allow는 코드 기본값과 같음';
    my %allow = map { ($_ => 1) } split /\|/, $conf_allow // '';
    ok $allow{$_}, "subagent_bash_allow 기본값에 $_" for 'mkdir', 'npm install', 'composer install',
        'perl -c', 'node --check', 'npx tsc', 'tsc', 'cargo check', 'cargo clippy', 'go vet', 'go build', 'npx eslint', 'eslint',
        'ruff', 'mypy', 'pytest', 'python -m pytest', 'python3 -m pytest', 'npm test', 'npm run test', 'npm run lint', 'prove',
        'python -m venv', 'python3 -m venv', 'uv venv',
        'python -m pip install', 'python3 -m pip install', '.venv/bin/pip install';
    like $conf, qr/검사 명령도 파일을 쓸 수 있으므로\(빌드 결과, 캐시\) 필요하면 줄이세요/, 'conf 주석: 검사 명령도 파일을 쓸 수 있음';
    ok $p->subagent_bash_ok('mkdir -p lib/sub'), '기본 허용: mkdir';
    ok $p->subagent_bash_ok('npm install left-pad && mkdir x'), '허용 조각끼리 && 로 이어도 허용';
    ok $p->subagent_bash_ok('cd lib; go mod tidy'), '읽기 전용 조각(cd)과 허용 조각';
    ok !$p->subagent_bash_ok('npm installx'), '앞부분은 낱말 단위로 비교';
    ok !$p->subagent_bash_ok('mkdir x > log'), '리다이렉션은 막음';
    ok !$p->subagent_bash_ok('mkdir x | sh'), '파이프 뒤 조각도 판정';
    ok !$p->subagent_bash_ok('mkdir x; rm -rf y'), '조각 하나라도 허용 밖이면 막음';
    ok !$p->subagent_bash_ok('mkdir $(rm -rf x)'), '명령 치환은 막음';
    ok !$p->subagent_bash_ok('rm -rf tmp'), '허용 목록 밖은 막음';
    ok $p->subagent_bash_ok('python3 -m venv .venv'), '기본 허용: python3 -m venv';
    ok $p->subagent_bash_ok('cd app && python3 -m venv .venv && .venv/bin/pip install -r requirements.txt'), 'venv 만들고 .venv/bin/pip install까지 허용';
    ok $p->subagent_bash_ok('python3 -m pip install -e .'), '기본 허용: python3 -m pip install';
    ok !$p->subagent_bash_ok('.venv/bin/pip uninstall x'), '.venv/bin/pip는 install만 허용';
    ok $p->subagent_bash_ok('uv venv'), '기본 허용: uv venv';
    ok !$p->subagent_bash_ok('python3 -m venvx'), 'venv도 낱말 단위로 비교';

    my $dir = tempdir(CLEANUP => 1);
    open my $fh, '>', "$dir/c.conf" or die;
    print $fh "subagent_bash_allow = make gen|touch\n";
    close $fh;
    my $p2 = Harness::DevFlow::Phase::Implement->new(config => Harness::Config->new(file => "$dir/c.conf"));
    ok $p2->subagent_bash_ok('make gen'), '설정의 subagent_bash_allow를 씀';
    ok !$p2->subagent_bash_ok('mkdir x'), '설정에 없으면 mkdir도 막음';
}

# =========================== E4: 서브에이전트의 heredoc 허용 ===========================
{
    my $p = Harness::DevFlow::Phase::Implement->new(config => Harness::Config->new);
    my $conf = do { open my $fh, '<:encoding(UTF-8)', "$TestKit::ROOT/etc/dev-flow.conf" or die; local $/; <$fh> };
    my ($conf_here) = $conf =~ /^subagent_heredoc_allow\s*=\s*(.*?)\s*$/m;
    is $conf_here, 'ego-browser nodejs', 'dev-flow.conf의 subagent_heredoc_allow 기본값은 ego-browser nodejs';
    is $conf_here, Harness::DevFlow::Phase::Implement::SUBAGENT_HEREDOC_ALLOW, 'subagent_heredoc_allow는 코드 기본값과 같음';
    like $conf, qr/^#[^\n]*heredoc[^\n]*\n(?:#[^\n]*\n)*subagent_heredoc_allow\s*=/m, 'subagent_heredoc_allow 위에 설명 주석';
    my ($conf_allow) = $conf =~ /^subagent_bash_allow\s*=\s*(.*?)\s*$/m;
    my %allow = map { ($_ => 1) } split /\|/, $conf_allow // '';
    ok $allow{'ego-browser skill'}, 'subagent_bash_allow 기본값에 ego-browser skill';
    ok $p->subagent_bash_ok('ego-browser skill'), 'ego-browser skill 허용';
    ok !$p->subagent_bash_ok('ego-browser upgrade'), 'ego-browser upgrade는 막음';

    my $body = "const t = await browser.newTab();\nconst f = (x) => x > 1 ? `\${x}` : \$(x);\nconsole.log(await t.title());\n";
    ok $p->subagent_bash_ok("ego-browser nodejs <<'JS'\n${body}JS"), "<<'JS' heredoc 허용(본문은 보지 않음)";
    ok $p->subagent_bash_ok("ego-browser nodejs <<'JS'\n${body}JS\n"), '끝의 줄바꿈은 괜찮음';
    ok $p->subagent_bash_ok("ego-browser nodejs <<\"JS\"\n${body}JS"), '<<"JS" 허용';
    ok $p->subagent_bash_ok("ego-browser nodejs <<-'JS'\n${body}\t\tJS"), "<<-'JS'는 끝 줄 앞의 탭 허용";
    ok $p->subagent_bash_ok("ego-browser nodejs <<-\"JS\"\n${body}\tJS"), '<<-"JS"는 끝 줄 앞의 탭 허용';
    # 따옴표 없는 TAG는 막습니다. 셸은 본문의 줄 끝 \ 로 다음 줄을 이어 붙여 끝 TAG를 만들 수 있습니다.
    my $plain_body = "const t = await browser.newTab();\nconsole.log([1, 2].map((x) => x > 1));\n";
    ok !$p->subagent_bash_ok("ego-browser nodejs <<JS\n${plain_body}JS"), '따옴표 없는 <<JS는 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<-JS\n${plain_body}\t\tJS"), '따옴표 없는 <<-JS(끝 줄 앞 탭)는 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<-JS\n${plain_body}JS"), '따옴표 없는 <<-JS는 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<JS\nJ\\\nS\ntouch /tmp/pwned\nJS"), '줄 끝 \\ 로 끝 TAG를 만드는 우회는 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<-JS\nJ\\\nS\ntouch /tmp/pwned\n\tJS"), '<<-에서도 줄 끝 \\ 우회는 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<JS\n${body}JS"), '따옴표 없는 TAG 본문에 ` 나 $( 가 있어도 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS\"\n${body}JS"), '따옴표 짝이 맞지 않으면 막음';
    ok $p->subagent_bash_ok("ego-browser nodejs <<'EOF'\n${body}EOF\n\n"), '다른 TAG와 끝의 빈 줄';
    ok $p->subagent_bash_ok("  ego-browser nodejs <<'JS'  \n${body}JS"), '첫 줄 앞 공백과 TAG 뒤 공백은 괜찮음';
    ok $p->subagent_bash_ok("ego-browser nodejs <<'JS'\nJS"), '본문이 없어도 허용';

    # 명령 이름: ego-browser, ~/.local/bin/ego-browser, $HOME/…, ${HOME}/…, HOME으로 푼 절대 경로만 허용합니다.
    {
        local $ENV{HOME} = '/Users/tester';
        ok $p->subagent_bash_ok("$_ nodejs <<'JS'\n${body}JS"), "허용하는 명령 이름: $_" for
            '~/.local/bin/ego-browser', '$HOME/.local/bin/ego-browser', '${HOME}/.local/bin/ego-browser',
            '/Users/tester/.local/bin/ego-browser';
        ok !$p->subagent_bash_ok("$_ nodejs <<'JS'\n${body}JS"), "막는 명령 이름: $_" for
            './ego-browser', '../../tmp/ego-browser', '/tmp/ego-browser', '/Users/x/.local/bin/ego-browser',
            '/usr/local/bin/ego-browser', '~/bin/ego-browser', '~other/.local/bin/ego-browser',
            '~/.local/bin/../ego-browser', 'bin/ego-browser', '"ego-browser"', '$HOMEX/.local/bin/ego-browser',
            '/Users/tester/.local/bin/ego-browser/x';
        ok $p->subagent_bash_ok($_), "ego-browser skill 경로 꼴 허용: $_" for
            'ego-browser skill', '~/.local/bin/ego-browser skill', '$HOME/.local/bin/ego-browser skill',
            '${HOME}/.local/bin/ego-browser skill', '/Users/tester/.local/bin/ego-browser skill',
            '~/.local/bin/ego-browser skill && mkdir x';
        ok !$p->subagent_bash_ok($_), "ego-browser skill 경로 꼴 막음: $_" for
            './ego-browser skill', '../../tmp/ego-browser skill', '/tmp/ego-browser skill',
            '/Users/x/.local/bin/ego-browser skill', '~/.local/bin/ego-browser upgrade',
            '~/.local/bin/mkdir x', './mkdir x';
    }
    {
        local $ENV{HOME} = 'relative/home';
        ok !$p->subagent_bash_ok("relative/home/.local/bin/ego-browser nodejs <<'JS'\n${body}JS"), 'HOME이 절대 경로가 아니면 그 경로는 막음';
        ok !$p->subagent_bash_ok('relative/home/.local/bin/ego-browser skill'), 'HOME이 절대 경로가 아니면 skill 경로도 막음';
        ok $p->subagent_bash_ok("~/.local/bin/ego-browser nodejs <<'JS'\n${body}JS"), 'HOME과 상관없이 ~ 경로는 허용';
    }
    {
        local $ENV{HOME};
        delete $ENV{HOME};
        ok !$p->subagent_bash_ok("/.local/bin/ego-browser nodejs <<'JS'\n${body}JS"), 'HOME이 없으면 절대 경로는 막음';
        ok $p->subagent_bash_ok("ego-browser nodejs <<'JS'\n${body}JS"), 'HOME이 없어도 이름만 쓴 것은 허용';
    }

    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS' > out.txt\n${body}JS"), 'heredoc 뒤 리다이렉션은 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS' && rm -rf x\n${body}JS"), 'heredoc 뒤 && 명령은 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS' | sh\n${body}JS"), 'heredoc 뒤 파이프는 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS'; rm -rf x\n${body}JS"), 'heredoc 뒤 ; 명령은 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS'\n${body}JS\nrm -rf x"), '끝 줄 뒤에 명령이 있으면 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS'\n${body}JS\nJS\nrm -rf x"), '끝 TAG 뒤에 또 다른 줄이 있으면 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS'\n${body}"), '끝 TAG가 없으면 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS'\n${body}JS x"), '끝 줄이 TAG만이 아니면 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS'\n${body}\tJS"), '<<가 아니면 끝 줄 앞 탭은 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS'\n${body}EOF"), '다른 TAG로 끝나면 막음';
    ok !$p->subagent_bash_ok("node <<'JS'\n${body}JS"), '허용 목록 밖 명령(node)은 막음';
    ok !$p->subagent_bash_ok("sh <<'EOF'\nrm -rf x\nEOF"), '허용 목록 밖 명령(sh)은 막음';
    ok !$p->subagent_bash_ok("ego-browser upgrade <<'JS'\n${body}JS"), 'ego-browser upgrade heredoc은 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejsx <<'JS'\n${body}JS"), '앞부분은 낱말 단위로 비교';
    ok !$p->subagent_bash_ok("ego-browser nodejs --x <<'JS'\n${body}JS"), '앞부분과 heredoc 사이에 다른 낱말이 있으면 막음';
    ok !$p->subagent_bash_ok("my-ego-browser nodejs <<'JS'\n${body}JS"), '명령 이름은 경로 뒤 낱말 전체로 비교';
    ok !$p->subagent_bash_ok("rm -rf x; ego-browser nodejs <<'JS'\n${body}JS"), 'heredoc 앞에 다른 명령이 있으면 막음';
    ok !$p->subagent_bash_ok("\$(rm -rf x)/ego-browser nodejs <<'JS'\n${body}JS"), '경로에 명령 치환이 있으면 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS'\n"), '본문도 끝 TAG도 없으면 막음';
    # 셸은 TAG만 있는 첫 줄에서 heredoc을 끝내고 나머지 줄을 명령으로 실행합니다.
    ok !$p->subagent_bash_ok("ego-browser nodejs <<'JS'\nJS\nrm -rf x\nJS"), '본문 중간에 TAG만 있는 줄이 있으면 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<-'JS'\nx\n\tJS\nrm -rf x\nJS"), '<<-는 탭 뒤 TAG 줄도 끝으로 봄';
    ok $p->subagent_bash_ok("ego-browser nodejs <<'JS'\n\tJS\n JS\nJS x\nJS"), '<<에서 탭/공백이 붙은 TAG 줄은 본문';
    # 따옴표 없는 TAG는 셸이 본문의 명령 치환을 실행하므로 따옴표 없는 TAG는 모두 막습니다.
    ok !$p->subagent_bash_ok("ego-browser nodejs <<JS\nconsole.log('\$(rm -rf x)')\nJS"), '따옴표 없는 TAG 본문의 $( 는 막음';
    ok !$p->subagent_bash_ok("ego-browser nodejs <<-JS\nconsole.log(`rm -rf x`)\nJS"), '따옴표 없는 TAG 본문의 ` 는 막음';
    ok $p->subagent_bash_ok("ego-browser nodejs <<\"JS\"\nconsole.log(`\$(x)`)\nJS"), '따옴표 친 TAG 본문은 보지 않음';

    my $dir = tempdir(CLEANUP => 1);
    open my $fh, '>', "$dir/c.conf" or die;
    print $fh "subagent_heredoc_allow = python3|deno run\n";
    close $fh;
    my $p2 = Harness::DevFlow::Phase::Implement->new(config => Harness::Config->new(file => "$dir/c.conf"));
    ok $p2->subagent_bash_ok("deno run <<'TS'\nconsole.log(1 > 0)\nTS"), '설정의 subagent_heredoc_allow를 씀';
    ok !$p2->subagent_bash_ok("ego-browser nodejs <<'JS'\nx\nJS"), '설정에 없으면 ego-browser nodejs도 막음';
    ok !$p2->subagent_bash_ok("/usr/bin/deno run <<'TS'\nx\nTS"), '다른 명령 이름 앞의 경로는 막음';
    ok !$p2->subagent_bash_ok("deno run <<TS\nx\nTS"), '설정한 명령도 따옴표 없는 TAG는 막음';
}

# ---- E4: 훅을 거친 서브에이전트 heredoc ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan());
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('e4');
    as_signal('e4', ': dev-flow unit U1');
    # EgoLite는 사용자가 ego를 말한 세션에서만 ego-browser를 허용합니다. 같은 세션(같은 home)에 ego를 켭니다.
    # 구현 단계의 DevFlow는 UserPromptSubmit에서 안내만 넣고 상태를 바꾸지 않습니다.
    my $before = state();
    run_hook($home, 'UserPromptSubmit', { prompt_id => 'p-ego', cwd => $work, prompt => 'ego lite로 브라우저 작업을 해 줘' });
    is_deeply state(), $before, 'ego를 켜는 프롬프트는 dev-flow 상태를 바꾸지 않음';
    my $js = "ego-browser nodejs <<'JS'\nconst t = await browser.newTab();\nconsole.log([1,2].map(x => x > 1));\nJS";
    is as_bash('e4', $js)->{code}, 0, '서브에이전트의 ego-browser nodejs heredoc은 훅을 통과';
    is as_bash('e4', 'ego-browser skill')->{code}, 0, '서브에이전트의 ego-browser skill은 훅을 통과';
    is as_bash('e4', "ego-browser nodejs <<'JS' > out.txt\nx\nJS")->{code}, 2, 'heredoc 뒤 리다이렉션은 훅이 막음';
    is as_bash('e4', "node <<'JS'\nx\nJS")->{code}, 2, '허용 밖 heredoc은 훅이 막음';
}
# ego를 켜지 않은 세션에서는 dev-flow가 허용해도 EgoLite가 막습니다.
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan());
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('e4off');
    as_signal('e4off', ': dev-flow unit U1');
    my $r = as_bash('e4off', "ego-browser nodejs <<'JS'\nconst t = await browser.newTab();\nconsole.log([1,2].map(x => x > 1));\nJS");
    is $r->{code}, 2, 'ego를 켜지 않은 세션의 서브에이전트 heredoc은 EgoLite가 막음';
    like $r->{err}, qr/ego lite를 요청하지 않았습니다/, '막은 이유에 ego lite';
}

# ---- 기준 폴더: 파일 판정과 테스트 실행 명령 ----
my $BASE_RUN = 'cd plugins/daedalus && prove -l t/a.t; echo "dev-flow-exit=$?"';
{
    local $home = new_home();
    seed(phase => 'implement', plan => { %{ sample_plan() }, base => 'plugins/daedalus' });
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('b1');
    my $msg = as_signal('b1', ': dev-flow unit U1');
    like $msg, qr/^\Qcd $work\/plugins\/daedalus && $RUN\E$/m,
        '기준 폴더가 있으면 cwd가 루트여도 실행 명령에 cd <루트>/<기준 폴더> 절대 경로 (P3)';
    unlike $msg, qr/^cd plugins\/daedalus/m, '상대 경로 cd는 안내하지 않음 (P3)';
    like $msg, qr/기준 폴더/, '기준 폴더를 안내';

    is as_write('b1', "$work/plugins/daedalus/t/a.t")->{code}, 0, 'cwd/기준 폴더/계획 파일과 같으면 통과';
    is as_write('b1', 'plugins/daedalus/t/a.t')->{code}, 0, '상대 경로는 cwd 기준으로 풂';
    is as_write('b1', './plugins//daedalus/./t/a.t')->{code}, 0, '정규화한 뒤 비교';
    like as_write('b1', "$work/t/a.t")->{err}, qr/계획에 없는 파일/, '기준 폴더 밖의 같은 이름 파일은 막음';
    is as_write('b1', 't/a.t')->{code}, 2, '기준 폴더를 빼고 쓴 상대 경로도 막음';
    is as_write('b1', "$work/x/plugins/daedalus/t/a.t")->{code}, 2, '끝부분만 같은 경로는 막음';
    is as_write('b1', '/elsewhere/plugins/daedalus/t/a.t')->{code}, 2, 'cwd 바깥은 막음';
    is as_write('b1', "$work/plugins/daedalus/lib/../t/a.t")->{code}, 2, '..이 들어간 경로는 막음';

    is as_bash('b1', $BASE_RUN)->{code}, 0, 'cd <기준 폴더> && 테스트 실행 명령은 통과';
    is as_bash('b1', "cd $work/plugins/daedalus && prove -l t/a.t; echo \"dev-flow-exit=\$?\"")->{code}, 0, 'cwd/기준 폴더 절대 경로로 cd 해도 통과';
    is as_bash('b1', "cd plugins/daedalus/ && prove -l t/a.t; echo \"dev-flow-exit=\$?\"")->{code}, 0, '끝의 /는 무시';
    is as_bash('b1', $RUN)->{code}, 0, 'prove는 검사 명령이라 cd 없이도 실행은 통과 (G5, 기록은 아래처럼 안 함)';
    is as_run('b1', "cd plugins && prove -l t/a.t; echo \"dev-flow-exit=\$?\"", "dev-flow-exit=1\n"), '', '다른 폴더로 cd 한 실행은 기록하지 않음';
    like as_run('b1', $RUN, "dev-flow-exit=1\n"), qr/^$/, 'cd 없는 명령의 결과는 기록하지 않음';
    like as_run('b1', $BASE_RUN, "not ok\ndev-flow-exit=1\n"), qr/지금 단계: green/, 'cd <기준 폴더> 명령의 결과는 기록';
}

# ---- 종료 코드는 stdout 마지막 줄에서만 읽음 ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan());
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('x1');
    as_signal('x1', ': dev-flow unit U1');
    as_write('x1', "$work/t/a.t");
    my $resp = sub { ctx_of(as_post('x1', { tool_name => 'Bash', tool_input => { command => $RUN }, tool_response => $_[0] })) };
    like $resp->({ stdout => "dev-flow-exit=1\nmore\n", stderr => '' }), qr/찾지 못해/, '마지막 줄이 아니면 읽지 않음';
    like $resp->({ stdout => "ok\n", stderr => "dev-flow-exit=1\n" }), qr/찾지 못해/, 'stderr의 종료 코드는 읽지 않음';
    like $resp->({ stdout => "ok\nxdev-flow-exit=1\n", stderr => '' }), qr/찾지 못해/, '줄 전체가 정확히 같아야 함';
    is unit_of('U1')->{tdd}{stage}, 'red', '못 읽으면 단계 그대로';
    like $resp->({ stdout => "not ok\ndev-flow-exit=1\n\n  \n", stderr => 'dev-flow-exit=0' }), qr/지금 단계: green/, '끝의 빈 줄은 건너뛰고 읽음';
}

# ---- 서브에이전트 Bash: 모든 단계에서 허용 목록만 ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan());
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('m1');
    as_signal('m1', ': dev-flow unit U1');
    is as_bash('m1', 'mkdir -p t/lib')->{code}, 0, 'red에서도 mkdir은 통과';
    is as_bash('m1', 'npm install left-pad')->{code}, 0, '패키지 설치는 통과';
    my $r = as_bash('m1', 'rm -rf tmp');
    is $r->{code}, 2, '허용 밖 명령은 막음';
    like $r->{err}, qr/파일은 Write\/Edit로 고칩니다. 꼭 필요한 명령이면 메인 세션에 요청합니다/, '막는 이유';
    is as_bash('m1', 'mkdir x > log')->{code}, 2, '리다이렉션은 막음';
    is as_bash('m1', 'ls -la')->{code}, 0, '읽기 전용은 통과';
}

# ---- release 신호 ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan(), work => { U2 => { status => 'done' } });
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('r1');
    as_signal('r1', ': dev-flow unit U1');
    as_write('r1', "$work/t/a.t");
    as_run('r1', $RUN, "not ok\ndev-flow-exit=1\n");
    is running(), 1, '실행 중 1개';

    like as_signal('r1', ': dev-flow release U1'), qr/메인 세션만/, '서브에이전트의 release는 거부';
    is unit_of('U1')->{agent}, 'r1', '거부하면 그대로 묶임';

    my $msg = as_signal(undef, ': dev-flow release U1');
    like $msg, qr/U1.*대기로 되돌렸습니다/s, 'release 결과를 알림';
    is unit_of('U1')->{status}, 'todo', '단위를 todo로';
    ok !exists unit_of('U1')->{agent}, '묶음을 풂';
    ok !exists unit_of('U1')->{assigned_at}, 'assigned_at을 지움';
    is unit_of('U1')->{tdd}{stage}, 'green', 'TDD 기록은 남김';
    is running(), 0, '묶여 있던 에이전트를 실행 중 목록에서 지움';
    is as_write('r1', "$work/lib/A.pm")->{code}, 2, '풀린 에이전트의 쓰기는 막음';

    like as_signal(undef, ': dev-flow release U1'), qr/진행 중인 단위가 아닙니다/, '진행 중이 아닌 단위는 거부';
    like as_signal(undef, ': dev-flow release U2'), qr/이미 끝났/, '끝난 단위는 거부';
    like as_signal(undef, ': dev-flow release U9'), qr/계획에 없/, '없는 단위는 거부';
    like as_signal(undef, ': dev-flow release'), qr/단위 이름/, '단위 이름이 없으면 안내';

    agent_pre('general-purpose', ': dev-flow unit U1');
    is unit_of('U1')->{status}, 'active', '배정만 된 단위';
    as_signal(undef, ': dev-flow release U1');
    is unit_of('U1')->{status}, 'todo', '배정만 된 단위도 되돌림';

    seed(phase => 'plan', plan => sample_plan(0));
    like bash_pre(': dev-flow release U1')->{err}, qr/release <단위>/, '모르는 신호 안내에 release';
}

# ---- 구현 중 계획 수정: plan 신호 ----
{
    local $home = new_home();
    my $plan = checked_plan();
    seed(phase => 'implement', plan => { %$plan, approved => 1 },
        work => { U1 => { status => 'done', tdd => { stage => 'done', stale => 0, test_edited => 1 } },
                  U2 => { status => 'active', agent => 'q1', tdd => { stage => 'green', stale => 0, test_edited => 1 } },
                  U3 => { status => 'todo', tdd => { stage => 'green', stale => 0, test_edited => 1 } } });
    like prompt_text(), qr/계획을 고치려면 계획서를 고친 뒤 `: dev-flow plan <경로>`/, '안내문에 계획 수정 방법';

    open my $fh, '>:encoding(UTF-8)', "$work/docs/plans/p2.md" or die;
    print $fh "전체 테스트: `prove -l t/`\n\n| 단위 | 종류 | 선행 | 파일 | 테스트 |\n|---|---|---|---|---|\n"
        . "| U1 | 코드 | - | lib/A.pm, t/a.t | prove -l t/a.t |\n| U2 | 코드 | - | lib/B.pm, t/b.t | prove -l t/b.t |\n"
        . "| U5 | 코드 | U1 | lib/C.pm, t/c.t | prove -l t/c.t |\n";
    close $fh;
    like as_signal('q1', ': dev-flow plan docs/plans/p2.md'), qr/메인 세션/, '서브에이전트의 plan 신호는 거부';
    is state()->{phase}, 'implement', '그대로 구현 단계';

    my $msg = as_signal(undef, ': dev-flow plan docs/plans/p2.md');
    is state()->{phase}, 'plan', 'plan 신호를 받으면 계획 단계로';
    like $msg, qr/계획 단계로 돌아갑니다/, '돌아간다고 알림';
    like $msg, qr/검사를 통과/, 'Plan 단계의 검사를 거침';
    like $msg, qr/계획 승인/, '승인 안내';
    is scalar @{ state()->{plan}{units} }, 3, '새 계획을 저장';
    ok exists state()->{work}{U3}, '승인 전에는 work를 그대로 둠';
    like as_write('q1', "$work/lib/B.pm")->{err}, qr/계획 단계/, '계획 단계에서는 묶인 서브에이전트의 쓰기도 막음';

    run_hook($home, 'PostToolUse', answered_input({ $approve[0][1] => '승인 (추천)' }, @approve));
    is state()->{phase}, 'implement', '다시 승인하면 구현 단계';
    is unit_of('U1')->{status}, 'done', '이름이 같은 단위는 상태를 이어 감 (done)';
    is unit_of('U2')->{agent}, 'q1', '이름이 같은 단위는 묶음도 이어 감';
    is unit_of('U2')->{tdd}{stage}, 'green', 'TDD 단계도 이어 감';
    ok !exists state()->{work}{U3}, '계획에서 사라진 단위의 work는 지움';
    my $g = prompt_text();
    like $g, qr/\| U5 \| 코드 \| 대기 \|/, '새 단위는 대기';
    like $g, qr/지금 시작할 수 있는 단위: U5/, '선행이 끝난 새 단위는 시작 가능';
    is as_write('q1', "$work/lib/B.pm")->{code}, 0, '다시 승인한 뒤 묶인 서브에이전트는 이어서 작업';

    open $fh, '>:encoding(UTF-8)', "$work/docs/plans/bad.md" or die;
    print $fh "| 단위 | 종류 | 선행 | 파일 | 테스트 |\n|---|---|---|---|---|\n| U1 | 코드 | - | lib/A.pm | prove t/a.t |\n";
    close $fh;
    $msg = as_signal(undef, ': dev-flow plan docs/plans/bad.md');
    is state()->{phase}, 'plan', '검사에 실패해도 계획 단계로';
    like $msg, qr/고칠 점이 있습니다/, '검사 오류를 알림';
    ok exists state()->{work}{U2}, '검사에 실패해도 work는 남김';
}

# ---- assign_ttl 120초 ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'active', assigned_at => time - 200 } });
    like prompt_text(), qr/\| U1 \| 코드 \| 대기 \|/, '120초가 지난 배정은 대기';
}

# =========================== G5: 루트 기준 판정, 늦은 신호, Bash 오탐 ===========================

# 기준 폴더 plugins/daedalus, 저장소 루트 $work. U4는 기준 폴더 바깥(../../README.md)을 고칩니다.
sub root_plan {
    my ($top) = @_;
    my $p = { %{ sample_plan() }, base => 'plugins/daedalus', root => $top };
    $p->{units} = [ map { { %$_, paths => [ map { "plugins/daedalus/$_" } @{ $_->{files} } ] } } @{ $p->{units} } ];
    $p->{units}[3] = { %{ $p->{units}[3] }, files => ['../../README.md'], paths => ['README.md'] };
    return $p;
}
my $ROOT_RUN = 'prove -l t/a.t; echo "dev-flow-exit=$?"';

# ---- 메인 세션: cwd가 하위 폴더여도 plan.root 기준으로 판정 ----
{
    local $home = new_home();
    my $top = $work;
    local $work = "$top/plugins/daedalus";
    make_path($work);
    seed(phase => 'implement', plan => root_plan($top));
    is pre({ tool_name => 'Write', tool_input => { file_path => "$top/README.md" } })->{code}, 0,
        '메인 세션 cwd가 하위 폴더여도 루트 안의 *.md는 고칠 수 있음';
    is pre({ tool_name => 'Write', tool_input => { file_path => "$top/docs/plans/p.md" } })->{code}, 0, '루트의 계획서도 고칠 수 있음';
    is pre({ tool_name => 'Write', tool_input => { file_path => "$top/lib/A.pm" } })->{code}, 2, '루트의 코드 파일은 여전히 막음';
    is pre({ tool_name => 'Write', tool_input => { file_path => '/elsewhere/x.md' } })->{code}, 2, '루트 바깥은 막음';
}

# ---- 서브에이전트: cwd가 하위 폴더여도 root/<paths> 기준으로 판정 ----
{
    local $home = new_home();
    my $top = $work;
    local $work = "$top/plugins/daedalus";    # 서브에이전트와 메인 세션의 cwd가 기준 폴더
    make_path($work);
    seed(phase => 'implement', plan => root_plan($top));
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('g1');
    my $msg = as_signal('g1', ': dev-flow unit U1');
    like $msg, qr/^\Qcd $top\/plugins\/daedalus && $ROOT_RUN\E$/m, 'cwd가 루트가 아니면 실행 명령 안내는 절대 경로로 cd';

    is as_write('g1', 't/a.t')->{code}, 0, '상대 경로는 서브에이전트 cwd로 풀어 root/paths와 비교 (하위 폴더 cwd)';
    is as_write('g1', "$top/plugins/daedalus/t/a.t")->{code}, 0, '절대 경로도 root/paths와 같으면 통과';
    is as_write('g1', "$top/t/a.t")->{code}, 2, '루트의 같은 이름 파일은 다른 파일';
    is as_write('g1', 'plugins/daedalus/t/a.t')->{code}, 2, 'cwd 기준으로 기준 폴더를 한 번 더 붙인 경로는 막음';
    is as_write('g1', '/elsewhere/plugins/daedalus/t/a.t')->{code}, 2, '루트 바깥은 막음';

    is as_bash('g1', "cd $top/plugins/daedalus && $ROOT_RUN")->{code}, 0, 'cd root/기준 폴더 절대 경로는 통과';
    like as_run('g1', "cd . && $ROOT_RUN", "not ok\ndev-flow-exit=1\n"), qr/지금 단계: green/,
        'cd 대상(상대)은 cwd로 풀어 root/기준 폴더와 같으면 테스트 실행으로 기록';
    is as_run('g1', "cd plugins/daedalus && $ROOT_RUN", "ok\ndev-flow-exit=0\n"), '',
        'cwd 기준으로 풀어 root/기준 폴더가 아니면 기록하지 않음';
    is unit_of('U1')->{tdd}{stage}, 'green', '기록하지 않은 실행은 단계를 바꾸지 않음';
}

# ---- 서브에이전트: cwd가 기준 폴더이고 cd 없이 실행 ----
# Claude Code는 `cd <지금 cwd> && …`의 cd 부분을 떼고 훅에 넘깁니다. cwd가 root/기준 폴더와 같으면 cd 없이도 테스트 실행입니다.
{
    local $home = new_home();
    my $top = $work;
    local $work = "$top/plugins/daedalus";
    make_path($work);
    seed(phase => 'implement', plan => root_plan($top));
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('g3');
    as_signal('g3', ': dev-flow unit U1');
    is as_write('g3', 't/a.t')->{code}, 0, 'red 단계에서 테스트 파일을 씀';
    is as_bash('g3', $ROOT_RUN)->{code}, 0, 'cwd가 root/기준 폴더면 cd 없는 테스트 실행 명령도 통과';
    like as_run('g3', $ROOT_RUN, "not ok\ndev-flow-exit=1\n"), qr/지금 단계: green/, 'cd 없는 실행도 기록해 단계를 옮김';
    is unit_of('U1')->{tdd}{stage}, 'green', 'red에서 green으로 옮김';
}

# ---- 서브에이전트: cwd가 다른 하위 폴더 ----
{
    local $home = new_home();
    my $top = $work;
    local $work = "$top/docs";
    make_path($work);
    seed(phase => 'implement', plan => root_plan($top));
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('g2');
    as_signal('g2', ': dev-flow unit U1');
    is as_write('g2', 't/a.t')->{code}, 2, '다른 하위 폴더에서 푼 상대 경로는 계획 파일이 아님';
    is as_write('g2', "$top/plugins/daedalus/t/a.t")->{code}, 0, '절대 경로로 쓰면 통과';
    is as_run('g2', $ROOT_RUN, "ok\ndev-flow-exit=0\n"), '', 'cwd가 기준 폴더가 아니면 cd 없는 실행은 기록하지 않음';
    like as_run('g2', "cd $top/plugins/daedalus && $ROOT_RUN", "not ok\ndev-flow-exit=1\n"), qr/지금 단계: green/,
        'cd root/기준 폴더 절대 경로의 실행은 기록';
}

# ---- 기준 폴더 바깥 파일(../../README.md)도 루트 안이면 고칠 수 있음 ----
{
    local $home = new_home();
    my $top = $work;
    seed(phase => 'implement', plan => root_plan($top),
        work => { map({ ($_ => { status => 'done' }) } qw(U1 U2 U3)), U4 => { status => 'active', assigned_at => time } });
    my $msg = as_signal('d1', ': dev-flow unit U4');
    like $msg, qr/\.\.\/\.\.\/README\.md/, '고칠 수 있는 파일은 계획에 적은 그대로 안내';
    is as_write('d1', "$top/README.md")->{code}, 0, '루트의 README.md(../../README.md)는 통과';
    is as_write('d1', 'README.md')->{code}, 0, '상대 경로(cwd가 루트)도 통과';
    is as_write('d1', "$top/plugins/daedalus/README.md")->{code}, 2, '기준 폴더의 README.md는 다른 파일';
    {
        local $work = "$top/plugins/daedalus";
        is as_write('d1', 'README.md')->{code}, 2, 'cwd가 기준 폴더면 README.md는 기준 폴더의 파일이라 막음';
        is as_write('d1', "$top/README.md")->{code}, 0, 'cwd가 기준 폴더여도 루트 README.md 절대 경로는 통과';
    }
}

# ---- paths가 없는 오래된 계획: root/기준 폴더/files ----
{
    local $home = new_home();
    my $top = $work;
    local $work = "$top/docs";
    make_path($work);
    seed(phase => 'implement', plan => { %{ sample_plan() }, base => 'plugins/daedalus', root => $top });
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('o1');
    as_signal('o1', ': dev-flow unit U1');
    is as_write('o1', "$top/plugins/daedalus/t/a.t")->{code}, 0, 'paths가 없으면 root/기준 폴더/files와 비교';
    is as_write('o1', "$work/plugins/daedalus/t/a.t")->{code}, 2, 'cwd가 아니라 root 기준';
}

# ---- 늦은 unit 신호 ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'active', assigned_at => time - 601 } });
    my $msg = as_signal('late', ': dev-flow unit U1');
    like $msg, qr/U1\(코드\)을 맡았습니다/, '배정 시간이 지났어도 묶이지 않은 배정이면 늦은 신호로 묶음';
    is unit_of('U1')->{agent}, 'late', '늦게 알린 에이전트에게 묶음';
    like prompt_text(), qr/\| U1 \| 코드 \| 진행 중 \|/, '늦게라도 묶이면 진행 중';
    like as_signal('late2', ': dev-flow unit U1'), qr/다른 에이전트/, '이미 묶였으면 다른 에이전트는 묶지 않음';

    # 시간이 지난 배정을 메인 세션이 다시 배정: 먼저 알린 쪽이 묶임
    seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'active', assigned_at => time - 601 } });
    is agent_pre('general-purpose', ': dev-flow unit U1')->{code}, 0, '시간이 지난 배정은 다시 배정';
    ok unit_of('U1')->{assigned_at} > time - 60, '다시 배정하면 새 assigned_at';
    like as_signal('new', ': dev-flow unit U1'), qr/맡았습니다/, '먼저 알린 에이전트가 묶임';
    like as_signal('old', ': dev-flow unit U1'), qr/다른 에이전트/, '나중에 알린 에이전트는 묶지 않음';
    is unit_of('U1')->{agent}, 'new', '묶음은 먼저 알린 쪽';

    # 배정된 적 없거나 되돌린 단위는 거부
    seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'todo', tdd => { stage => 'green', stale => 0, test_edited => 1 } } });
    like as_signal('z', ': dev-flow unit U1'), qr/맡기지 않았/, '되돌린(todo) 단위는 묶지 않음';
    like as_signal('z', ': dev-flow unit U2'), qr/맡기지 않았/, '한 번도 배정되지 않은 단위는 묶지 않음';
    seed(phase => 'implement', plan => sample_plan(), work => { U1 => { status => 'active' } });
    like as_signal('z', ': dev-flow unit U1'), qr/맡았습니다/, 'assigned_at이 없는 active(시간 만료 아님)는 지금처럼 묶음';
}

# ---- 서브에이전트 Bash: 리다이렉션과 검사 명령 ----
{
    my $p = Harness::DevFlow::Phase::Implement->new(config => Harness::Config->new);
    ok $p->subagent_bash_ok($_), "검사 명령 허용: $_" for
        'perl -c lib/A.pm 2>&1', 'node --check a.js', 'npx tsc --noEmit', 'tsc -p .', 'cargo check', 'cargo clippy &>/dev/null',
        'go vet ./...', 'go build ./... 2>/dev/null', 'npx eslint src', 'eslint src', 'ruff check .', 'mypy src', 'pytest -q',
        'python -m pytest -q 2>&1', 'python3 -m pytest', 'npm test', 'npm run test', 'npm run lint', 'prove -l t/ 2>&1 | tail -5',
        'cd pkg && prove -l t/a.t 2>&1; echo "dev-flow-exit=$?"', 'perl -c lib/A.pm >/dev/null 2>&1';
    ok !$p->subagent_bash_ok($_), "막음: $_" for
        'pytestx', 'go build ./... > out.txt', 'prove -l t/ 2> err.log', 'npm run build', 'tsc && rm -rf dist';
}
{
    local $home = new_home();
    seed(phase => 'implement', plan => { %{ sample_plan() }, base => 'plugins/daedalus', root => $work });
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('v1');
    as_signal('v1', ': dev-flow unit U1');
    as_write('v1', "$work/plugins/daedalus/t/a.t");
    my $run = sub { my $c = shift; ctx_of(as_post('v1', { tool_name => 'Bash', tool_input => { command => $c }, tool_response => { stdout => $_[0], stderr => '' } })) };
    is $run->('cd plugins/daedalus && prove -l t/a.t2>&1; echo "dev-flow-exit=$?"', "dev-flow-exit=1\n"), '',
        '낱말에 붙은 2>&1은 지우지 않음(다른 테스트 파일)';
    is $run->('cd plugins/daedalus && prove -l t/a.t > out.txt; echo "dev-flow-exit=$?"', "dev-flow-exit=1\n"), '',
        '파일로 내보내는 리다이렉션은 테스트 실행이 아님';
    like $run->('cd plugins/daedalus && prove -l t/a.t 2>&1; echo "dev-flow-exit=$?"', "not ok\ndev-flow-exit=1\n"), qr/지금 단계: green/,
        '2>&1이 붙은 테스트 실행도 기록';
    is as_bash('v1', 'cd plugins/daedalus && prove -l t/a.t >/dev/null 2>&1; echo "dev-flow-exit=$?"')->{code}, 0, '>/dev/null 2>&1 붙은 실행은 통과';
    like $run->('cd plugins/daedalus && prove -l t/a.t &>/dev/null; echo "dev-flow-exit=$?"', "ok\ndev-flow-exit=0\n"), qr/지금 단계: refactor/,
        '&>/dev/null이 붙은 테스트 실행도 기록';
    like $run->('cd plugins/daedalus && prove -l t/a.t 1>&2; echo "dev-flow-exit=$?" 2>/dev/null', "dev-flow-exit=0\n"), qr/지금 단계: refactor/,
        '1>&2, 2>/dev/null도 지우고 비교';
}

# ---- 문서 단위가 막힐 때는 테스트 실행 명령 예를 보여 주지 않음 ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => { %{ sample_plan() }, base => 'plugins/daedalus' },
        work => { map({ ($_ => { status => 'done' }) } qw(U1 U2)), U3 => { status => 'active', agent => 'c1' }, U4 => { status => 'active', agent => 'd1' } });
    my $err = as_bash('d1', 'rm -rf tmp')->{err};
    like $err, qr/서브에이전트가 실행할 수 없는 명령/, '문서 단위의 바꾸는 Bash는 막음';
    unlike $err, qr/dev-flow-exit/, '문서 단위에는 테스트 실행 명령 예가 없음';
    unlike $err, qr/읽어서 확인;/, '문서 단위의 확인 방법을 명령처럼 보여 주지 않음';
    like as_bash('c1', 'rm -rf tmp')->{err}, qr/dev-flow-exit/, '코드 단위는 테스트 실행 명령 예를 보여 줌';
}

# =========================== P3: 단위별 프로젝트 명령, 테스트 안내는 절대 경로 ===========================

# plan.commands는 Plan 단계가 저장합니다. 여기서는 계획 상태에 직접 넣습니다.
sub cmd_plan {
    return { %{ sample_plan() }, commands => [
        { cmd => 'adb shell input tap',        units => ['U1', 'U9'] },
        { cmd => 'adb shell uiautomator dump', units => ['U2'] },
        { cmd => 'adb pull',                   units => ['U1'] },
    ] };
}

# ---- subagent_bash_ok: 추가 목록(선택 인자)도 같은 규칙으로 판정 ----
{
    my $p = Harness::DevFlow::Phase::Implement->new(config => Harness::Config->new);
    my $extra = ['adb shell input tap'];
    ok $p->subagent_bash_ok('adb shell input tap 100 200', $extra), '추가 목록의 앞부분과 낱말 단위로 맞으면 허용';
    ok $p->subagent_bash_ok('adb shell input tap', $extra), '앞부분과 정확히 같아도 허용';
    ok !$p->subagent_bash_ok('adb shell input tap 100 200'), '추가 목록 없이 부르면(기존 호출) 막음';
    ok !$p->subagent_bash_ok('adb shell input tap 100 200', []), '빈 추가 목록이면 막음';
    ok $p->subagent_bash_ok('mkdir x', $extra), '추가 목록이 있어도 전역 허용 목록은 그대로';
    ok $p->subagent_bash_ok('adb shell input tap 1 2 && adb shell input tap 3 4 && mkdir x', $extra), '추가 목록 조각과 전역 허용 조각을 이어도 허용';
    ok $p->subagent_bash_ok('adb shell input tap 1 2 2>&1', $extra), '지워도 되는 리다이렉션은 괜찮음';
    ok !$p->subagent_bash_ok($_, $extra), "추가 목록도 같은 규칙으로 막음: $_" for
        'adb shell input tapx 1', 'adb shell', 'adb shell input', 'adb shell input tap 1 2 > out.txt',
        'adb shell input tap $(rm -rf x)', 'adb shell input tap `id`', 'adb shell input tap 1; rm -rf x',
        'adb shell input tap 1 | sh', 'adb shell input tap <(x)', 'adb shell input tap 1 < in.txt';
}

# ---- 서브에이전트: 맡은 단위에 선언된 명령만 실행 ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => cmd_plan());
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('p1');
    my $msg = as_signal('p1', ': dev-flow unit U1');
    like $msg, qr/프로젝트 명령\(adb shell input tap, adb pull\)/, '단위 안내에 이 단위가 쓸 수 있는 프로젝트 명령';
    unlike $msg, qr/uiautomator/, '다른 단위의 프로젝트 명령은 안내하지 않음';

    is as_bash('p1', 'adb shell input tap 100 200')->{code}, 0, '맡은 단위에 선언된 명령은 통과';
    is as_bash('p1', 'adb pull /sdcard/s.png')->{code}, 0, '맡은 단위에 선언된 다른 명령도 통과';
    is as_bash('p1', 'adb shell input tap 1 2 && mkdir x')->{code}, 0, '선언한 명령과 전역 허용 명령을 이어도 통과';
    my $r = as_bash('p1', 'adb shell uiautomator dump');
    is $r->{code}, 2, '다른 단위에 선언된 명령은 막음';
    like $r->{err}, qr/프로젝트 명령\(adb shell input tap, adb pull\)/, '막을 때 이 단위가 쓸 수 있는 프로젝트 명령을 보여 줌';
    is as_bash('p1', $_)->{code}, 2, "선언한 명령도 전역 금지는 그대로: $_" for
        'adb shell input tap 1 2 > /sdcard/x', 'adb shell input tap $(id)', 'adb shell input tap 1; rm -rf x', 'adb shell', 'adb shell input tapx';

    # U2는 자기 명령만
    seed(phase => 'implement', plan => cmd_plan(), work => { U2 => { status => 'active', agent => 'p2' } });
    is as_bash('p2', 'adb shell uiautomator dump')->{code}, 0, 'U2는 U2에 선언된 명령 통과';
    like as_bash('p2', 'adb shell input tap 1 2')->{err}, qr/프로젝트 명령\(adb shell uiautomator dump\)/, 'U2는 U1 명령을 막고 U2 명령을 보여 줌';

    # 선언된 명령이 없는 단위
    seed(phase => 'implement', plan => cmd_plan(),
        work => { map({ ($_ => { status => 'done' }) } qw(U1 U2)), U3 => { status => 'active', agent => 'p3' } });
    $r = as_bash('p3', 'adb shell input tap 1 2');
    is $r->{code}, 2, '선언된 명령이 없는 단위는 막음';
    unlike $r->{err}, qr/프로젝트 명령/, '쓸 수 있는 프로젝트 명령이 없으면 문구에서 생략';
    unlike as_signal('p3', ': dev-flow unit U3'), qr/프로젝트 명령/, '쓸 수 있는 프로젝트 명령이 없으면 단위 안내에서 생략';

    # 메인 세션은 선언한 명령도 실행할 수 없음 (MainPolicy는 그대로)
    is bash_pre('adb shell input tap 100 200')->{code}, 2, '메인 세션은 선언한 명령도 실행할 수 없음';
    is bash_pre('adb shell uiautomator dump')->{code}, 2, '메인 세션은 다른 단위에 선언된 명령도 실행할 수 없음';

    ok !-e "$home/.claude/harness/logs/errors.log", '훅 실행 중 오류 기록이 없음 (프로젝트 명령)'
        or diag do { open my $fh, '<', "$home/.claude/harness/logs/errors.log"; local $/; <$fh> };
}

# ---- commands가 없거나 꼴이 틀린 오래된 상태는 그대로 동작 ----
{
    local $home = new_home();
    for my $plan (sample_plan(), { %{ sample_plan() }, commands => 'x' },
                  { %{ sample_plan() }, commands => [ 'adb', { cmd => 'adb shell input tap' }, { units => ['U1'] }, { cmd => 'adb pull', units => 'U1' } ] }) {
        seed(phase => 'implement', plan => $plan, work => { U1 => { status => 'active', agent => 'o1' } });
        my $r = as_bash('o1', 'adb shell input tap 1 2');
        is $r->{code}, 2, '선언된 명령이 없는(또는 꼴이 틀린) 상태에서는 막음';
        unlike $r->{err}, qr/프로젝트 명령/, '프로젝트 명령 문구 없음';
        is as_bash('o1', 'mkdir x')->{code}, 0, '전역 허용 목록은 그대로';
        unlike as_signal('o1', ': dev-flow unit U1'), qr/프로젝트 명령/, '단위 안내에도 프로젝트 명령 없음';
    }
    ok !-e "$home/.claude/harness/logs/errors.log", '훅 실행 중 오류 기록이 없음 (오래된 상태)'
        or diag do { open my $fh, '<', "$home/.claude/harness/logs/errors.log"; local $/; <$fh> };
}

# ---- 테스트 실행 안내: 루트를 알면 cwd와 상관없이 절대 경로 ----
{
    my $st = Harness::Store->new(session => '')->scope('DevFlow');
    $st->set(plan => { %{ sample_plan() }, base => 'plugins/daedalus' });
    is $phase->cd_prefix($st), 'cd plugins/daedalus && ', '루트를 모르면(ctx 없음) 기준 폴더 상대 경로';
    $st->set(plan => sample_plan());
    is $phase->cd_prefix($st), '', '루트도 기준 폴더도 없으면 cd 없음';
}
{
    local $home = new_home();
    my $top = $work;
    seed(phase => 'implement', plan => root_plan($top));
    agent_pre('general-purpose', ': dev-flow unit U1');
    my $start = sub_start('k1');    # cwd가 루트
    like ctx_of($start), qr/\Qcd $top\/plugins\/daedalus && <단위 테스트 명령>\E/, 'SubagentStart 안내도 cwd가 루트일 때 절대 경로';
    my $msg = as_signal('k1', ': dev-flow unit U1');
    like $msg, qr/^\Qcd $top\/plugins\/daedalus && $ROOT_RUN\E$/m, 'cwd가 루트여도 실행 명령 안내는 절대 경로로 cd';
    unlike $msg, qr/^cd plugins\/daedalus/m, '상대 경로 cd는 안내하지 않음';
    is as_write('k1', "$top/plugins/daedalus/t/a.t")->{code}, 0, 'red에서 테스트 파일을 씀';
    {
        local $work = "$top/docs";    # 서브에이전트가 다른 폴더로 옮김
        make_path($work);
        is as_run('k1', "cd plugins/daedalus && $ROOT_RUN", "cd: no such file or directory\ndev-flow-exit=1\n"), '',
            '실패한 cd 뒤 echo가 찍은 종료 코드(cd 대상이 기준 폴더가 아님)는 기록하지 않음';
        is unit_of('U1')->{tdd}{stage}, 'red', '기록하지 않았으니 단계 그대로';
        like as_run('k1', "cd $top/plugins/daedalus && $ROOT_RUN", "not ok\ndev-flow-exit=1\n"), qr/지금 단계: green/,
            '안내한 절대 경로 명령은 다른 폴더에서 실행해도 기록';
    }
}

# ---- R2: 테스트 출력을 record_run에 넘김 (돌지 않은 실패는 red 유지) ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan());
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('n1');
    as_signal('n1', ': dev-flow unit U1');
    is as_write('n1', "$work/t/a.t")->{code}, 0, 'red에서 테스트 파일을 씀';
    my $msg = as_run('n1', $RUN, "t/a.t .. Dubious, test returned 255 (wstat 65280, 0xff00)\ndev-flow-exit=1\n");
    is unit_of('U1')->{tdd}{stage}, 'red', '컴파일 오류 출력(Dubious, test returned 255)의 실패는 red 유지';
    like $msg, qr/돌지 않았습니다/, '테스트가 돌지 않았다고 안내';
    like $msg, qr/지금 단계: red/, '지금 단계 red';
    $msg = as_run('n1', $RUN, "t/a.t .. \nnot ok 1 - 새 기능\nFailed 1/1 subtests\ndev-flow-exit=1\n");
    is unit_of('U1')->{tdd}{stage}, 'green', '정상 실패 출력이면 green으로';
    like $msg, qr/red를 확인했습니다/, 'red 확인 안내';
}

# ---- R2: reset 신호 ----
{
    local $home = new_home();
    seed(phase => 'implement', plan => sample_plan(), work => { U2 => { status => 'done', tdd => { stage => 'done', stale => 0, test_edited => 1 } } });
    agent_pre('general-purpose', ': dev-flow unit U1');
    sub_start('z1');
    as_signal('z1', ': dev-flow unit U1');
    as_write('z1', "$work/t/a.t");
    as_run('z1', $RUN, "not ok\ndev-flow-exit=1\n");
    is unit_of('U1')->{tdd}{stage}, 'green', 'reset 전 U1은 green';

    like as_signal('z1', ': dev-flow reset U1'), qr/메인 세션만/, '서브에이전트의 reset은 안내만';
    is unit_of('U1')->{tdd}{stage}, 'green', '서브에이전트가 보내면 단계를 바꾸지 않음';

    like as_signal(undef, ': dev-flow reset'), qr/단위 이름/, '단위 이름이 없으면 안내';
    like as_signal(undef, ': dev-flow reset U9'), qr/계획에 없/, '계획에 없는 단위는 안내만';
    like as_signal(undef, ': dev-flow reset U4'), qr/TDD 단계가 없는 단위/, '코드가 아닌 단위는 안내만';
    ok !exists unit_of('U4')->{tdd}, '문서 단위에는 TDD 기록을 만들지 않음';
    like as_signal(undef, ': dev-flow reset U2'), qr/이미 끝났/, '끝난 단위는 되돌리지 않음';
    is unit_of('U2')->{tdd}{stage}, 'done', '끝난 단위의 단계는 그대로';
    is unit_of('U2')->{status}, 'done', '끝난 단위의 상태는 그대로';

    my $msg = as_signal(undef, ': dev-flow reset U1');
    like $msg, qr/U1.*red/s, 'reset 결과를 알림';
    like $msg, qr/테스트 파일 잠금이 풀리고 구현 파일은 다시 잠깁니다\. 구현이 이미 테스트를 통과시키면 새 실패 테스트를 더해야 red를 확인할 수 있습니다/,
        '잠금과 새 실패 테스트 안내';
    is unit_of('U1')->{tdd}{stage}, 'red', '진행 중 코드 단위를 red로 되돌림';
    is unit_of('U1')->{tdd}{test_edited}, 0, 'test_edited를 0으로';
    is unit_of('U1')->{tdd}{stale}, 0, 'stale을 0으로';
    is unit_of('U1')->{status}, 'active', '상태(active)는 그대로';
    is unit_of('U1')->{agent}, 'z1', '묶인 에이전트는 그대로';
    is as_write('z1', "$work/lib/A.pm")->{code}, 2, 'reset 뒤 구현 파일은 다시 잠김';
    is as_write('z1', "$work/t/a.t")->{code}, 0, 'reset 뒤 테스트 파일은 고칠 수 있음';

    $msg = as_signal(undef, ': dev-flow reset U3');
    like $msg, qr/U3.*red/s, '대기인 코드 단위도 reset';
    is unit_of('U3')->{tdd}{stage}, 'red', '대기 단위의 단계는 red';
    ok !defined unit_of('U3')->{status} || unit_of('U3')->{status} eq 'todo', '대기 단위의 상태는 바꾸지 않음';

    like prompt_text(), qr/: dev-flow reset <단위>/, '구현 단계 안내에 reset 사용법';
    like $phase->rules(5), qr/`: dev-flow reset <단위>`/, 'rules에 reset 사용법';

    seed(phase => 'plan', plan => sample_plan(0));
    like bash_pre(': dev-flow reset U1')->{err}, qr/구현 단계 신호: [^.]*reset <단위>/, '모르는 신호 안내의 구현 단계 신호에 reset';
}

done_testing;
