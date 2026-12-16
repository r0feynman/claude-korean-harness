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

# ---- Context: 에이전트 정보, 파일 경로, Bash 출력 ----
{
    my $c = Harness::Context->new(event => 'SubagentStart', input => { agent_id => 'ag-1', agent_type => 'general-purpose' });
    is $c->agent_id, 'ag-1', 'agent_id';
    is $c->agent_type, 'general-purpose', 'agent_type';
    my $m = Harness::Context->new(event => 'SubagentStart', input => {});
    is $m->agent_id, undef, 'agent_id가 없으면 undef';
    is $m->agent_type, '', 'agent_type이 없으면 빈 문자열';
}
{
    my $ctx = sub { Harness::Context->new(event => 'PreToolUse', input => { tool_name => $_[0], tool_input => $_[1] }) };
    is $ctx->('Write',     { file_path => '/a/w.pm' })->tool_file_path, '/a/w.pm', 'Write의 file_path';
    is $ctx->('Edit',      { file_path => '/a/e.pm' })->tool_file_path, '/a/e.pm', 'Edit의 file_path';
    is $ctx->('MultiEdit', { file_path => '/a/m.pm' })->tool_file_path, '/a/m.pm', 'MultiEdit의 file_path';
    is $ctx->('NotebookEdit', { notebook_path => '/a/n.ipynb', file_path => '/x' })->tool_file_path, '/a/n.ipynb', 'NotebookEdit의 notebook_path';
    is $ctx->('Bash', { command => 'ls', file_path => '/x' })->tool_file_path, undef, '그 밖의 도구는 undef';
    is $ctx->('Write', undef)->tool_file_path, undef, 'tool_input이 없으면 undef';
}
{
    my $ctx = sub { Harness::Context->new(event => 'PostToolUse', input => { tool_name => $_[0], tool_response => $_[1] }) };
    is $ctx->('Bash', { stdout => 'ok 1', stderr => 'warn' })->bash_stdout, "ok 1\nwarn", 'Bash 해시 응답은 stdout과 stderr를 이음';
    is $ctx->('Bash', { stdout => 'ok 1' })->bash_stdout, "ok 1\n", 'stderr가 없으면 빈 문자열로 이음';
    is $ctx->('Bash', { stderr => 'boom' })->bash_stdout, "\nboom", 'stdout이 없으면 빈 문자열로 이음';
    is $ctx->('Bash', "plain text")->bash_stdout, 'plain text', 'Bash 문자열 응답은 그대로';
    is $ctx->('Bash', [1, 2])->bash_stdout, '', 'Bash 그 밖의 응답은 빈 문자열';
    is $ctx->('Bash', undef)->bash_stdout, '', 'Bash 응답이 없으면 빈 문자열';
    is $ctx->('Write', { stdout => 'x' })->bash_stdout, '', 'Bash가 아니면 빈 문자열';
}

# ---- Result: SubagentStart 출력 ----
use JSON::PP ();
{
    open my $o, '>', \my $buf;
    my $code = Harness::Result->new->add_context('하위 안내')->emit('SubagentStart', $o, \*STDERR);
    close $o;
    is $code, 0, 'SubagentStart는 종료 코드 0';
    like $buf, qr/\A[^\n]*\n\z/, 'SubagentStart 출력은 한 줄';
    my $j = JSON::PP->new->utf8->decode($buf);
    is_deeply $j, { hookSpecificOutput => { hookEventName => 'SubagentStart', additionalContext => '하위 안내' } },
        'SubagentStart 안내는 hookSpecificOutput.additionalContext JSON';
}
{
    open my $o, '>', \my $buf;
    my $code = Harness::Result->new->emit('SubagentStart', $o, \*STDERR);
    close $o;
    is $code, 0, '안내가 없어도 종료 코드 0';
    is $buf // '', '', '안내가 없으면 출력 없음';
}

done_testing;
