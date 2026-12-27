// A plain watch has a single data object. Streaming flags select JSON
// lines, where each event is a complete record without an envelope.
namespace mutation_schema;
import std;
import json;
import koffice_collab;
import .mutation_schema;

const WATCH_STREAM_OPTIONS: const u8[:] = "--poll-ms --timeout-ms --max-events --include-updates";

fn describe_watch(out: u8[>..]&) {
    out.append(",\"streamOptions\":");
    string_list(out,WATCH_STREAM_OPTIONS);
    out.append(""","summarySchema":{"type":"object","additionalProperties":false,"required":["action","events"],"properties":{"action":{"const":"watch"},"events":{"type":"array","items":""");
    object(out,"sequence:uint actorId operationId kind","");
    out.append("}}}");
    out.append(""","eventSchema":{"type":"object","description":"One successful JSON line. Resume after the last processed cursorSequence on the same store.","oneOf":[""");
    variant(out,"type","ready",
        "schemaVersion:Version store artifactId artifactKind:Artifact actorId actorKind:Actor mode:Mode startingSequence:uint cursorSequence:uint checkpointSequence:uint currentSequence:uint stateVectorBase64 stateVectorSha256:Digest pollMs:Poll timeoutMs:Timeout maxEvents:Maximum includeUpdates:boolean");
    variant(out,"type","update",
        "schemaVersion:Version sequence:uint cursorSequence:uint operationId operationKind:Operation actorId actorKind:Actor mode:Mode artifactId artifactKind:Artifact payloadSha256:Digest updateBytes:Bytes updateSha256:Digest beforeStateVectorSha256:Digest afterStateVectorSha256:Digest",
        "updateBase64 origin:Origin");
    variant(out,"type","reset",
        "schemaVersion:Version reason:ResetReason requestedAfterSequence:uint checkpointSequence:uint sequence:uint cursorSequence:uint updateBytes:Bytes updateSha256:Digest",
        "updateBase64");
    variant(out,"type","complete","schemaVersion:Version reason:CloseReason cursorSequence:uint currentSequence:uint eventCount:uint");
    out.append("],\"definitions\":{");
    definition(out,"Version"); out.append("""{"type":"integer","const":1}""");
    definition(out,"Digest"); out.append("""{"type":"string","pattern":"^[0-9a-f]{64}$"}""");
    definition(out,"Poll"); out.append("""{"type":"integer","minimum":50,"maximum":10000}""");
    definition(out,"Timeout"); out.append("""{"type":["integer","null"],"minimum":1,"maximum":86400000}""");
    definition(out,"Maximum"); out.append("""{"type":["integer","null"],"minimum":1,"maximum":100000}""");
    definition(out,"Bytes");
    format(out,"{\"type\":\"integer\",\"minimum\":1,\"maximum\":",collab::MAX_MESSAGE,"}");
    enumeration(out,"Artifact",collab::ARTIFACT_KINDS);
    enumeration(out,"Actor","human agent system");
    enumeration(out,"Mode",collab::ACCESS_MODES);
    enumeration(out,"Operation","mutate synchronize");
    enumeration(out,"ResetReason","history-compacted");
    enumeration(out,"CloseReason","max-events timeout signal");
    definition(out,"Protocol"); out.append("{\"const\":"); json::format_string(out,ycrdt::PROTOCOL_NAME); out.push('}');
    enumeration(out,"OriginKind","editor system agent bootstrap import");
    record(out,"Origin","protocol:Protocol kind:OriginKind","actorId operationId");
    out.append("}}");
}
