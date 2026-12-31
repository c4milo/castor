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
5. In `.github/workflows/cloud_init.yml`, change the commit of cloud-init. Take new versions of its packages in
   `requirements.txt`.

## Check the output with cloud-init

For each pull request, a CI job runs `cloud-init schema` on the user data that castor writes. It also compares the values
that PyYAML reads: with the declared ones for `test/cloud_init_values.star`, and with those that a JSON parser reads for the
other files. It does this with two versions of cloud-init: the one of the schema, and 22.2.2, which Amazon Linux 2023 has.

To run the check here, you need Python 3.13 or newer and Git 2.49 or newer:

```sh
git clone --depth 1 --revision refs/tags/26.2 https://github.com/canonical/cloud-init ../cloud-init
python3 -m venv ../python
../python/bin/pip install --no-deps --requirement tools/cloud_init/requirements.txt
zig build
../python/bin/python tools/cloud_init/check_user_data.py --all-arguments ../cloud-init
```

`--all-arguments` adds a file with every argument, which only the version of the schema accepts. `preseed` of
`cloud_init.Lxd` is not in that file, because cloud-init refuses it with `init` or `bridge` when the
instance starts. The schema does not find this mistake.
