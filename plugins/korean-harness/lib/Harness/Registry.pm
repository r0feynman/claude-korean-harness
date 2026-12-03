package Harness::Registry;
# etc/modules.conf에 적힌 모듈을 불러옵니다. 모듈을 끄거나 켜려면 이 파일의 줄만 고치면 됩니다.
# 환경 변수 CLAUDE_HARNESS_DISABLE=DevFlow,AskDecision 처럼 일부만 끌 수도 있습니다.
#
# 줄 형식: <모듈 이름> [이벤트,이벤트,...]
#   이벤트를 적어 두면 그 이벤트가 아닐 때는 모듈 파일을 아예 불러오지 않습니다.
#   MessageDisplay처럼 자주 실행되는 이벤트를 빠르게 처리하기 위한 것입니다.
#   적지 않으면 모듈을 불러와 events()로 판단합니다.
use strict;
use warnings;

sub new {
    my ($class, %a) = @_;
    return bless { root => $a{root}, log => $a{log}, modules => {} }, $class;
}

# 돌려주는 값: ([이름, 이벤트 목록 또는 undef], ...)
sub entries {
    my ($self) = @_;
    my $conf = "$self->{root}/etc/modules.conf";
    open my $fh, '<', $conf or return ();
    my %off = map { $_ => 1 } grep { length } split /\s*,\s*/, ($ENV{CLAUDE_HARNESS_DISABLE} // '');
    my @list;
    while (my $line = <$fh>) {
        $line =~ s/#.*//;
        $line =~ s/^\s+|\s+$//g;
        next unless $line =~ /^([A-Za-z][A-Za-z0-9:]*)(?:\s+([A-Za-z,\s]+))?$/;
        my ($name, $events) = ($1, $2);
        next if $off{$name};
        push @list, [ $name, defined $events ? [ grep { length } split /[\s,]+/, $events ] : undef ];
    }
    return @list;
}

sub module_names { map { $_->[0] } $_[0]->entries }

sub load {
    my ($self, $name) = @_;
    return $self->{modules}{$name} if exists $self->{modules}{$name};
    my $class = "Harness::Module::$name";
    my $obj = eval {
        (my $file = "$class.pm") =~ s{::}{/}g;
        require $file;
        $class->new(root => $self->{root});
    };
    $self->{log}->error($name, 'load', $@) if !$obj && $self->{log};
    return $self->{modules}{$name} = $obj;
}

sub modules { my ($self) = @_; grep { $_ } map { $self->load($_->[0]) } $self->entries }

sub modules_for {
    my ($self, $event) = @_;
    my @mods;
    for my $e ($self->entries) {
        my ($name, $events) = @$e;
        next if $events && !grep { $_ eq $event } @$events;
        my $m = $self->load($name) or next;
        push @mods, $m if $m->handles($event);
    }
    return @mods;
}

1;
