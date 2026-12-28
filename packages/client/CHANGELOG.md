# Changelog

## 0.17.0

- **Breaking: on is_logbook_vocabulary ^0.12.0**, which no longer has
  `LogbookEntry` and `EntryHash`, and where `kinds-each-user-may-send` is a
  kind only the service writes.
- **`LogbookWriter.passLiveText`** and **`LogbookReader.listenForLiveText`**:
  a model call's text, passed to one driver as it is written and never
  recorded. They need a service with `live` and `listen`.

## 0.16.1

- The client checks an entry's 96 bytes itself (their length,
  and that the last 32 name its object), so a program reading through the
  service still depends on nothing that opens the record.

## 0.16.0

- **Breaking: on is_logbook_vocabulary ^0.11.0**, where
  `Kind.airlockDecisionOnAction` is now
  `Kind.flightDirectorDecisionOnAction` (`flight-director-decision-on-action`).

## 0.15.0

- **Breaking: on is_logbook_vocabulary ^0.10.0**, the new name of
  is_logbook_format. The code is the same; `Kind`, `WriteAnswer` and the
  refusals are now is_logbook_vocabulary's types, so import them from
  `package:is_logbook_vocabulary/is_logbook_vocabulary.dart`.
- **Breaking: on is_node_vocabulary ^0.1.0**, the new name of is_shapes,
  which brings checked_json 0.7. `EntryId` and `TrajectoryId` are now
  is_node_vocabulary's types: import them from
  `package:is_node_vocabulary/is_node_vocabulary.dart`.

## 0.14.0

Moves to [is_logbook_format 0.9.0](https://pub.dev/packages/is_logbook_format/versions/0.9.0),
where a kind only the service writes can't be parsed as one a sender may
write.

- Breaking: `LogbookWriter.write` takes a `SenderWritableKind`, so it can no
  longer be handed `started`, `users-assigned-uids`, `read-accepted` or
  `read-refused`. Make one with `Kind.parse` or a `Kind` static.
  `Entry.kind` is still a `Kind`, read with `Kind.read`.
- Breaking through the range: a program on is_logbook_format `^0.6.0` must
  move to `^0.9.0` with it. Format's own breaks reach a caller that switches
  over a `WriteRefusal`: `RefusedKindForUser` carries a `UserId` (`user`), not
  an `int` (`uid`), and `RefusedNoUser`, `RefusedNotOneUser` and
  `RefusedInUse` carry a `UserName`.
- `refused kind <kind> for user <uid>` with uid 65534, 4294967294 or
  4294967295 is no longer a refusal format reads, so this client reads it as
  `Unanswered`. A service on format 0.9.0 never writes it.

## 0.13.0

Moves to [is_logbook_format 0.6.0](https://pub.dev/packages/is_logbook_format/versions/0.6.0),
where an Allow lists the entries its driver may read.

- Breaking through the range: a program on is_logbook_format `^0.5.0` must
  move to `^0.6.0` with it.
- The new refusal `reads-not-on-trajectory` is a `WriteRefused` with a
  `RefusedReadsNotOnTrajectory` reason. A client on format 0.5.0 reads it as
  `Unanswered`, which means "send the same again", so move before writing to
  a service that gives it.

## 0.12.0

Moves to [is_shapes 0.8.0](https://pub.dev/packages/is_shapes/versions/0.8.0),
on checked_json `^0.6.0`. The client's code doesn't change.

- Breaking only through the range: a program on is_shapes `^0.7.0` must move
  to `^0.8.0` with it.

## 0.11.0

Moves to [is_logbook_format 0.5.0](https://pub.dev/packages/is_logbook_format/versions/0.5.0),
the driver vocabulary, and runs its tests against
[is_logbook 0.10.0](https://pub.dev/packages/is_logbook/versions/0.10.0)
(dev dependency `^0.10.0`). The client's code doesn't change.

- Breaking through the range: a program on is_logbook_format `^0.3.0` or
  `^0.4.0` must move to `^0.5.0` with it.
- is_logbook 0.10.0's new refusals (`kind-may-not-follow`,
  `kind-may-not-be-root`, `once-kind-again`) are now `WriteRefused` with a
  `RefusedWithoutDetail` reason. A client on format 0.3.0 reads them as
  `Unanswered`, which means "send the same again", so move before writing
  to a 0.10.0 service.

## 0.10.1

- The tests run against [is_logbook 0.9.0](https://pub.dev/packages/is_logbook/versions/0.9.0)
  (dev dependency `^0.9.0`), the decision chain. Nothing a program using
  this client resolves changes, and neither does the code: the read
  socket's code is unchanged in 0.9.0, and its new write refusals
  (`decided-again`, `hole`, `decision-body`, `decision-not-root`,
  `outcome-not-root`) were already read through is_logbook_format.

## 0.10.0

Moves to [is_logbook_format 0.3.0](https://pub.dev/packages/is_logbook_format/versions/0.3.0),
so a program can use this client beside a package on format `^0.3.0`
(is_airlock_api 0.31.0, for one). The code and the bytes on the wire don't
change.

- Breaking only through the range: a program that pins is_logbook_format
  `^0.2.x` must move to `^0.3.0` with it.
- 0.3.0's new refusal reasons, `pool-body` and `not-pool-member`, are
  `WriteRefused` like every other reason without detail. Switch on
  `refusal` to tell them apart.
- The README now claims the services the tests run, is_logbook 0.6.2 and
  later, where it claimed 0.5.0.

## 0.9.0

The write socket's answer line is now read with
[is_logbook_format 0.2.2](https://pub.dev/packages/is_logbook_format/versions/0.2.2)'s
`WriteAnswer` instead of being split by hand. The bytes on the wire don't
change.

Breaking:

- **New `WriteRefused.refusal`, a `WriteRefusal`**: the format's sealed
  type with one case per reason. The take refusals (`expired`, `not-yet`,
  `not-the-slot`, `wrong-release`, `decided-again <proposal>`) are among
  its cases. `WriteRefused.why` stays, as the reason's text for messages;
  match on `refusal` to act on it.
- **`WriteRefused` has no public constructor.** Build a refusal with
  `WriteResult.refused(refusal)`, which gives `AlreadyRecorded` for a
  `duplicate`, `NotTip` for a `not-tip` and `WriteRefused` for the rest, so
  a `WriteRefused` never holds either of those two.
- A `refused` line whose reason the format doesn't know, or whose details
  don't parse, is `Unanswered`, where it was `WriteRefused` with that text.
  A `not-tip` with a malformed id used to be `WriteRefused`; it is now
  `Unanswered` too.

## 0.8.0

For [is_logbook 0.7.2](https://pub.dev/packages/is_logbook/versions/0.7.2),
whose `tip` can answer `nochain <entry>`. Move readers to this client before
the service moves to 0.7.2: an older client reads that answer as
`ReadBroken`.

Breaking:

- **`LogbookReader.tip` returns `Future<ObjectId?>`**: null for an entry
  the reader may see that is in no chain (no header, or a kind that could
  not join the chain its header names). An older service refuses such an
  entry as unknown, so against it `tip` still throws `ReadRefused`. An
  entry the logbook doesn't hold, or the reader may not see, is
  `ReadRefused` from every service.
- A `nochain` answer naming an entry other than the one asked about is
  `ReadBroken`.

## 0.7.1

No change to what the client does.

- **Tested against a running is_logbook 0.6.2 service**, the one readers
  meet between moving to this client and the service moving to 0.7.0.
  `test/previous_service` pins that service and the new test runs it as a
  separate program, because its is_logbook_format range and this client's
  don't meet. It reads every answer 0.6.2 gives: written, already recorded,
  not tip and refused writes; subscriptions to every kind and to some, from
  the start and from an entry, live entries after `caught-up`; `tip`;
  `get` with the 96 bytes, `none`, and `unreadable missing|corrupt`; and
  which trajectory owns each entry.
- **Documented the one difference a reader may notice**: a 0.6 service
  passes silently over an entry whose bytes are missing or corrupt, so
  `ReadUnreadableEntry` comes only from 0.7.0 or later. A reader that
  relies on never missing an entry keeps its own check until then.

## 0.7.0

For [is_logbook 0.7.0](https://pub.dev/packages/is_logbook/versions/0.7.0),
whose read socket checks who is reading. Move readers to this client before
the service moves to 0.7.0: an older client misreads two of its answers.

Breaking:

- Two new `ReadFailure`s, so a `switch` over them needs two more cases.
  `ReadUnreadableEntry` (its `entry` and `unreadable`): a subscription ended
  with `failed unreadable <id> missing|corrupt`, because the service never
  skips an entry it owes. `ReadFailed`: the service said `failed <why>`,
  such as when it could not record a subscription. An older client called
  both `ReadBroken`, which says the service broke the protocol; it didn't.
- Depends on is_logbook_format ^0.2.0, which no longer re-exports
  is_content_id. A program pinned to is_logbook_format ^0.1.0 has to move
  too.

Changed:

- `get` takes `-` in place of the logbook's 96 bytes for an entry, which is
  what 0.7.0 sends any reader not given every kind, and checks the entry
  against its id alone. It still checks the 96 bytes whenever they come.

The wire requests and the client's other classes are as in 0.6.0, and it
still reads an is_logbook 0.5.0 or 0.6 service.

## 0.6.0

Breaking: the client re-exports nothing. A type is imported from the
package that defines it, and that package is named in the pubspec that
uses it.

- `Kind`, `ObjectId`, `EntryId` and `TrajectoryId` are no longer exported
  from `package:is_logbook_client`. Import `Kind` from is_logbook_format,
  `ObjectId` from is_content_id, and `EntryId` and `TrajectoryId` from
  is_shapes, and add each of those you use to your own dependencies.
- The client now depends on is_content_id ^0.2.0 directly, for `ObjectId`,
  rather than reaching it through is_logbook_format.
- Nothing else changes: the wire format and the client's own classes are as
  in 0.5.0.

## 0.5.0

For [is_shapes 0.7.0](https://pub.dev/packages/is_shapes/versions/0.7.0),
where only the logbook computes an entry's id. Breaking:

- Depends on is_shapes ^0.7.0. `TrajectoryId` is re-exported from it, so a
  reader on is_shapes 0.6 has to move too. The wire format is unchanged.

Added:

- An `EntryId` getter on every value the logbook hands back:
  `Entry.entryId`, `Entry.previousEntryId`, `Written.entryId`,
  `AlreadyRecorded.entryId`, `NotTip.tipEntryId`, `CaughtUp.headEntryId`
  and `GotEntryWithoutHeader.entryId`. Readers write `entry.entryId` instead
  of `EntryId.parse(entry.id.hex)!`. The getters are on these values, not on
  `ObjectId`, so you can only get an `EntryId` from an id the logbook gave
  back, never from bytes you hashed yourself. `EntryId` is re-exported, so
  `TrajectoryId.startedBy(root.entryId)`, which replaces
  `TrajectoryId.of`, needs only this import.

## 0.4.0

For [is_logbook 0.5.0](https://pub.dev/packages/is_logbook/versions/0.5.0),
whose read socket ends every entry line with the trajectory that owns the
entry's chain. Breaking:

- On the wire: this version reads only a 0.5.0 service, and 0.3.0 can't
  read one. `subscribe` frames are
  `entry <id> <kind> <previous> <length> <trajectory>`, and `get` sends the
  96 bytes as a seventh word. A five-word entry line is `ReadBroken`.
- `Entry` has `trajectory`, a `TrajectoryId?` from
  [is_shapes](https://pub.dev/packages/is_shapes) (null for `-`), and its
  constructor requires it. `TrajectoryId` is re-exported from here.
- The trajectory is read strictly: anything but 64 lower-case hex or `-` is
  `ReadBroken`, and so is a trajectory on bytes without a header, which are
  in no chain.

A reader that walked `previous` links back to a `users-assigned-to-trajectory`
to find an entry's trajectory can read `Entry.trajectory` instead, and
subscribe to only the kinds it uses. One difference: the stamp also covers
roots of attaching kinds such as `reply-chunk`, which a walk from
`users-assigned-to-trajectory` roots never reached, so those entries now
show up on their trajectory.

## 0.3.0

Depends on [is_logbook_format](https://pub.dev/packages/is_logbook_format)
in place of [is_logbook](https://pub.dev/packages/is_logbook). The client
used only the format (`Kind`, `ObjectId` and `LogbookEntry`), but depending
on is_logbook handed every program on this client the logbook's writer, so
it could open the logbook's directory and append past the service's sender
table and ownership checks. Now it can only reach the logbook through the
service's sockets, and a test walks the imports from `lib/` and `bin/` to
keep it that way.

- `Kind` and `ObjectId` are still re-exported from this package, now from
  is_logbook_format; code that takes them from here does not change.
- A program that imports both this client and `package:is_logbook` needs
  is_logbook 0.3.1 or later, which re-exports the same `Kind`; on is_logbook
  0.3.0 the two `Kind`s are different classes.
- For services on is_logbook 0.3: a service refuses a sender table naming
  user 65534 (`nobody`) or 4294967294–4294967295, and closes a trajectory on
  `trajectory-closed` (`Kind.trajectoryClosed`); writes to a closed
  trajectory come back as `WriteRefused` with why
  `trajectory-closed <trajectory>`.
- Nothing on the wire changes.

## 0.2.0

For [is_logbook 0.2.0](https://pub.dev/packages/is_logbook/versions/0.2.0),
where an entry's id is the sha256 of its bytes. Breaking:

- Ids are `ObjectId`, re-exported from this package; `EntryHash` is no
  longer exported. `Entry.hash` is now `Entry.id`.
- Every entry is checked against its id, from `subscribe` as well as `get`,
  so `Entry.checked` is gone. Its header must match its frame's kind and
  previous.
- New `AlreadyRecorded`: the same bytes were already recorded. Sending the
  same bytes again after `WriteFailed` or `Unanswered` is now safe.
- The writer checks that `ok` and `refused duplicate` name the id of what it
  sent; any other id is `Unanswered`.
- `Entry.kind` is no longer nullable. Bytes without a header, which only
  `get` can return, are `GotEntryWithoutHeader`.
- `GotUnreadable.why` is an `Unreadable` enum: `missing` or `corrupt`.
- The README's socket paths are placeholders.

## 0.1.1

- Cancelling a `subscribe` stream now completes while the subscription is
  waiting for new entries; it used to wait for the next entry, forever if
  none came.

## 0.1.0

- The client for an [is_logbook](https://pub.dev/packages/is_logbook)
  service, replacing is_journal_client 0.1.2. `JournalWriter` and
  `JournalReader` are now `LogbookWriter` and `LogbookReader`; every other
  name is unchanged.
- `LogbookWriter`: one entry per connection, answered `Written`, `NotTip`,
  `WriteRefused`, `WriteFailed` or `Unanswered`, with a timeout.
- `LogbookReader`: `subscribe`, `tip` and `get` on the read socket. `get`
  checks the entry against its 96 bytes. Everything the service sends is
  read strictly.
