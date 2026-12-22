#!/usr/bin/env node

// src/cli.ts
import { resolve } from "node:path";

// ../../node_modules/.pnpm/smol-toml@1.9.1/node_modules/smol-toml/dist/error.js
function getLineColFromPtr(string, ptr) {
  let lines = string.slice(0, ptr).split(/\r?\n/);
  return [lines.length, lines.pop().length + 1];
}
function makeCodeBlock(string, line, column) {
  let lines = string.split(/\r?\n/);
  let codeblock = "";
  let numberLen = (Math.log10(line + 1) | 0) + 1;
  for (let i = line - 1; i <= line + 1; i++) {
    let l = lines[i - 1];
    if (!l)
      continue;
    codeblock += i.toString().padEnd(numberLen, " ");
    codeblock += ":  ";
    codeblock += l;
    codeblock += "\n";
    if (i === line) {
      codeblock += " ".repeat(numberLen + column + 2);
      codeblock += "^\n";
    }
  }
  return codeblock;
}
var TomlError = class _TomlError extends Error {
  line;
  column;
  codeblock;
  constructor(message, options) {
    const [line, column] = getLineColFromPtr(options.toml, options.ptr);
    const codeblock = makeCodeBlock(options.toml, line, column);
    super(`Invalid TOML document: ${message}

${codeblock}`, options);
    this.line = line;
    this.column = column;
    this.codeblock = codeblock;
  }
  /** @internal */
  static x(message, ctx, ptr) {
    throw new _TomlError(message, { toml: ctx.s, ptr: ptr ?? ctx.p });
  }
};

// ../../node_modules/.pnpm/smol-toml@1.9.1/node_modules/smol-toml/dist/primitive.js
function parseString(ctx) {
  let startPtr = ctx.p;
  let c = ctx.s.charCodeAt(ctx.p++);
  let first = c;
  let isLiteral = c === 39;
  let isMultiline = c === ctx.s.charCodeAt(ctx.p) && c === ctx.s.charCodeAt(ctx.p + 1);
  if (isMultiline) {
    if ((c = ctx.s.charCodeAt(ctx.p += 2)) === 10)
      ctx.p++;
    else if (c === 13 && ctx.s.charCodeAt(ctx.p + 1) === 10)
      ctx.p += 2;
  }
  let parsed = "";
  let sliceStart = ctx.p;
  let state = 0;
  for (; ctx.p < ctx.s.length; ctx.p++) {
    c = ctx.s.charCodeAt(ctx.p);
    if (isMultiline && (c === 10 || c === 13 && ctx.s.charCodeAt(ctx.p + 1) === 10)) {
      state = state && 3;
    } else if (c < 32 && c !== 9 || c === 127) {
      TomlError.x("control characters are not allowed in strings", ctx);
    } else if ((!state || state === 3) && c === first && (!isMultiline || ctx.s.charCodeAt(ctx.p + 1) === first && ctx.s.charCodeAt(ctx.p + 2) === first)) {
      if (isMultiline) {
        if (ctx.s.charCodeAt(ctx.p + 3) === first)
          ctx.p++;
        if (ctx.s.charCodeAt(ctx.p + 3) === first)
          ctx.p++;
      }
      if (!state) {
        let s = ctx.s.slice(sliceStart, ctx.p);
        parsed = parsed ? parsed + s : s;
      }
      ctx.p += isMultiline ? 3 : 1;
      return parsed;
    } else if (!state) {
      if (!isLiteral && c === 92) {
        parsed += ctx.s.slice(sliceStart, sliceStart = ctx.p);
        state = 1;
      }
    } else if (state === 1) {
      if (c === 120 || c === 117 || c === 85) {
        let errPtr = ctx.p++ - 1;
        let value = 0;
        let len = c === 120 ? 2 : c === 117 ? 4 : 8;
        for (let j = 0; j < len; j++, ctx.p++) {
          let hex = ctx.s.charCodeAt(ctx.p);
          let digit = (
            /* 0-9 */
            hex >= 48 && hex <= 57 ? hex - 48 : (
              /* A-F */
              hex >= 65 && hex <= 70 ? hex - 65 + 10 : (
                /* a-f */
                hex >= 97 && hex <= 102 ? hex - 97 + 10 : -1
              )
            )
          );
          if (digit < 0)
            TomlError.x("invalid non-hex character in unicode escape", ctx);
          value = value << 4 | digit;
        }
        if (value < 0 || value > 1114111 || value >= 55296 && value <= 57343) {
          TomlError.x("invalid unicode escape", ctx, errPtr);
        }
        parsed += String.fromCodePoint(value);
        sliceStart = ctx.p--;
        state = 0;
      } else if (isMultiline && (c === 32 || c === 9)) {
        state = 2;
      } else {
        if (c === 98)
          parsed += "\b";
        else if (c === 116)
          parsed += "	";
        else if (c === 110)
          parsed += "\n";
        else if (c === 102)
          parsed += "\f";
        else if (c === 114)
          parsed += "\r";
        else if (c === 101)
          parsed += "\x1B";
        else if (c === 34)
          parsed += '"';
        else if (c === 92)
          parsed += "\\";
        else
          TomlError.x("unrecognised escape sequence", ctx);
        sliceStart = ctx.p + 1;
        state = 0;
      }
    } else if (c !== 32 && c !== 9) {
      if (state === 2)
        TomlError.x("invalid escape: only line-ending whitespace may be escaped", ctx, sliceStart);
      state = !isLiteral && c === 92 ? 1 : 0;
      sliceStart = ctx.p;
    }
  }
  TomlError.x("unfinished string", ctx, startPtr);
}

// ../../node_modules/.pnpm/smol-toml@1.9.1/node_modules/smol-toml/dist/date.js
var DATE_TIME_RE = /^(\d{4}-\d{2}-\d{2})?[Tt ]?(?:(\d{2}):\d{2}(?::\d{2}(?:\.\d+)?)?)?(Z|z|[-+]\d{2}:\d{2})?$/i;
var TomlDate = class _TomlDate extends Date {
  #hasDate = false;
  #hasTime = false;
  #offset = null;
  constructor(date, fasttype, unsafeDelim) {
    let hasDate = true;
    let hasTime = true;
    let offset = "Z";
    let c;
    if (typeof date === "string") {
      if (fasttype)
        prep: {
          if (fasttype < 3) {
            if (+date.slice(11, 13) > 23) {
              date = "";
              break prep;
            }
            if (fasttype === 2) {
              offset = null;
              date += "Z";
            } else if ((c = date.charCodeAt(date.length - 1)) !== 90 && c !== 122) {
              offset = date.slice(date.length - 6);
            }
            if (unsafeDelim)
              date = date.slice(0, 10) + "T" + date.slice(11);
          } else if (fasttype === 4) {
            date = +date.slice(0, 2) > 23 ? "" : `0000-01-01T${date}Z`;
          }
          hasDate = fasttype !== 4;
          hasTime = fasttype !== 3;
        }
      else {
        let match = date.match(DATE_TIME_RE);
        if (match) {
          if (!match[1]) {
            hasDate = false;
            date = `0000-01-01T${date}`;
          }
          hasTime = !!match[2];
          hasTime && date[10] === " " && (date = date.replace(" ", "T"));
          if (match[2] && +match[2] > 23) {
            date = "";
          } else {
            offset = match[3] || null;
            if (!offset && hasTime)
              date += "Z";
          }
        } else {
          date = "";
        }
      }
    }
    super(date);
    if (!isNaN(this.getTime())) {
      this.#hasDate = hasDate;
      this.#hasTime = hasTime;
      this.#offset = offset;
    }
  }
  isDateTime() {
    return this.#hasDate && this.#hasTime;
  }
  isLocal() {
    return !this.#hasDate || !this.#hasTime || !this.#offset;
  }
  isDate() {
    return this.#hasDate && !this.#hasTime;
  }
  isTime() {
    return this.#hasTime && !this.#hasDate;
  }
  isValid() {
    return this.#hasDate || this.#hasTime;
  }
  toISOString() {
    let iso = super.toISOString();
    if (this.isDate())
      return iso.slice(0, 10);
    if (this.isTime())
      return iso.slice(11, 23);
    if (this.#offset === null)
      return iso.slice(0, -1);
    if (this.#offset === "Z" || this.#offset === "z")
      return iso;
    let offset = +this.#offset.slice(1, 3) * 60 + +this.#offset.slice(4, 6);
    offset = this.#offset[0] === "-" ? offset : -offset;
    let offsetDate = new Date(this.getTime() - offset * 6e4);
    return offsetDate.toISOString().slice(0, -1) + this.#offset;
  }
  static wrapAsOffsetDateTime(jsDate, offset = "Z") {
    let date = new _TomlDate(jsDate);
    date.#offset = offset;
    return date;
  }
  static wrapAsLocalDateTime(jsDate) {
    let date = new _TomlDate(jsDate);
    date.#offset = null;
    return date;
  }
  static wrapAsLocalDate(jsDate) {
    let date = new _TomlDate(jsDate);
    date.#hasTime = false;
    date.#offset = null;
    return date;
  }
  static wrapAsLocalTime(jsDate) {
    let date = new _TomlDate(jsDate);
    date.#hasDate = false;
    date.#offset = null;
    return date;
  }
};

// ../../node_modules/.pnpm/smol-toml@1.9.1/node_modules/smol-toml/dist/extract.js
function isDigit(char, base = 10) {
  return base === 16 ? char > 47 && char < 58 || char > 64 && char < 71 || char > 96 && char < 103 : char > 47 && char < 48 + base;
}
function isEndOfValue(char, delim) {
  return char === 32 || char === 9 || char === 10 || char === 13 || // Structure end or next value delimiter
  delim && (char === delim || char === 44) || // Comment
  char === 35;
}
function extractValue(ctx, end) {
  let errPtr = ctx.p;
  let c = ctx.s.charCodeAt(ctx.p);
  if (c === 91 || c === 123) {
    ctx.d-- || TomlError.x("document contains excessively nested structures. aborting.", ctx);
    let value = c === 91 ? parseArray(ctx) : parseInlineTable(ctx);
    ctx.d++;
    return value;
  }
  if (c === 34 || c === 39) {
    return parseString(ctx);
  }
  if (c === 116) {
    if (ctx.s.charCodeAt(++ctx.p) !== 114 || ctx.s.charCodeAt(++ctx.p) !== 117 || ctx.s.charCodeAt(++ctx.p) !== 101)
      TomlError.x("invalid value", ctx, errPtr);
    return ctx.p++, true;
  }
  if (c === 102) {
    if (ctx.s.charCodeAt(++ctx.p) !== 97 || ctx.s.charCodeAt(++ctx.p) !== 108 || ctx.s.charCodeAt(++ctx.p) !== 115 || ctx.s.charCodeAt(++ctx.p) !== 101)
      TomlError.x("invalid value", ctx, errPtr);
    return ctx.p++, false;
  }
  if (c === 43 || c === 45) {
    return parseNumber(ctx, ctx.p, ctx.s.charCodeAt(++ctx.p), 44 - c, end);
  }
  if (ctx.s.charCodeAt(ctx.p + 4) === 45 && ctx.s.charCodeAt(ctx.p + 7) === 45) {
    return parseDate(ctx, c, end);
  }
  if (ctx.s.charCodeAt(ctx.p + 2) === 58) {
    return parseTime(ctx, c, end);
  }
  return parseNumber(ctx, ctx.p, c, 0, end);
}
function parseNumber(ctx, startPtr, startChr, sign, endChr) {
  let c = startChr;
  let state = 0;
  let hasUnderscores = false;
  if (c === 105) {
    if (ctx.s.charCodeAt(++ctx.p) !== 110 || ctx.s.charCodeAt(++ctx.p) !== 102)
      TomlError.x("invalid value", ctx, startPtr);
    return ctx.p++, (sign || 1) / 0;
  }
  if (c === 110) {
    if (ctx.s.charCodeAt(++ctx.p) !== 97 || ctx.s.charCodeAt(++ctx.p) !== 110)
      TomlError.x("invalid value", ctx, startPtr);
    return ctx.p++, NaN;
  }
  if (c === 48) {
    if (++ctx.p >= ctx.s.length || isEndOfValue(c = ctx.s.charCodeAt(ctx.p), endChr))
      return ctx.bi === true ? 0n : 0;
    if (!sign) {
      if (c === 120)
        return parseIntegerBaseN(ctx, startPtr, 16, endChr);
      else if (c === 98)
        return parseIntegerBaseN(ctx, startPtr, 2, endChr);
      else if (c === 111)
        return parseIntegerBaseN(ctx, startPtr, 8, endChr);
    }
    if (c === 46)
      state = 2;
    else if (c === 101 || c === 69)
      state = 4;
    else
      TomlError.x("illegal leading zero", ctx, startPtr);
  } else if (!isDigit(c))
    TomlError.x("invalid value", ctx, startPtr);
  while (++ctx.p < ctx.s.length && (c = ctx.s.charCodeAt(ctx.p), !isEndOfValue(c, endChr))) {
    if (!state)
      state = 1;
    if (c === 95) {
      if (!(state & 1))
        TomlError.x("illegal underscore", ctx);
      state += 11;
      hasUnderscores = true;
    } else if (state === 1 && c === 46)
      state = 2;
    else if ((state === 1 || state === 3) && (c === 101 || c === 69))
      state = 4;
    else if (state === 4 && (c === 43 || c === 45)) {
      state = 6;
    } else if (!isDigit(c))
      TomlError.x(`illegal character in numeric literal`, ctx);
    else if (state > 9)
      state -= 11;
    else if (!(state & 1))
      state++;
  }
  if (!state) {
    let val = (startChr - 48) * (sign || 1);
    return ctx.bi === true ? BigInt(val) : val;
  }
  if (!(state & 1))
    TomlError.x("unfinished numeric value", ctx, startPtr);
  let str = ctx.s.slice(startPtr, ctx.p);
  if (hasUnderscores)
    str = str.replaceAll("_", "");
  return state > 1 ? parseFloat(str) : parseInteger(ctx, str, 10, startPtr);
}
function parseIntegerBaseN(ctx, startPtr, base, endChr) {
  let c, underscore = 1;
  while (++ctx.p < ctx.s.length && (c = ctx.s.charCodeAt(ctx.p), !isEndOfValue(c, endChr))) {
    if (c === 95) {
      if (underscore & 1)
        TomlError.x("illegal underscore", ctx);
      underscore = 3;
    } else if (!isDigit(c, base))
      TomlError.x(`illegal character in numeric literal`, ctx);
    else if (underscore & 1)
      underscore--;
  }
  if (underscore & 1)
    TomlError.x("unfinished numeric value", ctx);
  let str = ctx.s.slice(startPtr + 2, ctx.p);
  if (underscore)
    str = str.replaceAll("_", "");
  return parseInteger(ctx, str, base, startPtr);
}
function parseInteger(ctx, str, base, startPtr) {
  if (ctx.bi !== true)
    int: {
      let val = parseInt(str, base);
      if (!Number.isSafeInteger(val)) {
        if (ctx.bi)
          break int;
        TomlError.x("integer value cannot be represented losslessly", ctx, startPtr);
      }
      return val;
    }
  return base === 10 ? BigInt(str) : BigInt((base === 2 ? "0b" : base === 8 ? "0o" : "0x") + str);
}
function parseDate(ctx, c, endChr) {
  let startPtr = ctx.p++, unsafeSeparator;
  if (!isDigit(c) || !isDigit(ctx.s.charCodeAt(ctx.p++)) || !isDigit(ctx.s.charCodeAt(ctx.p++)) || !isDigit(ctx.s.charCodeAt(ctx.p++))) {
    return parseNumber(ctx, ctx.p = startPtr, c, 0, endChr);
  }
  ctx.p += 5;
  if (!isDigit(ctx.s.charCodeAt(ctx.p++)))
    TomlError.x("invalid date-time: date part is malformed", ctx, startPtr);
  if (ctx.p >= ctx.s.length || ((c = ctx.s.charCodeAt(ctx.p)) !== 32 || (unsafeSeparator = true, !isDigit(ctx.s.charCodeAt(ctx.p + 1)))) && c !== 84 && c !== 116) {
    let t2 = ctx.s.slice(startPtr, ctx.p);
    return readDate(ctx, t2, 3, false, startPtr);
  }
  if (ctx.s.charCodeAt(ctx.p += 3) !== 58)
    TomlError.x("invalid date-time: time part is malformed", ctx, startPtr);
  if (ctx.s.charCodeAt(ctx.p += 3) === 58)
    ctx.p += 3;
  if (ctx.s.charCodeAt(ctx.p) === 46)
    while (isDigit(ctx.s.charCodeAt(++ctx.p)))
      ;
  if (c = ctx.s.charCodeAt(ctx.p)) {
    if (c === 90 || c === 122) {
      let t2 = ctx.s.slice(startPtr, ++ctx.p);
      return readDate(ctx, t2, 1, unsafeSeparator, startPtr, "[+00:00]");
    }
    if (c === 43 || c === 45) {
      let t2 = ctx.s.slice(startPtr, ctx.p += 6);
      return readDate(ctx, t2, 1, unsafeSeparator, startPtr, !ctx.ld && "[" + ctx.s.slice(ctx.p - 6, ctx.p) + "]");
    }
  }
  let t = ctx.s.slice(startPtr, ctx.p);
  return readDate(ctx, t, 2, unsafeSeparator, startPtr);
}
function parseTime(ctx, c, endChr) {
  let start = ctx.p;
  if (!isDigit(c) || !isDigit(ctx.s.charCodeAt(++ctx.p))) {
    return parseNumber(ctx, --ctx.p, c, 0, endChr);
  }
  if (ctx.s.charCodeAt(ctx.p += 4) === 58)
    ctx.p += 3;
  if (ctx.s.charCodeAt(ctx.p) === 46)
    while (isDigit(ctx.s.charCodeAt(++ctx.p)))
      ;
  let t = ctx.s.slice(start, ctx.p);
  return readDate(ctx, t, 4, false, start);
}
function readDate(ctx, str, type, unsafeDelim, errPtr, temporalSuffix) {
  if (ctx.ld) {
    let date = new TomlDate(str, type, unsafeDelim);
    if (!date.isValid())
      TomlError.x("invalid date", ctx, errPtr);
    return date;
  }
  try {
    if (temporalSuffix)
      str += temporalSuffix;
    switch (type) {
      case 1:
        return Temporal.ZonedDateTime.from(str);
      case 2:
        return Temporal.PlainDateTime.from(str);
      case 3:
        return Temporal.PlainDate.from(str);
      case 4:
        return Temporal.PlainTime.from(str);
    }
  } catch (e) {
    TomlError.x(e instanceof Error ? e.message : "" + e, ctx, errPtr);
  }
}

// ../../node_modules/.pnpm/smol-toml@1.9.1/node_modules/smol-toml/dist/util.js
function skipComment(ctx) {
  for (; ctx.p < ctx.s.length; ctx.p++) {
    let c = ctx.s.charCodeAt(ctx.p);
    if (c === 10)
      break;
    if (c === 13 && ctx.s.charCodeAt(ctx.p + 1) === 10) {
      ctx.p++;
      break;
    }
    if (c < 32 && c !== 9 || c === 127) {
      TomlError.x("control characters are not allowed in comments", ctx);
    }
  }
}
function skipVoid(ctx, banNewLines, banComments) {
  let c;
  while (ctx.p < ctx.s.length) {
    while (ctx.p < ctx.s.length && ((c = ctx.s.charCodeAt(ctx.p)) === 32 || c === 9 || !banNewLines && (c === 10 || c === 13 && ctx.s.charCodeAt(ctx.p + 1) === 10)))
      ctx.p++;
    if (banComments || c !== 35)
      break;
    skipComment(ctx);
  }
}

// ../../node_modules/.pnpm/smol-toml@1.9.1/node_modules/smol-toml/dist/struct.js
function parseKey(ctx, end = 61) {
  let startPtr;
  let state = 0;
  let parsed = [];
  let sliceStart;
  let c = ctx.s.charCodeAt(startPtr = ctx.p);
  do {
    if (c === end) {
      if (!state)
        TomlError.x("unexpected end of key", ctx);
      if (state === 1)
        parsed.push(ctx.s.slice(sliceStart, ctx.p));
      return ctx.p++, parsed;
    } else if (c === 46) {
      if (!state)
        TomlError.x("illegal empty bare key", ctx);
      if (state === 1)
        parsed.push(ctx.s.slice(sliceStart, ctx.p));
      state = 0;
    } else if (!state && (c === 34 || c === 39)) {
      if (c === ctx.s.charCodeAt(ctx.p + 1) && c === ctx.s.charCodeAt(ctx.p + 2))
        TomlError.x("illegal quoted key: multiline strings are not allowed", ctx);
      parsed.push(parseString(ctx));
      state = 2;
      ctx.p--;
    } else if (c === 32 || c === 9) {
      if (state === 1) {
        parsed.push(ctx.s.slice(sliceStart, ctx.p));
        state = 2;
      }
    } else if (state === 2 || c < 48 && c !== 45 || c > 57 && c < 65 || c > 90 && c < 97 && c !== 95 || c > 122) {
      TomlError.x("illegal character in key", ctx);
    } else if (!state) {
      state = 1;
      sliceStart = ctx.p;
    }
  } while (c = ctx.s.charCodeAt(++ctx.p));
  TomlError.x("incomplete key-value: cannot find end of key", ctx, startPtr);
}
function parseInlineTable(ctx) {
  let startPtr = ctx.p++;
  let res = /* @__PURE__ */ Object.create(null);
  let seen = /* @__PURE__ */ new Set();
  let c;
  while (ctx.p < ctx.s.length) {
    skipVoid(ctx);
    if ((c = ctx.s.charCodeAt(ctx.p)) === 125) {
      ctx.p++;
      return res;
    }
    let k;
    let t = res;
    let hasOwn = false;
    let errPtr = ctx.p;
    let key = parseKey(ctx);
    for (let i = 0; i < key.length; i++) {
      if (i)
        t = hasOwn ? t[k] : t[k] = /* @__PURE__ */ Object.create(null);
      k = key[i];
      if ((hasOwn = Object.hasOwn(t, k)) && (typeof t[k] !== "object" || seen.has(t[k]))) {
        TomlError.x("trying to redefine an already defined value", ctx, errPtr);
      }
      let unsafe = k === "__proto__";
      if (ctx.uk && (unsafe || k === "constructor")) {
        t = ctx.uk !== 1 && TomlError.x("document contains an unsafe property", ctx, errPtr);
        break;
      }
      if (!hasOwn && unsafe) {
        Object.defineProperty(t, k, { enumerable: true, configurable: true, writable: true });
      }
    }
    if (hasOwn) {
      TomlError.x("trying to redefine an already defined value", ctx, errPtr);
    }
    skipVoid(ctx, true, true);
    let value = extractValue(
      ctx,
      125
      /* } */
    );
    if (t && typeof (t[k] = value) === "object")
      seen.add(value);
    skipVoid(ctx);
    if ((c = ctx.s.charCodeAt(ctx.p++)) === 125) {
      return res;
    }
    if (c !== 44)
      TomlError.x("expected comma or end of structure", ctx, ctx.p - 1);
  }
  TomlError.x("unfinished table", ctx, startPtr);
}
function parseArray(ctx) {
  let startPtr = ctx.p++;
  let res = [];
  let c;
  while (ctx.p < ctx.s.length) {
    skipVoid(ctx);
    if ((c = ctx.s.charCodeAt(ctx.p)) === 93) {
      ctx.p++;
      return res;
    }
    res.push(extractValue(
      ctx,
      93
      /* ] */
    ));
    skipVoid(ctx);
    if ((c = ctx.s.charCodeAt(ctx.p++)) === 93) {
      return res;
    }
    if (c !== 44)
      TomlError.x("expected comma or end of structure", ctx, ctx.p - 1);
  }
  TomlError.x("unfinished array", ctx, startPtr);
}

// ../../node_modules/.pnpm/smol-toml@1.9.1/node_modules/smol-toml/dist/parse.js
function peekTable(ctx, key, table, meta, type) {
  let t = table;
  let m = meta;
  let k;
  let hasOwn = false;
  let state;
  for (let i = 0; i < key.length; i++) {
    if (i) {
      t = hasOwn ? t[k] : t[k] = /* @__PURE__ */ Object.create(null);
      m = (state = m[k]).c;
      if (type === 0 && (state.t === 1 || state.t === 2)) {
        return null;
      }
      if (state.t === 2) {
        let l = t.length - 1;
        t = t[l];
        m = m[l].c;
      }
    }
    k = key[i];
    if ((hasOwn = Object.hasOwn(t, k)) && m[k]?.t === 0 && m[k]?.d) {
      return null;
    }
    if (!hasOwn) {
      let unsafe = k === "__proto__";
      if (ctx.uk && (unsafe || k === "constructor"))
        return false;
      if (unsafe) {
        Object.defineProperty(t, k, { enumerable: true, configurable: true, writable: true });
        Object.defineProperty(m, k, { enumerable: true, configurable: true, writable: true });
      }
      m[k] = {
        t: i < key.length - 1 && type === 2 ? 3 : type,
        d: false,
        i: 0,
        c: /* @__PURE__ */ Object.create(null)
      };
    }
  }
  state = m[k];
  if (state.t !== type && !(type === 1 && state.t === 3)) {
    return null;
  }
  if (type === 2) {
    if (!state.d) {
      state.d = true;
      t[k] = [];
    }
    t[k].push(t = /* @__PURE__ */ Object.create(null));
    state.c[state.i++] = state = { t: 1, d: false, i: 0, c: /* @__PURE__ */ Object.create(null) };
  }
  if (state.d) {
    return null;
  }
  state.d = true;
  if (type === 1) {
    t = hasOwn ? t[k] : t[k] = /* @__PURE__ */ Object.create(null);
  } else if (type === 0 && hasOwn) {
    return null;
  }
  return [k, t, state.c];
}
function validateTablePeek(ctx, peek, ptr) {
  if (peek === null || ctx.uk === 2)
    TomlError.x(peek === null ? "trying to redefine an already defined table or value" : "document contains an unsafe property", ctx, ptr);
}
function parse(toml, options = {}) {
  let ctx = {
    s: toml,
    p: 0,
    d: options.maxDepth ?? 1e3,
    bi: options.integersAsBigInt ?? false,
    ld: options.useLegacyDate ?? true,
    uk: options.unsafeKeyBehaviour === "throw" ? 2 : options.unsafeKeyBehaviour === "drop" ? 1 : 0
  };
  let res = /* @__PURE__ */ Object.create(null);
  let meta = /* @__PURE__ */ Object.create(null);
  let tmp;
  let skipping = false;
  let tbl = res;
  let m = meta;
  if (toml.charCodeAt(0) === 65279)
    ctx.p++;
  skipVoid(ctx);
  while (ctx.p < toml.length) {
    if (toml.charCodeAt(ctx.p) === 91) {
      let isTableArray = toml.charCodeAt(++ctx.p) === 91;
      tmp = ctx.p += +isTableArray;
      skipping = false;
      let k = parseKey(
        ctx,
        93
        /* ] */
      );
      if (isTableArray) {
        if (toml.charCodeAt(ctx.p) !== 93) {
          TomlError.x("expected end of table array declaration", ctx);
        }
        ctx.p++;
      }
      let p = peekTable(
        ctx,
        k,
        res,
        meta,
        isTableArray ? 2 : 1
        /* Type.EXPLICIT */
      );
      if (!p) {
        validateTablePeek(ctx, p, tmp);
        skipping = true;
      } else {
        m = p[2];
        tbl = p[1];
      }
    } else {
      tmp = ctx.p;
      let k = parseKey(ctx);
      let p = peekTable(
        ctx,
        k,
        tbl,
        m,
        0
        /* Type.DOTTED */
      );
      if (!p && !skipping)
        validateTablePeek(ctx, p, tmp);
      skipVoid(ctx, true, true);
      let v = extractValue(ctx, void 0);
      if (p && !skipping)
        p[1][p[0]] = v;
    }
    skipVoid(ctx, true);
    if (ctx.p < toml.length && (tmp = toml.charCodeAt(ctx.p)) !== 10 && (tmp !== 13 || toml.charCodeAt(ctx.p + 1) !== 10)) {
      TomlError.x("each key-value declaration must be followed by an end-of-line", ctx);
    }
    skipVoid(ctx);
  }
  return res;
}

// ../../node_modules/.pnpm/smol-toml@1.9.1/node_modules/smol-toml/dist/stringify.js
var HAS_WELLFORMED = !!"".isWellFormed;

// src/config.ts
function allowList(doc, table) {
  const section = doc[table] ?? {};
  const allow = Array.isArray(section["allow"]) ? section["allow"] : [];
  return allow.map((entry) => {
    const glob = entry["glob"];
    const reason = entry["reason"];
    if (typeof glob !== "string" || typeof reason !== "string" || reason.trim() === "") {
      throw new Error(`.standards.toml: every [[${table}.allow]] entry needs a glob and a non-empty reason`);
    }
    return { glob, reason };
  });
}
function parseConfig(text) {
  const config2 = { waive: {}, pythonAllow: [], englishAllow: [] };
  if (text === void 0) return config2;
  const doc = parse(text);
  const waive = doc["waive"] ?? {};
  for (const [rule, reason] of Object.entries(waive)) {
    if (typeof reason !== "string" || reason.trim() === "") {
      throw new Error(`.standards.toml: the waiver for ${rule} needs a reason`);
    }
    config2.waive[rule] = reason;
  }
  config2.pythonAllow = allowList(doc, "python");
  config2.englishAllow = allowList(doc, "english");
  return config2;
}

// src/glob.ts
function globToRegExp(glob) {
  let re = "";
  for (let i = 0; i < glob.length; i++) {
    const c = glob[i];
    if (c === "*") {
      if (glob[i + 1] === "*") {
        if (glob[i + 2] === "/") {
          re += "(?:.*/)?";
          i += 2;
        } else {
          re += ".*";
          i += 1;
        }
      } else {
        re += "[^/]*";
      }
    } else if (c === "?") {
      re += "[^/]";
    } else {
      re += c.replace(/[.+^${}()|[\]\\]/g, "\\$&");
    }
  }
  return new RegExp(`^${re}$`);
}
function matchesAny(path, globs) {
  return globs.some((g) => globToRegExp(g).test(path));
}

// src/english.ts
var CJK = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}\u3000-\u303f\uff01-\uff60\uffe0-\uffe6]/u;
var hasCjk = (text) => CJK.test(text);
var CONTENT_GLOBS = [
  "**/i18n/**",
  "**/locales/**",
  "**/locale/**",
  "**/l10n/**",
  "**/testdata/**",
  "**/fixtures/**",
  "**/__fixtures__/**",
  "**/corpus/**",
  "**/README.*.md"
];
var BINARY_EXT = /\.(png|jpe?g|gif|webp|avif|ico|icns|bmp|tiff?|pdf|woff2?|ttf|otf|eot|zip|gz|tgz|xz|zst|7z|tar|wasm|node|so|dylib|dll|exe|bin|mp[34]|webm|mov|wav|ogg|flac|sqlite|db|pack|idx)$/i;
var LOCKFILE = /(^|\/)(pnpm-lock\.yaml|package-lock\.json|yarn\.lock|Cargo\.lock|bun\.lockb?|uv\.lock)$/;
var isTestFile = (f) => /(^|\/)(tests?|__tests__|e2e|benches)\//.test(f) || /\.(test|spec|bench)\.[cm]?[jt]sx?(\.jinja)?$/.test(f);
function lineAt(starts, i) {
  let lo = 0;
  let hi = starts.length - 1;
  while (lo < hi) {
    const mid = lo + hi + 1 >> 1;
    if (starts[mid] <= i) lo = mid;
    else hi = mid - 1;
  }
  return lo + 1;
}
function lineStarts(text) {
  const starts = [0];
  for (let i = 0; i < text.length; i++) if (text[i] === "\n") starts.push(i + 1);
  return starts;
}
function plainHits(text) {
  const hits = [];
  text.split("\n").forEach((l, i) => {
    if (hasCjk(l)) hits.push({ line: i + 1, kind: "text" });
  });
  return hits;
}
function stringEnd(text, start) {
  const quote = text[start];
  for (let j = start + 1; j < text.length; j++) {
    const d = text[j];
    if (d === "\\") j++;
    else if (d === quote) return j + 1;
    else if (d === "\n" && quote !== "`") return j;
  }
  return text.length;
}
function lexJs(text) {
  const out = [];
  let i = 0;
  let codeStart = 0;
  const flush = (end) => {
    if (end > codeStart) out.push({ kind: "code", start: codeStart, end });
  };
  while (i < text.length) {
    const c = text[i];
    if (c === "/" && text[i + 1] === "/") {
      flush(i);
      const end = text.indexOf("\n", i);
      const stop = end === -1 ? text.length : end;
      out.push({ kind: "comment", start: i, end: stop });
      i = codeStart = stop;
    } else if (c === "/" && text[i + 1] === "*") {
      flush(i);
      const end = text.indexOf("*/", i + 2);
      const stop = end === -1 ? text.length : end + 2;
      out.push({ kind: "comment", start: i, end: stop });
      i = codeStart = stop;
    } else if (c === '"' || c === "'" || c === "`") {
      flush(i);
      const stop = stringEnd(text, i);
      out.push({ kind: "string", start: i, end: stop });
      i = codeStart = stop;
    } else {
      i++;
    }
  }
  flush(text.length);
  return out;
}
function lexRust(text) {
  const out = [];
  let i = 0;
  let codeStart = 0;
  const flush = (end) => {
    if (end > codeStart) out.push({ kind: "code", start: codeStart, end });
  };
  const push = (kind, start, stop) => {
    flush(start);
    out.push({ kind, start, end: stop });
    i = codeStart = stop;
  };
  while (i < text.length) {
    const c = text[i];
    const prevIdent = i > 0 && /[\w]/.test(text[i - 1]);
    if (c === "/" && text[i + 1] === "/") {
      const end = text.indexOf("\n", i);
      push("comment", i, end === -1 ? text.length : end);
    } else if (c === "/" && text[i + 1] === "*") {
      let depth = 1;
      let j = i + 2;
      while (j < text.length && depth > 0) {
        if (text.startsWith("/*", j)) {
          depth++;
          j += 2;
        } else if (text.startsWith("*/", j)) {
          depth--;
          j += 2;
        } else j++;
      }
      push("comment", i, j);
    } else if (!prevIdent && /^(?:b|c)?r#*"/.test(text.slice(i, i + 260))) {
      const m = /^(?:b|c)?r(#*)"/.exec(text.slice(i, i + 260));
      const close = `"${m[1]}`;
      const end = text.indexOf(close, i + m[0].length);
      push("string", i, end === -1 ? text.length : end + close.length);
    } else if (c === '"' || !prevIdent && (c === "b" || c === "c") && text[i + 1] === '"') {
      let j = c === '"' ? i + 1 : i + 2;
      while (j < text.length && text[j] !== '"') j += text[j] === "\\" ? 2 : 1;
      push("string", i, Math.min(j + 1, text.length));
    } else if (c === "'") {
      const m = /^'(?:\\(?:u\{[0-9a-fA-F]+\}|x[0-9a-fA-F]{2}|.)|[^\\'\n])'/u.exec(text.slice(i, i + 16));
      if (m) push("string", i, i + m[0].length);
      else i++;
    } else {
      i++;
    }
  }
  flush(text.length);
  return out;
}
var TEST_CALL = /\b(?:it|test|describe|suite|bench)(?:\.\w+)*\s*\(\s*$/;
function testFileHits(text, lang) {
  const starts = lineStarts(text);
  const segments = lang === "js" ? lexJs(text) : lexRust(text);
  const hits = /* @__PURE__ */ new Map();
  let codeBefore = "";
  for (const s of segments) {
    const body = text.slice(s.start, s.end);
    if (s.kind === "code") codeBefore = body;
    if (!hasCjk(body)) continue;
    let kind = s.kind;
    if (s.kind === "string") {
      if (lang === "rust" || !TEST_CALL.test(codeBefore)) continue;
      kind = "test name";
    }
    const offset = body.search(CJK);
    const line = lineAt(starts, s.start + offset);
    if (!hits.has(line)) hits.set(line, kind);
  }
  return [...hits].map(([line, kind]) => ({ line, kind })).toSorted((a, b) => a.line - b.line);
}
function langOf(path) {
  const p = path.replace(/\.jinja$/, "");
  if (/\.[cm]?[jt]sx?$|\.vue$|\.svelte$/.test(p)) return "js";
  if (p.endsWith(".rs")) return "rust";
  return void 0;
}
function inScope(path, config2) {
  if (BINARY_EXT.test(path) || LOCKFILE.test(path)) return false;
  if (matchesAny(path, CONTENT_GLOBS)) return false;
  return !matchesAny(
    path,
    config2.englishAllow.map((a) => a.glob)
  );
}
function fileHits(path, text) {
  if (text.includes("\0") || text.includes("\uFFFD")) return [];
  if (!hasCjk(text)) return [];
  const l = langOf(path);
  if (l && isTestFile(path)) return testFileHits(text, l);
  if (l) {
    const starts = lineStarts(text);
    const lexed = l === "js" ? lexJs(text) : lexRust(text);
    const hits = /* @__PURE__ */ new Map();
    for (const s of lexed) {
      const body = text.slice(s.start, s.end);
      const offset = body.search(CJK);
      if (offset === -1) continue;
      const line = lineAt(starts, s.start + offset);
      if (!hits.has(line)) hits.set(line, s.kind);
    }
    return [...hits].map(([line, kind]) => ({ line, kind })).toSorted((a, b) => a.line - b.line);
  }
  return plainHits(text);
}
var WHERE = {
  code: ", in code",
  comment: ", in a comment",
  string: ", in a string literal",
  "test name": ", in a test name",
  text: ""
};
var ADVICE = "translate it, or move UI copy under i18n/ and test corpora under testdata/ (ADR-0006)";
function englishFindings(repo2, config2) {
  const out = [];
  for (const file of repo2.files) {
    if (!inScope(file, config2)) continue;
    const hits = fileHits(file, repo2.read(file) ?? "");
    if (hits.length === 0) continue;
    const first = hits[0];
    const lines = hits.length === 1 ? "1 line" : `${hits.length} lines`;
    out.push({
      rule: "S16",
      level: "warn",
      file,
      line: first.line,
      message: `CJK text on ${lines} (first at line ${first.line}${WHERE[first.kind]}): ${ADVICE}`
    });
  }
  return out;
}
function commitFindings(commits) {
  return commits.filter((c) => hasCjk(c.message)).map((c) => ({
    rule: "S16",
    level: "warn",
    message: `commit ${c.sha.slice(0, 9)} has CJK text in its message: "${c.message.split("\n")[0].slice(0, 72)}"; write commit messages in English`
  }));
}

// src/fs-repo.ts
import { spawnSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join, relative, sep } from "node:path";
var SKIP_DIRS = /* @__PURE__ */ new Set([".git", "node_modules", "target", "dist", ".venv", "venv", "__pycache__", ".pnpm-store"]);
function listFiles(root2) {
  const git = spawnSync("git", ["ls-files", "--cached", "--others", "--exclude-standard", "-z"], {
    cwd: root2,
    encoding: "utf8"
  });
  if (git.status === 0 && existsSync(join(root2, ".git"))) {
    return git.stdout.split("\0").filter((f) => f !== "" && existsSync(join(root2, f)));
  }
  const files = [];
  const walk = (dir) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      if (entry.isDirectory()) {
        if (!SKIP_DIRS.has(entry.name)) walk(join(dir, entry.name));
      } else if (entry.isFile()) {
        files.push(relative(root2, join(dir, entry.name)).split(sep).join("/"));
      }
    }
  };
  walk(root2);
  return files;
}
function fsRepo(root2) {
  const files = listFiles(root2).toSorted();
  const set = new Set(files);
  return {
    files,
    read(path) {
      if (!set.has(path)) return void 0;
      return readFileSync(join(root2, path), "utf8");
    }
  };
}
function gitCommits(root2, range2) {
  const git = spawnSync("git", ["log", "--no-merges", "--format=%H%x00%B%x1e", range2], {
    cwd: root2,
    encoding: "utf8"
  });
  if (git.status !== 0) throw new Error(`git log ${range2} failed: ${git.stderr.trim()}`);
  return git.stdout.split("").map((r) => r.replace(/^\n/, "")).filter((r) => r.includes("\0")).map((r) => {
    const [sha, message] = r.split("\0");
    return { sha, message: message.trim() };
  });
}

// src/motion.ts
var MOTION_DECL = /(?:^|[;{\s])(transition(?:-property|-duration|-delay)?|animation(?:-duration|-delay)?)\s*:\s*([^;{}]*)/g;
var TIME = /(?<![\w-])(\d*\.?\d+)(ms|s)\b/gi;
var INSTANT_MS = 10;
var LAYOUT = /^(?:width|height|min-width|min-height|max-width|max-height|top|right|bottom|left|inset(?:-[a-z-]+)?|margin(?:-[a-z-]+)?|padding(?:-[a-z-]+)?)$/;
var TIMING_WORDS = /* @__PURE__ */ new Set([
  "ease",
  "ease-in",
  "ease-out",
  "ease-in-out",
  "linear",
  "step-start",
  "step-end",
  "allow-discrete",
  "normal",
  "initial",
  "inherit",
  "unset",
  "revert",
  "!important",
  "important"
]);
function stripComments(css) {
  return css.replace(/\/\*[\s\S]*?\*\//g, " ");
}
function topLevelSplit(value) {
  const out = [];
  let depth = 0;
  let start = 0;
  for (let i = 0; i < value.length; i++) {
    const c = value[i];
    if (c === "(") depth++;
    else if (c === ")") depth--;
    else if (c === "," && depth === 0) {
      out.push(value.slice(start, i));
      start = i + 1;
    }
  }
  out.push(value.slice(start));
  return out.map((s) => s.trim()).filter((s) => s.length > 0);
}
function withoutFunctions(s) {
  let prev = "";
  let cur = s;
  while (cur !== prev) {
    prev = cur;
    cur = cur.replace(/[\w-]+\([^()]*\)/g, " ");
  }
  return cur;
}
function leafRules(text, context = []) {
  const out = [];
  let depth = 0;
  let start = 0;
  let prelude = "";
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (ch === "{") {
      if (depth === 0) {
        prelude = text.slice(start, i).trim();
        start = i + 1;
      }
      depth++;
    } else if (ch === "}") {
      depth--;
      if (depth === 0) {
        const body = text.slice(start, i);
        if (prelude.startsWith("@") && body.includes("{")) out.push(...leafRules(body, [...context, prelude]));
        else out.push({ context, prelude, body });
        start = i + 1;
      }
    } else if (ch === ";" && depth === 0) {
      start = i + 1;
    }
  }
  return out;
}
var COLLAPSE_SELECTOR = /\.m-collapse\b|\.m-details\b|::details-content/;
var COLLAPSE_PROPS = /* @__PURE__ */ new Set(["height", "grid-template-rows"]);
var REDUCED = /prefers-reduced-motion\s*:\s*reduce/;
function motionHits(cssText) {
  const css = stripComments(cssText);
  const hits = {
    literalDurations: [],
    transitionAll: 0,
    layoutProps: [],
    overshoot: [],
    infinite: false,
    stopsLoops: false,
    animates: false
  };
  for (const m of css.matchAll(/cubic-bezier\(\s*([^)]*)\)/g)) {
    const n = m[1].split(",").map((x) => Number(x.trim()));
    if (n.length === 4 && [n[1], n[3]].some((y) => y < 0 || y > 1)) hits.overshoot.push(m[0].replace(/\s+/g, " "));
  }
  for (const rule of leafRules(css)) {
    if (rule.prelude.startsWith("@keyframes")) continue;
    const reduced = rule.context.some((c) => REDUCED.test(c));
    if (reduced && /(?:^|[;\s])animation(?:-name)?\s*:\s*none\b/.test(rule.body)) hits.stopsLoops = true;
    for (const m of rule.body.matchAll(MOTION_DECL)) {
      const prop = m[1];
      const value = m[2].trim();
      if (!/^(none|0m?s|initial|unset|inherit|revert)$/i.test(value)) hits.animates = true;
      if (prop.startsWith("animation") && /\binfinite\b/.test(value)) hits.infinite = true;
      for (const t of withoutFunctions(value).matchAll(TIME)) {
        const ms = t[2].toLowerCase() === "s" ? Number(t[1]) * 1e3 : Number(t[1]);
        if (ms > INSTANT_MS) hits.literalDurations.push(t[0]);
      }
      if (prop !== "transition" && prop !== "transition-property") continue;
      const collapse = COLLAPSE_SELECTOR.test(rule.prelude);
      for (const seg of topLevelSplit(value)) {
        const bare = withoutFunctions(seg);
        const words = bare.split(/\s+/).filter((w) => w.length > 0 && !TIMING_WORDS.has(w.toLowerCase()) && !/^\d*\.?\d+m?s$/i.test(w));
        const hadTime = /\d*\.?\d+m?s\b/i.test(bare) || /var\(--dur/.test(seg);
        if (words.some((w) => w.toLowerCase() === "all")) hits.transitionAll++;
        else if (prop === "transition" && words.length === 0 && hadTime) hits.transitionAll++;
        for (const w of words) {
          const p = w.toLowerCase();
          if (collapse && COLLAPSE_PROPS.has(p)) continue;
          if (LAYOUT.test(p)) hits.layoutProps.push(w);
        }
      }
    }
  }
  return hits;
}
var isCss = (f) => /\.(css|scss)$/.test(f);
var isTokenFile = (f) => /(^|\/)[^/]*tokens[^/]*\.css$/.test(f);
var isTestish = (f) => /(^|\/)(e2e|tests?|__tests__|tools|crates)\//.test(f);
function some(items) {
  const more = items.length > 5 ? ` and ${items.length - 5} more` : "";
  return items.slice(0, 5).join("; ") + more;
}
function motionFindings(repo2, isFrontend2) {
  if (!isFrontend2) return [];
  const literal = [];
  const all = [];
  const layout = [];
  const overshoot = [];
  const loops = [];
  let animates = false;
  let reducedBranch = false;
  let stopsLoops = false;
  for (const f of repo2.files) {
    if (!isCss(f) || isTestish(f)) continue;
    const text = repo2.read(f) ?? "";
    if (/prefers-reduced-motion/.test(text)) reducedBranch = true;
    const h = motionHits(text);
    if (h.overshoot.length > 0) overshoot.push(`${f} (${h.overshoot[0]})`);
    stopsLoops ||= h.stopsLoops;
    if (isTokenFile(f)) continue;
    animates ||= h.animates;
    if (h.infinite) loops.push(f);
    if (h.literalDurations.length > 0)
      literal.push(`${f} (${h.literalDurations.length}, e.g. ${h.literalDurations[0]})`);
    if (h.transitionAll > 0) all.push(`${f} (${h.transitionAll})`);
    if (h.layoutProps.length > 0) layout.push(`${f} (${[...new Set(h.layoutProps)].join(", ")})`);
  }
  const out = [];
  const warn = (message) => out.push({ rule: "S18", level: "warn", message });
  if (literal.length > 0)
    warn(
      `durations written as literals: ${some(literal)}. Use var(--dur-*) so one scale drives every motion (ADR-0011)`
    );
  if (all.length > 0)
    warn(`transitions on all properties (\`all\`, or no property named): ${some(all)}. Name the properties (ADR-0011)`);
  if (layout.length > 0)
    warn(`transitions on layout properties: ${some(layout)}. Animate transform, opacity or clip-path (ADR-0011)`);
  if (overshoot.length > 0)
    warn(
      `easing curves that overshoot or bounce (y outside 0..1): ${some(overshoot)}. Motion is short and firm (ADR-0011)`
    );
  if (loops.length > 0 && !stopsLoops)
    warn(
      `infinite animations in ${some(loops)} but no \`animation: none\` under \`prefers-reduced-motion: reduce\`: loops stop (ADR-0011)`
    );
  if (animates && !reducedBranch)
    warn("the frontend animates but has no `@media (prefers-reduced-motion: reduce)` branch (ADR-0011)");
  return out;
}

// src/rules.ts
var REQUIRED_TASKS = ["check", "test", "build", "dev"];
var NODE_BASELINE = 26;
var NODE_FALLBACK = 24;
function readToml(repo2, path) {
  const text = repo2.read(path);
  if (text === void 0) return void 0;
  try {
    return parse(text);
  } catch (e) {
    return e instanceof Error ? e : new Error(String(e));
  }
}
function parseJsonc(text) {
  let out = "";
  let i = 0;
  while (i < text.length) {
    const c = text[i];
    if (c === '"') {
      let j = i + 1;
      while (j < text.length && text[j] !== '"') j += text[j] === "\\" ? 2 : 1;
      out += text.slice(i, j + 1);
      i = j + 1;
    } else if (c === "/" && text[i + 1] === "/") {
      while (i < text.length && text[i] !== "\n") i++;
    } else if (c === "/" && text[i + 1] === "*") {
      const end = text.indexOf("*/", i + 2);
      i = end === -1 ? text.length : end + 2;
    } else {
      out += c;
      i++;
    }
  }
  return JSON.parse(out.replace(/,(\s*[}\]])/g, "$1"));
}
function readJson(repo2, path) {
  const text = repo2.read(path);
  if (text === void 0) return void 0;
  try {
    return parseJsonc(text);
  } catch (e) {
    return e instanceof Error ? e : new Error(String(e));
  }
}
function asRecord(v) {
  return v !== null && typeof v === "object" && !Array.isArray(v) ? v : {};
}
function miseFile(repo2) {
  return ["mise.toml", ".mise.toml"].find((p) => repo2.files.includes(p));
}
var hasPackageJson = (repo2) => repo2.files.includes("package.json");
var hasCargo = (repo2) => repo2.files.includes("Cargo.toml");
var workflows = (repo2) => repo2.files.filter((f) => /^\.github\/workflows\/[^/]+\.ya?ml$/.test(f));
function listSome(items, sep2 = ", ") {
  const more = items.length > 5 ? ` and ${items.length - 5} more` : "";
  return items.slice(0, 5).join(sep2) + more;
}
var ADR_STATUS = /(?:^|\n)\s*[-*]?\s*(?:\*\*)?(?:Status|\u72b6\u6001)(?:\*\*)?\s*[:\uff1a]/i;
var ADR_CONTEXT = ["Context", "\u80CC\u666F"];
var ADR_DECISION = ["Decision", "\u51B3\u7B56", "\u51B3\u5B9A"];
var ADR_CONSEQUENCES = ["Consequences", "\u540E\u679C"];
var rules = [
  {
    id: "S01",
    title: "mise.toml exists",
    run(repo2) {
      if (miseFile(repo2)) return [];
      return [
        {
          rule: "S01",
          level: "error",
          message: "no mise.toml: every repository pins its tools and defines the shared entry tasks there"
        }
      ];
    }
  },
  {
    id: "S02",
    title: "mise defines the check / test / build / dev tasks",
    run(repo2) {
      const file = miseFile(repo2);
      if (!file) return [];
      const toml = readToml(repo2, file);
      if (toml instanceof Error) {
        return [{ rule: "S02", level: "error", file, message: `mise.toml does not parse: ${toml.message}` }];
      }
      const tasks = asRecord(toml?.["tasks"]);
      const fileTasks = repo2.files.map(
        (f) => /^(?:mise-tasks|\.mise\/tasks|\.config\/mise\/tasks|mise\/tasks)\/([^/.]+)(?:\.[^/]+)?$/.exec(f)?.[1]
      ).filter((x) => x !== void 0);
      const missing = REQUIRED_TASKS.filter((t) => !(t in tasks) && !fileTasks.includes(t));
      return missing.map((t) => ({
        rule: "S02",
        level: "error",
        file,
        message: `mise has no \`${t}\` task: every repository uses the same check / test / build / dev names`
      }));
    }
  },
  {
    id: "S03",
    title: "mise pins Node (26 LTS) and pnpm",
    run(repo2) {
      const file = miseFile(repo2);
      if (!file || !hasPackageJson(repo2)) return [];
      const toml = readToml(repo2, file);
      if (!toml || toml instanceof Error) return [];
      const tools = asRecord(toml["tools"]);
      const out = [];
      const node = tools["node"];
      if (node === void 0) {
        out.push({ rule: "S03", level: "error", file, message: "[tools] in mise.toml does not pin node" });
      } else {
        const major = Number.parseInt(String(node), 10);
        if (Number.isNaN(major) || major < NODE_FALLBACK) {
          out.push({
            rule: "S03",
            level: "error",
            file,
            message: `node = "${String(node)}": the baseline is Node ${NODE_BASELINE} LTS`
          });
        } else if (major < NODE_BASELINE) {
          out.push({
            rule: "S03",
            level: "warn",
            file,
            message: `node = "${String(node)}": the baseline is ${NODE_BASELINE}; ${NODE_FALLBACK} is allowed only where dsh does not run on it (decision 5)`
          });
        }
      }
      const pnpmKey = Object.keys(tools).find((k) => k === "pnpm" || k.endsWith(":pnpm") || k.endsWith("pnpm/pnpm"));
      if (!pnpmKey) {
        out.push({
          rule: "S03",
          level: "warn",
          file,
          message: "[tools] in mise.toml does not pin pnpm (with only the packageManager field, each machine needs corepack)"
        });
      }
      return out;
    }
  },
  {
    id: "S04",
    title: "Rust is pinned by rust-toolchain.toml",
    run(repo2) {
      if (!hasCargo(repo2)) return [];
      const out = [];
      if (!repo2.files.includes("rust-toolchain.toml") && !repo2.files.includes("rust-toolchain")) {
        out.push({
          rule: "S04",
          level: "error",
          message: "Cargo.toml without rust-toolchain.toml: the Rust version is pinned in the repository"
        });
      }
      const file = miseFile(repo2);
      const toml = file ? readToml(repo2, file) : void 0;
      if (toml && !(toml instanceof Error) && "rust" in asRecord(toml["tools"])) {
        out.push({
          rule: "S04",
          level: "warn",
          file,
          message: "[tools] in mise.toml lists rust: mise sets RUSTUP_TOOLCHAIN, which overrides rust-toolchain.toml; pin Rust only in rust-toolchain.toml"
        });
      }
      return out;
    }
  },
  {
    id: "S05",
    title: "No new Python",
    run(repo2, config2) {
      const allow = config2.pythonAllow.map((a) => a.glob);
      const py = repo2.files.filter(
        (f) => /\.pyi?$/.test(f) || /(^|\/)(pyproject\.toml|setup\.py|setup\.cfg|Pipfile|requirements[^/]*\.txt)$/.test(f)
      );
      const offending = py.filter((f) => !matchesAny(f, allow));
      if (offending.length === 0) return [];
      return [
        {
          rule: "S05",
          level: "error",
          message: `Python files: ${listSome(offending)}. New code is not written in Python; only existing code or Python-only engines may stay, listed with a reason under [[python.allow]] in .standards.toml`
        }
      ];
    }
  },
  {
    id: "S06",
    title: "pnpm: packageManager, engines.node, committed lockfile",
    run(repo2) {
      if (!hasPackageJson(repo2)) return [];
      const pkg = readJson(repo2, "package.json");
      if (pkg instanceof Error)
        return [{ rule: "S06", level: "error", file: "package.json", message: `does not parse: ${pkg.message}` }];
      const out = [];
      const pm = pkg?.["packageManager"];
      if (typeof pm !== "string" || !pm.startsWith("pnpm@")) {
        out.push({
          rule: "S06",
          level: "error",
          file: "package.json",
          message: "packageManager must be pnpm@<version>"
        });
      }
      if (typeof asRecord(pkg?.["engines"])["node"] !== "string") {
        out.push({ rule: "S06", level: "warn", file: "package.json", message: "no engines.node" });
      }
      if (!repo2.files.includes("pnpm-lock.yaml")) {
        out.push({
          rule: "S06",
          level: "error",
          message: "pnpm-lock.yaml is not committed: CI installs with --frozen-lockfile"
        });
      }
      return out;
    }
  },
  {
    id: "S07",
    title: "TypeScript: strict + noUncheckedIndexedAccess",
    run(repo2) {
      const file = ["tsconfig.base.json", "tsconfig.json"].find((p) => repo2.files.includes(p));
      if (!file) return [];
      const ts = readJson(repo2, file);
      if (ts instanceof Error) return [{ rule: "S07", level: "error", file, message: `does not parse: ${ts.message}` }];
      const co = asRecord(ts?.["compilerOptions"]);
      const out = [];
      for (const key of ["strict", "noUncheckedIndexedAccess"]) {
        if (co[key] !== true)
          out.push({ rule: "S07", level: "error", file, message: `compilerOptions.${key} must be true` });
      }
      if (co["erasableSyntaxOnly"] !== true) {
        out.push({
          rule: "S07",
          level: "warn",
          file,
          message: "compilerOptions.erasableSyntaxOnly is off: Node runs TypeScript by type stripping, which rejects enums, namespaces and parameter properties"
        });
      }
      return out;
    }
  },
  {
    id: "S08",
    title: "ADRs live in the repository, in one format",
    run(repo2) {
      const adrs = repo2.files.filter((f) => /^docs\/adr\/\d{4}-[^/]+\.md$/.test(f));
      if (adrs.length === 0) {
        return [
          {
            rule: "S08",
            level: "error",
            message: "no docs/adr/NNNN-title.md: technical decisions are recorded as ADRs in the repository"
          }
        ];
      }
      const out = [];
      for (const file of adrs) {
        const text = repo2.read(file) ?? "";
        const headings = [...text.matchAll(/^##\s+(.+?)\s*$/gm)].map((m) => m[1]);
        const has = (names) => headings.some((h) => names.some((n) => h.toLowerCase().startsWith(n.toLowerCase())));
        const missing = [];
        if (!ADR_STATUS.test(text)) missing.push('a "Status:" line');
        if (!has(ADR_CONTEXT)) missing.push("## Context");
        if (!has(ADR_DECISION)) missing.push("## Decision");
        if (!has(ADR_CONSEQUENCES)) missing.push("## Consequences");
        if (missing.length > 0) {
          out.push({ rule: "S08", level: "error", file, message: `ADR is missing ${missing.join(", ")}` });
        }
      }
      return out;
    }
  },
  {
    id: "S09",
    title: "Agent entry: AGENTS.md is canonical, CLAUDE.md points to it",
    run(repo2) {
      const out = [];
      if (!repo2.files.includes("AGENTS.md")) {
        out.push({
          rule: "S09",
          level: "error",
          message: "no AGENTS.md: the rules and routing table shared by every agent live there"
        });
      }
      const claude = repo2.read("CLAUDE.md");
      if (claude === void 0) {
        out.push({
          rule: "S09",
          level: "warn",
          message: "no CLAUDE.md: one line `@AGENTS.md` lets Claude Code read the same rules"
        });
      } else if (!claude.includes("AGENTS.md")) {
        out.push({
          rule: "S09",
          level: "warn",
          file: "CLAUDE.md",
          message: "CLAUDE.md does not reference AGENTS.md: keep one copy of the rules and import it with `@AGENTS.md`"
        });
      }
      return out;
    }
  },
  {
    id: "S10",
    title: "CI calls the shared entry tasks",
    run(repo2) {
      const wfs = workflows(repo2);
      if (wfs.length === 0)
        return [
          {
            rule: "S10",
            level: "error",
            message: "no .github/workflows: CI runs mise run check and mise run test"
          }
        ];
      const all = wfs.map((f) => repo2.read(f) ?? "").join("\n");
      const out = [];
      if (!/mise run check\b/.test(all))
        out.push({ rule: "S10", level: "error", message: "CI does not run `mise run check`" });
      if (!/mise run test\b/.test(all)) {
        out.push({
          rule: "S10",
          level: "warn",
          message: "CI does not run `mise run test` (separate steps work, but people, agents and CI should call the same command)"
        });
      }
      if (hasPackageJson(repo2) && /pnpm install(?![^\n]*--frozen-lockfile)/.test(all)) {
        out.push({ rule: "S10", level: "warn", message: "pnpm install in CI lacks --frozen-lockfile" });
      }
      return out;
    }
  },
  {
    id: "S11",
    title: "CI tests do not call a live LLM",
    run(repo2) {
      const out = [];
      const secret = /secrets\.([A-Z0-9_]*(?:OPENAI|ANTHROPIC|CLAUDE|DEEPSEEK|GLM|GEMINI|LLM|MAGPIE|CODEX|MOONSHOT|QWEN)[A-Z0-9_]*)/gi;
      for (const file of workflows(repo2)) {
        const text = repo2.read(file) ?? "";
        if (!/(mise run test|pnpm (?:-r )?test|cargo test|vitest|playwright)/.test(text)) continue;
        for (const m of text.matchAll(secret)) {
          out.push({
            rule: "S11",
            level: "error",
            file,
            message: `a workflow that runs tests references the model key ${m[1]}: CI replays recorded samples and never calls a live LLM`
          });
        }
      }
      return out;
    }
  },
  {
    id: "S12",
    title: "Shared lint and format configuration",
    run(repo2) {
      const out = [];
      const warn = (message) => out.push({ rule: "S12", level: "warn", message });
      if (!repo2.files.includes(".editorconfig")) warn("no .editorconfig");
      if (!repo2.files.includes(".pre-commit-config.yaml")) warn("no .pre-commit-config.yaml (pre-commit runs prek)");
      if (hasPackageJson(repo2)) {
        if (!repo2.files.some((f) => /^\.?oxlintrc\.jsonc?$/.test(f)))
          warn("no .oxlintrc.json (TypeScript is linted with Oxlint)");
        if (!repo2.files.some((f) => /^\.oxfmtrc\.jsonc?$/.test(f)))
          warn("no .oxfmtrc.json (TypeScript is formatted with Oxfmt)");
      }
      return out;
    }
  },
  {
    id: "S13",
    title: "Deliveries carry an acceptance record (Red check / Break check / Not run)",
    run(repo2) {
      const tpl = repo2.files.find(
        (f) => /^\.github\/pull_request_template\.md$/i.test(f) || f.startsWith(".github/PULL_REQUEST_TEMPLATE/")
      );
      if (tpl && /Red check/.test(repo2.read(tpl) ?? "")) return [];
      return [
        {
          rule: "S13",
          level: "warn",
          message: "no PR template with an acceptance record (.github/pull_request_template.md with Red check / Break check / Not run)"
        }
      ];
    }
  }
];
var isFrontend = (repo2) => repo2.files.some((f) => /(^|\/)vite\.config\.[cm]?[jt]s$/.test(f) || /\.(tsx|jsx|vue|svelte)$/.test(f));
var isTokenFile2 = (f) => /(^|\/)[^/]*tokens[^/]*\.css$/.test(f);
var isTestish2 = (f) => /(^|\/)(e2e|tests?|__tests__|tools|crates)\//.test(f) || /\.(test|spec)\.[cm]?[jt]sx?$/.test(f);
function cssColorLiterals(text) {
  const out = [];
  for (const decl of text.matchAll(/:([^;{}]*)[;}]/g)) {
    const value = decl[1];
    for (const m of value.matchAll(/#[0-9a-f]{3,8}\b|\b(?:rgba?|hsla?|oklch|oklab|lab|lch|hwb|color)\(/gi))
      out.push(m[0]);
  }
  return out;
}
function scriptColorLiterals(text) {
  return [...text.matchAll(/['"`]\s*(#[0-9a-f]{3,8}\b|(?:rgba?|hsla?|oklch|oklab|lab|lch|hwb)\()/gi)].map((m) => m[1]);
}
rules.push(
  {
    id: "S14",
    title: "Frontend: light and dark themes, wide gamut and HDR",
    run(repo2) {
      if (!isFrontend(repo2)) return [];
      const css = repo2.files.filter((f) => f.endsWith(".css")).map((f) => repo2.read(f) ?? "").join("\n");
      const missing = [];
      if (!/color-scheme\s*:/.test(css)) missing.push("`color-scheme`");
      if (!/light-dark\(|prefers-color-scheme/.test(css))
        missing.push("light and dark values (`light-dark()` or `prefers-color-scheme`)");
      if (!/\[data-theme|\[data-color-scheme|\.(?:dark|light)\b/.test(css))
        missing.push("an override for the theme the user picks (`html[data-theme]`)");
      if (!/\(\s*color-gamut\s*:/.test(css))
        missing.push("a wide-gamut tier (`@media (color-gamut: p3)`, base values stay sRGB)");
      if (!/dynamic-range-limit\s*:/.test(css)) missing.push("an HDR headroom limit (`dynamic-range-limit`)");
      if (missing.length === 0) return [];
      return [{ rule: "S14", level: "warn", message: `frontend styles lack ${missing.join(", ")} (ADR-0005)` }];
    }
  },
  {
    id: "S15",
    title: "Frontend: colours are written only in tokens files",
    run(repo2) {
      if (!isFrontend(repo2)) return [];
      const hits = [];
      for (const f of repo2.files) {
        if (isTokenFile2(f) || isTestish2(f)) continue;
        let found = [];
        if (/\.(css|scss)$/.test(f)) found = cssColorLiterals(repo2.read(f) ?? "");
        else if (/\.(tsx|jsx|vue|svelte)$/.test(f) || /^apps\/.*\.ts$/.test(f) && !f.endsWith(".d.ts"))
          found = scriptColorLiterals(repo2.read(f) ?? "");
        if (found.length > 0) hits.push(`${f} (${found.length}, e.g. ${found[0]})`);
      }
      if (hits.length === 0) return [];
      return [
        {
          rule: "S15",
          level: "warn",
          message: `colour literals outside tokens files: ${listSome(hits, "; ")}. Use var(--color-*) and keep the values in *tokens*.css (ADR-0005)`
        }
      ];
    }
  },
  {
    id: "S17",
    title: "Frontend: liquid glass surfaces with readable fallbacks",
    run(repo2) {
      if (!isFrontend(repo2)) return [];
      const css = repo2.files.filter((f) => /\.(css|scss)$/.test(f)).map((f) => repo2.read(f) ?? "").join("\n");
      if (!/backdrop-filter\s*:/.test(css)) {
        return [
          {
            rule: "S17",
            level: "warn",
            message: "no liquid glass: the floating layer (app bars, toolbars, menus, dialogs) uses backdrop-filter glass surfaces (ADR-0007; theme/glass.css in the template)"
          }
        ];
      }
      const missing = [];
      if (!/prefers-reduced-transparency/.test(css)) missing.push("`@media (prefers-reduced-transparency: reduce)`");
      if (!/prefers-contrast\s*:\s*more/.test(css)) missing.push("`@media (prefers-contrast: more)`");
      if (!/forced-colors\s*:\s*active/.test(css)) missing.push("`@media (forced-colors: active)`");
      if (missing.length === 0) return [];
      return [
        {
          rule: "S17",
          level: "warn",
          message: `glass surfaces lack opaque fallbacks for ${missing.join(", ")} (ADR-0007)`
        }
      ];
    }
  },
  {
    id: "S16",
    title: "Development artifacts are English",
    run: englishFindings
  },
  {
    id: "S18",
    title: "Frontend: motion uses the duration scale and respects reduced motion",
    run: (repo2) => motionFindings(repo2, isFrontend(repo2))
  }
);
function check(repo2, config2) {
  const out = [];
  for (const rule of rules) {
    if (config2.waive[rule.id] !== void 0) continue;
    out.push(...rule.run(repo2, config2));
  }
  return out;
}

// src/report.ts
var order = (f) => f.level === "error" ? 0 : 1;
var SHOWN_PER_RULE = 10;
function formatReport(findings2, config2) {
  const sorted = findings2.toSorted((a, b) => order(a) - order(b) || a.rule.localeCompare(b.rule));
  const lines = [];
  const shown = /* @__PURE__ */ new Map();
  for (const f of sorted) {
    const n = (shown.get(f.rule) ?? 0) + 1;
    shown.set(f.rule, n);
    if (n > SHOWN_PER_RULE) continue;
    const mark = f.level === "error" ? "\u2717" : "!";
    const where = f.file ? ` (${f.file}${f.line === void 0 ? "" : `:${f.line}`})` : "";
    lines.push(`${mark} ${f.rule}${where} ${f.message}`);
    if (n === SHOWN_PER_RULE) {
      const rest = sorted.filter((x) => x.rule === f.rule).length - SHOWN_PER_RULE;
      if (rest > 0) lines.push(`  \u2026 ${rest} more ${f.rule} findings (run with --json to list them all)`);
    }
  }
  for (const [rule, reason] of Object.entries(config2.waive)) {
    const title = rules.find((r) => r.id === rule)?.title ?? "unknown rule";
    lines.push(`- ${rule} waived (${title}): ${reason}`);
  }
  const errors = findings2.filter((f) => f.level === "error").length;
  const warns = findings2.length - errors;
  const counts = `${errors} error${errors === 1 ? "" : "s"}, ${warns} warning${warns === 1 ? "" : "s"}`;
  lines.push(errors === 0 ? `Passed: ${counts}` : `Failed: ${counts}`);
  return lines.join("\n");
}

// src/cli.ts
var HELP = `Usage: std-check [repo-dir] [--json] [--commits <git-range>]

  --json               print findings as JSON
  --commits <range>    also check commit messages in a git range (S16), e.g. origin/main..HEAD

Rules:`;
var args = process.argv.slice(2);
if (args.includes("--help") || args.includes("-h")) {
  console.log(HELP);
  for (const r of rules) console.log(`  ${r.id}  ${r.title}`);
  process.exit(0);
}
var json = args.includes("--json");
var rangeAt = args.indexOf("--commits");
var range = rangeAt === -1 ? void 0 : args[rangeAt + 1];
if (rangeAt !== -1 && (range === void 0 || range.startsWith("-"))) {
  console.error("--commits needs a git range, e.g. origin/main..HEAD");
  process.exit(2);
}
var root = resolve(args.find((a, i) => !a.startsWith("-") && (rangeAt === -1 || i !== rangeAt + 1)) ?? ".");
var repo = fsRepo(root);
var config;
try {
  config = parseConfig(repo.read(".standards.toml"));
} catch (e) {
  console.error(e instanceof Error ? e.message : String(e));
  process.exit(2);
}
var findings = check(repo, config);
if (range !== void 0 && config.waive["S16"] === void 0) {
  try {
    findings.push(...commitFindings(gitCommits(root, range)));
  } catch (e) {
    console.error(e instanceof Error ? e.message : String(e));
    process.exit(2);
  }
}
if (json) {
  console.log(JSON.stringify({ root, findings, waived: config.waive }, null, 2));
} else {
  console.log(formatReport(findings, config));
}
process.exit(findings.some((f) => f.level === "error") ? 1 : 0);
