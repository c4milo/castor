# Projects

Two files can both declare a VPC with the name `web`, and castor must know which one is at AWS. castor must also find the
resources that a file no longer declares. For both, each resource belongs to a project. `project` gives the name of the
project to all resources of a run:

```python
project(name = "shop")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

aws.vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
```

| Argument | Value |
| --- | --- |
| `name` | 1 to 63 lowercase letters, digits and hyphens |
| `state` | Optional: where castor keeps its [state](#the-state), such as `LocalState(path = ".castor")` |

- A file that declares a resource needs exactly one call. The call can be in a loaded file or in a function. A file that
  declares only images needs none.
- castor finds a resource by its project, its type and its name. So two projects can both have an `aws.vpc` with the name
  `web`.
- Give each file that you run its own project, such as `shop-network` and `shop-app`. In the accounts
  and regions of the file, castor lists each resource of the project that the file does not declare. It does so for the types
  that it can compare.
- When one file declares several environments or customers, put the value in the name:
  `project(name = "network-" + environment)`. [examples/environments/network.star](../examples/environments/network.star)
  does this.
- Another name is another project. castor then does not find the resources of the old one, and shows each resource in the
  file as new.

## The tags

castor uses these tags for a resource of AWS. A file cannot set them:

| Tag | Value |
| --- | --- |
| `castor:project` | The name of the project |
| `castor:name` | The `name` of the resource |
| `castor:source` | The SHA-256 digest of the path of the file, a slash, and a digest of the arguments |

`castor apply` writes these tags when it creates a resource. It cannot change the tags of a resource that exists yet. It
reads `castor:project` and `castor:name` to find a resource, and the first part of `castor:source` to refuse a second file.

The value of a tag at AWS can have only letters, digits, spaces and the characters `_.:/=+-@`. So castor refuses another
character in a name that is only a tag, such as the name of a VPC. The name of a security group, a prefix list or an AMI is
also its name at AWS, and can have the characters that AWS allows. When such a name cannot be a tag, castor finds the
resource by its name at AWS.

## The state

AWS can take some minutes to show a new resource. If castor ends in that time, for example after a crash, the next run could
create the resource a second time. Two runs at the same time could also create each resource twice. The state is a folder that
prevents both. castor writes there what it is about to create, and only one run at a time can use it:

```python
project(name = "shop", state = LocalState(path = ".castor"))
```

`path` is a folder, and starts at the [root folder](#the-root-folder). castor makes it in the first `castor apply`. It has
two files for each project, in `.castor/projects/shop/`:

| File | What it does |
| --- | --- |
| `lock` | Only one `castor apply` at a time can work on the project in this copy of the files. A second one stops at once. The system frees the lock when castor ends, also after a crash, so nobody has to unlock anything |
| `creates.json` | The creates whose result castor may not know: the type and the name of the resource, the account, the region, and the time |

castor writes each create into `creates.json` before it sends the request, and keeps it there for 3 minutes, or until AWS
refuses it. In the next run, castor looks for such a resource by its tags. It creates the resource again only when AWS does
not show it 3 minutes after the last request.

The state is never the truth about a resource. The files say what must exist, and AWS says what exists. So you never edit the
state. You can delete the folder 3 minutes after the last `castor apply`. The state has no other argument of a resource, and
no secret.

- **It is for one copy of the files.** The lock does not stop a colleague, a CI job or a second clone.
- **It does not belong in Git.** An old commit would bring an old state back, so castor adds a `.gitignore` in the folder.
- **Keep the folder on a disk of the computer.** The locks of a network disk do not always work.
- **No folder and no file of the state can be a symbolic link.**
- **The clock of the computer must be right.** castor can forget a create too early when the clock jumps ahead.
- **After you start an emulator again, delete the folder.** The emulator has lost its resources, and castor would look for them
  for up to 3 minutes. The same happens when you delete a resource directly after castor created it.
- `castor apply --dry-run` does not use the state or the lock.
- Only the resources of AWS use it. castor ignores it for CoreWeave and Redfish.

## Two files with the same project

If two files had the same project, each one would show the resources of the other as not declared. castor compares
the digest in `castor:source` with that of the path of the file that you run, and stops when they differ:

```text
aws.vpc "web" vpc-0a1b2c3d4e5f60718 in us-east-1 is of the project shop, but its tag castor:source has the path of another file
```

castor cannot see these mistakes:

- Two repositories have the same project, and the file has the same path in both.
- The resources have no tag `castor:source`. castor accepts these. It also does not read the tags of CoreWeave, where most
  types have none.
- The two files have no region in common.

### The root folder

The path starts at the root folder, so that it is the same on each computer. It follows symbolic links. castor takes the first of these:

1. The folder of `--root`, as in `castor apply --dry-run --root . network/web.star`.
2. The nearest folder above the file that has `.git`.
3. The current folder.

The file must be in the root folder.

### Move a file

castor cannot follow a file that you move or rename yet. Its path is then not the one in the tags of the
resources that `castor apply` created, and castor stops. Move the file back, or change the tag `castor:source` with the
AWS CLI. Another `--root` also changes the path.
