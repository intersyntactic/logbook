/// The format an is_logbook keeps and speaks, without the code that writes
/// it: [LogbookEntry] and [EntryHash], the record the `entries` file is made
/// of, [Kind], the first line of every entry's bytes, the bodies the
/// logbook reads ([DecisionBody], [DriverHeadedBody], [TakeBody]),
/// [WriteAnswer], the line the write socket answers a request with, and
/// [UserId], a uid that is not one the kernel uses for an unknown user.
///
/// A program that reads or writes a logbook through its service needs these
/// and nothing else, so depending on this package gives it no way to open
/// the logbook's directory itself.
library;

export 'src/attached_body.dart';
export 'src/dispatch.dart';
export 'src/entry.dart';
export 'src/kind.dart';
export 'src/kinds_each_user_may_send.dart';
export 'src/take_body.dart';
export 'src/user_id.dart';
export 'src/write_answer.dart';
