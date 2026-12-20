# The plan can contain credentials. Only the recovery flag may leave this process.
def hosts:
  {
    "module.root_plane": "servacho-management-plane",
    "module.qoax_community.module.plane[0]": "qoax-community-management-plane",
    "module.sugaming.module.plane[0]": "sugaming-management-plane"
  } | with_entries(.key += ".module.deploy.null_resource.nixos-rebuild");

def allowed:
  .address as $address | hosts[$address] as $host |
  $host != null and .mode == "managed" and .type == "null_resource" and
  ((.change.actions == ["delete", "create"] and
    .change.before.triggers == {store_path: $paths[$host].before}) or
   (.change.actions == ["no-op"] and .change.before.triggers == .change.after.triggers)) and
  .change.after.triggers == {store_path: $paths[$host].after} and
  ($paths[$host].before | type == "string") and
  ($paths[$host].after | type == "string") and
  $paths[$host].before != $paths[$host].after;

if (.format_version | startswith("1.")) and
(.errored != true and .complete != false and .applyable != false) and
((.resource_drift // []) == [] and (.deferred_changes // []) == []) and
(.checks | type == "array" and length > 0 and all(.status == "pass")) and
(.output_changes | type == "object" and all(.[]; .actions == ["no-op"])) and
(.resource_changes | type == "array" and
  all(.change.importing == null and .previous_address == null and
      (if hosts[.address] then allowed
       else .change.actions == ["no-op"] or (.mode == "data" and .change.actions == ["read"]) end)) and
  ([.[] | select(hosts[.address]) | .address] | sort) == (hosts | keys))
then
  if any(.resource_changes[]; hosts[.address] and .change.actions == ["no-op"])
  then "partial=true" else "partial=false" end
else false end
