// Only reply IDs carry over between wishes. Text substitutions use this input only.
const historyKey = "willow:reply-ids:v1";
const historyLimit = 6;
const multipliers = { 두: 2, 세: 3, 네: 4, 다섯: 5, 열: 10, 백: 100 };
const scaleWish = /(월급|연봉|용돈|성적)(?:표)?[을를이가은는]?\s*(?:(?:지금|현재)보다\s*)?(?:딱\s*)?(두|세|네|다섯|열|백|[1-9]\d?)\s*배/;
const food = "(치킨|피자|라면|떡볶이|초밥|커피|아이스크림|마라탕|붕어빵)";
const endless = "(?:무한(?:리필)?|무제한|끝없이|평생|마음껏)";
const endlessFood = new RegExp(food + "[을를이가은는]?\\s*" + endless + "|" + endless + "\\s*(?:으로\\s*)?" + food);
const leaveTime = "(오[전후]\\s*\\d{1,2}시(?:\\s*반)?|\\d{1,2}시(?:\\s*반)?|정시|제시간|일찍)";
const clockOut = new RegExp(leaveTime + "(?:에|에는|보다)?\\s*퇴근|퇴근[을은]?\\s*" + leaveTime);
const dinnerAfterWork = new RegExp("퇴근(?:하고|해서|한\\s*뒤|\\s*후(?:에)?)\\s*(?:(?:집에서|바로)\\s*)?" + food);
const cashAmount = /(?:^|\s)((?:\d[\d,]*|[일이삼사오육칠팔구십백천]+)\s*(?:억|천만|백만|만))\s*원/;
const fixBug = /(버그|오류|에러)[를을가이은는]?\s*(?:좀\s*)?(?:없애|고쳐|잡아|사라|없어|없었|안\s*나)/;
const nap = /(\d{1,2}\s*(?:시간|분)|한\s*시간|두\s*시간|세\s*시간|십\s*분)(?:만|쯤)?\s*(?:이라도\s*)?(?:더\s*)?(?:푹\s*)?(?:자고|잘래|잘\s*수|자게|자자|잠을?\s*자)/;
const seeOrLearn = /(?:^|\s)([가-힣a-zA-Z0-9][가-힣a-zA-Z0-9·-]{0,17})[을를]\s*(보고|배우고|갖고|가지고)\s*싶/;
const wishPrefix = "이루어졌습니다.\n";

function reply(id, text, weight = 1) {
  return { id, text, weight };
}

function specificReplies(wish) {
  const scale = scaleWish.exec(wish);
  if (scale) {
    const [, subject, amount] = scale;
    const multiple = multipliers[amount] ?? Number(amount);
    const document = { 월급: "급여 명세서", 연봉: "연봉 계약서", 용돈: "용돈 기입장", 성적: "성적표" }[subject];
    const options = [
      reply("scale.zoom", wishPrefix + document + (subject === "용돈" ? "을 " : "를 ") + multiple * 100 + "%로 확대했습니다. 이제 잘 보입니다."),
      reply("scale.copies", document + " " + multiple + "부를 인쇄했습니다. 한 부씩 세어 보세요."),
    ];
    if (subject === "월급" || subject === "용돈") {
      options.push(reply("scale.advance", "이번 달 " + subject + ", " + amount + " 배로 넣어 드렸습니다. 다음 지급일은 " + multiple + "개월 뒤입니다."));
    }
    return options;
  }
  const dinner = dinnerAfterWork.exec(wish);
  if (dinner) return [
    reply("dinner.badge", "퇴근 도장을 찍자마자 " + dinner[1] + " 주문이 들어갔습니다. 오늘은 지각 없이 드세요."),
    reply("dinner.delivery", dinner[1] + " 배달 장소를 ‘퇴근한 당신 옆’으로 설정했습니다. 기사님도 같이 퇴근하고 싶대요."),
  ];
  const meal = endlessFood.exec(wish);
  if (meal) {
    const item = meal[1] ?? meal[2];
    return [
      reply("food.conveyor", "첫 번째 " + item + " 도착. 두 번째도 도착. 잠깐, 이거 어디서 끄죠?"),
      reply("food.refill", item + " 무한리필권입니다. 작은 글씨도 읽어 주세요.\n‘리필할 때마다 첫 결제 금액이 청구됩니다.’"),
      reply("food.menu", wishPrefix + "메뉴판에서 다른 메뉴를 전부 지웠습니다. 오늘도 내일도 " + item + "."),
    ];
  }
  const clock = clockOut.exec(wish);
  if (clock) {
    const when = clock[1] ?? clock[2];
    return [
      reply("work.clock", "근태 기록에 ‘" + when + " 퇴근’이라고 적었습니다. 이제 기록과 다른 행동은 삼가 주세요."),
      reply("work.boss", "‘" + when + " 퇴근’ 승인됐습니다. 팀장님이 먼저 시범을 보이러 나가셨습니다."),
      reply("work.exit", "‘" + when + " 퇴근’ 결재 완료. 이 답변을 읽고 있는 동안에도 문은 열려 있습니다. 뛰세요."),
    ];
  }
  const sleep = nap.exec(wish);
  if (sleep) {
    const length = sleep[1];
    return [
      reply("rest.alarm", "알람을 " + length + " 미뤘습니다. 윗집 알람이요. 윗집에서 고맙답니다."),
      reply("rest.dream", length + " 더 잤습니다. 꿈속 시계 기준입니다."),
      reply("rest.break", length + " 수면권을 발급했습니다. 사용하려면 먼저 잠들어 주세요."),
    ];
  }
  const bug = fixBug.exec(wish);
  if (bug) return [
    reply("bug.rename", "‘" + bug[1] + "’ 항목을 전부 ‘알려진 특징’으로 옮겼습니다. 목록이 깨끗하네요."),
    reply("bug.repro", "‘" + bug[1] + "’ 재현을 시도했습니다. 담당자가 보는 앞에서만 정상입니다."),
    reply("bug.fixed", "‘" + bug[1] + "’ 수정 완료. 테스트도 통과했습니다. 오늘은 그냥 믿으세요."),
  ];
  const money = cashAmount.exec(wish);
  if (money) return [
    reply("cash.box", money[1] + " 원 입금 대신 동전으로 보내 드렸습니다. 현관문이 안쪽으로 열리길 바랍니다."),
    reply("cash.receipt", "영수증 경품에 당첨됐습니다. 상품은 ‘" + money[1] + " 원을 받는 기분’입니다."),
  ];
  const object = seeOrLearn.exec(wish);
  if (!object) return [];
  const [, subject, verb] = object;
  if (verb === "보고") return [
    reply("see.postcard", "‘" + subject + "’ 엽서가 도착했습니다. 뒷면을 보세요. ‘여기 진짜 좋다. 윌로우 씀.’"),
    reply("see.curtain", "지금부터 ‘" + subject + "’ 특별 상영입니다. 앞자리 나뭇가지에 시야가 가릴 수 있습니다."),
  ];
  if (verb === "배우고") return [
    reply("learn.lesson", "‘" + subject + "’ 첫 수업입니다. 자기소개로 한 시간이 지났습니다. 다음 주에 봐요."),
    reply("learn.teacher", "‘" + subject + "’ 강의실을 예약했습니다. 강사란에 당신 이름이 적혀 있습니다."),
  ];
  return [
    reply("own.sticker", "‘" + subject + "’ 소유자 스티커입니다. 물건을 발견하면 직접 붙여 주세요."),
    reply("own.warranty", "‘" + subject + "’ 보증서가 먼저 도착했습니다. 보증 기간은 오늘부터입니다."),
  ];
}

function chooseWeighted(options, random) {
  let ticket = random() * options.reduce((sum, option) => sum + option.weight, 0);
  for (const option of options) {
    ticket -= option.weight;
    if (ticket < 0) return option;
  }
  return options[options.length - 1];
}

export class WillowReplyPicker {
  constructor({ rules, generic, periods, storage, random = Math.random }) {
    this.rules = rules;
    this.generic = generic;
    this.periods = periods;
    this.random = random;
    this.storage = storage;
    this.recent = [];
    this.readHistory();
  }

  readHistory() {
    try {
      const value = JSON.parse(this.storage?.getItem(historyKey) ?? "null");
      if (Array.isArray(value)) this.recent = value.filter(id => typeof id === "string").slice(-historyLimit);
    } catch { /* Storage can be unavailable in a WebView. */ }
  }

  remember(id) {
    this.readHistory();
    this.recent = this.recent.filter(previous => previous !== id).concat(id).slice(-historyLimit);
    try { this.storage?.setItem(historyKey, JSON.stringify(this.recent)); } catch { this.storage = null; }
  }

  pick(input) {
    const wish = input.trim().replace(/\s+/g, " ");
    const rule = this.rules.find(entry => entry.test.test(wish));
    const ruleId = rule?.id ?? "generic";
    const classic = rule
      ? rule.outcomes.map((text, i) => reply(rule.id + "." + i, text))
      : this.generic.map(([text, weight], i) => reply("generic." + i, text, weight));
    const specific = rule?.reaction === "void" ? [] : specificReplies(wish);
    this.readHistory();
    const all = [...specific, ...classic];
    let pool = specific.filter(option => !this.recent.includes(option.id));
    if (!pool.length) pool = classic.filter(option => !this.recent.includes(option.id));
    if (!pool.length) {
      const oldest = this.recent.find(id => all.some(option => option.id === id));
      pool = all.filter(option => option.id === oldest);
    }
    const chosen = chooseWeighted(pool, this.random);
    const text = chosen.text.replace(/\{[WP]\}/g, token => {
      if (token === "{P}") return this.periods[Math.floor(this.random() * this.periods.length)];
      return wish.length > 18 ? wish.slice(0, 17) + "…" : wish;
    });
    return { id: chosen.id, ruleId, reaction: rule?.reaction ?? "granted", text };
  }
}
