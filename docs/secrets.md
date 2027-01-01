# Secrets

A file for castor is plain text, so it must not have a password or an API key in it. Put the secret in an encrypted file
beside it, and give castor the place of the secret. You can commit both files.

## Encrypt a secret

If your team has no key yet, make one. It encrypts and decrypts:

```sh
castor secrets keygen
```

castor writes the key into `~/.config/castor/secrets.key`, and only you can read that file. Keep a copy in a password manager.
Without the key, nobody can decrypt your files. When you have a key already, the command changes nothing.

> [!CAUTION]
> Never put the key into the repository. Each person who has the key can read every secret that it encrypted, also in the old
> versions in git.

Then write a secret into a file:

```sh
castor secrets set secrets.json payment_provider api_key
```

castor asks for the value, and does not show what you type. Such a value has one line of 1000 bytes at most, because a terminal
can cut a longer one. For a longer value or one with several lines, such as a certificate, use a pipe. castor then removes one
line break at the end.

Each argument after the path is one level of names in the file:

```json
{
  "payment_provider": {
    "api_key": "cose:2GCERKEBGBihBUwCbeHU..."
  }
}
```

The names are not encrypted. So a difference in git shows which secret changed, and castor can check a file without a key.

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
aws_secrets_manager_secret(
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
- `castor apply` and `castor run` decrypt the password of a [`redfish_service`](redfish.md), and send it to the `url` of that
  service, also with `--dry-run`. No command sends another secret. Read a file from another person before you run one of them
  with your key.

Two arguments take a `Secret`: `secret_string` of [`aws_secrets_manager_secret`](aws.md#storage-and-access), as in
[examples/database.star](../examples/database.star), and `password` of [`redfish_service`](redfish.md#redfish_service), as
in [examples/boot_hosts.star](../examples/boot_hosts.star).

## Share the key

Each person and each CI job that decrypts a file needs the same key. Give it to them in a private way, such as a shared entry
of a password manager.

If your team has a key already, do not run `keygen`. Write the key into `~/.config/castor/secrets.key`, and run `chmod 600` on
that file. castor looks for it in this order:

1. The variable `CASTOR_SECRETS_KEY`, for example in a CI job. castor then reads no file.
2. The file that `CASTOR_SECRETS_KEY_FILE` names. Without this variable, the file is `castor/secrets.key` in
   `XDG_CONFIG_HOME`. Without that variable too, the folder is `~/.config`.

Both can have several keys, one on each line. castor encrypts with the first one, and decrypts with all of them. To use
another key for each project, set `CASTOR_SECRETS_KEY_FILE`.

## Change the key

Change the key when a person leaves your team, or when another person may have a copy of it:

1. Run `castor secrets keygen --rotate`. It puts a new key before the old one.
2. Give the new key to your team and your CI jobs. Each of them puts it before the old key, and keeps both.
3. Run `castor secrets reencrypt secrets.json` for each of your encrypted files, and commit them.
4. When no branch needs the old key, each person and each CI job deletes it.
5. Change the secrets too. A person with the old key can still read the old versions in git.

## What the encryption protects

Each value is a message of COSE ([RFC 9052](https://www.rfc-editor.org/rfc/rfc9052)), encrypted with ChaCha20-Poly1305. Its
key comes from your key of 256 bits and a random salt, through HKDF-SHA-256. No known attack breaks
these, even with a quantum computer.

A person who can change the repository, but has no key, cannot write a new value, and cannot move a value to another name.
castor refuses such a file when it decrypts it. That person can still do this:

- Put back an old value of the same name, from git.
- Copy a value from another file, when the names and the key are the same there.
- Delete a value.
- Put a symbolic link in place of the file. `castor secrets` then writes the encrypted text to where the link leads.

So review a change to an encrypted file as you review code.
