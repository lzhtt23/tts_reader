#!/usr/bin/env node
/**
 * 桃花源阅读器 · 答疑桥（v1.28.0）
 *
 * 手机上的「问 AI」有两种走法：
 *   A  手机 → DeepSeek（户外，内置精简提示词 12KB）
 *   B  手机 → 本桥 → DeepSeek（在家，读完整 SKILL.md 20KB + 查书目）
 *
 * 桥比 A 多出来的东西只有两样，但都是手机拿不到的：
 *
 * 1. **完整 skill**。手机里是 12KB 的精简版（三条纪律 / 学习五步 / 三类结构 /
 *    引用四层次 / 常见误判）。这里读 20KB 全文，多出来的是 §11 五大导师谱系、
 *    §12 反修防修史、§2/§3 的完整分析路径。改 skill 立即生效，不用重新发 APK。
 *
 * 2. **书目探查**。回答完能说「你库里有没有这本书，去哪读」：
 *    - zhmarx（2381 条标题索引）→ 只能查**书名**，查不到原文内容
 *    - BookOrbit（OPDS 书库）→ 查在不在库里
 *    注意：这两个都不是全文检索，别把「没查到」当成「不存在」。
 *
 * 用法：
 *   node tool/learn_bridge.js                 # 默认 0.0.0.0:8770
 *   node tool/learn_bridge.js --port 8770 --host 0.0.0.0
 *
 * 接口（与手机端 LanBackend 约定）：
 *   GET  /learn/health
 *   POST /learn/ask   {question, bookTitle, chapter, paragraph, quote, context, evidence, history}
 *
 * key 来源优先级：环境变量 DEEPSEEK_API_KEY > 同目录 learn_bridge.env > 空（只做检索不出讲解）
 */

'use strict';

const http = require('http');
const fs = require('fs');
const path = require('path');
const os = require('os');
const { execFile } = require('child_process');

// ── 配置 ──────────────────────────────────────────────────────────────────
const args = process.argv.slice(2);
function arg(name, fallback) {
  const i = args.indexOf(`--${name}`);
  return i >= 0 && args[i + 1] ? args[i + 1] : fallback;
}

const PORT = Number(arg('port', process.env.LEARN_BRIDGE_PORT || 8770));
const HOST = arg('host', process.env.LEARN_BRIDGE_HOST || '0.0.0.0');

/** skill 全文：这是桥存在的首要理由 */
const SKILL_PATH = path.join(
  os.homedir(),
  '.dsh', 'skills', 'marxist-analysis', 'SKILL.md',
);

/** zhmarx 命令行（只查书名，1–3 秒） */
const ZHMARX_DIR = 'D:\\Workspaces\\default-workspace\\zhmarx';
const ZHMARX_CMD = path.join(ZHMARX_DIR, 'zhmarx.cmd');

/** BookOrbit 书目查询 */
const BOOKORBIT_TOOL = 'D:\\Workspaces\\QQ机器人\\tools\\bookorbit.mjs';

const DEEPSEEK_URL = 'https://api.deepseek.com/chat/completions';
const MODEL = 'deepseek-chat';

/** 与手机端 learn_prompt.dart 的 learnPromptVersion 对应 */
const BRIDGE_PROMPT_VERSION = 100;

function loadKey() {
  if (process.env.DEEPSEEK_API_KEY) return process.env.DEEPSEEK_API_KEY.trim();
  const envPath = path.join(__dirname, 'learn_bridge.env');
  try {
    const text = fs.readFileSync(envPath, 'utf8');
    const m = /DEEPSEEK_API_KEY\s*=\s*(.+)/.exec(text);
    if (m) return m[1].trim().replace(/^["']|["']$/g, '');
  } catch { /* 没有就是没有 */ }
  return '';
}

let skillCache = { text: '', at: 0 };

/** 读 SKILL.md；按 mtime 失效，改完不用重启桥 */
function readSkill() {
  try {
    const st = fs.statSync(SKILL_PATH);
    if (skillCache.text && skillCache.at === st.mtimeMs) return skillCache.text;
    const text = fs.readFileSync(SKILL_PATH, 'utf8');
    skillCache = { text, at: st.mtimeMs };
    log(`已加载 skill：${text.length} 字`);
    return text;
  } catch (e) {
    log(`读不到 skill（${SKILL_PATH}）：${e.message}`);
    return '';
  }
}

function log(msg) {
  const t = new Date().toTimeString().slice(0, 8);
  console.log(`[${t}] ${msg}`);
}

// ── 检索：书目探查（不是全文检索）────────────────────────────────────────
function runCmd(cmd, cmdArgs, opts = {}) {
  return new Promise((resolve) => {
    const child = execFile(cmd, cmdArgs, {
      cwd: opts.cwd,
      timeout: opts.timeout || 20000,
      windowsHide: true,
      maxBuffer: 4 * 1024 * 1024,
      env: { ...process.env, PYTHONIOENCODING: 'utf-8' },
    }, (err, stdout, stderr) => {
      resolve({ ok: !err, out: (stdout || '') + (stderr || '') });
    });
  });
}

/** 从问题里抽可能作为书名的关键词（去疑问词后剩下的实词） */
function keywords(question) {
  const noise = ['什么是', '是什么', '为什么', '怎么样', '怎么', '如何', '请问',
    '这个', '那个', '一下', '区别', '关系', '意思', '解释', '讲讲', '说说',
    '吗', '呢', '的', '了', '和', '与', '以及', '还有', '是不是', '怎么回事',
    '能不能', '可不可以'];
  const parts = question
    .split(/[，。？！、；：,\.\?!;:\s（）()《》"“”]+/)
    .map((s) => s.trim())
    .filter(Boolean);
  const out = [];
  for (const raw of parts) {
    let t = raw;
    for (const n of noise) t = t.split(n).join(' ');
    for (const piece of t.split(/\s+/)) {
      if (piece.length >= 2 && piece.length <= 12 && !out.includes(piece)) out.push(piece);
    }
  }
  return out.slice(0, 4);
}

/** zhmarx：2381 条**标题**索引，只回答「库里有没有这本书」 */
async function searchZhmarx(question) {
  if (!fs.existsSync(ZHMARX_CMD)) return [];
  const hits = [];
  for (const kw of keywords(question).slice(0, 2)) {
    const { out } = await runCmd(ZHMARX_CMD, ['search', kw], { cwd: ZHMARX_DIR });
    const m = /命中\s*(\d+)\s*条/.exec(out);
    const n = m ? Number(m[1]) : 0;
    if (n > 0) {
      // 抓前几条书名（格式：序号 [tag] 标题）
      const titles = [...out.matchAll(/^\s*\d+\s+\[[^\]]*\]\s+(.+)$/gm)]
        .map((x) => x[1].trim()).slice(0, 3);
      hits.push({ kw, count: n, titles });
    }
  }
  return hits;
}

/** BookOrbit：书库里有没有（OCR 无关，只查书目） */
async function searchBookOrbit(question) {
  if (!fs.existsSync(BOOKORBIT_TOOL)) return [];
  const hits = [];
  for (const kw of keywords(question).slice(0, 2)) {
    const { out } = await runCmd(process.execPath, [BOOKORBIT_TOOL, '--find', kw, '--json']);
    try {
      const j = JSON.parse(out.slice(out.indexOf('{')));
      if (j && j.status === 'present') hits.push({ kw, status: j.status });
    } catch { /* 输出不是 JSON 就跳过 */ }
  }
  return hits;
}

// ── 提示词拼装 ────────────────────────────────────────────────────────────
function buildSystemPrompt(skill) {
  if (!skill) {
    return '你是读书助手。用户在读马克思主义经典。回答要区分「原文有的」「通常解读」「我的推断」，'
      + '不要编造书名卷次页码。只输出 JSON。';
  }
  // 完整 skill 直接给，但要求它按 JSON 输出——skill 自带「输出格式」章节可能与
  // 手机端渲染器不一致，所以这里追加一段覆盖说明。
  return `${skill}

---
## 输出要求（覆盖上面 skill 里的格式说明）

你是「桃花源阅读器」里的读书助手。请**只输出一个 JSON 对象**，不要 markdown 代码块，不要前后解释。

字段：
{
  "intent": "concept | history | current",
  "concept": "（concept）概念名",
  "example": "（concept）经验切入", "distinction": "差异对比",
  "definition": "命名", "boundary": "边界",
  "event": "（history）事件名", "when": "时间", "actors": ["人物"],
  "whatHappened": "经过", "theoreticalPosition": "理论位置",
  "disputes": ["有争议的点，没有就空数组"],
  "news": "（current）事件", "mechanism": "机制",
  "theoryLocation": "定位到哪个理论环节", "steps": ["分析步骤 2-4 条"],
  "misreadings": ["常见误读 1-3 条"],
  "askBack": {"kind": "retell|counter", "text": "检验理解的问题"},
  "citations": [{"layer": "primary|classic|western|contemporary", "work": "篇目", "locator": "章节段"}],
  "confidence": "机制明确 | 推断 | 原文未答"
}

硬规则：说「马克思认为」前必须能确认在一手文本里；做不到就写「通常的马克思主义解读认为」。
手上没有原文时**不要编造书名、卷次、页码**。`;
}

function buildUserMessage(body) {
  const lines = [];
  lines.push(`【当前阅读位置】《${body.bookTitle || '未知'}》`
    + (body.chapter != null ? `第 ${body.chapter + 1} 章` : '')
    + (body.paragraph != null ? ` 第 ${body.paragraph + 1} 段` : ''));
  if (body.quote) lines.push(`【选中的原文】${String(body.quote).slice(0, 240)}`);
  if (body.context) lines.push(`【本段上下文】${String(body.context).slice(0, 320)}`);
  if (body.evidence) {
    lines.push('');
    lines.push(String(body.evidence).slice(0, 2000));
  }
  lines.push('');
  lines.push(`【我的问题】${body.question}`);
  if (body.quote) {
    lines.push('（若这个问题与上面的选中原文无关，请忽略原文，直接回答问题；'
      + 'intent 按问题本身判断。）');
  }
  return lines.join('\n');
}

/** 书目探查结果拼成一段给模型看（让它能在 furtherReading 里用） */
function buildLibraryBlock(zhmarxHits, orbitHits) {
  if (!zhmarxHits.length && !orbitHits.length) return '';
  const lines = ['【书库探查（仅供建议，不是原文证据）】'];
  for (const h of zhmarxHits) {
    lines.push(`- 本机 marxism 资料库里「${h.kw}」相关书名 ${h.count} 条，例如：`
      + h.titles.join('；'));
  }
  for (const h of orbitHits) {
    lines.push(`- BookOrbit 书库里已有与「${h.kw}」匹配的书`);
  }
  lines.push('（这些只说明"手边有没有这本书"，不能当作"书上是怎么写的"。）');
  return lines.join('\n');
}

// ── 调 DeepSeek ──────────────────────────────────────────────────────────
async function callDeepSeek({ system, user, key, history }) {
  const messages = [{ role: 'system', content: system }];
  for (const h of (history || []).slice(0, 3)) {
    messages.push({ role: 'user', content: String(h.q || '') });
    messages.push({ role: 'assistant', content: String(h.a || '') });
  }
  messages.push({ role: 'user', content: user });

  const body = JSON.stringify({
    model: MODEL,
    messages,
    response_format: { type: 'json_object' },
    temperature: 0.3,
    max_tokens: 2000,
    stream: false,
  });

  // 直连：不继承 HTTP(S)_PROXY（zhmarx 会拉起 mihomo，走代理反而慢/失败）
  const res = await fetch(DEEPSEEK_URL, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      authorization: `Bearer ${key}`,
    },
    body,
  });
  const text = await res.text();
  if (res.status === 401) throw new Error('KEY_INVALID');
  if (res.status === 402 || res.status === 403) throw new Error('NO_BALANCE');
  if (res.status === 429) throw new Error('RATE_LIMIT');
  if (!res.ok) throw new Error(`HTTP ${res.status}: ${text.slice(0, 200)}`);

  const j = JSON.parse(text);
  const content = j?.choices?.[0]?.message?.content;
  if (!content) throw new Error('EMPTY_CONTENT');
  return parseJsonLoose(content);
}

function parseJsonLoose(content) {
  let t = String(content).trim();
  if (t.startsWith('```')) {
    const nl = t.indexOf('\n');
    if (nl > 0) t = t.slice(nl + 1);
    if (t.endsWith('```')) t = t.slice(0, -3);
    t = t.trim();
  }
  const a = t.indexOf('{');
  const b = t.lastIndexOf('}');
  if (a >= 0 && b > a) t = t.slice(a, b + 1);
  return JSON.parse(t);
}

// ── HTTP ─────────────────────────────────────────────────────────────────
function send(res, code, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(code, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(body),
  });
  res.end(body);
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let raw = '';
    req.on('data', (c) => {
      raw += c;
      if (raw.length > 2 * 1024 * 1024) reject(new Error('BODY_TOO_LARGE'));
    });
    req.on('end', () => {
      try { resolve(raw ? JSON.parse(raw) : {}); } catch (e) { reject(e); }
    });
    req.on('error', reject);
  });
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://${req.headers.host || 'localhost'}`);

  if (url.pathname === '/learn/health') {
    const skill = readSkill();
    return send(res, 200, {
      ok: true,
      service: 'taohuayuan-learn-bridge',
      promptVersion: BRIDGE_PROMPT_VERSION,
      hasKey: Boolean(loadKey()),
      skillBytes: skill.length,
      skillPath: SKILL_PATH,
      model: MODEL,
      time: new Date().toISOString(),
    });
  }

  if (url.pathname === '/learn/ask' && req.method === 'POST') {
    const started = Date.now();
    let body;
    try {
      body = await readBody(req);
    } catch (e) {
      return send(res, 400, { ok: false, error: 'BAD_BODY', message: String(e.message) });
    }
    if (!body.question || !String(body.question).trim()) {
      return send(res, 400, { ok: false, error: 'NO_QUESTION' });
    }

    const key = loadKey();
    if (!key) {
      return send(res, 200, {
        ok: false,
        error: 'NO_KEY',
        message: '桥没有配置 DeepSeek key（环境变量 DEEPSEEK_API_KEY 或 tool/learn_bridge.env）',
      });
    }

    try {
      const skill = readSkill();
      // 书目探查：只查书名/在不在库里，不当原文证据
      const [zx, ob] = await Promise.all([
        searchZhmarx(String(body.question)).catch(() => []),
        searchBookOrbit(String(body.question)).catch(() => []),
      ]);
      const libraryBlock = buildLibraryBlock(zx, ob);

      const system = buildSystemPrompt(skill);
      const user = buildUserMessage({
        ...body,
        evidence: [body.evidence, libraryBlock].filter(Boolean).join('\n\n'),
      });

      const answer = await callDeepSeek({
        system, user, key, history: body.history,
      });
      answer.promptVersion = BRIDGE_PROMPT_VERSION;
      // 桥有完整 skill，但没有「你书里的原文」——原文由手机随请求发来，
      // 有就说明这次回答有本地支撑，没有就如实标 gap。
      answer.gap = !String(body.evidence || '').includes('本书原文');

      log(`ask ok  intent=${answer.intent} 有证据=${!answer.gap} `
        + `skill=${skill.length}字 zhmarx=${zx.length} orbit=${ob.length} `
        + `${Date.now() - started}ms`);
      return send(res, 200, { ok: true, answer, meta: {
        elapsedMs: Date.now() - started,
        skillBytes: skill.length,
        zhmarxHits: zx.length,
        orbitHits: ob.length,
      } });
    } catch (e) {
      const code = String(e.message);
      log(`ask fail: ${code.slice(0, 160)}`);
      const map = {
        KEY_INVALID: '桥用的 API key 无效',
        NO_BALANCE: '余额不足或没有权限',
        RATE_LIMIT: '请求太频繁，稍后再试',
        EMPTY_CONTENT: '模型返回空内容',
      };
      const known = map[code];
      return send(res, known ? 200 : 500, {
        ok: false,
        error: known ? code : 'UPSTREAM',
        message: known || `调用失败：${code.slice(0, 200)}`,
      });
    }
  }

  return send(res, 404, { ok: false, error: 'NOT_FOUND', path: url.pathname });
});

server.listen(PORT, HOST, () => {
  const skill = readSkill();
  log(`答疑桥已启动 http://${HOST}:${PORT}`);
  log(`  skill  ${skill.length} 字  (${SKILL_PATH})`);
  log(`  key    ${loadKey() ? '已配置' : '未配置（只做检索）'}`);
  log(`  接口   GET /learn/health   POST /learn/ask`);
  const ifaces = os.networkInterfaces();
  for (const name of Object.keys(ifaces)) {
    for (const it of ifaces[name] || []) {
      if (it.family === 'IPv4' && !it.internal) {
        log(`  手机填 → http://${it.address}:${PORT}`);
      }
    }
  }
});
