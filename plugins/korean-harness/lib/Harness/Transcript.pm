package Harness::Transcript;
# 트랜스크립트(JSONL)에서 이번 차례, 즉 마지막 사용자 요청 이후에 Claude가 한 일을 읽습니다.
use strict;
use warnings;
use JSON::PP;

sub new {
    my ($class, %a) = @_;
    return bless { path => $a{path}, tail => $a{tail} // 3_000_000 }, $class;
}

# 돌려주는 값: { tools => [도구 이름...], texts => [글...], final_text => 마지막 도구 호출 뒤의 글 }
sub current_turn {
    my ($self) = @_;
    my $turn = { tools => [], texts => [], final_text => '' };
    my $path = $self->{path};
    return $turn unless $path && -f $path;
    my $size = -s $path;
    open my $fh, '<:raw', $path or return $turn;
    my $back = $size < $self->{tail} ? $size : $self->{tail};
    seek $fh, $size - $back, 0;
    my $buf = do { local $/; <$fh> };
    close $fh;

    my $json = JSON::PP->new->utf8;
    my @entries;
    for my $line (reverse split /\n/, $buf) {
        my $e = eval { $json->decode($line) } or next;
        next if $e->{isSidechain};
        my $type = $e->{type} // '';
        if ($type eq 'user') {
            last if _is_prompt($e);
            next;
        }
        unshift @entries, $e if $type eq 'assistant';
    }

    my @final;
    for my $e (@entries) {
        my $c = ref $e->{message} eq 'HASH' ? $e->{message}{content} : undef;
        next unless ref $c eq 'ARRAY';
        for my $b (@$c) {
            next unless ref $b eq 'HASH';
            if (($b->{type} // '') eq 'tool_use') {
                push @{ $turn->{tools} }, $b->{name} // '';
                @final = ();
            }
            elsif (($b->{type} // '') eq 'text' && defined $b->{text}) {
                push @{ $turn->{texts} }, $b->{text};
                push @final, $b->{text};
            }
        }
    }
    $turn->{final_text} = join "\n", @final;
    return $turn;
}

# 사용자가 직접 보낸 요청인지 판단합니다 (도구 결과나 메타 메시지는 제외).
sub _is_prompt {
    my ($e) = @_;
    return 0 if $e->{isMeta};
    my $c = ref $e->{message} eq 'HASH' ? $e->{message}{content} : undef;
    return 1 if defined $c && !ref $c;
    return 0 unless ref $c eq 'ARRAY';
    return 0 if grep { ref $_ eq 'HASH' && ($_->{type} // '') eq 'tool_result' } @$c;
    return 1;
}

1;
