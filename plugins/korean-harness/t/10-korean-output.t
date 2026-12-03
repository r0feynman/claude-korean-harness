use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/lib";
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON::PP;
use Encode ();
use Harness::KoreanOutput::EnglishDetector;
use Harness::KoreanOutput::FenceTracker;
use Harness::KoreanOutput::Masker;
use Harness::KoreanOutput::TurnReader;
use TestKit;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

# 바깥 환경의 끄기 변수가 테스트에 섞이지 않게 합니다.
delete $ENV{$_} for qw(CLAUDE_KOREAN_HOOK_OFF CLAUDE_HARNESS_OFF CLAUDE_HARNESS_DISABLE);

my $LEGACY_DISPLAY = "$FindBin::RealBin/legacy/korean-display-filter.pl";
my $LEGACY_STOP    = "$FindBin::RealBin/legacy/korean-reply-check.pl";
my $J = JSON::PP->new->utf8->canonical;
my $PH = Harness::KoreanOutput::Masker::PLACEHOLDER;

# 이 모듈만 켠 임시 root
my $root = tempdir(CLEANUP => 1);
make_path("$root/etc");
{ open my $fh, '>', "$root/etc/modules.conf" or die; print $fh "KoreanOutput MessageDisplay,Stop\n"; close $fh }

# ================= 단위 테스트: 나눈 클래스 =================
my $det = Harness::KoreanOutput::EnglishDetector->new;
is_deeply [ $det->in_line('This is a complete English sentence.') ], ['This is a complete English sentence.'], 'EnglishDetector: 영어 문장';
is_deeply [ $det->in_line('API Key ID Secret.') ], [], 'EnglishDetector: 이름 나열은 제외';
is_deeply [ $det->in_line('Claude Code 설정을 바꿨어요.') ], [], 'EnglishDetector: 한글 섞인 문장은 제외';
is_deeply [ $det->in_line('`This is inline code that stays.`') ], [], 'EnglishDetector: 인라인 코드 제외';
is_deeply [ $det->in_line('주소 https://example.com/This-is-a-very.long.path 입니다.') ], [], 'EnglishDetector: URL 제외';
is_deeply [ $det->in_text("```\nThis is code that should be ignored.\n```\nThis is prose that is detected.") ],
    ['This is prose that is detected.'], 'EnglishDetector: in_text는 코드 블록을 뺌';
is_deeply [ $det->in_text("첫 줄입니다.\nHere is one sentence. And here is another one!") ],
    ['Here is one sentence.', 'And here is another one!'], 'EnglishDetector: 한 줄에 여러 문장';

my $ft = Harness::KoreanOutput::FenceTracker->new;
ok !$ft->in_code('보통 줄'), 'FenceTracker: 코드 밖';
ok $ft->in_code('  ```perl'), 'FenceTracker: 여는 펜스';
is $ft->fence, '```', 'FenceTracker: 펜스 기억';
ok $ft->in_code('print 1;'), 'FenceTracker: 블록 안';
ok $ft->in_code('~~~'), 'FenceTracker: 다른 펜스로는 닫히지 않음';
ok $ft->in_code('```'), 'FenceTracker: 닫는 펜스';
is $ft->fence, '', 'FenceTracker: 닫힌 뒤 빈 펜스';
ok(Harness::KoreanOutput::FenceTracker->new(fence => q{~~~})->in_code(q{This is still code.}), 'FenceTracker: 이어 받은 펜스');

my $mk = Harness::KoreanOutput::Masker->new;
is $mk->mask_line('좋아요. This is the first sentence here. This is the second one here.'), "좋아요. $PH", 'Masker: 이어진 가림 표시는 하나로';
is $mk->mask_line('- Use `foo` to run the whole thing now.'), "- $PH", 'Masker: 원문에서 못 찾으면 목록 기호만 남김';
is $mk->mask_line('한국어만 있습니다.'), '한국어만 있습니다.', 'Masker: 한국어 줄은 그대로';
{
    my ($t, $c) = $mk->mask_delta("```\nThis is code that should stay as is.\n```\nThis is prose that should be hidden.\n", Harness::KoreanOutput::FenceTracker->new);
    is $t, "```\nThis is code that should stay as is.\n```\n$PH\n", 'Masker: 조각 단위 가림';
    ok $c, 'Masker: 바뀜 표시';
}

{
    my $dir = tempdir(CLEANUP => 1);
    my $tp  = "$dir/t.jsonl";
    open my $fh, '>:raw', $tp or die;
    print $fh $J->encode($_), "\n" for (
        { type => 'user', message => { content => '이전 요청' } },
        { type => 'assistant', message => { content => [ { type => 'text', text => '이전 답' } ] } },
        { type => 'user', message => { content => '새 요청' } },
        { type => 'assistant', message => { content => [ { type => 'text', text => '새 답' } ] } },
    );
    print $fh Encode::encode_utf8('{"type":"assistant","message":{"content":[{"type":"text","text":"쓰는 중');
    close $fh;
    my ($texts, $end) = Harness::KoreanOutput::TurnReader->new(path => $tp)->read_new;
    is_deeply $texts, ['새 답'], 'TurnReader: 처음에는 이번 차례만';
    ok $end < -s $tp, 'TurnReader: 쓰는 중인 줄 앞에서 멈춤';
    open $fh, '>>:raw', $tp or die; print $fh "\"}]}}\n"; close $fh;
    ($texts) = Harness::KoreanOutput::TurnReader->new(path => $tp, pos => $end)->read_new;
    is_deeply $texts, ['쓰는 중'], 'TurnReader: 다음에는 새로 완성된 줄만';
    my ($none, $e2) = Harness::KoreanOutput::TurnReader->new(path => "$dir/없음.jsonl")->read_new;
    ok !defined $e2, 'TurnReader: 파일이 없으면 위치를 바꾸지 않음';
}

# ================= 동작 동일 검증 =================
# 같은 HOME, 같은 입력을 기존 스크립트와 새 모듈에 넣고 표준 출력과 종료 코드를 비교합니다.
# 기존 스크립트는 ~/.claude/korean-harness/state, 새 모듈은 ~/.claude/harness/state를 쓰므로 서로 섞이지 않습니다.
my $home = new_home();
my $n    = 0;

sub run_legacy {
    my ($script, $input) = @_;
    my $file = "$home/input-" . ++$n . '.json';
    open my $fh, '>:raw', $file or die;
    print $fh $J->encode($input);
    close $fh;
    local $ENV{HOME} = $home;
    my $out = `"$^X" "$script" < "$file"`;
    return { out => $out, code => $? >> 8 };
}

sub norm {
    my ($raw) = @_;
    return { json => $J->decode($raw) } if $raw =~ /^\{/;
    return { text => $raw };
}

# 두 쪽을 실행해 비교하고, 새 모듈의 결과를 돌려줍니다.
sub same {
    my ($event, $input, $name) = @_;
    my $legacy = run_legacy($event eq 'Stop' ? $LEGACY_STOP : $LEGACY_DISPLAY, $input);
    my $new    = run_hook($home, $event, $input, $root);
    is $new->{code}, $legacy->{code}, "$name: 종료 코드";
    is_deeply norm(Encode::encode_utf8($new->{out})), norm($legacy->{out}), "$name: 출력"
        or diag "기존: $legacy->{out}\n새것: " . Encode::encode_utf8($new->{out});
    return $new;
}

sub disp {
    my ($sid, $mid, $delta, %more) = @_;
    return { session_id => $sid, message_id => $mid, delta => $delta, hook_event_name => 'MessageDisplay', %more };
}

sub shown { $_[0]{json} ? $_[0]{json}{hookSpecificOutput}{displayContent} : undef }

# ---- MessageDisplay ----
my $s1 = 'sess-display';
my $r = same(MessageDisplay => disp($s1, 'm1', "이건 한국어 문장입니다.\nThis is a complete English sentence here.\n"), '영어 문장이 있는 조각');
is shown($r), "이건 한국어 문장입니다.\n$PH\n", '영어 문장만 가림';
$r = same(MessageDisplay => disp($s1, 'm1', "그냥 한국어입니다. Claude Code와 API를 씁니다.\n"), '영어 문장이 없는 조각');
is $r->{out}, '', '바꿀 것이 없으면 출력 없음';

same(MessageDisplay => disp($s1, 'm2', "설명:\n```perl\nThis is a complete English sentence inside code.\n"), '코드 블록 시작 조각');
$r = same(MessageDisplay => disp($s1, 'm2', "Another full English sentence in the code block.\n```\nAfter the block, this sentence is English too.\n"), '코드 블록이 이어지는 조각');
is shown($r), "Another full English sentence in the code block.\n```\n$PH\n", '이전 조각의 펜스를 이어 받음';
same(MessageDisplay => disp($s1, 'm2', "~~~\nThis one is inside a tilde fence block.\n"), '물결 펜스 시작');
same(MessageDisplay => disp($s1, 'm2', "Still inside the tilde fence right now.\n~~~\n"), '물결 펜스 닫기');

same(MessageDisplay => disp($s1, 'm3', "`This is inline code that should stay.` 그리고 https://example.com/This-Is-A-Path.html 입니다.\n"), '인라인 코드와 URL');
same(MessageDisplay => disp($s1, 'm3', "[Read the full guide here.](https://Example.com/Some.Path) 를 보세요.\n<b>This is bold text in a tag.</b>\n"), '링크와 HTML 태그');
same(MessageDisplay => disp($s1, 'm3', "Claude Code 설정을 바꿨어요. The API key is not valid here.\n"), '한글이 섞인 줄의 영어 문장');
same(MessageDisplay => disp($s1, 'm3', "This 문장 is mixed with Korean words here.\n"), '한글이 섞인 문장');
same(MessageDisplay => disp($s1, 'm3', "- Use `foo` to run the whole thing now.\n## This heading is a full English sentence.\n"), '원문에서 못 찾는 문장, 제목');
same(MessageDisplay => disp($s1, 'm3', "This is the first sentence here. This is the second one here!\n"), '이어진 여러 문장');
same(MessageDisplay => disp($s1, 'm3', "끝나지 않은 줄 This is an unfinished line with a sentence."), '줄바꿈 없는 조각');

same(MessageDisplay => disp($s1, 'm4', "```\n"), 'final 앞 펜스 열기');
same(MessageDisplay => disp($s1, 'm4', "This sentence is inside code in the final chunk.\n", final => JSON::PP::true), 'final 조각');
$r = same(MessageDisplay => disp($s1, 'm4', "Now this English sentence should be hidden again.\n"), 'final 뒤에는 펜스 상태가 지워짐');
like shown($r) // '', qr/\Q$PH\E/, 'final 뒤 같은 메시지 id는 코드 밖으로 봄';
same(MessageDisplay => disp($s1, 'm5', "This is a sentence in the last chunk here.\n", final => JSON::PP::true), 'final 조각의 영어 문장');

same(MessageDisplay => disp($s1, '', "This is a chunk without any message id.\n"), 'message_id 없음');
same(MessageDisplay => disp($s1, 'm6', ''), '빈 조각');
same(MessageDisplay => { session_id => $s1, message_id => 'm6' }, 'delta 없음');

# ---- Stop: 표시 필터가 동작한 세션 ----
$r = same(Stop => { session_id => $s1, last_assistant_message => '한국어 답입니다.' }, '가려진 문장이 있었던 세션');
is $r->{json}{decision}, 'block', '가려진 문장이 있으면 다시 쓰게 함';
same(Stop => { session_id => $s1, last_assistant_message => 'This is an English sentence that was shown.' }, '가림 표시를 지운 뒤에는 통과');

same(MessageDisplay => disp($s1, 'm7', "This is another English sentence to hide.\n"), '다시 가림');
same(Stop => { session_id => $s1, stop_hook_active => JSON::PP::true }, '표시 세션 stop_hook_active=true');
same(Stop => { session_id => $s1 }, 'stop_hook_active 때 가림 표시도 지워짐');

my $s2 = 'sess-clean';
same(MessageDisplay => disp($s2, 'c1', "한국어로만 답합니다.\n"), '가린 문장이 없는 조각');
same(Stop => { session_id => $s2, last_assistant_message => 'This English sentence was not hidden at all.' }, '가려진 문장이 없던 세션');

# ---- Stop: 표시 필터를 거치지 않은 세션 (트랜스크립트 검사) ----
my $s3 = 'sess-transcript';
my $tp = "$home/transcript.jsonl";
{
    open my $fh, '>:raw', $tp or die;
    print $fh $J->encode($_), "\n" for (
        { type => 'user', message => { content => '이전 요청' } },
        { type => 'assistant', message => { content => [ { type => 'text', text => 'This is from the previous turn only.' } ] } },
        { type => 'user', message => { content => '새 요청' } },
        { type => 'assistant', message => { content => [ { type => 'text', text => "확인합니다.\nI will check the configuration file now." }, { type => 'tool_use', name => 'Bash' } ] } },
        { type => 'user', message => { content => [ { type => 'tool_result', content => 'ok' } ] } },
        { type => 'user', isMeta => JSON::PP::true, message => { content => 'meta message' } },
        { type => 'assistant', isSidechain => JSON::PP::true, message => { content => [ { type => 'text', text => 'This is a subagent sentence to skip.' } ] } },
        { type => 'assistant', message => { content => [ { type => 'text', text => "```\nThis code sentence should be ignored here.\n```\n`Inline code sentence is ignored too.`\n끝났습니다." } ] } },
    );
    close $fh;
}
$r = same(Stop => { session_id => $s3, transcript_path => $tp }, '트랜스크립트 첫 검사');
like $r->{json}{reason} // '', qr/I will check the configuration file now\./, '이번 차례 글만 잡음';
same(Stop => { session_id => $s3, transcript_path => $tp, stop_hook_active => JSON::PP::true }, '트랜스크립트 세션 stop_hook_active=true');
same(Stop => { session_id => $s3, transcript_path => $tp }, '새 글이 없으면 통과');
{
    open my $fh, '>>:raw', $tp or die;
    print $fh $J->encode({ type => 'user', message => { content => '다음 요청' } }), "\n";
    print $fh $J->encode({ type => 'assistant', message => { content => [ { type => 'text', text => 'Here is the new reply in English text.' } ] } }), "\n";
    print $fh '{"type":"assistant","message":{"content":[{"type":"text","text":"This line is still being written now."}]}}';
    close $fh;
}
same(Stop => { session_id => $s3, transcript_path => $tp }, '이어서 새로 기록된 글만 검사');
{ open my $fh, '>>:raw', $tp or die; print $fh "\n"; close $fh }
same(Stop => { session_id => $s3, transcript_path => $tp }, '쓰는 중이던 줄은 완성된 뒤 검사');
{
    open my $fh, '>:raw', $tp or die;
    print $fh $J->encode({ type => 'user', message => { content => '짧은 새 파일' } }), "\n";
    print $fh $J->encode({ type => 'assistant', message => { content => [ { type => 'text', text => 'The file was replaced with a short one.' } ] } }), "\n";
    close $fh;
}
same(Stop => { session_id => $s3, transcript_path => $tp }, '기록 위치가 파일보다 크면 이번 차례를 다시 읽음');
same(Stop => { session_id => $s3, transcript_path => "$home/없는파일.jsonl", last_assistant_message => '한국어입니다.' }, '트랜스크립트 파일이 없음');

# ---- Stop: last_assistant_message ----
my $s4 = 'sess-last';
same(Stop => { session_id => $s4, last_assistant_message => '모두 한국어로 답했습니다.' }, '영어 문장 없는 last_assistant_message');
my $many = join "\n", map { "Sentence number $_ is written in plain English." } 1 .. 5;
$many .= "\n" . ('This is a very long English sentence that keeps going ' x 4) . 'until it ends.';
$r = same(Stop => { session_id => $s4, last_assistant_message => $many }, '영어 문장이 많은 last_assistant_message');
like $r->{json}{reason} // '', qr/외 3개/, '3개 넘으면 나머지 개수만';
same(Stop => { session_id => $s4, last_assistant_message => "Sentence one is plain English here.\nSentence one is plain English here." }, '같은 문장은 한 번만');
same(Stop => { session_id => $s4, last_assistant_message => 'This is English but already rewritten.', stop_hook_active => JSON::PP::true }, 'last_assistant_message와 stop_hook_active=true');
same(Stop => { session_id => '', last_assistant_message => 'There is no session id for this one.' }, '세션 id 없음');

# ---- 끄기 환경 변수 ----
{
    local $ENV{CLAUDE_KOREAN_HOOK_OFF} = 1;
    my $s5 = 'sess-off';
    $r = same(MessageDisplay => disp($s5, 'o1', "This English sentence is not hidden when off.\n"), '끄기: MessageDisplay');
    is $r->{out}, '', '끄면 가리지 않음';
    $r = same(Stop => { session_id => $s5, last_assistant_message => 'This English sentence is not checked when off.' }, '끄기: Stop');
    is $r->{out}, '', '끄면 막지 않음';
}
same(Stop => { session_id => 'sess-off', last_assistant_message => 'Turned back on, this sentence is caught.' }, '껐을 때는 seen 표시도 남기지 않음');
{
    local $ENV{CLAUDE_KOREAN_HOOK_OFF} = 0;
    same(MessageDisplay => disp('sess-zero', 'z1', "Zero does not turn the filter off at all.\n"), '끄기 값이 0이면 동작');
}

# ---- MessageDisplay는 무거운 클래스를 불러오지 않음 ----
{
    my $lib = "$FindBin::RealBin/../lib";
    my $code = <<'EOF';
use Harness::Kernel;
my $in = '{"session_id":"light","message_id":"x","delta":"This is a sentence to hide right now.\n"}';
open my $fh, '<', \$in;
my $out = '';
open my $o, '>', \$out;
Harness::Kernel->new(root => $ARGV[0], home => $ARGV[1], out => $o)->run(event => 'MessageDisplay', stdin => $fh);
print join(',', sort grep { m{Transcript|TurnReader} } keys %INC), "|", ($out =~ /displayContent/ ? 'ok' : 'none');
EOF
    my $script = "$home/light.pl";
    { open my $fh, '>', $script or die; print $fh $code; close $fh }
    my $res = `"$^X" -I"$lib" "$script" "$root" "$home"`;
    is $res, '|ok', 'MessageDisplay에서는 Transcript와 TurnReader를 불러오지 않음';
}

done_testing;
