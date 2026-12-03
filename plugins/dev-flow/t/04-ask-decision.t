use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/lib";
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP;
use Encode ();
use Harness::AskDecision::Detector;
use Harness::Transcript;
use TestKit;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
local $ENV{CLAUDE_HARNESS_DISABLE} = 'DevFlow';    # 이 파일은 AskDecision만 검사합니다.
my $d = Harness::AskDecision::Detector->new;

# ---- 결정 문장 찾기 ----
my @hit = (
    '흐름을 어떻게 시작할지 골라 주세요.',
    '적용 범위를 정해 주세요.',
    '이 방식으로 진행할까요?',
    '커밋까지 해 드릴까요?',
    '둘 중 어느 쪽을 원하는지 알려 주세요.',
    '- 전역 설정과 플러그인 중 무엇을 원하시나요?',
);
my @miss = (
    '설정을 바꿨습니다.',
    '문제가 생기면 알려 주세요.',
    '앱에서 결과를 확인해 주세요.',
    "```\n어느 쪽을 골라 주세요.\n```",
    '`골라 주세요` 같은 문장을 찾습니다.',
    '> 이 방식으로 진행할까요?',
);
ok scalar($d->find($_)), "찾음: $_" for @hit;
ok !scalar($d->find($_)), "무시: $_" for @miss;
my $long = join ' ', ('이 방식으로 진행할까요?', map { "설명 문장 ${_}입니다." } 1 .. 6);
ok !scalar($d->find($long, tail => 5)), 'tail을 주면 답변 끝부분만 검사';

# ---- Stop 훅 ----
my $home = new_home();
my $r = run_hook($home, 'Stop', { last_assistant_message => "작업을 마쳤습니다.\n\n적용 범위를 정해 주세요." });
is $r->{json}{decision}, 'block', '결정 문장이 있으면 다시 묻게 함';
like $r->{json}{reason}, qr/AskUserQuestion/, '이유에 AskUserQuestion 안내';
is run_hook($home, 'Stop', { last_assistant_message => '정해 주세요.', stop_hook_active => JSON::PP::true })->{out}, '', '두 번째 정지에서는 막지 않음';
is run_hook($home, 'Stop', { last_assistant_message => '설정을 바꿨습니다.' })->{out}, '', '결정 문장이 없으면 통과';
like run_hook($home, 'UserPromptSubmit', {})->{out}, qr/\[결정 질문\]/, '요청마다 한 줄 지침';

# ---- 자기완결 질문 검사 (PreToolUse) ----
my @ref = ['범위', '위 가정 8가지를 이대로 반영해도 될까요?', [['네 (추천)', '그대로 반영합니다.'], ['아니요', '다시 정합니다.']]];
$r = run_hook($home, 'PreToolUse', ask_input(@ref));
is $r->{code}, 2, '본문을 가리키는 질문은 막음';
like Encode::decode_utf8(Encode::encode_utf8($r->{err})), qr/"위 가정"/, '문제 표현을 알려 줌';
my @ok = ['범위', '알림을 푸시로 보낼지 이메일로 보낼지 정해야 합니다.', [['푸시 (추천)', '앱 알림으로 보냅니다.'], ['이메일', '메일로 보냅니다.']]];
is run_hook($home, 'PreToolUse', ask_input(@ok))->{code}, 0, '내용을 직접 적은 질문은 통과';
is run_hook($home, 'PreToolUse', { tool_name => 'Write', tool_input => {} })->{code}, 0, 'AskUserQuestion이 아니면 검사하지 않음';

# ---- last_assistant_message가 없을 때는 트랜스크립트에서 읽음 ----
my $dir = tempdir(CLEANUP => 1);
my $tp = "$dir/t.jsonl";
my $j = JSON::PP->new->utf8;
open my $fh, '>:raw', $tp;
print $fh $j->encode($_), "\n" for (
    { type => 'user', message => { content => '이전 요청' } },
    { type => 'assistant', message => { content => [ { type => 'text', text => '이전 답: 골라 주세요.' } ] } },
    { type => 'user', message => { content => '새 요청' } },
    { type => 'assistant', message => { content => [ { type => 'text', text => '확인해 보겠습니다.' }, { type => 'tool_use', name => 'Bash' } ] } },
    { type => 'user', message => { content => [ { type => 'tool_result', content => 'ok' } ] } },
    { type => 'assistant', isSidechain => JSON::PP::true, message => { content => [ { type => 'text', text => '하위 에이전트 글' } ] } },
    { type => 'assistant', message => { content => [ { type => 'text', text => '끝났습니다. 이대로 커밋할까요?' } ] } },
);
close $fh;
my $turn = Harness::Transcript->new(path => $tp)->current_turn;
is_deeply $turn->{tools}, ['Bash'], '이번 차례의 도구만 읽음';
is $turn->{final_text}, '끝났습니다. 이대로 커밋할까요?', '마지막 도구 호출 뒤의 글만 최종 글로 봄';
ok !grep({ /하위 에이전트/ } @{ $turn->{texts} }), '하위 에이전트 글은 제외';
is run_hook($home, 'Stop', { transcript_path => $tp })->{json}{decision}, 'block', '트랜스크립트로도 검사';

done_testing;
