package Harness::Context;
# 훅 입력 JSON을 감싸는 읽기 전용 객체입니다. 모듈은 입력 JSON 구조를 직접 알 필요 없이 이 메서드만 씁니다.
use strict;
use warnings;
use utf8;

sub new {
    my ($class, %a) = @_;
    return bless { event => $a{event} // '', in => $a{input} // {} }, $class;
}

sub event      { $_[0]{event} }
sub input      { $_[0]{in} }
sub get        { $_[0]{in}{ $_[1] } }    # 전용 메서드가 없는 입력 값 (예: delta, message_id, final, trigger)
sub prompt_id  { $_[0]{in}{prompt_id} }
sub prompt     { $_[0]{in}{prompt} // '' }
sub tool_name  { $_[0]{in}{tool_name} // '' }
sub tool_input { ref $_[0]{in}{tool_input} eq 'HASH' ? $_[0]{in}{tool_input} : {} }
sub cwd        { $_[0]{in}{cwd} }
sub source     { $_[0]{in}{source} // '' }
sub transcript_path   { $_[0]{in}{transcript_path} }
sub stop_hook_active  { $_[0]{in}{stop_hook_active} ? 1 : 0 }
sub is_subagent       { defined $_[0]{in}{agent_id} ? 1 : 0 }
sub agent_id          { $_[0]{in}{agent_id} }
sub agent_type        { $_[0]{in}{agent_type} // '' }

# 파일을 고치는 도구가 다루는 경로입니다. 그 밖의 도구는 undef입니다.
my %PATH_KEY = (Write => 'file_path', Edit => 'file_path', MultiEdit => 'file_path', NotebookEdit => 'notebook_path');

sub tool_file_path {
    my ($self) = @_;
    my $key = $PATH_KEY{ $self->tool_name } or return undef;
    return $self->tool_input->{$key};
}

sub session_id {
    my $sid = $_[0]{in}{session_id} // '';
    $sid =~ s/[^A-Za-z0-9_-]//g;
    return $sid;
}

sub last_assistant_message {
    my $m = $_[0]{in}{last_assistant_message};
    return (defined $m && !ref $m) ? $m : undef;
}

sub bash_command {
    my ($self) = @_;
    return '' unless $self->tool_name eq 'Bash';
    return $self->tool_input->{command} // '';
}

# Bash 실행 결과입니다 (PostToolUse). 해시 응답은 stdout과 stderr를 줄바꿈으로 잇고, 문자열 응답은 그대로 씁니다.
sub bash_stdout {
    my ($self) = @_;
    return '' unless $self->tool_name eq 'Bash';
    my $resp = $self->{in}{tool_response};
    return join "\n", map { $_ // '' } @$resp{qw(stdout stderr)} if ref $resp eq 'HASH';
    return (defined $resp && !ref $resp) ? $resp : '';
}

# AskUserQuestion의 질문 목록입니다.
sub questions {
    my ($self) = @_;
    my $q = $self->tool_input->{questions};
    return ref $q eq 'ARRAY' ? @$q : ();
}

# AskUserQuestion의 질문과 사용자가 고른 답을 짝지어 돌려줍니다 (PostToolUse에서만 답이 있습니다).
# 돌려주는 값: ({ header, question, answer, options }, ...)
sub answered_questions {
    my ($self) = @_;
    my $resp = $self->{in}{tool_response};
    my $map  = (ref $resp eq 'HASH' && ref $resp->{answers} eq 'HASH') ? $resp->{answers}
             : (ref $self->tool_input->{answers} eq 'HASH')              ? $self->tool_input->{answers}
             : {};
    my @out;
    for my $q ($self->questions) {
        next unless ref $q eq 'HASH';
        my $text = $q->{question} // '';
        push @out, {
            header   => $q->{header} // '',
            question => $text,
            answer   => $map->{$text},
            options  => $q->{options},
        };
    }
    return @out;
}

1;
