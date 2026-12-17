use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib";
use Test::More;
use Harness::DevFlow::PlanFile;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $pf = Harness::DevFlow::PlanFile->new;

sub plan_text {
    my ($rows, %o) = @_;
    my $head = $o{head} // '| 단위 | 종류 | 선행 | 파일 | 테스트 |';
    my $full = exists $o{full} ? $o{full} : "전체 테스트: `prove -l t/`\n";
    return "# 계획\n\n" . ($full // '') . "\n$head\n|---|---|---|---|---|\n" . join('', map { "$_\n" } @$rows) . "\n끝\n";
}

sub errors_of { my (undef, @e) = $pf->parse(@_); return "@e" }

# ---- 올바른 계획 ----
{
    my ($plan, @err) = $pf->parse(plan_text([
        '| U1 | 코드 | - | a.pm, t/a.t | prove -l t/a.t |',
        '| U2 | 코드 |  | `b.pm`, t/b.t | `prove -l t/b.t` |',
        '| U3 | 문서 | U1, U2 | README.md | 읽어서 확인 |',
    ]));
    ok !@err, '올바른 계획은 오류 없음' or diag "@err";
    is $plan->{full_test}, 'prove -l t/', '전체 테스트 명령 (백틱 벗김)';
    is scalar @{ $plan->{units} }, 3, '단위 3개';
    is_deeply $plan->{units}[0], { id => 'U1', kind => '코드', deps => [], files => ['a.pm', 't/a.t'], test => 'prove -l t/a.t' }, '단위 칸 읽기';
    is_deeply $plan->{units}[1]{deps}, [], '빈 선행은 빈 목록';
    is_deeply $plan->{units}[1]{files}, ['b.pm', 't/b.t'], '파일의 백틱과 공백을 벗김';
    is $plan->{units}[1]{test}, 'prove -l t/b.t', '테스트의 백틱을 벗김';
    is_deeply $plan->{units}[2]{deps}, ['U1', 'U2'], '선행은 쉼표로 나눔';
    is_deeply $pf->waves($plan), [['U1', 'U2'], ['U3']], '선행 깊이별 진행 순서';
}

# ---- 칸 순서는 자유, 백틱 없는 전체 테스트 줄 ----
{
    my ($plan, @err) = $pf->parse(plan_text(
        ['| prove t/x.t | x.pm, t/x.t | - | X | 코드 |', '| 확인 | y.md | X | Y-2 | 설정 |'],
        head => '| 테스트 | 파일 | 선행 | 단위 | 종류 |',
        full => "전체 테스트: make test\n",
    ));
    ok !@err, '칸 순서가 달라도 읽음' or diag "@err";
    is $plan->{full_test}, 'make test', '백틱 없는 전체 테스트 줄';
    is_deeply [map { $_->{id} } @{ $plan->{units} }], ['X', 'Y-2'], '단위 이름';
    is $plan->{units}[0]{test}, 'prove t/x.t', '칸 순서대로 값 배정';
    is_deeply $pf->waves($plan), [['X'], ['Y-2']], '직렬 진행 순서';
}

# ---- 머리 칸이 모자란 표는 건너뛰고 다음 표를 읽음 ----
{
    my $text = "| 이름 | 값 |\n|---|---|\n| a | b |\n\n" . plan_text(['| U1 | 문서 | - | a.md | 확인 |']);
    my ($plan, @err) = $pf->parse($text);
    ok !@err, '다른 표 뒤의 계획 표를 읽음' or diag "@err";
    is $plan->{units}[0]{id}, 'U1', '첫 계획 표의 단위';
}

# ---- 오류 ----
like errors_of("# 계획\n\n전체 테스트: `prove`\n"), qr/표/, '표 없음';
like errors_of(plan_text([])), qr/단위가 없/, '단위 없음';
like errors_of(plan_text(['| 1U | 문서 | - | a.md | 확인 |'])), qr/단위 이름.*1U/, '단위 이름 형식';
like errors_of(plan_text(['| U1 | 문서 | - | a.md | 확인 |', '| U1 | 문서 | - | b.md | 확인 |'])), qr/중복.*U1|U1.*중복/, '이름 중복';
like errors_of(plan_text(['| U1 | 그림 | - | a.md | 확인 |'])), qr/종류.*그림/, '종류 오류';
like errors_of(plan_text(['| U1 | 문서 | U9 | a.md | 확인 |'])), qr/없는 선행.*U9|U9.*없/, '없는 선행 단위';
like errors_of(plan_text([
    '| A | 문서 | C | a.md | 확인 |',
    '| B | 문서 | A | b.md | 확인 |',
    '| C | 문서 | B | c.md | 확인 |',
])), qr/순환/, '선행 순환';
like errors_of(plan_text(['| A | 문서 | A | a.md | 확인 |'])), qr/순환/, '자기 자신을 선행으로 두면 순환';
like errors_of(plan_text(['| U1 | 코드 | - | a.pm, t/a.t |  |'])), qr/U1.*테스트/, '코드 단위에 테스트 없음';
like errors_of(plan_text(['| U1 | 코드 | - | - | prove |'])), qr/U1.*파일/, '코드 단위에 파일 없음';
like errors_of(plan_text(['| U1 | 문서 | - | a.md | 확인 |'], full => undef)), qr/전체 테스트/, '전체 테스트 줄 없음';

# ---- 병렬 충돌 ----
{
    my $e = errors_of(plan_text([
        '| U1 | 코드 | - | a.pm, t/a.t | prove t/a.t |',
        '| U2 | 코드 | - | b.pm, a.pm | prove t/b.t |',
    ]));
    like $e, qr/U1/, '충돌 오류에 첫 단위';
    like $e, qr/U2/, '충돌 오류에 둘째 단위';
    like $e, qr/a\.pm/, '충돌 오류에 파일';
    like $e, qr/한쪽을 다른 쪽의 선행으로 두어 직렬로 바꿉니다/, '고치는 방법 안내';

    my ($plan, @err) = $pf->parse(plan_text([
        '| U1 | 코드 | - | a.pm, t/a.t | prove t/a.t |',
        '| U2 | 코드 | U1 | b.pm, t/b.t | prove t/b.t |',
        '| U3 | 코드 | U2 | a.pm, t/a.t | prove t/a.t |',
    ]));
    ok !@err, '선행을 따라 이어지면 같은 파일이어도 충돌 아님' or diag "@err";
    is_deeply $pf->waves($plan), [['U1'], ['U2'], ['U3']], '직렬 세 단계';

    like errors_of(plan_text([
        '| R | 문서 | - | r.md | 확인 |',
        '| A | 코드 | R | a.pm | prove |',
        '| B | 코드 | R | a.pm | prove |',
    ])), qr/A.*B.*a\.pm/, '같은 선행을 둔 형제 단위끼리도 충돌';
}

# ---- 코드 단위의 테스트 파일 ----
{
    my $e = errors_of(plan_text(['| U3 | 코드 | - | lib/A.pm, README.md | prove t/a.t |']));
    like $e, qr/U3은 코드 단위인데 파일 목록에 테스트 파일이 없습니다/, '코드 단위에 테스트 파일 없음';
    like $e, qr/테스트 파일\(예: t\/x\.t, tests\/test_x\.py\)을 함께 적습니다/, '테스트 파일 안내';

    for my $f ('t/a.t', 'tests/test_a.py', 'src/a.test.js', 'src/FooTest.java', 'spec/a_spec.rb', 'conftest.py') {
        my (undef, @err) = $pf->parse(plan_text(["| U1 | 코드 | - | a.pm, $f | prove |"]));
        ok !@err, "테스트 파일로 인정: $f" or diag "@err";
    }
    my (undef, @err) = $pf->parse(plan_text(['| D | 문서 | - | README.md | 확인 |', '| S | 설정 | - | etc/x.conf | 확인 |']));
    ok !@err, '문서, 설정 단위는 테스트 파일이 없어도 됨' or diag "@err";
    unlike errors_of(plan_text(['| U1 | 코드 | - | - | prove |'])), qr/테스트 파일이 없습니다/,
        '파일이 아예 없으면 파일 없음 오류만';
}

# ---- 기준 폴더 ----
{
    my $base = sub {
        my ($line) = @_;
        my $text = plan_text(['| U1 | 문서 | - | a.md | 확인 |']);
        $text =~ s/^(전체 테스트)/$line\n\n$1/m if defined $line;
        my ($plan, @err) = $pf->parse($text);
        return @err ? "오류: @err" : $plan->{base};
    };
    is $base->(undef), '', '기준 폴더 줄이 없으면 빈 문자열';
    is $base->('기준 폴더: `plugins/daedalus`'), 'plugins/daedalus', '백틱 있는 기준 폴더';
    is $base->('기준 폴더: plugins/daedalus'), 'plugins/daedalus', '백틱 없는 기준 폴더';
    is $base->('기준 폴더: `plugins/daedalus/`'), 'plugins/daedalus', '끝의 / 를 뗌';
    is $base->('기준 폴더: `./`'), '', './ 는 빈 문자열';
    is $base->('기준 폴더: `.`'), '', '. 는 빈 문자열';
    is $base->('기준 폴더: `./plugins/x`'), 'plugins/x', '앞의 ./ 를 뗌';
    like $base->('기준 폴더: `/abs/path`'), qr{오류: .*기준 폴더 '/abs/path'}, '절대 경로는 오류';
    like $base->('기준 폴더: `../other`'), qr{오류: .*기준 폴더 '\.\./other'}, '.. 은 오류';
    like $base->('기준 폴더: `a/../b`'), qr{오류: .*기준 폴더 'a/\.\./b'}, '가운데 .. 도 오류';
    is $base->('기준 폴더: `a..b`'), 'a..b', '이름 속 .. 은 경로 이동이 아님';
}

# ---- 실제 계획서 ----
sub read_plan {
    my ($name) = @_;
    my $path = "$FindBin::RealBin/../../../docs/plans/$name";
    open my $fh, '<:encoding(UTF-8)', $path or die "$path: $!";
    my $text = do { local $/; <$fh> };
    close $fh;
    return $pf->parse($text);
}
{
    my ($plan, @err) = read_plan('2026-12-16-orchestrator-tdd.md');
    ok !@err, '실제 계획서는 오류 없음' or diag join "\n", @err;
    is scalar @{ $plan->{units} }, 11, '실제 계획서 단위 11개';
    is $plan->{full_test}, 'prove -l t/', '실제 계획서 전체 테스트';
    is $plan->{base}, '', '실제 계획서 기준 폴더 없음';
    is_deeply $pf->waves($plan),
        [[qw(U1 U2 U3 U4 U5)], ['U6'], ['U7'], ['U8'], ['U9'], ['U10'], ['U11']],
        '실제 계획서 진행 순서';
}
{
    my ($plan, @err) = read_plan('2026-12-16-orchestrator-tdd-review-fixes.md');
    ok !@err, '수정 계획서는 오류 없음' or diag join "\n", @err;
    is $plan->{base}, 'plugins/daedalus', '수정 계획서 기준 폴더';
    is scalar @{ $plan->{units} }, 8, '수정 계획서 단위 8개';
    is $plan->{full_test}, 'prove -l t/', '수정 계획서 전체 테스트';
}

done_testing;
