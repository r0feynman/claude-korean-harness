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
    is_deeply $plan->{units}[0], { id => 'U1', kind => '코드', deps => [], files => ['a.pm', 't/a.t'], paths => ['a.pm', 't/a.t'], test => 'prove -l t/a.t' }, '단위 칸 읽기';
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

# ---- 루트 기준 경로(paths) ----
{
    my $parse_in = sub {
        my ($base, @rows) = @_;
        my $text = plan_text(\@rows);
        $text =~ s/^(전체 테스트)/기준 폴더: `$base`\n\n$1/m if defined $base;
        return $pf->parse($text);
    };

    my ($plan, @err) = $parse_in->('plugins/daedalus',
        '| U1 | 코드 | - | lib/A.pm, ./t/a.t | prove -l t/a.t |',
        '| D | 문서 | U1 | ../../README.md, ../x/./y.md, lib/ | 확인 |',
    );
    ok !@err, '기준 폴더 안팎의 루트 안 파일은 오류 없음' or diag "@err";
    is_deeply $plan->{units}[0]{files}, ['lib/A.pm', './t/a.t'], 'files는 적은 그대로';
    is_deeply $plan->{units}[0]{paths}, ['plugins/daedalus/lib/A.pm', 'plugins/daedalus/t/a.t'],
        'paths는 기준 폴더와 합친 루트 기준 경로';
    is_deeply $plan->{units}[1]{files}, ['../../README.md', '../x/./y.md', 'lib/'], '바깥 파일도 files는 그대로';
    is_deeply $plan->{units}[1]{paths}, ['README.md', 'plugins/x/y.md', 'plugins/daedalus/lib'],
        '.. 과 . 을 정규화한 paths';

    ($plan, @err) = $parse_in->(undef, '| D | 문서 | - | ./a.md, b//c.md, d/../e.md | 확인 |');
    ok !@err, '기준 폴더 없이 루트 안 파일은 오류 없음' or diag "@err";
    is_deeply $plan->{units}[0]{paths}, ['a.md', 'b/c.md', 'e.md'], '기준 폴더가 없으면 정규화한 files';

    my $e = errors_of(plan_text(['| D | 문서 | - | ../../../x | 확인 |']) =~ s/^(전체 테스트)/기준 폴더: `plugins\/daedalus`\n\n$1/mr);
    like $e, qr{D.*'\.\./\.\./\.\./x'.*저장소 루트}, '기준 폴더 위로 루트를 벗어나면 오류(단위와 파일)';
    like errors_of(plan_text(['| D | 문서 | - | ../x | 확인 |'])), qr{D.*'\.\./x'.*저장소 루트},
        '기준 폴더가 없을 때 .. 은 루트를 벗어나 오류';
    like errors_of(plan_text(['| D | 문서 | - | a/../../x | 확인 |'])), qr{D.*'a/\.\./\.\./x'},
        '가운데 .. 으로 벗어나도 오류';
    like errors_of(plan_text(['| D | 문서 | - | /etc/passwd | 확인 |'])), qr{D.*'/etc/passwd'.*절대 경로},
        '/ 로 시작하는 파일은 오류(단위와 파일)';
    like errors_of(plan_text(['| D | 문서 | - | a/.. | 확인 |'])), qr{D.*'a/\.\.'.*루트 자체},
        '루트 자체를 가리키면 오류';

    like errors_of(plan_text([
        '| U1 | 문서 | - | lib/A.pm | 확인 |',
        '| U2 | 문서 | - | ./lib/A.pm | 확인 |',
    ])), qr/병렬 충돌: U1와 U2.*lib\/A\.pm/, '같은 파일을 다르게 적어도 병렬 충돌';
    like errors_of(plan_text([
        '| U1 | 문서 | - | x/../a.md | 확인 |',
        '| U2 | 문서 | - | a.md | 확인 |',
    ])), qr/병렬 충돌: U1와 U2/, '.. 을 거쳐 같은 파일이 되어도 병렬 충돌';
    ($plan, @err) = $parse_in->(undef,
        '| U1 | 문서 | - | a/b.md | 확인 |',
        '| U2 | 문서 | - | b.md | 확인 |',
    );
    ok !@err, '다른 파일이면 충돌 아님' or diag "@err";

    # 테스트 파일 판정은 적은 경로든 paths든 같음
    for my $f ('./t/a.t', 'lib/../t/a.t', 't/./a.t') {
        my (undef, @e) = $parse_in->('plugins/daedalus', "| U1 | 코드 | - | lib/A.pm, $f | prove |");
        ok !@e, "기준 폴더에서 테스트 파일로 인정: $f" or diag "@e";
    }
    like scalar errors_of(plan_text(['| U1 | 코드 | - | lib/A.pm, ../README.md | prove |'])
        =~ s/^(전체 테스트)/기준 폴더: `t`\n\n$1/mr), qr/U1은 코드 단위인데 파일 목록에 테스트 파일이 없습니다/,
        '기준 폴더 이름이 t 여도 테스트 파일 판정은 적은 경로 기준';
}

# ---- 프로젝트 명령 ----
{
    # 단위 U1, U18, U9가 있는 계획 뒤에 "## 프로젝트 명령" 절과 그 뒤의 다른 절을 붙입니다.
    my $with_cmds = sub {
        my (@items) = @_;
        return plan_text([
            '| U1 | 문서 | - | a.md | 확인 |',
            '| U18 | 문서 | U1 | b.md | 확인 |',
            '| U9 | 문서 | U18 | c.md | 확인 |',
        ]) . "\n## 프로젝트 명령\n\n" . join('', map { "$_\n" } @items) . "\n## 다음 절\n\n- `make other` (U1) 읽지 않음\n";
    };
    my $cmd_err = sub { errors_of($with_cmds->(@_)) };

    my ($plan, @err) = $pf->parse(plan_text(['| U1 | 문서 | - | a.md | 확인 |']));
    ok !@err, '명령 절이 없는 계획' or diag "@err";
    is_deeply $plan->{commands}, [], '명령 절이 없으면 빈 명령 목록';

    ($plan, @err) = $pf->parse($with_cmds->(
        '- `adb shell input tap` (U18, U9) 화면 탭',
        '설명 문단은 읽지 않습니다.',
        '- `adb   shell  uiautomator dump` (U18)',
        '* `make lint` ( U1 ,U9 ) 별표 목록',
    ));
    ok !@err, '올바른 명령 절은 오류 없음' or diag "@err";
    is_deeply $plan->{commands}, [
        { cmd => 'adb shell input tap',    units => ['U18', 'U9'] },
        { cmd => 'adb shell uiautomator dump', units => ['U18'] },
        { cmd => 'make lint',              units => ['U1', 'U9'] },
    ], '명령과 단위를 계획서 순서로 읽고, 연속 공백을 줄이고, 다음 머리말에서 멈춤';

    my $fenced = plan_text(['| U1 | 문서 | - | a.md | 확인 |'])
        . "\n```markdown\n## 프로젝트 명령\n\n- `adb shell input tap` (U18)\n```\n";
    ($plan, @err) = $pf->parse($fenced);
    ok !@err, '코드 블록 안의 예시는 명령 절이 아님' or diag "@err";
    is_deeply $plan->{commands}, [], '코드 블록 안의 예시는 읽지 않음';

    # 꼴이 틀린 항목
    like $cmd_err->('- adb devices (U1)'), qr/adb devices.*꼴/, '백틱 없음';
    like $cmd_err->('- `adb devices`'), qr/adb devices.*꼴/, '단위 괄호 없음';
    like $cmd_err->('- `adb devices` 설명 (U1)'), qr/adb devices.*꼴/, '괄호가 백틱 바로 뒤에 없음';
    like $cmd_err->('- `adb devices` ()'), qr/adb devices.*단위/, '단위가 비어 있음';
    like $cmd_err->('- `adb devices` ( , )'), qr/adb devices.*단위/, '쉼표만 있어도 단위가 비어 있음';

    # 없는 단위
    my $e = $cmd_err->('- `adb devices -l` (U1, U7)');
    like $e, qr/adb devices -l/, '없는 단위 오류에 명령';
    like $e, qr/U7/, '없는 단위 오류에 단위 이름';
    unlike $e, qr/\bU1\b/, '있는 단위는 오류에 넣지 않음';

    # 낱말 하나, shell로 끝남
    like $cmd_err->('- `adb` (U1)'), qr/'adb'.*낱말/, '낱말 하나뿐인 명령';
    like $cmd_err->('- `adb shell` (U1)'), qr/'adb shell'.*shell/, '마지막 낱말이 shell';
    like $cmd_err->('- `adb -s emu shell` (U1)'), qr/'adb -s emu shell'/, '옵션 뒤 shell로 끝나도 오류';
    ($plan, @err) = $pf->parse($with_cmds->('- `adb shell ls` (U1)', '- `git shellcheck` (U1)'));
    ok !@err, 'shell 뒤에 낱말이 있거나 shell이 낱말 일부면 통과' or diag "@err";

    # 막는 첫 낱말
    for my $w (qw(sh bash zsh dash ksh fish python python3 perl ruby node deno bun php lua env sudo su doas rm
                  eval exec xargs nohup nice timeout command builtin stdbuf time watch)) {
        like $cmd_err->("- `$w foo` (U1)"), qr/'\Q$w\E foo'.*\Q$w\E/, "첫 낱말 ${w}은 오류";
    }
    like $cmd_err->('- `/bin/sh -c` (U1)'), qr{'/bin/sh -c'}, '경로가 붙은 첫 낱말(/bin/sh)';
    like $cmd_err->('- `/usr/bin/env adb` (U1)'), qr{'/usr/bin/env adb'}, '경로가 붙은 첫 낱말(/usr/bin/env)';
    ($plan, @err) = $pf->parse($with_cmds->('- `./gradlew assembleDebug` (U1)', '- `shellcheck x` (U1)'));
    ok !@err, '막는 이름이 아닌 첫 낱말은 통과' or diag "@err";

    # 셸 특수 글자
    for my $c (';', '&', '|', '<', '>', '$', "'", '"', '\\') {
        like $cmd_err->("- `adb shell a${c}b` (U1)"), qr/'adb shell a\Q$c\Eb'.*특수/, "특수 글자 $c";
    }
    my (undef, @bt) = $pf->parse($with_cmds->('- `adb shell a`b` (U1)'));
    ok scalar @bt, '백틱이 든 명령은 오류';

    # 오류가 여럿이면 줄마다 하나씩
    my (undef, @many) = $pf->parse($with_cmds->('- `adb` (U1)', '- `rm -rf x` (U1)', '- `adb devices` (U1)'));
    is scalar @many, 2, '틀린 줄마다 오류' or diag join "\n", @many;
}

# ---- 실제 계획서 ----
sub plan_source {
    my ($name) = @_;
    my $path = "$FindBin::RealBin/../../../docs/plans/$name";
    open my $fh, '<:encoding(UTF-8)', $path or die "$path: $!";
    my $text = do { local $/; <$fh> };
    close $fh;
    return $text;
}
sub read_plan { $pf->parse(plan_source($_[0])) }
{
    # 이 계획서는 기준 폴더 줄이 생기기 전에 plugins/daedalus 기준으로 썼습니다.
    # 줄이 없으면 루트 기준이라 U11의 ../../ 파일이 루트를 벗어나므로, 그 두 오류만 나야 합니다.
    my $text = plan_source('2026-12-16-orchestrator-tdd.md');
    my (undef, @old) = $pf->parse($text);
    is scalar @old, 2, '기준 폴더 줄이 없는 첫 계획서는 U11의 바깥 파일 두 개만 오류' or diag join "\n", @old;
    like "@old", qr{U11.*'\.\./\.\./README\.md'.*U11.*'\.\./\.\./WORKLOG\.md'}s, '오류에 U11과 두 파일';

    $text =~ s/^(전체 테스트)/기준 폴더: `plugins\/daedalus`\n\n$1/m or die '전체 테스트 줄 없음';
    my ($plan, @err) = $pf->parse($text);
    ok !@err, '기준 폴더를 적으면 실제 계획서는 오류 없음' or diag join "\n", @err;
    is scalar @{ $plan->{units} }, 11, '실제 계획서 단위 11개';
    is $plan->{full_test}, 'prove -l t/', '실제 계획서 전체 테스트';
    is_deeply $plan->{units}[10]{paths}, ['README.md', 'WORKLOG.md'], 'U11 paths는 루트 파일';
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
    my ($f8) = grep { $_->{id} eq 'F8' } @{ $plan->{units} };
    is_deeply $f8->{files}, ['../../README.md'], 'F8 files는 적은 그대로';
    is_deeply $f8->{paths}, ['README.md'], 'F8 paths는 루트의 README.md';
    my ($f3) = grep { $_->{id} eq 'F3' } @{ $plan->{units} };
    is_deeply $f3->{paths}, ['plugins/daedalus/lib/Harness/DevFlow/PlanFile.pm', 'plugins/daedalus/t/07-plan-file.t'],
        'F3 paths는 기준 폴더 아래';
}
{
    my ($plan, @err) = read_plan('2026-12-17-orchestrator-tdd-recheck-fixes.md');
    ok !@err, '재검토 계획서는 오류 없음' or diag join "\n", @err;
    is $plan->{base}, 'plugins/daedalus', '재검토 계획서 기준 폴더';
    is_deeply $pf->waves($plan), [[qw(G1 G2 G3)], ['G4'], ['G5'], ['G6']], '재검토 계획서 진행 순서';
    my ($g6) = grep { $_->{id} eq 'G6' } @{ $plan->{units} };
    is_deeply $g6->{paths}, ['README.md'], 'G6 paths는 루트의 README.md';
    is_deeply $plan->{commands}, [], '명령 절이 없는 실제 계획서는 빈 명령 목록';
}
{
    my ($plan, @err) = read_plan('2026-12-18-project-commands.md');
    ok !@err, '프로젝트 명령 계획서는 오류 없음(코드 블록 속 예시는 읽지 않음)' or diag join "\n", @err;
    is_deeply $plan->{commands}, [], '프로젝트 명령 계획서의 명령 목록은 빔';
}

done_testing;
