use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib";
use Test::More;
use File::Temp qw(tempdir);
use Harness::Config;
use Harness::DevFlow::Clarity;
use Harness::DevFlow::Point;
use Harness::DevFlow::Protocol qw(parse_signal);
use Harness::AskDecision::SelfContained;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

# ---- Config ----
{
    my $dir = tempdir(CLEANUP => 1);
    open my $fh, '>:encoding(UTF-8)', "$dir/c.conf"; print $fh "# 주석\nambiguity_max = 0.3  # 끝 주석\nempty =\n"; close $fh;
    my $c = Harness::Config->new(file => "$dir/c.conf");
    is $c->get('ambiguity_max', 0.2), 0.3, '설정 파일 값';
    is $c->get('ask_min', 6), 6, '없는 값은 기본값';
    is $c->get('empty', 'd'), 'd', '빈 값은 기본값';
    is(Harness::Config->new(file => "$dir/none")->get('x', 1), 1, '파일이 없으면 기본값');
}

# ---- Clarity: 분류표와 모호도 ----
my $c = Harness::DevFlow::Clarity->new;
my ($t, @err) = $c->parse('목표=명확 범위=일부 동작=일부 예외=없음 제약=일부 완료기준=없음 기존코드=명확');
ok !@err, '올바른 표는 오류 없음';
is $c->mode($t), 'existing', '기존코드를 매기면 기존 코드 모드';
# 목표 0.75×0.35 + 제약 0.25×0.25 + 성공 0.25×0.25 + 맥락 1×0.15 = 0.5375 -> 모호도 0.46
is $c->ambiguity($t), 0.46, '기존 코드 가중치로 모호도 계산';
my ($t2) = $c->parse('기존코드=해당없음', $t);
is $c->mode($t2), 'new', '해당없음이면 새로 만들기 모드';
# 목표 0.75×0.4 + 제약 0.25×0.3 + 성공 0.25×0.3 = 0.45 -> 0.55
is $c->ambiguity($t2), 0.55, '새로 만들기 가중치로 모호도 계산';
my ($all) = $c->parse(join ' ', map { "$_=명확" } qw(목표 범위 동작 예외 제약 완료기준 기존코드));
is $c->ambiguity($all), 0, '모두 명확하면 모호도 0';
(undef, @err) = $c->parse('목표=명확');
like "@err", qr/빠진 분류: 범위/, '빠진 분류를 알려 줌';
(undef, @err) = $c->parse('목표=애매 범위=명확 동작=명확 예외=명확 제약=명확 완료기준=명확 기존코드=명확');
like "@err", qr/목표의 값은/, '잘못된 값을 알려 줌';
(undef, @err) = $c->parse('예외=해당없음 목표=명확 범위=명확 동작=명확 제약=명확 완료기준=명확 기존코드=명확');
ok scalar(@err), '해당없음은 기존코드에만 쓸 수 있음';
(undef, @err) = $c->parse('완료_기준=명확', $all);
ok !@err, '밑줄이 들어간 이름도 받음';
like $c->render($t), qr/^목표 명확 \| 범위 일부/, '표를 한 줄로 보여 줌';

# ---- Point: 모호 지점 ----
my $pt = Harness::DevFlow::Point->new(ask_min => 6);
my ($p) = $pt->parse('"알림 방식" 영향=3 불확실성=3');
is_deeply [@$p{qw(text score decision)}], ['알림 방식', 9, 'ask'], '6점 이상이면 질문';
($p) = $pt->parse('"끄기 설정" 영향=1 불확실성=2 가정="설정에 끄기 스위치를 둔다"');
is_deeply [@$p{qw(score decision assumption)}], [2, 'assume', '설정에 끄기 스위치를 둔다'], '6점 미만이면 가정';
($p) = $pt->parse('시간 영향=2 불확실성=3');
is $p->{text}, '시간', '따옴표 없는 한 단어 지점';
my @e;
(undef, @e) = $pt->parse('"끄기" 영향=1 불확실성=1');
like "@e", qr/가정=/, '가정 내용이 없으면 오류';
(undef, @e) = $pt->parse('"x" 영향=4 불확실성=1 가정="a"');
like "@e", qr/영향은 1, 2, 3/, '범위를 벗어난 값은 오류';

# ---- 신호 읽기: 따옴표 처리 ----
my ($act, $arg) = parse_signal(': dev-flow point "알림 방식" 영향=3 불확실성=3');
is $arg, '"알림 방식" 영향=3 불확실성=3', '여러 따옴표가 있는 인자는 그대로 둠';
($act, $arg) = parse_signal(': dev-flow requirement "결제 기능"');
is $arg, '결제 기능', '인자 전체를 감싼 따옴표만 벗김';

# ---- SelfContained: 본문을 가리키는 말 ----
my $sc = Harness::AskDecision::SelfContained->new;
my @bad = ('위 가정 8가지를 반영할까요?', '앞에서 말한 내용대로 할까요?', '위에 정리한 내용이 맞나요?', '앞서 설명드린 방식으로 갈까요?', '위 3가지 중 무엇을 할까요?', '방금 제안한 안으로 할까요?');
my @good = ('알림을 푸시로 보낼지 이메일로 보낼지 정해야 합니다.', '위험한 작업이라 확인이 필요합니다.', '앞으로 추가할 기능을 고를까요?', '아래 선택지 중 하나를 골라 주세요.', '이전 버전과 호환해야 하나요?');
ok scalar($sc->problems({ question => $_ })), "가리키는 말 찾음: $_" for @bad;
ok !scalar($sc->problems({ question => $_ })), "통과: $_" for @good;
ok scalar($sc->problems({ question => '정상 질문입니다', options => [{ label => 'a', description => '위 내용대로 합니다' }] })), '선택지 설명도 검사';

done_testing;
