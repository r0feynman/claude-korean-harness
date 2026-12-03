package Harness::Registry;
# etc/modules.conf에 적힌 모듈을 불러옵니다. 모듈을 끄거나 켜려면 이 파일의 줄만 고치면 됩니다.
# 환경 변수 CLAUDE_HARNESS_DISABLE=DevFlow,AskDecision 처럼 일부만 끌 수도 있습니다.
use strict;
use warnings;

sub new {
    my ($class, %a) = @_;
    return bless { root => $a{root}, log => $a{log}, modules => undef }, $class;
}

sub module_names {
    my ($self) = @_;
    my $conf = "$self->{root}/etc/modules.conf";
    open my $fh, '<', $conf or return ();
    my %off = map { $_ => 1 } grep { length } split /\s*,\s*/, ($ENV{CLAUDE_HARNESS_DISABLE} // '');
    my @names;
    while (my $line = <$fh>) {
        $line =~ s/#.*//;
        $line =~ s/^\s+|\s+$//g;
        next unless $line =~ /^[A-Za-z][A-Za-z0-9:]*$/;
        push @names, $line unless $off{$line};
    }
    return @names;
}

sub modules {
    my ($self) = @_;
    return @{ $self->{modules} } if $self->{modules};
    my @mods;
    for my $name ($self->module_names) {
        my $class = "Harness::Module::$name";
        my $obj = eval {
            (my $file = "$class.pm") =~ s{::}{/}g;
            require $file;
            $class->new(root => $self->{root});
        };
        if ($obj) { push @mods, $obj }
        elsif ($self->{log}) { $self->{log}->error($name, 'load', $@) }
    }
    $self->{modules} = \@mods;
    return @mods;
}

sub modules_for {
    my ($self, $event) = @_;
    return grep { $_->handles($event) } $self->modules;
}

1;
