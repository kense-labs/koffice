namespace office_text;
import std;
import koffice_opc;
import .template_values;
import .replace_runs;

fn scan_template(c: Changes&, text: const u8[:]) -> const u8[:] {
    var cursor = 0;
    while cursor < text.len {
        let open = find(text[cursor..],"{{");
        if open < 0 { break; }
        var first = cursor+open;
        let close = find(text[first+2..],"}}");
        if close < 0 { break; }
        let last = first+close+4;
        // A malformed outer token may contain a valid inner one. Visit
        // each opener once even if the document has a long run of braces.
        loop {
            let nested = find(text[first+2..last-2],"{{");
            if nested < 0 { break; }
            first += nested+2;
        }
        let key = template_key(text[first+2..last-2]);
        cursor = last;
        if key.len == 0 { continue; }
        if c.limit > 0 {
            if !insert_template_value(c,key,"") { return DATA_LIMIT; }
            continue;
        }
        let pos,found = template_position(c,key);
        if !found { continue; }
        let item = c.template_entries[pos];
        let value = c.template_pool[item.value..item.end];
        if !item.used && !docx_search::valid_text(value) { return VALUE_INVALID; }
        c.written += value.len;
        if c.written > opc::MAX_INFLATED { return DATA_LIMIT; }
        let start = c.bytes.len;
        c.bytes.append(value);
        c.edits.push(Change { first:first,last:last,start:start,end:c.bytes.len });
        c.template_entries[pos].used = true;
        c.found += c.shared_uses;
    }
    return "";
}
