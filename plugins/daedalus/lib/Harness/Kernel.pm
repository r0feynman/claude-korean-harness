package Harness::Kernel;
# 훅 이벤트 하나를 처리하는 중심 객체입니다.
# 1) 입력을 Context로 감싸고  2) 이 이벤트를 구독한 모듈을 차례로 부르고
# 3) 모듈마다 돌려준 Result를 합쳐  4) Claude Code가 이해하는 형식으로 내보냅니다.
# 모듈 하나가 오류를 내면 그 모듈만 건너뛰고 기록을 남깁니다. 다른 모듈에는 영향을 주지 않습니다.
use strict;
use warnings;
use utf8;
use JSON::PP;
use Harness::Context;
use Harness::Result;
use Harness::Registry;
use Harness::Store;
use Harness::Log;

sub new {
    my ($class, %a) = @_;
    return bless {
        root => $a{root},
        home => $a{home} // $ENV{HOME},
        out  => $a{out}  // \*STDOUT,
        err  => $a{err}  // \*STDERR,
    }, $class;
}

sub run {
    my ($self, %a) = @_;
    return 0 if $ENV{CLAUDE_HARNESS_OFF};
    my $event = $a{event} // '';
    my $log   = Harness::Log->new(home => $self->{home});
    my $code  = 0;
    my $ok = eval {
        my $fh  = $a{stdin};
        my $raw = do { local $/; <$fh> };
        my $input = (defined $raw && length $raw) ? JSON::PP->new->utf8->decode($raw) : {};
        my $ctx   = Harness::Context->new(event => $event, input => $input);
        my $store = Harness::Store->new(
            dir     => "$self->{home}/.claude/harness/state",
            session => $ctx->session_id,
        );
        my $result = Harness::Result->new;
        my $registry = Harness::Registry->new(root => $self->{root}, log => $log);
        for my $module ($registry->modules_for($event)) {
            my $r = eval { $module->handle($ctx, $store->scope($module->name)) };
            if ($@) { $log->error($module->name, $event, $@); next }
            $result->merge($r) if ref $r;
        }
        $store->save;
        $code = $result->emit($event, $self->{out}, $self->{err});
        1;
    };
    $log->error('Kernel', $event, $@) unless $ok;
    return $code;
}

1;
