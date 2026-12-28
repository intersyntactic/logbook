# Changelog

## Unreleased

- On is_logbook_vocabulary ^0.12.0, is_unix_socket_user_check ^0.6.0 and
  is_driver_version_check ^0.11.0.
- **A table line `attaches-as: <kind> <user>…`** lets those users, not the
  trajectory's loop user, write the kind as an attaching root. Under an
  `Allow` only the user whose take took it may, from its live driver
  process, until something follows the take; a driver's user may attach
  nowhere else. (https://github.com/intersyntactic/logbook/issues/74)
- **A driver may read what was admitted to its trajectory.** An `Allow`'s
  `reads` lines may list an `event-admitted-to-mission` to the `Allow`'s
  trajectory and the one entry its `event` names, and nothing that entry
  names. The driver's `driver-reads:` line must name each kind. The logbook
  now reads that kind's `event`, `startsTrajectory` and `trajectory`, and
  refuses one that says them badly: `event-admitted-to-mission-body`.
- **Live text: a model call's text so far, passed on and never recorded.** The
  driver that took the call sends `live <call> <length>` and the text on the
  write socket; the driver that took the call's live permission, an `Allow`
  with a `live-text` line whose proposal is the call's `Allow`, hears it with
  `listen <permission>` on the read socket. No sender table line changes.
- A table that names `event-admitted-to-mission` on an `attaching:` or
  `attaches-as:` line is refused, since its body cannot name a parent.
- **Every start adds a `kinds-each-user-may-send` entry** straight after its
  `started`, recording the kinds each user may send under that table by the
  uids the service found, so the flight director can check who may send its
  kinds against what is enforced. A lost one is kept again at the next
  start while the table is unchanged, as `started` is. A reader whose
  `reads:` line lists kinds must add `kinds-each-user-may-send` to read it.

## 0.18.0

Breaking: is_logbook is now **is_logbook_service**, and the record it
writes is a package of its own,
[is_append_only_record](https://pub.dev/packages/is_append_only_record).
The bytes on disk are unchanged: a logbook 0.17.4 wrote opens and checks
intact.

- `Logbook` and `LogbookCheck` (`NoLogbook`) are `AppendOnlyRecord` and
  `RecordCheck` (`NoRecord`), in is_append_only_record, which has its own
  `RecordEntry` and `EntryHash`. Import `package:is_logbook_service/is_logbook_service.dart`
  for the service (it was `service.dart`) and `run_service.dart` as before.
- **`LogbookService.start` takes the record's folder** and opens the record
  itself: replace `start(Logbook.open(dir)!, …)` with `start(dir, …)`. It
  throws where `Logbook.open` threw or gave null, and a start that throws
  leaves the record closed, so a caller has nothing to close.
  `LogbookService.record` is what `LogbookService.logbook` was. To open the
  record without a service, use `LogbookService.openRecord(dir)`.
- The code hash covers `is_append_only_record` as well, so it changes with
  this release. A compiled build is given it in
  `-Dis_logbook_service.code=<hash>`, printed by
  `dart run is_logbook_service:code_hash`; `-Dis_logbook.code` is no longer
  read.
- Messages to stderr start `is_logbook_service:`.
- `ObjectNotKept`, deprecated since 0.8.0, is gone.

## 0.17.4

- **A hole that may have closed a trajectory now holds what could follow
  the close.** A lost `trajectory-closed` or `mission-ended` no longer lets
  a new attached chain land on a closed trajectory, or a closed trajectory
  be assigned.
  - A new attached chain is refused `hole <id>` while a hole follows the
    latest entry on its trajectory's chains: an entry accepted after a hole
    shows the hole was not that trajectory's close.
  - A `users-assigned-to-trajectory` is refused `hole <id>` while a hole
    follows the entry that started its trajectory or mission, or while any
    hole is in the logbook if it lacks either entry.

## 0.17.3

- **A `driver-version-expected` may be a root again after a driver's
  first.** A later root is no longer refused `kind-may-not-be-root`, nor a
  first one `hole` while a lost entry may be it. Two deploys racing to
  write a driver's first version both land as roots; the later in the
  log's order holds. `append_driver_version_expected` no longer reads
  again on `kind-may-not-be-root`, and when other versions keep getting in
  first it exits 65, not 75.

## 0.17.2

- **A `suit-driver: <driver>=<suit> …` sender-table line**, naming the suit
  each driver works in. A table without the line behaves as 0.17.1's.
  - An `Allow` to such a driver is taken only when its trajectory's suit
    is the driver's (`refused not-owner` otherwise).
  - A take may still finish after its trajectory closes, until the
    driver's suit is a later trajectory's suit. Then nothing more from the
    driver extends it (`refused trajectory-closed <id>` or
    `mission-ended <id>`), it no longer keeps that trajectory's
    `driver-reads:` grant open. The take stays unended. When the
    trajectory is in lost bytes, so whether its suit is a later one's
    cannot be known, the hole holds the take until it heals.
  - With any such line, a table that lets a second user send
    `users-assigned-to-trajectory` is refused at start.

## 0.17.1

- **On checked_json ^0.7.6**, which refuses an object of more than 512
  keys before building any map, so a body of colliding keys cannot make
  one decode take minutes. The logbook's code is unchanged; the code hash
  covers `checked_json`'s `lib/`, so it changes.

## 0.17.0

- **Breaking: the flight director's decision is
  `flight-director-decision-on-action`**, on is_logbook_vocabulary ^0.11.0,
  with is_driver_version_check ^0.10.0, is_unix_socket_user_check ^0.5.0
  and is_logbook_client ^0.16.0, which moved with it.
  `airlock-decision-on-action` is now an ordinary kind, with none of a
  decision's rules: a sender table that still names it opens, and the
  logbook treats what it lets that user write as ordinary entries. A
  deploy that checks its table against `is_logbook:ownership_kinds`, which
  prints the new name, catches the old one.
- **The JSON bodies the logbook reads go through checked_json**:
  `users-assigned-to-trajectory`, `users-assigned-uids`,
  `trajectory-closed` and `mission-ended`. A body that names a key twice
  is now refused, where `jsonDecode` kept the last value, and so is one
  with an integer past 2^53. A `users-assigned-*` body with a lone
  surrogate or noncharacter is refused too; in a `trajectory-closed` or
  `mission-ended` body, whose other fields are the docking station's, it
  becomes U+FFFD and the close still lands.
- **The code hash covers `checked_json`'s `lib/`**, since the service now
  runs it, so it changes, and the README's command names it.

## 0.16.0

- **Breaking: on is_logbook_vocabulary ^0.10.0**, the new name of
  is_logbook_format, with is_driver_version_check ^0.9.0,
  is_unix_socket_user_check ^0.4.0 and is_logbook_client ^0.15.0, which
  moved with it. The code is the same; its types are now
  is_logbook_vocabulary's, so a program that passes them to the logbook
  imports them from there. The code hash covers `is_logbook_vocabulary`'s
  `lib/` where it covered `is_logbook_format`'s, so it changes, and the
  README's command names the new package.

## 0.15.0

- **A run names its code one of two ways.** A compiled build (an exe or
  AOT snapshot) takes the define it was built with; every other run
  measures the source its packages resolve to. 0.14.0's classification
  of a run by what its script holds (jit snapshots, kernel files and
  lists, bytecode, unreadable scripts) and its measure-once cache are
  gone: the logbook runs as a compiled exe wherever it's deployed, so
  none of them was reached outside development.
- **A package's tests no longer need `compilers: [source]`.** `dart test`'s
  kernel run measures the source again, as it did before 0.14.0. A
  `dart_test.yaml` that sets it still works.
- A `.dart` file that can't be read still makes `measuredCodeHash` null
  rather than throwing.

## 0.14.0

- **Breaking: a package's tests open a logbook only with `compilers:
  [source]`.** `dart test` runs tests from a kernel file unless its
  compiler is `source`, and a kernel file is now a build, which takes the
  define. Put `compilers: [source]` in `dart_test.yaml`, as this package
  now does, in any package whose tests open a logbook or call `codeHash`.
- **A jit snapshot names its code only by the hash it was built with.**
  `codeHash` measured the source on disk in every run that wasn't
  ahead-of-time, and a `dart compile jit-snapshot` build isn't. So a jit
  snapshot beside its package's source named itself after that source,
  whatever it was built from, and one given its define but away from the
  source didn't open. Now a run measures only when its script is Dart
  source, decided by what the script holds, not its name: UTF-8, which a
  snapshot or kernel file never is, and not starting with a kernel list's
  (`#@dill`) or bytecode file's (`3CBD`) magic, which are text. So a snapshot named `.dart` takes
  the define, and a source script with no extension, such as a shebang
  tool, still measures. Every build takes the define and without it
  doesn't open; a kernel build already did.
- **A run whose script can't be read, or isn't a file, doesn't open.**
  Such a run counted as a build, so a define given to a run from source
  whose script was deleted after it started was taken without being
  checked. Now `codeHash` gives null and `Logbook.open` returns null. A
  define that isn't a code hash still throws, whatever the run.
- **How a run is classified is read once per isolate, and kept.** A script
  changed or deleted after the first `codeHash`, by a deploy or a checkout,
  no longer changes the answer, so a logbook that opened once still opens.
- **A run from source names the code as it first measured it.** Each later
  `codeHash` in the isolate gives that hash, so a logbook reopened after a
  checkout doesn't name the checked-out code while the old code runs. An
  isolate started with `Isolate.spawn` measures again.
- **A `.dart` file that can't be read makes `measuredCodeHash` null**
  rather than throwing.
- **Breaking: on is_logbook_format ^0.9.0, is_logbook_client ^0.14.0,
  is_driver_version_check ^0.8.0 and is_unix_socket_user_check ^0.3.0.**
  A kind only the service writes (`started`, `users-assigned-uids`,
  `read-accepted`, `read-refused`) is now a different type from a kind a
  sender may write, so the sender table's granted kinds and
  `appendDriverVersionExpected`'s `send` take a `SenderWritableKind`, and a
  table naming one of the four says `only the service writes <kind>`.
  `UserId` comes from is_logbook_format, and the users an assignment and
  a `one-user:` line name are held as a `UserName`.

## 0.13.0

- **Breaking: `driver-reads:` reaches only what an `Allow` lists.** An
  `Allow` names each entry its driver may `get` in a `reads <id>` line,
  and a `driver-reads:` kind is reached only through those. An `Allow` that
  lists nothing grants nothing, so requests allowed to another driver, and
  requests never allowed, stay out of reach. Until now every entry of
  those kinds on a trajectory with any `Allow` to the driver was reached.
- An `Allow` listing an entry the logbook doesn't hold is refused
  `unknown`, one whose bytes are lost `hole`, and one on another
  trajectory, a decision's or the service's chain, or none
  `reads-not-on-trajectory`.
- An `Allow`'s head ends with an empty line, as is_logbook_format 0.6.0
  writes it, so the airlock's own lines never read back as head lines.
  An older logbook's decisions have no such line and don't read back as
  decisions, so 0.13.0 starts a fresh logbook.
- Depends on is_logbook_format ^0.6.0, is_logbook_client ^0.13.0 and
  is_driver_version_check ^0.6.0. Its take and expected-version body
  parsers now share one two-line reader, and accept and refuse the same
  bodies as before. Its `lib/` is in the code hash.

## 0.12.0

- **Takes.** A `take` is the first extension of an `Allow`, from a user of
  its driver, and hands the decision's chain to that user. It is refused
  `kind-may-not-be-root` or `kind-may-not-follow` anywhere else,
  `not-a-user-of-the-driver`, `not-tip` (before anything about its body),
  `take-body`, `take-user-not-sender`, `expired` (by the logbook's clock,
  before any `hole`), `trajectory-closed` or `mission-ended`,
  `not-in-the-driver-unit`, `taking-driver-process-alive` and
  `wrong-version`.
- **`bin/append_driver_version_expected.dart`** writes a driver's
  expected version after its newest, so a rollback lands, and writes
  nothing when the newest is that version already. It reads again on
  `not-tip` or `kind-may-not-be-root`, and exits 75 when other versions
  kept getting in first. is_logbook now depends
  on is_logbook_client for it, outside the code hash.
- **The unit check.** Takes, writes on a taken chain and a driver's users'
  reads are accepted only from a process in the unit the user's `driver:`
  line names, read from the kernel through `SO_PEERPIDFD`. The service
  holds a pidfd for each driver user's live driver process, and no other
  process of that user writes for it while that one is alive.
- **Owner after a take.** Only the taking user's live driver process
  extends a taken chain. Once the user leaves the driver, the airlock's
  user may end the take instead.
- **`not-yet`.** The airlock's first extension of an untaken `Allow` is
  accepted only once the trajectory is closed, its mission ended, or the
  logbook's clock is past `valid-until`.
- **`driver-version-expected`** is read: a body that isn't one is refused
  `driver-version-expected-body`, one that follows anything but another
  `driver-version-expected` naming the same driver `kind-may-not-follow`,
  so each driver's versions are a chain of their own, and the latest for a
  driver is the version its takes must run. Only a driver's first is a
  root: a later root is refused `kind-may-not-be-root`, and a first one
  `hole` while a lost entry may be it. A hole after the latest readable
  one may be a later one, so a take is refused `hole` until it heals.
- **A hole after a trajectory's start ends its `driver-reads:` grant**
  until it heals: the hole may be the trajectory's close, its mission's
  end, or what followed a take.
- **`driver-reads:` outlives close** while a take of an `Allow` to the
  driver on that trajectory has nothing after it.
- `take` and `driver-version-expected` are ownership kinds, and no
  `extends:`, `once:` or `driver-reads:` line may name either.
- `LogbookService.start` takes `readDriverProcess` (the kernel's reader by
  default) and `now` (the system clock by default). A reading that finds
  nothing is a `DriverProcessUnread` with a `DriverProcessUnreadReason`;
  a running process whose cgroup can't be read is `cgroupUnreadable`, not
  `notInAVersionSlice`.
- **Breaking: a `driver:` line's unit is is_driver_version_check's
  `UnitName`**: lower-case letters, digits and `-`, an optional
  `@<instance>`, then `.service`. A table naming a unit outside it (upper
  case, `_`, `:` or `.` in the name) is refused. A process's unit is read
  only from a version slice directly under `system.slice` or
  `intersyntactic.slice`.
- Depends on is_logbook_format ^0.5.2 and is_driver_version_check ^0.5.0.
- **The code hash covers `is_driver_version_check`'s `lib/`**, which now
  decides, like `is_unix_socket_user_check`, who the service lets write.
- `LogbookService.close()` ends every write connection it is still
  reading, unanswered, so none is answered from a closed logbook.

## 0.11.0

- **`driver: <driver> <user>=<unit> …`.** Names a driver's users and the
  systemd unit each runs in. A user serves one driver, in one unit, and a
  unit runs one user: a table naming either twice is refused, as is a
  bare template (`file-driver@.service`). Whether a sender runs in its
  unit is not yet checked.
- **Who may speak for a driver.** A `driver-process-serving` or
  `driver-process-stopped` whose body has no whole `driver <name>` first
  line is refused `driver-line`, and one from a user the `driver:` lines
  don't give that driver is refused `not-a-user-of-the-driver`.
- **A driver's users read its decision chains.** They may subscribe to,
  `get` and `tip` each `Allow` whose head names their driver, and what
  extends its chain, and nothing on another driver's. A deny is no
  driver's.
- **`driver-reads: <driver> <kinds>`.** That driver's users may `get`
  entries of those kinds on a chain an open trajectory owns, once an
  `Allow` to the driver is on that trajectory, until it is closed or its
  mission ended. `get` only: a subscription for those kinds is refused
  `not-granted`. A line may not name `take`, a kind the service places or
  one that closes or assigns a trajectory, nor a driver no `driver:` line
  names.

## 0.10.0

- **Breaking: `extends: <kind> <previous kinds>`, refused by default.** An
  entry naming a previous entry on a chain no trajectory owns is refused
  `kind-may-not-follow` unless a line lets its kind follow
  that entry's kind. A kind with no line may not extend such a chain at all,
  so every kind that does, the docking station's closing kinds among them,
  needs a line; the service's own `started` chain is closed the same way.
  `-` among the kinds lets the kind be a root; a kind a line names without
  `-` is refused `kind-may-not-be-root` as a root. A kind no line names may
  be a root freely. Several lines for a kind add up. Chains a trajectory
  owns, attached chains and decisions' chains are unchanged.
- **`once: <kinds>`.** The logbook holds one entry of each: other bytes of
  the kind are refused `once-kind-again`. While any entry is a hole,
  a `once:` kind with no entry yet is refused `hole <id>`, since the hole may
  be its first.
- A table naming `users-assigned-to-trajectory`, `users-assigned-uids`,
  `airlock-decision-on-action`, `outcome-of-proposed-action` or a read
  record anywhere on an `extends:` or `once:` line is refused, as is one
  naming `started` as a kind to follow. An attaching kind's root attaches
  whatever a line says of it.
- **Fixed: no sender extends a chain the service writes itself.** Before,
  any sender could extend the `started` chain; the service writes each
  `started` after the last whether or not it is still the tip, so the next
  restart's `started` was not linked on reload, and its sender table's
  `attaching:` kinds were never read back. The `started` chain, and the
  `users-assigned-uids` and read-record roots, now refuse every sender
  `not-owner`, whatever the table says.
- While a `started` entry is a hole, every `once:` kind with no entry yet
  waits on it; it heals at a start with the table it recorded.
- **Breaking: these rules hold from a logbook's first entry.** A deployment
  moving to them starts a fresh logbook, as 0.9.0's dispatch rules already
  do.
- Who owns a chain is one sealed type instead of three maps, and every
  write answer is built as is_logbook_format's `WriteAnswer`; no answer
  changed.
- **Breaking:** is_logbook_format ^0.5.0, where `driver-release-expected`
  is `driver-version-expected`, `wrong-release` is `wrong-version`, the
  dispatch marker kind is gone, `driver-pool-serving`/`-stopped` are
  `driver-process-serving`/`-stopped`, and an allowing decision's body
  names its driver on a `driver <name>` line (was `pool <name>`).
- **The code hash changes**: `6742ebd0105614619a2663768c81afd3d421dc0850d9993f3a79c4b3fce77636`.

## 0.9.0

- **Dispatch through the logbook, part 1: the decision chain.** An
  `airlock-decision-on-action` is a root that attaches by itself to the
  entry its body names (is_logbook_format's `DecisionBody`), joins that
  entry's trajectory, and is its only decision (`refused decided-again
  <entry>`), as is a decision on any entry of a decision chain. A decision
  is known by its own body, so losing the bytes of the entry it decides on
  never unregisters it. An `Allow` needs a trajectory and is refused after
  close; a deny is accepted on any entry and after close.
  Until a take, only a user the sender table lets send decisions extends a
  decision's chain, and close never freezes it. `outcome-of-proposed-action`
  extends a decision's chain and nothing else (`outcome-not-root` as a root
  or after any other entry). A deny may decide on an entry on no chain. A
  decision is refused `hole <id>` while a hole comes
  after the entry it decides on, or starts that entry's chain.
- **Breaking: these rules hold from a logbook's first entry.** A deployment
  that moves to them starts a fresh logbook; an older logbook's decisions
  and root outcomes would be refused if carried across.
- **A chain whose owner is unread answers `hole <id>`.** Its start is a
  hole, or it is an attached chain whose parent's chain's owner is unread.
  Attaching to it, extending it, or naming it as a decision's previous is
  refused `hole <id>` naming the lost entry; a decision's own chain is still
  extended by its owner, the sender table's. Before,
  an attached chain whose trajectory's bytes were lost read as unowned, so
  any sender of its kind could extend it, and an attached root on it was
  `parent-unowned`. New refusals: `decided-again <id>`,
  `decision-body`, `decision-not-root`, `outcome-not-root`.
- **Breaking:** `OwnershipKind` gains `decisionOnAction`, so
  `bin/ownership_kinds` prints one more kind and a sender table listing it
  on an `attaching:` line is refused.
- A reader's trajectory word for a decision, and for the outcomes after it,
  is the trajectory of the entry it decides on, not `-`.
- Takes, the read allow-list and `not-yet` come in later parts.
- **The code hash changes**: `06ba705d2874dc0640ff6060181c5a0ec466109aba1194f470334d48dcab2ed1`.

## 0.8.2

- Moves is_logbook_format to `^0.3.0`, so programs and tests that resolve
  is_logbook beside is_logbook_client 0.10.0 or is_airlock_api 0.31.0 get
  one version of it. Nothing the service does changes: 0.3.0 adds two kinds
  (`driver-pool-serving`, `driver-pool-stopped`), `DriverPoolHeadedBody`
  and two refusal words (`pool-body`, `not-pool-member`). This service sends
  neither word and treats both kinds as plain kinds, which the sender table
  alone allows. `entry.dart`, `Kind.parse` and `Kind.read` are unchanged.
- **The code hash changes**, since it covers is_logbook_format's `lib/`:
  `bbbd3e99245eab97726f87c695957dd864a8f4b46495e946a16e060de7c1e0dc`.

## 0.8.1

- Moves is_logbook_format to `^0.2.3`, so a deployment can resolve the
  service and is_logbook_client 0.9.0 to one version of it. Nothing the
  service does changes: 0.2.3 only adds kinds and types (`entry.dart` is
  unchanged, `Kind.parse` and `Kind.read` are unchanged), and every answer
  the write socket sends parses with 0.2.3's `WriteAnswer` into its own case.
- **The code hash changes**, since it covers is_logbook_format's `lib/`:
  `ffb54c338b4253567f0082029231a979368aa9fd3352210773b3d52de70ae65e`.

## 0.8.0

- **Breaking: `Logbook.open` opens only a folder that is already there.**
  It throws a `FileSystemException` naming the folder when it is not, and
  never makes it. Make the folder, and write its parent out to disk, before
  the first open (the service's deployment, or the caller). Only the folder
  holding the logbook's folder can say its name, and that folder isn't the
  logbook's: it may belong to someone else, or be one the logbook's user can
  enter but not read. Inside it, opening makes `objects/` and all 256
  `objects/<2>/` folders, and writes `objects/` and the logbook's folder out
  on every open, so no add ever makes a folder, and writes out `entries`,
  so every entry an earlier process left is on disk before this one adds
  or answers anything.
- **`add` keeps the bytes before it adds their entry, and writes both out
  to disk.** The object's file is flushed through the handle that wrote it
  (where Linux reports a write error), written out, renamed into its
  folder, and the folder written out. Then the entry is added, flushed and
  written out before `add` returns. Bytes already there (copied in, say)
  are written out too, since they're not known to be on disk. An add cut off
  by a crash or a power cut leaves at most bytes no entry names, which
  nothing reads, never an entry whose bytes are missing. Before, the entry
  went in first, so a failed add or a power cut could leave a hole.
- **A failed `add` throws the `FileSystemException` that stopped it, and
  adds nothing**: an entry written but not written out is taken back off,
  and the shorter file written out, before the exception leaves. So adding
  again records the bytes once, and the service never acknowledges, as a
  duplicate, an entry that isn't on disk. A take-back that fails too closes
  the logbook and throws a `StateError`, which the service doesn't catch,
  so it stops and is started again, and opening writes `entries` out first.
  Only that, or a process killed between writing an entry and taking it
  back, leaves one in that no add answered for, and its bytes are on disk.
  A temporary file whose write fails is removed. `ObjectNotKept` is no longer thrown and
  is deprecated.
- Writing out goes through the C library (`dart:ffi`, no new package):
  `fsync` on Linux, `F_FULLFSYNC` on macOS, where `fsync` stops at the
  drive's cache. A macOS file system that can't do `F_FULLFSYNC` fails
  rather than doing less. `Logbook.open` takes `syncToDisk`, which does this
  by default, and which the package exports, so a program writing its own
  files can write them out the same way. Other systems throw
  `UnsupportedError` when a logbook opens.
  The errno a failed write-out names is read in an FFI call of its own, so
  it can name the wrong cause; that it failed is always right.
- In the service, a read record that can't be kept now adds nothing, so
  failing storage no longer grows the logbook with holes. The service
  reports, in one line, a logbook folder that isn't there, one this process
  has claimed, or a system it can't write out on, and exits.
- Cost: three write-outs per add, about 9 ms on macOS. Not yet proven by
  pulling the plug: see issue 13.
- **The code hash changes**: `7fee1c9998cadf3a92df20ffd0e841736b5da6da7b1a2af9503b63a8ea59399d`.

## 0.7.2

- **Accepted subscriptions are counted**, as refusals are: per user,
  recorded at counts 1, 2, 4, 8 and so on. A reader that resubscribes in a
  loop used to add one `read-accepted` entry per attempt. The count is
  never kept per anything the reader names, so a `*` reader naming new
  kinds adds no records. A subscription whose record fails is refused and
  not counted, so none is accepted until its record is in; while storage
  fails, each such try leaves a hole, as every accepted subscription did
  before. Refusals are counted whether or not their record is written, as
  before, so they still write only at 1, 2, 4, 8 while storage fails.
- **Wire change in `read-accepted`:** its `subscription` field is now
  `count`, the user's count rather than the run's. A reader of these
  records that reads `subscription` finds it gone. A `*` reader's
  `caught-up` names its own subscription's record only when that
  subscription was one recorded (0.7.0 said it always did).
- **Wire change on the read socket: `tip` can answer `nochain <entry>`.**
  An entry the reader may see that is in no chain has no tip: one with no
  header (which only a `*` reader sees), or one with a kind whose previous
  entry was not a tip when the service read it back (which any reader of
  that kind sees). `tip` used to say `refused unknown` for both, and count
  it as a refusal. An entry the logbook does not hold is still
  `refused unknown`, to every reader. **Deploy order:** move every reader
  to an `is_logbook_client` that knows `nochain`, then deploy this
  service; an older client reports the new answer as a broken read.
- Every answer line that can carry text from elsewhere (an OS error, a
  user-reading failure) is kept to one line where the socket writes it, so
  that text cannot add a line to the protocol. The lines that carry only
  ids, kinds and lengths (`entry`, `caught-up`, `get`'s first line) are
  written as they are.
- A start that fails after binding a socket (its read socket's mode, or a
  logbook that cannot be read back) releases both listeners first, then
  removes their files; a file it cannot remove is left for the next start
  to replace, and the error that stopped the start is the one thrown. One
  cleanup covers every failure after the first bind.
- **The code hash changes**: `ee04e2a5f26fc9c9472d83c84a0cded796fff67cc1531a6ee497d3688f529c8d`.

## 0.7.1

- **A `one-user: <user>` line in the sender table**, for a box one person
  runs as one user (all as root, where no `loop-N` or `suit-N` users can be
  made). With it, every trajectory's loop user and suit must be that user
  (`refused not-one-user <user>` otherwise), and those trajectories may
  all share it. A trajectory still open from before the line keeps its
  users to itself (`in-use`) until it closes. Ownership and closing are
  unchanged. Without the line, nothing changes. Every `started` entry
  records the line with the rest of the table.
- Rolling back to 0.7.0 needs the `one-user:` line taken out: 0.7.0 reads it
  as a user, finds none, and does not start.
- **The code hash changes**: `bba3dae0e00835ea2cf02a0c3d88cf612f4cd0f9cbd1c08dfd54478becd2b64d`.

## 0.7.0

- **The read socket checks who is reading.** It reads the reader's user from
  the kernel, as the write socket does, and sends only the kinds a new
  `reads: <user> <kinds>` line in the sender table gives it (`*` for every
  kind). Breaking: a reader no `reads:` line names reads nothing, and a
  subscription naming a kind not given is refused whole
  (`refused not-granted <kind>`), so every reader of a 0.6 logbook needs a
  `reads:` line before this one is deployed.
- An entry the reader may not see is answered as one not held: `get` says
  `none`, `tip` and `subscribe … from` say `refused unknown`. `caught-up`
  and `tip` name the last entry the reader may see, not the logbook's head
  or the chain's tip, so an entry it may not see changes nothing it is told.
- `get` sends the 96 bytes that record an entry only to a reader whose
  `reads:` line is `*`, and `-` to any other: they name the entry before it
  in the whole logbook.
- A user the kernel cannot name is refused on the read socket
  (`refused user unknown: <why>`).
- **Reads are recorded**, in two kinds the service writes and no sender
  table may name: `read-accepted`, one per accepted subscription, and
  `read-refused`, counted per user and refusal and written at counts 1, 2,
  4, 8 and so on. A reader of every kind now sees these, and its
  `caught-up` names its own subscription's record.
- **The service refuses to start if its read socket gives others write**,
  which on Linux is what connecting takes.
- Everything the read socket says is written by its own library, which
  reaches the logbook only through one reader's view of it.
- The write socket refuses an entry on a trajectory's chain its sender may
  not extend before naming that chain's tip, where it used to answer
  `refused not-tip <tip>` first. A sender that does not own a chain is
  told `not-owner` even when the chain's mission ended or its trajectory
  closed: only its owner is told `mission-ended <id>` or
  `trajectory-closed <id>`.
- A subscription never skips an entry it is owed: one whose bytes went
  missing or corrupt since the service read them ends it with
  `failed unreadable <id> missing|corrupt`, and one that cannot be read
  with `failed <why>`. Before, the first two were skipped silently and the
  third stopped the service.
- A start removes an old socket file only when connecting to it is
  refused. Any other failure (permission denied) stops the start instead,
  since the file may belong to a live service.
- A read request over 4096 bytes is refused without being parsed.
- Rolling back to 0.6 needs the `reads:` lines taken out of the table: 0.6
  does not start with them.
- **Deploy order: readers first.** Two answers are new to readers: `get`
  ends with `-` instead of the 96 bytes for a reader whose `reads:` line is
  not `*`, and a subscription can end with `failed unreadable <id>
  missing|corrupt` or `failed <why>`. An `is_logbook_client` that predates
  0.7.0 reports both as a broken read. So: release a client that reads
  both, move every reader to it, then deploy this service (with the
  `reads:` lines).
- **Breaking: no more re-exports.** `is_logbook.dart` no longer exports
  `is_logbook_format`, and `service.dart` no longer exports `Kind`,
  `SocketUserReader` or `UserId`. A program that names a type imports the
  package that defines it: `is_content_id` for `ObjectId`, `FileSetId` and
  `Sha256Name`, `is_logbook_format` for `Kind`, `LogbookEntry` and
  `EntryHash`, `is_unix_socket_user_check` for `UserId` and
  `SocketUserReader`.
- Depends on `is_logbook_format` ^0.2.0.
- **The code hash changes**:
  `0138db695608d67eddbec4f4c816cdfde7fdaf01b373f27928d41c5f23bec2be`.

## 0.6.2

- **The code-hash rule is public**, so a program that names its own code
  the way the logbook does can use the rule instead of copying it.
  `package:is_logbook/code_hash.dart`, exported by `is_logbook.dart`, has:
  - `CodeFolder`, a folder whose `.dart` files a hash covers.
    `CodeFolder.lib(package)` lists each path as `<package>/<path under
    lib>`, the way the logbook's own hash does. `CodeFolder.under(package,
    folder)` lists each path as `<package>/<folder>/<path>`, for example
    `bin` and `lib` side by side. Each throws `ArgumentError` for a name
    that isn't a package name or a relative folder.
  - `codeHash(folders:, define:, built:)`, the 0.6.1 rule. A compiled build
    gets the define's hash, or null without one, and never reads source. A
    run from source gets the measured hash, or null when it can't be
    measured, and throws `StateError` for a define that doesn't match.
    `built` is the define's value, which the program reads itself with
    `const String.fromEnvironment(...)`, because only the program being
    compiled can read its defines.
  - `measuredCodeHash(folders)`, the hash of the source on disk now. It
    returns null, and never throws, when a package or folder isn't there.
- `Logbook.open` and `Logbook.ownHash` are built on these, and behave as
  in 0.6.1. The `StateError` for a define that doesn't match now names the
  define to build with (`-Dis_logbook.code=<hash>`) instead of the
  `is_logbook:code_hash` command.
- **The code hash changes**:
  `dea699ab59f1d2cb7300cf521d80f55b058b34b923f47d12820fc5f8574035c8`.

## 0.6.1

- **A compiled build names its code only by the hash it was compiled
  with.** At run time a compiled build resolves packages through whatever
  `.dart_tool/package_config.json` sits above the binary, so it used to
  hash source it was not necessarily compiled from. When that source had
  been deleted, for example by a pub-cache clean, `Logbook.open` threw a
  `PathNotFoundException` even though the build had
  `-Dis_logbook.code`. Now a compiled build opens with the define and
  never reads source. Without the define, a compiled build doesn't open,
  even when it sits beside its package's source. A run from source still
  measures its source and refuses a define that doesn't match.
- A run from source whose package folder is missing now gets null from
  `ownHash` instead of an exception.
- **The code hash changes**:
  `87358f1ce7ed6a1745e28de8db94d14212cd016bda4631dbf7c615a8a03c5336`.

## 0.6.0

- **Breaking: the service writes its own `users-assigned-uids` entry
  straight after each `users-assigned-to-trajectory` it accepts**,
  recording the two users' uids
  (https://github.com/intersyntactic/logbook/issues/27, finding 10). A
  restart takes the trajectory's users from it instead of looking the names
  up again, so renumbering or removing a unix user no longer changes who
  owns a trajectory. The entry is a root of its own, so the assignment
  stays its chain's tip, and senders change nothing. At each start, every
  open trajectory without one gets one: those assigned before 0.6.0, and
  any whose entry a crash lost (lost bytes are kept again, not added twice).
- **It's a fourth ownership kind.** `ownership_kinds` prints it, and a
  sender table that names it, or lists it as attaching, is refused, as
  `started` is. A reader subscribed to `*` sees these entries.
- **The code hash changes**:
  `f3adb1e730454b990ecedee2fa0903710daaed176d6992fd0bf88c99f424fd57`.

## 0.5.2

- **`dart run is_logbook:ownership_kinds` prints the kinds that decide chain
  ownership in this release**, one per line. A deploy can read them from
  the source it's about to build instead of keeping its own copy. The
  service now decides ownership only through `OwnershipKind`, and a test
  checks that `lib/` names those kinds nowhere else, so the list it prints
  is the list the service acts on.
- **The code hash changes**:
  `227aebe08f5b51055ae491af640cebdba6ff26ce417774483b552344f176da14`.

## 0.5.1

- **One lost object no longer reopens closed missions and trajectories after
  a restart** (https://github.com/intersyntactic/logbook/issues/27, finding
  1). An entry whose bytes are missing or corrupt is now a hole. Entries
  that name it join a chain that starts at the hole, so a `mission-ended`
  or `trajectory-closed` after a hole still closes what it names. Before,
  every entry after the hole on its chain was dropped on restart.
- **A hole freezes every chain it might have extended**: the chain it
  starts, and every chain whose tip comes before it. Each one is refused
  `refused hole <id>`, so no chain can fork from a tip that a lost entry
  had already moved on from.
- **Sending a hole's bytes again heals it** (finding 2). The resend keeps
  the bytes, adds no entry, and is answered `ok <id>`, where it used to get
  `refused duplicate`. The service heals its own lost `started` entry at
  the next start if the sender table hasn't changed. `Logbook.keep` keeps
  bytes for an entry that already names them.
- **The code hash changes**:
  `a85ab1ae0c78a2fe868c9420a5bfa0c565a81a19b44a902bbe537222e89f3b28`.

## 0.5.0

- **Breaking: every entry line names the trajectory the entry is on.**
  `subscribe` sends `entry <id> <kind> <previous> <length> <trajectory>`,
  and `get` sends the same line with the 96 bytes after it: the trajectory
  that owns the entry's chain, or `-`. The service already knew it, to
  decide who may write. A reader no longer has to subscribe to every kind
  and walk `previous` links to find out, so it can ask for only the kinds
  it uses (https://github.com/intersyntactic/logbook/issues/31, step 1).
  `is_logbook_client` before the release that reads the sixth word refuses
  these lines, so every reader must move to it.
- **The code hash changes**:
  `b6c5841d50590bd1cdbbb38a6a161a86e3d25d7f09eca13c6ded1caa3d3119ae`.

## 0.4.4

- **A reader that stops reading no longer makes the service's memory grow.**
  Each subscriber is now a place in the logbook's order. The service sends
  the entries it wants about 64 KiB at a time, and the next batch only once
  the reader has taken the last (`flush()` has completed), so a stalled
  reader holds one batch, not every entry it is owed. Before, each entry
  was queued on every subscriber's socket as it was written, without limit
  (https://github.com/intersyntactic/logbook/issues/37).
- **A backlog no longer goes out in one burst.** `subscribe … from start`
  used to queue the whole backlog at once. The backlog and the live entries
  are now one walk through the order, paced the same way. What a reader
  receives is unchanged: the same entries, in the same order, with
  `caught-up <head>` between the backlog and the first new entry.
- **The code hash changes**:
  `91daed8d68635772940756a9434c66f3b2b3a44221323ef76590bc2de522bd22`.

## 0.4.3

- **Everything the service does is now in `lib/`, so the code hash covers
  it.** The new `package:is_logbook/run_service.dart` holds
  `runLogbookService(env, {out, err, stop})`, which returns the exit code
  (0, or `cannotStart`, 78), and `bin/service.dart` is one line that calls
  it and exits. Before, `bin/service.dart` read the settings, opened the
  logbook and handled the stop signals outside the hash, and it could have
  added any entry stamped with an approved hash.
- **The README says exactly what the hash covers**: the `lib/` folders,
  not `bin/`, the program around the library or the compiler.
- **The code hash changes**:
  `104d3dcad26b6134d6d996c2c411d228af56c65cbff2116c8009c7fd253b52f2`.

## 0.4.2

- **The service prints its code hash at start**, after the line saying
  where it writes and listens: `code <hash> approved` when the hash is a
  line of `approved`, or `code <hash> NOT approved` when it isn't. It is a
  warning, not a refusal, so a missing line never stops the writer. A
  deploy can now be checked against what the person approved from the
  start log alone.
- **A stop sent once the start lines are out closes the service
  cleanly.** It now watches SIGTERM and SIGINT before printing them; before,
  a signal in that gap killed it without closing the sockets.
- **The code hash is unchanged**:
  `f380b8822a153e102f8bef83d2dd4774c22d1b22e105e08471ea87aa179b9b58`.
  Only `bin/` changed, and the hash covers `lib/`.

## 0.4.1

- **Depends on `is_unix_socket_user_check` ^0.2.1**, which prints every
  reason a user could not be read on one line, folding any line break into
  a space. The service passes the reason on as it is, rather than folding
  `\r` and `\n` itself, so a refusal stays one line whatever line break the
  operating system's error holds. A program that depends on `is_logbook`
  now gets 0.2.1 or later.
- **The code hash changes**:
  `f380b8822a153e102f8bef83d2dd4774c22d1b22e105e08471ea87aa179b9b58`.

## 0.4.0

- **Depends on `is_unix_socket_user_check` ^0.2.0**, whose reader says why
  it could not name the user on the other end of a socket. A program that
  depends on `is_logbook` can now move to 0.2.0 too.
- **A write whose user the kernel did not name is refused with why**, on
  one line: `refused kind <kind> for user unknown: <why>`, for example
  `... unknown: the kernel reported the overflow uid 65534`. It used to end
  at `unknown`. It is still refused in every such case.
- A subscription holds its kinds as `Kind`s, read once when it is parsed.
- **The code hash changes**, because `is_unix_socket_user_check` is in it:
  `09064cbe199733ce67abd2ef97eeb8e1f2b421e00ceb0c9fd9423d728f93ad72`.

## 0.3.2

- **`pubspec.lock` is committed**, so the service a tag deploys is built
  from the same dependency versions every time (`dart pub get
  --enforce-lockfile`). No code changed, and the code hash is the same as
  0.3.1's: the lock is outside `lib/`, and it pins `is_content_id` 0.2.0,
  `is_logbook_format` 0.1.0 and `is_unix_socket_user_check` 0.1.0, the
  versions 0.3.1 is approved with. A package that depends on `is_logbook`
  still resolves its own versions; pub ignores a dependency's lock.

## 0.3.1

- **The format moved to
  [`is_logbook_format`](https://pub.dev/packages/is_logbook_format)**:
  `LogbookEntry`, `EntryHash` and `Kind`, unchanged. This package
  re-exports them where they were (`Kind` from `service.dart`, the rest
  from `is_logbook.dart`), so nothing that imports them changes. A program
  that only talks to the service, such as `is_logbook_client`, can now
  depend on the format without depending on the writer, which let it
  open the logbook's directory and append past the service.
- `Kind.read` names the rule the service wrote out twice: a recorded kind
  is `started` or one `Kind.parse` takes.
- **The code hash covers `is_logbook_format`**, which lays out every
  entry's bytes. The README's command hashes it too. The approved code
  hash changes with this release.

## 0.3.0

- **Breaking: users are `UserId`s**, from
  [`is_unix_socket_user_check`](https://pub.dev/packages/is_unix_socket_user_check),
  which the service library re-exports with `SocketUserReader`. `uidOf`
  returns `UserId?` and `SenderTable.allows` takes a `UserId`.
- **A sender table naming 65534, `nobody`, 4294967294 or 4294967295 is
  refused** (`FormatException` `no user ...`), as is a
  `users-assigned-to-trajectory` naming one (`refused no-user ...`). The
  kernel reports a user unmapped in the service's user namespace as 65534,
  so such a line used to let in every unmapped user.
- **Upgrading from 0.2.x: a trajectory whose loop user is 65534 or
  `nobody` can no longer be extended.** Its `users-assigned-to-trajectory`
  was accepted before, but the user is read back on every start and is
  now no user, so every entry on its chains is refused `not-owner`. That
  is the point: under 0.2.x every unmapped user could extend it. A suit
  of 65534 or `nobody` changes nothing, since only the loop user writes.
  Before upgrading, look for an assignment naming either.
- Who is on the other end of the socket is read by `SocketUserReader`,
  which `LogbookService.start` takes as `socketUserReader` (the running
  kernel's by default), so a test can fake any user.
- **The code hash covers `is_unix_socket_user_check`**, as it covers
  `is_content_id`: it decides who may write, so a new version of it
  changes the hash. The README's command hashes it too.
- The approved code hash changes with this release: `lib/` changed and
  the hash now covers a third package. Approve the new hash before
  running it.

## 0.2.2

- **`trajectory-closed`** (`Kind.trajectoryClosed`) closes one trajectory,
  as `mission-ended` closes a mission: its chain and every chain attached
  to it are refused from then on (`refused trajectory-closed <trajectory>`),
  and its users are free again. The service reads only the body's
  `trajectory` (`refused trajectory-closed-body` when it names none). It
  cannot attach. Closing twice changes nothing, and a restart reads it back.
- A trajectory can be closed before its users are assigned: its
  `users-assigned-to-trajectory` is then refused
  (`refused trajectory-closed <trajectory>`).
- **A `users-assigned-to-trajectory` for a mission already ended is
  refused** (`refused mission-ended <mission>`). It used to be accepted, so a
  loop could start in a closed mission and have every entry refused.
- The code hash changes: `lib/service.dart` changed.

## 0.2.1

- `LogbookService.start` takes `uidOf`, as `SenderTable.parse` does, with
  the real lookup as the default, so a test can start the service with users
  this machine does not have (`suit-1`, `loop-1`). Nothing on the wire
  changes.
- The code hash changes: `lib/service.dart` changed.

## 0.2.0

- **Breaking: the service speaks text ids.** An entry's id on the socket
  is the sha256 of the bytes sent, header and all (`ObjectId`), not the hash
  of the 96 bytes that chain the logbook. That covers `ok`,
  `refused not-tip`, a header's `previous`, an attached root's parent line,
  `get`, `tip`, `subscribe … from`, `caught-up`, and each subscribed
  entry's id. A sender can compute an id before sending, and a reader checks
  every subscribed entry by hashing its bytes. `get` still sends the 96
  bytes, whose bytes 64–95 are the id.
- **Breaking: `refused duplicate <id>`** for bytes the logbook already
  holds, checked before the tip, so a resend after a lost answer learns the
  entry got in. Two entries with the same kind, previous and body are one.
- **Each `started` names the last `started` as previous**, so no two starts
  are the same bytes.
- The 96-byte format and `is_logbook/1` are unchanged; a logbook written by
  0.1.0's service names 96-byte hashes in its headers, which 0.2.0 does not
  read as ids, so a live logbook starts empty again.
- The code hash changes: `lib/service.dart` changed.

## 0.1.0

The first release as is_logbook. Up to 0.9.0 this package was
[is_journal](https://pub.dev/packages/is_journal); its history is below.

- **Breaking: the package is is_logbook** (repository
  intersyntactic/logbook). The library is `package:is_logbook/is_logbook.dart`,
  the class `Logbook` (and `LogbookEntry`, `LogbookCheck`, `NoLogbook`,
  `LogbookService`), the executables `is_logbook:service` and
  `is_logbook:code_hash`, and the define a compiled build names its code
  with `is_logbook.code`.
- **Breaking: the format is `is_logbook/1`.** The first entry names the
  sha256 of `is_logbook/1` as the entry before it, so no logbook written by
  is_journal chains here. None is carried over: a logbook starts empty.
- **Breaking: the service reads `LOGBOOK_DIR`, `LOGBOOK_SOCKET`,
  `LOGBOOK_SENDERS` and `LOGBOOK_READ_SOCKET`**, and no longer the
  `JOURNAL_*` names. The README's example sockets are `logbook.sock`.
- The code hash changes: the package is named `is_logbook` in the hash's
  list, and `lib/` changed.
- **Breaking: a journey is now a mission, and a journey path a
  trajectory** (Nick, 17 Nov). The kinds are `users-assigned-to-trajectory`
  (was `users-assigned-to-journey-path`) and `mission-ended` (was
  `journey-ended`). The first one's body is exactly
  `{"trajectory","mission","loopUser","suit"}` (was `journeyPath`,
  `journey`), and the second's names its `mission` (was `journey`).
- Refusals renamed with them: an entry on an ended mission's chain is
  refused `mission-ended <mission>`, and a body that names no mission
  `mission-ended-body`. `users-assigned-again` now names the trajectory.
- No entry of the old kinds was ever written to a live logbook, and the
  readers don't accept the old names: each reader reads one version.
- Sender tables naming the old kinds must change in the same deploy.
- No kind is newly reserved: only `-` and `started` are refused by
  `Kind.parse`.

# Before the rename: is_journal

## 0.9.0

- **Breaking: two kinds renamed**, under the naming rulings (a name says
  literally what the thing is). `assigned` is now
  `users-assigned-to-journey-path`, and `ended` is now `journey-ended`.
  The old names are no longer special: a sender table may list them as
  ordinary kinds. No entry of either old kind was ever written to a live
  logbook, so nothing has to read them.
- Refusals renamed with them: `assigned-body`, `assigned-not-root` and
  `assigned-again` are now `users-assigned-body`,
  `users-assigned-not-root` and `users-assigned-again`; `ended-body` is
  `journey-ended-body`; and an entry on an ended journey's chain is
  refused `journey-ended <journey>`, not `closed <journey>` (a closed
  thing can be reopened; an ended journey can't).
- Sender tables naming the old kinds must change in the same deploy.
- No kind is newly reserved: only `-` and `started` are refused by
  `Kind.parse`, as in 0.8.0.
- The code hash changes: `lib/` changed.

## 0.8.0

- **Chain ownership.** An `assigned` entry starts a journey path's chain,
  and only the user it names as `loopUser` may extend that chain. An
  `ended` entry closes every chain of its journey. A kind on the sender
  table's new `attaching:` line starts a chain that names its parent on its
  first body line and belongs to the parent's path. The README's "Chains a
  journey path owns" gives the rules and each refusal.
- `assigned` and `ended` are now refused unless their bodies read as the
  README says. Any other kind is treated as it was.
- A sender table with an `attaching:` line is refused by 0.7.0 and older,
  which read `attaching:` as a user.
- Who owns which chain is rebuilt from the journal on every start.
- The code hash changes: `lib/` changed.

## 0.7.0

- **Breaking, on the read socket:** `follow <kinds> <after>` is now
  `subscribe <kinds> from <entry>`, with `start` for the journal's start in
  place of `-`. The old request is refused (`refused not-a-request`); there
  is no transition. `caught-up` says `start`, not `-`, when there is no
  entry to name. `-` now means only "no previous entry".
- The header's second line is called `<previous>`, not `<follows>`, in the
  docs and the code: the entry before this one in its chain. Only the name
  changed: no byte a writer sends, no entry and no hash differs.
- The code hash changes: `lib/` changed.

## 0.6.0

- The read socket answers `get <entry>`: the entry with its bytes, as
  `follow` sends it, plus its 96 bytes in hex, so a reader can check that
  the entry hashes to its name and the bytes to the object it names. Or
  `none` when the journal holds no such entry, `unreadable … missing|corrupt`
  when it does but its bytes are gone or changed, or `failed`.
- The service indexes every entry, including one whose object is lost or
  that has no header, so `get` never says `none` for an entry that was
  recorded, before or after a restart. When something other than the
  service has written to the journal, it reads the journal back.
- A journal holds a lock on its `writer.<pid>` while open, and opening
  deletes the claims no process holds, left by a process that ended without
  closing (a `SIGKILL`, or running out of memory). A journal 0.5.0 or older
  holds no such lock, so don't open a directory from both at once.
- The code hash changes: `lib/` changed.

## 0.5.0

- `package:is_journal/service.dart` and `dart run is_journal:service`: a
  journal's one writer, which other processes send entries to over a Unix
  socket. It refuses a kind the sender's user may not write (read from the
  socket: `SO_PEERCRED` on Linux, `LOCAL_PEERCRED` on macOS) and an entry
  that does not follow its chain's tip, and adds a `started` entry holding
  the sender table on every start. The checks are in `lib/`, so the code
  hash covers them.
- A read socket (`JOURNAL_READ_SOCKET`, optional), for readers who can only
  read: `follow <kinds> <after>` sends the matching entries after a point
  and then each new one as it is added, and `tip <entry>` answers a chain's
  tip. Every entry comes with the hash `ok` answered for it.
- `Journal.addEntry` adds as `add` does and returns the hash of the entry it
  wrote.

## 0.4.0

The format is unchanged, but every code hash changes: approve 0.4.0's anew.

- The code hash covers the `is_content_id` the journal runs with, not only
  this package: the `lib/` files of both, each path under its package's
  name. A new `is_content_id` changes the hash, whichever version an app
  resolves, `dependency_overrides` included.
- So the dependency is `^0.2.0` again. 0.3.0's exact pin kept any app from
  combining the journal with a library that needs an `is_content_id` fix.
- The README's bash check hashes both packages, finding them through
  `.dart_tool/package_config.json`, from this package's root or an app's.

## 0.3.0

The format is unchanged: journals written by 0.2.0 read the same, and an
entry 0.2.0 padded with zeros stays as it is.

- An entry torn by a crash is cut off before the next entry is written,
  instead of padded with zeros and chained from. Its add never returned and
  its object was never kept, so nothing recorded is lost, and `check()`
  reports the journal `Intact` again rather than `Broken` for good.
- `add` throws `ObjectNotKept`, a `FileSystemException` carrying the id,
  when its entry went in but its object did not, so a caller can tell that
  adding again would record the bytes twice.
- The library comment says what "written and flushed" covers: this process
  crashing, not a power cut, since the renames that keep objects are not
  flushed to their folder.
- A compiled build can keep a journal. `dart run is_journal:code_hash`
  prints `-Dis_journal.code=<hash>` from the source about to be compiled,
  and `Journal.open` uses it when there is no source to hash. Run from
  source, `open` throws a `StateError` when that define is not this code's
  hash.
- Depends on `is_content_id` 0.2.0 exactly, not ^0.2.0, and the library
  comment names that version, so the code hash changes when the pin does: the
  same code hash means the same `is_content_id`. A test fails if
  `pubspec.yaml` and `lib/` disagree, or if the pin becomes a range.

## 0.2.0

The format is unchanged: journals written by 0.1.0 read the same.

- The code hash is an `is_content_id` `FileSetId`, the name of a set of
  files, which `is_content_id` 0.2.0 now holds. `CodeHash` is gone:
  `Journal.codeHash`, `Journal.ownHash()`, `JournalEntry.code` and
  `approved()` are `FileSetId`s. The same `lib/` has the same 32-byte hash.
- Depends on `is_content_id` ^0.2.0, and re-exports it, so `FileSetId` and
  `ListedPath` come with the journal.

Fixes from a review of 0.1.0:

- Processes take turns through a lock on a new file, `lock`, instead of on
  `entries`. Closing any descriptor on a file gives up every lock its process
  holds on it, so anything in a writing process that read `entries` ended the
  lock, and two processes could write at once and break the chain.
- A `Journal` cannot be sent to another isolate. Sending copied it, and the
  copy wrote as a second writer that its claim could not see.
- `open` resolves a relative directory, so the journal stays where it opened
  when the working directory moves.
- `close` succeeds when its `writer.<pid>` is already gone.
- `approved()` reads past bytes that are not UTF-8.
- The README's bash check says when there is no journal, or no `xxd`, rather
  than reporting an empty journal.

## 0.1.0

- First release: `Journal`, with `JournalEntry`, `EntryHash`, `CodeHash`,
  `JournalCheck` (`NoJournal`, `Intact`, `Broken`) and `CorruptObject`, on
  `is_content_id`'s `ObjectId` and sha256. Every `add` adds an entry of three
  names, in journal format `is_journal/1`, and keeps the bytes whole. `open`
  claims the directory for its process until `close`. Which code the person
  approved is read from `approved` by `approved()`, never written into an
  entry.
