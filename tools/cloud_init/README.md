# The schema of cloud-init

`schema-cloud-config-v1.json` describes each key of a cloud-config file. castor writes the types of `cloud_config` from it,
in `src/builtin/cloud_init/types.zig`.

It is an exact copy of `cloudinit/config/schemas/schema-cloud-config-v1.json` from
[cloud-init 26.2](https://github.com/canonical/cloud-init/tree/26.2). Copyright 2015 Canonical Ltd. cloud-init is available
under the GNU General Public License version 3 or the Apache License, version 2.0. castor uses the copy under the Apache
License, whose text is in [LICENSE-Apache2.0](LICENSE-Apache2.0).

## Take a newer version

1. Replace the schema with the one of the new version, and change the version here and in `overrides.zon`.
2. Run `zig build cloud-init-types`. It stops at a new object that has no name, and at a name or a refusal in
   `overrides.zon` that the schema no longer has.
3. Look for new keys that hold a secret. The schema does not mark them, so a person adds them to `overrides.zon`.
4. Run `zig build test`.
