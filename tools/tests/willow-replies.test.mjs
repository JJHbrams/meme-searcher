import assert from "node:assert/strict";
import { test } from "node:test";
import { WillowReplyPicker } from "../../assets/magical_conch/assets/willow-replies.js";

const config = {
  rules: [
    {id:"time", test:/과거로/, reaction:"void", outcomes:["시간 금지"]},
    {id:"money", test:/돈|월급/, reaction:"granted", outcomes:["기존 돈 대사 A", "기존 돈 대사 B"]},
  ],
  generic: [["‘{W}’ 접수. 대기 {P}.", 1], ["공통 대사", 1]],
  periods: ["다음 생"],
  random: () => 0,
};
function storage() {
  const values = new Map();
  return {values, getItem: key => values.get(key), setItem: (key, value) => values.set(key, value)};
}

test("uses the user's current expression; domain matches and original fallbacks still work", () => {
  const pick = wish => new WillowReplyPicker(config).pick(wish);
  assert.match(pick("월급을 세 배로 올려줘").text, /급여 명세서를 300%/);
  assert.match(pick("용돈 두 배").text, /용돈 기입장을 200%/);
  assert.match(pick("퇴근하고 피자 먹고 싶어").text, /퇴근.*피자/);
  assert.match(pick("오후 3시 반에 퇴근하고 싶어").text, /오후 3시 반 퇴근/);
  assert.match(pick("두 시간만 더 자고 싶어").text, /두 시간/);
  assert.match(pick("무제한 커피 먹고 싶어").text, /커피/);
  assert.match(pick("오로라를 보고 싶어").text, /오로라/);
  assert.match(pick("오류를 고쳐줘").text, /오류/);
  assert.equal(pick("돈 많이 줘").text, "기존 돈 대사 A");
  assert.equal(pick("은하수 건너기").text, "‘은하수 건너기’ 접수. 대기 다음 생.");
  assert.equal(pick("{W} {P}").text, "‘{W} {P}’ 접수. 대기 다음 생.");
  assert.equal(pick("과거로 가서 월급 두 배").reaction, "void");
});

test("only a shown answer counts; repeated wishes cycle through specific and original lines", () => {
  const store = storage();
  const options = {...config, storage:store};
  const picker = new WillowReplyPicker(options);
  const unused = picker.pick("월급 두 배");
  assert.equal(store.values.size, 0);
  assert.equal(picker.pick("월급 두 배").id, unused.id);
  const seen = [];
  for (let i = 0; i < 5; i++) {
    const reopened = new WillowReplyPicker(options);
    const answer = reopened.pick("월급 두 배");
    seen.push(answer.text);
    reopened.remember(answer.id);
  }
  assert.equal(new Set(seen).size, 5);
  assert.deepEqual(seen.slice(-2), config.rules[1].outcomes);
  assert.deepEqual(JSON.parse([...store.values.values()][0]), ["scale.zoom","scale.copies","scale.advance","money.0","money.1"]);
  const changed = new WillowReplyPicker(options).pick("오로라를 보고 싶어");
  assert.match(changed.text, /오로라/);
  assert.doesNotMatch(changed.text, /월급|두 배|지난번/);
});

test("bad or unavailable storage does not prevent a wish or reselect the last reply", () => {
  const store = {getItem: () => "{broken", setItem: () => {throw new Error("unavailable")}};
  const picker = new WillowReplyPicker({...config,storage:store});
  const first = picker.pick("돈"); picker.remember(first.id);
  assert.notEqual(picker.pick("돈").id, first.id);
  assert.equal(picker.pick("과거로").text, "시간 금지");
});
