# Secrets

A file for castor is plain text, so it must not have a password or an API key in it. Put the secret in an encrypted file
beside it, and give castor the place of the secret. You can commit both files.

## Encrypt a secret

Make your private key, with your name:

```sh
castor secrets keygen ana
```

castor writes the key into `~/.config/castor/secrets.key`, and only you can read that file. Keep a copy in your password
manager. When you have a key already, the command changes nothing.

> [!CAUTION]
> Do not give your private key to another person, and do not put it into the repository. It opens each file that you can read,
> and also the old versions in git.

Then write a secret into a file:

```sh
castor secrets set secrets.json payment_provider api_key
```

castor makes the file when it does not exist, and then you are its only reader. It asks for the value, and does not show what
you type. Do not put the value on the command line: castor would take it as a name, and names are not encrypted.

Such a value has one line of 1000 bytes at most, because a terminal can cut a longer one. For a longer value or one with
several lines, such as a certificate, use a pipe. castor then removes one line break at the end.

Each argument after the path is one level of names below `secrets` in the file:

```json
{
  "readers": {
    "ana": {
      "public_key": "/OgGVZSsxCafhNfB...",
      "data_key": "AAMExr6RZvWrmd7k...",
      "tag": "2GCERKEBGBihBUz7..."
    }
  },
  "secrets": {
    "payment_provider": {
      "api_key": "cose:2GCERKEBGBihBUwCbeHU..."
    }
  }
}
```

The names are not encrypted. So a difference in git shows which secret changed and who can read the file, and castor can check
a file without a key.

To change a value, run `set` again with the same names. To delete one, use `edit`.

To change several values, open the decrypted file in your editor. castor encrypts it again when you close the editor:

```sh
castor secrets edit secrets.json
```

- castor uses the editor in `EDITOR`, and then `vi`. The command must wait until you close the file. For Visual Studio Code,
  set `EDITOR` to `code --wait`.
- The plain text is in a temporary folder that only you can open, and castor deletes the folder afterwards. If something
  kills castor, delete the folder `castor-...` in `TMPDIR` yourself. An editor that makes a backup in another folder leaves
  the plain text there.
- Each value is a string that is not empty. Write a number as a string, such as `"5432"`. A value has 65,519 bytes at most.

No command of castor prints a decrypted value.

## Use a secret

Give the file and the names to `encrypted_secret`:

```python
aws.secrets_manager_secret(
    name          = "shop/payment-key",
    region        = virginia,
    secret_string = encrypted_secret(file = "secrets.json", names = ["payment_provider", "api_key"]),
)
```

- The path starts at the folder of the file that you give to castor, as it does for `load`.
- `castor show` needs no key. It checks that the file has an encrypted value at these names, and shows only the file and the
  names. castor finds a value that somebody changed without the key only when it decrypts the file.
- The result has the type `Secret`. A file cannot read the value: `"%s" % secret` is an error, and `str(secret)` gives
  `<Secret>`.
- `castor apply` and `castor run` decrypt the password of a [`redfish.service`](redfish.md), and send it to the `url` of that
  service, also with `--dry-run`. No command sends another secret. Read a file from another person before you run one of them
  with your key.

Two arguments take a `Secret`: `secret_string` of [`aws.secrets_manager_secret`](aws.md#storage-and-access), as in
[examples/database.star](../examples/database.star), and `password` of [`redfish.service`](redfish.md#redfishservice), as
in [examples/boot_hosts.star](../examples/boot_hosts.star).

## A text in a file is public

castor knows a secret by its type, and never by its name or its text:

- A plain text (`str`) is public. castor can print it in each message and each output, also when it is a password or a
  private key, and others can read the log of a run. Keep secrets out of the files, and off the command line of `castor`.
- A `Secret` is secret. Only `encrypted_secret` makes one, and no message and no output has its value.

For a plain text in the place of a `Secret`, castor prints asterisks in the line that it shows:

```text
  ✗ secret_string has the wrong type

    a.star:5:21  aws.secrets_manager_secret "shop/payment-key"

    2 │ aws.secrets_manager_secret(
    3 │     name = "shop/payment-key",
    4 │     region = virginia,
    5 │     secret_string = "*******",
      │                     ^^^^^^^^^ got str, want Secret | None

    help  Put the value in an encrypted file, and give encrypted_secret(...)
```

If you wrote a secret into a file, other people may have read it. Make a new value at the provider, and encrypt that one.

castor hides only the value of `secret_string` in a call of `aws.secrets_manager_secret`, and of `password` in a call of
`redfish.service`. It can show the text in these cases:

- The name of the argument is wrong, as in `secret_strng = "..."`, or the text has no name.
- The text is the value of `file` or `names` of `encrypted_secret`. Give only the path and the names there.
- The text is in a variable or in a comment beside the value, and castor shows that line.
- The call has another name, as in `make = aws.secrets_manager_secret` and then `make(...)`, or it is a call of your own
  function that takes a `Secret`. castor then hides the value only when the message names the function of castor, or says
  that it wants a `Secret` there.
- The message repeats a part of the text, as for a key that a dict does not have.
- A mistake in the syntax, such as a quote or a bracket too many, makes it unclear where the value ends.

[`mask`](functions.md#keep-a-value-out-of-the-output) keeps a text that is no secret, such as an internal address, out of the
output.

## Share a file with your team

Each person has their own private key. Each reader of a file can read and change all its secrets, and can add and remove
readers. To add Ben:

1. Ben runs `castor secrets keygen ben`. Then he runs `castor secrets public-key > ben.pub`, and sends you that file. A public
   key is not a secret.
2. Check that the file comes from Ben, because the owner of this key can then read the secrets. For example, both of you run
   `shasum -a 256 ben.pub`, and you compare the results in a call.
3. Run `castor secrets add-reader secrets.json ben.pub`, and commit `secrets.json`. The secrets in it do not change.

A new file has only you as a reader, so add your team to each new file. A file has 64 readers at most, and each one needs a
different name.

### A CI job

`castor show` needs no key. A CI job that runs a command which decrypts a file, such as `castor secrets set`, must be a reader.
Give it a key of its own:

```sh
CASTOR_SECRETS_KEY_FILE=~/ci.key castor secrets keygen ci
CASTOR_SECRETS_KEY_FILE=~/ci.key castor secrets public-key > ci.pub
castor secrets add-reader secrets.json ci.pub
```

Put the text of `~/ci.key` into the secret variable `CASTOR_SECRETS_KEY` of your CI system, and delete the file. To change this
key, run the same commands with `replace-reader` in place of `add-reader`.

### When a person leaves

1. Run `castor secrets remove-reader secrets.json ben` for each of your files, and commit them. castor encrypts each value again,
   so merge the other branches that change the file first.
2. Change each secret at its provider, and write the new one with `castor secrets set`. Ben can still read the old versions in
   git.
3. If Ben could read the key of a CI job, change that key too.

You cannot remove yourself. Another reader must do it.

## Change your key

Change your key when another person may have a copy of it:

1. Run `castor secrets keygen --rotate`. It puts a new private key before the old one, and castor decrypts with both.
2. Run `castor secrets public-key > ana.pub`.
3. Run `castor secrets replace-reader secrets.json ana.pub` for each of your files, and commit them. castor encrypts each
   value again, so merge the other branches that change the file first.
4. Delete the old key from `~/.config/castor/secrets.key` when no branch needs it.
5. Change the secrets too. The old key still opens the old versions in git.

If you lost your key, run `castor secrets keygen ana` with the same name as before, and then step 2. Send `ana.pub` to another
reader, who does step 3. If you were the only reader, nobody can decrypt the file any more.

## Where castor looks for your key

1. In the variable `CASTOR_SECRETS_KEY`. castor then reads no file.
2. In the file that `CASTOR_SECRETS_KEY_FILE` names. Without this variable, the file is `castor/secrets.key` in
   `XDG_CONFIG_HOME`. Without that variable too, the folder is `~/.config`.

Both can have several keys, one on each line. castor uses the first one for a new file, and decrypts with all of them.

## What the encryption protects

A person who gets a copy of the file, but has no private key of a reader, cannot read a secret. This is also true for a person
who keeps the copy until quantum computers can break the encryption of today:

- castor makes a random data key of 256 bits for each new file. Each value is a message of COSE
  ([RFC 9052](https://www.rfc-editor.org/rfc/rfc9052)), encrypted with ChaCha20-Poly1305. Its key comes from the data key and
  a random salt, through HKDF-SHA-256. No known attack breaks these, even with a quantum computer.
- The file has the data key once for each reader, encrypted with the public key of the reader. This uses
  [X-Wing](https://datatracker.ietf.org/doc/draft-connolly-cfrg-xwing-kem/), which combines ML-KEM-768 and X25519. An attacker
  must break both. ML-KEM-768 is made to resist a quantum computer.

A person who can change the repository, but is no reader, cannot do this, because castor refuses the file when it decrypts it:

- Write a value of their own into your file, or move a value to another name.
- Add a reader, or change the public key of one.

That person can still do this:

- Put back one old value, or the whole old file, from git. An old value works until you remove or replace a reader, because
  castor then makes a new data key. So a password that you changed after a leak can come back.
- Put another of your encrypted files in the place of this one. A copy of a file also has the same data key, so a value can
  move between the two. Make a new file with `castor secrets set`, and do not copy an old one.
- See the names, the readers and the length of each value.
- Delete a value or a reader.
- Replace the whole file with a new one. Public keys are not secret, so that person can encrypt made-up values for your team,
  and can add a reader. castor cannot see who wrote a file. If you then add a secret to that file, the other reader can read it.
- Put a symbolic link in place of the file. `castor secrets` then writes the encrypted text to where the link leads.

So review a change to an encrypted file as you review code, and look at each new reader and each new public key.
