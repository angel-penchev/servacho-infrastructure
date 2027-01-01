# Passes when a plan that targets the hosts in $hosts replaces their
# nixos-rebuild, with the store paths that were checked, and changes nothing
# else. The plan can contain secrets, so only true or false leaves this process.
($hosts | map({key: "\(.module).module.deploy.null_resource.nixos-rebuild", value: .after}) | from_entries) as $wanted |

(.format_version | startswith("1.")) and
.errored != true and
((.resource_drift // []) == [] and (.deferred_changes // []) == []) and
([(.checks // [])[] | select(.status == "fail" or .status == "error")] == []) and
([(.output_changes // {})[] | select(.actions != ["no-op"])] == []) and
(.resource_changes | type == "array" and
  all(.[];
    .change.importing == null and .previous_address == null and
    (if $wanted[.address] then
       .change.actions == ["delete", "create"] and
       .change.after.triggers == {store_path: $wanted[.address]}
     else
       .change.actions == ["no-op"] or (.mode == "data" and .change.actions == ["read"])
     end)) and
  ([.[] | select($wanted[.address]) | .address] | sort) == ($wanted | keys))
