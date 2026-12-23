# is_append_only_record

An append-only record of bytes. Each entry is chained to the one before it and
names the bytes and the hash of the code that wrote it. It is small enough to
read in one sitting: nothing checks it as it runs, so a person reads it
instead, and every entry names the code they read.

```dart
import 'dart:convert';
import 'dart:io';

import 'package:is_append_only_record/is_append_only_record.dart';

const _built = String.fromEnvironment('my_tool.code');

void main() {
  // The folder must be there before the first open. In a deployment, make
  // it, and write its parent out to disk, when setting the record up.
  final folder = Directory('record')..createSync();
  final record = AppendOnlyRecord.open(
    folder,
    writersFolders: [CodeFolder.lib('my_tool')],
    define: 'my_tool.code',
    built: _built,
  )!;
  final id = record.add(utf8.encode('hello'));
  print('$id, written by ${record.codeHash}');
  record.close();
}
```

## What it keeps

One directory, which it only ever adds to:

- **Objects** in `objects/<2>/<62>`: bytes named by their sha256, kept whole.
  Each is written when that name is absent or no longer holds them, and
  checked against its name whenever it is read (`CorruptObject` if it no
  longer matches). The same bytes are the same object whoever wrote them, so
  two records merge by copying objects in, and an object missing or damaged
  here is restored by copying its file in from another copy of the record.
- **The entries** in `entries`: one for every `add`, even of bytes already
  kept, each added only once its object is kept and written to disk. An entry
  says nothing of what the bytes are; that is for whoever adds them to write
  into them. Each entry is three names, 96 bytes (`RecordEntry`):

  | bytes | what |
  |---|---|
  | 0–31 | the sha256 of the entry before it (`EntryHash`) |
  | 32–63 | the hash of the code that wrote it |
  | 64–95 | the object's id |

  The first entry names, as the entry before it, the sha256 of
  `is_logbook/1`, the format's name, which every record's first entry names,
  so it never changes. An entry torn by a crash is cut off before the record
  writes again: its add never returned. Its object, kept before it, stays as
  bytes no entry names, which nothing reads.

- **`lock`**, empty, which processes take turns through: see below.
- **`writer.<pid>`**, while a record has the directory open: see below.

`check()` says which entries do not name the entry before them, and which
name an object that is not in `objects/` (`Broken`), or that there is no
record (`NoRecord`), or that every entry chains and its object is here
(`Intact`), with the record's `head`: the hash of its last entry. Whether an
object still holds its bytes is checked each time it is read.

The chain is a checksum against damage and drift: a crash, a bug, a failing
disk, or code nobody reviewed. It proves nothing to anyone else, and it is not
proof against someone set on editing it: entries cut from the end leave a
record that is still `Intact`, and sha256 has no secret, so whoever can write
the file can recompute it.

Whatever can write the record's directory, this package's code or `approved`
can change what the record says, by mistake or otherwise, and the chain
cannot tell. A record whose code is reloaded in place keeps the hash it
computed when it opened.

There is one writer per directory. `AppendOnlyRecord.open` creates
`writer.<pid>` only if it is absent, so a second record in the same process,
in any isolate, cannot open the directory until the first calls `close()`, and
a record cannot be sent to another isolate, since sending would copy it. The
record holds a lock on its `writer.<pid>` while open, so one left by a process
that ended without closing, which no lock holds, is deleted when a record in
another process next opens the directory. Dart has no append that cannot
overwrite, and two writers in one process would write over each other's
entries. Separate processes take turns at each entry through a lock on `lock`,
a file nothing else has a reason to open: closing any descriptor on a file
gives up every lock its process holds on that file, so a lock on `entries`
would end whenever anything in the process read them. A relative directory is
resolved when the record opens.

## Checking it

Every entry names the code that wrote it: the sha256 of what `shasum -a 256`
prints for the `lib/` files of this package and of `is_content_id`, together
with the folders the writing program names as its own when it opens the
record (`writersFolders`), each path under its package's name. This
package's two folders are always in it, so no program can leave the record's
own code out. A program names, as its own, every folder that decides the
bytes it adds; whatever it leaves out could write any entry, stamped with its
hash.

For this package's two folders alone, which is what a program naming no
folders of its own gets, from the folder holding `.dart_tool` (this repo's
root, which is a workspace, or the root of a program that uses the package),
after `dart pub get`:

    (cd .dart_tool && for p in is_append_only_record is_content_id; do
      r=$(sed -n "/\"name\": \"$p\"/{n;s|.*\"rootUri\": \"\(file://\)\{0,1\}\(.*\)\",|\2|p;}" package_config.json)
      (cd "$r/lib" && find . -type f -name '*.dart' -print0 | LC_ALL=C sort -z |
        xargs -0 shasum -a 256 | sed "s|  \./|  ./$p/|")
    done | shasum -a 256)

A program adds its own packages to that list, keeping it in alphabetical
order: the hash lists every file's path in sorted order, whichever order the
folders are given in. `CodeFolder.lib(package)` lists paths as `<package>/…`,
and `CodeFolder.under(package, 'bin')` lists them as `<package>/bin/…`.

Run from source, the record computes the same hash from the source when it
opens; a compiled build is given it when it's compiled (below). Add the hash
you checked to `approved` beside the entries, one per line: the line `shasum`
prints will do as it is, and anything after the hash on its line is yours,
such as when you checked it. Which entries came from code you checked is read
from `approved` whenever the record is read (`approved()`), never written into
the entries: approving a hash covers what it already wrote, and deleting its
line takes that back. The record reads `approved` and never writes it.

`AppendOnlyRecord.open` returns null when it cannot compute its hash the way
that command does: when a folder holds a link or a file name `shasum` would
print differently, or in a compiled build not given the hash. A record that
cannot name its code writes nothing. A compiled build never hashes the source
it finds on disk, which need not be what it was compiled from, so give it its
hash, in the define the program names, when you compile it. A program prints
that define from `AppendOnlyRecord.measuredCode(writersFolders)`:

    dart compile exe -Dmy_tool.code=<hash> bin/main.dart

A compiled build (`dart compile exe` or an AOT snapshot) gets the define's
hash, or null without one. Any other run, `dart run`, `dart test` or a jit
snapshot, measures the source its packages resolve to, and a define that
doesn't match it throws. A define that isn't a code hash throws in either.

A program that names its own code the same way, without a record, can use the
same rule: `package:is_append_only_record/code_hash.dart`, which
`is_append_only_record.dart` exports, has `codeHash`, taking the folders, the
define's name and the define's value read by the program itself.

The chain can be checked without this package too. From the record's
directory, in bash:

    if [ ! -f entries ]; then echo "no record here"
    elif ! command -v xxd > /dev/null; then echo "this needs xxd"
    else
      p=$(printf 'is_logbook/1' | shasum -a 256 | cut -c1-64); n=0
      while read -r e; do
        [ ${#e} = 192 ] || { echo "$((${#e} / 2)) bytes after the last whole entry"; break; }
        n=$((n + 1)); o=${e:128:64}
        [ "${e:0:64}" = "$p" ] || echo "entry $n is broken"
        [ -f "objects/${o:0:2}/${o:2}" ] || echo "entry $n's object is missing"
        p=$(printf %s "$e" | xxd -r -p | shasum -a 256 | cut -c1-64)
      done < <(xxd -p -c 96 entries)
      echo "$n entries, head $p"
    fi

## What it imports

`dart:convert`, `dart:io`, `dart:typed_data`, `dart:ffi` (in
`src/sync_to_disk.dart`, for `fsync` on Linux and `F_FULLFSYNC` on macOS),
`dart:isolate` (in `code_hash.dart`, to find a package's folder), and
`is_content_id`, which makes every name. Nothing else.
