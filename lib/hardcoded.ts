import fs from "node:fs";

/**
 * Static frontend replacements for strings that are embedded in Claude's
 * minified JS bundles instead of being looked up through React Intl.
 *
 * The safety rules mirror javaht/claude-desktop-zh-cn's Python patcher:
 * object keys, enum/icon values, switch cases, comparison/lookup operands and
 * already translated defaultMessage entries must not be rewritten. A few
 * additional checks make malformed dictionaries fail closed instead of
 * producing invalid JavaScript or broken interpolation.
 */

export interface HardcodedRule {
  source: string;
  target: string;
}

export type PreparedRuleMode =
  | "plain"
  | "quoted"
  | "default-id"
  | "default-compound"
  | "raw";

export interface PreparedRule {
  source: string;
  target: string;
  mode: PreparedRuleMode;
  quote?: string;
  quotedInner?: string;
  targetInner?: string;
  messageId?: string;
}

const STRUCTURAL_JS_IDENTIFIER_RE = /^[a-z][A-Za-z0-9_]*$/;

// Bare words that are overwhelmingly used as component names, enum values,
// object keys, icon names or modifier identifiers. Upstream deliberately keeps
// these out of the static replacement layer; React Intl still translates the
// visible occurrences that have message IDs.
const STRUCTURAL_JS_LITERAL_REPLACEMENTS = new Set([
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
]);

const STRUCTURAL_COND = String.raw`(?:(?:[^?:"'\x60,;{}]|"[^"]{0,60}"|'[^']{0,60}'|\x60[^\x60]{0,60}\x60){1,120}?)`;
const STRUCTURAL_QUOTED = String.raw`(?:"[^"]{0,80}"|'[^']{0,80}'|\x60[^\x60]{0,80}\x60)`;

const STRUCTURAL_JS_LITERAL_CONTEXT_RE = new RegExp(
  String.raw`(?<![A-Za-z0-9_$-])` +
    String.raw`(?:as|component|displayName|glyph|[\w$-]*[Ii]con(?:Name)?|name|role|type)` +
    String.raw`\s*[:=]\s*` +
    String.raw`(?:(?:` +
    STRUCTURAL_COND +
    String.raw`\?\??\s*` +
    STRUCTURAL_QUOTED +
    String.raw`\s*:\s*)*)` +
    String.raw`(?:` +
    STRUCTURAL_COND +
    String.raw`(?:\?\??)?\s*)?(?:=\s*)?$`,
);

const STRUCTURAL_JS_ALIAS_CONTEXT_RE = new RegExp(
  String.raw`(?<![A-Za-z0-9_$-])[\w$-]*[Ii]con(?:Name)?\s*:\s*(?<alias>[A-Za-z0-9_$]+)\b` +
    String.raw`.*?` +
    String.raw`(?:=\s*\k<alias>\s*===\s*void 0\s*\?\s*` +
    String.raw`|=\s*\k<alias>\s*!==\s*void 0\s*\?\s*\k<alias>\s*:\s*` +
    String.raw`|(?<![A-Za-z0-9_$-])\k<alias>\s*\?\?\s*)$`,
);

const RELEASE_NOTES_ENTRY_RE =
  /surface:"[^"]{1,24}",kind:"(?:feat|fix|improvement)",text:/g;

const QUOTED_SOURCE_RE = /^(["'])([^"'\n]+)\1$/;
const DEFAULT_MESSAGE_RE =
  /^defaultMessage:"((?:[^"\\]|\\.)*)"(?:,id:"([^"]+)")?$/;

const PLAIN_UNSAFE_TARGET_RE =
  /(?:^|[\s,{;])(?:as|component|displayName|glyph|name|role|type|title|label|hint|defaultMessage|id)\s*:/;

const ICU_PLACEHOLDER_RE = /\{([A-Za-z_][A-Za-z0-9_.-]*)(?=[,}])/g;
const TEMPLATE_EXPRESSION_RE = /\$\{\s*([A-Za-z_$][A-Za-z0-9_$]*)/g;

function protectedSource(source: string): boolean {
  if (STRUCTURAL_JS_LITERAL_REPLACEMENTS.has(source)) return true;
  if (
    source.length >= 2 &&
    (source[0] === '"' || source[0] === "'" || source[0] === "`") &&
    source.at(-1) === source[0] &&
    STRUCTURAL_JS_LITERAL_REPLACEMENTS.has(source.slice(1, -1))
  ) {
    return true;
  }
  return false;
}

function isPlainUiTextReplacement(source: string): boolean {
  return (
    !source.includes("\n") &&
    !source.includes('"') &&
    !source.includes("\\") &&
    !source.includes("=") &&
    !source.includes(";")
  );
}

function interpolationNames(text: string): string[] {
  const names: string[] = [];
  for (const match of text.matchAll(ICU_PLACEHOLDER_RE)) names.push(`icu:${match[1]}`);
  for (const match of text.matchAll(TEMPLATE_EXPRESSION_RE)) names.push(`js:${match[1]}`);
  return names.sort();
}

function interpolationsMatch(source: string, target: string): boolean {
  const a = interpolationNames(source);
  const b = interpolationNames(target);
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
  return true;
}

function isSafeTargetForQuote(target: string, quote: string): boolean {
  for (let i = 0; i < target.length; i++) {
    const ch = target[i]!;
    if (ch === "\\") {
      if (i + 1 >= target.length) return false;
      i++;
      continue;
    }
    if (ch === quote) return false;
    if ((ch === "\n" || ch === "\r") && quote !== "`") return false;
  }
  return true;
}

export function loadHardcodedRules(file: string): HardcodedRule[] {
  const raw = JSON.parse(fs.readFileSync(file, "utf8")) as unknown;
  if (!Array.isArray(raw)) {
    throw new Error(`Unsupported hardcoded frontend replacement JSON shape: ${file}`);
  }
  const result: HardcodedRule[] = [];
  for (const [index, item] of raw.entries()) {
    if (
      !Array.isArray(item) ||
      item.length !== 2 ||
      typeof item[0] !== "string" ||
      typeof item[1] !== "string"
    ) {
      throw new Error(
        `Invalid hardcoded frontend replacement entry at ${file}[${index}]: ${JSON.stringify(item)}`,
      );
    }
    result.push({ source: item[0], target: item[1] });
  }
  return result;
}

export function prepareHardcodedRules(rules: HardcodedRule[]): PreparedRule[] {
  const prepared: PreparedRule[] = [];
  for (const rule of rules) {
    const source = rule.source;
    const target = rule.target;
    if (!source || !target || source === target) continue;
    if (STRUCTURAL_JS_IDENTIFIER_RE.test(source) || protectedSource(source)) continue;
    if (!interpolationsMatch(source, target)) continue;

    const plain = isPlainUiTextReplacement(source);
    if (plain && PLAIN_UNSAFE_TARGET_RE.test(target)) continue;

    const quoted = QUOTED_SOURCE_RE.exec(source);
    if (quoted) {
      const quote = quoted[1]!;
      const inner = quoted[2]!;
      const targetInner =
        target.length >= 2 &&
        (target[0] === '"' || target[0] === "'" || target[0] === "`") &&
        target.at(-1) === target[0]
          ? target.slice(1, -1)
          : target;
      if (!isSafeTargetForQuote(targetInner, quote)) continue;
      prepared.push({
        source,
        target,
        mode: "quoted",
        quote,
        quotedInner: inner,
        targetInner,
      });
      continue;
    }

    const defaultMessage = DEFAULT_MESSAGE_RE.exec(source);
    if (defaultMessage) {
      const messageId = defaultMessage[2];
      prepared.push({
        source,
        target,
        mode: messageId ? "default-id" : "default-compound",
        messageId,
      });
      continue;
    }

    prepared.push({
      source,
      target,
      mode: plain ? "plain" : "raw",
    });
  }

  // Longer phrases must run first. JavaScript's sort is stable, matching the
  // upstream Python ordering for equal-length entries.
  return prepared.sort((a, b) => b.source.length - a.source.length);
}

export function shouldSkipChangelog(text: string): boolean {
  RELEASE_NOTES_ENTRY_RE.lastIndex = 0;
  let count = 0;
  while (RELEASE_NOTES_ENTRY_RE.exec(text)) {
    count++;
    if (count >= 2) return true;
  }
  return false;
}

function isStructuralJsLiteralContext(text: string, literalStart: number): boolean {
  const prefix = text.slice(Math.max(0, literalStart - 160), literalStart);
  if (STRUCTURAL_JS_ALIAS_CONTEXT_RE.test(prefix)) return true;
  const shortPrefix = prefix.length > 96 ? prefix.slice(-96) : prefix;
  return STRUCTURAL_JS_LITERAL_CONTEXT_RE.test(shortPrefix);
}

function isQuotedPropertyKey(text: string, start: number, end: number): boolean {
  const after = text.slice(end, end + 8);
  if (!/^\s*:/.test(after)) return false;
  let index = start - 1;
  while (index >= 0 && " \t\r\n".includes(text[index]!)) index--;
  if (index < 0) return true;
  if (text[index] === "{" || text[index] === ",") return true;
  const prefix = text.slice(Math.max(0, start - 16), start);
  return /\bcase\s*$/.test(prefix);
}

function isQuotedLookupOperand(text: string, start: number, _end: number): boolean {
  const before = text.slice(0, start);
  const stripped = before.replace(/[ \t\r\n]+$/, "");
  if (stripped.endsWith("[")) {
    let index = stripped.length - 2;
    while (index >= 0 && " \t\r\n".includes(stripped[index]!)) index--;
    if (index >= 0) {
      const ch = stripped[index]!;
      if (/[\p{L}\p{N}]/u.test(ch) || "_$])'\"`.".includes(ch)) return true;
    }
  }
  if (/(?:===|!==|==|!=)\s*$/.test(before)) return true;
  return /\bcase\s*$/.test(before);
}

function isTranslatedDefaultMessage(
  text: string,
  start: number,
  end: number,
  translatedMessageIds: Set<string>,
): boolean {
  if (translatedMessageIds.size === 0) return false;
  const before = text.slice(Math.max(0, start - 24), start);
  if (!/defaultMessage:\s*$/.test(before)) return false;
  const after = text.slice(end, end + 96);
  const idMatch = /^\s*,\s*id:"([^"]+)"/.exec(after);
  return !!idMatch && translatedMessageIds.has(idMatch[1]!);
}

function defaultMessageIdAt(text: string, position: number): string | null {
  const marker = 'defaultMessage:"';
  const searchStart = Math.max(0, position - 200_000);
  const searchEnd = Math.min(text.length, position + 1);
  const segment = text.slice(searchStart, searchEnd);
  const relative = segment.lastIndexOf(marker);
  if (relative < 0) return null;
  const index = searchStart + relative;
  const contentStart = index + marker.length;
  if (position < contentStart) return null;

  let cursor = contentStart;
  while (cursor < position) {
    if (text[cursor] === "\\") {
      cursor += 2;
      continue;
    }
    if (text[cursor] === '"') return null;
    cursor++;
  }
  cursor = position;
  while (cursor < text.length) {
    if (text[cursor] === "\\") {
      cursor += 2;
      continue;
    }
    if (text[cursor] === '"') break;
    cursor++;
  }
  if (cursor >= text.length) return null;
  const after = text.slice(cursor + 1, cursor + 100);
  const idMatch = /^\s*,\s*id:"([^"]+)"/.exec(after);
  return idMatch ? idMatch[1]! : null;
}

function isTranslatedDefaultMessageContent(
  text: string,
  start: number,
  translatedMessageIds: Set<string>,
): boolean {
  if (translatedMessageIds.size === 0) return false;
  const messageId = defaultMessageIdAt(text, start);
  return messageId !== null && translatedMessageIds.has(messageId);
}

type ExactReplaceAccept = (start: number, end: number) => boolean;

function replaceExact(
  text: string,
  source: string,
  target: string,
  accept?: ExactReplaceAccept,
): { text: string; replacements: number } {
  if (!source || source === target) return { text, replacements: 0 };
  const pieces: string[] = [];
  let cursor = 0;
  let scan = 0;
  let count = 0;
  for (;;) {
    const index = text.indexOf(source, scan);
    if (index < 0) break;
    const end = index + source.length;
    if (!accept || accept(index, end)) {
      pieces.push(text.slice(cursor, index), target);
      cursor = end;
      count++;
    }
    // A rejected match still advances scanning, but never the output cursor:
    // otherwise a later accepted match would silently discard the rejected
    // prefix (including imports and code in minified bundles).
    scan = end;
  }
  if (count === 0) return { text, replacements: 0 };
  pieces.push(text.slice(cursor));
  return { text: pieces.join(""), replacements: count };
}

function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function applyPlainRule(
  text: string,
  rule: PreparedRule,
  translatedMessageIds: Set<string>,
): { text: string; replacements: number } {
  const pattern = new RegExp(`(["'\`])${escapeRegExp(rule.source)}\\1`, "g");
  let replacements = 0;
  const result = text.replace(
    pattern,
    (match: string, quote: string, offset: number): string => {
      if (!isSafeTargetForQuote(rule.target, quote)) return match;
      if (isStructuralJsLiteralContext(text, offset)) return match;
      if (isQuotedPropertyKey(text, offset, offset + match.length)) return match;
      if (isQuotedLookupOperand(text, offset, offset + match.length)) return match;
      if (isTranslatedDefaultMessage(text, offset, offset + match.length, translatedMessageIds)) {
        return match;
      }
      if (isTranslatedDefaultMessageContent(text, offset, translatedMessageIds)) return match;
      if (match === quote + rule.target + quote) return match;
      replacements++;
      return quote + rule.target + quote;
    },
  );
  return { text: replacements ? result : text, replacements };
}

function applyRule(
  text: string,
  rule: PreparedRule,
  translatedMessageIds: Set<string>,
): { text: string; replacements: number } {
  if (rule.mode === "plain") return applyPlainRule(text, rule, translatedMessageIds);

  if (rule.mode === "quoted") {
    const quote = rule.quote!;
    const targetInner = rule.targetInner!;
    if (!isSafeTargetForQuote(targetInner, quote)) return { text, replacements: 0 };
    return replaceExact(text, rule.source, quote + targetInner + quote, (start, end) => {
      if (isStructuralJsLiteralContext(text, start)) return false;
      if (isQuotedPropertyKey(text, start, end)) return false;
      if (isQuotedLookupOperand(text, start, end)) return false;
      if (isTranslatedDefaultMessage(text, start, end, translatedMessageIds)) return false;
      return !isTranslatedDefaultMessageContent(text, start, translatedMessageIds);
    });
  }

  if (rule.mode === "default-id") {
    if (rule.messageId && translatedMessageIds.has(rule.messageId)) {
      return { text, replacements: 0 };
    }
    return replaceExact(text, rule.source, rule.target);
  }

  if (rule.mode === "default-compound") {
    return replaceExact(text, rule.source, rule.target, (_start, end) => {
      if (translatedMessageIds.size === 0) return true;
      const after = text.slice(end, end + 96);
      const idMatch = /^\s*,\s*id:"([^"]+)"/.exec(after);
      return !(idMatch && translatedMessageIds.has(idMatch[1]!));
    });
  }

  return replaceExact(text, rule.source, rule.target, (start) => {
    return !isTranslatedDefaultMessageContent(text, start, translatedMessageIds);
  });
}

export function patchJsText(
  text: string,
  rules: PreparedRule[],
  translatedMessageIds: Set<string>,
): { text: string; replacements: number } {
  if (!text || rules.length === 0 || shouldSkipChangelog(text)) {
    return { text, replacements: 0 };
  }

  // Most bundles contain none of these phrases. Avoid creating regexes or
  // walking every rule in the expensive path for those files.
  let hasCandidate = false;
  for (const rule of rules) {
    if (rule.source && text.includes(rule.source)) {
      hasCandidate = true;
      break;
    }
  }
  if (!hasCandidate) return { text, replacements: 0 };

  let patched = text;
  let replacements = 0;
  for (const rule of rules) {
    // A previous, longer rule can generate the source consumed by a later
    // rule. Recheck against the current text instead of caching matches from
    // the original bundle.
    if (!rule.source || !patched.includes(rule.source)) continue;
    const result = applyRule(patched, rule, translatedMessageIds);
    if (result.replacements > 0) {
      patched = result.text;
      replacements += result.replacements;
    }
  }
  return { text: replacements ? patched : text, replacements };
}
