package Harness::DevFlow::Phase::Interview;
# 인터뷰 단계: 분류표로 빈칸을 찾고, 모호 지점마다 질문할지 가정할지 정해 모호도를 낮춥니다.
#   table 신호: 분류표를 기록하고 모호도를 계산합니다 (Clarity).
#   point 신호: 모호 지점을 기록하고 질문할지 가정할지 판정합니다 (Point).
#   인터뷰 종료 조건: 분류표가 있고, 가정을 모두 확인받았고, 모호도가 기준 이하일 것.
#   모호도가 기준을 넘으면 사용자가 "모호한 채로 마치기"를 직접 골랐을 때만 끝납니다.
#   인터뷰를 마치면 구현 계획 단계(plan)로 넘어갑니다. 인터뷰 기록은 상태에 남깁니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);
use Harness::DevFlow::QuestionCheck;
use Harness::DevFlow::Clarity;
use Harness::DevFlow::Point;

sub name    { 'interview' }
sub signals { qw(table point) }

sub init {
    my ($self) = @_;
    $self->{check}   = Harness::DevFlow::QuestionCheck->new;
    $self->{clarity} = Harness::DevFlow::Clarity->new;
    $self->{point}   = Harness::DevFlow::Point->new(ask_min => $self->ask_min);
}

sub ambiguity_max { $_[0]->config->get('ambiguity_max', 0.2) }
sub ask_min       { $_[0]->config->get('ask_min', 6) }
sub compare_min   { $_[0]->config->get('compare_min', 0.5) }

# ---- 인터뷰 상태 (세션 상태의 interview 칸) ----
sub data {
    my ($self, $state) = @_;
    my $d = $state->get('interview');
    return ref $d eq 'HASH' ? { %$d } : { points => [], assume_confirmed => 0 };
}
sub save { my ($self, $state, $d) = @_; $state->set(interview => $d) }

sub assumptions { my ($self, $d) = @_; grep { $_->{decision} eq 'assume' } @{ $d->{points} // [] } }
sub unconfirmed { my ($self, $d) = @_; my $n = () = $self->assumptions($d); $n - ($d->{assume_confirmed} // 0) }
sub ambiguity   { my ($self, $d) = @_; $d->{table} ? $self->{clarity}->ambiguity($d->{table}) : undef }

# 인터뷰를 마칠 수 없는 이유 목록 (비어 있으면 마칠 수 있음)
sub end_blockers {
    my ($self, $d, %o) = @_;
    my @b;
    push @b, '분류표를 아직 기록하지 않았습니다. `: dev-flow table ...`로 먼저 기록합니다.' unless $d->{table};
    my $u = $self->unconfirmed($d);
    push @b, "확인받지 않은 가정이 ${u}개 있습니다. header \"" . ASSUME_HEADER . "\" 질문으로 먼저 확인받습니다." if $u > 0;
    my $a = $self->ambiguity($d);
    if (!$o{forced} && defined $a && $a > $self->ambiguity_max) {
        push @b, "모호도가 ${a}로 기준 " . $self->ambiguity_max . "를 넘습니다. 더 물어서 모호도를 낮추거나, 사용자에게 \""
            . END_FORCE . "\" 선택지를 주고 현재 모호도를 질문 문장에 적습니다.";
    }
    return @b;
}

sub rules {
    my ($self) = @_;
    my ($eh, $ey, $em, $ef, $ah, $ay, $mark) = (END_HEADER, END_YES, END_MORE, END_FORCE, ASSUME_HEADER, ASSUME_YES, RECOMMEND_MARK);
    my ($max, $ask, $cmp) = ($self->ambiguity_max, $self->ask_min, $self->compare_min);
    return <<"EOF";
이 단계에서 요구사항을 구체화하고 확정합니다. 목표, 범위, 하지 않을 것, 완료 기준을 중심으로 구체적으로 묻고, 동작, 예외, 제약, 기존코드는 빈칸이 없는지 함께 살핍니다.
1. 분류표를 기록합니다: `: dev-flow table 목표=명확 범위=일부 하지않을것=없음 동작=일부 예외=없음 제약=일부 완료기준=없음 기존코드=해당없음`
   - 값은 명확, 일부, 없음 중 하나입니다. 기존 코드를 고치는 작업이면 기존코드도 명확, 일부, 없음으로 매기고, 새로 만드는 작업이면 해당없음으로 둡니다.
   - 훅이 모호도를 계산해 알려 줍니다. 표와 모호도를 사용자에게 짧게 보여 줍니다. 첫 모호도가 ${cmp}를 넘으면 읽기 전용 에이전트(Plan) 2~3개에게 따로 해석을 쓰게 해 갈리는 지점을 찾습니다.
2. 빈칸(일부, 없음)에서 모호 지점을 찾아 기록합니다: `: dev-flow point "지점" 영향=1~3 불확실성=1~3 가정="Claude가 정한 답"`
   - 영향: 잘못 골랐을 때 다시 만드는 비용. 불확실성: 요청과 맥락만으로 답을 추론하기 어려운 정도.
   - 곱이 $ask 이상이면 질문하고, 미만이면 가정으로 기록합니다(가정= 필수).
3. 왜 정해야 하는지, 선택지마다 어떻게 되는지는 본문에 번호를 붙여 자세히 씁니다. 다만 질문 창이 열리면 본문이 보이지 않으므로, 질문 창만 보고도 고를 수 있게 질문 문장에 선택지별 결과를 한 줄씩 넣고 description도 한 줄로 씁니다. 한 번에 4개까지 묻고, 추천안을 첫 선택지에 두고 label 끝에 "$mark"을 붙입니다.
4. 답을 받으면 분류표를 다시 기록해 모호도를 갱신합니다.
5. 가정이 있으면 가정 내용을 본문에 번호를 붙여 모두 적고, header "$ah"으로 확인받습니다. 질문 창이 열리면 본문이 보이지 않으므로, 질문 문장에도 가정을 한 줄에 하나씩 `번호. 지점: 가정` 꼴로 모두 적습니다. 지점 이름 뒤에는 콜론(:)을 붙이고, 화살표나 줄표만 쓰면 훅이 막습니다. 선택지는 "${ay}요 $mark"와 "고칠 가정 있어요"입니다.
6. 모호도가 $max 이하이고 가정을 확인받았으면 header "$eh"로 묻습니다. 선택지는 "$ey $mark"와 "$em"입니다. 모호도가 ${max}를 넘는데 사용자가 끝내려 하면 "$ef" 선택지를 줍니다.
7. 사용자가 "$ey"를 고르기 전에는 파일 수정, 쓰기 에이전트 호출, 브랜치 생성이 막힙니다.
EOF
}

sub status_line {
    my ($self, $d) = @_;
    my $a = $self->ambiguity($d);
    my @p = @{ $d->{points} // [] };
    my $asks = grep { $_->{decision} eq 'ask' } @p;
    return sprintf "분류표 %s, 모호도 %s (기준 %s), 질문할 지점 %d개, 가정 %d개 중 확인 안 된 것 %d개",
        $d->{table} ? '기록됨' : '없음', defined $a ? $a : '-', $self->ambiguity_max,
        $asks, scalar(@p) - $asks, $self->unconfirmed($d);
}

sub guidance {
    my ($self, $ctx, $state) = @_;
    my $d = $self->data($state);
    return "[dev-flow] 지금은 인터뷰 단계입니다. 요구사항: " . $self->title_of($state) . "\n현재 상태: "
        . $self->status_line($d) . "\n" . $self->rules;
}

# ---- 신호 ----
sub signal {
    my ($self, $ctx, $state, $flow, $act, $arg) = @_;
    my $d = $self->data($state);
    my $r = $self->result;
    if ($act eq 'table') {
        my ($t, @err) = $self->{clarity}->parse($arg, $d->{table});
        return $r->add_context("[dev-flow] 분류표를 기록하지 못했습니다.\n" . join("\n", map { "- $_" } @err)) if @err;
        my $first = !$d->{table};
        $d->{table} = $t;
        my $a = $self->{clarity}->ambiguity($t);
        $d->{first_ambiguity} //= $a;
        $self->save($state, $d);
        my $msg = "[dev-flow] 분류표를 기록했습니다. 모호도 $a (기준 " . $self->ambiguity_max . ", "
            . $self->{clarity}->mode_label($t) . ")\n" . $self->{clarity}->render($t)
            . "\n표와 모호도를 사용자에게 짧게 보여 줍니다.";
        $msg .= "\n첫 모호도가 " . $self->compare_min . "를 넘습니다. 읽기 전용 에이전트(Plan) 2~3개에게 따로 해석을 쓰게 해 갈리는 지점을 point로 기록하세요."
            if $first && $a > $self->compare_min;
        $msg .= $a <= $self->ambiguity_max
            ? "\n모호도가 기준 이하입니다. 질문할 지점을 다 묻고 가정을 확인받았다면 인터뷰 종료로 묻습니다."
            : "\n빈칸(일부, 없음)에서 모호 지점을 찾아 `: dev-flow point`로 기록합니다.";
        return $r->add_context($msg);
    }
    if ($act eq 'point') {
        my ($p, @err) = $self->{point}->parse($arg);
        return $r->add_context("[dev-flow] 모호 지점을 기록하지 못했습니다.\n" . join("\n", map { "- $_" } @err)) unless $p;
        my @pts = grep { $_->{text} ne $p->{text} } @{ $d->{points} // [] };
        $d->{points} = [ @pts, $p ];
        $self->save($state, $d);
        my $head = "[dev-flow] 모호 지점 \"$p->{text}\": 영향 $p->{impact} × 불확실성 $p->{uncertainty} = $p->{score}점.";
        return $r->add_context($p->{decision} eq 'ask'
            ? "$head 기준 " . $self->ask_min . "점 이상이라 사용자에게 질문합니다."
            : "$head 기준 미만이라 가정으로 기록했습니다: $p->{assumption}\n인터뷰를 마치기 전에 header \"" . ASSUME_HEADER . "\" 질문으로 모든 가정을 모아 확인받습니다.");
    }
    return undef;
}

# 질문 문장의 한 줄에 "지점: 가정" 꼴로 가정 내용이 적혀 있는지 봅니다.
# 지점 이름 바로 앞 글자는 글자나 숫자가 아니어야 합니다("자동끄기 설정"의 "끄기 설정"은 인정하지 않음).
# 이름 뒤 같은 줄에서 콜론이 아닌 글자 20자 안에 콜론(전각 ： 포함)이 와야 하고, 콜론 뒤에는 내용이 있어야 합니다.
# 그래서 "**지점**:", "지점(설명):", "지점은:", "《지점》:"은 인정하고, 콜론 없이 화살표나 줄표만 쓴 줄은 인정하지 않습니다.
# @all은 모든 지점 이름입니다. 이 지점 이름을 품은 더 긴 다른 지점 이름은 먼저 같은 길이의 공백으로 가린 뒤 찾습니다.
# 그래서 "방식"과 "로그인 방식"이 함께 있으면 "로그인 방식: 이메일" 줄은 "로그인 방식"만 인정합니다.
sub states_assumption {
    my ($self, $question, $name, @all) = @_;
    my $text = $question // '';
    for my $long (sort { length $b <=> length $a } grep { length $_ > length $name && index($_, $name) >= 0 } @all) {
        $text =~ s/\Q$long\E/' ' x length $long/ge;
    }
    return scalar grep { /(?<![\p{L}\p{N}])\Q$name\E[^\n:：]{0,20}[:：]\s*\S/ } split /\n/, $text;
}

# ---- 도구 실행 전 ----
sub before_tool {
    my ($self, $ctx, $state, $flow) = @_;
    if ($ctx->tool_name eq 'AskUserQuestion') {
        my $d = $self->data($state);
        my @q = $ctx->questions;
        my @p = $self->{check}->problems(@q);
        my @assume_text;    # 같은 header의 질문이 여럿이면 질문 문장을 합쳐 한 번에 검사합니다.
        for my $q (@q) {
            next unless ref $q eq 'HASH';
            my $h = $q->{header} // '';
            if ($h eq END_HEADER) {
                my $has_force = grep { ref $_ eq 'HASH' && index($_->{label} // '', END_FORCE) == 0 }
                    ref $q->{options} eq 'ARRAY' ? @{ $q->{options} } : ();
                my @b = $self->end_blockers($d, forced => $has_force);
                push @p, map { "인터뷰 종료 전 확인: $_" } @b;
            }
            elsif ($h eq ASSUME_HEADER) {
                push @assume_text, $q->{question} // '';
            }
        }
        if (@assume_text) {
            my $text = join "\n", @assume_text;
            my @names = grep { defined } map { ref $_ eq 'HASH' ? $_->{text} : undef } @{ $d->{points} // [] };
            my @missing = grep { !$self->states_assumption($text, $_->{text}, @names) } $self->assumptions($d);
            push @p, '가정 확인 질문 창에 다음 가정의 내용을 한 줄에 하나씩 `지점: 가정` 꼴로 적어 주세요. '
                . '지점 이름 뒤에는 콜론(:)을 붙이고, 화살표나 줄표만으로는 인정하지 않습니다(질문 창이 열리면 본문이 보이지 않습니다): '
                . join(', ', map { "\"$_->{text}\"" } @missing)
                if @missing;
        }
        return undef unless @p;
        return $self->result->block("[dev-flow] 질문을 보완한 뒤 다시 물어 주세요.\n" . join "\n", map { "- $_" } @p);
    }
    return undef unless $self->is_mutating($ctx);
    return $self->result->block(
        "[dev-flow] 인터뷰 단계라서 막았습니다. 모호한 부분을 다 물은 뒤 AskUserQuestion(header \"" . END_HEADER
        . "\")에서 사용자가 \"" . END_YES . "\"를 고르면 진행할 수 있습니다."
    );
}

# ---- 답을 받은 뒤 ----
sub after_question {
    my ($self, $ctx, $state, $flow) = @_;
    my $d = $self->data($state);
    my @log = @{ $state->get('answers') // [] };
    my $r = $self->result;
    my ($end, $forced);
    for my $q ($ctx->answered_questions) {
        my ($h, $ans) = ($q->{header}, $q->{answer} // '');
        next if $h eq CONFIRM_HEADER;
        if ($h eq END_HEADER) {
            if    (index($ans, END_FORCE) == 0) { ($end, $forced) = (1, 1) }
            elsif (index($ans, END_YES) == 0)   { $end = 1 }
            next;
        }
        if ($h eq ASSUME_HEADER) {
            if (index($ans, ASSUME_YES) == 0) {
                $d->{assume_confirmed} = scalar(() = $self->assumptions($d));
                $r->add_context('[dev-flow] 사용자가 가정을 모두 확인했습니다.');
            }
            else {
                $r->add_context("[dev-flow] 사용자가 고칠 가정이 있다고 답했습니다 (답: $ans). "
                    . '해당 지점을 질문으로 바꾸거나 가정을 고쳐 point로 다시 기록한 뒤 다시 확인받습니다.');
            }
        }
        push @log, { header => $h, question => $q->{question}, answer => $ans };
    }
    $state->set(answers => \@log);
    $self->save($state, $d);
    return $r unless $end;

    my @b = $self->end_blockers($d, forced => $forced);
    return $r->add_context("[dev-flow] 아직 인터뷰를 마칠 수 없습니다.\n" . join "\n", map { "- $_" } @b) if @b;

    my $a = $self->ambiguity($d);
    my $decided = join "\n", map { "- $_->{header}: $_->{answer}" } grep { $_->{header} ne ASSUME_HEADER } @log;
    my $assumed = join "\n", map { "- $_->{text}: $_->{assumption}" } $self->assumptions($d);
    my $table = $d->{table} ? $self->{clarity}->render($d->{table}) : '(없음)';
    $d->{ambiguity} = $a;
    $d->{forced}    = $forced ? 1 : 0;
    $self->save($state, $d);
    $flow->go($state, 'plan');    # 제목, 종류, 인터뷰 기록은 상태에 남겨 계획 단계에서 씁니다.
    my $note = $forced ? "\n사용자가 모호도가 기준을 넘은 채로 마치기로 했습니다. 남은 모호함을 구현할 때 주의합니다." : '';
    return $r->add_context(<<"EOF");
[dev-flow] 인터뷰를 마쳤습니다.$note
분류표: $table
모호도: $a
정한 내용:
@{[ length $decided ? $decided : '- (없음)' ]}
가정:
@{[ length $assumed ? $assumed : '- (없음)' ]}
다음은 구현 계획 단계입니다.
@{[ $flow->phase('plan')->rules =~ s{\n\z}{}r ]}
EOF
}

1;
