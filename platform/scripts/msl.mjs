// Compiles a Lerping shader, written in Metal's language, to the browser's
// (WGSL), so the .metal file stays the only copy of a screensaver.
//
// It takes the part of Metal the shaders use and refuses the rest by line
// number: nothing is passed through in the hope that it means the same thing.
// The two languages differ mostly in what they leave unsaid. Metal converts
// numbers, splats scalars, overloads functions, writes to swizzles and to its
// own arguments, and passes by reference. WGSL does none of that, so every
// expression here carries its type and those are written out.

export class ShaderError extends Error {}
const fail = (message, line) => { throw new ShaderError(line ? `line ${line}: ${message}` : message); };

// --- Text to tokens ---------------------------------------------------------

const TOKEN = /\s+|([A-Za-z_]\w*(?:::[A-Za-z_]\w*)*)|(0[xX][0-9a-fA-F]+[uU]?|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?[fFhHuU]?)|(<<=|>>=|\+\+|--|&&|\|\||<<|>>|[-+*/%&|^=!<>]=|\[\[|\]\]|[-+*/%&|^=!<>~?:;,.(){}[\]])/y;

function tokenize(text, line) {
  const out = [];
  TOKEN.lastIndex = 0;
  while (TOKEN.lastIndex < text.length) {
    const at = TOKEN.lastIndex, match = TOKEN.exec(text);
    if (!match) fail(`cannot read ${JSON.stringify(text.slice(at, at + 12))}`, line);
    if (match[1]) out.push({ k: "id", v: match[1].replace(/^metal::/, ""), line });
    else if (match[2]) out.push({ k: "num", v: match[2], line });
    else if (match[3]) out.push({ k: "op", v: match[3], line });
  }
  return out;
}

/// Runs the preprocessor. Line numbers restart where the prelude says so.
function preprocess(source) {
  const text = source.replace(/\/\*[\s\S]*?\*\//g, (c) => c.replace(/[^\n]/g, " ")).replace(/\/\/.*/g, "")
    .replace(/\\\r?\n/g, " ");
  const macros = new Map(), out = [], live = [];
  let number = 0;
  function expand(tokens, hidden = new Set()) {
    const done = [];
    for (let i = 0; i < tokens.length; i++) {
      const token = tokens[i], macro = token.k === "id" && !hidden.has(token.v) && macros.get(token.v);
      if (!macro) { done.push(token); continue; }
      let body = macro.body;
      if (macro.params) {
        if (tokens[i + 1]?.v !== "(") { done.push(token); continue; }
        const args = [[]];
        let depth = 0;
        for (i += 2; ; i++) {
          if (!tokens[i]) fail(`unfinished call of ${token.v}`, token.line);
          const { v } = tokens[i];
          if (v === ")" && !depth) break;
          if (v === "," && !depth) { args.push([]); continue; }
          depth += v === "(" ? 1 : v === ")" ? -1 : 0;
          args.at(-1).push(tokens[i]);
        }
        body = body.flatMap((t) => macro.params.includes(t.v) ? expand(args[macro.params.indexOf(t.v)] ?? [], hidden) : [t]);
      }
      done.push(...expand(body.map((t) => ({ ...t, line: token.line })), new Set([...hidden, token.v])));
    }
    return done;
  }
  const truth = (rest, line) => {
    const known = rest.replace(/defined\s*\(?\s*(\w+)\s*\)?/g, (_, name) => macros.has(name) ? "1" : "0");
    const value = expand(tokenize(known, line)).map((t) => t.k === "id" ? "0" : t.v).join(" ");
    if (!/^[\d\s=!<>&|()+*/-]*$/.test(value)) fail(`cannot evaluate #if ${rest}`, line);
    return Boolean(Function(`return (${value})`)());
  };
  for (const row of text.split("\n")) {
    number++;
    const [, word, rest = ""] = row.match(/^\s*#\s*(\w+)\s*(.*)$/) ?? [];
    const on = live.every((branch) => branch.on);
    if (!word) { if (on) out.push(...tokenize(row, number)); continue; }
    if (word === "ifdef" || word === "ifndef" || word === "if") {
      const on = word === "if" ? truth(rest, number) : macros.has(rest.trim()) === (word === "ifdef");
      live.push({ on, taken: on });
    } else if (word === "else" || word === "elif") {
      const branch = live.at(-1);
      branch.on = !branch.taken && (word === "else" || truth(rest, number));
      branch.taken ||= branch.on;
    } else if (word === "endif") live.pop();
    else if (!on || word === "include" || word === "pragma") continue;
    else if (word === "line") number = Number(rest) - 1;
    else if (word === "undef") macros.delete(rest.trim());
    else if (word === "define") {
      const [, name, params, body] = rest.match(/^(\w+)(?:\(([^)]*)\))?\s*(.*)$/);
      macros.set(name, { params: params === undefined ? null : params.split(",").map((p) => p.trim()), body: tokenize(body, number) });
    } else fail(`#${word} is not supported`, number);
  }
  return expand(out);
}

// --- Types ------------------------------------------------------------------
// A type is the text WGSL has for it.

const SCALARS = { float: "f32", half: "f32", int: "i32", short: "i32", char: "i32", uint: "u32", ushort: "u32", uchar: "u32", uint8_t: "u32", uint16_t: "u32", bool: "bool", void: "void", sampler: "sampler" };
const LETTER = { f32: "f", i32: "i", u32: "u" };
const vec = (scalar, n) => n === 1 ? scalar : scalar === "bool" ? `vec${n}<bool>` : `vec${n}${LETTER[scalar]}`;
const TYPES = new Map(Object.entries(SCALARS));
for (const [metal, scalar] of Object.entries(SCALARS)) {
  if (scalar === "void" || scalar === "sampler") continue;
  for (const n of [2, 3, 4]) TYPES.set(metal + n, vec(scalar, n));
}
for (const metal of ["float", "half"]) for (const c of [2, 3, 4]) for (const r of [2, 3, 4]) TYPES.set(`${metal}${c}x${r}`, `mat${c}x${r}f`);

const VEC = /^vec([234])(f|i|u|<bool>)$/, MAT = /^mat([234])x([234])f$/, ARRAY = /^array<(.*), *(\w+)>$/;
const sizeOf = (t) => VEC.test(t) ? Number(t[3]) : 1;
const scalarOf = (t) => VEC.test(t) ? { f: "f32", i: "i32", u: "u32", "<": "bool" }[t[4]] : t;
const isNumber = (t) => /^(f32|i32|u32|bool)$/.test(scalarOf(t));
const RANK = { bool: 0, i32: 1, u32: 2, f32: 3 };
const wider = (a, b) => RANK[a] >= RANK[b] ? a : b;

// --- Tokens to a tree -------------------------------------------------------

const QUALIFIERS = new Set(["static", "inline", "const", "constexpr", "constant", "thread", "device", "fragment", "vertex", "kernel", "volatile"]);
const LEVELS = [["||"], ["&&"], ["|"], ["^"], ["&"], ["==", "!="], ["<", ">", "<=", ">="], ["<<", ">>"], ["+", "-"], ["*", "/", "%"]];
const ASSIGN = new Set(["=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="]);

function parse(tokens) {
  let at = 0;
  const structs = new Map(), functions = [], constants = [], templates = new Set();
  let typeParams = new Set();
  const peek = (n = 0) => tokens[at + n]?.v;
  const line = () => tokens[Math.min(at, tokens.length - 1)]?.line;
  const take = () => tokens[at++] ?? fail("the shader ends too soon", line());
  const is = (v) => peek() === v && tokens[at].k !== "num";
  const accept = (v) => is(v) && Boolean(++at);
  const need = (v) => accept(v) || fail(`expected ${v}, found ${peek()}`, line());
  const name = () => { const t = take(); return t.k === "id" ? t.v : fail(`expected a name, found ${t.v}`, t.line); };
  const isType = (v) => TYPES.has(v) || structs.has(v) || typeParams.has(v) || /^texture2d(_array)?$/.test(v);

  function attributes() {
    const found = {};
    while (accept("[[")) {
      do {
        const key = name();
        found[key] = accept("(") ? Number(take().v) : true;
        if (found[key] !== true) need(")");
      } while (accept(","));
      need("]]");
    }
    return found;
  }
  function type() {
    const quals = new Set();
    while (QUALIFIERS.has(peek())) quals.add(take().v);
    const at = line(), word = name();
    if (!isType(word)) fail(`unknown type ${word}`, at);
    let of = TYPES.get(word) ?? word;
    if (word === "texture2d") {
      need("<");
      of = `texture_2d<${TYPES.get(name())}>`;
      if (accept(",")) name();
      need(">");
    } else if (word === "texture2d_array") fail("texture arrays are not supported", at);
    while (QUALIFIERS.has(peek())) quals.add(take().v);
    return { of, quals };
  }
  function dims() {
    const sizes = [];
    while (accept("[")) { sizes.push(is("]") ? null : expression()); need("]"); }
    return sizes;
  }

  // Expressions.
  function braces() {
    const at = line(), items = [];
    need("{");
    while (!is("}")) { items.push(is("{") ? braces() : assignment()); if (!accept(",")) break; }
    need("}");
    return { k: "list", items, line: at };
  }
  function args() {
    const list = [];
    need("(");
    while (!is(")")) { list.push(is("{") ? braces() : assignment()); if (!accept(",")) break; }
    need(")");
    return list;
  }
  function primary() {
    const token = take(), { line } = token;
    if (token.k === "num") return { k: "num", v: token.v, line };
    if (token.v === "(") {
      if (isType(peek()) && peek(1) === ")") {
        const of = type().of;
        need(")");
        return { k: "make", of, args: [unary()], line };
      }
      const inner = expression();
      need(")");
      return inner;
    }
    if (token.k !== "id") fail(`unexpected ${token.v}`, line);
    if (token.v === "true" || token.v === "false") return { k: "bool", v: token.v, line };
    if (token.v === "as_type") {
      need("<");
      const { of } = type();
      need(">");
      return { k: "call", name: "as_type", of, args: args(), line };
    }
    if (isType(token.v)) {
      const of = TYPES.get(token.v) ?? token.v;
      return is("{") ? { ...braces(), of } : { k: "make", of, args: args(), line };
    }
    if (templates.has(token.v) && accept("<")) {
      const given = [];
      do given.push(binary(7)); while (accept(","));
      need(">");
      return { k: "call", name: token.v, given, args: args(), line };
    }
    return is("(") ? { k: "call", name: token.v, args: args(), line } : { k: "name", v: token.v, line };
  }
  function postfix() {
    let e = primary();
    for (;;) {
      const at = line();
      if (accept(".")) {
        const member = name();
        e = is("(") ? { k: "method", of: e, name: member, args: args(), line: at } : { k: "member", of: e, name: member, line: at };
      } else if (accept("[")) { e = { k: "index", of: e, i: expression(), line: at }; need("]"); }
      else if (is("++") || is("--")) e = { k: "step", op: take().v[0], of: e, after: true, line: at };
      else return e;
    }
  }
  function unary() {
    const at = line();
    if (is("++") || is("--")) return { k: "step", op: take().v[0], of: unary(), line: at };
    if (is("-") || is("+") || is("!") || is("~")) return { k: "unary", op: take().v, of: unary(), line: at };
    return postfix();
  }
  function binary(level = 0) {
    if (level === LEVELS.length) return unary();
    let left = binary(level + 1);
    while (LEVELS[level].includes(peek())) {
      const { v: op, line } = take();
      left = { k: "binary", op, a: left, b: binary(level + 1), line };
    }
    return left;
  }
  function assignment() {
    const left = binary(), at = line();
    if (accept("?")) {
      const yes = assignment();
      need(":");
      return { k: "choose", test: left, yes, no: assignment(), line: at };
    }
    if (ASSIGN.has(peek())) return { k: "assign", op: take().v.slice(0, -1), to: left, from: is("{") ? braces() : assignment(), line: at };
    return left;
  }
  function expression() {
    const first = assignment();
    if (!is(",")) return first;
    const items = [first], at = line();
    while (accept(",")) items.push(assignment());
    return { k: "comma", items, line: at };
  }

  // Statements.
  function declaration() {
    const at = line(), base = type(), items = [];
    do {
      const item = { name: name(), dims: dims(), init: null, line: line() };
      if (base.of === "sampler") item.init = { k: "sampler", args: args() };
      else if (accept("=")) item.init = is("{") ? braces() : assignment();
      else if (is("{")) item.init = braces();
      else if (is("(")) item.init = { k: "make", of: base.of, args: args(), line: at };
      items.push(item);
    } while (accept(","));
    return { k: "declare", ...base, items, line: at };
  }
  const isDeclaration = () => QUALIFIERS.has(peek()) || (isType(peek()) && tokens[at + 1]?.k === "id") || /^texture2d/.test(peek());
  function statement() {
    const at = line();
    if (is("{")) return block();
    if (accept(";")) return { k: "block", body: [], line: at };
    if (accept("if")) {
      need("(");
      const test = expression();
      need(")");
      const yes = statement();
      return { k: "if", test, yes, no: accept("else") ? statement() : null, line: at };
    }
    if (accept("for")) {
      need("(");
      const init = is(";") ? null : isDeclaration() ? declaration() : { k: "do", e: expression(), line: at };
      need(";");
      const test = is(";") ? null : expression();
      need(";");
      const next = is(")") ? null : expression();
      need(")");
      return { k: "for", init, test, next, body: statement(), line: at };
    }
    if (accept("while")) {
      need("(");
      const test = expression();
      need(")");
      return { k: "for", init: null, test, next: null, body: statement(), line: at };
    }
    if (accept("do")) {
      const body = statement();
      need("while"); need("(");
      const test = expression();
      need(")"); need(";");
      return { k: "until", body, test, line: at };
    }
    if (accept("switch")) {
      need("(");
      const on = expression(), cases = [];
      need(")"); need("{");
      while (!accept("}")) {
        const labels = [];
        while (is("case") || is("default")) { labels.push(take().v === "case" ? binary() : null); need(":"); }
        if (!labels.length) fail("expected case", line());
        const body = [];
        while (!is("case") && !is("default") && !is("}")) body.push(statement());
        cases.push({ labels, body });
      }
      return { k: "switch", on, cases, line: at };
    }
    if (accept("return")) { const e = is(";") ? null : is("{") ? braces() : expression(); need(";"); return { k: "return", e, line: at }; }
    if (is("break") || is("continue")) { const k = take().v; need(";"); return { k, line: at }; }
    if (is("(") && peek(1) === "void" && peek(2) === ")") { while (!accept(";")) take(); return { k: "block", body: [], line: at }; }
    const s = isDeclaration() ? declaration() : { k: "do", e: expression(), line: at };
    need(";");
    return s;
  }
  function block() {
    const at = line(), body = [];
    need("{");
    while (!accept("}")) body.push(statement());
    return { k: "block", body, line: at };
  }

  // The top level.
  while (at < tokens.length) {
    const start = line();
    if (accept(";")) continue;
    if (accept("using")) { while (!accept(";")) take(); continue; }
    if (accept("struct")) {
      const title = name(), fields = [];
      structs.set(title, fields);
      need("{");
      while (!accept("}")) {
        const base = type();
        do { fields.push({ name: name(), of: base.of, dims: dims() }); attributes(); } while (accept(","));
        need(";");
      }
      need(";");
      continue;
    }
    let generic = null;
    if (accept("template")) {
      generic = [];
      need("<");
      do {
        const kind = name(), param = name();
        generic.push({ kind, name: param });
        if (kind === "typename" || kind === "class") typeParams.add(param);
      } while (accept(","));
      need(">");
    }
    const base = type(), title = name();
    if (!is("(")) {
      let next = title;
      do {
        const item = { name: next, of: base.of, dims: dims(), line: start };
        need("=");
        item.init = is("{") ? braces() : assignment();
        constants.push(item);
      } while (accept(",") && (next = name()));
      need(";");
      continue;
    }
    const params = [];
    need("(");
    while (!is(")")) {
      const p = type();
      const ref = accept("&"), pointer = !ref && accept("*");
      // `thread float (&list)[4]`, an array by reference.
      const wrapped = !ref && !pointer && accept("(") && need("&");
      const param = { name: name(), of: p.of, quals: p.quals, ref: ref || Boolean(wrapped), pointer, line: line() };
      if (wrapped) need(")");
      param.dims = dims();
      param.attributes = attributes();
      if (accept("=")) param.init = assignment();
      params.push(param);
      if (!accept(",")) break;
    }
    need(")");
    if (generic) templates.add(title);
    if (!accept(";")) functions.push({ name: title, of: base.of, quals: base.quals, params, generic, body: block(), line: start });
    typeParams = new Set();
  }
  return { structs, functions, constants };
}

// --- The tree to WGSL -------------------------------------------------------

const RESERVED = new Set(`alias break case const const_assert continue continuing default diagnostic discard else enable false fn for if let loop override requires return struct switch true var while
NULL Self abstract active alignas alignof as asm asm_fragment async attribute auto await become cast catch class co_await co_return co_yield coherent column_major common compile compile_fragment concept const_cast consteval constexpr constinit crate debugger decltype delete demote demote_to_helper do dynamic_cast enum explicit export extends extern external fallthrough filter final finally friend from fxgroup get goto groupshared highp impl implements import inline instanceof interface layout lowp macro macro_rules match mediump meta mod module move mut mutable namespace new nil noexcept noinline nointerpolation non_coherent noncoherent noperspective null nullptr of operator package packoffset pass patch pixelfragment precise precision premerge priv protected pub public readonly ref regardless register reinterpret_cast require resource restrict self set shared sizeof smooth snorm static static_assert static_cast std subroutine super target template this thread_local throw trait try type typedef typeid typename typeof union unless unorm unsafe unsized use using varying virtual volatile wgsl where with writeonly yield
abs acos acosh all any arrayLength asin asinh atan atan2 atanh bitcast ceil clamp cos cosh countOneBits cross degrees determinant distance dot dpdx dpdy exp exp2 faceForward floor fma fract frexp fwidth inverseSqrt ldexp length log log2 max min mix modf normalize pow radians reflect refract round saturate select sign sin sinh smoothstep sqrt step tan tanh textureDimensions textureLoad textureNumLevels textureSample textureSampleLevel transpose trunc
array atomic bool f16 f32 i32 u32 ptr sampler vec2 vec3 vec4 function private workgroup uniform storage read write read_write position main`.split(/\s+/));
const safe = (name) => RESERVED.has(name) || TYPES.has(name) || /^(vec|mat)\d/.test(name) || name.startsWith("__") ? `${name.replace(/^_+/, "")}_` : name;

const NUMBERS = { M_PI_F: Math.PI, M_PI_2_F: Math.PI / 2, M_1_PI_F: 1 / Math.PI, M_E_F: Math.E, M_SQRT2_F: Math.SQRT2, M_SQRT1_2_F: Math.SQRT1_2 };
const HELPERS = {
  // Metal rounds a half away from zero; WGSL rounds it to even.
  lerp_round: (t) => `(x: ${t}) -> ${t} { return sign(x) * floor(abs(x) + 0.5); }`,
  lerp_copysign: (t) => `(x: ${t}, y: ${t}) -> ${t} { return bitcast<${t}>((bitcast<${vec("u32", sizeOf(t))}>(x) & ${splat("0x7fffffffu", "u32", sizeOf(t))}) | (bitcast<${vec("u32", sizeOf(t))}>(y) & ${splat("0x80000000u", "u32", sizeOf(t))})); }`,
  lerp_quad_sum: (t) => `(x: ${t}) -> ${t} { return x + quadSwapX(x) + quadSwapY(x) + quadSwapDiagonal(x); }`,
  lerp_quad_min: (t) => `(x: ${t}) -> ${t} { return min(min(x, quadSwapX(x)), min(quadSwapY(x), quadSwapDiagonal(x))); }`,
  lerp_quad_max: (t) => `(x: ${t}) -> ${t} { return max(max(x, quadSwapX(x)), max(quadSwapY(x), quadSwapDiagonal(x))); }`,
  lerp_quad_from: (t) => `(x: ${t}, which: u32) -> ${t} { let all = array(quadBroadcast(x, 0u), quadBroadcast(x, 1u), quadBroadcast(x, 2u), quadBroadcast(x, 3u)); return all[min(which, 3u)]; }`,
  lerp_quad_before: (t) => `(x: ${t}) -> ${t} { let all = array(quadBroadcast(x, 0u), quadBroadcast(x, 1u), quadBroadcast(x, 2u)); var sum = ${t}(); for (var i = 0u; i < lerp_quad; i++) { sum += all[i]; } return sum; }`,
  lerp_exponent: (t) => `(x: ${t}) -> ${vec("u32", sizeOf(t))} { return bitcast<${vec("u32", sizeOf(t))}>(x) & ${splat("0x7fffffffu", "u32", sizeOf(t))}; }`,
};
function splat(code, scalar, n) { return n === 1 ? code : `${vec(scalar, n)}(${code})`; }

const SAME = { sin: "sin", cos: "cos", tan: "tan", asin: "asin", acos: "acos", atan: "atan", sinh: "sinh", cosh: "cosh", tanh: "tanh", asinh: "asinh", acosh: "acosh", atanh: "atanh", exp: "exp", exp2: "exp2", log: "log", log2: "log2", sqrt: "sqrt", rsqrt: "inverseSqrt", floor: "floor", ceil: "ceil", fract: "fract", trunc: "trunc", rint: "round", saturate: "saturate", normalize: "normalize", dfdx: "dpdx", dfdy: "dpdy", fwidth: "fwidth", radians: "radians", degrees: "degrees", sign: "sign" };
const MANY = { pow: "pow", powr: "pow", atan2: "atan2", step: "step", mix: "mix", smoothstep: "smoothstep", fma: "fma", reflect: "reflect", min: "min", max: "max", fmin: "min", fmax: "max", clamp: "clamp", cross: "cross" };
// Work a pixel shares with others: the ones the GPU runs beside it, and the
// square of four it is in. Browsers call this feature "subgroups".
const SHARED = { simd_sum: "subgroupAdd", simd_min: "subgroupMin", simd_max: "subgroupMax", simd_prefix_exclusive_sum: "subgroupExclusiveAdd" };
const QUAD = { quad_sum: "lerp_quad_sum", quad_min: "lerp_quad_min", quad_max: "lerp_quad_max", quad_prefix_exclusive_sum: "lerp_quad_before", quad_shuffle: "lerp_quad_from" };
const SAMPLER = { "filter::linear": ["filter", "linear"], "filter::nearest": ["filter", "nearest"], "mip_filter::linear": ["mip", "linear"], "mip_filter::nearest": ["mip", "nearest"], "address::clamp_to_edge": ["address", "clamp-to-edge"], "address::clamp_to_zero": ["address", "clamp-to-edge"], "address::repeat": ["address", "repeat"], "address::mirrored_repeat": ["address", "mirror-repeat"], "coord::normalized": [] };

/// Compiles `source`, which must define `lerpMain`. Returns the WGSL, the
/// optional browser features it needs, and what has to be bound for it:
/// `uniforms`, by buffer number, with every field's place; `textures`, by
/// number; `samplers`, in order from binding 20; and `tables`, long lists of
/// numbers, in order from binding 30.
export function compile(source) {
  const { structs, functions, constants } = parse(preprocess(source));
  const out = { structs: [], constants: [], functions: [] };
  const globals = new Map(Object.entries(NUMBERS).map(([name, n]) => [name, { c: `${n}f`, t: "f32", fixed: true }])), byName = Map.groupBy(functions, (f) => f.name);
  const samplers = [], helpers = new Map(), made = new Map(), bound = new Map();
  let temporary = 0, pre = [], shares = false;
  const temp = () => `_t${++temporary}`;

  // Constants whose value is a whole number, for the sizes of arrays.
  const known = new Map();
  function whole(e, scope) {
    if (!e) return null;
    if (e.k === "num") return /^(0[xX][\da-fA-F]+|\d+)[uU]?$/.test(e.v) ? Number(e.v.replace(/[uU]$/, "")) : null;
    if (e.k === "name") return scope?.get(e.v)?.whole ?? (scope?.get(e.v) ? null : known.get(e.v) ?? null);
    if (e.k === "unary" && e.op === "-") { const v = whole(e.of, scope); return v === null ? null : -v; }
    if (e.k !== "binary") return null;
    const a = whole(e.a, scope), b = whole(e.b, scope);
    if (a === null || b === null) return null;
    return { "+": a + b, "-": a - b, "*": a * b, "/": Math.trunc(a / b), "%": a % b, "<<": a << b }[e.op] ?? null;
  }
  function sized(of, dims, init, scope, line) {
    const sizes = dims.map((d, i) => d === null && i === 0 && init?.k === "list" ? init.items.length : whole(d, scope) ?? fail("an array's size must be a constant", line));
    return sizes.reduceRight((inner, n) => `array<${inner}, ${n}>`, of);
  }

  // A value: its text, its type, and whether it is a plain literal.
  const value = (c, t, extra) => ({ c, t, ...extra });
  function to(x, t, line) {
    if (x.t === t) return x;
    const from = scalarOf(x.t), want = scalarOf(t);
    if (!isNumber(x.t) || !isNumber(t)) fail(`cannot turn ${x.t} into ${t}`, line);
    if (sizeOf(x.t) !== sizeOf(t) && sizeOf(x.t) !== 1) fail(`cannot turn ${x.t} into ${t}`, line);
    if (sizeOf(x.t) === sizeOf(t) && sizeOf(t) > 1) return value(`${t}(${x.c})`, t);
    let { c } = x;
    if (from !== want) {
      if (x.literal && want === "f32") c = /^0x/i.test(c) ? `${Number(c.replace(/[iu]$/, ""))}f` : c.replace(/[iu]$/, "f");
      else if (x.literal && want !== "bool" && from !== "f32") c = c.replace(/[iu]$/, want[0]);
      else c = `${want}(${c})`;
    }
    return sizeOf(t) === 1 ? value(c, t, { literal: x.literal }) : value(`${t}(${c})`, t);
  }
  /// The type Metal gives an operation on these.
  function common(list, line, least = "bool") {
    if (list.some((x) => !isNumber(x.t))) fail(`cannot combine ${list.map((x) => x.t).join(" and ")}`, line);
    const n = Math.max(...list.map((x) => sizeOf(x.t)));
    if (list.some((x) => sizeOf(x.t) !== 1 && sizeOf(x.t) !== n)) fail(`cannot combine ${list.map((x) => x.t).join(" and ")}`, line);
    // A literal beside a vector takes the vector's kind, and a whole one beside an unsigned stays unsigned.
    return vec(list.map((x) => scalarOf(x.t)).reduce(wider, least), n);
  }
  const helper = (name, t) => {
    const title = `${name}_${t.replace(/\W/g, "")}`;
    if (!helpers.has(title)) helpers.set(title, `fn ${title}${HELPERS[name](t)}`);
    return title;
  };

  function literal(text) {
    if (/^0x/i.test(text)) return value(/u$/i.test(text) ? text.toLowerCase() : `${text}${Number(text) > 0x7fffffff ? "u" : "i"}`, /u$/i.test(text) || Number(text) > 0x7fffffff ? "u32" : "i32", { literal: true });
    if (/u$/i.test(text)) return value(text.toLowerCase(), "u32", { literal: true });
    if (/^\d+$/.test(text)) return Number(text) > 0x7fffffff ? value(`${text}u`, "u32", { literal: true }) : value(`${Number(text)}i`, "i32", { literal: true });
    return value(`${text.replace(/[fh]$/i, "")}f`, "f32", { literal: true });
  }

  function lookup(name, scope, line) {
    const found = scope.get(name) ?? globals.get(name);
    return found ?? fail(`${name} is not defined`, line);
  }
  const read = (entry) => value(entry.pointer ? `(*${entry.c})` : entry.c, entry.t);

  function arithmetic(op, a, b, line) {
    if (["&&", "||"].includes(op)) return value(`(${to(a, "bool", line).c} ${op} ${to(b, "bool", line).c})`, "bool");
    if (MAT.test(a.t) || MAT.test(b.t)) {
      const [, ac, ar] = a.t.match(MAT) ?? [], [, bc, br] = b.t.match(MAT) ?? [];
      if (op === "*" && ac && bc && ac === br) return value(`(${a.c} * ${b.c})`, `mat${bc}x${ar}f`);
      if (op === "*" && ac && sizeOf(b.t) === Number(ac)) return value(`(${a.c} * ${b.c})`, vec("f32", Number(ar)));
      if (op === "*" && bc && sizeOf(a.t) === Number(br)) return value(`(${a.c} * ${b.c})`, vec("f32", Number(bc)));
      if (op === "*" && ac && sizeOf(b.t) === 1) return value(`(${a.c} * ${to(b, "f32", line).c})`, a.t);
      if (op === "*" && bc && sizeOf(a.t) === 1) return value(`(${to(a, "f32", line).c} * ${b.c})`, b.t);
      if (op === "/" && ac && sizeOf(b.t) === 1) return value(`(${a.c} * (1f / ${to(b, "f32", line).c}))`, a.t);
      if (/^[-+]$/.test(op) && a.t === b.t) return value(`(${a.c} ${op} ${b.c})`, a.t);
      fail(`cannot work out ${a.t} ${op} ${b.t}`, line);
    }
    if (op === "<<" || op === ">>") {
      const t = common([a], line, "i32");
      return value(`(${to(a, t).c} ${op} ${to(b, vec("u32", sizeOf(t)), line).c})`, t);
    }
    const compares = /^([<>]=?|[=!]=)$/.test(op), bits = /^[&|^]$/.test(op);
    const least = compares || (bits && a.t === "bool" && b.t === "bool") ? "bool" : "i32";
    const t = common([a, b], line, least === "bool" && /[<>]/.test(op) ? "i32" : least);
    // Metal and WGSL both take a vector with a scalar here, and only here.
    const loose = /^[-+*/%]$/.test(op);
    const side = (x) => to(x, loose && sizeOf(x.t) === 1 ? scalarOf(t) : t, line).c;
    return value(`(${side(a)} ${op} ${side(b)})`, compares ? vec("bool", sizeOf(t)) : t);
  }

  /// Runs `work` with its own list of statements to go first.
  function apart(work) {
    const outer = pre;
    pre = [];
    try { const result = work(); return { result, before: pre }; } finally { pre = outer; }
  }

  function place(e, scope) {
    if (e.k === "name") {
      const entry = lookup(e.v, scope, e.line);
      if (entry.fixed) fail(`${e.v} cannot be written to`, e.line);
      return read(entry);
    }
    if (e.k === "index") {
      const base = place(e.of, scope), i = expr(e.i, scope);
      return value(`${base.c}[${to(i, scalarOf(i.t) === "u32" ? "u32" : "i32", e.line).c}]`, element(base.t, e.line));
    }
    if (e.k === "member") {
      const base = place(e.of, scope);
      if (VEC.test(base.t) && e.name.length > 1) return { ...value(base.c, vec(scalarOf(base.t), e.name.length)), swizzle: e.name };
      return member(base, e);
    }
    return fail("this cannot be written to", e.line);
  }
  function element(t, line) {
    if (VEC.test(t)) return scalarOf(t);
    if (MAT.test(t)) return vec("f32", Number(t.match(MAT)[2]));
    return t.match(ARRAY)?.[1] ?? fail(`${t} has no elements`, line);
  }
  function member(base, e) {
    if (VEC.test(base.t)) {
      if (!/^([xyzw]{1,4}|[rgba]{1,4})$/.test(e.name)) fail(`${base.t} has no ${e.name}`, e.line);
      return value(`${base.c}.${e.name}`, vec(scalarOf(base.t), e.name.length));
    }
    const field = structs.get(base.t)?.find((f) => f.name === e.name);
    if (!field) fail(`${base.t} has no ${e.name}`, e.line);
    return value(`${base.c}.${safe(field.name)}`, sized(field.of, field.dims, null, null, e.line));
  }
  function write(target, x, line) {
    if (!target.swizzle) { pre.push(`${target.c} = ${to(x, target.t, line).c};`); return; }
    const t = temp();
    pre.push(`let ${t} = ${to(x, target.t, line).c};`);
    [...target.swizzle].forEach((letter, i) => pre.push(`${target.c}.${letter} = ${t}.${"xyzw"[i]};`));
  }
  const current = (target) => target.swizzle ? value(`${target.c}.${target.swizzle}`, target.t) : target;

  function list(e, t, scope) {
    if (e.k !== "list") return to(expr(e, scope), t, e.line);
    const array = t.match(ARRAY), fields = structs.get(t);
    if (!e.items.length) return value(`${t}()`, t);
    if (array) {
      const items = e.items.map((item) => list(item, array[1], scope).c);
      while (items.length < Number(array[2])) items.push(`${array[1]}()`);
      return value(`${t}(${items.join(", ")})`, t);
    }
    if (fields) {
      return value(`${t}(${fields.map((f, i) => {
        const of = sized(f.of, f.dims, null, null, e.line);
        return e.items[i] ? list(e.items[i], of, scope).c : `${of}()`;
      }).join(", ")})`, t);
    }
    return make({ of: t, args: e.items, line: e.line }, scope);
  }
  function make(e, scope) {
    const { of: t, line } = e;
    if (!e.args.length) return value(`${t}()`, t);
    if (structs.has(t)) return e.args.length === 1 ? to(expr(e.args[0], scope), t, line) : list({ k: "list", items: e.args, line }, t, scope);
    const args = e.args.map((a) => a.k === "list" ? list(a, a.of ?? t, scope) : expr(a, scope));
    if (args.length === 1) {
      const [x] = args, mat = t.match(MAT);
      if (x.t === t) return x;
      if (!mat) return to(x, t, line);
      if (sizeOf(x.t) !== 1) fail(`cannot turn ${x.t} into ${t}`, line);
      const d = to(x, "f32", line).c;
      return value(`${t}(${Array.from({ length: mat[1] * mat[2] }, (_, i) => i % mat[2] === Math.floor(i / mat[2]) ? d : "0f").join(", ")})`, t);
    }
    const scalar = MAT.test(t) ? "f32" : scalarOf(t);
    return value(`${t}(${args.map((x) => to(x, vec(scalar, sizeOf(x.t)), line).c).join(", ")})`, t);
  }

  function builtin(e, scope) {
    const { name, line } = e;
    if (name === "sincos") {
      const x = expr(e.args[0], scope), held = temp();
      pre.push(`let ${held} = ${x.c};`);
      write(place(e.args[1], scope), value(`cos(${held})`, x.t), line);
      return value(`sin(${held})`, x.t);
    }
    if (name === "discard_fragment") { pre.push("discard;"); return value("", "void"); }
    const args = e.args.map((a) => expr(a, scope)), [a, b, c] = args;
    const call = (title, t, list = args) => value(`${title}(${list.map((x) => x.c).join(", ")})`, t);
    const floats = (list = args) => { const t = common(list, line, "f32"); return [t, list.map((x) => to(x, t, line))]; };
    if (Object.hasOwn(SAME, name)) { const [t, list] = floats(); return call(SAME[name], t, list); }
    if (name === "abs" || name === "fabs") { const t = common(args, line, name === "abs" ? "i32" : "f32"); return call("abs", t, [to(a, t)]); }
    if (Object.hasOwn(MANY, name)) {
      const whole = ["min", "max", "clamp"].includes(name);
      const t = common(args, line, whole ? "i32" : "f32");
      return call(MANY[name], t, args.map((x) => to(x, t, line)));
    }
    if (["min3", "max3"].includes(name)) { const t = common(args, line, "i32"), f = name.slice(0, 3), [x, y, z] = args.map((v) => to(v, t, line).c); return value(`${f}(${f}(${x}, ${y}), ${z})`, t); }
    if (name === "fmod") { const [t, [x, y]] = floats(); return value(`(${x.c} % ${y.c})`, t); }
    if (name === "round") { const [t, list] = floats(); return call(helper("lerp_round", t), t, list); }
    if (name === "copysign") { const [t, list] = floats(); return call(helper("lerp_copysign", t), t, list); }
    if (name === "exp10") { const [t, [x]] = floats(); return value(`exp2(${x.c} * 3.321928094887362f)`, t); }
    if (name === "log10") { const [t, [x]] = floats(); return value(`(log2(${x.c}) * 0.30102999566398120f)`, t); }
    if (["isfinite", "isinf", "isnan"].includes(name)) {
      const [t, list] = floats(), n = sizeOf(t);
      return value(`(${call(helper("lerp_exponent", t), "", list).c} ${{ isfinite: "<", isinf: "==", isnan: ">" }[name]} ${splat("0x7f800000u", "u32", n)})`, vec("bool", n));
    }
    if (["length", "distance", "dot"].includes(name)) {
      const t = common(args, line, name === "dot" ? "i32" : "f32");
      return call(name, scalarOf(t), args.map((x) => to(x, t, line)));
    }
    if (name === "length_squared") return value(`dot(${a.c}, ${a.c})`, "f32");
    if (name === "refract") { const [t, list] = floats([a, b]); return call(name, t, [...list, to(c, "f32", line)]); }
    if (name === "faceforward") { const [t, list] = floats(); return call("faceForward", t, list); }
    if (name === "any" || name === "all") return call(name, "bool");
    if (name === "transpose") { const [, w, h] = a.t.match(MAT); return call(name, `mat${h}x${w}f`); }
    if (name === "determinant") return call(name, "f32");
    if (name === "popcount") return call("countOneBits", a.t);
    if (name === "select") {
      const t = common([a, b], line);
      return value(`select(${to(a, t, line).c}, ${to(b, t, line).c}, ${c.c})`, t);
    }
    if (name === "as_type") return value(`bitcast<${e.of}>(${a.c})`, e.of);
    if (Object.hasOwn(SHARED, name)) { shares = true; return call(SHARED[name], a.t); }
    if (Object.hasOwn(QUAD, name)) {
      shares = true;
      return call(helper(QUAD[name], a.t), a.t, b ? [a, to(b, "u32", line)] : [a]);
    }
    return fail(`there is no function called ${name} here`, line);
  }

  function method(e, scope) {
    const texture = expr(e.of, scope), { line } = e;
    const [, kind] = texture.t.match(/^texture_2d<(\w+)>$/) ?? fail(`${texture.t} has no ${e.name}()`, line);
    const texel = vec(kind, 4);
    if (e.name === "get_width" || e.name === "get_height") return value(`textureDimensions(${texture.c}).${e.name === "get_width" ? "x" : "y"}`, "u32");
    if (e.name === "get_num_mip_levels") return value(`textureNumLevels(${texture.c})`, "u32");
    if (e.name === "read") return value(`textureLoad(${texture.c}, ${expr(e.args[0], scope).c}, ${e.args[1] ? to(expr(e.args[1], scope), "u32", line).c : "0u"})`, texel);
    if (e.name !== "sample") fail(`texture.${e.name}() is not supported`, line);
    const [sampler, at, level] = e.args, uv = to(expr(at, scope), "vec2f", line).c, s = expr(sampler, scope).c;
    if (!level) return value(`textureSample(${texture.c}, ${s}, ${uv})`, texel);
    if (level.k !== "call" || level.name !== "level") fail("only level() is supported here", line);
    return value(`textureSampleLevel(${texture.c}, ${s}, ${uv}, ${to(expr(level.args[0], scope), "f32", line).c})`, texel);
  }

  /// The WGSL function for these arguments, made the first time it is asked for.
  function callUser(e, scope) {
    const { line } = e, ready = e.args.map((a) => a.k === "list" ? null : apart(() => expr(a, scope)).result.t);
    const fits = byName.get(e.name).map((f) => {
      if (e.args.length > f.params.length || f.params.slice(e.args.length).some((p) => !p.init)) return null;
      // A pointer is to the first element of an array, and WGSL's says how many there are.
      const types = f.params.map((p, i) => bindingFor(p) ? null : p.pointer ? (ready[i]?.match(ARRAY)?.[1] === p.of ? ready[i] : "a pointer") : sized(p.of, p.dims, null, null, line));
      let cost = 0;
      for (const [i, t] of ready.entries()) {
        if (t === null || types[i] === null || t === types[i]) continue;
        if (!isNumber(t) || !isNumber(types[i]) || (sizeOf(t) !== sizeOf(types[i]) && sizeOf(t) !== 1)) return null;
        cost += sizeOf(t) === sizeOf(types[i]) ? 1 : 10;
      }
      return { f, types, cost };
    }).filter(Boolean).sort((x, y) => x.cost - y.cost);
    if (!fits.length) fail(`no ${e.name} takes ${ready.join(", ")}`, line);
    const { f, types } = fits[0];
    const given = f.generic ? e.given.map((g) => whole(g, scope) ?? (g.k === "bool" ? g.v : null) ?? templateValue(g, scope)) : [];
    const title = declare(f, given, types), args = [], after = [];
    f.params.forEach((p, i) => {
      if (types[i] === null) return;
      const arg = e.args[i] ?? p.init;
      if (!byReference(p)) { args.push(list(arg, types[i], scope).c); return; }
      const entry = arg.k === "name" ? lookup(arg.v, scope, line) : null;
      if (entry && !entry.fixed && entry.t === types[i]) { args.push(entry.pointer ? entry.c : `&${entry.c}`); return; }
      // Only a whole variable can be pointed at, so a part of one goes in and out through another.
      const target = place(arg, scope), held = temp();
      pre.push(`var ${held} = ${to(current(target), types[i], line).c};`);
      args.push(`&${held}`);
      after.push(() => write(target, value(held, types[i]), line));
    });
    const result = value(`${title}(${args.join(", ")})`, f.of);
    if (!after.length) return result;
    if (f.of === "void") { pre.push(`${result.c};`); after.forEach((run) => run()); return value("", "void"); }
    const held = temp();
    pre.push(`let ${held} = ${result.c};`);
    after.forEach((run) => run());
    return value(held, f.of);
  }
  function templateValue(g, scope) {
    return g.k === "name" && scope.get(g.v)?.given !== undefined ? scope.get(g.v).given : fail("a template takes constants only", g.line);
  }

  const byReference = (p) => p.pointer || p.ref && !p.quals.has("const") && !p.quals.has("constant");
  // `constant LerpUniforms& u` is the same buffer wherever it is passed.
  const bindingFor = (p) => p.quals.has("constant") && p.ref ? bound.get(p.of) : undefined;

  function expr(e, scope) {
    const { line } = e;
    switch (e.k) {
      case "num": return literal(e.v);
      case "bool": return value(e.v, "bool");
      case "name": return read(lookup(e.v, scope, line));
      case "list": return list(e, e.of ?? fail("a list needs a type here", line), scope);
      case "make": return make(e, scope);
      case "call": return byName.has(e.name) ? callUser(e, scope) : builtin(e, scope);
      case "method": return method(e, scope);
      case "member": return member(expr(e.of, scope), e);
      case "index": {
        const base = expr(e.of, scope), i = expr(e.i, scope);
        return value(`${base.c}[${to(i, scalarOf(i.t) === "u32" ? "u32" : "i32", line).c}]`, element(base.t, line));
      }
      case "unary": {
        const x = expr(e.of, scope);
        if (e.op === "+") return x;
        if (e.op === "!") return sizeOf(x.t) > 1 ? value(`(!${x.c})`, x.t) : value(`(!${to(x, "bool", line).c})`, "bool");
        if (MAT.test(x.t)) return value(`(-1f * ${x.c})`, x.t);
        const t = common([x], line, "i32");
        if (e.op === "-" && scalarOf(t) === "u32") return value(`(${t}() - ${x.c})`, t);
        return value(`(${e.op}${to(x, t).c})`, t);
      }
      case "binary": {
        const a = expr(e.a, scope);
        const { result: b, before } = apart(() => expr(e.b, scope));
        if (!before.length || !/^(&&|\|\|)$/.test(e.op)) { pre.push(...before); return arithmetic(e.op, a, b, line); }
        // The right side has work of its own, which must wait on the left.
        const held = temp();
        pre.push(`var ${held} = ${to(a, "bool", line).c};`,
          `if (${e.op === "&&" ? held : `!${held}`}) {`, ...before, `${held} = ${to(b, "bool", line).c};`, "}");
        return value(held, "bool");
      }
      case "choose": {
        const test = to(expr(e.test, scope), "bool", line).c;
        const yes = apart(() => expr(e.yes, scope)), no = apart(() => expr(e.no, scope));
        const t = yes.result.t === no.result.t ? yes.result.t : common([yes.result, no.result], line);
        const [a, b] = [to(yes.result, t, line).c, to(no.result, t, line).c];
        // select() works both sides out. That is fine for a sum and not for a march.
        if (!yes.before.length && !no.before.length && isNumber(t) && !works(e.yes) && !works(e.no)) return value(`select(${b}, ${a}, ${test})`, t);
        const held = temp();
        pre.push(`var ${held}: ${t};`, `if (${test}) {`, ...yes.before, `${held} = ${a};`, "} else {", ...no.before, `${held} = ${b};`, "}");
        return value(held, t);
      }
      case "assign": {
        const target = place(e.to, scope);
        const from = e.from.k === "list" ? list(e.from, target.t, scope) : expr(e.from, scope);
        write(target, e.op ? arithmetic(e.op, current(target), from, line) : from, line);
        return current(target);
      }
      case "step": {
        const target = place(e.of, scope), one = value("1i", "i32", { literal: true });
        let before = current(target);
        if (e.after && !e.idle) {
          const held = temp();
          pre.push(`let ${held} = ${before.c};`);
          before = value(held, before.t);
        }
        write(target, arithmetic(e.op, current(target), one, line), line);
        return e.after ? before : current(target);
      }
      case "comma": {
        const items = e.items.map((item) => { const x = expr(item, scope); if (item !== e.items.at(-1)) settle(x); return x; });
        return items.at(-1);
      }
      default: return fail(`${e.k} is not supported`, line);
    }
  }
  const works = (e) => Object.values(e).some((child) => child && typeof child === "object" && (Array.isArray(child) ? child.some((c) => c && works(c)) : works(child))) ||
    (e.k === "call" && byName.has(e.name)) || e.k === "method";
  /// Runs an expression for what it does.
  const settle = (x) => { if (x.t === "void" && x.c) pre.push(`${x.c};`); else if (/\w\(/.test(x.c)) pre.push(`_ = ${x.c};`); };
  function run(e, scope) {
    if (e.k === "comma") { e.items.forEach((item) => run(item, scope)); return; }
    const x = expr(e.k === "step" ? { ...e, idle: true } : e, scope);
    if (e.k !== "assign" && e.k !== "step") settle(x);
  }

  // Statements.
  const flush = (work) => { const { result, before } = apart(work); return [...before, ...(result ?? [])]; };
  const nested = (scope) => { const inner = new Map(); return { get: (name) => inner.get(name) ?? scope.get(name), set: (name, entry) => inner.set(name, entry) }; };
  function declareLocal(s, scope) {
    for (const item of s.items) {
      const { name, init, line } = item;
      if (s.of === "sampler") {
        const settings = Object.fromEntries(init.args.map((a) => SAMPLER[a.v] ?? fail(`sampler setting ${a.v} is not supported`, line)).filter((pair) => pair.length));
        const text = JSON.stringify(settings);
        let i = samplers.findIndex((other) => JSON.stringify(other) === text);
        if (i < 0) i = samplers.push(settings) - 1;
        scope.set(name, { c: `lerp_sampler${i}`, t: "sampler", fixed: true });
        continue;
      }
      const t = sized(s.of, item.dims, init, scope, line), c = safe(name);
      const constant = s.quals.has("const") || s.quals.has("constexpr") || s.quals.has("constant");
      const x = init && list(init, t, scope);
      pre.push(`${constant && x ? "let" : "var"} ${c}: ${t}${x ? ` = ${x.c}` : ""};`);
      scope.set(name, { c, t, fixed: constant, whole: constant && t === "i32" ? whole(init, scope) : null });
    }
  }
  const block = (s, scope) => ["{", ...(s.k === "block" ? s.body : [s]).reduce((lines, inner) => (lines.push(...statement(inner, scope)), lines), []), "}"];
  const leaves = (s) => ["return", "break", "continue"].includes(s?.k) || (s?.k === "block" && leaves(s.body.at(-1))) || (s?.k === "if" && s.no && leaves(s.yes) && leaves(s.no));

  function statement(s, scope) {
    switch (s.k) {
      case "block": return s.body.length ? block(s, nested(scope)) : [];
      case "declare": return flush(() => declareLocal(s, scope));
      case "do": return flush(() => run(s.e, scope));
      case "if": return flush(() => {
        const test = to(expr(s.test, scope), "bool", s.line).c;
        return [`if (${test})`, ...block(s.yes, nested(scope)), ...(s.no ? ["else", ...block(s.no, nested(scope))] : [])];
      });
      case "for": {
        const inner = nested(scope), first = s.init ? statement(s.init, inner) : [];
        const { result: test, before } = apart(() => s.test ? to(expr(s.test, inner), "bool", s.line).c : null);
        const next = s.next ? flush(() => run(s.next, inner)) : [];
        return ["{", ...first, "loop {", ...before, ...(test === null ? [] : [`if (!${test}) { break; }`]), ...block(s.body, nested(inner)),
          ...(next.length ? ["continuing {", ...next, "}"] : []), "}", "}"];
      }
      case "until": {
        const { result: test, before } = apart(() => to(expr(s.test, scope), "bool", s.line).c);
        return ["loop {", ...block(s.body, nested(scope)), "continuing {", ...before, `break if !${test};`, "}", "}"];
      }
      case "switch": return flush(() => {
        const on = expr(s.on, scope), t = scalarOf(on.t) === "u32" ? "u32" : "i32";
        const lines = [`switch (${to(on, t, s.line).c}) {`];
        s.cases.forEach(({ labels, body }, i) => {
          // WGSL has no fall through: a case that runs into the next one gets a copy of it.
          const all = [...body];
          for (let j = i + 1; j < s.cases.length && !leaves(all.at(-1)); j++) all.push(...s.cases[j].body);
          lines.push(`case ${labels.map((label) => label ? to(expr(label, scope), t, s.line).c : "default").join(", ")}:`, ...block({ k: "block", body: all }, nested(scope)));
        });
        if (!s.cases.some(({ labels }) => labels.includes(null))) lines.push("default: {}");
        return [...lines, "}"];
      });
      case "return": return flush(() => [s.e ? `return ${list(s.e, scope.returns ?? scope.get("return").t, scope).c};` : "return;"]);
      case "break": case "continue": return [`${s.k};`];
      default: return fail(`${s.k} is not supported`, s.line);
    }
  }

  /// The names a function writes to, its own arguments among them.
  function written(node, found = new Set()) {
    if (Array.isArray(node)) { node.forEach((n) => written(n, found)); return found; }
    if (!node || typeof node !== "object" || node instanceof Set) return found;
    const root = (e) => e.k === "name" ? found.add(e.v) : (e.k === "member" || e.k === "index") && root(e.of);
    if (node.k === "assign") root(node.to);
    if (node.k === "step") root(node.of);
    if (node.k === "call" && node.name === "sincos") root(node.args[1]);
    if (node.k === "call") for (const f of byName.get(node.name) ?? []) f.params.forEach((p, i) => { if (byReference(p) && node.args[i]) root(node.args[i]); });
    Object.values(node).forEach((child) => written(child, found));
    return found;
  }

  function declare(f, given = [], types = []) {
    const lengths = f.params.flatMap((p, i) => p.pointer ? [types[i].match(ARRAY)[2]] : []);
    const index = byName.get(f.name).indexOf(f), key = [f.name, index, ...given, ...lengths].join("/");
    if (made.has(key)) return made.get(key);
    const title = safe([f.name, ...(byName.get(f.name).length > 1 ? [index] : []), ...given.map((g) => String(g).replace("-", "m")), ...lengths].join("_"));
    made.set(key, title);
    const scope = nested(new Map()), changed = written(f.body), params = [], first = [];
    scope.set("return", { t: f.of });
    f.generic?.forEach((g, i) => scope.set(g.name, { c: g.kind === "bool" ? String(Boolean(JSON.parse(given[i]))) : `${given[i]}i`, t: g.kind === "bool" ? "bool" : "i32", fixed: true, given: given[i], whole: g.kind === "bool" ? null : given[i] }));
    for (const [i, p] of f.params.entries()) {
      const buffer = bindingFor(p);
      if (buffer) { scope.set(p.name, buffer); continue; }
      const t = p.pointer ? types[i] : sized(p.of, p.dims, null, null, f.line), c = safe(p.name);
      if (byReference(p)) { params.push(`${c}: ptr<function, ${t}>`); scope.set(p.name, { c, t, pointer: true }); continue; }
      if (changed.has(p.name)) { params.push(`${c}_in: ${t}`); first.push(`var ${c} = ${c}_in;`); } else params.push(`${c}: ${t}`);
      scope.set(p.name, { c, t, fixed: !changed.has(p.name) });
    }
    const outer = pre;
    pre = [];
    const body = f.body.body.flatMap((s) => statement(s, scope));
    pre = outer;
    if (f.of !== "void" && f.body.body.at(-1)?.k !== "return") body.push(`return ${f.of}();`);
    out.functions.push(`fn ${title}(${params.join(", ")})${f.of === "void" ? "" : ` -> ${f.of}`} {\n${[...first, ...body].join("\n")}\n}`);
    return title;
  }

  // What the entry point is given.
  const entry = byName.get("lerpMain")?.[0] ?? fail("there is no lerpMain");
  const number = (e) => e.k === "num" ? Number(e.v.replace(/[fh]$/i, "")) : e.k === "unary" && e.op === "-" && number(e.of) !== null ? -number(e.of) : null;
  const uniforms = {}, tables = [], textures = [], globalsOut = [], args = [];
  for (const p of entry.params) {
    const { buffer, texture } = p.attributes;
    if (p.attributes.position) { args.push(p); continue; }
    if (buffer !== undefined) {
      if (!p.quals.has("constant") || !p.ref) fail(`buffer ${buffer} is not a constant reference`, p.line);
      const c = `lerp_buffer${buffer}`;
      bound.set(p.of, { c, t: p.of, fixed: true });
      uniforms[buffer] = layout(structs.get(p.of), p.line);
      globalsOut.push(`@group(0) @binding(${buffer}) var<uniform> ${c}: ${p.of};`);
    } else if (texture !== undefined) {
      const c = `lerp_texture${texture}`;
      textures.push(texture);
      globals.set(`\0${p.name}`, { c, t: p.of, fixed: true });
      globalsOut.push(`@group(0) @binding(${10 + texture}) var ${c}: ${p.of};`);
    } else fail(`${p.name} is not bound to anything`, p.line);
  }
  // A constant may be used before the line that gives it, so types come first.
  for (const item of constants) {
    const n = whole(item.init, null);
    if (n !== null && !item.dims.length && item.of !== "f32") known.set(item.name, n);
  }
  for (const item of constants) globals.set(item.name, { c: safe(item.name), t: sized(item.of, item.dims, item.init, null, item.line), fixed: true });
  const nowhere = new Map();
  for (const item of constants) {
    const { c, t } = globals.get(item.name);
    // WGSL allows 32 KB in a constant list, and indexing a long one is slow.
    if (Number(t.match(/^array<vec4f, (\d+)>$/)?.[1]) > 1024) {
      globalsOut.push(`@group(0) @binding(${30 + tables.length}) var<uniform> ${c}: ${t};`);
      tables.push(item.init.items.flatMap((row) => {
        if ((row.args ?? row.items)?.length !== 4) fail(`${item.name} is too long to be anything but plain float4s`, item.line);
        return (row.args ?? row.items).map((e) => number(e) ?? fail(`${item.name} holds something other than numbers`, e.line));
      }));
      continue;
    }
    const { result, before } = apart(() => list(item.init, t, nowhere));
    if (before.length) fail(`${item.name} is not a constant WGSL can work out`, item.line);
    out.constants.push(`const ${c}: ${t} = ${result.c};`);
  }
  for (const [name, fields] of structs) out.structs.push(`struct ${name} { ${fields.map((f) => `${safe(f.name)}: ${sized(f.of, f.dims, null, null)}`).join(", ")} }`);

  const main = { ...entry, name: "lerpMain", params: args };
  byName.set("lerpMain", [main]);
  const textured = entry.params.filter((p) => p.attributes.texture !== undefined);
  // Textures are named inside lerpMain only; helpers are handed them.
  main.body = { ...entry.body };
  const title = declareMain(main, textured);
  function declareMain(f, textured) {
    for (const p of textured) globals.set(p.name, globals.get(`\0${p.name}`));
    for (const p of entry.params) if (bindingFor(p)) globals.set(p.name, bindingFor(p));
    return declare(f);
  }
  const wgsl = [...(shares ? ["enable subgroups;", "diagnostic(off, subgroup_uniformity);"] : []), "diagnostic(off, derivative_uniformity);",
    ...(shares ? ["var<private> lerp_quad: u32;"] : []), ...out.structs, ...globalsOut,
    ...samplers.map((_, i) => `@group(0) @binding(${20 + i}) var lerp_sampler${i}: sampler;`),
    ...out.constants, ...helpers.values(), ...out.functions,
    `@fragment fn main(@builtin(position) position: vec4f) -> @location(0) vec4f { ${shares ? "lerp_quad = (u32(position.x) & 1u) + 2u * (u32(position.y) & 1u); " : ""}return ${title}(position); }`].join("\n");
  return { wgsl, features: shares ? ["subgroups"] : [], uniforms, textures, samplers, tables };

  /// Where WGSL puts each field of a uniform buffer.
  function layout(fields, line) {
    let at = 0;
    const placed = fields.map((f) => {
      const n = sizeOf(f.of);
      // WGSL spaces a uniform array's items 16 bytes apart, as Metal does only for four numbers.
      const listed = f.dims.length === 1 && n === 4 ? whole(f.dims[0], null) : null;
      if (!isNumber(f.of) || (f.dims.length && !listed)) fail(`${f.name} cannot be in a uniform buffer`, line);
      const align = [0, 4, 8, 16, 16][n];
      at = Math.ceil(at / align) * align;
      const field = { name: f.name, type: f.of, offset: at, ...(listed && { length: listed }) };
      at += 4 * n * (listed ?? 1);
      return field;
    });
    return { size: Math.ceil(at / 16) * 16, fields: placed };
  }
}
