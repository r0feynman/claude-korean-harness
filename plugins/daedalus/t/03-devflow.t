use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/lib";
use Test::More;
use JSON::PP;
use TestKit;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
local $ENV{CLAUDE_HARNESS_DISABLE} = 'AskDecision';    # 이 파일은 DevFlow만 검사합니다.

my $home = new_home();
my $write = { tool_name => 'Write', tool_input => { file_path => '/tmp/x' }, prompt_id => 'p1' };
my $bash_ro = { tool_name => 'Bash', tool_input => { command => 'git status' }, prompt_id => 'p1' };
sub phase { my $f = (shift // $home) . "/.claude/harness/state/test-session.json"; return 'idle' unless -e $f;
    open my $fh, '<:raw', $f; local $/; (JSON::PP->new->utf8->decode(<$fh>)->{DevFlow}{phase}) // 'idle' }

# ---- 대기 단계: 분류 전에는 첫 수정을 막음 ----
my $r = run_hook($home, 'UserPromptSubmit', { prompt => '로그인 기능 만들어줘', prompt_id => 'p1' });
like $r->{out}, qr/요청의 종류를 판단/, '요청마다 분류 지침을 넣음';
like $r->{out}, qr/dev-flow deliverable/, '결과물 요청 분류도 안내';
is run_hook($home, 'PreToolUse', $bash_ro)->{code}, 0, '읽기 전용 Bash는 분류 전에도 통과';
$r = run_hook($home, 'PreToolUse', $write);
is $r->{code}, 2, '분류 전 첫 수정은 막음';
like $r->{err}, qr/dev-flow task/, '막을 때 분류 방법을 알려 줌';
is run_hook($home, 'PreToolUse', { %$write, prompt_id => undef })->{code}, 0, 'prompt_id를 모르면 막지 않음';
is run_hook($home, 'PreToolUse', { %$write, agent_id => 'a1' })->{code}, 0, '하위 에이전트는 막지 않음';
is run_hook($home, 'PreToolUse', { tool_name => 'Agent', tool_input => { subagent_type => $_ }, prompt_id => 'p1' })->{code}, 0, "읽기 전용 에이전트는 분류 전에도 통과: $_"
    for qw(web-fetch Explore Plan claude-code-guide);
is run_hook($home, 'PreToolUse', { tool_name => 'Agent', tool_input => { subagent_type => 'general-purpose' }, prompt_id => 'p1' })->{code}, 2, '파일을 바꿀 수 있는 에이전트는 분류 전에 막음';
is run_hook($home, 'PreToolUse', { tool_name => 'Agent', tool_input => {}, prompt_id => 'p1' })->{code}, 2, '종류를 모르는 에이전트도 막음';

# 단순 작업 신호 -> 같은 요청에서는 통과, 다음 요청에서는 다시 분류
is run_hook($home, 'PreToolUse', { tool_name => 'Bash', tool_input => { command => ': dev-flow task' }, prompt_id => 'p1' })->{code}, 0, 'task 신호 통과';
is run_hook($home, 'PreToolUse', $write)->{code}, 0, '분류 뒤에는 수정 통과';
is run_hook($home, 'PreToolUse', { %$write, prompt_id => 'p2' })->{code}, 2, '다음 요청에서는 다시 분류해야 함';

# ---- 이해 확인 단계 ----
my @confirm = ['이해 확인', "정리: 로그인 기능을 만듭니다.\n이해한 내용이 맞나요?", [['맞아요', '이대로 인터뷰로 넘어갑니다.'], ['고칠 부분 있어요', '다시 정리합니다.']]];
run_hook($home, 'PreToolUse', { %{ ask_input(@confirm) }, prompt_id => 'p2' });
is phase(), 'idle', '질문 제목만으로는 흐름을 시작하지 않음';
is run_hook($home, 'PreToolUse', { tool_name => 'Bash', tool_input => { command => ': dev-flow requirement 로그인' }, prompt_id => 'p2' })->{code}, 0, 'requirement 신호 통과';
is phase(), 'confirm', 'requirement 신호로 confirm 단계 시작';
like run_hook($home, 'PostToolUse', { tool_name => 'Bash', tool_input => { command => ': dev-flow requirement 로그인' } })->{json}{hookSpecificOutput}{additionalContext}, qr/표현 맞추기/, '흐름을 시작하면 이해 단계 안내를 바로 줌';
is run_hook($home, 'PreToolUse', { %$write, prompt_id => 'p2' })->{code}, 2, 'confirm 단계에서는 수정을 막음';
is run_hook($home, 'PreToolUse', { tool_name => 'Agent', tool_input => {}, prompt_id => 'p2' })->{code}, 2, 'confirm 단계에서는 에이전트도 막음';
is run_hook($home, 'PreToolUse', { %$bash_ro, prompt_id => 'p2' })->{code}, 0, 'confirm 단계에서도 읽기는 허용';
like run_hook($home, 'UserPromptSubmit', { prompt_id => 'p3' })->{out}, qr/이해 확인 단계/, 'confirm 단계 안내';

my $q = $confirm[0][1];
$r = run_hook($home, 'PostToolUse', answered_input({ $q => '고칠 부분 있어요' }, @confirm));
like $r->{json}{hookSpecificOutput}{additionalContext}, qr/다시 이해한 내용을 본문에/, '고칠 부분이 있으면 다시 이해해 본문에 쓰라고 안내';
is phase(), 'confirm', '여전히 confirm 단계';
$r = run_hook($home, 'PostToolUse', answered_input({ $q => '맞아요' }, @confirm));
like $r->{json}{hookSpecificOutput}{additionalContext}, qr/바로 인터뷰를 시작/, '맞아요를 고르면 묻지 않고 바로 인터뷰 시작';
is phase(), 'interview', 'interview 단계로';

# ---- 인터뷰 단계 ----
is run_hook($home, 'PreToolUse', { %$write, prompt_id => 'p3' })->{code}, 2, 'interview 단계에서는 수정을 막음';
my @bad = ['저장소', '어디에 저장할까요?', [['파일', '짧음'], ['DB', '데이터베이스에 저장합니다.']]];
$r = run_hook($home, 'PreToolUse', ask_input(@bad));
is $r->{code}, 2, '설명과 추천안이 부족한 질문은 막음';
like $r->{err}, qr/추천안/, '무엇을 보완할지 알려 줌';
my @good = ['저장 위치', '로그인 정보를 어디에 저장할지 정해야 보안 수준과 구현 범위가 결정됩니다.',
    [['DB (추천)', '데이터베이스에 저장합니다. 여러 서버에서 함께 쓸 수 있습니다.'], ['파일', '파일에 저장합니다. 간단하지만 서버 하나에서만 쓸 수 있습니다.']]];
is run_hook($home, 'PreToolUse', ask_input(@good))->{code}, 0, '잘 갖춘 질문은 통과';
my @good_wrong_order = ['저장 위치', $good[0][1], [reverse @{ $good[0][2] }]];
like run_hook($home, 'PreToolUse', ask_input(@good_wrong_order))->{err}, qr/첫 번째/, '추천안이 첫 선택지가 아니면 막음';
run_hook($home, 'PostToolUse', answered_input({ $good[0][1] => 'DB (추천)' }, @good));
like run_hook($home, 'UserPromptSubmit', { prompt_id => 'p4' })->{out}, qr/현재 상태: 분류표 없음/, '인터뷰 상태를 안내';

my @end = ['인터뷰 종료', '더 정할 것이 없습니다. 인터뷰를 마칠까요?', [['마치기 (추천)', '인터뷰를 끝내고 다음으로 갑니다.'], ['더 물어보기', '모호한 부분을 더 묻습니다.']]];
like run_hook($home, 'PreToolUse', ask_input(@end))->{err}, qr/분류표를 아직 기록하지/, '분류표가 없으면 종료 질문을 막음';
my $table = ': dev-flow table 목표=명확 범위=명확 동작=명확 예외=없음 제약=명확 완료기준=명확 기존코드=해당없음 하지않을것=명확';
is run_hook($home, 'PreToolUse', { tool_name => 'Bash', tool_input => { command => $table }, prompt_id => 'p4' })->{code}, 0, 'table 신호는 인터뷰 단계에서 통과';
like run_hook($home, 'PostToolUse', { tool_name => 'Bash', tool_input => { command => $table } })->{json}{hookSpecificOutput}{additionalContext},
    qr/모호도 0\.15/, 'table 신호를 기록하고 모호도를 알려 줌';
is run_hook($home, 'PreToolUse', ask_input(@end))->{code}, 0, '조건을 갖추면 종료 질문 통과 (형식 검사 제외)';
$r = run_hook($home, 'PostToolUse', { %{ answered_input({ $end[0][1] => '마치기 (추천)' }, @end) }, prompt_id => 'p4' });
like $r->{json}{hookSpecificOutput}{additionalContext}, qr/저장 위치: DB/, '마치면 정한 내용을 정리해 줌';
is phase(), 'plan', '마치면 계획 단계로';
is run_hook($home, 'PreToolUse', { tool_name => 'Write', tool_input => { file_path => 'docs/plans/x.md' }, prompt_id => 'p4' })->{code}, 0, '계획 단계에서 계획서 쓰기는 통과';
is run_hook($home, 'PreToolUse', { tool_name => 'Write', tool_input => { file_path => 'lib/x.pm' }, prompt_id => 'p4' })->{code}, 2, '계획 단계에서 코드 쓰기는 막음';

# ---- 신호: requirement, cancel, 잘못된 신호 ----
run_hook($home, 'PreToolUse', { tool_name => 'Bash', tool_input => { command => ': dev-flow requirement "결제 기능"' }, prompt_id => 'p5' });
is phase(), 'confirm', 'requirement 신호로 흐름 시작';
like run_hook($home, 'UserPromptSubmit', { prompt_id => 'p6' })->{out}, qr/요구사항: 결제 기능/, '제목을 안내에 표시';
run_hook($home, 'PreToolUse', { tool_name => 'Bash', tool_input => { command => ': dev-flow cancel' }, prompt_id => 'p6' });
is phase(), 'idle', 'cancel 신호로 흐름 종료';
is run_hook($home, 'PreToolUse', { %$write, prompt_id => 'p6' })->{code}, 0, 'cancel한 요청에서는 수정 가능';
is run_hook($home, 'PreToolUse', { tool_name => 'Bash', tool_input => { command => ': dev-flow oops' } })->{code}, 2, '알 수 없는 신호는 알려 줌';


# ---- 결과물 요청: 이해 확인만 거치고 인터뷰 없이 진행 ----
like run_hook($home, 'PreToolUse', { %$write, prompt_id => 'p7' })->{err}, qr/dev-flow deliverable/, '막을 때 결과물 요청 분류도 알려 줌';
is run_hook($home, 'PreToolUse', { tool_name => 'Bash', tool_input => { command => ': dev-flow deliverable 조사 보고서' }, prompt_id => 'p7' })->{code}, 0, 'deliverable 신호 통과';
is phase(), 'confirm', 'deliverable 신호로 이해 확인 단계 시작';
$r = run_hook($home, 'PostToolUse', { tool_name => 'Bash', tool_input => { command => ': dev-flow deliverable 조사 보고서' } });
like $r->{json}{hookSpecificOutput}{additionalContext}, qr/결과물 요청: 조사 보고서/, '결과물 요청임을 안내';
like $r->{json}{hookSpecificOutput}{additionalContext}, qr/인터뷰는 하지 않습니다/, '인터뷰가 없다고 안내';
is run_hook($home, 'PreToolUse', { %$write, prompt_id => 'p7' })->{code}, 2, '확인 전에는 결과물 작성도 막음';
$r = run_hook($home, 'PostToolUse', { %{ answered_input({ $q => '맞아요' }, @confirm) }, prompt_id => 'p7' });
like $r->{json}{hookSpecificOutput}{additionalContext}, qr/바로 작업을 시작/, '맞아요면 인터뷰 없이 바로 작업';
is phase(), 'idle', '결과물 요청은 확인 뒤 대기 단계로';
is run_hook($home, 'PreToolUse', { %$write, prompt_id => 'p7' })->{code}, 0, '확인한 요청에서는 바로 작성 가능';
run_hook($home, 'PreToolUse', { tool_name => 'Bash', tool_input => { command => ': dev-flow requirement 다음 기능' }, prompt_id => 'p8' });
run_hook($home, 'PostToolUse', { %{ answered_input({ $q => '맞아요' }, @confirm) }, prompt_id => 'p8' });
is phase(), 'interview', '결과물 요청 뒤 새 요구사항은 다시 인터뷰로 감 (종류가 남지 않음)';

# ---- 하위 에이전트와 SubagentStart/SubagentStop 배선 ----
{
    my $h = new_home();
    my $errlog = "$h/.claude/harness/logs/errors.log";
    my $sub = sub { my ($cmd) = @_; { tool_name => 'Bash', tool_input => { command => $cmd }, prompt_id => 's1', agent_id => 'a1' } };
    for my $sig ('task', 'requirement 하위 기능', 'deliverable 보고서', 'cancel') {
        my $r = run_hook($h, 'PreToolUse', $sub->(": dev-flow $sig"));
        is $r->{code}, 2, "하위 에이전트의 공통 신호는 막음: $sig";
        like $r->{err}, qr/서브에이전트는 흐름을 바꾸는 신호/, "막는 이유를 알려 줌: $sig";
    }
    is phase($h), 'idle', '하위 에이전트의 신호로는 단계가 바뀌지 않음';
    is run_hook($h, 'PreToolUse', { %$write, prompt_id => 's1', agent_id => 'a1' })->{code}, 0, 'idle 단계: 하위 에이전트의 Write는 통과';
    run_hook($h, 'PreToolUse', { tool_name => 'Bash', tool_input => { command => ': dev-flow requirement 하위' }, prompt_id => 's2' });
    is phase($h), 'confirm', '메인 세션 신호로 confirm 단계';
    is run_hook($h, 'PreToolUse', { %$write, prompt_id => 's2', agent_id => 'a1' })->{code}, 0, 'confirm 단계: 하위 에이전트의 Write는 통과';
    is run_hook($h, 'PreToolUse', { %$write, prompt_id => 's2' })->{code}, 2, 'confirm 단계: 메인 세션의 Write는 여전히 막음';
    is run_hook($h, 'SubagentStart', { agent_id => 'a1', agent_type => 'general-purpose' })->{code}, 0, 'SubagentStart는 오류 없이 처리';
    is run_hook($h, 'SubagentStop', { agent_id => 'a1', agent_type => 'general-purpose' })->{code}, 0, 'SubagentStop은 오류 없이 처리';
    my $r = run_hook($h, 'PostToolUse', { tool_name => 'Bash', tool_input => { command => 'prove -l t' }, tool_response => { stdout => 'ok', stderr => '' } });
    is $r->{code}, 0, '신호가 아닌 Bash의 PostToolUse는 오류 없이 처리';
    ok !-e $errlog, '오류 기록이 없음' or diag do { open my $fh, '<', $errlog; local $/; <$fh> };

    # 등록: modules.conf와 events
    require Harness::Registry;
    for my $ev (qw(SubagentStart SubagentStop)) {
        my @mods = map { $_->name } Harness::Registry->new(root => $TestKit::ROOT)->modules_for($ev);
        ok((grep { $_ eq 'DevFlow' } @mods), "DevFlow가 $ev 이벤트를 받음");
    }

    # hooks.json: 올바른 JSON이고 두 이벤트가 있음
    my $hj = do { open my $fh, '<:raw', "$TestKit::ROOT/hooks/hooks.json" or die $!; local $/; <$fh> };
    my $hooks = eval { JSON::PP->new->utf8->decode($hj) };
    ok $hooks, 'hooks.json은 올바른 JSON';
    for my $ev (qw(SubagentStart SubagentStop)) {
        my $cmd = $hooks->{hooks}{$ev}[0]{hooks}[0];
        like $cmd->{command}, qr/bin\/harness" \Q$ev\E$/, "hooks.json에 $ev 명령";
        is $cmd->{timeout}, 5, "$ev timeout 5";
    }

    # 단계 객체로 넘기는지: 기록용 단계로 바꿔 끼워 확인
    require Harness::Module::DevFlow;
    require Harness::Context;
    {
        package RecPhase;
        our @ISA = ('Harness::DevFlow::Phase::Idle');
        our @calls;
        for my $m (qw(before_subagent_tool after_bash on_subagent_start on_subagent_stop)) {
            no strict 'refs';
            *{"RecPhase::$m"} = sub { push @calls, $m; Harness::Result->new->add_context("rec:$m") };
        }
    }
    my $flow = Harness::Module::DevFlow->new(root => $TestKit::ROOT);
    $flow->{phases}{idle} = bless { %{ $flow->{phases}{idle} } }, 'RecPhase';
    my %data;
    my $state = bless \%data, 'FakeState';
    { package FakeState; sub get { $_[0]{ $_[1] } } sub set { my ($s, %kv) = @_; @$s{ keys %kv } = values %kv; $s }
      sub del { my ($s, @k) = @_; delete @$s{@k}; $s } sub all { +{ %{ $_[0] } } } }
    my $ctx = sub { Harness::Context->new(event => $_[0], input => $_[1]) };
    my %cases = (
        before_subagent_tool => [ 'PreToolUse', { %$write, agent_id => 'a1' } ],
        after_bash           => [ 'PostToolUse', { tool_name => 'Bash', tool_input => { command => 'make test' } } ],
        on_subagent_start    => [ 'SubagentStart', { agent_id => 'a1' } ],
        on_subagent_stop     => [ 'SubagentStop', { agent_id => 'a1' } ],
    );
    for my $m (sort keys %cases) {
        @RecPhase::calls = ();
        my $res = $flow->handle($ctx->(@{ $cases{$m} }), $state);
        is_deeply \@RecPhase::calls, [$m], "$cases{$m}[0]은 단계의 $m 으로 넘김";
        is_deeply [ $res ? $res->contexts : () ], ["rec:$m"], "$m 결과를 그대로 돌려줌";
    }
    @RecPhase::calls = ();
    $flow->handle($ctx->('PostToolUse', { tool_name => 'Bash', tool_input => { command => ': dev-flow task' } }), $state);
    is_deeply \@RecPhase::calls, [], '신호 Bash는 after_bash로 넘기지 않음';

    # Phase 기본 메서드는 undef
    for my $m (qw(before_subagent_tool after_bash on_subagent_start on_subagent_stop)) {
        ok(Harness::DevFlow::Phase->can($m), "Phase 기본 메서드 $m 있음");
        is scalar(Harness::DevFlow::Phase::Idle->new->$m(undef, undef, undef)), undef, "Phase 기본 $m 은 undef" if Harness::DevFlow::Phase->can($m);
    }
}

done_testing;
