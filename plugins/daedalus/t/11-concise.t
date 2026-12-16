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
use TestKit;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
delete $ENV{$_} for qw(CLAUDE_CONCISE_HOOK_OFF CLAUDE_HARNESS_OFF CLAUDE_HARNESS_DISABLE);

my $LEGACY = "$FindBin::RealBin/legacy/concise-reminder.sh";

# 이 모듈만 켠 임시 root
my $root = tempdir(CLEANUP => 1);
make_path("$root/etc");
{ open my $fh, '>', "$root/etc/modules.conf" or die; print $fh "Concise UserPromptSubmit\n"; close $fh }

my $home  = new_home();
my $input = { session_id => 'sess-concise', prompt => '설정 좀 바꿔 줘', hook_event_name => 'UserPromptSubmit' };

# 같은 HOME, 같은 입력으로 기존 스크립트와 새 모듈을 실행해 표준 출력과 종료 코드를 비교합니다.
sub same {
    my ($name) = @_;
    my $file = "$home/input.json";
    open my $fh, '>:raw', $file or die;
    print $fh JSON::PP->new->utf8->encode($input);
    close $fh;
    local $ENV{HOME} = $home;
    my $legacy = `bash "$LEGACY" < "$file"`;
    my $code   = $? >> 8;
    my $new    = run_hook($home, 'UserPromptSubmit', $input, $root);
    is $new->{code}, $code, "$name: 종료 코드";
    is $new->{out}, Encode::decode_utf8($legacy), "$name: 출력";
    return $new;
}

my $r = same('지침 넣기');
like $r->{out}, qr/^\[답변 길이 지침\] 결론을 첫 문장에 쓰고/, '지침 문구로 시작';
{
    local $ENV{CLAUDE_CONCISE_HOOK_OFF} = 1;
    is same('끄기 값 1')->{out}, '', '끄면 출력 없음';
}
{
    local $ENV{CLAUDE_CONCISE_HOOK_OFF} = 0;
    is same('끄기 값 0')->{out}, '', '기존처럼 0도 끄기로 봄';
}
{
    local $ENV{CLAUDE_CONCISE_HOOK_OFF} = '';
    isnt same('끄기 값 빈 문자열')->{out}, '', '빈 값이면 동작';
}

done_testing;
