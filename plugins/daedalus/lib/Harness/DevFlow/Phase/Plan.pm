package Harness::DevFlow::Phase::Plan;
# 구현 계획 단계: 인터뷰로 정한 요구사항을 테스트할 수 있는 가장 작은 작업 단위로 나눈 계획서를 씁니다.
#   plan 신호: 계획서를 읽어 PlanFile로 검사합니다. 통과하면 상태의 plan 칸에 내용의 MD5와 함께 저장하고 진행 순서를 알려 줍니다.
#              검사에 실패하거나 파일을 읽지 못하면 저장된 계획을 지웁니다.
#   "계획 승인" 질문의 답이 "승인" 또는 "승인 (추천)"과 정확히 같고(앞뒤 공백 무시), 계획서가 검사 뒤에 바뀌지 않았으면
#   구현 단계(implement)로 넘어갑니다. 승인이 아닌 답을 받으면 저장된 계획을 지웁니다.
#   메인 세션과 서브에이전트 모두 MainPolicy가 허용한 경로(기본 *.md)와 Bash만 쓸 수 있고, 쓰기 에이전트는 부를 수 없습니다.
#   계획서 폴더를 만드는 `mkdir -p <폴더>`는 대상이 모두 docs 아래이거나 main_allow 경로의 폴더 부분일 때만 허용합니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);
use Harness::DevFlow::PlanFile;
use Harness::DevFlow::MainPolicy;
use Digest::MD5 qw(md5_hex);
use Encode qw(encode_utf8);

# 설정에 main_allow가 없을 때 쓰는 기본값입니다. etc/dev-flow.conf의 기본값과 같아야 합니다.
use constant MAIN_ALLOW => '*.md';

sub name    { 'plan' }
sub signals { qw(plan) }

sub init {
    my ($self) = @_;
    $self->{planfile} = Harness::DevFlow::PlanFile->new;
    my $cfg = Harness::DevFlow::Phase::Plan::Defaults->new($self->config, main_allow => MAIN_ALLOW);
    $self->{policy}   = Harness::DevFlow::MainPolicy->new(config => $cfg, bash => $self->{bash});
}

sub policy { $_[0]{policy} }

sub rules {
    my ($self) = @_;
    my ($h, $y, $n, $mark) = (PLAN_HEADER, PLAN_YES, PLAN_NO, RECOMMEND_MARK);
    return <<"EOF";
이 단계에서 구현 계획서를 씁니다.
1. 계획서를 `docs/plans/<날짜>-<짧은 제목>.md`에 씁니다.
2. 작업 단위 표를 둡니다. 표 머리는 `| 단위 | 종류 | 선행 | 파일 | 테스트 |`입니다.
   - 단위 이름은 영문자로 시작합니다(예: U1). 종류는 코드, 문서, 설정 중 하나입니다.
   - 선행이 없으면 `-`를 적습니다. 파일과 선행이 여러 개면 쉼표로 나눕니다. 코드 단위에는 파일과 테스트 명령이 꼭 있어야 합니다.
3. `전체 테스트: \`명령\`` 줄을 둡니다.
4. 작업 단위는 테스트할 수 있는 가장 작은 단위로 쪼갭니다.
5. 선행으로 직렬과 병렬을 표시합니다. 선행 관계로 이어지지 않는 단위끼리는 같은 파일을 고치면 안 됩니다.
6. 테스트 환경이 없는 프로젝트는 첫 단위로 테스트 환경을 만듭니다.
7. 다 쓰면 Bash로 `: dev-flow plan <경로>`를 실행합니다. 훅이 계획서를 검사해 결과를 알려 줍니다.
8. 검사를 통과하면 사용자에게 진행 순서를 쉬운 말로 요약한 표를 보여 주고, AskUserQuestion header "$h"으로 묻습니다. 선택지는 "$y $mark"와 "$n"입니다.
   검사 뒤에 계획서를 고쳤다면 승인받기 전에 다시 `: dev-flow plan <경로>`로 검사받습니다.
9. 계획 단계에서는 계획서와 문서만 고칠 수 있고, 구현 에이전트(쓰기 에이전트)는 부를 수 없습니다. 서브에이전트도 같습니다.
   계획서 폴더가 없으면 `mkdir -p docs/plans`로 만듭니다.
EOF
}

sub status_line {
    my ($self, $state) = @_;
    my $p = $state->get('plan');
    return '계획서 검사 전' unless ref $p eq 'HASH';
    return "계획서 $p->{path} 검사 통과, 단위 " . scalar(@{ $p->{units} // [] }) . '개, ' . ($p->{approved} ? '승인됨' : '승인 대기');
}

sub guidance {
    my ($self, $ctx, $state) = @_;
    return "[dev-flow] 지금은 구현 계획 단계입니다. 요구사항: " . $self->title_of($state)
        . "\n현재 상태: " . $self->status_line($state) . "\n" . $self->rules;
}

# ---- 도구 실행 전 ----
sub before_tool {
    my ($self, $ctx, $state, $flow) = @_;
    return undef unless $self->is_mutating($ctx);
    my $t = $ctx->tool_name;
    if ($t eq 'Agent' || $t eq 'Task') {
        return $self->result->block("[dev-flow] 계획 단계라서 쓰기 에이전트를 막았습니다. 구현은 계획을 승인받은 뒤 구현 단계에서 맡깁니다. "
            . "조사는 읽기 전용 에이전트(Explore, Plan)로 할 수 있습니다.");
    }
    return undef if $t eq 'Bash' && $self->mkdir_allowed($ctx->cwd, $ctx->bash_command);
    my ($ok, $why) = $self->policy->check($ctx);
    return undef if $ok;
    return $self->result->block("[dev-flow] 계획 단계라서 막았습니다. $why 계획 단계에서는 계획서와 문서만 고칠 수 있습니다.");
}

# 서브에이전트(조사용으로 부른 읽기 전용 에이전트 등)도 메인 세션과 같은 기준으로 판정합니다.
sub before_subagent_tool { my $self = shift; $self->before_tool(@_) }

# `mkdir -p <폴더...>`가 계획서 폴더를 만드는 명령인지 봅니다. 다른 옵션, 따옴표, 셸 문법이 있으면 거짓입니다.
# 대상은 모두 docs 또는 docs/ 아래이거나, main_allow 항목의 폴더 부분이어야 합니다.
sub mkdir_allowed {
    my ($self, $cwd, $cmd) = @_;
    return 0 unless defined $cmd && $cmd =~ m{^\s*mkdir\s+-p((?:\s+[A-Za-z0-9._/-]+)+)\s*$};
    my @dirs = grep { length } split /\s+/, $1;
    for my $d (@dirs) {
        my $rel = _relative_dir($cwd, $d) // return 0;
        return 0 unless $self->_mkdir_target_ok($rel);
    }
    return 1;
}

sub _mkdir_target_ok {
    my ($self, $rel) = @_;
    return 1 if $rel eq 'docs' || index($rel, 'docs/') == 0;
    for my $item ($self->policy->allow_list) {
        if ($item =~ m{^(.+)/$}) { return 1 if $rel eq $1 || index($rel, "$1/") == 0 }
        elsif ($item =~ m{^(.+)/[^/]+$}) { return 1 if $rel eq $1 }
    }
    return 0;
}

# 폴더 경로를 cwd 기준 상대 경로로 바꿉니다(앞의 ./와 끝의 /는 뗍니다). cwd 바깥이나 ".."이 있으면 undef입니다.
sub _relative_dir {
    my ($cwd, $d) = @_;
    return undef if grep { $_ eq '..' } split m{/+}, $d;
    if ($d =~ m{^/}) {
        return undef unless defined $cwd && length $cwd;
        (my $base = $cwd) =~ s{/+$}{};
        return undef unless index($d, "$base/") == 0;
        $d = substr $d, length("$base/");
    }
    $d =~ s{^(?:\./+)+}{};
    $d =~ s{/+$}{};
    $d =~ s{/+}{/}g;
    return length $d && $d ne '.' ? $d : undef;
}

# ---- 신호 ----
sub signal {
    my ($self, $ctx, $state, $flow, $act, $arg) = @_;
    return undef unless $act eq 'plan';
    my $r = $self->result;
    my $path = $self->resolve($ctx, $arg);
    return $r->add_context("[dev-flow] 계획서 경로가 없습니다. `: dev-flow plan <경로>`로 보냅니다.") unless defined $path;

    my ($text, $why) = _read($path);
    if (!defined $text) {
        $state->del('plan');
        return $r->add_context("[dev-flow] 계획서를 읽지 못했습니다: $path ($why)");
    }
    my ($plan, @err) = $self->{planfile}->parse($text);
    if (@err) {
        $state->del('plan');
        return $r->add_context("[dev-flow] 계획서 검사에서 고칠 점이 있습니다. 고친 뒤 다시 `: dev-flow plan $arg`를 실행합니다.\n"
            . join "\n", map { "- $_" } @err);
    }

    $state->set(plan => { path => $path, units => $plan->{units}, full_test => $plan->{full_test},
        base => $plan->{base}, md5 => _md5($text), approved => 0 });
    my ($h, $y, $n, $mark) = (PLAN_HEADER, PLAN_YES, PLAN_NO, RECOMMEND_MARK);
    return $r->add_context("[dev-flow] 계획서가 검사를 통과했습니다: $path\n진행 순서:\n"
        . $self->order_text($plan)
        . "\n전체 테스트: $plan->{full_test}\n"
        . "사용자에게 진행 순서를 쉬운 말로 요약한 표를 보여 주고, AskUserQuestion header \"$h\"으로 묻습니다. 선택지는 \"$y $mark\"와 \"$n\"입니다.");
}

# 진행 순서: 선행 깊이마다 한 줄. 같은 줄의 단위는 동시에 진행할 수 있습니다.
sub order_text {
    my ($self, $plan) = @_;
    my $waves = $self->{planfile}->waves($plan);
    my $i = 0;
    return join "\n", map { ++$i . '. ' . join(', ', @$_) . (@$_ > 1 ? ' (동시에 진행)' : '') } @$waves;
}

# 승인 답: "승인" 또는 "승인 (추천)"과 정확히 같아야 합니다(앞뒤 공백 무시). "승인 전에 ..." 같은 답은 승인이 아닙니다.
sub is_approval {
    my ($self, $answer) = @_;
    (my $a = $answer // '') =~ s/^\s+|\s+$//g;
    return ($a eq PLAN_YES || $a eq PLAN_YES . ' ' . RECOMMEND_MARK) ? 1 : 0;
}

sub resolve {
    my ($self, $ctx, $arg) = @_;
    return undef unless defined $arg && length $arg;
    return $arg if $arg =~ m{^/};
    my $cwd = $ctx->cwd;
    return (defined $cwd && length $cwd) ? "$cwd/$arg" : $arg;
}

sub _md5 { md5_hex(encode_utf8($_[0])) }

sub _read {
    my ($path) = @_;
    open my $fh, '<:encoding(UTF-8)', $path or return (undef, "$!");
    local $/;
    my $text = <$fh>;
    close $fh;
    return ($text // '');
}

# ---- 답을 받은 뒤 ----
sub after_question {
    my ($self, $ctx, $state, $flow) = @_;
    my ($q) = grep { $_->{header} eq PLAN_HEADER } $ctx->answered_questions;
    return undef unless $q;
    my $answer = $q->{answer} // '';
    my $r = $self->result;
    my $plan = $state->get('plan');
    if (!$self->is_approval($answer)) {
        $state->del('plan');
        return $r->add_context("[dev-flow] 사용자가 계획에 고칠 부분이 있다고 답했습니다 (답: $answer). "
            . "답을 반영해 계획서를 고치고 다시 `: dev-flow plan <경로>`를 실행한 뒤, header \"" . PLAN_HEADER . "\"으로 다시 묻습니다.");
    }
    if (ref $plan ne 'HASH') {
        return $r->add_context("[dev-flow] 검사를 통과한 계획서가 없어 구현 단계로 넘어가지 않았습니다. "
            . "먼저 Bash로 `: dev-flow plan <경로>`를 실행해 계획서를 검사받은 뒤 다시 승인받습니다.");
    }
    my ($now) = _read($plan->{path});
    if (!defined $now || !defined $plan->{md5} || _md5($now) ne $plan->{md5}) {
        return $r->add_context("[dev-flow] 계획서가 검사 뒤에 바뀌었습니다. `: dev-flow plan $plan->{path}`로 다시 검사받습니다. "
            . "검사를 통과하면 header \"" . PLAN_HEADER . "\"으로 다시 승인받습니다.");
    }
    $state->set(plan => { %$plan, approved => 1 });
    $flow->go($state, 'implement');
    my $next = $flow->{phases}{implement};
    my $text = "[dev-flow] 사용자가 계획을 승인했습니다. 구현 단계로 넘어갑니다.";
    my $g = $next ? $next->guidance($ctx, $state) : undef;    # 구현 단계가 아직 없으면 붙이지 않습니다.
    $text .= "\n$g" if defined $g && length $g;
    return $r->add_context($text);
}

1;

# 설정에서 몇 가지 키의 기본값만 바꿔 읽습니다. 설정 파일에 값이 있으면 그 값을 씁니다.
package Harness::DevFlow::Phase::Plan::Defaults;
sub new { my ($class, $base, %def) = @_; bless { base => $base, def => \%def }, $class }
sub get {
    my ($self, $key, $default) = @_;
    return $self->{base}->get($key, exists $self->{def}{$key} ? $self->{def}{$key} : $default);
}

1;
