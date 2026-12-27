namespace office_cli;
import std;
import json;
import koffice_collab;

fn replica_find_result(rep: const collab::ReplicaStore&, needle: const u8[:], limit: i64, explicit_limit: bool,
                       mcp: bool, out: u8[>..]&, human: u8[>..]&) -> const u8[:] {
    if limit < 1 || limit > collab::FIND_MAXIMUM {
        return if mcp { "office.collaboration.find_limit_invalid" } else { "office.collaboration.usage" };
    }
    if needle.len == 0 { return "office.collaboration.mutation_invalid"; }
    if rep.kind[..] == "spreadsheet" || rep.kind[..] == "pdf" || rep.kind[..] == "presentation" ||
       rep.kind[..] == "document" {
        var result: u8[>..] = [];
        var total = 0;
        let issue = collab::find_structured(rep,needle,limit,result,total);
        if issue != collab::UNSUPPORTED_PROJECTION {
            if issue.len > 0 { return issue; }
            format(out,"{\"operation\":\"find-",rep.kind[..],"-text\",\"kind\":\"",rep.kind[..],"\",\"matches\":",total,
                ",\"truncated\":",total>limit,",\"result\":",result[..],"}");
            format(human,"Found ",total," ",rep.kind[..]," match(es).");
            return "";
        }
    }
    let page = collab::find_replica_text(rep,needle);
    let clipped = page.total > limit;
    let markdown = rep.kind[..] == "markdown";
    if explicit_limit {
        if markdown {
            out.append("{\"operation\":\"find-markdown-text\",\"kind\":\"markdown\"");
        } else {
            out.append("{\"action\":\"find\",\"scope\":\"replica-content\",\"kind\":");
            json::format_string(out,rep.kind[..]);
        }
        format(out,",\"matches\":",page.total,",\"truncated\":",clipped);
    } else {
        // Existing CLI callers use the array directly. Legacy MCP replies
        // expose only the count. The bounded result below is shared.
        format(out,"{\"action\":\"find\",\"matchCount\":",page.offsets.len);
        if !mcp {
            out.append(",\"matches\":[");
            for offset,i in page.offsets {
                if i > 0 { out.push(','); }
                format(out,"{\"occurrence\":",i+1,",\"indexUtf16\":",offset,"}");
            }
            out.push(']');
        }
    }
    out.append(",\"result\":{\"search\":");
    json::format_string(out,needle);
    format(out,",\"matchCount\":",page.total,",\"truncated\":",clipped,",\"matches\":[");
    if !explicit_limit { format(human,"Found ",page.offsets.len," match(es)."); }
    else {
        let label = if markdown { "markdown" } else { "replica content" };
        if page.total == 0 { format(human,"No ",label," matches for '",needle,"'."); }
        else { format(human,"Found ",page.total," ",label," match(es) for '",needle,"'."); }
    }
    for i in min(limit,page.offsets.len) {
        let offset = page.offsets[i];
        if i > 0 { out.push(','); }
        format(out,"{\"occurrence\":",i+1,",\"text\":");
        json::format_string(out,needle);
        format(out,",\"indexUtf16\":",offset,"}");
        if explicit_limit && !mcp { format(human,"\n  ",i+1,": ",needle," (@",offset,")"); }
    }
    out.append("]}}");
    if explicit_limit && clipped { human.append("\n  results truncated"); }
    return "";
}
