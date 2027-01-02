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
| `state` | Optional: where castor keeps its [state](#the-state): `LocalState` for a folder, or `aws.StateBucket` for an S3 bucket |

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
create the resource a second time. Two runs at the same time could also create each resource twice. The state
prevents both. It has a lock, so that only one run at a time can work on the project, and a list of what castor is about to
create.

castor writes each create into the list before it sends the request, and keeps it there for 3 minutes, or until AWS refuses it.
In the next run, castor looks for such a resource by its tags. It creates the resource again only when AWS does not show it
3 minutes after the last request.

| Where | For |
| --- | --- |
| [`LocalState`](#the-state-in-a-folder) | One person, with one copy of the files |
| [`aws.StateBucket`](#the-state-in-a-bucket) | Several runs that share a bucket, from different copies of the files |

The state is never the truth about a resource. The files say what must exist, and AWS says what exists. So you never edit the
state. You can delete it 3 minutes after the last `castor apply`. It has the type, the name, the account and the region of a
resource, and the time of its create. It has no other argument, and no secret.

- `castor apply --dry-run` does not use the state or the lock.
- Only the resources of AWS use it. castor ignores it for CoreWeave and Redfish.
- **Before you change `state` to another place, wait until 3 minutes after the last `castor apply`.** castor does not look at the
  old place.
- **After you start an emulator again, delete the state.** The emulator has lost its resources, and castor would look for them
  for up to 3 minutes. The same happens when you delete a resource directly after castor created it.

### The state in a folder

```python
project(name = "shop", state = LocalState(path = ".castor"))
```

`path` is a folder, and starts at the [root folder](#the-root-folder). castor makes it in the first `castor apply`. It has
two files for each project, in `.castor/projects/shop/`:

| File | What it does |
| --- | --- |
| `lock` | Only one `castor apply` at a time can work on the project in this copy of the files. A second one stops at once. The system frees the lock when castor ends, also after a crash, so nobody has to unlock anything |
| `creates.json` | The creates whose result castor may not know: the type and the name of the resource, the account, the region, and the time |

- **It is for one copy of the files.** The lock does not stop a colleague, a CI job or a second clone.
- **It does not belong in Git.** An old commit would bring an old state back, so castor adds a `.gitignore` in the folder.
- **Keep the folder on a disk of the computer.** The locks of a network disk do not always work.
- **No folder and no file of the state can be a symbolic link.**
- **The clock of the computer must be right.** castor can forget a create too early when the clock jumps ahead.

### The state in a bucket

The state can also be in an S3 bucket, which several copies of the files can share:

```python
project(
    name  = "shop",
    state = aws.StateBucket(name = "acme-infrastructure", region = virginia, prefix = "castor"),
)
```

| Argument | Value |
| --- | --- |
| `name` | The name of the bucket: 3 to 63 lowercase letters, digits and hyphens. It cannot have a dot |
| `region` | The region of the bucket. Its account must own the bucket |
| `prefix` | Optional: the start of the keys, such as `teams/web`. Without it, castor uses `castor`. It has 256 characters at most, and no slash at the start or the end |

**castor sends requests only to an emulator on your computer today.** So the bucket must be in that emulator, and only the runs on
this computer share the lock. A team or a CI system can use the bucket when castor can call AWS. Create the bucket again each time
you start the emulator. For example, with the variables of the
[README](../README.md#see-what-castor-would-change-in-an-emulator):

```sh
aws s3api create-bucket --bucket acme-infrastructure --region us-east-1 --endpoint-url "$AWS_ENDPOINT_URL"
```

castor does not create the bucket, and does not change its settings. It keeps two objects there for each project: `lock`, and
`creates.json`, which has the same list as in a folder, and the ID of the run that wrote it. Many projects can use one
bucket, because the key of each object has the name of the project, such as `castor/projects/shop/lock`. Two repositories
with the same project name and the same `prefix` have the same lock.

When castor can call AWS, its role will need these permissions:

| Permission | For |
| --- | --- |
| `s3:GetObject` and `s3:PutObject` | The objects at `castor/projects/*`, or at your own prefix |
| `s3:ListBucket` | The bucket. Without it, S3 does not say that an object is missing, and castor stops |
| `kms:GenerateDataKey` and `kms:Decrypt` | The KMS key, when one encrypts the bucket. The policy of the key must allow them too |

While it works, castor writes the lock again before a request to AWS, when the last time was 30 seconds ago or more. It frees the
lock at the end. When another run has the lock, castor looks whether the lock still changes:

- **It changes.** The other run works, and castor stops with the exit status 1. This usually takes up to one minute.
- **The other run ends.** castor takes the lock and goes on.
- **It stays the same for 5 minutes.** The other run is gone, for example after a crash or a second Ctrl-C, or it cannot reach
  the bucket. castor takes the lock. So nobody has to unlock anything. After one Ctrl-C, castor frees the lock itself.

A computer can sleep for more than 5 minutes in the middle of a run, and then go on. By then, another run can have the lock. So
castor sends no create when it could not renew its lock in the last 3 minutes, and the bucket refuses what the old run writes.
A lock with a time limit cannot prevent every such case: if the computer sleeps directly before a request goes out, castor still
sends that request.

If the bucket keeps old versions, each renewal adds one. Let a lifecycle rule delete the old versions at this prefix.
Do not use a bucket where S3 Object Lock has a default retention. S3 then keeps each old version until the retention ends.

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
