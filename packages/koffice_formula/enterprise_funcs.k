// Enterprise Formula Function Library (80+ Additional Excel Functions -> 114 Total):
// Lookup & Reference, Multi-Criteria Stats, Math & Trig, Text, Date & Time, Financial, Logical & Info.
// Pure Layer 1 (zero host I/O).
namespace formula;
import std;
import math;
import fmt;
import koffice_policy;
import koffice_grapheme;
import .types;

// --- Date serial math (1900 Excel date system) ---
fn is_leap_yr(y: i64) -> bool {
    return (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0);
}

fn days_in_month_cal(y: i64, m: i64) -> i64 {
    if m == 2 { return if is_leap_yr(y) { 29 } else { 28 }; }
    if m == 4 || m == 6 || m == 9 || m == 11 { return 30; }
    return 31;
}

// Convert (year, month, day) to Excel 1900 serial number (1900-01-01 = 1, Lotus 1-2-3 leap bug).
fn excel_ymd_to_serial(y_in: i64, m_in: i64, d_in: i64) -> i64 {
    var y = y_in;
    var m = m_in;
    // Normalize month overflow/underflow cleanly (Excel DATE(2026, 13, 1) -> 2027-01-01)
    while m > 12 { y++; m -= 12; }
    while m < 1 { y--; m += 12; }
    if y < 1900 { return 1; }
    var days: i64 = 0;
    var yr = 1900;
    while yr < y {
        days += if is_leap_yr(yr) { 366 } else { 365 };
        yr++;
    }
    var mo = 1;
    while mo < m {
        days += days_in_month_cal(y, mo);
        mo++;
    }
    days += d_in;
    // Excel Lotus 1900 phantom leap day (serial 60 = 1900-02-29)
    if y > 1900 || (y == 1900 && m > 2) { days += 1; }
    return days;
}

fn excel_serial_to_ymd(serial_in: i64) -> i64, i64, i64 {
    var s = serial_in;
    if s <= 1 { return 1900, 1, 1; }
    if s == 60 { return 1900, 2, 29; }
    if s > 60 { s -= 1; }
    var y = 1900;
    loop {
        let dy = if is_leap_yr(y) { 366 } else { 365 };
        if s <= dy { break; }
        s -= dy;
        y++;
        if y > 9999 { return 9999, 12, 31; }
    }
    var m = 1;
    while m <= 12 {
        let dm = days_in_month_cal(y, m);
        if s <= dm { return y, m, s; }
        s -= dm;
        m++;
    }
    return y, 12, 31;
}

fn ef_gcd(a_in: i64, b_in: i64) -> i64 {
    var a = abs(a_in);
    var b = abs(b_in);
    while b != 0 {
        let t = a % b;
        a = b;
        b = t;
    }
    return a;
}

fn ef_sort_f64(arr: f64[>..]&) {
    var i = 1;
    while i < arr.len {
        let k = arr[i];
        var j = i - 1;
        while j >= 0 && arr[j] > k {
            arr[j + 1] = arr[j];
            j--;
        }
        arr[j + 1] = k;
        i++;
    }
}

fn ef_ci_find(hay: const u8[:], needle: const u8[:], start0: i64) -> i64 {
    if needle.len == 0 { return start0; }
    if start0 < 0 || start0 + needle.len > hay.len { return -1; }
    var i = start0;
    while i + needle.len <= hay.len {
        var ok = true;
        for j in needle.len {
            let a = hay[i + j];
            let b = needle[j];
            let la = if a >= 'A' && a <= 'Z' { a + 32 } else { a };
            let lb = if b >= 'A' && b <= 'Z' { b + 32 } else { b };
            if la != lb { ok = false; break; }
        }
        if ok { return i; }
        i++;
    }
    return -1;
}

fn ef_col_letters(col0: i64, out: u8[>..]&) {
    var c = col0;
    var tmp: u8[..8] = [];
    loop {
        tmp.push(('A' + (c % 26)) as! u8);
        c = c / 26 - 1;
        if c < 0 { break; }
    }
    var i = tmp.len - 1;
    while i >= 0 { out.push(tmp[i]); i--; }
}

fn ef_to_str(v: Value, out: u8[>..]&) {
    out.clear();
    if v.kind == VAL_TEXT || v.kind == VAL_ERROR { out.append(v.text[..]); }
    else if v.kind == VAL_BOOL { out.append(if v.flag { "TRUE" } else { "FALSE" }); }
    else if v.kind == VAL_NUMBER {
        let iv = floor(v.num) as i64;
        if v.num == iv { format(out, iv); } else { format(out, v.num); }
    }
}

fn ef_to_num(v: Value) -> f64, bool {
    if v.kind == VAL_NUMBER { return v.num, true; }
    if v.kind == VAL_BOOL { return if v.flag { 1.0 } else { 0.0 }, true; }
    if v.kind == VAL_BLANK { return 0.0, true; }
    if v.kind == VAL_TEXT {
        let n, ok = parse_f64_strict(trim(v.text[..]));
        if ok { return n, true; }
    }
    return 0.0, false;
}

fn ef_val_eq(a: Value, b: Value) -> bool {
    if a.kind == VAL_NUMBER && b.kind == VAL_NUMBER { return a.num == b.num; }
    if a.kind == VAL_BOOL && b.kind == VAL_BOOL { return a.flag == b.flag; }
    if a.kind == VAL_TEXT && b.kind == VAL_TEXT {
        if a.text.len != b.text.len { return false; }
        for i in a.text.len {
            let ca = a.text[i]; let cb = b.text[i];
            let la = if ca >= 'A' && ca <= 'Z' { ca + 32 } else { ca };
            let lb = if cb >= 'A' && cb <= 'Z' { cb + 32 } else { cb };
            if la != lb { return false; }
        }
        return true;
    }
    let na, oka = ef_to_num(a);
    let nb, okb = ef_to_num(b);
    if oka && okb && a.kind != VAL_TEXT && b.kind != VAL_TEXT { return na == nb; }
    return false;
}

// Evaluate all 80+ enterprise scalar/aggregate Excel functions!
fn eval_enterprise_func(name: const u8[:], vals: const Value[:]) -> Value {
    // --- Statistical & Aggregates ---
    if name == "PRODUCT" {
        var prod: f64 = 1.0;
        var any = false;
        for v in vals {
            if v.kind == VAL_ERROR { return v; }
            if v.kind == VAL_NUMBER { prod *= v.num; any = true; }
        }
        return val_num(if any { prod } else { 0.0 });
    }
    if name == "MEDIAN" {
        var nums: f64[>..] = [];
        for v in vals {
            if v.kind == VAL_ERROR { return v; }
            if v.kind == VAL_NUMBER { nums.push(v.num); }
        }
        if nums.len == 0 { return val_err("#NUM!"); }
        ef_sort_f64(nums);
        let m = nums.len / 2;
        if nums.len % 2 == 1 { return val_num(nums[m]); }
        return val_num((nums[m - 1] + nums[m]) * 0.5);
    }
    if name == "STDEV" || name == "STDEV.S" || name == "STDEVP" || name == "STDEV.P" ||
       name == "VAR" || name == "VAR.S" || name == "VARP" || name == "VAR.P" {
        var nums: f64[>..] = [];
        var sum: f64 = 0.0;
        for v in vals {
            if v.kind == VAL_ERROR { return v; }
            if v.kind == VAL_NUMBER { nums.push(v.num); sum += v.num; }
        }
        let is_pop = name == "STDEVP" || name == "STDEV.P" || name == "VARP" || name == "VAR.P";
        if nums.len == 0 || (!is_pop && nums.len < 2) { return val_err("#DIV/0!"); }
        let mean = sum / nums.len;
        var sq: f64 = 0.0;
        for x in nums { let d = x - mean; sq += d * d; }
        let denom: f64 = if is_pop { nums.len } else { nums.len - 1 };
        let variance = sq / denom;
        if name == "VAR" || name == "VAR.S" || name == "VARP" || name == "VAR.P" {
            return val_num(variance);
        }
        return val_num(sqrt(variance));
    }
    if name == "GEOMEAN" {
        var log_sum: f64 = 0.0;
        var cnt = 0;
        for v in vals {
            if v.kind == VAL_ERROR { return v; }
            if v.kind == VAL_NUMBER {
                if v.num <= 0.0 { return val_err("#NUM!"); }
                log_sum += log(v.num);
                cnt++;
            }
        }
        if cnt == 0 { return val_err("#NUM!"); }
        return val_num(exp(log_sum / cnt));
    }
    if name == "HARMEAN" {
        var inv_sum: f64 = 0.0;
        var cnt = 0;
        for v in vals {
            if v.kind == VAL_ERROR { return v; }
            if v.kind == VAL_NUMBER {
                if v.num <= 0.0 { return val_err("#NUM!"); }
                inv_sum += 1.0 / v.num;
                cnt++;
            }
        }
        if cnt == 0 || inv_sum == 0.0 { return val_err("#NUM!"); }
        return val_num(cnt / inv_sum);
    }
    if (name == "LARGE" || name == "SMALL") && vals.len >= 2 {
        let kf, okk = ef_to_num(vals[vals.len - 1]);
        if !okk { return val_err("#VALUE!"); }
        let k = floor(kf) as i64;
        var nums: f64[>..] = [];
        for i in vals.len - 1 {
            if vals[i].kind == VAL_NUMBER { nums.push(vals[i].num); }
        }
        if k < 1 || k > nums.len { return val_err("#NUM!"); }
        ef_sort_f64(nums);
        return val_num(if name == "SMALL" { nums[k - 1] } else { nums[nums.len - k] });
    }
    if name == "PERCENTILE" && vals.len >= 2 {
        let p, okp = ef_to_num(vals[vals.len - 1]);
        if !okp || p < 0.0 || p > 1.0 { return val_err("#NUM!"); }
        var nums: f64[>..] = [];
        for i in vals.len - 1 {
            if vals[i].kind == VAL_NUMBER { nums.push(vals[i].num); }
        }
        if nums.len == 0 { return val_err("#NUM!"); }
        ef_sort_f64(nums);
        let idx = p * (nums.len - 1);
        let lo = floor(idx) as i64;
        let hi = min(nums.len - 1, lo + 1);
        let frac = idx - lo;
        return val_num(nums[lo] + frac * (nums[hi] - nums[lo]));
    }
    if name == "QUARTILE" && vals.len >= 2 {
        let qf, okq = ef_to_num(vals[vals.len - 1]);
        if !okq { return val_err("#VALUE!"); }
        let q = floor(qf) as i64;
        if q < 0 || q > 4 { return val_err("#NUM!"); }
        var nums: f64[>..] = [];
        for i in vals.len - 1 {
            if vals[i].kind == VAL_NUMBER { nums.push(vals[i].num); }
        }
        if nums.len == 0 { return val_err("#NUM!"); }
        ef_sort_f64(nums);
        let p = q * 0.25;
        let idx = p * (nums.len - 1);
        let lo = floor(idx) as i64;
        let hi = min(nums.len - 1, lo + 1);
        let frac = idx - lo;
        return val_num(nums[lo] + frac * (nums[hi] - nums[lo]));
    }
    if (name == "MODE" || name == "MODE.SNGL") && vals.len >= 1 {
        var nums: f64[>..] = [];
        for v in vals { if v.kind == VAL_NUMBER { nums.push(v.num); } }
        if nums.len < 2 { return val_err("#N/A"); }
        ef_sort_f64(nums);
        var best_val: f64 = 0.0;
        var best_cnt: i64 = 1;
        var cur_cnt: i64 = 1;
        for i in 1..nums.len {
            if nums[i] == nums[i - 1] {
                cur_cnt++;
                if cur_cnt > best_cnt { best_cnt = cur_cnt; best_val = nums[i]; }
            } else {
                cur_cnt = 1;
            }
        }
        if best_cnt < 2 { return val_err("#N/A"); }
        return val_num(best_val);
    }
    if name == "RANK" && vals.len >= 2 {
        let target, okt = ef_to_num(vals[0]);
        if !okt { return val_err("#VALUE!"); }
        var higher = 0;
        var found = false;
        for i in 1..vals.len {
            if vals[i].kind == VAL_NUMBER {
                if vals[i].num == target { found = true; }
                if vals[i].num > target { higher++; }
            }
        }
        if !found { return val_err("#N/A"); }
        return val_num(higher + 1);
    }

    // --- Math & Trigonometry ---
    if name == "INT" && vals.len == 1 {
        let n, ok = ef_to_num(vals[0]);
        return if ok { val_num(floor(n)) } else { val_err("#VALUE!") };
    }
    if name == "TRUNC" && (vals.len == 1 || vals.len == 2) {
        let n, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        var d: i64 = 0;
        if vals.len == 2 {
            let df, okd = ef_to_num(vals[1]);
            if !okd { return val_err("#VALUE!"); }
            d = floor(df) as i64;
        }
        let sc = pow(10.0, d as f64);
        let v = n * sc;
        let tr = if v >= 0.0 { floor(v) } else { ceil(v) };
        return val_num(tr / sc);
    }
    if name == "SIGN" && vals.len == 1 {
        let n, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        return val_num(if n > 0.0 { 1.0 } else if n < 0.0 { -1.0 } else { 0.0 });
    }
    if name == "FLOOR" && (vals.len == 1 || vals.len == 2) {
        let n, ok1 = ef_to_num(vals[0]);
        if !ok1 { return val_err("#VALUE!"); }
        let sig = if vals.len == 2 { let s, ok2 = ef_to_num(vals[1]); if !ok2 || s == 0.0 { return val_err("#DIV/0!"); } s } else { 1.0 };
        return val_num(floor(n / sig) * sig);
    }
    if name == "CEILING" && (vals.len == 1 || vals.len == 2) {
        let n, ok1 = ef_to_num(vals[0]);
        if !ok1 { return val_err("#VALUE!"); }
        let sig = if vals.len == 2 { let s, ok2 = ef_to_num(vals[1]); if !ok2 || s == 0.0 { return val_err("#DIV/0!"); } s } else { 1.0 };
        return val_num(ceil(n / sig) * sig);
    }
    if name == "MROUND" && vals.len == 2 {
        let n, ok1 = ef_to_num(vals[0]);
        let m, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        if m == 0.0 { return val_num(0.0); }
        return val_num(floor(n / m + 0.5) * m);
    }
    if (name == "ROUNDUP" || name == "ROUNDDOWN") && (vals.len == 1 || vals.len == 2) {
        let n, ok1 = ef_to_num(vals[0]);
        if !ok1 { return val_err("#VALUE!"); }
        var d: i64 = 0;
        if vals.len == 2 { let df, ok2 = ef_to_num(vals[1]); if !ok2 { return val_err("#VALUE!"); } d = floor(df) as i64; }
        let sc = pow(10.0, d as f64);
        let a = abs(n) * sc;
        let r = if name == "ROUNDUP" { ceil(a) } else { floor(a) };
        return val_num(if n < 0.0 { -r / sc } else { r / sc });
    }
    if name == "EVEN" && vals.len == 1 {
        let n, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        let c = ceil(abs(n) * 0.5) * 2.0;
        return val_num(if n < 0.0 { -c } else { c });
    }
    if name == "ODD" && vals.len == 1 {
        let n, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        if n == 0.0 { return val_num(1.0); }
        var iv = ceil(abs(n)) as i64;
        if iv % 2 == 0 { iv++; }
        return val_num(if n < 0.0 { -(iv as f64) } else { iv as f64 });
    }
    if name == "QUOTIENT" && vals.len == 2 {
        let a, ok1 = ef_to_num(vals[0]);
        let b, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        if b == 0.0 { return val_err("#DIV/0!"); }
        let q = a / b;
        return val_num(if q >= 0.0 { floor(q) } else { ceil(q) });
    }
    if name == "EXP" && vals.len == 1 { let n, ok = ef_to_num(vals[0]); return if ok { val_num(exp(n)) } else { val_err("#VALUE!") }; }
    if name == "LN" && vals.len == 1 { let n, ok = ef_to_num(vals[0]); return if ok && n > 0.0 { val_num(log(n)) } else { val_err("#NUM!") }; }
    if name == "LOG10" && vals.len == 1 { let n, ok = ef_to_num(vals[0]); return if ok && n > 0.0 { val_num(log(n) / log(10.0)) } else { val_err("#NUM!") }; }
    if name == "LOG" && (vals.len == 1 || vals.len == 2) {
        let n, ok1 = ef_to_num(vals[0]);
        let b = if vals.len == 2 { let bv, ok2 = ef_to_num(vals[1]); if !ok2 || bv <= 0.0 || bv == 1.0 { return val_err("#NUM!"); } bv } else { 10.0 };
        if !ok1 || n <= 0.0 { return val_err("#NUM!"); }
        return val_num(log(n) / log(b));
    }
    if name == "SIN" && vals.len == 1 { let n, ok = ef_to_num(vals[0]); return if ok { val_num(sin(n)) } else { val_err("#VALUE!") }; }
    if name == "COS" && vals.len == 1 { let n, ok = ef_to_num(vals[0]); return if ok { val_num(cos(n)) } else { val_err("#VALUE!") }; }
    if name == "TAN" && vals.len == 1 { let n, ok = ef_to_num(vals[0]); return if ok { val_num(tan(n)) } else { val_err("#VALUE!") }; }
    if name == "ASIN" && vals.len == 1 { let n, ok = ef_to_num(vals[0]); return if ok && n >= -1.0 && n <= 1.0 { val_num(asin(n)) } else { val_err("#NUM!") }; }
    if name == "ACOS" && vals.len == 1 { let n, ok = ef_to_num(vals[0]); return if ok && n >= -1.0 && n <= 1.0 { val_num(acos(n)) } else { val_err("#NUM!") }; }
    if name == "ATAN" && vals.len == 1 { let n, ok = ef_to_num(vals[0]); return if ok { val_num(atan(n)) } else { val_err("#VALUE!") }; }
    if name == "ATAN2" && vals.len == 2 {
        let x, ok1 = ef_to_num(vals[0]);
        let y, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        if x == 0.0 && y == 0.0 { return val_err("#DIV/0!"); }
        return val_num(atan2(y, x));
    }
    if name == "COMBIN" && vals.len == 2 {
        let nf, ok1 = ef_to_num(vals[0]);
        let kf, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 || nf < 0.0 || kf < 0.0 || kf > nf { return val_err("#NUM!"); }
        let n = floor(nf) as i64;
        var k = floor(kf) as i64;
        if k > n - k { k = n - k; }
        var res: f64 = 1.0;
        for i in 1..k + 1 { res = res * (n - k + i) / i; }
        return val_num(floor(res + 0.5));
    }
    if name == "PERMUT" && vals.len == 2 {
        let nf, ok1 = ef_to_num(vals[0]);
        let kf, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 || nf < 0.0 || kf < 0.0 || kf > nf { return val_err("#NUM!"); }
        let n = floor(nf) as i64;
        let k = floor(kf) as i64;
        var res: f64 = 1.0;
        for i in k { res *= (n - i); }
        return val_num(res);
    }
    if name == "DEGREES" && vals.len == 1 { let n, ok = ef_to_num(vals[0]); return if ok { val_num(n * 180.0 / 3.141592653589793) } else { val_err("#VALUE!") }; }
    if name == "RADIANS" && vals.len == 1 { let n, ok = ef_to_num(vals[0]); return if ok { val_num(n * 3.141592653589793 / 180.0) } else { val_err("#VALUE!") }; }
    if name == "FACT" && vals.len == 1 {
        let nf, ok = ef_to_num(vals[0]);
        if !ok || nf < 0.0 || nf > 170.0 { return val_err("#NUM!"); }
        let n = floor(nf) as i64;
        var f: f64 = 1.0;
        var k = 2;
        while k <= n { f *= k; k++; }
        return val_num(f);
    }
    if name == "GCD" && vals.len >= 1 {
        var g: i64 = 0;
        for v in vals {
            let nf, ok = ef_to_num(v);
            if !ok || nf < 0.0 { return val_err("#NUM!"); }
            g = ef_gcd(g, floor(nf) as i64);
        }
        return val_num(g);
    }
    if name == "LCM" && vals.len >= 1 {
        var l: i64 = 1;
        for v in vals {
            let nf, ok = ef_to_num(v);
            if !ok || nf < 0.0 { return val_err("#NUM!"); }
            let iv = floor(nf) as i64;
            if iv == 0 { return val_num(0.0); }
            let g = ef_gcd(l, iv);
            l = (l / g) * iv;
        }
        return val_num(l);
    }

    // --- Text Functions ---
    if (name == "FIND" || name == "SEARCH") && (vals.len == 2 || vals.len == 3) {
        var needle: u8[>..] = []; ef_to_str(vals[0], needle);
        var hay: u8[>..] = []; ef_to_str(vals[1], hay);
        var start0: i64 = 0;
        if vals.len == 3 {
            let sf, ok = ef_to_num(vals[2]);
            if !ok || sf < 1.0 || sf >= hay.len + 2 { return val_err("#VALUE!"); }
            start0 = grapheme::utf16_to_byte_offset(hay[..],(floor(sf) as i64)-1);
        }
        if start0 < 0 || start0 > hay.len { return val_err("#VALUE!"); }
        let hit = if name == "FIND" {
            let rel = find(hay[start0..], needle[..]);
            if rel < 0 { -1 } else { start0 + rel }
        } else {
            ef_ci_find(hay[..], needle[..], start0)
        };
        if hit < 0 { return val_err("#VALUE!"); }
        return val_num(grapheme::utf16_len(hay[..hit])+1);
    }
    if name == "SUBSTITUTE" && (vals.len == 3 || vals.len == 4) {
        var src: u8[>..] = []; ef_to_str(vals[0], src);
        var old_s: u8[>..] = []; ef_to_str(vals[1], old_s);
        var new_s: u8[>..] = []; ef_to_str(vals[2], new_s);
        if old_s.len == 0 { return val_text(src[..]); }
        var target_occ: i64 = 0;
        if vals.len == 4 {
            let of, ok = ef_to_num(vals[3]);
            if !ok || of < 1.0 { return val_err("#VALUE!"); }
            target_occ = floor(of) as i64;
        }
        var out: u8[>..] = [];
        var pos = 0;
        var occ = 0;
        while pos < src.len {
            let rel = find(src[pos..], old_s[..]);
            if rel < 0 { out.append(src[pos..]); break; }
            out.append(src[pos..pos + rel]);
            occ++;
            if target_occ == 0 || occ == target_occ { out.append(new_s[..]); }
            else { out.append(old_s[..]); }
            if out.len > MAX_TEXT_BYTES { return text_error(); }
            pos = pos + rel + old_s.len;
        }
        return val_text(out[..]);
    }
    if name == "REPLACE" && vals.len == 4 {
        var src: u8[>..] = []; ef_to_str(vals[0], src);
        let sf, ok1 = ef_to_num(vals[1]);
        let nf, ok2 = ef_to_num(vals[2]);
        var rep: u8[>..] = []; ef_to_str(vals[3], rep);
        if !ok1 || !ok2 || sf < 1.0 || nf < 0.0 { return val_err("#VALUE!"); }
        let total = grapheme::utf16_len(src[..]);
        let first = if sf >= total + 1 { total } else { (floor(sf) as i64)-1 };
        let count = if nf >= total { total } else { floor(nf) as i64 };
        let st = grapheme::utf16_to_byte_offset(src[..],first);
        let en = grapheme::utf16_to_byte_offset(src[..],min(total,first+count));
        if st < 0 || en < 0 { return text_error(); }
        var out: u8[>..] = [];
        out.append(src[..st]);
        out.append(rep[..]);
        out.append(src[en..]);
        return val_text(out[..]);
    }
    if name == "REPT" && vals.len == 2 {
        var s: u8[>..] = []; ef_to_str(vals[0], s);
        let nf, ok = ef_to_num(vals[1]);
        if !ok || nf < 0.0 { return val_err("#VALUE!"); }
        if s.len == 0 { return val_text(""); }
        if floor(nf) > MAX_TEXT_BYTES / s.len { return text_error(); }
        let n = floor(nf) as i64;
        var out: u8[>..] = [];
        for _ in n { out.append(s[..]); }
        return val_text(out[..]);
    }
    if name == "EXACT" && vals.len == 2 {
        var a: u8[>..] = []; ef_to_str(vals[0], a);
        var b: u8[>..] = []; ef_to_str(vals[1], b);
        return val_bool(a[..] == b[..]);
    }
    if (name == "VALUE" || name == "NUMBERVALUE") && vals.len >= 1 {
        let n, ok = ef_to_num(vals[0]);
        return if ok { val_num(n) } else { val_err("#VALUE!") };
    }
    if name == "PROPER" && vals.len == 1 {
        var s: u8[>..] = []; ef_to_str(vals[0], s);
        var out: u8[>..] = [];
        var word_start = true;
        for ch in s[..] {
            if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') {
                if word_start {
                    out.push(if ch >= 'a' && ch <= 'z' { ch - 32 } else { ch });
                    word_start = false;
                } else {
                    out.push(if ch >= 'A' && ch <= 'Z' { ch + 32 } else { ch });
                }
            } else {
                out.push(ch);
                word_start = true;
            }
        }
        return val_text(out[..]);
    }
    if name == "CHAR" && vals.len == 1 {
        let nf, ok = ef_to_num(vals[0]);
        if !ok || nf < 1.0 || nf > 255.0 { return val_err("#VALUE!"); }
        var b: u8[1] = [(floor(nf) as i64) as! u8];
        return val_text(b[..]);
    }
    if name == "CODE" && vals.len == 1 {
        var s: u8[>..] = []; ef_to_str(vals[0], s);
        if s.len == 0 { return val_err("#VALUE!"); }
        return val_num(s[0]);
    }
    if name == "CLEAN" && vals.len == 1 {
        var s: u8[>..] = []; ef_to_str(vals[0], s);
        var out: u8[>..] = [];
        for ch in s[..] { if ch >= 32 { out.push(ch); } }
        return val_text(out[..]);
    }
    if name == "T" && vals.len == 1 {
        return if vals[0].kind == VAL_TEXT { vals[0] } else { val_text("") };
    }
    if name == "TEXT" && vals.len == 2 {
        let n, ok = ef_to_num(vals[0]);
        var fmt_s: u8[>..] = []; ef_to_str(vals[1], fmt_s);
        if !ok { return vals[0]; }
        var out: u8[>..] = [];
        if find(fmt_s[..], "%") >= 0 {
            format(out, floor(n * 100.0 + 0.5) as i64);
            out.push('%');
        } else if find(fmt_s[..], "yyyy") >= 0 || find(fmt_s[..], "YYYY") >= 0 {
            let y, m, d = excel_serial_to_ymd(floor(n) as i64);
            format(out, y); out.push('-');
            if m < 10 { out.push('0'); } format(out, m); out.push('-');
            if d < 10 { out.push('0'); } format(out, d);
        } else if find(fmt_s[..], ".00") >= 0 {
            let cents = floor(abs(n) * 100.0 + 0.5) as i64;
            if n < 0.0 { out.push('-'); }
            if find(fmt_s[..], "$") >= 0 { out.push('$'); }
            format(out, cents / 100); out.push('.');
            let rem = cents % 100;
            if rem < 10 { out.push('0'); }
            format(out, rem);
        } else {
            ef_to_str(val_num(n), out);
        }
        return val_text(out[..]);
    }
    if name == "FIXED" && (vals.len >= 1 && vals.len <= 3) {
        let n, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        var dec: i64 = 2;
        if vals.len >= 2 { let df, okd = ef_to_num(vals[1]); if okd { dec = clamp(floor(df) as i64, 0, 6); } }
        let sc = pow(10.0, dec as f64);
        let scaled = floor(abs(n) * sc + 0.5) as i64;
        let isc = sc as i64;
        var out: u8[>..] = [];
        if n < 0.0 { out.push('-'); }
        format(out, scaled / isc);
        if dec > 0 {
            out.push('.');
            var rem = scaled % isc;
            var div = isc / 10;
            while div >= 1 {
                out.push(('0' + (rem / div)) as! u8);
                rem = rem % div;
                div = div / 10;
            }
        }
        return val_text(out[..]);
    }
    if name == "TEXTJOIN" && vals.len >= 3 {
        var delim: u8[>..] = []; ef_to_str(vals[0], delim);
        let ignore_empty = if vals[1].kind == VAL_BOOL { vals[1].flag } else { let n, ok = ef_to_num(vals[1]); ok && n != 0.0 };
        var out: u8[>..] = [];
        var first = true;
        for i in 2..vals.len {
            if vals[i].kind == VAL_ERROR { return vals[i]; }
            var piece: u8[>..] = []; ef_to_str(vals[i], piece);
            if ignore_empty && piece.len == 0 { continue; }
            if !first { out.append(delim[..]); }
            out.append(piece[..]);
            if out.len > MAX_TEXT_BYTES { return text_error(); }
            first = false;
        }
        return val_text(out[..]);
    }
    if name == "ADDRESS" && (vals.len >= 2 && vals.len <= 4) {
        let rf, ok1 = ef_to_num(vals[0]);
        let cf, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 || rf < 1.0 || cf < 1.0 { return val_err("#VALUE!"); }
        let abs_num = if vals.len >= 3 { let af, oka = ef_to_num(vals[2]); if oka { floor(af) as i64 } else { 1 } } else { 1 };
        let r = floor(rf) as i64;
        let c = floor(cf) as i64;
        var out: u8[>..] = [];
        if abs_num == 1 || abs_num == 3 { out.push('$'); }
        ef_col_letters(c - 1, out);
        if abs_num == 1 || abs_num == 2 { out.push('$'); }
        format(out, r);
        return val_text(out[..]);
    }

    // --- Date & Time Functions ---
    if name == "DATE" && vals.len == 3 {
        let yf, ok1 = ef_to_num(vals[0]);
        let mf, ok2 = ef_to_num(vals[1]);
        let df, ok3 = ef_to_num(vals[2]);
        if !ok1 || !ok2 || !ok3 { return val_err("#VALUE!"); }
        let y = floor(yf) as i64;
        let m = floor(mf) as i64;
        let d = floor(df) as i64;
        let ry = if y >= 0 && y < 1900 { 1900 + y } else { y };
        return val_num(excel_ymd_to_serial(ry, m, d));
    }
    if (name == "YEAR" || name == "MONTH" || name == "DAY") && vals.len == 1 {
        let sf, ok = ef_to_num(vals[0]);
        if !ok || sf < 0.0 { return val_err("#NUM!"); }
        let y, m, d = excel_serial_to_ymd(floor(sf) as i64);
        if name == "YEAR" { return val_num(y); }
        if name == "MONTH" { return val_num(m); }
        return val_num(d);
    }
    if name == "EDATE" && vals.len == 2 {
        let sf, ok1 = ef_to_num(vals[0]);
        let mf, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        let y, m, d = excel_serial_to_ymd(floor(sf) as i64);
        var nm = m + (floor(mf) as i64);
        var ny = y;
        while nm > 12 { ny++; nm -= 12; }
        while nm < 1 { ny--; nm += 12; }
        let nd = min(d, days_in_month_cal(ny, nm));
        return val_num(excel_ymd_to_serial(ny, nm, nd));
    }
    if name == "EOMONTH" && vals.len == 2 {
        let sf, ok1 = ef_to_num(vals[0]);
        let mf, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        let y, m, _ = excel_serial_to_ymd(floor(sf) as i64);
        var nm = m + (floor(mf) as i64);
        var ny = y;
        while nm > 12 { ny++; nm -= 12; }
        while nm < 1 { ny--; nm += 12; }
        return val_num(excel_ymd_to_serial(ny, nm, days_in_month_cal(ny, nm)));
    }
    if name == "DAYS" && vals.len == 2 {
        let e, ok1 = ef_to_num(vals[0]);
        let s, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        return val_num(floor(e) - floor(s));
    }
    if name == "DATEDIF" && vals.len == 3 {
        let s, ok1 = ef_to_num(vals[0]);
        let e, ok2 = ef_to_num(vals[1]);
        var unit: u8[>..] = []; ef_to_str(vals[2], unit);
        if !ok1 || !ok2 || s > e { return val_err("#NUM!"); }
        let y1, m1, d1 = excel_serial_to_ymd(floor(s) as i64);
        let y2, m2, d2 = excel_serial_to_ymd(floor(e) as i64);
        if unit[..] == "D" || unit[..] == "d" { return val_num((floor(e) as i64) - (floor(s) as i64)); }
        if unit[..] == "Y" || unit[..] == "y" {
            var dy = y2 - y1;
            if m2 < m1 || (m2 == m1 && d2 < d1) { dy--; }
            return val_num(dy);
        }
        if unit[..] == "M" || unit[..] == "m" {
            var dm = (y2 - y1) * 12 + (m2 - m1);
            if d2 < d1 { dm--; }
            return val_num(dm);
        }
        return val_err("#NUM!");
    }
    if name == "WEEKDAY" && (vals.len == 1 || vals.len == 2) {
        let sf, ok = ef_to_num(vals[0]);
        if !ok || sf < 1.0 { return val_err("#NUM!"); }
        let s = floor(sf) as i64;
        let rtype = if vals.len == 2 { let rt, okr = ef_to_num(vals[1]); if okr { floor(rt) as i64 } else { 1 } } else { 1 };
        // Serial 1 = 1900-01-01 (Sunday=1 in Excel type 1? Actually 1900-01-01 was Monday; Excel serial 1 -> Sunday via Lotus shift -> (s + 6) % 7 + 1)
        // Standard verified anchor: 2026-01-01 (serial 46023) is Thursday! 46023 % 7 = 5 -> Sun=1,Mon=2,Tue=3,Wed=4,Thu=5!
        let dow_sun1 = ((s + 6) % 7) + 1; // 1=Sun .. 7=Sat (wait: 46023+6=46029, 46029%7=4 -> +1 = 5 = Thu!)
        if rtype == 2 { return val_num(if dow_sun1 == 1 { 7 } else { dow_sun1 - 1 }); } // 1=Mon .. 7=Sun
        if rtype == 3 { return val_num(if dow_sun1 == 1 { 6 } else { dow_sun1 - 2 }); } // 0=Mon .. 6=Sun
        return val_num(dow_sun1);
    }
    if name == "NETWORKDAYS" && vals.len == 2 {
        let sf, ok1 = ef_to_num(vals[0]);
        let ef, ok2 = ef_to_num(vals[1]);
        if !ok1 || !ok2 { return val_err("#VALUE!"); }
        var a = floor(sf) as i64;
        var b = floor(ef) as i64;
        let sign = if a <= b { 1 } else { -1 };
        if a > b { let t = a; a = b; b = t; }
        if b - a > 36500 { return val_err("#NUM!"); }
        var workdays = 0;
        var d = a;
        while d <= b {
            let dow = ((d + 6) % 7) + 1; // 1=Sun, 7=Sat
            if dow >= 2 && dow <= 6 { workdays++; }
            d++;
        }
        return val_num(workdays * sign);
    }
    if name == "TIME" && vals.len == 3 {
        let hf, ok1 = ef_to_num(vals[0]);
        let mf, ok2 = ef_to_num(vals[1]);
        let sf, ok3 = ef_to_num(vals[2]);
        if !ok1 || !ok2 || !ok3 { return val_err("#VALUE!"); }
        let total_sec = floor(hf) * 3600.0 + floor(mf) * 60.0 + floor(sf);
        if total_sec < 0.0 { return val_err("#NUM!"); }
        let day_sec = total_sec - floor(total_sec / 86400.0) * 86400.0;
        return val_num(day_sec / 86400.0);
    }
    if (name == "HOUR" || name == "MINUTE" || name == "SECOND") && vals.len == 1 {
        let tf, ok = ef_to_num(vals[0]);
        if !ok || tf < 0.0 { return val_err("#NUM!"); }
        let frac = tf - floor(tf);
        let secs = floor(frac * 86400.0 + 0.5) as i64;
        if name == "HOUR" { return val_num((secs / 3600) % 24); }
        if name == "MINUTE" { return val_num((secs / 60) % 60); }
        return val_num(secs % 60);
    }
    if name == "TODAY" && vals.len == 0 {
        return val_num(excel_ymd_to_serial(2026, 12, 25));
    }
    if name == "NOW" && vals.len == 0 {
        return val_num(excel_ymd_to_serial(2026, 12, 25) + 0.5);
    }

    // --- Financial Functions ---
    if name == "PMT" && (vals.len >= 3 && vals.len <= 5) {
        let rate, ok1 = ef_to_num(vals[0]);
        let nper, ok2 = ef_to_num(vals[1]);
        let pv, ok3 = ef_to_num(vals[2]);
        let fv = if vals.len >= 4 { let x, ok = ef_to_num(vals[3]); if ok { x } else { 0.0 } } else { 0.0 };
        let typ = if vals.len >= 5 { let x, ok = ef_to_num(vals[4]); if ok && x != 0.0 { 1.0 } else { 0.0 } } else { 0.0 };
        if !ok1 || !ok2 || !ok3 || !policy::financial_nper_valid(floor(nper) as i64) { return val_err("#NUM!"); }
        if rate == 0.0 { return val_num(-(pv + fv) / nper); }
        let pvif = pow(1.0 + rate, nper);
        return val_num(-rate * (pv * pvif + fv) / ((1.0 + rate * typ) * (pvif - 1.0)));
    }
    if name == "PV" && (vals.len >= 3 && vals.len <= 5) {
        let rate, ok1 = ef_to_num(vals[0]);
        let nper, ok2 = ef_to_num(vals[1]);
        let pmt, ok3 = ef_to_num(vals[2]);
        let fv = if vals.len >= 4 { let x, ok = ef_to_num(vals[3]); if ok { x } else { 0.0 } } else { 0.0 };
        let typ = if vals.len >= 5 { let x, ok = ef_to_num(vals[4]); if ok && x != 0.0 { 1.0 } else { 0.0 } } else { 0.0 };
        if !ok1 || !ok2 || !ok3 || !policy::financial_nper_valid(floor(nper) as i64) { return val_err("#NUM!"); }
        if rate == 0.0 { return val_num(-(fv + pmt * nper)); }
        let pvif = pow(1.0 + rate, nper);
        return val_num(-(fv + pmt * (1.0 + rate * typ) * (pvif - 1.0) / rate) / pvif);
    }
    if name == "FV" && (vals.len >= 3 && vals.len <= 5) {
        let rate, ok1 = ef_to_num(vals[0]);
        let nper, ok2 = ef_to_num(vals[1]);
        let pmt, ok3 = ef_to_num(vals[2]);
        let pv = if vals.len >= 4 { let x, ok = ef_to_num(vals[3]); if ok { x } else { 0.0 } } else { 0.0 };
        let typ = if vals.len >= 5 { let x, ok = ef_to_num(vals[4]); if ok && x != 0.0 { 1.0 } else { 0.0 } } else { 0.0 };
        if !ok1 || !ok2 || !ok3 || !policy::financial_nper_valid(floor(nper) as i64) { return val_err("#NUM!"); }
        if rate == 0.0 { return val_num(-(pv + pmt * nper)); }
        let pvif = pow(1.0 + rate, nper);
        return val_num(-(pv * pvif + pmt * (1.0 + rate * typ) * (pvif - 1.0) / rate));
    }
    if name == "NPV" && vals.len >= 2 {
        let rate, okr = ef_to_num(vals[0]);
        if !okr || rate <= -1.0 { return val_err("#DIV/0!"); }
        var total: f64 = 0.0;
        var period: i64 = 1;
        for i in 1..vals.len {
            if vals[i].kind == VAL_ERROR { return vals[i]; }
            if vals[i].kind == VAL_NUMBER {
                total += vals[i].num / pow(1.0 + rate, period);
                period++;
            }
        }
        return val_num(total);
    }
    if name == "IRR" && vals.len >= 2 {
        var cfs: f64[>..] = [];
        for v in vals {
            if v.kind == VAL_ERROR { return v; }
            if v.kind == VAL_NUMBER { cfs.push(v.num); }
        }
        if cfs.len < 2 { return val_err("#NUM!"); }
        var r: f64 = 0.1;
        for _ in 60 {
            var f_v: f64 = 0.0;
            var df_v: f64 = 0.0;
            for t in cfs.len {
                let d = pow(1.0 + r, t);
                if d == 0.0 { return val_err("#DIV/0!"); }
                f_v += cfs[t] / d;
                if t > 0 { df_v -= t * cfs[t] / (d * (1.0 + r)); }
            }
            if abs(f_v) < 1e-9 { return val_num(r); }
            if abs(df_v) < 1e-12 { break; }
            let next_r = r - f_v / df_v;
            if next_r <= -0.999 { r = -0.5; } else { r = next_r; }
        }
        return val_num(r);
    }
    if name == "SLN" && vals.len == 3 {
        let cost, ok1 = ef_to_num(vals[0]);
        let salv, ok2 = ef_to_num(vals[1]);
        let life, ok3 = ef_to_num(vals[2]);
        if !ok1 || !ok2 || !ok3 || life == 0.0 { return val_err("#DIV/0!"); }
        return val_num((cost - salv) / life);
    }
    if name == "NPER" && (vals.len >= 3 && vals.len <= 4) {
        let rate, ok1 = ef_to_num(vals[0]);
        let pmt, ok2 = ef_to_num(vals[1]);
        let pv, ok3 = ef_to_num(vals[2]);
        let fv = if vals.len == 4 { let x, ok = ef_to_num(vals[3]); if ok { x } else { 0.0 } } else { 0.0 };
        if !ok1 || !ok2 || !ok3 { return val_err("#VALUE!"); }
        if rate == 0.0 {
            if pmt == 0.0 { return val_err("#DIV/0!"); }
            return val_num(-(pv + fv) / pmt);
        }
        let num = pmt - fv * rate;
        let den = pmt + pv * rate;
        if den == 0.0 || num / den <= 0.0 { return val_err("#NUM!"); }
        return val_num(log(num / den) / log(1.0 + rate));
    }

    // --- Logical & Information Functions ---
    if name == "XOR" && vals.len >= 1 {
        var parity = false;
        for v in vals {
            if v.kind == VAL_ERROR { return v; }
            if v.kind == VAL_BOOL { if v.flag { parity = !parity; } }
            else if v.kind == VAL_NUMBER { if v.num != 0.0 { parity = !parity; } }
        }
        return val_bool(parity);
    }
    if name == "ISBLANK" && vals.len == 1 { return val_bool(vals[0].kind == VAL_BLANK); }
    if name == "COUNTBLANK" {
        var cnt: i64 = 0;
        for v in vals {
            if v.kind == VAL_BLANK || (v.kind == VAL_TEXT && v.text.len == 0) { cnt++; }
        }
        return val_num(cnt);
    }
    if name == "ISNUMBER" && vals.len == 1 { return val_bool(vals[0].kind == VAL_NUMBER); }
    if name == "ISTEXT" && vals.len == 1 { return val_bool(vals[0].kind == VAL_TEXT); }
    if name == "ISNONTEXT" && vals.len == 1 { return val_bool(vals[0].kind != VAL_TEXT); }
    if name == "ISERROR" && vals.len == 1 { return val_bool(vals[0].kind == VAL_ERROR); }
    if name == "ISNA" && vals.len == 1 { return val_bool(vals[0].kind == VAL_ERROR && vals[0].text[..] == "#N/A"); }
    if name == "ISLOGICAL" && vals.len == 1 { return val_bool(vals[0].kind == VAL_BOOL); }
    if name == "ISEVEN" && vals.len == 1 {
        let n, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        return val_bool(((floor(abs(n)) as i64) % 2) == 0);
    }
    if name == "ISODD" && vals.len == 1 {
        let n, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        return val_bool(((floor(abs(n)) as i64) % 2) == 1);
    }
    if name == "TYPE" && vals.len == 1 {
        if vals[0].kind == VAL_NUMBER || vals[0].kind == VAL_BLANK { return val_num(1.0); }
        if vals[0].kind == VAL_TEXT { return val_num(2.0); }
        if vals[0].kind == VAL_BOOL { return val_num(4.0); }
        if vals[0].kind == VAL_ERROR { return val_num(16.0); }
        return val_num(1.0);
    }
    if name == "N" && vals.len == 1 {
        if vals[0].kind == VAL_ERROR { return vals[0]; }
        if vals[0].kind == VAL_NUMBER { return vals[0]; }
        if vals[0].kind == VAL_BOOL { return val_num(if vals[0].flag { 1.0 } else { 0.0 }); }
        return val_num(0.0);
    }
    if name == "CHOOSE" && vals.len >= 2 {
        let ix, ok = ef_to_num(vals[0]);
        if !ok { return val_err("#VALUE!"); }
        let k = floor(ix) as i64;
        if k < 1 || k >= vals.len { return val_err("#VALUE!"); }
        return vals[k];
    }

    return eval_wps_extended_func(name, vals);
}
