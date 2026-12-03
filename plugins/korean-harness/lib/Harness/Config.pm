package Harness::Config;
# "이름 = 값" 형식의 설정 파일을 읽습니다. 파일이 없거나 값이 없으면 기본값을 씁니다.
use strict;
use warnings;

sub new {
    my ($class, %a) = @_;
    my $self = bless { values => {} }, $class;
    if ($a{file} && open my $fh, '<:encoding(UTF-8)', $a{file}) {
        while (my $line = <$fh>) {
            $line =~ s/#.*//;
            next unless $line =~ /^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/;
            $self->{values}{$1} = $2;
        }
        close $fh;
    }
    return $self;
}

sub get {
    my ($self, $key, $default) = @_;
    my $v = $self->{values}{$key};
    return (defined $v && length $v) ? $v : $default;
}

1;
