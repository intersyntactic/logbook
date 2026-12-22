# is_logbook

An add-only logbook of bytes. Each entry is chained to the one before it and
names the bytes and the hash of the code that wrote it. It is small enough to
read in one sitting: nothing checks it as it runs, so a person reads it
instead, and every entry names the code they read.

```dart
import 'dart:convert';
import 'dart:io';

import 'package:is_logbook/is_logbook.dart';

void main() {
  // The folder must be there before the first open. In a deployment, make
  // it, and write its parent out to disk, when setting the logbook up.
  final folder = Directory('logbook')..createSync();
  final logbook = Logbook.open(folder)!;
  final id = logbook.add(utf8.encode('hello'));
  print('$id, written by ${logbook.codeHash}');
  logbook.close();
}
```

## What it keeps

One directory, which it only ever adds to:

- **Objects** in `objects/<2>/<62>`: bytes named by their sha256, kept whole.
  Each is written when that name is absent or no longer holds them, and
  checked against its name whenever it is read (`CorruptObject` if it no
  longer matches). The same bytes are the same object whoever wrote them, so
  two logbooks merge by copying objects in, and an object missing or damaged
  here is restored by copying its file in from another copy of the logbook.
  Through the service, an object is a whole entry: its kind line, its
  previous line and its body, hashed together, and that hash is the entry's
  id. So the same body sent again after a different previous entry is a
  different object, kept again in full: nothing is shared below the whole
  entry. To use bytes another entry holds, name that entry by its id rather
  than copying them.
- **The entries** in `entries`: one for every `add`, even of bytes already
  kept, each added only once its object is kept and written to disk. An entry says nothing of what the bytes
  are; that is for whoever adds them to write into them. Each entry is three
  names, 96 bytes:

  | bytes | what |
  |---|---|
  | 0–31 | the sha256 of the entry before it |
  | 32–63 | the hash of the code that wrote it |
  | 64–95 | the object's id |

  The first entry names, as the entry before it, the sha256 of
  `is_logbook/1`, the logbook format's name. An entry torn by a crash is cut
  off before the logbook writes again: its add never returned. Its object,
  kept before it, stays as bytes no entry names, which nothing reads.

- **`lock`**, empty, which processes take turns through: see below.
- **`writer.<pid>`**, while a logbook has the directory open: see below.

`check()` says which entries do not name the entry before them, and which
name an object that is not in `objects/` (`Broken`), or that there is no
logbook (`NoLogbook`), or that every entry chains and its object is here
(`Intact`), with the logbook's `head`: the hash of its last entry. Whether an
object still holds its bytes is checked each time it is read.

The chain is a checksum against damage and drift: a crash, a bug, a failing
disk, or code nobody reviewed. It proves nothing to anyone else, and it is not
proof against someone set on editing it: entries cut from the end leave a
logbook that is still `Intact`, and sha256 has no secret, so whoever can write
the file can recompute it.

Whatever can write the logbook's directory, this package's code or `approved`
can change what the logbook says, by mistake or otherwise, and the chain
cannot tell. A logbook whose code is reloaded in place keeps the hash it
computed when it opened.

There is one writer per directory. `Logbook.open` creates `writer.<pid>` only
if it is absent, so a second logbook in the same process, in any isolate,
cannot open the directory until the first calls `close()`, and a logbook
cannot be sent to another isolate, since sending would copy it. The logbook
holds a lock on its `writer.<pid>` while open, so one left by a process that
ended without closing, which no lock holds, is deleted when a logbook in
another process next opens the directory. Dart has no
append that cannot overwrite, and two writers in one process would write over
each other's entries. Separate processes take turns at each entry through a
lock on `lock`, a file nothing else has a reason to open: closing any
descriptor on a file gives up every lock its process holds on that file, so a
lock on `entries` would end whenever anything in the process read them. A
relative directory is resolved when the logbook opens.

## Checking it

The code hash is the sha256 of what `shasum -a 256` prints for the `lib/`
files of this package and of the `checked_json`, `is_content_id`, `is_driver_version_check`,
`is_logbook_vocabulary` and `is_unix_socket_user_check` it runs with, each path under its package's
name, so it can be checked without running any of its
code. From the folder holding `.dart_tool` (this repo's root, which is a
workspace, or the root of an app that uses the package), after
`dart pub get`:

    (cd .dart_tool && for p in checked_json is_content_id is_driver_version_check is_logbook is_logbook_vocabulary is_unix_socket_user_check; do
      r=$(sed -n "/\"name\": \"$p\"/{n;s|.*\"rootUri\": \"\(file://\)\{0,1\}\(.*\)\",|\2|p;}" package_config.json)
      (cd "$r/lib" && find . -type f -name '*.dart' -print0 | LC_ALL=C sort -z |
        xargs -0 shasum -a 256 | sed "s|  \./|  ./$p/|")
    done | shasum -a 256)

The hash covers `lib/` and nothing else: not `bin/`, not the program that
calls the library, not the compiler. Approving a hash says the code in those
`lib/` folders was reviewed. Everything the service does is in `lib/`
(`run_service.dart`); `bin/service.dart` is one line that calls it and
exits, so check that line by eye. A program that embeds this package is
covered only as far as these `lib/` folders: its own code could write any
entry, stamped with this package's hash.

Run from source, the logbook computes the same hash from its own source
when it opens; a compiled build is given it when it's compiled (below). Add
the hash you checked to `approved` beside the entries, one per line: the line
`shasum` prints will do as it is, and anything after the hash on its line is
yours, such as when you checked it. Every entry names the code that wrote it,
so which entries came from code you checked is read from `approved` whenever
the logbook is read (`approved()`), never written into the entries: approving
a hash covers what it already wrote, and deleting its line takes that back.
The logbook reads `approved` and never writes it. The service says at start
whether its own hash is there: `code <hash> approved`, or
`code <hash> NOT approved`, which is a warning and never stops it.

`Logbook.open` returns null when the logbook cannot compute its hash the way
that command does: when `lib/` holds a link or a file name `shasum` would
print differently, or in a compiled build not given the hash. A logbook that
cannot name its code writes nothing. A compiled build never hashes the source
it finds on disk, which need not be what it was compiled from, so give it its
hash when you compile it:

    dart compile exe $(dart run is_logbook:code_hash) bin/main.dart

A program that names its own code the same way can use the same rule.
`package:is_logbook/code_hash.dart`, which `is_logbook.dart` exports, has
`codeHash`. It takes the folders the hash covers (`CodeFolder.lib(package)`
lists paths as `<package>/…`, and `CodeFolder.under(package, 'bin')` lists
them as `<package>/bin/…`), the define's name, and the define's value read
by the program itself:

    const _built = String.fromEnvironment('my_tool.code');
    final hash = codeHash(
      folders: [CodeFolder.under('my_tool', 'bin'), CodeFolder.under('my_tool', 'lib')],
      define: 'my_tool.code',
      built: _built,
    );

A build (an exe, an AOT or jit snapshot, or a kernel file) gets the
define's hash, or null without one.A compiled build (`dart compile exe` or an AOT snapshot) gets the define's
hash, or null without one. Any other run, `dart run`, `dart test` or a jit
snapshot, measures the source its packages resolve to, and a define that
doesn't match it throws. A define that isn't a code hash throws in either.
ook can be checked without this package too. From the logbook's
directory, in bash:

    if [ ! -f entries ]; then echo "no logbook here"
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

## One writer, many senders

`package:is_logbook/service.dart` is a logbook's one writer, which other
processes send entries to over a Unix socket. A request is the bytes to
record, starting with `<kind>\n<previous>\n`: a kind the sender's user may
write, and the entry before this one in its chain, or `-` to start a chain.
The service reads the user from the socket, refuses a kind the sender table
doesn't give that user, refuses bytes it already holds
(`refused duplicate <id>`), and refuses an entry whose previous isn't its
chain's tip, naming the tip. It answers `ok <id>` or `refused <why>`. On
every start it adds a `started` entry holding the sender table in force,
naming the last `started` as its previous.

An entry's id is the sha256 of the bytes sent, header and all: the
`ObjectId` of what it records. A sender can compute it before sending, and
every reader and every copy of the logbook computes the same one. Since the
bytes are the identity, two entries with the same kind, previous and body are
one entry: a writer that means two makes the bytes differ. A resend of bytes
that got in is answered `refused duplicate <id>`, which says they are in, so
resending after a lost answer is safe. If the entry went in but its bytes
were lost, the resend keeps them and is answered `ok <id>`. The 96 bytes that chain the logbook
(above) are its own check, and never an id on the socket.

`ok` means the entry and its bytes outlast the service crashing or being
killed, and a power cut. The logbook's folder must already be there, made
and written out to disk by whoever sets the logbook up: opening never makes
it, since only the folder holding it can say its name. Opening makes
`objects/` and all 256 of its `objects/<2>/` folders inside it, and writes
`objects/` and the logbook's folder out to disk every time, so folders an
earlier process made and never wrote out are written out too, and writes
`entries` out, so every entry already there is on disk before anything is
added or answered. Each `add` then writes its bytes to a
temporary file, flushes it and writes it out to disk, renames it into its
folder, and writes that folder out, before it adds the entry; it flushes
the entry and writes it out before it answers. An entry that cannot be
written out is taken back off before the add fails, so nothing it failed
to write out can be read, or acknowledged, as in; the shorter file is
written out too. A take-back that fails as well closes the logbook (a
`StateError`, which stops the service so it is started again). Bytes
already in their folder (copied in, say) are written out before their
entry, since they are not known to be on disk. Writing out goes through the C library: `fsync` on
Linux, `F_FULLFSYNC` on macOS, where `fsync` stops at the drive's cache (a
macOS file system that cannot do it fails rather than doing less). An add
that is cut off partway leaves at most bytes no entry names, which nothing
reads, never an entry whose bytes are missing. A failed add adds nothing;
only a process killed between writing an entry and taking it back leaves
one in, which `check()` shows.

The order is reasoned, not yet proven by pulling the plug; how to prove it
is in [issue 13](https://github.com/intersyntactic/logbook/issues/13). The
cost is three writes out per `add` (the bytes, their folder and the entry):
on macOS, where each flushes the drive's cache, about 9 ms. The errno a
failed write-out reports is read in an FFI call of its own after the one
that failed, so it can name the wrong cause; that it failed is always
right.

The service treats an entry whose bytes are missing (a hole) as an entry that
went in but whose chain it can't know. A logbook written before 0.8.0 can hold
one from a power cut, and an object that no longer hashes to its name is one
too.

- A chain that starts at the hole, and every chain whose tip comes before
  the hole, might be the one it extended. Each of those is refused
  `refused hole <id>`, naming the hole. Chains with an entry after the hole
  are not affected.
- Sending the hole's bytes again keeps them and answers `ok <id>`, with no
  new entry, and the chains open again.
- If the hole was the service's own `started` entry, the service keeps its
  bytes itself at the next start, as long as the sender table hasn't
  changed. Until then every `once:` kind with no entry yet waits on it (see
  One of a kind), so after changing the table, put the old one back for
  one start to heal it.
- A `mission-ended` or `trajectory-closed` after a hole still closes what it
  names.
- A hole may be a `trajectory-closed` or `mission-ended` whose bytes are
  lost. An entry the logbook accepted on a trajectory's chains after a hole
  shows the hole is neither for that trajectory, since either would have
  refused it. So a new attached chain on a trajectory is refused
  `hole <id>` only while a hole follows the latest entry on its chains (its
  assignment at the earliest). A `users-assigned-to-trajectory` is refused
  `hole <id>` only while a hole follows the earlier of the entries whose ids
  are its trajectory and its mission, which the docking station names them
  by, or while any hole is in the logbook if it lacks either entry.

One old corrupt object freezes every chain older than it, every
trajectory that has written nothing since, and every assignment of a
trajectory started before it, until someone sends its bytes again or
restores it. Some holes have no sender, such as the service's own read
records: restore those by copying the object's file in from another copy
of the logbook (see What it keeps). That is the price of never letting a
chain fork.

    LOGBOOK_DIR=/var/lib/intersyntactic-logbook \
      LOGBOOK_SOCKET=/run/intersyntactic-logbook/logbook.sock \
      LOGBOOK_SENDERS=/opt/intersyntactic-logbook/current/etc/senders \
      dart run is_logbook:service

The sender table has one line per user, then the kinds that user may send:

    flight-director witnessed decided returned narrowed
    loop turn

### Chains a trajectory owns

A chain no trajectory owns takes what the table's `extends:` lines allow
(below), from any user the table lets send the kind. A trajectory's chain
is different: only one user may extend it. Three kinds
mean something to the service for this, and every other kind still means
nothing:

- `users-assigned-to-trajectory` starts a trajectory's chain (its previous
  must be `-`). Its body is exactly
  `{"trajectory","mission","loopUser","suit"}`: the trajectory and mission
  as 64 lower-case hex, the two users as names or uids. From then on, an
  entry on that chain is refused (`refused not-owner`) unless its sender is
  the `loopUser`. The service refuses a `users-assigned-to-trajectory` for
  a trajectory that was ever assigned before
  (`users-assigned-again <trajectory>`), for a trajectory already closed
  (`trajectory-closed <trajectory>`) or a mission already ended
  (`mission-ended <mission>`), a user it cannot find (`no-user`), and a user
  an open trajectory already holds, as either its loop user or its suit
  (`in-use`). A trajectory's two users are never the same user.

  On a box one person runs as one user (all as root, say, where no
  `loop-N` or `suit-N` users can be made), a sender-table line
  `one-user: <user>` turns that off: every trajectory's loop user and suit
  must be that user (`not-one-user <user>` otherwise), and those
  trajectories may all share it. A trajectory still open from before the
  line, with other users, keeps them to itself: while it is open, the one
  user is refused `in-use` if it holds either role there. Everything else holds: only the
  loop user extends a chain, and an ended mission or closed trajectory
  still closes it. Since the line is in the table, every `started` entry
  records that the logbook ran this way. Without the line, the checks are
  exactly as above.
- `users-assigned-uids` is written by the service itself, never by a
  sender: a sender table that names it is refused. Straight after it accepts
  a `users-assigned-to-trajectory`, the service adds one as a root of its own
  (previous `-`), so the assignment stays its chain's tip. Its body is
  exactly `{"assignment","loopUser","suit"}`: the assignment's id in
  lower-case hex and the two uids it found, as numbers. A restart takes the
  users from it and never looks them up again, so renumbering or removing
  a user doesn't change who owns a trajectory. At each start, every open
  trajectory without one (assigned before 0.6, or whose
  `users-assigned-uids` a crash lost) gets one with its users as they're
  found then. Only the first one for an assignment counts.
- `mission-ended` closes a mission: every chain whose
  `users-assigned-to-trajectory` names that mission, and every chain
  attached to one, refuses further entries
  (`refused mission-ended <mission>`), and their users are free again. Its
  body is a JSON object whose `mission` is 64 lower-case hex; the service
  reads nothing else in it. It takes the tip check like any entry, so it can
  follow the decisions before it on one chain. Ending a mission twice
  changes nothing.
- `trajectory-closed` closes one trajectory as `mission-ended` closes a
  mission: its chain and every chain attached to it refuse further entries
  (`refused trajectory-closed <trajectory>`), and its users are free again.
  Its body is a JSON object whose `trajectory` is 64 lower-case hex; the
  service reads nothing else in it (`trajectory-closed-body` when it has
  none). A trajectory can be closed before its users are assigned: its
  `users-assigned-to-trajectory` is then refused. Closing a trajectory twice
  changes nothing.

Another release can give ownership to different kinds, and to this one
those are plain kinds: a table naming one starts fine and owns nothing. A
deploy can ask the source it's about to build which kinds it gives ownership
to, one per line, and refuse a table that names any other release's:

    dart run is_logbook:ownership_kinds

A kind the table lists on an `attaching:` line starts a chain of its own
that belongs to a trajectory, such as a reply sent in chunks beside the
turns. Its first body line names its parent: an entry's id and a newline. It
is refused unless the parent is on a chain a trajectory owns and the sender
is that trajectory's loop user, and it closes with the trajectory's mission:

    attaching: reply-chunk
    loop-launcher users-assigned-to-trajectory
    docking-station mission-ended trajectory-closed

### Which kind may follow which

A chain no trajectory owns is open to every user the table lets send some
kind, so without a rule one program could take the tip of another's chain:
a Teams translator could write its answer after a WhatsApp event, and the
WhatsApp translator's answer would then be refused `not-tip`. An
`extends:` line says which kinds an entry of one kind may follow:

    extends: whatsapp-translated whatsapp-event
    extends: turn - turn

(These lines show the syntax; each program's real lines are its own.)

An entry that names a previous entry on a chain no trajectory owns is
refused `kind-may-not-follow` unless a line lets its kind
follow that entry's kind. That holds for every kind: one no line names may
not extend such a chain at all, so every kind that does needs a line. The
check is on the entry named as previous, never the chain's first entry, so
an answer above can't be followed by a second one: no line lets anything
follow `whatsapp-translated`. The chains the service writes itself (its
`started` entries, each written after the last whether or not it is still
the tip, `users-assigned-uids` and the read records) take nothing from a
sender, whatever the table says: naming one as previous is refused
`not-owner`, and a table naming one of those kinds is refused.

`-` among the kinds lets the kind be a root too. A kind a line names
without `-` is refused `kind-may-not-be-root` as a root, so an answer with
no event is refused. **A kind no line names may be a root freely.**
`driver-process-serving` and `driver-process-stopped` are roots, so a line
naming one of them without `-` would refuse every one.
Several lines for one kind add up.

Chains a trajectory owns, attached chains and decisions' chains keep their
own rules above, which no line changes: an attaching kind's root attaches
whatever a line says about it. A table may not name
`users-assigned-to-trajectory`, `users-assigned-uids`,
`flight-director-decision-on-action`, `take`, `driver-version-expected`,
`outcome-of-proposed-action` or the read records anywhere on an `extends:` or `once:` line: where those go is the
service's to say.

### One of a kind

A `once:` line names kinds the logbook holds one entry of, such as a
program's set-up marker:

    once: docking-station-set-up whatsapp-translator-started

The same bytes again are refused `duplicate <id>`, as always. Other bytes
of that kind, sent where the sender may write, are refused
`once-kind-again`, so a writer can tell "mine is in" (`duplicate`) from
"another is". Neither refusal names the kind of an entry the sender may
not read. Where the sender may not write (a previous it may not follow, a
chain it doesn't own), that refusal comes first. While any entry
in the logbook is a hole, a `once:` kind with no entry yet is refused
`hole <id>`: the hole's kind is in its lost bytes, so it may be the first.
Sending the hole's bytes again opens it.

Both rules hold from a logbook's first entry. A deployment that moves to
them starts a fresh logbook.

### Dispatch through the logbook

The flight director's decisions and their outcomes follow stricter rules, which
hold from a logbook's first entry. A deployment moving to these rules
starts a fresh logbook: none of an older logbook's chains carry across.

- `flight-director-decision-on-action` is a root that attaches by itself, with no
  `attaching:` line (a table that lists it there is refused). Its first body
  line names the entry it decides on, usually a proposal; an `Allow` then
  has `driver <name>` and `valid-until <ms>` lines, then a `reads <id>` line
  for each entry its driver may `get`, and a deny has none of them. Either
  way the head ends with an empty line, and what follows is the flight director's
  own (is_logbook_vocabulary's `DecisionBody`). It joins that entry's
  trajectory.
- An `Allow` lists only entries on chains its own trajectory owns:
  `refused unknown <id>` for one the logbook doesn't hold, `refused hole
  <id>` for one whose bytes are lost, and `refused reads-not-on-trajectory
  <id>` for one on another trajectory, on a decision's or the service's
  chain, or on none.
- One decision per entry: a second is `refused decided-again <entry>`, and
  so is a decision on an entry of a decision chain, or one that names a
  decision chain as previous (both answer with that chain's proposal). A
  decision is known by its own body, so it stays one when the bytes of the
  entry it decides on are lost. Resending the same bytes is still
  `refused duplicate <id>`. A decision naming any other
  previous is `refused decision-not-root`, and one whose body doesn't read
  is `refused decision-body`.
- An `Allow` needs a trajectory (`refused parent-unowned` otherwise) and is
  refused once it is closed or its mission ended; a deny is accepted on any
  entry and after close, since it dispatches nothing.
- Until a take, only a user the table lets send decisions may extend a
  decision's chain (`refused not-owner` otherwise), and closing never
  freezes it, so the flight director can always end it with an outcome. Its first
  extension of an `Allow` ends the `Allow` untaken, so it is accepted only
  once no take can land: the trajectory closed, its mission ended, or the
  logbook's clock past `valid-until`. Before that it is `refused not-yet`,
  which is worth retrying. A deny's outcome waits on nothing. After a take
  the chain is the taking user's (see Takes).
- `outcome-of-proposed-action` extends a decision's chain and nothing else:
  as a root, or after any other entry, it is `refused outcome-not-root`.
- A decision is refused `hole <id>` while a hole comes after the entry it
  decides on, since the hole may be a decision on it whose bytes were lost,
  and while whose that entry's chain is waits on lost bytes.
- A chain's owner is unread when its start is a hole, or it is an attached
  chain whose parent's chain's owner is unread. Attaching to such a chain,
  or extending it, is refused `hole <id>` naming the lost entry, never read
  as unowned or as not a decision chain. A decision's own chain is the one
  exception: its owner is the sender table's, not the trajectory's, so the
  flight director can still end it. Sending the lost entry's bytes again lifts it.

### Drivers

A `driver:` line names a driver's users and the systemd unit each runs in:

    driver: web-driver web-driver=intersyntactic-web-driver.service
    driver: file-driver-suit-3 file-driver-suit-3=file-driver@suit-3.service

A user serves one driver, in one unit, and a unit runs one user, so a
table that names a user or a unit twice is refused. A unit is a name,
then `@` and an instance for a template's unit, then `.service`. The name
and instance are lower-case letters, digits and `-`, and neither is empty:
is_driver_version_check's `UnitName`, the same grammar the unit read from a
process's cgroup is parsed with. Several lines for one driver add up.
Takes, writes on a taken chain, and a driver's users' reads are checked
against the unit (see Takes).

- A `driver-process-serving` or `driver-process-stopped` whose body has no
  whole `driver <name>` first line is refused `driver-line`. One from a
  user the `driver:` lines don't give that driver is refused
  `not-a-user-of-the-driver`. The sender's line must still give it the
  kind. The service reads nothing after the driver line, and doesn't judge
  whether the driver is live.
- A driver's users may read its decision chains: each `Allow` whose head
  names their driver, and every entry that extends its chain. They may
  `subscribe` to `flight-director-decision-on-action`, `take` and
  `outcome-of-proposed-action`, and see only their own driver's. A deny
  names no driver, so no driver reads it.
- A `driver-reads:` line lets a driver's users `get` more kinds on the
  trajectories it is working on:

      driver: chat-gpt-driver chat-gpt-driver=intersyntactic-chat-gpt-driver.service
      driver-reads: chat-gpt-driver model-request model-request-piece

  An entry of those kinds is theirs to `get` when an `Allow` to their
  driver lists it in a `reads` line, and nothing else on the trajectory
  is: not a request allowed to another driver, nor one never allowed. The
  grant lasts until the trajectory is closed or its mission ended, or, if
  later, until every take of an `Allow` to their driver there has an entry
  after it:
  a take outlives close, and its driver may still need to read. Only `get`: the
  grant starts with the `Allow`, after the entries it covers, so a
  subscription that had already passed them could never send them, and a
  subscription for those kinds is refused `not-granted`. A line may not
  name `take` or a kind the service places, whose chains are read by
  driver alone, nor a kind that closes or assigns a trajectory, which is on
  no trajectory's chain, nor a driver no `driver:` line names.

A driver's user reads by these two rules only from a process inside the
unit its `driver:` line names. From anywhere else, an agent's program
running as the same user say, they grant nothing.

The table changes only when the service restarts, and a restart ends every
subscription, so a user taken off a `driver:` line reads nothing more.

### Takes

A `take` is the first extension of an `Allow`, and after it the decision's
chain belongs to the user that took it. Its body is exactly two lines,
`user <uid>` and `nonce <32 hex>` (is_driver_version_check's `TakeBody`).
The checks, in order:

1. It names an `Allow` itself as previous: as a root it is `refused
   kind-may-not-be-root`, and after anything else `refused
   kind-may-not-follow`.
2. The sender is a user of the `Allow`'s driver: `refused
   not-a-user-of-the-driver` otherwise, which a deny, naming no driver,
   always is.
3. The `Allow` is still its chain's tip: `refused not-tip <tip>` otherwise.
   So when two units of a driver race, the loser hears `not-tip` whatever
   else is wrong with its take.
4. Its body is a take body (`refused take-body`) naming the sender's own
   uid (`refused take-user-not-sender`).
5. The logbook's clock is not past `valid-until` (`refused expired`). This
   comes before any hole, so only an `Allow` whose own bytes are lost
   answers `hole`.
6. For a suit driver (below), the trajectory's suit is the driver's, and
   no later trajectory's suit: `refused not-owner` otherwise.
   Then the trajectory is open: `refused trajectory-closed <id>` or
   `mission-ended <id>` otherwise.
7. The sending process runs in the unit its user's `driver:` line names,
   read from the kernel (its pidfd, then its cgroup, then the pidfd again).
   Unreadable, elsewhere, or ended since it sent: `refused
   not-in-the-driver-unit`.
8. It is its user's live driver process. The logbook holds a pidfd for the
   process each driver user last wrote from. While that process is alive,
   or its life can't be read, any other process is `refused
   taking-driver-process-alive`, which is worth retrying. Once it has ended,
   the next process to write takes its place.
9. It runs the version the latest `driver-version-expected` for the driver
   names, read from its version slice: `refused wrong-version` otherwise,
   and when no version is expected.

A sender-table line `suit-driver: <driver>=<suit> …` names the suit each
driver works in: the driver by the first word of its `driver:` line, the
suit as a user name or uid. The driver's users are its own, not the suit.

    driver: file-driver-suit-3 file-driver-suit-3=file-driver@suit-3.service
    suit-driver: file-driver-suit-3=suit-3

Several lines add up. A driver no `driver:` line names, a suit that is no
user, or a driver named twice is refused at start, and with any such line,
so is a table that lets a second user send `users-assigned-to-trajectory`:
which trajectory's suit a user is decides which `Allow`s its driver may
take.

- An `Allow` to such a driver is taken only when its trajectory's suit is
  the driver's (step 6), so a decision addressed to another suit's driver
  never runs in this suit. A take across assignments was already refused,
  since a suit becomes another trajectory's only after its trajectory ends.
- A take may still finish after its trajectory closes. Once the driver's
  suit is a later trajectory's suit, nothing more extends it: `refused
  trajectory-closed <id>`, or `mission-ended <id>`. A driver that found the
  take unfinished would otherwise run it again under the new assignment and
  report the new trajectory's files on the old one. Nor does the take keep
  the old trajectory's `driver-reads:` grant open any longer.

A driver the line leaves off keeps the rules above, so a deploy whose
drivers work in suits checks its table names them all. Under a `one-user:`
line every trajectory shares the one suit, so the second rule is off; the
first still holds.

After a take, only its user writes on the chain, from its live driver
process: steps 7 and 8 again, so a second life of the unit can finish a
dead life's take but never write over a live one's. A closed trajectory
refuses no outcome of a take, unless the driver's suit is now a later
trajectory's (see `suit-driver:` above). Once no `driver:` line gives the
user the driver any more, the user is `refused not-a-user-of-the-driver`,
and the flight director's user may end the take instead. A take its driver
may no longer extend because its suit is a later trajectory's stays
unended: on a closed trajectory, that is its record. Lost bytes that keep
it from being known whether the suit is a later one's hold the take until
they heal. Anyone else is `refused
not-owner`.

`driver-version-expected` is two lines, `driver <name>` and
`version <sha>-<digest>` (`DriverVersionExpectedBody`), from whoever the
table lets send it: `refused driver-version-expected-body` otherwise. The
latest one for a driver, in the log's order, holds. It is a root or
follows another `driver-version-expected` naming the same driver, and
nothing else: `refused kind-may-not-follow` otherwise. So it is never on a
trajectory's or a decision's chain, where a driver's user could write it,
each driver's versions are a chain of their own, and a version can be expected again after
another: the same two lines after a different previous are a new entry, so
rolling back from B to A is not refused `duplicate`. Chain a driver's
versions one after another, naming the latest as previous, and two
deploys racing are told `not-tip`, as on any chain. Two racing to write a
driver's first version both land as roots; the later holds, and the next
version follows it. This writes one that
way, run as the user the table lets send the kind, who also needs a
`reads:` line for it:

    dart run is_logbook:append_driver_version_expected \
      --read-socket=PATH --write-socket=PATH \
      --driver=web --version=<40 hex>-<12 hex>

It reads the driver's versions, writes after the newest (writing nothing
when the newest is this version already) and prints `ok <entry>`. It
exits 64 on a bad argument, 65 when the logbook refused it, could not
be read, or other versions got in first every time it tried, and 75 when no answer said whether it is in; running it again
settles a 75.

The pidfds live in memory, so after a restart a user's first take or write
on a taken chain makes its process the live one. The kernel reader needs
Linux 6.5 or later (`SO_PEERPIDFD`). Anywhere else nothing reads as in a
unit, so every take is refused `not-in-the-driver-unit`.

Who owns what is read back from the logbook on every start, so a restart
refuses exactly what the service refused before it. Each attached chain is
judged by the `attaching:` line of the table in force when it was added,
which the `started` entry before it holds.

A test can start the service with users this machine does not have, by
passing `LogbookService.start` a `uidOf` that maps names to uids. That
replaces looking a name up, not being that user: the service still compares
the uid of whoever is on the other end of the socket with the loop user's,
and no process can choose its own. So a test that writes past a
`users-assigned-to-trajectory` maps the loop user to its own uid; the suit,
which never writes, can be any number:

    final uids = {'loop-1': UserId.parse(myUid)!, 'suit-1': UserId.parse(5001)!};
    LogbookService.start(logbook, table, socket, uidOf: (user) => uids[user]);

Who is on the other end of the socket is read by
[`is_unix_socket_user_check`](https://pub.dev/packages/is_unix_socket_user_check)'s
`SocketUserReader`, from the kernel's `SO_PEERCRED` (Linux) or
`LOCAL_PEERCRED` (macOS). A user it cannot name is refused. Users are
`UserId`s, which cannot be 65534 (the overflow uid a user unmapped in the
service's user namespace reads as), `nobody` or `(uid_t)-1`, so a sender
table or a `users-assigned-to-trajectory` naming one is refused rather than
letting in every unmapped user. A test can pass `LogbookService.start` a
`socketUserReader` that fakes the socket read, to be any user.

Given `LOGBOOK_READ_SOCKET`, it also listens for readers there, who can only
read. The logbook publishes each entry it keeps, and a reader subscribes to
it. A reader sends one line:

- `subscribe <kinds> from <entry>`: every entry of those kinds (`*`, or
  names joined by commas) after `<entry>` (`start` for the logbook's start),
  then each new one as it is added, while the reader stays connected. Each
  comes as `entry <id> <kind> <previous> <length> <trajectory>`, a newline, and exactly
  `<length>` bytes as recorded, which need not end in a newline; their
  sha256 is `<id>`, so a reader checks every one. Between the
  backlog and the first new entry comes one line, `caught-up <head>`: the
  last entry of any kind the reader may see when the backlog ended, or
  `start`, which is also a place to subscribe from next time. Entries go out about 64 KiB
  at a time, the next batch only once the reader has taken the last, so a
  reader that stops reading holds one batch in the service, and catches up
  from where it stopped once it reads again.
  `<trajectory>` is the trajectory that owns the entry's chain, or `-` for
  none. A chain is a trajectory's when it starts at that trajectory's
  `users-assigned-to-trajectory`, at a root of an attaching kind whose
  parent is on one, or at a `flight-director-decision-on-action` on an entry of
  one. So a reader learns which trajectory an entry is on without walking
  `previous` links, and needs only the kinds it uses: a decision and the
  outcome after it carry the proposal's trajectory. An entry that names its
  trajectory only in its contents (an admission) has `-`. When the subscription is one the service records
  (below) and the record cannot be written, it is answered `failed <why>`
  instead, and closed. It ends with
  `failed unreadable <entry> missing` or `corrupt` when an entry it is owed
  lost its bytes since the service read them, and `failed <why>` when they
  could not be read: never with that entry skipped. (An entry whose bytes
  were already lost when the service last read the logbook back, at its
  start or after another process added to it, has no kind the service
  knows, so a subscription passes it and only `get` and `tip` reach it, as
  above.)
- `tip <entry>`: answered `tip <id>`, the last entry on that entry's chain
  the reader may see (below), which for a reader that sees the whole chain
  is its tip. An entry the reader may see that is in no chain (one written
  without a header, or one that could not join the chain its header names)
  has no tip: it is answered `nochain <entry>`, which is not a refusal.
- `get <entry>`: that entry, as `subscribe` sends it, with one more word
  after the trajectory: the 96 bytes that record it, in hex, whose bytes 64–95
  are `<entry>`, for a reader that also checks the logbook's chain. They
  name the entry before this one in the whole logbook, so a reader whose
  `reads:` line is not `*` gets `-` instead. The
  bytes prove themselves: their sha256 is `<entry>`. An entry written
  without a header comes with `-` for
  its kind and its previous. Otherwise one line: `none <entry>` when the logbook
  holds no such entry, `unreadable <entry> missing` or `corrupt` when it
  does but its bytes are gone or changed, or `failed <why>` when they could
  not be read.

`<id>` is the id `ok` answered when the entry was written. A reader keeps
its side of the connection open until the answer has come: the service
closes it after `tip` and `get`.

### Who may read

The service reads the reader's user from the socket, as it does a
sender's, and a user the kernel cannot name is refused
(`refused user unknown: <why>`). A user may see an entry when a `reads:`
line in the sender table gives it the entry's kind. Any kind the logbook
holds can be given, `started` among them; `*` alone gives every kind, and
lets `get` and `tip` reach entries with no header or whose bytes are lost,
which `subscribe` never sends (`tip` of an entry with no header says
`nochain`):

    reads: flight-director event-admitted-to-mission users-assigned-to-trajectory
    reads: backup *

A user no `reads:` or `driver:` line names reads nothing, whatever
trajectory it is the loop user or suit of. Several `reads:` lines for one
user add up, and add to what a `driver:` line gives it (see Drivers).

An entry a user may not see is answered as one the logbook does not hold:
`get` says `none`, `tip` and `subscribe … from` say `refused unknown`, and
`caught-up` and `tip` name the last entry it may see, so an entry it may
not see changes nothing it is told. A subscription naming a kind the
user's `reads:` lines do not give it is refused whole
(`refused not-granted <kind>`, or `not-granted *`), never quietly sent
less than it asked for.

The rule is in one place. Everything the read socket says is written by
`lib/src/read_socket.dart`, a library that cannot reach the service's
entries, chains or order: it holds only the logbook as one reader may see
it (`LogAsReaderSeesIt`), whose few members each answer from the entries
that reader may see.

### Reads it records

The service writes two kinds of its own, which no sender table may name.
Each is a root, its body a JSON object naming the run's `started` entry:

- `read-accepted`, an accepted subscription: `user`, `kinds` (`*` or a
  list), `from` (`start` or an entry), and `count`. Subscriptions are
  counted per user since the service started, and recorded when the count
  reaches 1, 2, 4, 8 and so on, so a reader that resubscribes in a loop
  adds a few entries, not one per attempt. A subscription at any other
  count is accepted without a record; the record names the kinds and start
  of the subscription it records, not of those between. The count is kept
  per user alone, never per anything the reader names: a reader granted
  `*` may name any kind, and a count per kinds asked would let it add a
  record each time it named a new one. A subscription whose record cannot
  be written is refused and not counted, so the next one tries the same
  record again: none is accepted until its record is in. A record that
  cannot be kept adds nothing to the logbook, so failing storage does not
  grow it. A refusal is counted whether or not its record is written, since
  it grants nothing.
- `read-refused`, a refusal: `user` (null when the kernel named none),
  `refused` (`user-unknown`, `not-a-request`, `not-granted` with its
  `kind`, or `unknown`), and `count`. Refusals are counted per user and
  refusal since the service started, and recorded when the count reaches 1,
  2, 4, 8 and so on, so a reader refused in a loop adds about twenty
  entries a million attempts. An `unknown` is counted without its entry, so
  asking for many ids is one count. A `get` answered `none` counts as an
  `unknown` too: the reader cannot tell an entry it may not see from one
  the logbook does not hold, and the record does not either.

`get` and `tip` that are answered are not recorded, nor is each entry
sent: a subscription already says who reads what from where, and a record
per `get` could feed itself through a reader that `get`s what it is sent.

### The read socket's mode

After binding the read socket and before answering anyone on it, the
service refuses to start if users outside the socket's owner and group
may connect: connecting to a Unix socket takes write permission, so if
its mode gives others write. Binding also listens, so a connection can
arrive in that moment; it is closed unanswered. Setting the mode instead
would need `chmod` after the bind, with the socket open to others until it
runs: the mode has to be right when the socket is made. Under systemd, `UMask=0007` makes the socket
`770`. The check sees the mode, not which group the socket is in: that
stays the deploy's to check.

The write socket refuses an entry on a chain its sender may not extend
(`not-owner`, `mission-ended`, `trajectory-closed`) before it would name
that chain's tip, so `refused not-tip <id>` only ever names a tip the
sender could write after.

Rolling back to a release before 0.7 needs the `reads:` lines taken out of
the table too: an older release reads `reads:` as a user, finds none, and
does not start. The `started` entry holds the `reads:` lines with the rest of the
table, so the logbook shows who could read what, and when.

What this does not hide: an entry's previous, which is in its bytes, can
name an entry the reader may not see, and an entry whose bytes can be
guessed can be confirmed by hashing a guess. The write socket still names
tips and duplicates to senders. How long an answer takes is not hidden
either: `tip`, `caught-up` and a subscription step over the entries a
reader may not see one by one, so a reader timing them can estimate how
many there are, though never what they say. The mode check sees the mode
bits, not a POSIX ACL that lets others write.

### How fast it is

Each add writes its bytes, their folder and the entries file out to disk
one after another, and adds take turns, so one add's time bounds how many
the logbook takes a second, across every sender. A reader subscribed to
an entry's kind gets it as its add returns. This measures both, on a
logbook of its own in a temporary folder, as any user:

    dart run tool/latency_bench.dart [writers] [appends] [interval-ms]

It prints each write's round trip and the time from a write beginning to
a reader in another process getting it (median, p90, p99, max), and how
long a new subscription takes to catch up past those entries. It exits 1
when a write is not `Written` or an entry is missing or seen twice. On a
Mac (`F_FULLFSYNC`) one writer measured about 15 ms at the median and
23 ms at p99, and four writers at once about 60 ms at the median.

## What it imports

`dart:convert`, `dart:io`, `dart:isolate`, `dart:typed_data`,
[`is_logbook_vocabulary`](https://pub.dev/packages/is_logbook_vocabulary), which
holds the entry's bytes (`LogbookEntry`, `EntryHash`) and `Kind`, and
[`is_content_id`](https://pub.dev/packages/is_content_id), which holds
`ObjectId`, `FileSetId` and the sha256 every name is made with. Their code
is in the code hash, so a new version of either changes the hash. The
logbook re-exports neither: a program that names `ObjectId` or `Kind`
depends on and imports the package that defines it.

A program that only talks to the service should depend on
`is_logbook_vocabulary` (or
[`is_logbook_client`](https://pub.dev/packages/is_logbook_client)), not on
this package: depending on the writer lets it open the logbook's directory
and append past the service.

The service also imports
[`is_unix_socket_user_check`](https://pub.dev/packages/is_unix_socket_user_check),
which reads who is on the other end of its sockets. It decides who may
write and who may read, so its code is in the code hash too.

`bin/append_driver_version_expected.dart` talks to the service through
[`is_logbook_client`](https://pub.dev/packages/is_logbook_client), as any
sender does. It is in `bin/`, so neither it nor the client is in the code
hash: the service checks what it sends.
