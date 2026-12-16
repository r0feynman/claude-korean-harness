package Harness::Module::ContextSteward;
# 컨텍스트가 길어져도 작업 맥락을 잃지 않게 돕는 모듈입니다. 기존 context-steward.pl을 옮겼습니다.
#   UserPromptSubmit: 사용량이 50% 이상이고 새 구간(50/60/70/80/90%)에 들어서면,
#                     작업 단계가 끝난 지점에서 작업 일지를 갱신하고 압축이나 새 세션을 권하라는 지침을 넣습니다.
#   PreCompact: 압축 요약에 반드시 남길 항목을 지시합니다.
#   SessionStart: 압축 직후에는 가장 최근 작업 일지(WORKLOG.md)를 다시 넣고,
#                 새 세션(startup, clear)에서는 최근 작업 일지가 있다는 사실만 한 줄로 알립니다.
# 설정 (환경 변수, 기존과 같음)
#   CLAUDE_CONTEXT_WINDOW=1000000   컨텍스트 창 크기를 직접 지정합니다.
#   CLAUDE_CONTEXT_SOFT_PCT=50      안내를 시작할 사용률(%)입니다.
#   CLAUDE_CONTEXT_HOOK_OFF=1       모두 끕니다.
# 마지막으로 안내한 구간은 이 모듈의 상태 칸(band)에 둡니다. 압축하면 지워서 다시 50%부터 안내합니다.
# 사용량 읽기는 Usage, 창 크기 추정은 Window, 작업 일지 찾기는 Worklog가 맡습니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::Module';
use Harness::ContextSteward::Usage;
use Harness::ContextSteward::Window;
use Harness::ContextSteward::Worklog;

use constant COMPACT_DAYS   => 7;      # 압축 직후 다시 넣을 일지의 최대 나이(일)
use constant NEW_DAYS       => 3;      # 새 세션에서 알릴 일지의 최대 나이(일)
use constant COMPACT_LINES  => 150;    # 압축 직후 다시 넣을 일지 줄 수

sub events { qw(UserPromptSubmit PreCompact SessionStart) }

sub off { $ENV{CLAUDE_CONTEXT_HOOK_OFF} ? 1 : 0 }
sub soft_pct { ($ENV{CLAUDE_CONTEXT_SOFT_PCT} // '') =~ /^(\d+)$/ ? $1 : 50 }

# 작업 일지를 찾을 작업 폴더입니다.
sub work_root { my ($self, $ctx) = @_; $ENV{CLAUDE_PROJECT_DIR} || $ctx->cwd }

# Result는 안내문 끝에 줄바꿈을 하나 붙여 내보내므로, 기존 출력의 마지막 줄바꿈 하나를 떼어서 넘깁니다.
sub respond {
    my ($self, $text) = @_;
    $text =~ s/\n\z//;
    return $self->result->add_context($text);
}

# ---- UserPromptSubmit ----
sub on_user_prompt_submit {
    my ($self, $ctx, $state) = @_;
    return undef if $self->off;
    my ($used, $model) = Harness::ContextSteward::Usage->new(path => $ctx->transcript_path)->last_turn;
    return undef unless $used;
    my $win = Harness::ContextSteward::Window->new->size($model, $used);
    my $pct = int($used * 100 / $win);
    return undef if $pct < $self->soft_pct;

    # 같은 구간에서는 한 번만 안내합니다 (50, 60, 70, 80, 90%).
    my $band = int($pct / 10) * 10;
    my $last = ($state->get('band') // 0) + 0;
    return undef if $band <= $last;
    $state->set(band => $band);

    my $usedk = sprintf '%d만', int($used / 10000 + 0.5);
    my $wink  = sprintf '%d만', int($win / 10000 + 0.5);
    my $urgent = $pct >= 80
        ? "\n- 기본 자동 압축이 가까워졌습니다. 이번 요청 안에서 단계가 끝나는 지점이 오면 작업 일지를 꼭 먼저 갱신합니다."
        : '';
    return $self->respond(<<"EOF");
[컨텍스트 관리] 현재 컨텍스트를 약 ${pct}% 쓰고 있습니다 (${usedk} / ${wink} 토큰).
- 이번 요청을 처리한 뒤, 지금이 작업의 한 단계가 끝난 지점이면(테스트 통과, 커밋, 하위 작업 완료, 주제 전환) 다음을 합니다.
  1. 진행 중인 프로젝트 폴더의 WORKLOG.md를 갱신합니다: 목표, 내린 결정과 이유, 현재 상태, 바꾼 파일 경로, 다음 할 일, 남은 질문.
  2. 답변 끝에 한 문장으로 권합니다: 같은 작업을 이어가면 /compact, 다른 작업으로 넘어가면 새 세션.
- 작업 단계 중간이면 압축 이야기를 꺼내지 말고 하던 일을 계속합니다.
- 사용자가 압축이나 새 세션을 원하지 않는다고 했다면 다시 권하지 않습니다.${urgent}
EOF
}

# ---- PreCompact ----
sub on_pre_compact {
    my ($self, $ctx) = @_;
    return undef if $self->off;
    my $log = Harness::ContextSteward::Worklog->new(root => $self->work_root($ctx))->latest;
    my $logline = $log ? "\n작업 일지 파일: ${log} (요약에 이 경로를 적어 두세요.)" : '';
    return $self->respond(<<"EOF");
요약에는 다음을 반드시 남기세요. 이후 작업이 이 요약만 보고 이어집니다.
1. 사용자의 최종 목표와 지금 처리 중인 요청
2. 내린 결정과 그 이유, 사용자가 정한 선호와 규칙
3. 진행 상태: 끝난 것, 진행 중인 것, 남은 것
4. 만들거나 바꾼 파일의 전체 경로
5. 바로 다음에 할 구체적인 단계
6. 사용자의 답을 기다리는 질문
도구 출력 원문과 이미 끝난 탐색 과정은 짧게 줄여도 됩니다.${logline}
EOF
}

# ---- SessionStart ----
sub on_session_start {
    my ($self, $ctx, $state) = @_;
    return undef if $self->off;
    my $source  = $ctx->source;
    my $worklog = Harness::ContextSteward::Worklog->new(root => $self->work_root($ctx));

    if ($source eq 'compact') {
        $state->del('band');    # 압축 뒤에는 다시 50%부터 안내
        my $log = $worklog->latest(COMPACT_DAYS) or return undef;
        my ($skipped, @lines) = $worklog->tail($log, COMPACT_LINES);
        my $note = $skipped ? "(앞부분 ${skipped}줄 생략)\n" : '';
        return $self->respond("[컨텍스트 관리] 방금 컨텍스트를 압축했습니다. 아래 작업 일지로 맥락을 이어가세요.\n파일: ${log}\n${note}"
            . join('', @lines));
    }
    if ($source eq 'startup' || $source eq 'clear') {
        my $log = $worklog->latest(NEW_DAYS) or return undef;
        my @t = localtime((stat $log)[9]);
        my $when = sprintf '%d-%02d-%02d %02d:%02d', $t[5] + 1900, $t[4] + 1, @t[3, 2, 1];
        return $self->respond("[컨텍스트 관리] 최근 작업 일지가 있습니다: ${log} (마지막 수정 ${when}). 사용자가 이 작업을 이어가려 하면 먼저 이 파일을 읽으세요.\n");
    }
    return undef;
}

1;
