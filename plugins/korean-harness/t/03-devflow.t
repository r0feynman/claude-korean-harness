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
sub phase { my $f = "$home/.claude/harness/state/test-session.json"; return 'idle' unless -e $f;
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
is phase(), 'idle', '마치면 대기 단계로';
is run_hook($home, 'PreToolUse', { %$write, prompt_id => 'p4' })->{code}, 0, '인터뷰를 마친 요청에서는 바로 수정 가능';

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

done_testing;
