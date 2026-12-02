# Keep one copy of shared context and retain diagnostic steps in time order.
def distinct_in_order:
    reduce .[] as $item ([]; if any(.[]; . == $item) then . else . + [$item] end);
def values_for($key): map(.[$key] | select(. != null and . != "")) | distinct_in_order;
def compact_value:
    if length == 0 then null elif length == 1 then .[0] else . end;
def timestamp: floor | todateiso8601;
def steps:
    (if any(.[]; .source == "service" and .stage != "action-failed") then
        map(select(.source != "service" or .stage != "action-failed"))
     else . end)
    | map((if .source == "service" then "svc:" else "cli:" end) + .stage +
        (if .exit_code == 1 then "" else "=" + (.exit_code | tostring) end))
    | . as $steps | distinct_in_order
    | map(. as $step | ([$steps[] | select(. == $step)] | length) as $count |
        if $count > 1 then $step + " x" + ($count | tostring) else $step end);
def summarize:
    {id: .[0].id, time: (.[-1].time | timestamp),
       started: (values_for("started") | min | if . == null then null else timestamp end),
       app: (values_for("app") | map(sub("\\.desktop$"; "")) | distinct_in_order | compact_value),
       kind: (values_for("kind") | compact_value), route: (values_for("route") | compact_value),
       region: (values_for("region") | compact_value),
       system: ([.[] | .start_system, .system | select(. != null)] | distinct_in_order | compact_value),
       backend: (values_for("backend") | compact_value),
       namespace: (values_for("namespace") | compact_value),
       origin: (values_for("origin") | compact_value),
       host: (values_for("host") | map(join("/")) | compact_value),
       actions: (values_for("action") | compact_value),
       steps: steps,
       details: (values_for("detail") | compact_value),
       invocations: (values_for("invocation") | compact_value)}
    | if .started == .time then del(.started) else . end
    | with_entries(select(.value != null));

{backendAvailable, incidents: (
    [.events[]
      | select((.id | type) == "string" and (.time | type) == "number")
      | select($filter == "" or $filter == "latest" or .id == $filter)]
    | group_by(.id) | map(sort_by(.time)) | sort_by(.[-1].time) | reverse
    | if $filter == "latest" then .[:1] else . end
    | map(summarize))}
