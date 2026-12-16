package Harness::DevFlow::Phase::Plan;
# 구현 계획 단계: 인터뷰로 정한 요구사항을 테스트할 수 있는 가장 작은 작업 단위로 나눈 계획서를 씁니다.
#   plan 신호: 계획서를 읽어 PlanFile로 검사합니다. 통과하면 상태의 plan 칸에 저장하고 진행 순서를 알려 줍니다.
#   "계획 승인" 질문에서 사용자가 "승인"을 고르면 구현 단계(implement)로 넘어갑니다.
#   메인 세션은 MainPolicy가 허용한 경로(계획서와 문서)와 Bash만 쓸 수 있고, 쓰기 에이전트는 부를 수 없습니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);
use Harness::DevFlow::PlanFile;
use Harness::DevFlow::MainPolicy;

sub name    { 'plan' }
sub signals { qw(plan) }

sub init {
    my ($self) = @_;
    $self->{planfile} = Harness::DevFlow::PlanFile->new;
    $self->{policy}   = Harness::DevFlow::MainPolicy->new(config => $self->config, bash => $self->{bash});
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
9. 계획 단계에서는 계획서와 문서만 고칠 수 있고, 구현 에이전트(쓰기 에이전트)는 부를 수 없습니다.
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
    my ($ok, $why) = $self->policy->check($ctx);
    return undef if $ok;
    return $self->result->block("[dev-flow] 계획 단계라서 막았습니다. $why 계획 단계에서는 계획서와 문서만 고칠 수 있습니다.");
}

# ---- 신호 ----
sub signal {
    my ($self, $ctx, $state, $flow, $act, $arg) = @_;
    return undef unless $act eq 'plan';
    my $r = $self->result;
    my $path = $self->resolve($ctx, $arg);
    return $r->add_context("[dev-flow] 계획서 경로가 없습니다. `: dev-flow plan <경로>`로 보냅니다.") unless defined $path;

    my ($text, $why) = _read($path);
    return $r->add_context("[dev-flow] 계획서를 읽지 못했습니다: $path ($why)") unless defined $text;
    my ($plan, @err) = $self->{planfile}->parse($text);
    return $r->add_context("[dev-flow] 계획서 검사에서 고칠 점이 있습니다. 고친 뒤 다시 `: dev-flow plan $arg`를 실행합니다.\n"
        . join "\n", map { "- $_" } @err) if @err;

    $state->set(plan => { path => $path, units => $plan->{units}, full_test => $plan->{full_test}, approved => 0 });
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

sub resolve {
    my ($self, $ctx, $arg) = @_;
    return undef unless defined $arg && length $arg;
    return $arg if $arg =~ m{^/};
    my $cwd = $ctx->cwd;
    return (defined $cwd && length $cwd) ? "$cwd/$arg" : $arg;
}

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
    if (index($answer, PLAN_YES) != 0) {
        return $r->add_context("[dev-flow] 사용자가 계획에 고칠 부분이 있다고 답했습니다 (답: $answer). "
            . "답을 반영해 계획서를 고치고 다시 `: dev-flow plan <경로>`를 실행한 뒤, header \"" . PLAN_HEADER . "\"으로 다시 묻습니다.");
    }
    if (ref $plan ne 'HASH') {
        return $r->add_context("[dev-flow] 검사를 통과한 계획서가 없어 구현 단계로 넘어가지 않았습니다. "
            . "먼저 Bash로 `: dev-flow plan <경로>`를 실행해 계획서를 검사받은 뒤 다시 승인받습니다.");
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
