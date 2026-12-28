# is_logbook_vocabulary

The types every program uses to read and write an
[is_logbook](https://pub.dev/packages/is_logbook), without the code that
writes it. Formerly `is_logbook_format`: version 0.10.0 is 0.9.0 under the
new name, and moving to it is a change of name only (see the changelog).

What it holds:

- `Kind`: the first line of an entry's bytes. `Kind.parse` returns a
  `SenderWritableKind`, a kind a sender may write, and refuses the five
  only the service writes: `started`, `kinds-each-user-may-send`,
  `users-assigned-uids`, `read-accepted` and `read-refused`. `Kind.read`
  takes those too.
- `KindsEachUserMaySend`: the body of the `kinds-each-user-may-send` the
  service writes after each `started`: who may send what, by uid.
- `TakeBody`: a `take` entry's body, `user <uid>` and `nonce <hex>`, where
  the nonce is a `TakeNonce`: sixteen random bytes a driver's process
  mints once at start.
- `AdmissionTrajectory`: what the logbook reads in an
  `event-admitted-to-mission`'s body: the entry it admits, and the
  trajectory it admits it to.
- `AttachedBody`: an attaching entry's parent line and the rest.
- `DecisionBody`: a decision's parent line, its head, an empty line,
  then the flight director's own bytes. Only an `Allow` has head lines:
  `driver <name>`, `valid-until <UTC ms>` and a `reads <id>` line for
  each entry the driver may get.

`FileSetId` and `ObjectId` come from
[is_content_id](https://pub.dev/packages/is_content_id); a program that
names them depends on it and imports it.

## Who depends on it

The logbook's writer and service (`is_logbook`) and every program that
talks to that service through
[is_logbook_client](https://pub.dev/packages/is_logbook_client). A
program that reads or writes through the service needs these types and
nothing else, so depending on this package, not on `is_logbook`, gives it
no way to open the logbook's directory and append past the service.

Its code is in is_logbook's code hash: it decides the bytes every entry is
written as.

## Versions

`WriteAnswer`, `WriteRefusal` and `DecisionHead` are closed sets that
dependents switch over case by case. A new case breaks those switches,
so it is a minor release (0.2.x to 0.3.0), never a patch.

`RefusalWithoutDetail` is a closed set that dependents do not switch
over case by case: they ask a reason's `retryLater`, or match the one
reason they handle. A new reason is a patch. A client built on an
earlier patch reads the new line as no answer and retries it, so every
program that can be sent the new reason locks the patch that adds it.

The tests switch over each set case by case, so a new case fails to
compile until it is added there, next to this rule.
