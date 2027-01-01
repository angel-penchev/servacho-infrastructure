# Passes when a plan that targets the hosts in $hosts replaces their
# nixos-rebuild, with the store paths that were checked, and changes nothing
# else. The plan can contain secrets, so only true or false leaves this process.
# Drift that leads to an action is in resource_changes too. Other drift, such as
# a new uptime, must not stop the update.
($hosts | map({key: "\(.module).module.deploy.null_resource.nixos-rebuild", value: .after}) | from_entries) as $wanted |

(.format_version | startswith("1.")) and
.errored != true and
(.deferred_changes // []) == [] and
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
  ($wanted | length) > 0 and
  ([.[] | select($wanted[.address]) | .address] | sort) == ($wanted | keys))
