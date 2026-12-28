# is_logbook_client

The one client for an
[is_logbook_service](https://pub.dev/packages/is_logbook_service) service: a writer for its write socket and a reader for its read socket. It
replaces the copies of the socket protocol that each program used to carry.

It depends on [is_logbook_vocabulary](https://pub.dev/packages/is_logbook_vocabulary),
what programs speak to the service in, and not on is_logbook_service or
is_append_only_record: a program on this client reaches the logbook only
through the service's sockets, never by opening its directory.

It re-exports nothing. Import each type it uses from the package that
defines it, and name that package in your own pubspec: `Kind` from
is_logbook_vocabulary, `ObjectId` from
[is_content_id](https://pub.dev/packages/is_content_id), and `EntryId` and
`TrajectoryId` from [is_node_vocabulary](https://pub.dev/packages/is_node_vocabulary).

Its tests run is_logbook 0.10.0, the version `test/logbook_service` pins,
as a program of its own: the client and the service share no code in them,
only the bytes on the sockets.

The read socket sends a reader only the kinds its `reads: <user> <kinds>`
line in the service's sender table gives it. To a reader of some kinds, an
entry it may not see is one the logbook doesn't hold, `caught-up` names the
last entry it may see, and asking for a kind it wasn't given is refused. A
reader of every kind (`*`) also sees the service's record of each
subscription (`read-accepted`), and its `caught-up` names its own.

An entry is its bytes, `<kind>\n<previous>\n<body>`, and its id is their
`ObjectId` (their sha256). The same bytes are always the same entry.

## Writing

    final writer = LogbookWriter('/path/to/write.sock');
    switch (await writer.write(Kind.parse('turn')!, body, previous: tip)) {
      case Written(:final entry):         // recorded as entry
      case AlreadyRecorded(:final entry): // these bytes were already entry
      case NotTip(:final tip):            // nothing added; send again after tip
      case WriteRefused(:final refusal):  // nothing added; refusal says why
      case WriteFailed(:final why):       // may be in: send the same again
      case Unanswered(:final why):        // may be in: send the same again
    }

The answer line is read with is_logbook_vocabulary's `WriteAnswer`, so a
refusal is one of its sealed `WriteRefusal` cases, never a string to pick
apart. `WriteRefused.why` is its text, for messages. To act on the reason,
match on it with the format's types:

    case WriteRefused(
      refusal: RefusedWithoutDetail(reason: RefusalWithoutDetail.expired),
    ):

A refusal the format doesn't know, like any line the service never writes,
is `Unanswered`. A `duplicate` or `not-tip` refusal is never a
`WriteRefused`: it is `AlreadyRecorded` or `NotTip`. A fake writer builds
its answers with `WriteResult.refused(refusal)`, which sorts them the same
way.

One connection per entry. The service knows the sender by the user at the
other end of the socket, and its sender table says which kinds that user may
send. `previous` is the entry before this one in its chain, or null to start
a chain. `timeout` (10 seconds unless given) bounds the wait for an answer.

Sending the same bytes again is always safe: they are recorded once, and
the second answer is `AlreadyRecorded`. The sender is not in the bytes, so
two chain starts of one kind with one body are one entry, whoever sent them.
To record two, put something in the body that tells them apart.

## Reading

    final reader = LogbookReader('/path/to/read.sock');
    await for (final item in reader.subscribe(kinds: {turn}, from: last)) {
      switch (item) {
        case Entry(): // id, kind, previous, trajectory, recorded, body
        case CaughtUp(:final head): // the backlog ended at head
      }
    }

- `subscribe` sends every entry of those kinds (every kind when `kinds` is
  null) after `from` (the logbook's start when null), then `CaughtUp`, then
  each new entry while the stream is listened to. `CaughtUp.head` is also a
  place to subscribe from next time. To wrap it, use stream operators
  (`where`, `map`, `expand`, `asyncMap`, `transform`), not an `async*`
  generator: cancelling an `async*` wrapper waits for its next `yield`,
  which never comes while the logbook is quiet.
- `tip(entry)` answers the tip of that entry's chain, or null for an entry
  in no chain (no header, or a kind that could not join the chain its header
  names). It throws `ReadRefused` for an entry the logbook doesn't hold or
  the reader may not see.
- `get(entry)` answers `GotEntry`, `GotNone`, `GotUnreadable`
  (`Unreadable.missing` or `Unreadable.corrupt`) or `GotFailed`, or
  `GotEntryWithoutHeader` for bytes something other than the service wrote
  to the logbook's directory. For a reader of every kind, `get` also checks
  that the logbook's 96 bytes for the entry name its bytes as their object;
  the service sends those bytes to no other reader.

Every entry, from `subscribe` or `get`, is checked: its bytes are the ones
its id names, and their header is its kind and previous.

`Entry.trajectory` is the trajectory whose chain the entry is on, or null
when no trajectory owns the chain. A chain is a trajectory's when it starts
at that trajectory's `users-assigned-to-trajectory`, or at a root of an
attaching kind (such as `reply-chunk`) whose parent is on one. So a reader
can subscribe to only the kinds it uses and still know each entry's
trajectory, without walking `previous` links. An entry that names a
trajectory only in its body, such as an outcome or an admission, has null.

Everything the service sends is read strictly. A failure is a `ReadFailure`:
`ReadUnreachable` (not reached, closed early, or too slow), `ReadRefused`
(the service said `refused`, for example an entry it doesn't know or a kind
the reader wasn't given), `ReadUnreadableEntry` (a subscription ended
because an entry it is owed has lost its bytes, or they changed),
`ReadFailed` (the service said `failed`) or `ReadBroken` (something the
service never sends, or bytes that don't check).
