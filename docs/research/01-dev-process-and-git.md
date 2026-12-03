# 개발 절차와 git 활용 방식 조사

- 조사일: 2026-12-03
- 목적: dev-flow 다음 단계(이슈와 브랜치, 구현 계획, 오케스트레이터와 구현 에이전트, 자동 커밋과 PR)를 설계하기 전에 근거를 모은다.
- 표기: **[사실]** 공식 문서, 회사 공식 글, 논문, 측정치. **[주장]** 개인 의견, 인터뷰 요약, 업체 자료처럼 검증이 약한 내용.

---

## 1. 핵심 요약

1. 큰 회사들은 공통으로 **trunk-based**를 씁니다. 브랜치는 몇 시간에서 하루 안에 머지하고, 미완성 기능은 feature flag로 숨깁니다(DORA, Google).
2. 작업 단위는 **하나의 자기완결 변경**(테스트 포함, 머지해도 시스템이 정상)입니다. Google은 약 100줄을 적당, 약 1000줄을 너무 크다고 봅니다.
3. 큰 작업은 **stacked diffs**(앞 변경 위에 다음 변경을 쌓기)로 나눕니다. Meta가 퍼뜨렸고, GitHub도 2026년 4월 `gh-stack`을 비공개 미리보기로 냈습니다.
4. 리뷰는 **빨리** 돌아야 합니다. Google은 첫 응답을 1영업일 안에, Meta는 느린 쪽 25% 리뷰 대기 시간을 핵심 지표로 관리합니다.
5. 머지 관문은 **사람이 아니라 설정**이 지킵니다. 브랜치 보호(또는 ruleset), 필수 CI, CODEOWNERS, merge queue로 main을 항상 통과 상태로 둡니다.
6. Anthropic은 설계 문서 대신 **PR 논의와 프로토타입**으로 계획하고, 모든 PR에 Claude가 관여하며, AI 리뷰는 조언만 하고 승인은 사람이 합니다.
7. Anthropic 공식 문서는 "예외 없는 규칙은 훅으로, 나머지는 CLAUDE.md로"를 권하고, 무인 실행의 끝은 **사람이 머지를 승인**하는 것으로 둡니다.
8. 다중 에이전트는 **역할별(계획, 구현, 테스트)로 나누지 말고 맥락별로** 나누라고 합니다. 기능을 맡은 에이전트가 그 테스트도 씁니다. 토큰은 단일 에이전트의 3~10배입니다.
9. 병렬 구현은 에이전트마다 **git worktree**를 주고 **파일 소유를 겹치지 않게** 나눕니다. Agent teams 문서는 3~5명, 한 명당 작업 5~6개를 권합니다.
10. 우리 하네스에는 "이슈 필수 항목 검사 → 브랜치명과 main 직접 커밋 차단 → 계획 파일(JSON)의 크기, 의존성 검사 → 동시 에이전트 5개 제한 → 커밋 메시지와 테스트 관문 → PR 크기와 본문 검사 → 사람 머지"를 훅으로 거는 구성이 근거와 맞습니다.

---

## 2. 주제별 상세

### 2.1 요구사항에서 배포까지의 절차

**설계 문서(Google)** [사실, 저자가 분명한 글]
- Google의 design doc은 형식이 자유롭고, 큰 프로젝트는 10~20쪽 정도가 적당하다고 합니다. 코드는 거의 넣지 않습니다.
- 목적은 고치기 싼 시점에 설계 문제를 찾고, 가장 어려운 문제에 합의하는 것입니다.
- 문서가 구현 설명서처럼 되면 문서가 필요 없다는 신호라고 봅니다. 문서 작성도 비용이라는 입장입니다.
- 출처: [Design Docs at Google (Malte Ubl)](https://www.industrialempathy.com/posts/design-docs-at-google/)

**Anthropic: 설계 문서 대신 PR과 프로토타입** [사실, 공식 글 / 일부는 강연 요약]
- Claude Code와 Cowork 엔지니어링 디렉터 Fiona Fung의 글(2026-06-03): 6개월 로드맵을 버리고 "그때그때 계획"으로 바꿨습니다. 계획은 설계 문서가 아니라 **PR 논의와 프로토타입**에서 합니다. 프로토타입을 많은 사내 사용자에게 써 보게 하고 피드백으로 고칩니다.
- 모든 PR에 Claude가 관여하고, 넉 달 동안 Claude 없이 만든 커밋을 보지 못했다고 합니다. 스타일, lint, 버그 찾기, 테스트 추가는 Claude Code Review가 맡고, 사람은 법무 위험, 보안 경계, 제품 감각처럼 전문성이 필요한 곳에 남습니다.
- 지표는 PR cycle time을 봅니다. 코드량이 늘면 빌드와 CI가 병목이 되기 때문입니다. 커밋 수는 성공 지표가 아니라고 못 박습니다.
- 출처: [Running an AI-native engineering org](https://claude.com/it/resources/articles/running-an-ai-native-engineering-org)

**Claude Code 팀의 속도** [주장, 인터뷰 기반 기사]
- 엔지니어 1명이 하루 약 5개 PR(일반 회사는 1~2개), 사내 npm 릴리스 하루 60~100회, 외부 릴리스 하루 약 1회. Boris Cherny는 todo 기능 프로토타입을 이틀 동안 약 20개 만들었습니다.
- 출처: [How Claude Code is built (Pragmatic Engineer, 2025-09)](https://newsletter.pragmaticengineer.com/p/how-claude-code-is-built)

**GitHub flow** [사실, 공식 문서]
- 6단계: 브랜치 만들기 → 커밋과 푸시 → PR 열기(초안 가능) → 리뷰 반영 커밋 → 승인 후 머지 → 브랜치 삭제.
- 관련 없는 변경은 브랜치를 따로 만들고, 커밋 하나에는 독립된 완결 변경 하나만 담아 개별 되돌리기가 가능하게 합니다. PR이 이슈를 해결하면 연결합니다.
- 출처: [GitHub flow](https://docs.github.com/en/get-started/using-github/github-flow)

**작은 단위로 일하기(DORA)** [사실, 연구 기반 공식 자료]
- 기능 하나는 며칠 안에 개발해야 하며, 확인까지 일주일 넘게 걸리는 묶음은 너무 큽니다. trunk에는 하루 한 번 이상 넣습니다.
- **AI 도구는 큰 기능과 큰 PR을 만드는 경향이 있으니 작은 단위를 강제하라**고 따로 경고합니다.
- 출처: [DORA: Working in small batches](https://dora.dev/capabilities/working-in-small-batches/)

**머지와 배포(merge queue)** [사실, 공식 블로그]
- GitHub: 예전에는 최대 15개 PR을 묶은 "열차"로 배포했고 8시간 넘게 기다리는 일이 잦았습니다. merge queue로 바꾼 뒤 배포 대기 시간이 평균 33% 줄었고, 한 달에 500명 넘는 엔지니어가 2,500개 PR을 머지합니다. merge queue는 main이 실패 커밋으로 바뀌지 않게 막습니다.
- Shopify: Shipit 안의 merge queue가 대신 머지하며 "master는 항상 통과 상태"를 목표로 합니다. 브랜치 보호로 master 직접 머지를 막습니다. 긴급 수정은 줄을 건너뛸 수 있습니다.
- 출처: [How GitHub uses merge queue](https://github.blog/engineering/how-github-uses-merge-queue-to-ship-hundreds-of-changes-every-day/), [Shopify: Introducing the merge queue](https://shopify.engineering/introducing-the-merge-queue), [Shopify: Successfully merging the work of 1000+ developers](https://shopify.engineering/successfully-merging-work-1000-developers)

### 2.2 git 활용

**trunk-based와 GitFlow** [사실]
- DORA 기준: 브랜치 수명은 보통 몇 시간 이하, 저장소의 활성 브랜치 3개 이하, 하루 한 번 이상 머지, 코드 동결 없음, 빌드와 테스트는 몇 분 안에. 흔한 함정은 승인자를 여러 명 요구해 리뷰가 느려지는 것입니다.
- Google(Software Engineering at Google 16장): 오래 사는 개발 브랜치는 좋은 기본값이 아니라고 보고, 미완성 기능은 런타임에 끄는 방식을 택합니다. 릴리스 브랜치는 허용하되 trunk로 다시 머지하지 않고 버립니다.
- GitFlow 창시자 Vincent Driessen은 2020년 회고에서, 지속 배포하는 팀에는 GitFlow가 맞지 않으니 GitHub flow처럼 단순한 방식을 쓰라고 했습니다. 여러 버전을 동시에 지원해야 하는 소프트웨어에만 GitFlow가 맞다고 봅니다.
- 출처: [DORA: Trunk-based development](https://dora.dev/capabilities/trunk-based-development/), [SWE at Google 16장](https://abseil.io/resources/swe-book/html/ch16.html), [A successful Git branching model](https://nvie.com/posts/a-successful-git-branching-model/)

**작은 PR과 stacked diffs** [사실]
- Google 기준(small CLs): 크기의 기준은 "자기완결 변경 하나"입니다. 약 100줄은 보통 적당, 약 1000줄은 보통 너무 큽니다. 파일 수도 봅니다(한 파일 200줄은 괜찮아도 50개 파일에 퍼진 200줄은 큼). 리뷰어는 크다는 이유만으로 거절할 수 있습니다.
- 나누는 방법: 쌓기(리뷰 보내고 바로 그 위에 다음 변경), 파일별(리뷰어가 다른 파일), 수평(공유 인터페이스나 stub로 층을 분리), 수직(기능을 끝에서 끝까지 독립적으로), 격자(층×기능). **리팩터링은 기능 변경과 따로** 보내고, 로직을 바꾸는 변경에는 테스트를 함께 넣습니다.
- Meta는 Phabricator와 Sapling으로 "커밋 하나 = 리뷰 하나"인 stacked diffs를 널리 퍼뜨렸습니다.
- GitHub는 2026-04-13 `gh-stack` CLI 확장과 웹 화면으로 stacked PR을 비공개 미리보기로 냈습니다. `gh stack sync`가 스택 전체를 rebase하고 각 브랜치를 강제 푸시합니다. squash나 rebase 머지는 커밋 해시를 바꿔 스택 연결을 깨뜨릴 수 있다는 점이 남은 문제로 지적됩니다.
- 출처: [Google: Small CLs](https://google.github.io/eng-practices/review/developer/small-cls.html), [Meta Sapling](https://engineering.fb.com/2022/11/15/open-source/sapling-source-control-scalable/), [Pragmatic Engineer: Stacked diffs](https://newsletter.pragmaticengineer.com/p/stacked-diffs), [InfoQ: GitHub stacked PRs](https://www.infoq.com/news/2026/04/github-stacked-prs/)

**커밋 메시지 규칙** [사실, 명세와 저자가 분명한 글]
- Conventional Commits 1.0: `<type>[(scope)]: <설명>` 다음에 빈 줄, 본문, footer. `fix`는 PATCH, `feat`는 MINOR, `!` 또는 `BREAKING CHANGE:` footer는 MAJOR와 대응합니다. 그 밖의 흔한 type은 `build`, `chore`, `ci`, `docs`, `style`, `refactor`, `perf`, `test`입니다. footer는 git trailer 형식(`Refs: #12`)입니다.
- Chris Beams의 7규칙: 제목과 본문 사이 빈 줄, 제목 50자(최대 72자), 제목 첫 글자 대문자, 제목 끝 마침표 없음, 명령형, 본문 72자 줄바꿈, 본문에는 "어떻게"보다 "무엇을, 왜".
- 출처: [Conventional Commits 1.0.0](https://www.conventionalcommits.org/en/v1.0.0/), [How to Write a Git Commit Message](https://cbea.ms/git-commit/)

**커밋 단위** [사실]
- GitHub flow: 커밋 하나에 독립된 완결 변경 하나. 예를 들어 변수 이름 바꾸기와 테스트 추가는 다른 커밋으로 둡니다.
- Anthropic의 장시간 에이전트 하네스 글(2025-11-26): 코딩 에이전트에게 **한 번에 기능 하나만** 하게 하고, 끝날 때마다 **설명이 있는 메시지로 커밋**하고 진행 파일을 갱신하게 했습니다. git 덕분에 모델이 나쁜 변경을 되돌리고 동작하던 상태로 돌아갈 수 있었습니다. 세션이 끝날 때 코드는 main에 머지해도 될 깨끗한 상태여야 합니다.
- 출처: [Effective harnesses for long-running agents](https://www.anthropic.com/engineering/effective-harnesses-for-long-running-agents)

**squash, merge, rebase** [사실, 공식 문서]
- merge commit(기본값)은 리뷰 반영 커밋까지 모든 과정을 남깁니다. squash는 커밋을 하나로 합치며, GitHub는 **짧게 사는 브랜치에 squash를 권합니다**. 대신 개별 커밋의 시점과 작성자 정보를 잃습니다. rebase는 merge commit 없이 커밋을 하나씩 옮깁니다.
- ruleset의 "선형 이력 요구"를 켜면 merge commit이 막히고 squash나 rebase만 쓸 수 있습니다. merge queue를 쓰면 머지 방식은 큐가 정합니다.
- 참고로 Google의 CL과 Meta의 diff는 둘 다 "리뷰 하나 = trunk의 커밋 하나"라서 결과적으로 squash와 같은 모양입니다. [주장: 각 회사 도구 구조에서 추론]
- 출처: [About merge methods on GitHub](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/about-merge-methods-on-github)

**브랜치 보호, ruleset, CODEOWNERS** [사실, 공식 문서]
- ruleset 규칙: 삭제 제한과 강제 푸시 차단(기본으로 켜짐), 선형 이력, 서명 커밋, PR 필수(승인 수, CODEOWNERS 리뷰, 해결 안 된 댓글 금지, 머지 방식 지정), 필수 상태 검사(브랜치 최신 상태 요구 가능), 배포 성공 요구, 시크릿·코드 스캔, 파일 경로·크기·확장자 제한.
- CODEOWNERS: `.github/`, 루트, `docs/` 순으로 찾고, **마지막에 일치한 줄이 이깁니다**. "CODEOWNERS 리뷰 필수"를 켜면 해당 경로 소유자 중 한 명의 승인이 있어야 머지됩니다. 파일은 3MB 미만이어야 합니다.
- 출처: [Available rules for rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets), [About code owners](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-code-owners)

**feature flag** [사실, 저자가 분명한 글]
- Pete Hodgson의 분류: release toggle(보통 1~2주), experiment toggle, ops toggle(일부는 오래 사는 kill switch), permission toggle(수년). release toggle 덕분에 미완성 기능을 trunk에 머지해도 배포 가능 상태가 유지됩니다.
- flag는 재고처럼 줄여야 합니다. 만들 때 제거 작업을 같이 등록하고, 만료일을 두고, 만료되면 테스트가 실패하는 "시한폭탄"을 걸고, 개수 상한을 둡니다.
- 출처: [Feature Toggles (martinfowler.com)](https://martinfowler.com/articles/feature-toggles.html)

### 2.3 코드 리뷰 관행

**PR 크기와 리뷰 시간**
- [사실] Google: 리뷰 요청에 대한 응답은 **최대 1영업일**, 보통 CL은 하루 안에 여러 번 리뷰가 오가야 합니다. 사소한 남은 의견만 있으면 "의견 달고 승인"을 허용합니다. 큰 CL은 쪼개 달라고 돌려보내는 것이 기본입니다. 출처: [Google: Speed of code reviews](https://google.github.io/eng-practices/review/reviewer/speed.html)
- [사실] Google 논문(ICSE-SEIP 2018): 900만 개 리뷰 변경을 분석했고, 리뷰어는 보통 1명(다른 회사는 흔히 2명), 변경은 작고 첫 의견이 빨리 옵니다. 출처: [Modern Code Review: A Case Study at Google](https://research.google/pubs/modern-code-review-a-case-study-at-google/)
- [주장] 같은 논문의 "변경 중앙값 약 24줄, 소규모 변경 첫 응답 1시간 안"은 학생 발표 자료에서만 확인했고 원문 표로는 확인하지 못했습니다.
- [주장, 업체 자료] SmartBear의 Cisco 연구(2006, 리뷰 2,500건): 한 번에 200~400줄, 60~90분을 넘기면 결함 발견률이 떨어진다고 합니다. GitHub의 stacked PR 소개에도 "200~400줄 PR은 결함 40% 적고 승인 3배 빠름"이 인용됩니다. 출처: [SmartBear 모범 사례](https://smartbear.com/learn/code-review/best-practices-for-peer-code-review/)

**리뷰 대기 시간 관리(Meta)** [사실, 공식 블로그]
- Meta는 리뷰어 행동을 기다린 시간만 더한 "Time In Review"의 p75(느린 쪽 25%)를 핵심 지표로 삼았습니다. 24시간 동안 움직임이 없는 diff에 리뷰어를 콕 찌르는 NudgeBot으로 평균 Time In Review가 7% 줄고, 3일 넘게 기다린 diff 비율이 12% 줄었습니다. 리뷰어가 대충 보는 부작용은 "실제로 들여다본 시간"을 보호 지표로 두어 감시했습니다.
- 출처: [Improving code review time at Meta](https://engineering.fb.com/2022/11/16/culture/meta-code-review-time-improving/)

**AI 리뷰(Anthropic 내부 데이터)** [사실, 공식 글이지만 자사 제품 홍보 성격]
- 실질적인 리뷰 의견을 받는 PR이 16%에서 54%로 늘었습니다. 지적의 1% 미만만 틀렸다고 표시되었습니다.
- 1,000줄 넘는 PR은 84%가 지적을 받고 평균 7.5건, 50줄 미만 PR은 31%가 지적을 받고 평균 0.5건입니다. 리뷰 한 번은 평균 약 20분입니다.
- 출처: [Bringing Code Review to Claude Code (2026-03-09)](https://claude.com/resources/articles/code-review)

**AI 리뷰와 사람 승인의 경계** [사실, Anthropic 교육 과정]
- AI 지적은 조언일 뿐 PR을 승인하거나 막지 않고, 브랜치 보호는 여전히 code owner 승인을 요구합니다. 승인은 봇이 아니라 사람이 하고, 새 커밋이 오면 기존 승인을 무효화하며, bypass를 끄고, code owner의 자격 증명을 에이전트에 주지 않으라고 권합니다.
- 리뷰는 diff만이 아니라 커밋된 `spec.md`, `plan.md`와 대조해야 diff만으로는 안 보이는 누락을 잡습니다.
- 출처: [AI in the PR review loop (Anthropic Academy)](https://academy.claude.com/courses/ai-native-sdlc-playbook/ai-in-the-pr-review-loop), [Code Review 문서](https://code.claude.com/docs/en/code-review)

**리뷰 체크리스트와 자동화** [사실, Claude Code 공식 문서]
- 리뷰는 코드를 쓴 대화를 보지 않은 **새 subagent**가 해야 작성 논리에 휘둘리지 않습니다. 읽기 전용 도구만 준 reviewer 에이전트를 권합니다.
- 리뷰 지시에는 **"스타일은 건너뛰라"**를 넣으라고 합니다. 문제를 찾으라고 하면 반드시 뭔가를 찾아내고, 다 고치면 쓸데없는 추상화와 불가능한 경우의 테스트가 늘기 때문입니다.
- 출처: [Claude Code best practices](https://code.claude.com/docs/en/best-practices)

### 2.4 이슈와 PR 연결, 이슈 템플릿, 완료 기준

- [사실] PR 본문의 `close/closes/closed/fix/fixes/fixed/resolve/resolves/resolved #번호`는 PR이 머지되면 이슈를 닫습니다. 단, **PR이 기본 브랜치를 대상으로 할 때만** 동작하고, 다른 브랜치 대상이면 무시됩니다. PR 하나에 이슈 최대 10개까지 연결됩니다. 출처: [Linking a pull request to an issue](https://docs.github.com/en/issues/tracking-your-work-with-issues/using-issues/linking-a-pull-request-to-an-issue)
- [사실] `gh issue develop <번호> --name <브랜치> --base <기준> --checkout`은 이슈에 연결된 브랜치를 만들고, `--list`로 연결된 브랜치를 봅니다. 출처: [gh issue develop](https://cli.github.com/manual/gh_issue_develop)
- [사실] 이슈 폼은 `.github/ISSUE_TEMPLATE/*.yml`에 두고 `name`, `description`, `body`가 필수입니다. 본문 요소는 `markdown`, `input`, `textarea`, `dropdown`, `checkboxes`이고 요소마다 `required: true`를 걸 수 있습니다. 라벨, 담당자, 프로젝트를 자동으로 붙입니다. 출처: [Syntax for issue forms](https://docs.github.com/en/communities/using-templates-to-encourage-useful-issues-and-pull-requests/syntax-for-issue-forms)
- [사실] Scrum Guide의 Definition of Done: 결과물이 품질 기준을 충족한 상태를 공식적으로 적은 것입니다. 이를 충족하지 못한 작업은 릴리스는 물론 발표도 할 수 없고 백로그로 돌아갑니다. 출처: [Scrum Guide 2020](https://scrumguides.org/scrum-guide.html)
- [사실] Anthropic 장시간 하네스는 완료 기준을 JSON 기능 목록(200개 이상, 처음엔 모두 실패)으로 두고, 에이전트는 `passes` 값만 바꿀 수 있게 했습니다. 테스트를 지우거나 고치는 것은 허용하지 않았고, JSON을 고른 이유는 Markdown보다 모델이 함부로 덮어쓰지 않기 때문입니다. 단위 테스트나 curl만 보고 완료로 표시하는 문제가 있어 **사람처럼 끝에서 끝까지 테스트**하게 하니 나아졌습니다. 출처: [Effective harnesses for long-running agents](https://www.anthropic.com/engineering/effective-harnesses-for-long-running-agents)

### 2.5 Anthropic과 AI 네이티브 개발 방식

**기본 흐름과 강제 수단** [사실, 공식 문서]
- 권장 흐름은 탐색 → 계획 → 구현 → 커밋(설명 있는 메시지로 커밋하고 PR 생성)입니다. 사내 보안팀도 "설계 문서 → 엉성한 코드 → 리팩터링 → 테스트 포기" 흐름에서 의사코드와 TDD로 Claude를 이끄는 흐름으로 바꿨습니다([How Anthropic teams use Claude Code](https://claude.com/blog/how-anthropic-teams-use-claude-code)).
- 지시는 두 종류입니다. 프롬프트, CLAUDE.md, skill은 모델이 판단하므로 보장되지 않고, 훅, deny 규칙, managed setting은 하네스가 매번 실행합니다. **예외가 없어야 하는 규칙만 훅으로** 두고, 훅이 40개쯤 되면 대부분은 모델이 판단해도 될 선호라고 경고합니다.
- 무인 실행 전 다섯 질문: 완료 상태를 아는가(스펙, 실패하는 테스트), 스스로 검증할 수 있는가(테스트, Stop 훅, 리뷰), 무엇을 건드릴 수 있는가(권한, worktree, 푸시 가능한 브랜치 하나), 무엇이 멈추게 하는가(턴, 비용 상한), 결과는 어디로 가고 누가 승인하는가(PR, 그리고 **사람의 머지 승인**).
- Stop 훅은 종료 코드 2로 Claude를 다시 일하게 만들 수 있고, 연속 8번 막으면 하네스가 다음 막기를 무시합니다.
- 출처: [Claude Code best practices](https://code.claude.com/docs/en/best-practices), [Claude Code best practices (2025-04 엔지니어링 글)](https://www.anthropic.com/engineering/claude-code-best-practices), [Hooks reference](https://code.claude.com/docs/en/hooks)

**다중 에이전트를 언제, 어떻게 나누나** [사실, 공식 글]
- 단일 에이전트로 시작하고, 맥락 보호, 병렬 작업, 전문화가 필요할 때만 나눕니다. 다중 에이전트는 같은 일에 토큰을 보통 **3~10배** 씁니다. 장점은 속도보다 꼼꼼함입니다.
- **역할별 분할(계획자, 구현자, 테스터, 리뷰어)은 조정 비용이 일보다 커진다**고 실험 결과로 말합니다. 대신 필요한 맥락이 다른 지점에서 나눕니다. 기능을 맡은 에이전트가 그 기능의 테스트도 맡습니다.
- 좋은 분할 지점: 독립된 조사 경로, 인터페이스가 깔끔한 구성 요소, 블랙박스 검증. 나쁜 분할 지점: 같은 일의 순차 단계, 강하게 결합된 구성 요소, 공유 상태가 필요한 일.
- 검증 subagent는 맥락이 거의 필요 없어 분리하기 좋습니다. 다만 몇 개 테스트만 보고 성공이라 하는 "이른 승리" 문제가 있어 **"전체 테스트를 돌리고 실패를 모두 보고하라"**를 반드시 지시해야 합니다.
- 연구 시스템 글: 지휘자-작업자 구조에서 하위 에이전트 지시에는 목표, 출력 형식, 쓸 도구와 출처, 작업 경계가 있어야 하고, 모호하면 중복 작업이 생깁니다. 코딩은 조사보다 진짜로 병렬화할 수 있는 일이 적다고 합니다.
- 출처: [Building multi-agent systems (2026-01-23)](https://claude.com/resources/articles/building-multi-agent-systems-when-and-how-to-use-them), [How we built our multi-agent research system](https://www.anthropic.com/engineering/multi-agent-research-system)

**병렬 구현의 실제 설정** [사실, 공식 문서]
- Agent teams(실험 기능): 보통 **3~5명**으로 시작하고, 한 명당 작업 **5~6개**가 적당하며, 15개 독립 작업이면 3명으로 시작하라고 합니다. 같은 파일을 둘이 고치면 덮어쓰므로 **사람마다 다른 파일 묶음**을 맡깁니다. 작업은 의존성을 가질 수 있고, 앞 작업이 끝나기 전까지 막힘으로 표시됩니다. `TaskCreated`, `TaskCompleted`, `TeammateIdle` 훅에서 종료 코드 2로 작업 생성이나 완료를 막아 품질 관문을 걸 수 있습니다.
- Worktree: subagent 정의에 `isolation: worktree`를 넣으면 에이전트마다 별도 worktree에서 일합니다. 기본 기준은 원격 기본 브랜치이고, `worktree.baseRef: "head"`로 하면 현재 작업 위에서 시작합니다(쌓는 작업에 필요). 격리된 세션은 원본 checkout 편집과 원본으로 향하는 git 명령이 막힙니다. 훅의 `${CLAUDE_PROJECT_DIR}`는 원래 위치에 남고 `cwd` 입력이 worktree를 가리킵니다.
- 출처: [Agent teams](https://code.claude.com/docs/en/agent-teams), [Worktrees](https://code.claude.com/docs/en/worktrees)

**Claude Code 창시자의 작업 방식** [주장, X 게시글을 요약한 InfoQ 기사(2026-01-10)]
- 로컬에서 세션 약 5개를 각자 다른 git checkout에서 돌리고, 웹에서 5~10개를 더 돌립니다. 10~20%는 버립니다.
- 계획 모드로 계획을 다듬은 뒤 자동 편집으로 바꿉니다. 테스트나 브라우저 같은 검증 고리를 주면 결과가 2~3배 좋아진다고 합니다.
- `/commit-push-pr` 명령을 하루 수십 번 쓰고, 편집 후 포맷터를 PostToolUse 훅으로 돌립니다. 팀 CLAUDE.md는 git에 두고 PR 리뷰에서 배운 점을 추가합니다.
- 출처: [InfoQ: Inside the development workflow of Claude Code's creator](https://www.infoq.com/news/2026/01/claude-code-creator-workflow)

---

## 3. 우리 하네스에 주는 시사점

아래는 근거에서 끌어낸 제안입니다. "훅" 표시는 예외가 없어야 해서 훅으로 강제할 것, "지침" 표시는 CLAUDE.md나 skill에 둘 것입니다(2.5의 원칙).

### 3.1 이슈 작성
- **훅**: 인터뷰가 끝나기 전에는 `gh issue create`를 막습니다(현재 dev-flow 단계에 이어 붙임).
- **훅**: `gh issue create` 본문에 필수 머리글이 있는지 PreToolUse(Bash)에서 검사합니다. 머리글은 인터뷰 분류표와 맞춥니다: `목표`, `범위`, `하지 않을 것`, `완료 기준`(체크박스 목록), `가정`. 완료 기준이 체크박스 1개 이상이 아니면 돌려보냅니다(DoD 근거).
- **지침**: 이슈 하나는 "일주일 안에 끝나는 기능 하나"로 잡고, 넘으면 이슈를 나눕니다(DORA).
- 저장소에는 같은 항목의 이슈 폼(`.github/ISSUE_TEMPLATE/feature.yml`, 항목마다 `required: true`)을 두어 사람이 쓸 때도 같은 형식이 되게 합니다.

### 3.2 브랜치
- **훅**: 기본 브랜치(main)에서 `git commit`, `git push`를 막습니다. Shopify와 GitHub가 브랜치 보호로 직접 머지를 막는 것과 같은 취지입니다.
- **훅**: 브랜치명 패턴 `<type>/<이슈번호>-<짧은-이름>`(예: `feat/12-issue-flow`)을 검사합니다. 만들기는 `gh issue develop <번호> --name ...`을 쓰게 해 이슈와 자동 연결합니다.
- **지침**: 브랜치는 짧게 삽니다. 하루 넘게 머지되지 않은 브랜치가 있으면 세션 시작 시 알립니다(DORA: 활성 브랜치 3개 이하, 하루 한 번 머지). 이 부분은 경고만 하고 막지는 않습니다.

### 3.3 작업 단위(구현 계획 에이전트)
- 계획 결과는 Markdown이 아니라 **JSON 계획 파일**로 남깁니다(Anthropic: JSON이 덜 훼손됨). 단위마다 `id`, `제목`, `완료 기준`, `맡을 파일`, `선행 단위`, `예상 변경 줄 수`, `상태`를 둡니다.
- **훅(계획 파일 검사)**: 다음을 어기면 계획 확정을 막습니다.
  - 단위마다 완료 기준과 테스트 방법이 있을 것(Google: 로직 변경에는 테스트 포함).
  - 예상 변경이 약 400줄을 넘지 않을 것(목표 100~200줄). 근거는 Google의 100/1000줄 기준과 200~400줄 연구이며, 정확한 숫자는 설정값으로 둡니다.
  - **병렬로 표시된 단위끼리 `맡을 파일`이 겹치지 않을 것**(agent teams 문서). 겹치면 직렬로 바꿉니다.
  - 선행 관계에 순환이 없을 것.
- **지침**: 나누는 기준은 역할이 아니라 맥락입니다. "구현 에이전트 + 테스트 에이전트"처럼 나누지 말고, 단위 하나를 맡은 에이전트가 테스트까지 씁니다. 리팩터링은 별도 단위로 먼저 둡니다. 공유 인터페이스나 stub를 먼저 만드는 단위를 두면 이후 단위를 병렬로 돌릴 수 있습니다(Google의 수평 분할).

### 3.4 오케스트레이터와 동시 실행 제한
- **훅**: 구현 단계에서는 메인 세션의 Write, Edit를 막아 오케스트레이터 역할만 하게 합니다. 읽기 전용 에이전트는 지금처럼 허용합니다.
- **훅(동시 5개 제한)**: `SubagentStart`는 생성을 막을 수 없으므로, `PreToolUse`의 `Agent` 도구에서 막아야 합니다. `SubagentStart`/`SubagentStop`에서 `agent_id`로 실행 중인 구현 에이전트를 기록하고, 5개 이상이면 `Agent` 호출을 종료 코드 2로 막습니다. 사용자가 질문 창에서 승인하면 그 세션에서만 상한을 올립니다. Claude Code 내부 기능도 `SubagentStop`을 일으키므로 구현 에이전트 type만 셉니다.
- 근거: agent teams 문서의 3~5명 권장, 연구 시스템의 3~5개 병렬 하위 에이전트, 다중 에이전트 토큰 3~10배.
- **설정**: 구현 에이전트 정의에 `isolation: worktree`를 넣습니다. 앞 단위 결과 위에서 일해야 하는 단위는 `worktree.baseRef: "head"`나 앞 단위 브랜치에서 만든 worktree를 씁니다.
- **지침**: 하위 에이전트 지시문에는 목표, 출력 형식, 맡을 파일과 건드리면 안 되는 파일, 완료 기준을 반드시 넣습니다(연구 시스템 글). 이것도 PreToolUse(Agent)에서 `prompt`에 필수 항목이 있는지 검사할 수 있습니다.

### 3.5 커밋
- **훅(커밋 관문)**: 단위가 끝났다고 할 때 `SubagentStop`(또는 `TaskCompleted`)에서 테스트와 lint를 돌려 실패하면 종료 코드 2로 돌려보냅니다. 연속 막기 상한이 있으므로 실패가 반복되면 오케스트레이터에 넘깁니다.
- **훅(메시지 형식)**: `git commit -m`의 제목이 `<type>(<scope>): <한국어 설명>` 형식인지 검사합니다. type은 Conventional Commits의 영어 단어(`feat`, `fix`, `refactor`, `test`, `docs`, `chore`)를 쓰고 설명은 한국어로 씁니다. 지금 저장소의 `dev-flow: ...` 형식과 거의 같아 옮기기 쉽습니다. 제목은 짧게(50자 안팎), 본문에는 "무엇을, 왜"를 적고, footer에 `Refs: #이슈번호`를 넣습니다.
- **지침**: 커밋 하나 = 되돌릴 수 있는 완결 변경 하나. 작업 단위 하나가 여러 커밋이어도 되지만 PR은 하나입니다. 자동 커밋은 검증을 통과한 뒤에만 합니다.

### 3.6 PR
- 작업 단위 하나 = PR 하나. 의존 단위는 앞 단위 브랜치를 base로 둔 **stacked PR**로 올립니다.
- **훅(PR 본문)**: `gh pr create` 본문에 `요약`, `연결 이슈`, `검증 결과`(실제 테스트 출력), `영향 범위`가 있는지 검사합니다. 공식 문서도 "성공했다고 말하지 말고 증거를 보이라"고 권합니다.
- **주의**: 닫기 키워드(`Closes #12`)는 기본 브랜치 대상 PR에서만 동작합니다. 스택 중간 PR에는 `Refs #12`를 쓰고, main으로 들어가는 마지막 PR(또는 각 PR이 main으로 재지정될 때)에 `Closes`를 둡니다.
- **훅(PR 크기)**: `git diff --stat <base>...HEAD`가 설정값(예: 400줄)을 넘으면 PR 생성을 막고 쪼개라고 돌려보냅니다. 삭제나 생성 파일은 예외로 둘 수 있습니다(Google도 파일 삭제는 1줄로 셈).
- **머지는 사람이 합니다.** 하네스는 `gh pr merge`와 auto-merge 설정을 막습니다. 공식 문서의 무인 실행 원칙과 교육 과정의 "승인은 사람" 원칙을 따릅니다.
- 머지 방식은 짧은 브랜치이므로 **squash**를 기본으로 권합니다. 다만 스택에서는 아래 PR을 squash하면 위 PR을 rebase해야 하므로, 오케스트레이터가 머지 뒤 남은 스택을 rebase하는 단계를 갖게 합니다(이 부분은 검증 필요).

### 3.7 리뷰
- **지침 + 에이전트 정의**: 구현을 안 본 읽기 전용 reviewer 에이전트(`tools: Read, Grep, Glob`)가 이슈의 완료 기준과 계획 파일에 대조해 리뷰합니다. 지시문에 "스타일은 건너뛰라", "전체 테스트를 돌리고 실패를 모두 보고하라"를 넣습니다.
- **훅**: PR 생성 전에 reviewer 결과가 있어야 하게 합니다(예: 리뷰 결과 파일 또는 상태 기록이 없으면 `gh pr create` 차단). 리뷰가 지적한 심각한 문제는 고쳐야 PR을 올립니다.
- GitHub 쪽 설정(하네스 밖에서 사용자가 한 번 설정): main ruleset에 PR 필수, 필수 상태 검사, 강제 푸시 차단, 삭제 제한. 팀 저장소라면 승인 1명, 새 커밋 시 승인 무효화, CODEOWNERS 리뷰를 켭니다.
- **개인 저장소 주의**(이번 조사에서 문서로 다시 확인하지는 않음): GitHub에서는 PR 작성자가 자기 PR을 승인할 수 없습니다. 에이전트가 사용자 계정으로 PR을 올리면 "승인 1명 필수"를 켜는 순간 혼자서는 머지할 수 없습니다. 개인 저장소에서는 승인 수를 0으로 두고 필수 상태 검사와 "사람이 머지 버튼을 누른다"로 대신하는 편이 현실적입니다.

### 3.8 하지 않을 것
- 역할별 에이전트 파이프라인(계획자 → 구현자 → 테스터 → 리뷰어가 같은 단위를 차례로 넘기기)은 만들지 않습니다. 근거는 2.5의 실험 결과입니다. 리뷰어만 예외입니다(맥락이 필요 없는 블랙박스 검증).
- 훅 개수를 늘리는 대신 위의 예외 없는 규칙만 훅으로 둡니다. 브랜치 수명, 커밋 크기 같은 선호는 경고나 지침으로 둡니다.
- GitFlow(develop, release 브랜치)는 도입하지 않습니다. 이 하네스는 버전을 여러 개 동시에 지원하는 소프트웨어가 아닙니다.

---

## 4. 출처 목록

**Anthropic**
- https://claude.com/it/resources/articles/running-an-ai-native-engineering-org
- https://claude.com/blog/how-anthropic-teams-use-claude-code
- https://claude.com/resources/articles/code-review
- https://claude.com/resources/articles/building-multi-agent-systems-when-and-how-to-use-them
- https://www.anthropic.com/engineering/effective-harnesses-for-long-running-agents
- https://www.anthropic.com/engineering/multi-agent-research-system
- https://www.anthropic.com/engineering/claude-code-best-practices
- https://code.claude.com/docs/en/best-practices
- https://code.claude.com/docs/en/agent-teams
- https://code.claude.com/docs/en/worktrees
- https://code.claude.com/docs/en/hooks
- https://code.claude.com/docs/en/code-review
- https://academy.claude.com/courses/ai-native-sdlc-playbook/ai-in-the-pr-review-loop

**Google**
- https://google.github.io/eng-practices/review/developer/small-cls.html
- https://google.github.io/eng-practices/review/reviewer/speed.html
- https://research.google/pubs/modern-code-review-a-case-study-at-google/
- https://abseil.io/resources/swe-book/html/ch16.html
- https://www.industrialempathy.com/posts/design-docs-at-google/

**Meta, GitHub, Shopify**
- https://engineering.fb.com/2022/11/16/culture/meta-code-review-time-improving/
- https://engineering.fb.com/2022/11/15/open-source/sapling-source-control-scalable/
- https://newsletter.pragmaticengineer.com/p/stacked-diffs
- https://github.blog/engineering/how-github-uses-merge-queue-to-ship-hundreds-of-changes-every-day/
- https://www.infoq.com/news/2026/04/github-stacked-prs/
- https://docs.github.com/en/get-started/using-github/github-flow
- https://docs.github.com/en/issues/tracking-your-work-with-issues/using-issues/linking-a-pull-request-to-an-issue
- https://docs.github.com/en/communities/using-templates-to-encourage-useful-issues-and-pull-requests/syntax-for-issue-forms
- https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/about-merge-methods-on-github
- https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets
- https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-code-owners
- https://cli.github.com/manual/gh_issue_develop
- https://shopify.engineering/introducing-the-merge-queue
- https://shopify.engineering/successfully-merging-work-1000-developers

**연구 기관, 명세, 개인 저자**
- https://dora.dev/capabilities/trunk-based-development/
- https://dora.dev/capabilities/working-in-small-batches/
- https://nvie.com/posts/a-successful-git-branching-model/
- https://www.conventionalcommits.org/en/v1.0.0/
- https://cbea.ms/git-commit/
- https://martinfowler.com/articles/feature-toggles.html
- https://scrumguides.org/scrum-guide.html
- https://smartbear.com/learn/code-review/best-practices-for-peer-code-review/

**인터뷰, 기사(근거 약함)**
- https://newsletter.pragmaticengineer.com/p/how-claude-code-is-built
- https://www.infoq.com/news/2026/01/claude-code-creator-workflow
