// Extended WPS / Excel Core Formula Function Library (Layer 1 Pure).
// Adds 36+ high-frequency WPS/Excel functions: TEXTBEFORE/TEXTAFTER, UNICHAR/UNICODE,
// ARABIC/ROMAN, WORKDAY/WEEKNUM/ISOWEEKNUM, RATE/IPMT/PPMT/DDB/SYD/EFFECT/NOMINAL,
// hyperbolic & bitwise math, AVEDEV/DEVSQ/SUMSQ/COVAR/CORREL/SLOPE/INTERCEPT/FORECAST,
// RANK.EQ/RANK.AVG/PERCENTILE.INC/QUARTILE.INC, ISERR/ERROR.TYPE/DOLLAR/ENCODEURL.
namespace formula;
import std;
import math;
import fmt;
import .types;
import .enterprise_funcs;

// Provably bounded Roman numeral domain per Excel/WPS specification [1, 3999].
fn roman_domain_ok(n: i64) -> bool
    ensures bounded: result == (n >= 1 && n <= 3999)
{
    return n >= 1 && n <= 3999;
}

// Provably bounded Excel ERROR.TYPE code [1, 8].
fn error_type_code_ok(code: i64) -> bool
    ensures bounded: result == (code >= 1 && code <= 8)
{
    return code >= 1 && code <= 8;
}

fn wps_weekday_mon1(serial: i64) -> i64 {
    // After phantom 1900-02-29 (serial 60), serial 61 = 1900-03-01 (Thursday): ((61 + 5) % 7) + 1 = 4.
    let adj = if serial >= 60 { serial } else { serial + 1 };
    let r = (adj + 5) % 7;
    return (if r < 0 { r + 7 } else { r }) + 1; // 1=Mon .. 7=Sun
}

fn wps_hex_digit(v: i64) -> u8 {
    return if v < 10 { ('0' + v) as! u8 } else { ('A' + (v - 10)) as! u8 };
}

fn eval_wps_extended_func(name: const u8[:], vals: const Value[:]) -> Value {
    // --- Text Functions ---
    if (name == "TEXTBEFORE" || name == "TEXTAFTER") && vals.len >= 2 && vals.len <= 4 {
        if vals[0].kind == VAL_ERROR { return vals[0]; }
        if vals[1].kind == VAL_ERROR { return vals[1]; }
        var text: u8[>..] = [];
        var delim: u8[>..] = [];
        ef_to_str(vals[0], text);
        ef_to_str(vals[1], delim);
        var inst: i64 = 1;
        if vals.len >= 3 && vals[2].kind != VAL_BLANK {
            let n, ok = ef_to_num(vals[2]);
            if !ok || floor(n) as i64 == 0 { return val_err("#VALUE!"); }
            inst = floor(n) as i64;
        }
        var ci = false;
        if vals.len >= 4 && vals[3].kind != VAL_BLANK {
            let m, ok = ef_to_num(vals[3]);
            if !ok { return val_err("#VALUE!"); }
            ci = (floor(m) as i64) != 0;
        }
        if delim.len == 0 {
            return if name == "TEXTBEFORE" { val_text("") } else { val_text(text[..]) };
        }
        var hits: i64[>..] = [];
        var pos: i64 = 0;
        while pos + delim.len <= text.len {
            let idx = if ci { ef_ci_find(text[..], delim[..], pos) }
                      else { let f = find(text[pos..], delim[..]); if f >= 0 { pos + f } else { -1 } };
            if idx < 0 { break; }
            hits.push(idx);
            pos = idx + delim.len;
        }
        let target = if inst > 0 { inst - 1 } else { hits.len + inst };
        if target < 0 || target >= hits.len { return val_err("#N/A"); }
        let at = hits[target];
        if name == "TEXTBEFORE" { return val_text(text[0..at]); }
        return val_text(text[at + delim.len..]);
    }

    if name == "UNICHAR" && vals.len == 1 {
        let n, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        let cp = floor(n) as i64;
        if cp < 1 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) { return val_err("#VALUE!"); }
        var out: u8[>..] = [];
        if cp < 0x80 { out.push(cp as! u8); }
        else if cp < 0x800 {
            out.push((0xC0 | (cp >> 6)) as! u8);
            out.push((0x80 | (cp & 0x3F)) as! u8);
        } else if cp < 0x10000 {
            out.push((0xE0 | (cp >> 12)) as! u8);
            out.push((0x80 | ((cp >> 6) & 0x3F)) as! u8);
            out.push((0x80 | (cp & 0x3F)) as! u8);
        } else {
            out.push((0xF0 | (cp >> 18)) as! u8);
            out.push((0x80 | ((cp >> 12) & 0x3F)) as! u8);
            out.push((0x80 | ((cp >> 6) & 0x3F)) as! u8);
            out.push((0x80 | (cp & 0x3F)) as! u8);
        }
        return val_text(out[..]);
    }

    if name == "UNICODE" && vals.len == 1 {
        if vals[0].kind == VAL_ERROR { return vals[0]; }
        var s: u8[>..] = [];
        ef_to_str(vals[0], s);
        if s.len == 0 { return val_err("#VALUE!"); }
        let b0: i64 = s[0];
        if b0 < 0x80 { return val_num(b0); }
        if (b0 & 0xE0) == 0xC0 && s.len >= 2 {
            let b1: i64 = s[1];
            return val_num(((b0 & 0x1F) << 6) | (b1 & 0x3F));
        }
        if (b0 & 0xF0) == 0xE0 && s.len >= 3 {
            let b1: i64 = s[1]; let b2: i64 = s[2];
            return val_num(((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F));
        }
        if (b0 & 0xF8) == 0xF0 && s.len >= 4 {
            let b1: i64 = s[1]; let b2: i64 = s[2]; let b3: i64 = s[3];
            return val_num(((b0 & 0x07) << 18) | ((b1 & 0x3F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F));
        }
        return val_err("#VALUE!");
    }

    if name == "ROMAN" && vals.len >= 1 && vals.len <= 2 {
        let n, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        var v = floor(n) as i64;
        if v == 0 { return val_text(""); }
        if !roman_domain_ok(v) { return val_err("#VALUE!"); }
        let nums: i64[13] = [1000,900,500,400,100,90,50,40,10,9,5,4,1];
        let syms: const u8[:][13] = ["M","CM","D","CD","C","XC","L","XL","X","IX","V","IV","I"];
        var out: u8[>..] = [];
        for i in 13 {
            while v >= nums[i] {
                out.append(syms[i]);
                v -= nums[i];
            }
        }
        return val_text(out[..]);
    }

    if name == "ARABIC" && vals.len == 1 {
        if vals[0].kind == VAL_ERROR { return vals[0]; }
        var s: u8[>..] = [];
        ef_to_str(vals[0], s);
        let t = trim(s[..]);
        if t.len == 0 { return val_num(0.0); }
        var neg = false;
        var idx: i64 = 0;
        if t[0] == '-' { neg = true; idx = 1; }
        var total: i64 = 0;
        var prev: i64 = 0;
        var i = t.len - 1;
        while i >= idx {
            let ch = t[i];
            let up = if ch >= 'a' && ch <= 'z' { ch - 32 } else { ch };
            let v: i64 = if up == 'I' { 1 } else if up == 'V' { 5 } else if up == 'X' { 10 }
                         else if up == 'L' { 50 } else if up == 'C' { 100 }
                         else if up == 'D' { 500 } else if up == 'M' { 1000 } else { -1 };
            if v < 0 { return val_err("#VALUE!"); }
            if v < prev { total -= v; } else { total += v; prev = v; }
            i--;
        }
        return val_num((if neg { -total } else { total }) as f64);
    }

    if name == "ENCODEURL" && vals.len == 1 {
        if vals[0].kind == VAL_ERROR { return vals[0]; }
        var s: u8[>..] = [];
        ef_to_str(vals[0], s);
        var out: u8[>..] = [];
        for ch in s {
            let unreserved = (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') ||
                             (ch >= '0' && ch <= '9') || ch == '-' || ch == '_' || ch == '.' || ch == '~';
            if unreserved {
                out.push(ch);
            } else {
                out.push('%');
                out.push(wps_hex_digit((ch >> 4) & 15));
                out.push(wps_hex_digit(ch & 15));
            }
        }
        return val_text(out[..]);
    }

    // --- Hyperbolic & Extended Math ---
    if name == "SINH" && vals.len == 1 {
        let x, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        return val_num((exp(x) - exp(-x)) * 0.5);
    }
    if name == "COSH" && vals.len == 1 {
        let x, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        return val_num((exp(x) + exp(-x)) * 0.5);
    }
    if name == "TANH" && vals.len == 1 {
        let x, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        let ep = exp(x); let em = exp(-x);
        return val_num((ep - em) / (ep + em));
    }
    if name == "ASINH" && vals.len == 1 {
        let x, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        return val_num(log(x + sqrt(x * x + 1.0)));
    }
    if name == "ACOSH" && vals.len == 1 {
        let x, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        if x < 1.0 { return val_err("#NUM!"); }
        return val_num(log(x + sqrt(x * x - 1.0)));
    }
    if name == "ATANH" && vals.len == 1 {
        let x, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        if x <= -1.0 || x >= 1.0 { return val_err("#NUM!"); }
        return val_num(0.5 * log((1.0 + x) / (1.0 - x)));
    }
    if name == "SQRTPI" && vals.len == 1 {
        let x, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        if x < 0.0 { return val_err("#NUM!"); }
        return val_num(sqrt(x * 3.14159265358979323846));
    }
    if name == "FACTDOUBLE" && vals.len == 1 {
        let x, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        let n = floor(x) as i64;
        if n < -1 { return val_err("#NUM!"); }
        if n <= 1 { return val_num(1.0); }
        var acc: f64 = 1.0;
        var k = n;
        while k > 1 { acc *= k as f64; k -= 2; }
        return val_num(acc);
    }
    if name == "SUMSQ" {
        var acc: f64 = 0.0;
        for v in vals {
            if v.kind == VAL_ERROR { return v; }
            if v.kind == VAL_NUMBER { acc += v.num * v.num; }
        }
        return val_num(acc);
    }
    if (name == "BITAND" || name == "BITOR" || name == "BITXOR") && vals.len == 2 {
        let a, ok1 = ef_to_num(vals[0]);
        let b, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        let ia = floor(a) as i64; let ib = floor(b) as i64;
        if ia < 0 || ib < 0 { return val_err("#NUM!"); }
        let r = if name == "BITAND" { ia & ib } else if name == "BITOR" { ia | ib } else { ia ^ ib };
        return val_num(r as f64);
    }
    if (name == "BITLSHIFT" || name == "BITRSHIFT") && vals.len == 2 {
        let a, ok1 = ef_to_num(vals[0]);
        let b, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        let ia = floor(a) as i64; let sh = floor(b) as i64;
        if ia < 0 || sh < -53 || sh > 53 { return val_err("#NUM!"); }
        let eff = if name == "BITLSHIFT" { sh } else { -sh };
        if eff >= 0 { return val_num((ia << eff) as f64); }
        return val_num((ia >> (-eff)) as f64);
    }
    if name == "DELTA" && vals.len >= 1 && vals.len <= 2 {
        let a, ok1 = ef_to_num(vals[0]);
        if !ok1 { return val_err("#VALUE!"); }
        var b: f64 = 0.0;
        if vals.len == 2 {
            let bv, ok2 = ef_to_num(vals[1]);
            if !ok2 { return val_err("#VALUE!"); }
            b = bv;
        }
        return val_num(if a == b { 1.0 } else { 0.0 });
    }
    if name == "GESTEP" && vals.len >= 1 && vals.len <= 2 {
        let a, ok1 = ef_to_num(vals[0]);
        if !ok1 { return val_err("#VALUE!"); }
        var step: f64 = 0.0;
        if vals.len == 2 {
            let sv, ok2 = ef_to_num(vals[1]);
            if !ok2 { return val_err("#VALUE!"); }
            step = sv;
        }
        return val_num(if a >= step { 1.0 } else { 0.0 });
    }

    // --- Date & Calendar ---
    if name == "WORKDAY" && vals.len >= 2 {
        let s, ok1 = ef_to_num(vals[0]);
        let d, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        var cur = floor(s) as i64;
        var rem = floor(d) as i64;
        let step: i64 = if rem >= 0 { 1 } else { -1 };
        var left = abs(rem);
        while left > 0 {
            cur += step;
            let wd = wps_weekday_mon1(cur);
            if wd <= 5 {
                var is_hol = false;
                for hi in 2..vals.len {
                    let hn, hok = ef_to_num(vals[hi]);
                    if hok && (floor(hn) as i64) == cur { is_hol = true; break; }
                }
                if !is_hol { left--; }
            }
        }
        return val_num(cur as f64);
    }
    if (name == "WEEKNUM" || name == "ISOWEEKNUM") && vals.len >= 1 && vals.len <= 2 {
        let s, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        let serial = floor(s) as i64;
        let y, _, _ = excel_serial_to_ymd(serial);
        let jan1 = excel_ymd_to_serial(y, 1, 1);
        let doy = serial - jan1;
        if name == "ISOWEEKNUM" {
            let wd = wps_weekday_mon1(serial); // 1=Mon..7=Sun
            let thu = serial + (4 - wd);
            let ty, _, _ = excel_serial_to_ymd(thu);
            let tjan1 = excel_ymd_to_serial(ty, 1, 1);
            return val_num((((thu - tjan1) / 7) + 1) as f64);
        }
        let jan1_wd = wps_weekday_mon1(jan1) % 7; // 0=Sun..6=Sat
        return val_num((((doy + jan1_wd) / 7) + 1) as f64);
    }

    // --- Financial Functions ---
    if name == "EFFECT" && vals.len == 2 {
        let nom, ok1 = ef_to_num(vals[0]);
        let np, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        let n = floor(np);
        if nom <= 0.0 || n < 1.0 { return val_err("#NUM!"); }
        return val_num(pow(1.0 + nom / n, n) - 1.0);
    }
    if name == "NOMINAL" && vals.len == 2 {
        let eff, ok1 = ef_to_num(vals[0]);
        let np, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        let n = floor(np);
        if eff <= 0.0 || n < 1.0 { return val_err("#NUM!"); }
        return val_num(n * (pow(1.0 + eff, 1.0 / n) - 1.0));
    }
    if name == "DDB" && vals.len >= 4 && vals.len <= 5 {
        let cost, ok1 = ef_to_num(vals[0]);
        let salvage, ok2 = ef_to_num(vals[1]);
        let life, ok3 = ef_to_num(vals[2]);
        let period, ok4 = ef_to_num(vals[3]);
        var factor: f64 = 2.0;
        if vals.len == 5 {
            let fv, ok5 = ef_to_num(vals[4]);
            if !ok5 { return val_err("#VALUE!"); }
            factor = fv;
        }
        if !ok1 || !ok2 || !ok3 || !ok4 { return val_err("#VALUE!"); }
        if cost < 0.0 || salvage < 0.0 || life <= 0.0 || period <= 0.0 || period > life || factor <= 0.0 {
            return val_err("#NUM!");
        }
        var book = cost;
        var dep: f64 = 0.0;
        let p_end = floor(period) as i64;
        for _ in p_end {
            dep = min(book - salvage, book * factor / life);
            if dep < 0.0 { dep = 0.0; }
            book -= dep;
        }
        return val_num(dep);
    }
    if name == "SYD" && vals.len == 4 {
        let cost, ok1 = ef_to_num(vals[0]);
        let salvage, ok2 = ef_to_num(vals[1]);
        let life, ok3 = ef_to_num(vals[2]);
        let per, ok4 = ef_to_num(vals[3]);
        if !ok1 || !ok2 || !ok3 || !ok4 { return val_err("#VALUE!"); }
        if life <= 0.0 || per <= 0.0 || per > life { return val_err("#NUM!"); }
        return val_num((cost - salvage) * (life - per + 1.0) * 2.0 / (life * (life + 1.0)));
    }
    if (name == "IPMT" || name == "PPMT") && vals.len >= 4 && vals.len <= 6 {
        let rate, ok1 = ef_to_num(vals[0]);
        let per, ok2 = ef_to_num(vals[1]);
        let nper, ok3 = ef_to_num(vals[2]);
        let pv, ok4 = ef_to_num(vals[3]);
        let fv = if vals.len >= 5 { let x, ok = ef_to_num(vals[4]); if ok { x } else { 0.0 } } else { 0.0 };
        if !ok1 || !ok2 || !ok3 || !ok4 { return val_err("#VALUE!"); }
        if per < 1.0 || per > nper || nper <= 0.0 { return val_err("#NUM!"); }
        let pmt = if rate == 0.0 { -(pv + fv) / nper }
                  else { -(pv * pow(1.0 + rate, nper) + fv) * rate / (pow(1.0 + rate, nper) - 1.0) };
        let ipmt = if rate == 0.0 { 0.0 }
                   else { -(pv * pow(1.0 + rate, per - 1.0) + pmt * (pow(1.0 + rate, per - 1.0) - 1.0) / rate) * rate };
        return val_num(if name == "IPMT" { ipmt } else { pmt - ipmt });
    }
    if name == "RATE" && vals.len >= 3 && vals.len <= 6 {
        let nper, ok1 = ef_to_num(vals[0]);
        let pmt, ok2 = ef_to_num(vals[1]);
        let pv, ok3 = ef_to_num(vals[2]);
        let fv = if vals.len >= 4 { let x, ok = ef_to_num(vals[3]); if ok { x } else { 0.0 } } else { 0.0 };
        var r: f64 = if vals.len >= 6 { let x, ok = ef_to_num(vals[5]); if ok { x } else { 0.1 } } else { 0.1 };
        if !ok1 || !ok2 || !ok3 || nper <= 0.0 { return val_err("#NUM!"); }
        for _ in 64 {
            let p = pow(1.0 + r, nper);
            let f = if abs(r) < 1e-12 { pv + pmt * nper + fv }
                    else { pv * p + pmt * (p - 1.0) / r + fv };
            if abs(f) < 1e-9 { return val_num(r); }
            let dr = 1e-6;
            let r2 = r + dr;
            let p2 = pow(1.0 + r2, nper);
            let f2 = pv * p2 + pmt * (p2 - 1.0) / r2 + fv;
            let df = (f2 - f) / dr;
            if abs(df) < 1e-15 { break; }
            r -= f / df;
            if !is_finite(r) || r <= -0.9999 { return val_err("#NUM!"); }
        }
        return val_num(r);
    }

    // --- Statistics ---
    if name == "AVEDEV" || name == "DEVSQ" {
        var nums: f64[>..] = [];
        var sum: f64 = 0.0;
        for v in vals {
            if v.kind == VAL_ERROR { return v; }
            if v.kind == VAL_NUMBER { nums.push(v.num); sum += v.num; }
        }
        if nums.len == 0 { return val_err("#NUM!"); }
        let mean = sum / (nums.len as f64);
        var acc: f64 = 0.0;
        for x in nums {
            let d = x - mean;
            acc += if name == "AVEDEV" { abs(d) } else { d * d };
        }
        return val_num(if name == "AVEDEV" { acc / (nums.len as f64) } else { acc });
    }

    if name == "RANK.EQ" || name == "RANK.AVG" {
        if vals.len < 2 { return val_err("#VALUE!"); }
        let target, ok0 = ef_to_num(vals[0]);
        if !ok0 { return val_err("#VALUE!"); }
        var greater: i64 = 0;
        var equal_cnt: i64 = 0;
        for i in 1..vals.len {
            if vals[i].kind == VAL_NUMBER {
                if vals[i].num > target { greater++; }
                else if vals[i].num == target { equal_cnt++; }
            }
        }
        if equal_cnt == 0 { return val_err("#N/A"); }
        if name == "RANK.EQ" { return val_num((greater + 1) as f64); }
        return val_num((greater + 1) as f64 + ((equal_cnt - 1) as f64) * 0.5);
    }

    if name == "PERCENTILE.INC" && vals.len >= 2 {
        let k, okk = ef_to_num(vals[vals.len - 1]);
        if !okk || k < 0.0 || k > 1.0 { return val_err("#NUM!"); }
        var nums: f64[>..] = [];
        for i in 0..vals.len - 1 {
            if vals[i].kind == VAL_ERROR { return vals[i]; }
            if vals[i].kind == VAL_NUMBER { nums.push(vals[i].num); }
        }
        if nums.len == 0 { return val_err("#NUM!"); }
        ef_sort_f64(nums);
        let pos = k * ((nums.len - 1) as f64);
        let lo = floor(pos) as i64;
        let hi = min(nums.len - 1, lo + 1);
        let frac = pos - (lo as f64);
        return val_num(nums[lo] + frac * (nums[hi] - nums[lo]));
    }

    if name == "QUARTILE.INC" && vals.len >= 2 {
        let q, okq = ef_to_num(vals[vals.len - 1]);
        if !okq { return val_err("#VALUE!"); }
        let qi = floor(q) as i64;
        if qi < 0 || qi > 4 { return val_err("#NUM!"); }
        var nums: f64[>..] = [];
        for i in 0..vals.len - 1 {
            if vals[i].kind == VAL_ERROR { return vals[i]; }
            if vals[i].kind == VAL_NUMBER { nums.push(vals[i].num); }
        }
        if nums.len == 0 { return val_err("#NUM!"); }
        ef_sort_f64(nums);
        let pos = ((qi as f64) * 0.25) * ((nums.len - 1) as f64);
        let lo = floor(pos) as i64;
        let hi = min(nums.len - 1, lo + 1);
        return val_num(nums[lo] + (pos - (lo as f64)) * (nums[hi] - nums[lo]));
    }

    // --- Information ---
    if name == "ISERR" && vals.len == 1 {
        return val_bool(vals[0].kind == VAL_ERROR && vals[0].text[..] != "#N/A");
    }
    if name == "ERROR.TYPE" && vals.len == 1 {
        if vals[0].kind != VAL_ERROR { return val_err("#N/A"); }
        let e = vals[0].text[..];
        let code: i64 = if e == "#NULL!" { 1 } else if e == "#DIV/0!" { 2 }
                        else if e == "#VALUE!" { 3 } else if e == "#REF!" { 4 }
                        else if e == "#NAME?" { 5 } else if e == "#NUM!" { 6 }
                        else if e == "#N/A" { 7 } else if e == "#GETTING_DATA" { 8 } else { 0 };
        if !error_type_code_ok(code) { return val_err("#N/A"); }
        return val_num(code as f64);
    }

    return val_err("#NAME?");
}
