use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/lib";
use Test::More;
use JSON::PP;
use TestKit;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
local $ENV{CLAUDE_HARNESS_DISABLE} = 'AskDecision';

my $home = new_home();
sub bash { my ($cmd, $pid) = @_; { tool_name => 'Bash', tool_input => { command => $cmd }, prompt_id => $pid // 'p1' } }
sub post { my $r = run_hook($home, 'PostToolUse', bash(@_)); ($r->{json} // {})->{hookSpecificOutput}{additionalContext} // '' }
sub state { my $f = "$home/.claude/harness/state/test-session.json"; open my $fh, '<:raw', $f; local $/; JSON::PP->new->utf8->decode(<$fh>)->{DevFlow} }

# 인터뷰 단계로 들어가기
my @confirm = ['이해 확인', '정리: 알림 기능을 만듭니다. 이해한 내용이 맞나요?', [['맞아요', '인터뷰로 넘어갑니다.'], ['고칠 부분 있어요', '다시 정리합니다.']]];
run_hook($home, 'PreToolUse', bash(': dev-flow requirement 알림'));
run_hook($home, 'PostToolUse', answered_input({ $confirm[0][1] => '맞아요' }, @confirm));
is state()->{phase}, 'interview', '인터뷰 단계';

# ---- 신호는 단계에 따라 허용 ----
is run_hook($home, 'PreToolUse', bash(': dev-flow point "x" 영향=1 불확실성=1 가정="a"'))->{code}, 0, '인터뷰 단계에서 point 신호 통과';

# ---- table ----
like post(': dev-flow table 목표=명확'), qr/기록하지 못했습니다.*빠진 분류/s, '빠진 분류가 있으면 기록하지 않음';
my $ctx = post(': dev-flow table 목표=명확 범위=일부 하지않을것=일부 동작=일부 예외=없음 제약=일부 완료기준=없음 기존코드=명확');
like $ctx, qr/모호도 0\.49 \(기준 0\.2, 기존 코드 가중치\)/, '모호도와 가중치 종류를 알려 줌';
unlike $ctx, qr/해석을 쓰게/, '첫 모호도가 0.5 이하이면 해석 비교 안내 없음';
like post(': dev-flow table 범위=명확 동작=명확 완료기준=명확 제약=없음'), qr/모호도 0\.31/, '일부만 다시 기록해도 기존 표에 합침';

# ---- point ----
like post(': dev-flow point "알림 방식" 영향=3 불확실성=3'), qr/9점.*질문합니다/, '9점은 질문';
like post(': dev-flow point "끄기 설정" 영향=1 불확실성=2 가정="설정에 끄기 스위치를 둔다"'), qr/가정으로 기록했습니다: 설정에 끄기 스위치를 둔다/, '2점은 가정';
like post(': dev-flow point "x" 영향=1 불확실성=1'), qr/가정=/, '가정 없는 저점 지점은 기록하지 않음';
my $guide = run_hook($home, 'UserPromptSubmit', { prompt_id => 'p2' })->{out};
like $guide, qr/모호도 0\.31 \(기준 0\.2\), 질문할 지점 1개, 가정 1개 중 확인 안 된 것 1개/, '상태 줄 안내';
unlike $guide, qr/지점 이름만/, '가정 확인 안내에 지점 이름만 적으라는 문구가 없음';
like $guide, qr/번호\. 지점: 가정/, '가정 확인 안내는 질문 문장에 `번호. 지점: 가정` 꼴로 적게 함';
like $guide, qr/질문 창이 열리면 본문이 보이지 않/, '결정 질문 안내는 질문 창이 본문을 가린다고 알림';
like $guide, qr/선택지별 결과를 한 줄씩/, '결정 질문 안내는 질문 문장에 선택지별 결과를 한 줄씩 넣게 함';
unlike $guide, qr/AskUserQuestion은 짧게 묻습니다/, '결정 질문을 짧게만 물으라는 문구가 없음';

# ---- 종료 관문 ----
my @end = ['인터뷰 종료', '인터뷰를 마칠까요?', [['마치기 (추천)', '끝냅니다.'], ['더 물어보기', '더 묻습니다.']]];
my $r = run_hook($home, 'PreToolUse', ask_input(@end));
like $r->{err}, qr/확인받지 않은 가정이 1개/, '가정을 확인받기 전에는 종료 질문을 막음';
like $r->{err}, qr/모호도가 0\.31로 기준 0\.2를 넘습니다/, '모호도가 기준을 넘으면 종료 질문을 막음';

# 가정 확인: 가정 내용이 질문에 없으면 막음
my @assume_bad = ['가정 확인', '가정을 이대로 반영해도 될까요? 모두 확인해 주세요.', [['모두 맞아요 (추천)', '가정을 그대로 반영합니다.'], ['고칠 가정 있어요', '고칠 가정을 알려 주시면 질문으로 바꿉니다.']]];
like run_hook($home, 'PreToolUse', ask_input(@assume_bad))->{err}, qr/"끄기 설정"/, '가정 확인 질문에 가정 내용이 없으면 막음';
my @assume_name = ['가정 확인', '끄기 설정 가정이 맞나요?', $assume_bad[0][2]];
like run_hook($home, 'PreToolUse', ask_input(@assume_name))->{err}, qr/`지점: 가정` 꼴로 적어 주세요.*"끄기 설정"/, '지점 이름만 있고 내용이 없으면 막음';
my @assume_desc = ['가정 확인', '끄기 설정 가정이 맞나요?', [['모두 맞아요 (추천)', '끄기 설정: 설정에 끄기 스위치를 둔다.'], ['고칠 가정 있어요', '질문으로 바꿉니다.']]];
is run_hook($home, 'PreToolUse', ask_input(@assume_desc))->{code}, 2, '선택지 설명에만 가정 내용이 있으면 막음';
my @assume_quote = ['가정 확인', "다음 가정이 맞나요?\n1. \"끄기 설정\"： 설정에 끄기 스위치를 둔다.", $assume_bad[0][2]];
is run_hook($home, 'PreToolUse', ask_input(@assume_quote))->{code}, 0, '따옴표로 감싼 이름과 전각 콜론도 통과';
my @assume = ['가정 확인', "다음 가정을 반영해도 될까요?\n1. 끄기 설정: 설정에 끄기 스위치를 둔다.", $assume_bad[0][2]];
is run_hook($home, 'PreToolUse', ask_input(@assume))->{code}, 0, '`번호. 지점: 가정` 꼴로 적은 확인 질문은 통과 (이름에 공백이 있어도 됨)';
like run_hook($home, 'PostToolUse', answered_input({ $assume[0][1] => '고칠 가정 있어요' }, @assume))->{json}{hookSpecificOutput}{additionalContext}, qr/고칠 가정이 있다고/, '고칠 가정이 있으면 다시 확인받으라고 안내';
like run_hook($home, 'PostToolUse', answered_input({ $assume[0][1] => '모두 맞아요 (추천)' }, @assume))->{json}{hookSpecificOutput}{additionalContext}, qr/가정을 모두 확인/, '가정 확인을 기록';

# 모호도가 기준을 넘은 채 "마치기"를 고르면 끝나지 않음
$r = run_hook($home, 'PreToolUse', ask_input(@end));
unlike $r->{err}, qr/확인받지 않은 가정/, '가정 확인 뒤에는 가정 관문 통과';
like $r->{err}, qr/모호한 채로 마치기/, '기준을 넘으면 강제 종료 선택지를 주라고 안내';
like run_hook($home, 'PostToolUse', answered_input({ $end[0][1] => '마치기 (추천)' }, @end))->{json}{hookSpecificOutput}{additionalContext}, qr/아직 인터뷰를 마칠 수 없습니다/, '기준을 넘으면 마치기를 골라도 끝나지 않음';
is state()->{phase}, 'interview', '여전히 인터뷰 단계';

# 새 가정이 생기면 다시 확인 필요
post(': dev-flow point "알림 시간" 영향=2 불확실성=2 가정="마감 1시간 전"');
like run_hook($home, 'PreToolUse', ask_input(@end))->{err}, qr/확인받지 않은 가정이 1개/, '새 가정이 생기면 다시 확인받아야 함';
my @two_names = ['가정 확인', '끄기 설정, 알림 시간 가정이 맞나요?', $assume_bad[0][2]];
$r = run_hook($home, 'PreToolUse', ask_input(@two_names));
like $r->{err}, qr/"끄기 설정", "알림 시간"/, '이름만 나열한 가정 확인 질문은 두 지점 모두 막음';
my @one_empty = ['가정 확인', "다음 가정이 맞나요?\n1. 끄기 설정: 설정에 끄기 스위치를 둔다.\n2. 알림 시간:", $assume_bad[0][2]];
$r = run_hook($home, 'PreToolUse', ask_input(@one_empty));
like $r->{err}, qr/"알림 시간"/, '내용이 빈 지점을 알려 주며 막음';
unlike $r->{err}, qr/"끄기 설정"/, '내용을 적은 지점은 알리지 않음';
# 지점 이름과 콜론 사이에 꾸밈이 있어도 같은 줄에서 20자 안에 콜론이 오면 인정
for my $ok (
    [ "다음 가정이 맞나요?\n1. **끄기 설정**: 설정에 끄기 스위치를 둔다.\n2. **알림 시간**: 마감 1시간 전", '굵게 표시한 이름' ],
    [ "다음 가정이 맞나요?\n1. 끄기 설정(범위): 설정에 끄기 스위치를 둔다.\n2. 알림 시간(발송): 마감 1시간 전", '이름 뒤 괄호 설명' ],
    [ "다음 가정이 맞나요?\n끄기 설정은: 설정에 끄기 스위치를 둔다.\n알림 시간은: 마감 1시간 전", '이름 뒤 조사' ],
    [ "다음 가정이 맞나요?\n《끄기 설정》: 설정에 끄기 스위치를 둔다.\n`알림 시간`： 마감 1시간 전", '겹낫표와 백틱, 전각 콜론' ],
) {
    is run_hook($home, 'PreToolUse', ask_input(['가정 확인', $ok->[0], $assume_bad[0][2]]))->{code}, 0, "가정 확인 통과: $ok->[1]";
}
$r = run_hook($home, 'PreToolUse', ask_input(['가정 확인', "다음 가정이 맞나요?\n1. 끄기 설정: 설정에 끄기 스위치를 둔다.\n2. 알림 시간 → 마감 1시간 전", $assume_bad[0][2]]));
like $r->{err}, qr/"알림 시간"/, '콜론 없이 화살표로 적은 지점은 막음';
like $r->{err}, qr/콜론/, '막을 때 콜론을 쓰라고 알림';
like run_hook($home, 'UserPromptSubmit', { prompt_id => 'p2' })->{out}, qr/지점 이름 뒤에는 콜론/, '가정 확인 안내도 콜론을 쓰라고 함';
$r = run_hook($home, 'PreToolUse', ask_input(['가정 확인', "다음 가정이 맞나요?\n1. 자동끄기 설정: 설정에 끄기 스위치를 둔다.\n2. 알림 시간: 마감 1시간 전", $assume_bad[0][2]]));
is $r->{code}, 2, '다른 낱말 끝에 붙은 지점 이름(자동끄기 설정)은 인정하지 않음';
like $r->{err}, qr/"끄기 설정"/, '낱말 안에서만 맞은 지점을 빠졌다고 알림';

# 같은 header의 질문이 여럿이면 질문 문장을 합쳐 한 번에 검사
$r = run_hook($home, 'PreToolUse', ask_input(
    ['가정 확인', "첫째 가정이 맞나요?\n1. 끄기 설정: 설정에 끄기 스위치를 둔다.", $assume_bad[0][2]],
    ['가정 확인', "둘째 가정이 맞나요?\n2. 알림 시간: 마감 1시간 전", $assume_bad[0][2]]));
is $r->{code}, 0, '가정을 여러 가정 확인 질문에 나눠 적어도 합쳐서 모두 있으면 통과';
$r = run_hook($home, 'PreToolUse', ask_input(
    ['가정 확인', "첫째 가정이 맞나요?\n1. 끄기 설정: 설정에 끄기 스위치를 둔다.", $assume_bad[0][2]],
    ['가정 확인', "둘째 가정이 맞나요? 알림 시간도 확인해 주세요.", $assume_bad[0][2]]));
like $r->{err}, qr/"알림 시간"/, '합쳐도 빠진 가정은 막음';
unlike $r->{err}, qr/"끄기 설정"/, '다른 질문에 적은 가정은 빠졌다고 하지 않음';

# 질문 목록에 해시가 아닌 항목이 섞여도 죽지 않고 나머지를 검사
{
    my $in = ask_input(@two_names);
    unshift @{ $in->{tool_input}{questions} }, '문자열 항목';
    $r = run_hook($home, 'PreToolUse', $in);
    is $r->{code}, 2, '해시가 아닌 질문 항목이 있어도 나머지 가정 확인 질문을 검사해 막음';
    ok !-e "$home/.claude/harness/logs/errors.log", '해시가 아닌 질문 항목으로 오류가 나지 않음';
}

my @assume2 = ['가정 확인', "다음 가정을 반영해도 될까요?\n1. 끄기 설정: 설정에 끄기 스위치를 둔다.\n2. 알림 시간: 마감 1시간 전", $assume_bad[0][2]];
is run_hook($home, 'PreToolUse', ask_input(@assume2))->{code}, 0, '모든 가정을 `번호. 지점: 가정` 줄로 적으면 통과';
run_hook($home, 'PostToolUse', answered_input({ $assume2[0][1] => '모두 맞아요 (추천)' }, @assume2));

# 강제 종료: 선택지가 있으면 종료 질문 통과, 사용자가 고르면 끝남
my @force = ['인터뷰 종료', '모호도가 0.31로 기준 0.2를 넘습니다. 그래도 마칠까요?', [['더 물어보기 (추천)', '모호한 부분을 더 묻습니다.'], ['모호한 채로 마치기', '남은 모호함을 안고 진행합니다.']]];
is run_hook($home, 'PreToolUse', ask_input(@force))->{code}, 0, '강제 종료 선택지가 있으면 종료 질문 통과';
$r = run_hook($home, 'PostToolUse', { %{ answered_input({ $force[0][1] => '모호한 채로 마치기' }, @force) }, prompt_id => 'p3' });
my $done = $r->{json}{hookSpecificOutput}{additionalContext};
like $done, qr/모호도가 기준을 넘은 채로 마치기로/, '강제 종료를 알림';
like $done, qr/끄기 설정: 설정에 끄기 스위치를 둔다/, '가정 목록을 정리';
like $done, qr/분류표: 목표 명확/, '분류표를 정리';
like $done, qr/다음은 구현 계획 단계입니다/, '다음은 구현 계획 단계라고 알림';
is state()->{phase}, 'plan', '강제 종료 뒤 계획 단계';
is state()->{interview}{forced}, 1, '강제 종료 여부를 기록';
is state()->{title}, '알림', '계획 단계로 가도 제목은 남김';
is run_hook($home, 'PreToolUse', { tool_name => 'Write', tool_input => { file_path => 'docs/plans/x.md' }, prompt_id => 'p3' })->{code}, 0, '계획 단계에서 계획서 쓰기는 가능';
is run_hook($home, 'PreToolUse', { tool_name => 'Write', tool_input => { file_path => 'lib/x.pm' }, prompt_id => 'p3' })->{code}, 2, '계획 단계에서 코드 쓰기는 막음';
like run_hook($home, 'PreToolUse', bash(': dev-flow table 목표=명확', 'p3'))->{err}, qr/지금 단계\(plan\)에서 쓸 수 없습니다/, '계획 단계에서 table 신호는 막음';

# ---- 대기 단계에서 인터뷰 신호는 막음 ----
is run_hook($home, 'PreToolUse', bash(': dev-flow cancel', 'p3'))->{code}, 2, '계획 단계의 cancel은 승인을 받으라고 막음';
my @cancel = ['흐름 취소', '계획을 그만둘까요?', [['계속하기 (추천)', '이어 갑니다.'], ['그만두기', '흐름을 끝냅니다.']]];
run_hook($home, 'PostToolUse', { %{ answered_input({ $cancel[0][1] => '그만두기' }, @cancel) }, prompt_id => 'p3' });
is state()->{phase}, 'idle', 'cancel 뒤 대기 단계';
like run_hook($home, 'PreToolUse', bash(': dev-flow table 목표=명확', 'p4'))->{err}, qr/지금 단계\(idle\)에서 쓸 수 없습니다/, '대기 단계에서 table 신호는 막음';
is post(': dev-flow point "x" 영향=3 불확실성=3'), '', '대기 단계의 PostToolUse에서는 아무 일도 하지 않음';
is run_hook($home, 'PostToolUse', bash('ls'))->{out}, '', '일반 Bash의 PostToolUse는 조용히 통과';

# ---- 한 지점 이름이 다른 지점 이름 안에 들어 있을 때(방식, 로그인 방식) ----
subtest '다른 지점 이름 안의 지점 이름은 인정하지 않음' => sub {
    my $saved = $home;
    $home = new_home();
    run_hook($home, 'PreToolUse', bash(': dev-flow requirement 로그인'));
    run_hook($home, 'PostToolUse', answered_input({ $confirm[0][1] => '맞아요' }, @confirm));
    is state()->{phase}, 'interview', '인터뷰 단계';
    post(': dev-flow point "방식" 영향=1 불확실성=2 가정="세션"');
    post(': dev-flow point "로그인 방식" 영향=1 불확실성=2 가정="이메일"');
    my $opts = [['모두 맞아요 (추천)', '가정을 그대로 반영합니다.'], ['고칠 가정 있어요', '고칠 가정을 알려 주시면 질문으로 바꿉니다.']];
    my $r = run_hook($home, 'PreToolUse', ask_input(['가정 확인', "다음 가정이 맞나요?\n2. 로그인 방식: 이메일", $opts]));
    is $r->{code}, 2, '로그인 방식 줄만 있으면 막음';
    like $r->{err}, qr/"방식"/, '빠진 지점 "방식"을 알림';
    unlike $r->{err}, qr/"로그인 방식"/, '적은 지점 "로그인 방식"은 빠졌다고 하지 않음';
    is run_hook($home, 'PreToolUse', ask_input(['가정 확인', "다음 가정이 맞나요?\n1. 방식: 세션\n2. 로그인 방식: 이메일", $opts]))->{code}, 0,
        '두 지점을 각각 한 줄씩 적으면 통과';
    is run_hook($home, 'PreToolUse', ask_input(['가정 확인', "다음 가정이 맞나요?\n1. **로그인 방식**: 이메일\n2. `방식`： 세션", $opts]))->{code}, 0,
        '꾸밈과 전각 콜론을 써도 두 지점을 각각 인정';
    ok !-e "$home/.claude/harness/logs/errors.log", '오류 기록이 없음';
    $home = $saved;
};

done_testing;
