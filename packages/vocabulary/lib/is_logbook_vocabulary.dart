/// What programs say to each other through an is_logbook, without the code
/// that writes it: [Kind], the first line of every entry's bytes, the bodies
/// the logbook reads ([AdmissionTrajectory], [DecisionBody],
/// [DriverHeadedBody], [TakeBody]) and
/// the one it writes for others to read ([KindsEachUserMaySend]),
/// [WriteAnswer], the line the write socket answers a request with,
/// [LiveText], text passed on without being recorded, with its
/// [LiveTextRequest] and [LiveTextAnswer], and
/// [UserId], a uid that is not one the kernel uses for an unknown user.
///
/// A program that reads or writes a logbook through its service needs these
/// and nothing else, so depending on this package gives it no way to open
/// the logbook's directory itself.
library;

export 'src/admission_trajectory.dart';
export 'src/attached_body.dart';
export 'src/dispatch.dart';
export 'src/kind.dart';
export 'src/kinds_each_user_may_send.dart';
export 'src/live_text.dart';
export 'src/take_body.dart';
export 'src/user_id.dart';
export 'src/write_answer.dart';
