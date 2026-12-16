package Harness::KoreanOutput::TurnReader;
# 트랜스크립트(JSONL)에서 아직 검사하지 않은 Claude의 글(text 블록)을 읽습니다.
#   pos(지난번에 읽은 끝 위치)가 있으면 그 뒤에 새로 기록된 assistant 줄만 읽습니다.
#   pos가 없거나 파일보다 크면, 마지막 사용자 요청 이후(이번 차례)의 글을 읽습니다.
# Stop에서만 씁니다. MessageDisplay에서는 불러오지 않습니다.
#
# Harness::Transcript를 쓰지 않는 이유: 기존 korean-reply-check.pl과 결과가 같아야 하는데,
# Harness::Transcript는 파일 끝 3MB만 읽고 사용자 메시지 판단 기준도 조금 달라 결과가 달라질 수 있습니다.
use strict;
use warnings;
use JSON::PP;

sub new {
    my ($class, %a) = @_;
    return bless { path => $a{path}, pos => $a{pos} }, $class;
}

# 돌려주는 값: ([글...], 다음 검사 시작 위치 또는 undef)
#   위치가 undef이면 저장된 위치를 바꾸지 않습니다.
sub read_new {
    my ($self) = @_;
    my $path = $self->{path};
    my $size = -s $path;
    return ([], undef) unless defined $size;

    my $pos = $self->{pos};
    undef $pos unless defined $pos && $pos =~ /^\d+$/;
    undef $pos if defined $pos && $pos > $size;    # 기록이 파일보다 크면 무시

    return $self->_since($pos) if defined $pos;
    return ([ $self->_turn_texts ], $self->_last_complete_line_end($size));
}

# pos 뒤에 새로 기록된 assistant 줄의 text 블록을 모읍니다.
sub _since {
    my ($self, $pos) = @_;
    my @texts;
    open my $fh, '<:raw', $self->{path} or return ([], undef);
    seek $fh, $pos, 0;
    my $json = JSON::PP->new->utf8;
    my $end  = $pos;
    while (my $line = <$fh>) {
        last unless $line =~ /\n\z/;           # 아직 쓰는 중인 마지막 줄은 다음에 봅니다
        $end += length $line;
        next unless $line =~ /"type"\s*:\s*"assistant"/;
        my $e = eval { $json->decode($line) } or next;
        next if $e->{isSidechain} || ($e->{type} // '') ne 'assistant';
        my $c = ref $e->{message} eq 'HASH' ? $e->{message}{content} : undef;
        next unless ref $c eq 'ARRAY';
        for my $blk (@$c) {
            push @texts, $blk->{text}
                if ref $blk eq 'HASH' && ($blk->{type} // '') eq 'text' && defined $blk->{text};
        }
    }
    close $fh;
    return (\@texts, $end);
}

# 마지막 완성된 줄의 끝 위치입니다.
sub _last_complete_line_end {
    my ($self, $size) = @_;
    return $size if $size == 0;
    open my $fh, '<:raw', $self->{path} or return $size;
    my $back = $size < 65536 ? $size : 65536;
    seek $fh, $size - $back, 0;
    my $buf = '';
    read $fh, $buf, $back;
    close $fh;
    my $i = rindex $buf, "\n";
    return $i < 0 ? $size - $back : $size - $back + $i + 1;
}

# 마지막 "진짜" 사용자 메시지 이후 Claude가 쓴 text 블록들을 모읍니다.
sub _turn_texts {
    my ($self) = @_;
    open my $fh, '<:raw', $self->{path} or return;
    my @lines = <$fh>;
    close $fh;

    my $json = JSON::PP->new->utf8;
    my @texts;
    for (my $i = $#lines; $i >= 0; $i--) {
        my $line = $lines[$i];
        next unless $line =~ /"type"\s*:\s*"(?:user|assistant)"/;
        my $e = eval { $json->decode($line) } or next;
        next if $e->{isSidechain};
        my $type = $e->{type} // '';
        my $msg  = $e->{message};
        next unless ref $msg eq 'HASH';
        my $c = $msg->{content};

        if ($type eq 'user') {
            next if $e->{isMeta};
            last unless ref $c;    # 사용자가 직접 쓴 메시지 → 이번 차례의 시작
            if (ref $c eq 'ARRAY') {
                my $is_tool_result = grep { ref $_ eq 'HASH' && ($_->{type} // '') eq 'tool_result' } @$c;
                last unless $is_tool_result;
            }
            next;
        }
        if ($type eq 'assistant' && ref $c eq 'ARRAY') {
            for my $blk (reverse @$c) {
                next unless ref $blk eq 'HASH' && ($blk->{type} // '') eq 'text';
                unshift @texts, $blk->{text} if defined $blk->{text};
            }
        }
    }
    return @texts;
}

1;
