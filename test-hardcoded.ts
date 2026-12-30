import assert from "node:assert/strict";
import path from "node:path";
import test from "node:test";
import {
  loadHardcodedRules,
  patchJsText,
  prepareHardcodedRules,
  shouldSkipChangelog,
  type HardcodedRule,
} from "./lib/hardcoded.ts";

const ROOT = path.dirname(new URL(import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, "$1"));
const RULE_FILE = path.join(ROOT, "dict", "upstream", "frontend-hardcoded-zh-CN.json");
const TRANSLATED = "测试译文";

function patch(text: string, rules: HardcodedRule[], translated = new Set<string>()) {
  return patchJsText(text, prepareHardcodedRules(rules), translated);
}

test("upstream structural replacement fixture remains safe", () => {
  const cases: Array<{ source: string; text: string; expected: string }> = [
    { source: "Add", text: 'h=c===void 0?"Add":c', expected: 'h=c===void 0?"Add":c' },
    { source: "Add", text: 'Y=h??"Add"', expected: 'Y=h??"Add"' },
    { source: "Copy", text: 'h=l?"Check":"Copy"', expected: 'h=l?"Check":"Copy"' },
    { source: "Tasks", text: 'k=x?"Tasks":"Notification"', expected: 'k=x?"Tasks":"Notification"' },
    { source: "Tasks", text: 'uo=["Code","Tasks","Tool"]', expected: 'uo=["Code","Tasks","Tool"]' },
    { source: "Settings", text: 'var icons={task:"Tasks",app:"Settings"}', expected: 'var icons={task:"Tasks",app:"Settings"}' },
    { source: "Command", text: 'var keys={cmd:"Command",meta:"Command"}', expected: 'var keys={cmd:"Command",meta:"Command"}' },
    { source: "Cancel", text: 't?"End":"Cancel"', expected: 't?"End":"Cancel"' },
    { source: "All", text: 'e[e.All=0]="All"', expected: 'e[e.All=0]="All"' },
    { source: "Verbose", text: 'e[e.Verbose=3]="Verbose"', expected: 'e[e.Verbose=3]="Verbose"' },
    { source: "Application", text: 't==="Application"||t==="Window"', expected: 't==="Application"||t==="Window"' },
    { source: "Medium", text: 'switch(e){case"Medium":return null}', expected: 'switch(e){case"Medium":return null}' },
    { source: "Motion", text: 'if(t==="Motion"&&!a)return hold', expected: 'if(t==="Motion"&&!a)return hold' },
    { source: "Thinking", text: 'statusText==="Thinking"', expected: 'statusText==="Thinking"' },
    { source: "tokens", text: 'var metric="tokens"', expected: 'var metric="tokens"' },
    { source: "ExampleIcon", text: '{name:"ExampleIcon"}', expected: '{name:"ExampleIcon"}' },
    { source: "Capabilities", text: '{label:"Capabilities"}', expected: `{label:"${TRANSLATED}"}` },
    { source: "Get started", text: '{title:"Get started"}', expected: `{title:"${TRANSLATED}"}` },
    { source: "Get started", text: "children:'Get started'", expected: `children:'${TRANSLATED}'` },
    { source: "Get started", text: "children:`Get started`", expected: `children:\`${TRANSLATED}\`` },
  ];
  for (const item of cases) {
    assert.equal(
      patch(item.text, [{ source: item.source, target: TRANSLATED }]).text,
      item.expected,
      item.text,
    );
  }
});

test("object keys, switch labels, lookup operands and comparisons are protected", () => {
  const unchanged = [
    'const t={"Save As":1};',
    'const t={a:1,"Save As":2};',
    'switch(v){case "Save As":break}',
    'const i={Engineering:e(t,{...r["Software Engineer"]})};',
    'const t=x?.title==="Untitled"?void 0:x?.title;',
    'const t=e.find(e=>e.label==="Current limit comes from");',
    'switch(v){case "Theme":break}',
  ];
  for (const text of unchanged) {
    assert.deepEqual(
      patch(text, [
        { source: "Save As", target: "另存为" },
        { source: "Software Engineer", target: "软件工程师" },
        { source: "Untitled", target: "未命名" },
        { source: "Current limit comes from", target: "当前限额来自" },
        { source: "Theme", target: "主题" },
      ]),
      { text, replacements: 0 },
    );
  }
  assert.deepEqual(
    patch('const t=x?"Save As":"Other";', [{ source: "Save As", target: "另存为" }]),
    { text: 'const t=x?"另存为":"Other";', replacements: 1 },
  );
  assert.deepEqual(
    patch('const a=["Theme","Other"];', [{ source: "Theme", target: "主题" }]),
    { text: 'const a=["主题","Other"];', replacements: 1 },
  );
});

test("translated defaultMessage entries stay switchable", () => {
  const source = 'defaultMessage:"Later"';
  const target = 'defaultMessage:"以后"';
  const translated = new Set(["abc"]);
  assert.deepEqual(
    patch(`${source},id:"abc"`, [{ source, target }], translated),
    { text: `${source},id:"abc"`, replacements: 0 },
  );
  assert.deepEqual(
    patch(`${source},id:"def"`, [{ source, target }], translated),
    { text: `${target},id:"def"`, replacements: 1 },
  );
  assert.deepEqual(
    patch(source, [{ source, target }], translated),
    { text: target, replacements: 1 },
  );
});

test("embedded-id defaultMessage rules respect the catalog", () => {
  const source = 'defaultMessage:"Later",id:"abc"';
  const target = 'defaultMessage:"以后",id:"abc"';
  assert.deepEqual(
    patch(source, [{ source, target }], new Set(["abc"])),
    { text: source, replacements: 0 },
  );
  assert.deepEqual(
    patch(source, [{ source, target }], new Set(["def"])),
    { text: target, replacements: 1 },
  );
});

test("defaultMessage fragments follow the enclosing message id", () => {
  const source = String.raw`Couldn\u2019t load`;
  const translated = `defaultMessage:"${source} this list",id:"abc"`;
  assert.deepEqual(
    patch(translated, [{ source, target: "无法加载" }], new Set(["abc"])),
    { text: translated, replacements: 0 },
  );
  const unknown = `defaultMessage:"${source} this list",id:"def"`;
  assert.deepEqual(
    patch(unknown, [{ source, target: "无法加载" }], new Set(["abc"])),
    { text: 'defaultMessage:"无法加载 this list",id:"def"', replacements: 1 },
  );
});

test("release-note bundles are skipped as a unit", () => {
  const release =
    'const e=[{surface:"3p",kind:"fix",text:"Fixed Continue"},' +
    '{surface:"code",kind:"feat",text:"Continue"}];';
  assert.equal(shouldSkipChangelog(release), true);
  assert.deepEqual(
    patch(release, [{ source: "Continue", target: "继续" }]),
    { text: release, replacements: 0 },
  );
  assert.deepEqual(
    patch('const a="Continue";', [{ source: "Continue", target: "继续" }]),
    { text: 'const a="继续";', replacements: 1 },
  );
});

test("protected single-word rules are discarded", () => {
  const words = [
    "Search",
    "Add",
    "Copy",
    "Check",
    "Tasks",
    "Settings",
    "Command",
    "Cancel",
    "Sort",
    "Voice",
    "Default",
    "Arguments",
    "Normal",
    "All",
    "Application",
    "Medium",
    "Motion",
    "Thinking",
    "Verbose",
  ];
  for (const word of words) {
    for (const source of [word, `"${word}"`, `'${word}'`, `\`${word}\``]) {
      assert.deepEqual(prepareHardcodedRules([{ source, target: "测试" }]), [], source);
    }
  }
  assert.deepEqual(prepareHardcodedRules([{ source: "hours", target: "小时" }]), []);
});

test("interpolation must be preserved", () => {
  assert.equal(
    prepareHardcodedRules([{ source: "Delete {count} chats", target: "删除 {count} 个聊天" }]).length,
    1,
  );
  assert.equal(
    prepareHardcodedRules([{ source: "Delete {count} chats", target: "删除聊天" }]).length,
    0,
  );
  assert.equal(
    prepareHardcodedRules([
      {
        source: 'Anyone ${e.kind==="org"?"in":"at"} ${hf(e,t)}',
        target: "${hf(e,t)} 的任何人",
      },
    ]).length,
    0,
  );
});

test("plain targets cannot introduce structural property keys", () => {
  assert.equal(
    prepareHardcodedRules([{ source: "Get started", target: 'label:"开始"' }]).length,
    0,
  );
});

test("target quote characters are compatible with the source literal", () => {
  const text = `const a="Get started",b='Get started',c=\`Get started\`;`;
  const result = patch(text, [{ source: "Get started", target: "开始'使用" }]);
  assert.equal(result.text, `const a="开始'使用",b='Get started',c=\`开始'使用\`;`);
  assert.equal(result.replacements, 2);
});

test("an earlier rule may feed a later rule", () => {
  const text = 'const caption = "Original caption";';
  assert.deepEqual(
    patch(text, [
      { source: "Original caption", target: "New caption" },
      { source: "New caption", target: "新标题" },
    ]),
    { text: 'const caption = "新标题";', replacements: 2 },
  );
});

test("patching is idempotent", () => {
  const rules = [{ source: "Get started", target: "开始使用" }];
  const first = patch('const x="Get started";', rules);
  assert.deepEqual(first, { text: 'const x="开始使用";', replacements: 1 });
  assert.deepEqual(patch(first.text, rules), { text: first.text, replacements: 0 });
});

test("a rejected exact match before an accepted match preserves the prefix", () => {
  const source = String.raw`Reconnecting\u2026`;
  const target = "\u6b63\u5728\u91cd\u65b0\u8fde\u63a5\u2026";
  const text =
    `import x from "./x.js";const a=defaultMessage:"${source}",id:"abc";` +
    `const b=defaultMessage:"${source}",id:"def";`;
  assert.deepEqual(
    patch(text, [{ source, target }], new Set(["abc"])),
    {
      text: text.replace(
        `defaultMessage:"${source}",id:"def"`,
        `defaultMessage:"${target}",id:"def"`,
      ),
      replacements: 1,
    },
  );
});

test("a rejected quoted property key preserves code before a visible literal", () => {
  const text =
    'import x from "./x.js";const labels={"New session":1};' +
    'const title="New session";';
  assert.deepEqual(
    patch(text, [{ source: '"New session"', target: '"\u65b0\u4f1a\u8bdd"' }]),
    {
      text:
        'import x from "./x.js";const labels={"New session":1};' +
        'const title="\u65b0\u4f1a\u8bdd";',
      replacements: 1,
    },
  );
});

test("interleaved accepted and rejected exact matches preserve every segment", () => {
  const text =
    'const a="New session";const labels={"New session":1};' +
    'const b="New session";const more={"New session":2};';
  assert.deepEqual(
    patch(text, [{ source: '"New session"', target: '"\u65b0\u4f1a\u8bdd"' }]),
    {
      text:
        'const a="\u65b0\u4f1a\u8bdd";const labels={"New session":1};' +
        'const b="\u65b0\u4f1a\u8bdd";const more={"New session":2};',
      replacements: 2,
    },
  );
});

test("the real catalog loads and excludes unsafe entries", () => {
  const rules = loadHardcodedRules(RULE_FILE);
  assert.equal(rules.length, 5154);
  const prepared = prepareHardcodedRules(rules);
  assert.ok(prepared.length > 4000, `prepared=${prepared.length}`);
  assert.ok(prepared.some((rule) => rule.source.includes(" ")));
  assert.deepEqual(
    prepared.filter((rule) => rule.source === "Add" || rule.source === '"Add"'),
    [],
  );
  const real = patch('const label="Get started";', rules);
  assert.equal(real.text, 'const label="开始使用";');
});
