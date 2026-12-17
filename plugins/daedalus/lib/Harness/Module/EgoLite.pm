package Harness::Module::EgoLite;
# 사용자가 ego lite를 원할 때만 쓰게 하고, 설치는 사용자 승인 한 번에 한 번만 허용하는 모듈입니다.
# 기본 브라우저는 그대로 앱 내장 브라우저입니다.
#
#   UserPromptSubmit: 프롬프트에 ego(대소문자 무시, 영문자와 숫자로 이어지지 않은 낱말) 또는 에고 라이트가 있으면
#                     상태 on=1을 저장합니다(세션 끝까지 유지). on이면 설치 상태(Harness::EgoLite::Env)에 맞는 안내를 넣습니다.
#   PreToolUse(Bash): 설치 명령은 승인(approved=1)이 없으면 막고, ego-browser 사용은 on이 아니면 막습니다.
#                     서브에이전트도 같은 세션 상태를 씁니다.
#   PostToolUse:      AskUserQuestion "ego lite 설치"에서 "설치"를 고르면 approved=1(그리고 on=1), 다른 답이면 승인을 지웁니다.
#                     설치 명령을 허용하는 순간 승인을 지우고, 실행된 뒤에도 지웁니다(승인 한 번에 설치 한 번).
#
# 상태 칸: on(켜짐), approved(설치 승인)
use strict;
use warnings;
use utf8;
use parent 'Harness::Module';
use Cwd ();
use File::Spec;
use Harness::EgoLite::Command;
use Harness::EgoLite::Env;

use constant HEADER     => 'ego lite 설치';
use constant OPT_YES    => '설치';
use constant OPT_NO     => '설치 안 함';
use constant KEYWORD_RE => qr/(?<![A-Za-z0-9])ego(?![A-Za-z0-9])|에고\s*라이트/i;

use constant RISKS =>
    '소스가 공개되지 않은 앱을 내려받아 /Applications에 설치합니다, '
    . 'macOS 격리 표시를 지워 첫 실행 경고가 뜨지 않습니다, '
    . '필요하면 관리자 암호(sudo)를 물을 수 있습니다, '
    . '앱에서 가져온 로그인을 에이전트가 모두 쓸 수 있으니 Chrome 데이터 가져오기는 건너뛰기를 권합니다';

use constant USE_BLOCK => '사용자가 ego lite를 요청하지 않았습니다. 브라우저 작업은 앱 내장 브라우저로 합니다.';

sub init {
    my ($self) = @_;
    $self->{command} = Harness::EgoLite::Command->new;
}

sub events { qw(UserPromptSubmit PreToolUse PostToolUse) }

# 설치 상태를 살펴보는 객체입니다. env_args를 주면 그 값을 씁니다.
# 테스트는 Kernel을 거쳐 생성자 인자를 줄 수 없으므로, 아래 환경 변수로도 바꿔 끼울 수 있습니다(테스트용).
#   DAEDALUS_EGO_OS, DAEDALUS_EGO_HOME, DAEDALUS_EGO_PATH, DAEDALUS_EGO_APP_DIRS(콜론으로 나눔)
sub env {
    my ($self) = @_;
    return Harness::EgoLite::Env->new($self->_env_args);
}

sub _env_args {
    my ($self) = @_;
    my %a = %{ $self->{env_args} // {} };
    $a{os}   //= $ENV{DAEDALUS_EGO_OS}   if defined $ENV{DAEDALUS_EGO_OS};
    $a{home} //= $ENV{DAEDALUS_EGO_HOME} if defined $ENV{DAEDALUS_EGO_HOME};
    $a{path} //= $ENV{DAEDALUS_EGO_PATH} if defined $ENV{DAEDALUS_EGO_PATH};
    $a{app_dirs} //= [ grep { length } split /:/, $ENV{DAEDALUS_EGO_APP_DIRS} ] if defined $ENV{DAEDALUS_EGO_APP_DIRS};
    return %a;
}

# 안내에 쓸 CLI 이름입니다. CLI가 PATH 안 폴더에 있으면 이름만, 아니면(~/.local/bin 등) 전체 경로를 씁니다.
# 경로에 공백이 있으면 큰따옴표로 감쌉니다.
sub cli_word {
    my ($self, $env) = @_;
    my $cli = $env->cli_path // return 'ego-browser';
    my %a = $self->_env_args;
    my @dirs = grep { $_ ne '' } split /:/, ($a{path} // $ENV{PATH} // '');
    (my $dir = $cli) =~ s{/[^/]*\z}{};
    return 'ego-browser' if grep { $_ eq $dir } @dirs;
    return $cli =~ /\s/ ? qq{"$cli"} : $cli;
}

# Claude에게 보여 줄 설치 명령입니다. 하네스 루트의 정규화된 절대 경로이고, 공백이 있으면 큰따옴표로 감쌉니다.
sub install_command {
    my ($self) = @_;
    my $root = $self->{root} // '.';
    my $abs  = Cwd::abs_path($root) // File::Spec->rel2abs($root);
    my $path = "$abs/bin/ego-lite-install";
    $path = qq{"$path"} if $path =~ /\s/;
    return "`$path`";
}

sub ask_guide {
    my ($self) = @_;
    my $cmd = $self->install_command;
    return 'AskUserQuestion으로 먼저 묻습니다. header는 `' . HEADER . '`, 선택지는 `' . OPT_YES . '`와 `' . OPT_NO . '`이고, '
        . '질문에 위험을 적습니다: ' . RISKS . '. '
        . '사용자가 `' . OPT_YES . "`를 고르면 $cmd 를 실행합니다. "
        . 'dev-flow 계획이나 구현 단계라서 설치가 막히면 흐름이 끝난 뒤 설치합니다. '
        . '사용자가 `' . OPT_NO . '`을 고르면 앱 내장 브라우저를 씁니다.';
}

sub guide {
    my ($self, $status, $cli) = @_;
    $cli //= 'ego-browser';
    return '[ego lite] 사용자가 ego lite를 쓰기로 했습니다. 브라우저 작업은 ego lite로 합니다. '
        . "먼저 `$cli skill`로 사용법을 읽고, 작업은 따옴표 붙은 heredoc으로 실행합니다: "
        . "첫 줄 `$cli nodejs <<'JS'`, 본문, 마지막 줄 `JS`. "
        . '태그는 반드시 따옴표로 감싸고(<<JS는 안 됨), 본문에는 JS만 있는 줄을 넣지 않습니다. '
        . '구매, 게시, 전송, 양식 제출은 사용자에게 먼저 확인합니다. '
        . 'dev-flow에서 ego 명령은 작업으로 칩니다: 대기 상태에서는 먼저 `: dev-flow task`를 보내고, 구현 단계에서는 서브에이전트만 실행합니다.'
        if $status eq 'ready';
    return '[ego lite] 사용자가 ego lite를 쓰려고 하지만 이 컴퓨터에 설치되어 있지 않습니다. ' . $self->ask_guide
        if $status eq 'missing';
    return '[ego lite] ego lite 앱은 설치됐지만 첫 설정이 끝나지 않았습니다. '
        . '사용자에게 앱에서 첫 설정을 마쳐 달라고 안내하고(Chrome 데이터 가져오기는 건너뛰기 권장), 그동안은 앱 내장 브라우저를 씁니다.'
        if $status eq 'onboarding';
    return '[ego lite] 이 컴퓨터에서는 ego lite 자동 설치를 지원하지 않습니다(macOS만). 앱 내장 브라우저를 씁니다.';
}

sub on_user_prompt_submit {
    my ($self, $ctx, $state) = @_;
    $state->set(on => 1) if $ctx->prompt =~ KEYWORD_RE;
    return undef unless $state->get('on');
    my $env = $self->env;
    return $self->result->add_context($self->guide($env->status, $self->cli_word($env)));
}

sub on_pre_tool_use {
    my ($self, $ctx, $state) = @_;
    return undef unless $ctx->tool_name eq 'Bash';
    my $kind = $self->{command}->kind($ctx->bash_command) // return undef;
    if ($kind eq 'install') {
        return $self->result->block('[ego lite] 사용자 승인 없이 ego lite를 설치할 수 없습니다. ' . $self->ask_guide)
            unless $state->get('approved');
        $state->del('approved');   # 허용하는 순간 승인을 지웁니다(실패나 거절에도 다시 승인 필요)
        return undef;
    }
    if ($kind eq 'use' && !$state->get('on')) {
        return $self->result->block(USE_BLOCK);
    }
    return undef;
}

sub on_post_tool_use {
    my ($self, $ctx, $state) = @_;
    if ($ctx->tool_name eq 'AskUserQuestion') {
        for my $q ($ctx->answered_questions) {
            (my $h = $q->{header}) =~ s/^\s+|\s+$//g;
            next unless $h eq HEADER;
            if (_is_yes($q->{answer})) { $state->set(approved => 1, on => 1) }
            else                       { $state->del('approved') }
        }
        return undef;
    }
    if ($ctx->tool_name eq 'Bash') {
        my $kind = $self->{command}->kind($ctx->bash_command);
        $state->del('approved') if defined $kind && $kind eq 'install';
    }
    return undef;
}

# 답이 "설치"인지 봅니다. 앞뒤 공백과 끝의 "(추천)"은 무시합니다.
sub _is_yes {
    my ($answer) = @_;
    return 0 unless defined $answer && !ref $answer;
    (my $a = $answer) =~ s/^\s+|\s+$//g;
    $a =~ s/\s*\(추천\)$//;
    return $a eq OPT_YES ? 1 : 0;
}

1;
