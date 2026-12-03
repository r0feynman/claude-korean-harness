package Harness::Log;
# 모듈 오류를 파일에 남깁니다. 오류가 나도 Claude 작업은 막지 않고, 나중에 고칠 수 있도록 기록만 합니다.
use strict;
use warnings;
use File::Path qw(make_path);
use POSIX qw(strftime);
use Encode qw(encode_utf8 is_utf8);

sub new {
    my ($class, %a) = @_;
    return bless { dir => "$a{home}/.claude/harness/logs" }, $class;
}

sub error {
    my ($self, $who, $event, $msg) = @_;
    $msg //= '';
    $msg =~ s/\s+$//;
    make_path($self->{dir}) unless -d $self->{dir};
    open my $fh, '>>:raw', "$self->{dir}/errors.log" or return;
    my $line = sprintf "%s [%s] %s: %s\n", strftime('%Y-%m-%d %H:%M:%S', localtime), $event // '', $who // '', $msg;
    print {$fh} is_utf8($line) ? encode_utf8($line) : $line;
    close $fh;
}

1;
