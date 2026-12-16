package Harness::Result;
# 모듈이 돌려주는 결과 객체입니다. 모듈은 "무엇을 알릴지"와 "무엇을 막을지"만 담고,
# 이벤트별 출력 형식(표준 출력, 종료 코드 2, JSON)은 emit이 한곳에서 맡습니다.
use strict;
use warnings;
use utf8;
use JSON::PP;
use Encode qw(encode_utf8);

sub new { bless { contexts => [], blocks => [], messages => [], display => undef }, shift }

# Claude에게 덧붙일 안내문입니다.
sub add_context { my ($s, $t) = @_; push @{ $s->{contexts} }, $t if defined $t && length $t; $s }
# 도구 실행이나 답변 종료를 막는 이유입니다.
sub block       { my ($s, $t) = @_; push @{ $s->{blocks} }, $t if defined $t && length $t; $s }
# 사용자 화면에 짧게 보여 줄 상태 문구입니다 (Stop의 systemMessage).
sub system_message { my ($s, $t) = @_; push @{ $s->{messages} }, $t if defined $t && length $t; $s }
# 화면에 표시할 내용을 바꿉니다 (MessageDisplay의 displayContent). 여러 모듈이 바꾸면 마지막 값을 씁니다.
sub display     { my ($s, $t) = @_; $s->{display} = $t if defined $t; $s }

sub contexts   { @{ $_[0]{contexts} } }
sub blocks     { @{ $_[0]{blocks} } }
sub messages   { @{ $_[0]{messages} } }
sub display_content { $_[0]{display} }
sub is_blocked { scalar @{ $_[0]{blocks} } }

sub merge {
    my ($self, $other) = @_;
    push @{ $self->{contexts} }, $other->contexts;
    push @{ $self->{blocks} },   $other->blocks;
    push @{ $self->{messages} }, $other->messages;
    $self->{display} = $other->display_content if defined $other->display_content;
    return $self;
}

# 이벤트에 맞는 형식으로 내보내고 종료 코드를 돌려줍니다.
sub emit {
    my ($self, $event, $out, $err) = @_;
    my $ctx = join "\n\n", $self->contexts;
    my $why = join "\n\n", $self->blocks;
    my $json = JSON::PP->new->utf8->canonical;

    if ($event eq 'PreToolUse') {
        return 0 unless length $why;
        print {$err} encode_utf8("$why\n");
        return 2;
    }
    if ($event eq 'PostToolUse') {
        my %o;
        @o{qw(decision reason)} = ('block', $why) if length $why;
        $o{hookSpecificOutput} = { hookEventName => 'PostToolUse', additionalContext => $ctx } if length $ctx;
        print {$out} $json->encode(\%o), "\n" if %o;
        return 0;
    }
    if ($event eq 'SubagentStart') {
        print {$out} $json->encode({ hookSpecificOutput => { hookEventName => 'SubagentStart', additionalContext => $ctx } }), "\n"
            if length $ctx;
        return 0;
    }
    if ($event eq 'Stop' || $event eq 'SubagentStop') {
        return 0 unless length $why;
        my %o = (decision => 'block', reason => $why);
        $o{systemMessage} = join ' ', $self->messages if $self->messages;
        print {$out} $json->encode(\%o), "\n";
        return 0;
    }
    if ($event eq 'MessageDisplay') {
        my $d = $self->display_content;
        print {$out} $json->encode({ hookSpecificOutput => { hookEventName => 'MessageDisplay', displayContent => $d } }), "\n"
            if defined $d;
        return 0;
    }
    # UserPromptSubmit, SessionStart: 표준 출력이 그대로 컨텍스트에 들어갑니다.
    print {$out} encode_utf8("$ctx\n") if length $ctx;
    return 0;
}

1;
