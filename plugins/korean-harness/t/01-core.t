use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/lib";
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use Encode ();
use Harness::Result;
use Harness::Store;
use Harness::Context;
use TestKit;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

# ---- Result: 이벤트별 출력 형식 ----
{
    my ($out, $err) = ('', '');
    open my $o, '>', \$out; open my $e, '>', \$err;
    my $code = Harness::Result->new->block('막음')->emit('PreToolUse', $o, $e);
    is $code, 2, 'PreToolUse 차단은 종료 코드 2';
    like Encode::decode_utf8($err), qr/막음/, '차단 이유는 오류 출력으로';
    is $out, '', '표준 출력은 비어 있음';
}
{
    my $out = '';
    open my $o, '>', \$out;
    Harness::Result->new->add_context('안내')->emit('PostToolUse', $o, \*STDERR);
    like $out, qr/"additionalContext":"/, 'PostToolUse 안내는 additionalContext JSON';
}
{
    my $out = '';
    open my $o, '>', \$out;
    Harness::Result->new->block('다시')->emit('Stop', $o, \*STDERR);
    like $out, qr/"decision":"block"/, 'Stop 차단은 decision=block JSON';
}
{
    my $r = Harness::Result->new->add_context('a');
    $r->merge(Harness::Result->new->add_context('b')->block('c'));
    is_deeply [$r->contexts], [qw(a b)], 'merge가 안내를 합침';
    ok $r->is_blocked, 'merge가 차단도 합침';
}

# ---- Store: 모듈별 칸 분리와 저장 ----
{
    my $dir = tempdir(CLEANUP => 1);
    {
        my $s = Harness::Store->new(dir => $dir, session => 's1');
        $s->scope('A')->set(x => 1);
        $s->scope('B')->set(x => 2);
        $s->save;
    }
    my $s = Harness::Store->new(dir => $dir, session => 's1');
    is $s->scope('A')->get('x'), 1, 'A 칸 값 유지';
    is $s->scope('B')->get('x'), 2, 'B 칸 값 유지';
    $s->scope('A')->clear;
    is $s->scope('B')->get('x'), 2, 'A 칸을 비워도 B 칸은 그대로';
    my $mem = Harness::Store->new(dir => $dir, session => '');
    $mem->scope('A')->set(y => 1);
    $mem->save;
    ok !-e "$dir/.json", '세션을 모르면 파일을 쓰지 않음';
}

# ---- Context ----
{
    my $c = Harness::Context->new(event => 'PreToolUse', input => { session_id => 'a/b..c', tool_name => 'Bash', tool_input => { command => 'ls' } });
    is $c->session_id, 'abc', '세션 id에서 위험한 문자 제거';
    is $c->bash_command, 'ls', 'bash_command';
    ok !$c->is_subagent, '메인 세션';
}

# ---- Kernel: 한 모듈 오류가 다른 모듈에 번지지 않음, 모듈 끄기 ----
{
    package Harness::Module::Boom;
    use parent 'Harness::Module';
    sub events { qw(UserPromptSubmit) }
    sub on_user_prompt_submit { die "일부러 낸 오류\n" }
    $INC{'Harness/Module/Boom.pm'} = 1;

    package Harness::Module::Echo;
    use parent 'Harness::Module';
    sub events { qw(UserPromptSubmit) }
    sub on_user_prompt_submit { my ($s, $c, $st) = @_; $st->set(n => ($st->get('n') // 0) + 1); $s->result->add_context('echo ' . $st->get('n')) }
    $INC{'Harness/Module/Echo.pm'} = 1;
}
{
    my $root = tempdir(CLEANUP => 1);
    make_path("$root/etc");
    open my $fh, ">:encoding(UTF-8)", "$root/etc/modules.conf"; print $fh "# 주석\nBoom\nEcho\nNoSuchModule\n"; close $fh;
    my $home = new_home();
    my $r = run_hook($home, 'UserPromptSubmit', {}, $root);
    is $r->{code}, 0, '오류가 있어도 종료 코드 0';
    like $r->{out}, qr/echo 1/, 'Boom이 실패해도 Echo는 동작';
    ok -s "$home/.claude/harness/logs/errors.log", '오류는 로그 파일에 기록';
    $r = run_hook($home, 'UserPromptSubmit', {}, $root);
    like $r->{out}, qr/echo 2/, '모듈 상태가 세션 파일에 저장되어 이어짐';
    local $ENV{CLAUDE_HARNESS_DISABLE} = 'Echo';
    $r = run_hook($home, 'UserPromptSubmit', {}, $root);
    is $r->{out}, '', 'CLAUDE_HARNESS_DISABLE로 모듈 끄기';
    local $ENV{CLAUDE_HARNESS_OFF} = 1;
    is run_hook($home, 'UserPromptSubmit', {}, $root)->{out}, '', 'CLAUDE_HARNESS_OFF로 전체 끄기';
}

done_testing;
