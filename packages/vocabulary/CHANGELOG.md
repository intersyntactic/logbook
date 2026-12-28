# Changelog

## 0.12.0

Breaking.

- **`LogbookEntry` and its `EntryHash` are gone.** The record's own package,
  is_append_only_record, has them as `RecordEntry` and `EntryHash`. A
  program that goes through the service needs neither.

`kinds-each-user-may-send` is now a kind only the service writes,
so `Kind.parse` refuses it and a sender table naming it no longer parses.

- **`Kind.kindsEachUserMaySend`**, the kind `kinds-each-user-may-send`,
  which only the service writes, straight after each `started`.
- **`KindsEachUserMaySend`**, its body: the `started` it belongs to and the
  kinds each user may send under that table, by uid. `sendersOf(kind)`,
  `sendable` and `kindsOf(user)` ask it; `parse` reads back only the one
  form `encode` writes.
- **`AdmissionTrajectory`**, what the logbook reads in the body of a
  `Kind.eventAdmittedToMission` (`event-admitted-to-mission`): the entry it
  admits and the trajectory it admits it to. The docking station writes the
  fields with `toFields`; `parse` and `fromJson` read them.
- **`event-admitted-to-mission-body`**, the refusal of one whose body is not
  that.
- Depends on checked_json, which reads that body.
- **`AllowHead.liveText`**, the head line `live-text`: the `Allow` is a live
  permission, whose proposal is a model call's `Allow` and whose driver is
  passed that call's text as it is written. False unless given.
- **`LiveText`**, **`LiveTextRequest`** and **`LiveTextAnswer`**: text the
  service passes on and never records, the request that sends it and the line
  it is answered with.
- **`live-text-not-on-an-allow`** and **`live-text-request`**, the refusals of
  a live permission in the wrong place and of a request that is not one.

## 0.11.0

Breaking.

- **`Kind.airlockDecisionOnAction` is now
  `Kind.flightDirectorDecisionOnAction`**, the kind
  `flight-director-decision-on-action`. `airlock-decision-on-action` is no
  longer a kind this package knows, and there is no alias.

## 0.10.0

- **Renamed from `is_logbook_format`.** The code is 0.9.0's. To move, in
  your `pubspec.yaml` replace `is_logbook_format: ^0.9.0` with
  `is_logbook_vocabulary: ^0.10.0`, and in your Dart files replace
  `package:is_logbook_format/is_logbook_format.dart` with
  `package:is_logbook_vocabulary/is_logbook_vocabulary.dart`. Its types
  are not the same Dart types as is_logbook_format's, so a program and
  every package it uses that passes them (`is_logbook_client`,
  `is_unix_socket_user_check`, `is_driver_version_check`, `is_logbook`)
  move together.

## 0.9.0

Breaking.

- `Kind.usersAssignedUids`, `Kind.readAccepted` and `Kind.readRefused`:
  the kinds the logbook service writes itself, beside `Kind.started`.
- `SenderWritableKind`: a `Kind` a sender may write. `Kind.parse` returns
  one, and the statics a sender may write are one, so code that takes a
  `SenderWritableKind` cannot be handed a service kind.
- `Kind.parse` refuses all four service kinds, not only `started`.
  `Kind.parse('read-accepted')!` and the like now throw; use the statics.
- `Kind.read` returns the static itself for every named kind, and
  `Kind.parse` for every named kind a sender may write, so `identical`
  holds as well as `==`.
- `Kind.writtenOnlyByService`: true exactly when a kind is not a
  `SenderWritableKind`.
- `TakeBody` and `TakeNonce`, the body of a `take` entry, moved here from
  is_driver_version_check unchanged. Import them from this package.
- `DriverHeadedBody` keeps an unmodifiable copy of `rest`, as
  `DecisionBody` does, rather than a view of the caller's buffer. Its
  constructor is no longer `const`.

## 0.8.0

Breaking.

- `UserId`: a uid that can stand for one user, moved here from
  is_unix_socket_user_check with the same checks. `UserId.parse` returns
  null for a number outside `uid_t`'s 32 bits, for the ids the kernel uses
  to say it does not know the user, and for `nobody`: 65534, 4294967294
  and 4294967295. It does not check that an account holds the id.
- `RefusedKindForUser` holds a `UserId` as `user`, in a public `const`
  constructor. `forUid` and the `int uid` field are gone:
  `RefusedKindForUser.forUid(kind, id.number)!` becomes
  `RefusedKindForUser(kind, id)`.
- Reading `refused kind <kind> for user <uid>` back refuses those three
  ids as well as numbers outside 32 bits. The service never writes them:
  a sender the kernel does not name gets
  `refused kind <kind> for user unknown: <why>`.

## 0.7.0

Breaking.

- `UserName`: an OS user's name as a refusal line carries it, one word.
  `UserName.parse` returns null for anything else. `RefusedNoUser`,
  `RefusedNotOneUser` and `RefusedInUse` take one in a public `const`
  constructor, and their `name` is a `UserName`. Their `named` factories
  are gone: `RefusedNoUser.named(s)!` becomes
  `RefusedNoUser(UserName.parse(s)!)`, or takes a `UserName` that was
  parsed once where the name was read.

## 0.6.0

Breaking.

- A decision's head ends with an empty line, so the airlock's own bytes
  after it can never be read as head lines:

  ```
  <proposal>                  <proposal>
  driver <name>
  valid-until <ms>
  reads <id>
  (empty line)                (empty line)
  <rest>                      <rest>
  an Allow                    a deny
  ```

  `DecisionBody.parse` returns null for a body with no empty line ending
  the head, or a head that is neither empty nor a whole Allow.
- An Allow lists the entries its driver may `get`: zero or more
  `reads <id>` lines, in order, each id once. `AllowHead` takes
  `reads:` as a `Set`, so an id can't be named twice, and has `reads`.
  It throws `ArgumentError` for an instant before 1970, which `parse`
  can't read back. `parse` returns null for an id written twice.
- `DecisionBody`'s constructor is no longer `const`.
- `DecisionBody.rest` is an unmodifiable copy.
- `parse` returns null for a `valid-until` past what a `DateTime` holds,
  where it threw.
- `refused reads-not-on-trajectory <entry>`
  (`RefusedReadsNotOnTrajectory`): an Allow lists an entry the logbook
  holds but not on a chain of the trajectory it decides on. A new
  `WriteRefusal` case, so a switch over every `WriteRefusal` stops
  compiling until it names it.

## 0.5.2

- Three final refusals for is_logbook's take checks:
  `refused take-body` (`takeBody`), a `take` whose body is not a take
  body; `refused take-user-not-sender` (`takeUserNotSender`), a take
  body whose `user` line is not the sender's uid; and
  `refused driver-version-expected-body` (`driverVersionExpectedBody`).
- A new `RefusalWithoutDetail` reason is now a patch: dependents match
  the reasons they handle or ask `retryLater`. A client on 0.5.0 or
  0.5.1 reads the new lines as no answer and retries, so every program
  that sends a `take` or `driver-version-expected` locks 0.5.2.

## 0.5.1

- `WriteRefusal.retryLater`: whether the same request, sent again
  unchanged, can later be accepted. True for
  `taking-driver-process-alive`, `not-yet` and `hole <entry>`. False for
  `not-tip <tip>`, which needs a request naming the tip, and for every
  other refusal. `in-use` is false because one of its causes (the loop
  user and the suit being the same user) never heals.
- `DriverHeadedBody`'s doc names `Kind.driverProcessServing` and
  `driverProcessStopped`.

## 0.5.0

Breaking. A pool is now a driver, a slot or pool member a driver unit,
and one run of a unit a driver process. No old name or line is read.

- `DriverPoolName` is `DriverName`, and `AllowHead.pool` is
  `AllowHead.driver`. An `Allow`'s line is `driver <name>`, not
  `pool <name>`.
- `DriverPoolHeadedBody` is `DriverHeadedBody`, whose first line is
  `driver <name>`, and its `pool` is `driver`.
- `Kind.driverPoolServing`/`driverPoolStopped` (`driver-pool-serving`,
  `driver-pool-stopped`) are `Kind.driverProcessServing`/
  `driverProcessStopped` (`driver-process-serving`,
  `driver-process-stopped`).
- `refused pool-body` is `refused driver-line` (`driverLine`), and
  `refused not-pool-member` is `refused not-a-user-of-the-driver`
  (`notAUserOfTheDriver`).
- `refused not-the-slot` splits in two, for a take and for any write on
  a taken chain. `refused not-in-the-driver-unit` (`notInTheDriverUnit`)
  is final, and `refused taking-driver-process-alive`
  (`takingDriverProcessAlive`) is worth retrying once the process that
  took the chain has ended.
- `refused kind-may-not-follow` and `refused once-kind-again` are bare
  reasons (`RefusalWithoutDetail.kindMayNotFollow`, `onceKindAgain`); the
  classes `RefusedKindMayNotFollow` and `RefusedOnceKindAgain` are gone.
  The previous entry's kind, and the first entry's id, told a sender about
  an entry it may not be allowed to read.

## 0.4.0

- Breaking: `Kind.dispatchThroughLogbookStarted` is gone. The cutover to
  dispatching through the logbook starts a fresh logbook, so no chain
  begins before it. `outcomeNotRoot` and `decisionNotRoot` no longer
  mention it.
- Breaking: refusals for the sender table's `extends:` and `once:` lines.
  `RefusalWithoutDetail.kindMayNotBeRoot` (`refused kind-may-not-be-root`),
  `RefusedKindMayNotFollow` (`refused kind-may-not-follow <kind>`, the
  previous entry's kind) and `RefusedOnceKindAgain`
  (`refused once-kind-again <entry>`, the entry already of that kind).
  A switch that names every case needs all three.
- Breaking: "release" becomes "version" for a driver's version.
  `Kind.driverReleaseExpected` (`driver-release-expected`) is now
  `Kind.driverVersionExpected` (`driver-version-expected`), and
  `RefusalWithoutDetail.wrongRelease` (`refused wrong-release`) is now
  `wrongVersion` (`refused wrong-version`).

## 0.3.0

- Breaking: `RefusalWithoutDetail` gains `poolBody` (`refused pool-body`)
  and `notPoolMember` (`refused not-pool-member`), so a switch that names
  every reason needs both.
- `Kind.driverPoolServing` and `Kind.driverPoolStopped`, and
  `DriverPoolHeadedBody`: their body's `pool <name>` line, which the
  logbook checks against the sender table's `driver:` line, then the
  airlock API's lines.

## 0.2.3

- Kinds the logbook rules on when the airlock dispatches through it:
  `Kind.airlockDecisionOnAction`, `take`, `outcomeOfProposedAction`,
  `driverReleaseExpected` and `dispatchThroughLogbookStarted`.
- `AttachedBody`: an attaching entry's parent line and the rest.
- `DecisionBody`: a decision's parent, its `DecisionHead` (`AllowHead`
  with a `DriverPoolName` and `validUntil` in UTC milliseconds, or
  `DenyHead`, which writes no lines), and the airlock's lines after it.

## 0.2.2

- `WriteAnswer`: the one line the logbook's write socket answers with, so
  the service writes it and a client reads it from the same code. It is
  `EntryAdded`, `WriteFailure`, or a sealed `WriteRefusal` with one case
  per reason: `RefusedWithoutDetail` for the sixteen whose line is only
  the reason (`RefusalWithoutDetail`), and a class for each that carries
  an id, a kind and user, or a user name. `toLine` writes it, and
  `WriteAnswer.parse` reads it back, null for any other line.

## 0.2.0

- Breaking: no longer re-exports is_content_id. A program that names
  `ObjectId`, `FileSetId` or `Sha256Name` depends on is_content_id and
  imports it itself.

## 0.1.0

- `LogbookEntry`, `EntryHash` and `Kind`, moved out of is_logbook 0.3.0
  unchanged, so a program that talks to the logbook's service can depend
  on the format without depending on the writer.
- `Kind.read`: a kind an entry is recorded with, `started` included. It
  replaces `name == Kind.started.name ? Kind.started : Kind.parse(name)`,
  which the service and the client each wrote out.
